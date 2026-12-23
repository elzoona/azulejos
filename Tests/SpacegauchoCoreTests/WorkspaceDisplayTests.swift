import CoreGraphics
import Foundation
import Testing

@testable import SpacegauchoCore

/// Main shows 2 with three tiles and a float, the second display 7, and 7 has focus.
private func busy(_ displays: WorkspaceDisplays = Screens.two) -> WorkspaceModel {
  var model = WorkspaceModel.on(displays)
  model.put([1], in: "1")
  model.put([2, 3, 4], in: "2")
  model.put([6], in: "6")
  model.put([7, 8, 9], in: "7")
  model.edit(model.id("7")) { $0.resize(7, by: 120, in: $1) }
  model.float(4, at: box(200, 100, 400, 300))
  model.float(9, at: box(1300, 50, 400, 300))
  for slot in [6, 1, 3, 8] { model.focus(slot) }
  return model
}

// MARK: The arrangement

@Test func displaysAreOrderedByPositionAndContradictionsAreRefused() throws {
  let mixed = try #require(
    WorkspaceDisplays([Screens.third, Screens.first, Screens.second], main: Screens.b))
  #expect(mixed.members.map(\.key) == [Screens.a, Screens.b, Screens.c])
  #expect(mixed.secondary == Screens.a)
  #expect(mixed.neighbor(of: Screens.c, .next) == Screens.a)
  #expect(mixed.neighbor(of: Screens.a, .previous) == Screens.c)
  #expect(Screens.one.neighbor(of: Screens.a, .next) == nil)
  #expect(mixed.key(of: 13) == Screens.c)
  #expect(WorkspaceDisplays([Screens.first], main: Screens.b) == nil)
  #expect(WorkspaceDisplays([], main: Screens.a) == nil)
  let sameKey = Screens.member(Screens.a, x: 1000, id: 20)
  #expect(WorkspaceDisplays([Screens.first, sameKey], main: Screens.a) == nil)
  let sameID = Screens.member(Screens.b, x: 1000, id: 11)
  #expect(WorkspaceDisplays([Screens.first, sameID], main: Screens.a) == nil)
  let flat = WorkspaceDisplays.Member(
    key: Screens.a, display: Display(id: 1, area: box(0, 0, 0, 800)))
  #expect(WorkspaceDisplays([flat], main: Screens.a) == nil)
}

@Test func aNewDisplayNumberChangesNothing() throws {
  // macOS may renumber a display when it wakes or reconnects.
  var model = busy()
  let (before, plan) = (model, model.plan())
  let renumbered = try #require(
    WorkspaceDisplays(
      [Screens.member(Screens.a, x: 0, id: 12), Screens.member(Screens.b, x: 1000, id: 11)],
      main: Screens.a))
  model.connect(renumbered)
  #expect(model.all == before.all)
  #expect(model.plan().screens.map(\.id) == [12, 11])
  #expect(model.plan().change(from: plan) == .init(show: [], hide: []))
}

// MARK: Shared

@Test func unpluggingKeepsTheFocusedWorkspaceUpAndReconnectingRestoresAll() {
  // #404, #405
  var model = busy()
  let (before, plan) = (model, model.plan())
  model.connect(Screens.one)
  #expect(model.onScreen == ["7"])
  #expect(model.focusedSlot == 8)
  #expect(model.display(of: model.id("6")) == Screens.a)
  #expect(model[model.id("7")]?.home == .secondary)
  #expect(model.plan().hidden == [1, 2, 3, 4, 6])
  #expect(model.plan().screens[0].floats == [.init(slot: 9, frame: box(300, 50, 400, 300))])
  model.connect(Screens.two)
  #expect(model == before)
  #expect(model.plan() == plan)
}

@Test func unpluggingWithFocusOnMainLeavesMainAlone() {
  var model = busy()
  model.focus(3)
  let before = model
  model.connect(Screens.one)
  #expect(model.onScreen == ["2"])
  #expect(model.focusedSlot == 3)
  model.connect(Screens.two)
  #expect(model == before)
}

@Test func aReturningDisplayShowsWhatWasUsedLastOfItsOwn() {
  var model = busy()
  model.connect(Screens.one)
  model.show("6")
  model.show("1")
  model.connect(Screens.two)
  #expect(model.onScreen == ["1", "6"])
}

