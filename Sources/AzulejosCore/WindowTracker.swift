import CoreGraphics

public struct ProcessIdentity: Codable, Hashable, Sendable {
  public let pid: Int32
  public let launchedAt: UInt64

  public init(pid: Int32, launchedAt: UInt64) {
    self.pid = pid
    self.launchedAt = launchedAt
  }
}

public struct WindowSample: Codable, Equatable, Sendable {
  public let id: UInt32
  public let frame: CGRect

  /// Only recovery samples carry this. Older journals omit it.
  var awaitingWrite: Bool?
  var pendingTarget: CGRect?
  var pendingSource: CGRect?
  /// Where the window was when one of ours put it there or first looked. If the window closes while
  /// nothing is tiled, this tells whether another one is its next tab.
  var place: CGRect?

  /// AX can round or constrain a requested size. The old tile and the
  /// original, as close as a restore gets to it, cannot establish delivery.
  func stillWaiting(at current: CGRect, on displays: [Display]) -> Bool {
    guard pendingTarget != nil || awaitingWrite == true else { return false }
    let isRestored = Moves.isRestored(current, to: frame, on: displays)
    guard let target = pendingTarget else { return isRestored }
    if current == target { return false }
    guard let source = pendingSource else { return true }
    return current == source || isRestored
  }

  /// The write that could still arrive has done so, or none is under way.
  mutating func clearMarker() {
    awaitingWrite = nil
    pendingTarget = nil
    pendingSource = nil
  }

  /// The entry of the next tab. A write that is under way goes to the window before. It moves the
  /// whole group if that one is a tab in the background now, and nothing if it has closed.
  func rebound(to id: UInt32, hasClosed: Bool) -> Self {
    var copy = WindowSample(id: id, frame: frame)
    copy.place = place
    guard !hasClosed else { return copy }
    copy.awaitingWrite = awaitingWrite
    copy.pendingTarget = pendingTarget
    copy.pendingSource = pendingSource
    return copy
  }

  public init(id: UInt32, frame: CGRect) {
    self.id = id
    self.frame = frame
  }
}

/// Where the window server says a window is.
public struct WindowSpace: Equatable, Sendable {
  /// Nil for a Space that is no desktop, such as that of a fullscreen window.
  public let id: UInt64?
  /// Whether a display showed that Space during the read.
  public let isShown: Bool

  public init(id: UInt64?, isShown: Bool) {
    self.id = id
    self.isShown = isShown
  }
}

/// A window as the window server has it, whether or not its app lists it.
public struct Surface: Equatable, Sendable {
  public let frame: CGRect
  public let isOnScreen: Bool
  /// The window server says that it is on no Space at all, like most windows that closed and tabs in
  /// the background. False if it does not say.
  public let isOnNoSpace: Bool

  public init(frame: CGRect, isOnScreen: Bool, isOnNoSpace: Bool = false) {
    self.frame = frame
    self.isOnScreen = isOnScreen
    self.isOnNoSpace = isOnNoSpace
  }
}

/// What one read established about a process.
public enum Evidence: Equatable, Sendable {
  case terminated
  /// Something could not be read. This proves nothing about any window.
  case incomplete
  /// The whole app is hidden. Its windows are set aside whether or not it still lists them.
  case hidden
  /// Every window the app listed. `windows` are eligible. `excluded` are present but not tiled.
  /// `existing` are those the window server still knows, including windows on other Spaces, native
  /// tabs in the background and closed windows the app keeps, so it never proves a window is open.
  /// `spaces` has those that are on a Space. Tabs in the background and most closed windows are not.
  /// `surfaces` are the existing ones at the normal level, or nil if that is not known.
  case complete(
    windows: [WindowSample], excluded: [UInt32: Exclusion] = [:], existing: Set<UInt32> = [],
    spaces: [UInt32: WindowSpace] = [:], focused: UInt32?, allowsTabReplacement: Bool,
    surfaces: [UInt32: Surface]? = nil)

  public var windows: [WindowSample] {
    if case .complete(let windows, _, _, _, _, _, _) = self { windows } else { [] }
  }

  public var excluded: [UInt32: Exclusion] {
    if case .complete(_, let excluded, _, _, _, _, _) = self { excluded } else { [:] }
  }

