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

// MARK: From the click to the last write

/// Two apps side by side on a display with Dwindle, and the timing of the real schedule. Reads and
/// writes take no time, so every wait is one that we chose.
private final class Refill {
  let (terminal, neighbor) = (app(1), app(2))
  let world = World()
  var schedule: ObservationSchedule
  private var changes: [(at: Duration, change: () -> Void)] = []
  private(set) var passes = 0

  /// `others` more apps are open on the other display, and the first one can have a window there.
  init(others: Int = 5, hasMore: Bool = false) throws {
    world.layout = .dwindle
    world.displays = [
      Display(
        id: 1, area: CGRect(x: 0, y: 0, width: 1200, height: 800), space: 10, desktops: [10, 11]),
      Display(
        id: 2, area: CGRect(x: 1200, y: 0, width: 1000, height: 900), space: 20, desktops: [20]),
    ]
    func place(_ x: CGFloat) -> CGRect { CGRect(x: x, y: 60, width: 400, height: 300) }
    world.open(11, in: terminal, at: place(20))
    world.open(21, in: neighbor, at: place(500))
    if hasMore { world.open(12, in: terminal, at: place(1300)) }
    for index in 0..<others {
      world.open(UInt32(100 + index), in: app(10 + index), at: place(1300 + CGFloat(index) * 10))
    }
    world.focus(11, in: terminal)
    try world.settle()
    schedule = ObservationSchedule(at: world.now)
    schedule.manage(world.all)
    for process in world.all { schedule.receive(.notifications(process, true), at: world.now) }
    try run(for: ms(10_100))
    passes = 0
  }

  func after(_ delay: Int, _ change: @escaping (World) -> Void) {
    changes.append((world.now + ms(delay), { [world] in change(world) }))
    changes.sort { $0.at < $1.at }
  }

  func notify(after delay: Int = 0) {
    let time = world.now + ms(delay)
    after(delay) { [self] _ in schedule.receive(.app(terminal), at: time) }
  }

  /// Its window leaves Accessibility at once, then the screen and its Space, and last the window
  /// server. Nil if the app keeps it.
  func close(faded: Int, destroyed: Int?) {
    after(0) { [terminal] in $0.apps[terminal]?.windows[11]?.listed = false }
    after(faded) { [terminal] in
      $0.apps[terminal]?.windows[11]?.onScreen = false
      $0.apps[terminal]?.windows[11]?.space = nil
    }
    if let destroyed { after(destroyed) { [terminal] in $0.close(11, in: terminal) } }
  }

  /// Its window closes at once, and its process ends later. It does not answer meanwhile if it `hangs`.
  func quit(exits: Int, hangs: Bool) {
    close(faded: 0, destroyed: nil)
    after(0) { [terminal] in $0.apps[terminal]?.hangs = hangs }
    after(exits) { [self] world in
      world.apps[terminal] = nil
      world.frontmost = neighbor
      schedule.receive(.apps, at: world.now)
    }
  }

  /// What `ObservationLoop` does, until `done` or the time is over.
  func run(for limit: Duration, until done: () -> Bool = { false }) throws {
    let end = world.now + limit
    while !done() {
      let due = try #require(schedule.deadline)
      if let next = changes.first, next.at <= max(due, world.now), next.at <= end {
        changes.removeFirst()
        world.now = max(world.now, next.at)
        next.change()
        continue
      }
      guard due <= end else { break }
      let now = max(due, world.now)
      guard let pass = schedule.begin(at: now) else { continue }
      // A pass of the world adds this.
      world.now = now - ms(500)
      let exited = world.engine.members.subtracting(world.all)
      schedule.manage(world.all)
      let report = try world.pass(
        reads: pass.reads.intersection(world.all), resting: pass.resting, exited: exited)
      let engine = world.engine
      _ = schedule.finish(
        pass,
        .init(
          read: report.read, failed: Set(report.failures.keys),
          settling: engine.members.filter { engine.isSettling($0) },
          closing: engine.members.filter { engine.isClosing($0) }, wrote: !report.wrote.isEmpty),
        at: world.now)
      passes += 1
    }
    if !done() { world.now = end }
  }

