import CoreGraphics
import Foundation
import Testing

@testable import Azulejos
@testable import AzulejosCore

private let homeFrame = CGRect(x: 80, y: 90, width: 500, height: 400)

@Test func discardedClosureKeepsTheOriginalUntilConfirmed() throws {
  let w = World()
  let p = app(1)
  w.open(1, in: p, at: homeFrame)
  try w.pass()
  let tile = try #require(w.frame(1))
  w.close(1, in: p)
  try w.pass()
  do { try w.pass(isDiscarded: true) } catch is Superseded {}
  #expect(w.engine.tracker.slots.count == 1)
  #expect(w.record[p].first?.frame == homeFrame)
  w.open(1, in: p, at: tile, home: homeFrame)
  try w.pass()
  try w.stop()
  #expect(w.frame(1) == homeFrame)
}

@Test func rejoiningAfterFailedReleaseSurvivesOneEmptyRead() throws {
  let w = World()
  let p = app(1)
  w.open(1, in: p, at: homeFrame)
  try w.pass()
  let tile = try #require(w.frame(1))
  w.apps[p]?.hidden = true
  try w.pass([], released: [p])
  #expect(w.record.count == 1)
  w.apps[p]?.hidden = false
  w.close(1, in: p)
  try w.pass()
  #expect(w.record[p].first?.frame == homeFrame)
  w.open(1, in: p, at: tile, home: homeFrame)
  try w.pass()
  try w.stop()
  #expect(w.frame(1) == homeFrame)
}

@Test func aSliverOnAnotherDisplayDoesNotPermitRestoration() throws {
  let w = World()
  let p = app(1)
  let old = CGRect(x: 80, y: -395, width: 500, height: 400)
  w.displays.append(Display(id: 3, area: CGRect(x: 0, y: -800, width: 1200, height: 800)))
  w.open(1, in: p, at: old)
  try w.pass()
  #expect(w.record.count == 1)
  let upper = w.displays.removeLast()
  let tile = w.frame(1)
  let left = try w.stop()
  #expect(left.first?.errors.first as? MoveError == .displayMissing(old))
  #expect(w.frame(1) == tile)
  #expect(w.record.count == 1)
  w.displays.append(upper)
  try w.stop()
  #expect(w.frame(1) == old)
  #expect(w.record.isEmpty)
}

@Test func writeChecksRespectSpaceMembershipEvenWithAnAXHandle() {
  let shown = Spaces.Shown(display: "Main", current: 1, desktops: [1, 2], fullscreen: [3])
  let located = Spaces.locate([(1, [1]), (2, [2]), (3, [3]), (4, [1, 2])], [shown])
  // One on no Space is told apart from one whose Space belongs to no display.
  let hidden = Spaces.locate([(5, []), (6, [99])], [shown])
  #expect(hidden.nowhere == [5] && hidden.single.isEmpty && located.nowhere.isEmpty)
  let unknown: Accessibility.Locations = ([:], [], [])
  for (id, expected) in [(UInt32(2), Exclusion.elsewhere), (3, .fullscreen), (4, .everywhere)] {
    #expect(
      Accessibility.writeExclusion(id, observed: located, current: unknown) { nil } == expected)
    #expect(
      Accessibility.writeExclusion(id, observed: unknown, current: located) { nil } == expected)
  }
  #expect(Accessibility.writeExclusion(1, observed: located, current: located) { nil } == nil)
  #expect(Accessibility.writeExclusion(1, observed: located, current: located) { .modal } == .modal)
}

/// A restore saw that the late write had arrived, and then a call of its own failed with the window
/// already home. Nothing there could show it again, so the entry would stay until the window closes.
@Test(arguments: 1...3, [.refused, .unanswered] as [Interruption])
func aRestoreThatFailsRemembersThatTheLateWriteArrived(_ call: Int, _ failure: Interruption) throws
{
  let world = World()
  let process = app(1)
  let home = CGRect(x: 71, y: 55, width: 405, height: 304)
  world.open(1, in: process, at: home)
  world.apps[process]?.queuesMoves = true
  world.beforeMove = { [unowned world] _, _ in
    world.interruptions = [world.point + 3: .queued]
  }
  try world.pass()
  world.beforeMove = nil
  world.deliver()
  #expect(world.record[process].first?.awaitingWrite == true)
  #expect(world.frame(1) != home)

  world.interruptions = [world.point + call: failure]
  try world.stop()
  #expect(world.record[process].first?.frame == home, "It is kept until a restore succeeds")
  world.interruptions = [:]
  try world.stop()
  #expect(world.frame(1) == home)
  #expect(world.record.isEmpty)
}

