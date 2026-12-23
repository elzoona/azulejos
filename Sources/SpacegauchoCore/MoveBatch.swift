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

  /// The app kept another size. The window is at its target's top-left corner.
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
    let backends = try check(connect, lease)
    var saved = record
    for move in moves where move.window.frame != move.target {
      if !saved[move.process].contains(where: { $0.id == move.window.id }) {
        saved[move.process].append(move.window)
      }
    }
    try lease.check()
    if saved != record { try journal.save(saved) }
    var started: [Move] = []
    do {
      return try moves.map { move in
        guard move.window.frame != move.target, let backend = backends[move.process] else {
          return MoveResult(move: move, frame: move.window.frame)
        }
        guard try backend.exclusion(move.window.id) == nil else { throw MoveError.excluded }
        started.append(move)
        return MoveResult(move: move, frame: try Self.write(move, backend))
      }
    } catch {
      undo(started, saved, continuing: record, backends, journal)
      throw error
    }
  }

  /// Everything that can be known before the first write.
  private func check(
    _ connect: Connect, _ lease: PassLease
  ) throws -> [ProcessIdentity: any WindowBackend] {
    guard !moves.isEmpty, Set(moves.map(\.window.id)).count == moves.count,
      moves.allSatisfy({ $0.target.isUsable && isVisible($0.target) && isVisible($0.window.frame) })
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

  private static func write(_ move: Move, _ backend: any WindowBackend) throws -> CGRect {
    try backend.move(move.window.id, to: move.target)
    let frame = try backend.frame(move.window.id)
    guard frame != move.target else { return frame }
    // The user may have minimized it or made it fullscreen during the write.
    guard try backend.exclusion(move.window.id) == nil else { throw MoveError.excluded }
    guard frame.origin == move.target.origin else { throw MoveError.failed }
    return frame
  }

  /// Put back what this batch moved and retire the entries it added. The lease still applies, so
  /// after a display change this only confirms windows that did not move. An app that no longer
  /// answers keeps its own entries and does not stop the others.
  private func undo(
    _ started: [Move], _ saved: RecoveryRecord, continuing record: RecoveryRecord,
    _ backends: [ProcessIdentity: any WindowBackend], _ journal: Journal
  ) {
    var remaining = saved
    for move in moves {
      if started.contains(move) {
        guard let backend = backends[move.process],
          (try? Moves.putBack(move.window, backend)) != nil
        else { continue }
      }
      // An older entry holds the first original, which is not where this batch found the window.
      guard !record[move.process].contains(where: { $0.id == move.window.id }) else { continue }
      remaining[move.process].removeAll { $0.id == move.window.id }
    }
    // If this fails, extra entries stay. They describe windows that are already back.
    if remaining != saved { try? journal.save(remaining) }
  }
}