  /// The same without some eligible windows. They are left alone like a panel, and are not closed.
  func leaving(_ ids: Set<UInt32>) -> Evidence {
    guard
      case .complete(
        let windows, var excluded, let existing, let spaces, let focused, let allowsTabs,
        let surfaces) = self
    else { return self }
    for window in windows where ids.contains(window.id) { excluded[window.id] = .auxiliary }
    return .complete(
      windows: windows.filter { !ids.contains($0.id) }, excluded: excluded, existing: existing,
      spaces: spaces, focused: focused, allowsTabReplacement: allowsTabs, surfaces: surfaces)
  }

  /// Where a window is, also one that is excluded or on another Space.
  func frame(of id: UInt32) -> CGRect? {
    guard case .complete(let windows, _, _, _, _, _, let surfaces) = self else { return nil }
    return windows.first { $0.id == id }?.frame ?? surfaces?[id]?.frame
  }

  /// The same with windows that cannot be resized as eligible ones. Only for an app whose windows
  /// float, since they cannot be tiled.
  func admitting(_ fixed: [UInt32: CGRect]) -> Evidence {
    guard !fixed.isEmpty,
      case .complete(
        let windows, var excluded, let existing, let spaces, let focused, let allowsTabs,
        let surfaces) = self
    else { return self }
    let admitted = fixed.filter { excluded[$0.key] == .fixed }
    for id in admitted.keys { excluded[id] = nil }
    return .complete(
      windows: windows
        + admitted.sorted { $0.key < $1.key }.map { WindowSample(id: $0.key, frame: $0.value) },
      excluded: excluded, existing: existing, spaces: spaces, focused: focused,
      allowsTabReplacement: allowsTabs, surfaces: surfaces)
  }

  public var focused: UInt32? {
    if case .complete(_, _, _, _, let focused, _, _) = self { focused } else { nil }
  }
}

public struct Slot: Identifiable, Equatable, Sendable {
  public let id: Int
  public let process: ProcessIdentity
  /// Where the window was when it was last eligible, or where it was put since.
  public fileprivate(set) var lastSeen: WindowSample
  /// Why the window was last not eligible. The slot keeps its identity, order and home meanwhile.
  public fileprivate(set) var exclusion: Exclusion?
  /// The desktop its window was last known to be on. Nil if macOS does not say.
  public fileprivate(set) var space: UInt64?
  /// Whether the latest complete read listed the window.
  fileprivate var listed = true
  fileprivate var misses = 0
  /// When the latest counted miss was read.
  fileprivate var missedAt: Duration?
  /// Since when the window server does not show the window either.
  fileprivate var goneAt: Duration?
  /// The window server still shows it, as while a closed window fades out.
  fileprivate var isShown = false
  /// The end of the first read that no longer listed the window, if nothing explains why.
  fileprivate(set) var unlistedAt: Duration?
  /// That was only a moment ago, and nothing tells yet whether it closed.
  fileprivate var isLingering = false

  /// A missing or excluded slot keeps its place but has no target for native writes.
  public var binding: WindowSample? { listed && exclusion == nil ? lastSeen : nil }

  /// Whether the layout reserves space for this slot.
  public var keepsTile: Bool { exclusion?.freesTile != true }

  /// The window is missing and may have closed. More reads decide.
  public var isSettling: Bool { misses > 0 }

  /// It has probably just closed, and a read in a moment can confirm that.
  fileprivate var isClosing: Bool {
    isLingering || isSettling && (goneAt != nil || isShown && misses == 1)
  }

  /// Measured from the end of one read to the start of the next, so slow reads never count early.
  fileprivate mutating func miss(during read: ClosedRange<Duration>?) {
    if misses > 0, let read, let missedAt,
      read.lowerBound - missedAt < WindowTracker.settleSpacing
    {
      return
    }
    misses += 1
    missedAt = read?.upperBound
  }

  /// The app lists no window at all, and this one still exists. It may be on its way out, so it is
  /// looked at again soon, but not for long.
  fileprivate mutating func linger(during read: ClosedRange<Duration>?) {
    let since = unlistedAt ?? read?.upperBound
    setAside(exclusion, listed: false)
    guard let since, let read else { return }
    unlistedAt = since
    isLingering = read.upperBound - since < WindowTracker.lingering
  }

  fileprivate mutating func found(_ sample: WindowSample) {
    lastSeen = sample
    exclusion = nil
    listed = true
    misses = 0
    goneAt = nil
    (unlistedAt, isLingering) = (nil, false)
  }

