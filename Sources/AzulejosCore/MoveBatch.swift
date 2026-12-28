import CoreGraphics

public struct Move: Equatable, Sendable {
  public let process: ProcessIdentity
  /// Where the window was when the move was planned. It must still be there.
  public let window: WindowSample
  public let target: CGRect

  public init(process: ProcessIdentity, window: WindowSample, target: CGRect) {
    self.process = process
    self.window = window
    self.target = target
  }
}

public struct MoveResult: Equatable, Sendable {
  public let move: Move
  /// Read back after the move.
  public let frame: CGRect

  /// A previous write is unresolved. No new move was attempted.
  public let deferred: Bool

  public init(move: Move, frame: CGRect, deferred: Bool = false) {
    self.deferred = deferred
    self.move = move
    self.frame = frame
  }

  /// The app kept another size. The window's top-left corner is where it was asked to be.
  public var refused: Bool { !deferred && frame != move.target }
}

/// Moves across processes that all happen or are undone. They share one lease and the displays
/// they were planned for. Whoever holds the lease revokes it when the displays change.
public struct MoveBatch: Sendable {
  public let moves: [Move]
  public let displays: [Display]

  public init(_ moves: [Move], displays: [Display]) {
    self.moves = moves
    self.displays = displays
  }

  /// Returns one result per move, in order.
  ///
  /// `record` is what the caller already saved for windows it still manages. Anything else on disk
  /// is unresolved recovery and stops the batch. If this throws, the journal still has every window
  /// that could not be put back.
  public func apply(
    continuing record: RecoveryRecord = RecoveryRecord(), connect: Connect, journal: Journal,
    lease: PassLease
  ) throws -> [MoveResult] {
    guard try journal.load() == record else { throw MoveError.pending }
    let waiting = Set(
      moves.filter { record.waiting(for: $0.process, window: $0.window, on: displays) }.map {
        $0.window.id
      })
    let backends = try check(connect, lease, record, waiting)
    var saved = record
    for move in moves where move.window.frame != move.target {
      if !saved[move.process].contains(where: { $0.id == move.window.id }) {
        var original = move.window
        original.place = original.frame
        saved[move.process].append(original)
      }
    }
    // Save all originals before the first move, but mark only the call that
    // is about to start. A crash cannot leave later windows falsely armed.
    var armed = record
    var hasOriginals = saved == record
    try lease.check()
    var started: [Move] = []
    let results: [MoveResult]
    do {
      results = try moves.map { move in
        if waiting.contains(move.window.id) {
          return MoveResult(move: move, frame: move.window.frame, deferred: true)
        }
        guard move.window.frame != move.target, let backend = backends[move.process] else {
          return MoveResult(move: move, frame: move.window.frame)
        }
        guard let index = saved[move.process].firstIndex(where: { $0.id == move.window.id }) else {
          throw MoveError.invalid
        }
        saved[move.process][index].clearMarker()
        var next = saved
        if backend.canQueueWrites {
          next[move.process][index].pendingSource = move.window.frame
          next[move.process][index].pendingTarget = move.target
          next[move.process][index].awaitingWrite = true
        }
        if backend.canQueueWrites ? next != armed : !hasOriginals {
          try lease.check()
          try journal.replace(armed, with: next)
          armed = next
          hasOriginals = true
        }
        // Earlier writes and the journal sync may have taken long enough for a drag.
        guard try backend.frame(move.window.id) == move.window.frame else { throw MoveError.stale }
        if let reason = try backend.exclusion(move.window.id) { throw MoveError.excluded(reason) }
        started.append(move)
        let frame = try write(move, backend)
        // Saved with the next move or after the last one. Until then the marker has it.
        saved[move.process][index].place = frame
        return MoveResult(move: move, frame: frame)
      }
    } catch {
      let uncertain = (error as? any WindowWriteError)?.mayApplyLater == true ? started.last : nil
      if !started.isEmpty || armed != record {
        undo(started, armed, continuing: record, backends, journal, uncertain: uncertain)
      }
      throw error
    }
    if saved != armed { try journal.replace(armed, with: saved) }
    return results
  }

