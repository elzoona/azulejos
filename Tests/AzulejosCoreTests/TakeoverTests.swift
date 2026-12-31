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

/// A file of an earlier version does not say where the window was. 13 is its next tab, but nothing tells
/// that, so it is tiled like a new window and stays in its old tile at Stop.
@Test func aWindowIsTiledLikeANewOneIfNothingTellsWhoseItIs() throws {
  let world = try unnamedWorld()
  let tile = try #require(world.frame(12))
  try world.restart {
    world.switchTab(of: 12, to: 13, in: one, closing: true)
    var record = world.record
    record[one][0].place = nil
    try world.save(record)
  }
  world.show(11)
  world.gap = 20
  world.open(90, in: one, at: at(140))
  for _ in 0..<5 { try world.pass() }
  world.check()
  #expect(world.engine.setAside.isEmpty)
  #expect(Set(world.engine.plan.map(\.window.id)) == [13, 21, 90])
  #expect(world.original(13, of: one) == tile && world.original(90, of: one) == at(140))
  #expect(world.original(12, of: one) == nil)
  try world.stop()
  #expect(world.record.isEmpty && world.frame(13) == tile && world.frame(90) == at(140))
}

/// Both stand where 12 was, so neither gets its original, also not once the other one has moved.
@Test func ofSeveralWindowsInOnePlaceNoneGetsTheOriginal() throws {
  let world = try unnamedWorld()
  let tile = try #require(world.frame(12))
  try world.restart {
    world.close(12, in: one)
    for id in [13, 14] as [UInt32] { world.open(id, in: one, at: tile) { $0.space = 11 } }
  }
  world.show(11)
  for _ in 0..<5 { try world.pass() }
  world.check()
  #expect(Set(world.engine.plan.map(\.window.id)) == [13, 14, 21])
  for id in [13, 14] as [UInt32] {
    #expect(world.original(id, of: one).map { $0 == tile } ?? true)
  }
  try world.stop()
  #expect(world.frame(13) == tile && world.frame(14) == tile)
}

