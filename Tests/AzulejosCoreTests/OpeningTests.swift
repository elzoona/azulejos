import CoreGraphics
import Testing

@testable import AzulejosCore

// Which display a new window goes to. `World` has display 1 from x 0 and display 2 from x 1200.
// Windows 11 and 21 have tiles there, of apps one and two.

private let one = app(1)
private let two = app(2)
/// Launched after tiling started.
private let late = app(3, launch: 5)

private func at(_ x: CGFloat) -> CGRect { CGRect(x: x, y: 60, width: 400, height: 300) }
private let onFirst = at(100)
private let onSecond = at(1300)

private func world() throws -> World {
  let world = World()
  world.open(11, in: one, at: at(20))
  world.open(12, in: one, at: at(1250))
  world.open(21, in: two, at: at(1400))
  try world.settle()
  #expect(display(of: 11, world) == 1 && display(of: 12, world) == 2)
  return world
}

private func focus(_ id: UInt32, of process: ProcessIdentity, _ world: World) {
  world.frontmost = process
  world.apps[process]?.focused = id
  world.raises.removeAll { $0 == id }
  world.raises.append(id)
}

private func display(of id: UInt32, _ world: World) -> UInt32? {
  world.engine.plan.first { $0.window.id == id }?.display
}

/// The app opens it at a frame it chooses, and it has the focus.
private func open(_ id: UInt32, in process: ProcessIdentity, at frame: CGRect, _ world: World) {
  world.open(id, in: process, at: frame)
  focus(id, of: process, world)
}

@Test(arguments: [(11, 1), (12, 2)] as [(UInt32, UInt32)], [onFirst, onSecond])
func aNewWindowOpensOnTheDisplayWithFocus(_ focused: (UInt32, UInt32), _ frame: CGRect) throws {
  let world = try world()
  focus(focused.0, of: one, world)
  try world.pass()
  open(13, in: one, at: frame, world)
  let report = try world.pass()
  #expect(display(of: 13, world) == focused.1)
  #expect(world.frame(13).map { world.displays[Int(focused.1) - 1].area.contains($0) } == true)
  #expect(
    report.opened == [Opened(process: one, display: focused.1, opening: .followsFocus(focused.1))])
  world.check()
  #expect(try world.pass().opened.isEmpty)
  #expect(world.writes.isEmpty)
  // It is put back where its app had opened it.
  #expect(try world.stop().isEmpty)
  #expect(world.frame(13) == frame)
}

/// No pass ran between the two, as when a shortcut follows a click at once.
@Test func aFocusChangeJustBeforeCounts() throws {
  let world = try world()
  focus(11, of: one, world)
  try world.pass()
  focus(21, of: two, world)
  focus(12, of: one, world)
  open(13, in: one, at: onFirst, world)
  try world.pass()
  #expect(display(of: 13, world) == 2)
}

/// An app can say late which window is focused.
@Test func theAppNeedNotSayYetThatTheWindowHasFocus() throws {
  let world = try world()
  focus(12, of: one, world)
  world.open(13, in: one, at: onFirst)
  try world.pass()
  #expect(display(of: 13, world) == 2)
}

@Test func windowsOpenedQuicklyAllFollowTheFocus() throws {
  let world = try world()
  focus(12, of: one, world)
  open(13, in: one, at: onFirst, world)
  open(14, in: one, at: onFirst.offsetBy(dx: 30, dy: 30), world)
  try world.pass()
  #expect(display(of: 13, world) == 2 && display(of: 14, world) == 2)
}

@Test func focusInAnAppThatIsNotManagedCounts() throws {
  let world = World()
  world.open(11, in: one, at: at(20))
  world.open(31, in: app(9), at: at(1500))
  try world.settle([one])
  focus(31, of: app(9), world)
  try world.pass([one])
  open(12, in: one, at: onFirst, world)
  try world.pass([one])
  #expect(display(of: 12, world) == 2)
  #expect(world.frame(31) == at(1500))
}

@Test func aTinyHelperWindowHasNoFocus() throws {
  let world = try world()
  world.open(31, in: app(9), at: CGRect(x: 1300, y: 0, width: 40, height: 40))
  open(13, in: one, at: onSecond, world)
  world.raises = [21, 12, 11, 31, 13]
  try world.pass([one, two])
  #expect(display(of: 13, world) == 1)
}

// MARK: Those that stay

@Test func aWindowOfAnAppInTheBackgroundStays() throws {
  let world = try world()
  focus(11, of: one, world)
  world.open(22, in: two, at: onSecond)
  let report = try world.pass()
  #expect(display(of: 22, world) == 2)
  #expect(report.opened.map(\.opening) == [.background])
}

@Test func windowsFromBeforeTheStartStay() throws {
  let world = World()
  world.open(12, in: one, at: onSecond)
  world.open(11, in: one, at: onFirst)
  focus(11, of: one, world)
  let report = try world.pass()
  #expect(display(of: 11, world) == 1 && display(of: 12, world) == 2)
  #expect(report.opened.isEmpty)
}

@Test func windowsOfAnAppThatIsIncludedLaterStay() throws {
  let world = World()
  world.open(11, in: one, at: onFirst)
  world.open(21, in: two, at: onSecond)
  try world.pass([one])
  focus(11, of: one, world)
  try world.pass([one])
  focus(21, of: two, world)
  try world.pass()
  #expect(display(of: 21, world) == 2)
}

