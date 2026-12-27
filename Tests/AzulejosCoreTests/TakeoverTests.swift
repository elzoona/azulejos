import CoreGraphics
import Testing

@testable import AzulejosCore

// Starting again while windows of an earlier session could not be put back. `World` checks at every
// write that the first original is on disk.

private let one = app(1)
private let two = app(2)

private func at(_ x: CGFloat) -> CGRect { CGRect(x: x, y: 60, width: 400, height: 300) }

/// Window 11 is on desktop 10, which is shown at the end. 21 and 12 are tiles on desktop 11.
private func world() throws -> World {
  let world = World()
  world.displays = [
    Display(
      id: 1, area: CGRect(x: 0, y: 0, width: 1200, height: 800), space: 11, desktops: [10, 11])
  ]
  world.open(12, in: one, at: at(20))
  world.open(21, in: two, at: at(300))
  try world.settle()
  world.show(10)
  world.open(11, in: one, at: at(100))
  try world.settle()
  world.check()
  return world
}

extension World {
  fileprivate func original(_ id: UInt32, of process: ProcessIdentity) -> CGRect? {
    record[process].first { $0.id == id }?.frame
  }
  fileprivate func change(
    _ id: UInt32, of process: ProcessIdentity, _ edit: (inout Window) -> Void
  ) {
    if var window = apps[process]?.windows[id] {
      edit(&window)
      apps[process]?.windows[id] = window
    }
  }
  /// The user goes to another tab of a window. The one before is in the background, on no Space.
  fileprivate func switchTab(
    of id: UInt32, to new: UInt32, in process: ProcessIdentity, closing: Bool
  ) {
    let old = apps[process]!.windows[id]!
    open(new, in: process, at: old.frame, home: old.home) { $0.space = old.space }
    if closing { return close(id, in: process) }
    change(id, of: process) { ($0.listed, $0.onScreen, $0.space) = (false, false, nil) }
  }
  fileprivate func expectHome() {
    for app in apps.values {
      for (id, window) in app.windows where window.listed {
        #expect(window.frame == window.home, "Window \(id)")
      }
    }
  }
}

@Test func tilingStartsWhileWindowsOnAnotherSpaceWait() throws {
  let world = try world()
  let tile = world.frame(12)
  #expect(try !world.restart())
  #expect(world.frame(11) == at(100), "What is shown was put back")
  #expect(world.record.count == 2)
  try world.settle()
  world.check()
  #expect(world.engine.plan.map(\.window.id) == [11])

  // Now the user goes there. Everything is still where the earlier session put it.
  world.show(11)
  try world.settle()
  world.check()
  #expect(Set(world.engine.plan.map(\.window.id)) == [12, 21])
  #expect(world.frame(12) == tile, "They have their remembered tiles")
  world.gap = 20
  try world.settle()
  #expect(world.original(12, of: one) == at(20) && world.original(21, of: two) == at(300))
  try world.stop()
  world.show(10)
  #expect(try world.stop().isEmpty)
  world.expectHome()
}

@Test func originalsSurviveASecondRestart() throws {
  let world = try world()
  for _ in 0..<2 {
    #expect(try !world.restart())
    try world.settle()
    world.check()
    #expect(world.original(12, of: one) == at(20) && world.original(21, of: two) == at(300))
  }
  world.show(11)
  try world.settle()
  #expect(try !world.restart(), "Now 11 is the one that cannot be reached")
  #expect(world.frame(12) == at(20) && world.original(12, of: one) == nil)
  try world.settle()
  world.show(10)
  try world.settle()
  world.check()
  try world.stop()
  world.show(11)
  #expect(try world.stop().isEmpty)
  world.expectHome()
}

@Test func onlyTheSameLaunchOfAnAppIsTakenOver() throws {
  let world = try world()
  let again = app(2, launch: 2)
  try world.restart {
    world.apps[two] = nil
    // Its window IDs can be the same. They are other windows.
    world.open(21, in: again, at: at(500)) { $0.space = 11 }
  }
  try world.settle()
  #expect(world.record[two].isEmpty && world.original(12, of: one) == at(20))
  world.show(11)
  try world.settle()
  world.check()
  #expect(world.original(21, of: again) == at(500))
}

