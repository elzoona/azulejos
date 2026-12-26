import CoreGraphics
import Testing

@testable import Azulejos
@testable import AzulejosCore

private let one = app(1)
private let two = app(2)
private let three = app(3)

private func place(_ x: CGFloat, _ y: CGFloat = 40) -> CGRect {
  CGRect(x: x, y: y, width: 400, height: 300)
}

/// Windows 11 and 12 of one app, and 21 and 22 of another. The second of each is on display 2.
private func pair() -> World {
  let world = World()
  world.open(11, in: one, at: place(20))
  world.open(12, in: one, at: place(1300))
  world.open(21, in: two, at: place(300))
  world.open(22, in: two, at: place(1500))
  world.frontmost = one
  world.apps[one]?.focused = 11
  return world
}

private func expectHome(_ world: World, _ sourceLocation: SourceLocation = #_sourceLocation) {
  for app in world.apps.values {
    for (id, window) in app.windows {
      #expect(window.frame == window.home, "Window \(id)", sourceLocation: sourceLocation)
    }
  }
}

// MARK: One app among several

@Test func everyAppIsTiledOnItsOwnDisplay() throws {
  let world = pair()
  let report = try world.pass()
  world.check()
  #expect(report.wrote == [one, two])
  #expect(world.engine.plan.map(\.window.id) == [11, 21, 12, 22])
  #expect(world.engine.plan.map(\.display) == [1, 1, 2, 2])
  #expect(world.engine.plan.allSatisfy { world.frame($0.window.id) == $0.target })
  #expect(world.writes == [11, 12, 21, 22], "One batch for each app")
  try world.pass()
  #expect(world.writes.isEmpty)
  #expect(try world.stop().isEmpty)
  expectHome(world)
  #expect(world.record.isEmpty)
}

@Test func aHungAppKeepsItsTilesAndStopsNobody() throws {
  let world = pair()
  try world.pass()
  let slots = world.engine.tracker.slots
  let tiled = world.engine.plan
  world.apps[one]?.hangs = true
  for _ in 0..<20 {
    let report = try world.pass()
    #expect(report.failures.keys.map(\.pid) == [1])
    #expect(world.writes.isEmpty)
    #expect(world.reads == [one, two], "It is asked once in a pass")
  }
  #expect(world.engine.tracker.slots == slots)
  #expect(world.engine.plan == tiled)

  // Another app goes on around it.
  world.open(23, in: two, at: place(60))
  try world.pass()
  world.check()
  #expect(Set(world.writes).isDisjoint(with: [11, 12]))
  #expect(world.frame(23) == world.engine.plan.first { $0.window.id == 23 }?.target)
  // While it rests it is not even asked.
  try world.pass(reads: [two], resting: [one])
  #expect(world.reads == [two])

  world.apps[one]?.hangs = false
  try world.settle()
  world.check()
  #expect(world.engine.plan.allSatisfy { world.frame($0.window.id) == $0.target })
  try world.stop()
  expectHome(world)
}

@Test func anAppThatWasNotReadIsReadBeforeItIsWritten() throws {
  let world = pair()
  try world.pass()
  world.open(23, in: two, at: place(60))
  // The user moved this one, which only a read can tell.
  world.apps[one]?.windows[11]?.frame = place(700)
  try world.pass(reads: [two])
  #expect(world.reads.first == two)
  #expect(world.engine.plan.allSatisfy { world.frame($0.window.id) == $0.target })
  #expect(world.record[one].first { $0.id == 11 }?.frame == place(20))

  // An app whose tiles do not change is left alone.
  world.apps[two]?.windows[22]?.frame = place(1500)
  try world.pass(reads: [two])
  #expect(world.reads == [two])
  #expect(world.writes == [22])
}

