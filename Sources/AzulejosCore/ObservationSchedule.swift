import CoreGraphics
import os

/// Why the loop should look again. Events never carry window data, so a late or duplicated event
/// can only cost one extra read.
public enum ObservationEvent: Equatable, Sendable {
  /// A window of one app changed, or the app was shown, hidden or activated.
  case app(ProcessIdentity)
  /// Any app may have changed.
  case changed
  /// A display shows another Space, or is about to.
  case space
  /// An app was launched or exited, or the user changed which ones are managed.
  case apps
  /// A keyboard command is waiting for a pass.
  case command
  /// The pointer moves with a mouse button down. No window need have changed, as when a tab is
  /// dragged, so this asks for no pass.
  case drag
  case displays, sleep, wake
  /// The screen is locked, another user is active or every display is off. Windows may be missing
  /// from reads until this ends.
  case locked, unlocked
  /// Whether window notifications of one app are working. It is polled faster without them.
  case notifications(ProcessIdentity, Bool)
}

/// Decides when the next pass runs, which apps it reads and whether its result still counts. It
/// holds no clock: callers pass the current time with every call.
///
/// An event of one app only makes that app due. This is safe because a pass never writes a window
/// that it did not read, and because every app is read again after a while without any event.
public struct ObservationSchedule: Sendable {
  /// Wait for a burst to pause, but never longer than `burstLimit` after its first event.
  public static let quiet = Duration.milliseconds(50)
  public static let burstLimit = Duration.milliseconds(200)
  /// Rest between event passes, so constant events cost at most five passes a second.
  public static let rest = Duration.milliseconds(200)
  /// The settle interval and the first retry delay. It also follows a pass that wrote, because our
  /// own writes send events and an app that resists its frame must not be written faster than this.
  public static let interval = WindowTracker.settleSpacing
  /// The retry delay doubles up to this with every failure in a row.
  public static let longestRetry = Duration.seconds(30)
  /// Backstop for lost notifications while they are working.
  public static let fallback = Duration.seconds(2)
  /// Polls without a reason may not cost more than one read in this time, however many apps run.
  public static let share = Duration.milliseconds(250)
  /// A pass reads no more apps than this without a reason, so an event never waits for all of them.
  public static let pollLimit = 8
  /// Displays often disappear and return in steps after a wake or reconnection.
  public static let displayQuiet = Duration.milliseconds(500)
  public static let displayLimit = Duration.seconds(2)
  /// macOS reports a Space change while the slide still runs. The Rust app found this long enough.
  public static let slide = Duration.milliseconds(700)
  /// How often to check again while a mouse button is down, a Space slides, Mission Control is
  /// open or no display is available.
  public static let hold = Duration.milliseconds(100)

  public struct Pass: Equatable, Sendable {
    let generation: UInt64
    /// The apps to read.
    public let reads: Set<ProcessIdentity>
    /// Apps that failed a moment ago and should be left alone.
    public let resting: Set<ProcessIdentity>
    /// Those of them that are read because of an event. The others are only polled.
    public let changed: Set<ProcessIdentity>
  }

  /// What a pass that ran to its end did.
  public struct Outcome: Sendable {
    public var read: Set<ProcessIdentity>
    public var failed: Set<ProcessIdentity>
    /// Apps of which another read soon can decide something.
    public var settling: Set<ProcessIdentity>
    /// Those of them with a window that seems to have closed.
    public var closing: Set<ProcessIdentity>
    public var wrote: Bool

    public init(
      read: Set<ProcessIdentity> = [], failed: Set<ProcessIdentity> = [],
      settling: Set<ProcessIdentity> = [], closing: Set<ProcessIdentity> = [],
      wrote: Bool = false
    ) {
      self.read = read
      self.failed = failed
      self.settling = settling
      self.closing = closing
      self.wrote = wrote
    }
  }

  public enum Decision: Equatable, Sendable { case commit, discard }

  private struct Burst {
    var first: Duration
    var last: Duration

    func due(quiet: Duration, limit: Duration) -> Duration { min(last + quiet, first + limit) }

    static func extend(_ burst: inout Burst?, at now: Duration) {
      burst = Burst(first: burst?.first ?? now, last: now)
    }
  }

  private struct App {
    var changes: Burst?
    var notified = false
    var settling = false
    var closing = false
    var failures = 0
    var retry = Duration.zero
    /// When the latest read ended, or nil before the first.
    var readAt: Duration?
  }