@Test func anAppThatExitsAfterTheTakeoverLosesItsEntries() throws {
  let world = try world()
  try world.restart()
  world.apps[two] = nil
  try world.pass(exited: [two])
  #expect(world.record[two].isEmpty && world.original(12, of: one) == at(20))
}

@Test func aWindowThatClosedMeanwhileDoesNotWaitForever() throws {
  let world = try world()
  try world.restart { world.close(12, in: one) }
  for _ in 0..<4 { try world.pass() }
  world.check()
  #expect(world.original(12, of: one) == nil)
  #expect(world.original(21, of: two) == at(300))
  #expect(world.engine.setAside.isEmpty)
}

/// It may not be shown for a long time, so its entry must not be dropped before.
@Test(arguments: [true, false])
func aTabThatChangedWhileNothingWasTiledGetsTheOriginal(_ closed: Bool) throws {
  let world = try world()
  try world.restart { world.switchTab(of: 12, to: 13, in: one, closing: closed) }
  for _ in 0..<5 { try world.pass() }
  world.check()
  #expect(world.original(13, of: one) == at(20))
  world.show(11)
  world.gap = 20
  try world.settle()
  world.check()
  #expect(world.frame(13) != at(20) && world.original(13, of: one) == at(20))
  try world.stop()
  #expect(world.frame(13) == at(20))
}

@Test func aTabThatChangesOnAHiddenSpaceAfterTheTakeoverGetsTheOriginal() throws {
  let world = try world()
  try world.restart()
  try world.settle()
  world.switchTab(of: 12, to: 13, in: one, closing: true)
  for _ in 0..<3 { try world.pass() }
  world.show(11)
  world.gap = 20
  try world.settle()
  world.check()
  #expect(world.original(13, of: one) == at(20))
}

/// It is found by its exact frame, although the size of a float is that of the user.
@Test func aTabOfAFloatGetsTheOriginal() throws {
  let world = try world()
  world.show(11)
  world.apps[one]?.focused = 12
  world.frontmost = one
  try world.settle()
  try world.pass(commands: [.float])
  let float = CGRect(x: 333, y: 111, width: 444, height: 222)
  world.change(12, of: one) { $0.frame = float }
  try world.settle()
  #expect(world.engine.arrangement.floats.count == 1 && world.original(12, of: one) == at(20))
  world.show(10)
  try world.settle()
  try world.restart { world.switchTab(of: 12, to: 13, in: one, closing: true) }
  for _ in 0..<5 { try world.pass() }
  world.check()
  #expect(world.frame(13) == float && world.original(13, of: one) == at(20))
}

/// Two apps on desktop 11, while desktop 10 is shown. The one of window 12 has no bundle identifier and
/// so no saved places. Only the record can say where the window was.
private func unnamedWorld() throws -> World {
  let world = World()
  world.unnamed = [1]
  world.displays = [
    Display(
      id: 1, area: CGRect(x: 0, y: 0, width: 1200, height: 800), space: 11, desktops: [10, 11])
  ]
  world.open(12, in: one, at: at(20))
  world.open(21, in: two, at: at(300))
  try world.settle()
  world.show(10)
  return world
}

@Test func aClosedWindowWithoutASuccessorIsDiscardedAtTheStart() throws {
  let world = try unnamedWorld()
  try world.restart {
    world.close(12, in: one)
    world.open(90, in: one, at: at(140)) { $0.space = 11 }
  }
  world.show(11)
  for _ in 0..<4 { try world.pass() }
  world.check()
  #expect(Set(world.engine.plan.map(\.window.id)) == [21, 90])
  #expect(world.original(12, of: one) == nil && world.original(90, of: one) == at(140))
  try world.stop()
  world.expectHome()
}

@Test func theRecordAloneTellsWhichWindowIsTheNextTab() throws {
  let world = try unnamedWorld()
  try world.restart { world.switchTab(of: 12, to: 13, in: one, closing: true) }
  world.show(11)
  world.gap = 20
  try world.settle()
  world.check()
  #expect(Set(world.engine.plan.map(\.window.id)) == [13, 21])
  #expect(world.original(13, of: one) == at(20))
  try world.stop()
  world.expectHome()
}

