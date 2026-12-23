import CoreGraphics
import Foundation
import Testing

@testable import SpacegauchoCore

/// Three displays in a row. The left one is main.
enum Screens {
  static func key(_ number: Int) -> DisplayKey {
    DisplayKey(UUID(uuidString: "00000000-0000-0000-0000-00000000000\(number)")!)
  }
  static let (a, b, c) = (key(1), key(2), key(3))

  static func member(_ key: DisplayKey, x: CGFloat, id: UInt32) -> WorkspaceDisplays.Member {
    let frame = CGRect(x: x, y: 0, width: 1000, height: 800)
    return .init(key: key, display: Display(id: id, area: frame))
  }
  static let first = member(a, x: 0, id: 11)
  static let second = member(b, x: 1000, id: 12)
  static let third = member(c, x: 2000, id: 13)

  static let one = WorkspaceDisplays([first], main: a)!
  static let two = WorkspaceDisplays([first, second], main: a)!
  static let three = WorkspaceDisplays([first, second, third], main: a)!
}

/// Shorthand for tests. Names stand for the workspaces of Shared mode.
extension WorkspaceModel {
  static func on(_ displays: WorkspaceDisplays, mode: WorkspaceMode = .shared) -> Self {
    var model = WorkspaceModel(mode: mode)
    model.connect(displays)
    return model
  }
  func id(_ name: String) -> WorkspaceID { workspace(named: WorkspaceName(name)!)!.id }
  mutating func show(_ name: String) { show(id(name)) }
  mutating func put(_ slots: [Int], in name: String) { insert(slots, into: id(name)) }
  func on(_ display: DisplayKey) -> String {
    guard let id = shown(on: display) else { return "nothing" }
    return self[id]?.name?.text ?? "own"
  }
  var onScreen: [String] { displays.members.map { on($0.key) } }
  var focusedSlot: Int? { plan().focus?.slot }
  func holder(of slot: Int) -> String? { workspace(holding: slot)?.name?.text }
}

func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
  CGRect(x: x, y: y, width: width, height: height)
}

// MARK: Switching

@Test func workspacesStartOnTheirDefaultDisplays() {
  let model = WorkspaceModel.on(Screens.two)
  #expect(model.onScreen == ["1", "6"])
  #expect(model.workspaces.compactMap(\.name?.text) == (1...10).map(String.init))
  #expect(model.display(of: model.id("5")) == Screens.a)
  #expect(model.display(of: model.id("6")) == Screens.b)
  #expect(model.previous == nil)
  // With one display everything is there and 1 is up.
  #expect(WorkspaceModel.on(Screens.one).onScreen == ["1"])
}

@Test func switchingChangesOnlyTheDisplayOfTheWorkspace() {
  var model = WorkspaceModel.on(Screens.two)
  model.put([1, 2], in: "1")
  model.put([3], in: "2")
  model.put([6], in: "6")
  let before = model.plan()
  model.show("2")
  let after = model.plan()
  #expect(model.onScreen == ["2", "6"])
  #expect(after.change(from: before) == .init(show: [3], hide: [1, 2]))
  #expect(after.focus == .init(workspace: model.id("2"), display: Screens.a, slot: 3))
  #expect(after.screens[0].tiles == [TileFrame(slot: 3, frame: box(0, 0, 1000, 800))])
  #expect(after.screens[1] == before.screens[1])
  #expect(before.change(from: nil) == .init(show: [1, 2, 6], hide: [3]))
}

@Test func reversalBeforeAnythingIsAppliedLeavesNothingToDo() {
  var model = WorkspaceModel.on(Screens.two)
  model.put([1, 2, 3], in: "1")
  model.put([4, 5], in: "2")
  model.focus(5)
  model.focus(2)
  let (original, applied) = (model, model.plan())
  model.show("2")
  model.show("1")
  #expect(model == original)
  #expect(model.plan() == applied)

  // After a detour through a third workspace only "previous" remembers it.
  model.show("3")
  model.show("1")
  #expect(model.plan() == applied)
  #expect(model.plan().change(from: applied) == .init(show: [], hide: []))
  #expect(model.previous == model.id("3"))
  model.history = original.history
  #expect(model == original)
}

@Test func aSwitchFocusesTheLastTileOrFloat() {
  // #138, #240: a focused float does not erase the tile that had focus before it.
  var model = WorkspaceModel.on(Screens.one)
  model.put([1, 2, 3], in: "1")
  model.float(3)
  model.focus(2)
  model.focus(3)
  model.show("2")
  #expect(model.plan().focus == .init(workspace: model.id("2"), display: Screens.a, slot: nil))
  model.show("1")
  #expect(model.focusedSlot == 3)
  model.remove([3])
  #expect(model.focusedSlot == 2)
}

