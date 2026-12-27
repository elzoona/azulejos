import CoreGraphics

/// An error that can say that no app can be managed any longer, such as lost permission.
public protocol SessionError: Error {
  var endsSession: Bool { get }
}

/// The recovery record could not be read or saved. Nothing may be moved without it.
public struct JournalError: Error {
  public let underlying: any Error
}

/// The automatic session of any number of processes, and what one pass of it does.
///
/// Each process is read, written and undone on its own. One that fails keeps its slots and tiles
/// and does not stop the others.
public struct Automatic: Sendable {
  public struct Request: Sendable {
    public var displays: [Display]
    public var settings: LayoutSettings
    /// Every process to manage, in the order in which new ones get their tiles.
    public var apps: [ProcessIdentity]
    /// Those of them that are due for a read. Others are read only if they have to be written.
    public var reads: Set<ProcessIdentity>
    /// Failed a moment ago. They are not even read when they should be written.
    public var resting: Set<ProcessIdentity>
    /// Processes that certainly exited.
    public var exited: Set<ProcessIdentity>
    /// No longer to be managed, and still running.
    public var released: Set<ProcessIdentity>
    /// The app that has the keyboard.
    public var frontmost: ProcessIdentity?
    /// What the user asked for, oldest first.
    public var commands: [CommandQueue.Entry]
    /// When a mouse button was last seen down. None is down while a pass runs.
    public var heldAt: Duration?
    /// Where the pointer was then.
    public var pointer: CGPoint?
    /// Mission Control was open since the last pass that counts.
    public var overview: Bool
    /// By them an app is known when it is launched again. One without has no place to return to.
    public var bundles: [ProcessIdentity: String]
    /// Bundle identifiers in lowercase of apps whose windows float.
    public var floating: Set<String>
    /// The windows on screen of all apps, front to back. The one behind a new window had the focus.
    public var stack: [WindowSample]
    /// When tiling started, as in `ProcessIdentity.launchedAt`.
    public var startedAt: UInt64

    public init(
      displays: [Display], settings: LayoutSettings, apps: [ProcessIdentity],
      reads: Set<ProcessIdentity>? = nil, resting: Set<ProcessIdentity> = [],
      exited: Set<ProcessIdentity> = [], released: Set<ProcessIdentity> = [],
      frontmost: ProcessIdentity? = nil, commands: [CommandQueue.Entry] = [],
      heldAt: Duration? = nil, pointer: CGPoint? = nil, overview: Bool = false,
      bundles: [ProcessIdentity: String] = [:], floating: Set<String> = [],
      stack: [WindowSample] = [],
      startedAt: UInt64 = .max
    ) {
      self.displays = displays
      self.settings = settings
      self.apps = apps
      self.reads = reads ?? Set(apps)
      self.resting = resting
      self.exited = exited
      self.released = released
      self.frontmost = frontmost
      self.commands = commands
      self.heldAt = heldAt
      self.pointer = pointer
      self.overview = overview
      self.bundles = bundles
      self.floating = floating
      self.stack = stack
      self.startedAt = startedAt
    }
  }

  /// What a pass did. It is also filled in when the pass throws.
  public struct Report: Sendable {
    /// Only an accepted pass proves closure. Writes and tab transfers still save immediately.
    fileprivate var retirement: (expected: RecoveryRecord, remaining: RecoveryRecord)?
    public var hasRetirements: Bool { retirement != nil }

    public func commitRetirements(to journal: any Journal) throws {
      guard let retirement else { return }
      try CheckedJournal(base: journal, expected: retirement.expected).save(retirement.remaining)
    }

    /// Processes that were read completely.
    public var read: Set<ProcessIdentity> = []
    /// Windows that opened since the last pass and got a tile or float.
    public var opened: [Opened] = []
    /// Windows that closed, and how long after the first read without them that was certain.
    public var closed: [(process: ProcessIdentity, after: Duration)] = []
    public var wrote: Set<ProcessIdentity> = []
    /// Why a process could not be read or written this time.
    public var failures: [ProcessIdentity: any Error] = [:]
    /// Processes that are no longer managed, because moving their windows failed repeatedly.
    public var setAside: [ProcessIdentity: any Error] = [:]
    /// Windows of released processes that could not be put back yet.
    public var unrestored: [Unrestored] = []
    public var shortened: [Shortened] = []
    /// The process whose window was raised. The host makes that app active.
    public var focused: ProcessIdentity?
    public var focusFailure: (any Error)?
    /// What became of each command. One that is missing was not reached.
    public var outcomes: [UInt64: CommandQueue.Outcome] = [:]
    /// The app that had the keyboard, and the window in front of all others.
    var front: (app: ProcessIdentity?, window: UInt32?)
    /// The window each command was about.
    public var subjects: [UInt64: Int] = [:]
    /// What commands for the display with focus came to, with that display named.
    public var resolved: [UInt64: Command] = [:]
    /// The layouts of displays where a window was dropped so that it changed. They hold after all
    /// commands of the pass.
    public var dropped: [Command] = []

    public init() {}
  }

  public typealias Open =
    (_ process: ProcessIdentity, _ restoring: Bool) throws -> any WindowConnection

  /// Consecutive failed moves of one process before it is set aside.
  public static let strikes = 3
  /// While shortcuts are pressed quickly, Accessibility still names the window before.
  static let focusDelay = Duration.seconds(1)

