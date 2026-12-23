import AppKit
import SpacegauchoCore
import Testing

@testable import Spacegaucho

private func ms(_ value: Int) -> Duration { .milliseconds(value) }
private let originals = Fake().frames
private let all: [UInt32] = [1, 2, 3]

extension AutomaticSession {
  func send(_ event: ObservationEvent) { sources.receive?(event) }

  /// Finish the first pass, which tiles every visible window.
  func tileOnce(_ worker: Worker) async throws {
    try #require(await worker.reached() == .tick)
    worker.release()
    #expect(await time.idle() == ms(400))
    #expect(worker.fake.moved == worker.visible)
    #expect(manager.message.contains("\(worker.visible.count) windows"))
  }

  /// Let the pending restore run and check that nothing is left behind.
  func expectRestored(_ worker: Worker) async throws {
    try #require(await worker.reached() == .restore)
    await releaseAndFinish()
    #expect(worker.fake.frames == originals)
    #expect(manager.pending == nil)
    #expect(try journal.load() == nil)
    #expect(!worker.overlapped)
    #expect(!worker.usedMainThread)
  }
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func burstsAndDelayedResultsRunOnePassAtATime() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try #require(await worker.reached() == .tick)
  session.send(.notifications(true))
  // The worker is stuck for ten seconds while events, a command and a restore request arrive.
  for _ in 0..<1000 {
    session.send(.changed)
    session.time.advance(by: ms(10))
  }
  session.keys.action?(.flip)
  session.manager.restore()
  #expect(worker.steps == [.tick])
  worker.release()

  // One pass covers all of them, with the axis changed in between.
  try #require(await worker.reached() == .tick)
  worker.release()
  let rest = await session.time.idle()
  #expect(worker.steps == [.tick, .tick])
  #expect(worker.fake.moved.count == 5, "The first display holds one window in both layouts")
  #expect(rest == ms(10000 + 2000))

  // Our own writes echo. They cost one pass that writes nothing, then only the fallback remains.
  for _ in 0..<50 { session.send(.changed) }
  #expect(await session.time.idle() == ms(10400))
  session.time.advance(by: ms(400))
  try #require(await worker.reached() == .tick)
  worker.release()
  #expect(await session.time.idle() == ms(12400))
  #expect(worker.fake.moved.count == 5)
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func resultAfterADisplayChangeNeverWrites() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  let revision = session.manager.tracker.revision
  try #require(await worker.reached() == .tick)
  session.desktop.displays.removeFirst()
  session.send(.displays)
  // macOS moves the window to the display that remains.
  worker.fake.frames[1] = originals[2]
  worker.release()
  #expect(await session.time.idle() == ms(500))
  #expect(worker.fake.moves == 0)
  #expect(try session.journal.load() == nil)
  #expect(session.manager.tracker.revision == revision)

  session.time.advance(by: ms(500))
  try #require(await worker.reached() == .tick)
  worker.release()
  _ = await session.time.idle()
  #expect(worker.fake.moved == all)
  #expect(session.manager.plan.allSatisfy { $0.display == 2 })
  session.desktop.displays = Desktop().displays
  session.keys.action?(.stop)
  try #require(await worker.reached() == .restore)
  await session.releaseAndFinish()
  #expect(session.manager.pending == nil)
  #expect(worker.fake.frames[1] == originals[2])
}