@Test func anEmptyWorkspaceKeepsFocusWhenItsLastSlotCloses() {
  var model = WorkspaceModel.on(Screens.two)
  model.put([1], in: "1")
  model.put([2], in: "2")
  model.focus(1)
  model.remove([1])
  #expect(model.onScreen == ["1", "6"])
  #expect(model.plan().focus == .init(workspace: model.id("1"), display: Screens.a, slot: nil))
  #expect(model.plan().hidden == [2])
}

@Test func previousGoesBackAcrossDisplaysWithoutHidingAnything() {
  // #399: with 2 and 6 both on screen, only the focus moves.
  var model = WorkspaceModel.on(Screens.two)
  check(!model.showPrevious(), "nothing was used before")
  model.show("2")
  model.show("6")
  check(model.showPrevious())
  #expect(model.focused == model.id("2"))
  #expect(model.onScreen == ["2", "6"])
  model.showPrevious()
  #expect(model.focused == model.id("6"))
  // A hidden one comes up on its own display.
  model.show("2")
  model.show("3")
  model.showPrevious()
  #expect(model.onScreen == ["2", "6"])
}

@Test func stepsVisitOccupiedWorkspacesInTheUsersOrderAndStopAtTheEnds() {
  var model = WorkspaceModel.on(Screens.two)
  model.put([1], in: "1")
  model.put([3], in: "3")
  model.insert([5], into: model.id("5"), floating: true)
  model.put([7], in: "7")
  check(!model.show(.previous))
  model.show(.next)
  #expect(model.onScreen == ["3", "6"])
  model.show(.next)
  #expect(model.onScreen == ["5", "6"], "a float alone counts")
  check(!model.show(.next), "7 is on another display")
  // From an empty workspace the steps still have a place to start.
  model.show("4")
  model.show(.previous)
  #expect(model.onScreen == ["3", "6"])
  // Sending a slot also stops at empty ones.
  #expect(model.neighbor(of: model.id("3"), .next, occupied: false) == model.id("4"))
  model.setOrder(["5", "3"].map { WorkspaceName($0)! })
  #expect(model.neighbor(of: model.id("3"), .previous) == model.id("5"))
  #expect(model.neighbor(of: model.id("3"), .next) == model.id("1"))
}

@Test func activationFromOutsideShowsTheHiddenSlotItself() {
  // The Dock or Command-Tab chose 5, though 2 remembers 4.
  var model = WorkspaceModel.on(Screens.two)
  model.put([1], in: "1")
  model.put([4, 5], in: "2")
  model.focus(1)
  #expect(model.workspace(holding: 4)?.recency.first == 4)
  check(model.focus(5))
  #expect(model.onScreen == ["2", "6"])
  #expect(model.focusedSlot == 5)
  #expect(model.previous == model.id("1"))
  let before = model
  check(!model.focus(99))
  #expect(model == before)
}

// MARK: Slots

@Test func sendingToAHiddenWorkspaceDoesNotSwitch() {
  // #323: focus goes to a slot that is still on screen.
  var model = WorkspaceModel.on(Screens.one)
  model.put([1, 2], in: "1")
  model.put([3], in: "2")
  model.focus(1)
  model.focus(2)
  check(model.send(2, to: model.id("2")))
  #expect(model.onScreen == ["1"])
  #expect(model.focusedSlot == 1)
  #expect(model.plan().hidden == [2, 3])
  #expect(model.workspace(holding: 2)?.recency == [3, 2], "3 is still the target there")
  check(!model.send(2, to: model.id("2")))
  check(!model.send(99, to: model.id("1")))
}

@Test func aSlotSentToAnotherScreenKeepsItsFocus() {
  // #517: previous then goes back to where it came from.
  var model = WorkspaceModel.on(Screens.two)
  model.put([1, 2], in: "1")
  model.put([6, 7], in: "6")
  model.focus(1)
  check(model.send(1, toDisplay: Screens.b, beside: 7))
  #expect(model.focusedSlot == 1)
  #expect(model.focused == model.id("6"))
  #expect(model.previous == model.id("1"))
  #expect(model[model.id("6")]?.tiling.tree.slots == [6, 7, 1])
  // Without focus it does not take it.
  model.focus(6)
  check(model.send(2, toDisplay: Screens.b))
  #expect(model.focusedSlot == 6)
  check(!model.send(1, toDisplay: Screens.c))
}