  private var apps: [ProcessIdentity: App] = [:]
  private var generation: UInt64 = 0
  private var running = false
  private var suspended = false
  /// Set by events and corrected by whoever checks the session, since an event can be lost.
  public private(set) var locked = false
  private var roster: Burst?
  private var displays: Burst?
  /// When a Space changed last, until the next pass.
  private var slide: Duration?
  private var command = false
  /// When the latest pass ended, or nil before the first.
  private var finished: Duration?
  private var rested: Duration
  private var earliest: Duration

  public init(at now: Duration) {
    rested = now
    earliest = now
  }

  /// The apps that are managed now. A new one is due at once.
  public mutating func manage(_ processes: some Sequence<ProcessIdentity>) {
    let old = apps
    apps = [:]
    for process in processes { apps[process] = old[process] ?? App() }
  }

  /// How often an app failed in a row.
  public func failures(of process: ProcessIdentity) -> Int { apps[process]?.failures ?? 0 }

  /// When the next pass is due, or nil while one runs or the Mac sleeps. While locked no pass
  /// starts, and this is when to check whether that is still so.
  public var deadline: Duration? {
    guard !running, !suspended else { return nil }
    if locked { return earliest }
    // No read or write is useful until the display arrangement settles.
    if let displays {
      return max(earliest, displays.due(quiet: Self.displayQuiet, limit: Self.displayLimit))
    }
    if let slide { return max(earliest, slide + Self.slide) }
    if command { return earliest }
    guard let finished else { return earliest }
    let polls = polls
    // Launch notifications can be lost too, and every pass looks at the running apps.
    var due = finished + polls.calm
    if let roster { due = min(due, start(of: roster)) }
    for app in apps.values { due = min(due, self.due(app, polls)) }
    return max(earliest, due)
  }

  private func start(of burst: Burst) -> Duration {
    max(rested, burst.due(quiet: Self.quiet, limit: Self.burstLimit))
  }

  /// How long apps go without a read, with and without working notifications.
  private var polls: (calm: Duration, unnotified: Duration) {
    let unnotified = apps.values.count { !$0.notified }
    return (
      max(Self.fallback, Self.share * apps.count), max(Self.interval, Self.share * unnotified)
    )
  }

  private func due(_ app: App, _ polls: (calm: Duration, unnotified: Duration)) -> Duration {
    // Events must not bring a retry forward.
    if app.failures > 0 { return app.retry }
    guard let readAt = app.readAt else { return rested }
    let poll =
      app.closing
      ? WindowTracker.closeSpacing
      : app.settling ? Self.interval : app.notified ? polls.calm : polls.unnotified
    let due = readAt + poll
    return app.changes.map { min(due, start(of: $0)) } ?? due
  }

  public mutating func receive(_ event: ObservationEvent, at now: Duration) {
    switch event {
    case .app(let process): change(process, at: now)
    case .changed: changeAll(at: now)
    case .space:
      generation += 1
      slide = now
      changeAll(at: now)
    case .apps: Burst.extend(&roster, at: now)
    case .command: command = true
    case .drag: break
    case .notifications(let process, let working):
      // Look again once subscribed, since the first read may have come before that.
      if working, apps[process]?.notified == false { change(process, at: now) }
      apps[process]?.notified = working
    case .displays:
      generation += 1
      Burst.extend(&displays, at: now)
      changeAll(at: now)
    case .sleep:
      generation += 1
      suspended = true
    case .wake:
      suspended = false
      restart(at: now)
    case .locked:
      guard !locked else { return }
      generation += 1
      locked = true
      hold(at: now)
    case .unlocked:
      guard locked else { return }
      locked = false
      earliest = now
      restart(at: now)
    }
  }

  private mutating func change(_ process: ProcessIdentity, at now: Duration) {
    guard var app = apps[process] else { return }
    Burst.extend(&app.changes, at: now)
    apps[process] = app
  }

  private mutating func changeAll(at now: Duration) {
    for process in apps.keys { change(process, at: now) }
  }

  private mutating func restart(at now: Duration) {
    generation += 1
    for process in apps.keys { apps[process]?.failures = 0 }
    changeAll(at: now)
    displays = Burst(first: now, last: now)
  }

  /// Wait for the mouse button, a display or the end of a lock without losing what was requested.
  public mutating func hold(at now: Duration) {
    earliest = now + (locked ? Self.fallback : Self.hold)
  }

