import CoreGraphics
import Foundation
import Testing

@testable import Azulejos
@testable import AzulejosCore

private let one = app(1)
private let two = app(2)
private let left = CGRect(x: 0, y: 0, width: 1200, height: 800)
private let right = CGRect(x: 1200, y: 0, width: 1000, height: 900)

private func place(_ x: CGFloat, _ y: CGFloat = 50) -> CGRect {
  CGRect(x: x, y: y, width: 405, height: 304)
}

/// Display 1 has the Spaces 10 and 11, display 2 has 20 and 21. One app has windows on both
/// displays and on both Spaces of the first.
private func world() throws -> World {
  let world = World()
  world.displays = [
    Display(id: 1, area: left, space: 10, desktops: [10, 11]),
    Display(id: 2, area: right, space: 20, desktops: [20, 21]),
  ]
  world.frontmost = one
  world.open(11, in: one, at: place(10))
  world.open(12, in: one, at: place(20))
  world.open(21, in: two, at: place(30))
  world.open(13, in: one, at: place(1300))
  try world.settle()
  world.show(11, 20)
  world.open(14, in: one, at: place(40))
  world.open(22, in: two, at: place(60))
  try world.settle()
  return world
}

private func shown(_ world: World, on display: UInt32) -> [UInt32] {
  world.engine.plan.filter { $0.display == display }.map(\.window.id)
}

@Test func eachSpaceKeepsItsOwnTiles() throws {
  let world = try world()
  #expect(shown(world, on: 1) == [14, 22])
  #expect(shown(world, on: 2) == [13])
  let second = world.engine.plan.map(\.target)

  world.show(10, 20)
  // Long after any settle period.
  for _ in 0..<10 {
    try world.pass()
    #expect(world.writes.isEmpty, "Coming back changes nothing")
  }
  world.check()
  #expect(shown(world, on: 1) == [11, 12, 21])
  #expect(world.engine.tracker.slots.count == 6)

  // What the user does here stays here.
  world.apps[one]?.focused = 11
  try world.pass(commands: [.turn, .larger, .move(.down)])
  try world.settle()
  world.show(11, 20)
  try world.pass()
  #expect(world.writes.isEmpty)
  #expect(world.engine.plan.map(\.target) == second)
}

@Test func fullscreenLayoutIsForOneSpace() throws {
  let world = try world()
  world.apps[one]?.focused = 14
  try world.pass(commands: [.fullscreen])
  #expect(world.engine.arrangement.view(1).isFullscreen)
  world.show(10, 20)
  try world.pass()
  #expect(!world.engine.arrangement.view(1).isFullscreen)
  world.show(11, 20)
  try world.pass()
  #expect(world.engine.arrangement.view(1).isFullscreen)
}

/// Without "Displays have separate Spaces" all displays change together.
@Test func aSpaceThatSpansAllDisplaysKeepsTheTilesOfEach() throws {
  let world = World()
  world.displays = [
    Display(id: 1, area: left, space: 10, desktops: [10, 11]),
    Display(id: 2, area: right, space: 10, desktops: [10, 11]),
  ]
  world.open(11, in: one, at: place(10))
  world.open(12, in: one, at: place(1300))
  try world.settle()
  world.show(11, 11)
  world.open(13, in: one, at: place(1310))
  try world.settle()
  #expect(shown(world, on: 1).isEmpty)
  #expect(shown(world, on: 2) == [13])
  world.show(10, 10)
  try world.pass()
  #expect(world.writes.isEmpty)
  #expect(shown(world, on: 1) == [11])
  #expect(shown(world, on: 2) == [12])
}

// MARK: Windows that change Space

@Test func aWindowTakenToAnotherSpaceJoinsTheTilesThere() throws {
  let world = try world()
  world.show(10, 20)
  try world.pass()
  world.apps[one]?.windows[12]?.space = 11
  try world.settle()
  world.check()
  #expect(shown(world, on: 1) == [11, 21])
  world.show(11, 20)
  try world.settle()
  world.check()
  #expect(Set(shown(world, on: 1)) == [14, 22, 12])
  #expect(world.engine.tracker.slots.count == 6)
}

