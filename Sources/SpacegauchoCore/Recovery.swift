import Foundation

public struct Session: Codable, Equatable, Sendable {
  public let process: ProcessIdentity
  public let originals: [WindowSample]
  public init(process: ProcessIdentity, originals: [WindowSample]) {
    self.process = process
    self.originals = originals
  }
}

public enum MoveError: Error {
  case pending, stale, failed, invalid
  /// Minimized, hidden, fullscreen or otherwise excluded. It has to be shown before it can move.
  case excluded
}

public protocol WindowBackend {
  /// Read again just before a write. A window with an exclusion must not be moved.
  func exclusion(_ id: UInt32) throws -> Exclusion?
  func frame(_ id: UInt32) throws -> CGRect
  func move(_ id: UInt32, to frame: CGRect) throws
}

public protocol Journal {
  func load() throws -> Session?
  func save(_ session: Session?) throws
}

public enum Moves {
  /// macOS limits a resize to the space available at the window's current position. Shrink before
  /// moving so the window fits, then set the size again once it has arrived.
  public static func place(
    _ frame: CGRect, resize: (CGSize) throws -> Void, reposition: (CGPoint) throws -> Void
  ) throws {
    try resize(frame.size)
    try reposition(frame.origin)
    try resize(frame.size)
  }

  public static func apply(
    _ plan: [Placement], process: ProcessIdentity, backend: WindowBackend, journal: Journal
  ) throws {
    guard try journal.load() == nil else { throw MoveError.pending }
    guard !plan.isEmpty else { throw MoveError.invalid }
    for item in plan {
      guard try backend.exclusion(item.window.id) == nil,
        try backend.frame(item.window.id) == item.window.frame
      else { throw MoveError.stale }
    }
    let session = Session(process: process, originals: plan.map(\.window))
    try journal.save(session)
    do {
      for item in plan {
        guard try backend.exclusion(item.window.id) == nil else { throw MoveError.excluded }
        try backend.move(item.window.id, to: item.target)
        guard try backend.frame(item.window.id) == item.target else { throw MoveError.failed }
      }
    } catch {
      try? restore(session, backend: backend, journal: journal)
      throw error
    }
  }

  /// Excluded windows are left alone and stay in the journal. `MoveError.excluded` means that they
  /// are all that remains.
  public static func restore(_ session: Session, backend: WindowBackend, journal: Journal) throws {
    guard try journal.load() == session else { throw MoveError.stale }
    var remaining: [WindowSample] = []
    var firstFailure: Error?
    var excluded = false
    for window in session.originals {
      do {
        guard try backend.exclusion(window.id) == nil else {
          excluded = true
          remaining.append(window)
          continue
        }
        if try backend.frame(window.id) != window.frame {
          try backend.move(window.id, to: window.frame)
        }
        guard try backend.frame(window.id) == window.frame else { throw MoveError.failed }
      } catch {
        firstFailure = firstFailure ?? error
        remaining.append(window)
      }
    }
    try journal.save(
      remaining.isEmpty ? nil : Session(process: session.process, originals: remaining))
    if let firstFailure { throw firstFailure }
    if excluded { throw MoveError.excluded }
  }
}