@Test func aTabThatIsDraggedOutStaysWhereItIsDropped() throws {
  for isInside in [true, false] {
    let world = try world()
    focus(11, of: one, world)
    try world.pass()
    world.heldAt = world.now + ms(400)
    // A click in the menu bar of the display is no drag.
    world.pointer = CGPoint(x: 1450, y: isInside ? 70 : 5)
    open(13, in: one, at: onSecond, world)
    try world.pass()
    #expect(display(of: 13, world) == (isInside ? 2 : 1))
  }
}

/// A button that was down long ago has nothing to do with the window.
@Test(arguments: [(2900, 2), (3100, 1)] as [(Int, UInt32)])
func aDropCountsForThreeSeconds(_ age: Int, _ expected: UInt32) throws {
  let world = try world()
  focus(11, of: one, world)
  try world.pass()
  world.heldAt = world.now
  world.pointer = CGPoint(x: 1450, y: 70)
  world.now += ms(age - 400)
  open(13, in: one, at: onSecond, world)
  try world.pass()
  #expect(display(of: 13, world) == expected)
}

@Test func aMinimizedWindowComesBackWhereItWas() throws {
  let world = World()
  world.open(11, in: one, at: onFirst)
  world.open(12, in: one, at: onSecond) { $0.exclusion = .minimized }
  focus(11, of: one, world)
  try world.settle()
  world.apps[one]?.windows[12]?.exclusion = nil
  focus(12, of: one, world)
  try world.pass()
  #expect(display(of: 12, world) == 2)
}

@Test func aWindowOfAnotherSpaceStaysWhenThatIsShown() throws {
  let world = World()
  world.displays = world.displays.map {
    let first = UInt64($0.id * 10)
    return Display(
      id: $0.id, area: $0.area, bounds: $0.bounds, space: first, desktops: [first, first + 1])
  }
  world.open(11, in: one, at: onFirst)
  world.open(12, in: one, at: onSecond) { $0.space = 21 }
  focus(11, of: one, world)
  try world.settle()
  world.show(10, 21)
  focus(12, of: one, world)
  try world.pass()
  #expect(display(of: 12, world) == 2)
}

@Test func aRememberedPlaceComesFirst() throws {
  let world = try world()
  let again = app(2, launch: 5)
  let tile = try #require(world.frame(21))
  world.apps[two] = nil
  try world.pass([one], exited: [two])
  focus(11, of: one, world)
  open(22, in: again, at: tile, world)
  try world.pass()
  #expect(display(of: 22, world) == 2)
}

// MARK: Launches

@Test func theFirstWindowOfALaunchedAppFollowsTheFocus() throws {
  let world = try world()
  focus(11, of: one, world)
  open(31, in: late, at: onSecond, world)
  try world.pass()
  #expect(display(of: 31, world) == 1)
}

@Test func anAppThatOpensSeveralAtLaunchPlacesThem() throws {
  let world = try world()
  focus(11, of: one, world)
  open(31, in: late, at: onFirst, world)
  open(32, in: late, at: onSecond, world)
  try world.pass()
  #expect(display(of: 31, world) == 1 && display(of: 32, world) == 2)
}

// MARK: Edge cases

@Test func aDiscardedPassKeepsTheDecision() throws {
  let world = try world()
  focus(12, of: one, world)
  try world.pass()
  open(13, in: one, at: onFirst, world)
  #expect(throws: Superseded.self) { try world.pass(isDiscarded: true) }
  // The user clicked elsewhere meanwhile.
  focus(11, of: one, world)
  try world.pass()
  #expect(display(of: 13, world) == 2)
  world.check()
}

@Test func aPassThatStopsBeforeTheMoveKeepsTheDecision() throws {
  let world = try world()
  focus(12, of: one, world)
  try world.pass()
  open(13, in: one, at: onFirst, world)
  world.beforeMove = { [unowned world] _, _ in world.lease.revoke() }
  #expect(throws: Superseded.self) { try world.pass() }
  world.beforeMove = nil
  world.lease = PassLease()
  focus(11, of: one, world)
  try world.pass()
  #expect(display(of: 13, world) == 2)
}

@Test func aNewWindowIsNotPutBehindAFullscreenOne() throws {
  let world = World()
  world.displays = world.displays.map {
    let first = UInt64($0.id * 10)
    return Display(
      id: $0.id, area: $0.area, bounds: $0.bounds, space: first, desktops: [first, first + 1])
  }
  world.open(11, in: one, at: onFirst)
  world.open(12, in: one, at: onSecond)
  try world.settle()
  world.show(10, 900)
  world.apps[one]?.windows[12]?.space = 900
  world.apps[one]?.windows[12]?.exclusion = .fullscreen
  focus(12, of: one, world)
  try world.pass()
  open(13, in: one, at: onFirst, world)
  try world.pass()
  #expect(display(of: 13, world) == 1)
}

@Test func withoutAnotherWindowItStays() throws {
  let world = World()
  world.apps[one] = World.App()
  try world.pass()
  open(11, in: one, at: onSecond, world)
  let report = try world.pass()
  #expect(display(of: 11, world) == 2)
  #expect(report.opened.map(\.opening) == [.unknownFocus])
}

/// A window that is too large for its tile reaches onto the next display, but the tile has a display.
@Test func aTileThatReachesOntoTheNextDisplayCountsForItsOwn() throws {
  let world = World()
  world.open(11, in: one, at: at(20)) { $0.minimum = CGSize(width: 2600, height: 200) }
  try world.settle()
  #expect(display(of: 11, world) == 1)
  focus(11, of: one, world)
  open(12, in: one, at: onSecond, world)
  try world.pass()
  #expect(display(of: 12, world) == 1)
}
