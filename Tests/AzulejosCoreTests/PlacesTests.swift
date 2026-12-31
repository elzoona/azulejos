import CoreGraphics
import Foundation
import Testing

@testable import Azulejos
@testable import AzulejosCore

private let one = app(1)
private let two = app(2)
private let again = app(2, launch: 2)

private func place(_ x: CGFloat, _ y: CGFloat = 40) -> CGRect {
  CGRect(x: x, y: y, width: 400, height: 300)
}

/// On display 1 window 11 of one app is beside 21 and 22 of another, which are on top of each other
/// and have more than half. Window 23 is alone on display 2.
private func start() throws -> World {
  let world = World()
  world.open(11, in: one, at: place(20))
  world.open(21, in: two, at: place(40))
  world.open(22, in: two, at: place(60))
  world.open(23, in: two, at: place(1300))
  world.frontmost = two
  world.apps[two]?.focused = 21
  try world.settle()
  try world.pass(commands: [.larger, .larger])
  try world.settle()
  #expect(world.engine.plan.map(\.window.id) == [11, 21, 22, 23])
  world.frontmost = one
  world.apps[one]?.focused = 11
  try world.pass()
  return world
}

extension World {
  fileprivate func target(_ id: UInt32) -> CGRect? {
    engine.plan.first { $0.window.id == id }?.target
  }
  fileprivate var floats: [UInt32] {
    engine.tracker.slots.filter { engine.arrangement.floats[$0.id] != nil }.map(\.lastSeen.id)
  }
  /// Let time go by with a pass every few seconds, as for an idle desktop.
  fileprivate func wait(_ seconds: Int, _ managed: [ProcessIdentity]? = nil) throws {
    for _ in 0..<seconds / 2 {
      now += ms(1500)
      try pass(managed)
    }
  }
  /// The app exits, and the host knows it.
  fileprivate func quit(_ process: ProcessIdentity) throws {
    apps[process] = nil
    try pass(exited: [process])
  }
  fileprivate func reopen(_ id: UInt32, in process: ProcessIdentity, at frame: CGRect?) throws {
    open(id, in: process, at: try #require(frame))
  }
}

// MARK: An app that is launched again

@Test func aRelaunchedAppGetsItsTilesBack() throws {
  let world = try start()
  let frames = world.engine.plan.map(\.target)
  try world.quit(two)
  world.check()
  #expect(world.engine.plan.map(\.window.id) == [11])
  #expect(world.frame(11) == world.displays[0].area.insetBy(dx: 8, dy: 8), "The rest is filled")
  #expect(world.record.sessions.map(\.process) == [one])

  // Apps open their windows where they were, in any order.
  try world.reopen(33, in: again, at: frames[3])
  try world.reopen(32, in: again, at: frames[2])
  try world.reopen(31, in: again, at: frames[1])
  try world.settle()
  world.check()
  #expect(world.engine.plan.map(\.window.id) == [11, 31, 32, 33])
  #expect(world.engine.plan.map(\.target) == frames)
  #expect(world.engine.arrangement.departed.isEmpty)
}

@Test func windowsThatAppearOneByOneEachGetAPlace() throws {
  let world = try start()
  let frames = world.engine.plan.map(\.target)
  try world.quit(two)
  // One at the size it had, elsewhere. It is not the first in order.
  world.open(32, in: again, at: CGRect(origin: CGPoint(x: 5, y: 5), size: frames[2].size))
  try world.wait(4)
  world.check()
  #expect(world.target(32) == frames[2].union(frames[1]), "It has the space of both")
  // The others tell nothing about where they were, so they go by the order of the windows before.
  world.open(31, in: again, at: place(70))
  try world.wait(4)
  world.open(33, in: again, at: place(90))
  try world.settle()
  world.check()
  #expect(world.engine.plan.map(\.window.id) == [11, 31, 32, 33])
  #expect(world.engine.plan.map(\.target) == frames)
  // There is no place left.
  world.open(34, in: again, at: place(110))
  try world.settle()
  #expect(world.engine.plan.map(\.window.id) == [11, 34, 31, 32, 33], "It goes beside the focus")
}

@Test func aPlaceIsForItsOwnAppOnly() throws {
  let world = try start()
  world.unnamed = [4]
  try world.quit(two)
  world.open(41, in: app(4), at: place(1310))
  world.open(51, in: app(5), at: place(1320))
  try world.settle()
  world.check()
  #expect(world.engine.arrangement.departed.map(\.id).count == 3)
  // One without a bundle identifier could be any program next time.
  try world.quit(app(4))
  #expect(world.engine.arrangement.departed.count == 3)
  #expect(
    world.engine.places.windows.map(\.app) == ["test.app2", "test.app2", "test.app2"] + [
      "test.app1", "test.app5",
    ])
}

