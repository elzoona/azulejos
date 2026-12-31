import CoreGraphics
import Testing

@testable import AzulejosCore

private let one = app(1)
private let two = app(2)

/// Three columns on the left display and one tile on the right one: 11, 12, 21 and 22. Focus is on 11.
/// Without gaps, so 400 points each, and 1000 for 22.
private func desk() throws -> World {
  let world = World()
  world.layout = .columns
  world.gap = 0
  for (id, process, x) in [(11, one, 30), (12, one, 60), (21, two, 90), (22, two, 1300)]
    as [(UInt32, ProcessIdentity, CGFloat)]
  {
    world.open(id, in: process, at: CGRect(x: x, y: 40, width: 300, height: 200))
  }
  try world.settle()
  try focus(11, world)
  return world
}

private func focus(_ id: UInt32, _ world: World) throws {
  world.frontmost = world.all.first { world.apps[$0]?.windows[id] != nil }
  world.apps[world.frontmost!]?.focused = id
  world.now += .seconds(2)
  try world.pass()
}

private func order(_ world: World, on display: UInt32 = 1) -> [UInt32] {
  world.engine.plan.filter { $0.display == display }.map(\.window.id)
}
private func slot(_ id: UInt32, _ world: World) throws -> Int {
  try #require(world.engine.tracker.slots.first { $0.lastSeen.id == id }).id
}
private func expectHome(_ world: World) throws {
  try world.stop()
  #expect(world.record.isEmpty)
  for app in world.apps.values {
    for (id, window) in app.windows { #expect(window.frame == window.home, "Window \(id)") }
  }
}

// MARK: Focus and tiles

@Test func directionalFocusFollowsFramesAcrossDisplays() throws {
  let world = try desk()
  for (direction, expected) in [(.right, 12), (.right, 21), (.right, 22), (.left, 21)]
    as [(Direction, UInt32)]
  {
    try world.pass(commands: [.focus(direction)])
    #expect(world.raised == [expected])
  }
  let refused = try world.pass(commands: [.focus(.up)])
  #expect(world.raised.isEmpty)
  #expect(refused.outcomes.values.map { $0 } == [.refused(.nothingThere)])
  #expect(world.queue.entries.isEmpty)
}

@Test func commandsOfOnePassActInOrderAndRaiseOnlyTheLastWindow() throws {
  let world = try desk()
  // The second and third are about the window that the first gives focus to.
  try world.pass(commands: [.focus(.right), .move(.right), .larger])
  #expect(order(world) == [11, 21, 12])
  #expect(world.frame(12)?.width == 450)
  #expect(world.raised == [12])
  try expectHome(world)
}

@Test func aTileMovesPastItsNeighborThenDocksThenLeavesForTheNextDisplay() throws {
  let world = try desk()
  try world.pass(commands: [.move(.right)])
  #expect(order(world) == [12, 11, 21])
  try world.pass(commands: [.move(.up)])
  #expect(world.frame(11) == CGRect(x: 0, y: 0, width: 1200, height: 400))
  try world.pass(commands: [.move(.right)])
  #expect(world.frame(11) == CGRect(x: 600, y: 0, width: 600, height: 800))
  try world.pass(commands: [.move(.right)])
  #expect(order(world) == [12, 21])
  #expect(order(world, on: 2) == [22, 11])
  #expect(world.raised == [11], "Focus goes with the window")
  world.check()
  try expectHome(world)
}

@Test func sendingGoesAroundTheDisplaysWithFocus() throws {
  let world = try desk()
  try world.pass(commands: [.sendNext])
  #expect(order(world, on: 2) == [22, 11])
  #expect(world.raised == [11])
  try world.pass(commands: [.sendNext])
  #expect(order(world, on: 2) == [22])
  #expect(Set(order(world)) == [11, 12, 21])
  world.displays.removeLast()
  try world.pass()
  let report = try world.pass(commands: [.sendPrevious])
  #expect(report.outcomes.values.map { $0 } == [.refused(.noDisplay)])
}

@Test func sizesBalanceTurnAndFullscreenLayout() throws {
  let world = try desk()
  try world.pass(commands: [.larger, .larger])
  #expect(world.frame(11)?.width == 500)
  try world.pass(commands: [.smaller])
  #expect(world.frame(11)?.width == 450)
  try world.pass(commands: [.balance])
  #expect(world.frame(11)?.width == 400)
  try world.pass(commands: [.fullscreen])
  for id in [11, 12, 21] as [UInt32] { #expect(world.frame(id) == world.displays[0].area) }
  #expect(world.frame(22) == world.displays[1].area)
  // The tiles share one frame, so directions step through them, and sizes mean nothing.
  try world.pass(commands: [.focus(.right)])
  #expect(world.raised == [12])
  let report = try world.pass(commands: [.larger])
  #expect(report.outcomes.values.map { $0 } == [.refused(.fullscreen)])
  #expect(try world.pass(commands: [.turn]).outcomes.values.first == .refused(.fullscreen))
  try world.pass(commands: [.fullscreen, .turn])
  #expect(world.frame(11)?.width == 1200)
  #expect(world.frame(11)?.minY == 0)
  #expect(world.frame(21)?.maxY == 800)
  try expectHome(world)
}

/// The tree still has the minimized window, which returns to its place between the others.
@Test func editsWorkOnWhatIsShownAndKeepThePlaceOfAMinimizedWindow() throws {
  let world = try desk()
  world.apps[one]?.windows[12]?.exclusion = .minimized
  try world.settle()
  #expect(world.frame(11)?.width == 600)
  try world.pass(commands: [.larger])
  #expect(world.frame(11)?.width == 650)
  #expect(world.frame(21)?.width == 550)
  try world.pass(commands: [.turn])
  #expect(world.frame(11)?.width == 1200)
  try world.pass(commands: [.turn])
  world.apps[one]?.windows[12]?.exclusion = nil
  try world.settle()
  #expect(order(world) == [11, 12, 21])
  world.check()
}

/// Only the split on screen turns, and a returning window finds its place and its share.
@Test func editsReachTheShownPartOfANestedTree() throws {
  let world = try desk()
  try focus(21, world)
  try world.pass(commands: [.move(.down)])
  #expect(world.frame(21) == CGRect(x: 0, y: 400, width: 1200, height: 400))
  world.apps[two]?.windows[21]?.exclusion = .minimized
  try focus(12, world)
  try world.pass(commands: [.larger, .turn])
  #expect(world.frame(11) == CGRect(x: 0, y: 0, width: 1200, height: 366))
  world.apps[two]?.windows[21]?.exclusion = nil
  try world.settle()
  #expect(world.frame(21) == CGRect(x: 0, y: 400, width: 1200, height: 400))
  #expect(world.frame(11)?.width == 1200)

  let other = try desk()
  other.apps[one]?.windows[11]?.exclusion = .minimized
  try focus(12, other)
  try other.pass(commands: [.larger])
  #expect(other.frame(12)?.width == 650)
  other.apps[one]?.windows[11]?.exclusion = nil
  try other.settle()
  #expect(order(other) == [11, 12, 21])
  #expect(other.frame(11)?.width == 400)
}

/// The guests go home. What was done to the display's own tiles stays.
@Test func editsWhileADisplayIsAwayDoNotReachItsTree() throws {
  let world = try desk()
  let both = world.displays
  world.displays.removeLast()
  world.apps[two]?.windows[22]?.frame.origin.x = 500
  try world.settle()
  #expect(order(world) == [11, 12, 21, 22])
  try focus(22, world)
  try world.pass(commands: [.move(.left), .larger])
  #expect(order(world) == [11, 12, 22, 21])
  #expect(world.frame(22)?.width == 350)
  try focus(11, world)
  try world.pass(commands: [.move(.right)])
  #expect(order(world) == [12, 11, 22, 21])
  world.check()
  world.displays = both
  try world.settle()
  #expect(order(world) == [12, 11, 21])
  #expect(order(world, on: 2) == [22])
  #expect(world.frame(22) == both[1].area)
  world.check()
  try expectHome(world)
}

@Test func commandsNeedAManagedWindowWithFocus() throws {
  let world = try desk()
  world.now += .seconds(2)
  world.frontmost = app(9)
  let report = try world.pass(commands: [.larger, .float, .sendNext])
  #expect(report.outcomes.count == 3)
  #expect(report.outcomes.values.allSatisfy { $0 == .refused(.noWindow) })
  #expect(world.writes.isEmpty && world.raised.isEmpty)
  // Directions bring focus back.
  try world.pass(commands: [.focus(.left)])
  #expect(world.raised == [11])
}

@Test func layoutCommandsAreCarriedOutInTheirTurn() throws {
  let world = try desk()
  // The new layout would undo an edit that comes before it. This one comes after.
  try world.pass(commands: [.layout(.rows), .move(.up), .move(.down), .larger, .widerGap])
  #expect(world.settings == LayoutSettings(layout: .columns, layouts: ["1": .rows], gap: 2))
  #expect(order(world) == [12, 11, 21])
  #expect((world.frame(11)?.height ?? 0) > (world.frame(12)?.height ?? 0))
}

private func layouts(_ world: World) -> [TileLayout] {
  world.displays.map { world.engine.arrangement.layout(on: $0.id) }
}

@Test func aLayoutCommandChangesOnlyTheDisplayWithFocus() throws {
  let world = try desk()
  let other = world.engine.plan.filter { $0.display == 1 }
  try focus(22, world)
  world.open(23, in: two, at: CGRect(x: 1400, y: 60, width: 300, height: 200))
  try world.pass(commands: [.nextLayout])
  #expect(layouts(world) == [.columns, .rows])
  #expect(world.frame(22)?.width == 1000 && world.frame(23)?.width == 1000)
  #expect(world.engine.plan.filter { $0.display == 1 } == other)
  // Each display goes on from the layout that it has.
  try focus(11, world)
  try world.pass(commands: Array(repeating: .nextLayout, count: 5))
  #expect(layouts(world) == [.dwindle, .rows])
  // Without a focused window it is the display that had one last.
  world.frontmost = nil
  world.now += .seconds(2)
  try world.pass(commands: [.layout(.rows)])
  #expect(layouts(world) == [.rows, .rows])
  try expectHome(world)
}

@Test func aDisplayWithoutALayoutOfItsOwnFollowsTheDefault() throws {
  let world = try desk()
  try world.pass(commands: [.displayLayout("2", .rows), .defaultLayout(.dwindle)])
  #expect(layouts(world) == [.dwindle, .rows])
  let before = world.engine.arrangement
  try world.pass(commands: [.displayLayout("1", .dwindle)])
  #expect(world.engine.arrangement.tilings == before.tilings, "It looked like that already")
  try world.pass(commands: [.defaultLayout(.columns), .displayLayout("2", nil)])
  #expect(layouts(world) == [.dwindle, .columns])
}

/// Sizes that the user set are lost only on the display whose layout changes.
@Test func anotherDisplaysLayoutLeavesSizesAndFullscreenAlone() throws {
  let world = try desk()
  try world.pass(commands: [.larger, .displayLayout("2", .rows)])
  #expect(world.frame(11)?.width == 450)
  try world.pass(commands: [.fullscreen, .displayLayout("2", .dwindle)])
  #expect(world.frame(11) == world.displays[0].area)
}

// MARK: The Fullscreen layout

@Test func theFullscreenKeyChoosesThatLayoutAndGoesBackToTheOneBefore() throws {
  for own in [nil, .rows] as [TileLayout?] {
    let world = try desk()
    try world.pass(commands: [.displayLayout("1", own), .larger])
    let (layouts, targets) = (world.settings.layouts, world.engine.plan.map(\.target))
    try world.pass(commands: [.fullscreen])
    #expect(world.settings.layouts["1"] == .fullscreen && world.settings.layouts["2"] == nil)
    #expect(world.frame(11) == world.displays[0].area)
    // Another session knows it from the settings.
    try world.pass(commands: [.fullscreen])
    #expect(world.settings.layouts == layouts)
    #expect(world.engine.plan.map(\.target) == targets, "The sizes are still there")
    try expectHome(world)
  }
}

@Test func choosingFullscreenOrAnyOtherLayoutIsTheSameAsTheKey() throws {
  let world = try desk()
  try world.pass(commands: [.larger])
  let targets = world.engine.plan.map(\.target)
  try world.pass(commands: [.displayLayout("1", .fullscreen)])
  #expect(world.frame(11) == world.displays[0].area)
  // Choosing it twice must not forget what was before.
  try world.pass(commands: [.layout(.fullscreen), .fullscreen])
  #expect(world.engine.plan.map(\.target) == targets)
  // It is the last one of the cycle.
  try world.pass(commands: [.layout(.stacked), .nextLayout])
  #expect(world.settings.layouts["1"] == .fullscreen)
  try world.pass(commands: [.nextLayout])
  #expect(world.settings.layouts["1"] == .dwindle)
  #expect(world.frame(11) != world.displays[0].area)
}

@Test func fullscreenCanBeTheDefault() throws {
  let world = try desk()
  let targets = world.engine.plan.map(\.target)
  let old = world.settings.layout
  try world.pass(commands: [.defaultLayout(.fullscreen)])
  #expect(world.frame(11) == world.displays[0].area)
  try world.pass(commands: [.fullscreen])
  #expect(world.settings.layouts["1"] == old && world.settings.layout == .fullscreen)
  #expect(world.engine.plan.map(\.target) == targets)
}

/// Reported on 2026-12-26: a display said Dwindle while every window covered it.
@Test func takingATileToTheTopChoosesTheLayoutAndTakingItAwayLeavesIt() throws {
  let world = try desk()
  let area = world.displays[0].area
  func take(to x: CGFloat, _ y: CGFloat) throws {
    let id = UInt32(11)
    var frame = try #require(world.frame(id))
    frame.origin = CGPoint(x: x - frame.width / 2 + 30, y: y + 30)
    world.apps[one]?.windows[id]?.frame = frame
    (world.heldAt, world.pointer) = (world.now + ms(450), CGPoint(x: x, y: y))
    try world.pass()
    world.heldAt = nil
  }
  world.apps[one]?.focused = 11
  try take(to: area.midX, area.minY)
  #expect(world.settings.layouts["1"] == .fullscreen)
  try world.settle()
  #expect(world.frame(11) == area && world.frame(12) == area)
  try take(to: area.minX, area.midY)
  #expect(world.settings.layouts["1"] == nil)
  try world.settle()
  #expect(world.frame(11)?.width == area.width / 2 && world.frame(11)?.minX == area.minX)
  try expectHome(world)
}

/// The layout of a discarded pass is gone, and so is the setting. The gesture chooses it again.
@Test func aDropAtTheTopSurvivesADiscardedPass() throws {
  let world = try desk()
  let area = world.displays[0].area
  world.apps[one]?.windows[11]?.frame.origin = CGPoint(x: area.midX - 100, y: area.minY + 30)
  (world.heldAt, world.pointer) = (world.now + ms(450), CGPoint(x: area.midX, y: area.minY))
  #expect(throws: Superseded.self) { try world.pass(isDiscarded: true) }
  #expect(world.settings.layouts["1"] == nil)
  world.heldAt = nil
  try world.settle()
  #expect(world.settings.layouts["1"] == .fullscreen)
  #expect(world.frame(11) == area && world.frame(12) == area)
}

@Test func aDisplayThatWasAwayComesBackWithItsLayout() throws {
  let world = try desk()
  world.open(23, in: two, at: CGRect(x: 1400, y: 60, width: 300, height: 200))
  try world.pass(commands: [.displayLayout("2", .rows)])
  let tiles = world.engine.plan
  let both = world.displays
  world.displays.removeLast()
  try world.settle()
  #expect(layouts(world) == [.columns])
  #expect(Set(world.engine.plan.map(\.target.height)) == [800], "Guests join its columns")
  try world.pass(commands: [.nextLayout, .layout(.columns)])
  world.displays = both
  try world.settle()
  #expect(layouts(world) == [.columns, .rows])
  #expect(world.engine.plan.map(\.target) == tiles.map(\.target))
  // The default changes while it is away, and it follows that.
  world.settings.layouts["2"] = nil
  world.displays.removeLast()
  try world.settle()
  world.layout = .dwindle
  world.displays = both
  try world.settle()
  #expect(layouts(world) == [.columns, .dwindle])
  try expectHome(world)
}

/// The focus has moved to the other display by the time it is tried again.
@Test func aLayoutCommandOfADiscardedPassKeepsItsDisplay() throws {
  let world = try desk()
  #expect(throws: Superseded.self) {
    try world.pass(commands: [.nextLayout], isDiscarded: true)
  }
  #expect(world.settings.layouts.isEmpty)
  try focus(22, world)
  #expect(world.settings.layouts == ["1": .rows])
  try world.settle()
  #expect(layouts(world) == [.rows, .columns])
}

// MARK: Exactly once

/// Every point at which a pass can be given up: at any of its writes, or after its end.
@Test(arguments: 0...5)
func aCommandIsCarriedOutOnceHoweverOftenPassesAreDiscarded(_ point: Int) throws {
  let commands: [Command] = [
    .focus(.right), .larger, .move(.right), .sendNext, .float, .widerGap,
  ]
  let expected = try desk()
  try expected.pass(commands: commands)
  try expected.settle()

  let world = try desk()
  for attempt in 0..<3 {
    var left = point
    world.lease = PassLease()
    world.beforeMove = { [unowned world] _, _ in
      if left == 0 { world.lease.revoke() }
      left -= 1
    }
    #expect(throws: Superseded.self) {
      try world.pass(commands: attempt == 0 ? commands : [], isDiscarded: true)
    }
  }
  world.beforeMove = nil
  world.lease = PassLease()
  #expect(!world.queue.entries.isEmpty)
  try world.settle()
  #expect(world.queue.entries.isEmpty)
  #expect(world.gap == 2)
  #expect(world.engine.plan.map(\.target) == expected.engine.plan.map(\.target))
  #expect(world.engine.arrangement.floats == expected.engine.arrangement.floats)
  for id in [11, 12, 21, 22] as [UInt32] { #expect(world.frame(id) == expected.frame(id)) }
  #expect(world.apps[one]?.focused == 12)
  world.check()
  try expectHome(world)
}

@Test func aRaisedWindowIsNotRaisedAgainAfterADiscardedPass() throws {
  let world = try desk()
  #expect(throws: Superseded.self) {
    try world.pass(commands: [.focusNext], isDiscarded: true)
  }
  #expect(world.raised == [12])
  #expect(world.queue.entries.isEmpty)
  try world.pass()
  #expect(world.raised.isEmpty)
}

