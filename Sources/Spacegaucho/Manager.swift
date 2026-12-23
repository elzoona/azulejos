import AppKit
import SpacegauchoCore
import SwiftUI

@MainActor
final class Manager: ObservableObject {
  let activity = ActivityLog()
  typealias Snapshot = @Sendable (ProcessIdentity) throws -> Evidence
  private let snapshot: Snapshot
  /// Called on a background worker, which must not let the connection escape.
  typealias Connect =
    @Sendable (_ process: ProcessIdentity, _ restoring: Bool) throws -> any WindowConnection
  private let connect: Connect
  private let screens: @MainActor () -> [Display]

  @Published var apps: [ProcessIdentity: String] = [:]
  @Published var selection: ProcessIdentity? { didSet { reset() } }
  @Published var axis = Axis.columns { didSet { if axis != oldValue { arrange() } } }
  @Published var gap: CGFloat = 8 { didSet { if gap != oldValue { arrange() } } }
  @Published var chosen: Set<Int> = []
  @Published var layout = Layout()
  @Published var tracker = WindowTracker()
  @Published var displays: [Display] = []
  @Published var message = "Choose an app and preview its windows."
  @Published var busy = false
  @Published var pending: Session?
  @Published var confirmed = false
  @Published var includeNew = false
  @Published private(set) var automatic = false
  private var loop: ObservationLoop?
  private let worker = SerialWorker()
  private let time: any LoopTime
  private let sources: any ObservationSources
  private let held: @MainActor () -> Bool
  private let locked: @MainActor () -> Bool
  private let shortcuts: any ShortcutRegistration
  private var focusStep = 0
  @Published var blocked = false
  private(set) var restoreOnQuit = false
  @Published var hasPreview = false
  private var lock: Int32 = -1
  private let journal: FileJournal
  private let settings: SettingsFile
  /// Off until loading succeeds, so an invalid file or a second copy never overwrites settings.
  private var savesSettings = false
  var quitting: (() -> Void)?

  deinit {
    if lock >= 0 { close(lock) }
  }

