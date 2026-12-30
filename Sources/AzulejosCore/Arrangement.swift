import CoreGraphics

public struct Display: Equatable, Sendable {
  public let id: UInt32
  /// Names it in the settings file. Unlike the ID it is the same after a restart.
  public let key: String
  /// Without the menu bar and the Dock.
  public let area: CGRect
  /// With them. The pointer can go there.
  public let bounds: CGRect
  /// The macOS Space it shows. 0 if macOS does not say.
  public let space: UInt64
  /// Its desktops. Without "Displays have separate Spaces" all displays have the same ones.
  public let desktops: [UInt64]
  /// Names them in the file with the places. Unlike their IDs they are the same after a restart.
  public let desktopKeys: [String]

  public init(
    id: UInt32, area: CGRect, bounds: CGRect? = nil, space: UInt64 = 0, desktops: [UInt64]? = nil,
    key: String? = nil, desktopKeys: [String]? = nil
  ) {
    self.id = id
    self.key = key ?? "\(id)"
    self.area = area
    self.bounds = bounds ?? area
    self.space = space
    self.desktops = desktops ?? [space]
    self.desktopKeys = desktopKeys ?? self.desktops.map { "\($0)" }
  }

  /// False while it shows a fullscreen window. No tile can be there then.
  public var showsDesktop: Bool { desktops.contains(space) }
}

extension [Display] {
  /// Whether these are the same displays in the same places, whatever Spaces they show.
  public func isPlaced(like other: [Display]) -> Bool {
    count == other.count
      && zip(self, other).allSatisfy {
        $0.id == $1.id && $0.area == $1.area && $0.bounds == $1.bounds
      }
  }
}

/// A desktop of a display. Each has its own tiles.
public struct Home: Hashable, Comparable, Sendable {
  public let display: UInt32
  public let space: UInt64

  public init(display: UInt32, space: UInt64) {
    self.display = display
    self.space = space
  }

  public static func < (a: Home, b: Home) -> Bool {
    (a.display, a.space) < (b.display, b.space)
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

  func moved(from frame: CGRect, to target: CGRect) -> Placement {
    Placement(
      slot: slot, process: process, display: display,
      window: WindowSample(id: window.id, frame: frame), target: target)
  }
}

/// Which slot is tiled where, on every display.
///
/// Each desktop of a display has one requested tiling with every slot that belongs there, even while
/// its window is minimized, another Space is shown or the display is disconnected. What is on screen
/// is derived from it every time and never written back. So a window that returns finds its place,
/// and a Space or a display that returns finds its tree.
public struct Arrangement: Sendable {
  /// The requested tiling of each desktop, shown or not, connected or not.
  public internal(set) var tilings: [Home: Tiling] = [:]
  /// Only of slots with a tile.
  public internal(set) var homes: [Int: Home] = [:]
  /// Slots without a tile.
  public internal(set) var floats: [Int: FloatingWindow] = [:]
  /// Apps whose windows float, as of the latest update. See `follow`.
  var floating: Set<String> = []
  /// Slots whose window cannot be resized. They only float.
  var fixed: Set<Int> = []
  /// Slots whose window has a rule of its own, and the kinds that the user tiles as of the latest
  /// update.
  var kinds: [Int: WindowKind] = [:]
  var tiledKinds: Set<WindowKind> = []
  /// Where a slot stays while its home display is away. Kept, so that it does not wander.
  var hosts: [Int: Home] = [:]
  /// Desktops with guests that the user edited. See `reshape`.
  var edited: [Home: Tiling] = [:]
  /// Places of windows that are gone with their apps, in the order in which they left.
  var departed: [Departed] = []
  var closed: [Closed] = []
  /// Every display as it was when it was connected last.
  var known: [UInt32: Display] = [:]
  /// The Space of each window as of the latest update.
  private var spaces: [Int: UInt64] = [:]
  /// The top left corner of each tile as it was shown last, unless that was on another display.
  private var corners: [Int: CGPoint] = [:]
  /// Slots by last focus, the most recent first.
  public private(set) var recency: [Int] = []
  /// Slots whose window left the desktop, and places without a window. Their siblings fill the space.
  private(set) var aside: Set<Int> = []
  /// Slots that are set aside and lost their place in the tree. See `rearrange`.
  public internal(set) var unplaced: Set<Int> = []
  /// How the tiles of each display are arranged. One that is away keeps what it had. In the Fullscreen
  /// layout it is the one before, see `LayoutSettings.beneath`.
  var layouts: [UInt32: TileLayout] = [:]
  /// Connected displays with the Fullscreen layout.
  private(set) var covered: Set<UInt32> = []
  /// The windows of each stack and its room, as its sizes were asked for. See `forgetSizes`.
  private var stacks: [Home: Stack] = [:]
  private struct Stack: Equatable {
    var slots: Set<Int>
    var room: Room
  }
  /// The apps that become main, and what that means for each slot. See `MainRule`.
  var mainApps: Set<String> = []
  var mainRules: [Int: MainRule] = [:]
  /// Those given, and those of them that have room for tiles.
  private var given: [Display] = []
  private(set) var displays: [Display] = []
  /// Also those of displays that are away, whose tiles can still close.
  var rooms: [UInt32: Room] = [:]

