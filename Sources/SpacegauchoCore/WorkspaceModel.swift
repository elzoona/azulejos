import CoreGraphics

/// Which slots belong together, on which display, and what is on screen. It knows nothing about
/// windows or how one is hidden. Every operation changes only this value. The host then compares
/// the new `plan` with the one it applied last.
///
/// What a display shows is not stored. It is the workspace used last among those whose home
/// resolves to that display. So homes, history and screens cannot contradict each other, and a
/// display that returns shows what it showed before (#386, #400, #404).
public struct WorkspaceModel: Equatable, Sendable {
  public private(set) var mode: WorkspaceMode
  public private(set) var displays = WorkspaceDisplays.none
  /// Active and dormant ones, in order of name.
  var all: [Workspace]
  /// Used workspaces, the last one first. The first active one has focus.
  var history: [WorkspaceID] = []
  var order: [WorkspaceName] = []
  var nextID: Int
  /// These two belong to the settings and are not saved here.
  public var layout = TileLayout.dwindle
  public var gaps = Gaps()

  /// A new model has no displays. Pass them to `connect` before the first plan.
  public init(mode: WorkspaceMode = .shared) {
    self.mode = mode
    all = WorkspaceName.numbers.enumerated().map {
      Workspace(
        id: WorkspaceID(raw: $0.offset + 1), mode: .shared, name: $0.element,
        home: $0.element.defaultHome)
    }
    nextID = all.count + 1
  }

  init(
    mode: WorkspaceMode, all: [Workspace], history: [WorkspaceID], order: [WorkspaceName],
    nextID: Int
  ) {
    self.mode = mode
    self.all = all
    self.history = history
    self.order = order
    self.nextID = nextID
  }

  // MARK: Reading

  /// The workspaces of the current mode in the user's order.
  public var workspaces: [Workspace] {
    func rank(_ workspace: Workspace) -> Int {
      workspace.name.flatMap { order.firstIndex(of: $0) } ?? order.count
    }
    return all.filter { !$0.isDormant }.enumerated().sorted {
      (rank($0.element), $0.offset) < (rank($1.element), $1.offset)
    }.map(\.element)
  }

  public var slots: [Int] { workspaces.flatMap(\.slots) }

  public subscript(id: WorkspaceID) -> Workspace? { index(of: id).map { all[$0] } }

  public func workspace(named name: WorkspaceName) -> Workspace? {
    all.first { $0.name == name && !$0.isDormant }
  }

  public func workspace(holding slot: Int) -> Workspace? {
    all.first { !$0.isDormant && $0.recency.contains(slot) }
  }

  /// The display a workspace is on, whether it is shown or not.
  public func display(of id: WorkspaceID) -> DisplayKey? {
    self[id].flatMap { displays.resolve($0.home) }
  }

  public func shown(on display: DisplayKey) -> WorkspaceID? {
    guard displays[display] != nil else { return nil }
    return front(of: all.filter { !$0.isDormant }, on: display)
  }

  private func front(of workspaces: [Workspace], on display: DisplayKey) -> WorkspaceID? {
    let here = workspaces.filter { displays.resolve($0.home) == display }.map(\.id)
    return history.first(where: here.contains) ?? here.first
  }

  public func isShown(_ id: WorkspaceID) -> Bool {
    display(of: id).map { shown(on: $0) == id } ?? false
  }

  /// The workspace with focus. It may be empty.
  public var focused: WorkspaceID? { history.first { self[$0] != nil } }

  /// The workspace that had focus before, on any display.
  public var previous: WorkspaceID? { history.filter { self[$0] != nil }.dropFirst().first }

  /// The next workspace on the same display. The ends do not wrap. Steps for looking around skip
  /// empty ones, but a slot can also be sent to one of those.
  public func neighbor(of id: WorkspaceID, _ step: Step, occupied: Bool = true) -> WorkspaceID? {
    let home = display(of: id)
    let listed = workspaces.filter {
      $0.id == id || (!occupied || !$0.isEmpty) && displays.resolve($0.home) == home
    }
    guard let index = listed.firstIndex(where: { $0.id == id }) else { return nil }
    let next = index + (step == .next ? 1 : -1)
    return listed.indices.contains(next) ? listed[next].id : nil
  }

