import AzulejosCore
import CoreGraphics
import Foundation
import Testing

@testable import Azulejos

private let key = ProcessIdentity(pid: 73, launchedAt: 99)
private let area = Display(id: 2, area: CGRect(x: 0, y: 0, width: 1200, height: 900))
private let originals = Fake().frames
private let all: [UInt32] = [1, 2, 3]

// MARK: Classification

private struct Unreadable: Error {}

@Test func everyCombinationOfAttributesHasOneAnswer() {
  for bits in 0..<256 {
    func bit(_ index: Int) -> Bool { bits & (1 << index) != 0 }
    let answer = Exclusion.classify(
      hidden: bit(0), minimized: bit(1), fullscreen: bit(2), standard: bit(3), normalLevel: bit(4),
      modal: bit(5), movable: bit(6), resizable: bit(7))
    let eligible =
      !bit(0) && !bit(1) && !bit(2) && bit(3) && bit(4) && !bit(5) && bit(6) && bit(7)
    #expect((answer == nil) == eligible)
    let reasons: [(Bool, Exclusion)] = [
      (bit(0), .hidden), (bit(1), .minimized), (bit(2), .fullscreen),
      (!bit(3) || !bit(4), .auxiliary), (bit(5), .modal), (!bit(6) || !bit(7), .fixed),
    ]
    let expected = reasons.first { $0.0 }?.1
    #expect(answer == expected)
  }
  #expect(
    Exclusion.allCases.filter(\.freesTile) == [
      .hidden, .minimized, .fullscreen, .elsewhere, .everywhere,
    ])
}

@Test func unreadableAttributesFailTheReadUnlessTheyCannotMatter() throws {
  func fail() throws -> Bool { throw Unreadable() }
  // A failed attribute is neither an exclusion nor eligibility.
  #expect(throws: Unreadable.self) {
    try Exclusion.classify(
      hidden: false, minimized: fail(), fullscreen: false, standard: true, normalLevel: true,
      modal: false, movable: true, resizable: true)
  }
  #expect(throws: Unreadable.self) {
    try Exclusion.classify(
      hidden: false, minimized: false, fullscreen: false, standard: true, normalLevel: true,
      modal: false, movable: true, resizable: fail())
  }
  let panel = try Exclusion.classify(
    hidden: false, minimized: false, fullscreen: false, standard: false, normalLevel: true,
    modal: fail(), movable: fail(), resizable: fail())
  #expect(panel == .auxiliary)
  let hidden = try Exclusion.classify(
    hidden: true, minimized: fail(), fullscreen: fail(), standard: true, normalLevel: true,
    modal: fail(), movable: fail(), resizable: fail())
  #expect(hidden == .hidden)
}

/// Sparkle names its window so in every language and version since 1.26.
@Test func onlyTheNameThatSparkleGivesItsWindowMakesAnUpdateWindow() {
  #expect(WindowKind(identifier: "SUUpdateAlert", bundle: "test.app") == .update)
  for other in [nil, "", "SUStatus", "main", "SUUpdateAlert2", "suupdatealert"] {
    #expect(WindowKind(identifier: other, bundle: "test.app") == nil)
  }
}

/// The name comes from Finder on macOS 27.3. It is a common word, so it means nothing in other apps.
@Test func onlyFinderHasACopyWindow() {
  for finder in ["com.apple.finder", "com.apple.Finder"] {
    #expect(WindowKind(identifier: "Progress", bundle: finder) == .finderCopy)
    for other in [nil, "", "progress", "FinderSettings", "GoToWindow"] {
      #expect(WindowKind(identifier: other, bundle: finder) == nil)
    }
  }
  for other in [nil, "test.app", "com.apple.finder2"] {
    #expect(WindowKind(identifier: "Progress", bundle: other) == nil)
  }
}

