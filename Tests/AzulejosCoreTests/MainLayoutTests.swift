import CoreGraphics
import Foundation
import Testing

@testable import AzulejosCore

private let web = app(1)
private let terminal = app(2)
private let area = CGRect(x: 0, y: 0, width: 1600, height: 900)
private let home = CGRect(x: 40, y: 50, width: 400, height: 300)

private func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
  CGRect(x: x, y: y, width: width, height: height)
}

/// One display without gaps. Window 1 is a browser, and the others are terminals. The first has focus.
private func desk(
  _ ids: UInt32..., layout: TileLayout = .main, displays: [Display]? = nil
) throws -> World {
  let world = World()
  world.displays = displays ?? [Display(id: 1, area: area)]
  world.layout = layout
  world.gap = 0
  world.apps[web] = World.App()
  world.apps[terminal] = World.App()
  for id in ids { world.open(id, in: id == 1 ? web : terminal, at: home) }
  try focus(ids[0], world)
  return world
}

private func focus(_ id: UInt32, _ world: World) throws {
  let process = try #require(world.all.first { world.apps[$0]?.windows[id] != nil })
  world.frontmost = process
  world.apps[process]?.focused = id
  world.now += .seconds(2)
  try world.settle()
}

/// Open a window that takes the focus, as macOS does.
private func open(_ id: UInt32, in process: ProcessIdentity, _ world: World) throws {
  world.open(id, in: process, at: home)
  try focus(id, world)
}

private func close(_ id: UInt32, in process: ProcessIdentity, _ world: World) throws {
  world.close(id, in: process)
  for _ in 0..<6 { try world.pass() }
  try world.settle()
}

private func order(_ world: World, on display: UInt32 = 1) -> [UInt32] {
  world.engine.plan.filter { $0.display == display }.map(\.window.id)
}

// MARK: The shape

@Test func theMainWindowHasThreeQuartersAndTheOthersAreStacked() throws {
  let world = try desk(1)
  #expect(world.frame(1) == area)
  try open(2, in: terminal, world)
  #expect(world.frame(1) == rect(0, 0, 1200, 900) && world.frame(2) == rect(1200, 0, 400, 900))
  try open(3, in: terminal, world)
  try open(4, in: terminal, world)
  #expect(world.frame(1) == rect(0, 0, 1200, 900))
  #expect(world.frame(2) == rect(1200, 0, 400, 300))
  #expect(world.frame(3) == rect(1200, 300, 400, 300))
  #expect(world.frame(4) == rect(1200, 600, 400, 300))
  world.check()
}

@Test func onAPortraitDisplayMainIsOnTop() throws {
  let world = try desk(
    1, displays: [Display(id: 1, area: CGRect(x: 0, y: 0, width: 900, height: 1600))])
  try open(2, in: terminal, world)
  try open(3, in: terminal, world)
  #expect(world.frame(1) == rect(0, 0, 900, 1200))
  #expect(world.frame(2) == rect(0, 1200, 450, 400) && world.frame(3) == rect(450, 1200, 450, 400))
}

@Test func anotherWindowOfTheSameAppJoinsTheStack() throws {
  let world = try desk(1, 2)
  try focus(1, world)
  try open(5, in: web, world)
  #expect(world.frame(1) == rect(0, 0, 1200, 900))
  #expect(world.frame(5) == rect(1200, 450, 400, 450))
  // Also beside a focused tile of the stack.
  try focus(2, world)
  try open(6, in: web, world)
  #expect(order(world) == [1, 2, 6, 5])
  #expect(world.frame(1) == rect(0, 0, 1200, 900))
}

// MARK: Which window is main

@Test(arguments: [TileLayout.dwindle, .columns, .rows])
func choosingMainMakesTheFocusedWindowMain(_ layout: TileLayout) throws {
  let world = try desk(1, 2, 3, layout: layout)
  try focus(3, world)
  try world.pass(commands: [.layout(.main)])
  #expect(world.frame(3) == rect(0, 0, 1200, 900))
  #expect(order(world) == [3, 1, 2])
  // Focus moves on, and main stays.
  for id in [1, 2, 3, 1] as [UInt32] {
    try focus(id, world)
    #expect(world.writes.isEmpty && world.frame(3) == rect(0, 0, 1200, 900))
  }
}