@Test func whatAnAppDoesNotTakeIsDroppedAfterAMinute() throws {
  let world = try start()
  try world.quit(two)
  // However long the app is away.
  try world.wait(600)
  #expect(world.engine.arrangement.departed.count == 3)
  world.open(31, in: again, at: place(70))
  try world.wait(56)
  #expect(world.engine.arrangement.departed.count == 2)
  try world.wait(8)
  world.check()
  #expect(world.engine.arrangement.departed.isEmpty)
  // A window opened now is a new one, and goes beside the focus instead of to display 2.
  world.open(32, in: again, at: place(90))
  try world.settle()
  #expect(world.engine.plan.map(\.display) == [1, 1, 1])
}

@Test func aWindowTheUserClosedIsNotRemembered() throws {
  let world = try start()
  world.close(22, in: two)
  try world.wait(20)
  #expect(world.engine.places.windows.count == 3, "Saving goes on without it")
  let left = try #require(world.target(21))
  try world.quit(two)
  #expect(world.engine.arrangement.departed.count == 2)
  try world.reopen(31, in: again, at: left)
  world.open(32, in: again, at: place(70))
  world.open(33, in: again, at: place(1330))
  try world.settle()
  world.check()
  #expect(world.target(31) == left)
  #expect(world.engine.plan.map(\.window.id) == [11, 32, 31, 33], "The third one is new")
  #expect(world.engine.arrangement.departed.isEmpty)

  // Nor is it used for a window the user opens next in the same app.
  let other = try start()
  other.close(23, in: two)
  for _ in 0..<5 { try other.pass() }
  #expect(other.engine.plan.count == 3)
  other.open(24, in: two, at: place(80))
  try other.settle()
  #expect(other.target(24).map { other.displays[0].area.contains($0) } == true)
}

/// Many apps close their windows one by one before their process ends.
@Test func windowsClosedJustBeforeTheExitAreRemembered() throws {
  let world = try start()
  let frames = world.engine.plan.map(\.target)
  let saved = world.engine.places
  world.close(23, in: two)
  world.close(21, in: two)
  for _ in 0..<5 { try world.pass() }
  world.close(22, in: two)
  for _ in 0..<5 { try world.pass() }
  #expect(world.engine.tracker.slots.count == 1)
  #expect(world.engine.places == saved, "The Mac may be shutting down")
  try world.quit(two)
  world.check()
  for (id, frame) in zip([31, 32, 33] as [UInt32], frames[1...]) {
    try world.reopen(id, in: again, at: frame)
  }
  try world.settle()
  world.check()
  #expect(world.engine.plan.map(\.window.id) == [11, 31, 32, 33])
  #expect(world.engine.plan.map(\.target) == frames)
}

/// What the user did meanwhile counts more than the exact place.
@Test func windowsClosedBeforeTheExitKeepTheirDisplayAfterAChange() throws {
  let world = try start()
  world.close(21, in: two)
  world.close(23, in: two)
  for _ in 0..<5 { try world.pass() }
  try world.pass(commands: [.turn])
  try world.settle()
  try world.quit(two)
  world.check()
  #expect(world.engine.arrangement.departed.count == 3)
  #expect(world.engine.arrangement.departed.map(\.home.display).sorted() == [1, 1, 2])
}

@Test func anExitInADiscardedPassKeepsThePlaces() throws {
  let world = try start()
  let frames = world.engine.plan.map(\.target)
  world.apps[two] = nil
  #expect(throws: Superseded.self) { try world.pass(exited: [two], isDiscarded: true) }
  // The host does not report the exit again.
  #expect(!world.engine.members.contains(two))
  try world.settle()
  world.check()
  #expect(world.engine.arrangement.departed.count == 3)
  try world.reopen(31, in: again, at: frames[1])
  #expect(throws: Superseded.self) { try world.pass(isDiscarded: true) }
  try world.settle()
  world.check()
  #expect(world.target(31)?.minX == frames[1].minX)
  #expect(world.engine.arrangement.departed.count == 2)
}