  init(
    folder: URL = URL.applicationSupportDirectory.appendingPathComponent(
      "Spacegaucho Swift Preview", isDirectory: true),
    shortcuts: any ShortcutRegistration = Shortcuts(),
    snapshot: @escaping Snapshot = { try Accessibility($0).evidence },
    connect: @escaping Connect = { try Accessibility($0, restoring: $1) },
    screens: @escaping @MainActor () -> [Display] = { Manager.currentScreens() },
    time: any LoopTime = SystemTime(),
    sources: any ObservationSources = SystemSources(),
    held: @escaping @MainActor () -> Bool = { NSEvent.pressedMouseButtons != 0 },
    locked: @escaping @MainActor () -> Bool = { SessionState.locked() }
  ) {
    self.snapshot = snapshot
    self.connect = connect
    self.screens = screens
    self.time = time
    self.sources = sources
    self.held = held
    self.locked = locked
    self.shortcuts = shortcuts
    journal = FileJournal(directory: folder)
    settings = SettingsFile(directory: folder)
    do {
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      lock = open(folder.appendingPathComponent("session.lock").path, O_CREAT | O_RDWR, 0o600)
      guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw MoveError.pending }
      pending = try journal.load()
      activity.record(
        pending == nil ? "Preview started" : "Preview started with pending restoration")
      if pending != nil { message = "A previous session needs restoration." }
    } catch {
      activity.failure("Open recovery session", error)
      blocked = true
      message = "Cannot open recovery state. Check for a second copy or damaged session."
    }
    if !blocked { loadSettings() }
    refreshApps()
  }

  private func loadSettings() {
    do {
      let saved = try settings.load()
      if let saved {
        axis = saved.axis
        gap = saved.gap
      }
      savesSettings = true
      if saved == nil { saveSettings() }
    } catch {
      activity.record(
        "Load settings — settings.json is invalid or unreadable. Using defaults and leaving it unchanged.",
        isError: true)
    }
  }

  private func saveSettings() {
    guard savesSettings else { return }
    do { try settings.save(SavedSettings(axis: axis, gap: gap)) } catch {
      activity.failure("Save settings", error)
    }
  }

  private func arrange() {
    saveSettings()
    loop?.receive(.command)
  }

  func refreshApps() {
    apps.removeAll()
    for app in NSWorkspace.shared.runningApplications
    where app.activationPolicy == .regular && app != .current {
      if let key = ProcessIdentity(app), let name = app.localizedName { apps[key] = name }
    }
    if let selection, apps[selection] == nil { self.selection = nil }
  }

  private func reset() {
    tracker = WindowTracker()
    layout = Layout()
    chosen = []
    confirmed = false
    includeNew = false
    displays = []
    hasPreview = false
    message = "Preview to inspect the current layout."
  }

  private static func currentScreens() -> [Display] {
    let top = NSScreen.screens.first?.frame.maxY ?? 0
    return NSScreen.screens.compactMap { screen in
      guard
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
      else { return nil }
      var area = screen.visibleFrame
      area.origin.y = top - area.maxY
      return Display(id: number.uint32Value, area: area)
    }
  }

  var plan: [Placement] {
    layout.plan(
      tracker.slots.filter { chosen.contains($0.id) }, displays: displays, axis: axis, gap: gap)
  }

  @discardableResult
  func preview() -> Task<Void, Never>? {
    guard !busy, pending == nil, !blocked else { return nil }
    confirmed = false
    includeNew = false
    chosen = []
    hasPreview = false
    let process = selection
    let target = process.flatMap { apps[$0] }
    let read = snapshot
    activity.record(process == nil ? "Simulation requested" : "Preview requested")
    busy = true
    return Task {
      defer { finish() }
      do {
        let evidence = try await worker.run { () -> Evidence in
          if let process {
            return try read(process)
          }
          return .complete(
            windows: (1...3).map {
              WindowSample(
                id: UInt32($0), frame: CGRect(x: 40 * $0, y: 60, width: 500, height: 400))
            }, focused: 1, allowsTabReplacement: true)
        }
        let key = process ?? ProcessIdentity(pid: 0, launchedAt: 0)
        displays = screens()
        _ = try tracker.observe(
          cycle: tracker.revision + 1,
          applications: [(key, evidence)])
        layout.update(tracker.slots, displays: displays, focused: evidence.focused)
        hasPreview = true
        activity.record(
          ([
            "Snapshot complete", "\(evidence.windows.count) eligible windows",
            "\(displays.count) displays",
          ] + Self.count(evidence.excluded.values)).joined(separator: " · "))
        if process == nil { chosen = Set(tracker.slots.map(\.id)) }
        message =
          process == nil
          ? "Simulation only. Select an app to manage real windows."
          : (evidence.windows.isEmpty
            ? (evidence == .hidden
              ? "The app is hidden. Show it, then preview again." : "No eligible windows found.")
            : "Select only disposable windows. Coordinates are in points.")
      } catch let error as AccessError where error.isPermissionLoss {
        activity.failure("Preview", target: target, error)
        message = "Allow Accessibility in System Settings, then preview again."
      } catch {
        activity.failure("Preview", target: target, error)
        message = "Could not get a complete snapshot. Open Log for details."
      }
    }
  }

  /// How many windows each reason excludes, such as "2 minimized". Safe to log.
  private static func count(_ reasons: some Sequence<Exclusion>) -> [String] {
    Exclusion.allCases.compactMap { reason in
      let number = reasons.filter { $0 == reason }.count
      return number == 0 ? nil : "\(number) \(reason.rawValue)"
    }
  }

  func tile() {
    let targets = plan
    guard let process = selection, hasPreview, confirmed, !busy, !blocked, pending == nil,
      !targets.isEmpty, targets.count == chosen.count
    else { return }
    guard displays == screens(),
      targets.allSatisfy({ item in displays.contains { $0.area.intersects(item.window.frame) } })
    else {
      activity.record("Tile cancelled — display or window geometry changed", isError: true)
      message = "Displays changed. Preview again."
      confirmed = false
      return
    }
    let target = apps[process]
    activity.record("Tile once · \(targets.count) windows")
    busy = true
    restoreOnQuit = true
    hasPreview = false
    confirmed = false
    let journal = journal
    let connect = connect
    Task {
      defer { finish() }
      do {
        try await worker.run {
          let backend = try connect(process, false)
          try Moves.apply(targets, process: process, backend: backend, journal: journal)
        }
        activity.record("Tile once completed")
        message = "Tiled. Restore before changing the layout."
      } catch {
        activity.failure("Tile once", target: target, error)
        message = "Could not tile all windows. Preview again or try a different size."
      }
      reload()
      if pending == nil { chosen = [] }
    }
  }

  private func reload() {
    do { pending = try journal.load() } catch {
      activity.failure("Reload recovery session", error)
      blocked = true
      message = "Cannot read recovery state. No further changes will be made."
    }
  }

  private func finish() {
    busy = false
    let done = quitting
    quitting = nil
    done?()
  }

  func restore(reason: String = "") {
    guard let session = pending, !busy, !blocked, restoreOnQuit || confirmed else { return }
    let journal = journal
    let connect = connect
    restoreOnQuit = true
    let screens = screens()
    let target = apps[session.process]
    activity.record("Restore requested · \(session.originals.count) windows")
    busy = true
    Task {
      defer { finish() }
      do {
        try await worker.run {
          guard
            session.originals.allSatisfy({ sample in
              screens.contains { $0.area.intersects(sample.frame) }
            })
          else { throw MoveError.invalid }
          let backend = try connect(session.process, true)
          try Moves.restore(session, backend: backend, journal: journal)
        }
        activity.record("Original frames restored")
        message =
          reason.isEmpty ? "Original frames restored." : reason + " Original frames restored."
      } catch MoveError.excluded {
        activity.failure("Restore", target: target, MoveError.excluded)
        message =
          "Some windows are minimized, hidden or in fullscreen and were left alone. Their frames are saved. Show them, then restore."
      } catch let error as AccessError where error.isPermissionLoss {
        activity.failure("Restore", target: target, error)
        message =
          "Accessibility access is off. Original frames are saved. Allow access in System Settings, then restore."
      } catch {
        activity.failure("Restore", target: target, error)
        message =
          "Restoration incomplete. Reconnect displays, show minimized, hidden and fullscreen windows, then retry."
      }
      reload()
      chosen = []
      confirmed = false
    }
  }

  func clearExited() {
    guard let pending, !busy, !blocked else { return }
    if let running = NSRunningApplication(processIdentifier: pending.process.pid) {
      guard let identity = ProcessIdentity(running), identity != pending.process else {
        message = "The original app is still running. Restore its windows first."
        return
      }
    } else {
      guard kill(pending.process.pid, 0) == -1 && errno == ESRCH else {
        message = "Could not confirm that the app exited."
        return
      }
    }
    do {
      try journal.save(nil)
      self.pending = nil
      activity.record("Cleared recovery for an exited process")
      message = "The original app exited. Its session was cleared."
      reset()
      refreshApps()
    } catch {
      activity.failure("Clear recovery", error)
      message = "Could not clear the session."
    }
  }
}

