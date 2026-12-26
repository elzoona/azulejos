import CoreGraphics

/// How a new tile finds its place.
public enum TileLayout: CaseIterable, Sendable {
  /// Split the focused tile along its longer side.
  case dwindle
  /// Join the focused tile's split as an equal sibling. The two differ in how an empty tree starts.
  case columns, rows
  /// One large tile. The others share the rest, see `MainLayout`.
  case main
  /// Every window in front of or behind the others, each with a strip that shows. See `Cascade`.
  case stacked
  /// Every window covers the display. It has no tree: `Arrangement` keeps the one of the layout
  /// before, so that returning to that finds the same tiles.
  case fullscreen
}

public struct TileFrame: Equatable, Sendable {
  public let slot: Int
  public let frame: CGRect
  public init(slot: Int, frame: CGRect) {
    self.slot = slot
    self.frame = frame
  }
}

/// The tiles of one area as nested, weighted splits. Leaves are slot IDs, or empty places (see
/// `Snap`). The tree knows nothing of
/// windows, processes or displays.
public struct LayoutTree: Equatable, Sendable {
  /// Always a split, so an empty tree and a lone tile still have a direction.
  var root = Split(axis: .columns, isAutomatic: true, children: [])

  public init() {}

  /// Equal tiles in one split the user is taken to have chosen.
  public init(slots: [Int], axis: Axis) {
    var seen: Set<Int> = []
    let children = slots.filter { seen.insert($0).inserted }.map {
      Child(weight: 1, node: .leaf($0))
    }
    root = Split(axis: axis, isAutomatic: false, children: children)
  }

  public var slots: [Int] { root.slots.filter { $0 >= 0 } }
  public var isEmpty: Bool { root.children.isEmpty }

  /// The outermost direction on screen.
  public var axis: Axis {
    var split = root
    while let inner = split.onlySplit { split = inner }
    return split.axis
  }

  /// One frame per slot, in tree order. Tiles, empty places and gaps fill the area exactly.
  public func frames(in room: Room) -> [TileFrame] { places(in: room).filter { $0.slot >= 0 } }

  // MARK: Slots

  /// Hold exactly these slots. Those that left give up their space. New ones enter in order, the
  /// first beside the focused tile and each next beside the one before it. Empty places are filled
  /// before that. They go with the last tile, or with the last one of their split.
  ///
  /// `shown` is the tree on screen when a minimum size made it differ from this one. Dwindle splits
  /// the frame the user sees (#410), unless a tile left in this same change. Then that frame is
  /// already out of date (#599).
  @discardableResult
  public mutating func sync(
    _ slots: [Int], beside focused: Int?, layout: TileLayout, in room: Room,
    shown: LayoutTree? = nil
  ) -> Bool {
    let layout = layout == .fullscreen ? .dwindle : layout
    if layout == .main {
      // `Tiling` keeps the main tile. On its own a tree takes the first one.
      var main: MainTile?
      return syncMain(slots, main: &main, lead: nil, beside: focused, in: room)
    }
    if layout == .stacked { return syncStack(slots) }
    let kept = Set(slots)
    let existing = Set(self.slots)
    guard kept != existing else { return false }
    var shown = existing.isSubset(of: kept) ? shown : nil
    var anchor = focused
    root = root.retaining(
      kept.isDisjoint(with: existing) ? kept : kept.union(vacancies),
      in: room.tightened(for: root), turning: layout == .dwindle)
    var present = existing
    for slot in slots where present.insert(slot).inserted {
      if let vacancy = largestVacancy(in: room) {
        root.replace(vacancy, with: .leaf(slot))
        shown = nil
      } else if layout == .dwindle {
        split(for: slot, beside: anchor, in: room, shown: shown)
        shown = nil
      } else {
        join(slot, beside: anchor, axis: layout == .columns ? .columns : .rows)
      }
      anchor = slot
    }
    return true
  }

  @discardableResult
  public mutating func insert(
    _ slot: Int, beside focused: Int?, layout: TileLayout, in room: Room, shown: LayoutTree? = nil
  ) -> Bool {
    sync(slots + [slot], beside: focused, layout: layout, in: room, shown: shown)
  }

  @discardableResult
  public mutating func remove(_ gone: Set<Int>, layout: TileLayout, in room: Room) -> Bool {
    sync(slots.filter { !gone.contains($0) }, beside: nil, layout: layout, in: room)
  }