  /// Start the due pass. Requests that arrive after this belong to the next one. A command also
  /// reads the app that has the keyboard, because it refers to what that shows now.
  public mutating func begin(at now: Duration, frontmost: ProcessIdentity? = nil) -> Pass? {
    guard !locked, let deadline, deadline <= now else { return nil }
    let polls = polls
    let resting = Set(apps.filter { $0.value.failures > 0 && $0.value.retry > now }.keys)
    var reads: Set<ProcessIdentity> = []
    var idle: [(process: ProcessIdentity, readAt: Duration)] = []
    for (process, app) in apps where !resting.contains(process) {
      if app.changes != nil || app.settling || app.failures > 0 || command && process == frontmost {
        reads.insert(process)
      } else if let readAt = app.readAt {
        if due(app, polls) <= now { idle.append((process, readAt)) }
      } else {
        reads.insert(process)
      }
    }
    idle.sort { ($0.readAt, $0.process.pid) < ($1.readAt, $1.process.pid) }
    reads.formUnion(idle.prefix(Self.pollLimit).map(\.process))
    generation += 1
    running = true
    roster = nil
    displays = nil
    slide = nil
    command = false
    let changed = reads.filter { apps[$0]?.changes != nil }
    for process in reads { apps[process]?.changes = nil }
    return Pass(generation: generation, reads: reads, resting: resting, changed: changed)
  }

  public func isCurrent(_ pass: Pass) -> Bool { running && pass.generation == generation }

  /// `outcome` is nil if the pass gave up because it lost its lease.
  public mutating func finish(_ pass: Pass, _ outcome: Outcome?, at now: Duration) -> Decision {
    let current = isCurrent(pass)
    running = false
    finished = now
    rested = now + Self.rest
    earliest = now
    guard current, let outcome else {
      // Nothing it read counts, and it proves nothing about an app that failed.
      for process in pass.reads { change(process, at: now) }
      return .discard
    }
    if outcome.wrote { rested = now + Self.interval }
    for process in pass.reads.union(outcome.read).union(outcome.failed) {
      guard var app = apps[process] else { continue }
      app.readAt = now
      if outcome.failed.contains(process) {
        app.failures += 1
        let doubled = Self.interval * (1 << min(app.failures - 1, 10))
        app.retry = now + min(doubled, Self.longestRetry)
      } else {
        app.failures = 0
        app.settling = outcome.settling.contains(process)
        app.closing = outcome.closing.contains(process)
      }
      apps[process] = app
    }
    return .commit
  }
}

/// Permission for one pass to write. The main actor revokes it and the worker checks it.
public final class PassLease: Sendable {
  private let valid = OSAllocatedUnfairLock(initialState: true)
  private let current: @Sendable () -> Bool
  public init(current: @escaping @Sendable () -> Bool = { true }) { self.current = current }
  public func revoke() { valid.withLock { $0 = false } }
  public func check() throws {
    guard valid.withLock({ $0 }) else { throw Superseded() }
    guard current() else {
      revoke()
      throw Superseded()
    }
  }
}

/// The pass lost its lease, or a window it was about to write can no longer be written. Windows it
/// already moved keep their journal entries.
public struct Superseded: Error {
  public init() {}
}

/// Checks the lease before every move and remembers where windows are.
public final class LeasedBackend: WindowBackend {
  private let backend: WindowBackend
  private let lease: PassLease
  /// Moves that started. One that failed may still have changed its window.
  public private(set) var moves = 0
  /// The latest frame of every window that was written, as far as it is known.
  public private(set) var frames: [UInt32: CGRect] = [:]

  public init(_ backend: WindowBackend, lease: PassLease) {
    self.backend = backend
    self.lease = lease
  }

  public var canQueueWrites: Bool { backend.canQueueWrites }
  public var steps: [String] { backend.steps }
  public func exclusion(_ id: UInt32) throws -> Exclusion? { try backend.exclusion(id) }
  public func frame(_ id: UInt32) throws -> CGRect {
    let frame = try backend.frame(id)
    if frames[id] != nil { frames[id] = frame }
    return frame
  }

  public func move(_ id: UInt32, to frame: CGRect, within area: CGRect?) throws {
    try lease.check()
    moves += 1
    try backend.move(id, to: frame, within: area)
    frames[id] = frame
  }
}