@Test func newTilesGoBesideTheTileThatHadFocus() {
  var model = WorkspaceModel.on(Screens.one)
  model.put([1, 2, 3], in: "1")
  model.float(3)
  model.focus(1)
  model.focus(3)
  model.insert([4])
  #expect(model[model.id("1")]?.tiling.tree.slots == [1, 4, 2])
  #expect(model.focusedSlot == 3, "a new slot does not take focus")
  model.show("2")
  model.insert([6])
  #expect(model.holder(of: 6) == "2", "the workspace with focus is the default")
  let before = model
  check(!model.insert([5, 4]), "one known slot refuses them all")
  check(!model.insert([5, 5]))
  #expect(model == before)
}

@Test func floatAndRetileKeepFocusAndMembership() {
  var model = WorkspaceModel.on(Screens.one)
  model.put([1, 2, 3], in: "1")
  model.focus(1)
  model.focus(2)
  check(model.float(2, at: box(100, 100, 300, 200)))
  check(!model.float(2))
  #expect(model.focusedSlot == 2)
  #expect(model.plan().screens[0].floats == [.init(slot: 2, frame: box(100, 100, 300, 200))])
  #expect(model.plan().screens[0].tiles.map(\.slot) == [1, 3])
  check(model.retile(2))
  check(!model.retile(2))
  #expect(model.focusedSlot == 2)
  #expect(model[model.id("1")]?.tiling.tree.slots == [1, 2, 3])
}

@Test func aFloatKeepsItsPlaceOnAnotherDisplay() {
  // #152, #405, #543: same size, same place on the display, and exact again at home.
  var model = WorkspaceModel.on(Screens.two)
  let frame = box(-20, 700, 600, 400)
  model.put([1], in: "1")
  model.float(1, at: frame)
  func shown() -> CGRect? { model.plan().screens.flatMap(\.floats).first?.frame }
  #expect(shown() == frame, "partly off the edge is the user's choice")
  model.focus(1)
  model.move(model.id("1"), toDisplay: Screens.b)
  #expect(shown() == box(1000, 400, 600, 400), "kept in reach")
  model.move(model.id("1"), toDisplay: Screens.a)
  #expect(shown() == frame)
}

@Test func aFloatDraggedToAnotherDisplayJoinsWhatItShows() {
  var model = WorkspaceModel.on(Screens.two)
  model.put([1, 2], in: "1")
  model.float(1)
  model.focus(1)
  let target = box(1400, 100, 300, 300)
  check(model.moveFloat(1, to: target))
  #expect(model.holder(of: 1) == "6")
  #expect(model.focusedSlot == 1)
  #expect(model.plan().screens[1].floats == [.init(slot: 1, frame: target)])
  check(!model.moveFloat(2, to: target), "a tile")
  check(!model.moveFloat(1, to: box(0, 0, 0, 10)))
  // A hidden window may stand anywhere, for example at the edge of another display.
  model.show("7")
  let before = model
  check(!model.moveFloat(1, to: box(999, 799, 300, 300)))
  #expect(model == before)
}

@Test func aReplacedSlotKeepsPlaceFocusAndMemories() {
  var model = WorkspaceModel.on(Screens.two)
  model.put([1, 2, 3], in: "1")
  model.focus(2)
  model.setMode(.onePerDisplay)
  check(model.replace(2, with: 9))
  check(!model.replace(2, with: 10))
  check(!model.replace(9, with: 1))
  #expect(model.focusedSlot == 9)
  model.setMode(.shared)
  #expect(model[model.id("1")]?.tiling.tree.slots == [1, 9, 3])
}

@Test func setAsideSlotsLeaveTheirTileButKeepTheirPlace() {
  // #496, #633, #743: focusing a minimized window would bring it back.
  var model = WorkspaceModel.on(Screens.one)
  model.put([1, 2], in: "1")
  model.put([3], in: "2")
  model.focus(1)
  model.focus(2)
  let plan = model.plan(settingAside: [2, 3])
  #expect(plan.screens[0].tiles == [TileFrame(slot: 1, frame: box(0, 0, 1000, 800))])
  #expect(plan.focus?.slot == 1)
  #expect((plan.visible, plan.hidden, plan.setAside) == ([1], [], [2, 3]))
  #expect(model.plan(settingAside: [1, 2]).focus?.slot == nil)
  #expect(model.plan().screens[0].tiles.count == 2)
}

@Test func editsCannotChangeWhoOwnsASlot() {
  var model = WorkspaceModel.on(Screens.one)
  model.put([1, 2], in: "1")
  let id = model.id("1")
  check(model.edit(id) { $0.resize(1, by: 100, in: $1) } == true)
  #expect(model.plan().screens[0].tiles[0].frame.width == 600)
  let before = model
  check(model.edit(id) { $0.sync([1, 5], beside: nil, layout: .dwindle, in: $1) } == nil)
  #expect(model == before)
  model.edit(model.id("2")) { tiling, _ in tiling.isFullscreen = true }
  #expect(model == before, "Fullscreen Layout needs a tile")
}

