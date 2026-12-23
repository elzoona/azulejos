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

/// Runs passes, restores and one-time operations one at a time, away from the main thread.
struct SerialWorker: Sendable {
  private let queue = DispatchQueue(label: "Spacegaucho Accessibility", qos: .userInitiated)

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
  struct Request: Sendable {
    let axis: Axis
    let gap: CGFloat
    /// Focus steps, negative for previous.
    var direction = 0
  }

  struct Update {
    let engine: Automatic
    let displays: [Display]
    let request: Request
    let changed: Bool
    let focusFailure: (any Error)?
  }

  enum End: Sendable { case stopped, incomplete, exited, denied, failed }

  enum Report {
    case update(Update)
    /// A read failed. The request was not carried out.
    case retry(Int, any Error, Request)
    case failure(any Error)
    /// Window notifications are unavailable, so only polling remains.
    case polling
    /// Sent once, when no pass is running.
    case ended(End)
  }

  private enum Result: Sendable {
    case complete(Automatic, wrote: Bool, focusFailure: (any Error)?)
    case incomplete(any Error)
    /// Carries the identities and frames that the pass left behind.
    case superseded(Automatic)
    case ended(End, any Error)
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
  private let request: @MainActor () -> Request?
  private let report: @MainActor (Report) -> Void

  private var engine: Automatic
  private var schedule: ObservationSchedule
  private var running: (pass: ObservationSchedule.Pass, lease: PassLease)?
  private var cancelTimer: (@MainActor () -> Void)?
  private var subscribed = false
  private var polling = false
  private var stopping = false
  private var ended = false

  init(
    engine: Automatic, journal: FileJournal, connect: @escaping Manager.Connect,
    worker: SerialWorker, time: any LoopTime, sources: any ObservationSources,
    screens: @escaping @MainActor () -> [Display], held: @escaping @MainActor () -> Bool,
    locked: @escaping @MainActor () -> Bool,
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

  func receive(_ event: ObservationEvent) {
    guard !stopping, !ended else { return }
    let now = time.now
    schedule.receive(event, at: now)
    if let running, !schedule.isCurrent(running.pass) { running.lease.revoke() }
    if event == .wake || event == .unlocked { engine.restartSettling(at: now) }
    if case .notifications(let working) = event {
      if !working && !polling { report(.polling) }
      polling = !working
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
      sources.start(engine.process) { [weak self] in self?.receive($0) }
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
    guard let pass = schedule.begin(at: now) else { return }
    guard let request = request() else { return stop() }
    let lease = PassLease()
    running = (pass, lease)
    let work = Self.work(
      engine, displays, request, lease: lease, connect: connect, journal: journal, time: time)
    let worker = worker
    Task {
      let result: Result
      do { result = try await worker.run(work) } catch { result = .ended(.failed, error) }
      finish(pass, result, displays: displays, request: request)
    }
  }

  private func finish(
    _ pass: ObservationSchedule.Pass, _ result: Result, displays: [Display], request: Request
  ) {
    running = nil
    if case .ended(let reason, let error) = result {
      if reason != .exited { report(.failure(error)) }
      return end(reason)
    }
    if stopping { return end(.stopped) }
    // The change may be visible here before its event arrives.
    if screens() != displays { schedule.receive(.displays, at: time.now) }
    if locked() { schedule.receive(.locked, at: time.now) }
    var outcome = ObservationSchedule.Outcome.incomplete
    if case .complete(let next, let wrote, _) = result {
      outcome = .complete(wrote: wrote, settling: next.settling)
    }
    let decision = schedule.finish(pass, outcome, at: time.now)
    switch (decision, result) {
    case (.commit, .complete(let next, let wrote, let focusFailure)):
      let changed = wrote || next.plan.map(\.target) != engine.plan.map(\.target)
      engine = next
      report(
        .update(
          Update(
            engine: next, displays: displays, request: request, changed: changed,
            focusFailure: focusFailure)))
    case (.retry(let attempt), .incomplete(let error)):
      report(.retry(attempt, error, request))
    case (.exhausted, .incomplete(let error)):
      report(.retry(ObservationSchedule.attempts, error, request))
      return end(.incomplete)
    case (_, .superseded(let stale)):
      engine.carry(stale, at: time.now)
      // Without a revoked lease, a window became unwritable during the pass.
      if case .retry(let attempt) = decision { report(.retry(attempt, MoveError.stale, request)) }
      if decision == .exhausted {
        report(.retry(ObservationSchedule.attempts, MoveError.stale, request))
        return end(.incomplete)
      }
    case (.discard, .complete(let stale, _, _)): engine.carry(stale, at: time.now)
    default: break
    }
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
    _ engine: Automatic, _ displays: [Display], _ request: Request, lease: PassLease,
    connect: @escaping Manager.Connect, journal: FileJournal, time: any LoopTime
  ) -> @Sendable () -> Result {
    {
      var backend: LeasedBackend?
      var next = engine
      do {
        try lease.check()
        let started = time.now
        let connection = try connect(engine.process, false)
        let read = started...max(started, time.now)
        let leased = LeasedBackend(connection, lease: lease)
        backend = leased
        try lease.check()
        let evidence = connection.evidence
        let results = try next.reflow(
          evidence, displays: displays, axis: request.axis, gap: request.gap, backend: leased,
          journal: journal, during: read)
        // The layout cannot use minimum sizes yet, so tiles would overlap and be written forever.
        if results.contains(where: \.refused) { return .ended(.failed, MoveError.refused) }
        var focusFailure: (any Error)?
        if request.direction != 0,
          let id = next.neighbor(of: evidence.focused, offset: request.direction)
        {
          try lease.check()
          // The layout is in place, so a refused focus change does not undo it.
          do { try connection.raise(id) } catch { focusFailure = error }
        }
        return .complete(next, wrote: leased.wrote, focusFailure: focusFailure)
      } catch is Superseded {
        return .superseded(next)
      } catch let error as AccessError where error.isPermissionLoss {
        return .ended(.denied, error)
      } catch AccessError.exited {
        return .ended(.exited, AccessError.exited)
      } catch {
        // After a move even a failed read leaves that window's position unknown.
        if backend?.wrote == true { return .ended(.failed, error) }
        switch error {
        case AccessError.incomplete, MoveError.stale: return .incomplete(error)
        default: return .ended(.failed, error)
        }
      }
    }
  }
}
