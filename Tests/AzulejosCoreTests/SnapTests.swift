import CoreGraphics
import Foundation
import Testing

@testable import AzulejosCore

private let one = ProcessIdentity(pid: 1, launchedAt: 1)
private let area = CGRect(x: 0, y: 0, width: 1200, height: 800)
private let left = CGRect(x: 0, y: 0, width: 600, height: 800)
private let right = CGRect(x: 600, y: 0, width: 600, height: 800)

private func desk(_ ids: UInt32..., layout: TileLayout = .dwindle) throws -> World {
  let world = World()
  world.displays = [Display(id: 1, area: area)]
  world.layout = layout
  world.gap = 0
  world.apps[one] = World.App()
  for id in ids { world.open(id, in: one, at: home(id)) }
  world.frontmost = one
  world.apps[one]?.focused = ids[0]
  try world.settle()
  return world
}

private func home(_ id: UInt32) -> CGRect {
  CGRect(x: CGFloat(id) * 20, y: 50, width: 400, height: 300)
}

/// The window follows the pointer, as in a drag by its title bar.
private func take(_ id: UInt32, to x: CGFloat, _ y: CGFloat, _ world: World) throws {
  let size = try #require(world.frame(id)).size
  world.pointer = CGPoint(x: x, y: y)
  world.apps[one]?.windows[id]?.frame = CGRect(
    origin: CGPoint(x: x - size.width / 2 + 7, y: y + 9), size: size)
  world.heldAt = world.now + ms(450)
  try world.pass()
  world.heldAt = nil
  try world.settle()
  #expect(world.writes.isEmpty)
  world.check()
}

/// A stack has no parts of a display, see `aStackHasNoParts`.
private let layoutsWithParts = TileLayout.allCases.filter { $0 != .stacked }

@Test(arguments: layoutsWithParts)
func aLoneTileGetsThePartItIsTakenTo(_ layout: TileLayout) throws {
  let world = try desk(1, layout: layout)
  #expect(world.frame(1) == area)
  let parts: [(CGFloat, CGFloat, CGRect)] = [
    (0, 400, left), (1199, 400, right),
    (200, 0, CGRect(x: 0, y: 0, width: 1200, height: 400)),
    (600, 799, CGRect(x: 0, y: 400, width: 1200, height: 400)),
    (0, 0, CGRect(x: 0, y: 0, width: 600, height: 400)),
    (1199, 0, CGRect(x: 600, y: 0, width: 600, height: 400)),
    (0, 799, CGRect(x: 0, y: 400, width: 600, height: 400)),
    (1199, 799, CGRect(x: 600, y: 400, width: 600, height: 400)),
  ]
  // From each part to each other one.
  for from in parts {
    for to in parts {
      try take(1, to: from.0, from.1, world)
      try take(1, to: to.0, to.1, world)
      #expect(world.frame(1) == to.2, "\(from) to \(to)")
    }
  }
  // The middle of the top gives it everything again.
  try take(1, to: 600, 0, world)
  #expect(world.frame(1) == area)
  #expect(!world.engine.arrangement.view(1).isFullscreen)
  #expect(try world.stop().isEmpty && world.frame(1) == home(1))
}

@Test(arguments: layoutsWithParts)
func theNextWindowFillsTheEmptyPlace(_ layout: TileLayout) throws {
  let world = try desk(1, layout: layout)
  try take(1, to: 0, 0, world)
  world.open(2, in: one, at: home(2))
  try world.settle()
  #expect(world.frame(2) == right, "The largest")
  #expect(world.frame(1) == CGRect(x: 0, y: 0, width: 600, height: 400))
  world.open(3, in: one, at: home(3))
  try world.settle()
  #expect(world.frame(3) == CGRect(x: 0, y: 400, width: 600, height: 400))
  // Without empty places everything is as before. Those that stay fill the display.
  world.close(3, in: one)
  for _ in 0..<6 { try world.pass() }
  #expect(world.frame(1) == left && world.frame(2) == right)
  world.close(2, in: one)
  for _ in 0..<6 { try world.pass() }
  #expect(world.frame(1) == area)
}

