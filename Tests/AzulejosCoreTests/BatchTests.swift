import CoreGraphics
import Foundation
import Testing

@testable import Azulejos
@testable import AzulejosCore

let mail = ProcessIdentity(pid: 10, launchedAt: 1)
let notes = ProcessIdentity(pid: 20, launchedAt: 1)
private let screen = Display(id: 1, area: CGRect(x: 0, y: 0, width: 1000, height: 800))

private struct Broken: Error {}

/// Two apps and a journal. Every operation on them is a numbered point that can fail before or
/// after its effect. Each write is checked against the journal as it happens.
final class Desk: Journal, @unchecked Sendable {
  enum Fault: CaseIterable {
    /// Only this operation fails.
    case once
    /// Every later operation of the same app, or on the disk, fails too.
    case hang
    /// The app exits and its windows are gone.
    case exit
    /// This process dies. Nothing more happens until a restart.
    case crash
    /// A move ends somewhere in between and reports an error.
    case partial
    /// The operation works, but the lease ends.
    case revoke
    /// The operation works, but the window it concerns is minimized.
    case minimize
  }
  struct Strike {
    let point: Int
    var after = false
    let fault: Fault
  }
  struct Window {
    var frame: CGRect
    /// Where the user had it.
    let home: CGRect
    /// The app never gets wider than this, as with a size constraint.
    var maximum = CGFloat.infinity
    var exclusion: Exclusion?
  }

  var apps: [ProcessIdentity: [UInt32: Window]] = [:]
  private(set) var record = RecoveryRecord()
  var strikes: [Strike] = []
  var lease = PassLease()
  private(set) var point = 0
  private(set) var moved: [UInt32] = []
  private(set) var saves = 0
  /// Runs on the calling thread after a window has moved.
  var onMove: ((UInt32) -> Void)?
  private var minimizedAt = 0
  private var revoked = false
  private var crashed = false
  private var diskFails = false
  private(set) var hung: Set<ProcessIdentity> = []

  init() {
    func window(_ x: CGFloat, _ y: CGFloat) -> Window {
      let home = CGRect(x: x, y: y, width: 300, height: 200)
      return Window(frame: home, home: home)
    }
    apps[mail] = [1: window(10, 10), 2: window(400, 30)]
    apps[notes] = [3: window(50, 500), 4: window(600, 550)]
  }

  func frame(_ id: UInt32) -> CGRect? { apps.values.lazy.compactMap { $0[id]?.frame }.first }
  var frames: [UInt32: CGRect] {
    apps.values.reduce(into: [:]) { result, windows in
      for (id, window) in windows { result[id] = window.frame }
    }
  }

  /// Interleaved, so that a failure in one app always leaves work in the other.
  func moves(_ inset: CGFloat = 0) -> [Move] {
    let tiles: [(ProcessIdentity, UInt32, CGRect)] = [
      (mail, 1, CGRect(x: 0, y: 0, width: 500, height: 400)),
      (notes, 3, CGRect(x: 500, y: 0, width: 500, height: 400)),
      (mail, 2, CGRect(x: 0, y: 400, width: 500, height: 400)),
      (notes, 4, CGRect(x: 500, y: 400, width: 500, height: 400)),
    ]
    return tiles.compactMap { process, id, tile in
      frame(id).map {
        Move(
          process: process, window: WindowSample(id: id, frame: $0),
          target: tile.insetBy(dx: inset, dy: inset))
      }
    }
  }

  /// A new launch of the manager. Hung apps answer again, and exited ones stay gone.
  func restart() {
    (strikes, point, moved, saves, minimizedAt) = ([], 0, [], 0, 0)
    (crashed, diskFails, revoked, hung) = (false, false, false, [])
    lease = PassLease()
  }

  private func perform<T>(
    _ process: ProcessIdentity?, _ id: UInt32? = nil, partial: (() -> Void)? = nil,
    effect: () throws -> T
  ) throws -> T {
    point += 1
    guard !crashed else { throw Broken() }
    if let process {
      guard !hung.contains(process) else { throw Broken() }
    } else if diskFails {
      throw Broken()
    }
    let now = strikes.filter { $0.point == point }
    for strike in now where !strike.after { try hit(strike.fault, process, id, partial) }
    let result = try effect()
    for strike in now where strike.after { try hit(strike.fault, process, id, partial) }
    return result
  }

