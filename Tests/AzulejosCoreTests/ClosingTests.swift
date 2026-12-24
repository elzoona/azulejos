import CoreGraphics
import Testing

@testable import AzulejosCore

// How soon the tile of a closed window goes. A read takes no time here.

private let key = app(1)
private func sample(_ id: UInt32) -> WindowSample {
  WindowSample(id: id, frame: CGRect(x: Int(id) * 100, y: 0, width: 90, height: 90))
}

private struct Reads {
  var tracker = WindowTracker()
  var cycle: UInt64 = 0

  init() throws { _ = try read([1, 2], at: 0) }

  /// `shown` and `hidden` are what the window server has.
  mutating func read(
    _ listed: [UInt32], shown: [UInt32]? = nil, hidden: [UInt32: CGRect] = [:],
    knows: Bool = true, at time: Int
  ) throws -> [Change] {
    cycle += 1
    var surfaces = hidden.mapValues { Surface(frame: $0, isOnScreen: false) }
    for id in shown ?? listed {
      surfaces[id] = Surface(frame: sample(id).frame, isOnScreen: true)
    }
    return try tracker.observe(
      cycle: cycle,
      applications: [
        (
          key,
          .complete(
            windows: listed.map(sample), existing: Set(surfaces.keys), focused: listed.first,
            allowsTabReplacement: true, surfaces: knows ? surfaces : nil)
        )
      ], during: ms(time)...ms(time))
  }
}

@Test func aClosedWindowNeedsASecondLook() throws {
  var reads = try Reads()
  #expect(try reads.read([2], at: 1000).isEmpty)
  #expect(reads.tracker.isClosing(key) && reads.tracker.isSettling(key))
  #expect(try reads.read([2], at: 1074).isEmpty)
  #expect(try reads.read([2], at: 1075) == [.removed(slot: 1)])
  #expect(!reads.tracker.isClosing(key) && !reads.tracker.isSettling(key))
}

/// As apps do that keep their closed windows.
@Test func aClosedWindowThatItsAppKeepsGoesAsSoon() throws {
  var reads = try Reads()
  let hidden = [1: sample(1).frame] as [UInt32: CGRect]
  #expect(try reads.read([2], hidden: hidden, at: 1000).isEmpty)
  #expect(try reads.read([2], hidden: hidden, at: 1075) == [.removed(slot: 1)])
}

/// The list of an app can be incomplete for a moment (Electron).
@Test func aWindowThatIsStillShownSettlesSlowly() throws {
  var reads = try Reads()
  for (index, time) in [1000, 1400, 1800].enumerated() {
    #expect(try reads.read([2], shown: [1, 2], at: time).isEmpty)
    #expect(reads.tracker.isClosing(key) == (index == 0))
  }
  #expect(try reads.read([2], shown: [1, 2], at: 2200) == [.removed(slot: 1)])
}

@Test func aWindowThatFadesOutGoesOnceItIsGone() throws {
  var reads = try Reads()
  #expect(try reads.read([2], shown: [1, 2], at: 1000).isEmpty)
  #expect(try reads.read([2], shown: [1, 2], at: 1100).isEmpty)
  #expect(try reads.read([2], at: 1200).isEmpty)
  #expect(try reads.read([2], shown: [1, 2], at: 1250).isEmpty)
  #expect(try reads.read([2], at: 1300).isEmpty)
  #expect(try reads.read([2], at: 1375) == [.removed(slot: 1)])
}

@Test func aWindowThatReturnsKeepsItsSlot() throws {
  var reads = try Reads()
  #expect(try reads.read([2], at: 1000).isEmpty)
  #expect(try reads.read([1, 2], at: 1050).isEmpty)
  #expect(try reads.read([2], at: 1100).isEmpty)
  #expect(reads.tracker.slots.map(\.id) == [1, 2])
}

/// The tab that leaves can go before the next one comes.
@Test func aTabInTheBackgroundGetsTimeToComeForward() throws {
  let place = sample(1).frame
  var reads = try Reads()
  _ = try reads.read([2], hidden: [9: place], at: 1000)
  #expect(try reads.read([2], hidden: [9: place], at: 1290).isEmpty)
  var tab = reads
  tab.cycle += 1
  let changes = try tab.tracker.observe(
    cycle: tab.cycle,
    applications: [
      (
        key,
        .complete(
          windows: [WindowSample(id: 9, frame: place), sample(2)], focused: 9,
          allowsTabReplacement: true, surfaces: [:])
      )
    ], during: ms(1295)...ms(1295))
  #expect(changes == [.replaced(slot: 1, previous: 1, current: 9)])
  // If none comes the window has closed.
  #expect(try reads.read([2], hidden: [9: place], at: 1300) == [.removed(slot: 1)])
}

@Test func aHiddenWindowElsewhereIsNoTab() throws {
  var reads = try Reads()
  _ = try reads.read([2], hidden: [9: sample(5).frame], at: 1000)
  #expect(try reads.read([2], hidden: [9: sample(5).frame], at: 1075) == [.removed(slot: 1)])
}

@Test func withoutTheWindowServerItSettlesSlowly() throws {
  var reads = try Reads()
  for time in [1000, 1400, 1800] {
    #expect(try reads.read([2], knows: false, at: time).isEmpty)
    #expect(!reads.tracker.isClosing(key))
  }
  #expect(try reads.read([2], knows: false, at: 2200) == [.removed(slot: 1)])
}

@Test func afterAWakeAClosedWindowNeedsTwoNewLooks() throws {
  var reads = try Reads()
  _ = try reads.read([2], at: 1000)
  reads.tracker.restartSettling(at: ms(5000))
  #expect(try reads.read([2], at: 5100).isEmpty)
  #expect(try reads.read([2], at: 5175) == [.removed(slot: 1)])
}

/// The neighbor fills the space in the pass that confirms it.
@Test func theNeighborFillsTheSpaceAtOnce() throws {
  let world = World()
  world.open(11, in: key, at: CGRect(x: 20, y: 60, width: 400, height: 300))
  world.open(12, in: key, at: CGRect(x: 40, y: 60, width: 400, height: 300))
  try world.settle()
  world.close(12, in: key)
  try world.pass()
  #expect(world.writes.isEmpty && world.engine.isClosing(key))
  try world.pass()
  #expect(world.writes == [11])
  #expect(world.frame(11) == world.displays[0].area.insetBy(dx: 8, dy: 8))
}

@Test func aClosedWindowIsLookedAtAgainVerySoon() throws {
  var schedule = ObservationSchedule(at: .zero)
  schedule.manage([key])
  schedule.receive(.notifications(key, true), at: .zero)
  let begun = schedule.begin(at: ms(100))
  let pass = try #require(begun)
  _ = schedule.finish(
    pass, .init(read: [key], settling: [key], closing: [key]), at: ms(110))
  #expect(schedule.deadline == ms(110) + WindowTracker.closeSpacing)
}