@Test func anExcludedAppIsForgottenAndNeverWritten() throws {
  let world = try start()
  try world.pass([one], released: [two])
  #expect(world.engine.arrangement.departed.isEmpty)
  #expect(world.engine.places.windows.map(\.app) == ["test.app1"])
  // Excluded while it was not running. `World` fails on any read or write of it.
  let other = try start()
  try other.quit(two)
  other.open(31, in: again, at: place(70))
  try other.wait(80, [one])
  #expect(other.frame(31) == place(70))
  #expect(other.engine.arrangement.departed.count == 3)
}

@Test func onlySoManyPlacesWait() throws {
  let world = World()
  for number in 1...30 {
    for window in 1...8 as ClosedRange<UInt32> {
      world.open(UInt32(number) * 10 + window, in: app(number), at: place(CGFloat(number)))
    }
    try world.pass()
    try world.quit(app(number))
  }
  world.check()
  #expect(world.engine.arrangement.departed.count == Arrangement.limit)
  #expect(world.engine.arrangement.departed.first?.app == "test.app24", "The oldest go first")
  // They are nested as deep as they can be, and still fit in a file.
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = PlacesFile(directory: folder)
  try file.save(world.engine.places)
  #expect(try file.load() == world.engine.places)
  #expect(world.engine.places.windows.count == Arrangement.limit)
}

// MARK: Floats

@Test func aFloatReturnsAsAFloat() throws {
  let world = try start()
  world.frontmost = two
  world.apps[two]?.focused = 23
  try world.pass(commands: [.float])
  let frame = CGRect(x: 1500, y: 100, width: 500, height: 350)
  world.apps[two]?.windows[23]?.frame = frame
  try world.pass()
  try world.quit(two)
  world.check()

  // It opens somewhere else, at the size it had.
  world.open(33, in: again, at: frame.offsetBy(dx: -1400, dy: 0))
  try world.settle()
  world.check()
  #expect(world.floats == [33])
  #expect(world.frame(33) == frame)
  // From then on it is the user's again.
  world.apps[again]?.windows[33]?.frame = place(30)
  try world.wait(10)
  #expect(world.frame(33) == place(30))

  // Also while its display is away, and then it goes there with it.
  world.apps[again]?.windows[33]?.frame = frame
  try world.pass()
  let displays = world.displays
  // The places of the other windows are given up.
  try world.wait(62)
  world.displays.remove(at: 1)
  world.apps[again]?.windows[33]?.frame = frame.offsetBy(dx: -1000, dy: 0)
  try world.settle()
  try world.quit(again)
  let third = app(2, launch: 3)
  world.open(43, in: third, at: place(25))
  try world.settle()
  world.check()
  #expect(world.floats == [43])
  #expect(world.frame(43).map(displays[0].area.contains) == true)
  world.displays = displays
  try world.settle()
  world.check()
  #expect(world.frame(43) == frame)
}

/// The simplest case of B17 in the roadmap. Window 22 takes the float place of 21, which is on another Space. When 21 is
/// shown at that same frame it looks like a tab that was dragged out of 22.
@Test func aFloatPlaceTakenByAnotherWindowKeepsBothOriginals() throws {
  let world = World()
  world.displays = [
    Display(
      id: 1, area: CGRect(x: 0, y: 0, width: 1200, height: 800), space: 10, desktops: [10, 11])
  ]
  world.open(21, in: two, at: place(20))
  world.frontmost = two
  world.apps[two]?.focused = 21
  try world.settle()
  try world.pass(commands: [.float])
  world.apps[two]?.windows[21]?.frame = place(20)
  try world.settle()
  #expect(try world.restart())
  world.apps[two]?.windows[21]?.space = 11
  world.open(22, in: two, at: place(70))
  try world.settle()
  #expect(world.frame(22) == place(20))
  world.apps[two]?.windows[21]?.space = 10
  for _ in 0..<5 { try world.pass() }
  world.check()
}