@Test func eachOfThreeDisplaysReturnsWithItsWorkspace() {
  // #404 with a role and two keys: the roles move to the third display meanwhile.
  for gone in [Screens.b, Screens.c] {
    var model = WorkspaceModel.on(Screens.three)
    model.assign(model.id("6"), to: .display(Screens.b))
    model.assign(model.id("9"), to: .display(Screens.c))
    for name in ["4", "6", "9"] { model.show(name) }
    #expect(model.onScreen == ["4", "6", "9"])
    let before = model
    let left = [Screens.first, Screens.second, Screens.third].filter { $0.key != gone }
    model.connect(WorkspaceDisplays(left, main: Screens.a)!)
    model.connect(Screens.three)
    #expect(model == before)
  }
}

@Test func noDisplayAtAllLosesNothing() {
  for mode in WorkspaceMode.allCases {
    var model = busy()
    model.setMode(mode)
    let before = model
    model.connect(.none)
    let plan = model.plan()
    #expect(plan.screens.isEmpty && plan.focus == nil)
    #expect(plan.hidden == [1, 2, 3, 4, 6, 7, 8, 9])
    // Work can go on, for example when an app opens a window.
    model.insert([10])
    model.remove([10])
    model.connect(Screens.two)
    #expect(model == before)
  }
}

@Test func aModeChosenWithoutADisplayStartsWithOne() {
  var model = busy()
  model.connect(.none)
  model.setMode(.onePerDisplay)
  #expect(model.slots.count == 8)
  #expect(model.problem == nil)
  model.connect(Screens.two)
  #expect(model.onScreen == ["own", "own"])
  #expect(model.plan().hidden == [])
}

@Test func theRolesFollowTheMainDisplay() throws {
  // 1 to 5 belong to whichever display is main, so the screens trade places.
  var model = busy()
  let before = model
  let swapped = try #require(WorkspaceDisplays([Screens.first, Screens.second], main: Screens.b))
  model.connect(swapped)
  #expect(model.onScreen == ["7", "2"])
  #expect(model.focusedSlot == 8)
  #expect(model.plan().hidden == [1, 6])
  model.connect(Screens.two)
  #expect(model == before)
  // A workspace that belongs to one display by key stays there.
  model.assign(model.id("7"), to: .display(Screens.b))
  model.connect(swapped)
  #expect(model.on(Screens.b) == "7")
}

@Test func mirroringIsLikeUnplugging() throws {
  var model = busy()
  let before = model
  let mirror = Screens.member(Screens.b, x: 0, id: 12)
  let mirrored = try #require(WorkspaceDisplays([mirror, Screens.first], main: Screens.a))
  #expect(mirrored.members.map(\.key) == [Screens.a])
  model.connect(mirrored)
  #expect(model.onScreen == ["7"])
  model.connect(Screens.two)
  #expect(model == before)
  // The main display is the one that counts, whichever it is.
  #expect(
    WorkspaceDisplays([Screens.first, mirror], main: Screens.b)?.members.map(\.key) == [Screens.b])
}

@Test func learnedSizesDoNotSurviveADisplayChange() {
  var model = busy()
  model.edit(model.id("2")) { tiling, _ in tiling.minimums = [2: CGSize(width: 600, height: 10)] }
  model.move(model.id("2"), toDisplay: Screens.b)
  #expect(model[model.id("2")]?.tiling.minimums == [:])
  model.edit(model.id("2")) { tiling, _ in tiling.minimums = [2: CGSize(width: 600, height: 10)] }
  model.connect(Screens.one)
  #expect(model[model.id("2")]?.tiling.minimums == [:])
}

// MARK: One per display

@Test func onePerDisplayGathersEverythingOnItsDisplay() {
  var model = busy()
  let tree = model[model.id("2")]?.tiling
  model.setMode(.onePerDisplay)
  let plan = model.plan()
  #expect(plan.hidden == [])
  #expect(plan.screens.map { $0.tiles.map(\.slot).sorted() } == [[1, 2, 3], [6, 7, 8]])
  #expect(plan.screens.map { $0.floats.map(\.slot) } == [[4], [9]])
  #expect(model.focusedSlot == 8)
  #expect(tree?.tree.slots == [2, 3])
  // What was on screen stays where it was. The others joined it.
  #expect(plan.screens[0].tiles.first?.slot == 2)
  #expect(model.workspace(named: WorkspaceName("1")!) == nil)
  check(!model.move(model.focused!, toDisplay: Screens.a))
}

@Test func goingBackToSharedRestoresEveryWorkspace() {
  var model = busy()
  let before = model
  model.setMode(.onePerDisplay)
  let single = model
  model.setMode(.shared)
  #expect(model.workspaces == before.workspaces)
  #expect(model.plan() == before.plan())
  #expect(model.focused == before.focused)
  #expect(model.previous == before.previous)
  model.setMode(.onePerDisplay)
  #expect(model.workspaces == single.workspaces)
  #expect(model.plan() == single.plan())
}

