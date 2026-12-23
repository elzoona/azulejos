import CoreGraphics
import Foundation
import SpacegauchoCore
import Testing

@testable import Spacegaucho

private let key = ProcessIdentity(pid: 73, launchedAt: 99)
private let left = Display(id: 1, area: CGRect(x: -1000, y: 24, width: 1000, height: 800))
private let right = Display(id: 2, area: CGRect(x: 0, y: 0, width: 1200, height: 900))
private let windows = [
  WindowSample(id: 1, frame: CGRect(x: -600, y: 60, width: 500, height: 500)),
  WindowSample(id: 2, frame: CGRect(x: 100, y: 60, width: 500, height: 500)),
  WindowSample(id: 3, frame: CGRect(x: 200, y: 60, width: 500, height: 500)),
]

private func observe(
  _ tracker: inout WindowTracker, _ windows: [WindowSample], _ focus: UInt32? = nil
) throws {
  _ = try tracker.observe(
    cycle: tracker.revision + 1,
    applications: [(key, .complete(windows: windows, focused: focus, allowsTabReplacement: true))])
}

private func complete(_ windows: [WindowSample], _ focus: UInt32? = nil) -> Evidence {
  .complete(windows: windows, focused: focus, allowsTabReplacement: true)
}

@Test func displaysReconnectAndTabKeepsWeightedSlot() throws {
  var tracker = WindowTracker()
  try observe(&tracker, windows)
  var arrangement = Arrangement()
  func update(_ displays: [Display], focused: Int? = nil) {
    arrangement.update(
      tracker.slots, displays: displays, layout: .columns, gap: 10, focused: focused)
  }
  var plan: [Placement] { arrangement.plan(tracker.slots) }
  update([left, right], focused: 2)
  // The first of the two tiles there takes more than its half.
  let isNews = arrangement.learn(
    2, asked: plan[1].target, got: CGRect(x: 0, y: 0, width: 780, height: 880))
  #expect(isNews)
  let original = plan
  #expect(original.map(\.display) == [1, 2, 2])
  #expect(original[1].target.width == 780)
  #expect(original[2].target.maxX == 1190)
  #expect(original[0].target.minX == -990)
  let trees = arrangement.tilings.mapValues(\.tree)
  update([right])
  #expect(plan.map(\.display) == [2, 2, 2])
  #expect(arrangement.tilings.mapValues(\.tree) == trees)
  try observe(&tracker, [windows[2], windows[0], WindowSample(id: 4, frame: windows[1].frame)], 4)
  update([left, right])
  #expect(arrangement.focus == 2)
  // The size was learned before the displays changed, so it is not trusted any more.
  #expect(plan[1].target.width == 585)
  #expect(plan.map(\.window.id) == [1, 4, 3])
  let halves = plan
  try observe(&tracker, [windows[0], windows[2]])
  #expect(plan.map(\.slot) == [1, 3])
  #expect(plan.last?.target == halves.last?.target)
  _ = try tracker.observe(cycle: 4, applications: [(key, .terminated)])
  update([left, right])
  #expect(arrangement.tilings.isEmpty)
  #expect(arrangement.focus == nil)
}

/// Three rows.
private func makeBatch() throws -> MoveBatch {
  var tracker = WindowTracker()
  try observe(&tracker, windows)
  var arrangement = Arrangement()
  arrangement.update(tracker.slots, displays: [right], layout: .rows, gap: 0)
  return MoveBatch(
    arrangement.plan(tracker.slots).map {
      Move(process: key, window: $0.window, target: $0.target)
    },
    displays: [left, right])
}

extension MoveBatch {
  func apply(backend: WindowBackend, journal: Journal) throws {
    _ = try apply(connect: { _ in backend }, journal: journal, lease: PassLease())
  }
}