  public private(set) var tracker = WindowTracker()
  public private(set) var arrangement = Arrangement()
  public private(set) var plan: [Placement] = []
  /// Managed processes, whether or not they can be read at the moment.
  public private(set) var members: Set<ProcessIdentity> = []
  /// Processes whose windows could not be moved. They are left alone until they are released.
  public private(set) var setAside: Set<ProcessIdentity> = []
  /// Released processes with windows that could not be put back. Their exit still matters.
  public private(set) var unrestored: Set<ProcessIdentity> = []
  /// Windows of an earlier session that could not be put back.
  private var takenOver: [ProcessIdentity: [UInt32: LastPlace]] = [:]
  private struct LastPlace {
    /// Empty if it is not known. Several if saved places cannot be told apart.
    var frames: [CGRect]
    /// Those of them that are tiles. Then the size is ours. The user gives a float its size.
    var tiles: [CGRect]
  }
  /// How many windows of each app are left alone, because they may be in one of our frames and no
  /// original is known for them.
  public var leftOut: [ProcessIdentity: Int] { doubts.mapValues(\.windows.count) }
  /// See `leaveOut`.
  private(set) var doubts: [ProcessIdentity: Doubt] = [:]
  struct Doubt {
    /// Where each of them was at the latest read.
    var windows: [UInt32: CGRect] = [:]
    /// The originals of windows that they may have followed. Kept, so that the next start knows of
    /// the doubt too.
    var entries: Set<UInt32> = []
  }
  /// Unrestored slots stay out of the layout until the app rejoins.
  private var releasedSlots: [ProcessIdentity: [Slot]] = [:]
  /// Includes writes from a pass that may still be discarded, before closure retirement.
  public private(set) var durable = RecoveryRecord()
  public var expectedRecord: RecoveryRecord { originals }
  private var displays: [Display] = []
  private var answers = Answers()
  private var failedMoves: [ProcessIdentity: (count: Int, error: any Error)] = [:]
  /// Tiles of recently retired windows, kept while a new window in the same place may be waiting.
  private var vacated: [ProcessIdentity: [UInt32: CGRect]] = [:]
  /// What the window server showed at the last read of each process, to tell windows from tabs.
  private var beside: [ProcessIdentity: Beside] = [:]
  private struct Beside {
    /// Windows on any desktop, without those that may be tabs in the background.
    var open: [UInt32: CGRect] = [:]
    /// The others that report a desktop. Most tabs in the background are on none, but some are.
    var tabs: Set<UInt32> = []
    /// For each of them the others that were open at the same time as windows of their own, and where
    /// it was itself when it was last seen with that one.
    var apart: [UInt32: [UInt32: CGRect]] = [:]
    /// Tabs without an original that came to a desktop where another one just was, with the original of
    /// that. Kept until they are saved, because they cannot always be tiled at once.
    var heirs: [UInt32: WindowSample] = [:]
  }
  /// Where each window was at the end of a pass, or where one of ours put it. A window that is
  /// elsewhere now was changed by someone else.
  private var frames: [Int: CGRect] = [:]
  /// What the user did with the pointer, as far as the latest pass knows.
  private var pointer = Pointer()
  /// The same from a pass that was discarded, which took the only look at it.
  private var missed = Pointer()
  /// Bundle identifiers of managed processes, in lowercase.
  private var bundles: [ProcessIdentity: String] = [:]
  /// The record as of the last pass, and the processes that had exited then.
  private var originals = RecoveryRecord()
  /// Entries without a slot, for example after a failed release. Require two complete misses.
  private var absent: [ProcessIdentity: [UInt32: Duration]] = [:]
  private var exited: Set<ProcessIdentity> = []
  /// Every place as of the last pass, to be saved.
  public private(set) var places = SavedPlaces()

  /// Windows that had no tile yet when they were found, by slot. See `Opening`.
  private var openings: [Int: Opening] = [:]
  /// Windows that each app had out of sight at its last complete read, such as minimized ones.
  /// They are not new when they are shown.
  private var unseen: [ProcessIdentity: Set<UInt32>] = [:]

  struct Pointer: Sendable {
    var gesture: Gesture?
    /// Where the user left floats.
    var floats: [Int: CGRect] = [:]
  }
  /// The window that was raised last, until Accessibility has had time to say so.
  private(set) var raised: (slot: Int, at: Duration)?

  /// Windows get back the places they had when these were saved.
  public init(remembering places: SavedPlaces = SavedPlaces()) {
    self.places = places
    tracker = WindowTracker(after: places.last)
    arrangement = Arrangement(places)
  }

  /// The arrangement of windows that were only read, for a preview. The session can start from it.
  public init(
    previewing evidence: [(ProcessIdentity, Evidence)], updates: Set<UInt32> = [],
    displays: [Display], settings: LayoutSettings, remembering places: SavedPlaces = SavedPlaces(),
    bundles: [ProcessIdentity: String] = [:], floating: Set<String> = []
  ) throws {
    self.init(remembering: places)
    let visible = evidence.map { process, evidence in
      (process, Self.reachable(evidence, displays) { _ in false })
    }
    _ = try tracker.observe(cycle: 1, applications: visible)
    arrangement.updates = Set(
      tracker.slots.filter { updates.contains($0.lastSeen.id) }.map(\.id))
    members = Set(evidence.map(\.0))
    self.displays = displays
    self.bundles = bundles.mapValues { $0.lowercased() }
    arrange(
      Request(
        displays: displays, settings: settings, apps: evidence.map(\.0), floating: floating))
  }

  /// Go on with what an earlier session left to be restored. Every original stays the one that was
  /// saved first. Call it before the first pass.
  ///
  /// `bundles` has the running apps. By them also the saved places tell where the windows were last.
  public mutating func takeOver(_ record: RecoveryRecord, bundles: [ProcessIdentity: String]) {
    originals = record
    durable = record
    // Until an app is managed only its exit matters.
    unrestored = Set(record.sessions.map(\.process))
    for session in record.sessions {
      let app = bundles[session.process]?.lowercased()
      let known = places.windows.filter { $0.app == app }
      for entry in session.originals {
        let own = known.filter { $0.frames.last == entry.frame }
        // The record knows the frames that we gave it, and `places.json` those that the user did.
        let given = [entry.place, entry.pendingSource, entry.pendingTarget].compactMap { $0 }
        let isTile = own.isEmpty || own.contains { $0.float == nil }
        takenOver[session.process, default: [:]][entry.id] = LastPlace(
          frames: own.compactMap(\.frames.first) + given,
          tiles: own.filter { $0.float == nil }.compactMap(\.frames.first) + (isTile ? given : []))
      }
    }
  }

  /// Whether another read of this process soon can decide something.
  public func isSettling(_ process: ProcessIdentity) -> Bool {
    absent[process] != nil || tracker.isSettling(process)
      || tracker.slots.contains { $0.process == process && answers.isUnsettled($0.id) }
  }

  /// Whether that read should be very soon.
  public func isClosing(_ process: ProcessIdentity) -> Bool { tracker.isClosing(process) }

  public mutating func restartSettling(at now: Duration) {
    absent.removeAll()
    tracker.restartSettling(at: now)
  }

  /// Keep what a discarded pass left behind: the windows it identified, where it put them and the
  /// processes it released. Without this a tab change before the next pass would look like a new
  /// window in our own tile. The arrangement stays that of the last complete pass.
  public mutating func carry(_ stale: Automatic, at now: Duration) {
    for process in stale.exited where !stale.members.contains(process) {
      depart(process, at: now)
    }
    absent.removeAll()
    tracker.carry(stale.tracker, at: now)
    for process in Set(tracker.slots.map(\.process)).subtracting(stale.members) {
      tracker.forget(process)
    }
    members = stale.members
    setAside = stale.setAside
    unrestored = stale.unrestored
    releasedSlots = stale.releasedSlots
    takenOver = stale.takenOver
    doubts = stale.doubts
    originals = stale.durable
    durable = stale.durable
    answers = stale.answers
    failedMoves = stale.failedMoves
    vacated = stale.vacated
    beside = stale.beside
    raised = stale.raised
    frames = stale.frames
    missed = stale.pointer
    openings = stale.openings
    unseen = stale.unseen
  }

  private mutating func arrange(_ request: Request, focused: Int? = nil) {
    arrangement.update(
      tracker.slots, displays: request.displays, settings: request.settings,
      focused: focused, overview: request.overview, apps: bundles,
      opened: openings.compactMapValues(\.display), floating: request.floating)
    plan = arrangement.plan(tracker.slots)
  }

  mutating func arrange(_ pass: Pass) {
    arrange(pass.request, focused: pass.wanted ?? pass.focused)
  }

  /// Change the arrangement as the user asked, and plan again if that did anything.
  mutating func edit<Result>(_ change: (inout Arrangement) -> Result) -> Result {
    let result = change(&arrangement)
    plan = arrangement.plan(tracker.slots)
    return result
  }