  /// Everything that can be known before the first write.
  private func check(
    _ connect: Connect, _ lease: PassLease, _ record: RecoveryRecord, _ waiting: Set<UInt32>
  ) throws -> [ProcessIdentity: any WindowBackend] {
    guard !moves.isEmpty, Set(moves.map(\.window.id)).count == moves.count,
      moves.allSatisfy({ move in
        // A window can be left outside every display when one is disconnected. It may be brought back
        // once its original is saved, because then that frame is not taken for one.
        move.target.isUsable && isVisible(move.target)
          && (displays.restorationDisplay(for: move.window.frame) != nil
            || record[move.process].contains { $0.id == move.window.id })
      })
    else { throw MoveError.invalid }
    var backends: [ProcessIdentity: any WindowBackend] = [:]
    for move in moves where !waiting.contains(move.window.id) {
      try lease.check()
      let backend =
        try backends[move.process] ?? LeasedBackend(connect(move.process), lease: lease)
      backends[move.process] = backend
      guard try backend.exclusion(move.window.id) == nil,
        try backend.frame(move.window.id) == move.window.frame
      else { throw MoveError.stale }
    }
    return backends
  }

  private func isVisible(_ frame: CGRect) -> Bool {
    displays.contains { $0.area.intersects(frame) }
  }

  private func write(_ move: Move, _ backend: any WindowBackend) throws -> CGRect {
    try backend.move(move.window.id, to: move.target, within: nil)
    let frame = try backend.frame(move.window.id)
    guard frame != move.target else { return frame }
    // The user may have minimized it or made it fullscreen during the write.
    if let reason = try backend.exclusion(move.window.id) { throw MoveError.excluded(reason) }
    guard abs(frame.minX - move.target.minX) <= Self.rounding,
      abs(frame.minY - move.target.minY) <= Self.rounding
    else {
      throw MoveError.misplaced(
        wanted: move.target, got: frame, area: displays.area(holding: move.target))
    }
    return frame
  }
  /// An app may round a position. More than this is another position.
  private static let rounding: CGFloat = 2

  /// Put back what this batch moved and retire the entries it added. The lease still applies, so
  /// after a display change this only confirms windows that did not move. An app that no longer
  /// answers keeps its own entries and does not stop the others.
  private func undo(
    _ started: [Move], _ saved: RecoveryRecord, continuing record: RecoveryRecord,
    _ backends: [ProcessIdentity: any WindowBackend], _ journal: Journal, uncertain: Move?
  ) {
    var remaining = saved
    if let uncertain,
      let index = remaining[uncertain.process].firstIndex(where: { $0.id == uncertain.window.id })
    {
      remaining[uncertain.process][index].awaitingWrite = true
    }
    for move in moves {
      if move == uncertain || record.waiting(for: move.process, window: move.window, on: displays) {
        continue
      }
      let index = remaining[move.process].firstIndex { $0.id == move.window.id }
      if let index, move.window.frame != move.target {
        remaining[move.process][index].clearMarker()
      }
      if started.contains(move) {
        var window = move.window
        guard let backend = backends[move.process],
          (try? Moves.putBack(&window, backend, displays)) != nil
        else {
          if let index { remaining[move.process][index].place = nil }
          continue
        }
        if let index { remaining[move.process][index].place = window.frame }
      }
      // An older entry holds the first original, which is not where this batch found the window.
      guard !record[move.process].contains(where: { $0.id == move.window.id }) else { continue }
      remaining[move.process].removeAll { $0.id == move.window.id }
    }
    // If cleanup fails, the durable intent remains conservative.
    if remaining != saved { try? journal.replace(saved, with: remaining) }
  }
}