/// A file of an earlier version does not say where the window was, so 13 may stand in one of our
/// frames. Only that one is left out, and not a window that opens later.
@Test func onlyAWindowThatMayStandInOurFrameIsLeftOut() throws {
  let world = try unnamedWorld()
  let tile = try #require(world.frame(12))
  try world.restart {
    world.switchTab(of: 12, to: 13, in: one, closing: true)
    var record = world.record
    record[one][0].place = nil
    try world.save(record)
  }
  try world.pass()
  #expect(world.engine.leftOut == [one: 1])
  world.show(11)
  world.gap = 20
  world.open(90, in: one, at: at(140))
  for _ in 0..<5 { try world.pass() }
  world.check()
  #expect(world.engine.setAside.isEmpty)
  #expect(Set(world.engine.plan.map(\.window.id)) == [21, 90])
  #expect(world.frame(13) == tile && world.original(13, of: one) == nil)
  #expect(world.original(12, of: one) == at(20), "The next start must know of the doubt")

  // Its own next tab is where it was.
  world.switchTab(of: 13, to: 14, in: one, closing: true)
  for _ in 0..<5 { try world.pass() }
  #expect(world.frame(14) == tile && world.original(14, of: one) == nil)
  // Turning the app off and on again tells nothing new.
  for _ in 0..<5 { try world.pass([two], released: [one]) }
  for _ in 0..<5 { try world.pass() }
  #expect(world.frame(14) == tile && world.original(14, of: one) == nil)
  #expect(world.original(90, of: one) == at(140))

  world.close(14, in: one)
  for _ in 0..<4 { try world.pass() }
  #expect(world.original(12, of: one) == nil, "Nothing is in doubt any more")
}

/// The next session can then tell, although this one took over a file without places.
@Test func aRecordOfAnEarlierVersionGetsItsPlaces() throws {
  let world = try unnamedWorld()
  try world.restart {
    var record = world.record
    record[one][0].place = nil
    try world.save(record)
  }
  for _ in 0..<2 { try world.pass() }
  #expect(world.record[one].first?.place == world.frame(12))
}

/// Two windows at the same frame are not tabs if both are on a desktop.
@Test func aWindowOnAnotherSpaceKeepsItsOriginalToItself() throws {
  let world = try world()
  let tile = try #require(world.frame(12))
  try world.restart()
  world.open(14, in: one, at: tile)
  try world.settle()
  world.check()
  #expect(world.original(12, of: one) == at(20))
  #expect(world.original(14, of: one).map { $0 == tile } ?? true)
}

@Test func anExcludedAppKeepsWhatWaitsForIt() throws {
  let world = try world()
  try world.restart()
  for _ in 0..<4 { try world.pass([one]) }
  #expect(world.original(21, of: two) == at(300))
  // Included again, it goes on with the same original.
  world.show(11)
  try world.settle()
  world.check()
  #expect(world.original(21, of: two) == at(300))
}

@Test func aDiscardedFirstPassKeepsTheTakeover() throws {
  let world = try world()
  try world.restart { world.switchTab(of: 12, to: 13, in: one, closing: true) }
  #expect(throws: Superseded.self) { try world.pass(isDiscarded: true) }
  #expect(world.original(13, of: one) == at(20))
  world.show(11)
  world.gap = 20
  try world.settle()
  world.check()
  #expect(world.original(13, of: one) == at(20) && world.original(21, of: two) == at(300))
}

@Test func aSameSizeWindowDoesNotInheritAClosedWindowsOriginal() throws {
  let w = try world()
  let tile = try #require(w.frame(12))
  let fresh = tile.offsetBy(dx: 65, dy: 0)
  try w.restart {
    w.close(12, in: one)
    w.open(90, in: one, at: fresh) { $0.space = 11 }
  }
  try w.pass()
  #expect(w.original(90, of: one) == nil || w.original(90, of: one) == fresh)
  w.show(11)
  try w.stop()
  #expect(w.frame(90) == fresh)
}

