import Foundation

/// One explicitly opted-in process. Each complete snapshot advances one revision.
public struct Automatic: Sendable {
  public let process: ProcessIdentity
  public private(set) var tracker: WindowTracker
  public private(set) var layout: Layout
  /// Where each slot's window was last put, whether or not the pass that did it still counted.
  private var intended: [Int: CGRect] = [:]
  /// Tiles of recently retired windows, kept while a new window in the same place may be waiting.
  private var vacated: [UInt32: CGRect] = [:]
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

  /// Missing slots keep their place until enough separate reads agree. Excluded ones do not settle.
  public var settling: Bool { tracker.isSettling }

  public mutating func restartSettling(at now: Duration) { tracker.restartSettling(at: now) }

  /// Keep what a discarded pass left behind: the windows it identified and the frames it wrote.
  /// Without this a tab change before the next pass would look like a new window in our own tile.
  public mutating func carry(_ stale: Automatic, at now: Duration) {
    tracker.carry(stale.tracker, at: now)
    intended.merge(stale.intended) { _, written in written }
    vacated = stale.vacated
  }

  /// Keep the first pre-tiling frame across every reflow, even when the physical ID changes.
  ///
  /// Nothing changes if this throws, except for `Superseded`. Then the identities and written frames
  /// are kept for `carry`, and the layout and plan are those of the last complete pass.
  ///
  /// Returns every window it wrote. A refused size is not an error here. The caller decides.
  @discardableResult
  public mutating func reflow(
    _ evidence: Evidence, displays: [Display], axis: Axis, gap: CGFloat, backend: WindowBackend,
    journal: Journal, during read: ClosedRange<Duration>? = nil
  ) throws -> [MoveResult] {
    guard !displays.isEmpty, tracker.slots.allSatisfy({ $0.process == process }) else {
      throw MoveError.invalid
    }
    switch evidence {
    case .complete, .hidden: break
    case .incomplete, .terminated: throw MoveError.invalid
    }
    var next = self
    let changes = try next.tracker.observe(
      cycle: tracker.revision + 1, applications: [(process, evidence)], intendedFrames: intended,
      during: read)
    let slots = next.tracker.slots
    next.layout.update(slots, displays: displays, focused: evidence.focused)
    next.plan = next.layout.plan(slots, displays: displays, axis: axis, gap: gap)
    guard next.plan.count == slots.filter({ $0.binding != nil }).count else {
      throw MoveError.invalid
    }
    next.intended = intended.filter { id, _ in slots.contains { $0.id == id } }
    for slot in tracker.slots where next.intended[slot.id] == nil {
      next.vacated[slot.lastSeen.id] = intended[slot.id]
    }
    let prior = try journal.load()
    guard prior.sessions.allSatisfy({ $0.process == process }) else { throw MoveError.pending }
    let originals = next.originals(prior[process], after: changes, from: self)
    if !next.settling { next.vacated = [:] }
    var saved = originals
    var writes: [Placement] = []
    for item in next.plan {
      guard item.window.frame != item.target else {
        next.intended[item.slot] = item.target
        continue
      }
      guard displays.contains(where: { $0.area.intersects(item.window.frame) }),
        try backend.exclusion(item.window.id) == nil,
        try backend.frame(item.window.id) == item.window.frame
      else { throw MoveError.stale }
      if !saved.contains(where: { $0.id == item.window.id }) { saved.append(item.window) }
      writes.append(item)
    }
    var record = prior
    record[process] = saved
    if record != prior { try journal.save(record) }
    var results: [MoveResult] = []
    do {
      for item in writes {
        guard Self.writable(item.window.id, backend) else { throw Superseded() }
        try backend.move(item.window.id, to: item.target)
        let frame = try backend.frame(item.window.id)
        if frame != item.target {
          // The user may have minimized it or made it fullscreen during the write.
          guard Self.writable(item.window.id, backend) else { throw Superseded() }
          guard frame.origin == item.target.origin else { throw MoveError.failed }
        }
        next.intended[item.slot] = frame
        results.append(
          MoveResult(
            move: Move(process: process, window: item.window, target: item.target), frame: frame))
      }
    } catch let error as Superseded {
      tracker = next.tracker
      intended = next.intended
      vacated = next.vacated
      throw error
    }
    self = next
    return results
  }

  /// A window whose state cannot be read is not written. The next pass finds out why.
  private static func writable(_ id: UInt32, _ backend: WindowBackend) -> Bool {
    do { return try backend.exclusion(id) == nil } catch { return false }
  }

  /// Follow identity changes in the saved originals. A window that first appears exactly in a tile,
  /// such as the tab left behind when another is dragged out, takes the original of that tile. Its
  /// own frame is one of ours and must not be saved as an original.
  private func originals(
    _ saved: [WindowSample], after changes: [Change], from previous: Automatic
  ) -> [WindowSample] {
    var result = saved
    var tiles = vacated
    for slot in previous.tracker.slots { tiles[slot.lastSeen.id] = previous.intended[slot.id] }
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
          let frame = tracker.slots.first(where: { $0.id == id })?.lastSeen.frame,
          let original = saved.first(where: { entry in
            tiles[entry.id].map { tracker.matches($0, frame) } ?? false
          })
        else { continue }
        result.append(WindowSample(id: window, frame: original.frame))
      case .removed: break
      }
    }
    return result
  }
}
