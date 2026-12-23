import CoreGraphics

public struct Display: Equatable, Sendable {
  public let id: UInt32
  public let area: CGRect
  public init(id: UInt32, area: CGRect) {
    self.id = id
    self.area = area
  }
}

public struct Placement: Equatable, Sendable {
  public let slot: Int
  public let display: UInt32
  public let window: WindowSample
  public let target: CGRect
}

public enum Axis: String, CaseIterable, Sendable {
  case columns = "Columns"
  case rows = "Rows"
}

/// Keep a slot's home display across temporary disconnections, and its place while it is set aside.
public struct Layout: Sendable {
  private var homes: [Int: UInt32] = [:]
  public private(set) var order: [Int] = []
  public private(set) var focus: Int?
  public var weights: [Int: CGFloat] = [:]
  public init() {}

  public mutating func update(_ slots: [Slot], displays: [Display], focused: UInt32?) {
    let ids = Set(slots.map(\.id))
    order.removeAll { !ids.contains($0) }
    weights = weights.filter { ids.contains($0.key) }
    homes = homes.filter { ids.contains($0.key) }
    if let focus, !ids.contains(focus) { self.focus = nil }
    for slot in slots {
      if !order.contains(slot.id) { order.append(slot.id) }
      if let focused, slot.binding?.id == focused { focus = slot.id }
      if homes[slot.id] == nil {
        homes[slot.id] = closest(slot.lastSeen.frame, displays)?.id
      }
    }
  }

  private func closest(_ frame: CGRect, _ displays: [Display]) -> Display? {
    func overlap(_ display: Display) -> CGFloat {
      let rect = display.area.intersection(frame)
      return rect.isNull ? 0 : rect.width * rect.height
    }
    return displays.max { overlap($0) < overlap($1) }
  }

  public func plan(_ slots: [Slot], displays: [Display], axis: Axis, gap: CGFloat) -> [Placement] {
    guard gap.isFinite, gap >= 0 else { return [] }
    return displays.flatMap { display -> [Placement] in
      let group = order.compactMap { id in slots.first { $0.id == id } }.filter { slot in
        guard slot.keepsTile else { return false }
        let home = displays.first { $0.id == homes[slot.id] }
        return (home ?? closest(slot.lastSeen.frame, displays))?.id == display.id
      }
      guard !group.isEmpty else { return [] }
      let area = display.area.insetBy(dx: gap, dy: gap)
      let horizontal = axis == .columns
      let length = (horizontal ? area.width : area.height) - gap * CGFloat(group.count - 1)
      let shares = group.map { weights[$0.id] ?? 1 }
      let total = shares.reduce(0, +)
      guard area.width > 0, area.height > 0, length > 0, total.isFinite,
        shares.allSatisfy({ $0 > 0 })
      else { return [] }
      var sum: CGFloat = 0
      var start: CGFloat = 0
      var result: [Placement] = []
      for (index, slot) in group.enumerated() {
        sum += shares[index]
        let end = index == group.count - 1 ? length : (length * sum / total).rounded()
        guard end > start else { return [] }
        var frame = area
        let offset = start + gap * CGFloat(index)
        if horizontal {
          frame.origin.x += offset
          frame.size.width = end - start
        } else {
          frame.origin.y += offset
          frame.size.height = end - start
        }
        start = end
        if let window = slot.binding {
          result.append(
            Placement(slot: slot.id, display: display.id, window: window, target: frame))
        }
      }
      return result
    }
  }
}