extension Manager {
  var canStart: Bool {
    let eligible = Set(tracker.slots.filter { $0.binding != nil }.map(\.id))
    return selection != nil && !busy && !blocked && pending == nil && hasPreview && confirmed
      && includeNew && !eligible.isEmpty && eligible == chosen && plan.count == eligible.count
  }

  func startAutomatic() {
    guard canStart, let process = selection else { return }
    guard shortcuts.start({ [weak self] in self?.handle($0) }) else {
      activity.record(
        shortcuts.failureDetail ?? "Global shortcut registration failed", isError: true)
      message = "A global shortcut is unavailable. Automatic tiling did not start."
      return
    }
    automatic = true
    busy = true
    restoreOnQuit = true
    confirmed = false
    includeNew = false
    focusStep = 0
    message = "Automatic tiling is on."
    activity.record(message)
    loop = ObservationLoop(
      engine: Automatic(process: process, tracker: tracker, layout: layout),
      journal: journal, connect: connect, worker: worker, time: time, sources: sources,
      screens: screens, held: held, locked: locked,
      request: { [weak self] in
        guard let self else { return nil }
        defer { focusStep = 0 }
        return .init(axis: axis, gap: gap, direction: focusStep)
      },
      report: { [weak self] in self?.handle($0, for: process) })
  }