@Test func cyclingToMainMakesTheFocusedWindowMain() throws {
  let world = try desk(1, 2, 3, layout: .dwindle)
  try focus(2, world)
  // One pass for each, and then all of them in one.
  for _ in 0..<3 { try world.pass(commands: [.nextLayout]) }
  #expect(world.frame(2) == rect(0, 0, 1200, 900))
  try focus(3, world)
  try world.pass(commands: Array(repeating: .nextLayout, count: TileLayout.allCases.count))
  #expect(world.frame(3) == rect(0, 0, 1200, 900))
}

@Test func theDefaultLayoutUsesTheLatestFocusOnEachDisplay() throws {
  let world = try desk(
    1, 2, layout: .columns,
    displays: [
      Display(id: 1, area: area), Display(id: 2, area: area.offsetBy(dx: 1600, dy: 0)),
    ])
  for id in [3, 4] as [UInt32] {
    world.open(id, in: terminal, at: home.offsetBy(dx: 1600, dy: 0))
  }
  try world.settle()
  try focus(4, world)
  world.apps[terminal]?.focused = 2
  try focus(2, world)
  try world.pass(commands: [.defaultLayout(.main)])
  #expect(order(world) == [2, 1] && order(world, on: 2) == [4, 3])
}

@Test func theFocusedWindowIsMainWhenTilingStarts() throws {
  let world = World()
  world.displays = [Display(id: 1, area: area)]
  (world.layout, world.gap) = (.main, 0)
  for id in [2, 3, 1] as [UInt32] { world.open(id, in: id == 1 ? web : terminal, at: home) }
  world.frontmost = web
  world.apps[web]?.focused = 1
  try world.settle()
  #expect(order(world).first == 1)
}

@Test func makeMainSwapsTheFocusedWindowWithMain() throws {
  let world = try desk(1, 2, 3)
  try focus(3, world)
  try world.pass(commands: [.makeMain])
  #expect(world.frame(3) == rect(0, 0, 1200, 900) && world.frame(1) == rect(1200, 450, 400, 450))
  #expect(order(world) == [3, 2, 1])
  // It is that already.
  var report = try world.pass(commands: [.makeMain])
  #expect(report.outcomes.values.first == .refused(.unchanged))
  report = try world.pass(commands: [.fullscreen, .makeMain])
  #expect(report.outcomes.values.contains(.refused(.fullscreen)))
  report = try world.pass(commands: [.layout(.columns), .makeMain])
  #expect(report.outcomes.values.contains(.refused(.noMain)))
  report = try world.pass(commands: [.float, .makeMain])
  #expect(report.outcomes.values.contains(.refused(.floating)))
}

@Test func makeMainIsCarriedOutOnceWhenAPassIsDiscarded() throws {
  let world = try desk(1, 2)
  try focus(2, world)
  #expect(throws: (any Error).self) {
    try world.pass(commands: [.makeMain], isDiscarded: true)
  }
  try world.settle()
  #expect(order(world) == [2, 1] && world.queue.entries.isEmpty)
}

@Test func aTileMovedIntoMainsPlaceIsMain() throws {
  let world = try desk(1, 2, 3)
  try focus(2, world)
  try world.pass(commands: [.move(.left)])
  #expect(order(world) == [2, 1, 3])
  try open(4, in: terminal, world)
  #expect(world.frame(2) == rect(0, 0, 1200, 900))
}

// MARK: The share

@Test func aShareChangedByHandStaysWhileWindowsComeAndGo() throws {
  let world = try desk(1, 2, 3)
  try world.pass(commands: [.smaller, .smaller, .smaller, .smaller])
  let main = rect(0, 0, 1000, 900)
  #expect(world.frame(1) == main)
  try open(4, in: terminal, world)
  try close(3, in: terminal, world)
  #expect(world.frame(1) == main)
  // Alone it has everything, and gives back only what it got.
  try close(4, in: terminal, world)
  try close(2, in: terminal, world)
  #expect(world.frame(1) == area)
  try open(5, in: terminal, world)
  #expect(world.frame(1) == main)
  world.check()
}

@Test func theNextWindowTakesOverAtTheSameShare() throws {
  let world = try desk(1, 2, 3, 4)
  try world.pass(commands: [.larger, .larger])
  try close(1, in: web, world)
  #expect(world.frame(2) == rect(0, 0, 1300, 900))
  #expect(world.frame(3) == rect(1300, 0, 300, 450) && world.frame(4) == rect(1300, 450, 300, 450))
  try close(2, in: terminal, world)
  try close(3, in: terminal, world)
  #expect(world.frame(4) == area)
  try open(1, in: web, world)
  #expect(world.frame(4) == rect(0, 0, 1300, 900), "The one that took over is main")
}

