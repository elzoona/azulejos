import CoreGraphics
import Foundation
import Testing

@testable import AzulejosCore

// Issue numbers refer to the reported cases of the Rust app. Expected frames are independent.

private func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
  CGRect(x: x, y: y, width: width, height: height)
}
private func room(_ area: CGRect, inner: CGFloat = 0, edges: CGFloat = 0) throws -> Room {
  try #require(Room(area: area, gaps: Gaps(inner: inner, edges: edges)))
}
private let landscape = rect(0, 0, 1280, 800)
private let portrait = rect(0, 0, 1080, 1920)

/// Open slots one at a time, each beside the one before it.
private func opened(
  _ count: Int, _ layout: TileLayout = .dwindle, in room: Room
) -> LayoutTree {
  var tree = LayoutTree()
  for slot in 1...count { tree.insert(slot, beside: slot - 1, layout: layout, in: room) }
  return tree
}

extension LayoutTree {
  fileprivate func shows(_ expected: [Int: CGRect], in room: Room) -> Bool {
    let frames = frames(in: room)
    return frames.count == expected.count
      && frames.allSatisfy { expected[$0.slot] == $0.frame }
  }
  fileprivate func frame(_ slot: Int, in room: Room) -> CGRect? {
    frames(in: room).first { $0.slot == slot }?.frame
  }
}

// MARK: Insertion

@Test func dwindleSplitsTheLongerSideOfTheFocusedTile() throws {
  let wide = try room(landscape)
  #expect(opened(1, in: wide).shows([1: landscape], in: wide))
  #expect(
    opened(4, in: wide).shows(
      [
        1: rect(0, 0, 640, 800), 2: rect(640, 0, 640, 400), 3: rect(640, 400, 320, 400),
        4: rect(960, 400, 320, 400),
      ], in: wide))
  // A portrait display starts with rows (#208).
  let tall = try room(portrait)
  #expect(
    opened(4, in: tall).shows(
      [
        1: rect(0, 0, 1080, 960), 2: rect(0, 960, 540, 960), 3: rect(540, 960, 540, 480),
        4: rect(540, 1440, 540, 480),
      ], in: tall))
}

@Test func dwindleSplitsTheLastTileWithoutAKnownFocus() throws {
  let area = try room(landscape)
  var tree = opened(2, in: area)
  check(tree.sync([1, 2, 3], beside: 99, layout: .dwindle, in: area))
  #expect(tree.slots == [1, 2, 3])
  #expect(tree.frame(3, in: area) == rect(640, 400, 640, 400))
  check(!tree.sync([3, 2, 1], beside: 1, layout: .dwindle, in: area))
}

@Test func dwindleSplitsTheFrameShownInsteadOfTheOneRequested() throws {  // #410
  let area = try room(rect(0, 30, 2560, 1410))
  let requested = opened(2, in: area)
  let shown = requested.fitted(to: [1: CGSize(width: 1600, height: 0)], in: area)
  #expect(shown.frame(1, in: area)?.width == 1600)

  var plain = requested
  plain.insert(3, beside: 1, layout: .dwindle, in: area)
  #expect(plain.frame(3, in: area) == rect(0, 735, 1280, 705))
  var fitted = requested
  fitted.insert(3, beside: 1, layout: .dwindle, in: area, shown: shown)
  #expect(fitted.frame(3, in: area) == rect(640, 30, 640, 1410))
}

@Test func dwindleIgnoresAStaleFitWhenATileLeavesInTheSameChange() throws {  // #599
  let area = try room(rect(0, 30, 2560, 1410))
  var tree = opened(2, in: area)
  let shown = tree.fitted(to: [1: CGSize(width: 1800, height: 0)], in: area)
  let narrow = try #require(shown.frame(2, in: area))
  #expect(narrow.width < narrow.height)
  tree.sync([2, 3], beside: 2, layout: .dwindle, in: area, shown: shown)
  #expect(tree.shows([2: rect(0, 30, 1280, 1410), 3: rect(1280, 30, 1280, 1410)], in: area))
}