/// Focus has moved on already when the first command is carried out again.
@Test func aRepeatedCommandIsStillAboutTheSameWindow() throws {
  let world = try desk()
  #expect(throws: Superseded.self) {
    try world.pass(commands: [.larger, .focus(.right)], isDiscarded: true)
  }
  #expect(world.raised == [12])
  world.now += .seconds(2)
  try world.settle()
  #expect(world.frame(11)?.width == 450)
  #expect(world.apps[one]?.focused == 12)
}

/// The discarded pass has moved the window already. That was not the user.
@Test func aFloatIsSentOnlyOneDisplayFurther() throws {
  let world = try desk()
  try world.pass(commands: [.float])
  #expect(throws: Superseded.self) { try world.pass(commands: [.sendNext], isDiscarded: true) }
  try world.settle()
  #expect(world.engine.arrangement.floats.values.first?.home == 2)
  #expect(world.frame(11)?.minX == 1200)
}

@Test func aCommandWaitsForAnAppAndIsGivenUpAfterAWhile() throws {
  let world = try desk()
  world.apps[one]?.hangs = true
  try focus(21, world)
  try world.pass(commands: [.focus(.left), .move(.left)])
  #expect(world.raised.isEmpty)
  #expect(world.queue.entries.count == 2, "Later ones do not overtake")
  world.apps[one]?.hangs = false
  try world.pass()
  #expect(world.raised == [12])
  #expect(order(world) == [12, 11, 21])
  #expect(world.queue.entries.isEmpty)

  try focus(21, world)
  world.apps[one]?.hangs = true
  for _ in 0..<12 {
    try world.pass(
      commands: world.queue.entries.isEmpty && world.givenUp.isEmpty ? [.focus(.left)] : [])
  }
  #expect(world.givenUp == [.focus(.left)])
  world.apps[one]?.hangs = false
  try world.pass()
  #expect(world.raised.isEmpty)
}

