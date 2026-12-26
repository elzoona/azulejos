import CoreGraphics

extension LayoutTree {
  /// No resize makes a tile smaller than this, whatever is known about its window.
  static let leastExtent = 50
  /// A smaller change of a frame is an app settling on its own grid, not the user resizing it.
  static let noise = 2

  /// Grow or shrink a tile in the split that holds it. The next sibling gives or takes the points,
  /// or the previous one for the last tile.
  @discardableResult
  public mutating func resize(
    _ slot: Int, by points: Int, in room: Room, minimums: [Int: CGSize] = [:]
  ) -> Bool {
    guard let (path, index) = root.sizingSplit(of: slot) else { return false }
    let limit = Int(Room.limit)
    return size(at: path, in: room, minimums: minimums) { extents, least, _ in
      let neighbor = index + 1 < extents.count ? index + 1 : index - 1
      guard neighbor >= 0 else { return }
      let total = extents[index] + extents[neighbor]
      guard total >= least[index] + least[neighbor] else { return }
      let wanted = extents[index] + min(max(points, -limit), limit)
      extents[index] = min(max(wanted, least[index]), total - least[neighbor])
      extents[neighbor] = total - extents[index]
    }
  }

  /// Give a tile an exact width or height in the nearest split along that axis. The others keep
  /// their proportions, as far as their smallest sizes allow.
  @discardableResult
  public mutating func resize(
    _ slot: Int, axis: Axis, to points: Int, in room: Room, minimums: [Int: CGSize] = [:]
  ) -> Bool {
    guard let (path, index) = root.nearestSplit(along: axis, of: slot) else { return false }
    let gap = room.tightened(for: root).gap
    return size(at: path, in: room, minimums: minimums) { extents, least, _ in
      let total = extents.reduce(0, +)
      let othersLeast = least.reduce(0, +) - least[index]
      guard least[index] + othersLeast <= total else { return }
      let wanted = min(max(points, 0), Int(Room.limit)) + gap
      let target = min(max(wanted, least[index]), total - othersLeast)
      let change = extents[index] - target
      let others = extents.indices.filter { $0 != index }
      let shares =
        change > 0
        ? Split.spread(change, by: others.map { extents[$0] })
        : Split.spread(-change, upTo: others.map { max(0, extents[$0] - least[$0]) })
      for (other, share) in zip(others, shares) { extents[other] += change > 0 ? share : -share }
      extents[index] = target
    }
  }

  /// Read a frame the user gave a window as the boundaries that moved. A corner moves one on each
  /// axis, even when one split contains the other.
  @discardableResult
  public mutating func resize(
    _ slot: Int, to frame: CGRect, in room: Room, minimums: [Int: CGSize] = [:]
  ) -> Bool {
    let tight = room.tightened(for: root)
    guard let frame = Cell(frame), let expected = cell(of: slot, in: room) else { return false }
    let current = tight.cell(around: frame)
    var changed = false
    for axis in Axis.allCases {
      guard
        let drag = root.drag(
          of: slot, along: axis, to: current, from: expected, in: tight.canvas, unit: tight.unit),
        abs(drag.distance) > Self.noise
      else { continue }
      changed =
        size(at: drag.path, in: room, minimums: minimums) { extents, least, start in
          let (before, after) = (drag.boundary, drag.boundary + 1)
          let total = extents[before] + extents[after]
          guard total >= least[before] + least[after] else { return }
          let wanted = drag.position - start - extents[..<before].reduce(0, +)
          extents[before] = min(max(wanted, least[before]), total - least[after])
          extents[after] = total - extents[before]
        } || changed
    }
    return changed
  }

  /// Make the tiles in one split equal, as far as their smallest sizes allow.
  @discardableResult
  public mutating func balance(_ slot: Int, in room: Room, minimums: [Int: CGSize] = [:]) -> Bool {
    guard let (path, _) = root.sizingSplit(of: slot) else { return false }
    return size(at: path, in: room, minimums: minimums) { extents, least, _ in
      let total = extents.reduce(0, +)
      guard least.reduce(0, +) <= total else { return }
      // Those that need more than an equal share keep it. The rest share what is left.
      var free = Array(extents.indices)
      var left = total
      while let fixed = free.first(where: { least[$0] * free.count > left }) {
        extents[fixed] = least[fixed]
        left -= least[fixed]
        free.removeAll { $0 == fixed }
      }
      for (place, index) in free.enumerated() {
        extents[index] = left / free.count + (place < left % free.count ? 1 : 0)
      }
    }
  }

  /// Divide every split as `view` shows it, which is this tree without some of its tiles. Those keep
  /// their share relative to the others.
  mutating func weigh(like view: LayoutTree, in room: Room) {
    let cells = view.root.cells(in: room.tightened(for: view.root))
    root.weigh(like: Dictionary(uniqueKeysWithValues: cells.map { ($0.slot, $0.cell) }))
  }

