import CoreGraphics

/// Carrying out commands. They change the arrangement only. The pass then writes all of it at once
/// and raises the window that has focus in the end.
extension Automatic {
  /// Points that one press of a resize shortcut gives to a tile.
  static let sizeStep = 50

  /// Carry out the commands in order. One that has to wait holds back those after it.
  mutating func carryOut(_ pass: inout Pass, _ report: inout Report) throws {
    var isBehindLost = false
    for entry in pass.request.commands {
      if !entry.command.isSetting {
        if isBehindLost || pass.time() - entry.givenAt >= CommandQueue.patience {
          report.outcomes[entry.id] = .givenUp
          isBehindLost = true
          continue
        }
        if hasLostSubject(entry, pass) {
          report.subjects[entry.id] = entry.subject
          report.outcomes[entry.id] = .refused(.unavailable)
          isBehindLost = true
          continue
        }
      }
      let subject = entry.subject ?? current(pass)
      report.subjects[entry.id] = subject
      let outcome = try carryOut(entry.command, entry.id, about: subject, &pass, &report)
      report.outcomes[entry.id] = outcome
      if outcome == .waiting {
        guard !entry.command.onlyFocuses else { return }
        return holdBack(pass.request.commands.drop { $0.id <= entry.id }, pass, &report)
      }
      isBehindLost = isBehindLost || outcome.losesFollowers
    }
  }

  /// These commands wait, because one before them does or because the pass ends before it gets to
  /// them. They are about what has focus now, until one of them changes that.
  func holdBack(
    _ entries: ArraySlice<CommandQueue.Entry>, _ pass: Pass, _ report: inout Report
  ) {
    for entry in entries {
      // The next pass gives up one that is too old.
      let isOld = pass.time() - entry.givenAt >= CommandQueue.patience
      if !entry.command.isSetting, !entry.command.namesWindow, entry.origin == nil, !isOld {
        report.subjects[entry.id] = current(pass)
        report.outcomes[entry.id] = .waiting
      }
      if entry.command.onlyFocuses { return }
    }
  }

  /// Whether what an earlier pass found this command to be about is out of reach now. It must not turn
  /// to another window then.
  private func hasLostSubject(_ entry: CommandQueue.Entry, _ pass: Pass) -> Bool {
    guard !entry.command.namesWindow, let origin = entry.origin else { return false }
    guard let slot = origin.slot else {
      let now = current(pass).flatMap { slot in tracker.slots.first { $0.id == slot }?.binding?.id }
      return origin.app != pass.request.frontmost
        || origin.window != nil && now != nil && origin.window != now
    }
    switch entry.command {
    // They are about the display, which stays the same while its window is minimized.
    case .layout, .nextLayout, .fullscreen: return arrangement.shownDisplay(of: slot) == nil
    default: return !stops.contains { $0.slot == slot }
    }
  }

  func isPresent(_ slot: Int) -> Bool {
    tracker.slots.contains { $0.id == slot && $0.binding != nil }
  }

  private mutating func carryOut(
    _ command: Command, _ entry: UInt64, about subject: Int?, _ pass: inout Pass,
    _ report: inout Report
  ) throws -> CommandQueue.Outcome {
    switch command {
    case .focusWindow(let slot, let process, let window):
      guard try finds(slot, process, window, &pass, &report) else { return .refused(.unavailable) }
      want(slot, &pass, selectedWindow: window)
      return .done
    case .floatWindow(let slot, let process, let window, let floats):
      guard try finds(slot, process, window, &pass, &report) else { return .refused(.unavailable) }
      report.subjects[entry] = slot
      guard (arrangement.floats[slot] != nil) != floats else { return .done }
      return float(slot).map { .refused($0) } ?? .done
    case .focusNext: return try cycle(from: subject, by: 1, &pass, &report)
    case .focusPrevious: return try cycle(from: subject, by: -1, &pass, &report)
    case .focus(let direction): return try focus(direction, from: subject, &pass, &report)
    case .layout, .nextLayout, .fullscreen:
      // Without a focused window it is about the display that had one last.
      let slot = subject ?? arrangement.recency.first(where: isPresent)
      let id = slot.flatMap(arrangement.shownDisplay)
      guard let display = id.flatMap(arrangement.display) else { return .refused(.noWindow) }
      let resolved = pass.request.settings.resolve(command, on: display)
      report.resolved[entry] = resolved
      pass.request.settings.apply(resolved)
      arrange(pass)
      return .done
    case _ where command.isSetting:
      pass.request.settings.apply(command)
      arrange(pass)
      return .done
    // The host does these itself.
    case .reload, .stop: return .done
    default: break
    }
    guard let subject, let display = arrangement.shownDisplay(of: subject) else {
      // An app that has never answered can still say which window it is.
      let front = pass.request.frontmost
      return front.map { report.failures[$0] != nil } == true ? .waiting : .refused(.noWindow)
    }
    let refusal: CommandQueue.Refusal? =
      switch command {
      case .turn where arrangement.view(display).isFullscreen: .fullscreen
      case .turn where arrangement.view(display).isStacked: .stacked
      case .move(let direction): move(subject, on: display, toward: direction, &pass)
      case .sendNext: send(subject, from: display, by: 1, &pass)
      case .sendPrevious: send(subject, from: display, by: -1, &pass)
      case .turn: done(edit { $0.turn(display) })
      case .makeMain: makeMain(subject, on: display)
      case .float: float(subject)
      default: size(subject, on: display, command)
      }
    return refusal.map { .refused($0) } ?? .done
  }