/// A held key goes past the last window. The next shortcut is about that one, as the user sees it.
@Test func aCommandBehindOneThatHadNothingToDoIsCarriedOut() throws {
  let world = try desk()
  try world.pass(commands: [.focus(.up), .float])
  #expect(world.queue.entries.isEmpty)
  #expect(world.engine.arrangement.floats.keys.sorted() == [try slot(11, world)])
}

/// It was meant for the window that the other would have led to.
@Test func aCommandBehindOneThatWasGivenUpIsDropped() throws {
  let world = try desk()
  world.apps[one]?.hangs = true
  try focus(21, world)
  try world.pass(commands: [.focus(.left)])
  world.now += .seconds(5)
  world.apps[one]?.hangs = false
  try world.pass(commands: [.float, .widerGap, .sendNext])
  #expect(world.givenUp == [.focus(.left), .float, .sendNext])
  #expect(world.gap == 2, "A choice of a setting is never dropped")
  #expect(world.raised.isEmpty && world.engine.arrangement.floats.isEmpty)
}

/// The same if the pass that gives up started before the user pressed the second shortcut.
@Test func aCommandGivenWhileThePassGivesUpTheOneBeforeIsDropped() {
  var queue = CommandQueue()
  queue.add(.focus(.left), at: .zero)
  queue.add(.float, at: .seconds(6))
  queue.add(.widerGap, at: .seconds(6))
  var report = Automatic.Report()
  report.outcomes[1] = .givenUp
  #expect(queue.settle(report, isDiscarded: false) == [.focus(.left), .float])
  #expect(queue.entries.map(\.command) == [.widerGap])
}

/// The window is minimized before a discarded pass is repeated. Its display still gets the layout, but
/// a command about the window turns to no other one.
@Test func aMinimizedWindowLosesItsCommandsButNotTheLayoutOfItsDisplay() throws {
  for command in [.nextLayout, .float] as [Command] {
    let world = try desk()
    #expect(throws: Superseded.self) { try world.pass(commands: [command], isDiscarded: true) }
    world.apps[one]?.windows[11]?.exclusion = .minimized
    try focus(22, world)
    #expect(world.queue.entries.isEmpty)
    #expect(world.settings.layouts == (command == .float ? [:] : ["1": .rows]))
    #expect(world.engine.arrangement.floats.isEmpty)
  }
}