@Test func columnsAndRowsInsertBesideTheFocusedTileAsEqualSiblings() throws {
  let area = try room(rect(0, 0, 1200, 900))
  for (layout, axis) in [(TileLayout.columns, Axis.columns), (.rows, .rows)] {
    var tree = opened(2, layout, in: area)
    tree.insert(3, beside: 1, layout: layout, in: area)
    #expect(tree.axis == axis)
    #expect(tree.slots == [1, 3, 2])
    let sizes = Set(
      tree.frames(in: area).map { axis == .columns ? $0.frame.width : $0.frame.height })
    #expect(sizes == [axis == .columns ? 400 : 300])
  }
  // The focused tile may sit in a nested split. The new one joins it there.
  var nested = opened(3, .columns, in: area)
  check(nested.nest(1, beside: 2, toward: .up))
  nested.insert(4, beside: 1, layout: .columns, in: area)
  #expect(nested.slots == [1, 4, 2, 3])
  #expect(nested.frame(4, in: area) == rect(0, 300, 600, 300))
}

@Test func tilesThatArriveTogetherFollowEachOther() throws {
  let area = try room(rect(0, 0, 1200, 900))
  for layout in TileLayout.allCases {
    var tree = opened(2, layout, in: area)
    tree.sync([1, 2, 3, 4], beside: 1, layout: layout, in: area)
    // The first one is the main tile there, and the others follow the stack. In the Stacked layout
    // new ones are always last.
    #expect(tree.slots == ([.main, .stacked].contains(layout) ? [1, 2, 3, 4] : [1, 3, 4, 2]))
  }
}

@Test func aNewSiblingUsesTheWeightScaleOfAResizedSplit() throws {
  let area = try room(rect(0, 0, 1000, 800))
  var tree = opened(3, .columns, in: area)
  check(tree.resize(1, by: 50, in: area))
  tree.insert(4, beside: 3, layout: .columns, in: area)
  #expect(tree.frame(4, in: area)?.width == 250)
  for direction in [Direction.left, .right] {
    var moved = tree
    check(moved.nest(4, beside: 2, toward: direction))
    #expect(moved.frames(in: area).allSatisfy { $0.frame.width >= 200 })
  }
}

@Test func columnsReplacesTheDirectionDwindleGaveALoneTile() throws {
  let tall = try room(portrait)
  var tree = opened(1, in: tall)
  tree.insert(2, beside: 1, layout: .columns, in: tall)
  #expect(tree.shows([1: rect(0, 0, 540, 1920), 2: rect(540, 0, 540, 1920)], in: tall))
}

// MARK: Removal

@Test func removalGivesSpaceToSiblingsAndTurnsAutomaticSplits() throws {
  let wide = try room(landscape)
  var four = opened(4, in: wide)
  check(four.remove([1], layout: .dwindle, in: wide))
  #expect(
    four.shows(
      [2: rect(0, 0, 640, 800), 3: rect(640, 0, 640, 400), 4: rect(640, 400, 640, 400)], in: wide))

  let tall = try room(portrait)
  var three = opened(3, in: tall)
  three.remove([1], layout: .dwindle, in: tall)
  #expect(three.shows([2: rect(0, 0, 1080, 960), 3: rect(0, 960, 1080, 960)], in: tall))
  three.remove([2, 3], layout: .dwindle, in: tall)
  #expect(three.isEmpty)
  #expect(three.frames(in: tall).isEmpty)
  check(!three.remove([2], layout: .dwindle, in: tall))
}

@Test func columnsNeverTurnsASplitWhenATileLeaves() throws {
  let area = try room(landscape)
  var tree = opened(3, in: area)
  tree.remove([1], layout: .columns, in: area)
  #expect(tree.shows([2: rect(0, 0, 1280, 400), 3: rect(0, 400, 1280, 400)], in: area))
}

@Test func turningKeepsOrderWeightsAndSplitsThatDidNotGrow() throws {
  let area = try room(landscape)
  var tree = opened(3, in: area)
  check(tree.resize(2, to: rect(640, 0, 640, 600), in: area))
  tree.remove([1], layout: .dwindle, in: area)
  #expect(tree.shows([2: rect(0, 0, 960, 800), 3: rect(960, 0, 320, 800)], in: area))

  // (1 / 3) | (2 / 4). On a wider display 1 / 3 could turn, but 4 leaving does not resize it.
  var pairs = opened(2, in: area)
  pairs.insert(3, beside: 1, layout: .dwindle, in: area)
  pairs.insert(4, beside: 2, layout: .dwindle, in: area)
  let wider = try room(rect(0, 0, 2400, 800))
  pairs.remove([4], layout: .dwindle, in: wider)
  #expect(
    pairs.shows(
      [1: rect(0, 0, 1200, 400), 3: rect(0, 400, 1200, 400), 2: rect(1200, 0, 1200, 800)],
      in: wider))
}