@Test func aWindowTakenToAHiddenSpaceOfAnotherDisplayStaysThere() throws {
  let world = try world()
  world.apps[one]?.windows[14]?.space = 21
  world.apps[one]?.windows[14]?.frame.origin.x += 1200
  try world.settle()
  #expect(shown(world, on: 1) == [22])
  world.show(11, 21)
  try world.settle()
  world.check()
  #expect(shown(world, on: 1) == [22])
  #expect(shown(world, on: 2) == [14])
}

/// A window that is on another display was put there by its app, unless Mission Control was open.
@Test(arguments: [false, true])
func missionControlCanTakeATileToAnotherDisplay(_ overview: Bool) throws {
  let world = try world()
  world.apps[one]?.windows[14]?.space = 20
  world.apps[one]?.windows[14]?.frame = place(1400)
  world.overview = overview
  try world.pass()
  world.overview = false
  try world.settle()
  world.check()
  #expect(shown(world, on: 1).contains(14) == !overview)
  #expect(shown(world, on: 2).contains(14) == overview)
}

@Test func aClosedWindowOnAnotherSpaceLosesItsTile() throws {
  let world = try world()
  world.close(12, in: one)
  for _ in 0..<5 { try world.pass() }
  #expect(!world.engine.tracker.slots.contains { $0.lastSeen.id == 12 })
  world.show(10, 20)
  try world.settle()
  #expect(shown(world, on: 1) == [11, 21])
}

// MARK: Spaces that come and go

@Test func tilesFollowASpaceThatGetsAnotherIDOrIsRemoved() throws {
  let world = try world()
  world.show(10, 20)
  world.apps[one]?.focused = 11
  try world.pass(commands: [.turn, .larger])
  try world.settle()
  let frames = world.engine.plan.map(\.target)
  func replace(_ old: UInt64, by new: UInt64, desktops: [UInt64]) {
    world.displays[0] = Display(id: 1, area: left, space: new, desktops: desktops)
    for (process, app) in world.apps {
      for (id, window) in app.windows where window.space == old {
        world.apps[process]?.windows[id]?.space = new
      }
    }
  }
  replace(10, by: 15, desktops: [15, 11])
  try world.pass()
  #expect(world.writes.isEmpty)
  #expect(world.engine.plan.map(\.target) == frames)

  // Removed in Mission Control. Its windows join those of the next one.
  replace(15, by: 11, desktops: [11])
  try world.settle()
  world.check()
  #expect(Set(shown(world, on: 1)) == [11, 12, 21, 14, 22])
}

/// macOS gives the Spaces of a display that is disconnected to one that remains, and gives them back.
@Test func aDisplayThatLeavesTakesTheTilesOfAllItsSpacesAlong() throws {
  let world = try world()
  world.apps[one]?.focused = 14
  try world.pass(commands: [.larger])
  try world.settle()
  let second = world.engine.plan.map(\.target)
  let displays = world.displays
  func shift(_ spaces: Set<UInt64>, by x: CGFloat) {
    for (process, app) in world.apps {
      for (id, window) in app.windows where window.space.map(spaces.contains) == true {
        world.apps[process]?.windows[id]?.frame.origin.x += x
      }
    }
  }
  world.displays = [Display(id: 2, area: right, space: 11, desktops: [20, 21, 10, 11])]
  shift([10, 11], by: 1200)
  try world.settle()
  world.check()
  #expect(shown(world, on: 2) == [14, 22])
  world.show(20)
  try world.settle()
  #expect(shown(world, on: 2) == [13])
  world.show(10)
  try world.settle()
  world.check()
  #expect(shown(world, on: 2) == [11, 12, 21])

  world.displays = displays
  shift([10, 11], by: -1200)
  try world.settle()
  world.check()
  #expect(world.engine.plan.map(\.target) == second)
  world.show(10, 20)
  try world.settle()
  #expect(shown(world, on: 1) == [11, 12, 21])
  #expect(world.engine.tracker.slots.count == 6)
}

