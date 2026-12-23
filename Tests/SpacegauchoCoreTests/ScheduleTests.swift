import CoreGraphics
import SpacegauchoCore
import Testing

private typealias Schedule = ObservationSchedule

private let owner = ProcessIdentity(pid: 42, launchedAt: 1000)
private let failure = Schedule.Outcome(failed: [owner])

private func done(wrote: Bool = false, settling: Bool = false) -> Schedule.Outcome {
  .init(read: [owner], settling: settling ? [owner] : [], wrote: wrote)
}

/// A schedule for one app.
private func start() -> Schedule {
  var schedule = Schedule(at: .zero)
  schedule.manage([owner])
  return schedule
}

private func begin(_ schedule: inout Schedule, at time: Duration) throws -> Schedule.Pass {
  let pass = schedule.begin(at: time)
  return try #require(pass)
}

/// Run one pass at its deadline and return when it started.
@discardableResult
private func pass(
  _ schedule: inout Schedule, wrote: Bool = false, settling: Bool = false, taking: Duration = .zero
) throws -> Duration {
  let start = try #require(schedule.deadline)
  let pass = try begin(&schedule, at: start)
  #expect(schedule.deadline == nil)
  #expect(schedule.begin(at: start + ms(9999)) == nil)
  let outcome = done(wrote: wrote, settling: settling)
  #expect(schedule.finish(pass, outcome, at: start + taking) == .commit)
  return start
}

/// A schedule after its first pass at zero, with notifications working and nothing pending.
private func idle() throws -> Schedule {
  var schedule = start()
  schedule.receive(.notifications(owner, true), at: .zero)
  #expect(try pass(&schedule) == .zero)
  return schedule
}

@Test func pollingFallsBackDeliberately() throws {
  var schedule = start()
  // Notifications count as missing until they are known to work.
  try pass(&schedule)
  #expect(schedule.deadline == ms(400))
  schedule.receive(.notifications(owner, true), at: ms(100))
  // The first read may have come before the subscription.
  #expect(schedule.deadline == ms(200))
  try pass(&schedule)
  #expect(schedule.deadline == ms(2200))
  schedule.receive(.notifications(owner, false), at: ms(300))
  #expect(schedule.deadline == ms(600))
  schedule = try idle()
  schedule.receive(.changed, at: ms(1000))
  try pass(&schedule, settling: true)
  #expect(schedule.deadline == ms(1450))
}

@Test func burstsCoalesceWithinABoundedDelay() throws {
  var schedule = try idle()
  schedule.receive(.changed, at: ms(1000))
  #expect(schedule.deadline == ms(1050))
  schedule.receive(.changed, at: ms(1040))
  #expect(schedule.deadline == ms(1090))
  try pass(&schedule)
  #expect(schedule.deadline == ms(3090))

  // An event every 10 ms for ten seconds never lets the burst pause.
  schedule = try idle()
  var starts: [Duration] = []
  var waiting: Duration?
  var longest = Duration.zero
  for time in stride(from: 1000, to: 11000, by: 10) {
    if let due = schedule.deadline, due <= ms(time) {
      if let first = waiting { longest = max(longest, due - first) }
      waiting = nil
      starts.append(try pass(&schedule))
    }
    schedule.receive(.changed, at: ms(time))
    waiting = waiting ?? ms(time)
  }
  #expect(starts.count >= 40 && starts.count <= 51)
  #expect(longest <= ms(200))
}

@Test func ownWritesCauseOneConfirmingPass() throws {
  var schedule = try idle()
  schedule.receive(.changed, at: ms(1000))
  let start = try #require(schedule.deadline)
  let writing = try begin(&schedule, at: start)
  // Echoes arrive both before and after the pass returns.
  schedule.receive(.changed, at: start + ms(5))
  #expect(schedule.isCurrent(writing))
  _ = schedule.finish(writing, done(wrote: true, settling: false), at: start + ms(20))
  schedule.receive(.changed, at: start + ms(30))
  #expect(schedule.deadline == start + ms(420))
  try pass(&schedule)
  #expect(schedule.deadline == start + ms(2420))
}