/// Window 22 took the remembered float place of 21, so both are at the same frame. The user put 21
/// there, but it has no slot yet, because it is on another Space or was excluded.
private func shareAFloatPlace(_ change: (inout World.Window) -> Void) throws -> World {
  let world = World()
  world.displays = [
    Display(
      id: 1, area: CGRect(x: 0, y: 0, width: 1200, height: 800), space: 10,
      desktops: [10, 11, 12])
  ]
  world.open(21, in: two, at: place(20))
  world.frontmost = two
  world.apps[two]?.focused = 21
  try world.settle()
  try world.pass(commands: [.float])
  world.apps[two]?.windows[21]?.frame = place(20)
  try world.settle()
  try #require(try world.restart())
  change(&world.apps[two]!.windows[21]!)
  world.open(22, in: two, at: place(70))
  try world.settle()
  try #require(world.frame(22) == place(20) && world.frame(21) == place(20))
  try #require(world.record[two].map(\.original) == [WindowSample(id: 22, frame: place(70))])
  return world
}

/// Reduced from seed 873 of the random sessions with float rules.
@Test func aWindowIsNoTabOfOneThatStaysOnAnotherSpace() throws {
  let world = try shareAFloatPlace { $0.space = 11 }
  world.show(11)
  for _ in 0..<5 { try world.pass() }
  world.check()
  #expect(world.record[two].first { $0.id == 22 }?.frame == place(70))
  #expect(world.record[two].first { $0.id == 21 }.map { $0.frame == place(20) } ?? true)
  try world.stop()
  #expect(world.frame(21) == place(20))
}

/// Reduced from seed 1421. The other one moved, as if it had been dragged out of a window with tabs,
/// but both were on a desktop at the same time before.
@Test func aWindowIsNoTabOfOneItWasOpenBeside() throws {
  let world = try shareAFloatPlace { $0.exclusion = .fixed }
  for _ in 0..<3 { try world.pass() }
  world.show(12)
  try world.settle()
  world.apps[two]?.windows[21]?.exclusion = nil
  world.apps[two]?.windows[22]?.space = 11
  world.apps[two]?.windows[22]?.frame = place(400)
  world.show(10)
  for _ in 0..<5 { try world.pass() }
  world.check()
  #expect(world.record[two].first { $0.id == 21 }.map { $0.frame == place(20) } ?? true)
  try world.stop()
  #expect(world.frame(21) == place(20))
}

/// Window 21 cannot be tiled and was moved, so its slot still has the frame of its tile. Then it closes
/// and 22, which was beside it, comes to that tile. 21 was elsewhere, so 22 is no tab of it. Reduced
/// from seed 9432 of `mixedRecoverySessions`.
@Test func aWindowAtAnEarlierPlaceOfAnotherIsNotItsTab() throws {
  let world = World()
  world.displays = [
    Display(
      id: 1, area: CGRect(x: 0, y: 0, width: 1200, height: 800), space: 10, desktops: [10, 11])
  ]
  world.open(21, in: two, at: place(20))
  try world.settle()
  let tile = try #require(world.frame(21))
  world.apps[two]?.windows[21]?.exclusion = .modal
  world.apps[two]?.windows[21]?.frame = place(500)
  for _ in 0..<3 { try world.pass() }
  world.open(22, in: two, at: place(600)) { $0.space = 11 }
  for _ in 0..<3 { try world.pass() }
  world.close(21, in: two)
  try world.pass()
  world.apps[two]?.windows[22]?.frame = tile
  world.apps[two]?.windows[22]?.home = tile
  world.show(11)
  for _ in 0..<5 { try world.pass() }
  world.check()
  #expect(world.record[two].allSatisfy { $0.id == 22 && $0.frame == tile })
  try world.stop()
  #expect(world.frame(22) == tile)
}

/// The opposite. The tab that stays was in the background before, so it was on no desktop. It can take
/// a few reads until it is a window that can be tiled.
@Test(arguments: [0, 3])
func aTabLeftBehindGetsTheOriginalAlsoIfTheOtherGoesToAnotherSpace(delay: Int) throws {
  let world = World()
  world.displays = [
    Display(
      id: 1, area: CGRect(x: 0, y: 0, width: 1200, height: 800), space: 10, desktops: [10, 11])
  ]
  world.open(21, in: two, at: place(20))
  try world.settle()
  let tile = try #require(world.frame(21))
  world.open(22, in: two, at: tile, home: place(20)) {
    ($0.listed, $0.onScreen, $0.space) = (false, false, nil)
  }
  for _ in 0..<3 { try world.pass() }
  world.apps[two]?.windows[21]?.frame = place(400)
  world.apps[two]?.windows[21]?.space = 11
  world.apps[two]?.windows[22]?.listed = true
  world.apps[two]?.windows[22]?.onScreen = true
  world.apps[two]?.windows[22]?.space = 10
  world.apps[two]?.windows[22]?.exclusion = delay == 0 ? nil : .fixed
  for _ in 0..<delay { try world.pass() }
  world.apps[two]?.windows[22]?.exclusion = nil
  for _ in 0..<5 { try world.pass() }
  world.check()
  #expect(world.record[two].first { $0.id == 22 }?.frame == place(20))
}

