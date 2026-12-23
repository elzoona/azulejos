import CoreGraphics

public struct Display: Equatable, Sendable {
  public let id: UInt32
  public let area: CGRect
  public init(id: UInt32, area: CGRect) {
    self.id = id
    self.area = area
  }
}

public enum Axis: String, CaseIterable, Sendable {
  case columns = "Columns"
  case rows = "Rows"
}

public struct Placement: Equatable, Sendable {
  public let slot: Int
  public let process: ProcessIdentity
  public let display: UInt32
  public let window: WindowSample
  public let target: CGRect
}

/// Which slot is tiled where, on every display.
///
/// Each display has one requested tiling with every slot that belongs there, even while its window
/// is minimized or the display is disconnected. What is on screen is derived from it every time and
/// never written back. So a window that returns finds its place, and a display that returns finds
/// its tree.
public struct Arrangement: Sendable {
  /// The requested tiling of each home display, connected or not.
  public private(set) var tilings: [UInt32: Tiling] = [:]
  public private(set) var homes: [Int: UInt32] = [:]
  /// Where a slot stays while its home display is away. Kept, so that it does not wander.
  private var hosts: [Int: UInt32] = [:]
  /// Slots by last focus, the most recent first.
  public private(set) var recency: [Int] = []
  /// Slots whose window left the desktop. Their siblings fill the space.
  private var aside: Set<Int> = []
  private var layout: TileLayout?
  /// Those given, and those of them that have room for tiles.
  private var given: [Display] = []
  private var displays: [Display] = []
  /// Also those of displays that are away, whose tiles can still close.
  private var rooms: [UInt32: Room] = [:]

  public init() {}

  public var focus: Int? { recency.first }

  /// Take over the slots of the latest read. New ones go beside the tile that had focus last on
  /// their display. `focused` may itself be new, and then the one before it counts.
  public mutating func update(
    _ slots: [Slot], displays: [Display], layout: TileLayout, gap: CGFloat, focused: Int? = nil
  ) {
    if displays != given {
      // A size refused on one display says nothing about another one.
      for id in tilings.keys { tilings[id]?.minimums = [:] }
    }
    given = displays
    self.displays = displays.filter { display in
      let room = Room(area: display.area, gaps: Gaps(inner: gap, edges: gap))
      if let room { rooms[display.id] = room }
      return room != nil
    }
    let present = Set(slots.map(\.id))
    homes = homes.filter { present.contains($0.key) }
    recency.removeAll { !present.contains($0) }
    let known = Set(homes.keys)
    if let focused, known.contains(focused) { focus(on: focused) }

    aside = Set(slots.filter { !$0.keepsTile }.map(\.id))
    let seen = Dictionary(uniqueKeysWithValues: self.displays.map { ($0.id, view($0.id).tree) })
    for slot in slots where homes[slot.id] == nil {
      homes[slot.id] = nearest(to: slot.lastSeen.frame)
    }
    for id in Set(homes.values).union(tilings.keys) {
      guard let room = rooms[id] else { continue }
      var tiling = tilings[id] ?? Tiling()
      let members = slots.map(\.id).filter { homes[$0] == id }
      let visible = tiling.tree.slots.filter { !aside.contains($0) && present.contains($0) }
      tiling.sync(
        members, beside: recency.first(where: visible.contains) ?? visible.last,
        layout: layout, in: room, seen: seen[id])
      tilings[id] = members.isEmpty ? nil : tiling
    }
    if let focused, present.contains(focused) { focus(on: focused) }

    if let old = self.layout, old != layout { rebuild(layout) }
    self.layout = layout
    let connected = Set(self.displays.map(\.id))
    let before = hosts
    hosts = [:]
    for slot in slots {
      guard let home = homes[slot.id], !connected.contains(home) else { continue }
      let host = before[slot.id].flatMap { connected.contains($0) ? $0 : nil }
      hosts[slot.id] = host ?? nearest(to: slot.lastSeen.frame)
    }
  }

  /// Arrange every display again in its current order.
  private mutating func rebuild(_ layout: TileLayout) {
    for (id, old) in tilings {
      guard let room = rooms[id] else { continue }
      var tiling = Tiling()
      tiling.sync(old.tree.slots, beside: nil, layout: layout, in: room)
      tiling.minimums = old.minimums
      tilings[id] = tiling
    }
  }

  public mutating func focus(on slot: Int) {
    recency.removeAll { $0 == slot }
    recency.insert(slot, at: 0)
  }

  /// The display showing most of a frame. A window left outside every display goes to the closest.
  private func nearest(to frame: CGRect) -> UInt32? {
    func overlap(_ area: CGRect) -> CGFloat {
      let shared = area.intersection(frame)
      return shared.isNull ? 0 : shared.width * shared.height
    }
    func distance(_ area: CGRect) -> CGFloat {
      let x = max(area.minX - frame.midX, 0, frame.midX - area.maxX)
      let y = max(area.minY - frame.midY, 0, frame.midY - area.maxY)
      return x * x + y * y
    }
    return displays.min {
      (-overlap($0.area), distance($0.area)) < (-overlap($1.area), distance($1.area))
    }?.id
  }

  /// The tiles on a connected display. Guests from displays that are away follow its own ones.
  public func view(_ display: UInt32) -> Tiling {
    let own = tilings[display] ?? Tiling()
    let away = tilings.keys.sorted().filter { $0 != display }.compactMap { tilings[$0] }
    let guests = away.flatMap { tiling in
      tiling.tree.slots.filter { hosts[$0] == display && !aside.contains($0) }
    }
    let visible = own.tree.slots.filter { !aside.contains($0) }
    guard let room = rooms[display], visible != own.tree.slots || !guests.isEmpty else {
      return own
    }
    var view = own
    view.sync(visible + guests, beside: nil, layout: layout ?? .dwindle, in: room)
    let shown = Set(view.tree.slots)
    for tiling in away {
      view.minimums.merge(tiling.minimums.filter { shown.contains($0.key) }) { own, _ in own }
    }
    return view
  }

  /// One target for every window that can be tiled now, by display and then in tree order.
  public func plan(_ slots: [Slot]) -> [Placement] {
    let slots = Dictionary(uniqueKeysWithValues: slots.map { ($0.id, $0) })
    return displays.flatMap { display -> [Placement] in
      guard let room = rooms[display.id] else { return [] }
      return view(display.id).frames(in: room).compactMap { tile in
        guard let slot = slots[tile.slot], let window = slot.binding else { return nil }
        return Placement(
          slot: tile.slot, process: slot.process, display: display.id, window: window,
          target: tile.frame)
      }
    }
  }

  /// A few points more than asked are how a terminal rounds to its character grid.
  private static let grid: CGFloat = 40

  /// Remember a size that a window did not go below. See `Tiling.learn`.
  ///
  /// Rounding up on a character grid looks like a minimum. Tiles make room for it, but it is no
  /// reason to stack two of them. A small overlap is better.
  public mutating func learn(_ slot: Int, asked target: CGRect, got actual: CGRect) -> Bool {
    guard let home = homes[slot], tilings[home] != nil else { return false }
    let display = hosts[slot] ?? home
    guard let room = rooms[display] else { return false }
    let before = view(display)
    var after = before
    guard after.learn(slot, asked: target, got: actual, in: room) else { return false }
    let small =
      actual.width - target.width <= Self.grid && actual.height - target.height <= Self.grid
    if small, !after.shown(in: room).hasSameShape(as: before.shown(in: room)) { return false }
    tilings[home]?.minimums[slot] = after.minimums[slot]
    return true
  }
}
