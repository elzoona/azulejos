import CoreGraphics
import Foundation
import Testing

@testable import AzulejosCore

// Apps whose windows float. `World` has display 1 from x 0 and display 2 from x 1200, and names the
// app with PID 2 `test.App2`.

private let one = app(1)
private let two = app(2)
private let again = app(2, launch: 2)
private let rule: Set<String> = ["test.app2"]

private func at(_ x: CGFloat) -> CGRect { CGRect(x: x, y: 60, width: 400, height: 300) }

extension World {
  fileprivate var floats: Set<UInt32> {
    Set(
      engine.tracker.slots.filter { engine.arrangement.floats[$0.id] != nil }.map(\.lastSeen.id))
  }
  fileprivate var tiles: Set<UInt32> { Set(engine.plan.map(\.window.id)) }
  fileprivate func focus(_ id: UInt32, of process: ProcessIdentity) {
    frontmost = process
    apps[process]?.focused = id
  }
}

/// Window 11 of one app, and 21 and 22 of the other.
private func world(floating: Set<String> = []) throws -> World {
  let world = World()
  world.floating = floating
  world.open(11, in: one, at: at(20))
  world.open(21, in: two, at: at(100))
  world.open(22, in: two, at: at(1300))
  world.focus(11, of: one)
  try world.settle()
  world.check()
  return world
}

// MARK: New windows

@Test func windowsOfAFloatingAppAreNeverWritten() throws {
  let world = try world(floating: rule)
  #expect(world.floats == [21, 22])
  #expect(world.tiles == [11])
  #expect(world.frame(11) == world.displays[0].area.insetBy(dx: 8, dy: 8))
  #expect(world.frame(21) == at(100) && world.frame(22) == at(1300))
  #expect(world.record.sessions.map(\.process) == [one], "Nothing to restore")
}

@Test func aNewFloatOpensOnTheDisplayWithFocus() throws {
  let world = try world(floating: rule)
  world.focus(22, of: two)
  try world.pass()
  world.open(23, in: two, at: at(150))
  world.focus(23, of: two)
  let report = try world.pass()
  world.check()
  #expect(world.floats == [21, 22, 23])
  #expect(world.frame(23) == at(1350), "The same place there, at its own size")
  #expect(report.opened == [Opened(process: two, display: 2, opening: .followsFocus(2))])
  try world.settle()
  #expect(try world.pass().opened.isEmpty)
  #expect(try world.stop().isEmpty)
  #expect(world.frame(23) == at(150))
}

@Test func theUserCanStillTileAWindowOfAFloatingApp() throws {
  let world = try world(floating: rule)
  world.focus(21, of: two)
  try world.pass(commands: [.float])
  for _ in 0..<5 { try world.pass() }
  world.check()
  #expect(world.floats == [22])
  #expect(world.tiles == [11, 21])
}

@Test func anAppWithoutABundleIdentifierHasNoRule() throws {
  let world = World()
  world.unnamed = [2]
  world.floating = rule
  world.open(21, in: two, at: at(100))
  try world.settle()
  #expect(world.tiles == [21])
}

// MARK: Changing it

@Test func aRuleAppliesToOpenWindowsOnce() throws {
  let world = try world()
  let tile = try #require(world.frame(21))
  world.floating = rule
  try world.settle()
  world.check()
  #expect(world.floats == [21, 22])
  #expect(world.frame(21) == tile, "It stays where it is")
  #expect(world.frame(11) == world.displays[0].area.insetBy(dx: 8, dy: 8), "The rest is filled")

  world.floating = []
  try world.settle()
  world.check()
  #expect(world.floats.isEmpty)
  #expect(world.tiles == [11, 21, 22])
  #expect(world.engine.plan.first { $0.window.id == 22 }?.display == 2)
  #expect(try world.stop().isEmpty)
  #expect(world.frame(21) == at(100))
}

@Test func aRuleSurvivesADiscardedPass() throws {
  let world = try world()
  world.floating = rule
  #expect(throws: Superseded.self) { try world.pass(isDiscarded: true) }
  try world.settle()
  world.check()
  #expect(world.floats == [21, 22])
}

/// A minimized window has no part in the layout, but its place there would wait for it.
@Test func aRuleReachesMinimizedWindows() throws {
  let world = try world()
  world.apps[two]?.windows[21]?.exclusion = .minimized
  try world.settle()
  world.floating = rule
  try world.settle()
  world.apps[two]?.windows[21]?.exclusion = nil
  try world.settle()
  world.check()
  #expect(world.floats == [21, 22])
  #expect(world.tiles == [11])
}

