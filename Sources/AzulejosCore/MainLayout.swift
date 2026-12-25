import CoreGraphics

/// The large tile of the Main layout. It is kept beside the tree, because after an edit its place
/// there no longer tells which one it is, and alone it no longer tells its share.
public struct MainTile: Equatable, Sendable {
  public static let share = 0.75
  public internal(set) var slot: Int
  /// Its part of the split it shares with the stack, as of the last time tiles came or went. The
  /// tree has the current one while both are there.
  public internal(set) var share: Double
  /// What the list of main apps gave it, and the share to return to when that ends. See `MainRule`.
  var rule: MainRule?
  var usual: Double?
  /// The listed apps when the user chose this window. None of their windows takes its place when it
  /// returns to one in the stack.
  var over: Set<String> = []

  init(slot: Int, share: Double = MainTile.share) {
    self.slot = slot
    self.share = share
  }

  /// Another tile in the same place.
  func with(_ slot: Int) -> MainTile {
    var tile = self
    if slot != self.slot { tile.over = [] }
    tile.slot = slot
    return tile
  }
}

/// How tiles come and go in the Main layout. New ones never take space from the main tile or replace
/// it. Everything else the user does to the tree stays.
extension LayoutTree {
  mutating func syncMain(
    _ slots: [Int], main: inout MainTile?, lead: Int?, beside focused: Int?, in room: Room
  ) -> Bool {
    let kept = Set(slots)
    let existing = self.slots
    guard kept != Set(existing) else { return false }
    let axis = room.canvas.longerAxis
    var tile = main
    if let known = tile, !root.contains(known.slot) { tile = nil }
    if tile == nil, let first = existing.first {
      tile = main?.with(first) ?? MainTile(slot: first)
    }

    // Those that left.
    let depth = tile.flatMap { root.mainSplit(of: $0.slot, along: axis)?.path.count }
    if var known = tile {
      known.share = mainShare(of: known.slot, in: room) ?? known.share
      let next = kept.contains(known.slot) ? known.slot : succeed(known.slot, kept, along: axis)
      tile = next.map(known.with)
    }
    root = root.retaining(
      kept.isDisjoint(with: existing) ? kept : kept.union(vacancies),
      in: room.tightened(for: root), turning: false)
    // Around one split the root has no meaning here. The main tile would share the display twice.
    if !root.children.isEmpty { root.unwrap() }
    if let tile, let split = root.mainSplit(of: tile.slot, along: axis), split.path.count == depth {
      // A tile beside the stack left. Its space goes to the stack.
      root.share(tile.share, to: split.index, at: split.path[...])
    }

    // New ones.
    var arriving = slots.filter { !existing.contains($0) }
    if tile == nil, let lead, let index = arriving.firstIndex(of: lead) {
      arriving.insert(arriving.remove(at: index), at: 0)
    }
    var anchor = focused
    for slot in arriving {
      if let vacancy = largestVacancy(in: room) {
        root.replace(vacancy, with: .leaf(slot))
      } else if let tile, !root.children.isEmpty {
        join(slot, stackOf: tile, beside: anchor, along: axis)
      } else {
        root = Split(axis: axis, isAutomatic: false, slots: [slot])
      }
      if tile == nil { tile = main?.with(slot) ?? MainTile(slot: slot) }
      anchor = slot
    }
    main = tile
    return true
  }

  /// The share of the main tile, or nil if nothing is beside it.
  func mainShare(of slot: Int, in room: Room) -> Double? {
    root.mainSplit(of: slot, along: room.canvas.longerAxis).map { split in
      let total = split.weights.reduce(0, +)
      return Double(split.weights[split.index]) / Double(total)
    }
  }

  mutating func share(_ share: Double, toMain slot: Int, in room: Room) {
    guard let split = root.mainSplit(of: slot, along: room.canvas.longerAxis) else { return }
    root.share(share, to: split.index, at: split.path[...])
  }

  /// Give every split the weights it had, if only its insides changed. `self` was made from `tree`,
  /// where a minimum size may have cost the main tile some of its share for now.
  mutating func keepShare(of slot: Int, from tree: LayoutTree, before: LayoutTree, in room: Room) {
    let axis = room.canvas.longerAxis
    guard let split = root.mainSplit(of: slot, along: axis),
      split.weights == before.root.mainSplit(of: slot, along: axis)?.weights,
      let old = tree.root.mainSplit(of: slot, along: axis), old.path == split.path
    else { return }
    root.change(at: split.path[...]) { $0.weigh(old.weights) }
  }

  /// Let two tiles change places, whatever that leaves.
  mutating func trade(_ first: Int, _ second: Int) {
    root.rename { $0 == first ? second : $0 == second ? first : $0 }
  }

  /// The main tile leaves. Another one in its part keeps that. Otherwise the first of the stack gets
  /// its place, so that the share stays.
  private mutating func succeed(_ slot: Int, _ kept: Set<Int>, along axis: Axis) -> Int? {
    let stays = { (slot: Int) in slot >= 0 && kept.contains(slot) }
    let split = root.mainSplit(of: slot, along: axis)
    if let next = split?.own.first(where: stays) { return next }
    guard let next = split?.others.first(where: stays) ?? slots.first(where: stays) else {
      return nil
    }
    trade(slot, next)
    return next
  }