@Test func exitRetiresSlotsAndEntriesAtOnceAndARelaunchIsNew() throws {
  let world = pair()
  try world.pass()
  let old = world.engine.tracker.slots.filter { $0.process == two }.map(\.id)
  world.apps[two] = nil
  // The app is gone before the host knows. Its tiles wait for that.
  let report = try world.pass([one, two])
  #expect(report.failures.keys.map(\.pid) == [2])
  #expect(world.engine.tracker.slots.count == 4)

  let again = app(2, launch: 2)
  world.open(21, in: again, at: place(300))
  try world.pass([one, again], exited: [two])
  world.check()
  #expect(world.record[two].isEmpty)
  #expect(world.record[again].map(\.frame) == [place(300)])
  let new = world.engine.tracker.slots.filter { $0.process == again }.map(\.id)
  #expect(new.count == 1 && Set(new).isDisjoint(with: old))
  #expect(!world.engine.members.contains(two))
  #expect(world.frame(12) == world.displays[1].area.insetBy(dx: 8, dy: 8), "The rest is filled")
  try world.stop()
  expectHome(world)
}

@Test func anExitBetweenTwoWritesLeavesTheOthersTiled() throws {
  let world = pair()
  world.beforeMove = { [unowned world] process, id in
    if id == 12 { world.apps[process] = nil }
  }
  let report = try world.pass()
  #expect(report.failures.keys.map(\.pid) == [1])
  #expect(world.writes == [11, 21, 22])
  world.check()
  try world.pass([two], exited: [one])
  world.check()
  #expect(world.record.sessions.map(\.process) == [two])
  #expect(world.engine.plan.map(\.window.id) == [21, 22])
}

@Test func releasingAnAppRestoresItAndNeverTouchesItAgain() throws {
  let world = pair()
  try world.pass()
  try world.pass([one], released: [two])
  world.check()
  #expect(world.frame(21) == place(300))
  #expect(world.frame(22) == place(1500))
  #expect(world.record.sessions.map(\.process) == [one])
  #expect(world.engine.plan.map(\.window.id) == [11, 12])
  let left = world.apps[two]?.windows.mapValues(\.frame)
  world.gap = 20
  for _ in 0..<5 { try world.pass([one]) }
  #expect(world.apps[two]?.windows.mapValues(\.frame) == left)

  // It can come back, and its first frames are still what counts.
  try world.pass()
  #expect(world.engine.plan.count == 4)
  try world.stop()
  expectHome(world)
}

@Test func releasingAHungAppKeepsItsOriginals() throws {
  let world = pair()
  try world.pass()
  world.apps[two]?.hangs = true
  let report = try world.pass([one], released: [two])
  #expect(report.unrestored.map(\.process) == [two])
  #expect(world.record[two].map(\.frame) == [place(300), place(1500)])
  #expect(!world.engine.members.contains(two))
  for _ in 0..<3 { try world.pass([one]) }
  world.apps[two]?.hangs = false
  #expect(try world.stop().isEmpty)
  expectHome(world)
}

/// It left its window in a tile, and later no display showed that place.
@Test func aWindowOfOursOutsideEveryDisplayIsTakenBack() throws {
  let world = pair()
  try world.pass()
  world.apps[two]?.hangs = true
  try world.pass([one], released: [two])
  world.apps[two]?.windows[21]?.frame.origin.y = 5000
  world.apps[two]?.hangs = false
  try world.settle()
  world.check()
  #expect(world.engine.plan.map(\.window.id).contains(21))
  try world.stop()
  expectHome(world)
}

@Test func anAppWhoseMovesFailIsUndoneThenSetAside() throws {
  let world = pair()
  world.apps[one]?.stuck = [12]
  for attempt in 1...Automatic.strikes {
    let report = try world.pass()
    #expect(world.frame(11) == place(20))
    #expect(world.frame(12) == place(1300))
    #expect(world.frame(21) != place(300))
    #expect(report.setAside.keys.map(\.pid) == (attempt == Automatic.strikes ? [1] : []))
  }
  world.check()
  #expect(world.engine.setAside == [one])
  #expect(world.record.sessions.map(\.process) == [two])
  #expect(world.engine.plan.map(\.window.id) == [21, 22])
  #expect(world.frame(21) == world.displays[0].area.insetBy(dx: 8, dy: 8))
  for _ in 0..<5 {
    try world.pass()
    #expect(world.reads == [two])
  }

  // Released and included again, it gets another chance.
  world.apps[one]?.stuck = []
  try world.pass([two], released: [one])
  #expect(world.engine.setAside.isEmpty)
  try world.settle()
  #expect(world.engine.plan.count == 4)
  try world.stop()
  expectHome(world)
}

