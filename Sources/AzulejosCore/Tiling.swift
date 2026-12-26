import CoreGraphics

/// The tree of one display area with what is set beside it: whether the Fullscreen or the Stacked
/// layout shows it, and the sizes windows refused. The tree stays as the user requested it, so leaving
/// Fullscreen returns to it.
public struct Tiling: Equatable, Sendable {
  public private(set) var tree: LayoutTree
  /// The large tile, only in the Main layout.
  public private(set) var main: MainTile?
  /// Every tile covers the whole area. `Arrangement.view` sets it from the layout of the display.
  public var isFullscreen = false
  /// The tiles lie on each other, see `Cascade`. The tree then only has their order.
  var isStacked = false
  /// The smallest size each window has accepted so far. Clear it when the displays change: a size
  /// measured on another display may be wrong here.
  public var minimums: [Int: CGSize] = [:]
  /// The largest size of each window that did not fill its tile, infinite where it did. Cleared like
  /// `minimums`, and when the user makes the tile larger.
  var maximums: [Int: CGSize] = [:]
  /// A resized temporary stack. It holds only while everything it was made from is unchanged.
  private var adjusted: Adjusted?

  private struct Adjusted: Equatable {
    var requested: LayoutTree
    var minimums: [Int: CGSize]
    var maximums: [Int: CGSize]
    var room: Room
    var shown: LayoutTree
  }

  public init(_ tree: LayoutTree = LayoutTree(), main: MainTile? = nil) {
    self.tree = tree
    self.main = main
  }

  /// The tree on screen in any layout but Fullscreen. It differs from the requested one while
  /// minimum sizes do not fit that.
  public func shown(in room: Room) -> LayoutTree {
    // `Cascade` makes room for them.
    if isStacked { return tree }
    if let adjusted, adjusted.requested == tree, adjusted.minimums == minimums,
      adjusted.maximums == maximums, adjusted.room == room
    {
      return adjusted.shown
    }
    return tree.fitted(to: minimums, maximums: maximums, in: room)
  }

  /// Tiles share space, so none is beside another one.
  var hasOverlaps: Bool { isFullscreen || isStacked }

  private func cascade(in room: Room) -> Cascade {
    let slots = tree.slots
    return Cascade(slots.count, minimums: slots.compactMap { minimums[$0] }, in: room)
  }

  /// One frame per slot, in tree order.
  public func frames(in room: Room) -> [TileFrame] {
    if isStacked, !isFullscreen {
      let cascade = cascade(in: room)
      return tree.slots.enumerated().map { TileFrame(slot: $1, frame: cascade.frame($0)) }
    }
    return isFullscreen
      ? tree.slots.map { TileFrame(slot: $0, frame: room.bounds) }
      : shown(in: room).frames(in: room)
  }

  /// The frames of tiles and of the empty places that a tile can be dropped on.
  func places(in room: Room) -> [TileFrame] {
    hasOverlaps ? frames(in: room) : shown(in: room).places(in: room)
  }

  /// See `LayoutTree.sync`.
  ///
  /// `seen` is the tree the user looks at, if it is not this one, because tiles are set aside or
  /// belong to another display. `lead` becomes the main tile if there is none yet.
  @discardableResult
  public mutating func sync(
    _ slots: [Int], beside focused: Int?, layout: TileLayout, in room: Room,
    seen: LayoutTree? = nil, lead: Int? = nil
  ) -> Bool {
    isStacked = layout == .stacked
    let changed =
      if layout == .main {
        tree.syncMain(slots, main: &main, lead: lead, beside: focused, in: room)
      } else {
        tree.sync(slots, beside: focused, layout: layout, in: room, shown: seen ?? shown(in: room))
      }
    guard changed else { return false }
    if layout != .main { main = nil }
    let kept = Set(slots)
    minimums = minimums.filter { kept.contains($0.key) }
    maximums = maximums.filter { kept.contains($0.key) }
    return true
  }

  /// A window that kept a larger size than asked cannot be smaller. Returns whether this is news, so
  /// the frames should be applied again. Each new round can reveal the minimum of another window
  /// that had to shrink (#413, #492). The caller limits the rounds, at least one per tile.
  public mutating func learn(
    _ slot: Int, asked target: CGRect, got actual: CGRect, in room: Room
  ) -> Bool {
    guard !isFullscreen, tree.slots.contains(slot), Cell(target) != nil, Cell(actual) != nil else {
      return false
    }
    let known = minimums[slot] ?? .zero
    var size = known
    var noise = (x: CGFloat(LayoutTree.noise), y: CGFloat(LayoutTree.noise))
    if isStacked {
      // Making room changes the size of every window. Half a strip is still enough to hit, so what a
      // terminal rounds up is not worth that.
      let step = cascade(in: room).step
      noise = (max(noise.x, CGFloat(step.x / 2)), max(noise.y, CGFloat(step.y / 2)))
    }
    if actual.width > target.width + noise.x {
      size.width = max(size.width, min(actual.width, room.bounds.width))
    }
    if actual.height > target.height + noise.y {
      size.height = max(size.height, min(actual.height, room.bounds.height))
    }
    guard size != known else { return false }
    minimums[slot] = size
    return true
  }