// MARK: Workspaces

@Test func movingAWorkspaceShowsWhatEachDisplayHadBefore() {
  // #76: previous is the workspace that had focus before, never the empty one that was covered.
  var model = WorkspaceModel.on(Screens.two)
  model.put([2], in: "2")
  model.put([3], in: "3")
  model.show("9")
  model.show("2")
  model.show("3")
  check(model.move(model.id("3"), toDisplay: Screens.b))
  #expect(model.onScreen == ["2", "3"])
  #expect(model.focusedSlot == 3)
  #expect(model[model.id("3")]?.home == .secondary)
  model.showPrevious()
  #expect(model.focusedSlot == 2)
  #expect(model.onScreen == ["2", "3"])
  // #400: moving it back reveals what the other display showed last.
  model.show("3")
  model.move(model.id("3"), toDisplay: Screens.a)
  #expect(model.onScreen == ["3", "9"])
  let before = model
  check(!model.move(model.id("3"), toDisplay: Screens.a))
  check(!model.move(model.id("3"), toDisplay: Screens.c))
  #expect(model == before)
}

@Test func movingTheFirstWorkspaceAwayKeepsItsFocus() {
  // Nothing was used before, so only the initial focus says that 1 is on screen.
  var model = WorkspaceModel.on(Screens.three)
  model.move(model.id("1"), toDisplay: Screens.c)
  #expect(model.onScreen == ["2", "6", "1"])
  #expect(model.focused == model.id("1"))
}

@Test func aDisplayWithoutNamesHasItsOwnWorkspace() {
  var model = WorkspaceModel.on(Screens.three)
  #expect(model.onScreen == ["1", "6", "own"])
  model.put([1], in: "1")
  model.focus(1)
  model.send(1, toDisplay: Screens.c)
  #expect(model.plan().screens[2].tiles.map(\.slot) == [1])
  // Moving every name off a display leaves it with one of its own too.
  for name in ["6", "7", "8", "9", "10"] { model.move(model.id(name), toDisplay: Screens.a) }
  #expect(model.onScreen == ["10", "own", "own"])
}

@Test func anAssignmentInTheSettingsDoesNotRaiseAHiddenWorkspace() {
  // #542: 3 was used after 6, but 6 stays in front.
  var model = WorkspaceModel.on(Screens.two)
  model.show("7")
  model.show("3")
  model.show("2")
  check(model.assign(model.id("3"), to: .secondary))
  #expect(model.onScreen == ["2", "7"])
  // Nor on a display that was never used.
  var fresh = WorkspaceModel.on(Screens.two)
  fresh.assign(fresh.id("2"), to: .display(Screens.b))
  #expect(fresh.onScreen == ["1", "6"])
  // #423: another word for the same display changes nothing on screen.
  model.assign(model.id("7"), to: .display(Screens.b))
  #expect(model.onScreen == ["2", "7"])
  // With focus it stays on screen.
  model.assign(model.id("2"), to: .secondary)
  #expect(model.onScreen == ["1", "2"], "3 is on the other display now")
  #expect(model.focused == model.id("2"))
}

@Test func lettersComeAndGoButNeverWithTheirSlots() {
  // #424
  var model = WorkspaceModel.on(Screens.one)
  let (x, b) = (WorkspaceName("X")!, WorkspaceName("B")!)
  check(model.enable(letters: [x, b, WorkspaceName("3")!]).isEmpty)
  #expect(model.workspaces.suffix(2).compactMap(\.name?.text) == ["B", "X"])
  model.put([1], in: "X")
  model.show("B")
  let old = model.id("B")
  check(model.enable(letters: []) == [x])
  #expect(model.workspace(named: b) == nil)
  #expect(model.onScreen == ["1"], "back to the workspace used before")
  check(!model.show(old))
  model.remove([1])
  check(model.enable(letters: [b]).isEmpty)
  #expect(model.id("B") != old, "identities are not reused")
}

@Test func onlyTenNumbersAndCapitalLettersAreNames() {
  for text in ["", "0", "11", "01", "+1", " 1", "a", "AA", "É", "١"] {
    #expect(WorkspaceName(text) == nil, "\(text)")
  }
  #expect(["B", "10", "2"].map { WorkspaceName($0)! }.sorted().map(\.text) == ["2", "10", "B"])
}