@Test func splitsTheUserMadeNeverTurn() throws {
  let area = try room(landscape)
  var flipped = opened(2, in: area)
  flipped.toggleAxis()
  flipped.insert(3, beside: 2, layout: .dwindle, in: area)
  flipped.remove([3], layout: .dwindle, in: area)
  #expect(flipped.shows([1: rect(0, 0, 1280, 400), 2: rect(0, 400, 1280, 400)], in: area))

  var nested = opened(3, .columns, in: area)
  check(nested.nest(3, beside: 2, toward: .down))
  nested.remove([1], layout: .dwindle, in: area)
  #expect(nested.shows([2: rect(0, 0, 1280, 400), 3: rect(0, 400, 1280, 400)], in: area))

  // Placing a tile in an automatic split along its direction confirms that direction.
  var confirmed = opened(3, in: area)
  confirmed.insert(4, beside: 3, layout: .rows, in: area)
  check(confirmed.nest(4, beside: 2, toward: .up))
  confirmed.remove([1], layout: .dwindle, in: area)
  #expect(confirmed.axis == .rows)
  #expect(confirmed.slots == [4, 2, 3])
}

@Test func aFlippedRootKeepsItsDirectionWithOneTileLeft() throws {  // #507
  let tall = try room(portrait)
  var tree = opened(2, in: tall)
  #expect(tree.axis == .rows)
  tree.toggleAxis()
  tree.remove([2], layout: .dwindle, in: tall)
  tree.insert(3, beside: 1, layout: .dwindle, in: tall)
  #expect(tree.shows([1: rect(0, 0, 540, 1920), 3: rect(540, 0, 540, 1920)], in: tall))
}

@Test func anEmptiedColumnsLayoutKeepsItsFlippedAxis() throws {  // #402
  let area = try room(landscape)
  var tree = opened(1, .columns, in: area)
  tree.toggleAxis()
  tree.remove([1], layout: .columns, in: area)
  tree = try JSONDecoder().decode(LayoutTree.self, from: JSONEncoder().encode(tree))
  tree.sync([2, 3], beside: nil, layout: .columns, in: area)
  #expect(tree.shows([2: rect(0, 0, 1280, 400), 3: rect(0, 400, 1280, 400)], in: area))
}

@Test func columnsKeepsItsRootAroundAStackLeftAlone() throws {
  let area = try room(rect(0, 0, 2560, 1410))
  var tree = opened(3, .columns, in: area)
  check(tree.nest(2, beside: 1, toward: .down))
  tree.remove([3], layout: .columns, in: area)
  #expect(tree.axis == .rows, "the axis reported is the one on screen")
  var joined = tree
  joined.insert(4, beside: nil, layout: .columns, in: area)
  #expect(joined.frame(4, in: area) == rect(1280, 0, 1280, 1410))
  // Toggling flips what the user sees, not the hidden root.
  tree.toggleAxis()
  #expect(tree.shows([1: rect(0, 0, 1280, 1410), 2: rect(1280, 0, 1280, 1410)], in: area))
}

/// 1 is 500 wide beside 2 over 3, which the user stacked. Then 3 closes. The region of 2 is wider
/// than tall, so a new Dwindle split would be columns.
private func stackAfterClose(in area: Room) throws -> LayoutTree {
  var tree = LayoutTree(slots: [1, 2, 3], axis: .columns)
  check(tree.nest(3, beside: 2, toward: .down))
  check(tree.resize(1, axis: .columns, to: 500, in: area))
  tree.remove([3], layout: .dwindle, in: area)
  #expect(tree.shows([1: rect(0, 0, 500, 1410), 2: rect(500, 0, 2060, 1410)], in: area))
  return tree
}

@Test func aLoneTileKeepsTheDirectionOfTheSplitTheUserMade() throws {  // #611
  let area = try room(rect(0, 0, 2560, 1410))
  let tree = try stackAfterClose(in: area)
  var joined = tree
  joined.insert(4, beside: 2, layout: .dwindle, in: area)
  #expect(
    joined.shows(
      [1: rect(0, 0, 500, 1410), 2: rect(500, 0, 2060, 705), 4: rect(500, 705, 2060, 705)],
      in: area))
  // Columns does not keep it. The new tile joins the outer split.
  var columns = tree
  columns.insert(4, beside: 2, layout: .columns, in: area)
  #expect(columns.frames(in: area).allSatisfy { $0.frame.height == 1410 })
  // A direction chosen now replaces the kept one instead of nesting inside it.
  var nested = joined
  nested.remove([4], layout: .dwindle, in: area)
  nested.insert(5, beside: 1, layout: .dwindle, in: area)
  check(nested.nest(5, beside: 2, toward: .right))
  #expect(nested.frame(5, in: area)?.height == 1410)
}