  /// The place of a window, if its app can be known again.
  private func place(of slot: Slot) -> Departed? {
    guard let app = bundles[slot.process] else { return nil }
    let original = originals[slot.process].first { $0.id == slot.lastSeen.id }?.frame
    // An update window is gone once its app is back.
    guard !arrangement.updates.contains(slot.id) else { return nil }
    return arrangement.place(of: slot, app: app, original: original)
  }

  private mutating func depart(_ process: ProcessIdentity, at now: Duration) {
    arrangement.depart(
      tracker.slots.filter { $0.process == process }.compactMap(place), of: process, at: now)
  }

  private mutating func forget(_ process: ProcessIdentity) {
    tracker.forget(process)
    absent[process] = nil
    releasedSlots[process] = nil
    members.remove(process)
    vacated[process] = nil
    beside[process] = nil
    failedMoves[process] = nil
    unseen[process] = nil
  }

  /// Leave out windows outside every display that are not managed yet. Apps keep helper windows
  /// there, and such a frame could not be restored.
  private static func reachable(
    _ evidence: Evidence, _ displays: [Display], isManaged: (WindowSample) -> Bool
  ) -> Evidence {
    guard
      case .complete(
        let windows, let excluded, let existing, let spaces, let focused, let allowsTabs,
        let surfaces) = evidence
    else { return evidence }
    return .complete(
      windows: windows.filter { window in
        isManaged(window) || displays.restorationDisplay(for: window.frame) != nil
      }, excluded: excluded, existing: existing, spaces: spaces, focused: focused,
      allowsTabReplacement: allowsTabs, surfaces: surfaces)
  }
}

// MARK: One pass

/// What a pass holds until it ends. Connections never outlive it.
struct Pass {
  /// Layout commands change it as they are carried out.
  var request: Automatic.Request
  let open: Automatic.Open
  let journal: CheckedJournal
  let lease: PassLease
  let time: () -> Duration
  var record: RecoveryRecord
  var retired: [ProcessIdentity: Set<UInt32>] = [:]
  var connections: [ProcessIdentity: (raw: any WindowConnection, leased: LeasedBackend)] = [:]
  /// The focused window of the app that has the keyboard.
  var focused: Int?
  /// The window that commands gave focus to. It is raised once everything is in place.
  var wanted: Int?
  /// Only a direct menu selection requires this exact physical window.
  var selectedWindow: UInt32?
  /// What the reads found since it was last followed: windows that changed after a mouse button was
  /// seen down, and floats that are elsewhere.
  var gestures: [Gesture] = []
  var floats: [Int: CGRect] = [:]
  /// Keys of displays whose layout was changed by a drop.
  var dropped: Set<String> = []

  mutating func save(_ changed: RecoveryRecord) throws {
    guard changed != record else { return }
    try journal.save(changed)
    record = changed
  }
}

/// Tells a failure of the journal from one of an app.
final class CheckedJournal: Journal {
  let base: any Journal
  private(set) var expected: RecoveryRecord
  init(base: any Journal, expected: RecoveryRecord) {
    self.base = base
    self.expected = expected
  }
  func load() throws -> RecoveryRecord {
    let actual: RecoveryRecord
    do { actual = try base.load() } catch { throw JournalError(underlying: error) }
    guard actual == expected else {
      // Rebuild a missing record from the last successful save, then stop for restoration.
      if actual.isEmpty { try persist(expected, replacing: actual) }
      throw MoveError.pending
    }
    return actual
  }
  func save(_ record: RecoveryRecord) throws {
    _ = try load()
    try persist(record)
  }

  private func persist(_ record: RecoveryRecord, replacing prior: RecoveryRecord? = nil) throws {
    do { try base.replace(prior ?? expected, with: record) } catch MoveError.stale {
      throw MoveError.pending
    } catch { throw JournalError(underlying: error) }
    expected = record
  }
}

extension Automatic {
  /// Read, arrange and write once.
  ///
  /// A failure of one process is in the report. An error that is thrown ends the session, except
  /// for `Superseded`: then the pass lost its lease, and this value is meant for `carry`.
  public mutating func run(
    _ request: Request, journal: any Journal, lease: PassLease, time: () -> Duration,
    report: inout Report, open: Open
  ) throws {
    let checked = CheckedJournal(base: journal, expected: originals)
    defer { durable = checked.expected }
    try withoutActuallyEscaping(open) { open in
      try withoutActuallyEscaping(time) { time in
        try run(request, checked, lease, time, &report, open)
      }
    }
  }

  private mutating func run(
    _ request: Request, _ journal: CheckedJournal, _ lease: PassLease,
    _ time: @escaping () -> Duration, _ report: inout Report, _ open: @escaping Open
  ) throws {
    guard !request.displays.isEmpty else { throw MoveError.invalid }
    report.front = (request.frontmost, Self.front(of: request.stack)?.id)
    try lease.check()
    var pass = Pass(
      request: request, open: open, journal: journal, lease: lease, time: time,
      record: try journal.load())
    pointer = Pointer()
    // Those of a pass that was discarded still have no place.
    openings = openings.filter {
      arrangement.homes[$0.key] == nil && arrangement.floats[$0.key] == nil
    }
    if !request.displays.isPlaced(like: displays) { answers.clear() }
    displays = request.displays

    bundles.merge(request.bundles.mapValues { $0.lowercased() }) { _, new in new }
    exited = request.exited
    for process in request.exited {
      depart(process, at: time())
      forget(process)
      setAside.remove(process)
      unrestored.remove(process)
      takenOver[process] = nil
      doubts[process] = nil
      var record = pass.record
      record[process] = []
      try pass.save(record)
    }
    for process in request.released {
      if members.contains(process) { try release(process, &pass, &report) }
      setAside.remove(process)
    }
    let apps = request.apps.filter { !setAside.contains($0) }
    members.formUnion(apps)
    unrestored.subtract(apps)
    do {
      for process in apps where request.reads.contains(process) {
        try read(process, &pass, &report)
      }
    } catch let error as Superseded {
      // By the next pass another window can have the keyboard.
      if pass.focused != nil { holdBack(pass.request.commands[...], pass, &report) }
      throw error
    }
    // A newer look at a window counts more than the one that was discarded.
    pass.floats.merge(missed.floats) { new, _ in new }
    if pass.gestures.isEmpty, let gesture = missed.gesture { pass.gestures = [gesture] }
    missed = Pointer()
    arrangement.expire(
      at: time(), displays: displays, apps: Set(tracker.slots.compactMap { bundles[$0.process] }))
    follow(&pass)
    try carryOut(&pass, &report)
    try write(&pass, &report)
    if let wanted = pass.wanted {
      let known = report.read
      try raise(wanted, &pass, &report)
      // Another app was read for it, which can show changes there.
      if report.read != known { try write(&pass, &report) }
    }
    answers.keep(tracker.slots.map(\.id))
    report.dropped = pass.dropped.sorted().map {
      .displayLayout($0, pass.request.settings.layouts[$0])
    }
    report.opened = tracker.slots.compactMap { slot in
      guard let opening = openings[slot.id],
        arrangement.homes[slot.id] != nil || arrangement.floats[slot.id] != nil,
        let display = arrangement.shownDisplay(of: slot.id)
      else { return nil }
      return Opened(process: slot.process, display: display, opening: opening)
    }
    if let raised, !tracker.slots.contains(where: { $0.id == raised.slot }) { self.raised = nil }
    let seen = tracker.slots.filter { pass.connections[$0.process] != nil && $0.binding != nil }
    frames = frames.filter { slot, _ in tracker.slots.contains { $0.id == slot } }
    for slot in seen { frames[slot.id] = slot.lastSeen.frame }
    originals = pass.record
    for (process, ids) in pass.retired {
      originals[process].removeAll { ids.contains($0.id) }
    }
    if originals != pass.record { report.retirement = (pass.record, originals) }
    bundles = bundles.filter { members.contains($0.key) }
    // While a window has just closed its app may be about to exit, and then its place counts.
    if arrangement.closed.isEmpty {
      places = arrangement.saved(with: tracker.slots.compactMap(place))
    }
  }