/// A fullscreen window has a Space of its own, where nothing can be tiled.
@Test func aDisplayWithAFullscreenWindowTakesNoTiles() throws {
  let world = try world()
  let before = world.engine.plan.filter { $0.display == 1 }
  world.displays[1] = Display(id: 2, area: right, space: 99, desktops: [20, 21])
  for _ in 0..<6 {
    try world.pass()
    #expect(world.writes.isEmpty)
  }
  world.check()
  world.apps[one]?.focused = 14
  let report = try world.pass(commands: [.sendNext])
  #expect(report.outcomes.values.map { $0 } == [.refused(.noDisplay)])
  #expect(world.engine.plan == before)
  world.displays[1] = Display(id: 2, area: right, space: 20, desktops: [20, 21])
  try world.pass()
  #expect(world.writes.isEmpty)
  #expect(shown(world, on: 2) == [13])
}

@Test func nothingIsSentOrDraggedToADisplayWithAFullscreenWindow() throws {
  let world = try world()
  world.show(11, 99)
  world.frontmost = two
  world.apps[two]?.focused = 22
  let before = world.engine.plan.filter { $0.display == 1 }
  let report = try world.pass(commands: [.move(.right)])
  #expect(report.outcomes.values.map { $0 } == [.refused(.nothingThere)])
  // Dropped in the middle, and at the right edge.
  for pointer in [CGPoint(x: 1700, y: 450), CGPoint(x: 2199, y: 450)] {
    world.apps[two]?.windows[22]?.frame.origin = CGPoint(x: 1450, y: 100)
    world.heldAt = world.now + ms(450)
    world.pointer = pointer
    try world.settle()
    #expect(world.engine.plan == before)
    #expect(world.frame(22) == before.first { $0.window.id == 22 }?.target)
  }
}

@Test func aFloatIsNotSnappedBehindAFullscreenWindow() throws {
  let world = try world()
  world.show(11, 99)
  world.apps[one]?.focused = 14
  try world.pass(commands: [.float])
  try world.settle()
  let dropped = CGRect(x: 700, y: 100, width: 405, height: 304)
  world.apps[one]?.windows[14]?.frame = dropped
  world.heldAt = world.now + ms(450)
  world.pointer = CGPoint(x: 2199, y: 450)
  try world.pass()
  #expect(world.frame(14) == dropped && world.writes.isEmpty)
  // And not later either, when that display shows its desktop.
  world.show(11, 20)
  try world.settle()
  #expect(world.frame(14) == dropped)
}

/// macOS does not always say where a window is.
@Test func aWindowOfAnUnknownSpaceIsNotTiledBehindAFullscreenWindow() throws {
  let world = try world()
  world.show(11, 99)
  // In the background, or it would go to the display with focus.
  world.frontmost = two
  world.open(15, in: one, at: place(1500)) { $0.space = nil }
  for _ in 0..<3 {
    try world.pass()
    #expect(world.writes.isEmpty)
  }
  #expect(shown(world, on: 2).isEmpty)
  // Also when its own display leaves, and only the one with the fullscreen window remains.
  world.apps[one]?.windows[14]?.space = nil
  world.apps[one]?.windows[14]?.frame = place(1400)
  world.displays = [world.displays[1]]
  for _ in 0..<3 {
    try world.pass()
    #expect(world.writes.isEmpty)
  }
}

@Test func aFloatWaitsForTheDesktopOfItsDisplay() throws {
  let world = try world()
  world.apps[one]?.focused = 14
  try world.pass(commands: [.float])
  try world.settle()
  let free = place(300, 200)
  world.apps[one]?.windows[14]?.frame = free
  world.heldAt = world.now + ms(450)
  try world.pass()
  let displays = world.displays
  // macOS takes the windows of the Space that was shown to the one that remains.
  world.displays = [displays[1]]
  for (process, id) in [(one, UInt32(14)), (two, 22)] {
    world.apps[process]?.windows[id]?.space = 20
    world.apps[process]?.windows[id]?.frame = place(1300)
  }
  try world.settle()
  world.displays = displays
  world.show(99, 20)
  try world.settle()
  #expect(world.frame(14) != free)
  world.show(11, 20)
  try world.settle()
  #expect(world.frame(14) == free)
}