  private mutating func split(for slot: Int, beside anchor: Int?, in room: Room, shown: LayoutTree?)
  {
    let slots = self.slots
    guard let target = anchor.flatMap({ slots.contains($0) ? $0 : nil }) ?? slots.last else {
      root = Split(axis: room.canvas.longerAxis, isAutomatic: true, slots: [slot])
      return
    }
    // A split the user made and that now holds only this tile keeps its direction, at the root
    // (#507) or nested (#611).
    if root.joinLoneTile(target, with: slot) { return }
    let cell = shown?.cell(of: target, in: room) ?? cell(of: target, in: room) ?? room.canvas
    root.replace(
      target,
      with: .split(
        Split(axis: cell.longerAxis, isAutomatic: true, slots: [target, slot])))
    root.unwrap()
  }

  private mutating func join(_ slot: Int, beside anchor: Int?, axis: Axis) {
    // The direction Dwindle gave a tree without neighbors means nothing to this layout.
    if root.isAutomatic, root.slots.count < 2 {
      root.axis = axis
      root.isAutomatic = false
    }
    if let anchor, root.insertSibling(slot, after: anchor) { return }
    root.children.append(Child(weight: root.averageWeight, node: .leaf(slot)))
  }

  func cell(of slot: Int, in room: Room) -> Cell? {
    root.cells(in: room.tightened(for: root)).first { $0.slot == slot }?.cell
  }

  /// Give a slot's place to another one.
  @discardableResult
  public mutating func replace(_ slot: Int, with new: Int) -> Bool {
    guard !root.contains(new) else { return false }
    return root.replace(slot, with: .leaf(new))
  }

  @discardableResult
  public mutating func swap(_ first: Int, _ second: Int) -> Bool {
    guard first != second, root.contains(first), root.contains(second) else { return false }
    root.rename { $0 == first ? second : $0 == second ? first : $0 }
    root.mergeVacancies()
    return true
  }

  // MARK: Structure

  /// Put a tile on one side of all the others, across the whole area. Alone it has no other side.
  @discardableResult
  public mutating func dock(_ slot: Int, toward direction: Direction) -> Bool {
    guard root.slots.count > 1 else { return false }
    return snap(slot, to: .half(direction))
  }

  /// Put a tile on one side of another, in its split when the direction matches, else in a new one.
  @discardableResult
  public mutating func nest(_ slot: Int, beside target: Int, toward direction: Direction) -> Bool {
    var next = root
    guard slot != target, root.contains(target), next.take(slot) else { return false }
    next.unwrap()
    next.insert(slot, beside: target, toward: direction)
    root = next
    return true
  }

  /// Flip the outermost direction on screen. The user chose it, so it no longer follows the shape.
  public mutating func toggleAxis(among visible: Set<Int>? = nil) {
    root.unwrap()
    root.toggleAxis(among: visible ?? Set(slots))
  }

  /// Whether both trees nest the same slots in the same directions. Weights may differ.
  public func hasSameShape(as other: LayoutTree) -> Bool { root.hasSameShape(as: other.root) }
}

// MARK: - Nodes

struct Child: Equatable, Sendable {
  /// Large enough for any extent in points, small enough that sums and products cannot overflow.
  static let weights = 1...1_000_000
  var weight: Int
  var node: Node
}

enum Node: Equatable, Sendable {
  case leaf(Int)
  case split(Split)
}

/// A nested split has at least two children, except one the user made that was left with one tile.
/// The root may also be empty, hold a lone tile, or keep the user's direction around one split.
struct Split: Equatable, Sendable {
  var axis: Axis
  /// Dwindle chose the axis from the shape, so it may choose again when the shape changes.
  var isAutomatic: Bool
  var children: [Child]
}

extension Split {
  init(axis: Axis, isAutomatic: Bool, slots: [Int]) {
    self.init(
      axis: axis, isAutomatic: isAutomatic,
      children: slots.map { Child(weight: 1, node: .leaf($0)) })
  }

  /// Two halves in a direction the user chose.
  init(_ node: Node, beside other: Node, toward direction: Direction) {
    let nodes = direction.isBackward ? [node, other] : [other, node]
    self.init(
      axis: direction.axis, isAutomatic: false, children: nodes.map { Child(weight: 1, node: $0) })
  }

  var slots: [Int] {
    children.flatMap(\.node.slots)
  }

  var onlySplit: Split? {
    guard children.count == 1, case .split(let split) = children[0].node else { return nil }
    return split
  }

  /// Weights may be on the scale of points after a resize. A new sibling must match them.
  var averageWeight: Int {
    children.isEmpty ? 1 : max(1, children.reduce(0) { $0 + $1.weight } / children.count)
  }

  func contains(_ slot: Int) -> Bool { children.contains { $0.node.contains(slot) } }