@Test func aLoneTileStillResizesAgainstItsNeighbor() throws {  // #611
  let area = try room(rect(0, 0, 2560, 1410))
  var tree = try stackAfterClose(in: area)
  check(tree.resize(2, by: 100, in: area))
  #expect(tree.shows([1: rect(0, 0, 400, 1410), 2: rect(400, 0, 2160, 1410)], in: area))
  check(tree.balance(2, in: area))
  #expect(tree.frame(2, in: area) == rect(1280, 0, 1280, 1410))
  check(tree.resize(2, to: rect(600, 0, 1960, 1410), in: area))
  #expect(tree.shows([1: rect(0, 0, 600, 1410), 2: rect(600, 0, 1960, 1410)], in: area))

  var other = try stackAfterClose(in: area)
  other.insert(4, beside: 1, layout: .dwindle, in: area)
  check(other.resize(2, by: -100, in: area))
  #expect(other.frame(2, in: area) == rect(600, 0, 1960, 1410))
  #expect(other.frame(1, in: area)?.width == 600)
  #expect(other.frame(4, in: area)?.width == 600)
}

// MARK: Edits

@Test func swapAndReplaceKeepEveryFrameInPlace() throws {
  let area = try room(landscape)
  var tree = opened(4, in: area)
  check(tree.resize(1, by: 100, in: area))
  let before = tree.frames(in: area).map(\.frame)
  check(tree.swap(1, 4))
  #expect(tree.slots == [4, 2, 3, 1])
  check(tree.replace(2, with: 9))
  #expect(tree.slots == [4, 9, 3, 1])
  #expect(tree.frames(in: area).map(\.frame) == before)
  let settled = tree
  check(!tree.swap(1, 1))
  check(!tree.swap(1, 77))
  check(!tree.replace(77, with: 5))
  check(!tree.replace(1, with: 3))
  #expect(tree == settled)
}

@Test func dockingPutsATileAcrossTheRest() throws {
  let area = try room(rect(0, 0, 1200, 800))
  var tree = opened(3, .columns, in: area)
  check(tree.dock(2, toward: .up))
  #expect(
    tree.shows(
      [2: rect(0, 0, 1200, 400), 1: rect(0, 400, 600, 400), 3: rect(600, 400, 600, 400)], in: area))
  var alone = opened(1, in: area)
  check(!alone.dock(1, toward: .left))
}

@Test func nestingSplitsTheTargetOrJoinsItsSplit() throws {
  let area = try room(rect(0, 0, 1000, 800))
  var tree = opened(3, .columns, in: area)
  check(tree.nest(1, beside: 2, toward: .up))
  #expect(
    tree.shows(
      [1: rect(0, 0, 500, 400), 2: rect(0, 400, 500, 400), 3: rect(500, 0, 500, 800)], in: area))
  check(tree.nest(1, beside: 3, toward: .right))
  #expect(tree.slots == [2, 3, 1])
  check(!tree.nest(1, beside: 1, toward: .up))
  check(!tree.nest(1, beside: 9, toward: .up))
  check(!tree.nest(9, beside: 1, toward: .up))
}

// MARK: Sizes

@Test func resizeByPointsUsesTheSplitHoldingTheTile() throws {
  let area = try room(rect(0, 0, 1000, 800))
  var tree = opened(3, .columns, in: area)
  check(tree.nest(1, beside: 2, toward: .up))
  check(tree.resize(1, by: 50, in: area))
  #expect(tree.frame(1, in: area) == rect(0, 0, 500, 450))
  #expect(tree.frame(2, in: area) == rect(0, 450, 500, 350))
  #expect(tree.frame(3, in: area)?.width == 500)
  // The last tile takes from the one before it.
  check(tree.resize(2, by: 100, in: area))
  #expect(tree.frame(1, in: area)?.height == 350)
  check(tree.balance(1, in: area))
  #expect(tree.frame(1, in: area)?.height == 400)
  check(!tree.balance(1, in: area))
}