@Test func aRuleAndADisplayCanChangeInOnePass() throws {
  let world = try world()
  world.displays.remove(at: 1)
  world.apps[two]?.windows[22]?.frame = at(300)
  world.floating = rule
  try world.settle()
  world.check()
  #expect(world.floats == [21, 22])
  world.floating = []
  try world.settle()
  world.check()
  #expect(world.tiles == [11, 21, 22])
}

/// Tiles on the desktop where they are, also if that is not shown.
@Test func withoutTheRuleWindowsAreTiledOnTheirOwnSpace() throws {
  let world = World()
  world.displays = [
    Display(
      id: 1, area: CGRect(x: 0, y: 0, width: 1200, height: 800), space: 10, desktops: [10, 11])
  ]
  world.floating = rule
  world.open(11, in: one, at: at(20))
  world.open(21, in: two, at: at(100))
  try world.settle()
  world.show(11)
  world.floating = []
  try world.settle()
  world.check()
  #expect(world.tiles.isEmpty)
  world.show(10)
  try world.settle()
  world.check()
  #expect(world.tiles == [11, 21])
}

// MARK: Places

@Test func aRuleMadeWhileTheAppIsClosedAppliesToItsNextLaunch() throws {
  let world = try world()
  let tile = try #require(world.frame(21))
  world.apps[two] = nil
  try world.pass(exited: [two])
  #expect(world.engine.arrangement.departed.count == 2)
  world.floating = rule
  try world.pass()
  world.check()
  #expect(world.engine.arrangement.departed.isEmpty)
  world.open(31, in: again, at: tile)
  try world.settle()
  world.check()
  #expect(world.floats == [31])
  #expect(world.frame(31) == tile)
}

@Test(arguments: [false, true])
func aRuleChangedWhileTilingWasOffIsUsed(_ added: Bool) throws {
  let world = try world(floating: added ? [] : rule)
  #expect(try world.restart())
  world.floating = added ? rule : []
  try world.settle()
  world.check()
  #expect(world.floats == (added ? [21, 22] : []))
  #expect(world.tiles == (added ? [11] : [11, 21, 22]))
}

@Test func aWindowTheUserTiledStaysTiledAfterARestart() throws {
  let world = try world(floating: rule)
  world.focus(21, of: two)
  try world.pass(commands: [.float])
  try world.settle()
  #expect(try world.restart())
  try world.settle()
  world.check()
  #expect(world.floats == [22])
  #expect(world.tiles == [11, 21])
}

@Test func aPreviewShowsNoTileForAFloatingApp() throws {
  let world = try world()
  try world.stop()
  let engine = try Automatic(
    previewing: [one, two].map { ($0, try world.connect($0).evidence) },
    displays: world.displays, settings: LayoutSettings(), bundles: world.bundles, floating: rule)
  #expect(engine.plan.map(\.window.id) == [11])
}

// MARK: Windows that cannot be resized

/// Like Calculator: 21 can only be moved, and its app floats.
private func calculator() throws -> World {
  let world = World()
  world.floating = rule
  world.open(11, in: one, at: at(20))
  world.open(21, in: two, at: at(100)) { $0.hasFixedSize = true }
  world.focus(21, of: two)
  try world.settle()
  world.check()
  return world
}

@Test func aFloatThatCannotBeResizedGoesToOtherDisplays() throws {
  let world = try calculator()
  #expect(world.floats == [21] && world.tiles == [11])
  #expect(world.frame(21) == at(100), "It is not touched before")
  try world.pass(commands: [.sendNext])
  #expect(world.frame(21) == at(1300))
  try world.settle()
  world.check()
  try world.pass(commands: [.move(.left)])
  #expect(world.frame(21) == at(100))
  try world.pass(commands: [.sendPrevious])
  #expect(world.frame(21) == at(1300))
  try world.settle()
  #expect(try world.stop().isEmpty)
  #expect(world.frame(21) == at(100) && world.record.isEmpty)
}

@Test func aFloatThatCannotBeResizedNeverGetsATile() throws {
  let world = try calculator()
  try world.pass(commands: [.float])
  #expect(world.queue.entries.isEmpty)
  #expect(world.floats == [21] && world.tiles == [11])
  world.check()
  // Without the rule it is left alone like any other window of its kind.
  world.floating = []
  try world.settle()
  #expect(world.tiles == [11] && world.frame(21) == at(100))
  try world.pass(commands: [.sendNext])
  #expect(world.frame(21) == at(100))
  world.check()
  world.floating = rule
  try world.settle()
  try world.pass(commands: [.sendNext])
  #expect(world.frame(21) == at(1300))
}

