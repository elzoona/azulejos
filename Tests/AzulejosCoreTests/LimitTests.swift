import CoreGraphics
import Testing

@testable import AzulejosCore

private let one = app(1)
private let two = app(2)
private let three = app(3)

private func place(_ x: CGFloat) -> CGRect { CGRect(x: x, y: 40, width: 400, height: 300) }

/// 11 beside 21 on a display of 1200 × 800 points without gaps. 11 cannot be wider than 350.
private func desk(_ layout: TileLayout = .dwindle) -> World {
  let world = World()
  world.displays = [Display(id: 1, area: CGRect(x: 0, y: 0, width: 1200, height: 800))]
  world.layout = layout
  world.gap = 0
  world.open(11, in: one, at: place(10)) { $0.maximum.width = 350 }
  world.open(21, in: two, at: place(20))
  return world
}

/// It takes a second read to be sure that the window is gone.
private func close(_ id: UInt32, in process: ProcessIdentity, _ world: World) throws {
  world.apps[process]?.windows[id] = nil
  for _ in 0..<4 { try world.pass() }
  try world.settle()
}

private func expectQuiet(_ world: World, _ sourceLocation: SourceLocation = #_sourceLocation) throws
{
  for _ in 0..<20 {
    try world.pass()
    #expect(world.writes.isEmpty, sourceLocation: sourceLocation)
  }
  world.check(sourceLocation: sourceLocation)
}

@Test(arguments: [TileLayout.dwindle, .columns, .main])
func theNeighborTakesWhatAWindowCannotFill(_ layout: TileLayout) throws {
  let world = desk(layout)
  try world.settle()
  #expect(world.frame(11)?.width == 350)
  #expect(world.frame(21)?.width == 850)
  let frames = [11, 21].compactMap { world.frame($0) }
  #expect(frames.map(\.minX).min() == 0 && frames.map(\.maxX).max() == 1200)
  #expect(!frames[0].intersects(frames[1]))
  try expectQuiet(world)

  // The tree keeps what was asked for, so the next pair is even again.
  try close(11, in: one, world)
  world.open(31, in: three, at: place(30))
  try world.settle()
  if layout != .main { #expect(world.frame(31)?.width == 600) }
}

@Test func aLimitWithoutAnyoneToTakeTheRestChangesNothing() throws {
  let world = desk()
  world.apps[two]?.windows[21]?.maximum.width = 400
  try world.settle()
  #expect(world.engine.plan.map(\.target.width) == [600, 600])
  try expectQuiet(world)
  // Alone it cannot fill the display either.
  try close(21, in: two, world)
  #expect(world.engine.plan.map(\.target.width) == [1200])
  try expectQuiet(world)
}

/// A slow app can have a smaller size when it is read back. That is not its limit.
@Test func aSizeThatIsShortOnlyOnceIsNotALimit() throws {
  let world = desk()
  try world.pass()
  #expect(world.frame(21)?.width == 600, "Nothing is decided yet")
  #expect(world.engine.isSettling(one), "It is asked again soon")
  world.apps[one]?.windows[11]?.maximum.width = .infinity
  try world.settle()
  #expect(world.engine.plan.map(\.target.width) == [600, 600])
  #expect(world.frame(11)?.width == 600)
  try expectQuiet(world)
}

/// It was short twice and reaches its size after that.
@Test func aVerySlowWindowGetsItsTileBack() throws {
  let world = desk()
  // Later than a second after the write it would not be an answer to that.
  for _ in 0..<2 { try world.pass() }
  #expect(world.frame(21)?.width == 850)
  world.apps[one]?.windows[11]?.maximum.width = .infinity
  world.apps[one]?.windows[11]?.frame.size.width = 600
  try world.settle()
  #expect(world.frame(11)?.width == 600 && world.frame(21)?.width == 600)
  try expectQuiet(world)
}

/// It gets there by itself, before it is asked again.
@Test func aSlowWindowThatFitsIsNotWatchedForever() throws {
  let world = desk()
  try world.pass()
  #expect(world.engine.isSettling(one))
  world.apps[one]?.windows[11]?.maximum.width = .infinity
  world.apps[one]?.windows[11]?.frame.size.width = 600
  for _ in 0..<3 { try world.pass() }
  #expect(world.frame(11)?.width == 600)
  #expect(!world.engine.isSettling(one))
  try expectQuiet(world)
}

/// It settled with its limit, and a size that it refused long ago says nothing about now.
@Test func anOldRefusalDoesNotCountAgainstANewRequest() throws {
  let world = desk()
  world.frontmost = one
  world.apps[one]?.focused = 11
  try world.settle()
  try expectQuiet(world)
  #expect(world.frame(11)?.width == 350)
  try world.pass(commands: [.balance])
  #expect(world.engine.plan.first { $0.window.id == 11 }?.target.width == 600)
  #expect(world.engine.isSettling(one), "It is asked again before that counts")
  // It was only slow this time.
  world.apps[one]?.windows[11]?.maximum.width = .infinity
  try world.settle()
  #expect(world.frame(11)?.width == 600 && world.frame(21)?.width == 600)
  try expectQuiet(world)
}

/// Some apps accept a size and correct it a moment later.
@Test func aSizeThatIsCorrectedLaterIsALimit() throws {
  let world = desk()
  world.apps[one]?.windows[11]?.maximum.width = .infinity
  try world.pass()
  #expect(world.frame(11)?.width == 600)
  world.apps[one]?.windows[11]?.maximum.width = 350
  world.apps[one]?.windows[11]?.frame.size.width = 350
  try world.settle()
  #expect(world.frame(21)?.width == 850)
  try expectQuiet(world)
}

/// A terminal that rounds down leaves less than a character.
@Test func aFewPointsAreNoLimit() throws {
  let world = desk()
  world.apps[one]?.windows[11]?.maximum.width = 565
  try world.settle()
  #expect(world.frame(21)?.width == 600)
  try expectQuiet(world)
}

/// A limit can be out of date. The user finds out by making the tile larger.
@Test func resizingATileAsksForMoreAgain() throws {
  let world = desk()
  world.frontmost = one
  world.apps[one]?.focused = 11
  try world.settle()
  #expect(world.frame(11)?.width == 350)
  try world.pass(commands: [.larger])
  try world.settle()
  #expect(world.frame(11)?.width == 350 && world.frame(21)?.width == 850)
  try expectQuiet(world)

  world.apps[one]?.windows[11]?.maximum.width = .infinity
  try world.pass(commands: [.larger])
  try world.settle()
  #expect(world.frame(11)?.width == 400 && world.frame(21)?.width == 800)
  try expectQuiet(world)
}

/// The sizes on screen are not those in the tree then.
@Test func aLimitIsAlsoAskedAgainWhileAWindowIsMinimized() throws {
  let world = desk(.columns)
  world.open(31, in: three, at: place(30))
  world.frontmost = one
  world.apps[one]?.focused = 11
  try world.settle()
  world.apps[three]?.windows[31]?.exclusion = .minimized
  try world.settle()
  #expect(world.frame(11)?.width == 350 && world.frame(21)?.width == 850)
  world.apps[one]?.windows[11]?.maximum.width = .infinity
  try world.pass(commands: [.larger])
  try world.settle()
  #expect(world.frame(11)?.width == 400 && world.frame(21)?.width == 800)
  try expectQuiet(world)
}

/// Reported with System Settings above iTerm2 and beside Firefox.
@Test func aWindowBelowOneWithALimitGetsItsWidth() throws {
  let world = desk()
  try world.settle()
  world.frontmost = one
  world.apps[one]?.focused = 11
  try world.pass()
  world.open(31, in: three, at: place(30))
  try world.settle()
  let frames = [11, 31].compactMap { world.frame($0) }
  #expect(frames.map(\.width) == [350, 350])
  #expect(frames[0].minX == frames[1].minX && frames[0].maxY == frames[1].minY)
  #expect(world.frame(21)?.width == 850)
  try expectQuiet(world)
}
