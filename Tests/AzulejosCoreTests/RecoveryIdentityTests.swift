import CoreGraphics
import Testing

@testable import AzulejosCore

private let original = CGRect(x: 80, y: 90, width: 500, height: 400)

@Test func aNewWindowWithoutAReachableTitleBarIsLeftAlone() throws {
  let w = World()
  let p = app(1)
  let old = original.offsetBy(dx: 0, dy: -485)
  w.open(1, in: p, at: old)
  try w.pass()
  #expect(w.writes.isEmpty)
  try w.stop()
  #expect(w.record.isEmpty)
}

@Test func aDragBetweenBatchWritesSurvivesRollbackAndStop() throws {
  let w = World()
  let p = app(1)
  w.open(1, in: p, at: original)
  w.open(2, in: p, at: original.offsetBy(dx: 300, dy: 0))
  let drag = original.offsetBy(dx: 20, dy: 40)
  var other: UInt32 = 0
  w.beforeMove = { _, first in
    guard other == 0 else { return }
    other = first == 1 ? 2 : 1
    w.apps[p]?.windows[other]?.frame = drag
  }
  try w.pass()
  #expect(other != 0)
  #expect(w.frame(other) == drag)
  try w.stop()
  #expect(w.frame(other) == drag)
}

@Test func aTabSwitchDuringFailedReleaseKeepsTheOriginal() throws {
  let w = World()
  let p = app(1)
  w.open(1, in: p, at: original)
  try w.pass()
  let tile = try #require(w.frame(1))
  w.apps[p]?.hidden = true
  try w.pass([], released: [p])
  #expect(w.record.count == 1)
  w.apps[p]?.hidden = false
  w.close(1, in: p)
  w.open(2, in: p, at: tile, home: original)
  w.apps[p]?.focused = 2
  try w.pass()
  try w.pass()
  #expect(w.record[p].first?.frame == original)
  try w.stop()
  #expect(w.frame(2) == original)
}

@Test func aMissingJournalIsRecreatedBeforeEndingThePass() throws {
  let w = World()
  let p = app(1)
  w.open(1, in: p, at: original)
  try w.pass()
  #expect(w.record.count == 1)
  w.truth.isTampered = true
  try w.save(RecoveryRecord())
  #expect(throws: MoveError.pending) { try w.pass() }
  #expect(w.writes.isEmpty && w.record[p].first?.frame == original)
  try w.stop()
  #expect(w.frame(1) == original)
}

@Test(arguments: [1, 4]) func aVisibleWindowCannotGiveItsOriginalToAFocusedNeighbor(_ misses: Int)
  throws
{
  let w = World()
  let p = app(1)
  w.open(1, in: p, at: original)
  try w.pass()
  let tile = try #require(w.frame(1))
  w.apps[p]?.windows[1]?.listed = false
  #expect(w.window(1)?.onScreen == true)
  w.open(2, in: p, at: tile)
  w.apps[p]?.focused = 2
  for _ in 0..<misses { try w.pass() }
  #expect(w.record[p].contains { $0.id == 1 })
  w.apps[p]?.windows[1]?.listed = true
  try w.stop()
  #expect(w.frame(1) == original)
  #expect(w.frame(2) == tile)
}

@Test func aChangedOriginalForTheSameLaunchBlocksTheNextPass() throws {
  let w = World()
  let p = app(1)
  w.open(1, in: p, at: original)
  try w.pass()
  var other = w.record
  other[p] = [WindowSample(id: 1, frame: original.offsetBy(dx: 9, dy: 9))]
  w.truth.isTampered = true
  try w.save(other)
  #expect(throws: MoveError.pending) { try w.pass() }
  #expect(w.writes.isEmpty && w.reads.isEmpty && w.record == other)
}

@Test func aMissingJournalBeforeClosureCommitKeepsAllOriginals() throws {
  let w = World()
  let p = app(1)
  w.open(1, in: p, at: original)
  w.open(2, in: p, at: original.offsetBy(dx: 300, dy: 0))
  try w.pass()
  let saved = w.record
  w.close(2, in: p)
  try w.pass()
  var report = Automatic.Report()
  try w.engine.run(
    .init(displays: w.displays, settings: w.settings, apps: [p]),
    journal: w, lease: w.lease, time: { w.now + ms(500) }, report: &report,
    open: { process, _ in try w.connect(process) })
  try #require(report.hasRetirements)
  w.truth.isTampered = true
  // The one that stays has the whole display now.
  let before = w.record
  #expect(before.withoutPlaces == saved.withoutPlaces)
  try w.save(RecoveryRecord())
  #expect(throws: MoveError.pending) { try report.commitRetirements(to: w) }
  #expect(w.record == before)
}

/// Window 1 waits for a write and was moved since, so its slot is still at its original. Window 2 is at
/// home beside that. It needs no original of another one, also without the calls that tell windows from
/// tabs.
@Test func aWindowAtTheOriginalOfAnotherOneKeepsItsOwn() throws {
  let w = World()
  let p = app(1)
  let beside = original.offsetBy(dx: 1, dy: 2)
  w.open(1, in: p, at: original)
  w.open(2, in: p, at: beside)
  w.apps[p]?.queuesMoves = true
  w.apps[p]?.stuck = [1]
  try w.pass()
  #expect(w.record[p].first { $0.id == 1 }?.awaitingWrite == true)
  w.apps[p]?.stuck = []
  try w.pass([], released: [p])
  w.apps[p]?.windows[1]?.frame.origin.x += 300
  w.apps[p]?.windows[1]?.exclusion = .auxiliary
  try w.pass()
  #expect(w.record[p].first { $0.id == 2 }.map { $0.frame == beside } ?? true)
  try w.stop()
  #expect(w.frame(2) == beside)
}

/// Neither window can fill the display, so both stand in the same place. Once 1 has closed, 2 looks
/// like a tab of it. It has its own original already and never needs that of 1, also not after that was
/// put back and retired.
@Test func aWindowWithAnOriginalIsNeverTheHeirOfAnotherOne() throws {
  let w = World()
  let p = app(1)
  w.layout = .fullscreen
  let homes = [original, original.offsetBy(dx: 21, dy: 9)]
  for (id, home) in zip([1, 2] as [UInt32], homes) {
    w.open(id, in: p, at: home) { $0.maximum = CGSize(width: 700, height: 600) }
    try w.settle()
  }
  try #require(w.frame(1) == w.frame(2))
  w.close(1, in: p)
  for _ in 0..<6 { try w.pass() }
  #expect(w.record[p].map(\.id) == [2])
  try w.pass([], released: [p])
  #expect(w.record.isEmpty && w.frame(2) == homes[1])
  try w.settle()
  #expect(w.record[p].first?.frame == homes[1])
  try w.stop()
  #expect(w.frame(2) == homes[1])
}
