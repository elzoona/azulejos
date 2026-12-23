import CoreGraphics
import os

/// Why the loop should look again. Events never carry window data, so a late or duplicated event
/// can only cost one extra read.
public enum ObservationEvent: Equatable, Sendable {
  /// A window or the selected application changed.
  case changed
  /// A keyboard command is waiting for a pass.
  case command
  case displays, sleep, wake
  /// The screen is locked, another user is active or every display is off. Windows may be missing
  /// from reads until this ends.
  case locked, unlocked
  /// Whether window notifications are working. Polling runs faster without them.
  case notifications(Bool)
}

/// Decides when the next pass runs and whether its result still counts. It holds no clock: callers
/// pass the current time with every call.
public struct ObservationSchedule: Sendable {
  /// Wait for a burst to pause, but never longer than `burstLimit` after its first event.
  public static let quiet = Duration.milliseconds(50)
  public static let burstLimit = Duration.milliseconds(200)
  /// Rest between event passes, so constant events cost at most five passes a second.
  public static let rest = Duration.milliseconds(200)
  /// The settle and retry interval. It also follows a pass that wrote, because our own writes send
  /// events and an app that resists its frame must not be written faster than this.
  public static let interval = WindowTracker.settleSpacing
  /// Backstop for lost notifications while they are working.
  public static let fallback = Duration.seconds(2)
  /// Displays often disappear and return in steps after a wake or reconnection.
  public static let displayQuiet = Duration.milliseconds(500)
  public static let displayLimit = Duration.seconds(2)
  /// How often to check again while a mouse button is down or no display is available.
  public static let hold = Duration.milliseconds(100)
  public static let attempts = 4

  public struct Pass: Equatable, Sendable { let generation: UInt64 }

  public enum Outcome: Sendable {
    case complete(wrote: Bool, settling: Bool)
    case incomplete
  }

  public enum Decision: Equatable, Sendable {
    case commit, discard
    case retry(Int)
    case exhausted
  }

  private struct Burst {
    var first: Duration
    var last: Duration

    func due(quiet: Duration, limit: Duration) -> Duration { min(last + quiet, first + limit) }

    static func extend(_ burst: inout Burst?, at now: Duration) {
      burst = Burst(first: burst?.first ?? now, last: now)
    }
  }

  private var generation: UInt64 = 0
  private var running = false
  private var suspended = false
  /// Set by events and corrected by whoever checks the session, since an event can be lost.
  public private(set) var locked = false
  private var notified = false
  private var settling = false
  private var failures = 0
  private var changes: Burst?
  private var displays: Burst?
  private var command = false
  /// When the latest pass ended, or nil before the first.
  private var finished: Duration?
  private var rested: Duration
  private var earliest: Duration

  public init(at now: Duration) {
    rested = now
    earliest = now
  }

  /// When the next pass is due, or nil while one runs or the Mac sleeps. While locked no pass
  /// starts, and this is when to check whether that is still so.
  public var deadline: Duration? {
    guard !running, !suspended else { return nil }
    if locked { return earliest }
    // No read or write is useful until the display arrangement settles.
    if let displays {
      return max(earliest, displays.due(quiet: Self.displayQuiet, limit: Self.displayLimit))
    }
    if command { return earliest }
    guard let finished else { return earliest }
    let calm = notified && !settling && failures == 0
    var due = finished + (calm ? Self.fallback : Self.interval)
    if let changes {
      due = min(due, max(rested, changes.due(quiet: Self.quiet, limit: Self.burstLimit)))
    }
    return max(earliest, due)
  }

  public mutating func receive(_ event: ObservationEvent, at now: Duration) {
    switch event {
    case .changed: Burst.extend(&changes, at: now)
    case .command: command = true
    case .notifications(let working):
      // Look again once subscribed, since the first read may have come before that.
      if working && !notified { Burst.extend(&changes, at: now) }
      notified = working
    case .displays:
      generation += 1
      Burst.extend(&displays, at: now)
    case .sleep:
      generation += 1
      suspended = true
    case .wake:
      generation += 1
      suspended = false
      failures = 0
      displays = Burst(first: now, last: now)
    case .locked:
      guard !locked else { return }
      generation += 1
      locked = true
      hold(at: now)
    case .unlocked:
      guard locked else { return }
      generation += 1
      locked = false
      failures = 0
      earliest = now
      displays = Burst(first: now, last: now)
    }
  }

  /// Wait for the mouse button, a display or the end of a lock without losing what was requested.
  public mutating func hold(at now: Duration) {
    earliest = now + (locked ? Self.fallback : Self.hold)
  }

  /// Start the due pass. Requests that arrive after this belong to the next one.
  public mutating func begin(at now: Duration) -> Pass? {
    guard !locked, let deadline, deadline <= now else { return nil }
    generation += 1
    running = true
    changes = nil
    displays = nil
    command = false
    return Pass(generation: generation)
  }

  public func isCurrent(_ pass: Pass) -> Bool { running && pass.generation == generation }

  public mutating func finish(_ pass: Pass, _ outcome: Outcome, at now: Duration) -> Decision {
    let current = isCurrent(pass)
    running = false
    finished = now
    rested = now + Self.rest
    guard current else {
      earliest = now
      return .discard
    }
    switch outcome {
    case .complete(let wrote, let settling):
      failures = 0
      self.settling = settling
      earliest = now
      if wrote { rested = now + Self.interval }
      return .commit
    case .incomplete:
      failures += 1
      // Events must not use up the attempts early.
      earliest = now + Self.interval
      return failures >= Self.attempts ? .exhausted : .retry(failures)
    }
  }
}

/// Permission for one pass to write. The main actor revokes it and the worker checks it.
public final class PassLease: Sendable {
  private let valid = OSAllocatedUnfairLock(initialState: true)
  public init() {}
  public func revoke() { valid.withLock { $0 = false } }
  public func check() throws {
    guard valid.withLock({ $0 }) else { throw Superseded() }
  }
}

/// The pass lost its lease, or a window it was about to write can no longer be written. Windows it
/// already moved keep their journal entries.
public struct Superseded: Error {
  public init() {}
}

/// Checks the lease before every move and remembers whether any move started.
public final class LeasedBackend: WindowBackend {
  private let backend: WindowBackend
  private let lease: PassLease
  public private(set) var wrote = false

  public init(_ backend: WindowBackend, lease: PassLease) {
    self.backend = backend
    self.lease = lease
  }

  public func exclusion(_ id: UInt32) throws -> Exclusion? { try backend.exclusion(id) }
  public func frame(_ id: UInt32) throws -> CGRect { try backend.frame(id) }

  public func move(_ id: UInt32, to frame: CGRect) throws {
    try lease.check()
    wrote = true
    try backend.move(id, to: frame)
  }
}
