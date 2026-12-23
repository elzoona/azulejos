import CoreGraphics

public struct Display: Equatable, Sendable {
  public let id: UInt32
  /// Without the menu bar and the Dock.
  public let area: CGRect
  /// With them. The pointer can go there.
  public let bounds: CGRect
  public init(id: UInt32, area: CGRect, bounds: CGRect? = nil) {
    self.id = id
    self.area = area
    self.bounds = bounds ?? area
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
  public internal(set) var tilings: [UInt32: Tiling] = [:]
  /// Only of slots with a tile.
  public internal(set) var homes: [Int: UInt32] = [:]
  /// Slots without a tile.
  public internal(set) var floats: [Int: FloatingWindow] = [:]
  /// Where a slot stays while its home display is away. Kept, so that it does not wander.
  var hosts: [Int: UInt32] = [:]
  /// Displays with guests that the user edited. See `reshape`.
  var edited: [UInt32: Tiling] = [:]
  /// Slots by last focus, the most recent first.
  public private(set) var recency: [Int] = []
  /// Slots whose window left the desktop. Their siblings fill the space.
  private var aside: Set<Int> = []
  private(set) var layout: TileLayout?
  /// Those given, and those of them that have room for tiles.
  private var given: [Display] = []
  private(set) var displays: [Display] = []
  /// Also those of displays that are away, whose tiles can still close.
  private(set) var rooms: [UInt32: Room] = [:]

  public init() {}

  public var focus: Int? { recency.first }

  /// Whether these are the displays of the latest update.
  func isCurrent(_ displays: [Display]) -> Bool { displays == given }

  /// Take over the slots of the latest read. New ones go beside the tile that had focus last on
  /// their display. `focused` may itself be new, and then the one before it counts.
  public mutating func update(
    _ slots: [Slot], displays: [Display], layout: TileLayout, gap: CGFloat, focused: Int? = nil
  ) {
    let changed = displays != given
    if changed {
      keepEdits()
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
    floats = floats.filter { present.contains($0.key) }
    if changed { replaceFloats(slots) }
    recency.removeAll { !present.contains($0) }
    let known = Set(homes.keys).union(floats.keys)
    if let focused, known.contains(focused) { focus(on: focused) }

    let tiled = slots.filter { floats[$0.id] == nil }
    aside = Set(tiled.filter { !$0.keepsTile }.map(\.id))
    let seen = Dictionary(uniqueKeysWithValues: self.displays.map { ($0.id, view($0.id).tree) })
    for slot in tiled where homes[slot.id] == nil {
      homes[slot.id] = nearest(to: slot.lastSeen.frame)
    }
    for id in Set(homes.values).union(tilings.keys) {
      guard let room = rooms[id] else { continue }
      var tiling = tilings[id] ?? Tiling()
      let members = tiled.map(\.id).filter { homes[$0] == id }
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
    for slot in tiled {
      guard let home = homes[slot.id], !connected.contains(home) else { continue }
      let host = before[slot.id].flatMap { connected.contains($0) ? $0 : nil }
      hosts[slot.id] = host ?? nearest(to: slot.lastSeen.frame)
    }
    for (id, var tiling) in edited {
      guard let room = rooms[id] else { continue }
      let old = tiling.tree.slots.filter(present.contains)
      tiling.sync(
        shown(on: id), beside: recency.first(where: old.contains) ?? old.last, layout: layout,
        in: room)
      edited[id] = tiling
    }
  }

  /// The displays change, so the guests leave or come from elsewhere. What the user did to the own
  /// tiles of a display meanwhile stays.
  private mutating func keepEdits() {
    for (id, var tiling) in edited {
      guard let room = rooms[id], tilings[id] != nil else { continue }
      tiling.sync(
        tiling.tree.slots.filter { homes[$0] == id }, beside: nil, layout: layout ?? .dwindle,
        in: room)
      if !tiling.tree.isEmpty { tilings[id] = tiling }
    }
    edited = [:]
  }

  /// Arrange every display again in its current order.
  private mutating func rebuild(_ layout: TileLayout) {
    func rebuilt(_ all: [UInt32: Tiling]) -> [UInt32: Tiling] {
      var all = all
      for (id, old) in all {
        guard let room = rooms[id] else { continue }
        // This leaves Fullscreen Layout, where the choice could not be seen.
        var tiling = Tiling()
        tiling.sync(old.tree.slots, beside: nil, layout: layout, in: room)
        tiling.minimums = old.minimums
        all[id] = tiling
      }
      return all
    }
    tilings = rebuilt(tilings)
    edited = rebuilt(edited)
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

  /// The slots with a tile on a connected display. Guests from displays that are away follow its own.
  private func shown(on display: UInt32) -> [Int] {
    let guests = tilings.keys.sorted().filter { $0 != display }.flatMap { id in
      tilings[id]?.tree.slots.filter { hosts[$0] == display } ?? []
    }
    return ((tilings[display]?.tree.slots ?? []) + guests).filter { !aside.contains($0) }
  }

  /// The tiles on a connected display.
  public func view(_ display: UInt32) -> Tiling {
    let own = tilings[display] ?? Tiling()
    let slots = shown(on: display)
    guard let room = rooms[display], edited[display] != nil || slots != own.tree.slots else {
      return own
    }
    var view = edited[display] ?? own
    view.sync(slots, beside: nil, layout: layout ?? .dwindle, in: room)
    let shown = Set(slots)
    view.minimums = tilings.values.reduce(into: [:]) { all, tiling in
      all.merge(tiling.minimums.filter { shown.contains($0.key) }) { own, _ in own }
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