  private func hit(
    _ fault: Fault, _ process: ProcessIdentity?, _ id: UInt32?, _ partial: (() -> Void)?
  ) throws {
    switch fault {
    case .once: break
    case .hang: if let process { hung.insert(process) } else { diskFails = true }
    case .exit: if let process { apps[process] = nil }
    case .crash: crashed = true
    case .partial: partial?()
    case .revoke:
      lease.revoke()
      revoked = true
      return
    case .minimize:
      if let process, let id { apps[process]?[id]?.exclusion = .minimized }
      minimizedAt = point
      return
    }
    throw Broken()
  }

  func load() throws -> RecoveryRecord { try perform(nil) { record } }
  func save(_ next: RecoveryRecord) throws {
    try perform(nil) {
      #expect(next.isValid)
      record = next
      saves += 1
    }
  }

  func connect(_ process: ProcessIdentity) throws -> any WindowConnection {
    try perform(process) {
      guard apps[process] != nil else { throw AccessError.exited }
      return Connection(desk: self, process: process)
    }
  }

  private struct Connection: WindowConnection {
    var canQueueWrites: Bool { false }
    let desk: Desk
    let process: ProcessIdentity
    var evidence: Evidence {
      .complete(
        windows: (desk.apps[process] ?? [:]).sorted { $0.key < $1.key }.map {
          WindowSample(id: $0.key, frame: $0.value.frame)
        }, focused: nil, allowsTabReplacement: true)
    }
    func raise(_ id: UInt32) throws {}
    private func window(_ id: UInt32) throws -> Window {
      guard let window = desk.apps[process]?[id] else { throw AccessError.exited }
      return window
    }
    func exclusion(_ id: UInt32) throws -> Exclusion? {
      try desk.perform(process, id) { try window(id).exclusion }
    }
    func frame(_ id: UInt32) throws -> CGRect {
      try desk.perform(process, id) { try window(id).frame }
    }
    func move(_ id: UInt32, to frame: CGRect, within area: CGRect?) throws {
      let window = try window(id)
      let saved = desk.record[process].first { $0.id == id }?.frame
      #expect(saved == window.home, "Window \(id) moves without its original on disk")
      // Nobody can notice a window that is minimized after the last read before the write.
      #expect(
        window.exclusion == nil || desk.minimizedAt == desk.point,
        "Window \(id) must not be written")
      #expect(!desk.revoked, "Window \(id) moves without a lease")
      let halfway: () -> Void = {
        desk.apps[process]?[id]?.frame.origin = CGPoint(x: frame.midX, y: frame.midY)
      }
      try desk.perform(process, id, partial: halfway) {
        desk.moved.append(id)
        let size = CGSize(width: min(frame.width, window.maximum), height: frame.height)
        desk.apps[process]?[id]?.frame = CGRect(origin: frame.origin, size: size)
      }
      desk.onMove?(id)
    }
  }

  // MARK: Operations and invariants

  @discardableResult
  func apply(
    _ moves: [Move], displays: [Display] = [screen], continuing record: RecoveryRecord = .init()
  ) throws -> [MoveResult] {
    try MoveBatch(moves, displays: displays).apply(
      continuing: record, connect: connect, journal: self, lease: lease)
  }

  @discardableResult
  func restore(displays: [Display] = [screen]) throws -> [Unrestored] {
    try Moves.restore(record, displays: displays, connect: connect, journal: self)
  }

  /// Every window is where the user had it, or its original is on disk.
  func expectRecoverable(_ label: Comment, sourceLocation: SourceLocation = #_sourceLocation) {
    for (process, windows) in apps {
      for (id, window) in windows where window.frame != window.home {
        #expect(
          record[process].contains { $0.original == WindowSample(id: id, frame: window.home) },
          label,
          sourceLocation: sourceLocation)
      }
    }
  }

  /// A restart puts back every live window. Only a process that is gone keeps entries, and doing
  /// it again changes nothing.
  func expectRestartRecovers(
    _ label: Comment, sourceLocation: SourceLocation = #_sourceLocation
  ) throws {
    restart()
    _ = try restore()
    for process in Array(apps.keys) {
      for id in apps[process]!.keys { apps[process]?[id]?.exclusion = nil }
    }
    let unrestored = try restore()
    for windows in apps.values {
      for window in windows.values {
        #expect(window.frame == window.home, label, sourceLocation: sourceLocation)
      }
    }
    #expect(
      record.sessions.allSatisfy { apps[$0.process] == nil }, label,
      sourceLocation: sourceLocation)
    #expect(unrestored.map(\.process) == record.sessions.map(\.process), label)
    let left = record
    (moved, saves) = ([], 0)
    _ = try restore()
    #expect(moved.isEmpty && saves == 0 && record == left, label, sourceLocation: sourceLocation)
  }
}

