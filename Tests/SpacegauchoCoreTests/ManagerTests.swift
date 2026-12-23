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

@Test func displaysReconnectAndTabKeepsWeightedSlot() throws {
  var tracker = WindowTracker()
  try observe(&tracker, windows)
  var layout = Layout()
  layout.update(tracker.slots, displays: [left, right], focused: 2)
  layout.weights[2] = 2
  func plan(_ displays: [Display]) -> [Placement] {
    layout.plan(tracker.slots, displays: displays, axis: .columns, gap: 10)
  }
  let original = plan([left, right])
  #expect(original.map(\.display) == [1, 2, 2])
  #expect(original[1].target.width == 780)
  #expect(original[2].target.maxX == 1190)
  #expect(original[0].target.minX == -990)
  layout.update(tracker.slots, displays: [right], focused: nil)
  #expect(plan([right]).map(\.display) == [2, 2, 2])
  try observe(&tracker, [windows[2], windows[0], WindowSample(id: 4, frame: windows[1].frame)], 4)
  layout.update(tracker.slots, displays: [left, right], focused: nil)
  #expect(layout.focus == 2)
  #expect(plan([left, right]).map(\.target) == original.map(\.target))
  #expect(plan([left, right]).map { $0.window.id } == [1, 4, 3])
  try observe(&tracker, [windows[0], windows[2]])
  #expect(plan([left, right]).map(\.slot) == [1, 3])
  #expect(plan([left, right]).last?.target == original.last?.target)
  _ = try tracker.observe(cycle: 4, applications: [(key, .terminated)])
  layout.update(tracker.slots, displays: [left, right], focused: nil)
  #expect(layout.order.isEmpty)
  #expect(layout.focus == nil)
}

