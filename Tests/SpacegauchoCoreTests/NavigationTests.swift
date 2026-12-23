import CoreGraphics
import SpacegauchoCore
import Testing

private func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
  CGRect(x: x, y: y, width: width, height: height)
}
private func tile(_ slot: Int, _ frame: CGRect, on display: UInt32 = 1) -> Navigation.Tile {
  Navigation.Tile(slot: slot, display: display, frame: frame)
}

/// Displays are the union of their tiles unless given.
private func map(
  _ tiles: [Navigation.Tile], displays: [Display] = [], recency: [Int] = [],
  stacked: Set<UInt32> = []
) -> Navigation {
  var areas: [UInt32: CGRect] = [:]
  for tile in tiles { areas[tile.display] = areas[tile.display]?.union(tile.frame) ?? tile.frame }
  for display in displays { areas[display.id] = display.area }
  return Navigation(
    displays: areas.sorted { $0.key < $1.key }.map { Display(id: $0.key, area: $0.value) },
    tiles: tiles, recency: recency, stacked: stacked)
}

extension Navigation {
  fileprivate func slot(_ from: Int, _ direction: Direction) -> Int? {
    guard case .tile(let slot, _) = destination(from: from, toward: direction) else { return nil }
    return slot
  }
}

// Three displays: tall ones on both sides of a landscape center that starts lower.
private let left = Display(id: 6, area: rect(-1440, -583, 1440, 2530))
private let center = Display(id: 1, area: rect(0, 30, 2560, 1410))
private let right = Display(id: 9, area: rect(2560, -539, 1440, 2530))

@Test func everyTileOfAStackReachesTheColumnBesideIt() {
  let tiles = map([
    tile(1, rect(0, 0, 600, 2560)), tile(2, rect(608, 0, 832, 848)),
    tile(3, rect(608, 856, 832, 848)), tile(4, rect(608, 1712, 832, 848)),
  ])
  for stacked in 2...4 {
    #expect(tiles.slot(stacked, .left) == 1)
    #expect(tiles.slot(stacked, .right) == nil)
  }
  #expect(tiles.slot(2, .down) == 3)
  #expect(tiles.slot(4, .up) == 3)
  #expect(tiles.slot(2, .up) == nil)
  // Without any history the tile level with the center wins.
  #expect(tiles.slot(1, .right) == 3)
}

@Test func aGridMovesOneCellAtATimeAndStopsAtTheEdges() {
  let tiles = map([
    tile(1, rect(0, 0, 1000, 700)), tile(2, rect(1008, 0, 1000, 700)),
    tile(3, rect(0, 708, 1000, 700)), tile(4, rect(1008, 708, 1000, 700)),
  ])
  let expected: [(Int, [Int?])] = [
    (1, [nil, 2, nil, 3]), (2, [1, nil, nil, 4]), (3, [nil, 4, 1, nil]), (4, [3, nil, 2, nil]),
  ]
  for (slot, targets) in expected {
    let found = [Direction.left, .right, .up, .down].map { tiles.slot(slot, $0) }
    #expect(found == targets)
  }
  #expect(tiles.destination(from: 99, toward: .left) == nil)
}

@Test func theMostRecentBorderingTileWins() {  // #525
  let tiles = [
    tile(1, rect(0, 0, 640, 800)), tile(2, rect(640, 0, 640, 200)),
    tile(3, rect(640, 200, 640, 600)),
  ]
  #expect(map(tiles).slot(1, .right) == 3)
  #expect(map(tiles, recency: [1, 2, 3]).slot(1, .right) == 2)
  #expect(map(tiles, recency: [1, 3, 2]).slot(1, .right) == 3)
  #expect(map(tiles, recency: [2]).slot(1, .right) == 2, "focused once beats never")
  #expect(map(tiles, recency: [1]).slot(1, .right) == 3)
}