  // MARK: Focus

  /// Show a workspace on its own display and give it focus. Its last focused slot is the target. If
  /// it is on screen already, only the focus moves.
  @discardableResult
  public mutating func show(_ id: WorkspaceID) -> Bool {
    guard self[id] != nil else { return false }
    history.removeAll { $0 == id }
    history.insert(id, at: 0)
    return true
  }

  @discardableResult
  public mutating func showPrevious() -> Bool { previous.map { show($0) } ?? false }

  @discardableResult
  public mutating func show(_ step: Step) -> Bool {
    focused.flatMap { neighbor(of: $0, step) }.map { show($0) } ?? false
  }

  /// A slot has focus, by the user's choice here or by activation from outside. A hidden workspace
  /// comes up with that slot, not with the one it remembers.
  @discardableResult
  public mutating func focus(_ slot: Int) -> Bool {
    guard let index = owner(of: slot) else { return false }
    all[index].touch(slot)
    return show(all[index].id)
  }

  // MARK: Slots

  /// Add slots as tiles, or as floats at their own size, to the focused workspace unless another is
  /// given. They do not take focus: call `focus` when one has it. All are added or none.
  @discardableResult
  public mutating func insert(
    _ slots: [Int], into id: WorkspaceID? = nil, floating: Bool = false
  ) -> Bool {
    guard Set(slots).count == slots.count, slots.allSatisfy({ owner(of: $0) == nil }),
      let index = id.map({ index(of: $0) }) ?? focused.flatMap({ index(of: $0) })
        ?? all.firstIndex(where: { !$0.isDormant })
    else { return false }
    all[index].add(
      tiles: floating ? [] : slots, floats: floating ? slots.map { FloatingSlot(slot: $0) } : [],
      layout: layout, in: room(for: all[index]))
    return true
  }

  /// Forget closed slots. Focus goes to the slot of the same workspace that had it before. The
  /// workspace stays on screen when none is left.
  public mutating func remove(_ slots: Set<Int>) {
    for index in all.indices { take(slots, from: index) }
  }

  /// Give a slot's place, focus and memories to another one.
  @discardableResult
  public mutating func replace(_ slot: Int, with new: Int) -> Bool {
    guard owner(of: slot) != nil, owner(of: new) == nil else { return false }
    for index in all.indices { all[index].replace(slot, with: new) }
    return true
  }

  /// Send a slot to another workspace without switching to it. If that is on screen anyway and the
  /// slot has focus, focus stays with the slot (#517). Otherwise focus stays where it is.
  @discardableResult
  public mutating func send(_ slot: Int, to id: WorkspaceID, beside anchor: Int? = nil) -> Bool {
    guard let source = owner(of: slot), let target = index(of: id), source != target else {
      return false
    }
    let hadFocus = focused == all[source].id && all[source].recency.first == slot
    // A place on the display that the user moved it away from is no longer wanted.
    if all[source].home != all[target].home { forgetPlaces(of: [slot]) }
    let float = all[source].floats.first { $0.slot == slot }
    take([slot], from: source)
    all[target].add(
      tiles: float == nil ? [slot] : [], floats: float.map { [$0] } ?? [], beside: anchor,
      layout: layout, in: room(for: all[target]))
    if hadFocus, isShown(id) { focus(slot) }
    return true
  }

  /// Move a slot to whatever another display shows. `beside` is the tile it lands next to, as in
  /// `Navigation.Landing`.
  @discardableResult
  public mutating func send(
    _ slot: Int, toDisplay display: DisplayKey, beside anchor: Int? = nil
  ) -> Bool {
    shown(on: display).map { send(slot, to: $0, beside: anchor) } ?? false
  }