  /// This tree with room made for windows that refuse to be smaller, and without the space that others
  /// cannot fill. Use it for display only: it is derived again whenever tiles, sizes or the room
  /// change.
  ///
  /// Siblings give up what they can spare. If the outermost split cannot hold its tiles side by
  /// side, two neighbors are stacked. A split that still cannot fit stays as requested. What a
  /// window leaves empty goes to siblings that can use it. Without any it stays empty.
  public func fitted(
    to minimums: [Int: CGSize], maximums: [Int: CGSize] = [:], in room: Room
  ) -> LayoutTree {
    guard !minimums.isEmpty || !maximums.isEmpty else { return self }
    var tree = self
    var tight = room.tightened(for: root)
    // A window that needs an empty place gets it.
    let needed = { axis in tree.root.extent(along: axis) { tight.least(minimums)($0, axis) } }
    if !vacancies.isEmpty, Axis.allCases.contains(where: { needed($0) > tight.canvas.extent($0) }) {
      tree.removeVacancies()
      tight = room.tightened(for: tree.root)
    }
    let least = tight.least(minimums)
    tree.root.stackIfNeeded(in: tight.canvas, least: least)
    tree.root.fit(
      in: tight.canvas, unit: tight.unit, least: least, most: tight.most(maximums))
    return tree
  }

  /// Change the extents of one split's children, given the least each may have and where the split
  /// starts. Weights become points, so the frames are exactly those asked for.
  private mutating func size(
    at path: [Int], in room: Room, minimums: [Int: CGSize],
    _ change: (_ extents: inout [Int], _ least: [Int], _ start: Int) -> Void
  ) -> Bool {
    let room = room.tightened(for: root)
    let least = room.least(minimums)
    let changed = root.edit(at: path[...], in: room.canvas, unit: room.unit) { split, cell in
      let before = split.extents(in: cell, unit: room.unit)
      var extents = before
      change(
        &extents,
        split.children.map { $0.node.extent(along: split.axis) { least($0, split.axis) } },
        cell.start(split.axis))
      guard extents != before else { return false }
      split.weigh(extents)
      return true
    }
    // The splits inside were scaled along, which can leave a window short that still has room.
    if changed, !minimums.isEmpty { root.fit(in: room.canvas, unit: room.unit, least: least) }
    return changed
  }
}

extension Room {
  /// The smallest cell a tile may have along an axis. A window's own minimum is capped at the usable
  /// area, or it could never fit.
  func least(_ minimums: [Int: CGSize]) -> (Int, Axis) -> Int {
    { slot, axis in
      let size = minimums[slot] ?? .zero
      let known = axis == .columns ? size.width : size.height
      let points =
        known.isFinite ? min(max(0, known.rounded(.up)), CGFloat(usable.extent(axis))) : 0
      return max(LayoutTree.leastExtent, Int(points)) + gap
    }
  }

  /// The largest cell that a tile's window can fill along an axis.
  func most(_ maximums: [Int: CGSize]) -> (Int, Axis) -> Int {
    { slot, axis in
      let size = maximums[slot]
      let known = (axis == .columns ? size?.width : size?.height) ?? .infinity
      return known < Self.limit
        ? max(LayoutTree.leastExtent, Int(known.rounded(.up))) + gap
        : Int(Self.limit)
    }
  }
}

extension Node {
  func extent(along axis: Axis, _ leaf: (Int) -> Int) -> Int {
    switch self {
    case .leaf(let slot): leaf(slot)
    case .split(let split): split.extent(along: axis, leaf)
    }
  }

  func usable(along axis: Axis, _ leaf: (Int) -> Int) -> Int {
    switch self {
    case .leaf(let slot): leaf(slot)
    case .split(let split): split.usable(along: axis, leaf)
    }
  }
}

extension Split {
  /// The sum of its tiles along its own axis, and the largest across it.
  func extent(along axis: Axis, _ leaf: (Int) -> Int) -> Int {
    let extents = children.map { $0.node.extent(along: axis, leaf) }
    return axis == self.axis ? extents.reduce(0, +) : extents.max() ?? 0
  }

  /// What its tiles can fill along an axis. Across its own that is the least of them, because the
  /// others can be as narrow but that one leaves a strip if it gets more.
  func usable(along axis: Axis, _ leaf: (Int) -> Int) -> Int {
    let extents = children.map { $0.node.usable(along: axis, leaf) }
    return axis == self.axis ? extents.reduce(0, +) : extents.min() ?? 0
  }

  mutating func weigh(_ extents: [Int]) {
    for (index, extent) in extents.enumerated() {
      children[index].weight = min(max(extent, Child.weights.lowerBound), Child.weights.upperBound)
    }
  }

