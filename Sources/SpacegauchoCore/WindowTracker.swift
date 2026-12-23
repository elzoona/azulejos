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

  public init(id: UInt32, frame: CGRect) {
    self.id = id
    self.frame = frame
  }
}

/// A complete sample contains every eligible window for this process.
public enum Evidence: Sendable {
  case terminated
  case incomplete
  case complete(windows: [WindowSample], focused: UInt32?, allowsTabReplacement: Bool)
}

public struct Slot: Identifiable, Equatable, Sendable {
  public let id: Int
  public let process: ProcessIdentity
  public fileprivate(set) var lastSeen: WindowSample
  fileprivate var misses = 0
  /// When the latest counted miss was read.
  fileprivate var missedAt: Duration?

  /// A pending slot keeps its place but has no target for native writes.
  public var binding: WindowSample? { misses == 0 ? lastSeen : nil }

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
}

public enum Change: Equatable, Sendable {
  case inserted(slot: Int, window: UInt32)
  case replaced(slot: Int, previous: UInt32, current: UInt32)
  case removed(slot: Int)
}

public struct WindowTracker: Sendable {
  public private(set) var slots: [Slot] = []
  public private(set) var revision: UInt64 = 0
  private var nextID = 1
  private let tolerance: CGFloat
  private let settleCycles = 3
  /// Misses closer together than this count once, so frequent reads cannot shorten the settle period.
  public static let settleSpacing = Duration.milliseconds(400)

  public init(frameTolerance: CGFloat = 2) {
    precondition(frameTolerance.isFinite && frameTolerance >= 0)
    tolerance = frameTolerance
  }

  /// Give every missing slot a full settle period from `now`, for example after the Mac wakes.
  public mutating func restartSettling(at now: Duration) {
    for index in slots.indices where slots[index].misses > 0 {
      slots[index].misses = 1
      slots[index].missedAt = now
    }
  }

  /// Observations arrive in discovery order. Reject stale cycles and malformed batches atomically.
  /// Pass the time the read took as `during`. Without it every complete miss counts.
  public mutating func observe(
    cycle: UInt64, applications: [(ProcessIdentity, Evidence)], intendedFrames: [Int: CGRect] = [:],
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
        changes += next.slots.filter { $0.process == process }.map { .removed(slot: $0.id) }
        next.slots.removeAll { $0.process == process }
        continue
      }
      guard case .complete(let windows, let focused, let allowsTabs) = evidence else { continue }
      let ids = Set(windows.map(\.id))
      guard ids.count == windows.count else { throw ObservationError.duplicateWindow }
      changes += next.reconcile(
        process, windows, focused: allowsTabs ? focused : nil, intendedFrames: intendedFrames,
        during: read)
    }
    next.revision = cycle
    self = next
    return changes
  }

  private mutating func reconcile(
    _ process: ProcessIdentity, _ windows: [WindowSample], focused: UInt32?,
    intendedFrames: [Int: CGRect], during read: ClosedRange<Duration>?
  ) -> [Change] {
    var available = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
    var missing: [Int] = []
    for index in slots.indices where slots[index].process == process {
      if let sample = available.removeValue(forKey: slots[index].lastSeen.id) {
        slots[index].lastSeen = sample
        slots[index].misses = 0
      } else {
        slots[index].miss(during: read)
        missing.append(index)
      }
    }

    if missing.count == 1, let index = missing.first, available.count == 1,
      let candidate = available.values.first, candidate.id == focused,
      matches(intendedFrames[slots[index].id] ?? slots[index].lastSeen.frame, candidate.frame)
    {
      let previous = slots[index].lastSeen.id
      slots[index].lastSeen = candidate
      slots[index].misses = 0
      return [.replaced(slot: slots[index].id, previous: previous, current: candidate.id)]
    }

    // Count complete misses, never elapsed cycle numbers or timeouts.
    let expired = missing.filter { slots[$0].misses > settleCycles }
    var changes = expired.map { Change.removed(slot: slots[$0].id) }
    for index in expired.reversed() { slots.remove(at: index) }
    guard missing.count == expired.count else { return changes }

    for window in windows where available[window.id] != nil {
      slots.append(Slot(id: nextID, process: process, lastSeen: window))
      changes.append(.inserted(slot: nextID, window: window.id))
      nextID += 1
    }
    return changes
  }

  private func matches(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
      && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
  }
}

public enum ObservationError: Error {
  case staleCycle, duplicateProcess, duplicateWindow
}