  // MARK: Pointer

  /// Whether a window that is not where it was left may have been changed by the user. The button
  /// was down after our last write, so this is no answer of the app to that, and only just now.
  private func isHeld(_ slot: Int, _ pass: Pass, now: Duration) -> Bool {
    // macOS moves windows when the displays change.
    guard let heldAt = pass.request.heldAt, now - heldAt <= Gesture.memory,
      arrangement.isCurrent(pass.request.displays)
    else { return false }
    return answers.writtenAt(slot).map { $0 < heldAt } ?? true
  }

  /// Arrange again after reads, with what the user did to windows in the meantime.
  private mutating func follow(_ pass: inout Pass) {
    var gesture: Gesture?
    if arrangement.isCurrent(pass.request.displays) {
      for (slot, frame) in pass.floats { arrangement.moveFloat(slot, to: frame) }
      pointer.floats.merge(pass.floats) { _, new in new }
      // One window can be dragged at a time. If others changed too, focus tells which it was.
      gesture =
        pass.gestures.count == 1
        ? pass.gestures.first : pass.gestures.first { $0.slot == pass.focused }
      pointer.gesture = gesture ?? pointer.gesture
    } else {
      pointer = Pointer()
    }
    (pass.gestures, pass.floats) = ([], [:])
    arrange(pass)
    guard let gesture else { return }
    apply(gesture)
    // Taking a tile to the top and away from there chooses a layout.
    for display in arrangement.displays {
      let isCovered = pass.request.settings.layout(of: display) == .fullscreen
      guard arrangement.covered.contains(display.id) != isCovered else { continue }
      pass.request.settings.apply(pass.request.settings.resolve(.fullscreen, on: display))
      pass.dropped.insert(display.key)
    }
  }

  /// A dragged edge moves the split there. A tile dropped on another one, or on another display,
  /// goes there. Anything else changes nothing, and the window is put back into its tile.
  private mutating func apply(_ gesture: Gesture) {
    if arrangement.floats[gesture.slot] != nil {
      guard gesture.kind == .moved, let pointer = gesture.pointer else { return }
      _ = edit { $0.snapFloat(gesture.slot, at: pointer, dropped: gesture.after) }
      return
    }
    guard let tile = plan.first(where: { $0.slot == gesture.slot }) else { return }
    _ = edit { arrangement in
      switch gesture.kind {
      case .moved where gesture.pointer.map({ arrangement.snap(gesture.slot, at: $0) }) == true:
        true
      case .moved: arrangement.drop(gesture.slot, at: gesture.after)
      case .resized:
        arrangement.resize(tile.display) {
          $0.resize(gesture.slot, to: gesture.applied(to: tile.target), in: $1)
        }
      }
    }
  }

  /// Where the window that the user drags would go if the button were released now, or nil if it
  /// would stay where it is. `windows` are those on screen, front to back. The answer comes from
  /// carrying out the drop on a copy, so it cannot differ from what a pass does.
  public func landing(
    of windows: [WindowSample], pointer: CGPoint, displays: [Display]
  ) -> CGRect? {
    // While a display shows another Space than in the latest pass, its tiles are not known.
    guard displays == self.displays else { return nil }
    // A window is in front while it is dragged. Others that moved did so on their own.
    let gesture = windows.lazy.compactMap { window -> Gesture? in
      guard let slot = tracker.slots.first(where: { $0.binding?.id == window.id }),
        let place = frames[slot.id]
      else { return nil }
      return Gesture(slot: slot.id, from: place, to: window.frame, pointer: pointer)
    }.first
    guard let gesture, gesture.kind == .moved else { return nil }
    var next = self
    next.arrangement.moveFloat(gesture.slot, to: gesture.after)
    next.apply(gesture)
    let targets = next.plan + next.arrangement.strays(next.tracker.slots)
    return targets.first { $0.slot == gesture.slot }?.target
  }

  /// Rethrow what no process can be managed after. Anything else concerns one process.
  private static func check(_ error: any Error, _ lease: PassLease) throws {
    if error is Superseded || error is JournalError { throw error }
    if (error as? any SessionError)?.endsSession == true { throw error }
    if case MoveError.pending = error { throw error }
    try lease.check()
  }

  // MARK: Reading

  @discardableResult
  mutating func read(
    _ process: ProcessIdentity, _ pass: inout Pass, _ report: inout Report
  ) throws -> Bool {
    guard pass.connections[process] == nil else { return true }
    guard report.failures[process] == nil else { return false }
    do {
      try pass.lease.check()
      let started = pass.time()
      let connection = try pass.open(process, false)
      let ended = max(started, pass.time())
      try pass.lease.check()
      let fixed = connection.fixedSizes
      let evidence =
        bundles[process].map(pass.request.floating.contains) == true
        ? connection.evidence.admitting(fixed) : connection.evidence
      try observe(process, evidence, during: started...ended, &pass, &report)
      let updates = connection.updates
      for slot in tracker.slots
      where slot.process == process && updates.contains(slot.lastSeen.id) {
        arrangement.updates.insert(slot.id)
      }
      // Known also without the rule, which can end while the window floats.
      for slot in tracker.slots where slot.process == process {
        if fixed[slot.lastSeen.id] != nil {
          arrangement.fixed.insert(slot.id)
        } else if slot.binding != nil {
          arrangement.fixed.remove(slot.id)
        }
      }
      pass.connections[process] = (connection, LeasedBackend(connection, lease: pass.lease))
      report.read.insert(process)
      return true
    } catch {
      try Self.check(error, pass.lease)
      report.failures[process] = error
      return false
    }
  }

