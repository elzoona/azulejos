import AzulejosCore
import CoreGraphics
import Foundation

protocol LoopTime: Sendable {
  /// Readable from any thread. Workers time their own reads.
  var now: Duration { get }
  /// Runs the action in a later main-actor turn, even when the time has already passed.
  @MainActor func wake(at time: Duration, _ action: @escaping @MainActor () -> Void)
    -> @MainActor () -> Void
}

/// Stops while the Mac sleeps, so sleep never counts toward a settle period.
struct SystemTime: LoopTime {
  private let origin = SuspendingClock().now
  var now: Duration { origin.duration(to: SuspendingClock().now) }

  func wake(at time: Duration, _ action: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
    let task = Task { @MainActor in
      try? await Task.sleep(until: origin.advanced(by: time), clock: .suspending)
      if !Task.isCancelled { action() }
    }
    return { task.cancel() }
  }
}

/// Runs passes, previews, restores and saves of places one at a time, away from the main thread.
struct SerialWorker: Sendable {
  private let queue = DispatchQueue(label: "Azulejos Accessibility", qos: .userInitiated)

  /// In the order of these calls.
  func start(_ work: @escaping @Sendable () -> Void) { queue.async(execute: work) }

  func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
      queue.async { continuation.resume(returning: work()) }
    }
  }

  func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      queue.async { continuation.resume(with: Result(catching: work)) }
    }
  }
}

/// Drives one automatic session. `ObservationSchedule` decides when to look, the worker reads and
/// writes, and every result returns here before it counts.
@MainActor
final class ObservationLoop {
  /// What the user wants at the start of a pass.
  struct Request: Sendable {
    /// The running apps to tile.
    let apps: [ProcessIdentity]
    let frontmost: ProcessIdentity?
    /// Their bundle identifiers, of those that have one.
    let bundles: [ProcessIdentity: String]
    /// Bundle identifiers in lowercase of apps whose windows float.
    let floating: Set<String>
    let tiledKinds: Set<WindowKind>
  }

  struct Update {
    let engine: Automatic
    let displays: [Display]
    let settings: LayoutSettings
    /// The same with the commands that still wait, as the user expects them.
    let wanted: LayoutSettings
    let report: Automatic.Report
    /// How often each app that failed in this pass has now failed in a row.
    let failures: [ProcessIdentity: Int]
    /// Whether tiles were written or have other frames now.
    let changed: Bool
    /// Commands that a pass which counts could not carry out, and why.
    let refused: [(command: Command, reason: CommandQueue.Refusal)]
    /// Commands that are dropped, see `CommandQueue.Outcome.givenUp`.
    let givenUp: [Command]
    /// Windows that closed. A poll that notices one points to a notification that did not arrive.
    let closed: [(process: ProcessIdentity, after: Duration, isPolled: Bool)]
  }

  enum End: Sendable {
    case stopped(RecoveryRecord)
    case denied, failed
  }

  enum Report {
    case update(Update)
    case failure(any Error)
    /// Window notifications of an app are unavailable, so it is only polled.
    case polling(ProcessIdentity)
    /// Where the window that is dragged now would go, or nil once there is nothing to show.
    case landing(CGRect?)
    /// Sent once, when no pass is running.
    case ended(End)
  }

  private struct Result: Sendable {
    let engine: Automatic
    let report: Automatic.Report
    let error: (any Error)?
  }

  /// As in `ProcessIdentity.launchedAt`.
  private let startedAt = UInt64(Date().timeIntervalSince1970 * 1000)
  private let journal: FileJournal
  private let connect: Manager.Connect
  private let worker: SerialWorker
  private let time: any LoopTime
  private let sources: any ObservationSources
  private let screens: @MainActor () -> [Display]
  private let held: @MainActor () -> Bool
  private let pointer: @MainActor () -> CGPoint
  /// The windows on screen, front to back.
  private let windows: @MainActor () -> [WindowSample]
  private let rival: @MainActor () -> String?
  /// Whether windows can be read reliably now. Events only make the answer arrive sooner.
  private let locked: @MainActor () -> Bool
  /// Whether a Space slides or Mission Control is open. Windows are neither read nor written then.
  private let transition: @MainActor ([Display]) -> Spaces.Transition?
  private let presence: @MainActor (ProcessIdentity) -> Presence
  private let request: @MainActor () -> Request?
  private let report: @MainActor (Report) -> Void