  /// Present without proof of closure, so nothing counts toward retirement.
  fileprivate mutating func setAside(_ reason: Exclusion?, listed: Bool) {
    exclusion = reason
    self.listed = listed
    misses = 0
    goneAt = nil
    (unlistedAt, isLingering) = (nil, false)
  }

  /// Returns whether the window has been gone long enough. A tab that leaves can go a moment before
  /// the next one comes, so with another tab in its place it takes longer.
  fileprivate mutating func gone(
    _ surfaces: [UInt32: Surface]?, hasTab: Bool, during read: ClosedRange<Duration>?
  ) -> Bool {
    isShown = surfaces?[lastSeen.id]?.isOnScreen == true
    guard surfaces != nil, !isShown, let read else {
      goneAt = nil
      return false
    }
    let since = goneAt ?? read.upperBound
    goneAt = since
    return read.lowerBound - since
      >= (hasTab ? WindowTracker.tabSpacing : WindowTracker.closeSpacing)
  }
}

public enum Change: Equatable, Sendable {
  case inserted(slot: Int, window: UInt32)
  case replaced(slot: Int, previous: UInt32, current: UInt32)
  case removed(slot: Int)
}

public struct WindowTracker: Sendable {
  public private(set) var slots: [Slot] = []
  public private(set) var revision: UInt64 = 0
  private var nextID: Int
  /// New windows found exactly on a managed one, and when. During a tab change an app can list both
  /// tabs for a moment, so these wait one interval to see whether the managed one leaves.
  private var arrivals: [ProcessIdentity: [UInt32: Duration]] = [:]
  /// The slot that had focus in each app at its latest complete read that named one, or was raised
  /// since. The slot can be gone.
  private var focus: [ProcessIdentity: Int] = [:]
  /// Apps whose latest such read named a window without a slot, such as a dialog or one that has just
  /// opened. Then `focus` is about the window before.
  private var focusElsewhere: Set<ProcessIdentity> = []
  private let tolerance: CGFloat
  private let settleCycles = 3
  /// Misses closer together than this count once, so frequent reads cannot shorten the settle period.
  public static let settleSpacing = Duration.milliseconds(400)

  /// Two looks this far apart confirm that a window closed which the window server does not show.
  public static let closeSpacing = Duration.milliseconds(75)
  /// The same while another tab may be about to take its place.
  static let tabSpacing = Duration.milliseconds(300)
  /// How long the last window of an app is watched closely if it exists but is not listed. A closed
  /// one needs a moment to leave the screen, and nothing else would ask for a read then.
  static let lingering = Duration.seconds(1)

  /// Slots get numbers after `last`, which saved places may have used.
  public init(frameTolerance: CGFloat = 2, after last: Int = 0) {
    precondition(frameTolerance.isFinite && frameTolerance >= 0)
    tolerance = frameTolerance
    nextID = last + 1
  }

  /// Whether another read of an app soon can decide something.
  public func isSettling(_ process: ProcessIdentity) -> Bool {
    arrivals[process] != nil
      || slots.contains { $0.process == process && ($0.isSettling || $0.isLingering) }
  }

  /// Whether that should be very soon, because a window seems to have closed.
  public func isClosing(_ process: ProcessIdentity) -> Bool {
    slots.contains { $0.process == process && $0.isClosing }
  }

  /// Whether an app no longer lists a window, and nothing explains why.
  public func isMissingWindows(of process: ProcessIdentity) -> Bool {
    slots.contains { $0.process == process && $0.unlistedAt != nil }
  }

  /// The window of an app that had focus last, also if only a discarded pass saw that.
  func focused(of process: ProcessIdentity) -> Int? {
    slots.first { $0.id == focus[process] && $0.process == process }?.id
  }

  /// Whether focus was last seen in a window of the app that has no slot.
  func hasFocusElsewhere(_ process: ProcessIdentity) -> Bool { focusElsewhere.contains(process) }

  /// One of ours raised it, or a read named it.
  mutating func focus(on slot: Int, of process: ProcessIdentity) {
    focus[process] = slot
    focusElsewhere.remove(process)
  }

  /// A confirmed write changed a window's frame. The next tab of that window appears there.
  mutating func moved(_ window: UInt32, of process: ProcessIdentity, to frame: CGRect) {
    for index in slots.indices
    where slots[index].process == process && slots[index].lastSeen.id == window {
      slots[index].lastSeen = WindowSample(id: window, frame: frame)
    }
  }