/// Its original stays saved after the undo. That is not a record that something else changed.
@Test func aMoveThatTimesOutAndAppliesLaterDoesNotEndTiling() throws {
  let world = pair()
  world.apps[one]?.stuck = [12]
  world.apps[one]?.queuesMoves = true
  let report = try world.pass()
  #expect(report.failures.keys.map(\.pid) == [1])
  #expect(world.record[one].first { $0.id == 12 }?.frame == place(1300))
  #expect(world.frame(21) != place(300))

  // The queued move arrives.
  world.apps[one]?.windows[12]?.frame = try #require(
    world.record[one].first { $0.id == 12 }?.pendingTarget)
  world.apps[one]?.stuck = []
  try world.settle()
  world.check()
  #expect(world.engine.setAside.isEmpty && world.engine.plan.count == 4)
  try world.stop()
  expectHome(world)
}

@Test func anOccasionalFailureDoesNotAddUp() throws {
  let world = pair()
  for _ in 0..<6 {
    world.apps[one]?.stuck = [12]
    world.gap += 2
    try world.pass()
    world.apps[one]?.stuck = []
    try world.pass()
  }
  #expect(world.engine.setAside.isEmpty)
  #expect(world.engine.plan.allSatisfy { world.frame($0.window.id) == $0.target })
}

@Test func zeroWritesToExcludedUnreadableAndForeignWindows() throws {
  let world = pair()
  world.open(31, in: three, at: place(100))
  world.apps[one]?.windows[12]?.exclusion = .modal
  world.apps[two]?.hangs = true
  // `World` fails on any read of the third app and on any write to the modal window.
  for _ in 0..<5 {
    try world.pass([one, two])
    #expect(Set(world.writes).isSubset(of: [11]))
  }
  #expect(world.frame(31) == place(100))
  #expect(world.record.sessions.map(\.process) == [one])

  // A record that names an app this session never managed blocks everything.
  let foreign = RecoveryRecord([
    Session(process: three, originals: [WindowSample(id: 31, frame: place(5))])
  ])
  let other = pair()
  try other.save(foreign)
  #expect(throws: MoveError.pending) { try other.pass() }
  #expect(other.writes.isEmpty && other.reads.isEmpty)
  #expect(other.record == foreign)
}

@Test func helperWindowsOutsideEveryDisplayAreIgnored() throws {
  let world = pair()
  world.open(
    13, in: one, at: CGRect(x: -5000, y: -5000, width: 100, height: 100), home: place(40))
  try world.settle()
  #expect(world.engine.tracker.slots.count == 4)
  world.apps[one]?.windows[13]?.frame = place(40)
  try world.pass()
  #expect(world.engine.tracker.slots.count == 5)
}

@Test func entriesOfClosedWindowsAreDroppedOnlyWhenTheWindowIsGone() throws {
  let world = pair()
  try world.pass()
  // The app keeps this one after closing it. The other one is destroyed.
  world.apps[one]?.windows[12]?.listed = false
  world.apps[one]?.windows[12]?.onScreen = false
  world.close(22, in: two)
  try world.pass()
  #expect(world.record.count == 4)
  try world.pass()
  #expect(world.engine.plan.map(\.window.id) == [11, 21])
  #expect(world.record[one].map(\.id) == [11, 12])
  #expect(world.record[two].map(\.id) == [21])
  world.apps[one]?.windows[12]?.listed = true
  world.apps[one]?.windows[12]?.onScreen = true
  try world.settle()
  try world.stop()
  expectHome(world)
}

// MARK: Displays