  /// Take over one read. The record follows at once, so that both always name the same windows.
  private mutating func observe(
    _ process: ProcessIdentity, _ evidence: Evidence, during read: ClosedRange<Duration>,
    _ pass: inout Pass, _ report: inout Report
  ) throws {
    switch evidence {
    case .complete, .hidden: break
    case .incomplete, .terminated: throw MoveError.invalid
    }
    if case .complete = evidence, let slots = releasedSlots.removeValue(forKey: process) {
      tracker.resume(slots)
    }
    let (known, doubt) = succeeded(pass.record[process], of: process, evidence)
    if known != pass.record[process] {
      var record = pass.record
      record[process] = known
      try pass.save(record)
    }
    let evidence = leaveOut(doubt, of: process, evidence, known)
    let before = tracker.slots.filter { $0.process == process }
    let saved = pass.record[process]
    let reachable = Self.reachable(evidence, displays) { window in
      saved.contains { $0.id == window.id }
        || before.contains {
          $0.lastSeen.id == window.id || tracker.matches($0.lastSeen.frame, window.frame)
        }
    }
    let changes = try tracker.observe(
      cycle: tracker.revision + 1, applications: [(process, reachable)], during: read)
    let after = tracker.slots.filter { $0.process == process }
    find(changes, of: process, reachable, &pass, at: read.upperBound)
    for slot in before where !after.contains(where: { $0.id == slot.id }) {
      vacated[process, default: [:]][slot.lastSeen.id] = slot.lastSeen.frame
      report.closed.append((process, read.upperBound - (slot.unlistedAt ?? read.upperBound)))
      if let place = place(of: slot) { arrangement.close(place, of: process, at: read.upperBound) }
    }
    var record = pass.record
    look(at: process, slots: before, reachable, record[process])
    record[process] = originals(
      record[process], of: process, after: changes, from: before, now: after, evidence: reachable)
    if case .complete(let windows, let excluded, let existing, _, _, _, _) = reachable,
      !tracker.isSettling(process)
    {
      // The slot retired after enough reads, and the window server does not know the window
      // either. An app may show a closed window again, so one that still exists keeps its entry.
      let known = existing.union(windows.map(\.id)).union(excluded.keys)
        .union(after.map(\.lastSeen.id))
      let tracked = Set(before.map(\.lastSeen.id))
      var waiting: [UInt32: Duration] = [:]
      for entry in record[process]
      where !known.contains(entry.id) && doubts[process]?.entries.contains(entry.id) != true {
        let since = absent[process]?[entry.id] ?? read.upperBound
        if tracked.contains(entry.id) || read.lowerBound - since >= WindowTracker.settleSpacing {
          pass.retired[process, default: []].insert(entry.id)
        } else {
          waiting[entry.id] = since
        }
      }
      absent[process] = waiting.isEmpty ? nil : waiting
    } else {
      absent[process] = nil
    }
    if !tracker.isSettling(process) { vacated[process] = nil }
    // Files of earlier versions do not have it, nor has the entry of a tab that was never moved.
    for (index, entry) in record[process].enumerated() where entry.place == nil {
      if let frame = reachable.frame(of: entry.id) { record[process][index].place = frame }
    }
    try pass.save(record)

    for slot in after {
      guard let window = slot.binding else { continue }
      if process == pass.request.frontmost, window.id == reachable.focused {
        pass.focused = slot.id
      }
      if let place = frames[slot.id], place != window.frame {
        if arrangement.floats[slot.id] != nil {
          pass.floats[slot.id] = window.frame
        }
        if isHeld(slot.id, pass, now: read.upperBound),
          let gesture = Gesture(
            slot: slot.id, from: place, to: window.frame, pointer: pass.request.pointer)
        {
          pass.gestures.append(gesture)
          continue
        }
        if arrangement.floats[slot.id] != nil { continue }
      }
      // Some apps answer a resize late.
      if let late = answers.saw(slot.id, at: window.frame, now: read.upperBound) {
        _ = arrangement.learn(slot.id, asked: late.target, got: window.frame)
        arrangement.dropLimit(slot.id, below: window.frame.size)
        // One that still grows is slow. One that shrank was corrected by its app.
        if window.frame.width <= late.before.width, window.frame.height <= late.before.height,
          let limit = arrangement.limit(slot.id, asked: late.target, got: window.frame)
        {
          arrangement.learn(slot.id, limit: limit)
        }
      }
    }
  }

  /// Decide where the windows go that this read found.
  private mutating func find(
    _ changes: [Change], of process: ProcessIdentity, _ evidence: Evidence, _ pass: inout Pass,
    at now: Duration
  ) {
    guard case .complete(_, let excluded, _, let spaces, _, _, _) = evidence else { return }
    let inserted = changes.compactMap { change -> Int? in
      if case .inserted(let slot, _) = change { slot } else { nil }
    }
    let slots = tracker.slots.filter { inserted.contains($0.id) }
    // macOS moves windows itself when the displays change.
    if !slots.isEmpty, arrangement.isCurrent(pass.request.displays) {
      let found = Self.openings(
        of: slots.map(\.lastSeen), in: process, unseen: unseen[process], request: pass.request,
        now: now, focus: { focusedDisplay(in: pass.request.stack, behind: $0) })
      for slot in slots { openings[slot.id] = found[slot.lastSeen.id] }
    }
    unseen[process] = Set(excluded.filter(\.value.freesTile).keys)
      .union(spaces.filter { !$0.value.isShown }.keys)
  }

  /// Some apps keep tiny helper windows.
  private static func front(of stack: [WindowSample]) -> WindowSample? {
    stack.first { min($0.frame.width, $0.frame.height) >= 100 }
  }

  /// The display of the window that is in front of all but these. It can belong to an app that is
  /// not managed. A tile counts for the display it is on, also if it reaches beyond that.
  private func focusedDisplay(in stack: [WindowSample], behind new: [UInt32]) -> UInt32? {
    guard let front = Self.front(of: stack.filter { !new.contains($0.id) }) else { return nil }
    if let slot = tracker.slots.first(where: { $0.binding?.id == front.id }),
      let display = arrangement.shownDisplay(of: slot.id)
    {
      return display
    }
    return arrangement.display(at: CGPoint(x: front.frame.midX, y: front.frame.midY))?.id
  }