final class Fake: WindowBackend, Journal {
  var saved = RecoveryRecord()
  var frames = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0.frame) })
  var failSave = false
  var failMove: UInt32?
  /// Accept the write but land one point short, like an app with its own size constraints.
  var constrain: UInt32?
  /// The smallest widths that windows accept.
  var minimums: [UInt32: CGFloat] = [:]
  /// Windows that are open but must never be written.
  var excluded: [UInt32: Exclusion] = [:]
  var moved: [UInt32] = []
  var moves: Int { moved.count }
  func exclusion(_ id: UInt32) throws -> Exclusion? { excluded[id] }
  func frame(_ id: UInt32) throws -> CGRect { try #require(frames[id]) }
  func move(_ id: UInt32, to frame: CGRect) throws {
    moved.append(id)
    if id == failMove { throw MoveError.failed }
    var frame = frame
    frame.size.width = max(frame.width, minimums[id] ?? 0)
    frames[id] =
      id == constrain
      ? CGRect(x: frame.minX, y: frame.minY, width: frame.width - 1, height: frame.height) : frame
  }
  func load() throws -> RecoveryRecord { saved }
  func save(_ record: RecoveryRecord) throws {
    if failSave { throw MoveError.failed }
    saved = record
  }
}

extension Moves {
  /// One backend for everything, every display connected. Throws the first reason, if any.
  static func restore(
    _ record: RecoveryRecord, backend: WindowBackend, journal: Journal
  ) throws {
    let everywhere = Display(id: 0, area: CGRect(x: -5000, y: -5000, width: 10000, height: 10000))
    let unrestored = try restore(
      record, displays: [everywhere], connect: { _ in backend }, journal: journal)
    if let left = unrestored.first { throw left.error }
  }
}

extension RecoveryRecord {
  /// Entries of every process.
  var originals: [WindowSample] { sessions.flatMap(\.originals) }
}

@Test func staleOrUnsavedPlanNeverMoves() throws {
  let fake = Fake()
  let batch = try makeBatch()
  #expect(batch.moves.map { $0.target.minY } == [0, 300, 600])
  fake.failSave = true
  #expect(throws: MoveError.failed) {
    try batch.apply(backend: fake, journal: fake)
  }
  fake.failSave = false
  fake.frames[3] = .zero
  #expect(throws: MoveError.stale) {
    try batch.apply(backend: fake, journal: fake)
  }
  #expect(fake.moves == 0)
}

@Test func partialFailureRestoresEarlierMoves() throws {
  let fake = Fake()
  fake.failMove = 2
  let batch = try makeBatch()
  #expect(throws: MoveError.failed) {
    try batch.apply(backend: fake, journal: fake)
  }
  #expect(fake.frames == Fake().frames)
  #expect(fake.saved.isEmpty)
}

@Test func restoreRetainsOnlyUnconfirmedEntriesAndSurvivesWriteFailure() throws {
  let fake = Fake()
  try makeBatch().apply(backend: fake, journal: fake)
  let session = fake.saved
  fake.failMove = 2
  #expect(throws: MoveError.failed) { try Moves.restore(session, backend: fake, journal: fake) }
  let remaining = fake.saved
  #expect(remaining.originals == [windows[1]])
  fake.failMove = nil
  fake.failSave = true
  #expect(throws: MoveError.failed) { try Moves.restore(remaining, backend: fake, journal: fake) }
  #expect(fake.saved == remaining)
  fake.failSave = false
  try Moves.restore(remaining, backend: fake, journal: fake)
  #expect(fake.saved.isEmpty)
}

@Test func relaunchReadsPrivateJournalAndRefusesCorruption() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: dir) }
  let fake = Fake()
  try makeBatch().apply(backend: fake, journal: FileJournal(directory: dir))
  let file = dir.appendingPathComponent("restore.json")
  let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
  #expect(attributes[.posixPermissions] as? Int == 0o600)
  let journal = FileJournal(directory: dir)
  let saved = try journal.load()
  #expect(saved.originals == windows)
  #expect(throws: MoveError.pending) {
    try makeBatch().apply(backend: fake, journal: journal)
  }
  try Moves.restore(saved, backend: fake, journal: journal)
  #expect(fake.frames == Fake().frames)
  #expect(try journal.load().isEmpty)
  try Data("bad".utf8).write(to: file)
  #expect(throws: RecoveryError.damaged) { try journal.load() }
}

