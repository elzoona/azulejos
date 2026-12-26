import CoreGraphics
import Foundation
import Testing

@testable import AzulejosCore

/// SplitMix64. The same seed gives the same sequence on every machine.
struct Dice: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
  mutating func roll(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &self) }
  mutating func pick<T>(_ values: [T]) -> T { values[roll(0...values.count - 1)] }
}

private struct Broken: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

private func rooms() throws -> [Room] {
  let areas: [(CGRect, Gaps)] = [
    (CGRect(x: 0, y: 30, width: 2560, height: 1410), Gaps(inner: 8, edges: 8)),
    (CGRect(x: -1440, y: -583, width: 1440, height: 2530), Gaps()),
    (CGRect(x: -1512.5, y: 24.5, width: 1512.5, height: 957.25), Gaps(inner: 7, edges: 13)),
    (
      CGRect(x: 3000, y: -900.25, width: 1097.1, height: 616.9),
      Gaps(inner: 48, top: 0, left: 128, bottom: 31, right: 5)
    ),
    (CGRect(x: -320, y: 0, width: 320, height: 240), Gaps(inner: 1, edges: 128)),
  ]
  return try areas.map { area, gaps in try #require(Room(area: area, gaps: gaps)) }
}

/// Check the frames against the tree without using the engine's own division of space.
private func inspect(_ tree: LayoutTree, in room: Room, holding expected: Set<Int>) throws {
  func demand(_ condition: Bool, _ reason: String) throws {
    if !condition { throw Broken("\(reason)\nroom \(room)\n\(tree)") }
  }
  let slots = tree.slots
  try demand(slots.count == expected.count && Set(slots) == expected, "slots are not \(expected)")
  let tiles = tree.frames(in: room)
  try demand(tiles.map(\.slot) == slots, "one frame per slot in order")
  let frames = Dictionary(uniqueKeysWithValues: tiles.map { ($0.slot, $0.frame) })
  let gap = CGFloat(room.tightened(for: tree.root).gap)
  let smallest = Int(min(room.bounds.width, room.bounds.height))
  if tiles.count * (room.gap + 1) <= smallest {
    try demand(Int(gap) == room.gap, "the gap gave way without need")
  }

  func covered(_ node: Node) throws -> CGRect {
    switch node {
    case .leaf(let slot):
      let frame = frames[slot]!
      try demand(frame == frame.integral && !frame.isEmpty, "\(slot) is not in whole points")
      try demand(room.bounds.contains(frame), "\(slot) leaves the area")
      return frame
    case .split(let split):
      return try covered(split)
    }
  }
  func covered(_ split: Split) throws -> CGRect {
    let parts = try split.children.map { try covered($0.node) }
    for (first, second) in zip(parts, parts.dropFirst()) {
      // Exact seams along the split and equal sides across it also rule out any overlap.
      if split.axis == .columns {
        try demand(second.minX == first.maxX + gap, "a column seam is off")
        try demand(first.minY == second.minY && first.maxY == second.maxY, "columns differ")
      } else {
        try demand(second.minY == first.maxY + gap, "a row seam is off")
        try demand(first.minX == second.minX && first.maxX == second.maxX, "rows differ")
      }
    }
    return parts.reduce(CGRect.null) { $0.union($1) }
  }
  if !tiles.isEmpty {
    let whole = try covered(tree.root)
    try demand(whole == room.bounds, "tiles and gaps do not fill the area")
  }

  func shape(_ split: Split, isRoot: Bool) throws {
    for child in split.children {
      try demand(Child.weights.contains(child.weight), "weight \(child.weight)")
      if case .split(let inner) = child.node { try shape(inner, isRoot: false) }
    }
    if split.onlySplit != nil {
      try demand(isRoot && !split.isAutomatic, "a needless split around a split")
    } else if !isRoot, split.children.count < 2 {
      try demand(split.children.count == 1 && !split.isAutomatic, "a needless nested split")
    }
  }
  try shape(tree.root, isRoot: true)
  let saved = try JSONEncoder().encode(tree)
  try demand(try JSONDecoder().decode(LayoutTree.self, from: saved) == tree, "lost in saving")
}

/// The first 100 seeds are older than the Main layout, and the first 200 than windows with a largest
/// size. They repeat what they were recorded for.
@Test(arguments: 0..<300 as Range<UInt64>)
func longRandomEditsKeepEveryInvariant(seed: UInt64) throws {
  var dice = Dice(state: seed)
  let rooms = try rooms()
  var room = dice.pick(rooms)
  var tiling = Tiling()
  var expected: Set<Int> = []
  var next = 1
  var log: [String] = []
  let layouts: [TileLayout] = [.dwindle, .dwindle, .columns, .rows] + (seed < 100 ? [] : [.main])

  func inspectAll() throws {
    try inspect(tiling.tree, in: room, holding: expected)
    let shown = tiling.shown(in: room)
    try inspect(shown, in: room, holding: expected)
    let least = room.least(tiling.minimums)
    // Minimums that fit the shown splits are met by every tile.
    let fits = Axis.allCases.allSatisfy { axis in
      shown.root.extent(along: axis) { least($0, axis) } <= room.canvas.extent(axis)
    }
    if fits, !tiling.minimums.isEmpty {
      for tile in shown.frames(in: room) {
        let minimum = tiling.minimums[tile.slot] ?? .zero
        guard tile.frame.width >= min(minimum.width, room.bounds.width),
          tile.frame.height >= min(minimum.height, room.bounds.height)
        else { throw Broken("\(tile) is below \(minimum)\n\(shown)") }
      }
    }
    var fullscreen = tiling
    fullscreen.isFullscreen = true
    guard fullscreen.frames(in: room).allSatisfy({ $0.frame == room.bounds }) else {
      throw Broken("fullscreen frames")
    }
    fullscreen.isFullscreen = false
    guard fullscreen == tiling else { throw Broken("fullscreen changed the tiling") }
  }

  do {
    for _ in 0..<100 {
      let slots = tiling.tree.slots
      let layout = dice.pick(layouts)
      let slot = slots.isEmpty ? 0 : dice.pick(slots)
      let other = slots.isEmpty ? 0 : dice.pick(slots)
      let direction = dice.pick(Direction.allCases)
      let step = dice.roll(0...13)
      log.append("\(step) \(slot) \(other) \(direction) \(layout) in \(room.bounds)")
      switch step {
      case 0, 1, 2:
        // Several may open and close in one observation.
        if expected.count < 14 {
          let left = slots.filter { _ in dice.roll(0...5) == 0 }
          let new = Array(next...next + dice.roll(0...2))
          next += new.count
          expected = expected.subtracting(left).union(new)
          let wanted = slots.filter { !left.contains($0) } + new
          tiling.sync(wanted, beside: slot, layout: layout, in: room)
        }
      case 3:
        expected.remove(slot)
        tiling.sync(slots.filter { $0 != slot }, beside: other, layout: layout, in: room)
      case 4: _ = tiling.move(slot, toward: direction, in: room)
      case 5: tiling.nest(slot, beside: other, toward: direction)
      case 6:
        let before = tiling.tree.frames(in: room).map(\.frame)
        tiling.swap(slot, other)
        guard tiling.tree.frames(in: room).map(\.frame) == before else { throw Broken("swap") }
      case 7: tiling.toggleAxis()
      case 8: tiling.resize(slot, by: dice.roll(-300...300), in: room)
      case 9:
        let axis = dice.pick(Axis.allCases)
        let points = dice.roll(-10...3000)
        let changed = tiling.resize(slot, axis: axis, to: points, in: room)
        let frame = tiling.frames(in: room).first { $0.slot == slot }?.frame ?? .zero
        let actual = Int(axis == .columns ? frame.width : frame.height)
        // It stops early only at a limit, which lies between the old size and the new one.
        if changed, points < 50, actual < 50 { throw Broken("\(slot) shrank to \(actual)") }
      case 10:
        if var frame = tiling.frames(in: room).first(where: { $0.slot == slot })?.frame {
          frame.origin.x += CGFloat(dice.roll(-90...90))
          frame.size.width += CGFloat(dice.roll(-90...90))
          frame.size.height += CGFloat(dice.roll(-90...90)) + 0.5
          tiling.resize(slot, to: frame, in: room)
        }
      case 11: tiling.balance(slot, in: room)
      case 12:
        if let tile = tiling.frames(in: room).first(where: { $0.slot == slot }) {
          var actual = tile.frame
          actual.size.width += CGFloat(dice.roll(0...400))
          actual.size.height += CGFloat(dice.roll(-50...100))
          _ = tiling.learn(slot, asked: tile.frame, got: actual, in: room)
          if seed >= 200 {
            actual.size.width -= CGFloat(dice.roll(0...900))
            actual.size.height -= CGFloat(dice.roll(0...300))
            tiling.maximums[slot] =
              tiling.limit(slot, asked: tile.frame, got: actual) ?? tiling.maximums[slot]
          }
        }
      default:
        room = dice.pick(rooms)
        if dice.roll(0...1) == 0 { tiling.minimums = [:] }
      }
      try inspectAll()
    }
  } catch {
    Issue.record("seed \(seed), step \(log.count)\n\(error)\n\(log.joined(separator: "\n"))")
  }
}