@Test func treesReturnAfterADisplayWasAway() throws {
  for (layout, away) in [(TileLayout.dwindle, 1), (.dwindle, 0), (.columns, 1), (.rows, 0)] {
    let world = pair()
    world.layout = layout
    world.open(13, in: one, at: place(1250))
    try world.settle()
    // These go beside the focused tile and not to the end, so no tree can be guessed from the order
    // in which its windows were found.
    world.open(14, in: one, at: place(30))
    try world.settle()
    world.apps[one]?.focused = 12
    world.open(24, in: two, at: place(1600, 500))
    try world.settle()
    #expect(world.engine.plan.map(\.window.id) == [11, 14, 21, 12, 24, 13, 22])
    let trees = world.engine.arrangement.tilings
    let frames = world.engine.plan.map(\.target)
    let displays = world.displays
    let gone = displays[away].area
    let shift = away == 1 ? -gone.width : gone.width
    world.displays.remove(at: away)
    // macOS moves the windows to the display that remains.
    for (process, app) in world.apps {
      for (id, window) in app.windows where gone.intersects(window.frame) {
        world.apps[process]?.windows[id]?.frame.origin.x += shift
      }
    }
    try world.settle()
    world.check()
    #expect(Set(world.engine.plan.map(\.display)) == [displays[1 - away].id])
    #expect(world.engine.plan.count == 7)
    // Something happens meanwhile that must not reach the trees.
    world.apps[one]?.focused = 13
    try world.pass()
    #expect(world.engine.arrangement.tilings.mapValues(\.tree) == trees.mapValues(\.tree))

    world.displays = displays
    try world.settle()
    world.check()
    #expect(world.engine.arrangement.tilings.mapValues(\.tree) == trees.mapValues(\.tree))
    #expect(world.engine.plan.map(\.target) == frames)
    try world.stop()
    expectHome(world)
  }
}

@Test func aWindowClosedWhileItsDisplayIsAwayLeavesTheTree() throws {
  let world = pair()
  try world.settle()
  let displays = world.displays
  world.displays.removeLast()
  try world.pass()
  world.close(22, in: two)
  for _ in 0..<4 { try world.pass() }
  world.displays = displays
  try world.settle()
  world.check()
  #expect(world.engine.plan.map(\.window.id) == [11, 21, 12])
  #expect(world.frame(12) == displays[1].area.insetBy(dx: 8, dy: 8))
}

/// macOS did not move the window. It is brought back, and its original is where it was.
@Test func aWindowLeftOutsideEveryDisplayIsBroughtBack() throws {
  let world = World()
  let area = world.displays[1].area.insetBy(dx: 8, dy: 8)
  // Exactly on its tile, so it was never written and has no entry.
  world.open(11, in: one, at: area)
  try world.pass()
  #expect(world.record.isEmpty)
  let displays = world.displays
  world.displays.removeLast()
  try world.pass()
  #expect(world.frame(11) == displays[0].area.insetBy(dx: 8, dy: 8))
  #expect(try !world.stop().isEmpty)
  world.displays = displays
  #expect(try world.stop().isEmpty)
  expectHome(world)
}

@Test func aNewWindowGoesBesideTheFocusedTileOfItsDisplay() throws {
  let world = World()
  world.layout = .columns
  for id in 11...13 as ClosedRange<UInt32> { world.open(id, in: one, at: place(CGFloat(id))) }
  world.open(21, in: two, at: place(1300))
  world.frontmost = one
  world.apps[one]?.focused = 11
  try world.pass()
  #expect(world.engine.plan.map(\.window.id) == [11, 12, 13, 21])
  // The new window already has the focus when it is first seen.
  world.open(22, in: two, at: place(100))
  world.frontmost = two
  world.apps[two]?.focused = 22
  try world.pass()
  #expect(world.engine.plan.map(\.window.id) == [11, 22, 12, 13, 21])
}

// MARK: Sizes