@Test func changesMadeInTheOtherModeAreKept() {
  var model = busy()
  model.setMode(.onePerDisplay)
  model.remove([3])
  model.insert([20], into: model.shown(on: Screens.a))
  model.retile(4)
  model.float(2)
  model.send(6, toDisplay: Screens.a)
  model.setMode(.shared)
  #expect(model.holder(of: 1) == "1")
  #expect(model.holder(of: 2) == "2")
  #expect(model.holder(of: 20) == "2", "a new slot joins what its display shows")
  #expect(model.holder(of: 6) == "2", "its old place is on the display it was moved from")
  #expect(model.workspace(holding: 4)?.floats.map(\.slot) == [2])
}

@Test func aSharedMoveIsRespectedByTheNextOnePerDisplay() {
  var model = busy()
  model.setMode(.onePerDisplay)
  model.setMode(.shared)
  model.move(model.id("2"), toDisplay: Screens.b)
  model.send(1, to: model.id("6"))
  model.setMode(.onePerDisplay)
  #expect(model.plan().screens.map { $0.tiles.map(\.slot).sorted() } == [[], [1, 2, 3, 6, 7, 8]])
}

@Test func onePerDisplayHidesNothingWhenADisplayGoes() {
  // Nobody could reach a hidden workspace in this mode, so its slots join the main display.
  var model = busy()
  model.setMode(.onePerDisplay)
  let (before, plan) = (model, model.plan())
  model.connect(Screens.one)
  #expect(model.plan().hidden == [])
  #expect(model.plan().visible == [1, 2, 3, 4, 6, 7, 8, 9])
  #expect(model.focusedSlot == 8)
  model.connect(Screens.two)
  #expect(model.workspaces == before.workspaces)
  #expect(model.plan() == plan)
}

@Test func aGuestMovedOnPurposeDoesNotReturn() {
  // While C is away 3 is a guest on main. The user takes it to B.
  var model = WorkspaceModel.on(Screens.three, mode: .onePerDisplay)
  model.insert([1], into: model.shown(on: Screens.a))
  model.insert([3, 4], into: model.shown(on: Screens.c))
  model.connect(Screens.two)
  model.send(3, toDisplay: Screens.b)
  model.connect(Screens.three)
  #expect(model.plan().screens.map { $0.tiles.map(\.slot) } == [[1], [3], [4]])
}