// MARK: Success and refusal

@Test func batchMovesTwoAppsBetweenTwoSaves() throws {
  let desk = Desk()
  let moves = desk.moves()
  let results = try desk.apply(moves)
  #expect(results == moves.map { MoveResult(move: $0, frame: $0.target) })
  #expect(results.allSatisfy { !$0.refused })
  #expect(desk.moved == [1, 3, 2, 4])
  #expect(desk.saves == 2, "The originals, and then where the windows are")
  #expect(desk.record.sessions.map(\.process) == [mail, notes])
  #expect(
    desk.record.originals.map(\.place)
      == desk.record.originals.map { entry in moves.first { $0.window.id == entry.id }?.target })
  #expect(try desk.restore().isEmpty)
  #expect(desk.frames == Desk().frames)
  #expect(desk.record.isEmpty)
}

@Test func refusedSizeIsAResultWithTheActualFrame() throws {
  let desk = Desk()
  desk.apps[notes]?[3]?.maximum = 440
  let results = try desk.apply(desk.moves())
  #expect(results.map(\.refused) == [false, true, false, false])
  #expect(results[1].frame == CGRect(x: 500, y: 0, width: 440, height: 400))
  #expect(desk.moved == [1, 3, 2, 4], "The rest of the batch still runs")
  #expect(desk.record.count == 4)
}

/// Accepts a write but leaves the window where it was, like an app that ignores its position.
struct Stuck: WindowBackend {
  let window: any WindowBackend
  func exclusion(_ id: UInt32) throws -> Exclusion? { try window.exclusion(id) }
  func frame(_ id: UInt32) throws -> CGRect { try window.frame(id) }
  func move(_ id: UInt32, to frame: CGRect, within area: CGRect?) throws {
    let old = try window.frame(id)
    try window.move(id, to: CGRect(origin: old.origin, size: frame.size), within: area)
  }
}

@Test func refusedPositionIsAFailure() throws {
  let desk = Desk()
  let wanted = CGRect(x: 500, y: 0, width: 500, height: 400)
  let got = CGRect(x: 50, y: 500, width: 500, height: 400)
  #expect(throws: MoveError.misplaced(wanted: wanted, got: got, area: screen.area)) {
    try MoveBatch(desk.moves(), displays: [screen]).apply(
      connect: { process -> any WindowBackend in
        let window = try desk.connect(process)
        return process == notes ? Stuck(window: window) : window
      },
      journal: desk, lease: desk.lease)
  }
  #expect(desk.frames == Desk().frames)
  #expect(desk.record.isEmpty)
}

@Test func windowAlreadyInPlaceIsNeitherSavedNorWritten() throws {
  let desk = Desk()
  let tile = desk.moves()[1].target
  desk.apps[notes]?[3]?.frame = tile
  let results = try desk.apply(desk.moves())
  #expect(results.count == 4)
  #expect(results.allSatisfy { !$0.refused })
  #expect(desk.moved == [1, 2, 4])
  #expect(desk.record[notes].map(\.id) == [4])
}

// MARK: Checks before the first write

enum Mismatch: CaseIterable {
  case none, relaunched, closed, moved, excluded, revoked, unresolved, empty, noDisplay
  case offscreenTarget, offscreenWindow, duplicate, emptyTarget
}

