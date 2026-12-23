import CoreGraphics

/// What the user did to a window with the pointer, read from its frames before and after.
///
/// Only a window that changed while a mouse button was down can have one. Anything else is the app
/// or the window server, and the window goes back to its tile.
struct Gesture: Equatable, Sendable {
  enum Kind: Equatable, Sendable { case moved, resized }

  /// How long after the button was last seen down a change still counts as the user's.
  static let memory = Duration.seconds(1)
  /// Less than this is a click with an unsteady hand or an app rounding its frame.
  private static let least: CGFloat = 6

  let slot: Int
  let before: CGRect
  let after: CGRect
  /// Where the pointer was when the button was last seen down.
  let pointer: CGPoint?
  let kind: Kind

  init?(slot: Int, from before: CGRect, to after: CGRect, pointer: CGPoint? = nil) {
    self.slot = slot
    self.pointer = pointer
    self.before = before
    self.after = after
    func carried(_ start: CGFloat, _ end: CGFloat) -> Bool {
      min(start, end) >= Self.least || max(start, end) <= -Self.least
    }
    // An app may also resize a window that is dragged to another display. Both edges went the same
    // way, so it was still a move (#429).
    if carried(after.minX - before.minX, after.maxX - before.maxX)
      || carried(after.minY - before.minY, after.maxY - before.maxY)
    {
      kind = .moved
    } else if abs(after.width - before.width) >= Self.least
      || abs(after.height - before.height) >= Self.least
    {
      kind = .resized
    } else {
      return nil
    }
  }

  /// The tile with the edges moved as the user moved those of the window. An app may keep its window
  /// smaller or larger than its tile, and that difference is not part of the gesture.
  func applied(to tile: CGRect) -> CGRect {
    let x = tile.minX + after.minX - before.minX
    let y = tile.minY + after.minY - before.minY
    return CGRect(
      x: x, y: y, width: max(0, tile.maxX + after.maxX - before.maxX - x),
      height: max(0, tile.maxY + after.maxY - before.maxY - y))
  }

  /// How close to an edge of a display the pointer has to be.
  private static let reach: CGFloat = 6

  /// The edge of a display that the pointer was taken to, or nil. In a corner the sides go first. At
  /// the top the whole menu bar counts. Without one it has to be the very edge, since title bars of
  /// the upper tiles are close to it.
  static func edge(at point: CGPoint, of display: Display) -> Direction? {
    let bounds = display.bounds
    if point.x < bounds.minX + reach { return .left }
    if point.x >= bounds.maxX - reach { return .right }
    if point.y < max(display.area.minY, bounds.minY + 1) { return .up }
    return point.y >= bounds.maxY - reach ? .down : nil
  }

  /// How far a corner reaches along the sides.
  static let corner: CGFloat = 40

  /// The side of a tile that a point is close to, or nil in its middle.
  static func side(of point: CGPoint, in tile: CGRect) -> Direction? {
    let distances: [(Direction, CGFloat)] = [
      (.left, (point.x - tile.minX) / tile.width), (.right, (tile.maxX - point.x) / tile.width),
      (.up, (point.y - tile.minY) / tile.height), (.down, (tile.maxY - point.y) / tile.height),
    ]
    return distances.filter { $0.1 < 0.25 }.min { $0.1 < $1.1 }?.0
  }
}

extension Room {
  /// What a float gets when the pointer is taken to an edge: a quarter in a corner, all of the display
  /// at the top, and otherwise that half. Nil away from the edges. It has the gaps of the tiles.
  func snapped(at pointer: CGPoint, of display: Display) -> CGRect? {
    guard let edge = Gesture.edge(at: pointer, of: display) else { return nil }
    let bounds = display.bounds
    func half(_ cell: Cell, _ axis: Axis, isFirst: Bool) -> Cell {
      let first = cell.extent(axis) / 2
      return isFirst
        ? cell.part(axis, from: 0, length: first)
        : cell.part(axis, from: first, length: cell.extent(axis) - first)
    }
    let isTop = pointer.y < max(display.area.minY, bounds.minY + Gesture.corner)
    let isBottom = pointer.y >= bounds.maxY - Gesture.corner
    let isLeft = pointer.x < bounds.minX + Gesture.corner
    let isRight = pointer.x >= bounds.maxX - Gesture.corner
    var cell = canvas
    if edge == .left || edge == .right || isLeft || isRight {
      cell = half(cell, .columns, isFirst: isLeft)
      if isTop || isBottom { cell = half(cell, .rows, isFirst: isTop) }
    } else if edge == .down {
      cell = half(cell, .rows, isFirst: false)
    }
    return frame(of: cell)
  }
}
