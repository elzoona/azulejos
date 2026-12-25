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

  public init(move: Move, frame: CGRect) {
    self.move = move
    self.frame = frame
  }

  /// The app kept another size. The window's top-left corner is where it was asked to be.
  public var refused: Bool { frame != move.target }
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
    let backends = try check(connect, lease, record)
    var saved = record
    for move in moves where move.window.frame != move.target {
      if !saved[move.process].contains(where: { $0.id == move.window.id }) {
        saved[move.process].append(move.window)
      }
    }
    // A crash or a full disk after AX times out must leave sufficient evidence
    // to distinguish an earlier tile from delivery of the requested frame.
    var armed = saved
    for move in moves where move.window.frame != move.target {
      guard let index = saved[move.process].firstIndex(where: { $0.id == move.window.id }) else {
        continue
      }
      if let target = saved[move.process][index].pendingTarget, move.window.frame != target {
        throw MoveError.awaitingWrite
      }
      saved[move.process][index].pendingTarget = nil
      saved[move.process][index].awaitingWrite = nil
      if backends[move.process]?.canQueueWrites == true {
        armed[move.process][index].pendingTarget = move.target
        armed[move.process][index].awaitingWrite = true
      }
    }
    try lease.check()
    if armed != record { try journal.replace(record, with: armed) }
    var started: [Move] = []
    let results: [MoveResult]
    do {
      results = try moves.map { move in
        guard move.window.frame != move.target, let backend = backends[move.process] else {
          return MoveResult(move: move, frame: move.window.frame)
        }
        // Earlier writes and the journal sync may have taken long enough for a drag.
        guard try backend.frame(move.window.id) == move.window.frame else { throw MoveError.stale }
        if let reason = try backend.exclusion(move.window.id) { throw MoveError.excluded(reason) }
        started.append(move)
        return MoveResult(move: move, frame: try write(move, backend))
      }
    } catch {
      let uncertain = (error as? any WindowWriteError)?.mayApplyLater == true ? started.last : nil
      undo(started, armed, continuing: record, backends, journal, uncertain: uncertain)
      throw error
    }
    if saved != armed { try journal.replace(armed, with: saved) }
    return results
  }

  /// Everything that can be known before the first write.
  private func check(
    _ connect: Connect, _ lease: PassLease, _ record: RecoveryRecord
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
    for move in moves {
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
      if move == uncertain { continue }
      if let index = remaining[move.process].firstIndex(where: { $0.id == move.window.id }),
        move.window.frame != move.target
      {
        remaining[move.process][index].pendingTarget = nil
        remaining[move.process][index].awaitingWrite = nil
      }
      if started.contains(move) {
        guard let backend = backends[move.process],
          (try? Moves.putBack(move.window, backend, displays)) != nil
        else { continue }
      }
      // An older entry holds the first original, which is not where this batch found the window.
      guard !record[move.process].contains(where: { $0.id == move.window.id }) else { continue }
      remaining[move.process].removeAll { $0.id == move.window.id }
    }
    // If cleanup fails, the durable intent remains conservative.
    if remaining != saved { try? journal.replace(saved, with: remaining) }
  }
}