/// Window 22 is a tab in the background of 21, which is tiled. Most of these are on no Space.
private func tabs(on space: UInt64?) throws -> World {
  let world = World()
  world.displays = [
    Display(
      id: 1, area: CGRect(x: 0, y: 0, width: 1200, height: 800), space: 10, desktops: [10, 11])
  ]
  world.open(21, in: two, at: place(20))
  world.open(12, in: one, at: place(300))
  try world.settle()
  world.open(22, in: two, at: try #require(world.frame(21)), home: place(20)) {
    ($0.listed, $0.onScreen, $0.space) = (false, false, space)
  }
  for _ in 0..<3 { try world.pass() }
  return world
}

/// The tab that comes to the front stands in our tile from then on, also while it cannot be tiled yet.
@Test(arguments: [0, 1, 3], [nil, 10] as [UInt64?])
func aTabLeftBehindWaitsWithTheOriginal(delay: Int, space: UInt64?) throws {
  for isRetiled in [false, true] {
    try leaveTabBehind(delay, space, isRetiled: isRetiled)
  }
}

private func leaveTabBehind(_ delay: Int, _ space: UInt64?, isRetiled: Bool) throws {
  let world = try tabs(on: space)
  if isRetiled {
    // The last thing that happened to the tile is a write that no read has seen.
    world.gap = 20
    try world.pass()
    let tile = try #require(world.frame(21))
    world.apps[two]?.windows[22]?.frame = tile
  }
  world.apps[two]?.windows[21]?.frame = place(400)
  world.apps[two]?.windows[22]?.listed = true
  world.apps[two]?.windows[22]?.onScreen = true
  world.apps[two]?.windows[22]?.space = 10
  world.apps[two]?.windows[22]?.exclusion = delay == 0 ? nil : .fixed
  for _ in 0..<delay {
    try world.pass()
    #expect(world.record[two].first { $0.id == 22 }?.frame == place(20))
  }
  world.apps[two]?.windows[22]?.exclusion = nil
  for _ in 0..<5 { try world.pass() }
  world.check()
  #expect(world.record[two].first { $0.id == 22 }?.frame == place(20))
  #expect(world.record[two].first { $0.id == 21 }?.frame == place(20))
  try world.stop()
  #expect(world.frame(22) == place(20))
}

/// The same where the front tab closes or goes to the background, as when the user picks another one.
@Test(arguments: [0, 1, 6], [nil, 10] as [UInt64?])
func theNextTabInFrontGetsTheOriginal(delay: Int, space: UInt64?) throws {
  for closes in [false, true] { try showNextTab(delay, space, closes: closes) }
}