  private var engine: Automatic
  private var schedule: ObservationSchedule
  private var running: (pass: ObservationSchedule.Pass, lease: PassLease)?
  private var cancelTimer: (@MainActor () -> Void)?
  private var subscribed = false
  /// Apps whose missing notifications were reported.
  private var polling: Set<ProcessIdentity> = []
  /// Apps with a window that a poll found missing, and not an event.
  private var polledMissing: Set<ProcessIdentity> = []
  private var commands = CommandQueue()
  /// As of the last command that counts.
  private var settings: LayoutSettings
  /// When a mouse button was last seen down.
  private var heldAt: Duration?
  /// Where the pointer was then.
  private var heldPointer: CGPoint?
  /// How often to look while a mouse button is down. A window sends no events while only the pointer
  /// moves, as at the menu bar, where the window stops.
  static let dragStep = Duration.milliseconds(20)
  private var cancelDrag: (@MainActor () -> Void)?
  /// As it was reported last.
  private var landing: CGRect?
  /// Mission Control was open since the last pass that counts.
  private var overview = false
  private var inTransition = false
  private var stopping = false
  private var ended = false

  init(
    engine: Automatic, settings: LayoutSettings, journal: FileJournal,
    connect: @escaping Manager.Connect,
    worker: SerialWorker, time: any LoopTime, sources: any ObservationSources,
    screens: @escaping @MainActor () -> [Display], held: @escaping @MainActor () -> Bool,
    pointer: @escaping @MainActor () -> CGPoint,
    windows: @escaping @MainActor () -> [WindowSample],
    rival: @escaping @MainActor () -> String? = { nil },
    locked: @escaping @MainActor () -> Bool,
    transition: @escaping @MainActor ([Display]) -> Spaces.Transition?,
    presence: @escaping @MainActor (ProcessIdentity) -> Presence,
    request: @escaping @MainActor () -> Request?, report: @escaping @MainActor (Report) -> Void
  ) {
    self.engine = engine
    self.settings = settings
    self.journal = journal
    self.connect = connect
    self.worker = worker
    self.time = time
    self.sources = sources
    self.screens = screens
    self.held = held
    self.pointer = pointer
    self.windows = windows
    self.rival = rival
    self.locked = locked
    self.transition = transition
    self.presence = presence
    self.request = request
    self.report = report
    schedule = ObservationSchedule(at: time.now)
    wait(until: time.now)
  }

  /// Ends the session after any running pass, which stops before its next move.
  func stop() {
    guard !stopping, !ended else { return }
    stopping = true
    commands.clear()
    cancelTimer?()
    sources.stop()
    if let running {
      running.lease.revoke()
    } else {
      Task { end(.stopped(engine.expectedRecord)) }
    }
  }

  /// Returns false if too many commands are waiting already.
  func send(_ command: Command) -> Bool {
    // The session is about to end, and then nothing is left to do.
    guard !stopping, !ended else { return true }
    guard commands.add(command, at: time.now) else { return false }
    if rival() != nil { commands.discardWindowCommands() }
    receive(.command)
    return true
  }

  /// All settings were replaced. Nothing that waits or runs may bring the earlier ones back, because
  /// the host saves what a pass reports. The next pass asks for the apps and rules as they are now.
  func replace(_ settings: LayoutSettings) {
    guard !stopping, !ended else { return }
    self.settings = settings
    commands.discardSettings()
    running?.lease.revoke()
    receive(.command)
  }

  /// A user exclusion takes effect before any further move in this pass.
  func membershipChanged() {
    running?.lease.revoke()
    receive(.apps)
  }

  func receive(_ event: ObservationEvent) {
    guard !stopping, !ended else { return }
    let now = time.now
    // These come fast, and the button is all they are about.
    if event == .drag {
      if cancelDrag == nil { _ = isHeld(at: now) }
      return
    }
    if event == .apps, rival() != nil {
      commands.discardWindowCommands()
      running?.lease.revoke()
    }
    // `time` stops during sleep, so their age would not count.
    if event == .sleep { commands.discardWindowCommands() }
    schedule.receive(event, at: now)
    // A window that is dragged sends events all the time, also while a pass runs.
    _ = isHeld(at: now)
    if let running, !schedule.isCurrent(running.pass) { running.lease.revoke() }
    if event == .wake || event == .unlocked { engine.restartSettling(at: now) }
    if case .notifications(let process, let working) = event {
      if working {
        polling.remove(process)
      } else if polling.insert(process).inserted {
        report(.polling(process))
      }
    }
    advance()
  }