  /// While nothing was managed, or on a Space that is not shown, a tab can change without a slot that
  /// tells. The window that is there now is where we put the other one, so it gets the original of
  /// that. Otherwise its own frame, which is one of ours, would be saved as one.
  ///
  /// `doubt` has windows that may be in one of our frames, while nothing tells whose original is
  /// theirs.
  private mutating func succeeded(
    _ saved: [WindowSample], of process: ProcessIdentity, _ evidence: Evidence
  ) -> (originals: [WindowSample], doubt: Doubt) {
    guard var places = takenOver[process],
      case .complete(let windows, let excluded, let existing, let spaces, _, _, _) = evidence
    else { return (saved, Doubt()) }
    // One on a desktop is a window of its own. A tab in the background is on none.
    let open = Set(windows.map(\.id)).union(excluded.keys).union(spaces.keys)
    let unsaved = open.subtracting(saved.map(\.id)).subtracting(
      (doubts[process] ?? Doubt()).windows.keys)
    /// The only window in the place of a closed one, with the entry of that.
    var heirs: [UInt32: WindowSample] = [:]
    /// Those of which several are in one place, or one in several, and those that could be anything.
    var contested: Set<UInt32> = []
    var suspected: Set<UInt32> = []
    var entries: Set<UInt32> = []
    // Resolve the whole batch before transferring any original. Matching a size
    // alone cannot distinguish display migration from an unrelated new window.
    for entry in saved {
      if let frame = evidence.frame(of: entry.id), let last = places[entry.id] {
        places[entry.id] = LastPlace(frames: [frame], tiles: last.tiles.isEmpty ? [] : [frame])
      }
      guard !open.contains(entry.id), let last = places[entry.id] else { continue }
      // It was at its original, so whatever is there now is in none of our frames.
      if !last.frames.isEmpty, last.frames.allSatisfy({ tracker.matches($0, entry.frame) }) {
        continue
      }
      let candidates = unsaved.filter { id in
        guard let place = beside[process]?.apart[id]?[entry.id] else { return true }
        // One that has come to its place since can have become its tab, see `look`.
        return evidence.frame(of: id).map { frame in
          !tracker.matches(place, frame) && last.frames.contains { tracker.matches($0, frame) }
        } ?? false
      }
      let matches = candidates.filter { id in
        guard let current = evidence.frame(of: id) else { return false }
        return last.frames.contains { tracker.matches($0, current) }
      }
      guard let id = matches.first else {
        guard !existing.contains(entry.id) else { continue }
        let isInOurSize = candidates.filter { id in
          guard let size = evidence.frame(of: id)?.size else { return false }
          let candidate = CGRect(origin: .zero, size: size)
          return last.tiles.contains {
            !tracker.matches($0, entry.frame)
              && tracker.matches(CGRect(origin: .zero, size: $0.size), candidate)
          }
        }
        let doubtful = last.frames.isEmpty ? candidates : isInOurSize
        if !doubtful.isEmpty {
          suspected.formUnion(doubtful)
          entries.insert(entry.id)
        }
        continue
      }
      // A translated original (a common float placement) can be another
      // window's own frame. It supplies no evidence of a layout resize.
      guard matches.count == 1, heirs[id] == nil, let current = evidence.frame(of: id),
        !tracker.matches(
          CGRect(origin: .zero, size: current.size),
          CGRect(origin: .zero, size: entry.frame.size))
      else {
        contested.formUnion(matches)
        entries.insert(entry.id)
        if let other = heirs[id] { entries.insert(other.id) }
        continue
      }
      heirs[id] = entry
    }
    var result = saved
    for (id, entry) in heirs.sorted(by: { $0.key < $1.key }) where !contested.contains(id) {
      guard let current = evidence.frame(of: id), let last = places[entry.id] else { continue }
      result.append(entry.rebound(to: id, hasClosed: !existing.contains(entry.id)))
      places[id] = LastPlace(frames: [current], tiles: last.tiles.isEmpty ? [] : [current])
    }
    suspected.subtract(heirs.keys)
    var doubt = Doubt()
    for id in contested.union(suspected) { doubt.windows[id] = evidence.frame(of: id) }
    if !doubt.windows.isEmpty { doubt.entries = entries }
    // What is in doubt stays so. Windows that open later are not.
    let ids = Set(result.map(\.id)).subtracting(doubt.entries)
    places = places.filter { ids.contains($0.key) }
    takenOver[process] = places.isEmpty ? nil : places
    return (result, doubt)
  }

  /// The read without the windows that may be in one of our frames. If one of them were tiled, that
  /// frame would be saved as its original.
  private mutating func leaveOut(
    _ found: Doubt, of process: ProcessIdentity, _ evidence: Evidence, _ saved: [WindowSample]
  ) -> Evidence {
    guard case .complete(let windows, let excluded, let existing, let spaces, _, _, _) = evidence
    else { return evidence }
    let old = doubts[process] ?? Doubt()
    var doubt = old
    // The next tab of one of them is where that one was. If that one still is there, it is no tab.
    let known = Set(saved.map(\.id)).union(old.windows.keys)
      .union(tracker.slots.filter { $0.process == process }.map(\.lastSeen.id))
    let listed = Set(windows.map(\.id)).union(excluded.keys)
    for id in listed.union(spaces.keys).subtracting(known) {
      guard let frame = evidence.frame(of: id) else { continue }
      let follows = old.windows.contains { other, place in
        tracker.matches(place, frame)
          && !(listed.contains(other)
            && evidence.frame(of: other).map { tracker.matches(place, $0) } == true)
      }
      if follows { doubt.windows[id] = frame }
    }
    doubt.windows.merge(found.windows) { _, new in new }
    doubt.entries.formUnion(found.entries)
    doubt.windows = doubt.windows.filter { existing.contains($0.key) || listed.contains($0.key) }
      .reduce(into: [:]) { $0[$1.key] = evidence.frame(of: $1.key) ?? $1.value }
    doubts[process] = doubt.windows.isEmpty ? nil : doubt
    let ids = Set(doubt.windows.keys)
    // Those of the preview had tiles there.
    tracker.forget(ids, of: process)
    return evidence.leaving(ids)
  }

  /// Whether an earlier read of this session showed both to be windows of their own, see `look`.
  private func isSeparate(
    _ window: UInt32, from other: UInt32, of process: ProcessIdentity
  ) -> Bool {
    beside[process]?.apart[window]?[other] != nil
  }

  /// Note which windows are open beside each other. A tab that is left behind when another one is
  /// dragged out gets on a desktop in the same moment in which that one leaves. So only the first read
  /// with both on a desktop can tell, and only if the other one is where it was.
  private mutating func look(
    at process: ProcessIdentity, slots: [Slot], _ evidence: Evidence, _ saved: [WindowSample]
  ) {
    guard
      case .complete(let windows, let excluded, _, let spaces, _, _, let surfaces?) = evidence
    else { return }
    let last = beside[process] ?? Beside()
    var next = Beside()
    let known = Set(slots.map(\.lastSeen.id)).union(saved.map(\.id))
    for (id, surface) in surfaces {
      guard let space = spaces[id] else {
        // Accessibility lists no tab in the background, so one that is minimized is a window.
        if excluded[id] != nil { next.open[id] = surface.frame }
        continue
      }
      let isTab =
        if space.isShown {
          !surface.isOnScreen && excluded[id] == nil && !windows.contains { $0.id == id }
        } else {
          // There nothing is on screen, so one that stands where another one is could be its tab.
          last.tabs.contains(id)
            || last.open[id] == nil && !known.contains(id)
              && known.contains { other in
                spaces[other] == space
                  && surfaces[other].map { tracker.matches($0.frame, surface.frame) } == true
              }
        }
      if isTab { next.tabs.insert(id) } else { next.open[id] = surface.frame }
    }
    /// Where it was read last, and where one of ours put it since.
    func places(_ id: UInt32) -> [CGRect] {
      let slot = slots.first { $0.lastSeen.id == id }
      return [last.open[id], slot?.lastSeen.frame, slot.flatMap { frames[$0.id] }]
        .compactMap { $0 }
    }
    func isInPlace(_ id: UInt32, _ frame: CGRect) -> Bool {
      let places = places(id)
      return places.isEmpty || places.contains { tracker.matches($0, frame) }
    }
    for (id, frame) in next.open {
      // One that closed does not turn a window into its tab, unless that has come to its place since.
      var others = (last.apart[id] ?? [:]).filter { other, place in
        next.open[other] != nil || tracker.matches(place, frame)
          || !places(other).contains { tracker.matches($0, frame) }
      }
      for (other, place) in next.open where other != id {
        if others[other] != nil || last.open[other] == nil && last.open[id] != nil
          || last.open[id] == nil && isInPlace(other, place)
        {
          others[other] = frame
        }
      }
      next.apart[id] = others
      // It has an original of its own, or got that of the other one.
      guard !saved.contains(where: { $0.id == id }) else { continue }
      next.heirs[id] = last.heirs[id]
      // New here, or come to the place of one that it was beside before.
      let isNew = last.open[id] == nil
      let joined = (last.apart[id] ?? [:]).keys.filter { others[$0] == nil }
      if beside[process] != nil, isNew || !joined.isEmpty {
        next.heirs[id] = saved.first { entry in
          (isNew || joined.contains(entry.id)) && others[entry.id] == nil && entry.id != id
            && places(entry.id).contains { tracker.matches($0, frame) }
        }
      }
    }
    beside[process] = next
  }