/// Its app does not answer any more, so nothing but the display says that the window is out of sight.
@Test func aCommandIsNotCarriedOutOnADesktopThatIsNotShown() throws {
  let world = World()
  world.displays = [
    Display(
      id: 1, area: CGRect(x: 0, y: 0, width: 1200, height: 800), space: 10, desktops: [10, 11])
  ]
  for id in [11, 12] as [UInt32] {
    world.open(id, in: one, at: CGRect(x: CGFloat(id), y: 40, width: 300, height: 200))
  }
  try world.settle()
  try focus(11, world)
  #expect(throws: Superseded.self) { try world.pass(commands: [.float], isDiscarded: true) }
  world.apps[one]?.hangs = true
  world.show(11)
  try world.pass()
  #expect(world.queue.entries.isEmpty && world.engine.arrangement.floats.isEmpty)
}

/// The window that the menu names does not depend on the one that had focus.
@Test func aWindowChosenInTheMenuIsRaisedAlsoIfTheOneBeforeIsGone() throws {
  let world = try desk()
  let chosen = Command.focusWindow(slot: try slot(21, world), process: two, window: 21)
  world.beforeMove = { [unowned world] _, _ in world.lease.revoke() }
  #expect(throws: Superseded.self) { try world.pass(commands: [.widerGap, chosen]) }
  world.beforeMove = nil
  world.lease = PassLease()
  #expect(world.queue.entries.count == 2, "It was not raised yet")
  world.close(11, in: one)
  try world.pass()
  #expect(world.raised == [21])
}

/// An app that has never answered has no known window, but the window server shows which one is in
/// front.
@Test(arguments: [false, true])
func aWaitingCommandDoesNotFollowTheFocusWithinASilentApp(moves: Bool) throws {
  let world = try desk()
  let post = app(3)
  for id in [31, 32] as [UInt32] {
    world.open(id, in: post, at: CGRect(x: CGFloat(id), y: 40, width: 300, height: 200))
  }
  world.focus(31, in: post)
  world.apps[post]?.hangs = true
  world.now += .seconds(2)
  try world.pass(commands: [.float])
  #expect(world.queue.entries.count == 1)
  if moves { world.focus(32, in: post) }
  world.apps[post]?.hangs = false
  try world.pass()
  #expect(world.queue.entries.isEmpty)
  #expect(
    world.engine.arrangement.floats.keys.sorted() == (moves ? [] : [try slot(31, world)]))
}

/// A command behind one that waits was meant for the window that was in front then. The one before it
/// can still find its own.
@Test(arguments: [false, true])
func aCommandBehindOneThatWaitsDoesNotFollowTheFocus(returns: Bool) throws {
  let world = try desk()
  let post = app(3)
  for id in [31, 32] as [UInt32] {
    world.open(id, in: post, at: CGRect(x: CGFloat(id), y: 40, width: 300, height: 200))
  }
  world.focus(31, in: post)
  world.apps[post]?.hangs = true
  world.now += .seconds(2)
  try world.pass(commands: [.widerGap, .balance])
  if returns { world.focus(32, in: post) }
  try world.pass(commands: [.float])
  world.focus(31, in: post)
  world.apps[post]?.hangs = false
  try world.pass()
  #expect(world.queue.entries.isEmpty)
  #expect(
    world.engine.arrangement.floats.keys.sorted() == (returns ? [] : [try slot(31, world)]))
}

/// Nobody knows yet what a change of focus that waits will lead to.
@Test func aCommandBehindAWaitingFocusChangeIsAboutWhatThatLeadsTo() throws {
  let world = try desk()
  try focus(12, world)
  world.apps[two]?.hangs = true
  try world.pass(commands: [.focus(.right), .float])
  #expect(world.queue.entries.map(\.subject) == [try slot(12, world), nil])
  world.apps[two]?.hangs = false
  try world.pass()
  #expect(world.engine.arrangement.floats.keys.sorted() == [try slot(21, world)])
}

// MARK: The focus of an app that does not answer

@Test func theFocusThatOnlyADiscardedPassSawCounts() throws {
  let world = try desk()
  world.apps[one]?.focused = 12
  #expect(throws: Superseded.self) { try world.pass(isDiscarded: true) }
  world.apps[one]?.hangs = true
  try world.pass(commands: [.float])
  #expect(world.engine.arrangement.floats.keys.sorted() == [try slot(12, world)])
}

/// It changed while another app was in front, for example because a window opened there.
@Test func theFocusThatAnAppHadInTheBackgroundCounts() throws {
  let world = try desk()
  try focus(21, world)
  world.apps[one]?.focused = 12
  try world.pass()
  world.frontmost = one
  world.apps[one]?.hangs = true
  world.now += .seconds(2)
  try world.pass(commands: [.float])
  #expect(world.engine.arrangement.floats.keys.sorted() == [try slot(12, world)])
}

/// The last read said that focus is in a dialog, so it is in none of the windows with a place.
@Test func aCommandToASilentAppWithADialogIsNotAboutTheWindowBefore() throws {
  let world = try desk()
  world.open(19, in: one, at: CGRect(x: 80, y: 80, width: 200, height: 100))
  world.apps[one]?.windows[19]?.exclusion = .modal
  world.focus(19, in: one)
  try world.pass()
  world.apps[one]?.hangs = true
  world.now += .seconds(2)
  try world.pass(commands: [.float])
  world.focus(12, in: one)
  world.apps[one]?.hangs = false
  try world.pass()
  #expect(world.queue.entries.isEmpty && world.engine.arrangement.floats.isEmpty)
}

/// A new tab keeps the slot. A window that closed has none, and then the one before counts.
@Test func theFocusFollowsATabAndEndsWithItsWindow() throws {
  let world = try desk()
  try focus(12, world)
  let old = try #require(world.window(12))
  world.open(72, in: one, at: old.frame, home: old.home)
  world.close(12, in: one)
  world.apps[one]?.focused = 72
  #expect(throws: Superseded.self) { try world.pass(isDiscarded: true) }
  #expect(world.engine.tracker.focused(of: one) == (try slot(72, world)))
  world.close(72, in: one)
  for _ in 0..<5 { try world.pass() }
  #expect(world.engine.tracker.focused(of: one) == nil)
  world.apps[one]?.hangs = true
  try world.pass(commands: [.float])
  #expect(world.engine.arrangement.floats.keys.sorted() == [try slot(11, world)])
}

@Test func theQueueIsBounded() {
  var queue = CommandQueue()
  for _ in 0..<100 { queue.add(.focusNext, at: .zero) }
  #expect(queue.entries.count == CommandQueue.repeats)
  for gap in 0..<100 { queue.add(.gap(CGFloat(gap)), at: .zero) }
  #expect(queue.entries.count == CommandQueue.repeats + 1)
  #expect(queue.entries.last?.command == .gap(99))
  for index in 0..<100 { queue.add(index % 2 == 0 ? .larger : .smaller, at: .zero) }
  #expect(queue.entries.count == CommandQueue.limit)
  #expect(queue.add(.balance, at: .zero) == false)
  #expect(Set(queue.entries.map(\.id)).count == CommandQueue.limit)
}

// MARK: Floats

@Test func aFloatLeavesTheTreeAndIsNotWrittenAnyMore() throws {
  let world = try desk()
  try world.pass(commands: [.float])
  #expect(order(world) == [12, 21])
  #expect(world.frame(12)?.width == 600)
  #expect(!world.writes.contains(11), "It stays where it was")
  let free = CGRect(x: 333, y: 222, width: 444, height: 555)
  world.apps[one]?.windows[11]?.frame = free
  world.gap = 10
  try world.settle()
  #expect(world.frame(11) == free)
  // Cycling reaches it after the tiles (#391).
  try focus(22, world)
  try world.pass(commands: [.focusNext])
  #expect(world.raised == [11])
  // A direction starts at its frame.
  try world.pass(commands: [.focus(.right)])
  #expect(world.raised == [21] || world.raised == [22])
  try focus(11, world)
  try world.pass(commands: [.float])
  #expect(Set(order(world)) == [11, 12, 21])
  world.check()
  try expectHome(world)
}