@Test func lockedSessionsAreRecognizedFromAnySignal() {
  let normal: [String: Any] = [kCGSessionOnConsoleKey: true]
  func locked(
    _ session: [String: Any]?, _ frontmost: String? = "com.example", _ asleep: [Bool]? = [false]
  ) -> Bool { SessionState.locked(session: session, frontmost: frontmost, asleep: asleep) }
  #expect(!locked(normal))
  #expect(!locked(normal, nil, nil))
  #expect(!locked([:]))
  #expect(!locked(normal, nil, [true, false]))
  #expect(locked(nil))
  #expect(locked([kCGSessionOnConsoleKey: false]))
  #expect(locked([kCGSessionOnConsoleKey: true, "CGSSessionScreenIsLocked": true]))
  #expect(locked(normal, "com.apple.loginwindow"))
  // A dark wake, and a closed lid without an external display.
  #expect(locked(normal, nil, [true, true]))
  #expect(locked(normal, nil, []))
}

// MARK: Tracker

private func observe(
  _ tracker: inout WindowTracker, _ evidence: Evidence, at time: Int
) throws -> [Change] {
  try tracker.observe(
    cycle: tracker.revision + 1, applications: [(key, evidence)], during: ms(time)...ms(time))
}

private func sample(_ id: UInt32) -> WindowSample {
  WindowSample(id: id, frame: CGRect(x: Int(id) * 10, y: 0, width: 300, height: 300))
}

@Test(arguments: Exclusion.allCases)
func excludedSlotLastsAsLongAsItsWindow(_ reason: Exclusion) throws {
  var tracker = WindowTracker()
  let both = [sample(1), sample(2)]
  _ = try observe(
    &tracker, .complete(windows: both, focused: 1, allowsTabReplacement: true), at: 0)
  let present = Evidence.complete(
    windows: [sample(2)], excluded: [1: reason], focused: 2, allowsTabReplacement: true)
  for time in 1...50 { #expect(try observe(&tracker, present, at: time * 1000).isEmpty) }
  #expect(tracker.slots.map(\.exclusion) == [reason, nil])
  #expect(tracker.slots[0].binding == nil)
  #expect(tracker.slots[0].keepsTile == !reason.freesTile)
  #expect(tracker.slots[0].lastSeen == sample(1))
  #expect(!tracker.isSettling(key), "An excluded window must not keep the loop polling fast")

  // Gone from every list, it is closed after the usual period.
  let gone = Evidence.complete(windows: [sample(2)], focused: 2, allowsTabReplacement: true)
  for time in 51...53 { #expect(try observe(&tracker, gone, at: time * 1000).isEmpty) }
  #expect(tracker.isSettling(key))
  #expect(tracker.slots[0].keepsTile == !reason.freesTile, "A miss does not reopen a filled gap")
  #expect(try observe(&tracker, gone, at: 54000) == [.removed(slot: 1)])
}

@Test func aWindowCannotBeBothEligibleAndExcluded() throws {
  var tracker = WindowTracker()
  #expect(throws: ObservationError.duplicateWindow) {
    try observe(
      &tracker,
      .complete(
        windows: [sample(1)], excluded: [1: .minimized], focused: 1, allowsTabReplacement: true),
      at: 0)
  }
}

@Test func restartedProcessAndReusedIDNeverInherit() throws {
  var tracker = WindowTracker()
  let full = Evidence.complete(windows: [sample(1)], focused: 1, allowsTabReplacement: true)
  let empty = Evidence.complete(windows: [], focused: nil, allowsTabReplacement: true)
  _ = try observe(&tracker, full, at: 0)
  // The same PID and window ID from a later launch.
  let relaunched = ProcessIdentity(pid: key.pid, launchedAt: key.launchedAt + 1)
  let changes = try tracker.observe(
    cycle: tracker.revision + 1, applications: [(key, .terminated), (relaunched, full)],
    during: ms(400)...ms(400))
  #expect(changes == [.removed(slot: 1), .inserted(slot: 2, window: 1)])
  #expect(tracker.slots.map(\.process) == [relaunched])

  // Within one launch the ID alone says it is the same window until the close is confirmed.
  tracker = WindowTracker()
  _ = try observe(&tracker, full, at: 0)
  for time in [400, 800, 1200] { _ = try observe(&tracker, empty, at: time) }
  #expect(try observe(&tracker, full, at: 1600).isEmpty)
  #expect(tracker.slots.map(\.id) == [1])
  for time in [2000, 2400, 2800] { _ = try observe(&tracker, empty, at: time) }
  #expect(try observe(&tracker, empty, at: 3200) == [.removed(slot: 1)])
  #expect(try observe(&tracker, full, at: 3600) == [.inserted(slot: 2, window: 1)])

  // A session refuses the journal of a launch that it never managed.
  let fake = Fake()
  var engine = Automatic()
  fake.saved = RecoveryRecord([Session(process: key, originals: [sample(1)])])
  #expect(throws: MoveError.pending) {
    try engine.reflow(
      full, of: relaunched, displays: [area], gap: 8, backend: fake, journal: fake)
  }
  #expect(fake.moves == 0)
}