  private func isHeld(at now: Duration) -> Bool {
    let isHeld = held()
    guard isHeld else { return false }
    (heldAt, heldPointer) = (now, pointer())
    if cancelDrag == nil {
      cancelDrag = time.wake(at: now + Self.dragStep) { [weak self] in self?.followDrag() }
    }
    return true
  }

  /// Runs until the button is released. No pass starts in that time.
  private func followDrag() {
    cancelDrag = nil
    guard isHeld(at: time.now), let heldPointer else { return endDrag() }
    let displays = screens()
    show(
      transition(displays) == nil
        ? engine.landing(of: windows(), pointer: heldPointer, displays: displays) : nil)
  }

  private func endDrag() {
    cancelDrag?()
    cancelDrag = nil
    show(nil)
  }

  private func show(_ landing: CGRect?) {
    guard landing != self.landing else { return }
    self.landing = landing
    report(.landing(landing))
  }

  private func wait(until due: Duration) {
    cancelTimer?()
    cancelTimer = time.wake(at: due) { [weak self] in self?.advance() }
  }

  private func advance() {
    guard !stopping, !ended, running == nil else { return }
    if !subscribed {
      // Subscribe before the first read so that no change falls between them.
      subscribed = true
      sources.start { [weak self] in self?.receive($0) }
    }
    cancelTimer?()
    guard let due = schedule.deadline else { return }
    let now = time.now
    guard due <= now else { return wait(until: due) }
    guard rival() == nil else {
      commands.discardWindowCommands()
      return wait(until: now + ObservationSchedule.fallback)
    }
    // A session can start, or the Mac can wake, while already locked, and then no event arrives.
    let locked = locked()
    if locked != schedule.locked { return receive(locked ? .locked : .unlocked) }
    guard !locked else {
      schedule.hold(at: now)
      return wait(until: schedule.deadline ?? now)
    }
    let displays = screens()
    let transition = transition(displays)
    if transition == .overview { overview = true }
    if inTransition, transition == nil {
      // Windows still zoom back into place.
      inTransition = false
      schedule.receive(.space, at: now)
      return wait(until: schedule.deadline ?? now)
    }
    inTransition = transition != nil
    guard transition == nil, !isHeld(at: now), !displays.isEmpty else {
      schedule.hold(at: now)
      return wait(until: schedule.deadline ?? now)
    }
    guard let request = request() else { return stop() }
    let (apps, exited, released) = roster(request.apps)
    let active = Set(apps).subtracting(engine.setAside)
    schedule.manage(active)
    polling.formIntersection(active)
    sources.watch(active)
    guard let pass = schedule.begin(at: now, frontmost: request.frontmost) else {
      // The app that was due is gone.
      return wait(until: schedule.deadline ?? now + ObservationSchedule.fallback)
    }
    let lease = PassLease()
    running = (pass, lease)
    let work = Self.work(
      engine,
      Automatic.Request(
        displays: displays, settings: settings, apps: apps,
        reads: pass.reads, resting: pass.resting, exited: exited, released: released,
        frontmost: request.frontmost, commands: commands.entries, heldAt: heldAt,
        pointer: heldPointer, overview: overview, bundles: request.bundles,
        floating: request.floating, tiledKinds: request.tiledKinds, stack: windows(),
        startedAt: startedAt),
      lease: lease, connect: connect, journal: journal, time: time)
    let worker = worker
    Task {
      let result = await worker.run(work)
      await finish(pass, result, displays: displays)
    }
  }

  /// What became of managed apps that are no longer wanted. One whose fate is unclear stays, and
  /// reading it fails until it is clear.
  private func roster(
    _ wanted: [ProcessIdentity]
  ) -> (apps: [ProcessIdentity], exited: Set<ProcessIdentity>, released: Set<ProcessIdentity>) {
    var apps = wanted
    var exited: Set<ProcessIdentity> = []
    var released: Set<ProcessIdentity> = []
    let gone = engine.members.union(engine.setAside).subtracting(wanted)
    for process in gone.sorted(by: { $0.pid < $1.pid }) {
      switch presence(process) {
      case .exited: exited.insert(process)
      case .running: released.insert(process)
      case .unknown: apps.append(process)
      }
    }
    for process in engine.unrestored.subtracting(gone) where presence(process) == .exited {
      exited.insert(process)
    }
    return (apps, exited, released)
  }

