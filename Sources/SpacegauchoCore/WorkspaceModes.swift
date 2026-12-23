extension WorkspaceModel {
  /// Bring the workspaces in line with the mode and the displays. Those that are no longer in use
  /// become dormant and remember the places of their slots. Those that return take them back.
  mutating func settle() {
    // Without a display there is nowhere to put anything, so everything stays as it was.
    guard let main = displays.main else { return }
    let focus = focused.flatMap { self[$0] }
    addMissing()
    let wanted = Set(
      all.filter { $0.mode == mode && (mode == .shared || displays.isPresent($0.home)) }.map(\.id))
    let returning = all.filter { $0.isDormant && wanted.contains($0.id) }
    let leaving = all.filter { !$0.isDormant && !wanted.contains($0.id) }
    if !returning.isEmpty || !leaving.isEmpty {
      exchange(leaving: leaving, returning: returning)
      // Focus follows its slot, or stays on the display of an empty workspace.
      if let slot = focus?.recency.first {
        self.focus(slot)
      } else if let home = focus?.home, let id = displays.resolve(home).flatMap({ shown(on: $0) }) {
        show(id)
      }
    }
    if focused == nil, let id = shown(on: main) { show(id) }
  }

  /// Every connected display needs a workspace. One that no name belongs to gets its own.
  private mutating func addMissing() {
    for key in displays.members.map(\.key) {
      let isServed = all.contains {
        $0.mode == mode
          && (mode == .shared ? displays.resolve($0.home) == key : $0.home == .display(key))
      }
      if !isServed { add(mode: mode, home: .display(key), isDormant: true) }
    }
  }

  private mutating func exchange(leaving: [Workspace], returning: [Workspace]) {
    let floats = Dictionary(
      uniqueKeysWithValues: all.filter { !$0.isDormant }.flatMap(\.floats).map { ($0.slot, $0) })
    // Start with what is on screen, so its tree is the one that others join.
    let onScreen = Set(displays.members.compactMap { shown(on: $0.key) })
    let sources =
      leaving.filter { onScreen.contains($0.id) }
      + leaving.filter { !onScreen.contains($0.id) }

    let recalled = Set(returning.flatMap(\.recency))
    let (goes, comes) = (Set(leaving.map(\.id)), Set(returning.map(\.id)))
    for index in all.indices where !all[index].isDormant && !goes.contains(all[index].id) {
      all[index].release(recalled, layout: layout, in: room(for: all[index]))
    }
    for index in all.indices where comes.contains(all[index].id) {
      all[index].isDormant = false
      recall(index, floats: floats)
    }
    for index in all.indices where goes.contains(all[index].id) {
      // A guest from another missing display belongs there, not here.
      let guests = all.filter {
        $0.isDormant && $0.mode == all[index].mode && !goes.contains($0.id)
      }
      take(Set(guests.flatMap(\.recency)), from: index)
      all[index].isDormant = true
      all[index].settle()
    }

    for source in sources {
      guard let display = displays.resolve(source.home),
        let target = shown(on: display).flatMap({ index(of: $0) })
      else { continue }
      let room = room(for: all[target])
      var loose = source
      loose.remove(recalled, layout: layout, in: room)
      guard !loose.isEmpty else { continue }
      all[target].host(loose, layout: layout, in: room)
      // Only a missing display takes its slots back later. Another mode has places of its own.
      if source.mode != mode { all[target].settle() }
    }
  }

  /// Slots return to their old places, but whether they float is the user's latest choice.
  private mutating func recall(_ index: Int, floats: [Int: FloatingSlot]) {
    let slots = all[index].slots
    all[index].floats = slots.compactMap { floats[$0] }
    all[index].tiling.sync(
      slots.filter { floats[$0] == nil }, beside: all[index].anchor, layout: layout,
      in: room(for: all[index]))
  }
}

extension WorkspaceDisplays {
  fileprivate func isPresent(_ home: WorkspaceHome) -> Bool {
    if case .display(let key) = home { self[key] != nil } else { false }
  }
}