@Test func refusedSizesSettleWithinOnePass() throws {
  let world = World()
  world.layout = .columns
  world.open(11, in: one, at: place(10)) { $0.minimum.width = 500 }
  world.open(21, in: two, at: place(20)) { $0.minimum.width = 450 }
  world.open(31, in: three, at: place(30))
  try world.pass()
  world.check()
  #expect(world.frame(11)?.width == 500)
  #expect(world.frame(21)?.width == 450)
  let left = try #require(world.frame(31)).width
  #expect(left == 218)
  #expect(world.engine.plan.allSatisfy { world.frame($0.window.id) == $0.target })
  for _ in 0..<20 {
    try world.pass()
    #expect(world.writes.isEmpty)
  }
  // Another arrangement of displays starts without what was learned.
  world.displays[0] = Display(id: 1, area: CGRect(x: 0, y: 0, width: 1100, height: 800))
  world.apps[one]?.windows[11]?.minimum = .zero
  world.apps[two]?.windows[21]?.minimum = .zero
  try world.pass()
  #expect(Set(world.engine.plan.prefix(3).map { ($0.target.width / 10).rounded() }).count == 1)
}

@Test func impossibleSizesStillSettle() throws {
  let world = World()
  world.displays.removeLast()
  for id in 1...7 as ClosedRange<UInt32> {
    let frame = CGRect(x: CGFloat(id) * 10, y: 40, width: 700, height: 500)
    world.open(id, in: app(Int(id)), at: frame) {
      $0.minimum = frame.size
    }
  }
  try world.settle()
  for _ in 0..<20 {
    try world.pass()
    #expect(world.writes.isEmpty)
  }
  #expect(world.engine.plan.allSatisfy { world.displays[0].area.contains($0.target.origin) })
  try world.stop()
  expectHome(world)
}

/// Without gaps the second and third grid divide the height or width of the display and half of it
/// exactly. Only then could two terminals stay stacked to make room.
@Test(arguments: [(9, 19, 8), (9, 16, 0), (8, 19, 0)])
func terminalsThatRoundTheirSizeSettle(_ width: Int, _ height: Int, _ gap: Int) throws {
  for layout in TileLayout.allCases {
    for count in 1...8 {
      let world = World()
      world.layout = layout
      world.gap = CGFloat(gap)
      for id in 1...count {
        world.open(UInt32(id), in: app(id), at: place(CGFloat(id) * 10)) {
          $0.grid = CGSize(width: width, height: height)
        }
      }
      try world.settle(limit: 3)
      for _ in 0..<20 {
        try world.pass()
        #expect(world.writes.isEmpty, "\(count) terminals in \(layout) are still written")
      }
      // A few points too many are no reason to give up the layout.
      let gaps = Gaps(inner: world.gap, edges: world.gap)
      let room = try #require(Room(area: world.displays[0].area, gaps: gaps))
      let view = world.engine.arrangement.view(1)
      #expect(view.shown(in: room).hasSameShape(as: view.tree), "\(count) in \(layout)")
    }
  }
}

@Test func aWindowThatStaysSmallerKeepsItsSize() throws {
  let world = pair()
  world.apps[one]?.windows[11]?.maximum = CGSize(width: 300, height: 300)
  try world.settle()
  #expect(world.frame(11)?.size == CGSize(width: 300, height: 300))
  for _ in 0..<20 {
    try world.pass()
    #expect(world.writes.isEmpty)
  }
}

/// Reported with Firefox. It kept a height of 1399 points instead of 1393 for every width, until a
/// layout with another height was shown in between.
@Test func aWindowThatIgnoresSmallChangesGetsItsSize() throws {
  let world = World()
  world.displays.removeLast()
  world.layout = .columns
  let home = CGRect(x: 10, y: 2, width: 1100, height: 790)
  world.open(11, in: one, at: home) { $0.ignoresLessThan = 10 }
  try world.settle()
  #expect(world.frame(11) == CGRect(x: 8, y: 8, width: 1184, height: 784))
  world.open(21, in: two, at: place(20))
  try world.settle()
  #expect(world.frame(11)?.height == 784)
  for _ in 0..<10 {
    try world.pass()
    #expect(world.writes.isEmpty)
  }
  world.check()
  // Its original is as near as its tile.
  #expect(try world.stop().isEmpty)
  #expect(world.frame(11) == home && world.record.isEmpty)
}