@Test func commandsSkipTheRestButNotTheRetryDelay() throws {
  var schedule = try idle()
  schedule.receive(.changed, at: ms(1000))
  try pass(&schedule, wrote: true)
  schedule.receive(.command, at: ms(1060))
  #expect(try #require(schedule.deadline) <= ms(1060))
  let failed = try begin(&schedule, at: ms(1060))
  #expect(schedule.finish(failed, failure, at: ms(1100)) == .commit)
  #expect(schedule.failures(of: owner) == 1)
  schedule.receive(.command, at: ms(1110))
  // The pass can serve other apps, but it leaves this one alone.
  let other = try begin(&schedule, at: ms(1110))
  #expect(other.reads.isEmpty && other.resting == [owner])
  #expect(schedule.finish(other, .init(), at: ms(1110)) == .commit)
  #expect(schedule.deadline == ms(1500))
}

@Test func eventsCannotBringARetryForward() throws {
  var schedule = try idle()
  schedule.receive(.changed, at: ms(1000))
  var failures: [Int] = []
  var starts: [Duration] = []
  func fail() throws {
    let start = try #require(schedule.deadline)
    let pass = try begin(&schedule, at: start)
    #expect(schedule.finish(pass, failure, at: start) == .commit)
    failures.append(schedule.failures(of: owner))
    starts.append(start)
    for offset in 1...30 { schedule.receive(.changed, at: start + ms(offset * 10)) }
  }
  for _ in 0..<3 { try fail() }
  try pass(&schedule)
  // A complete read starts the count again.
  schedule.receive(.changed, at: ms(5000))
  for _ in 0..<4 { try fail() }
  #expect(failures == [1, 2, 3, 1, 2, 3, 4])
  #expect(starts[2] - starts[0] == ms(400 + 800))
  #expect(starts[6] - starts[3] == ms(400 + 800 + 1600))
}

@Test func displayChangesAndSleepDiscardTheRunningPass() throws {
  for event in [ObservationEvent.displays, .sleep, .wake] {
    var schedule = try idle()
    schedule.receive(.changed, at: ms(1000))
    let old = try begin(&schedule, at: ms(1050))
    #expect(schedule.isCurrent(old))
    schedule.receive(event, at: ms(1060))
    #expect(!schedule.isCurrent(old))
    if event == .sleep { schedule.receive(.wake, at: ms(1070)) }
    #expect(schedule.deadline == nil)
    // Even a complete result no longer counts, and a failed one uses no attempt.
    #expect(
      schedule.finish(old, done(wrote: true, settling: false), at: ms(1080)) == .discard)
    let start = try #require(schedule.deadline)
    #expect(start == ms(event == .sleep ? 1570 : 1560))
    let next = try begin(&schedule, at: start)
    #expect(next != old)
    #expect(!schedule.isCurrent(old))
    #expect(schedule.isCurrent(next))
    schedule.receive(.displays, at: start)
    #expect(schedule.finish(next, failure, at: start) == .discard)
    let last = try #require(schedule.deadline)
    let retry = try begin(&schedule, at: last)
    #expect(schedule.finish(retry, failure, at: last) == .commit)
    #expect(schedule.failures(of: owner) == 1)
  }
}

@Test func displaysSettleBeforeAnyPassWithinALimit() throws {
  var schedule = try idle()
  for time in stride(from: 1000, through: 2900, by: 100) {
    schedule.receive(.displays, at: ms(time))
    schedule.receive(.command, at: ms(time))
    schedule.receive(.changed, at: ms(time))
    #expect(schedule.deadline == min(ms(time + 500), ms(3000)))
  }
}

@Test func sleepSuspendsUntilWakeAndRestartsTheAttempts() throws {
  var schedule = try idle()
  schedule.receive(.changed, at: ms(1000))
  let failed = try begin(&schedule, at: ms(1050))
  #expect(schedule.finish(failed, failure, at: ms(1050)) == .commit)
  #expect(schedule.failures(of: owner) == 1)
  schedule.receive(.sleep, at: ms(1100))
  for event in [ObservationEvent.changed, .command, .displays, .notifications(owner, true)] {
    schedule.receive(event, at: ms(2000))
    #expect(schedule.deadline == nil)
    #expect(schedule.begin(at: ms(60000)) == nil)
  }
  schedule.receive(.wake, at: ms(60000))
  #expect(schedule.deadline == ms(60500))
  let next = try begin(&schedule, at: ms(60500))
  #expect(schedule.finish(next, failure, at: ms(60500)) == .commit)
  #expect(schedule.failures(of: owner) == 1)
}