@Test(arguments: Mismatch.allCases)
func anyMismatchCancelsBeforeTheFirstWrite(_ mismatch: Mismatch) throws {
  let desk = Desk()
  var moves = desk.moves()
  var displays = [screen]
  let last = moves[3]
  func replaceLast(_ frame: CGRect, _ target: CGRect) {
    moves[3] = Move(process: notes, window: WindowSample(id: 4, frame: frame), target: target)
  }
  switch mismatch {
  case .none: break
  case .relaunched:
    desk.apps[ProcessIdentity(pid: notes.pid, launchedAt: 2)] = desk.apps[notes]
    desk.apps[notes] = nil
  case .closed: desk.apps[notes]?[4] = nil
  case .moved: desk.apps[notes]?[4]?.frame.origin.x += 1
  case .excluded: desk.apps[notes]?[4]?.exclusion = .modal
  case .revoked: desk.lease.revoke()
  case .unresolved:
    try desk.save(
      RecoveryRecord([
        Session(process: ProcessIdentity(pid: 99, launchedAt: 1), originals: [last.window])
      ]))
  case .empty: moves = []
  case .noDisplay: displays = []
  case .offscreenTarget: replaceLast(last.window.frame, last.target.offsetBy(dx: 5000, dy: 0))
  case .offscreenWindow:
    let frame = last.window.frame.offsetBy(dx: 5000, dy: 0)
    desk.apps[notes]?[4]?.frame = frame
    replaceLast(frame, last.target)
  case .duplicate: moves.append(last)
  case .emptyTarget: replaceLast(last.window.frame, .zero)
  }
  let (record, saves) = (desk.record, desk.saves)
  if mismatch == .none {
    try desk.apply(moves, displays: displays)
    #expect(desk.moved.count == 4)
    return
  }
  #expect(throws: (any Error).self) { try desk.apply(moves, displays: displays) }
  #expect(desk.moved.isEmpty)
  #expect(desk.saves == saves)
  #expect(desk.record == record)
}

// MARK: Every failure point

/// Whether the batch starts from the user's frames or from tiles whose originals are saved.
enum Start: CaseIterable { case fresh, tiled }

/// A desk just before the batch under test.
private func prepare(_ start: Start) throws -> (Desk, [Move], RecoveryRecord) {
  let desk = Desk()
  // One window refuses its size, so that result is part of every run.
  desk.apps[notes]?[3]?.maximum = 450
  if start == .tiled { try desk.apply(desk.moves()) }
  let record = desk.record
  desk.restart()
  return (desk, desk.moves(20), record)
}

@Test(arguments: Start.allCases)
func everyFailurePointOfABatchIsRecoverable(_ start: Start) throws {
  let (clean, plan, saved) = try prepare(start)
  try clean.apply(plan, continuing: saved)
  let points = clean.point
  // One load, two connections, four checks of two reads, a compare and save, four moves of four steps, and
  // another look at the window that refused its size. The tiled start has no new originals. Both save
  // where the windows are now.
  let moved = 1 + 2 + 8 + (start == .fresh ? 2 : 0) + 16 + 1
  #expect(points == moved + 2)
  for fault in Desk.Fault.allCases {
    for point in 1...points {
      for after in [false, true] {
        let (desk, moves, record) = try prepare(start)
        let before = desk.frames
        desk.strikes = [.init(point: point, after: after, fault: fault)]
        let label = Comment(rawValue: "\(start) \(fault) \(after ? "after" : "before") \(point)")
        var failed = false
        do { try desk.apply(moves, continuing: record) } catch { failed = true }
        desk.expectRecoverable(label)
        switch fault {
        case .once, .hang, .exit, .partial:
          #expect(failed, label)
          // Only an app that no longer answers keeps a displaced window. A broken disk displaces none.
          // Nor is anything undone once all windows are in place.
          for (process, windows) in desk.apps
          where !desk.hung.contains(process) && point <= moved {
            #expect(windows.allSatisfy { before[$0.key] == $0.value.frame }, label)
          }
          if fault == .once || fault == .partial {
            // The entries this batch added are gone unless the disk refused that.
            #expect(
              desk.record.withoutPlaces == record.withoutPlaces || desk.saves == 0 || point == 13
                || point > moved, label)
          }
        case .crash: #expect(failed, label)
        case .revoke, .minimize:
          // Only a window or lease that is no longer needed can be lost without consequence.
          if !failed { #expect(desk.moved.count == 4, label) }
        }
        // Whatever the first original was, it is still the one on disk.
        for session in desk.record.sessions {
          for entry in session.originals {
            guard let window = desk.apps[session.process]?[entry.id] else { continue }
            #expect(entry.frame == window.home, label)
          }
        }
        try desk.expectRestartRecovers(label)
      }
    }
  }
}

