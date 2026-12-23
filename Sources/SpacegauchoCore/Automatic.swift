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
    public var layout: TileLayout
    public var gap: CGFloat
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
    /// Tiles to move the focus by, negative for previous.
    public var steps: Int

    public init(
      displays: [Display], layout: TileLayout = .dwindle, gap: CGFloat, apps: [ProcessIdentity],
      reads: Set<ProcessIdentity>? = nil, resting: Set<ProcessIdentity> = [],
      exited: Set<ProcessIdentity> = [], released: Set<ProcessIdentity> = [],
      frontmost: ProcessIdentity? = nil, steps: Int = 0
    ) {
      self.displays = displays
      self.layout = layout
      self.gap = gap
      self.apps = apps
      self.reads = reads ?? Set(apps)
      self.resting = resting
      self.exited = exited
      self.released = released
      self.frontmost = frontmost
      self.steps = steps
    }
  }

  /// What a pass did. It is also filled in when the pass throws.
  public struct Report: Sendable {
    /// Processes that were read completely.
    public var read: Set<ProcessIdentity> = []
    public var wrote: Set<ProcessIdentity> = []
    /// Why a process could not be read or written this time.
    public var failures: [ProcessIdentity: any Error] = [:]
    /// Processes that are no longer managed, because moving their windows failed repeatedly.
    public var setAside: [ProcessIdentity: any Error] = [:]
    /// Windows of released processes that could not be put back yet.
    public var unrestored: [Unrestored] = []
    /// The process whose window was raised. The host makes that app active.
    public var focused: ProcessIdentity?
    public var focusFailure: (any Error)?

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
  /// Every process this session may have saved originals of.
  private var owned: Set<ProcessIdentity> = []
  private var displays: [Display] = []
  private var answers = Answers()
  private var failedMoves: [ProcessIdentity: (count: Int, error: any Error)] = [:]
  /// Tiles of recently retired windows, kept while a new window in the same place may be waiting.
  private var vacated: [ProcessIdentity: [UInt32: CGRect]] = [:]
  /// The tile that was raised last, until Accessibility has had time to say so.
  private var raised: (slot: Int, at: Duration)?

  public init() {}

  /// The arrangement of windows that were only read, for a preview. The session can start from it.
  public init(
    previewing evidence: [(ProcessIdentity, Evidence)], displays: [Display], layout: TileLayout,
    gap: CGFloat
  ) throws {
    let visible = evidence.map { process, evidence in
      (process, Self.reachable(evidence, displays) { _ in false })
    }
    _ = try tracker.observe(cycle: 1, applications: visible)
    members = Set(evidence.map(\.0))
    self.displays = displays
    arrange(Request(displays: displays, layout: layout, gap: gap, apps: evidence.map(\.0)))
  }

  /// Whether another read of this process soon can decide something.
  public func isSettling(_ process: ProcessIdentity) -> Bool {
    tracker.isSettling(process)
      || tracker.slots.contains { $0.process == process && answers.isUnsettled($0.id) }
  }

  public mutating func restartSettling(at now: Duration) { tracker.restartSettling(at: now) }

  /// Keep what a discarded pass left behind: the windows it identified, where it put them and the
  /// processes it released. Without this a tab change before the next pass would look like a new
  /// window in our own tile. The arrangement stays that of the last complete pass.
  public mutating func carry(_ stale: Automatic, at now: Duration) {
    tracker.carry(stale.tracker, at: now)
    for process in Set(tracker.slots.map(\.process)).subtracting(stale.members) {
      tracker.forget(process)
    }
    members = stale.members
    setAside = stale.setAside
    unrestored = stale.unrestored
    owned = stale.owned
    answers = stale.answers
    failedMoves = stale.failedMoves
    vacated = stale.vacated
    raised = stale.raised
  }

  private mutating func arrange(_ request: Request, focused: Int? = nil) {
    arrangement.update(
      tracker.slots, displays: request.displays, layout: request.layout, gap: request.gap,
      focused: focused)
    plan = arrangement.plan(tracker.slots)
  }

  private mutating func forget(_ process: ProcessIdentity) {
    tracker.forget(process)
    members.remove(process)
    vacated[process] = nil
    failedMoves[process] = nil
  }

  /// Leave out windows outside every display that are not managed yet. Apps keep helper windows
  /// there, and such a frame could not be restored.
  private static func reachable(
    _ evidence: Evidence, _ displays: [Display], isManaged: (WindowSample) -> Bool
  ) -> Evidence {
    guard
      case .complete(let windows, let excluded, let existing, let focused, let allowsTabs) =
        evidence
    else { return evidence }
    return .complete(
      windows: windows.filter { window in
        isManaged(window) || displays.contains { $0.area.intersects(window.frame) }
      }, excluded: excluded, existing: existing, focused: focused,
      allowsTabReplacement: allowsTabs)
  }
}

// MARK: One pass

