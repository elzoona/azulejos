import CoreGraphics

/// The part of a display that a window is snapped to.
public enum Snap: Equatable, Sendable {
  case half(Direction)
  /// At the left or right, and at the top or bottom.
  case quarter(Direction, Direction)
  case whole
}

/// Empty places. A tile that gets half of a display with nothing to fill the other half leaves an
/// empty place there. It is a leaf with a negative ID, so it takes part in sizes and gaps like any
/// other. The next window fills the largest one.
///
/// A split never holds only empty places, and neither does the tree.
extension LayoutTree {
  var vacancies: [Int] { root.slots.filter { $0 < 0 } }

  /// The frames of tiles and of empty places.
  func places(in room: Room) -> [TileFrame] {
    let room = room.tightened(for: root)
    return root.cells(in: room).map { TileFrame(slot: $0.slot, frame: room.frame(of: $0.cell)) }
  }

  func largestVacancy(in room: Room) -> Int? {
    let cells = root.cells(in: room.tightened(for: root)).filter { $0.slot < 0 }
    // The first of equal ones.
    return cells.reversed().max {
      $0.cell.width * $0.cell.height < $1.cell.width * $1.cell.height
    }?.slot
  }

  mutating func removeVacancies() {
    for vacancy in vacancies { _ = root.take(vacancy) }
    if !root.children.isEmpty { root.unwrap() }
  }

  /// Give a tile a part of the area. If there are empty places already, the user is placing windows
  /// one by one, so the others stay where they are if the part is free. Otherwise they share the
  /// rest. Only a part that nobody can fill is left empty. `whole` is for `Tiling`.
  @discardableResult
  public mutating func snap(_ slot: Int, to part: Snap) -> Bool {
    guard slots.contains(slot), part != .whole else { return false }
    var rest = self
    var next = (vacancies.min() ?? 0) - 1
    func vacancy() -> Node {
      defer { next -= 1 }
      return .leaf(next)
    }
    if vacancies.isEmpty {
      _ = rest.root.take(slot)
      rest.root.unwrap()
    } else {
      rest.root.replace(slot, with: vacancy())
      rest.root.mergeVacancies()
      if !rest.slots.isEmpty, rest.root.fill(part, with: slot, beside: vacancy) {
        self = rest
        return true
      }
      rest.removeVacancies()
    }
    let others = rest.root.children.count == 1 ? rest.root.children[0].node : .split(rest.root)
    let isAlone = rest.slots.isEmpty
    switch part {
    case .whole: break
    case .half(let side):
      root = Split(.leaf(slot), beside: isAlone ? vacancy() : others, toward: side)
    case .quarter(let side, let end):
      if rest.root.children.count > 1 {
        // The outermost tile at that corner shares its half with the new one.
        let (along, across) = rest.root.axis == side.axis ? (side, end) : (end, side)
        let corner = rest.root.children.remove(at: rest.root.index(at: along)).node
        let left =
          rest.root.children.count == 1 ? rest.root.children[0].node : .split(rest.root)
        root = Split(
          .split(Split(.leaf(slot), beside: corner, toward: across)), beside: left, toward: along)
      } else {
        root = Split(
          .split(Split(.leaf(slot), beside: vacancy(), toward: end)),
          beside: isAlone ? vacancy() : others, toward: side)
      }
    }
    return true
  }
}

extension Split {
  /// The outermost child that way.
  fileprivate func index(at side: Direction) -> Int { side.isBackward ? 0 : children.count - 1 }

  func isVacant(_ index: Int) -> Bool {
    if case .leaf(let slot) = children[index].node { slot < 0 } else { false }
  }

  /// Put a tile into a part that is empty. Returns false if it is not.
  fileprivate mutating func fill(
    _ part: Snap, with slot: Int, beside vacancy: () -> Node
  ) -> Bool {
    guard children.count > 1 else { return false }
    switch part {
    case .whole: return false
    case .half(let side):
      guard side.axis == axis, isVacant(index(at: side)) else { return false }
      children[index(at: side)].node = .leaf(slot)
    case .quarter(let side, let end):
      let (along, across) = axis == side.axis ? (side, end) : (end, side)
      let index = index(at: along)
      if isVacant(index) {
        children[index].node = .split(
          Split(.leaf(slot), beside: vacancy(), toward: across))
      } else if case .split(var corner) = children[index].node, corner.axis == across.axis,
        corner.isVacant(corner.index(at: across))
      {
        corner.children[corner.index(at: across)].node = .leaf(slot)
        children[index].node = .split(corner)
      } else {
        return false
      }
    }
    return true
  }

  /// A split of empty places only is one empty place.
  mutating func mergeVacancies() {
    for index in children.indices {
      guard case .split(var split) = children[index].node else { continue }
      split.mergeVacancies()
      let slots = split.slots
      children[index].node = slots.allSatisfy { $0 < 0 } ? .leaf(slots[0]) : .split(split)
    }
  }
}

extension Gesture {
  /// How close to an edge of a display the pointer has to be.
  private static let reach: CGFloat = 6
  /// How far a corner reaches along the edges.
  private static let corner: CGFloat = 40

  /// What a window gets when the pointer is taken to an edge of a display: a quarter in a corner, all
  /// of the display in the middle third of the top, and otherwise that half. Nil away from the
  /// edges.
  ///
  /// At the top the whole menu bar counts. Without one it has to be the very edge, since title bars
  /// of the upper tiles are close to it.
  static func snap(at point: CGPoint, of display: Display) -> Snap? {
    let bounds = display.bounds
    let isTop = point.y < max(display.area.minY, bounds.minY + 1)
    guard
      isTop || point.x < bounds.minX + reach || point.x >= bounds.maxX - reach
        || point.y >= bounds.maxY - reach
    else { return nil }
    let side: Direction? =
      point.x < bounds.minX + corner ? .left : point.x >= bounds.maxX - corner ? .right : nil
    let end: Direction? =
      isTop || point.y < bounds.minY + corner
      ? .up : point.y >= bounds.maxY - corner ? .down : nil
    switch (side, end) {
    case (let side?, let end?): return .quarter(side, end)
    case (let side?, nil): return .half(side)
    case (nil, .up): return abs(point.x - bounds.midX) <= bounds.width / 6 ? .whole : .half(.up)
    default: return .half(.down)
    }
  }
}

extension Room {
  /// The frame of a snapped float. It has the gaps of the tiles.
  func frame(of part: Snap) -> CGRect {
    func half(_ cell: Cell, _ side: Direction) -> Cell {
      let first = cell.extent(side.axis) / 2
      return side.isBackward
        ? cell.part(side.axis, from: 0, length: first)
        : cell.part(side.axis, from: first, length: cell.extent(side.axis) - first)
    }
    return switch part {
    case .whole: bounds
    case .half(let side): frame(of: half(canvas, side))
    case .quarter(let side, let end): frame(of: half(half(canvas, side), end))
    }
  }
}
