import CoreGraphics
import Foundation
import Testing

@testable import AzulejosCore

private let one = app(1)
private let two = app(2)
private let area = CGRect(x: 0, y: 25, width: 1440, height: 815)

private func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
  CGRect(x: x, y: y, width: width, height: height)
}

private func home(_ id: UInt32) -> CGRect {
  rect(CGFloat(id) * 9 + 30, CGFloat(id) * 7 + 60, 400, 300)
}

/// So many windows of one app, numbered from 1, in a stack. The last one has focus.
private func desk(_ count: Int, displays: [Display]? = nil, gap: CGFloat = 8) throws -> World {
  let world = World()
  world.displays = displays ?? [Display(id: 1, area: area)]
  (world.layout, world.gap) = (.stacked, gap)
  for id in 1...UInt32(count) { world.open(id, in: one, at: home(id)) }
  try focus(UInt32(count), world)
  return world
}

private func focus(_ id: UInt32, _ world: World) throws {
  world.focus(id, in: try #require(world.all.first { world.apps[$0]?.windows[id] != nil }))
  world.now += .seconds(2)
  try world.settle()
  world.check()
}

private func order(_ world: World, on display: UInt32 = 1) -> [UInt32] {
  world.engine.plan.filter { $0.display == display }.map(\.window.id)
}

private func cascade(_ count: Int, minimums: [CGSize] = [], gap: CGFloat = 8) throws -> [CGRect] {
  let room = try #require(Room(area: area, gaps: Gaps(inner: gap, edges: gap)))
  let cascade = Cascade(count, minimums: minimums, in: room)
  return (0..<count).map(cascade.frame)
}

/// The side of the largest square of a frame that none of those in front covers.
private func visible(_ frame: CGRect, behind front: [CGRect]) -> CGFloat {
  let front = front.map { $0.intersection(frame) }.filter { !$0.isEmpty }
  let xs = Set([frame.minX, frame.maxX] + front.flatMap { [$0.minX, $0.maxX] }).sorted()
  let ys = Set([frame.minY, frame.maxY] + front.flatMap { [$0.minY, $0.maxY] }).sorted()
  var best: CGFloat = 0
  for left in xs {
    for right in xs where right - left > best {
      for top in ys {
        for bottom in ys where bottom - top > best {
          let part = CGRect(x: left, y: top, width: right - left, height: bottom - top)
          if front.allSatisfy({ $0.intersection(part).isEmpty }) {
            best = min(part.width, part.height)
          }
        }
      }
    }
  }
  return best
}

/// The least that any window shows, whatever the order from front to back. Only which ones are in front
/// of a window matters, not their order, so all sets of them stand for all orders.
private func leastVisible(_ frames: [CGRect]) -> CGFloat {
  frames.indices.map { index in
    let others = frames.indices.filter { $0 != index }
    return (0..<(1 << others.count)).map { set in
      visible(
        frames[index],
        behind: others.indices.filter { set >> $0 & 1 == 1 }.map { frames[others[$0]] })
    }.min() ?? 0
  }.min() ?? 0
}

// MARK: The shape

@Test func allWindowsHaveOneSizeAndLieOnADiagonal() throws {
  #expect(try cascade(1) == [rect(8, 33, 1424, 799)])
  #expect(try cascade(2) == [rect(8, 33, 1396, 771), rect(36, 61, 1396, 771)])
  let five = try cascade(5)
  #expect(five.first == rect(8, 33, 1312, 687) && five.last == rect(120, 145, 1312, 687))
  let twelve = try cascade(12)
  #expect(twelve.first == rect(8, 33, 1193, 667) && twelve.last == rect(239, 165, 1193, 667))
  let world = try desk(5)
  #expect((1...5).map { world.frame($0) } == five)
}

/// The windows behind can be in any order, because macOS raises whatever gets focus.
@Test(arguments: 2...6)
func everyWindowShowsAPlaceToClickInEveryOrder(_ count: Int) throws {
  #expect(try leastVisible(cascade(count)) >= (count < 6 ? 28 : 26))
}

/// Why the places are on a diagonal, and why all windows have the same size.
@Test func otherShapesHideAWindowInSomeOrder() {
  let shapes: [(String, (CGFloat) -> CGRect)] = [
    ("only down", { rect(0, $0 * 28, 1000, 600) }),
    ("one corner in common", { rect($0 * 28, $0 * 28, 1000 - $0 * 28, 600 - $0 * 28) }),
  ]
  for (name, frame) in shapes {
    #expect(leastVisible([0, 1, 2].map(frame)) == 0, "\(name)")
  }
}

@Test func manyWindowsNeverTakeMoreThanASixth() throws {
  for count in 1...60 {
    let frames = try cascade(count)
    #expect(frames.allSatisfy { $0.width >= 1424 * 5 / 6 && $0.height >= 799 * 5 / 6 })
    #expect(frames.allSatisfy(rect(8, 33, 1424, 799).contains))
    // Those that find no place of 10 points share the last one.
    let places = Set(frames.map(\.minY)).count
    #expect(places == min(count, 14))
    #expect(frames[..<places].map(\.minY) == Set(frames.map(\.minY)).sorted())
    #expect(Array(frames[(places - 1)...]).allSatisfy { $0 == frames.last })
  }
}

@Test func aStackWorksOnAnyDisplay() throws {
  let areas = [rect(-900, -300, 900, 1600), rect(0.5, 24.5, 1199.5, 775), rect(0, 0, 320, 240)]
  for area in areas {
    for count in [1, 2, 3, 6] {
      for gap in [0, 8, 48] as [CGFloat] {
        let room = try #require(Room(area: area, gaps: Gaps(inner: gap, edges: gap)))
        let cascade = Cascade(count, minimums: [], in: room)
        let frames = (0..<count).map(cascade.frame)
        #expect(frames.allSatisfy(room.bounds.contains))
        #expect(frames.reduce(CGRect.null) { $0.union($1) } == room.bounds)
        #expect(Set(frames.map(\.minX)).count == cascade.places)
        #expect(count == 1 || leastVisible(frames) >= 10 || cascade.places < count)
      }
    }
  }
  // Not even a point is left for a step.
  let room = try #require(Room(area: rect(0, 0, 3, 2), gaps: Gaps()))
  #expect(Cascade(5, minimums: [], in: room).frame(4) == rect(0, 0, 3, 2))
}

// MARK: Focus

@Test func aChangeOfFocusWritesNothing() throws {
  let world = try desk(5)
  let frames = (1...5).map { world.frame($0) }
  for id in [2, 4, 1, 3, 5, 1] as [UInt32] {
    // The user clicks a strip. macOS puts that window in front.
    try focus(id, world)
    #expect(world.writes.isEmpty && world.raised.isEmpty)
  }
  // The shortcuts go through all of them, one place at a time.
  for (command, ids) in [
    (.focusNext, [2, 3, 4, 5, 1]), (.focusPrevious, [5, 4, 3, 2, 1]),
    (.focus(.right), [2, 3]), (.focus(.down), [4, 5]), (.focus(.left), [4, 3]),
    (.focus(.up), [2, 1]),
  ] as [(Command, [UInt32])] {
    for id in ids {
      try world.pass(commands: [command])
      #expect(world.writes.isEmpty && world.raised == [id], "\(command.word)")
      world.now += .seconds(2)
    }
  }
  let report = try world.pass(commands: [.focus(.up)])
  #expect(report.outcomes.values.contains(.refused(.nothingThere)))
  #expect((1...5).map { world.frame($0) } == frames)
}

@Test func directionsLeaveAStackAtItsEnds() throws {
  let displays = [
    Display(id: 1, area: area), Display(id: 2, area: rect(1440, 25, 1440, 815)),
  ]
  let world = try desk(2, displays: displays)
  for id in [11, 12, 13] as [UInt32] {
    world.open(id, in: two, at: home(id).offsetBy(dx: 1440, dy: 0))
  }
  try focus(12, world)
  try focus(1, world)
  for id in [2, 12, 13] as [UInt32] {
    try world.pass(commands: [.focus(.right)])
    // On the next display it is the window that is in front there.
    #expect(world.raised == [id] && world.writes.isEmpty)
    world.now += .seconds(2)
  }
}

@Test func windowsWithoutAPlaceOfTheirOwnAreStillReached() throws {
  let world = try desk(17)
  #expect(world.frame(14) == world.frame(17) && world.frame(13) != world.frame(14))
  for id in 1...17 as ClosedRange<UInt32> {
    try world.pass(commands: [.focusNext])
    #expect(world.raised == [id] && world.writes.isEmpty)
    world.now += .seconds(2)
  }
  for _ in 0..<10 {
    try world.pass()
    #expect(world.writes.isEmpty && world.raised.isEmpty)
  }
  #expect(world.engine.tracker.slots.count == 17)
  #expect(try world.stop().isEmpty)
  #expect((1...17).allSatisfy { world.frame($0) == home($0) })
}

// MARK: Windows that come and go

@Test func aNewWindowIsLastAndEachOneKeepsItsTurn() throws {
  let world = try desk(3)
  try focus(1, world)
  world.open(4, in: two, at: home(4))
  try focus(4, world)
  #expect(order(world) == [1, 2, 3, 4])
  #expect(try (1...4).map { world.frame($0) } == cascade(4))
  // Each change writes every window once and is over.
  world.close(2, in: one)
  for _ in 0..<6 { try world.pass() }
  #expect((world.writes, order(world)) == ([], [1, 3, 4]))
  world.check()
}

@Test(arguments: [Exclusion.minimized, .fullscreen])
func aWindowReturnsToItsPlace(_ reason: Exclusion) throws {
  let world = try desk(4)
  let frames = (1...4).map { world.frame($0) }
  world.apps[one]?.windows[2]?.exclusion = reason
  try world.settle()
  #expect(order(world) == [1, 3, 4])
  #expect(try [1, 3, 4].map { world.frame($0) } == cascade(3))
  world.check()
  world.apps[one]?.windows[2]?.exclusion = nil
  try world.settle()
  #expect((1...4).map { world.frame($0) } == frames)
}

@Test func aHiddenAppLeavesTheStackAndReturns() throws {
  let world = try desk(2)
  world.open(11, in: two, at: home(11))
  try focus(11, world)
  world.apps[one]?.hidden = true
  try world.settle()
  #expect(try world.frame(11) == cascade(1)[0])
  world.apps[one]?.hidden = false
  try world.settle()
  #expect(try order(world) == [1, 2, 11] && world.frame(11) == cascade(3)[2])
}

@Test func aFloatIsNoPartOfTheStack() throws {
  let world = try desk(3)
  try focus(2, world)
  let frame = world.frame(2)
  try world.pass(commands: [.float])
  try world.settle()
  #expect(order(world) == [1, 3] && world.frame(2) == frame)
  #expect(try [1, 3].map { world.frame($0) } == cascade(2))
  try world.pass(commands: [.float])
  #expect(order(world) == [1, 3, 2])
}

@Test func eachSpaceHasItsOwnStack() throws {
  let world = try desk(
    3, displays: [Display(id: 1, area: area, space: 10, desktops: [10, 11])])
  world.show(11)
  world.open(11, in: two, at: home(11))
  try focus(11, world)
  #expect(try world.frame(11) == cascade(1)[0])
  #expect(try (1...3).map { world.frame($0) } == cascade(3))
  world.show(10)
  try world.settle()
  #expect(world.writes.isEmpty && order(world) == [1, 2, 3])
}

@Test func theStackOfADisplayThatLeavesReturns() throws {
  let displays = [
    Display(id: 1, area: area), Display(id: 2, area: rect(1440, 25, 1440, 815)),
  ]
  let world = try desk(2, displays: displays)
  for id in [11, 12] as [UInt32] {
    world.open(id, in: two, at: home(id).offsetBy(dx: 1440, dy: 0))
  }
  try world.settle()
  let frames = [1, 2, 11, 12].map { world.frame($0) }
  world.displays = [displays[0]]
  try world.settle()
  #expect(order(world) == [1, 2, 11, 12])
  #expect(try [1, 2, 11, 12].map { world.frame($0) } == cascade(4))
  world.check()
  world.displays = displays
  try world.settle()
  #expect([1, 2, 11, 12].map { world.frame($0) } == frames)
}

// MARK: Sizes that windows refuse

@Test func aWindowThatNeedsMoreGivesAllTheSameSize() throws {
  let world = try desk(4)
  // More than the strips leave, so they get narrower. Otherwise it would cover its neighbors.
  world.open(5, in: two, at: rect(40, 60, 1380, 300)) { $0.minimum.width = 1380 }
  try focus(5, world)
  let frames = (1...5).compactMap { world.frame($0) }
  #expect(try frames == cascade(5, minimums: [CGSize(width: 1380, height: 0)]))
  #expect(frames.allSatisfy { $0.width == 1380 && $0.height == 687 })
  // Eleven points beside each other, but still 28 below each other.
  #expect(frames[1].minX - frames[0].minX == 11 && frames[1].minY - frames[0].minY == 28)
  for id in [1, 5, 3] as [UInt32] {
    try focus(id, world)
    #expect(world.writes.isEmpty)
  }
}

@Test func aWindowThatNeedsTheWholeWidthLeavesStepsDown() throws {
  let frames = try cascade(4, minimums: [CGSize(width: 1500, height: 0)])
  #expect(Set(frames.map(\.minX)) == [8] && frames.allSatisfy { $0.width == 1424 })
  #expect(frames.map(\.minY) == [33, 61, 89, 117])
  let world = try desk(3)
  world.apps[one]?.windows[2]?.minimum = CGSize(width: 1500, height: 900)
  try world.settle()
  world.gap = 10
  try world.settle()
  for _ in 0..<10 {
    try world.pass()
    #expect(world.writes.isEmpty)
  }
}

@Test func whatATerminalRoundsUpChangesNoOtherWindow() throws {
  let world = try desk(3)
  // Its grid is 9 by 19 points. It gets up to 14 more than the others, which is half a strip.
  world.open(11, in: two, at: rect(40, 60, 405, 304)) { $0.grid = CGSize(width: 9, height: 19) }
  try focus(11, world)
  #expect(try (1...3).map { world.frame($0) } == cascade(4)[..<3].map { $0 })
  #expect(try world.frame(11)?.origin == cascade(4)[3].origin)
  for _ in 0..<10 {
    try world.pass()
    #expect(world.writes.isEmpty)
  }
}

// MARK: Windows of one app that look alike

/// macOS opens the next window of an app a little further right and down, which can be exactly the next
/// place of the stack.
@Test func aNewWindowOnAnotherPlaceIsNoTabOfTheOneThere() throws {
  for count in [2, 5, 12, 16] {
    let world = try desk(count)
    let id = UInt32(count) + 1
    let place = try #require(world.frame(2))
    world.open(id, in: one, at: place)
    try focus(id, world)
    for _ in 0..<3 { try world.pass() }
    #expect(order(world) == Array(1...id), "\(count)")
    #expect(world.record[one].first { $0.id == id }?.frame == place)
    #expect(world.record[one].first { $0.id == 2 }?.frame == home(2))
    #expect(try world.stop().isEmpty)
    #expect(world.frame(id) == place && (1..<id).allSatisfy { world.frame($0) == home($0) })
  }
}

@Test func aTabTakesThePlaceOfTheOneBefore() throws {
  for count in [3, 12] {
    let world = try desk(count)
    try focus(2, world)
    world.open(90, in: one, at: try #require(world.frame(2)), home: home(2))
    world.close(2, in: one)
    try focus(90, world)
    #expect(order(world) == [1, 90] + Array(3...UInt32(count)))
    #expect(world.writes.isEmpty)
    #expect(try world.stop().isEmpty && world.frame(90) == home(2))
  }
}

@Test func aStackReturnsInItsOrderAfterARestart() throws {
  let world = try desk(12)
  try focus(3, world)
  try world.pass(commands: [.move(.right), .move(.right)])
  try world.settle()
  let before = order(world)
  #expect(before == [1, 2, 4, 5, 3, 6, 7, 8, 9, 10, 11, 12])
  let frames = (1...12).map { world.frame($0) }
  // First with every window back where the user had it, then after a crash with all in the stack.
  try world.restart()
  try world.settle()
  #expect(order(world) == before && (1...12).map { world.frame($0) } == frames)
  let places = world.savedPlaces
  #expect(places.displays.map(\.layout) == ["stacked"])
  world.engine = Automatic(remembering: places)
  world.engine.takeOver(world.record, bundles: world.bundles)
  try world.pass()
  #expect(order(world) == before && world.writes.isEmpty)
  #expect(try world.stop().isEmpty && (1...12).allSatisfy { world.frame($0) == home($0) })
}

// MARK: Commands

@Test func aMoveChangesThePlaceAndThenTheDisplay() throws {
  let displays = [
    Display(id: 1, area: area), Display(id: 2, area: rect(1440, 25, 1440, 815)),
  ]
  let world = try desk(3, displays: displays)
  world.open(11, in: two, at: home(11).offsetBy(dx: 1440, dy: 0))
  try focus(2, world)
  try world.pass(commands: [.move(.left)])
  #expect(order(world) == [2, 1, 3] && Set(world.writes) == [1, 2])
  try world.pass(commands: [.move(.down), .move(.right)])
  #expect(order(world) == [1, 3, 2])
  try world.pass(commands: [.move(.right)])
  #expect(order(world) == [1, 3] && order(world, on: 2) == [11, 2])
  world.check()
  try world.pass(commands: [.sendPrevious])
  #expect(order(world) == [1, 3, 2] && order(world, on: 2) == [11])
}

@Test func whatMeansNothingInAStackIsRefused() throws {
  let world = try desk(3)
  for (command, refusal) in [
    (.larger, .stacked), (.smaller, .stacked), (.balance, .stacked), (.turn, .stacked),
    (.makeMain, .noMain),
  ] as [(Command, CommandQueue.Refusal)] {
    let report = try world.pass(commands: [command])
    #expect(Array(report.outcomes.values) == [.refused(refusal)], "\(command.word)")
    #expect(world.writes.isEmpty)
  }
}

@Test func fullscreenLayoutCoversTheStackAndEnds() throws {
  let world = try desk(3)
  let frames = (1...3).map { world.frame($0) }
  try world.pass(commands: [.fullscreen])
  #expect((1...3).allSatisfy { world.frame($0) == rect(8, 33, 1424, 799) })
  try world.pass(commands: [.focusNext])
  #expect(world.writes.isEmpty && world.raised == [1])
  world.now += .seconds(2)
  try world.pass(commands: [.fullscreen])
  #expect((1...3).map { world.frame($0) } == frames)
}

@Test(arguments: TileLayout.allCases.filter { $0 != .stacked })
func aStackKeepsTheOrderOfTheLayoutBefore(_ layout: TileLayout) throws {
  let world = try desk(4)
  try world.pass(commands: [.layout(layout)])
  world.check()
  try world.settle()
  let before = order(world)
  try world.pass(commands: [.layout(.stacked)])
  #expect(order(world) == before)
  #expect(try before.map { world.frame($0) } == cascade(4))
  try world.settle()
  world.check()
}

@Test func theNamesOfTheStackedLayout() throws {
  #expect(TileLayout.stacked.word == "stacked" && TileLayout(word: "stacked") == .stacked)
  #expect(Command.layout(.stacked).word == "layout-stacked")
  #expect(Command.assignable.contains(.layout(.stacked)))
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let settings = SavedSettings(LayoutSettings(layout: .stacked, layouts: ["a": .stacked]))
  try SettingsFile(directory: folder).save(settings)
  #expect(try SettingsFile(directory: folder).load() == settings)
}

// MARK: Pointer

private func drag(_ id: UInt32, to frame: CGRect, pointer: CGPoint, _ world: World) throws {
  let process = try #require(world.all.first { world.apps[$0]?.windows[id] != nil })
  world.now += .seconds(2)
  world.focus(id, in: process)
  world.apps[process]?.windows[id]?.frame = frame
  (world.pointer, world.heldAt) = (pointer, world.now + ms(450))
  try world.pass()
  world.heldAt = nil
  try world.settle()
  world.check()
}

@Test func aStackHasNoParts() throws {
  let world = try desk(3)
  let frames = (1...3).map { world.frame($0) }
  let size = try #require(world.frame(2)).size
  // In the middle, at every edge and in every corner.
  for pointer in [
    CGPoint(x: 700, y: 400), CGPoint(x: 0, y: 400), CGPoint(x: 1439, y: 400),
    CGPoint(x: 200, y: 25), CGPoint(x: 700, y: 839), CGPoint(x: 0, y: 25),
    CGPoint(x: 1439, y: 839),
  ] {
    let dropped = CGRect(
      origin: CGPoint(x: pointer.x - 300, y: pointer.y + 9), size: size)
    let window = WindowSample(id: 2, frame: dropped)
    #expect(
      world.engine.landing(of: [window], pointer: pointer, displays: world.displays) == frames[1])
    try drag(2, to: dropped, pointer: pointer, world)
    #expect((1...3).map { world.frame($0) } == frames, "\(pointer)")
    #expect(world.engine.arrangement.view(1).tree.vacancies.isEmpty)
  }
  // With its center in the middle of the others, which elsewhere swaps two tiles.
  try drag(
    2, to: frames[1]!.offsetBy(dx: 60, dy: 40), pointer: CGPoint(x: 700, y: 130), world)
  #expect((1...3).map { world.frame($0) } == frames)
  // A size that the user drags does not last either.
  try drag(
    2, to: CGRect(origin: frames[1]!.origin, size: CGSize(width: 900, height: 500)),
    pointer: CGPoint(x: 936, y: 561), world)
  #expect((1...3).map { world.frame($0) } == frames)
  // The middle of the top edge is Fullscreen Layout, as everywhere.
  try drag(
    2, to: CGRect(origin: CGPoint(x: 100, y: 34), size: size), pointer: CGPoint(x: 720, y: 25),
    world)
  #expect(world.engine.arrangement.view(1).isFullscreen)
}

@Test func aWindowDroppedOnAStackJoinsIt() throws {
  let displays = [
    Display(id: 1, area: area), Display(id: 2, area: rect(1440, 25, 1440, 815)),
  ]
  // Its center on the display, or the pointer at an edge of it.
  for pointer in [CGPoint(x: 700, y: 300), CGPoint(x: 0, y: 300)] {
    let world = try desk(3, displays: displays)
    world.settings.layouts["2"] = .columns
    world.open(11, in: two, at: home(11).offsetBy(dx: 1440, dy: 0))
    world.open(12, in: two, at: home(12).offsetBy(dx: 1440, dy: 0))
    try world.settle()
    let size = try #require(world.frame(11)).size
    try drag(
      11, to: CGRect(origin: CGPoint(x: pointer.x - 100, y: 100), size: size), pointer: pointer,
      world)
    #expect(order(world) == [1, 2, 3, 11] && order(world, on: 2) == [12])
    #expect(try world.frame(11) == cascade(4)[3])
  }
}

/// With thin strips what a terminal rounds up counts. The size it then has must be the one that all
/// others get, or it would round up again and again.
@Test func terminalsInADeepStackSettleAtOnce() throws {
  for count in 2...14 {
    for grid in [CGSize(width: 7, height: 15), CGSize(width: 9, height: 19)] {
      let world = World()
      world.displays = [Display(id: 1, area: area)]
      world.layout = .stacked
      for id in 1...UInt32(count) {
        world.open(
          id, in: one, at: rect(CGFloat(id) * 9 + 30, 60, grid.width * 50, grid.height * 20)
        ) {
          $0.grid = grid
        }
      }
      try world.pass()
      #expect(world.writes.count <= 3 * count, "\(count) with \(grid)")
      try world.pass()
      #expect(world.writes.isEmpty, "\(count) with \(grid)")
      world.check()
    }
  }
}

/// What a terminal rounds up at one size says nothing about a smaller one. So a stack asks again when
/// it gets deeper, when the gap changes, and when the layout does.
@Test func aRoundedSizeIsForgottenWhenTheStackChanges() throws {
  let grid = CGSize(width: 9, height: 19)
  func open(_ id: UInt32, _ world: World) throws {
    world.open(id, in: one, at: rect(CGFloat(id) * 9 + 30, 60, 450, 380)) { $0.grid = grid }
    try focus(id, world)
  }
  func expectSteps(_ count: Int, _ world: World, _ label: String) throws {
    let frames = world.engine.plan.map(\.target)
    let usual = try cascade(count, gap: world.gap)
    #expect(frames.count == count)
    // At most what one of them rounds up is missing.
    #expect(frames[0].height - usual[0].height < 19, "\(label), \(count)")
    #expect(frames[0].width - usual[0].width < 9, "\(label), \(count)")
  }
  let world = World()
  world.displays = [Display(id: 1, area: area)]
  world.layout = .stacked
  for id in 1...8 as ClosedRange<UInt32> {
    try open(id, world)
    try expectSteps(Int(id), world, "opened")
  }
  for id in 2...8 as ClosedRange<UInt32> { world.apps[one]?.windows[id]?.exclusion = .minimized }
  try world.settle()
  for id in 2...8 as ClosedRange<UInt32> { world.apps[one]?.windows[id]?.exclusion = nil }
  try world.settle()
  try expectSteps(8, world, "shown again")
  world.gap = 40
  try world.settle()
  try expectSteps(8, world, "gap")
  try world.pass(commands: [.layout(.columns)])
  try world.settle()
  #expect(Set(world.engine.plan.map(\.target.minX)).count == 8, "Columns again")
}