private func showNextTab(_ delay: Int, _ space: UInt64?, closes: Bool) throws {
  let world = try tabs(on: space)
  if closes {
    world.close(21, in: two)
  } else {
    world.apps[two]?.windows[21]?.listed = false
    world.apps[two]?.windows[21]?.onScreen = false
    world.apps[two]?.windows[21]?.space = space
  }
  world.apps[two]?.windows[22]?.listed = true
  world.apps[two]?.windows[22]?.onScreen = true
  world.apps[two]?.windows[22]?.space = 10
  world.apps[two]?.windows[22]?.exclusion = delay == 0 ? nil : .fixed
  for _ in 0..<delay {
    try world.pass()
    #expect(world.record[two].contains { $0.frame == place(20) })
  }
  world.apps[two]?.windows[22]?.exclusion = nil
  for _ in 0..<5 { try world.pass() }
  world.check()
  #expect(world.record[two].first { $0.id == 22 }?.frame == place(20))
  if closes { #expect(world.record[two].count == 1) }
  try world.stop()
  #expect(world.frame(22) == place(20))
}

/// Nothing on a desktop that is not shown tells a tab from a window at the same frame there.
@Test func aTabOnAHiddenDesktopIsNotTakenForAWindow() throws {
  let world = try tabs(on: 10)
  world.show(11)
  world.open(23, in: two, at: try #require(world.frame(21)), home: place(20)) {
    ($0.listed, $0.onScreen, $0.space) = (false, false, 10)
  }
  for _ in 0..<3 { try world.pass() }
  // The front one is dragged away, which shows this one, before the next read.
  world.apps[two]?.windows[21]?.frame = place(400)
  world.apps[two]?.windows[23]?.listed = true
  world.apps[two]?.windows[23]?.onScreen = true
  world.show(10)
  for _ in 0..<5 { try world.pass() }
  world.check()
  #expect(world.record[two].first { $0.id == 23 }?.frame == place(20))
}

// MARK: A new session

@Test func aNewSessionPutsWindowsBackWhereTheyWere() throws {
  let world = try start()
  world.open(24, in: two, at: place(1400))
  world.frontmost = two
  world.apps[two]?.focused = 24
  try world.settle()
  try world.pass(commands: [.float])
  let frames = world.engine.plan.map(\.target)
  // Stopping puts the windows back, so they are not where they were last.
  #expect(try world.restart())
  #expect(world.apps.values.allSatisfy { $0.windows.values.allSatisfy { $0.frame == $0.home } })
  try world.settle()
  world.check()
  #expect(world.engine.plan.map(\.window.id) == [11, 21, 22, 23])
  #expect(world.engine.plan.map(\.target) == frames)
  #expect(world.floats == [24])
  #expect(world.engine.arrangement.departed.isEmpty)
  try world.wait(80)
  #expect(world.engine.plan.map(\.target) == frames)
}

@Test func theFullscreenLayoutAndAppsThatAreAwaySurviveANewSession() throws {
  let world = try start()
  let frames = world.engine.plan.map(\.target)
  try world.pass(commands: [.fullscreen])
  try world.quit(two)
  try world.settle()
  #expect(try world.restart())
  try world.settle()
  world.check()
  #expect(world.engine.arrangement.view(1).isFullscreen)
  #expect(world.engine.arrangement.departed.count == 3)
  for (id, frame) in zip([31, 32, 33] as [UInt32], frames[1...]) {
    try world.reopen(id, in: again, at: frame)
  }
  try world.settle()
  try world.pass(commands: [.fullscreen])
  try world.settle()
  world.check()
  #expect(world.engine.plan.map(\.window.id) == [11, 31, 32, 33])
  #expect(world.engine.plan.map(\.target) == frames)
}

/// Before Fullscreen was a layout it was a flag in this file, which no setting showed.
@Test func theFullscreenFlagOfEarlierFilesIsIgnored() throws {
  let tiles = #"{"fullscreen":true,"tree":{"axis":"columns","children":[{"slot":1,"weight":1}]}}"#
  let tiling = try JSONDecoder().decode(Tiling.self, from: Data(tiles.utf8))
  #expect(tiling.tree.slots == [1] && !tiling.isFullscreen)
}

@Test func aLayoutChosenWhileTilingWasOffIsUsed() throws {
  let world = try start()
  _ = try world.restart()
  world.settings.layouts["1"] = .columns
  try world.settle()
  world.check()
  #expect(world.engine.plan.map(\.window.id) == [11, 21, 22, 23])
  #expect(Set(world.engine.plan[..<3].map(\.target.minY)) == [8], "They stand side by side")
}

// MARK: The Mac restarts

/// Display `a` has two desktops and `b` has one. After a restart everything has another ID.
private func desk(_ generation: UInt64, shows desktop: Int = 0, reversed: Bool = false) -> [Display]
{
  let ids = [generation * 100 + 10, generation * 100 + 11]
  let keys = ["", "second"]
  return [
    Display(
      id: UInt32(generation * 10 + 1), area: CGRect(x: 0, y: 0, width: 1200, height: 800),
      space: ids[desktop], desktops: reversed ? ids.reversed() : ids, key: "a",
      desktopKeys: reversed ? keys.reversed() : keys),
    Display(
      id: UInt32(generation * 10 + 2), area: CGRect(x: 1200, y: 0, width: 1000, height: 900),
      space: generation * 100 + 20, desktops: [generation * 100 + 20], key: "b",
      desktopKeys: ["third"]),
  ]
}

/// Window 21 is beside 11 on the first desktop of `a`, 22 is on the second beside 12, and 13 and 23
/// share `b`.
private func beforeRestart() throws -> (world: World, frames: [String: CGRect]) {
  let world = World()
  world.displays = desk(1)
  world.open(11, in: one, at: place(20))
  world.open(21, in: two, at: place(40))
  world.open(13, in: one, at: place(1300))
  world.open(23, in: two, at: place(1320))
  try world.settle()
  world.frontmost = one
  world.apps[one]?.focused = 11
  try world.pass(commands: [.larger, .larger])
  try world.settle()
  var frames = Dictionary(
    uniqueKeysWithValues: world.engine.plan.map {
      ("\($0.window.id % 10)\($0.process.pid)", $0.target)
    })
  world.displays = desk(1, shows: 1)
  world.open(12, in: one, at: place(25))
  world.open(22, in: two, at: place(45))
  world.apps[one]?.focused = 12
  try world.settle()
  try world.pass(commands: [.smaller, .turn])
  try world.settle()
  for tile in world.engine.plan {
    frames["\(tile.window.id % 10)\(tile.process.pid)"] = tile.target
  }
  #expect(frames.count == 6)
  return (world, frames)
}

@Test func everythingReturnsAfterTheMacRestarts() throws {
  for reversed in [false, true] {
    let (old, frames) = try beforeRestart()
    // Logging out closes the apps one after the other.
    try old.quit(one)
    try old.quit(two)
    #expect(old.engine.arrangement.departed.count == 6)
    let world = World()
    world.engine = Automatic(
      remembering: try JSONDecoder().decode(
        SavedPlaces.self, from: JSONEncoder().encode(old.engine.places)))
    world.displays = desk(2, reversed: reversed)
    let (mail, notes) = (app(1, launch: 9), app(2, launch: 9))
    for (index, process) in [mail, notes].enumerated() {
      let pid = index + 1
      world.open(UInt32(101 + index), in: process, at: try #require(frames["1\(pid)"]))
      world.open(UInt32(301 + index), in: process, at: try #require(frames["3\(pid)"]))
      world.open(UInt32(201 + index), in: process, at: try #require(frames["2\(pid)"])) {
        $0.space = 211
      }
    }
    try world.wait(80)
    world.check()
    #expect(world.engine.plan.count == 4)
    #expect(world.target(101) == frames["11"])
    #expect(world.target(102) == frames["12"])
    #expect(world.target(301) == frames["31"])
    #expect(world.target(302) == frames["32"])
    // That desktop is seen for the first time long after.
    #expect(world.engine.arrangement.departed.count == 2)
    world.displays = desk(2, shows: 1, reversed: reversed)
    try world.settle()
    world.check()
    #expect(world.target(201) == frames["21"])
    #expect(world.target(202) == frames["22"])
    #expect(world.engine.arrangement.departed.isEmpty)
  }
}

@Test func aWindowIsNotSentToADesktopThatIsNotShown() throws {
  let (world, _) = try beforeRestart()
  // The second desktop is shown. The app opens a window like the one on the first.
  try world.quit(two)
  let first = try #require(world.engine.arrangement.departed.first { $0.home.space == 110 })
  world.open(31, in: again, at: first.frames[0])
  try world.settle()
  world.check()
  #expect(world.window(31)?.space == 111)
  #expect(world.engine.plan.contains { $0.window.id == 31 })
  #expect(world.engine.arrangement.departed.contains(first))
}

@Test func placesMoveWithADesktopThatIsRemoved() throws {
  let (world, _) = try beforeRestart()
  try world.quit(two)
  world.displays = [
    Display(
      id: 11, area: world.displays[0].area, space: 110, desktops: [110], key: "a",
      desktopKeys: [""]), world.displays[1],
  ]
  world.apps[one]?.windows[12]?.space = 110
  try world.settle()
  world.check()
  #expect(Set(world.engine.arrangement.departed.map(\.home.space)) == [110, 120])

  // The same if that happened between two sessions.
  let (old, _) = try beforeRestart()
  try old.quit(one)
  try old.quit(two)
  let next = World()
  next.engine = Automatic(remembering: old.engine.places)
  next.displays = [
    Display(
      id: 7, area: world.displays[0].area, space: 70, desktops: [70], key: "a", desktopKeys: [""])
  ]
  next.open(1, in: app(3), at: place(20))
  try next.settle()
  next.check()
  let homes = next.engine.arrangement.departed.map(\.home)
  #expect(homes.count { $0 == Home(display: 7, space: 70) } == 4)
}

@Test func aDisplayThatIsNotConnectedKeepsItsPlaces() throws {
  let (old, frames) = try beforeRestart()
  try old.quit(one)
  try old.quit(two)
  let world = World()
  world.engine = Automatic(remembering: old.engine.places)
  world.displays = [desk(2)[0]]
  let (mail, notes) = (app(1, launch: 9), app(2, launch: 9))
  // The first app is back and macOS puts its window from `b` on `a`. The other one is not.
  world.open(101, in: mail, at: try #require(frames["11"]))
  world.open(301, in: mail, at: CGRect(origin: CGPoint(x: 90, y: 60), size: frames["31"]!.size))
  try world.settle()
  world.check()
  #expect(Set(world.engine.plan.map(\.window.id)) == [101, 301])
  #expect(world.frame(301).map(world.displays[0].area.contains) == true)
  try world.wait(120)
  #expect(world.engine.arrangement.departed.count { $0.home.display != 21 } == 1)
  #expect(try world.restart(), "Also over another session")
  try world.settle()
  world.check()

  world.displays = desk(2)
  try world.settle()
  world.check()
  #expect(world.engine.plan.first { $0.window.id == 301 }?.display == 22)
  #expect(world.frame(301) == world.displays[1].area.insetBy(dx: 8, dy: 8))
  try world.reopen(302, in: notes, at: frames["32"])
  try world.settle()
  world.check()
  #expect(world.target(301) == frames["31"])
  #expect(world.target(302) == frames["32"])
}

// MARK: The file

private func withFolder(_ body: (URL, URL) throws -> Void) throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try body(folder, folder.appendingPathComponent("places.json"))
}

@Test func placesSurviveInAFile() throws {
  let (world, _) = try beforeRestart()
  try world.pass(commands: [.float])
  try withFolder { folder, file in
    let places = PlacesFile(directory: folder)
    #expect(try places.load() == SavedPlaces())
    try places.save(world.engine.places)
    #expect(try places.load() == world.engine.places)
    // The private window and process numbers of macOS are not in it.
    let text = try String(contentsOf: file, encoding: .utf8)
    let words = Set(text.matches(of: /"([a-z]+)" *:/).map { String($0.1) })
    #expect(
      words == [
        "app", "area", "automatic", "axis", "children", "desktops", "displays", "float", "floats",
        "frames", "layout", "offset", "size", "slot", "tiles", "tree", "uuid", "version", "weight",
        "windows",
      ])
  }
}

private let saved = #"""
  {"version":1,"displays":[{"uuid":"a","area":[[0,0],[900,700]],"layout":"dwindle","desktops":[
  {"uuid":"","tiles":{"tree":{"axis":"columns","children":[{"weight":2,"slot":4},{"weight":1,"slot":-1}]}}}]}],
  "windows":[{"slot":4,"app":"test.a","frames":[[[0,0],[600,700]]]}]}
  """#

/// A tree may have numbers below zero, which stand for no window.
@Test func aSavedTreeCanHaveNumbersBelowZero() throws {
  try withFolder { folder, file in
    try Data(saved.utf8).write(to: file)
    let places = try PlacesFile(directory: folder).load()
    #expect(places.displays[0].desktops[0].tiles?.tree.vacancies == [-1])
    #expect(places.last == 4)
  }
}

@Test(arguments: [
  ("\"version\":1", "\"version\":2"), ("\"version\":1", "\"other\":1"), ("dwindle", "spiral"),
  ("\"slot\":4,\"app\"", "\"slot\":5,\"app\""), ("test.a", ""), ("[600,700]", "[0,700]"),
  ("[900,700]", "[0,0]"), ("\"slot\":4}", "\"slot\":0}"), ("\"weight\":2", "\"weight\":0"),
  ("[[[0,0],[600,700]]]", "[]"), ("\"axis\"", "axis"),
  ("\"frames\"", "\"float\":{\"offset\":[0,0],\"size\":[9,9]},\"frames\""),
])
func unusablePlacesAreRefused(_ old: String, _ new: String) throws {
  #expect(saved.contains(old))
  try withFolder { folder, file in
    try Data(saved.replacingOccurrences(of: old, with: new).utf8).write(to: file)
    #expect(throws: (any Error).self) { try PlacesFile(directory: folder).load() }
  }
}
