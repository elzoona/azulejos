import CoreGraphics

/// The place of a window that went away with its app. It waits for the next launch of that app.
///
/// A tile stays in the tree like that of a minimized window: its siblings fill the space on screen,
/// and a window that takes the place finds its split and its size.
struct Departed: Equatable, Sendable {
  /// The number its slot had. No other slot ever gets it.
  let id: Int
  /// The bundle identifier in lowercase.
  let app: String
  var home: Home
  /// Where its window was last and, if that is known, where it was before it was first tiled. A
  /// relaunched app opens it at the first, and stopping puts it back at the second.
  let frames: [CGRect]
  /// Nil for a tile.
  var float: FloatingWindow?
  /// Since when its app could have taken it.
  var since: Duration?

  /// How well a window fits. Less is better.
  fileprivate func rank(of frame: CGRect) -> Int {
    func isNear(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= 8 }
    let sized = frames.filter { isNear($0.width, frame.width) && isNear($0.height, frame.height) }
    if sized.contains(where: { isNear($0.minX, frame.minX) && isNear($0.minY, frame.minY) }) {
      return 0
    }
    return sized.isEmpty ? 2 : 1
  }
}

/// A window that closed a moment ago while its app went on running. Apps can close their windows one
/// by one before they exit, and only the exit tells that from the user closing one.
struct Closed: Sendable {
  var place: Departed
  let process: ProcessIdentity
  let at: Duration
  /// The tiles of its desktop while it was open.
  let tiling: Tiling?
}

extension Arrangement {
  /// How long an app that is back can take a place on a desktop that is shown. Then what it did not
  /// take is dropped, so that a window opened later is a new one.
  static let welcome = Duration.seconds(60)
  /// A window that closed this long before its app exited was closed by the exit.
  static let quitting = Duration.seconds(10)
  /// Places that wait. The oldest go first. Each can be nested in the one before it, and the small
  /// stack of a worker thread has no room to save about 150 such levels.
  static let limit = 50

  // MARK: Leaving

  /// The place of a window as it is now.
  func place(of slot: Slot, app: String, original: CGRect?) -> Departed? {
    let last = slot.lastSeen.frame
    let frames = [last] + [original].compactMap { $0 }.filter { $0 != last }
    if let home = homes[slot.id] {
      return Departed(id: slot.id, app: app, home: home, frames: frames)
    }
    guard let float = floats[slot.id] else { return nil }
    // While its display is away, its window is on a Space of another one.
    let space = display(float.home) == nil ? nil : slot.space
    let home = Home(display: float.home, space: space ?? known[float.home]?.space ?? 0)
    return Departed(id: slot.id, app: app, home: home, frames: frames, float: float)
  }

  mutating func close(_ place: Departed, of process: ProcessIdentity, at now: Duration) {
    closed.append(
      Closed(
        place: place, process: process, at: now,
        tiling: place.float == nil ? tilings[place.home] : nil))
  }

  /// The app exited. Keep the places of its windows, also of those it closed just before.
  mutating func depart(_ places: [Departed], of process: ProcessIdentity, at now: Duration) {
    let recent = closed.filter { $0.process == process && now - $0.at < Self.quitting }
    closed.removeAll { $0.process == process }
    departed += recent.map(\.place) + places
    for (home, tiles) in Dictionary(grouping: recent.filter { $0.tiling != nil }, by: \.place.home)
    {
      // If nothing else changed there since the first of them closed, they get their tiles back.
      // Otherwise the next update gives them new ones on that desktop.
      guard let room = rooms[home.display], var whole = tiles.first?.tiling else { continue }
      let layout = layout(on: home.display)
      let left = tilings[home]?.tree
      let rest = left?.slots ?? []
      var before = whole
      before.sync(rest, beside: nil, layout: layout, in: room)
      guard left == nil || before.tree == left else { continue }
      whole.sync(rest + tiles.map(\.place.id), beside: nil, layout: layout, in: room)
      tilings[home] = whole
    }
  }