  func hasSameShape(as other: Split) -> Bool {
    axis == other.axis && children.count == other.children.count
      && zip(children, other.children).allSatisfy { mine, theirs in
        switch (mine.node, theirs.node) {
        case (.leaf(let mine), .leaf(let theirs)): mine == theirs
        case (.split(let mine), .split(let theirs)): mine.hasSameShape(as: theirs)
        default: false
        }
      }
  }

  mutating func unwrap() {
    while let inner = onlySplit { self = inner }
  }

  /// Flip the innermost split that holds all of these.
  mutating func toggleAxis(among visible: Set<Int>) {
    let holding = children.indices.filter { !visible.isDisjoint(with: children[$0].node.slots) }
    if holding.count == 1, case .split(var split) = children[holding[0]].node {
      split.toggleAxis(among: visible)
      children[holding[0]].node = .split(split)
      return
    }
    axis = axis.other
    isAutomatic = false
  }

  /// Run a change on each nested split until one reports success.
  private mutating func firstNested(_ change: (inout Split) -> Bool) -> Bool {
    for index in children.indices {
      guard case .split(var split) = children[index].node else { continue }
      if change(&split) {
        children[index].node = .split(split)
        return true
      }
    }
    return false
  }

  func index(ofLeaf slot: Int) -> Int? { children.firstIndex { $0.node == .leaf(slot) } }

  mutating func rename(_ name: (Int) -> Int) {
    for index in children.indices {
      switch children[index].node {
      case .leaf(let slot): children[index].node = .leaf(name(slot))
      case .split(var split):
        split.rename(name)
        children[index].node = .split(split)
      }
    }
  }

  @discardableResult
  mutating func replace(_ slot: Int, with node: Node) -> Bool {
    if let index = index(ofLeaf: slot) {
      children[index].node = node
      return true
    }
    return firstNested { $0.replace(slot, with: node) }
  }

  mutating func joinLoneTile(_ target: Int, with slot: Int) -> Bool {
    if !isAutomatic, children.count == 1, children[0].node == .leaf(target) {
      children.append(Child(weight: children[0].weight, node: .leaf(slot)))
      return true
    }
    return firstNested { $0.joinLoneTile(target, with: slot) }
  }

  mutating func insertSibling(_ slot: Int, after anchor: Int) -> Bool {
    if let index = index(ofLeaf: anchor) {
      children.insert(Child(weight: averageWeight, node: .leaf(slot)), at: index + 1)
      return true
    }
    return firstNested { $0.insertSibling(slot, after: anchor) }
  }

  @discardableResult
  mutating func insert(_ slot: Int, beside target: Int, toward direction: Direction) -> Bool {
    guard let index = index(ofLeaf: target) else {
      return firstNested { $0.insert(slot, beside: target, toward: direction) }
    }
    if axis == direction.axis {
      children.insert(
        Child(weight: averageWeight, node: .leaf(slot)),
        at: direction.isBackward ? index : index + 1)
      isAutomatic = false
    } else {
      let pair = Split(.leaf(slot), beside: .leaf(target), toward: direction)
      // A direction chosen now replaces the one kept for a lone tile.
      if children.count == 1 { self = pair } else { children[index].node = .split(pair) }
    }
    return true
  }

  /// Remove a leaf the user is moving, and splits left with one child by that. An empty place goes
  /// with the last tile beside it.
  mutating func take(_ slot: Int) -> Bool {
    if let index = index(ofLeaf: slot) {
      children.remove(at: index)
      return true
    }
    for index in children.indices {
      guard case .split(var split) = children[index].node, split.take(slot) else { continue }
      switch split.children.count {
      case 0: children.remove(at: index)
      case 1 where split.isVacant(0): children.remove(at: index)
      case 1: children[index].node = split.children[0].node
      default: children[index].node = .split(split)
      }
      return true
    }
    return false
  }

  // MARK: Leaving tiles

  /// The root without the slots that left.
  func retaining(_ kept: Set<Int>, in room: Room, turning: Bool) -> Split {
    var next = pruned(kept, in: room.canvas, unit: room.unit, turning: turning)
    let shrank = next.children.count < children.count
    if let inner = next.onlySplit {
      // Columns keeps the root the user chose, so the next tile joins it beside this stack.
      if turning || next.isAutomatic || inner.axis == next.axis { next = inner }
    } else if next.children.count == 1, turning, shrank, next.isAutomatic {
      next.axis = room.canvas.longerAxis
    }
    return next
  }