@Test func aFloatBelongsToTheDisplayOfItsCenterAndIsRetiledThere() throws {
  let world = try desk()
  try world.pass(commands: [.float])
  // Its top left is still on the first display. The center is behind the edge of the area (#393).
  world.displays[1] = Display(id: 2, area: CGRect(x: 1200, y: 30, width: 1000, height: 870))
  try world.settle()
  world.apps[one]?.windows[11]?.frame = CGRect(x: 1100, y: 0, width: 400, height: 50)
  try world.pass()
  #expect(world.engine.arrangement.floats.values.first?.home == 2)
  try world.pass(commands: [.float])
  #expect(order(world, on: 2) == [22, 11])
}

/// macOS moves the window away when the display goes. That is no wish of the user (#405, #152).
@Test func aFloatComesBackWithItsDisplay() throws {
  let world = try desk()
  try focus(22, world)
  try world.pass(commands: [.float])
  let place = CGRect(x: 1500, y: 300, width: 600, height: 500)
  world.apps[two]?.windows[22]?.frame = place
  try world.pass()
  let both = world.displays
  world.displays.removeLast()
  world.apps[two]?.windows[22]?.frame = CGRect(x: 700, y: 300, width: 600, height: 500)
  try world.pass()
  #expect(world.frame(22) == CGRect(x: 300, y: 300, width: 600, height: 500))
  try world.settle()
  // Once it is there the user may move it, and nothing is written.
  let moved = CGRect(x: 10, y: 10, width: 600, height: 500)
  world.apps[two]?.windows[22]?.frame = moved
  try world.pass()
  #expect(world.writes.isEmpty)
  // The display can return at another position.
  world.displays = [both[0], Display(id: 2, area: both[1].area.offsetBy(dx: -2200, dy: 100))]
  try world.settle()
  #expect(world.frame(22) == place.offsetBy(dx: -2200, dy: 100))
  try world.settle()
  #expect(world.writes.isEmpty)
  world.displays = both
  try world.settle()
  #expect(world.frame(22) == place)
  try expectHome(world)
}

@Test func aFloatKeepsItsStateWhenItsTabChanges() throws {
  let world = try desk()
  try world.pass(commands: [.float])
  let id = try slot(11, world)
  let frame = try #require(world.frame(11))
  let home = try #require(world.window(11)?.home)
  world.close(11, in: one)
  world.open(19, in: one, at: frame, home: home)
  world.apps[one]?.focused = 19
  try world.settle()
  #expect(try slot(19, world) == id)
  #expect(world.engine.arrangement.floats[id] != nil)
  world.check()
  try expectHome(world)
}

@Test func aSentFloatKeepsItsSizeAndArrivesOnce() throws {
  let world = try desk()
  try world.pass(commands: [.float])
  world.apps[one]?.windows[11]?.frame = CGRect(x: 100, y: 200, width: 500, height: 300)
  try world.pass(commands: [.sendNext])
  #expect(world.frame(11) == CGRect(x: 1300, y: 200, width: 500, height: 300))
  #expect(world.engine.arrangement.floats.values.allSatisfy { $0.pending == nil })
  #expect(world.raised == [11])
  world.apps[one]?.windows[11]?.frame.origin.x = 1400
  try world.settle()
  #expect(world.frame(11)?.minX == 1400)
}

// MARK: Pointer

private func drag(
  _ id: UInt32, _ world: World, to frame: CGRect, pointer: CGPoint? = nil
) throws {
  world.pointer = pointer
  for process in world.all where world.apps[process]?.windows[id] != nil {
    world.apps[process]?.windows[id]?.frame = frame
  }
  world.heldAt = world.now + ms(450)
  try world.pass()
}

@Test func aDraggedEdgeResizesTheSplit() throws {
  let world = try desk()
  try drag(11, world, to: CGRect(x: 0, y: 0, width: 520, height: 800))
  #expect(world.frame(11)?.width == 520)
  #expect(world.frame(12) == CGRect(x: 520, y: 0, width: 280, height: 800))
  #expect(world.frame(21)?.width == 400)
  try world.settle()
  #expect(world.frame(11)?.width == 520)
  try expectHome(world)
}

/// The window is smaller than its tile. Only the edge that the user moved counts.
@Test func aDragOfAnEdgeIgnoresWhatTheAppRoundedAway() throws {
  let world = try desk()
  world.apps[one]?.windows[11]?.maximum.width = 370
  world.gap = 1
  try world.settle()
  world.gap = 0
  try world.settle()
  #expect(world.frame(11)?.width == 370)
  try drag(11, world, to: CGRect(x: 0, y: 0, width: 370, height: 700))
  #expect(world.frame(12)?.minX == 400)
}

@Test func aDroppedTileSwapsOrDocks() throws {
  let world = try desk()
  // The center is in the middle of 21.
  try drag(11, world, to: CGRect(x: 810, y: 10, width: 400, height: 800))
  #expect(order(world) == [21, 12, 11])
  // An app may resize what is dragged. Both edges still went the same way (#429).
  try drag(11, world, to: CGRect(x: 400, y: 500, width: 380, height: 360))
  #expect(order(world) == [21, 12, 11])
  #expect(world.frame(12) == CGRect(x: 600, y: 0, width: 600, height: 400))
  #expect(world.frame(11) == CGRect(x: 600, y: 400, width: 600, height: 400))
  world.check()
}

@Test func aTileDroppedOnAnotherDisplayMovesThere() throws {
  let world = try desk()
  try drag(11, world, to: CGRect(x: 1500, y: 100, width: 400, height: 800))
  #expect(order(world) == [12, 21])
  #expect(Set(order(world, on: 2)) == [11, 22])
  world.check()
  try expectHome(world)
}

@Test func aTileTakenToAnEdgeGetsThatHalf() throws {
  let world = try desk()
  let area = world.displays[0].area
  func take(to pointer: CGPoint) throws {
    var frame = try #require(world.frame(11))
    frame.origin = CGPoint(x: pointer.x - frame.width / 2 + 40, y: pointer.y + 30)
    try drag(11, world, to: frame, pointer: pointer)
  }
  try take(to: CGPoint(x: area.maxX - 1, y: 400))
  #expect(world.frame(11) == CGRect(x: 600, y: 0, width: 600, height: 800))
  #expect(world.frame(12)?.maxX ?? 0 <= 600 && world.frame(21)?.maxX ?? 0 <= 600)
  try take(to: CGPoint(x: 0, y: 300))
  #expect(world.frame(11) == CGRect(x: 0, y: 0, width: 600, height: 800))
  // Beside the middle of the top.
  try take(to: CGPoint(x: 200, y: 0))
  #expect(world.frame(11) == CGRect(x: 0, y: 0, width: 1200, height: 400))
  try take(to: CGPoint(x: 0, y: 0))
  #expect(world.frame(11) == CGRect(x: 0, y: 0, width: 600, height: 400))
  try take(to: CGPoint(x: 600, y: 799))
  #expect(world.frame(11) == CGRect(x: 0, y: 400, width: 1200, height: 400))
  world.check()
  // In the middle of the top it fills the display, and a side takes it out of that again.
  try take(to: CGPoint(x: 600, y: 0))
  #expect(world.frame(11) == area && world.frame(12) == area)
  try take(to: CGPoint(x: 600, y: 0))
  #expect(world.frame(11) == area, "The top never turns it off")
  try take(to: CGPoint(x: 2, y: 400))
  #expect(world.frame(11) == CGRect(x: 0, y: 0, width: 600, height: 800))
  try world.settle()
  #expect(world.frame(11)?.width == 600)
  try expectHome(world)
}