  mutating func weigh(like cells: [Int: Cell]) {
    for index in children.indices {
      guard case .split(var split) = children[index].node else { continue }
      split.weigh(like: cells)
      children[index].node = .split(split)
    }
    let parts: [(index: Int, cell: Cell)] = children.enumerated().compactMap { index, child in
      let shown = child.node.slots.compactMap { cells[$0] }
      return shown.first.map { first in (index, shown.dropFirst().reduce(first) { $0.union($1) }) }
    }
    guard parts.count > 1 else { return }
    // Without the missing tiles Dwindle may have turned the split.
    let axis = parts[0].cell.end(axis) <= parts[1].cell.start(axis) ? axis : axis.other
    let old = parts.reduce(0) { $0 + children[$1.index].weight }
    let new = parts.reduce(0) { $0 + $1.cell.extent(axis) }
    guard new > 0 else { return }
    var extents = children.map { $0.weight * new / old }
    for part in parts { extents[part.index] = part.cell.extent(axis) }
    weigh(extents)
  }

  // MARK: Dividing

  /// The children's shares of a cell. They sum to it exactly. No tile is rounded away while there
  /// is a point for each.
  func extents(in cell: Cell, unit: Int) -> [Int] {
    let length = cell.extent(axis)
    let total = children.reduce(0) { $0 + $1.weight }
    var weight = 0
    var start = 0
    let shares = children.map { child in
      weight += child.weight
      let end = length * weight / total
      defer { start = end }
      return end - start
    }
    let least = children.map { $0.node.extent(along: axis) { _ in unit } }
    return Self.raised(shares, to: least) ?? shares
  }

  func cells(in cell: Cell, unit: Int) -> [Cell] {
    var start = 0
    return extents(in: cell, unit: unit).map { extent in
      defer { start += extent }
      return cell.part(axis, from: start, length: extent)
    }
  }

  func cells(in room: Room) -> [(slot: Int, cell: Cell)] {
    leaves(in: room.canvas, unit: room.unit)
  }

  private func leaves(in cell: Cell, unit: Int) -> [(slot: Int, cell: Cell)] {
    zip(children, cells(in: cell, unit: unit)).flatMap { child, cell in
      switch child.node {
      case .leaf(let slot): [(slot, cell)]
      case .split(let split): split.leaves(in: cell, unit: unit)
      }
    }
  }

  /// Raise each extent that is too small and take the difference from what the others can spare.
  /// Nil if nothing is too small or it cannot all fit.
  static func raised(_ extents: [Int], to least: [Int]) -> [Int]? {
    guard zip(extents, least).contains(where: { $0 < $1 }),
      least.reduce(0, +) <= extents.reduce(0, +)
    else { return nil }
    let raised = zip(extents, least).map { max($0, $1) }
    let missing = raised.reduce(0, +) - extents.reduce(0, +)
    let taken = spread(missing, upTo: zip(raised, least).map { $0 - $1 })
    return zip(raised, taken).map { $0 - $1 }
  }

  /// Lower each extent that is larger than its window can fill, and give the difference to the others
  /// in proportion to their extents. What nobody can use stays where it was. Nil if nothing changes.
  static func lowered(_ extents: [Int], to most: [Int]) -> [Int]? {
    let excess = zip(extents, most).map { max(0, $0 - $1) }
    var result = zip(extents, most).map { min($0, $1) }
    var left = excess.reduce(0, +)
    while left > 0 {
      let open = result.indices.filter { result[$0] < most[$0] }
      let shares = spread(left, by: open.map { max(1, extents[$0]) })
      // Each round uses up the points or fills one of them.
      guard !open.isEmpty else { break }
      for (index, share) in zip(open, shares) {
        let given = min(share, most[index] - result[index])
        result[index] += given
        left -= given
      }
    }
    for (index, share) in spread(left, upTo: excess).enumerated() { result[index] += share }
    return result == extents ? nil : result
  }

  /// Divide points in proportion to what each can spare.
  static func spread(_ amount: Int, upTo slack: [Int]) -> [Int] {
    spread(amount, by: slack) { $0 < slack[$1] }
  }

  /// Divide points in proportion to weights. The points lost to rounding go to the first in line.
  static func spread(
    _ amount: Int, by weights: [Int], while allowed: (Int, Int) -> Bool = { _, _ in true }
  ) -> [Int] {
    let total = weights.reduce(0, +)
    guard total > 0 else { return weights.map { _ in 0 } }
    var shares = weights.map { amount * $0 / total }
    var left = amount - shares.reduce(0, +)
    for index in shares.indices where left > 0 && allowed(shares[index], index) {
      shares[index] += 1
      left -= 1
    }
    return shares
  }

  // MARK: Finding a split

  func index(holding slot: Int) -> Int? { children.firstIndex { $0.node.contains(slot) } }