  private func pruned(_ kept: Set<Int>, in cell: Cell, unit: Int, turning: Bool) -> Split {
    var next = self
    next.children = zip(children, cells(in: cell, unit: unit)).compactMap { child, cell in
      child.node.retaining(kept, in: cell, unit: unit, turning: turning).map {
        Child(weight: child.weight, node: $0)
      }
    }
    // Only tiles that gained space may turn. Those elsewhere keep what the user is looking at.
    if turning, next.children.count < children.count { next.turnChildren(in: cell, unit: unit) }
    return next
  }

  fileprivate func retainingNested(_ kept: Set<Int>, in cell: Cell, unit: Int, turning: Bool)
    -> Node?
  {
    let next = pruned(kept, in: cell, unit: unit, turning: turning)
    guard next.slots.contains(where: { $0 >= 0 }) else { return nil }
    guard next.children.count < 2 else { return .split(next) }
    guard let last = next.children.first?.node else { return nil }
    // Dwindle keeps a direction the user chose for the next tile (#611).
    if case .leaf = last, turning, !isAutomatic { return .split(next) }
    return last
  }

  /// Choose the axis of automatic splits again, outermost first.
  private mutating func turnChildren(in cell: Cell, unit: Int) {
    for (index, cell) in cells(in: cell, unit: unit).enumerated() {
      guard case .split(var split) = children[index].node else { continue }
      if split.isAutomatic { split.axis = cell.longerAxis }
      split.turnChildren(in: cell, unit: unit)
      children[index].node = .split(split)
    }
  }
}

extension Node {
  var slots: [Int] {
    switch self {
    case .leaf(let slot): [slot]
    case .split(let split): split.slots
    }
  }

  func contains(_ slot: Int) -> Bool {
    switch self {
    case .leaf(let leaf): leaf == slot
    case .split(let split): split.contains(slot)
    }
  }

  fileprivate func retaining(_ kept: Set<Int>, in cell: Cell, unit: Int, turning: Bool) -> Node? {
    switch self {
    case .leaf(let slot): kept.contains(slot) ? self : nil
    case .split(let split): split.retainingNested(kept, in: cell, unit: unit, turning: turning)
    }
  }
}

extension Axis {
  var other: Axis { self == .columns ? .rows : .columns }
}

// MARK: - Saved form

/// A saved tree is checked as it is read. A damaged one is refused, never repaired by guessing.
/// The words are independent of the labels in the UI.
extension LayoutTree: Codable {
  public init(from decoder: any Decoder) throws {
    root = try Split(from: decoder)
    func reject(_ reason: String) -> DecodingError {
      .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: reason))
    }
    if root.isAutomatic, root.onlySplit != nil { throw reject("Automatic root around one split") }
    let slots = root.slots
    guard Set(slots).count == slots.count else { throw reject("Duplicate slot") }
    if !slots.isEmpty, self.slots.isEmpty { throw reject("Only empty places") }
  }

  public func encode(to encoder: any Encoder) throws { try root.encode(to: encoder) }
}

private enum Key: String, CodingKey { case weight, slot, axis, automatic, children }
private enum AxisWord: String, Codable { case columns, rows }

extension Split: Codable {
  init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: Key.self)
    axis = try values.decode(AxisWord.self, forKey: .axis) == .columns ? .columns : .rows
    // Without a known origin the direction is kept, as if the user had chosen it.
    isAutomatic = try values.decodeIfPresent(Bool.self, forKey: .automatic) ?? false
    children = try values.decode([Child].self, forKey: .children)
  }

  func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: Key.self)
    try values.encode(axis == .columns ? AxisWord.columns : .rows, forKey: .axis)
    if isAutomatic { try values.encode(true, forKey: .automatic) }
    try values.encode(children, forKey: .children)
  }
}

extension Child: Codable {
  init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: Key.self)
    weight = try values.decode(Int.self, forKey: .weight)
    func check(_ valid: Bool, _ key: Key, _ reason: String) throws {
      if !valid {
        throw DecodingError.dataCorruptedError(forKey: key, in: values, debugDescription: reason)
      }
    }
    try check(Child.weights.contains(weight), .weight, "Weight out of range")
    guard !values.contains(.slot) else {
      try check(!values.contains(.children), .slot, "Both a tile and a split")
      node = .leaf(try values.decode(Int.self, forKey: .slot))
      return
    }
    let split = try Split(from: decoder)
    try check(!split.children.isEmpty, .children, "Empty nested split")
    let keepsDirection = !split.isAutomatic && split.onlySplit == nil
    try check(split.children.count > 1 || keepsDirection, .children, "Needless nested split")
    node = .split(split)
  }

  func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: Key.self)
    try values.encode(weight, forKey: .weight)
    switch node {
    case .leaf(let slot): try values.encode(slot, forKey: .slot)
    case .split(let split): try split.encode(to: encoder)
    }
  }
}