@Test func mainGivesWayOnlyForAWindowThatCannotBeSmaller() throws {
  let world = try desk(1, 2)
  world.open(3, in: terminal, at: home)
  world.apps[terminal]?.windows[3]?.minimum = CGSize(width: 500, height: 200)
  try focus(3, world)
  #expect(world.frame(1) == rect(0, 0, 1100, 900) && world.frame(3)?.width == 500)
  // Sizes changed in the stack say nothing about main.
  try world.pass(commands: [.larger])
  #expect(world.frame(3)?.height == 500 && world.frame(1)?.width == 1100)
  try close(3, in: terminal, world)
  #expect(world.frame(1) == rect(0, 0, 1200, 900))
}

// MARK: Windows that are away

@Test func mainReturnsAfterItWasMinimized() throws {
  let world = try desk(1, 2, 3, 4)
  let frames = [1, 2, 3, 4].map { world.frame($0) }
  world.apps[web]?.windows[1]?.exclusion = .minimized
  try focus(3, world)
  #expect(world.frame(2) == rect(0, 0, 1200, 900), "The first of the stack fills in")
  #expect(world.frame(3) == rect(1200, 0, 400, 450))
  world.apps[web]?.windows[1]?.exclusion = nil
  try focus(1, world)
  #expect([1, 2, 3, 4].map { world.frame($0) } == frames)
}