  /// A window can round its size down, as terminals do. Fewer points than this may stay empty.
  private static let rounding: CGFloat = 40

  /// The largest size of a window that did not fill its tile, or nil if that is no news. In layouts
  /// where tiles overlap nobody could use the rest.
  func limit(_ slot: Int, asked target: CGRect, got actual: CGRect) -> CGSize? {
    guard !hasOverlaps, tree.slots.contains(slot), Cell(target) != nil, Cell(actual) != nil else {
      return nil
    }
    let known = maximums[slot] ?? CGSize(width: CGFloat.infinity, height: .infinity)
    var size = known
    if target.width - actual.width > Self.rounding { size.width = min(known.width, actual.width) }
    if target.height - actual.height > Self.rounding {
      size.height = min(known.height, actual.height)
    }
    return size == known ? nil : size
  }

  // MARK: Structure

  public enum Move: Equatable, Sendable {
    /// The other one may be an empty place.
    case swapped(with: Int)
    /// The tile now spans the area on that side of the others.
    case docked
    /// Nothing lies that way here. `Navigation.landing` says where it goes on another display.
    case edge
    /// The layout is Fullscreen, or the slot is not here.
    case unavailable
  }

  /// Move a tile one step: past its neighbor, else across the outermost split, else off the area.
  public mutating func move(_ slot: Int, toward direction: Direction, in room: Room) -> Move {
    guard !isFullscreen, tree.slots.contains(slot) else { return .unavailable }
    if isStacked {
      // To the next place that way. The last one leads to the next display.
      let slots = tree.slots
      let next = (slots.firstIndex(of: slot) ?? 0) + (direction.isBackward ? -1 : 1)
      guard slots.indices.contains(next) else { return .edge }
      swap(slot, slots[next])
      return .swapped(with: slots[next])
    }
    let shown = shown(in: room)
    let tiles = shown.places(in: room).map {
      Navigation.Tile(slot: $0.slot, display: 0, frame: $0.frame)
    }
    if case .tile(let neighbor, _) = Navigation(displays: [], tiles: tiles)
      .destination(from: slot, toward: direction)
    {
      swap(slot, neighbor)
      return .swapped(with: neighbor)
    }
    guard direction.axis != shown.axis else { return .edge }
    var docked = tree
    // While tiles are temporarily stacked this may only rebuild the requested tree. Then the user
    // means to leave the display (#373).
    guard docked.dock(slot, toward: direction), !docked.hasSameShape(as: tree) else { return .edge }
    tree = docked
    return .docked
  }

  @discardableResult
  public mutating func nest(_ slot: Int, beside target: Int, toward direction: Direction) -> Bool {
    !hasOverlaps && tree.nest(slot, beside: target, toward: direction)
  }

  @discardableResult
  public mutating func swap(_ first: Int, _ second: Int) -> Bool {
    guard !isFullscreen, tree.swap(first, second) else { return false }
    // Main is a place, unless the other one is empty.
    if min(first, second) >= 0 {
      if main?.slot == first {
        main = main?.with(second)
      } else if main?.slot == second {
        main = main?.with(first)
      }
    }
    return true
  }

  @discardableResult
  public mutating func dock(_ slot: Int, toward direction: Direction) -> Bool {
    !hasOverlaps && tree.dock(slot, toward: direction)
  }

  /// See `LayoutTree.snap`. All of the display is a layout, see `Arrangement.snap`.
  @discardableResult
  public mutating func snap(_ slot: Int, to part: Snap) -> Bool {
    !hasOverlaps && tree.snap(slot, to: part)
  }

  mutating func fill() -> Bool {
    tree.removeVacancies()
    return true
  }

  /// Swap a tile with the main one, which this makes it. The sizes belong to the places.
  @discardableResult
  public mutating func makeMain(_ slot: Int) -> Bool {
    guard !isFullscreen, let old = main?.slot ?? tree.slots.first, tree.swap(slot, old) else {
      return false
    }
    main = main?.with(slot) ?? MainTile(slot: slot)
    return true
  }

  /// The same for a listed app. The Fullscreen layout does not matter, because nobody asked.
  mutating func lead(_ slot: Int) {
    guard let old = main?.slot else { return }
    tree.trade(slot, old)
    main = main?.with(slot)
  }