  private mutating func join(
    _ slot: Int, stackOf main: MainTile, beside anchor: Int?, along axis: Axis
  ) {
    let split = root.mainSplit(of: main.slot, along: axis)
    let stack = (split?.others ?? []).filter { $0 >= 0 }
    guard root.children.count > 1, let last = stack.last else {
      root.isAutomatic = false
      root.children.append(Child(weight: 1, node: .leaf(slot)))
      root.share(main.share, to: 0, at: [])
      return
    }
    let target = anchor.flatMap { stack.contains($0) ? $0 : nil } ?? last
    root.stack(slot, after: target, besides: main.slot)
  }
}

extension Split {
  /// The split that divides the main tile from the stack: the innermost along the longer side of the
  /// display, or the innermost of all after the user turned it.
  fileprivate struct MainSplit {
    var path: [Int]
    /// The child with the main tile.
    var index: Int
    var weights: [Int]
    /// The slots of that child, and those of the others.
    var own: [Int]
    var others: [Int]
  }

  fileprivate func mainSplit(of slot: Int, along axis: Axis) -> MainSplit? {
    var found: [(axis: Axis, split: MainSplit)] = []
    var (split, path) = (self, [Int]())
    while let index = split.index(holding: slot) {
      let nodes = split.children.map(\.node.slots)
      if nodes.count > 1 {
        let others = nodes.indices.filter { $0 != index }.flatMap { nodes[$0] }
        found.append(
          (
            split.axis,
            MainSplit(
              path: path, index: index, weights: split.children.map(\.weight), own: nodes[index],
              others: others)
          ))
      }
      guard case .split(let inner) = split.children[index].node else { break }
      (split, path) = (inner, path + [index])
    }
    return (found.last { $0.axis == axis } ?? found.last)?.split
  }

  fileprivate mutating func change(at path: ArraySlice<Int>, _ change: (inout Split) -> Void) {
    guard let index = path.first else { return change(&self) }
    guard case .split(var split) = children[index].node else { return }
    split.change(at: path.dropFirst(), change)
    children[index].node = .split(split)
  }

  /// Give a child this share. The others keep their proportions.
  fileprivate mutating func share(_ share: Double, to index: Int, at path: ArraySlice<Int>) {
    change(at: path) { split in
      let whole = Child.weights.upperBound
      // Rounded up, or a tile could lose a point of what it had.
      let own = min(max(Int((share * Double(whole) - 0.001).rounded(.up)), 1), whole - 1)
      let total = split.children.reduce(0) { $0 + $1.weight }
      let rest = total - split.children[index].weight
      guard Double(split.children[index].weight) / Double(total) != share else { return }
      split.weigh(
        split.children.indices.map { child in
          child == index ? own : (whole - own) * split.children[child].weight / rest
        })
    }
  }

  /// Add a tile to the stack. One that shares a split with the main tile halves its own space, so
  /// that nothing is taken from that one.
  fileprivate mutating func stack(_ slot: Int, after target: Int, besides main: Int) {
    guard let index = index(holding: target) else { return }
    if case .split(var split) = children[index].node {
      split.stack(slot, after: target, besides: main)
      children[index].node = .split(split)
    } else if contains(main) {
      children[index].node = .split(
        Split(axis: axis.other, isAutomatic: false, slots: [target, slot]))
    } else {
      children.insert(Child(weight: averageWeight, node: .leaf(slot)), at: index + 1)
    }
  }
}

extension Arrangement {
  mutating func makeMain(_ slot: Int, on display: UInt32) -> Bool {
    // While the main window is minimized another one only fills in for it. This changes the tree
    // that both are in.
    reshape(display) { $0.makeMain(slot) }
  }
}

extension MainTile: Codable {
  private enum CodingKeys: CodingKey { case slot, share, rule, usual, over }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    slot = try values.decode(Int.self, forKey: .slot)
    share = try values.decode(Double.self, forKey: .share)
    guard share > 0, share < 1 else {
      throw DecodingError.dataCorruptedError(
        forKey: .share, in: values, debugDescription: "Share out of range")
    }
    rule = try values.decodeIfPresent(MainRule.self, forKey: .rule)
    usual = try values.decodeIfPresent(Double.self, forKey: .usual)
    if let usual, usual <= 0 || usual >= 1 {
      throw DecodingError.dataCorruptedError(
        forKey: .usual, in: values, debugDescription: "Share out of range")
    }
    over = Set(try values.decodeIfPresent([String].self, forKey: .over) ?? [])
  }

  public func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(slot, forKey: .slot)
    try values.encode(share, forKey: .share)
    try values.encodeIfPresent(rule, forKey: .rule)
    try values.encodeIfPresent(usual, forKey: .usual)
    if !over.isEmpty { try values.encode(over.sorted(), forKey: .over) }
  }
}