@Test func recencyNeverReachesPastANearerTile() {
  let tiles = [
    tile(1, rect(0, 0, 640, 800)), tile(2, rect(640, 0, 640, 400)),
    tile(3, rect(640, 400, 320, 400)), tile(4, rect(960, 400, 320, 400)),
  ]
  #expect(map(tiles, recency: [1, 4, 3, 2]).slot(1, .right) == 3)
  #expect(map(tiles, recency: [1, 4, 2, 3]).slot(1, .right) == 2)
  #expect(map(tiles, recency: [4]).slot(1, .right) == map(tiles).slot(1, .right))
  let crossing = map(tiles + [tile(5, rect(1280, 0, 640, 800), on: 6)], recency: [4, 3])
  #expect(crossing.slot(2, .right) == 5)
}

@Test func aShortSharedEdgeBordersButACornerDoesNot() {  // #525
  func pick(_ upper: CGFloat) -> Int? {
    map(
      [
        tile(1, rect(2560, -539, 720, 700)), tile(2, rect(2560, 161, 720, 1830)),
        tile(3, rect(3280, -539, 720, upper)),
        tile(4, rect(3280, -539 + upper, 720, 2530 - upper)),
      ], recency: [2, 3, 4]
    ).slot(2, .right)
  }
  #expect(pick(706) == 3)
  #expect(pick(712) == 3)
  #expect(pick(701) == 4)
  #expect(pick(690) == 4)
}

@Test func aWindowShorterThanItsTileDoesNotBorderAcrossTheGap() {  // #648
  var tiles = [
    tile(1, rect(2560, -539, 720, 700)), tile(2, rect(2560, 161, 720, 1830)),
    tile(3, rect(3280, -539, 720, 766)), tile(4, rect(3280, 227, 720, 1764)),
  ]
  #expect(map(tiles, recency: [3, 4]).slot(2, .right) == 3)
  tiles[2].window = rect(3280, -539, 720, 600)
  #expect(map(tiles, recency: [3, 4]).slot(2, .right) == 4)
  // One that is only narrower keeps the place of its tile.
  var narrow = [
    tile(1, rect(0, 0, 700, 500)), tile(2, rect(0, 500, 700, 500)),
    tile(3, rect(700, 0, 700, 1000)),
  ]
  narrow[0].window = rect(0, 0, 500, 500)
  #expect(map(narrow, recency: [1, 2]).slot(3, .left) == 1)
}

@Test func aTallSideDisplayNeverSkipsTheMiddleOne() {  // #356
  var tiles = (0..<5).map { row in
    tile(60 + row, rect(-1440, -583 + CGFloat(row) * 506, 1440, 506), on: 6)
  }
  tiles += [
    tile(10, rect(0, 30, 1280, 1410)), tile(11, rect(1280, 30, 1280, 1410)),
    tile(90, rect(2560, -539, 1440, 2530), on: 9),
  ]
  let all = map(tiles, displays: [left, center, right])
  for row in 60...64 { #expect(all.slot(row, .right) == 10) }
  #expect(all.slot(11, .right) == 90)
  #expect(all.slot(10, .left) == 62)
  #expect(all.slot(90, .left) == 11)
}

@Test func displaysAreChosenByTheirAreaNotTheirTiles() {  // #396
  // Below and overlapping both displays. The nearer one's tile is narrow and off to the side.
  let displays = [
    Display(id: 1, area: rect(0, 30, 2560, 1410)),
    Display(id: 6, area: rect(1050, 2450, 1440, 1400)),
    Display(id: 9, area: rect(2100, 1470, 1440, 950)),
  ]
  let tiles = map(
    [
      tile(10, rect(880, 30, 800, 1410)), tile(60, rect(1050, 2450, 1440, 1400), on: 6),
      tile(90, rect(2700, 1470, 800, 950), on: 9),
    ], displays: displays)
  #expect(tiles.slot(10, .down) == 90)
}

@Test func aTileBesideWinsOverOneThatAlmostMissesTheRow() {
  let tiles = map([
    tile(1, rect(0, 400, 500, 400)), tile(2, rect(500, 0, 500, 405)),
    tile(3, rect(560, 405, 440, 395)),
  ])
  #expect(tiles.slot(1, .right) == 3)
}

@Test func anOffsetBetweenDisplaysIsNotADirection() {
  let tiles = map([tile(1, rect(0, 30, 500, 500)), tile(2, rect(2560, 0, 500, 500), on: 6)])
  #expect(tiles.slot(1, .right) == 2)
  #expect(tiles.slot(1, .up) == nil)
  #expect(tiles.slot(2, .left) == 1)
  #expect(tiles.slot(2, .down) == nil)
}

@Test func anEmptyDisplayIsADestination() {  // #119, #355
  let tiles = map([tile(60, left.area, on: 6), tile(90, right.area, on: 9)], displays: [center])
  #expect(tiles.destination(from: 60, toward: .right) == .emptyDisplay(1))
  #expect(tiles.landing(from: 60, toward: .right) == Navigation.Landing(display: 1, beside: nil))
  // From the empty display itself each direction reaches the display on that side.
  #expect(
    tiles.destination(from: center.area, on: 1, toward: .right) == .tile(90, display: 9))
  #expect(tiles.destination(from: center.area, on: 1, toward: .left) == .tile(60, display: 6))
}

