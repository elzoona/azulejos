import CoreGraphics
import Foundation
import SpacegauchoCore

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

/// Runs passes, previews and restores one at a time, away from the main thread.
struct SerialWorker: Sendable {
  private let queue = DispatchQueue(label: "Spacegaucho Accessibility", qos: .userInitiated)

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
    let layout: TileLayout
    let gap: CGFloat
    /// The running apps to tile.
    let apps: [ProcessIdentity]
    let frontmost: ProcessIdentity?
  }

  struct Update {
    let engine: Automatic
    let displays: [Display]
    let request: Request
    let report: Automatic.Report
    /// How often each app that failed in this pass has now failed in a row.
    let failures: [ProcessIdentity: Int]
    /// Whether tiles were written or have other frames now.
    let changed: Bool
  }

  enum End: Sendable { case stopped, denied, failed }

  enum Report {
    case update(Update)
    case failure(any Error)
    /// Window notifications of an app are unavailable, so it is only polled.
    case polling(ProcessIdentity)
    /// Sent once, when no pass is running.
    case ended(End)
  }

  private struct Result: Sendable {
    let engine: Automatic
    let report: Automatic.Report
    let error: (any Error)?
  }

  private let journal: FileJournal
  private let connect: Manager.Connect
  private let worker: SerialWorker
  private let time: any LoopTime
  private let sources: any ObservationSources
  private let screens: @MainActor () -> [Display]
  private let held: @MainActor () -> Bool
  /// Whether windows can be read reliably now. Events only make the answer arrive sooner.
  private let locked: @MainActor () -> Bool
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
  /// Focus steps that no pass has carried out yet, negative for previous.
  private var steps = 0
  private var stopping = false
  private var ended = false

  init(
    engine: Automatic, journal: FileJournal, connect: @escaping Manager.Connect,
    worker: SerialWorker, time: any LoopTime, sources: any ObservationSources,
    screens: @escaping @MainActor () -> [Display], held: @escaping @MainActor () -> Bool,
    locked: @escaping @MainActor () -> Bool,
    presence: @escaping @MainActor (ProcessIdentity) -> Presence,
    request: @escaping @MainActor () -> Request?, report: @escaping @MainActor (Report) -> Void
  ) {
    self.engine = engine
    self.journal = journal
    self.connect = connect
    self.worker = worker
    self.time = time
    self.sources = sources
    self.screens = screens
    self.held = held
    self.locked = locked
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
    cancelTimer?()
    sources.stop()
    if let running {
      running.lease.revoke()
    } else {
      Task { end(.stopped) }
    }
  }

  func focus(by steps: Int) {
    self.steps += steps
    receive(.command)
  }

  func receive(_ event: ObservationEvent) {
    guard !stopping, !ended else { return }
    let now = time.now
    schedule.receive(event, at: now)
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

  private func wait(until due: Duration) {
    cancelTimer?()
    cancelTimer = time.wake(at: due) { [weak self] in self?.advance() }
  }

  private func advance() {
    guard !stopping, !ended else { return }
    if !subscribed {
      // Subscribe before the first read so that no change falls between them.
      subscribed = true
      sources.start { [weak self] in self?.receive($0) }
    }
    cancelTimer?()
    guard let due = schedule.deadline else { return }
    let now = time.now
    guard due <= now else { return wait(until: due) }
    // A session can start, or the Mac can wake, while already locked, and then no event arrives.
    let locked = locked()
    if locked != schedule.locked { return receive(locked ? .locked : .unlocked) }
    guard !locked else {
      schedule.hold(at: now)
      return wait(until: schedule.deadline ?? now)
    }
    let displays = screens()
    guard !held(), !displays.isEmpty else {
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
    let steps = steps
    self.steps = 0
    let work = Self.work(
      engine,
      Automatic.Request(
        displays: displays, layout: request.layout, gap: request.gap, apps: apps,
        reads: pass.reads, resting: pass.resting, exited: exited, released: released,
        frontmost: request.frontmost, steps: steps),
      lease: lease, connect: connect, journal: journal, time: time)
    let worker = worker
    Task {
      let result = await worker.run(work)
      finish(pass, result, displays: displays, request: request, steps: steps)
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
    _ pass: ObservationSchedule.Pass, _ result: Result, displays: [Display], request: Request,
    steps: Int
  ) {
    running = nil
    if let error = result.error, !(error is Superseded) {
      report(.failure(error))
      return end((error as? any SessionError)?.endsSession == true ? .denied : .failed)
    }
    if stopping { return end(.stopped) }
    // The change may be visible here before its event arrives.
    if screens() != displays { schedule.receive(.displays, at: time.now) }
    if locked() { schedule.receive(.locked, at: time.now) }
    let done = result.report
    var outcome: ObservationSchedule.Outcome?
    if result.error == nil {
      outcome = .init(
        read: done.read, failed: Set(done.failures.keys),
        settling: result.engine.members.filter { result.engine.isSettling($0) },
        wrote: !done.wrote.isEmpty)
    }
    let before = engine.plan.map(\.target)
    switch schedule.finish(pass, outcome, at: time.now) {
    case .commit:
      engine = result.engine
      // Nothing could be raised because an app did not answer. The next pass tries again.
      if done.focused == nil, done.focusFailure == nil, !done.failures.isEmpty {
        self.steps += steps
      }
    case .discard:
      engine.carry(result.engine, at: time.now)
      if steps != 0, done.focused == nil, done.focusFailure == nil {
        self.steps += steps
        schedule.receive(.command, at: time.now)
      }
    }
    report(
      .update(
        Update(
          engine: engine, displays: displays, request: request, report: done,
          failures: Dictionary(
            uniqueKeysWithValues: done.failures.keys.map { ($0, schedule.failures(of: $0)) }),
          changed: !done.wrote.isEmpty || engine.plan.map(\.target) != before)))
    advance()
  }

  private func end(_ reason: End) {
    guard !ended else { return }
    ended = true
    cancelTimer?()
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