@Test func excludedWindowKeepsWeightHomeAndFirstOriginal() throws {
  let left = Display(id: 1, area: CGRect(x: -1000, y: 24, width: 1000, height: 800))
  let fake = Fake()
  var engine = Automatic()
  fake.minimums[2] = 700
  func pass(_ excluded: [UInt32: Exclusion] = [:]) throws {
    fake.excluded = excluded
    fake.moved = []
    let evidence = Evidence.complete(
      windows: all.filter { excluded[$0] == nil }.map {
        WindowSample(id: $0, frame: fake.frames[$0]!)
      }, excluded: excluded, focused: 3, allowsTabReplacement: true)
    try engine.reflow(evidence, displays: [left, area], gap: 8, backend: fake, journal: fake)
    checkInvariants(engine, evidence)
    #expect(Set(fake.moved).isDisjoint(with: excluded.keys))
  }
  try pass()
  let full = fake.frames
  #expect(full[2]?.width == 700)
  #expect(full[3]?.width == 476)
  let saved = fake.saved
  try pass([1: .minimized, 2: .fullscreen])
  #expect(engine.plan.map(\.window.id) == [3])
  #expect(fake.frames[3] == area.area.insetBy(dx: 8, dy: 8))
  // A window can come back somewhere else, such as on another display after leaving fullscreen.
  fake.frames[1] = CGRect(x: 100, y: 100, width: 400, height: 400)
  try pass()
  #expect(fake.frames == full)
  #expect(fake.saved == saved)
  #expect(saved.originals.map(\.frame) == all.map { originals[$0]! })
}

// MARK: Restore and batches

@Test func restoreLeavesExcludedWindowsForLater() throws {
  let fake = Fake()
  let tiled = CGRect(x: 0, y: 0, width: 100, height: 100)
  for id in all { fake.frames[id] = tiled }
  let session = RecoveryRecord([
    Session(process: key, originals: all.map { WindowSample(id: $0, frame: originals[$0]!) })
  ])
  fake.saved = session
  fake.excluded = [1: .minimized, 3: .fullscreen]
  #expect(throws: MoveError.excluded(.minimized)) {
    try Moves.restore(session, backend: fake, journal: fake)
  }
  #expect(fake.moved == [2])
  let left = fake.saved
  #expect(left.originals.map(\.id) == [1, 3])

  // A real failure is reported first, and still leaves the excluded window alone.
  fake.excluded = [1: .hidden]
  fake.failMove = 3
  #expect(throws: Failure.failed) { try Moves.restore(left, backend: fake, journal: fake) }
  #expect(fake.saved == left)
  #expect(fake.frames[1] == tiled)

  fake.excluded = [:]
  fake.failMove = nil
  try Moves.restore(left, backend: fake, journal: fake)
  #expect(fake.frames == originals)
  #expect(fake.saved.isEmpty)
}

/// Excludes a window as soon as another one has been written.
private final class Changing: WindowBackend, Journal {
  let fake = Fake()
  var trigger: (after: UInt32, exclude: UInt32)?
  func exclusion(_ id: UInt32) throws -> Exclusion? { try fake.exclusion(id) }
  func frame(_ id: UInt32) throws -> CGRect { try fake.frame(id) }
  func move(_ id: UInt32, to frame: CGRect, within area: CGRect?) throws {
    try fake.move(id, to: frame, within: area)
    if let trigger, trigger.after == id { fake.excluded[trigger.exclude] = .minimized }
  }
  func load() throws -> RecoveryRecord { try fake.load() }
  func save(_ record: RecoveryRecord) throws { try fake.save(record) }
}