@MainActor
@Test(.timeLimit(.minutes(1)), arguments: [ObservationEvent.displays, .sleep])
func passThatGoesStaleBetweenWritesStopsAndStaysRecoverable(_ event: ObservationEvent)
  async throws
{
  let worker = Worker(visible: all)
  worker.holdMove = 2
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  let revision = session.manager.tracker.revision
  try #require(await worker.reached() == .tick)
  worker.release()
  try #require(await worker.reached() == .move(2))
  session.send(event)
  worker.holdMove = nil
  worker.release()
  if event == .sleep { session.send(.wake) }
  #expect(await session.time.idle() == ms(500))
  #expect(worker.fake.moved == [1, 2])
  #expect(session.manager.tracker.revision == revision)
  #expect(session.manager.automatic)
  let saved = try #require(try session.journal.load())
  #expect(saved.originals == all.map { WindowSample(id: $0, frame: originals[$0]!) })

  // The next pass finishes the job without replacing the first originals.
  session.time.advance(by: ms(500))
  try #require(await worker.reached() == .tick)
  worker.release()
  _ = await session.time.idle()
  #expect(worker.fake.moved == all)
  #expect(try session.journal.load() == saved)
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func geometryThatChangesWithoutAnEventIsNotCommitted() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  let revision = session.manager.tracker.revision
  try #require(await worker.reached() == .tick)
  session.desktop.displays[1] = Display(
    id: 2, area: CGRect(x: 0, y: 0, width: 800, height: 900))
  worker.release()
  #expect(await session.time.idle() == ms(500))
  #expect(session.manager.tracker.revision == revision)
  session.time.advance(by: ms(500))
  try #require(await worker.reached() == .tick)
  worker.release()
  _ = await session.time.idle()
  #expect(session.manager.tracker.revision == revision + 1)
  #expect(worker.fake.frames[3]?.maxX == 792)
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func sleepSuspendsPassesUntilAFreshReadAfterWake() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try await session.tileOnce(worker)
  let tiled = worker.fake.frames
  session.send(.sleep)
  #expect(!session.time.armed)
  session.send(.changed)
  session.keys.action?(.flip)
  let reads = session.desktop.reads
  session.time.advance(by: .seconds(3600))
  #expect(session.desktop.reads == reads)
  #expect(worker.steps == [.tick])
  // The arrangement and the windows both differ after waking.
  session.desktop.displays = [Display(id: 2, area: CGRect(x: 0, y: 0, width: 600, height: 900))]
  worker.visible = [1, 2]
  worker.fake.frames[1] = CGRect(x: 0, y: 0, width: 300, height: 300)
  let woken = worker.fake.frames
  session.send(.wake)
  session.time.advance(by: ms(499))
  #expect(session.time.armed)
  #expect(session.desktop.reads == reads)
  #expect(worker.fake.frames == woken)
  session.time.advance(by: ms(1))
  try #require(await worker.reached() == .tick)
  worker.release()
  _ = await session.time.idle()
  #expect(session.manager.displays == session.desktop.displays)
  #expect(session.manager.tracker.slots.count == 3)
  #expect(worker.fake.frames[3] == tiled[3])
  #expect(worker.fake.frames[1]?.width == 584)
  session.desktop.displays = Desktop().displays
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func sleepWithAPassInFlightStopsItBeforeItsFirstWrite() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try #require(await worker.reached() == .tick)
  session.send(.sleep)
  worker.release()
  session.time.advance(by: .seconds(60))
  session.send(.wake)
  #expect(await session.time.idle() == ms(60500))
  #expect(worker.steps == [.tick])
  #expect(worker.fake.moves == 0)
  session.keys.action?(.stop)
  await withCheckedContinuation { done in session.manager.quitting = { done.resume() } }
  #expect(worker.fake.moves == 0)
  #expect(session.manager.pending == nil)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func stopBeforeTheReadCompletesWritesNothing() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try #require(await worker.reached() == .tick)
  let late = try #require(session.sources.receive)
  session.keys.action?(.stop)
  #expect(session.sources.receive == nil)
  await session.releaseAndFinish()
  #expect(worker.fake.moves == 0)
  #expect(session.manager.message == "Automatic tiling stopped.")
  for event in [ObservationEvent.changed, .displays, .wake, .command] { late(event) }
  session.time.advance(by: .seconds(60))
  #expect(!session.time.armed)
  #expect(worker.steps == [.tick])
}

enum PermissionLoss: CaseIterable, Sendable { case untrusted, readDisabled, writeDisabled }

@MainActor
@Test(.timeLimit(.minutes(1)), arguments: PermissionLoss.allCases)
func permissionLossEndsTheSessionAndKeepsOriginals(_ loss: PermissionLoss) async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  let manager = session.manager
  try await session.tileOnce(worker)
  let saved = try #require(try session.journal.load())
  let disabled = #expect(throws: AccessError.self) {
    try AccessError.check(.apiDisabled, "Test", writing: loss == .writeDisabled)
  }
  let error = try #require(disabled)
  #expect(error.isPermissionLoss)

  session.keys.action?(.flip)
  try #require(await worker.reached() == .tick)
  switch loss {
  case .untrusted: worker.failConnect = AccessError.denied
  case .readDisabled: worker.failConnect = error
  case .writeDisabled: worker.failReadback = (2, error)
  }
  worker.release()
  try #require(await worker.reached() == .restore)
  #expect(!manager.automatic)
  #expect(session.keys.action == nil)
  #expect(session.sources.receive == nil)
  #expect(manager.message.contains("Accessibility access was lost"))
  worker.failConnect = error
  await session.releaseAndFinish()
  #expect(manager.message.contains("Allow access in System Settings"))
  #expect(manager.pending == saved)
  #expect(try session.journal.load() == saved)
  #expect(worker.steps == [.tick, .tick, .restore])

  // Once access returns the saved frames are still usable.
  worker.failConnect = nil
  manager.restore()
  try await session.expectRestored(worker)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func failedReadbackAfterAMoveEndsTheSessionWithoutARetry() async throws {
  let worker = Worker(visible: all)
  worker.failReadback = (2, AccessError.incomplete("Readback"))
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try #require(await worker.reached() == .tick)
  worker.release()
  try #require(await worker.reached() == .restore)
  #expect(worker.fake.moved == [1, 2])
  #expect(session.keys.action == nil)
  #expect(session.manager.message.contains("window size constraints"))
  #expect(!session.manager.activity.transcript.contains("Automatic snapshot"))
  #expect(session.manager.pending?.originals.map(\.id) == all)
  await session.releaseAndFinish()
  #expect(worker.fake.frames == originals)
}