  public init() {}

  public var focus: Int? { recency.first }

  /// Whether these are the displays of the latest update. They may show other Spaces.
  func isCurrent(_ displays: [Display]) -> Bool { displays.isPlaced(like: given) }

  /// The desktop that a display shows.
  func home(on display: UInt32) -> Home {
    Home(display: display, space: displays.first { $0.id == display }?.space ?? 0)
  }

  /// Take over the slots of the latest read. New ones go beside the tile that had focus last on
  /// their desktop. `focused` may itself be new, and then the one before it counts. After
  /// `overview`, which is Mission Control, a window on another display was taken there by the user.
  /// `apps` has the bundle identifiers by which apps get their places back. `opened` has the
  /// displays for windows that go to another one than they are on. See `Opening`. `floating` has the
  /// apps whose windows float, and `tiledKinds` the windows that do not float by default.
  public mutating func update(
    _ slots: [Slot], displays: [Display], settings: LayoutSettings, focused: Int? = nil,
    overview: Bool = false, apps: [ProcessIdentity: String] = [:], opened: [Int: UInt32] = [:],
    floating: Set<String> = [], tiledKinds: Set<WindowKind> = []
  ) {
    let changed = !isCurrent(displays)
    if changed {
      keepEdits()
      // A size refused on one display says nothing about another one.
      for id in tilings.keys {
        tilings[id]?.minimums = [:]
        tilings[id]?.maximums = [:]
      }
    }
    given = displays
    recognize(displays)
    let gap = settings.gap
    self.displays = displays.filter { display in
      let room = Room(area: display.area, gaps: Gaps(inner: gap, edges: gap))
      if let room { rooms[display.id] = room }
      return room != nil
    }
    covered = Set(self.displays.filter { settings.layout(of: $0) == .fullscreen }.map(\.id))
    var changedLayouts: [UInt32] = []
    for display in self.displays {
      let layout = settings.beneath(display)
      if let old = layouts.updateValue(layout, forKey: display.id), old != layout {
        changedLayouts.append(display.id)
      }
    }
    let present = Set(slots.map(\.id))
    homes = homes.filter { present.contains($0.key) }
    floats = floats.filter { present.contains($0.key) }
    fixed.formIntersection(present)
    kinds = kinds.filter { present.contains($0.key) }
    if changed { replaceFloats(slots) }
    follow(floating, tiled: tiledKinds, slots, apps: apps)
    floatFixed(slots, apps: apps)
    recency.removeAll { !present.contains($0) }
    let known = Set(homes.keys).union(floats.keys)
    if let focused, known.contains(focused) { focus(on: focused) }

    followSpaces(slots.filter { floats[$0.id] == nil }, afterOverview: overview && !changed)
    func placed() -> Set<Int> { Set(slots.map(\.id).filter { homes[$0] != nil }) }
    let old = placed()
    claim(slots, apps: apps)
    let returned = placed().subtracting(old)
    list(settings.mainApps, slots, apps: apps)
    floatNew(slots, apps: apps, opened: opened)
    let tiled = slots.filter { floats[$0.id] == nil }
    let new = Set(tiled.map(\.id)).subtracting(old)
    let waiting = departed.filter { $0.float == nil }
    aside = Set(tiled.filter { !$0.keepsTile }.map(\.id) + waiting.map(\.id))
    unplaced.formIntersection(aside)
    let seen = Dictionary(
      uniqueKeysWithValues: self.displays.map { (home(on: $0.id), view($0.id).tree) })
    for slot in tiled where homes[slot.id] == nil {
      // A fullscreen window would cover it.
      let wanted = self.displays.first { $0.id == opened[slot.id] && $0.showsDesktop }
      homes[slot.id] = wanted.map { self.home(on: $0.id) } ?? self.home(for: slot)
    }
    for id in Set(homes.values).union(tilings.keys).union(waiting.map(\.home)) {
      guard let room = rooms[id.display] else { continue }
      var tiling = tilings[id] ?? Tiling()
      let members =
        (tiled.map(\.id).filter { homes[$0] == id }
        + waiting.filter { $0.home == id }.map(\.id)).filter { !unplaced.contains($0) }
      let visible = tiling.tree.slots.filter { !aside.contains($0) && present.contains($0) }
      tiling.sync(
        members, beside: recency.first(where: visible.contains) ?? visible.last,
        layout: layout(on: id.display), in: room, seen: seen[id], lead: focused)
      promote(in: &tiling, new: new, returned: returned, focused: focused)
      tilings[id] = members.isEmpty ? nil : tiling
    }
    if let focused, present.contains(focused) { focus(on: focused) }

    for id in changedLayouts { rebuild(id) }
    let connected = Set(self.displays.map(\.id))
    let before = hosts
    hosts = [:]
    for slot in tiled {
      guard let home = homes[slot.id], !connected.contains(home.display) else { continue }
      hosts[slot.id] = self.home(for: slot, preferring: before[slot.id]?.display)
    }
    // The tiles of a Space that is not shown are out of sight, not gone.
    for (id, var tiling) in edited where id == self.home(on: id.display) {
      guard let room = rooms[id.display] else { continue }
      let old = tiling.tree.slots.filter(present.contains)
      tiling.sync(
        shown(on: id), beside: recency.first(where: old.contains) ?? old.last,
        layout: layout(on: id.display), in: room)
      promote(in: &tiling, new: new, returned: returned, focused: focused)
      edited[id] = tiling
    }
    shareMain()
    forgetSizes()
    corners = corners.filter { present.contains($0.key) }
    for display in self.displays where display.showsDesktop {
      guard let room = rooms[display.id] else { continue }
      for tile in view(display.id).frames(in: room) {
        corners[tile.slot] = homes[tile.slot]?.display == display.id ? tile.frame.origin : nil
      }
    }
  }