/// Its windows were moved to the display that stayed, and it comes back with another Space.
@Test func guestsReturnToTheSpaceThatTheirDisplayShows() throws {
  let world = try world()
  let displays = world.displays
  world.displays = [displays[1]]
  for (process, id) in [(one, UInt32(14)), (two, 22)] {
    world.apps[process]?.windows[id]?.space = 20
    world.apps[process]?.windows[id]?.frame = place(1300)
  }
  try world.settle()
  #expect(Set(shown(world, on: 2)) == [13, 14, 22])
  world.displays = displays
  world.show(10, 20)
  try world.settle()
  world.check()
  #expect(Set(shown(world, on: 1)) == [11, 12, 21, 14, 22])
  #expect(shown(world, on: 2) == [13])
}

// MARK: Tiles that reach onto the next display

/// Window 12 has the right half of display 1 and is so wide that most of it is on display 2, where
/// macOS counts it.
private func reaching() throws -> World {
  let world = World()
  world.displays = [
    Display(id: 1, area: left, space: 10, desktops: [10, 11]),
    Display(id: 2, area: right, space: 20, desktops: [20, 21]),
  ]
  world.frontmost = one
  // They fit neither side by side nor above each other.
  let minimum = CGSize(width: 1300, height: 500)
  world.layout = .columns
  world.open(11, in: one, at: place(10)) { $0.minimum = minimum }
  world.open(12, in: one, at: place(20)) { $0.minimum = minimum }
  world.open(13, in: one, at: place(1300))
  try world.settle()
  #expect(
    shown(world, on: 1) == [11, 12] && world.window(12)?.space == 20, "\(world.frame(12)!)")
  return world
}

@Test(arguments: [[11, 20], [10, 21], [11, 21]] as [[UInt64]])
func aTileThatReachesOntoTheNextDisplayStaysAtHome(_ spaces: [UInt64]) throws {
  let world = try reaching()
  world.show(spaces[0], spaces[1])
  try world.settle()
  world.show(10, 20)
  // While only this window was out of sight, its neighbor had the space.
  if spaces[0] == 10 { try world.settle() }
  for _ in 0..<5 {
    try world.pass()
    #expect(world.writes.isEmpty, "Coming back changes nothing")
  }
  world.check()
  #expect(shown(world, on: 1) == [11, 12] && shown(world, on: 2) == [13])
}

/// The user only looks at Mission Control.
@Test func suchATileStaysAtHomeAfterMissionControl() throws {
  let world = try reaching()
  world.overview = true
  try world.pass()
  #expect(world.writes.isEmpty)
  #expect(shown(world, on: 1) == [11, 12] && shown(world, on: 2) == [13])
}

/// The user leaves it across the border, and no pass runs before the Space changes.
@Test func aWindowDraggedAcrossTheBorderFollowsTheUser() throws {
  let world = try reaching()
  world.apps[one]?.windows[12]?.frame.origin = CGPoint(x: 900, y: 120)
  world.show(11, 20)
  try world.settle()
  #expect(shown(world, on: 2).contains(12))
}

@Test func suchATileFollowsTheUser() throws {
  for space in [20, 21] as [UInt64] {
    let world = try reaching()
    world.overview = true
    world.apps[one]?.windows[12]?.space = space
    world.apps[one]?.windows[12]?.frame.origin = CGPoint(x: 1300, y: 60)
    // Accessibility has the new frame only of a window that it lists.
    try world.pass()
    world.overview = false
    world.show(10, space)
    try world.settle()
    world.check()
    #expect(shown(world, on: 1) == [11])
    #expect(shown(world, on: 2).contains(12))
  }
}

/// While Spaces slide, Accessibility can list the windows of both.
@Test func windowsOfAnotherSpaceAreNotTiledHereWhenBothAreListed() throws {
  var tracker = WindowTracker()
  let samples = [1, 2].map { WindowSample(id: $0, frame: place(CGFloat($0) * 100)) }
  _ = try tracker.observe(
    cycle: 1,
    applications: [
      (
        one,
        .complete(
          windows: samples,
          spaces: [1: WindowSpace(id: 10, isShown: true), 2: WindowSpace(id: 11, isShown: true)],
          focused: 1, allowsTabReplacement: true)
      )
    ])
  var arrangement = Arrangement()
  arrangement.update(
    tracker.slots, displays: [Display(id: 1, area: left, space: 10, desktops: [10, 11])],
    settings: LayoutSettings(layout: .dwindle, gap: 0))
  #expect(arrangement.plan(tracker.slots).map(\.window.id) == [1])
}