/// The user tiled it while it could be resized.
@Test func aTileThatCannotBeResizedAnyMoreFloats() throws {
  let world = try calculator()
  world.apps[two]?.windows[21]?.hasFixedSize = false
  try world.pass()
  try world.pass(commands: [.float])
  try world.settle()
  #expect(world.tiles == [11, 21])
  world.apps[two]?.windows[21]?.hasFixedSize = true
  let frame = world.frame(21)
  try world.settle()
  #expect(world.floats == [21] && world.tiles == [11])
  #expect(world.frame(21) == frame, "It stays where it is")
  world.check()
}

@Test func otherAppsKeepTheirFixedWindows() throws {
  let world = try world()
  world.open(12, in: one, at: at(200)) { $0.hasFixedSize = true }
  world.focus(12, of: one)
  try world.settle()
  try world.pass(commands: [.sendNext])
  #expect(world.frame(12) == at(200))
  #expect(!world.engine.tracker.slots.contains { $0.lastSeen.id == 12 })
  world.check()
}

// MARK: Update windows

/// 21 is the window in which an app offers its update. It looks like any other to Accessibility.
@Test func anUpdateWindowFloatsWhileItsAppIsTiled() throws {
  let world = World()
  world.open(11, in: one, at: at(20))
  world.open(21, in: one, at: at(100)) { $0.kind = .update }
  try world.settle()
  world.check()
  #expect(world.floats == [21] && world.tiles == [11])
  #expect(world.frame(21) == at(100) && world.record[one].map(\.id) == [11])

  world.focus(21, of: one)
  try world.pass(commands: [.float])
  try world.settle()
  world.check()
  #expect(world.tiles == [11, 21], "The user can still tile it")
}

/// The app quits to install the update. Its next window must not take the place of that window.
@Test func anUpdateWindowLeavesNoPlaceAndTakesNone() throws {
  let world = World()
  world.open(21, in: two, at: at(100))
  try world.settle()
  world.open(22, in: two, at: at(500)) { $0.kind = .update }
  try world.settle()
  world.apps[two] = nil
  try world.pass(exited: [two])
  #expect(world.engine.places.windows.count == 1)
  world.open(31, in: again, at: at(500)) { $0.kind = .update }
  try world.pass()
  world.open(32, in: again, at: at(700))
  try world.settle()
  world.check()
  #expect(world.floats == [31] && world.tiles == [32])
}

@Test func aRuleThatEndsLeavesAnUpdateWindowFloating() throws {
  let world = World()
  world.floating = rule
  world.open(21, in: two, at: at(100))
  world.open(22, in: two, at: at(500)) { $0.kind = .update }
  try world.settle()
  world.floating = []
  try world.settle()
  #expect(world.floats == [22] && world.tiles == [21])
}

// MARK: Kinds of windows that the user tiles

@Test(arguments: WindowKind.allCases)
func aKindThatTheUserTilesIsLikeAnyWindow(_ kind: WindowKind) throws {
  let world = World()
  world.tiledKinds = [kind]
  world.open(11, in: one, at: at(20))
  world.open(21, in: one, at: at(100)) { $0.kind = kind }
  try world.settle()
  world.check()
  #expect(world.floats.isEmpty && world.tiles == [11, 21])
}

@Test func tilingAKindChangesItsOpenWindowsOnce() throws {
  let world = World()
  world.open(11, in: one, at: at(20))
  world.open(21, in: one, at: at(100)) { $0.kind = .finderCopy }
  world.open(22, in: two, at: at(500)) { $0.kind = .update }
  try world.settle()
  #expect(world.floats == [21, 22] && world.tiles == [11])
  world.tiledKinds = [.finderCopy]
  try world.settle()
  world.check()
  #expect(world.floats == [22] && world.tiles == [11, 21])

  world.focus(21, of: one)
  try world.pass(commands: [.float])
  try world.settle()
  #expect(world.floats == [21, 22], "The user can still float it")

  world.focus(21, of: one)
  try world.pass(commands: [.float])
  world.tiledKinds = []
  try world.settle()
  world.check()
  #expect(world.floats == [21, 22] && world.tiles == [11])
}

/// Two rules can be about one window. It is tiled only if neither floats it.
@Test func aTiledKindStillFloatsWithItsApp() throws {
  let world = World()
  world.floating = rule
  world.open(21, in: two, at: at(100))
  world.open(22, in: two, at: at(500)) { $0.kind = .finderCopy }
  try world.settle()
  world.tiledKinds = [.finderCopy]
  try world.settle()
  world.check()
  #expect(world.floats == [21, 22])
  world.floating = []
  try world.settle()
  world.check()
  #expect(world.floats.isEmpty && world.tiles == [21, 22])
}