@Test func resizeStopsWhereEveryTileKeepsItsLeastSize() throws {
  let area = try room(rect(0, 0, 1000, 800))
  var tree = opened(3, .columns, in: area)
  check(tree.dock(2, toward: .right))
  check(tree.resize(2, by: .max, in: area))
  #expect(tree.frames(in: area).map(\.frame.width) == [50, 50, 900])
  check(!tree.resize(2, by: 50, in: area))
  check(tree.resize(2, by: .min, in: area))
  #expect(tree.frame(2, in: area)?.width == 50)
  // Too small for both, so nothing changes.
  let tiny = try room(rect(0, 0, 80, 100))
  check(!tree.resize(2, to: rect(0, 0, 60, 100), in: tiny))
}

@Test func resizeToAnExtentKeepsTheOthersInProportion() throws {
  let area = try room(rect(0, 0, 1000, 800))
  var tree = opened(3, .columns, in: area)
  check(tree.resize(2, by: 100, in: area))
  check(tree.resize(1, axis: .columns, to: 600, in: area))
  // 2 and 3 were 433 and 234 wide. They give up 267 in proportion to what each can spare.
  #expect(tree.frames(in: area).map(\.frame.width) == [600, 252, 148])
  check(!tree.resize(1, axis: .columns, to: 600, in: area))
  check(!tree.resize(1, axis: .rows, to: 300, in: area))
  check(tree.resize(1, axis: .columns, to: 200, in: area))
  #expect(tree.frames(in: area).map(\.frame.width) == [200, 504, 296])
}

@Test func resizeToAnExtentUsesTheNearestSplitOnThatAxis() throws {
  let area = try room(rect(0, 0, 1000, 800))
  var tree = opened(3, .columns, in: area)
  check(tree.nest(1, beside: 2, toward: .up))
  check(tree.resize(1, axis: .columns, to: 700, in: area))
  check(tree.resize(2, axis: .rows, to: 300, in: area))
  #expect(
    tree.shows(
      [1: rect(0, 0, 700, 500), 2: rect(0, 500, 700, 300), 3: rect(700, 0, 300, 800)], in: area))
}

@Test func anExactExtentIsThatOfTheWindowWithGaps() throws {  // #407
  for gap in [0, 10, 48] as [CGFloat] {
    let area = try room(rect(-1440, -583, 1440, 2530), inner: gap)
    for points in [1, 750, 16384] {
      var tree = opened(2, .columns, in: area)
      check(tree.resize(1, axis: .columns, to: points, in: area))
      let focused = min(max(CGFloat(points), 50), 1440 - gap - 50)
      #expect(tree.frame(1, in: area)?.width == focused)
      #expect(tree.frame(2, in: area)?.width == 1440 - gap - focused)
    }
  }
}

@Test func pointerResizeMovesOneBoundaryOnEachAxis() throws {
  for gap in [0, 9] as [CGFloat] {
    let area = try room(rect(-300, 25, 1200, 800), inner: gap, edges: 11)
    var tree = opened(3, .columns, in: area)
    check(tree.nest(1, beside: 2, toward: .up))
    var corner = try #require(tree.frame(1, in: area))
    corner.size.width += 100
    corner.size.height += 60
    check(tree.resize(1, to: corner, in: area))
    #expect(tree.frame(1, in: area) == corner)
    #expect(tree.frame(2, in: area)?.minY == corner.maxY + gap)
    #expect(tree.frame(3, in: area)?.minX == corner.maxX + gap)
  }
}

@Test func pointerResizeIgnoresNoiseAndUnreadableFrames() throws {
  let area = try room(rect(0, 0, 1000, 800))
  var tree = opened(2, .columns, in: area)
  let before = tree
  check(!tree.resize(1, to: rect(0, 0, 502, 800), in: area))
  check(!tree.resize(1, to: rect(0, 0, .nan, 800), in: area))
  check(!tree.resize(1, to: .null, in: area))
  check(!tree.resize(1, to: .infinite, in: area))
  check(!tree.resize(7, to: rect(0, 0, 700, 800), in: area))
  #expect(tree == before)
  check(tree.resize(1, to: rect(0, 0, 503, 800), in: area))
}

