import CoreGraphics

/// Space between tiles and at each edge of a display, in points. Fractions are dropped.
public struct Gaps: Equatable, Sendable {
  public var inner: CGFloat
  public var top: CGFloat
  public var left: CGFloat
  public var bottom: CGFloat
  public var right: CGFloat

  public init(
    inner: CGFloat = 0, top: CGFloat = 0, left: CGFloat = 0, bottom: CGFloat = 0,
    right: CGFloat = 0
  ) {
    self.inner = inner
    self.top = top
    self.left = left
    self.bottom = bottom
    self.right = right
  }

  public init(inner: CGFloat = 0, edges: CGFloat) {
    self.init(inner: inner, top: edges, left: edges, bottom: edges, right: edges)
  }
}

/// The whole points tiles may use on one display, and the gap between them.
///
/// The tree divides a canvas that is half a gap larger on every side, then each tile gives half a
/// gap back. So the tree needs no knowledge of gaps, and any two neighbors are exactly one apart.
public struct Room: Equatable, Sendable {
  /// No display is near this size. It keeps the arithmetic far from overflow.
  static let limit: CGFloat = 100_000
  /// Edge gaps give way before the room gets smaller than this.
  private static let least = (width: 320, height: 240)

  let usable: Cell
  let gap: Int

  /// Nil if no whole point is left or a value cannot be used.
  public init?(area: CGRect, gaps: Gaps) {
    let points = [area.minX, area.minY, area.maxX, area.maxY]
    let spaces = [gaps.inner, gaps.top, gaps.left, gaps.bottom, gaps.right]
    guard points.allSatisfy({ $0.isFinite && abs($0) <= Self.limit }),
      spaces.allSatisfy({ (0...Self.limit).contains($0) })
    else { return nil }
    func span(_ start: CGFloat, _ end: CGFloat, _ lead: CGFloat, _ trail: CGFloat, _ least: Int)
      -> (start: Int, length: Int)
    {
      // A display with a fractional scale can end between points. Stay inside it.
      let (start, end) = (Int(start.rounded(.up)), Int(end.rounded(.down)))
      let (lead, trail) = (Int(lead), Int(trail))
      let spare = max(0, end - start - least)
      guard lead + trail > spare else { return (start + lead, end - start - lead - trail) }
      let kept = lead * spare / (lead + trail)
      return (start + kept, end - start - spare)
    }
    let x = span(area.minX, area.maxX, gaps.left, gaps.right, Self.least.width)
    let y = span(area.minY, area.maxY, gaps.top, gaps.bottom, Self.least.height)
    guard x.length > 0, y.length > 0 else { return nil }
    usable = Cell(x: x.start, y: y.start, width: x.length, height: y.length)
    gap = Int(gaps.inner)
  }

  private init(usable: Cell, gap: Int) {
    self.usable = usable
    self.gap = gap
  }

  public var bounds: CGRect { usable.rect }

  /// The smallest cell that leaves its tile one point.
  var unit: Int { gap + 1 }

  private var lead: Int { gap / 2 }

  var canvas: Cell { cell(around: usable) }

  /// The cell whose tile has this frame.
  func cell(around frame: Cell) -> Cell {
    Cell(
      x: frame.x - lead, y: frame.y - lead, width: frame.width + gap, height: frame.height + gap)
  }

  /// The same room with a gap that leaves every tile a point. Many tiles on a small display would
  /// otherwise be squeezed out by the gaps alone.
  func tightened(for root: Split) -> Room {
    let gaps = Axis.allCases.compactMap { axis -> Int? in
      let count = root.extent(along: axis) { _ in 1 }
      return count > 1 ? max(0, usable.extent(axis) - count) / (count - 1) : nil
    }
    return Room(usable: usable, gap: min(gap, gaps.min() ?? gap))
  }

  /// If there are more tiles than points some cells are empty. They still start inside the area, so
  /// their tiles overlap by a point but stay on the display.
  func frame(of cell: Cell) -> CGRect {
    Cell(
      x: cell.x + lead, y: cell.y + lead, width: max(1, cell.width - gap),
      height: max(1, cell.height - gap)
    ).rect
  }
}

/// A rectangle in whole points.
struct Cell: Equatable, Sendable {
  var x: Int
  var y: Int
  var width: Int
  var height: Int

  init(x: Int, y: Int, width: Int, height: Int) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  /// The nearest whole points. Nil for a frame that cannot be a window's.
  init?(_ rect: CGRect) {
    let points = [rect.minX, rect.minY, rect.maxX, rect.maxY]
    guard points.allSatisfy({ $0.isFinite && abs($0) <= 10 * Room.limit }) else { return nil }
    let edges = points.map { Int($0.rounded()) }
    self.init(x: edges[0], y: edges[1], width: edges[2] - edges[0], height: edges[3] - edges[1])
  }

  var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
  var longerAxis: Axis { height > width ? .rows : .columns }

  func start(_ axis: Axis) -> Int { axis == .columns ? x : y }
  func extent(_ axis: Axis) -> Int { axis == .columns ? width : height }
  func end(_ axis: Axis) -> Int { start(axis) + extent(axis) }

  func union(_ other: Cell) -> Cell {
    let (left, top) = (min(x, other.x), min(y, other.y))
    return Cell(
      x: left, y: top, width: max(x + width, other.x + other.width) - left,
      height: max(y + height, other.y + other.height) - top)
  }

  func part(_ axis: Axis, from offset: Int, length: Int) -> Cell {
    axis == .columns
      ? Cell(x: x + offset, y: y, width: length, height: height)
      : Cell(x: x, y: y + offset, width: width, height: length)
  }
}