@Test func lockStopsPassesIndependentlyOfSleep() throws {
  var schedule = try idle()
  schedule.receive(.changed, at: ms(1000))
  let old = try begin(&schedule, at: ms(1050))
  schedule.receive(.locked, at: ms(1060))
  #expect(!schedule.isCurrent(old))
  #expect(schedule.finish(old, done(wrote: false, settling: true), at: ms(1070)) == .discard)
  // Due only to check again. Nothing may start.
  #expect(schedule.deadline == ms(1070))
  #expect(schedule.begin(at: ms(60000)) == nil)
  schedule.hold(at: ms(1070))
  #expect(schedule.deadline == ms(3070))
  schedule.receive(.command, at: ms(1100))
  schedule.receive(.locked, at: ms(3000))
  #expect(schedule.deadline == ms(3070))

  // Waking does not unlock, and unlocking does not wake.
  schedule.receive(.sleep, at: ms(4000))
  #expect(schedule.deadline == nil)
  schedule.receive(.wake, at: ms(5000))
  #expect(schedule.locked)
  #expect(schedule.begin(at: ms(9000)) == nil)
  schedule.receive(.sleep, at: ms(9000))
  schedule.receive(.unlocked, at: ms(9100))
  #expect(schedule.deadline == nil)
  schedule.receive(.wake, at: ms(9200))
  #expect(schedule.deadline == ms(9700))
  try pass(&schedule)
  // A repeated notification changes nothing.
  let next = schedule.deadline
  schedule.receive(.unlocked, at: ms(9800))
  #expect(schedule.deadline == next)
}

@Test func holdKeepsWhatWasRequested() throws {
  var schedule = try idle()
  schedule.receive(.command, at: ms(1000))
  schedule.hold(at: ms(1000))
  schedule.receive(.changed, at: ms(1010))
  #expect(schedule.deadline == ms(1100))
}

private let area = Display(id: 1, area: CGRect(x: 0, y: 0, width: 1000, height: 800))
private let home = [1, 2].map {
  WindowSample(id: $0, frame: CGRect(x: 0, y: 0, width: 500, height: 800))
}

/// Replays a burst of events through the schedule and tracker. Reads take 30 ms.
private func missing(
  until limit: Int, returning: WindowSample? = nil, at due: Int = .max
) throws -> (tracker: WindowTracker, removed: Duration?, passes: Int) {
  var schedule = try idle()
  var tracker = WindowTracker()
  _ = try tracker.observe(
    cycle: 1,
    applications: [(owner, .complete(windows: home, focused: 1, allowsTabReplacement: true))],
    during: .zero ... .zero)
  var passes = 0
  for time in stride(from: 1000, to: limit, by: 10) {
    schedule.receive(.changed, at: ms(time))
    if time % 50 == 0 { schedule.receive(.command, at: ms(time)) }
    guard let pass = schedule.begin(at: ms(time)) else { continue }
    passes += 1
    let windows = [home[1]] + (time >= due ? [returning].compactMap { $0 } : [])
    let changes = try tracker.observe(
      cycle: tracker.revision + 1,
      applications: [
        (
          owner, .complete(windows: windows, focused: returning?.id, allowsTabReplacement: true)
        )
      ], during: ms(time)...ms(time + 30))
    let settling = tracker.slots.contains { $0.binding == nil }
    _ = schedule.finish(pass, done(wrote: false, settling: settling), at: ms(time + 30))
    if changes.contains(.removed(slot: 1)) { return (tracker, ms(time), passes) }
  }
  return (tracker, nil, passes)
}