@Test func fourTilesAreTakenToTheCornersOneByOne() throws {
  let world = try desk(1, 2)
  let quarter = CGSize(width: 600, height: 400)
  try take(1, to: 0, 0, world)
  #expect(world.frame(1) == CGRect(origin: .zero, size: quarter))
  #expect(world.frame(2) == right)
  // The first one stays where the user put it.
  try take(2, to: 1199, 799, world)
  #expect(world.frame(1) == CGRect(origin: .zero, size: quarter))
  #expect(world.frame(2) == CGRect(origin: CGPoint(x: 600, y: 400), size: quarter))
  for id in 3...4 as ClosedRange<UInt32> { world.open(id, in: one, at: home(id)) }
  try world.settle()
  #expect(Set([3, 4].compactMap { world.frame($0)?.origin.x }) == [0, 600])
  #expect([3, 4].allSatisfy { world.frame($0)?.size == quarter })
}

@Test func anEmptyPlaceGoesWithTheLastTileBesideIt() throws {
  let world = try desk(1, 2)
  try take(1, to: 0, 0, world)
  // Its center is in the upper part of the other tile.
  try take(1, to: 900, -60, world)
  #expect(world.frame(1) == CGRect(x: 0, y: 0, width: 1200, height: 400))
  #expect(world.frame(2) == CGRect(x: 0, y: 400, width: 1200, height: 400))
  try take(1, to: 0, 0, world)
  #expect(world.frame(2) == right)
  world.close(1, in: one)
  for _ in 0..<6 { try world.pass() }
  #expect(world.frame(2) == area)
}

@Test(arguments: TileLayout.allCases)
func emptyPlacesGoWithTheLastTile(_ layout: TileLayout) throws {
  let room = try #require(Room(area: area, gaps: Gaps()))
  func tree() -> LayoutTree {
    var tree = LayoutTree()
    tree.insert(1, beside: nil, layout: layout, in: room)
    tree.snap(1, to: .quarter(.left, .up))
    return tree
  }
  var replaced = tree()
  replaced.sync([2], beside: nil, layout: layout, in: room)
  #expect(replaced.frames(in: room) == [TileFrame(slot: 2, frame: area)])
  var emptied = tree()
  emptied.remove([1], layout: layout, in: room)
  #expect(emptied.isEmpty)
}

@Test func aCornerIsSharedWithTheTileThere() throws {
  let world = try desk(1, 2, 3, layout: .columns)
  try take(3, to: 0, 799, world)
  #expect(world.frame(1) == CGRect(x: 0, y: 0, width: 600, height: 400))
  #expect(world.frame(3) == CGRect(x: 0, y: 400, width: 600, height: 400))
  #expect(world.frame(2) == right)
}

@Test func aDropOnAnEmptyPlaceTakesIt() throws {
  let world = try desk(1, 2)
  try take(1, to: 0, 0, world)
  // Its center is below the other one.
  try take(2, to: 300, 250, world)
  #expect(world.frame(2) == CGRect(x: 0, y: 400, width: 600, height: 400))
  #expect(world.frame(1) == CGRect(x: 0, y: 0, width: 600, height: 400))
}

@Test func anotherDisplayHasEmptyPlacesToo() throws {
  let world = try desk(1, 2)
  let other = Display(id: 2, area: area.offsetBy(dx: 1200, dy: 0))
  world.displays.append(other)
  try world.settle()
  try take(1, to: 2399, 799, world)
  #expect(world.frame(1) == CGRect(x: 1800, y: 400, width: 600, height: 400))
  #expect(world.frame(2) == area)
  // Dropped on the smaller of the two empty places.
  try take(2, to: 2100, -300, world)
  #expect(world.frame(2) == CGRect(x: 1800, y: 0, width: 600, height: 400))
  #expect(world.frame(1) == CGRect(x: 1800, y: 400, width: 600, height: 400))
  // It comes back with its empty place.
  world.displays.removeLast()
  try world.settle()
  world.displays.append(other)
  try world.settle()
  #expect(world.frame(2) == CGRect(x: 1800, y: 0, width: 600, height: 400))
  #expect(world.frame(1) == CGRect(x: 1800, y: 400, width: 600, height: 400))
}

@Test func keysUseEmptyPlacesToo() throws {
  let world = try desk(1)
  try take(1, to: 0, 400, world)
  try world.pass(commands: [.move(.right)])
  #expect(world.frame(1) == right)
  try world.pass(commands: [.move(.left)])
  #expect(world.frame(1) == left)
  try world.pass(commands: [.move(.up)])
  #expect(world.frame(1) == CGRect(x: 0, y: 0, width: 1200, height: 400))
  try world.pass(commands: [.turn])
  #expect(world.frame(1) == left)
  try world.pass(commands: [.larger])
  #expect(world.frame(1)?.width == 650)
  try world.pass(commands: [.balance])
  #expect(world.frame(1) == left)
  try world.pass(commands: [.fullscreen])
  #expect(world.frame(1) == area)
  try world.pass(commands: [.fullscreen])
  #expect(world.frame(1) == left)
}

