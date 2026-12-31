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
  /// How far from the window the pointer can be in a drag. No window covers the menu bar, but the
  /// pointer goes there, and it is up to 20 ms older than the frame.
  private static let reach: CGFloat = 100

  let slot: Int
  let before: CGRect
  let after: CGRect
  /// Where the pointer was when the button was last seen down. Nil if that was not at the window. Then
  /// the user held something else, and an edge of a display that it was at says nothing about this one.
  let pointer: CGPoint?
  let kind: Kind

  init?(slot: Int, from before: CGRect, to after: CGRect, pointer: CGPoint? = nil) {
    self.slot = slot
    // An app can make its window smaller on the way to another display, and it shrinks away from the
    // pointer then.
    let held = CGRect(
      x: after.minX, y: after.minY, width: max(before.width, after.width),
      height: max(before.height, after.height)
    ).insetBy(dx: -Self.reach, dy: -Self.reach)
    self.pointer = pointer.flatMap { held.contains($0) ? $0 : nil }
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

  /// The side of a tile that a point is close to, or nil in its middle.
  static func side(of point: CGPoint, in tile: CGRect) -> Direction? {
    let distances: [(Direction, CGFloat)] = [
      (.left, (point.x - tile.minX) / tile.width), (.right, (tile.maxX - point.x) / tile.width),
      (.up, (point.y - tile.minY) / tile.height), (.down, (tile.maxY - point.y) / tile.height),
    ]
    return distances.filter { $0.1 < 0.25 }.min { $0.1 < $1.1 }?.0
  }
}