  /// Follow identity changes in the saved originals. A window that first appears exactly in a tile,
  /// such as the tab left behind when another is dragged out, takes the original of that tile. Its
  /// own frame is one of ours and must not be saved as an original.
  private func originals(
    _ saved: [WindowSample], of process: ProcessIdentity, after changes: [Change],
    from before: [Slot], now after: [Slot],
    evidence: Evidence
  ) -> [WindowSample] {
    func hasClosed(_ window: UInt32) -> Bool {
      guard case .complete(_, _, let existing, _, _, _, _) = evidence else { return false }
      return !existing.contains(window)
    }
    var result = saved
    var tiles = vacated[process] ?? [:]
    for slot in before { tiles[slot.lastSeen.id] = slot.lastSeen.frame }
    // Even after the AX settle period, a still-visible surface cannot donate its
    // original to a neighbor. A detached tab, in contrast, moved away from the tile.
    let look = beside[process]
    if case .complete(_, _, _, _, _, _, let surfaces?) = evidence {
      tiles = tiles.filter { id, frame in
        // Also on a desktop that is not shown.
        guard let surface = surfaces[id], surface.isOnScreen || look?.open[id] != nil else {
          return true
        }
        return !tracker.matches(surface.frame, frame)
      }
    }
    // Our frame must not become the original of a tab that cannot be tiled yet. If the one before is a
    // tab in the background, it can come back, so it keeps the only entry until this one is tiled.
    if case .complete(_, _, let existing, _, _, _, _) = evidence, let look {
      for (id, entry) in look.heirs.sorted(by: { $0.key < $1.key })
      where !result.contains(where: { $0.id == id })
        && (look.open[entry.id] != nil || !existing.contains(entry.id))
      {
        result.append(inherited(entry, by: id, evidence))
      }
    }
    for change in changes {
      switch change {
      case .replaced(_, let old, let current):
        if let index = result.firstIndex(where: { $0.id == old }),
          !result.contains(where: { $0.id == current })
        {
          result[index] = result[index].rebound(to: current, hasClosed: hasClosed(old))
        }
      case .inserted(let id, let window):
        guard !result.contains(where: { $0.id == window }) else { continue }
        if let entry = look?.heirs[window] {
          result.append(inherited(entry, by: window, evidence))
          continue
        }
        guard
          let frame = after.first(where: { $0.id == id })?.lastSeen.frame,
          let original = saved.first(where: { entry in
            guard !isSeparate(window, from: entry.id, of: process) else { return false }
            return tiles[entry.id].map { tracker.matches($0, frame) } ?? false
          })
        else { continue }
        result.append(inherited(original, by: window, evidence))
      case .removed: break
      }
    }
    // A window that is outside every display because its display is gone was fine where it was.
    for slot in after {
      guard let window = slot.binding, !isVisible(window.frame),
        !result.contains(where: { $0.id == window.id }),
        let old = before.first(where: { $0.id == slot.id })
      else { continue }
      result.append(WindowSample(id: window.id, frame: old.lastSeen.frame))
    }
    return result
  }

  /// The entry for a window that may be a tab of the one that `entry` is for. If it stands at that
  /// original it is in none of our frames, whatever it is, and its own frame is the right one.
  private func inherited(
    _ entry: WindowSample, by window: UInt32, _ evidence: Evidence
  ) -> WindowSample {
    guard case .complete(let windows, _, _, _, _, _, let surfaces) = evidence,
      let frame = windows.first(where: { $0.id == window })?.frame ?? surfaces?[window]?.frame,
      tracker.matches(frame, entry.frame)
    else { return WindowSample(id: window, frame: entry.frame) }
    return WindowSample(id: window, frame: frame)
  }

  private func isVisible(_ frame: CGRect) -> Bool {
    displays.restorationDisplay(for: frame) != nil
  }

  // MARK: Writing

  /// Arrange and write until every window has its frame or keeps another one. A refused size can
  /// change the frames of other tiles, and each of those can be refused in turn (#413, #492).
  private mutating func write(_ pass: inout Pass, _ report: inout Report) throws {
    var rounds = 0
    while true {
      for process in pass.request.apps where members.contains(process) {
        guard let failed = failedMoves[process], failed.count >= Self.strikes else { continue }
        try release(process, &pass, &report)
        setAside.insert(process)
        report.setAside[process] = failed.error
      }
      try pass.lease.check()
      arrange(pass)
      let now = pass.time()
      for item in plan where item.window.frame == item.target {
        answers.fits(item.target, item.slot)
      }
      let due = (plan + arrangement.strays(tracker.slots)).filter { item in
        !pass.request.resting.contains(item.process) && report.failures[item.process] == nil
          && !pass.record.waiting(for: item.process, window: item.window, on: displays)
          && answers.wants(item.target, for: item.slot, at: item.window.frame, now: now)
      }
      guard !due.isEmpty, rounds < max(3, plan.count + 1) else { return }
      // Only windows that were read in this pass are written. A read may change the arrangement.
      let unread = Set(due.map(\.process)).filter { pass.connections[$0] == nil }
      if !unread.isEmpty {
        for process in pass.request.apps where unread.contains(process) {
          try read(process, &pass, &report)
        }
        follow(&pass)
        continue
      }
      for process in pass.request.apps {
        let items = due.filter { $0.process == process }
        if !items.isEmpty { try write(items, of: process, &pass, &report) }
      }
      rounds += 1
    }
  }

