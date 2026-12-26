import CoreGraphics

public enum Direction: CaseIterable, Sendable {
  case left, right, up, down

  public var axis: Axis { self == .left || self == .right ? .columns : .rows }
  /// Toward smaller coordinates, which start at the top left.
  var isBackward: Bool { self == .left || self == .up }
}

/// Picks where a direction leads from the frames on screen, not from the tree, so it matches what
/// the user sees even when tiles are resized or temporarily stacked.
public struct Navigation: Equatable, Sendable {
  public struct Tile: Equatable, Sendable {
    public var slot: Int
    public var display: UInt32
    public var frame: CGRect
    /// What the window really covers, if known. It may be smaller than its tile.
    public var window: CGRect?

    public init(slot: Int, display: UInt32, frame: CGRect, window: CGRect? = nil) {
      self.slot = slot
      self.display = display
      self.frame = frame
      self.window = window
    }
  }

  public enum Destination: Equatable, Sendable {
    case tile(Int, display: UInt32)
    case emptyDisplay(UInt32)
  }

  /// Where a tile that leaves its display arrives. `beside` is the closest tile there, nil if none.
  public struct Landing: Equatable, Sendable {
    public var display: UInt32
    public var beside: Int?
    public init(display: UInt32, beside: Int?) {
      self.display = display
      self.beside = beside
    }
  }

  public var displays: [Display]
  /// Tiles in tree order.
  public var tiles: [Tile]
  /// Slots by last focus, the most recent first.
  public var recency: [Int]
  /// Displays in Fullscreen Layout, where all tiles share one frame, or with the Stacked layout, where
  /// they nearly do.
  public var stacked: Set<UInt32>

  public init(
    displays: [Display], tiles: [Tile], recency: [Int] = [], stacked: Set<UInt32> = []
  ) {
    self.displays = displays
    self.tiles = tiles
    self.recency = recency
    self.stacked = stacked
  }

  /// Rounding and small overlaps up to this much do not change which side a tile is on.
  private static let edgeTolerance: CGFloat = 8
  /// Tiles that share no more than this only meet at a corner. A short real edge counts (#525).
  private static let cornerTolerance: CGFloat = 2

  /// Where focus goes from a tile. A neighbor on the same display wins, the nearest edge first and
  /// then the most recent focus. Without one it is the nearest display that way.
  public func destination(from slot: Int, toward direction: Direction) -> Destination? {
    guard let current = tiles.first(where: { $0.slot == slot }) else { return nil }
    let local = tiles.filter { $0.display == current.display && $0.slot != slot }
    let neighbor: Tile?
    if stacked.contains(current.display) {
      neighbor = step(from: current, toward: direction)
    } else {
      neighbor =
        mostRecent(bordering(current, among: local, toward: direction))
        ?? closest(local, to: current.frame, toward: direction)
    }
    if let neighbor { return .tile(neighbor.slot, display: neighbor.display) }
    return crossing(from: current.frame, on: current.display, toward: direction)
  }

  /// Where focus goes from a floating window or an empty display. If nothing lies that way it goes
  /// to the nearest tile, so the key always brings focus back.
  public func destination(
    from frame: CGRect, on display: UInt32? = nil, toward direction: Direction
  ) -> Destination? {
    let center = CGPoint(x: frame.midX, y: frame.midY)
    let home = display ?? displays.first { $0.area.contains(center) }?.id
    if let near = closest(tiles.filter { $0.display == home }, to: frame, toward: direction) {
      return .tile(near.slot, display: near.display)
    }
    if let crossing = crossing(from: frame, on: home, toward: direction) { return crossing }
    let ahead = tiles.map { (tile: $0, reach: Reach(from: frame, to: $0.frame, direction)) }
      .filter { $0.reach.travel > 0 }
      .min {
        ($0.reach.apart, $0.reach.travel, $0.reach.offset)
          < ($1.reach.apart, $1.reach.travel, $1.reach.offset)
      }
    let tile = ahead?.tile ?? nearest(tiles, to: frame)
    return tile.map { .tile($0.slot, display: $0.display) }
  }

  /// Where a tile lands when it moves off its display. Tiles still ahead of it here are ignored:
  /// the caller has already found that the move leaves (see `Tiling.move`).
  public func landing(from slot: Int, toward direction: Direction) -> Landing? {
    guard let current = tiles.first(where: { $0.slot == slot }) else { return nil }
    switch crossing(from: current.frame, on: current.display, toward: direction) {
    case .tile(let slot, let display): return Landing(display: display, beside: slot)
    case .emptyDisplay(let display): return Landing(display: display, beside: nil)
    case nil: return nil
    }
  }