@Test func editsRespectKnownMinimums() throws {  // #408, #409
  let area = try room(rect(0, 0, 1000, 800), inner: 10)
  let minimums = [2: CGSize(width: 400, height: 0)]
  for edit in 0..<4 {
    var tree = opened(2, .columns, in: area)
    switch edit {
    case 0: check(tree.resize(1, by: 900, in: area, minimums: minimums))
    case 1: check(tree.resize(1, axis: .columns, to: 900, in: area, minimums: minimums))
    case 2: check(tree.resize(1, to: rect(0, 0, 900, 800), in: area, minimums: minimums))
    default:
      check(tree.resize(1, by: 400, in: area))
      check(!tree.resize(1, by: 0, in: area))
      check(tree.balance(1, in: area, minimums: [2: CGSize(width: 590, height: 0)]))
      #expect(tree.frames(in: area).map(\.frame.width) == [400, 590])
      continue
    }
    #expect(tree.frames(in: area).map(\.frame.width) == [590, 400])
  }
}

// Found by the random test: scaling the inner split along took 1 below its minimum.
@Test func resizingAnOuterSplitKeepsMinimumsInsideIt() throws {
  let area = try room(rect(0, 0, 1000, 800))
  let minimums = [1: CGSize(width: 400, height: 0)]
  var tree = opened(3, .columns, in: area)
  check(tree.dock(3, toward: .right))
  tree = tree.fitted(to: minimums, in: area)
  #expect(tree.frames(in: area).map(\.frame.width) == [400, 100, 500])
  check(tree.resize(3, by: 40, in: area, minimums: minimums))
  #expect(tree.frames(in: area).map(\.frame.width) == [400, 60, 540])
}

// MARK: Minimum sizes

@Test func aMinimumIsTakenFromTilesWithRoomToSpare() throws {  // #413, #492
  let area = try room(rect(0, 0, 1000, 800))
  let tree = opened(3, .columns, in: area)
  func widths(_ minimums: [Int: CGFloat], of tree: LayoutTree) -> [CGFloat] {
    tree.fitted(to: minimums.mapValues { CGSize(width: $0, height: 0) }, in: area)
      .frames(in: area).map(\.frame.width)
  }
  #expect(widths([1: 450, 2: 400], of: tree) == [450, 400, 150])
  var uneven = tree
  check(uneven.resize(1, axis: .columns, to: 350, in: area))
  check(uneven.resize(2, to: rect(350, 0, 450, 800), in: area))
  #expect(uneven.frames(in: area).map(\.frame.width) == [350, 450, 200])
  #expect(widths([1: 500, 2: 400], of: uneven) == [500, 412, 88])
  #expect(tree.fitted(to: [:], in: area) == tree)
}

@Test func whatAWindowCannotFillGoesToTheOthers() throws {
  let area = try room(rect(0, 0, 1200, 800))
  func limited(
    _ tree: LayoutTree, _ widths: [Int: CGFloat], minimums: [Int: CGFloat] = [:]
  ) -> [CGFloat] {
    func sizes(_ widths: [Int: CGFloat], _ height: CGFloat) -> [Int: CGSize] {
      widths.mapValues { CGSize(width: $0, height: height) }
    }
    return tree.fitted(to: sizes(minimums, 0), maximums: sizes(widths, .infinity), in: area)
      .frames(in: area).map(\.frame.width)
  }
  let row = opened(3, .columns, in: area)
  #expect(limited(row, [2: 200]) == [500, 200, 500])
  // The first one that takes something can reach its own limit.
  #expect(limited(row, [1: 450, 2: 200]) == [450, 200, 550])
  #expect(limited(row, [1: 300, 2: 300, 3: 300]) == [400, 400, 400], "Nobody can use the rest")
  #expect(limited(row, [1: 300, 2: 300, 3: 420]) == [390, 390, 420])
  #expect(limited(row, [2: 200], minimums: [2: 300]) == [450, 300, 450], "A minimum counts more")
  // Tiles above each other have one width, that of the one with the least.
  var nested = opened(3, .columns, in: area)
  check(nested.nest(3, beside: 2, toward: .down))
  #expect(limited(nested, [2: 200]) == [1000, 200, 200])
  #expect(limited(nested, [2: 200], minimums: [3: 350]) == [850, 350, 350])
  #expect(limited(nested, [2: 200, 3: 300]) == [1000, 200, 200])
}

@Test func balanceSharesWhatMinimumsLeave() throws {
  let area = try room(rect(0, 0, 1000, 800))
  var tree = opened(3, .columns, in: area)
  let minimums = [1: CGSize(width: 600, height: 0), 2: CGSize(width: 250, height: 0)]
  check(tree.balance(3, in: area, minimums: minimums))
  #expect(tree.frames(in: area).map(\.frame.width) == [600, 250, 150])
}