@Test func aMoveLandsBesideTheClosestTile() {
  let tiles = map(
    [
      tile(1, rect(-1440, -583, 1440, 1265), on: 6), tile(2, rect(-1440, 682, 1440, 1265), on: 6),
      tile(10, rect(0, 30, 1280, 705)), tile(11, rect(0, 735, 1280, 705)),
      tile(12, rect(1280, 30, 1280, 1410)),
    ], displays: [left, center, right])
  #expect(tiles.landing(from: 1, toward: .right) == Navigation.Landing(display: 1, beside: 10))
  #expect(tiles.landing(from: 2, toward: .right) == Navigation.Landing(display: 1, beside: 11))
  // Tiles still ahead on the same display do not matter once the caller asks to cross.
  #expect(tiles.landing(from: 10, toward: .right) == Navigation.Landing(display: 9, beside: nil))
  #expect(tiles.landing(from: 1, toward: .left) == nil)
  #expect(tiles.landing(from: 77, toward: .left) == nil)
}

@Test func aFullscreenStackIsSteppedThroughBeforeLeavingTheDisplay() {
  let frame = rect(0, 0, 1000, 800)
  let tiles = map(
    [tile(1, frame), tile(2, frame), tile(3, frame), tile(4, rect(1000, 0, 1000, 800), on: 2)],
    recency: [4, 2, 3], stacked: [1])
  #expect(tiles.slot(2, .left) == 1)
  #expect(tiles.slot(1, .up) == nil)
  #expect(tiles.slot(1, .right) == 2)
  #expect(tiles.slot(2, .down) == 3)
  #expect(tiles.slot(3, .right) == 4)
  // Entering the stack returns to the window on top of it.
  #expect(tiles.slot(4, .left) == 2)
}

@Test func focusReturnsFromAFloatOntoTheTiles() {
  let tiles = map([tile(1, rect(0, 0, 1000, 800)), tile(2, rect(1008, 0, 1000, 800))])
  func rescued(_ frame: CGRect, _ direction: Direction) -> Int? {
    guard case .tile(let slot, _) = tiles.destination(from: frame, toward: direction) else {
      return nil
    }
    return slot
  }
  let dialog = rect(1200, 200, 400, 300)
  #expect(rescued(dialog, .left) == 1)
  let panel = rect(700, 300, 600, 200)
  #expect(rescued(panel, .left) == 1)
  #expect(rescued(panel, .right) == 2)
  #expect(rescued(dialog, .right) == 2)
  let far = rect(1700, 200, 300, 300)
  #expect(rescued(far, .right) == 2, "nothing lies that way, so the nearest tile takes focus")
  #expect(map([]).destination(from: dialog, toward: .left) == nil)
  // A float on a tall display goes to the neighbor, not to the far side.
  let three = map(
    [tile(10, center.area), tile(90, right.area, on: 9)], displays: [left])
  #expect(
    three.destination(from: rect(-1400, 1700, 300, 200), on: 6, toward: .right)
      == .tile(10, display: 1))
}