  /// The split a resize or balance of a tile acts on, and the child holding the tile. A split kept
  /// for the direction of its one tile (#611) has nothing to resize, so its parent is used.
  func sizingSplit(of slot: Int) -> (path: [Int], index: Int)? {
    guard let index = index(holding: slot) else { return nil }
    guard case .split(let split) = children[index].node,
      split.children.count > 1 || children.count == 1,
      let found = split.sizingSplit(of: slot)
    else { return ([], index) }
    return ([index] + found.path, found.index)
  }

  /// The innermost split whose boundaries set a tile's extent along an axis.
  func nearestSplit(along axis: Axis, of slot: Int) -> (path: [Int], index: Int)? {
    guard let index = index(holding: slot) else { return nil }
    if case .split(let split) = children[index].node,
      let found = split.nearestSplit(along: axis, of: slot)
    {
      return ([index] + found.path, found.index)
    }
    return axis == self.axis && children.count > 1 ? ([], index) : nil
  }

  struct Drag {
    var path: [Int]
    /// Between this child and the next.
    var boundary: Int
    var position: Int
    var distance: Int
  }

  /// The boundary that moved furthest of those the tile touches along an axis.
  func drag(
    of slot: Int, along dragged: Axis, to current: Cell, from expected: Cell, in cell: Cell,
    unit: Int
  ) -> Drag? {
    guard let index = index(holding: slot) else { return nil }
    let child = cells(in: cell, unit: unit)[index]
    var drags: [Drag] = []
    func add(_ boundary: Int, _ position: Int, from old: Int) {
      drags.append(Drag(path: [], boundary: boundary, position: position, distance: position - old))
    }
    if axis == dragged {
      if index > 0, expected.start(axis) == child.start(axis) {
        add(index - 1, current.start(axis), from: child.start(axis))
      }
      if index + 1 < children.count, expected.end(axis) == child.end(axis) {
        add(index, current.end(axis), from: child.end(axis))
      }
    }
    if case .split(let split) = children[index].node,
      var nested = split.drag(
        of: slot, along: dragged, to: current, from: expected, in: child, unit: unit)
    {
      nested.path.insert(index, at: 0)
      drags.append(nested)
    }
    return drags.max { abs($0.distance) < abs($1.distance) }
  }

  mutating func edit(
    at path: ArraySlice<Int>, in cell: Cell, unit: Int, _ change: (inout Split, Cell) -> Bool
  ) -> Bool {
    guard let index = path.first else { return change(&self, cell) }
    guard case .split(var split) = children[index].node else { return false }
    let child = cells(in: cell, unit: unit)[index]
    guard split.edit(at: path.dropFirst(), in: child, unit: unit, change) else { return false }
    children[index].node = .split(split)
    return true
  }

  // MARK: Fitting

  /// A minimum counts more than a maximum.
  mutating func fit(
    in cell: Cell, unit: Int, least: (Int, Axis) -> Int, most: ((Int, Axis) -> Int)? = nil
  ) {
    let required = children.map { $0.node.extent(along: axis) { least($0, axis) } }
    if let fitted = Self.raised(extents(in: cell, unit: unit), to: required) { weigh(fitted) }
    if let most {
      let usable = zip(children, required).map { child, required in
        max(required, child.node.usable(along: axis) { max(least($0, axis), most($0, axis)) })
      }
      if let fitted = Self.lowered(extents(in: cell, unit: unit), to: usable) { weigh(fitted) }
    }
    for (index, cell) in cells(in: cell, unit: unit).enumerated() {
      guard case .split(var split) = children[index].node else { continue }
      split.fit(in: cell, unit: unit, least: least, most: most)
      children[index].node = .split(split)
    }
  }

  /// Stacking two neighbors saves the smaller of their extents and costs the sum of what they need
  /// across. The last pair that works is used, which leaves the leading tiles in place.
  mutating func stackIfNeeded(in cell: Cell, least: (Int, Axis) -> Int) {
    let along = children.map { $0.node.extent(along: axis) { least($0, axis) } }
    let across = children.map { $0.node.extent(along: axis.other) { least($0, axis.other) } }
    let missing = along.reduce(0, +) - cell.extent(axis)
    let available = cell.extent(axis.other)
    guard missing > 0, across.allSatisfy({ $0 <= available }),
      let index = along.indices.dropLast().last(where: {
        min(along[$0], along[$0 + 1]) >= missing && across[$0] + across[$0 + 1] <= available
      })
    else { return }
    let pair = children[index...index + 1]
    let stack = Split(
      axis: axis.other, isAutomatic: false,
      children: pair.map { Child(weight: 1, node: $0.node) })
    let weight = min(pair.reduce(0) { $0 + $1.weight }, Child.weights.upperBound)
    children.replaceSubrange(index...index + 1, with: [Child(weight: weight, node: .split(stack))])
    unwrap()
  }
}