/// What a pass holds until it ends. Connections never outlive it.
private struct Pass {
  let request: Automatic.Request
  let open: Automatic.Open
  let journal: CheckedJournal
  let lease: PassLease
  let time: () -> Duration
  var record: RecoveryRecord
  var connections: [ProcessIdentity: (raw: any WindowConnection, leased: LeasedBackend)] = [:]
  /// The focused window of the app that has the keyboard.
  var focused: Int?

  mutating func save(_ changed: RecoveryRecord) throws {
    guard changed != record else { return }
    try journal.save(changed)
    record = changed
  }
}

/// Tells a failure of the journal from one of an app.
private struct CheckedJournal: Journal {
  let base: any Journal
  func load() throws -> RecoveryRecord {
    do { return try base.load() } catch { throw JournalError(underlying: error) }
  }
  func save(_ record: RecoveryRecord) throws {
    do { try base.save(record) } catch { throw JournalError(underlying: error) }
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
    try withoutActuallyEscaping(open) { open in
      try withoutActuallyEscaping(time) { time in
        try run(request, CheckedJournal(base: journal), lease, time, &report, open)
      }
    }
  }

  private mutating func run(
    _ request: Request, _ journal: CheckedJournal, _ lease: PassLease,
    _ time: @escaping () -> Duration, _ report: inout Report, _ open: @escaping Open
  ) throws {
    guard !request.displays.isEmpty else { throw MoveError.invalid }
    try lease.check()
    var pass = Pass(
      request: request, open: open, journal: journal, lease: lease, time: time,
      record: try journal.load())
    guard pass.record.sessions.allSatisfy({ owned.contains($0.process) }) else {
      throw MoveError.pending
    }
    if request.displays != displays { answers.clear() }
    displays = request.displays

    for process in request.exited {
      forget(process)
      setAside.remove(process)
      unrestored.remove(process)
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
    owned.formUnion(apps)
    unrestored.subtract(apps)
    for process in apps where request.reads.contains(process) {
      try read(process, &pass, &report)
    }
    try write(&pass, &report)
    if request.steps != 0 {
      let known = report.read
      try moveFocus(&pass, &report)
      // Another app was read for it, which can show changes there.
      if report.read != known { try write(&pass, &report) }
    }
    answers.keep(tracker.slots.map(\.id))
    if let raised, !tracker.slots.contains(where: { $0.id == raised.slot }) { self.raised = nil }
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
  private mutating func read(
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
      try observe(process, connection.evidence, during: started...ended, &pass)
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
    _ pass: inout Pass
  ) throws {
    switch evidence {
    case .complete, .hidden: break
    case .incomplete, .terminated: throw MoveError.invalid
    }
    let before = tracker.slots.filter { $0.process == process }
    let saved = pass.record[process]
    let evidence = Self.reachable(evidence, displays) { window in
      saved.contains { $0.id == window.id }
        || before.contains {
          $0.lastSeen.id == window.id || tracker.matches($0.lastSeen.frame, window.frame)
        }
    }
    let changes = try tracker.observe(
      cycle: tracker.revision + 1, applications: [(process, evidence)], during: read)
    let after = tracker.slots.filter { $0.process == process }
    for slot in before where !after.contains(where: { $0.id == slot.id }) {
      vacated[process, default: [:]][slot.lastSeen.id] = slot.lastSeen.frame
    }
    var record = pass.record
    record[process] = originals(record[process], after: changes, from: before, now: after)
    if case .complete(let windows, let excluded, let existing, _, _) = evidence,
      !tracker.isSettling(process)
    {
      // The slot retired after enough reads, and the window server does not know the window
      // either. An app may show a closed window again, so one that still exists keeps its entry.
      let known = existing.union(windows.map(\.id)).union(excluded.keys)
        .union(after.map(\.lastSeen.id))
      record[process].removeAll { !known.contains($0.id) }
    }
    if !tracker.isSettling(process) { vacated[process] = nil }
    try pass.save(record)

    for slot in after {
      guard let window = slot.binding else { continue }
      // Some apps answer a resize late.
      if let target = answers.saw(slot.id, at: window.frame, now: read.upperBound) {
        _ = arrangement.learn(slot.id, asked: target, got: window.frame)
      }
      if process == pass.request.frontmost, window.id == evidence.focused {
        pass.focused = slot.id
      }
    }
  }

  /// Follow identity changes in the saved originals. A window that first appears exactly in a tile,
  /// such as the tab left behind when another is dragged out, takes the original of that tile. Its
  /// own frame is one of ours and must not be saved as an original.
  private func originals(
    _ saved: [WindowSample], after changes: [Change], from before: [Slot], now after: [Slot]
  ) -> [WindowSample] {
    var result = saved
    var tiles = before.first.flatMap { vacated[$0.process] } ?? [:]
    for slot in before { tiles[slot.lastSeen.id] = slot.lastSeen.frame }
    for change in changes {
      switch change {
      case .replaced(_, let old, let current):
        if let index = result.firstIndex(where: { $0.id == old }),
          !result.contains(where: { $0.id == current })
        {
          result[index] = WindowSample(id: current, frame: result[index].frame)
        }
      case .inserted(let id, let window):
        guard !result.contains(where: { $0.id == window }),
          let frame = after.first(where: { $0.id == id })?.lastSeen.frame,
          let original = saved.first(where: { entry in
            tiles[entry.id].map { tracker.matches($0, frame) } ?? false
          })
        else { continue }
        result.append(WindowSample(id: window, frame: original.frame))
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

  private func isVisible(_ frame: CGRect) -> Bool {
    displays.contains { $0.area.intersects(frame) }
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
      arrange(pass.request, focused: pass.focused)
      let now = pass.time()
      let due = plan.filter { item in
        !pass.request.resting.contains(item.process) && report.failures[item.process] == nil
          && answers.wants(item.target, for: item.slot, at: item.window.frame, now: now)
      }
      guard !due.isEmpty, rounds < max(3, plan.count + 1) else { return }
      // Only windows that were read in this pass are written. A read may change the arrangement.
      let unread = Set(due.map(\.process)).filter { pass.connections[$0] == nil }
      if !unread.isEmpty {
        for process in pass.request.apps where unread.contains(process) {
          try read(process, &pass, &report)
        }
        continue
      }
      for process in pass.request.apps {
        let items = due.filter { $0.process == process }
        if !items.isEmpty { try write(items, of: process, &pass, &report) }
      }
      rounds += 1
    }
  }

  /// One batch, so a failure undoes the windows of this process and no others.
  private mutating func write(
    _ items: [Placement], of process: ProcessIdentity, _ pass: inout Pass, _ report: inout Report
  ) throws {
    guard let backend = pass.connections[process]?.leased else { return }
    let moves = backend.moves
    let batch = MoveBatch(
      items.map { Move(process: process, window: $0.window, target: $0.target) },
      displays: displays)
    let outcome = Result {
      try batch.apply(
        continuing: pass.record, connect: { _ in backend }, journal: pass.journal,
        lease: pass.lease)
    }
    for (window, frame) in backend.frames { tracker.moved(window, of: process, to: frame) }
    pass.record = try pass.journal.load()
    if backend.moves > moves { report.wrote.insert(process) }
    switch outcome {
    case .success(let results):
      failedMoves[process] = nil
      let now = pass.time()
      for (item, result) in zip(items, results) {
        answers.wrote(
          item.slot, item.target, got: result.frame, again: isClipped(item, result.frame),
          now: now)
        _ = arrangement.learn(item.slot, asked: item.target, got: result.frame)
      }
    case .failure(let error):
      try Self.check(error, pass.lease)
      report.failures[process] = error
      // Before the first move nothing happened yet, and a window that the user minimized or made
      // fullscreen meanwhile is not the app's fault. Those only cost another read.
      if case MoveError.excluded = error { return }
      guard backend.moves > moves else { return }
      failedMoves[process] = ((failedMoves[process]?.count ?? 0) + 1, error)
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
    let left = try Moves.restore(
      pass.record, of: process, displays: displays,
      connect: { LeasedBackend(try open($0, true), lease: lease) }, journal: pass.journal)
    pass.record = try pass.journal.load()
    // Without the lease some windows may not have been tried.
    try lease.check()
    for left in left {
      try Self.check(left.error, lease)
      report.unrestored.append(left)
    }
    pass.connections[process] = nil
    forget(process)
    if !left.isEmpty { unrestored.insert(process) }
  }

  // MARK: Focus

  /// Raise the next tile in display and tree order. Tiles of apps that do not answer are skipped.
  private mutating func moveFocus(_ pass: inout Pass, _ report: inout Report) throws {
    let recent = raised.flatMap { pass.time() - $0.at < Self.focusDelay ? $0.slot : nil }
    // While that app does not answer, its last focused tile counts.
    let frontmost = pass.request.frontmost
    let isSilent = frontmost.map { pass.connections[$0] == nil } ?? false
    let last = arrangement.recency.first { slot in
      isSilent && tracker.slots.contains { $0.id == slot && $0.process == frontmost }
    }
    let current = recent ?? pass.focused ?? last
    let steps = pass.request.steps
    while true {
      let tiles = plan.filter { item in
        item.slot == current
          || !pass.request.resting.contains(item.process) && report.failures[item.process] == nil
      }
      guard !tiles.isEmpty else { return }
      let index: Int
      if let start = tiles.firstIndex(where: { $0.slot == current }) {
        index = ((start + steps) % tiles.count + tiles.count) % tiles.count
      } else {
        index = steps < 0 ? tiles.count - 1 : 0
      }
      let item = tiles[index]
      guard try read(item.process, &pass, &report) else {
        // The next tile that way takes its place.
        guard item.slot != current else { return }
        continue
      }
      guard let connection = pass.connections[item.process]?.raw else { return }
      try pass.lease.check()
      // The layout is in place, so a refused focus change does not undo it.
      do { try connection.raise(item.window.id) } catch {
        report.focusFailure = error
        return
      }
      report.focused = item.process
      raised = (item.slot, pass.time())
      arrangement.focus(on: item.slot)
      return
    }
  }
}