/// macOS keeps the last point of a window that fills its display. That is no sign that the write which
/// timed out before has arrived.
@Test func aRestoreThatEndsOnePointShortKeepsTheOriginalWhileAWriteIsOutstanding() throws {
  let world = World()
  world.clipsResizes = true
  let home = CGRect(x: 60, y: 0, width: 500, height: 800)
  world.open(1, in: app(1), at: home)
  world.open(2, in: app(2), at: CGRect(x: 90, y: 50, width: 400, height: 300))
  world.apps[app(1)]?.queuesMoves = true
  world.apps[app(1)]?.answersInOrder = false
  try world.settle()

  world.gap = 20
  world.beforeMove = { [unowned world] _, id in
    if id == 1 { world.interruptions = [world.point + 1: .queued] }
  }
  try world.pass()
  world.beforeMove = nil
  world.interruptions = [:]
  for _ in 0..<3 {
    try world.stop()
    #expect(world.frame(1)?.height == 799)
    #expect(world.record[app(1)].first?.frame == home)
  }
  world.deliver()
  #expect(world.frame(1)?.width != home.width, "The late write moves it away")
  #expect(try world.stop().isEmpty)
  #expect(world.frame(1)?.width == home.width && world.record.isEmpty)
}

/// A move timed out, and then putting the window back ended half way. The frame between its tile and
/// its original is no sign that the move has arrived. Reduced from the random seed 40171.
@Test(arguments: 1...3, [.refused, .crashAfter, .crashBefore] as [Interruption])
func aRestoreThatEndsHalfWayIsNotTakenForTheLateWrite(_ call: Int, _ failure: Interruption) throws {
  let world = World()
  let process = app(1)
  let home = CGRect(x: 71, y: 55, width: 405, height: 304)
  world.open(1, in: process, at: home)
  world.open(2, in: app(2), at: CGRect(x: 90, y: 50, width: 400, height: 300))
  world.apps[process]?.queuesMoves = true
  world.apps[process]?.answersInOrder = false
  try world.settle()

  world.gap = 20
  world.beforeMove = { [unowned world] _, id in
    if id == 1 { world.interruptions = [world.point + 1: .queued] }
  }
  try world.pass()
  world.beforeMove = { [unowned world] _, id in
    if id == 1 { world.interruptions = [world.point + call: failure] }
  }
  do { try world.stop() } catch is Crashed {}
  world.beforeMove = nil
  world.interruptions = [:]

  if world.crashed { try world.relaunch() } else { try world.stop() }
  #expect(world.frame(1) == home)
  #expect(world.record[process].first?.frame == home, "The write can still arrive")
  world.deliver()
  #expect(world.frame(1) != home, "The late write moves it away")
  #expect(try world.stop().isEmpty)
  #expect(world.frame(1) == home && world.record.isEmpty)
}

@Test func theFileKeepsThatARestoreIsUnderWay() throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  let tile = CGRect(x: 0, y: 0, width: 600, height: 800)
  var entry = WindowSample(id: 1, frame: homeFrame)
  (entry.pendingSource, entry.awaitingWrite) = (tile, true)
  entry.pendingTarget = tile.insetBy(dx: 20, dy: 20)
  var record = RecoveryRecord()
  for isReturning in [nil, true] as [Bool?] {
    entry.isReturning = isReturning
    record[app(1)] = [entry]
    try FileJournal(directory: folder).save(record)
    let loaded = try FileJournal(directory: folder).load()
    #expect(loaded == record)
    let halfWay = CGRect(origin: tile.origin, size: homeFrame.size)
    #expect(
      loaded[app(1)].first?.stillWaiting(at: halfWay, on: World().displays) == (isReturning == true)
    )
  }
}