@Test func aFitReachesNestedSplitsAndLeavesImpossibleOnesAlone() throws {
  let area = try room(rect(0, 0, 1000, 800))
  var tree = opened(3, .columns, in: area)
  check(tree.nest(3, beside: 2, toward: .down))
  let fitted = tree.fitted(to: [3: CGSize(width: 700, height: 500)], in: area)
  #expect(
    fitted.shows(
      [1: rect(0, 0, 300, 800), 2: rect(300, 0, 700, 300), 3: rect(300, 300, 700, 500)], in: area))
  #expect(fitted.hasSameShape(as: tree))
  let wide = [1, 2].reduce(into: [Int: CGSize]()) { $0[$1] = CGSize(width: 600, height: 450) }
  let pair = opened(2, .columns, in: area)
  #expect(pair.fitted(to: wide, in: area) == pair)
}

@Test func neighborsThatCannotFitSideBySideAreStacked() throws {
  let area = try room(rect(0, 32, 1728, 1085))
  let tree = opened(3, .columns, in: area)
  let minimums = [
    1: CGSize(width: 660, height: 0), 2: CGSize(width: 300, height: 0),
    3: CGSize(width: 800, height: 0),
  ]
  let fitted = tree.fitted(to: minimums, in: area)
  #expect(!fitted.hasSameShape(as: tree))
  let frames = fitted.frames(in: area).map(\.frame)
  #expect(frames[0].origin == CGPoint(x: 0, y: 32) && frames[0].height == 1085)
  #expect(frames[1].minX == frames[0].maxX && frames[2].minX == frames[0].maxX)
  #expect(frames[1].maxY == frames[2].minY && frames[2].maxY == 1117)
  for (frame, slot) in zip(frames, 1...3) { #expect(frame.width >= minimums[slot]!.width) }
}

@Test func aMinimumIsCappedAtTheUsableArea() throws {
  let area = try room(rect(0, 0, 1000, 800), inner: 10, edges: 20)
  let pair = LayoutTree(slots: [1, 2], axis: .rows)
  let fitted = pair.fitted(to: [1: CGSize(width: 1000, height: 500)], in: area)
  #expect(fitted.frame(1, in: area) == rect(20, 20, 960, 500))
  // Capped, a window that wants the whole width can have it above its neighbor.
  let row = LayoutTree(slots: [1, 2], axis: .columns)
  let stacked = row.fitted(to: [1: CGSize(width: 5000, height: 0)], in: area)
  #expect(stacked.frame(1, in: area) == rect(20, 20, 960, 375))
  let odd = pair.fitted(
    to: [
      1: CGSize(width: CGFloat.nan, height: -1e300), 2: CGSize(width: 0, height: CGFloat.infinity),
    ],
    in: area)
  #expect(odd == pair, "an unreadable size is not a minimum")
}

// MARK: Frames

@Test func gapsSeparateNeighborsAndPadEachEdge() throws {
  let area = try #require(
    Room(
      area: rect(-1440, -583, 1440, 900),
      gaps: Gaps(inner: 7, top: 10, left: 20, bottom: 30, right: 40)))
  #expect(area.bounds == rect(-1420, -573, 1380, 860))
  let frames = opened(3, in: area).frames(in: area).map(\.frame)
  #expect(frames[0].origin == area.bounds.origin)
  #expect(frames[1].minX == frames[0].maxX + 7)
  #expect(frames[2].minY == frames[1].maxY + 7)
  #expect(frames[2].maxX == area.bounds.maxX && frames[2].maxY == area.bounds.maxY)
}

@Test func aFractionalAreaIsTiledInWholePointsInsideIt() throws {
  let area = try room(rect(-1512.5, 24.5, 1512.5, 957.25), inner: 5)
  #expect(area.bounds == rect(-1512, 25, 1512, 956))
  for tile in opened(5, in: area).frames(in: area) {
    #expect(tile.frame == tile.frame.integral)
    #expect(area.bounds.contains(tile.frame))
  }
}

@Test func edgeGapsGiveWayOnASmallDisplay() throws {
  let gaps = Gaps(inner: 0, top: 0, left: 100, bottom: 0, right: 50)
  #expect(Room(area: rect(0, 0, 350, 200), gaps: gaps)?.bounds == rect(20, 0, 320, 200))
  #expect(Room(area: rect(5, 0, 300, 200), gaps: gaps)?.bounds == rect(5, 0, 300, 200))
  let empty = Gaps()
  #expect(Room(area: rect(0, 0, 0.5, 200), gaps: empty) == nil)
  #expect(Room(area: .null, gaps: empty) == nil)
  #expect(Room(area: .infinite, gaps: empty) == nil)
  #expect(Room(area: rect(0, 0, .nan, 5), gaps: empty) == nil)
  #expect(Room(area: rect(0, 0, 500, 500), gaps: Gaps(inner: .nan)) == nil)
  #expect(Room(area: rect(0, 0, 500, 500), gaps: Gaps(inner: -1)) == nil)
}