@Test func eventBurstsNeitherShortenNorStarveTheSettlePeriod() throws {
  let gone = try missing(until: 10000)
  let removed = try #require(gone.removed)
  // The first miss ends at 1030 ms. Three more must each start 400 ms after the last one ended.
  #expect(removed >= ms(1030 + 3 * 400))
  #expect(removed <= ms(1030 + 3 * 600))
  // Far more reads than misses, or the replay proves nothing.
  #expect(gone.passes > 12)

  // A native tab that shows up late in the period still inherits its slot.
  let tab = WindowSample(id: 9, frame: home[0].frame)
  let replaced = try missing(until: 3000, returning: tab, at: 2100)
  #expect(replaced.removed == nil)
  #expect(replaced.tracker.slots.map(\.id) == [1, 2])
  #expect(replaced.tracker.slots.first?.binding?.id == 9)
}

@Test func slowReadsDoNotCountTowardTheSettlePeriod() throws {
  var tracker = WindowTracker()
  func read(_ windows: [WindowSample], _ start: Int, _ end: Int) throws -> [Change] {
    try tracker.observe(
      cycle: tracker.revision + 1,
      applications: [
        (owner, .complete(windows: windows, focused: nil, allowsTabReplacement: true))
      ],
      during: ms(start)...ms(end))
  }
  _ = try read(home, 0, 0)
  // Reads that begin within 400 ms of the last counted one are the same miss, however long they run.
  for start in stride(from: 100, to: 500, by: 100) {
    #expect(try read([home[1]], start, start + 5000).isEmpty)
  }
  #expect(try read([home[1]], 5499, 5500).isEmpty)
  #expect(try read([home[1]], 5500, 5500).isEmpty)
  #expect(try read([home[1]], 5900, 5900).isEmpty)
  #expect(try read([home[1]], 6299, 6299).isEmpty)
  #expect(try read([home[1]], 6300, 6300) == [.removed(slot: 1)])
}