@Test func aBatchStopsAndRollsBackWhenAWindowIsMinimized() throws {
  let backend = Changing()
  let samples = all.map { WindowSample(id: $0, frame: originals[$0]!) }
  var tracker = WindowTracker()
  _ = try observe(
    &tracker, .complete(windows: samples, focused: 1, allowsTabReplacement: true), at: 0)
  var arrangement = Arrangement()
  arrangement.update(
    tracker.slots, displays: [area], settings: LayoutSettings(layout: .columns, gap: 0))
  let plan = arrangement.plan(tracker.slots)
  #expect(plan.count == 3)
  let left = Display(id: 1, area: CGRect(x: -1000, y: 24, width: 1000, height: 800))
  let batch = MoveBatch(
    plan.map { Move(process: key, window: $0.window, target: $0.target) }, displays: [left, area])
  backend.fake.excluded = [3: .modal]
  #expect(throws: MoveError.stale) {
    try batch.apply(backend: backend, journal: backend)
  }
  #expect(backend.fake.moves == 0)
  backend.fake.excluded = [:]
  backend.trigger = (after: 1, exclude: 2)
  #expect(throws: MoveError.excluded(.minimized)) {
    try batch.apply(backend: backend, journal: backend)
  }
  #expect(backend.fake.moved == [1, 1])
  #expect(backend.fake.frames == originals)
  // The minimized window was never written, so there is nothing to restore later.
  #expect(backend.fake.saved.isEmpty)
}

// MARK: Automatic sessions

extension AutomaticSession {
  /// Wait for the loop, let its next pass run and wait again.
  func pass(_ worker: Worker) async throws {
    time.advance(by: await time.idle() - time.now)
    try #require(await worker.reached() == .tick)
    worker.release()
    _ = await time.idle()
  }
}

@MainActor
@Test(hostTestLimit)
func minimizedAndHiddenWindowsReturnAndSessionStaysQuiet() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  let manager = session.manager
  try await session.tileOnce(worker)
  session.send(.notifications(fakeApp, true))
  let tiled = worker.fake.frames
  worker.fake.excluded = [2: .minimized]
  worker.fake.moved = []
  try await session.pass(worker)
  // Without a settle period.
  #expect(worker.fake.moved == [3])
  #expect(worker.fake.frames[3]?.width == 1184)
  #expect(manager.message.contains("2 windows"))
  #expect(manager.activity.transcript.contains("Set aside · 1 minimized"))
  try await session.pass(worker)
  #expect(await session.time.idle() - session.time.now == ObservationSchedule.fallback)

  worker.hidden = true
  try await session.pass(worker)
  #expect(manager.tracker.slots.map(\.exclusion) == [.hidden, .hidden, .hidden])
  #expect(manager.plan.isEmpty)
  worker.hidden = false
  worker.fake.excluded = [:]
  try await session.pass(worker)
  #expect(worker.fake.frames == tiled)
  #expect(worker.fake.moved == [3, 3])
  #expect(manager.tracker.slots.map(\.id) == [1, 2, 3])
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

@MainActor
@Test(hostTestLimit)
func stopLeavesAMinimizedWindowAloneAndItsFrameSaved() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try await session.tileOnce(worker)
  let tiled = worker.fake.frames
  worker.fake.excluded = [2: .minimized]
  worker.fake.moved = []
  session.keys.action?(.stop)
  try #require(await worker.reached() == .restore)
  await session.releaseAndFinish()
  #expect(worker.fake.moved == [1, 3])
  #expect(worker.fake.frames[2] == tiled[2])
  #expect(
    session.manager.pending.originals.map(\.original) == [WindowSample(id: 2, frame: originals[2]!)]
  )
  #expect(session.manager.message.contains("minimized, hidden, in fullscreen"))
  worker.fake.excluded = [:]
  session.manager.restore()
  try await session.expectRestored(worker)
}