  /// The app exited or is no longer managed.
  mutating func forget(_ process: ProcessIdentity) {
    slots.removeAll { $0.process == process }
    arrivals[process] = nil
    focus[process] = nil
    focusElsewhere.remove(process)
  }

  /// Give up the slots of windows that must not be managed.
  mutating func forget(_ windows: Set<UInt32>, of process: ProcessIdentity) {
    slots.removeAll { $0.process == process && windows.contains($0.lastSeen.id) }
  }

  /// Resume unresolved identities only when a fresh complete read can reconcile them.
  mutating func resume(_ saved: [Slot]) {
    for var slot in saved where !slots.contains(where: { $0.id == slot.id }) {
      slot.setAside(nil, listed: false)
      slots.append(slot)
    }
  }

  /// Give every missing slot a full settle period from `now`, for example after the Mac wakes.
  public mutating func restartSettling(at now: Duration) {
    for index in slots.indices where slots[index].isSettling {
      slots[index].misses = 1
      slots[index].missedAt = now
      slots[index].goneAt = nil
    }
    for index in slots.indices where slots[index].unlistedAt != nil {
      slots[index].unlistedAt = now
    }
    arrivals = arrivals.mapValues { $0.mapValues { _ in now } }
  }

  /// Take over the identities found by a pass that was discarded after it may have changed windows
  /// or the journal. Its misses prove nothing, so missing slots settle again from `now`.
  mutating func carry(_ stale: WindowTracker, at now: Duration) {
    let retired = slots.filter { slot in !stale.slots.contains { $0.id == slot.id } }
    slots = (stale.slots + retired).sorted { $0.id < $1.id }
    nextID = stale.nextID
    arrivals = stale.arrivals
    focus = stale.focus
    focusElsewhere = stale.focusElsewhere
    restartSettling(at: now)
  }

  /// Observations arrive in discovery order. Reject stale cycles and malformed batches atomically.
  /// Pass the time the read took as `during`. Without it every complete miss counts.
  public mutating func observe(
    cycle: UInt64, applications: [(ProcessIdentity, Evidence)],
    during read: ClosedRange<Duration>? = nil
  ) throws
    -> [Change]
  {
    guard cycle > revision else { throw ObservationError.staleCycle }
    var seen = Set<ProcessIdentity>()
    var next = self
    var changes: [Change] = []
    for (process, evidence) in applications {
      guard seen.insert(process).inserted else { throw ObservationError.duplicateProcess }
      if case .terminated = evidence {
        next.arrivals[process] = nil
        next.focus[process] = nil
        next.focusElsewhere.remove(process)
        changes += next.slots.filter { $0.process == process }.map { .removed(slot: $0.id) }
        next.slots.removeAll { $0.process == process }
        continue
      }
      if case .hidden = evidence {
        for index in next.slots.indices where next.slots[index].process == process {
          // A slot that was already missing, for example during a tab change, settles afterwards.
          if next.slots[index].isSettling {
            next.slots[index].exclusion = .hidden
          } else {
            next.slots[index].setAside(.hidden, listed: false)
          }
        }
        continue
      }
      guard
        case .complete(
          let windows, let excluded, let existing, let spaces, let focused, let allowsTabs,
          let surfaces) = evidence
      else { continue }
      let ids = Set(windows.map(\.id))
      guard ids.count == windows.count, ids.isDisjoint(with: excluded.keys) else {
        throw ObservationError.duplicateWindow
      }
      changes += next.reconcile(
        process, windows, excluded: excluded, existing: existing, spaces: spaces,
        focused: allowsTabs ? focused : nil, surfaces: surfaces, during: read)
      if let focused {
        let slot = next.slots.first { $0.process == process && $0.binding?.id == focused }
        if let slot {
          next.focus(on: slot.id, of: process)
        } else {
          next.focusElsewhere.insert(process)
        }
      }
    }
    next.revision = cycle
    self = next
    return changes
  }