  func handle(_ command: Shortcut) {
    guard automatic else { return }
    activity.record("Shortcut · \(command)")
    switch command {
    case .previous, .next:
      focusStep += command == .next ? 1 : -1
      loop?.receive(.command)
    case .flip: axis = axis == .columns ? .rows : .columns
    case .increase: gap = min(SavedSettings.gaps.upperBound, gap + 2)
    case .decrease: gap = max(SavedSettings.gaps.lowerBound, gap - 2)
    case .stop: stopAutomatic()
    }
  }

  func stopAutomatic() {
    guard automatic else { return }
    shortcuts.stop()
    loop?.stop()
    message = "Stopping automatic tiling…"
  }

  private func handle(_ report: ObservationLoop.Report, for process: ProcessIdentity) {
    let target = apps[process]
    switch report {
    case .update(let update):
      let plan = update.engine.plan
      if update.changed {
        activity.record(
          "Reflow · \(plan.count) windows · \(update.request.axis.rawValue) · gap \(Int(update.request.gap)) pt"
        )
      }
      if let failure = update.focusFailure {
        activity.failure("Focus", target: target, failure)
      } else if update.request.direction != 0,
        let app = NSRunningApplication(processIdentifier: process.pid),
        ProcessIdentity(app) == process
      {
        app.activate(options: [])
      }
      let aside = Self.count(update.engine.tracker.slots.compactMap(\.exclusion))
      if aside != Self.count(tracker.slots.compactMap(\.exclusion)) {
        activity.record(
          aside.isEmpty
            ? "No managed windows set aside" : "Set aside · " + aside.joined(separator: " · "))
      }
      tracker = update.engine.tracker
      layout = update.engine.layout
      chosen = Set(tracker.slots.map(\.id))
      displays = update.displays
      message = "Automatic tiling · \(plan.count) windows"
    case .retry(let attempt, let error, let request):
      focusStep += request.direction
      activity.failure(
        "Automatic snapshot \(attempt)/\(ObservationSchedule.attempts)", target: target, error)
      message = "Waiting for a complete window snapshot…"
    case .failure(let error): activity.failure("Automatic tiling", target: target, error)
    case .polling:
      activity.record("Some window notifications are unavailable. Checking for changes more often.")
    case .ended(let end): endAutomatic(end)
    }
  }

  private func endAutomatic(_ end: ObservationLoop.End) {
    let reason =
      switch end {
      case .stopped: "Automatic tiling stopped."
      case .incomplete: "Automatic tiling stopped after repeated incomplete reads."
      case .exited: "The selected app exited."
      case .denied: "Automatic tiling stopped because Accessibility access was lost."
      case .failed:
        "Automatic tiling stopped. Check Accessibility and window size constraints."
      }
    shortcuts.stop()
    loop = nil
    automatic = false
    hasPreview = false
    chosen = []
    reload()
    activity.record(reason)
    message = reason
    if pending != nil && !blocked && quitting == nil {
      busy = false
      restore(reason: reason)
    } else {
      finish()
    }
  }
}