@Test func wakeRestartsTheSettlePeriod() throws {
  var tracker = WindowTracker()
  func read(_ windows: [WindowSample], _ time: Int) throws -> [Change] {
    try tracker.observe(
      cycle: tracker.revision + 1,
      applications: [
        (owner, .complete(windows: windows, focused: nil, allowsTabReplacement: true))
      ],
      during: ms(time)...ms(time))
  }
  _ = try read(home, 0)
  for time in [400, 800, 1200] { #expect(try read([home[1]], time).isEmpty) }
  tracker.restartSettling(at: ms(2000))
  #expect(tracker.slots[0].binding == nil)
  for time in [2500, 2900] { #expect(try read([home[1]], time).isEmpty) }
  #expect(try read([home[1]], 3300) == [.removed(slot: 1)])
  // A slot that is present is unaffected.
  #expect(tracker.slots.map { $0.binding?.id } == [2])
}

@Test func leaseStopsWritesAndRemembersThem() throws {
  let fake = Fake()
  let lease = PassLease()
  let backend = LeasedBackend(fake, lease: lease)
  let target = CGRect(x: 0, y: 0, width: 300, height: 300)
  _ = try backend.frame(1)
  #expect(backend.moves == 0)
  fake.failMove = 2
  // A move that fails may still have changed the window.
  #expect(throws: Failure.failed) { try backend.move(2, to: target, within: nil) }
  #expect(backend.moves == 1)
  lease.revoke()
  #expect(throws: Superseded.self) { try backend.move(1, to: target, within: nil) }
  #expect(fake.moved == [2])
  let stale = LeasedBackend(fake, lease: lease)
  #expect(throws: Superseded.self) { try stale.move(1, to: target, within: nil) }
  #expect(stale.moves == 0)
}

// MARK: Many apps

/// Notifications work for all of them, and all were read at zero.
private func many(_ count: Int) throws -> (Schedule, [ProcessIdentity]) {
  let apps = (1...count).map { app($0) }
  var schedule = Schedule(at: .zero)
  schedule.manage(apps)
  for app in apps { schedule.receive(.notifications(app, true), at: .zero) }
  let first = try begin(&schedule, at: .zero)
  #expect(first.reads == Set(apps))
  #expect(schedule.finish(first, .init(read: first.reads), at: .zero) == .commit)
  return (schedule, apps)
}

@Test func anEventReadsOnlyItsApp() throws {
  var (schedule, apps) = try many(10)
  schedule.receive(.app(apps[3]), at: ms(1000))
  schedule.receive(.app(app(99)), at: ms(1000))
  #expect(schedule.deadline == ms(1050))
  let pass = try begin(&schedule, at: ms(1050))
  #expect(pass.reads == [apps[3]])
  #expect(schedule.finish(pass, .init(read: pass.reads), at: ms(1050)) == .commit)
  // A command also reads the app that it refers to.
  schedule.receive(.command, at: ms(1100))
  #expect(schedule.begin(at: ms(1100), frontmost: apps[5])?.reads == [apps[5]])
}

@Test func fortyIdleAppsCostAFewReadsAndAreAllPolled() throws {
  var (schedule, apps) = try many(40)
  var reads: [ProcessIdentity: [Duration]] = [:]
  var passes = 0
  while let due = schedule.deadline, due < .seconds(100) {
    let pass = try begin(&schedule, at: due)
    #expect(pass.reads.count <= Schedule.pollLimit)
    for app in pass.reads { reads[app, default: []].append(due) }
    #expect(schedule.finish(pass, .init(read: pass.reads), at: due) == .commit)
    passes += 1
  }
  #expect(reads.values.reduce(0) { $0 + $1.count } <= 400, "Four reads a second")
  #expect(passes <= 60)
  for app in apps {
    let times = [.zero] + (reads[app] ?? []) + [.seconds(100)]
    let longest = zip(times, times.dropFirst()).map { $1 - $0 }.max()
    #expect(try #require(longest) <= .seconds(12))
  }
}

@Test func aFailingAppDoesNotDelayTheOthers() throws {
  var (schedule, apps) = try many(3)
  var others = 0
  for time in stride(from: 1000, to: 21000, by: 10) {
    if time % 100 == 0 { for app in apps { schedule.receive(.app(app), at: ms(time)) } }
    guard let pass = schedule.begin(at: ms(time)) else { continue }
    if pass.reads.contains(apps[1]) { others += 1 }
    let outcome = Schedule.Outcome(
      read: pass.reads.subtracting([apps[0]]), failed: pass.reads.intersection([apps[0]]))
    #expect(schedule.finish(pass, outcome, at: ms(time)) == .commit)
  }
  #expect(others > 60)
  #expect(schedule.failures(of: apps[0]) == 6)
}

@Test func missingNotificationsOfOneAppPollOnlyThatApp() throws {
  var (schedule, apps) = try many(4)
  schedule.receive(.notifications(apps[0], false), at: .zero)
  #expect(schedule.deadline == ms(400))
  let pass = try begin(&schedule, at: ms(400))
  #expect(pass.reads == [apps[0]])
}

@Test func aNewAppIsReadAtOnceAndAGoneOneNever() throws {
  var (schedule, apps) = try many(2)
  schedule.receive(.apps, at: ms(1000))
  #expect(schedule.deadline == ms(1050))
  schedule.manage([apps[0], app(7)])
  let pass = try begin(&schedule, at: ms(1050))
  #expect(pass.reads == [app(7)])
  schedule.receive(.app(apps[1]), at: ms(1060))
  _ = schedule.finish(pass, .init(read: pass.reads), at: ms(1070))
  schedule.receive(.notifications(app(7), true), at: ms(1070))
  #expect(schedule.begin(at: ms(1270))?.reads == [app(7)])
}

@Test func aDiscardedPassReadsItsAppsAgain() throws {
  var (schedule, apps) = try many(5)
  schedule.receive(.app(apps[2]), at: ms(1000))
  let pass = try begin(&schedule, at: ms(1050))
  schedule.receive(.sleep, at: ms(1060))
  #expect(schedule.finish(pass, nil, at: ms(1070)) == .discard)
  schedule.receive(.wake, at: ms(2000))
  #expect(schedule.begin(at: ms(2500))?.reads == Set(apps))
}

/// The event that a pass was for is used up when it starts, so a pass without a result owes it.
@Test func aPassWithoutAResultOwesItsReads() throws {
  var (schedule, apps) = try many(5)
  schedule.receive(.app(apps[2]), at: ms(1000))
  let pass = try begin(&schedule, at: ms(1050))
  #expect(schedule.finish(pass, nil, at: ms(1070)) == .discard)
  let next = try #require(schedule.deadline)
  #expect(next <= ms(1300))
  #expect(try begin(&schedule, at: next).reads == [apps[2]])
}