@MainActor
@Test(hostTestLimit)
func windowMinimizedDuringAPassIsNotWrittenAndThePassIsRepeated() async throws {
  let worker = Worker(visible: all)
  worker.holdMove = 1
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try #require(await worker.reached() == .tick)
  worker.release()
  try #require(await worker.reached() == .move(1))
  worker.fake.excluded = [2: .minimized]
  worker.holdMove = nil
  worker.release()
  #expect(await session.time.idle() == ms(400))
  #expect(worker.fake.moved == [1, 1], "The pass is undone")
  #expect(session.manager.automatic)
  try await session.pass(worker)
  #expect(worker.fake.moved == [1, 1, 1, 3])
  #expect(session.manager.tracker.slots.map(\.exclusion) == [nil, .minimized, nil])
  worker.fake.excluded = [:]
  try await session.pass(worker)
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

@MainActor
@Test(hostTestLimit)
func closingEveryWindowStillRetiresTheSlots() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try await session.tileOnce(worker)
  worker.visible = []
  worker.focused = nil
  for _ in 0..<3 { try await session.pass(worker) }
  #expect(session.manager.tracker.slots.count == 3)
  try await session.pass(worker)
  #expect(session.manager.tracker.slots.isEmpty)
  // The window server does not know them either, so nothing is left to restore.
  #expect(try session.journal.load().isEmpty)
  session.keys.action?(.stop)
  await withCheckedContinuation { done in session.manager.quitting = { done.resume() } }
  #expect(session.manager.pending.isEmpty)
}

enum LockCase: CaseIterable, Sendable {
  /// With and without the undocumented notifications.
  case notified, silent
  /// The lock is found when a pass that read an empty list returns.
  case duringARead
  case sleepWhileLocked
}

/// First note from R1. A locked screen gives complete but empty lists.
@MainActor
@Test(hostTestLimit, arguments: LockCase.allCases)
func emptyListsBehindALockedScreenKeepEverySlot(_ scenario: LockCase) async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try await session.tileOnce(worker)
  let order = session.manager.session.order
  let slots = session.manager.tracker.slots.map(\.id)
  let tiled = worker.fake.frames
  if scenario == .duringARead {
    session.time.advance(by: ms(400))
    try #require(await worker.reached() == .tick)
    session.desktop.locked = true
    worker.visible = []
    worker.release()
    _ = await session.time.idle()
  } else {
    session.desktop.locked = true
    worker.visible = []
    if scenario == .notified { session.send(.locked) }
  }
  let steps = worker.steps.count
  for _ in 0..<600 {
    session.send(.changed)
    session.time.advance(by: .seconds(1))
  }
  if scenario == .sleepWhileLocked {
    session.send(.sleep)
    session.time.advance(by: .seconds(600))
    #expect(!session.time.armed)
    // A dark wake, or a wake to the lock screen.
    session.send(.wake)
    for _ in 0..<60 { session.time.advance(by: .seconds(1)) }
  }
  #expect(worker.steps.count == steps, "No pass runs while locked")
  #expect(session.time.armed)

  // Windows can take a moment to come back after unlocking.
  session.desktop.locked = false
  if scenario == .silent {
    let check = await session.time.idle() - session.time.now
    #expect(check <= ObservationSchedule.fallback)
    session.time.advance(by: check)
  } else {
    session.send(.unlocked)
  }
  let unlocked = session.time.now
  for _ in 0..<2 { try await session.pass(worker) }
  #expect(session.time.now - unlocked >= ms(900))
  #expect(session.manager.tracker.slots.map(\.id) == slots)
  // Listed in another order, which must not matter.
  worker.visible = [3, 1, 2]
  try await session.pass(worker)
  #expect(session.manager.session.order == order)
  #expect(session.manager.tracker.slots.map { $0.binding?.id } == all)
  #expect(worker.fake.frames == tiled)
  #expect(worker.fake.moved == all)
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

@MainActor
@Test(hostTestLimit)
func aSessionStartedWhileLockedWaitsAndFailedReadsThenCostNoAttempt() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try #require(await worker.reached() == .tick)
  session.desktop.locked = true
  worker.failConnect = AccessError.incomplete("Read")
  worker.release()
  // The screen locks and unlocks more often than there are attempts.
  for _ in 0..<6 {
    let due = await session.time.idle()
    #expect(due - session.time.now == ObservationSchedule.fallback)
    session.desktop.locked = false
    session.send(.unlocked)
    session.time.advance(by: ms(500))
    try #require(await worker.reached() == .tick)
    session.desktop.locked = true
    worker.release()
  }
  _ = await session.time.idle()
  #expect(session.manager.automatic)
  #expect(!session.manager.activity.transcript.contains("Automatic tiling, attempt"))
  #expect(worker.fake.moves == 0)
  worker.failConnect = nil
  session.desktop.locked = false
  session.send(.unlocked)
  try await session.pass(worker)
  #expect(worker.fake.moved == all)
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