@Test func twoCandidatesCannotBothInheritATile() throws {
  let w = try world()
  let tile = try #require(w.frame(12))
  try w.restart {
    w.switchTab(of: 12, to: 13, in: one, closing: true)
    w.open(90, in: one, at: tile) { $0.space = 10 }
  }
  try w.pass()
  #expect(w.original(90, of: one) != at(20))
  try w.stop()
  #expect(w.frame(90) == tile)
}

/// 12 and a minimized window at the same frame were open at once after the restart. macOS may not say
/// on which desktop a minimized one is.
@Test(arguments: [10, nil] as [UInt64?])
func aWindowThatWasMinimizedBesideAnotherIsNotItsNextTab(space: UInt64?) throws {
  let world = try world()
  let tile = try #require(world.frame(12))
  world.open(13, in: one, at: tile) {
    ($0.exclusion, $0.onScreen, $0.space) = (.minimized, false, space)
  }
  #expect(try !world.restart())
  try world.settle()
  world.close(12, in: one)
  try world.settle()
  #expect(world.engine.setAside.isEmpty)
  #expect(world.original(13, of: one) == nil, "It has never been moved")
  world.change(13, of: one) { ($0.exclusion, $0.onScreen, $0.space) = (nil, true, 10) }
  try world.settle()
  #expect(world.original(13, of: one) == tile, "Its own frame, and not that of 12")
}

/// The display changes before the next read, so the window that is left is elsewhere by then.
@Test func aWindowThatMovedAfterAnotherClosedIsStillNotItsNextTab() throws {
  let world = try world()
  let tile = try #require(world.frame(12))
  world.open(13, in: one, at: tile) { ($0.exclusion, $0.onScreen) = (.minimized, false) }
  #expect(try !world.restart())
  try world.settle()
  world.close(12, in: one)
  world.change(13, of: one) { $0.frame.origin.x += 50 }
  for _ in 0..<4 { try world.pass() }
  #expect(world.engine.setAside.isEmpty)
  #expect(world.original(13, of: one) == nil)
}

/// An app that is ignored while a window of it is on a desktop that is not shown keeps an entry for
/// that one. 11 was open beside it all the time, and 90 since before the app was ignored.
@Test func aWindowThatClosedWhileItsAppWasIgnoredDoesNotSetTheAppAside() throws {
  let world = try world()
  #expect(try !world.restart())
  try world.settle()
  let hidden = try #require(world.frame(12))
  let fresh = hidden.offsetBy(dx: 30, dy: 10)
  world.open(90, in: one, at: fresh) { $0.space = 10 }
  try world.pass([two], released: [one])
  #expect(world.original(12, of: one) == at(20) && world.original(11, of: one) == nil)
  world.close(12, in: one)
  for _ in 0..<2 { try world.pass([two]) }
  try world.settle()
  #expect(world.engine.setAside.isEmpty)
  #expect(world.original(90, of: one) == fresh)
  #expect(world.original(11, of: one) == at(100))
  try world.stop()
  world.show(11)
  try world.stop()
  world.expectHome()
}

/// The same, but the next tab of 12 is in its place by then.
@Test func aTabThatFollowedWhileItsAppWasIgnoredKeepsTheOriginal() throws {
  let world = try world()
  try world.pass([two], released: [one])
  world.switchTab(of: 12, to: 13, in: one, closing: true)
  for _ in 0..<2 { try world.pass([two]) }
  try world.settle()
  #expect(world.engine.setAside.isEmpty)
  #expect(world.original(13, of: one) == at(20))
  world.show(11)
  try world.settle()
  try world.stop()
  world.expectHome()
}