/// Seen from the screen the tile is alone, whatever else is in its tree.
@Test func aMinimizedWindowDoesNotFillTheEmptyPlace() throws {
  let world = try desk(1, 2)
  world.apps[one]?.windows[2]?.exclusion = .minimized
  try world.settle()
  #expect(world.frame(1) == area)
  try take(1, to: 0, 0, world)
  #expect(world.frame(1) == CGRect(x: 0, y: 0, width: 600, height: 400))
  try world.pass(commands: [.move(.right)])
  #expect(world.frame(1) == right, "The two empty places left of it are one")
  world.apps[one]?.windows[2]?.exclusion = nil
  try world.settle()
  #expect(world.frame(2) == left && world.frame(1) == right)
  // It has a place in the tree again.
  world.apps[one]?.windows[2]?.exclusion = .minimized
  try world.settle()
  #expect(world.frame(1) == area)
  world.apps[one]?.windows[2]?.exclusion = nil
  try world.settle()
  #expect(world.frame(2) == left && world.frame(1) == right)
  #expect(try world.stop().isEmpty)
}

@Test func emptyPlacesReturnAfterARestart() throws {
  let quarter = CGRect(x: 0, y: 0, width: 600, height: 400)
  let world = try desk(1)
  try take(1, to: 0, 0, world)
  // Of the app.
  world.apps[one] = nil
  try world.pass(exited: [one])
  world.check()
  let again = ProcessIdentity(pid: 1, launchedAt: 2)
  world.open(11, in: again, at: quarter)
  try world.settle()
  #expect(world.frame(11) == quarter)
  // Of Azulejos.
  #expect(try world.restart())
  try world.settle()
  #expect(world.frame(11) == quarter)
  world.check()
  world.open(12, in: again, at: home(12))
  try world.settle()
  #expect(world.frame(12) == right && world.frame(11) == quarter)
}

/// The same as for a minimized window.
@Test func anAppThatIsAwayDoesNotFillTheEmptyPlace() throws {
  let two = ProcessIdentity(pid: 2, launchedAt: 1)
  let quarter = CGRect(x: 0, y: 0, width: 600, height: 400)
  let world = try desk(1)
  world.open(2, in: two, at: home(2))
  world.open(3, in: two, at: home(3))
  try world.settle()
  world.apps[two] = nil
  try world.pass(exited: [two])
  world.pointer = CGPoint(x: 0, y: 0)
  world.apps[one]?.windows[1]?.frame = area.offsetBy(dx: -590, dy: 9)
  world.heldAt = world.now + ms(450)
  try world.pass()
  world.heldAt = nil
  try world.settle()
  #expect(world.frame(1) == quarter)
  world.check()
  #expect(try world.restart())
  try world.settle()
  #expect(world.frame(1) == quarter)
  world.check()
  let again = ProcessIdentity(pid: 2, launchedAt: 2)
  world.open(2, in: again, at: home(2))
  try world.settle()
  #expect(world.frame(1) == quarter && world.frame(2) == right)
  world.check()
}

@Test func anEmptyPlaceGivesWayToAWindowThatNeedsIt() throws {
  let world = try desk(1)
  world.apps[one]?.windows[1]?.minimum = CGSize(width: 1190, height: 100)
  try take(1, to: 0, 400, world)
  #expect(world.frame(1) == area)
  world.apps[one]?.windows[1]?.minimum = CGSize(width: 700, height: 100)
  world.gap = 10
  try world.settle()
  #expect(world.frame(1)?.minX == 10)
}

@Test func savedTreesKeepEmptyPlaces() throws {
  let world = try desk(1)
  try take(1, to: 0, 0, world)
  let tree = try #require(world.engine.arrangement.tilings.values.first).tree
  let data = try JSONEncoder().encode(tree)
  #expect(try JSONDecoder().decode(LayoutTree.self, from: data) == tree)
  let empty = #"{"axis":"columns","children":[{"weight":1,"slot":-1}]}"#
  #expect(throws: DecodingError.self) {
    try JSONDecoder().decode(LayoutTree.self, from: Data(empty.utf8))
  }
}