  /// Drop the places that nobody took. `apps` are those that have windows now. The time of a place
  /// on a desktop or a display that is not there to see does not run.
  mutating func expire(at now: Duration, displays: [Display], apps: Set<String>) {
    closed.removeAll { now - $0.at >= Self.quitting }
    for index in departed.indices {
      let place = departed[index]
      let isShown = displays.contains {
        $0.id == place.home.display && $0.space == place.home.space
      }
      departed[index].since = isShown && apps.contains(place.app) ? place.since ?? now : nil
    }
    departed.removeAll { now - ($0.since ?? now) >= Self.welcome }
    departed.removeFirst(max(0, departed.count - Self.limit))
  }

  // MARK: Returning

  /// Give new windows the places that their apps left. A window at the same frame goes first, then
  /// one of the same size. Otherwise it stays on the display it is on, if there is a place, and then
  /// the order in which the windows were opened decides.
  mutating func claim(_ slots: [Slot], apps: [ProcessIdentity: String]) {
    var pairs: [(rank: Int, far: Int, place: Int, slot: Int)] = []
    for slot in slots
    where homes[slot.id] == nil && floats[slot.id] == nil && !updates.contains(slot.id) {
      let frame = slot.lastSeen.frame
      let own = self.display(at: CGPoint(x: frame.midX, y: frame.midY))
      for place in departed where place.app == apps[slot.process] {
        let display = display(place.home.display)
        // No window can be moved to a desktop that is not shown. If the display is away it stays
        // where it is, and goes there when the display returns.
        guard display == nil || display?.space == place.home.space else { continue }
        let far = display == nil ? 2 : display == own ? 0 : 1
        pairs.append((place.rank(of: frame), far, place.id, slot.id))
      }
    }
    for pair in pairs.sorted(by: <) {
      guard homes[pair.slot] == nil, floats[pair.slot] == nil,
        let slot = slots.first(where: { $0.id == pair.slot }),
        let index = departed.firstIndex(where: { $0.id == pair.place })
      else { continue }
      let place = departed.remove(at: index)
      if var float = place.float {
        float.home = place.home.display
        float.host = nil
        // Anything but nil says that the window is not in its place yet.
        float.pending = slot.lastSeen.frame
        floats[slot.id] = float
        replaceFloats([slot])
      } else {
        homes[slot.id] = place.home
        _ = tilings[place.home]?.replace(place.id, with: slot.id)
      }
    }
  }

  // MARK: Displays

  /// A display of a saved arrangement is connected for the first time. Its places were kept under
  /// numbers made up for it and its desktops, because macOS can give them others after a restart.
  mutating func recognize(_ displays: [Display]) {
    for display in displays {
      let saved = known.values.first { old in
        old.key == display.key && !displays.contains { $0.id == old.id }
      }
      if let saved { rename(saved, to: display) }
      known[display.id] = display
    }
  }

  private mutating func rename(_ old: Display, to new: Display) {
    let spaces = Dictionary(
      zip(old.desktopKeys, old.desktops).compactMap { key, space in
        new.desktopKeys.firstIndex(of: key).map { (space, new.desktops[$0]) }
      }, uniquingKeysWith: { first, _ in first })
    // The tiles of a desktop that is gone keep its number, and then go where those of a Space that
    // is removed go.
    func renamed(_ home: Home) -> Home {
      home.display == old.id
        ? Home(display: new.id, space: spaces[home.space] ?? home.space) : home
    }
    tilings = Dictionary(tilings.map { (renamed($0.key), $0.value) }) { first, _ in first }
    homes = homes.mapValues(renamed)
    for index in departed.indices { departed[index].home = renamed(departed[index].home) }
    for index in closed.indices { closed[index].place.home = renamed(closed[index].place.home) }
    for id in floats.keys where floats[id]?.home == old.id { floats[id]?.home = new.id }
    layouts[new.id] = layouts.removeValue(forKey: old.id)
    rooms[old.id] = nil
    known[old.id] = nil
  }
}