  mutating func choose(over apps: Set<String>) { main?.over = apps }

  /// Give the main tile the share that the list has for its app. After that it has its usual one
  /// again. Nothing changes while the same rule applies, so a share changed by hand stays.
  mutating func share(by rule: MainRule?, in room: Room) {
    guard var tile = main, tile.rule != rule else { return }
    if tile.rule == nil { tile.usual = tree.mainShare(of: tile.slot, in: room) ?? tile.share }
    tile.share = rule.map { Double($0.percent) / 100 } ?? tile.usual ?? MainTile.share
    if rule == nil { tile.usual = nil }
    tile.rule = rule
    main = tile
    tree.share(tile.share, toMain: tile.slot, in: room)
  }

  /// Give a slot's place to another one, whose window may accept other sizes.
  @discardableResult
  public mutating func replace(_ slot: Int, with new: Int) -> Bool {
    guard tree.replace(slot, with: new) else { return false }
    if main?.slot == slot { main?.slot = new }
    minimums[slot] = nil
    maximums[slot] = nil
    return true
  }

  /// Flip the outermost split.
  ///
  /// `visible` are the tiles on screen, if some are set aside. Then it is their outermost split.
  public mutating func toggleAxis(among visible: Set<Int>? = nil) {
    tree.toggleAxis(among: visible)
  }

  // MARK: Sizes

  @discardableResult
  public mutating func resize(_ slot: Int, by points: Int, in room: Room) -> Bool {
    size(in: room) { $0.resize(slot, by: points, in: room, minimums: $1) }
  }

  @discardableResult
  public mutating func resize(_ slot: Int, axis: Axis, to points: Int, in room: Room) -> Bool {
    size(in: room) { $0.resize(slot, axis: axis, to: points, in: room, minimums: $1) }
  }

  @discardableResult
  public mutating func resize(_ slot: Int, to frame: CGRect, in room: Room) -> Bool {
    size(in: room) { $0.resize(slot, to: frame, in: room, minimums: $1) }
  }

  @discardableResult
  public mutating func balance(_ slot: Int, in room: Room) -> Bool {
    size(in: room) { $0.balance(slot, in: room, minimums: $1) }
  }

  /// Take over the sizes of a view without the tiles that are set aside.
  mutating func weigh(like view: Tiling, in room: Room) {
    // If the main window is set aside, the view has another one in its place.
    guard let own = main?.slot, let other = view.main?.slot, own != other,
      tree.slots.contains(other)
    else { return tree.weigh(like: view.tree, in: room) }
    tree.trade(own, other)
    tree.weigh(like: view.tree, in: room)
    tree.trade(own, other)
  }

  /// Sizes are changed on the tree the user sees. While that has a temporary stack the change is
  /// kept beside the tree, or the stack would become permanent (#197).
  private mutating func size(
    in room: Room, _ change: (inout LayoutTree, [Int: CGSize]) -> Bool
  ) -> Bool {
    guard !hasOverlaps else { return false }
    var shown = shown(in: room)
    let before = shown
    guard change(&shown, minimums) else { return false }
    // The user wants a tile to be larger than its window was. It may have another limit by now.
    let old = Dictionary(
      uniqueKeysWithValues: before.frames(in: room).map { ($0.slot, $0.frame.size) })
    for tile in shown.frames(in: room) {
      guard let limit = maximums[tile.slot], let old = old[tile.slot] else { continue }
      if tile.frame.width > max(limit.width, old.width)
        || tile.frame.height > max(limit.height, old.height)
      {
        maximums[tile.slot] = nil
      }
    }
    if shown.hasSameShape(as: tree) {
      if let main { shown.keepShare(of: main.slot, from: tree, before: before, in: room) }
      tree = shown
    } else {
      adjusted = Adjusted(
        requested: tree, minimums: minimums, maximums: maximums, room: room, shown: shown)
    }
    return true
  }
}

/// Minimum sizes belong to running windows and are learned again. Files of earlier versions can also
/// have `fullscreen`, from before that was a layout. It is ignored.
extension Tiling: Codable {
  private enum CodingKeys: String, CodingKey {
    case tree, main
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    tree = try values.decode(LayoutTree.self, forKey: .tree)
    main = try values.decodeIfPresent(MainTile.self, forKey: .main)
    if let main, main.slot < 0 || !tree.slots.contains(main.slot) {
      throw DecodingError.dataCorruptedError(
        forKey: .main, in: values, debugDescription: "The main tile is not in the tree")
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(tree, forKey: .tree)
    try values.encodeIfPresent(main, forKey: .main)
  }
}