@Test func automaticReflowsNewWindowsAndRestoresFirstFrames() throws {
  let fake = Fake()
  var engine = Automatic()
  func tick(_ ids: [UInt32], _ layout: TileLayout = .columns) throws {
    let samples = try ids.map { WindowSample(id: $0, frame: try fake.frame($0)) }
    // The app keeps the third window after closing it, so it keeps its original.
    try engine.reflow(
      .complete(windows: samples, existing: [3], focused: 2, allowsTabReplacement: true),
      displays: [left, right], layout: layout, gap: 8, backend: fake, journal: fake)
  }
  try tick([1, 2])
  let moves = fake.moves
  try tick([2, 1])
  #expect(fake.moves == moves)
  try tick([3, 2, 1])
  #expect(engine.plan.map { $0.window.id } == [1, 2, 3])
  let width = engine.plan[1].target.width
  try tick([1, 2, 3], .rows)
  #expect(engine.plan[1].target.width > width)
  for _ in 0..<3 { try tick([1, 2], .rows) }
  #expect(engine.tracker.slots.count == 3)
  try tick([1, 2], .rows)
  #expect(engine.tracker.slots.count == 2)
  #expect(engine.plan[1].target.height == right.area.height - 16)
  let saved = fake.saved
  #expect(saved.originals == windows)
  try Moves.restore(saved, backend: fake, journal: fake)
  #expect(fake.frames == Fake().frames)
}

@Test func replacementUsesIntendedFrameEvenImmediatelyAfterWrite() throws {
  let fake = Fake()
  var engine = Automatic()
  try engine.reflow(
    windows: [windows[1]], focused: 2, displays: [right], layout: .columns, gap: 10, backend: fake,
    journal: fake)
  let target = try fake.frame(2)
  fake.frames[2] = nil
  fake.frames[9] = target
  try engine.reflow(
    windows: [], focused: nil, displays: [right], layout: .rows, gap: 4, backend: fake,
    journal: fake)
  try engine.reflow(
    windows: [WindowSample(id: 9, frame: target)], focused: 9, displays: [right], layout: .rows,
    gap: 4, backend: fake, journal: fake)
  #expect(engine.plan.first?.slot == 1)
  let saved = fake.saved
  #expect(saved.originals == [WindowSample(id: 9, frame: windows[1].frame)])
  try Moves.restore(saved, backend: fake, journal: fake)
  #expect(fake.frames[9] == windows[1].frame)
}

@Test func automaticFailedAdmissionPreservesPriorSessionAndRevision() throws {
  let fake = Fake()
  var engine = Automatic()
  try engine.reflow(
    windows: [windows[1]], focused: 2, displays: [right], layout: .columns, gap: 8, backend: fake,
    journal: fake)
  let first = fake.saved
  let moves = fake.moves
  fake.failSave = true
  let snapshot = [WindowSample(id: 2, frame: try fake.frame(2)), windows[2]]
  #expect(throws: JournalError.self) {
    try engine.reflow(
      windows: snapshot, focused: 2, displays: [right], layout: .columns, gap: 8, backend: fake,
      journal: fake)
  }
  #expect(fake.saved == first)
  #expect(fake.moves == moves)
  #expect(engine.plan.first?.slot == 1)
}

@Test func reflowFailsWhenAWindowStaysWhereItWas() throws {
  let fake = Fake()
  var engine = Automatic()
  #expect(throws: MoveError.failed) {
    try engine.reflow(
      complete(windows, 2), displays: [left, right], gap: 8, backend: Stuck(window: fake),
      journal: fake)
  }
  #expect(engine.tracker.slots.map(\.lastSeen) == windows)
  // It never moved, so nothing is left to restore.
  #expect(fake.frames == Fake().frames)
}

