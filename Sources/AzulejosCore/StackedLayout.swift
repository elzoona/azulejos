import CoreGraphics

/// The Stacked layout. Every window has the same size, and each place is a step further right and
/// down than the one before it. The one with focus is in front, because macOS puts it there.
///
/// macOS decides which windows are in front of others, and nothing public changes that without
/// giving them focus. So every order has to work. Of equal frames on a diagonal each one keeps its
/// top right and bottom left corner, a step wide and high, whatever is in front of it: those before
/// it end above and to the left of these, and those after it start below and to the right. That fails
/// with steps in one direction only, or with frames of different sizes. And because the places do not
/// depend on the focus, a change of focus writes nothing.
struct Cascade {
  /// About a title bar.
  static let strip = 28
  /// Less is hard to hit. It is also more than the 8 points by which remembered places may differ.
  static let least = 10
  /// All steps together take at most this part of the display.
  static let part = 6

  private let origin: (x: Int, y: Int)
  private let size: (width: Int, height: Int)
  /// Windows after these share the last one.
  let places: Int
  /// Between two places.
  let step: (x: Int, y: Int)

  /// `minimums` are sizes that windows did not go below. All windows get the largest of them, so that
  /// none covers another one's corner, and the steps share what is left.
  init(_ count: Int, minimums: [CGSize], in room: Room) {
    let area = room.usable
    func needed(_ length: Int, _ minimum: KeyPath<CGSize, CGFloat>) -> Int {
      min(length, Int((minimums.map { $0[keyPath: minimum] }.max() ?? 0).rounded(.up)))
    }
    let (width, height) = (needed(area.width, \.width), needed(area.height, \.height))
    func spare(_ length: Int, _ needed: Int) -> Int { min(length / Self.part, length - needed) }
    // If a window needs all of one direction, the steps in the other one are better than none.
    let most = [spare(area.width, width), spare(area.height, height)]
      .filter { $0 >= Self.least }.min().map { $0 / Self.least + 1 }
    let places = max(1, min(count, most ?? 1))
    func divide(_ length: Int, _ needed: Int) -> (step: Int, size: Int) {
      guard places > 1 else { return (0, length) }
      let usual = min(Self.strip, length / Self.part / (places - 1))
      let step = min(usual, spare(length, needed) / (places - 1))
      // What a window needs is given exactly. A terminal would round a point more up again, and then
      // need that. So a few points at the edge can stay free.
      return (step, step < usual ? needed : length - (places - 1) * step)
    }
    let (x, y) = (divide(area.width, width), divide(area.height, height))
    origin = (area.x, area.y)
    self.places = places
    step = (x.step, y.step)
    size = (x.size, y.size)
  }

  func frame(_ index: Int) -> CGRect {
    let place = min(index, places - 1)
    return Cell(
      x: origin.x + place * step.x, y: origin.y + place * step.y, width: size.width,
      height: size.height
    ).rect
  }
}

extension LayoutTree {
  /// The tree only has the order. New windows go to the end, which is the place in front of which
  /// nothing starts, so the title bars of all others show while the new one has focus.
  mutating func syncStack(_ slots: [Int]) -> Bool {
    let (kept, existing) = (Set(slots), self.slots)
    guard kept != Set(existing) else { return false }
    let order = existing.filter(kept.contains) + slots.filter { !existing.contains($0) }
    root = Split(axis: .columns, isAutomatic: order.isEmpty, slots: order)
    return true
  }
}
