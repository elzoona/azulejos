import Foundation

/// The first frames of one process launch's windows.
public struct Session: Codable, Equatable, Sendable {
  public let process: ProcessIdentity
  public let originals: [WindowSample]
  public init(process: ProcessIdentity, originals: [WindowSample]) {
    self.process = process
    self.originals = originals
  }
}

/// Everything that still has to be put back, grouped by process launch. A window ID is unique only
/// among live windows, so the same ID may appear under two launches.
public struct RecoveryRecord: Equatable, Sendable {
  public private(set) var sessions: [Session]

  public init(_ sessions: [Session] = []) { self.sessions = sessions }

  public var isEmpty: Bool { sessions.isEmpty }
  /// Saved windows of all processes.
  public var count: Int { sessions.reduce(0) { $0 + $1.originals.count } }

  /// A process without originals has no session.
  public subscript(process: ProcessIdentity) -> [WindowSample] {
    get { sessions.first { $0.process == process }?.originals ?? [] }
    set {
      let index = sessions.firstIndex { $0.process == process }
      switch (index, newValue.isEmpty) {
      case (let index?, true): sessions.remove(at: index)
      case (let index?, false): sessions[index] = Session(process: process, originals: newValue)
      case (nil, true): break
      case (nil, false): sessions.append(Session(process: process, originals: newValue))
      }
    }
  }

  public var isValid: Bool {
    Set(sessions.map(\.process)).count == sessions.count
      && sessions.allSatisfy { session in
        session.process.pid > 0 && !session.originals.isEmpty
          && Set(session.originals.map(\.id)).count == session.originals.count
          && session.originals.allSatisfy { $0.id != 0 && $0.frame.isUsable }
      }
  }
}

extension CGRect {
  /// Finite, with a positive size. `width` and `height` would hide a negative size.
  var isUsable: Bool {
    origin.x.isFinite && origin.y.isFinite && size.width.isFinite && size.height.isFinite
      && size.width > 0 && size.height > 0
  }
}

/// Why the saved record cannot be used. Moves stay blocked and the file stays as it is.
public enum RecoveryError: Error, Equatable {
  /// Another copy holds the lock.
  case inUse
  /// The file or its folder could not be opened.
  case unreadable
  /// Not the expected JSON.
  case damaged
  /// Readable, but an entry cannot be right.
  case invalid
  case unknownVersion(Int)
}

public enum MoveError: Error {
  case pending, stale, failed, invalid
  /// Minimized, hidden, fullscreen or otherwise excluded. It has to be shown before it can move.
  case excluded
  /// The original frame is on a display that is not connected.
  case displayMissing
  /// The app kept another size than the one it was given.
  case refused
}

public protocol WindowBackend {
  /// Read again just before a write. A window with an exclusion must not be moved.
  func exclusion(_ id: UInt32) throws -> Exclusion?
  func frame(_ id: UInt32) throws -> CGRect
  func move(_ id: UInt32, to frame: CGRect) throws
}

public protocol Journal {
  /// Empty if nothing was saved. Throws if there is something that cannot be read.
  func load() throws -> RecoveryRecord
  /// Replace the whole record. If this throws, the old or the new one is saved.
  func save(_ record: RecoveryRecord) throws
}

/// One process's windows, opened, used and released within a single background operation.
public protocol WindowConnection: WindowBackend {
  /// `.complete` or `.hidden`. A failed read throws instead, so it never looks like a closed or
  /// excluded window.
  var evidence: Evidence { get }
  func raise(_ id: UInt32) throws
}

/// Open the windows of exactly this launch, or throw.
public typealias Connect = (ProcessIdentity) throws -> any WindowBackend

/// A process with windows that were not put back, and the first reason. Their entries are kept.
public struct Unrestored: Sendable {
  public let process: ProcessIdentity
  /// `MoveError.excluded` means that nothing else went wrong.
  public let error: any Error
}

public enum Moves {
  /// macOS limits a resize to the space between the window's current position and the bottom of the
  /// display. Shrink before moving so the window fits, then set the size again once it has arrived.
  ///
  /// The user can drag a window partly below the bottom of its `display`. Setting its size there
  /// would cut it off, so it gets that at the top and is moved down last.
  public static func place(
    _ frame: CGRect, on display: CGRect? = nil, resize: (CGSize) throws -> Void,
    reposition: (CGPoint) throws -> Void
  ) throws {
    try resize(frame.size)
    if let display, frame.maxY > display.maxY {
      try reposition(CGPoint(x: frame.minX, y: display.minY))
      try resize(frame.size)
      try reposition(frame.origin)
    } else {
      try reposition(frame.origin)
      try resize(frame.size)
    }
  }

  /// Put back every window that can be reached, of one process or of all. A process that cannot be
  /// opened, or a window that fails, keeps its entries and does not stop the others. Excluded
  /// windows are left alone.
  ///
  /// Throws only if the record on disk is not `record` or could not be updated. Repeating this is
  /// safe: a window that is already back is confirmed without a write.
  public static func restore(
    _ record: RecoveryRecord, of process: ProcessIdentity? = nil, displays: [Display],
    connect: Connect, journal: Journal
  ) throws -> [Unrestored] {
    guard try journal.load() == record else { throw MoveError.stale }
    var remaining = record
    var unrestored: [Unrestored] = []
    for session in record.sessions where process == nil || session.process == process {
      var failure: (any Error)?
      var excluded = false
      do {
        let backend = try connect(session.process)
        for window in session.originals {
          do {
            guard displays.contains(where: { $0.area.intersects(window.frame) }) else {
              throw MoveError.displayMissing
            }
            try putBack(window, backend)
            remaining[session.process].removeAll { $0.id == window.id }
          } catch MoveError.excluded { excluded = true } catch { failure = failure ?? error }
        }
      } catch { failure = error }
      if let error = failure ?? (excluded ? MoveError.excluded : nil) {
        unrestored.append(Unrestored(process: session.process, error: error))
      }
    }
    if remaining != record { try journal.save(remaining) }
    return unrestored
  }

  /// Returns only once a read confirms the frame.
  static func putBack(_ window: WindowSample, _ backend: any WindowBackend) throws {
    guard try backend.exclusion(window.id) == nil else { throw MoveError.excluded }
    guard try backend.frame(window.id) != window.frame else { return }
    // Reading the frame takes time, and nothing may come between this check and the write.
    guard try backend.exclusion(window.id) == nil else { throw MoveError.excluded }
    try backend.move(window.id, to: window.frame)
    guard try backend.frame(window.id) == window.frame else { throw MoveError.failed }
  }
}