  /// Lift a tile out of the tree, to its present frame if that is known.
  @discardableResult
  public mutating func float(_ slot: Int, at frame: CGRect? = nil) -> Bool {
    guard let index = owner(of: slot), all[index].tiling.tree.slots.contains(slot) else {
      return false
    }
    let room = room(for: all[index])
    all[index].tiling.sync(
      all[index].tiling.tree.slots.filter { $0 != slot }, beside: all[index].anchor,
      layout: layout, in: room)
    let area = displays.resolve(all[index].home).flatMap { displays[$0]?.area }
    let seen = frame.flatMap { frame in area.flatMap { FloatingSlot.Seen(frame, in: $0) } }
    all[index].floats.append(FloatingSlot(slot: slot, seen: seen))
    return true
  }

  /// Put a float back beside the tile that had focus last.
  @discardableResult
  public mutating func retile(_ slot: Int) -> Bool {
    guard let index = owner(of: slot), all[index].floats.contains(where: { $0.slot == slot }) else {
      return false
    }
    all[index].floats.removeAll { $0.slot == slot }
    all[index].tiling.sync(
      all[index].tiling.tree.slots + [slot], beside: all[index].anchor, layout: layout,
      in: room(for: all[index]))
    return true
  }

  /// The user left a float at this frame. If its center is on another display it joins what that
  /// shows. Report only frames seen after the last plan was applied, or an old one moves it back.
  /// A hidden float is refused: wherever its window is now, it is not where the user put it.
  @discardableResult
  public mutating func moveFloat(_ slot: Int, to frame: CGRect) -> Bool {
    guard var index = owner(of: slot), isShown(all[index].id),
      all[index].floats.contains(where: { $0.slot == slot }),
      let home = displays.resolve(all[index].home)
    else { return false }
    let key = displays.holding(CGPoint(x: frame.midX, y: frame.midY)) ?? home
    guard let area = displays[key]?.area, let seen = FloatingSlot.Seen(frame, in: area) else {
      return false
    }
    if key != home {
      send(slot, toDisplay: key)
      guard let next = owner(of: slot) else { return false }
      index = next
    }
    all[index].floats = all[index].floats.map {
      $0.slot == slot ? FloatingSlot(slot: slot, seen: seen) : $0
    }
    return true
  }

  /// Change the tiles of a workspace in the room they have. Nil if it is not active, or if the
  /// change added or removed a slot, which is undone.
  @discardableResult
  public mutating func edit<Result>(
    _ id: WorkspaceID, _ change: (inout Tiling, Room) -> Result
  ) -> Result? {
    guard let index = index(of: id) else { return nil }
    var tiling = all[index].tiling
    let result = change(&tiling, room(for: all[index]))
    guard Set(tiling.tree.slots) == Set(all[index].tiling.tree.slots) else { return nil }
    if tiling.tree.isEmpty { tiling.isFullscreen = false }
    all[index].tiling = tiling
    return result
  }

  // MARK: Workspaces

  /// Move a workspace to another display for good, show it there and give it focus. What that
  /// display showed is hidden. The old display shows the workspace it used before.
  @discardableResult
  public mutating func move(_ id: WorkspaceID, toDisplay display: DisplayKey) -> Bool {
    guard mode == .shared, displays[display] != nil, let from = self.display(of: id),
      from != display
    else { return false }
    show(id)
    return assign(id, to: displays.home(for: display))
  }