// MARK: Restoring

@Test func aRestoreWaitsForWindowsOnOtherSpaces() throws {
  let world = try world()
  let first = try world.stop()
  #expect(
    first.flatMap(\.errors).map { $0 as? MoveError }
      == [.excluded(.elsewhere), .excluded(.elsewhere), .excluded(.elsewhere)])
  #expect(Set(world.record.originals.map(\.id)) == [11, 12, 21])
  world.show(10, 20)
  #expect(try world.stop().isEmpty)
  #expect(world.record.isEmpty)
  for app in world.apps.values {
    for window in app.windows.values { #expect(window.frame == window.home) }
  }
}

/// The display it came from shows a fullscreen window, so it could not be seen there.
@Test func aRestoreWaitsForTheDesktopOfItsDisplay() throws {
  let world = try world()
  world.show(99, 20)
  world.apps[one]?.windows[14]?.space = 20
  let errors = try world.stop().flatMap(\.errors).map { $0 as? MoveError }
  #expect(errors.contains(.displayCovered(place(40))))
  #expect(world.record.originals.contains { $0.id == 14 })
}

/// The user asked for the restore once. It goes on when they reach the other Space.
@MainActor
@Test(hostTestLimit)
func aRestoreGoesOnWhenTheSpaceIsShown() async throws {
  let worker = Worker(visible: [1, 2])
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try #require(await worker.reached() == .tick)
  worker.release()
  _ = await session.time.idle()
  worker.fake.excluded = [2: .elsewhere]
  session.keys.action?(.stop)
  try #require(await worker.reached() == .restore)
  await session.releaseAndFinish()
  #expect(session.manager.pending.originals.map(\.id) == [2])
  #expect(session.manager.message.contains("on another Space"))

  worker.fake.excluded = [:]
  let steps = worker.steps.count
  session.desktop.transition = .slide
  session.manager.spaceChanged()
  session.time.advance(by: ObservationSchedule.slide)
  #expect(!session.manager.busy && worker.steps.count == steps)
  session.desktop.transition = nil
  session.time.advance(by: ObservationSchedule.slide)
  try #require(await worker.reached() == .restore)
  await session.releaseAndFinish()
  #expect(session.manager.pending.isEmpty)
  // Nothing is left to do on the next change.
  session.manager.spaceChanged()
  #expect(!session.time.armed)
}

// MARK: The window server

@Test func spacesAreReadFromTheWindowServersAnswer() {
  func space(_ id: UInt64, _ type: Int = 0) -> [String: Any] {
    ["ManagedSpaceID": NSNumber(value: id), "type": NSNumber(value: type)]
  }
  let shown = Spaces.parse([
    ["Display Identifier": "A", "Current Space": space(10), "Spaces": [space(10), space(11)]],
    [
      "Display Identifier": "B", "Current Space": space(99, 4),
      "Spaces": [space(20), space(99, 4)],
    ],
    ["Display Identifier": "broken"],
  ])
  #expect(
    shown == [
      .init(display: "A", current: 10, desktops: [10, 11]),
      .init(display: "B", current: 99, desktops: [20], fullscreen: [99]),
    ])
  #expect(Spaces.entry(for: "B", in: shown)?.current == 99)
  #expect(Spaces.entry(for: "C", in: shown) == nil)
  let all = Spaces.Shown(display: "Main", current: 1, desktops: [1])
  #expect(Spaces.entry(for: "C", in: [all]) == all)

  let located = Spaces.locate(
    [(1, [10]), (2, [11]), (3, []), (4, [10, 11]), (5, [99]), (6, [555])], shown)
  #expect(
    located.single == [
      1: WindowSpace(id: 10, isShown: true), 2: WindowSpace(id: 11, isShown: false),
      5: WindowSpace(id: nil, isShown: true),
    ])
  #expect(located.everywhere == [4])
}