/// The second failure lands in the rest of the batch or in its rollback.
@Test func everyPairOfFailuresIsRecoverable() throws {
  let first: [Desk.Fault] = [.once, .hang, .exit, .partial, .minimize]
  for start in Start.allCases {
    let (clean, plan, saved) = try prepare(start)
    try clean.apply(plan, continuing: saved)
    let points = clean.point
    for one in first {
      for point in 11...points {
        for two in Desk.Fault.allCases {
          // A rollback adds at most five steps per window and a compare and save.
          for later in (point + 1)...(point + 22) {
            for after in [false, true] {
              let (desk, moves, record) = try prepare(start)
              desk.strikes = [
                .init(point: point, after: true, fault: one),
                .init(point: later, after: after, fault: two),
              ]
              let label = Comment(rawValue: "\(start) \(one) \(point), \(two) \(later) \(after)")
              _ = try? desk.apply(moves, continuing: record)
              desk.expectRecoverable(label)
              try desk.expectRestartRecovers(label)
            }
          }
        }
      }
    }
  }
}

@Test func everyFailurePointOfARestoreIsRecoverable() throws {
  let clean = Desk()
  try clean.apply(clean.moves())
  clean.restart()
  try clean.restore()
  let points = clean.point
  // Check the record again immediately before retirement.
  #expect(points == 1 + 2 + 20 + 2)
  for fault in Desk.Fault.allCases where fault != .revoke {
    for point in 1...points {
      for after in [false, true] {
        let desk = Desk()
        try desk.apply(desk.moves())
        desk.restart()
        desk.strikes = [.init(point: point, after: after, fault: fault)]
        let label = Comment(rawValue: "\(fault) \(after ? "after" : "before") \(point)")
        let unrestored = try? desk.restore()
        desk.expectRecoverable(label)
        if let unrestored {
          // One app cannot keep the other from being restored.
          #expect(unrestored.count <= 1 || fault == .crash, label)
          for (process, windows) in desk.apps
          where !unrestored.contains(where: { $0.process == process }) {
            #expect(windows.values.allSatisfy { $0.frame == $0.home }, label)
            #expect(desk.record[process].isEmpty, label)
          }
          #expect(desk.record.sessions.map(\.process) == unrestored.map(\.process), label)
        } else {
          #expect([1, points - 1, points].contains(point) || fault == .crash, label)
        }
        try desk.expectRestartRecovers(label)
      }
    }
  }
}

/// The same, with a real file. A save before the moves has four steps and the one after the rollback
/// removes the file in two.
@Test func diskErrorsDuringABatchAreRecoverable() throws {
  final class Count: @unchecked Sendable { var value = 0 }
  for failing in 1...6 {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let count = Count()
    let journal = FileJournal(directory: folder) { _ in
      count.value += 1
      if count.value == failing { throw Broken() }
    }
    var frames = Desk().frames
    let backend = Plain(
      read: { frames[$0]! },
      write: { id, frame in
        let saved = try FileJournal(directory: folder).load()
        #expect(saved.originals.contains { $0.id == id && $0.frame == Desk().frames[id] })
        if id == 2, frame != Desk().frames[2] { throw Broken() }
        frames[id] = frame
      })
    #expect(throws: Broken.self) {
      try MoveBatch(Desk().moves(), displays: [screen]).apply(
        connect: { _ in backend }, journal: journal, lease: PassLease())
    }
    #expect(frames == Desk().frames)
    // Entries can outlive a failed save. Then they describe windows that are already back.
    let record = try FileJournal(directory: folder).load()
    #expect(record.isEmpty == ![4, 5].contains(failing))
    let left = try Moves.restore(
      record, displays: [screen], connect: { _ in backend },
      journal: FileJournal(directory: folder))
    #expect(left.isEmpty)
    #expect(try FileJournal(directory: folder).load().isEmpty)
  }
}