  /// Choose the display first, then a tile on it. Comparing tiles directly could skip a short
  /// display between two tall ones (#356). Comparing whole areas keeps a display in reach when its
  /// tiles sit off to one side (#396).
  private func crossing(from frame: CGRect, on home: UInt32?, toward direction: Direction)
    -> Destination?
  {
    let area = displays.first { $0.id == home }?.area ?? frame
    let others = displays.filter { $0.id != home }
    guard
      let index = Self.closest(others.map(\.area), to: area, toward: direction)
    else { return nil }
    let display = others[index].id
    let there = tiles.filter { $0.display == display }
    let tile =
      stacked.contains(display)
      ? mostRecent(there) ?? there.first
      : closest(there, to: frame, toward: direction) ?? nearest(there, to: frame)
    return tile.map { .tile($0.slot, display: display) } ?? .emptyDisplay(display)
  }

  /// Frames cannot tell stacked tiles apart, so step through them in order. The ends do not wrap and
  /// still lead to the next display.
  private func step(from current: Tile, toward direction: Direction) -> Tile? {
    let stack = tiles.filter { $0.display == current.display }
    guard let index = stack.firstIndex(of: current) else { return nil }
    let next = index + (direction.isBackward ? -1 : 1)
    return stack.indices.contains(next) ? stack[next] : nil
  }

  private func mostRecent(_ tiles: [Tile]) -> Tile? {
    recency.lazy.compactMap { slot in tiles.first { $0.slot == slot } }.first
  }

  /// The tiles that share part of an edge with this one, none further away than another. An app may
  /// keep its window shorter than its tile, and then it does not reach across the hole (#648).
  private func bordering(_ current: Tile, among tiles: [Tile], toward direction: Direction)
    -> [Tile]
  {
    func covered(_ tile: Tile) -> CGRect {
      guard let window = tile.window?.intersection(tile.frame), !window.isEmpty else {
        return tile.frame
      }
      // Only across the direction. A window that is short along it still has its tile's place.
      return direction.axis == .columns
        ? CGRect(
          x: tile.frame.minX, y: window.minY, width: tile.frame.width, height: window.height)
        : CGRect(
          x: window.minX, y: tile.frame.minY, width: window.width, height: tile.frame.height)
    }
    let ahead = tiles.map { tile in
      (tile: tile, reach: Reach(from: covered(current), to: covered(tile), direction))
    }.filter { $0.reach.isAhead && $0.reach.overlap > Self.cornerTolerance }
    let nearest = ahead.map(\.reach.distance).min()
    return ahead.filter { $0.reach.distance == nearest }.map(\.tile)
  }

  private func closest(_ tiles: [Tile], to frame: CGRect, toward direction: Direction) -> Tile? {
    Self.closest(tiles.map(\.frame), to: frame, toward: direction).map { tiles[$0] }
  }

  /// Those beside the frame win, by the nearest edge. Otherwise the one least out of line.
  private static func closest(_ frames: [CGRect], to frame: CGRect, toward direction: Direction)
    -> Int?
  {
    let ahead = frames.enumerated().map {
      (index: $0.offset, reach: Reach(from: frame, to: $0.element, direction))
    }.filter { $0.reach.isAhead }
    let beside = ahead.filter { $0.reach.overlap > edgeTolerance }.min {
      ($0.reach.distance, $0.reach.offset, $0.reach.travel)
        < ($1.reach.distance, $1.reach.offset, $1.reach.travel)
    }
    let diagonal = ahead.min {
      ($0.reach.apart, $0.reach.distance, $0.reach.offset)
        < ($1.reach.apart, $1.reach.distance, $1.reach.offset)
    }
    return (beside ?? diagonal)?.index
  }

  private func nearest(_ tiles: [Tile], to frame: CGRect) -> Tile? {
    func distance(_ tile: Tile) -> CGFloat {
      let (x, y) = (tile.frame.midX - frame.midX, tile.frame.midY - frame.midY)
      return x * x + y * y
    }
    return tiles.min { distance($0) < distance($1) }
  }

  /// Where a frame lies from another one, as if looking in the direction.
  private struct Reach {
    /// From the far edge of the current frame to the near edge of the other.
    let gap: CGFloat
    /// Between the centers along the direction.
    let travel: CGFloat
    /// The shared part across the direction. Negative if there is none.
    let overlap: CGFloat
    /// Between the centers across the direction.
    let offset: CGFloat

    var isAhead: Bool { gap >= -Navigation.edgeTolerance && travel > 0 }
    var distance: CGFloat { max(0, gap) }
    var apart: CGFloat { max(0, -overlap) }

    init(from: CGRect, to: CGRect, _ direction: Direction) {
      let level = direction.axis == .columns
      func along(_ rect: CGRect) -> (start: CGFloat, end: CGFloat) {
        let (start, end) = level ? (rect.minX, rect.maxX) : (rect.minY, rect.maxY)
        return direction.isBackward ? (-end, -start) : (start, end)
      }
      func across(_ rect: CGRect) -> (start: CGFloat, end: CGFloat) {
        level ? (rect.minY, rect.maxY) : (rect.minX, rect.maxX)
      }
      let (here, there) = (along(from), along(to))
      let (side, other) = (across(from), across(to))
      gap = there.start - here.end
      travel = (there.start + there.end - here.start - here.end) / 2
      overlap = min(side.end, other.end) - max(side.start, other.start)
      offset = abs(other.start + other.end - side.start - side.end) / 2
    }
  }
}