  /// Change a home in the settings. A workspace without focus does not come up on its new display,
  /// even if it was used later than the one there (#542). With focus it stays on screen.
  @discardableResult
  public mutating func assign(_ id: WorkspaceID, to home: WorkspaceHome) -> Bool {
    guard let index = all.firstIndex(where: { $0.id == id }), all[index].mode == .shared,
      all[index].home != home
    else { return false }
    let from = displays.resolve(all[index].home)
    // The names may be dormant. Then this is what the display shows once they return.
    let names = all.filter { $0.mode == .shared }
    let front = displays.resolve(home).flatMap { front(of: names, on: $0) }
    let hasFocus = focused == id
    all[index].home = home
    if displays.resolve(home) != from {
      // Sizes learned on one display may be wrong on another.
      all[index].tiling.minimums = [:]
      if !all[index].isDormant { forgetPlaces(of: Set(all[index].recency)) }
    }
    if let front, front != id, !hasFocus {
      history.removeAll { $0 == id }
      if !history.contains(front) { history.append(front) }
      history.insert(id, at: history.firstIndex(of: front)! + 1)
    }
    settle()
    return true
  }

  /// Enable exactly these letters. One that still holds slots stays, and is returned (#424).
  @discardableResult
  public mutating func enable(letters: Set<WorkspaceName>) -> Set<WorkspaceName> {
    let letters = letters.filter(\.isLetter)
    let present = Set(all.compactMap(\.name))
    let dormant = all.contains { $0.mode == .shared && $0.isDormant }
    for name in letters.subtracting(present).sorted() {
      add(mode: .shared, name: name, home: name.defaultHome, isDormant: dormant)
    }
    let dropped = all.filter { workspace in
      workspace.name.map { $0.isLetter && !letters.contains($0) } ?? false
    }
    let gone = Set(dropped.filter(\.isEmpty).map(\.id))
    all.removeAll { gone.contains($0.id) }
    history.removeAll(where: gone.contains)
    settle()
    return Set(dropped.compactMap { gone.contains($0.id) ? nil : $0.name })
  }

  /// List these workspaces first. The others follow by number, then letter.
  public mutating func setOrder(_ names: [WorkspaceName]) {
    var seen: Set<WorkspaceName> = []
    order = names.filter { seen.insert($0).inserted }
  }

  // MARK: Displays and modes

  /// The displays changed. Homes and trees stay, so the same displays bring back the same screens.
  /// Without any display nothing is on screen and nothing else changes.
  public mutating func connect(_ displays: WorkspaceDisplays) {
    guard displays != self.displays else { return }
    self.displays = displays
    for index in all.indices { all[index].tiling.minimums = [:] }
    settle()
  }

  /// Without a display the new mode starts when one is connected.
  public mutating func setMode(_ mode: WorkspaceMode) {
    self.mode = mode
    settle()
  }

  // MARK: Helpers

  func index(of id: WorkspaceID) -> Int? { all.firstIndex { $0.id == id && !$0.isDormant } }

  func owner(of slot: Int) -> Int? {
    all.firstIndex { !$0.isDormant && $0.recency.contains(slot) }
  }

  /// While no display is connected new tiles still need a shape to split.
  private static let standIn = Room(
    area: CGRect(x: 0, y: 0, width: 1600, height: 1000), gaps: Gaps())!

  func room(for workspace: Workspace) -> Room {
    guard let key = displays.resolve(workspace.home), let area = displays[key]?.area else {
      return Self.standIn
    }
    return Room(area: area, gaps: gaps) ?? Room(area: area, gaps: Gaps()) ?? Self.standIn
  }

  mutating func take(_ slots: Set<Int>, from index: Int) {
    all[index].remove(slots, layout: layout, in: room(for: all[index]))
  }

  private mutating func forgetPlaces(of slots: Set<Int>) {
    for index in all.indices where all[index].isDormant { take(slots, from: index) }
  }

  mutating func add(
    mode: WorkspaceMode, name: WorkspaceName? = nil, home: WorkspaceHome, isDormant: Bool
  ) {
    var new = Workspace(id: WorkspaceID(raw: nextID), mode: mode, name: name, home: home)
    new.isDormant = isDormant
    nextID += 1
    // Letters follow the numbers. Workspaces without a name come last, the oldest first.
    let index =
      name.flatMap { name in all.firstIndex { $0.name.map { name < $0 } ?? true } } ?? all.count
    all.insert(new, at: index)
  }
}