/// 12 was followed by 13 and that by 14, before the entry of 12 was dropped. Both have the same
/// original, so it does not matter whose tab 14 is. Reduced from seed 1902 of the interrupted sessions.
@Test func twoEntriesWithTheSameOriginalAreNoDoubt() throws {
  let world = try unnamedWorld()
  try world.restart {
    var record = world.record
    var second = WindowSample(id: 13, frame: at(20))
    second.place = record[one][0].place
    record[one].append(second)
    try world.save(record)
    world.switchTab(of: 12, to: 14, in: one, closing: true)
  }
  world.show(11)
  for _ in 0..<5 { try world.pass() }
  world.check()
  #expect(world.original(14, of: one) == at(20))
  try world.stop()
  world.expectHome()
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

/// 13 is the next tab of 12 and was moved while nothing was tiled, to where 14 once was. The entry of 14
/// went when it closed, so no file names that place and 13 counts as new. Reduced from seed 7624 of
/// `mixedRecoverySessions`, where a display that came back moved it.
@Test func aPlaceWhoseEntryIsGoneTellsNothing() throws {
  let world = World()
  world.displays = [
    Display(
      id: 1, area: CGRect(x: 0, y: 0, width: 1200, height: 800), space: 11, desktops: [10, 11])
  ]
  world.open(12, in: one, at: at(20))
  world.open(14, in: one, at: at(300))
  try world.settle()
  let place = try #require(world.frame(14))
  world.close(14, in: one)
  for _ in 0..<5 { try world.pass() }
  #expect(world.record[one].map(\.id) == [12])
  world.show(10)
  try world.pass()
  try world.restart {
    world.close(12, in: one)
    world.open(13, in: one, at: place, home: at(20)) { $0.space = 11 }
  }
  world.show(11)
  for _ in 0..<5 { try world.pass() }
  world.check()
  #expect(world.original(13, of: one) == place && world.truth.limits == ["new"])
}

/// The move of 12 timed out, and 12 closed. 13 stands where that move was to go. If it arrived, 13 is
/// the next tab of 12. If not, 13 was there before. The files are the same in both cases, so 13 gets
/// the original of 12. Reduced from seed 66576 of the interrupted sessions.
@Test(arguments: [true, false])
func aWindowWhereAnotherWasSentLooksLikeItsNextTab(arrived: Bool) throws {
  let world = try unnamedWorld()
  let target = CGRect(x: 500, y: 200, width: 420, height: 320)
  world.open(13, in: one, at: target, home: arrived ? at(20) : target) { $0.space = 11 }
  try world.restart {
    var record = world.record
    let place = record[one][0].place
    (record[one][0].pendingSource, record[one][0].pendingTarget) = (place, target)
    record[one][0].awaitingWrite = true
    try world.save(record)
    world.close(12, in: one)
  }
  world.show(11)
  for _ in 0..<5 { try world.pass() }
  world.check()
  #expect(world.original(13, of: one) == at(20) && world.original(12, of: one) == nil)
  #expect(world.truth.limits == (arrived ? [] : ["unarrived"]))
  try world.stop()
  #expect(world.record.isEmpty && world.frame(13) == at(20))
}

/// The opposite: the move of 12 timed out, 12 closed, and a window stands in each place where it can have
/// been. Either one can be its next tab, so none gets the original. Reduced from seed 2487 of the
/// interrupted sessions.
@Test(arguments: [true, false])
func ofTwoWindowsWhereOneCanHaveBeenNoneGetsTheOriginal(arrived: Bool) throws {
  let world = try unnamedWorld()
  let target = CGRect(x: 500, y: 200, width: 420, height: 320)
  let place = try #require(world.record[one][0].place)
  world.open(13, in: one, at: target, home: arrived ? at(20) : target) { $0.space = 11 }
  world.open(15, in: one, at: place, home: arrived ? place : at(20)) { $0.space = 11 }
  try world.restart {
    var record = world.record
    (record[one][0].pendingSource, record[one][0].pendingTarget) = (place, target)
    record[one][0].awaitingWrite = true
    try world.save(record)
    world.close(12, in: one)
  }
  world.show(11)
  for _ in 0..<5 { try world.pass() }
  world.check()
  #expect(world.original(13, of: one) == target && world.original(15, of: one) == place)
  #expect(world.original(12, of: one) == nil && world.truth.limits == ["new"])
}

/// 12 was sent to where 14 was, that timed out, and both closed. 13 stands there and can be the next tab
/// of either one, so it gets no original. Only the saved places say where 14 was. Reduced from seed
/// 26325 of the interrupted sessions.
@Test(arguments: [12, 14] as [UInt32])
func aTabInAPlaceThatTwoClaimGetsNoOriginal(of owner: UInt32) throws {
  let world = World()
  world.apps[one] = World.App(queuesMoves: true, answersInOrder: false)
  world.displays = [
    Display(
      id: 1, area: CGRect(x: 0, y: 0, width: 1200, height: 800), space: 11, desktops: [10, 11])
  ]
  world.layout = .fullscreen
  world.open(12, in: one, at: at(20))
  world.open(14, in: one, at: at(300))
  world.apps[one]?.stuck = [12]
  try world.pass()
  try world.pass()
  let tile = try #require(world.frame(14))
  #expect(world.record[one].first { $0.id == 12 }?.pendingTarget == tile)
  #expect(world.frame(12) == at(20))
  world.show(10)
  try world.restart {
    var record = world.record
    let index = try #require(record[one].firstIndex { $0.id == 14 })
    record[one][index].place = nil
    try world.save(record)
    let home = owner == 12 ? at(20) : at(300)
    world.open(13, in: one, at: tile, home: home) { $0.space = 11 }
    for id in [12, 14] as [UInt32] { world.close(id, in: one) }
  }
  world.show(11)
  world.layout = .dwindle
  world.gap = 20
  for _ in 0..<5 { try world.pass() }
  world.check()
  #expect(world.original(13, of: one) == tile)
  #expect(world.truth.limits == ["new"])
  try world.stop()
  #expect(world.record.isEmpty && world.frame(13) == tile)
}