@Test func anEdgeOfAnotherDisplayTakesTheTileThere() throws {
  let world = try desk()
  let other = world.displays[1].area
  try drag(
    11, world, to: CGRect(x: 1900, y: 100, width: 400, height: 800),
    pointer: CGPoint(x: other.maxX - 1, y: 300))
  #expect(Set(order(world, on: 2)) == [11, 22])
  #expect(world.frame(11)?.maxX == other.maxX)
  #expect(world.frame(11)?.width == other.width / 2)
  world.check()
  // Without other tiles there it still gets only that half.
  try world.pass(commands: [])
  try focus(22, world)
  try world.pass(commands: [.sendPrevious])
  try drag(
    11, world, to: CGRect(x: 1400, y: 100, width: 1000, height: 900),
    pointer: CGPoint(x: other.maxX - 1, y: 300))
  #expect(world.frame(11)?.maxX == other.maxX)
  #expect(world.frame(11)?.width == other.width / 2)
  world.check()
}

/// A laptop below two displays. Its menu bar is the edge between them.
@Test func edgesAreThoseOfTheWholeDisplay() {
  let laptop = Display(
    id: 1, area: CGRect(x: 0, y: 34, width: 1512, height: 900),
    bounds: CGRect(x: 0, y: 0, width: 1512, height: 982))
  let above = Display(id: 2, area: CGRect(x: -500, y: -1440, width: 2560, height: 1440))
  func part(_ x: CGFloat, _ y: CGFloat, _ display: Display) -> Snap? {
    Gesture.snap(at: CGPoint(x: x, y: y), of: display)
  }
  #expect(part(700, 10, laptop) == .whole)
  #expect(part(504, 10, laptop) == .whole && part(503, 10, laptop) == .half(.up))
  #expect(part(1008, 10, laptop) == .whole && part(1009, 10, laptop) == .half(.up))
  #expect(part(700, 40, laptop) == nil, "The title bar of an upper tile")
  #expect(part(700, 950, laptop) == nil, "Over the Dock")
  #expect(part(700, 981, laptop) == .half(.down))
  #expect(part(0, 0, laptop) == .quarter(.left, .up))
  #expect(part(39, 10, laptop) == .quarter(.left, .up))
  #expect(part(0, 41, laptop) == .half(.left))
  #expect(part(1511, 500, laptop) == .half(.right))
  #expect(part(1511, 945, laptop) == .quarter(.right, .down))
  #expect(part(700, -1440, above) == .whole && part(-300, -1440, above) == .half(.up))
  #expect(part(700, -1436, above) == nil, "It has no menu bar")
}

@Test func whatIsNoDropSnapsBack() throws {
  let world = try desk()
  let tile = try #require(world.frame(11))
  // Still over its own tile.
  try drag(11, world, to: tile.offsetBy(dx: 90, dy: 40))
  #expect(world.frame(11) == tile)
  // Moved without the pointer, as by a script or macOS.
  world.heldAt = nil
  world.apps[one]?.windows[11]?.frame = CGRect(x: 810, y: 10, width: 400, height: 800)
  try world.pass()
  #expect(world.frame(11) == tile)
  #expect(order(world) == [11, 12, 21])
  // In Fullscreen Layout there is nothing to drop it on (#392).
  try world.pass(commands: [.fullscreen])
  try drag(11, world, to: CGRect(x: 300, y: 100, width: 1200, height: 800))
  #expect(order(world) == [11, 12, 21])
  #expect(world.frame(11) == world.displays[0].area)
}

/// The button was down before our write, so the size is the app's answer and not another drag.
@Test func aLateCorrectionAfterADropIsNoGesture() throws {
  let world = try desk()
  world.heldAt = world.now + ms(450)
  world.gap = 10
  try world.pass()
  let main = Home(display: 1, space: 0)
  let before = world.engine.arrangement.tilings[main]?.tree
  world.apps[one]?.windows[11]?.frame.size.width += 60
  try world.pass()
  #expect(world.engine.arrangement.tilings[main]?.tree == before)
  let slot = try slot(11, world)
  #expect(world.engine.arrangement.tilings[main]?.minimums[slot] != nil, "It cannot be smaller")
}

@Test(arguments: 0...3)
func aGestureSurvivesADiscardedPass(_ point: Int) throws {
  let world = try desk()
  try focus(21, world)
  try world.pass(commands: [.float])
  // The one that is dragged has the focus.
  try focus(11, world)
  let free = CGRect(x: 1300, y: 50, width: 300, height: 300)
  world.apps[two]?.windows[21]?.frame = free
  world.apps[one]?.windows[11]?.frame.size.width = 700
  world.heldAt = world.now + ms(450)
  world.pointer = CGPoint(x: 700, y: 400)
  var left = point
  world.beforeMove = { [unowned world] _, _ in
    if left == 0 { world.lease.revoke() }
    left -= 1
  }
  #expect(throws: Superseded.self) { try world.pass(isDiscarded: true) }
  world.beforeMove = nil
  world.lease = PassLease()
  world.heldAt = nil
  try world.settle()
  #expect(world.frame(11)?.width == 700)
  #expect(world.frame(12)?.width == 500)
  #expect(world.frame(21) == free)
  #expect(world.engine.arrangement.floats.values.first?.home == 2)
}

/// One that floats at 100, 200 with 500 by 300 points.
private func floating() throws -> World {
  let world = try desk()
  try world.pass(commands: [.float])
  world.apps[one]?.windows[11]?.frame = CGRect(x: 100, y: 200, width: 500, height: 300)
  try world.settle()
  return world
}

@Test(arguments: [
  (CGPoint(x: 2, y: 400), CGRect(x: 10, y: 10, width: 585, height: 780)),
  (CGPoint(x: 1198, y: 400), CGRect(x: 605, y: 10, width: 585, height: 780)),
  (CGPoint(x: 600, y: 798), CGRect(x: 10, y: 405, width: 1180, height: 385)),
  (CGPoint(x: 600, y: 0), CGRect(x: 10, y: 10, width: 1180, height: 780)),
  (CGPoint(x: 200, y: 0), CGRect(x: 10, y: 10, width: 1180, height: 385)),
  (CGPoint(x: 2, y: 20), CGRect(x: 10, y: 10, width: 585, height: 385)),
  (CGPoint(x: 1180, y: 0), CGRect(x: 605, y: 10, width: 585, height: 385)),
  (CGPoint(x: 20, y: 798), CGRect(x: 10, y: 405, width: 585, height: 385)),
  (CGPoint(x: 1198, y: 780), CGRect(x: 605, y: 405, width: 585, height: 385)),
  (CGPoint(x: 1202, y: 450), CGRect(x: 1210, y: 10, width: 485, height: 880)),
])
func aFloatTakenToAnEdgeIsSnappedThere(_ pointer: CGPoint, _ target: CGRect) throws {
  let world = try floating()
  world.gap = 10
  try world.settle()
  let tiles = world.engine.plan
  try drag(
    11, world, to: CGRect(x: pointer.x - 250, y: pointer.y - 5, width: 500, height: 300),
    pointer: pointer)
  #expect(world.frame(11) == target)
  #expect(world.engine.plan == tiles, "It is still outside the layout")
  try world.settle()
  #expect(world.writes.isEmpty)
  // Taken away again it gets its size back, with the pointer at the same share of its width.
  let start = target.minX + 100
  try drag(
    11, world, to: target.offsetBy(dx: 90, dy: 60),
    pointer: CGPoint(x: start + 90 + target.width / 2 - 100, y: target.minY + 65))
  let free = try #require(world.frame(11))
  #expect(free.size == CGSize(width: 500, height: 300))
  #expect(abs(free.midX - (target.midX + 90)) <= 1 && free.minY == target.minY + 60)
  try world.settle()
  #expect(world.writes.isEmpty)
  try expectHome(world)
}