/// A terminal keeps a few points for another reason, and would flicker at every change.
@Test func aWindowThatHasToKeepAFewPointsIsAskedThatWayOnce() throws {
  let world = World()
  world.displays.removeLast()
  world.layout = .columns
  world.open(11, in: one, at: CGRect(x: 10, y: 2, width: 1100, height: 790)) {
    $0.minimum.height = 790
  }
  try world.pass()
  #expect(world.frame(11)?.height == 790)
  #expect(world.writes == [11, 11, 11], "Away from its size and back")
  world.open(21, in: two, at: place(20))
  try world.pass()
  #expect(world.writes.filter { $0 == 11 } == [11])
  world.check()
}

/// Some apps accept a size and correct it a moment later.
@Test func aLateAnswerIsLearnedAndNotFought() throws {
  let world = World()
  world.layout = .columns
  world.open(11, in: one, at: place(10))
  world.open(21, in: two, at: place(20))
  try world.pass()
  world.apps[one]?.windows[11]?.frame.size.width = 800
  world.apps[one]?.windows[11]?.minimum.width = 800
  try world.pass()
  #expect(world.frame(11)?.width == 800)
  #expect(world.frame(21)?.minX == 816)
  for _ in 0..<10 {
    try world.pass()
    #expect(world.writes.isEmpty)
  }
}

/// The app puts its window back after every write. It must not be written forever.
@Test func aWindowThatAlwaysReturnsIsLeftAlone() throws {
  let world = pair()
  try world.pass()
  var writes = 0
  for _ in 0..<40 {
    world.apps[one]?.windows[11]?.frame = place(20)
    try world.pass()
    writes += world.writes.count { $0 == 11 }
  }
  #expect(writes <= 12, "\(writes) writes in 20 seconds")
  // The user moves another window, which is put back as always.
  world.apps[two]?.windows[21]?.frame = place(500)
  try world.pass()
  #expect(world.writes == [21] || world.writes == [11, 21])
}

/// macOS limits a window to the height of the display that it leaves (#428).
@Test func aWindowClippedByItsOldDisplayIsAskedAgain() throws {
  let world = World()
  world.open(11, in: one, at: place(20))
  try world.pass()
  let target = world.displays[1].area.insetBy(dx: 8, dy: 8)
  world.displays.removeFirst()
  world.apps[one]?.windows[11]?.maximum.height = 784
  try world.pass()
  #expect(world.frame(11)?.height == 784)
  #expect(world.engine.isSettling(one))
  world.apps[one]?.windows[11]?.maximum.height = .infinity
  try world.pass()
  #expect(world.frame(11) == target)
  #expect(!world.engine.isSettling(one))
}

// MARK: Tabs

@Test func aTabReplacedInOneAppIsSavedBeforeAnotherAppIsWritten() throws {
  let world = pair()
  try world.pass()
  let tile = try #require(world.frame(11))
  world.close(11, in: one)
  world.open(19, in: one, at: tile, home: place(20))
  world.apps[one]?.focused = 19
  world.open(23, in: two, at: place(40))
  var renamed: Bool?
  world.beforeMove = { [unowned world] _, _ in
    renamed = renamed ?? world.record[one].contains { $0.id == 19 }
  }
  try world.pass()
  world.check()
  #expect(renamed == true)
  #expect(world.engine.tracker.slots.first?.lastSeen.id == 19)
  #expect(world.record[one].first { $0.id == 19 }?.frame == place(20))
  try world.stop()
  expectHome(world)
}

@Test func aTabReplacedInADiscardedPassKeepsItsOriginal() throws {
  let world = pair()
  try world.pass()
  let committed = world.engine
  let tile = try #require(world.frame(11))
  world.close(11, in: one)
  world.open(19, in: one, at: tile, home: place(20))
  world.apps[one]?.focused = 19
  world.gap = 20
  // The lease ends before anything is written.
  world.beforeMove = { [unowned world] _, _ in world.lease.revoke() }
  #expect(throws: Superseded.self) { try world.pass() }
  #expect(world.writes.isEmpty == false || world.record[one].contains { $0.id == 19 })
  world.beforeMove = nil
  world.lease = PassLease()
  try world.settle()
  world.check()
  #expect(world.engine.tracker.slots.map(\.id) == committed.tracker.slots.map(\.id))
  try world.stop()
  expectHome(world)
}

// MARK: Focus