  /// How long until the neighbor has the whole display, or nil if that takes over 30 s.
  func measure() throws -> Duration? {
    let start = world.now
    let whole = world.displays[0].area.insetBy(dx: 8, dy: 8)
    func isDone() -> Bool { world.frame(21) == whole }
    try #require(!isDone())
    try run(for: ms(30_000), until: isDone)
    return isDone() ? world.now - start : nil
  }
}

private struct Close: Sendable {
  /// Its app has another window, on the other display.
  let hasMore: Bool
  /// When it leaves the screen, and when the window server forgets it.
  let faded: Int
  let destroyed: Int?
  /// The waits from the close to the last write, in milliseconds.
  let waits: [Int]

  init(hasMore: Bool = false, faded: Int, destroyed: Int?, waits: Int...) {
    (self.hasMore, self.faded, self.destroyed) = (hasMore, faded, destroyed)
    self.waits = waits
  }

  static let all = [
    // The end of the burst of events, then the second look.
    Close(hasMore: true, faded: 0, destroyed: 0, waits: 50, 75),
    Close(hasMore: true, faded: 0, destroyed: nil, waits: 50, 75),
    // It is off screen at the third look.
    Close(hasMore: true, faded: 200, destroyed: nil, waits: 50, 75, 75, 75),
    Close(faded: 0, destroyed: 0, waits: 50, 75),
    Close(faded: 200, destroyed: 200, waits: 50, 75, 75, 75),
    // The last window of an app, which still exists.
    Close(faded: 0, destroyed: 3000, waits: 50, 300),
    Close(faded: 0, destroyed: nil, waits: 50, 300),
    Close(faded: 200, destroyed: 3000, waits: 50, 75, 75, 300),
    Close(faded: 200, destroyed: nil, waits: 50, 75, 75, 300),
  ]
}

@Test(arguments: Close.all)
private func theNeighborFillsTheSpaceSoonAfterTheClose(_ close: Close) throws {
  // The polls get slower with more apps, and none may be needed.
  for others in [5, 18] {
    let refill = try Refill(others: others, hasMore: close.hasMore)
    refill.close(faded: close.faded, destroyed: close.destroyed)
    refill.notify()
    let taken = try #require(try refill.measure())
    // The rest after the poll just before the click can still run.
    let least = ms(close.waits.reduce(0, +))
    #expect(taken >= least && taken <= least + ObservationSchedule.rest, "\(taken)")
  }
}

/// The notification that the app is gone starts a pass, however its last read went.
@Test(arguments: [0, 40, 300, 1500, 4000], [false, true])
func theNeighborFillsTheSpaceSoonAfterTheAppQuits(exits: Int, hangs: Bool) throws {
  for others in [5, 18] {
    let refill = try Refill(others: others)
    refill.quit(exits: exits, hangs: hangs)
    refill.notify()
    let taken = try #require(try refill.measure())
    // A pass that wrote is followed by a longer rest.
    #expect(taken <= ms(exits + 50) + ObservationSchedule.rest * 2, "\(taken)")
  }
}

/// Only a poll finds it then. With many apps that takes up to 5 s.
@Test(arguments: [(5, 2000), (18, 5000)])
func aCloseWithoutANotificationWaitsForThePoll(others: Int, poll: Int) throws {
  let refill = try Refill(others: others, hasMore: true)
  refill.close(faded: 0, destroyed: 0)
  let taken = try #require(try refill.measure())
  #expect(taken > ms(1000) && taken <= ms(poll + 75))
}

/// The neighbor is asked again 400 ms after a failure, then after twice as long each time.
@Test func aNeighborThatIsBusyFillsTheSpaceAtItsNextRetry() throws {
  let refill = try Refill(hasMore: true)
  refill.close(faded: 0, destroyed: 0)
  refill.notify()
  refill.after(0) { $0.apps[app(2)]?.hangs = true }
  refill.after(1000) { $0.apps[app(2)]?.hangs = false }
  #expect(try refill.measure() == ms(175 + 400 + 800))
}