/// A tab selected while no pass could run, as in the paused case (#753).
@MainActor
@Test(hostTestLimit)
func tabSelectedWhileLockedKeepsItsSlotAndOriginal() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try await session.tileOnce(worker)
  session.desktop.locked = true
  session.send(.locked)
  worker.fake.frames[9] = worker.fake.frames.removeValue(forKey: 2)
  worker.visible = [1, 9, 3]
  worker.focused = 9
  session.time.advance(by: .seconds(60))
  session.desktop.locked = false
  session.send(.unlocked)
  try await session.pass(worker)
  #expect(session.manager.tracker.slots.map { $0.binding?.id } == [1, 9, 3])
  #expect(worker.fake.moved == all)
  let saved = try session.journal.load()
  #expect(saved.originals[1].original == WindowSample(id: 9, frame: originals[2]!))
  session.keys.action?(.stop)
  try #require(await worker.reached() == .restore)
  await session.releaseAndFinish()
  #expect(worker.fake.frames[9] == originals[2])
}

enum StaleCase: CaseIterable, Sendable {
  /// The lease ends between two writes.
  case betweenWrites
  /// Every write finished, but the result is discarded.
  case afterWrites
  /// The window was new in the discarded pass, so the last committed state does not know it.
  case newWindow
  /// The discarded pass had already moved the slot and the journal to another tab.
  case secondSwitch
}

/// Second note from R1. A tab change after a discarded pass must not look like a new window.
@MainActor
@Test(hostTestLimit, arguments: StaleCase.allCases)
func tabSwitchAfterADiscardedPassKeepsSlotAndFirstOriginal(_ scenario: StaleCase) async throws {
  let worker = Worker(visible: scenario == .newWindow ? [1, 3] : all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  func select(_ next: UInt32, after old: UInt32) {
    worker.fake.frames[next] = worker.fake.frames.removeValue(forKey: old)
    worker.visible = worker.visible.map { $0 == old ? next : $0 }
    worker.focused = next
  }
  var shown: UInt32 = 2
  if scenario == .newWindow || scenario == .secondSwitch {
    try await session.tileOnce(worker)
    if scenario == .newWindow {
      worker.visible = [1, 3, 2]
    } else {
      select(8, after: 2)
      shown = 8
      session.manager.layout = .rows
    }
    if scenario == .newWindow { session.time.advance(by: ms(400)) }
  }
  // The event arrives while this window is being moved. One more move follows, except for the new
  // window, which comes last.
  worker.holdMove = scenario == .afterWrites ? nil : shown
  try #require(await worker.reached() == .tick)
  if scenario == .afterWrites {
    // Only the host notices that the display changed.
    session.desktop.displays[0] = Display(
      id: 1, area: CGRect(x: -1000, y: 24, width: 1000, height: 700))
  }
  worker.release()
  if let held = worker.holdMove {
    try #require(await worker.reached() == .move(held))
    session.send(.displays)
    worker.holdMove = nil
    worker.release()
  }
  _ = await session.time.idle()
  if scenario == .betweenWrites || scenario == .secondSwitch {
    #expect(worker.fake.moved.last == shown, "The rest of the pass must not run")
  }
  let tiled = try #require(worker.fake.frames[shown])
  #expect(tiled != originals[2])

  // The next tab appears where the discarded pass put the old one.
  select(9, after: shown)
  for _ in 0..<5 { try await session.pass(worker) }
  let slots = session.manager.tracker.slots
  #expect(slots.map(\.id) == [1, 2, 3])
  #expect(slots.map { $0.binding?.id } == (scenario == .newWindow ? [1, 3, 9] : [1, 9, 3]))
  let saved = try session.journal.load()
  #expect(saved.originals.count == 3)
  #expect(saved.originals.first { $0.id == 9 }?.frame == originals[2])

  session.desktop.displays = Screen().displays
  session.keys.action?(.stop)
  try #require(await worker.reached() == .restore)
  await session.releaseAndFinish()
  #expect(worker.fake.frames == [1: originals[1]!, 9: originals[2]!, 3: originals[3]!])
  #expect(session.manager.pending.isEmpty)
}