private func makeBatch() throws -> MoveBatch {
  var tracker = WindowTracker()
  try observe(&tracker, windows)
  var layout = Layout()
  layout.update(tracker.slots, displays: [right], focused: nil)
  #expect(layout.plan(tracker.slots, displays: [right], axis: .rows, gap: 300).isEmpty)
  let plan = layout.plan(tracker.slots, displays: [right], axis: .rows, gap: 0)
  return MoveBatch(
    plan.map { Move(process: key, window: $0.window, target: $0.target) }, displays: [left, right])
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
  /// Windows that are open but must never be written.
  var excluded: [UInt32: Exclusion] = [:]
  var moved: [UInt32] = []
  var moves: Int { moved.count }
  func exclusion(_ id: UInt32) throws -> Exclusion? { excluded[id] }
  func frame(_ id: UInt32) throws -> CGRect { try #require(frames[id]) }
  func move(_ id: UInt32, to frame: CGRect) throws {
    moved.append(id)
    if id == failMove { throw MoveError.failed }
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

extension Automatic {
  /// A read in which every window is eligible.
  mutating func reflow(
    windows: [WindowSample], focused: UInt32?, displays: [Display], axis: Axis, gap: CGFloat,
    backend: WindowBackend, journal: Journal
  ) throws {
    try reflow(
      .complete(windows: windows, focused: focused, allowsTabReplacement: true),
      displays: displays, axis: axis, gap: gap, backend: backend, journal: journal)
  }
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
  var engine = Automatic(process: key)
  func tick(_ ids: [UInt32], _ axis: Axis = .columns) throws {
    let samples = try ids.map { WindowSample(id: $0, frame: try fake.frame($0)) }
    try engine.reflow(
      windows: samples, focused: 2, displays: [left, right], axis: axis,
      gap: 8, backend: fake, journal: fake)
  }
  try tick([1, 2])
  let moves = fake.moves
  try tick([2, 1])
  #expect(fake.moves == moves)
  try tick([3, 2, 1])
  #expect(engine.plan.map { $0.window.id } == [1, 2, 3])
  #expect(engine.neighbor(of: 1, offset: -1) == 3)
  #expect(engine.neighbor(of: 3, offset: 1) == 1)
  #expect(engine.neighbor(of: 2, offset: 2) == 1)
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
  var engine = Automatic(process: key)
  try engine.reflow(
    windows: [windows[1]], focused: 2, displays: [right], axis: .columns, gap: 10, backend: fake,
    journal: fake)
  let target = try fake.frame(2)
  fake.frames[2] = nil
  fake.frames[9] = target
  try engine.reflow(
    windows: [], focused: nil, displays: [right], axis: .rows, gap: 4, backend: fake, journal: fake)
  try engine.reflow(
    windows: [WindowSample(id: 9, frame: target)], focused: 9, displays: [right], axis: .rows,
    gap: 4, backend: fake, journal: fake)
  #expect(engine.plan.first?.slot == 1)
  let saved = fake.saved
  #expect(saved.originals == [WindowSample(id: 9, frame: windows[1].frame)])
  try Moves.restore(saved, backend: fake, journal: fake)
  #expect(fake.frames[9] == windows[1].frame)
}

@Test func automaticFailedAdmissionPreservesPriorSessionAndRevision() throws {
  let fake = Fake()
  var engine = Automatic(process: key)
  try engine.reflow(
    windows: [windows[1]], focused: 2, displays: [right], axis: .columns, gap: 8, backend: fake,
    journal: fake)
  let first = fake.saved
  let moves = fake.moves
  fake.failSave = true
  let snapshot = [WindowSample(id: 2, frame: try fake.frame(2)), windows[2]]
  #expect(throws: MoveError.failed) {
    try engine.reflow(
      windows: snapshot, focused: 2, displays: [right], axis: .columns, gap: 8, backend: fake,
      journal: fake)
  }
  #expect(fake.saved == first)
  #expect(fake.moves == moves)
  #expect(engine.tracker.revision == 1)
}

/// The engine reports a refused size. Whether the session goes on is up to the host.
@Test func reflowReportsARefusedSize() throws {
  let fake = Fake()
  var engine = Automatic(process: key)
  fake.constrain = 2
  let results = try engine.reflow(
    .complete(windows: windows, focused: 2, allowsTabReplacement: true),
    displays: [left, right], axis: .columns, gap: 8, backend: fake, journal: fake)
  #expect(results.map(\.refused) == [false, true, false])
  #expect(results.map(\.frame) == [fake.frames[1], fake.frames[2], fake.frames[3]])
  #expect(engine.tracker.revision == 1)
}

@Test func reflowFailsWhenAWindowStaysWhereItWas() throws {
  let fake = Fake()
  var engine = Automatic(process: key)
  #expect(throws: MoveError.failed) {
    try engine.reflow(
      .complete(windows: windows, focused: 2, allowsTabReplacement: true),
      displays: [left, right], axis: .columns, gap: 8, backend: Stuck(window: fake), journal: fake)
  }
  #expect(engine.tracker.revision == 0)
  #expect(fake.saved.count == 3)
}

@Test func failedReflowCommitsNothingAndRetryRestoresOnlyOutstandingWindows() throws {
  let fake = Fake()
  var engine = Automatic(process: key)
  func tick(_ ids: [UInt32]) throws {
    let samples = try ids.map { WindowSample(id: $0, frame: try fake.frame($0)) }
    try engine.reflow(
      windows: samples, focused: 2, displays: [left, right], axis: .columns,
      gap: 8, backend: fake, journal: fake)
  }
  try tick([1, 2])
  let committed = engine
  fake.moved = []
  // Admitting window 3 resizes 2, then fails on the second write.
  fake.failMove = 3
  #expect(throws: MoveError.failed) { try tick([1, 2, 3]) }
  #expect(fake.moved == [2, 3])
  #expect(engine.tracker.revision == committed.tracker.revision)
  #expect(engine.tracker.slots == committed.tracker.slots)
  #expect(engine.plan == committed.plan)
  #expect(engine.layout.order == committed.layout.order)
  let session = fake.saved
  #expect(session == RecoveryRecord([Session(process: key, originals: windows)]))

  fake.failMove = 2
  #expect(throws: MoveError.failed) { try Moves.restore(session, backend: fake, journal: fake) }
  let outstanding = fake.saved
  #expect(outstanding == RecoveryRecord([Session(process: key, originals: [windows[1]])]))
  #expect(fake.frames[1] == windows[0].frame)
  #expect(fake.frames[3] == windows[2].frame)

  fake.failMove = nil
  fake.moved = []
  try Moves.restore(outstanding, backend: fake, journal: fake)
  #expect(fake.moved == [2])
  #expect(fake.frames == Fake().frames)
  #expect(fake.saved.isEmpty)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func managerCleansUpFailedReflowAndRetriesOnlyOutstandingWindows() async throws {
  let worker = Worker(visible: [1, 2])
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  let manager = session.manager
  let fake = worker.fake

  try #require(await worker.reached() == .tick)
  // A focus command queued during the pass starts the next one without the polling delay.
  session.keys.action?(.next)
  worker.release()
  try #require(await worker.reached() == .tick)
  let revision = manager.tracker.revision
  let slots = manager.tracker.slots
  #expect(slots.map(\.id) == [1, 2])
  worker.visible = [1, 2, 3]
  fake.moved = []
  fake.failMove = 3
  worker.release()

  try #require(await worker.reached() == .restore)
  #expect(fake.moved == [2, 3])
  #expect(session.keys.action == nil)
  #expect(!manager.automatic)
  #expect(manager.busy)
  #expect(manager.tracker.revision == revision)
  #expect(manager.tracker.slots == slots)
  #expect(manager.pending == RecoveryRecord([Session(process: key, originals: windows)]))
  #expect(try session.journal.load() == manager.pending)
  fake.failMove = 2
  await session.releaseAndFinish()

  let outstanding = RecoveryRecord([Session(process: key, originals: [windows[1]])])
  #expect(!manager.busy)
  #expect(manager.pending == outstanding)
  #expect(try session.journal.load() == outstanding)
  #expect(manager.activity.latestError?.contains("Restore — MoveError.failed") == true)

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
