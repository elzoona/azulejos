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

  func waiting(
    for process: ProcessIdentity, window: WindowSample, on displays: [Display]
  ) -> Bool {
    self[process].first { $0.id == window.id }?.stillWaiting(at: window.frame, on: displays)
      == true
  }

  public var isValid: Bool {
    Set(sessions.map(\.process)).count == sessions.count
      && sessions.allSatisfy { session in
        session.process.pid > 0 && !session.originals.isEmpty
          && Set(session.originals.map(\.id)).count == session.originals.count
          && session.originals.allSatisfy {
            $0.id != 0 && $0.frame.isUsable && $0.pendingTarget?.isUsable != false
              && $0.pendingSource?.isUsable != false && $0.place?.isUsable != false
          }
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
  /// The app under its earlier name left a record too, and there is already one here.
  case earlierRecord
}

/// The descriptions are for the Activity Log. They give frames, but nothing that names a window.
public enum MoveError: Error, Equatable, CustomStringConvertible {
  case pending, stale, invalid, awaitingWrite
  /// Minimized, hidden, fullscreen or otherwise excluded. It has to be shown before it can move.
  case excluded(Exclusion)
  /// The original frame is on a display that is not connected.
  case displayMissing(CGRect)
  /// It is on a display that shows a fullscreen window now.
  case displayCovered(CGRect)
  /// The calls succeeded, but the window is somewhere else or has another size. `area` is the usable
  /// part of the display that the wanted frame is on.
  /// `steps` is where it was after each call, if that is known.
  case misplaced(wanted: CGRect, got: CGRect, area: CGRect?, steps: [String] = [])

  public var description: String {
    switch self {
    case .awaitingWrite:
      return
        "A move may still arrive. The original is saved. Retry after the window settles or close the window"
    case .pending: return "Windows of an earlier session have not been restored yet"
    case .stale:
      return "A window or the recovery file changed between reading and writing. Nothing was moved"
    case .invalid: return "The planned positions cannot be used. Nothing was moved"
    case .excluded(let reason):
      return "A window was left alone because it is \(reason.explanation)"
    case .displayMissing(let frame):
      return "The original frame, \(frame.readable), is on no connected display"
    case .displayCovered(let frame):
      return "The original frame, \(frame.readable), is on a display that shows a fullscreen window"
    case .misplaced(let wanted, let got, let area, let steps):
      var text = "A window should be \(wanted.readable), but is \(got.readable) after the move"
      if let area {
        text += ". The usable part of its display is \(area.readable)"
        if wanted.height > area.height { text += ", which is too short for this window" }
      }
      if !steps.isEmpty { text += ". Steps: " + steps.joined(separator: ", ") }
      return text
    }
  }
}

extension Exclusion {
  fileprivate var explanation: String {
    switch self {
    case .hidden: "hidden with its app"
    case .minimized: "minimized"
    case .fullscreen: "in fullscreen"
    case .auxiliary: "a dialog, panel or overlay now"
    case .modal: "a modal dialog now"
    case .fixed: "not movable or resizable now"
    case .elsewhere, .everywhere: rawValue
    }
  }
}

extension CGRect {
  /// For example `1506 × 888 at (6, 43)`.
  public var readable: String {
    func number(_ value: CGFloat) -> String {
      value == value.rounded() && abs(value) < 1e9
        ? String(Int(value)) : String(format: "%.1f", Double(value))
    }
    return
      "\(number(size.width)) × \(number(size.height)) at (\(number(origin.x)), \(number(origin.y)))"
  }
}

/// A backend can time out while the application still has a queued write.
public protocol WindowWriteError: Error {
  var mayApplyLater: Bool { get }
}

public protocol WindowBackend {
  /// Only synchronous backends can opt out of durable write intent.
  var canQueueWrites: Bool { get }
  /// Read again just before a write. A window with an exclusion must not be moved.
  func exclusion(_ id: UInt32) throws -> Exclusion?
  func frame(_ id: UInt32) throws -> CGRect
  /// `area` is given when the frame has to be reached exactly, even if part of it is below the
  /// usable `area` of its display. See `Moves.place`.
  func move(_ id: UInt32, to frame: CGRect, within area: CGRect?) throws
  /// What the last move with an `area` did to its window, call by call. For the log only.
  var steps: [String] { get }
}

extension WindowBackend {
  public var canQueueWrites: Bool { true }
  public var steps: [String] { [] }
}

public protocol Journal {
  /// Empty if nothing was saved. Throws if there is something that cannot be read.
  func load() throws -> RecoveryRecord
  /// Replace the whole record. If this throws, the old or the new one is saved.
  func save(_ record: RecoveryRecord) throws
  func replace(_ expected: RecoveryRecord, with remaining: RecoveryRecord) throws
}

extension Journal {
  /// Retire only entries from the record that the operation actually examined.
  public func replace(_ expected: RecoveryRecord, with remaining: RecoveryRecord) throws {
    guard try load() == expected else { throw MoveError.stale }
    try save(remaining)
  }
}

/// A window that was put back as tall as its display allows, which is less than it was. Its entry is
/// gone, so this has to be logged.
public struct Shortened: Equatable, Sendable {
  public let process: ProcessIdentity
  public let original: CGRect
  public let frame: CGRect
  public var steps: [String] = []
}

/// One process's windows, opened, used and released within a single background operation.
public protocol WindowConnection: WindowBackend {
  /// `.complete` or `.hidden`. A failed read throws instead, so it never looks like a closed or
  /// excluded window.
  var evidence: Evidence { get }
  /// Windows that can be moved but not resized, like the one of Calculator. `evidence` has them as
  /// `.fixed`, because they cannot be tiled. They can float.
  var fixedSizes: [UInt32: CGRect] { get }
  /// Windows that have a rule of their own, whatever the one of their app is.
  var kinds: [UInt32: WindowKind] { get }
  func raise(_ id: UInt32) throws
}

extension WindowConnection {
  public var fixedSizes: [UInt32: CGRect] { [:] }
  public var kinds: [UInt32: WindowKind] { [:] }
}

/// What a preview keeps of a connection.
public struct WindowRead: Sendable {
  public let evidence: Evidence
  /// See `WindowConnection`.
  public let kinds: [UInt32: WindowKind]

  public init(_ evidence: Evidence, kinds: [UInt32: WindowKind] = [:]) {
    self.evidence = evidence
    self.kinds = kinds
  }
  public init(_ connection: any WindowConnection) {
    self.init(connection.evidence, kinds: connection.kinds)
  }
}

/// Open the windows of exactly this launch, or throw.
public typealias Connect = (ProcessIdentity) throws -> any WindowBackend

/// A process with windows that were not put back. Their entries are kept.
public struct Unrestored: Sendable {
  public let process: ProcessIdentity
  /// One per window, or a single one if the app could not be opened. Never empty.
  public let errors: [any Error]
}

public enum Moves {
  /// macOS limits a resize to the space between the window's current position and the Dock or the
  /// bottom of the display. Shrink before moving so the window fits, then set the size again once it
  /// has arrived.
  ///
  /// A window can reach below that, for example when it was dragged there or when the Dock moved to
  /// its display. Setting its size there would cut it off, so it gets that at the top of the usable
  /// `area` and is moved down last. The limit is one point above the end of the area.
  public static func place(
    _ frame: CGRect, within area: CGRect? = nil, resize: (CGSize) throws -> Void,
    reposition: (CGPoint) throws -> Void
  ) throws {
    try resize(frame.size)
    if let area, frame.maxY > area.maxY - 1 {
      try reposition(CGPoint(x: frame.minX, y: area.minY))
      try resize(frame.size)
      try reposition(frame.origin)
    } else {
      try reposition(frame.origin)
      try resize(frame.size)
    }
  }

  /// Firefox keeps its width or height if that should change by a few points only. A size that is
  /// clearly smaller in between makes it take the right one. Nil if the window did not keep an old
  /// size, or if it is off by more. A change of 16 points was seen to work.
  static func detour(from old: CGRect, to target: CGRect, got frame: CGRect) -> CGRect? {
    func shorter(_ length: KeyPath<CGRect, CGFloat>) -> CGFloat? {
      let missing = abs(frame[keyPath: length] - target[keyPath: length])
      guard frame[keyPath: length] == old[keyPath: length], missing > 2, missing <= 15 else {
        return nil
      }
      return max(CGFloat(LayoutTree.leastExtent), target[keyPath: length] - 100)
    }
    let (width, height) = (shorter(\.width), shorter(\.height))
    guard width != nil || height != nil else { return nil }
    return CGRect(
      origin: target.origin,
      size: CGSize(width: width ?? target.width, height: height ?? target.height))
  }

  /// Put back every window that can be reached, of one process or of all. A process that cannot be
  /// opened, or a window that fails, keeps its entries and does not stop the others. Excluded
  /// windows are left alone.
  ///
  /// A window that is too tall for its display now counts as put back once it is as tall as macOS
  /// allows. It is added to `shortened`.
  ///
  /// Throws only if the record on disk is not `record` or could not be updated. Repeating this is
  /// safe: a window that is already back is confirmed without a write.
  public static func restore(
    _ record: RecoveryRecord, of process: ProcessIdentity? = nil, displays: [Display],
    connect: Connect, journal: Journal, shortened: inout [Shortened]
  ) throws -> [Unrestored] {
    guard try journal.load() == record else { throw MoveError.stale }
    var remaining = record
    /// What is on disk.
    var saved = record
    var unrestored: [Unrestored] = []
    for session in record.sessions where process == nil || session.process == process {
      var errors: [any Error] = []
      do {
        let backend = try connect(session.process)
        for var window in session.originals {
          do {
            guard let display = displays.restorationDisplay(for: window.frame)
            else {
              throw MoveError.displayMissing(window.frame)
            }
            guard display.showsDesktop else {
              throw MoveError.displayCovered(window.frame)
            }
            try putBack(&window, backend, displays) { marked in
              guard let index = remaining[session.process].firstIndex(where: { $0.id == marked.id })
              else { throw MoveError.invalid }
              remaining[session.process][index] = marked
              try journal.replace(saved, with: remaining)
              saved = remaining
            }
            remaining[session.process].removeAll { $0.id == window.id }
          } catch MoveError.misplaced(let wanted, let got, let area?, let steps)
            where isTallest(got, wanted, area)
          {
            shortened.append(
              Shortened(
                process: session.process, original: wanted, frame: got, steps: steps))
            remaining[session.process].removeAll { $0.id == window.id }
          } catch {
            if let index = remaining[session.process].firstIndex(where: { $0.id == window.id }) {
              remaining[session.process][index] = window
            }
            errors.append(error)
          }
        }
      } catch { errors = [error] }
      if !errors.isEmpty {
        unrestored.append(Unrestored(process: session.process, errors: errors))
      }
    }
    if remaining != saved {
      try journal.replace(saved, with: remaining)
    } else if try journal.load() != saved {
      throw MoveError.stale
    }
    return unrestored
  }

  /// Returns only once a read confirms the frame. Clears the marker of `window` if a write that was
  /// under way has arrived. Once the window is home nothing could tell that any more.
  ///
  /// A detour is the only write here that would do harm if it arrived late. `save` puts its marker
  /// into the journal before it and takes it out after it. Without `save` there is none.
  static func putBack(
    _ window: inout WindowSample, _ backend: any WindowBackend, _ displays: [Display],
    save: ((WindowSample) throws -> Void)? = nil
  ) throws {
    if let reason = try backend.exclusion(window.id) { throw MoveError.excluded(reason) }
    let current = try backend.frame(window.id)
    let uncertain = window.stillWaiting(at: current, on: displays)
    guard current != window.frame else {
      guard uncertain else { return }
      window.isReturning = nil
      throw MoveError.awaitingWrite
    }
    // Reading the frame takes time, and nothing may come between this check and the write.
    if let reason = try backend.exclusion(window.id) { throw MoveError.excluded(reason) }
    if !uncertain { window.clearMarker() }
    // This can end half way, at a frame that looks as if the older write had arrived.
    if uncertain, window.pendingTarget != nil, window.isReturning != true, let save {
      window.isReturning = true
      try save(window)
    }
    let area = displays.area(holding: window.frame)
    // Unknown if this fails half way.
    window.place = nil
    try backend.move(window.id, to: window.frame, within: area)
    var frame = try backend.frame(window.id)
    window.place = frame
    if let save, let detour = detour(from: current, to: window.frame, got: frame),
      try backend.exclusion(window.id) == nil
    {
      // It can have the marker of an older write, which counts again afterwards.
      let before = window
      if backend.canQueueWrites {
        var marked = window
        (marked.pendingSource, marked.pendingTarget) = (frame, detour)
        marked.awaitingWrite = true
        marked.isReturning = nil
        try save(marked)
        window = marked
      }
      do { try backend.move(window.id, to: detour, within: area) } catch {
        if (error as? any WindowWriteError)?.mayApplyLater != true { window = before }
        throw error
      }
      if backend.canQueueWrites {
        window = before
        try save(window)
      }
      try backend.move(window.id, to: window.frame, within: area)
      frame = try backend.frame(window.id)
      window.place = frame
    }
    // Put an earlier tile back even if the queued write never arrives.
    // Keep recovery until we see evidence that the outstanding move landed.
    if uncertain {
      window.isReturning = nil
      throw MoveError.awaitingWrite
    }
    guard isBack(frame, window.frame) else {
      throw MoveError.misplaced(wanted: window.frame, got: frame, area: area, steps: backend.steps)
    }
  }

  /// Whether a restore would leave a window there, see `isBack` and `isTallest`.
  static func isRestored(_ frame: CGRect, to original: CGRect, on displays: [Display]) -> Bool {
    isBack(frame, original)
      || displays.area(holding: original).map { isTallest(frame, original, $0) } == true
  }

  /// Everything but the height is back, and no more height is to be had.
  private static func isTallest(_ frame: CGRect, _ original: CGRect, _ area: CGRect) -> Bool {
    frame.origin == original.origin && frame.width == original.width
      && original.height > area.height && frame.height >= area.height - 1
      && frame.height < original.height
  }

  /// A window that filled its display cannot get its last point of height back, because macOS stops
  /// a resize one point early.
  private static func isBack(_ frame: CGRect, _ original: CGRect) -> Bool {
    frame.origin == original.origin && frame.width == original.width
      && (0...1).contains(original.height - frame.height)
  }
}

extension [Display] {
  func restorationDisplay(for frame: CGRect) -> Display? {
    guard let display = display(holding: frame), display.area.intersects(frame) else { return nil }
    return display
  }

  /// The usable area of the display that most of a window's title bar is on.
  func area(holding frame: CGRect) -> CGRect? { display(holding: frame)?.area }

  func display(holding frame: CGRect) -> Display? {
    let title = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 1)
    func shared(_ display: Display) -> CGFloat {
      let part = display.bounds.intersection(title)
      return part.isNull ? 0 : part.width
    }
    return filter { shared($0) > 0 }.max { shared($0) < shared($1) }
  }
}