@Test func crowdedTilesStayReachableOnTheirDisplay() throws {
  // Forty gaps of 48 points alone are wider than this display, so the gap gives way.
  let area = try room(rect(-1440, 0, 1440, 900), inner: 48)
  let crowded = LayoutTree(slots: Array(1...40), axis: .columns)
  let frames = crowded.frames(in: area).map(\.frame)
  for (left, right) in zip(frames, frames.dropFirst()) {
    #expect(left.width >= 1 && right.minX >= left.maxX)
  }
  #expect(frames.first?.minX == -1440 && frames.last?.maxX == 0)
  // More tiles than points must overlap, but never leave.
  let tiny = try room(rect(-20, 0, 20, 900), inner: 48)
  for tile in crowded.frames(in: tiny) {
    #expect(!tile.frame.isEmpty && tiny.bounds.contains(tile.frame))
  }
  // A heavy sibling cannot squeeze a tile to nothing.
  let data = Data(
    #"{"axis":"columns","children":[{"weight":1000000,"slot":1},{"weight":1,"slot":2}]}"#.utf8)
  let lopsided = try JSONDecoder().decode(LayoutTree.self, from: data)
  #expect(lopsided.frames(in: area).allSatisfy { $0.frame.width >= 1 })
}

// MARK: Persistence

@Test func savedTreesReturnUnchangedAndDamagedOnesAreRejected() throws {
  let area = try room(rect(0, 0, 2560, 1410))
  for tree in [LayoutTree(), opened(5, in: area), try stackAfterClose(in: area)] {
    #expect(try JSONDecoder().decode(LayoutTree.self, from: JSONEncoder().encode(tree)) == tree)
  }
  let one = #"{"weight":1,"slot":1}"#
  let two = #"{"weight":1,"slot":2}"#
  func columns(_ children: String, _ extra: String = "") -> String {
    #"{"axis":"columns",\#(extra)"children":[\#(children)]}"#
  }
  func nested(_ children: String, _ extra: String = "") -> String {
    #"{"weight":1,"axis":"rows",\#(extra)"children":[\#(children)]}"#
  }
  let automatic = #""automatic":true,"#
  let valid = [
    columns(""), columns(one), columns("\(one),\(two)"), columns("\(two),\(nested(one))"),
    columns(nested("\(one),\(two)")),
  ]
  for json in valid { _ = try JSONDecoder().decode(LayoutTree.self, from: Data(json.utf8)) }
  let damaged = [
    columns("\(one),\(one)"), columns("\(two),\(nested("\(one),\(two)"))"),
    columns(#"{"weight":0,"slot":1}"#), columns(#"{"weight":-4,"slot":1}"#),
    columns(#"{"weight":1000001,"slot":1}"#), columns("\(one),\(nested(""))"),
    columns("\(two),\(nested(one, automatic))"), columns("\(two),\(nested(nested(one)))"),
    columns(nested("\(one),\(two)"), automatic), columns(#"{"weight":1}"#),
    columns(#"{"weight":1,"slot":1,"axis":"rows","children":[]}"#),
    #"{"axis":"diagonal","children":[]}"#, one,
  ]
  for json in damaged {
    #expect(throws: DecodingError.self, "\(json)") {
      try JSONDecoder().decode(LayoutTree.self, from: Data(json.utf8))
    }
  }
}

@Test func aSavedSplitWithoutAnOriginKeepsItsDirection() throws {
  let area = try room(landscape)
  let json = """
    {"axis":"columns","children":[{"weight":1,"slot":1},{"weight":1,"axis":"rows","children":[
    {"weight":1,"slot":2},{"weight":1,"slot":3}]}]}
    """
  var tree = try JSONDecoder().decode(LayoutTree.self, from: Data(json.utf8))
  tree.remove([1], layout: .dwindle, in: area)
  #expect(tree.shows([2: rect(0, 0, 1280, 400), 3: rect(0, 400, 1280, 400)], in: area))
}