@Test func onlyADragSnapsAFloat() throws {
  let world = try floating()
  // Its app moved it while the pointer happened to be at an edge.
  world.pointer = CGPoint(x: 2, y: 400)
  let moved = CGRect(x: 10, y: 200, width: 500, height: 300)
  world.apps[one]?.windows[11]?.frame = moved
  try world.pass()
  #expect(world.writes.isEmpty)
  // Resized to the edge.
  let wide = CGRect(x: 0, y: 200, width: 510, height: 300)
  try drag(11, world, to: wide, pointer: CGPoint(x: 0, y: 400))
  #expect(world.writes.isEmpty && world.frame(11) == wide)
  // Dropped elsewhere.
  try drag(11, world, to: wide.offsetBy(dx: 50, dy: 50), pointer: CGPoint(x: 300, y: 260))
  #expect(world.writes.isEmpty)
}

/// Its app moves a float while the user drags something else to an edge, such as a window that is not
/// managed. Reduced from seed 5546 of `mixedRecoverySessions` and 11402 and 55600 of the interrupted
/// sessions.
@Test func aFloatThatIsNotUnderThePointerIsNotSnapped() throws {
  let world = try floating()
  let moved = CGRect(x: 300, y: 250, width: 500, height: 300)
  let pointer = CGPoint(x: 1198, y: 400)
  let window = WindowSample(id: 11, frame: moved)
  #expect(world.engine.landing(of: [window], pointer: pointer, displays: world.displays) == nil)
  try drag(11, world, to: moved, pointer: pointer)
  #expect(world.writes.isEmpty && world.frame(11) == moved)
  world.check()
}

/// The same with one that was snapped before. It does not get its earlier size at the pointer.
@Test func aSnappedFloatThatIsNotUnderThePointerIsNotTakenAway() throws {
  let world = try floating()
  try drag(
    11, world, to: CGRect(x: 0, y: 200, width: 500, height: 300), pointer: CGPoint(x: 2, y: 400))
  let moved = try #require(world.frame(11)).offsetBy(dx: 40, dy: 0)
  try drag(11, world, to: moved, pointer: CGPoint(x: 900, y: 400))
  #expect(world.writes.isEmpty && world.frame(11) == moved)
}

/// It goes back to its place, like any tile that its app moves a little.
@Test func aTileThatIsNotUnderThePointerIsNotSnapped() throws {
  let world = try desk()
  let frames = world.engine.plan.map(\.target)
  let frame = try #require(world.frame(11))
  try drag(
    11, world, to: frame.offsetBy(dx: 20, dy: 0),
    pointer: CGPoint(x: world.displays[1].bounds.maxX - 1, y: 450))
  #expect(world.engine.plan.map(\.target) == frames && world.frame(11) == frame)
}

/// The app made its window smaller on the way, and the pointer had it at the other end of the title bar.
@Test func aWindowThatShrinksInADragIsStillSnapped() throws {
  let world = try desk()
  let other = world.displays[1].area
  let tile = try #require(world.frame(21))
  try drag(
    21, world,
    to: CGRect(x: other.maxX + 5 - tile.width, y: 200, width: tile.width - 250, height: 300),
    pointer: CGPoint(x: other.maxX - 1, y: 205))
  #expect(world.frame(21)?.maxX == other.maxX && world.frame(21)?.width == other.width / 2)
}

/// Above the title bar is the menu bar, which no window can cover, and the pointer is up to 20 ms
/// older than the frame.
@Test func aFloatNearThePointerIsSnapped() throws {
  let world = try floating()
  try drag(
    11, world, to: CGRect(x: 350, y: 40, width: 500, height: 300), pointer: CGPoint(x: 600, y: 0))
  #expect(world.frame(11) == world.displays[0].area)
}

@Test func aFloatTakenFromEdgeToEdgeStillKnowsItsSize() throws {
  let world = try floating()
  try drag(
    11, world, to: CGRect(x: 0, y: 200, width: 500, height: 300), pointer: CGPoint(x: 2, y: 400))
  try drag(
    11, world, to: CGRect(x: 610, y: 100, width: 600, height: 800),
    pointer: CGPoint(x: 1198, y: 400))
  #expect(world.frame(11) == CGRect(x: 600, y: 0, width: 600, height: 800))
  try drag(
    11, world, to: CGRect(x: 300, y: 100, width: 600, height: 800), pointer: CGPoint(x: 600, y: 110)
  )
  #expect(world.frame(11) == CGRect(x: 350, y: 100, width: 500, height: 300))
}

/// The user chose this size, so it is the one to keep.
@Test func aSnappedFloatThatIsResizedKeepsThatSize() throws {
  let world = try floating()
  try drag(
    11, world, to: CGRect(x: 0, y: 200, width: 500, height: 300), pointer: CGPoint(x: 2, y: 400))
  #expect(world.frame(11) == CGRect(x: 0, y: 0, width: 600, height: 800))
  let size = CGRect(x: 0, y: 0, width: 700, height: 800)
  try drag(11, world, to: size, pointer: CGPoint(x: 700, y: 400))
  try drag(11, world, to: size.offsetBy(dx: 100, dy: 50), pointer: CGPoint(x: 300, y: 60))
  #expect(world.frame(11) == size.offsetBy(dx: 100, dy: 50))
}

@Test func aSnappedFloatThatRefusesItsSizeStaysOnItsDisplay() throws {
  let world = try floating()
  world.apps[one]?.windows[11]?.minimum = CGSize(width: 700, height: 100)
  world.apps[one]?.windows[11]?.frame.size.width = 700
  try world.settle()
  try drag(
    11, world, to: CGRect(x: 450, y: 200, width: 700, height: 300),
    pointer: CGPoint(x: 1198, y: 400))
  try world.settle()
  #expect(world.frame(11) == CGRect(x: 500, y: 0, width: 700, height: 800))
  try drag(
    11, world, to: CGRect(x: 300, y: 100, width: 700, height: 800), pointer: CGPoint(x: 650, y: 110)
  )
  #expect(world.frame(11)?.size == CGSize(width: 700, height: 300))
}

@Test func aFloatSnapSurvivesADiscardedPass() throws {
  let world = try floating()
  world.apps[one]?.windows[11]?.frame.origin = CGPoint(x: 700, y: 100)
  world.heldAt = world.now + ms(450)
  world.pointer = CGPoint(x: 1199, y: 400)
  world.beforeMove = { [unowned world] _, _ in world.lease.revoke() }
  #expect(throws: Superseded.self) { try world.pass(isDiscarded: true) }
  (world.beforeMove, world.lease) = (nil, PassLease())
  (world.heldAt, world.pointer) = (nil, CGPoint(x: 300, y: 400))
  try world.settle()
  #expect(world.frame(11) == CGRect(x: 600, y: 0, width: 600, height: 800))
}

/// Its own display is away. It is snapped here, and still returns to its place there.
@Test func aVisitingFloatCanBeSnappedAndReturns() throws {
  let world = try desk()
  try focus(22, world)
  try world.pass(commands: [.float])
  let place = CGRect(x: 1500, y: 300, width: 600, height: 500)
  world.apps[two]?.windows[22]?.frame = place
  try world.settle()
  let both = world.displays
  world.displays.removeLast()
  try world.settle()
  try drag(
    22, world, to: CGRect(x: 5, y: 100, width: 600, height: 500), pointer: CGPoint(x: 2, y: 400))
  #expect(world.frame(22) == CGRect(x: 0, y: 0, width: 600, height: 800))
  world.displays = both
  try world.settle()
  #expect(world.frame(22) == place)
}

