import CoreGraphics
import Foundation
import SpacegauchoCore
import Testing

private func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
  CGRect(x: x, y: y, width: width, height: height)
}
private let main = rect(0, 0, 1000, 800)
private let wide = Room(area: rect(0, 0, 1400, 800), gaps: Gaps())!
private let area = Room(area: main, gaps: Gaps())!

/// Learn widths the way the host does: ask for a tile and report what the window accepted.
private func refuse(_ tiling: inout Tiling, _ widths: [Int: CGFloat], in room: Room) {
  for _ in 0...tiling.tree.slots.count {
    var learned = false
    for tile in tiling.frames(in: room) {
      var actual = tile.frame
      actual.size.width = max(actual.width, widths[tile.slot] ?? 0)
      learned = tiling.learn(tile.slot, asked: tile.frame, got: actual, in: room) || learned
    }
    if !learned { return }
  }
  Issue.record("minimum sizes did not settle")
}

private func columns(_ slots: [Int]) -> Tiling { Tiling(LayoutTree(slots: slots, axis: .columns)) }

/// 1 | 2 requested, shown as 1 / 2 because neither window can be narrower than 600.
private func stackedPair() -> Tiling {
  var tiling = columns([1, 2])
  refuse(&tiling, [1: 600, 2: 600], in: area)
  #expect(tiling.frames(in: area).map(\.frame) == [rect(0, 0, 1000, 400), rect(0, 400, 1000, 400)])
  return tiling
}

/// 1 | 2 | 3 requested, shown as 1 | (2 / 3).
private func stackedThree() -> Tiling {
  var tiling = columns([1, 2, 3])
  refuse(&tiling, [1: 400, 2: 250, 3: 450], in: area)
  let frames = tiling.frames(in: area).map(\.frame)
  #expect(frames[1].minX == frames[2].minX)
  return tiling
}

@Test func fullscreenLayoutReturnsTheSameTree() throws {
  var tiling = columns([1, 2, 3])
  check(tiling.resize(2, by: 80, in: area))
  let before = tiling
  tiling.isFullscreen = true
  let room = try #require(Room(area: main, gaps: Gaps(inner: 6, edges: 12)))
  #expect(tiling.frames(in: room).map(\.slot) == [1, 2, 3])
  #expect(tiling.frames(in: room).allSatisfy { $0.frame == rect(12, 12, 976, 776) })
  // Splits cannot be seen, so nothing may change them.
  check(!tiling.resize(1, by: 50, in: area))
  check(!tiling.resize(1, axis: .columns, to: 600, in: area))
  check(!tiling.resize(1, to: rect(0, 0, 700, 800), in: area))
  check(!tiling.balance(1, in: area))
  check(!tiling.swap(1, 2))
  check(!tiling.nest(1, beside: 2, toward: .up))
  let tilingMove = tiling.move(1, toward: .right, in: area)
  #expect(tilingMove == .unavailable)
  check(!tiling.learn(1, asked: main, got: rect(0, 0, 1200, 800), in: area))
  let saved = try JSONDecoder().decode(Tiling.self, from: JSONEncoder().encode(tiling))
  #expect(saved == tiling)
  tiling.isFullscreen = false
  #expect(tiling == before)
}

@Test func fullscreenLayoutSurvivesNewTilesAndEndsWithTheLast() {
  var tiling = columns([1, 2])
  tiling.isFullscreen = true
  tiling.sync([1, 2, 3], beside: 2, layout: .dwindle, in: area)
  #expect(tiling.isFullscreen)
  tiling.sync([], beside: nil, layout: .dwindle, in: area)
  #expect(!tiling.isFullscreen)
  // Toggling the axis shows its effect.
  tiling.sync([4, 5], beside: nil, layout: .dwindle, in: area)
  tiling.isFullscreen = true
  tiling.toggleAxis()
  #expect(!tiling.isFullscreen && tiling.tree.axis == .rows)
}

@Test func aRefusedSizeBecomesAMinimumAndSettles() {  // #413, #492
  var tiling = columns([1, 2, 3])
  refuse(&tiling, [2: 400], in: area)
  #expect(tiling.frames(in: area).map(\.frame.width) == [299, 400, 301])
  // A sibling whose minimum was unknown until the refit is fitted too.
  refuse(&tiling, [2: 400, 3: 320], in: area)
  #expect(tiling.frames(in: area).map(\.frame.width) == [269, 400, 331])
  // The tree keeps what was requested, so the space returns with the display.
  #expect(tiling.tree == LayoutTree(slots: [1, 2, 3], axis: .columns))
}

@Test func onlyARealRefusalTeachesAMinimum() {
  var tiling = columns([1, 2])
  let target = rect(0, 0, 500, 800)
  check(!tiling.learn(1, asked: target, got: target, in: area))
  check(!tiling.learn(1, asked: target, got: rect(0, 0, 502, 800), in: area))
  check(!tiling.learn(1, asked: target, got: rect(0, 0, 300, 400), in: area))
  check(!tiling.learn(1, asked: target, got: .null, in: area))
  check(!tiling.learn(9, asked: target, got: main, in: area))
  #expect(tiling.minimums.isEmpty)
  check(tiling.learn(1, asked: target, got: rect(0, 0, 5000, 800), in: area))
  #expect(tiling.minimums == [1: CGSize(width: 1000, height: 0)])
  check(!tiling.learn(1, asked: target, got: rect(0, 0, 5000, 800), in: area))
  var replaced = tiling
  check(replaced.replace(1, with: 7))
  #expect(replaced.tree.slots == [7, 2] && replaced.minimums.isEmpty)
  tiling.sync([2], beside: nil, layout: .columns, in: area)
  #expect(tiling.minimums.isEmpty, "a minimum leaves with its slot")
}