@Test func guestsReturnHomeAfterTheirHostWasGoneToo() throws {
  var model = WorkspaceModel.on(Screens.three, mode: .onePerDisplay)
  for (slot, key) in [(1, Screens.a), (2, Screens.b), (3, Screens.c)] {
    model.insert([slot], into: model.shown(on: key))
  }
  let before = model.workspaces
  model.connect(Screens.two)
  model.connect(try #require(WorkspaceDisplays([Screens.second], main: Screens.b)))
  #expect(model.plan().visible == [1, 2, 3])
  #expect(model.problem == nil)
  model.connect(Screens.three)
  #expect(model.workspaces == before)
}

@Test func namesCanBeAssignedWhileTheyAreDormant() {
  var model = busy()
  let (two, letter) = (model.id("2"), WorkspaceName("Q")!)
  model.setMode(.onePerDisplay)
  check(model.assign(two, to: .secondary))
  check(model.enable(letters: [letter]).isEmpty)
  model.setMode(.shared)
  #expect(model.onScreen == ["1", "7"])
  #expect(model.workspace(named: letter) != nil)
}

// MARK: Saved state

private func object(_ model: WorkspaceModel) throws -> [String: Any] {
  let data = try JSONEncoder().encode(model)
  return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func decode(_ object: [String: Any]) throws -> WorkspaceModel {
  let data = try JSONSerialization.data(withJSONObject: object)
  return try JSONDecoder().decode(WorkspaceModel.self, from: data)
}

@Test func aRestartRestoresScreensFocusAndPrevious() throws {
  // #386, #401
  for mode in WorkspaceMode.allCases {
    var model = busy()
    model.enable(letters: [WorkspaceName("W")!])
    model.setOrder([WorkspaceName("W")!])
    model.setMode(mode)
    var restored = try decode(try object(model))
    #expect(restored.plan().screens.isEmpty)
    restored.connect(Screens.two)
    #expect(restored == model)
    #expect(restored.previous == model.previous)
  }
}

@Test func savedStateNamesDisplaysOnlyByTheirKey() throws {
  var model = busy(Screens.three)
  model.assign(model.id("4"), to: .display(Screens.c))
  let homes = try #require(try object(model)["workspaces"] as? [[String: Any]])
    .compactMap { $0["home"] as? String }
  #expect(Set(homes) == ["main", "secondary", Screens.c.uuid.uuidString])
}

/// Each change makes a valid file contradict itself in one way.
@Test func damagedStateIsRefused() throws {
  typealias Object = [String: Any]
  var model = busy()
  model.setMode(.onePerDisplay)
  model.setMode(.shared)
  let valid = try object(model)
  #expect(throws: Never.self) { try decode(valid) }

  func workspace(_ index: Int, _ change: @escaping (inout Object) -> Void) -> (inout Object) -> Void
  {
    { object in
      var list = object["workspaces"] as! [Object]
      change(&list[index])
      object["workspaces"] = list
    }
  }
  func list(_ change: @escaping (inout [Object]) -> Void) -> (inout Object) -> Void {
    { object in
      var list = object["workspaces"] as! [Object]
      change(&list)
      object["workspaces"] = list
    }
  }
  // 0 to 9 are the names, 10 and 11 the dormant workspaces of the two displays.
  let changes: [(String, (inout Object) -> Void)] = [
    ("version", { $0["version"] = 2 }),
    ("no version", { $0["version"] = nil }),
    ("mode", { $0["mode"] = "separate" }),
    ("next identity zero", { $0["nextID"] = 0 }),
    ("next identity in use", { $0["nextID"] = 5 }),
    ("next identity huge", { $0["nextID"] = Int.max }),
    ("history twice", { $0["history"] = [1, 1] }),
    ("history of an unknown one", { $0["history"] = [99] }),
    ("order twice", { $0["order"] = ["1", "1"] }),
    ("order of no name", { $0["order"] = ["one"] }),
    ("missing number", list { $0.remove(at: 4) }),
    ("no workspaces", list { $0 = [] }),
    ("out of order", list { $0.swapAt(0, 1) }),
    ("name after an unnamed one", list { $0.swapAt(9, 10) }),
    ("identity twice", workspace(1) { $0["id"] = 1 }),
    ("name twice", workspace(1) { $0["name"] = "1" }),
    ("unknown name", workspace(1) { $0["name"] = "work" }),
    ("home", workspace(1) { $0["home"] = "left" }),
    ("dormant name", workspace(4) { $0["dormant"] = true }),
    ("display's workspace with a role", workspace(10) { $0["home"] = "main" }),
    ("two for one display", workspace(10) { $0["home"] = Screens.b.uuid.uuidString }),
    (
      "two modes at once",
      workspace(10) {
        $0["dormant"] = false
        $0["tiling"] = ["tree": ["axis": "columns", "children": [Object]()]]
        $0["floats"] = [Object]()
        $0["recency"] = [Int]()
      }
    ),
    ("focus of a missing slot", workspace(0) { $0["recency"] = [1, 50] }),
    ("slot without focus order", workspace(1) { $0["recency"] = [3, 2] }),
    ("focus twice", workspace(1) { $0["recency"] = [3, 3, 2, 4] }),
    ("tiled and floating", workspace(1) { $0["floats"] = [["slot": 4], ["slot": 3]] }),
    (
      "slot in two workspaces",
      workspace(2) {
        $0["floats"] = [["slot": 1]]
        $0["recency"] = [1]
      }
    ),
    (
      "memory of a slot that is gone",
      workspace(10) {
        $0["floats"] = [["slot": 4], ["slot": 77]]
        $0["recency"] = [77, 4] + ($0["recency"] as! [Int]).filter { $0 != 4 }
      }
    ),
    (
      "two memories",
      workspace(10) {
        $0["floats"] = [["slot": 4], ["slot": 6]]
        $0["recency"] = [6] + ($0["recency"] as! [Int])
      }
    ),
    ("half a frame", workspace(1) { $0["floats"] = [["slot": 4, "area": [[0, 0], [9, 9]]]] }),
    (
      "empty frame",
      workspace(1) {
        $0["floats"] = [["slot": 4, "frame": [[0, 0], [0, 9]], "area": [[0, 0], [900, 900]]]]
      }
    ),
    (
      "fullscreen without a tile",
      workspace(4) {
        var tiling = $0["tiling"] as! Object
        tiling["fullscreen"] = true
        $0["tiling"] = tiling
      }
    ),
  ]
  for (name, change) in changes {
    var damaged = valid
    change(&damaged)
    #expect(throws: DecodingError.self, "\(name)") { try decode(damaged) }
  }
}