@Test func focusCyclesAcrossAppsAndDisplays() throws {
  let world = pair()
  try world.pass()
  var seen: [UInt32] = []
  for _ in 0..<4 {
    try world.pass(reads: [], commands: [.focusNext])
    seen += world.raised
    world.now += .seconds(2)
  }
  #expect(seen == [21, 12, 22, 11])
  try world.pass(reads: [one], commands: [.focusPrevious, .focusPrevious])
  #expect(world.raised == [12])
}

@Test func quickPressesGoOnWhileTheOldWindowIsStillReported() throws {
  let world = pair()
  try world.pass()
  try world.pass(commands: [.focusNext])
  #expect(world.raised == [21])
  world.frontmost = one
  world.apps[one]?.focused = 11
  try world.pass(commands: [.focusNext])
  #expect(world.raised == [12])
  // Later the reported window counts.
  world.frontmost = one
  world.apps[one]?.focused = 11
  world.now += .seconds(2)
  try world.pass(commands: [.focusNext])
  #expect(world.raised == [21])
}

@Test func aClickAfterAFocusShortcutCountsAtOnce() throws {
  let world = pair()
  try world.pass()
  try world.pass(commands: [.focusNext])
  #expect(world.raised == [21])
  world.frontmost = one
  world.apps[one]?.focused = 12
  world.heldAt = world.now + ms(100)
  try world.pass(commands: [.focusNext])
  #expect(world.raised == [22])
}

@Test func focusSkipsAppsThatDoNotAnswer() throws {
  let world = pair()
  try world.pass()
  world.apps[two]?.hangs = true
  let report = try world.pass(commands: [.focusNext])
  #expect(world.raised == [12])
  #expect(report.focused == one)
  // The app that has the keyboard hangs. Its last tile still says where to go on.
  world.apps[two]?.hangs = false
  world.apps[one]?.hangs = true
  world.now += .seconds(2)
  try world.pass(commands: [.focusNext])
  #expect(world.raised == [22])
}

// MARK: Interruptions

private let screen = Display(id: 1, area: CGRect(x: 0, y: 0, width: 1000, height: 800))

/// One pass over the two apps of `Desk`, which numbers every operation.
private func run(_ engine: inout Automatic, _ desk: Desk, gap: CGFloat) throws -> Automatic.Report {
  var report = Automatic.Report()
  try engine.run(
    .init(displays: [screen], settings: LayoutSettings(gap: gap), apps: [mail, notes]),
    journal: desk, lease: desk.lease,
    time: { .zero }, report: &report, open: { process, _ in try desk.connect(process) })
  return report
}

/// `Desk` checks at every write that the original is on disk and that the lease holds.
@Test(arguments: Desk.Fault.allCases)
func everyFailurePointOfATwoAppPassIsRecoverable(_ fault: Desk.Fault) throws {
  for isFirst in [true, false] {
    var point = 0
    while true {
      point += 1
      var finished = true
      for after in [false, true] {
        let desk = Desk()
        var engine = Automatic()
        if !isFirst { _ = try run(&engine, desk, gap: 0) }
        let label: Comment = "\(fault) \(after ? "after" : "before") \(point), first: \(isFirst)"
        let start = desk.point
        desk.strikes = [.init(point: start + point, after: after, fault: fault)]
        _ = try? run(&engine, desk, gap: 20)
        if desk.point >= start + point { finished = false }
        desk.expectRecoverable(label)
        try desk.expectRestartRecovers(label)
      }
      if finished { break }
    }
    #expect(point > 25, "The pass has more operations than that")
  }
}

/// A failure in one app leaves the other one tiled.
@Test func aFailureInOneAppNeverUndoesTheOther() throws {
  for point in 1...60 {
    let desk = Desk()
    var engine = Automatic()
    desk.strikes = [.init(point: point, fault: .once)]
    guard let report = try? run(&engine, desk, gap: 8) else { continue }
    for process in [mail, notes] where report.failures[process] == nil {
      for tile in engine.plan where tile.process == process {
        #expect(desk.frame(tile.window.id) == tile.target, "Point \(point)")
      }
    }
    #expect(report.failures.count <= 1)
  }
}