/// The first pass that sees the drop is discarded, and the pointer has moved on since.
@Test func aSnapSurvivesADiscardedPass() throws {
  let world = try desk()
  world.apps[one]?.windows[11]?.frame.origin = CGPoint(x: 700, y: 100)
  world.heldAt = world.now + ms(450)
  world.pointer = CGPoint(x: 1199, y: 400)
  world.beforeMove = { [unowned world] _, _ in world.lease.revoke() }
  #expect(throws: Superseded.self) { try world.pass(isDiscarded: true) }
  (world.beforeMove, world.lease) = (nil, PassLease())
  (world.heldAt, world.pointer) = (nil, CGPoint(x: 300, y: 400))
  try world.settle()
  #expect(world.frame(11) == CGRect(x: 600, y: 0, width: 600, height: 800))
}

/// Where the window would go if the button were released now.
private func landing(_ world: World, dragging id: UInt32) -> CGRect? {
  let ids = world.apps.values.flatMap(\.order).sorted { $0 == id && $1 != id }
  return world.engine.landing(
    of: ids.map { WindowSample(id: $0, frame: world.frame($0)!) }, pointer: world.pointer ?? .zero,
    displays: world.displays)
}

/// Tiles and floats are dropped anywhere, among others at edges and in Fullscreen Layout.
@Test(arguments: 1...40 as ClosedRange<UInt64>)
func theLandingIsWhereTheWindowGoes(_ seed: UInt64) throws {
  var dice = Dice(state: seed)
  let world = try desk()
  world.gap = 10
  try focus(22, world)
  try world.pass(commands: [.float])
  try world.settle()
  for step in 1...25 {
    if step % 5 == 0 {
      try focus([11, 12, 21, 22].randomElement(using: &dice)!, world)
      try world.pass(
        commands: [
          [.float, .fullscreen, .turn, .layout(.columns), .layout(.dwindle)]
            .randomElement(using: &dice)!
        ])
      try world.settle()
    }
    let id = [11, 12, 21, 22].randomElement(using: &dice)! as UInt32
    let bounds = world.displays.randomElement(using: &dice)!.bounds
    func along(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
      [start, end - 1, CGFloat(Int.random(in: Int(start)..<Int(end), using: &dice))]
        .randomElement(using: &dice)!
    }
    let pointer = CGPoint(x: along(bounds.minX, bounds.maxX), y: along(bounds.minY, bounds.maxY))
    let before = try #require(world.frame(id))
    let frame = CGRect(
      x: (pointer.x - before.width / 2).rounded(), y: pointer.y, width: before.width,
      height: before.height)
    world.pointer = pointer
    for process in world.all where world.apps[process]?.windows[id] != nil {
      world.apps[process]?.windows[id]?.frame = frame
    }
    let landing = landing(world, dragging: id)
    try drag(id, world, to: frame, pointer: pointer)
    #expect(world.frame(id) == landing ?? frame, "Step \(step), window \(id) to \(frame)")
    let slot = try slot(id, world)
    #expect(landing != nil || world.engine.arrangement.floats[slot] != nil)
  }
}

@Test func onlyAMovedWindowHasALanding() throws {
  let world = try desk()
  world.pointer = CGPoint(x: 1199, y: 400)
  let tile = try #require(world.frame(11))
  func taken(to frame: CGRect) -> CGRect? {
    world.apps[one]?.windows[11]?.frame = frame
    return landing(world, dragging: 11)
  }
  #expect(taken(to: tile) == nil)
  #expect(taken(to: tile.offsetBy(dx: 5, dy: 0)) == nil, "An unsteady click")
  #expect(taken(to: CGRect(origin: tile.origin, size: CGSize(width: 500, height: 800))) == nil)
  let half = CGRect(x: 600, y: 0, width: 600, height: 800)
  #expect(taken(to: tile.offsetBy(dx: 900, dy: 40)) == half)
  // Another window moved on its own. The one in front is dragged.
  world.apps[one]?.windows[11]?.frame = tile.offsetBy(dx: 90, dy: 40)
  world.apps[one]?.windows[12]?.frame.origin.x += 50
  world.pointer = CGPoint(x: 300, y: 300)
  #expect(landing(world, dragging: 11) == tile)
  #expect(landing(world, dragging: 12) == CGRect(x: 400, y: 0, width: 400, height: 800))
  // The displays changed, or one shows another Space, and no pass has seen that yet.
  let displays = world.displays
  world.show(5, 0)
  #expect(landing(world, dragging: 11) == nil)
  world.displays = [displays[0]]
  #expect(landing(world, dragging: 11) == nil)
}

/// Its app refused to be moved to the other display. Then the user takes the window elsewhere.
@Test func aFloatThatIsDraggedForgetsWhereItWasSent() throws {
  let world = try floating()
  world.apps[one]?.stuck = [11]
  try world.pass(commands: [.sendNext])
  #expect(world.engine.arrangement.floats.values.contains { $0.pending != nil })
  world.apps[one]?.stuck = []
  world.pointer = CGPoint(x: 500, y: 310)
  let frame = CGRect(x: 300, y: 300, width: 500, height: 300)
  world.apps[one]?.windows[11]?.frame = frame
  #expect(landing(world, dragging: 11) == nil)
  try drag(11, world, to: frame, pointer: world.pointer)
  #expect(world.frame(11) == frame)
}

@Test func gesturesAreReadFromTheEdgesThatMoved() throws {
  let start = CGRect(x: 100, y: 100, width: 400, height: 300)
  func read(_ frame: CGRect) -> Gesture.Kind? { Gesture(slot: 1, from: start, to: frame)?.kind }
  #expect(read(start.offsetBy(dx: 5, dy: 0)) == nil)
  #expect(read(start.offsetBy(dx: 6, dy: 0)) == .moved)
  #expect(read(CGRect(x: 100, y: 100, width: 405, height: 300)) == nil)
  #expect(read(CGRect(x: 80, y: 100, width: 420, height: 300)) == .resized)
  #expect(read(CGRect(x: 100, y: 80, width: 450, height: 320)) == .resized)
  #expect(read(CGRect(x: 600, y: 200, width: 300, height: 200)) == .moved)
}

/// The pass found out that 11 has the keyboard, but lost its lease before it got to the command. Then
/// the user goes to 12.
@Test func aCommandKeepsItsWindowIfThePassEndsWhileItReads() throws {
  let world = try desk()
  world.beforeRead = { [unowned world] process in if process == two { world.lease.revoke() } }
  #expect(throws: Superseded.self) { try world.pass(commands: [.float]) }
  (world.beforeRead, world.lease) = (nil, PassLease())
  world.focus(12, in: one)
  try world.settle()
  let floats = world.engine.tracker.slots.filter { world.engine.arrangement.floats[$0.id] != nil }
  #expect(floats.map(\.lastSeen.id) == [11])
}

/// A pass that ends while it reads must not say that a command waits which is too old already. Reduced
/// from seed 68117 of the interrupted sessions.
@Test func anOldCommandDoesNotGoOnWaitingIfThePassEndsWhileItReads() throws {
  let world = try desk()
  world.press(.float)
  world.now += CommandQueue.patience
  world.beforeRead = { [unowned world] process in if process == two { world.lease.revoke() } }
  #expect(throws: Superseded.self) { try world.pass() }
  #expect(world.queue.entries.map(\.subject) == [nil])
  (world.beforeRead, world.lease) = (nil, PassLease())
  try world.pass()
  #expect(world.queue.entries.isEmpty && world.givenUp == [.float])
  #expect(world.engine.arrangement.floats.isEmpty)
}