@MainActor
@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func unsettledReadsAreRetriedWithALimit(movedDuringRead: Bool) async throws {
  let worker = Worker(visible: all)
  if movedDuringRead {
    worker.disturb = 1
  } else {
    worker.failConnect = AccessError.incomplete("Read")
  }
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  for attempt in 1...3 {
    try #require(await worker.reached() == .tick)
    worker.release()
    #expect(await session.time.idle() == ms(400 * attempt))
    #expect(session.manager.activity.latestError?.contains("snapshot \(attempt)/4") == true)
    // Neither events nor shortcuts bring the retry forward.
    for _ in 0..<20 { session.send(.changed) }
    session.keys.action?(.increase)
    session.time.advance(by: ms(399))
    #expect(session.time.armed)
    session.time.advance(by: ms(1))
  }
  try #require(await worker.reached() == .tick)
  #expect(session.manager.automatic)
  await session.releaseAndFinish()
  #expect(!session.manager.automatic)
  #expect(worker.fake.moves == 0)
  #expect(session.manager.message.contains("repeated incomplete reads"))
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func focusSurvivesARetryAndItsRefusalDoesNotEndTheSession() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try await session.tileOnce(worker)
  worker.failConnect = AccessError.incomplete("Read")
  session.keys.action?(.next)
  try #require(await worker.reached() == .tick)
  worker.release()
  _ = await session.time.idle()
  worker.failConnect = nil
  session.time.advance(by: ms(400))
  try #require(await worker.reached() == .tick)
  worker.release()
  _ = await session.time.idle()
  #expect(worker.raised == [3])

  worker.failRaise = AccessError.incomplete("Raise")
  session.keys.action?(.previous)
  try #require(await worker.reached() == .tick)
  worker.release()
  _ = await session.time.idle()
  #expect(worker.raised == [3])
  #expect(session.manager.automatic)
  #expect(session.manager.activity.latestError?.contains("Focus") == true)
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func missingNotificationsDegradeToPolling() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try await session.tileOnce(worker)
  #expect(session.sources.starts == 1)
  for _ in 0..<3 { session.send(.notifications(false)) }
  let notes = session.manager.activity.entries.filter { $0.line.contains("notifications") }
  #expect(notes.count == 1)
  #expect(session.manager.automatic)
  worker.visible = [1, 2]
  for pass in 1...4 {
    #expect(await session.time.idle() == ms(400 * pass))
    session.time.advance(by: ms(400))
    try #require(await worker.reached() == .tick)
    worker.release()
  }
  _ = await session.time.idle()
  // Polling alone still notices the closed window.
  #expect(session.manager.tracker.slots.count == 2)
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func heldMouseButtonDelaysThePassUntilRelease() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try await session.tileOnce(worker)
  session.desktop.held = true
  worker.fake.frames[1] = originals[1]
  for _ in 0..<100 {
    session.send(.changed)
    session.time.advance(by: ms(20))
    #expect(session.time.armed)
  }
  session.desktop.held = false
  session.time.advance(by: ms(100))
  try #require(await worker.reached() == .tick)
  worker.release()
  _ = await session.time.idle()
  #expect(worker.fake.moved == all + [1])
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func settingsChangesDoNotWaitForTheFallback() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try await session.tileOnce(worker)
  session.manager.gap = 20
  try #require(await worker.reached() == .tick)
  worker.release()
  _ = await session.time.idle()
  #expect(worker.fake.frames[1]?.minX == -980)
  // A key at its limit changes nothing and costs nothing.
  session.manager.gap = 48
  try #require(await worker.reached() == .tick)
  worker.release()
  _ = await session.time.idle()
  session.keys.action?(.increase)
  #expect(session.time.armed)
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func applicationExitEndsTheSession() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try await session.tileOnce(worker)
  session.send(.notifications(true))
  session.send(.changed)
  worker.failConnect = AccessError.exited
  session.time.advance(by: ms(400))
  try #require(await worker.reached() == .tick)
  worker.release()
  try #require(await worker.reached() == .restore)
  #expect(session.manager.message == "The selected app exited.")
  #expect(session.keys.action == nil)
  await session.releaseAndFinish()
  #expect(session.manager.pending?.originals.map(\.id) == all)
}

// MARK: Event thread

private func source() -> CFRunLoopSource {
  var context = CFRunLoopSourceContext()
  return CFRunLoopSourceCreate(nil, 0, &context)
}