/// The only window of an app and what the window server says of it once nothing is listed.
private struct Last {
  let frame = sample(1).frame
  var tracker = WindowTracker()
  var cycle: UInt64 = 0

  init() throws { _ = try read([WindowSample(id: 1, frame: frame)], on: [:], at: 0) }

  mutating func read(
    _ windows: [WindowSample] = [], excluded: [UInt32: Exclusion] = [:],
    on surfaces: [UInt32: Surface], at time: Int
  ) throws -> [Change] {
    cycle += 1
    let evidence = Evidence.complete(
      windows: windows, excluded: excluded, existing: Set(surfaces.keys),
      focused: windows.first?.id, allowsTabReplacement: true, surfaces: surfaces)
    return try tracker.observe(
      cycle: cycle, applications: [(key, evidence)], during: ms(time)...ms(time))
  }
  func surface(isOnScreen: Bool = false, isOnNoSpace: Bool = false) -> Surface {
    Surface(frame: frame, isOnScreen: isOnScreen, isOnNoSpace: isOnNoSpace)
  }
}

/// It can be on a Space that macOS does not name, as while a display comes back. It is looked at
/// closely for a second, and then only polled.
@Test(arguments: [false, true])
func theLastWindowStaysWhileItMayBeElsewhere(isOnScreen: Bool) throws {
  var last = try Last()
  for time in stride(from: 1000, through: 9000, by: 100) {
    #expect(try last.read(on: [1: last.surface(isOnScreen: isOnScreen)], at: time).isEmpty)
    #expect(last.tracker.isClosing(key) == (time < 2000), "\(time)")
    #expect(last.tracker.isSettling(key) == (time < 2000), "\(time)")
  }
  #expect(try last.read([WindowSample(id: 1, frame: last.frame)], on: [:], at: 9100).isEmpty)
  #expect(last.tracker.slots.map(\.id) == [1])
}

/// With no other window listed, a tab that may take its place gets four looks 400 ms apart.
@Test func theNextTabOfTheLastWindowGetsMoreTime() throws {
  var last = try Last()
  let gone = last.surface(isOnNoSpace: true)
  for time in stride(from: 1000, to: 2200, by: 100) {
    #expect(try last.read(on: [1: gone, 9: gone], at: time).isEmpty)
  }
  var tab = last
  let next = WindowSample(id: 9, frame: last.frame)
  #expect(
    try tab.read([next], on: [1: gone, 9: tab.surface(isOnScreen: true)], at: 2150)
      == [.replaced(slot: 1, previous: 1, current: 9)])
  #expect(try last.read(on: [1: gone, 9: gone], at: 2200) == [.removed(slot: 1)])
}

/// The next tab is there but cannot be tiled yet.
@Test func theLastWindowStaysWhileItsNextTabIsNotReady() throws {
  var last = try Last()
  let gone = last.surface(isOnNoSpace: true)
  for time in stride(from: 1000, through: 5000, by: 400) {
    let surfaces = [1: gone, 9: last.surface(isOnScreen: true)] as [UInt32: Surface]
    #expect(try last.read(excluded: [9: .fixed], on: surfaces, at: time).isEmpty)
  }
  let next = WindowSample(id: 9, frame: last.frame)
  #expect(
    try last.read([next], on: [1: gone, 9: last.surface(isOnScreen: true)], at: 5100)
      == [.replaced(slot: 1, previous: 1, current: 9)])
}

@Test func aMinimizedWindowIsNotTakenForAClosedOne() throws {
  var last = try Last()
  let gone = last.surface(isOnNoSpace: true)
  _ = try last.read(excluded: [1: .minimized], on: [1: gone], at: 1000)
  for time in stride(from: 1400, through: 5000, by: 400) {
    #expect(try last.read(on: [1: gone], at: time).isEmpty)
    #expect(!last.tracker.isSettling(key))
  }
}