  private mutating func write(
    _ items: [Placement], of process: ProcessIdentity, _ pass: inout Pass, _ report: inout Report
  ) throws {
    guard var results = try move(items, of: process, &pass, &report) else { return }
    // Each step of a detour is a batch, so that the record names every write that is on its way.
    var steps: [(index: Int, item: Placement, detour: CGRect)] = []
    for (index, (item, result)) in zip(items, results).enumerated()
    where !result.deferred && !answers.direct.contains(item.slot) {
      // A few points do not matter in a stack, see `Tiling.learn`.
      let view = arrangement.view(item.display)
      guard !view.isStacked || view.isFullscreen,
        let detour = Moves.detour(from: item.window.frame, to: item.target, got: result.frame)
      else { continue }
      steps.append((index, item, detour))
    }
    if !steps.isEmpty {
      let there = zip(steps, steps.map { results[$0.index].frame }).map { step, frame in
        step.item.moved(from: frame, to: step.detour)
      }
      guard let away = try move(there, of: process, &pass, &report) else { return }
      let back = zip(steps, away).map { step, result in
        step.item.moved(from: result.frame, to: step.item.target)
      }
      guard let last = try move(back, of: process, &pass, &report) else { return }
      for (step, result) in zip(steps, last) {
        results[step.index] = result
        if result.refused { answers.detourWasUseless(step.item.slot) }
      }
    }
    let now = pass.time()
    for (item, result) in zip(items, results) {
      let isClipped = isClipped(item, result.frame)
      // A window that is short for the first time may only be slow, so it is asked once more.
      let limit = arrangement.limit(item.slot, asked: item.target, got: result.frame)
      let isLimit =
        !isClipped && answers.repeats(item.slot, item.target, got: result.frame)
      answers.wrote(
        item.slot, item.target, got: result.frame,
        again: isClipped || (limit != nil && !isLimit), now: now)
      _ = arrangement.learn(item.slot, asked: item.target, got: result.frame)
      if isLimit, let limit { arrangement.learn(item.slot, limit: limit) }
      if !answers.isUnsettled(item.slot) { arrangement.settleFloat(item.slot, at: result.frame) }
    }
  }

  /// One batch, so a failure undoes the windows of this process and no others. Nil if it failed.
  private mutating func move(
    _ items: [Placement], of process: ProcessIdentity, _ pass: inout Pass, _ report: inout Report
  ) throws -> [MoveResult]? {
    guard let backend = pass.connections[process]?.leased else { return nil }
    let moves = backend.moves
    let batch = MoveBatch(
      items.map { Move(process: process, window: $0.window, target: $0.target) },
      displays: displays)
    let outcome = Result {
      try batch.apply(
        continuing: pass.record, connect: { _ in backend }, journal: pass.journal,
        lease: pass.lease)
    }
    for (window, frame) in backend.frames { moved(window, of: process, to: frame) }
    pass.record = try pass.journal.load()
    if backend.moves > moves { report.wrote.insert(process) }
    switch outcome {
    case .success(let results):
      failedMoves[process] = nil
      return results
    case .failure(let error):
      try Self.check(error, pass.lease)
      report.failures[process] = error
      // Before the first move nothing happened yet, and a window that the user minimized or made
      // fullscreen meanwhile is not the app's fault. Those only cost another read.
      if case MoveError.excluded = error { return nil }
      guard backend.moves > moves else { return nil }
      failedMoves[process] = ((failedMoves[process]?.count ?? 0) + 1, error)
      return nil
    }
  }

  /// One of ours put it there.
  private mutating func moved(_ window: UInt32, of process: ProcessIdentity, to frame: CGRect) {
    tracker.moved(window, of: process, to: frame)
    // Another window that opens where this one was before is no tab of it.
    if beside[process]?.open[window] != nil { beside[process]?.open[window] = frame }
    for slot in tracker.slots where slot.process == process && slot.lastSeen.id == window {
      frames[slot.id] = frame
    }
  }

  /// macOS can limit a window to the height of the display it came from (#428). That is not the
  /// app's choice, so it is asked again once the window has arrived.
  private func isClipped(_ item: Placement, _ frame: CGRect) -> Bool {
    guard frame.width < item.target.width || frame.height < item.target.height,
      let display = displays.first(where: { $0.id == item.display })
    else { return false }
    return !display.area.contains(CGPoint(x: item.window.frame.midX, y: item.window.frame.midY))
  }

  /// Put the windows of a process back and stop managing it. Windows that cannot be put back now
  /// keep their entries until the session ends.
  private mutating func release(
    _ process: ProcessIdentity, _ pass: inout Pass, _ report: inout Report
  ) throws {
    let (open, lease) = (pass.open, pass.lease)
    let saved = pass.record[process]
    var evidence: Evidence?
    var backend: LeasedBackend?
    let left = try Moves.restore(
      pass.record, of: process, displays: displays,
      connect: { process in
        let connection = try open(process, true)
        evidence = connection.evidence
        let leased = LeasedBackend(connection, lease: lease)
        backend = leased
        return leased
      }, journal: pass.journal, shortened: &report.shortened)
    pass.record = try pass.journal.load()
    // Without the lease some windows may not have been tried.
    try lease.check()
    for left in left {
      for error in left.errors { try Self.check(error, lease) }
      report.unrestored.append(left)
    }
    pass.connections[process] = nil
    let pending = Set(pass.record[process].map(\.id))
    // A window that waits can close while nobody looks. What is beside it now is no tab of it then.
    // A restore goes on without the list of the window server, which then shows nothing.
    if let evidence, case .complete(_, _, let existing, _, _, _, _) = evidence, !existing.isEmpty {
      look(at: process, slots: tracker.slots.filter { $0.process == process }, evidence, saved)
    }
    for (window, frame) in backend?.frames ?? [:] { moved(window, of: process, to: frame) }
    let seen = beside[process]
    let slots = releasedSlots[process] ?? tracker.slots.filter { $0.process == process }
    forget(process)
    if !left.isEmpty {
      beside[process] = seen
      unrestored.insert(process)
      releasedSlots[process] = slots.filter { pending.contains($0.lastSeen.id) }
    }
  }

  // MARK: Focus

  /// Raise a window. The layout is in place, so a refused focus change does not undo it.
  private mutating func raise(_ slot: Int, _ pass: inout Pass, _ report: inout Report) throws {
    guard let process = tracker.slots.first(where: { $0.id == slot })?.process,
      try read(process, &pass, &report),
      let window = tracker.slots.first(where: { $0.id == slot })?.binding,
      pass.selectedWindow == nil || pass.selectedWindow == window.id,
      let connection = pass.connections[process]?.raw
    else { return }
    try pass.lease.check()
    do {
      if pass.selectedWindow != nil {
        guard try connection.exclusion(window.id) == nil else { return }
        try pass.lease.check()
      }
      try connection.raise(window.id)
    } catch let error as Superseded {
      throw error
    } catch {
      report.focusFailure = error
      return
    }
    report.focused = process
    raised = (slot, pass.time())
    tracker.focus(on: slot, of: process)
  }

  /// The window that commands are about. While shortcuts are pressed quickly it is the one raised
  /// last, unless the user has clicked since. While the app that has the keyboard does not answer,
  /// its last focused window counts.
  func current(_ pass: Pass) -> Int? {
    if let wanted = pass.wanted { return wanted }
    if let raised, isPresent(raised.slot), pass.time() - raised.at < Self.focusDelay,
      pass.request.heldAt.map({ $0 < raised.at }) ?? true
    {
      return raised.slot
    }
    if let focused = pass.focused { return focused }
    guard let frontmost = pass.request.frontmost, pass.connections[frontmost] == nil,
      !tracker.hasFocusElsewhere(frontmost)
    else { return nil }
    let last =
      tracker.focused(of: frontmost)
      ?? arrangement.recency.first { slot in
        tracker.slots.contains { $0.id == slot && $0.process == frontmost }
      }
    return last.flatMap { isPresent($0) ? $0 : nil }
  }
}