private struct Plain: WindowBackend {
  var canQueueWrites: Bool { false }
  let read: (UInt32) -> CGRect
  let write: (UInt32, CGRect) throws -> Void
  func exclusion(_ id: UInt32) throws -> Exclusion? { nil }
  func frame(_ id: UInt32) throws -> CGRect { read(id) }
  func move(_ id: UInt32, to frame: CGRect, within area: CGRect?) throws { try write(id, frame) }
}

// MARK: Leases, launches and displays

@Test func lostLeaseStopsTheBatchWithoutAnotherWrite() throws {
  let desk = Desk()
  desk.onMove = { id in if id == 3 { desk.lease.revoke() } }
  #expect(throws: Superseded.self) { try desk.apply(desk.moves()) }
  // Undoing with an old display snapshot would be a stale write as well.
  #expect(desk.moved == [1, 3])
  #expect(desk.record[mail].map(\.id) == [1])
  #expect(desk.record[notes].map(\.id) == [3])
  desk.onMove = nil
  #expect(try desk.restore().isEmpty)
  #expect(desk.frames == Desk().frames)
}

@Test func onlyTheVerifiedLaunchIsRestored() throws {
  let desk = Desk()
  try desk.apply(desk.moves())
  // The app restarted with the same PID and window IDs.
  let relaunched = ProcessIdentity(pid: mail.pid, launchedAt: 2)
  desk.apps[relaunched] = desk.apps.removeValue(forKey: mail)
  let tiled = try #require(desk.apps[relaunched]).mapValues(\.frame)
  let saved = desk.record[mail]
  for _ in 0..<2 {
    let left = try desk.restore()
    #expect(left.map(\.process) == [mail])
    #expect(desk.record == RecoveryRecord([Session(process: mail, originals: saved)]))
  }
  #expect(desk.apps[relaunched]?.mapValues(\.frame) == tiled)
  #expect(desk.apps[notes]?.values.allSatisfy { $0.frame == $0.home } == true)
}

@Test func missingDisplayKeepsOnlyItsOwnEntries() throws {
  let desk = Desk()
  try desk.apply(desk.moves())
  // Only the upper part is left. Windows 3 and 4 came from below it.
  let upper = Display(id: 1, area: CGRect(x: 0, y: 0, width: 1000, height: 400))
  let left = try desk.restore(displays: [upper])
  #expect(left.map(\.process) == [notes])
  // Each window has its own reason, with the frame that cannot be reached.
  #expect(
    left.first?.errors.map { $0 as? MoveError } == [
      .displayMissing(CGRect(x: 50, y: 500, width: 300, height: 200)),
      .displayMissing(CGRect(x: 600, y: 550, width: 300, height: 200)),
    ])
  #expect(desk.record.sessions.map(\.process) == [notes])
  #expect(try desk.restore().isEmpty)
  #expect(desk.frames == Desk().frames)
}

@Test func laterBatchKeepsTheFirstOriginals() throws {
  let desk = Desk()
  try desk.apply(desk.moves())
  let record = desk.record
  // Without naming the record it continues, a batch treats it as unresolved recovery.
  #expect(throws: MoveError.pending) { try desk.apply(desk.moves(20)) }
  desk.restart()
  try desk.apply(desk.moves(20), continuing: record)
  #expect(desk.moved.count == 4)
  #expect(desk.record.withoutPlaces == record.withoutPlaces)
  #expect(desk.saves == 1, "Only where they are now")
  #expect(try desk.restore().isEmpty)
  #expect(desk.frames == Desk().frames)
}

@Test func leaseLostDuringTheChecksSavesNothing() throws {
  let desk = Desk()
  // The last read before the save.
  desk.strikes = [.init(point: 11, after: true, fault: .revoke)]
  #expect(throws: Superseded.self) { try desk.apply(desk.moves()) }
  #expect(desk.saves == 0)
  #expect(desk.moved.isEmpty)
}

@Test func restoreRefusesARecordThatIsNotOnDisk() throws {
  let desk = Desk()
  try desk.apply(desk.moves())
  let (record, moved) = (desk.record, desk.moved)
  var older = record
  older[notes] = []
  #expect(throws: MoveError.stale) {
    try Moves.restore(older, displays: [screen], connect: desk.connect, journal: desk)
  }
  #expect(desk.record == record)
  #expect(desk.moved == moved)
}