@Test func failedReflowUndoesItsOwnMovesAndKeepsTheFirstOriginals() throws {
  let fake = Fake()
  var engine = Automatic()
  func tick(_ ids: [UInt32]) throws {
    let samples = try ids.map { WindowSample(id: $0, frame: try fake.frame($0)) }
    try engine.reflow(
      windows: samples, focused: 2, displays: [left, right], gap: 8, backend: fake, journal: fake)
  }
  try tick([1, 2])
  let tiled = fake.frames
  let session = fake.saved
  fake.moved = []
  // Admitting window 3 resizes 2, then fails on the second write. Window 2 goes back to its tile.
  fake.failMove = 3
  #expect(throws: MoveError.failed) { try tick([1, 2, 3]) }
  #expect(fake.moved == [2, 3, 2])
  #expect(fake.frames == tiled)
  #expect(engine.tracker.slots.map(\.lastSeen.frame) == [1, 2, 3].map { tiled[$0]! })
  #expect(session == RecoveryRecord([Session(process: key, originals: Array(windows[...1]))]))
  #expect(fake.saved == session)

  fake.failMove = 2
  #expect(throws: MoveError.failed) { try Moves.restore(session, backend: fake, journal: fake) }
  let outstanding = fake.saved
  #expect(outstanding == RecoveryRecord([Session(process: key, originals: [windows[1]])]))
  #expect(fake.frames[1] == windows[0].frame)

  fake.failMove = nil
  fake.moved = []
  try Moves.restore(outstanding, backend: fake, journal: fake)
  #expect(fake.moved == [2])
  #expect(fake.frames == Fake().frames)
  #expect(fake.saved.isEmpty)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func failedMovesUndoOnlyTheirPassAndARestoreCanBeRepeated() async throws {
  let worker = Worker(visible: [1, 2])
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  let manager = session.manager
  let fake = worker.fake

  try #require(await worker.reached() == .tick)
  // A focus command queued during the pass starts the next one without the polling delay.
  session.keys.action?(.focusNext)
  worker.release()
  try #require(await worker.reached() == .tick)
  let tiled = fake.frames
  #expect(manager.tracker.slots.map(\.id) == [1, 2])
  worker.visible = [1, 2, 3]
  fake.moved = []
  fake.failMove = 3
  worker.release()
  #expect(await session.time.idle() == .milliseconds(400))
  #expect(fake.moved == [2, 3, 2])
  #expect(fake.frames == tiled)
  #expect(manager.automatic)
  #expect(manager.activity.latestError?.contains("MoveError.failed") == true)
  #expect(
    try session.journal.load()
      == RecoveryRecord([Session(process: key, originals: Array(windows[...1]))]))

  fake.failMove = 2
  session.keys.action?(.stop)
  try #require(await worker.reached() == .restore)
  await session.releaseAndFinish()
  let outstanding = RecoveryRecord([Session(process: key, originals: [windows[1]])])
  #expect(!manager.busy)
  #expect(manager.pending == outstanding)
  #expect(try session.journal.load() == outstanding)
  #expect(
    manager.activity.latestError?.hasSuffix("Restore (Fake App) — MoveError.failed") == true)

  fake.failMove = nil
  fake.moved = []
  manager.restore()
  try #require(await worker.reached() == .restore)
  await session.releaseAndFinish()
  #expect(fake.moved == [2])
  #expect(fake.frames == Fake().frames)
  #expect(manager.pending.isEmpty)
  #expect(try session.journal.load().isEmpty)
  #expect(!worker.usedMainThread)
}

/// macOS clips a resize at the bottom of the display, measured from the window's current position.
@Test func tallTargetSurvivesResizeClippingAtOldPosition() throws {
  let bottom: CGFloat = 0
  var frame = CGRect(x: 3773, y: -1194, width: 420, height: 292)
  let target = CGRect(x: 2776, y: -1401, width: 843, height: 1393)
  try Moves.place(
    target,
    resize: { size in
      frame.size = CGSize(width: size.width, height: min(size.height, bottom - frame.minY))
    },
    reposition: { frame.origin = $0 })
  #expect(frame == target)
}

/// Seen with a terminal that hung off the bottom of its display. It came back 517 points tall, so
/// its entry was never retired and tiling could not start again.
@Test(arguments: [
  CGRect(x: 8, y: 42, width: 650, height: 492), CGRect(x: -52, y: 465, width: 1506, height: 517),
])
func aWindowThatHungOffTheBottomIsRestoredWhole(_ start: CGRect) throws {
  let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
  let menuBar: CGFloat = 34
  let original = CGRect(x: -52, y: 465, width: 1506, height: 888)
  var frame = start
  try Moves.place(
    original, on: display,
    resize: { size in
      let height = min(size.height, display.maxY - frame.minY)
      frame.size = CGSize(width: size.width, height: height)
    },
    reposition: { frame.origin = CGPoint(x: $0.x, y: max($0.y, menuBar)) })
  #expect(frame == original)
}

/// The detour is visible, so a window that fits never takes it.
@Test func aWindowInsideItsDisplayIsMovedOnce() throws {
  var positions: [CGPoint] = []
  let target = CGRect(x: 0, y: 500, width: 700, height: 482)
  try Moves.place(
    target, on: CGRect(x: 0, y: 0, width: 1512, height: 982), resize: { _ in },
    reposition: { positions.append($0) })
  #expect(positions == [target.origin])
}