  private func finish(
    _ pass: ObservationSchedule.Pass, _ result: Result, displays: [Display]
  ) async {
    if let error = result.error, !(error is Superseded) {
      report(.failure(error))
      if case MoveError.pending = error { return end(.stopped(result.engine.durable)) }
      return end((error as? any SessionError)?.endsSession == true ? .denied : .failed)
    }
    if stopping { return end(.stopped(result.engine.durable)) }
    // The change may be visible here before its event arrives.
    let after = screens()
    if !after.isPlaced(like: displays) {
      schedule.receive(.displays, at: time.now)
    } else if after != displays || transition(after) != nil {
      schedule.receive(.space, at: time.now)
    }
    if locked() { schedule.receive(.locked, at: time.now) }
    let done = result.report
    var outcome: ObservationSchedule.Outcome?
    if result.error == nil {
      outcome = .init(
        read: done.read, failed: Set(done.failures.keys),
        settling: result.engine.members.filter { result.engine.isSettling($0) },
        closing: result.engine.members.filter { result.engine.isClosing($0) },
        wrote: !done.wrote.isEmpty)
    }
    let before = engine.plan.map(\.target)
    let decision = schedule.finish(pass, outcome, at: time.now)
    var closed: [(ProcessIdentity, Duration, Bool)] = []
    var refused: [(Command, CommandQueue.Refusal)] = []
    switch decision {
    case .commit:
      closed = done.closed.map { ($0.process, $0.after, polledMissing.contains($0.process)) }
      for process in result.engine.members.union(polledMissing) {
        if !result.engine.tracker.isMissingWindows(of: process) {
          polledMissing.remove(process)
        } else if !engine.tracker.isMissingWindows(of: process), !pass.changed.contains(process) {
          polledMissing.insert(process)
        }
      }
      engine = result.engine
      overview = false
      if done.hasRetirements {
        let journal = journal
        do {
          try await worker.run { try done.commitRetirements(to: journal) }
        } catch {
          report(.failure(error))
          if case MoveError.pending = error { return end(.stopped(engine.durable)) }
          return end(.failed)
        }
        if stopping { return end(.stopped(engine.expectedRecord)) }
      }
      for entry in commands.entries {
        guard let outcome = done.outcomes[entry.id], outcome != .waiting else { continue }
        settings.apply(done.resolved[entry.id] ?? entry.command)
        if case .refused(let reason) = outcome { refused.append((entry.command, reason)) }
      }
      for command in done.dropped { settings.apply(command) }
    case .discard: engine.carry(result.engine, at: time.now)
    }
    running = nil
    let givenUp = commands.settle(done, isDiscarded: decision == .discard)
    var wanted = settings
    for entry in commands.entries { wanted.apply(entry.command) }
    // Those that wait for an app are tried again when that is read again.
    let isReady = decision == .discard || !done.outcomes.values.contains(.waiting)
    if !commands.entries.isEmpty, isReady { schedule.receive(.command, at: time.now) }
    report(
      .update(
        Update(
          engine: engine, displays: displays, settings: settings, wanted: wanted, report: done,
          failures: Dictionary(
            uniqueKeysWithValues: done.failures.keys.map { ($0, schedule.failures(of: $0)) }),
          changed: !done.wrote.isEmpty || engine.plan.map(\.target) != before,
          refused: refused, givenUp: givenUp, closed: closed)))
    advance()
  }

  private func end(_ reason: End) {
    guard !ended else { return }
    ended = true
    cancelTimer?()
    endDrag()
    sources.stop()
    report(.ended(reason))
  }

  /// One pass on the worker. Connection handles never leave it.
  private static func work(
    _ engine: Automatic, _ request: Automatic.Request, lease: PassLease,
    connect: @escaping Manager.Connect, journal: FileJournal, time: any LoopTime
  ) -> @Sendable () -> Result {
    {
      var next = engine
      var report = Automatic.Report()
      do {
        try next.run(
          request, journal: journal, lease: lease, time: { time.now }, report: &report,
          open: connect)
        return Result(engine: next, report: report, error: nil)
      } catch {
        return Result(engine: next, report: report, error: error)
      }
    }
  }
}