/// The user merges 90 into the window of 12 meanwhile, so it stands in our tile.
@Test func aWindowThatBecameATabWhileItsAppWasIgnoredTakesTheOriginal() throws {
  let world = try world()
  let tile = try #require(world.frame(12))
  world.open(90, in: one, at: at(140)) { $0.space = 11 }
  try world.settle()
  try world.pass([two], released: [one])
  world.close(12, in: one)
  world.change(90, of: one) { ($0.frame, $0.home) = (tile, at(20)) }
  world.truth.separate = []
  for _ in 0..<2 { try world.pass([two]) }
  try world.settle()
  #expect(world.original(90, of: one) == at(20))
  world.show(11)
  try world.settle()
  try world.stop()
  #expect(world.frame(90) == at(20))
}

/// 12 was back at its original when it was last seen, so nothing of ours is left for a tab of it. 13
/// has the same size only because the user gives many windows that size.
@Test(arguments: [0, 65] as [CGFloat])
func aWindowThatClosedAtItsOriginalLeavesNothingToATab(offset: CGFloat) throws {
  let world = try world()
  try world.restart { world.change(12, of: one) { $0.frame = $0.home } }
  for _ in 0..<2 { try world.pass() }
  #expect(world.original(12, of: one) == at(20), "It could not be read yet")
  world.close(12, in: one)
  world.open(13, in: one, at: at(20 + offset)) { $0.space = 11 }
  for _ in 0..<4 { try world.pass() }
  #expect(world.engine.setAside.isEmpty)
  world.show(11)
  try world.settle()
  #expect(world.original(13, of: one) == at(20 + offset))
  try world.stop()
  world.show(10)
  try world.stop()
  world.expectHome()
}

/// 12 floated at its original before it was tiled, and that place still waits in the file beside the one
/// of the tile. The size of the tile is ours all the same.
@Test func anOldPlaceOfAFloatDoesNotHideThatAWindowWasATile() throws {
  let world = try world()
  try world.restart {
    world.switchTab(of: 12, to: 13, in: one, closing: true)
    world.change(13, of: one) { $0.frame.origin.x += 30 }
  }
  var places = world.savedPlaces
  let number = places.last + 1
  places.windows.append(
    .init(
      slot: number, app: "test.app1", frames: [at(20)],
      float: FloatingWindow(at(20), on: world.displays[0])))
  places.displays[0].desktops[0].floats = [number]
  #expect(places.isValid)
  world.engine = Automatic(remembering: places)
  world.engine.takeOver(world.record, bundles: world.bundles)
  try world.pass()
  #expect(world.engine.leftOut == [one: 1])
  world.show(11)
  for _ in 0..<4 { try world.pass() }
  #expect(world.original(13, of: one) == nil, "The frame it has is one of ours")
  #expect(world.original(12, of: one) == at(20), "Nothing is dropped")
}

/// The move of 12 timed out, and then 12 closed. Nothing can move its next tab any more, so that one is
/// tiled again. If 12 is only in the background, the move can still arrive.
@Test(arguments: [true, false], [true, false])
func aTabOfAClosedWindowDoesNotWaitForItsMove(closes: Bool, restarts: Bool) throws {
  let world = World()
  world.apps[one] = World.App(queuesMoves: true, answersInOrder: false)
  world.open(1, in: one, at: at(20))
  world.open(2, in: one, at: at(300))
  try world.settle()
  world.gap = 20
  world.beforeMove = { [unowned world] _, id in
    if id == 1 { world.interruptions = [world.point + 1: .queued] }
  }
  try world.pass()
  (world.beforeMove, world.interruptions) = (nil, [:])
  #expect(world.record[one].first { $0.id == 1 }?.awaitingWrite == true)

  if restarts {
    try world.relaunch(restores: false) { world.switchTab(of: 1, to: 3, in: one, closing: closes) }
  } else {
    world.switchTab(of: 1, to: 3, in: one, closing: closes)
    world.apps[one]?.focused = 3
  }
  let old = world.frame(3)
  for _ in 0..<6 { try world.pass() }
  let entry = try #require(world.record[one].first { $0.id == 3 })
  #expect(entry.frame == at(20))
  #expect((entry.awaitingWrite == true) == !closes)
  #expect((world.frame(3) == old) == !closes, "It gets the new gap")
  world.deliver()
  try world.stop()
  if closes { #expect(world.record.isEmpty && world.frame(3) == at(20)) }
}