  /// All windows of a stack are asked for one size, which is another one when windows come or go. What a
  /// terminal rounds up from the old one would then look like its minimum, and nothing would be left
  /// for the strips. So each stack asks again, and so does the layout after it.
  private mutating func forgetSizes() {
    for display in displays {
      let home = self.home(on: display.id)
      let view = self.view(display.id)
      let stack = rooms[display.id].flatMap { room in
        view.isStacked ? Stack(slots: Set(view.tree.slots), room: room) : nil
      }
      guard stacks[home] != stack else { continue }
      stacks[home] = stack
      for slot in view.tree.slots {
        for id in tilings.keys {
          tilings[id]?.minimums[slot] = nil
          tilings[id]?.maximums[slot] = nil
        }
      }
    }
  }

  /// The displays change, so the guests leave or come from elsewhere. What the user did to the own
  /// tiles of a display meanwhile stays.
  private mutating func keepEdits() {
    for (id, var tiling) in edited {
      guard let room = rooms[id.display], tilings[id] != nil else { continue }
      tiling.sync(
        tiling.tree.slots.filter { homes[$0] == id }, beside: nil,
        layout: layout(on: id.display), in: room)
      if !tiling.tree.isEmpty { tilings[id] = tiling }
    }
    edited = [:]
  }

  /// The one that its tree is made for, so never Fullscreen.
  func layout(on display: UInt32) -> TileLayout { layouts[display] ?? .dwindle }

  /// The user took a tile to an edge. The session then changes the setting too.
  mutating func cover(_ display: UInt32, _ isCovered: Bool) {
    if isCovered { covered.insert(display) } else { covered.remove(display) }
  }