  private mutating func reconcile(
    _ process: ProcessIdentity, _ windows: [WindowSample], excluded: [UInt32: Exclusion],
    existing: Set<UInt32>, spaces: [UInt32: WindowSpace], focused: UInt32?,
    surfaces: [UInt32: Surface]?, during read: ClosedRange<Duration>?
  ) -> [Change] {
    // Accessibility lists only the Spaces on screen. If macOS does not say where a window is and no
    // eligible one is listed, those that still exist may be on another Space.
    let elsewhere = windows.isEmpty
    /// It exists, but is on no Space and not on screen, so it is not on another Space either. A tab
    /// that took its place may be listed and not be ready yet.
    func hasLeft(_ slot: Slot) -> Bool {
      guard let surface = surfaces?[slot.lastSeen.id] else { return false }
      return surface.isOnNoSpace && !surface.isOnScreen
        && !excluded.keys.contains { id in
          surfaces?[id].map { matches($0.frame, slot.lastSeen.frame) } ?? true
        }
    }
    var available = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
    var missing: [Int] = []
    var gone: Set<Int> = []
    let known = Set(slots.filter { $0.process == process }.map(\.lastSeen.id))
    for index in slots.indices where slots[index].process == process {
      let id = slots[index].lastSeen.id
      slots[index].space = spaces[id]?.id ?? slots[index].space
      if let sample = available.removeValue(forKey: id) {
        slots[index].found(sample)
      } else if let reason = excluded[id] {
        slots[index].setAside(reason, listed: true)
      } else if spaces[id]?.isShown == false {
        let reason = slots[index].keepsTile ? .elsewhere : slots[index].exclusion
        slots[index].setAside(reason, listed: false)
      } else if existing.contains(id), !slots[index].keepsTile,
        elsewhere || !slots[index].isSettling
      {
        slots[index].setAside(slots[index].exclusion, listed: false)
      } else if existing.contains(id), elsewhere, !hasLeft(slots[index]) {
        slots[index].linger(during: read)
      } else {
        slots[index].listed = false
        slots[index].isLingering = false
        slots[index].unlistedAt = slots[index].unlistedAt ?? read?.upperBound
        slots[index].miss(during: read)
        missing.append(index)
        let corner = slots[index].lastSeen.frame.origin
        let hasTab =
          surfaces?.contains { other, surface in
            !surface.isOnScreen && !known.contains(other)
              && abs(surface.frame.minX - corner.x) <= tolerance
              && abs(surface.frame.minY - corner.y) <= tolerance
          } ?? false
        // Without another window as evidence that the list works, one that still exists always gets the
        // longer time, and four misses if a tab can take its place.
        let isLast = elsewhere && existing.contains(id)
        if slots[index].gone(surfaces, hasTab: hasTab || isLast, during: read), !(isLast && hasTab)
        {
          gone.insert(index)
        }
      }
    }

    if missing.count == 1, let index = missing.first, !slots[index].isShown, available.count == 1,
      let candidate = available.values.first, candidate.id == focused,
      matches(slots[index].lastSeen.frame, candidate.frame)
    {
      let previous = slots[index].lastSeen.id
      slots[index].found(candidate)
      slots[index].space = spaces[candidate.id]?.id ?? slots[index].space
      arrivals[process] = nil
      return [.replaced(slot: slots[index].id, previous: previous, current: candidate.id)]
    }

    // Count complete misses, never elapsed cycle numbers or timeouts.
    let expired = missing.filter { slots[$0].misses > settleCycles || gone.contains($0) }
    var changes = expired.map { Change.removed(slot: slots[$0].id) }
    for index in expired.reversed() { slots.remove(at: index) }
    guard missing.count == expired.count else { return changes }

    let managed = slots.filter { $0.process == process }.compactMap(\.binding)
    var waiting = (arrivals[process] ?? [:]).filter { available[$0.key] != nil }
    defer { arrivals[process] = waiting.isEmpty ? nil : waiting }
    for window in windows where available[window.id] != nil {
      if let read, managed.contains(where: { matches($0.frame, window.frame) }) {
        let since = waiting[window.id] ?? read.upperBound
        waiting[window.id] = since
        if read.lowerBound - since < Self.settleSpacing { continue }
      }
      waiting[window.id] = nil
      slots.append(
        Slot(id: nextID, process: process, lastSeen: window, space: spaces[window.id]?.id))
      changes.append(.inserted(slot: nextID, window: window.id))
      nextID += 1
    }
    return changes
  }

  func matches(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
      && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
  }
}

public enum ObservationError: Error, CustomStringConvertible {
  case staleCycle, duplicateProcess, duplicateWindow

  public var description: String {
    switch self {
    case .staleCycle: "An older reading arrived after a newer one and was ignored"
    case .duplicateProcess: "One app was read twice in the same pass"
    case .duplicateWindow: "Two apps or two entries reported the same window"
    }
  }
}