@Test func desktopsAreNamedByTheUUIDsOfTheWindowServer() {
  func keys(_ uuids: [Any?]) -> [String]? {
    let spaces = uuids.enumerated().map { index, uuid -> [String: Any] in
      var space: [String: Any] = ["ManagedSpaceID": index + 1, "type": 0]
      space["uuid"] = uuid
      return space
    }
    return Spaces.parse([
      ["Display Identifier": "A", "Current Space": spaces[0], "Spaces": spaces]
    ])[0].keys
  }
  // The first desktop ever made has an empty one.
  #expect(keys(["", "one"]) == ["", "one"])
  #expect(keys(["one", nil]) == nil)
  #expect(keys(["one", "one"]) == nil)
}

@Test func onlyASurfaceThatCoversADisplayIsMissionControl() {
  let displays = [left, right]
  func isOverview(_ layer: Int, _ bundle: String?, _ frame: CGRect) -> Bool {
    Spaces.isOverview(layer: layer, bundle: bundle, frame: frame, displays: displays)
  }
  #expect(isOverview(18, "com.apple.dock", left))
  #expect(isOverview(19, "com.apple.WindowManager", right))
  #expect(isOverview(18, "com.apple.WindowManager", left.union(right)))
  #expect(!isOverview(20, "com.apple.dock", left), "The Dock itself")
  #expect(!isOverview(19, "com.apple.WindowManager", place(10)), "Stage Manager")
  #expect(!isOverview(18, "com.example.app", left))
}

// MARK: Waiting

@Test func aSpaceChangeRevokesThePassAndWaitsForTheSlide() throws {
  var schedule = ObservationSchedule(at: .zero)
  schedule.manage([one])
  let first = schedule.begin(at: .zero)
  let pass = try #require(first)
  schedule.receive(.space, at: ms(100))
  #expect(!schedule.isCurrent(pass))
  let decision = schedule.finish(pass, .init(read: [one]), at: ms(120))
  #expect(decision == .discard)
  schedule.receive(.command, at: ms(130))
  #expect(schedule.deadline == ms(800))
  let early = schedule.begin(at: ms(799))
  #expect(early == nil)
  let next = schedule.begin(at: ms(800))
  #expect(next?.reads == [one])
}

@MainActor
@Test(hostTestLimit, arguments: [Spaces.Transition.slide, .overview])
func nothingIsReadWhileWindowsAreInTransition(_ transition: Spaces.Transition) async throws {
  let worker = Worker(visible: [1, 2])
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try #require(await worker.reached() == .tick)
  worker.release()
  _ = await session.time.idle()
  let steps = worker.steps.count
  session.desktop.transition = transition
  session.send(.app(fakeApp))
  for _ in 0..<20 {
    session.time.advance(by: ms(500))
    _ = await session.time.idle()
  }
  #expect(worker.steps.count == steps)
  session.desktop.transition = nil
  session.time.advance(by: ObservationSchedule.hold)
  let next = await session.time.idle()
  #expect(next == session.time.now + ObservationSchedule.slide)
  session.time.advance(by: ObservationSchedule.slide)
  try #require(await worker.reached() == .tick)
  worker.release()
  _ = await session.time.idle()
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

/// A pass that ends during a change has read frames on the way.
@MainActor
@Test(hostTestLimit)
func aChangeSeenAfterAPassDiscardsIt() async throws {
  let worker = Worker(visible: [1, 2])
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try #require(await worker.reached() == .tick)
  session.desktop.transition = .slide
  worker.release()
  let next = await session.time.idle()
  #expect(next == session.time.now + ObservationSchedule.slide)
  session.desktop.transition = nil
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

/// Between two reads a window leaves for another Space, and a new one opens where that one was before
/// it was tiled. A tab that is left behind would be in the tile.
@Test func aNewWindowWhereAnotherOneWasBeforeItsMoveIsNoTabOfIt() throws {
  let world = World()
  world.displays = [
    Display(id: 1, area: left, space: 10, desktops: [10, 11]),
    Display(id: 2, area: right, space: 20, desktops: [20, 21]),
  ]
  world.open(1, in: one, at: place(14))
  try world.pass()
  #expect(world.writes == [1])
  world.apps[one]?.windows[1]?.space = 20
  world.apps[one]?.windows[1]?.frame.origin.x = 1300
  world.open(2, in: one, at: place(15, 52))
  try world.settle()
  #expect(world.record[one].first { $0.id == 2 }?.frame == place(15, 52))
}
