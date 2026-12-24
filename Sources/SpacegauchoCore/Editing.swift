import CoreGraphics

/// Changes the user makes to the tiles of one display.
///
/// While that shows guests from a display that is away, the user edits what they see, which belongs to
/// neither tree. So the edited tiles are kept beside the trees until the displays change. Then the
/// guests return to the places they had, and the display keeps the rest.
extension Arrangement {
  private func hasGuests(_ display: UInt32) -> Bool { hosts.values.contains(home(on: display)) }

  private func isTemporary(_ display: UInt32) -> Bool {
    edited[home(on: display)] != nil || hasGuests(display)
  }

  /// Change which tile is where. This works on the whole tree, so a minimized window keeps its place.
  mutating func reshape(_ display: UInt32, _ change: (inout Tiling) -> Bool) -> Bool {
    let home = self.home(on: display)
    var tiling = isTemporary(display) ? view(display) : tilings[home] ?? Tiling()
    guard !tiling.tree.isEmpty, change(&tiling) else { return false }
    if isTemporary(display) { edited[home] = tiling } else { tilings[home] = tiling }
    return true
  }

  /// Change sizes, which the user judges by the tiles on screen. Without those of minimized windows
  /// they differ from the ones in the tree.
  mutating func resize(_ display: UInt32, _ change: (inout Tiling, Room) -> Bool) -> Bool {
    guard let room = rooms[display] else { return false }
    let before = view(display)
    var after = before
    guard change(&after, room) else { return false }
    let home = self.home(on: display)
    if isTemporary(display) {
      edited[home] = after
      return true
    }
    guard var own = tilings[home] else { return false }
    if before.tree.slots.count == own.tree.slots.count {
      own = after
    } else {
      // A temporary stack is not in the tree, and there its sizes have no place.
      guard after.tree != before.tree else { return false }
      own.weigh(like: after, in: room)
    }
    tilings[home] = own
    return true
  }

  mutating func turn(_ display: UInt32) -> Bool {
    let visible = Set(view(display).tree.slots)
    guard visible.count > 1 else { return false }
    return reshape(display) { tiling in
      tiling.toggleAxis(among: visible)
      return true
    }
  }

  mutating func toggleFullscreen(_ display: UInt32) -> Bool {
    guard !view(display).tree.isEmpty else { return false }
    return reshape(display) { tiling in
      tiling.isFullscreen.toggle()
      return true
    }
  }

  /// Move a tile one step on its display. See `Tiling.move`.
  mutating func move(_ slot: Int, toward direction: Direction) -> Tiling.Move {
    guard let display = shownDisplay(of: slot), let room = rooms[display] else {
      return .unavailable
    }
    var seen = view(display)
    let move = seen.move(slot, toward: direction, in: room)
    switch move {
    case .swapped(let other):
      return reshape(display) { $0.swap(slot, other) } ? move : .edge
    case .docked:
      return reshape(display) { $0.dock(slot, toward: direction) } ? move : .edge
    case .edge, .unavailable: return move
    }
  }

  /// Take a tile out of every tree.
  mutating func remove(_ slot: Int) {
    func removed(_ all: [Home: Tiling]) -> [Home: Tiling] {
      var all = all
      for (id, var tiling) in all where tiling.tree.slots.contains(slot) {
        guard let room = rooms[id.display] else { continue }
        tiling.sync(
          tiling.tree.slots.filter { $0 != slot }, beside: nil,
          layout: layout(on: id.display), in: room)
        all[id] = tiling.tree.isEmpty ? nil : tiling
      }
      return all
    }
    tilings = removed(tilings)
    edited = removed(edited)
    homes[slot] = nil
    hosts[slot] = nil
  }

  /// Give a slot a tile on a connected display, beside a tile there or the one that had focus last.
  mutating func place(_ slot: Int, on display: UInt32, beside target: Int?) {
    guard let room = rooms[display] else { return }
    let layout = layout(on: display)
    let isTemporary = isTemporary(display)
    var seen = view(display)
    let visible = seen.tree.slots
    let anchor = target ?? recency.first(where: visible.contains) ?? visible.last
    remove(slot)
    let home = self.home(on: display)
    homes[slot] = home
    var own = tilings[home] ?? Tiling()
    own.sync(own.tree.slots + [slot], beside: anchor, layout: layout, in: room, seen: seen.tree)
    tilings[home] = own
    guard isTemporary else { return }
    seen.sync(visible + [slot], beside: anchor, layout: layout, in: room)
    edited[home] = seen
  }

  /// The user took a tile to the edge of a display. At a side or the bottom it gets that half, and the
  /// others share the rest. At the top it fills the display, in Fullscreen Layout. Returns false if
  /// the pointer was at no edge.
  mutating func snap(_ slot: Int, at pointer: CGPoint) -> Bool {
    guard homes[slot] != nil, let source = shownDisplay(of: slot),
      let display = displays.first(where: { $0.bounds.contains(pointer) }), display.showsDesktop,
      let edge = Gesture.edge(at: pointer, of: display)
    else { return false }
    if display.id != source { place(slot, on: display.id, beside: nil) }
    // Alone it fills the display already.
    guard view(display.id).tree.slots.count > 1 else { return true }
    _ = reshape(display.id) { tiling in
      tiling.isFullscreen = edge == .up
      return edge == .up || tiling.dock(slot, toward: edge)
    }
    return true
  }

  /// The user dropped a tile with this frame. Its center says where. Near the side of another tile it
  /// goes to that side, and in the middle the two change places.
  mutating func drop(_ slot: Int, at frame: CGRect) -> Bool {
    let center = CGPoint(x: frame.midX, y: frame.midY)
    guard let source = shownDisplay(of: slot), homes[slot] != nil,
      let under = display(at: center), under.showsDesktop, let room = rooms[under.id]
    else { return false }
    let display = under.id
    let seen = view(display)
    let target =
      seen.isFullscreen
      ? nil : seen.frames(in: room).first { $0.slot != slot && $0.frame.contains(center) }
    let side = target.flatMap { Gesture.side(of: center, in: $0.frame) }
    if display != source {
      place(slot, on: display, beside: target?.slot)
      if let target, let side {
        _ = reshape(display) { $0.nest(slot, beside: target.slot, toward: side) }
      }
      return true
    }
    guard let target else { return false }
    guard let side else { return reshape(display) { $0.swap(slot, target.slot) } }
    return reshape(display) { tiling in
      let before = tiling.tree
      // Beside the tile it was beside already. Rebuilding that would only lose the sizes.
      return tiling.nest(slot, beside: target.slot, toward: side)
        && !tiling.tree.hasSameShape(as: before)
    }
  }
}