@Test func sizesChangedWhileMainIsMinimizedGoToTheRightPlaces() throws {
  let world = try desk(1, 2, 3, 4)
  world.apps[web]?.windows[1]?.exclusion = .minimized
  try focus(2, world)
  try world.pass(commands: [.larger, .larger])
  #expect(world.frame(2) == rect(0, 0, 1300, 900))
  try focus(3, world)
  try world.pass(commands: [.larger])
  #expect(world.frame(3)?.height == 500)
  world.apps[web]?.windows[1]?.exclusion = nil
  try focus(1, world)
  #expect(world.frame(1) == rect(0, 0, 1300, 900))
  let (upper, lower) = (try #require(world.frame(3)), try #require(world.frame(4)))
  #expect(abs(upper.height / lower.height - 1.25) < 0.01)
}

@Test func aWindowMadeMainWhileMainIsMinimizedStaysMain() throws {
  let world = try desk(1, 2, 3)
  world.apps[web]?.windows[1]?.exclusion = .minimized
  try focus(2, world)
  // It only filled in until now.
  try world.pass(commands: [.makeMain])
  world.apps[web]?.windows[1]?.exclusion = nil
  try focus(1, world)
  #expect(world.frame(2) == rect(0, 0, 1200, 900) && order(world) == [2, 1, 3])
}

@Test func aTabOfTheMainWindowIsMain() throws {
  let world = try desk(1, 2, 3)
  let frame = try #require(world.frame(1))
  // The new tab has the frame of the old one, which leaves the list.
  world.apps[web]?.windows[1]?.listed = false
  world.apps[web]?.windows[1]?.onScreen = false
  world.open(9, in: web, at: frame, home: home)
  try focus(9, world)
  #expect(order(world) == [9, 2, 3] && world.frame(9) == rect(0, 0, 1200, 900))
  try open(4, in: terminal, world)
  #expect(world.frame(9) == rect(0, 0, 1200, 900))
}

@Test func mainAndItsShareReturnAfterARestart() throws {
  let world = try desk(1, 2, 3)
  try focus(3, world)
  try world.pass(commands: [.makeMain, .larger])
  // Main is not where a new one would be.
  try world.pass(commands: [.move(.right)])
  try focus(3, world)
  try world.pass(commands: [.makeMain])
  let frames = [1, 2, 3].map { world.frame($0) }
  #expect(try world.restart())
  try world.settle()
  #expect([1, 2, 3].map { world.frame($0) } == frames)
  try open(4, in: terminal, world)
  #expect(world.frame(3) == rect(0, 0, 1250, 900))
}

@Test func mainWaitsForItsAppToReturn() throws {
  let world = try desk(1, 2, 3)
  world.apps[web] = nil
  try world.pass(exited: [web])
  try world.settle()
  #expect(world.frame(2) == rect(0, 0, 1200, 900))
  let again = app(1, launch: 2)
  world.open(8, in: again, at: home)
  try focus(8, world)
  #expect(order(world) == [8, 2, 3] && world.frame(8) == rect(0, 0, 1200, 900))
}

// MARK: Hand edits

@Test func aTileDockedAcrossTheTopLeavesMainWhatItWas() throws {
  let world = try desk(1, 2, 3)
  try focus(2, world)
  try world.pass(commands: [.move(.up)])
  #expect(world.frame(2) == rect(0, 0, 1600, 450) && world.frame(1) == rect(0, 450, 1200, 450))
  try open(4, in: terminal, world)
  #expect(world.frame(1) == rect(0, 450, 1200, 450), "New windows still join the stack")
  try close(1, in: web, world)
  #expect(world.frame(3) == rect(0, 450, 1200, 450))
  try close(2, in: terminal, world)
  #expect(world.frame(3) == rect(0, 0, 1200, 900))
}

@Test func nestingBesideMainAndClosingItKeepsTheShare() throws {
  var tiling = Tiling()
  let room = try #require(Room(area: area, gaps: Gaps()))
  tiling.sync([1, 2, 3], beside: nil, layout: .main, in: room)
  check(tiling.nest(3, beside: 1, toward: .right))
  let main = tiling.frames(in: room)[0].frame
  tiling.sync([1, 2], beside: nil, layout: .main, in: room)
  #expect(tiling.frames(in: room)[0].frame == main)
}

private func check(_ condition: Bool) { #expect(condition) }

/// Whatever the user did to the tree: a new window never makes main smaller or replaces it.
@Test(arguments: 0..<100 as Range<UInt64>)
func newWindowsNeverTouchMain(seed: UInt64) throws {
  var dice = Dice(state: seed)
  let areas = [area, CGRect(x: 0, y: 0, width: 900, height: 1600)]
  let room = try #require(
    Room(area: dice.pick(areas), gaps: Gaps(inner: CGFloat(dice.roll(0...8)), edges: 0)))
  var tiling = Tiling()
  tiling.sync([1, 2], beside: nil, layout: .main, in: room)
  var next = 3
  func frame() -> CGRect? {
    tiling.frames(in: room).first { $0.slot == tiling.main?.slot }?.frame
  }
  for step in 0..<60 {
    let slots = tiling.tree.slots
    let slot = dice.pick(slots)
    let direction = dice.pick(Direction.allCases)
    switch dice.roll(0...9) {
    case 0...3 where slots.count < 9:
      let (main, before) = (tiling.main?.slot, frame())
      let isAlone = tiling.tree.places(in: room).count == 1
      tiling.sync(slots + [next], beside: slot, layout: .main, in: room)
      next += 1
      #expect(tiling.main?.slot == main, "seed \(seed), step \(step)")
      if !isAlone { #expect(frame() == before, "seed \(seed), step \(step)\n\(tiling.tree)") }
    case 4 where slots.count > 1:
      let main = tiling.main?.slot
      tiling.sync(slots.filter { $0 != slot }, beside: nil, layout: .main, in: room)
      if slot != main { #expect(tiling.main?.slot == main) }
    case 5: _ = tiling.move(slot, toward: direction, in: room)
    case 6: tiling.nest(slot, beside: dice.pick(slots), toward: direction)
    case 7: tiling.resize(slot, by: dice.roll(-200...200), in: room)
    case 8: tiling.snap(slot, to: dice.pick([.half(direction), .quarter(.left, .up)]))
    case 9: tiling.makeMain(slot)
    default: tiling.toggleAxis()
    }
    let main = try #require(tiling.main)
    #expect(tiling.tree.slots.contains(main.slot), "seed \(seed), step \(step)")
    let saved = try JSONDecoder().decode(Tiling.self, from: JSONEncoder().encode(tiling))
    #expect(saved == tiling)
  }
}

@Test func aSavedMainWindowHasToBeInTheTree() throws {
  var tiling = Tiling()
  let room = try #require(Room(area: area, gaps: Gaps()))
  tiling.sync([1, 2], beside: nil, layout: .main, in: room)
  let text = String(decoding: try JSONEncoder().encode(tiling), as: UTF8.self)
  func read(_ text: String) throws -> Tiling {
    try JSONDecoder().decode(Tiling.self, from: Data(text.utf8))
  }
  #expect(try read(text) == tiling)
  #expect(throws: (any Error).self) {
    try read(text.replacingOccurrences(of: #""share":0.75"#, with: #""share":1.5"#))
  }
  #expect(throws: (any Error).self) {
    try read(
      text.replacingOccurrences(of: #""slot":1,"share""#, with: #""slot":7,"share""#)
        .replacingOccurrences(of: #""share":0.75,"slot":1"#, with: #""share":0.75,"slot":7"#))
  }
}