  /// Whether the slot still has this window of the menu and is on screen.
  private mutating func finds(
    _ slot: Int, _ process: ProcessIdentity, _ window: UInt32, _ pass: inout Pass,
    _ report: inout Report
  ) throws -> Bool {
    let matches = { (candidate: Slot) in
      candidate.id == slot && candidate.process == process && candidate.binding?.id == window
    }
    guard pass.request.apps.contains(process), members.contains(process),
      !pass.request.resting.contains(process), tracker.slots.contains(where: matches)
    else { return false }
    if pass.connections[process] == nil {
      // An AX read may have transferred this slot to a different tab.
      guard try read(process, &pass, &report) else { return false }
      arrange(pass)
      guard tracker.slots.contains(where: matches) else { return false }
    }
    return stops.contains { $0.slot == slot }
  }

  private func done(_ changed: Bool) -> CommandQueue.Refusal? { changed ? nil : .unchanged }

  // MARK: Focus

  /// Everything on screen, by display and then in tree order. Floats come last (#391).
  private var stops: [(slot: Int, process: ProcessIdentity)] {
    let floats = arrangement.displays.flatMap { display in
      tracker.slots.filter {
        arrangement.floats[$0.id] != nil && $0.binding != nil
          && arrangement.shownDisplay(of: $0.id) == display.id
      }
    }
    return plan.map { ($0.slot, $0.process) } + floats.map { ($0.id, $0.process) }
  }

  /// Windows of apps that do not answer are skipped.
  private mutating func cycle(
    from current: Int?, by step: Int, _ pass: inout Pass, _ report: inout Report
  ) throws -> CommandQueue.Outcome {
    while true {
      let stops = stops.filter { stop in
        stop.slot == current
          || !pass.request.resting.contains(stop.process) && report.failures[stop.process] == nil
      }
      guard !stops.isEmpty else { return report.failures.isEmpty ? .refused(.noWindow) : .waiting }
      let next: Int
      if let start = stops.firstIndex(where: { $0.slot == current }) {
        next = (start + step + stops.count) % stops.count
      } else {
        next = step < 0 ? stops.count - 1 : 0
      }
      let stop = stops[next]
      let isKnown = pass.connections[stop.process] != nil
      if try read(stop.process, &pass, &report) {
        // The read can show that the window is gone.
        if !isKnown { arrange(pass) }
        guard isPresent(stop.slot) else { continue }
        want(stop.slot, &pass)
        return .done
      }
      // The next one that way takes its place.
      if stop.slot == current { return .waiting }
    }
  }

  private mutating func focus(
    _ direction: Direction, from current: Int?, _ pass: inout Pass, _ report: inout Report
  ) throws -> CommandQueue.Outcome {
    let navigation = navigation
    let destination: Navigation.Destination?
    if let current, plan.contains(where: { $0.slot == current }) {
      destination = navigation.destination(from: current, toward: direction)
    } else if let current, let slot = tracker.slots.first(where: { $0.id == current }) {
      destination = navigation.destination(
        from: slot.lastSeen.frame, on: arrangement.shownDisplay(of: current), toward: direction)
    } else {
      // Nothing of ours has focus, so the key brings it back.
      let recent = arrangement.recency.first(where: isPresent) ?? plan.first?.slot
      destination = recent.map { .tile($0, display: 0) }
    }
    // An empty display has no window that could take the keyboard.
    guard case .tile(let slot, _) = destination,
      let process = tracker.slots.first(where: { $0.id == slot })?.process
    else { return .refused(.nothingThere) }
    let isKnown = pass.connections[process] != nil
    guard !pass.request.resting.contains(process), try read(process, &pass, &report) else {
      return .waiting
    }
    if !isKnown { arrange(pass) }
    // The window has just closed. The next pass knows what is there instead.
    guard isPresent(slot) else { return .waiting }
    want(slot, &pass)
    return .done
  }