  /// Arrange every desktop of a display again in its current order.
  private mutating func rebuild(_ display: UInt32) {
    func rebuilt(_ all: [Home: Tiling]) -> [Home: Tiling] {
      var all = all
      for (id, old) in all where id.display == display {
        guard let room = rooms[id.display] else { continue }
        var tiling = Tiling()
        // The Main layout is chosen for the window with focus.
        let shown = old.tree.slots.filter { !aside.contains($0) }
        tiling.sync(
          old.tree.slots, beside: nil, layout: layout(on: display), in: room,
          lead: recency.first(where: shown.contains)
            ?? shown.first { mainRules[$0] != nil } ?? shown.first)
        noteChoice(in: &tiling, before: nil)
        tiling.minimums = old.minimums
        tiling.maximums = old.maximums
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

  /// Give every tile the desktop that its window is on. Tiles never change display by this, except
  /// when the user moved the window in Mission Control. While their display is away they keep their
  /// desktop.
  private mutating func followSpaces(_ slots: [Slot], afterOverview: Bool) {
    let old = spaces
    spaces = [:]
    var moves: [(slot: Int, from: Home, to: Home)] = []
    for slot in slots {
      spaces[slot.id] = slot.space
      guard let home = homes[slot.id], let display = display(home.display) else { continue }
      var to = home
      if let space = slot.space, display.desktops.contains(space) {
        to = Home(display: display.id, space: space)
      } else if let space = slot.space,
        let owner = displays.first(where: { $0.desktops.contains(space) })
      {
        let shown = self.home(on: display.id)
        // Most of it is on the next display, but it is where its tile was. Nobody moved it.
        // A Space can also change display with its windows, and those then follow it.
        let reaches = display.desktops.contains(home.space) && reaches(slot, onto: owner)
        if reaches && !(afterOverview && old[slot.id] != space) { continue }
        if afterOverview || slot.exclusion == .elsewhere {
          // Only the user can take a window to a Space that is not shown.
          to = Home(display: owner.id, space: space)
        } else if home != shown {
          // It is on screen, but its own Space is not, and no app can take it out of that. So the
          // user did, unless its display was away and has just come back.
          let returns = hosts[slot.id] != nil && display.showsDesktop
          to = returns ? shown : Home(display: owner.id, space: space)
        }
        // Otherwise its app may have moved it, and it is put back.
      } else if !display.desktops.contains(home.space) {
        // The Space is gone. macOS moves its windows to another one.
        to = refuge(on: display)
      }
      if to != home { moves.append((slot.id, home, to)) }
    }
    for (from, group) in Dictionary(grouping: moves, by: \.from) {
      // A Space can get another ID. Its tiles then keep their arrangement.
      if let to = group.first?.to, group.allSatisfy({ $0.to == to }), tilings[to] == nil,
        to.display == from.display,
        Set(tilings[from]?.tree.slots ?? []).subtracting(departed.map(\.id))
          .isSubset(of: group.map(\.slot))
      {
        // Each then drops the tiles that are not there.
        tilings[to] = tilings[from]
      }
      for move in group { homes[move.slot] = move.to }
    }
    // Places without a window go along when their Space is gone.
    for index in departed.indices {
      let home = departed[index].home
      guard let display = display(home.display), !display.desktops.contains(home.space) else {
        continue
      }
      let moved = moves.first { $0.from == home && $0.to.display == home.display }
      let to = moved?.to ?? refuge(on: display)
      if tilings[to] == nil { tilings[to] = tilings[home] }
      departed[index].home = to
    }
  }

  /// Whether a window that is too large for its tile covers more of another display than of its own.
  /// macOS then counts it on the Space there. It is still where its tile was shown last.
  private func reaches(_ slot: Slot, onto other: Display) -> Bool {
    let frame = slot.lastSeen.frame
    guard let corner = corners[slot.id], nearest(to: frame, of: displays) == other.id else {
      return false
    }
    return abs(corner.x - frame.minX) <= 2 && abs(corner.y - frame.minY) <= 2
  }

  /// Where the tiles of a Space that is gone go.
  private func refuge(on display: Display) -> Home {
    let space = display.showsDesktop ? display.space : display.desktops.first
    return Home(display: display.id, space: space ?? display.space)
  }

  /// Where a window without a home here should be: on its Space if macOS says which one that is.
  private func home(for slot: Slot, preferring preferred: UInt32? = nil) -> Home? {
    let owners = displays.filter { display in slot.space.map(display.desktops.contains) ?? false }
    let choices = owners.isEmpty ? displays : owners
    let id =
      choices.first { $0.id == preferred }?.id ?? nearest(to: slot.lastSeen.frame, of: choices)
    return id.map { id in
      owners.isEmpty ? home(on: id) : Home(display: id, space: slot.space ?? 0)
    }
  }

  /// The display showing most of a frame. A window left outside every display goes to the closest.
  private func nearest(to frame: CGRect, of displays: [Display]) -> UInt32? {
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

  /// The slots with a tile on a desktop that is shown. Guests from displays that are away follow
  /// its own.
  private func shown(on home: Home) -> [Int] {
    let guests = tilings.keys.sorted().filter { $0 != home }.flatMap { id in
      tilings[id]?.tree.slots.filter { hosts[$0] == home } ?? []
    }
    return ((tilings[home]?.tree.slots ?? []) + guests).filter { !aside.contains($0) }
  }

  /// The tiles on a connected display.
  public func view(_ display: UInt32) -> Tiling {
    var view = tiles(on: display)
    view.isFullscreen = covered.contains(display)
    return view
  }

  private func tiles(on display: UInt32) -> Tiling {
    let home = self.home(on: display)
    let own = tilings[home] ?? Tiling()
    let slots = shown(on: home)
    guard let room = rooms[display], edited[home] != nil || slots != own.tree.slots else {
      return own
    }
    var view = edited[home] ?? own
    view.sync(slots, beside: nil, layout: layout(on: display), in: room)
    // With guests only, one of them is main. Otherwise the tree already has the share.
    if own.main == nil, edited[home] == nil, let main = view.main {
      view.share(by: mainRules[main.slot], in: room)
    }
    let shown = Set(slots)
    view.minimums = tilings.values.reduce(into: [:]) { all, tiling in
      all.merge(tiling.minimums.filter { shown.contains($0.key) }) { own, _ in own }
    }
    view.maximums = tilings.values.reduce(into: [:]) { all, tiling in
      all.merge(tiling.maximums.filter { shown.contains($0.key) }) { own, _ in own }
    }
    return view
  }

  /// One target for every window that can be tiled now, by display and then in tree order.
  public func plan(_ slots: [Slot]) -> [Placement] {
    let slots = Dictionary(uniqueKeysWithValues: slots.map { ($0.id, $0) })
    return displays.flatMap { display -> [Placement] in
      guard display.showsDesktop, let room = rooms[display.id] else { return [] }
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
    let display = (hosts[slot] ?? home).display
    guard let room = rooms[display] else { return false }
    let before = view(display)
    // Its Space may not be the one that is shown.
    guard before.tree.slots.contains(slot) else { return false }
    var after = before
    guard after.learn(slot, asked: target, got: actual, in: room) else { return false }
    let small =
      actual.width - target.width <= Self.grid && actual.height - target.height <= Self.grid
    // A stack has no shape, and `Tiling.learn` leaves such a size alone if the strips can bear it.
    if small, !before.isStacked, !after.shown(in: room).hasSameShape(as: before.shown(in: room)) {
      return false
    }
    tilings[home]?.minimums[slot] = after.minimums[slot]
    return true
  }

  /// The size that a window did not go above, or nil if it filled its tile or the limit is known. A
  /// slow app or macOS can also leave a window short, so the caller makes sure before it is learned.
  func limit(_ slot: Int, asked target: CGRect, got actual: CGRect) -> CGSize? {
    guard let home = homes[slot], tilings[home] != nil else { return nil }
    return view((hosts[slot] ?? home).display).limit(slot, asked: target, got: actual)
  }

  /// A window that is larger than its limit was only slow.
  mutating func dropLimit(_ slot: Int, below size: CGSize) {
    guard let home = homes[slot], let limit = tilings[home]?.maximums[slot],
      size.width > limit.width || size.height > limit.height
    else { return }
    tilings[home]?.maximums[slot] = nil
  }

  mutating func learn(_ slot: Int, limit: CGSize) {
    guard let home = homes[slot] else { return }
    tilings[home]?.maximums[slot] = limit
  }
}
