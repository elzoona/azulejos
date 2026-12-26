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
    let main = tiling.main?.slot
    tiling.isFullscreen = covered.contains(display)
    guard !tiling.tree.isEmpty, change(&tiling) else { return false }
    // The display has that, not one of its trees.
    tiling.isFullscreen = false
    noteChoice(in: &tiling, before: main)
    if isTemporary(display) { edited[home] = tiling } else { tilings[home] = tiling }
    shareMain()
    return true
  }

  /// Change where a tile is. If that leaves an empty place, it has to stay empty although a minimized
  /// window belongs into the tree. So those that would take part in it lose their places. They are
  /// placed like new windows when they return, which fills the empty place.
  private mutating func rearrange(
    _ slot: Int, on display: UInt32, _ change: (inout Tiling) -> Bool
  ) -> Bool {
    guard let room = rooms[display] else { return false }
    var seen = view(display)
    let main = seen.main?.slot
    guard change(&seen) else { return false }
    noteChoice(in: &seen, before: main)
    let isDone = reshape(display, change)
    guard !seen.tree.vacancies.isEmpty else { return isDone }
    func frame(in tiling: Tiling) -> CGRect? {
      tiling.frames(in: room).first { $0.slot == slot }?.frame
    }
    guard !isDone || frame(in: view(display)) != frame(in: seen) else { return true }
    let home = self.home(on: display)
    let visible = Set(seen.tree.slots)
    unplaced.formUnion(tilings[home]?.tree.slots.filter { !visible.contains($0) } ?? [])
    tilings[home] = seen
    shareMain()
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
    // The tiles that the user made larger than their limits.
    for slot in before.maximums.keys where after.maximums[slot] == nil {
      for id in tilings.keys { tilings[id]?.maximums[slot] = nil }
    }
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
    guard !view(display).hasOverlaps else { return false }
    let visible = Set(view(display).tree.slots)
    guard visible.count > 1 || !view(display).tree.vacancies.isEmpty else { return false }
    return reshape(display) { tiling in
      tiling.toggleAxis(among: visible)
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
      return rearrange(slot, on: display) { $0.swap(slot, other) } ? move : .edge
    case .docked:
      return rearrange(slot, on: display) { $0.dock(slot, toward: direction) } ? move : .edge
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
    shareMain()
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
    defer { shareMain() }
    tilings[home] = own
    guard isTemporary else { return }
    seen.sync(visible + [slot], beside: anchor, layout: layout, in: room)
    edited[home] = seen
  }

  /// The user took a tile to the edge of a display and gets that part of it, also if nothing else is
  /// there. All of it is the Fullscreen layout, and any other part leaves that. A stack has no parts,
  /// so there it only goes back to its place. Returns false if the pointer was at no edge.
  mutating func snap(_ slot: Int, at pointer: CGPoint) -> Bool {
    guard homes[slot] != nil, let source = shownDisplay(of: slot),
      let display = displays.first(where: { $0.bounds.contains(pointer) }), display.showsDesktop,
      let part = Gesture.snap(at: pointer, of: display)
    else { return false }
    if display.id != source { place(slot, on: display.id, beside: nil) }
    if part == .whole {
      if view(display.id).tree.slots.count == 1, !covered.contains(display.id) {
        // Alone it only has to lose the empty places. The Fullscreen layout would cover later windows.
        _ = reshape(display.id) { $0.fill() }
      } else {
        cover(display.id, true)
      }
    } else if !view(display.id).isStacked {
      cover(display.id, false)
      _ = rearrange(slot, on: display.id) { $0.snap(slot, to: part) }
    }
    return true
  }

  /// The user dropped a tile with this frame. Its center says where. Near the side of another tile it
  /// goes to that side, and in the middle the two change places. It takes an empty place as a whole.
  mutating func drop(_ slot: Int, at frame: CGRect) -> Bool {
    let center = CGPoint(x: frame.midX, y: frame.midY)
    guard let source = shownDisplay(of: slot), homes[slot] != nil,
      let under = display(at: center), under.showsDesktop, let room = rooms[under.id]
    else { return false }
    let display = under.id
    let seen = view(display)
    let target =
      seen.hasOverlaps
      ? nil : seen.places(in: room).first { $0.slot != slot && $0.frame.contains(center) }
    if let target, target.slot < 0 {
      if display != source { place(slot, on: display, beside: nil) }
      // It may have got that one already.
      return rearrange(slot, on: display) { $0.swap(slot, target.slot) } || display != source
    }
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
