import Foundation

/// One explicitly opted-in process. Each complete snapshot advances one revision.
public struct Automatic: Sendable {
  public let process: ProcessIdentity
  public private(set) var tracker: WindowTracker
  public private(set) var layout: Layout
  private var intended: [Int: CGRect] = [:]
  public private(set) var plan: [Placement] = []

  public init(
    process: ProcessIdentity, tracker: WindowTracker = WindowTracker(), layout: Layout = Layout()
  ) {
    self.process = process
    self.tracker = tracker
    self.layout = layout
  }

  public func neighbor(of focused: UInt32?, offset: Int) -> UInt32? {
    let ids = plan.map { $0.window.id }
    guard !ids.isEmpty else { return nil }
    guard let focused, let index = ids.firstIndex(of: focused) else {
      return offset < 0 ? ids.last : ids.first
    }
    return ids[(index + offset % ids.count + ids.count) % ids.count]
  }

  /// Missing slots keep their place until enough separate reads agree.
  public var settling: Bool { tracker.slots.contains { $0.binding == nil } }

  public mutating func restartSettling(at now: Duration) { tracker.restartSettling(at: now) }

  /// Keep the first pre-tiling frame across every reflow, even when the physical ID changes.
  public mutating func reflow(
    windows: [WindowSample], focused: UInt32?, displays: [Display],
    axis: Axis, gap: CGFloat, backend: WindowBackend, journal: Journal,
    during read: ClosedRange<Duration>? = nil
  ) throws {
    guard !displays.isEmpty, tracker.slots.allSatisfy({ $0.process == process }) else {
      throw MoveError.invalid
    }
    var next = self
    let changes = try next.tracker.observe(
      cycle: tracker.revision + 1,
      applications: [
        (process, .complete(windows: windows, focused: focused, allowsTabReplacement: true))
      ], intendedFrames: intended, during: read)
    let slots = next.tracker.slots
    next.layout.update(slots, displays: displays, focused: focused)
    next.plan = next.layout.plan(slots, displays: displays, axis: axis, gap: gap)
    guard next.plan.count == slots.filter({ $0.binding != nil }).count else {
      throw MoveError.invalid
    }
    next.intended = intended.filter { id, _ in slots.contains { $0.id == id } }
    for tile in next.plan { next.intended[tile.slot] = tile.target }
    let prior = try journal.load()
    guard prior == nil || prior?.process == process else { throw MoveError.pending }
    var originals = prior?.originals ?? []
    for change in changes {
      if case .replaced(_, let previous, let current) = change,
        let index = originals.firstIndex(where: { $0.id == previous }),
        !originals.contains(where: { $0.id == current })
      {
        originals[index] = WindowSample(id: current, frame: originals[index].frame)
      }
    }
    let writes = next.plan.filter { $0.window.frame != $0.target }
    for item in writes {
      guard displays.contains(where: { $0.area.intersects(item.window.frame) }),
        try backend.frame(item.window.id) == item.window.frame
      else { throw MoveError.stale }
      if !originals.contains(where: { $0.id == item.window.id }) { originals.append(item.window) }
    }
    if !originals.isEmpty && originals != prior?.originals {
      try journal.save(Session(process: process, originals: originals))
    }
    for item in writes {
      try backend.move(item.window.id, to: item.target)
      guard try backend.frame(item.window.id) == item.target else { throw MoveError.failed }
    }
    self = next
  }
}