@MainActor
private final class Received {
  var events: [ObservationEvent] = []
  let stream = AsyncStream<ObservationEvent>.makeStream()
  func add(_ event: ObservationEvent) {
    events.append(event)
    stream.continuation.yield(event)
  }
  func next() async -> ObservationEvent? {
    for await event in stream.stream { return event }
    return nil
  }
}

/// Blocks the main actor so nothing can be delivered until it returns.
@MainActor private func block(until semaphore: DispatchSemaphore) { semaphore.wait() }

@MainActor
@Test(.timeLimit(.minutes(1)))
func eventThreadCoalescesCallbacksAndEndsOnStop() async throws {
  let received = Received()
  let thread = EventThread { received.add($0) }
  let posted = DispatchSemaphore(value: 0)
  let finished = AsyncStream<Void>.makeStream()
  thread.start(
    finished: { finished.continuation.yield() },
    register: {
      for _ in 0..<1000 { thread.changed() }
      posted.signal()
      return .init(source: source(), owner: nil, complete: true)
    })
  block(until: posted)
  #expect(await received.next() == .changed)
  #expect(await received.next() == .notifications(true))
  #expect(received.events.count == 2)
  thread.stop()
  for await _ in finished.stream { break }
  thread.changed()
  thread.degraded()
  await flush()
  #expect(received.events.count == 2)
}

/// Runs after everything already queued for the main thread.
@MainActor private func flush() async {
  await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func eventThreadStoppedDuringRegistrationNeverRunsOrReports() async throws {
  let received = Received()
  let thread = EventThread { received.add($0) }
  let entered = DispatchSemaphore(value: 0)
  let gate = DispatchSemaphore(value: 0)
  let finished = AsyncStream<Void>.makeStream()
  thread.start(
    finished: { finished.continuation.yield() },
    register: {
      entered.signal()
      gate.wait()
      thread.changed()
      return .init(source: source(), owner: nil, complete: true)
    })
  block(until: entered)
  thread.stop()
  gate.signal()
  for await _ in finished.stream { break }
  await flush()
  #expect(received.events.isEmpty)
}

/// Private notification centers stand in for the workspace, and no window is registered.
@MainActor
@Test(.timeLimit(.minutes(1)))
func systemNotificationsBecomeEventsForTheSelectedAppOnly() async throws {
  let workspace = NotificationCenter()
  let application = NotificationCenter()
  let locks = NotificationCenter()
  let received = Received()
  let sources = SystemSources(
    workspace: workspace, application: application, locks: locks, register: { _, _ in nil })
  let app = NSRunningApplication.current
  func post(_ name: Notification.Name) {
    workspace.post(
      name: name, object: nil, userInfo: [NSWorkspace.applicationUserInfoKey: app])
  }
  func postAll() {
    post(NSWorkspace.didTerminateApplicationNotification)
    post(NSWorkspace.didHideApplicationNotification)
    post(NSWorkspace.didUnhideApplicationNotification)
    post(NSWorkspace.didActivateApplicationNotification)
    workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
    workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
    workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
    workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
    application.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
    workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
    workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
    workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    locks.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
    locks.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
  }
  let system: [ObservationEvent] = [
    .sleep, .wake, .sleep, .wake, .displays, .locked, .unlocked, .changed, .locked, .unlocked,
  ]
  sources.start(.init(pid: app.processIdentifier, launchedAt: 1)) { received.add($0) }
  postAll()
  // Delivered before the post returns, so a pass is stopped before the Mac sleeps.
  #expect(received.events == [.changed, .changed, .changed, .changed] + system)

  received.events = []
  sources.start(.init(pid: app.processIdentifier + 1, launchedAt: 1)) { received.add($0) }
  postAll()
  #expect(received.events == system)
  sources.stop()
  postAll()
  await flush()
  #expect(received.events == system)
}

@MainActor
@Test(.timeLimit(.minutes(1)), arguments: [ObservationEvent.sleep, .locked])
func missingWindowGetsAFullSettlePeriodAfterWake(_ event: ObservationEvent) async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try await session.tileOnce(worker)
  worker.visible = [1, 2]
  func poll() async throws {
    session.time.advance(by: await session.time.idle() - session.time.now)
    try #require(await worker.reached() == .tick)
    worker.release()
    _ = await session.time.idle()
  }
  for _ in 0..<3 { try await poll() }
  session.send(event)
  session.send(event == .sleep ? .wake : .unlocked)
  for _ in 0..<2 { try await poll() }
  #expect(session.manager.tracker.slots.count == 3)
  try await poll()
  #expect(session.manager.tracker.slots.count == 2)
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func failedRegistrationReportsPollingOnly() async throws {
  let received = Received()
  let thread = EventThread { received.add($0) }
  thread.start(register: { nil })
  #expect(await received.next() == .notifications(false))
  thread.stop()
}