@Test func aTemporaryStackReturnsToTheRequestedRow() {
  let tiling = stackedPair()
  #expect(tiling.frames(in: wide).map(\.frame) == [rect(0, 0, 700, 800), rect(700, 0, 700, 800)])
}

@Test func resizingATemporaryStackIsNotSaved() {  // #197
  var tiling = stackedPair()
  let requested = tiling.tree
  check(tiling.resize(1, by: 50, in: area))
  #expect(tiling.frames(in: area).map(\.frame.height) == [450, 350])
  check(tiling.resize(1, by: 50, in: area))
  #expect(tiling.frames(in: area).map(\.frame.height) == [500, 300])
  #expect(tiling.tree == requested)
  #expect(tiling.frames(in: wide).map(\.frame.width) == [700, 700])
  tiling.toggleAxis()
  tiling.toggleAxis()
  #expect(tiling.frames(in: wide).map(\.frame.width) == [700, 700])
}

@Test func resizingAReweightedFitIsSaved() {
  var tiling = columns([1, 2, 3])
  refuse(&tiling, [2: 400], in: area)
  check(!tiling.resize(1, by: 50, in: area), "2 cannot give anything")
  check(tiling.resize(3, by: -50, in: area))
  #expect(tiling.frames(in: area).map(\.frame.width) == [299, 450, 251])
  #expect(tiling.tree.frames(in: area).map(\.frame.width) == [299, 450, 251])
}

@Test func swappingInATemporaryStackKeepsTheRow() {
  var tiling = stackedPair()
  let tilingMove = tiling.move(1, toward: .down, in: area)
  #expect(tilingMove == .swapped(with: 2))
  #expect(tiling.tree.slots == [2, 1] && tiling.tree.axis == .columns)
  #expect(tiling.frames(in: wide).map(\.frame.width) == [700, 700])
}

@Test func nestingInATemporaryStackEditsTheRequestedTree() {
  var tiling = stackedThree()
  check(tiling.nest(1, beside: 3, toward: .up))
  #expect(
    tiling.frames(in: wide)
      == [
        TileFrame(slot: 2, frame: rect(0, 0, 700, 800)),
        TileFrame(slot: 1, frame: rect(700, 0, 700, 400)),
        TileFrame(slot: 3, frame: rect(700, 400, 700, 400)),
      ])
}

@Test func aPerpendicularMoveDocksTheTile() {
  var tiling = columns([1, 2, 3])
  let tilingMove = tiling.move(2, toward: .up, in: area)
  #expect(tilingMove == .docked)
  #expect(
    tiling.frames(in: area).map(\.frame)
      == [rect(0, 0, 1000, 400), rect(0, 400, 500, 400), rect(500, 400, 500, 400)])
  var fitted = stackedThree()
  let fittedMove = fitted.move(1, toward: .up, in: area)
  #expect(fittedMove == .docked)
  #expect(fitted.tree.frames(in: wide).first?.frame == rect(0, 0, 1400, 400))
  // Two rows become columns in the same order.
  var rows = Tiling(LayoutTree(slots: [1, 2], axis: .rows))
  let rowsMove = rows.move(2, toward: .right, in: area)
  #expect(rowsMove == .docked)
  #expect(rows.tree.axis == .columns && rows.tree.slots == [1, 2])
}

@Test func aMoveOutOfATemporaryStackReachesTheEdge() {  // #373
  for (slot, direction) in [(1, Direction.left), (2, .right)] {
    var tiling = stackedPair()
    let before = tiling
    // Docking would only recreate the requested row, so the tile goes to the next display.
    let tilingMove = tiling.move(slot, toward: direction, in: area)
    #expect(tilingMove == .edge)
    #expect(tiling == before)
  }
  // Along the outermost split there is nothing to dock across.
  var row = columns([1, 2, 3])
  let rowMove = row.move(3, toward: .right, in: area)
  #expect(rowMove == .edge)
  var lone = columns([1])
  let loneMove = lone.move(1, toward: .up, in: area)
  #expect(loneMove == .edge)
  let missing = lone.move(5, toward: .up, in: area)
  #expect(missing == .unavailable)
}

@Test func dwindleInTilingSplitsTheFrameOnScreen() {  // #410
  var tiling = columns([1, 2])
  refuse(&tiling, [1: 850], in: area)
  tiling.sync([1, 2, 3], beside: 1, layout: .dwindle, in: area)
  let frames = tiling.frames(in: area)
  #expect(frames.map(\.slot) == [1, 3, 2])
  #expect(tiling.tree.frames(in: area)[1].frame.minY == 0, "850 by 800 splits side by side")
}