  private mutating func want(_ slot: Int, _ pass: inout Pass, selectedWindow: UInt32? = nil) {
    pass.wanted = slot
    pass.selectedWindow = selectedWindow
    edit { $0.focus(on: slot) }
  }

  private var navigation: Navigation {
    let windows = Dictionary(uniqueKeysWithValues: tracker.slots.map { ($0.id, $0.lastSeen.frame) })
    let displays = arrangement.displays.filter(\.showsDesktop)
    return Navigation(
      displays: displays,
      tiles: plan.map {
        .init(slot: $0.slot, display: $0.display, frame: $0.target, window: windows[$0.slot])
      }, recency: arrangement.recency,
      stacked: Set(displays.map(\.id).filter { arrangement.view($0).hasOverlaps }))
  }

  // MARK: Windows

  private mutating func move(
    _ slot: Int, on display: UInt32, toward direction: Direction, _ pass: inout Pass
  ) -> CommandQueue.Refusal? {
    if arrangement.floats[slot] != nil {
      let others = Navigation(
        displays: arrangement.displays.filter { $0.showsDesktop || $0.id == display }, tiles: [])
      let area = arrangement.display(display)?.area ?? .zero
      guard
        case .emptyDisplay(let next) = others.destination(
          from: area, on: display, toward: direction)
      else { return .nothingThere }
      return transfer(slot, to: next, beside: nil, &pass)
    }
    switch edit({ $0.move(slot, toward: direction) }) {
    case .swapped, .docked: return nil
    case .edge, .unavailable:
      // The Fullscreen layout has no neighbors to pass, but other displays are still that way.
      guard let landing = navigation.landing(from: slot, toward: direction) else {
        return arrangement.view(display).isFullscreen ? .fullscreen : .nothingThere
      }
      return transfer(slot, to: landing.display, beside: landing.beside, &pass)
    }
  }

  /// Displays from left to right, then from top to bottom. The last leads to the first.
  private mutating func send(
    _ slot: Int, from display: UInt32, by step: Int, _ pass: inout Pass
  ) -> CommandQueue.Refusal? {
    let displays = arrangement.displays.filter { $0.showsDesktop || $0.id == display }.sorted {
      ($0.area.minX, $0.area.minY) < ($1.area.minX, $1.area.minY)
    }
    guard displays.count > 1, let index = displays.firstIndex(where: { $0.id == display }) else {
      return .noDisplay
    }
    let next = displays[(index + step + displays.count) % displays.count]
    return transfer(slot, to: next.id, beside: nil, &pass)
  }

  /// Focus goes with the window. The pointer stays.
  private mutating func transfer(
    _ slot: Int, to display: UInt32, beside target: Int?, _ pass: inout Pass
  ) -> CommandQueue.Refusal? {
    edit { arrangement in
      if arrangement.floats[slot] != nil {
        _ = arrangement.sendFloat(slot, to: display)
      } else {
        arrangement.place(slot, on: display, beside: target)
      }
    }
    want(slot, &pass)
    return nil
  }

  private mutating func makeMain(
    _ slot: Int, on display: UInt32
  ) -> CommandQueue.Refusal? {
    guard arrangement.floats[slot] == nil else { return .floating }
    guard arrangement.layout(on: display) == .main else { return .noMain }
    guard !arrangement.view(display).isFullscreen else { return .fullscreen }
    return done(edit { $0.makeMain(slot, on: display) })
  }

  private mutating func float(_ slot: Int) -> CommandQueue.Refusal? {
    if arrangement.floats[slot] != nil {
      guard !arrangement.fixed.contains(slot) else { return .fixedSize }
      return done(edit { $0.retile(slot) })
    }
    guard let frame = tracker.slots.first(where: { $0.id == slot })?.lastSeen.frame else {
      return .noWindow
    }
    return done(edit { $0.float(slot, at: frame) })
  }

  private mutating func size(
    _ slot: Int, on display: UInt32, _ command: Command
  ) -> CommandQueue.Refusal? {
    guard arrangement.floats[slot] == nil else { return .floating }
    guard !arrangement.view(display).isFullscreen else { return .fullscreen }
    guard !arrangement.view(display).isStacked else { return .stacked }
    return done(
      edit { arrangement in
        arrangement.resize(display) { tiling, room in
          switch command {
          case .larger: tiling.resize(slot, by: Self.sizeStep, in: room)
          case .smaller: tiling.resize(slot, by: -Self.sizeStep, in: room)
          default: tiling.balance(slot, in: room)
          }
        }
      })
  }
}
