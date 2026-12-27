import AppKit
import AzulejosCore
import Testing
import os

@testable import Azulejos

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
    #expect(manager.pending.isEmpty)
    #expect(try journal.load().isEmpty)
    #expect(!worker.overlapped)
    #expect(!worker.usedMainThread)
  }
}

@MainActor
@Test(hostTestLimit)
func burstsAndDelayedResultsRunOnePassAtATime() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try #require(await worker.reached() == .tick)
  session.send(.notifications(fakeApp, true))
  // The worker is stuck for ten seconds while events, a command and a restore request arrive.
  for _ in 0..<1000 {
    session.send(.changed)
    session.time.advance(by: ms(10))
  }
  session.keys.action?(.nextLayout)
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
@Test(hostTestLimit)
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
  #expect(try session.journal.load().isEmpty)
  #expect(session.manager.tracker.revision == revision)

  session.time.advance(by: ms(500))
  try #require(await worker.reached() == .tick)
  worker.release()
  _ = await session.time.idle()
  // Window 1 joins the tiles that belong there.
  #expect(worker.fake.moved == [2, 3, 1])
  #expect(session.manager.plan.allSatisfy { $0.display == 2 })
  session.desktop.displays = Screen().displays
  session.keys.action?(.stop)
  try #require(await worker.reached() == .restore)
  await session.releaseAndFinish()
  #expect(session.manager.pending.isEmpty)
  #expect(worker.fake.frames[1] == originals[2])
}

@MainActor
@Test(hostTestLimit, arguments: [ObservationEvent.displays, .sleep])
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
  let saved = try session.journal.load()
  // Window 3 was never written and needs no entry yet.
  #expect(
    saved.originals.map(\.original) == [1, 2].map { WindowSample(id: $0, frame: originals[$0]!) })

  // The next pass finishes the job without replacing the first originals.
  session.time.advance(by: ms(500))
  try #require(await worker.reached() == .tick)
  worker.release()
  _ = await session.time.idle()
  #expect(worker.fake.moved == all)
  #expect(
    try session.journal.load().originals.map(\.original)
      == all.map { WindowSample(id: $0, frame: originals[$0]!) })
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

@MainActor
@Test(hostTestLimit)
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
@Test(hostTestLimit)
func sleepSuspendsPassesUntilAFreshReadAfterWake() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try await session.tileOnce(worker)
  let tiled = worker.fake.frames
  session.send(.sleep)
  #expect(!session.time.armed)
  session.send(.changed)
  // Too old by then, unlike the choice of a setting.
  session.keys.action?(.nextLayout)
  session.manager.layout = .rows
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
  session.desktop.displays = Screen().displays
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

@MainActor
@Test(hostTestLimit)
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
  #expect(session.manager.pending.isEmpty)
}

@MainActor
@Test(hostTestLimit)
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
@Test(hostTestLimit, arguments: PermissionLoss.allCases)
func permissionLossEndsTheSessionAndKeepsOriginals(_ loss: PermissionLoss) async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  let manager = session.manager
  try await session.tileOnce(worker)
  let saved = try session.journal.load()
  let disabled = #expect(throws: AccessError.self) {
    try AccessError.check(.apiDisabled, "Test", writing: loss == .writeDisabled)
  }
  let error = try #require(disabled)
  #expect(error.isPermissionLoss)

  session.keys.action?(.nextLayout)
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
  #expect(manager.pending.withoutPlaces == saved.withoutPlaces)
  #expect(try session.journal.load() == manager.pending)
  #expect(worker.steps == [.tick, .tick, .restore])

  // Once access returns the saved frames are still usable.
  worker.failConnect = nil
  manager.restore()
  try await session.expectRestored(worker)
}

/// The window did move, so the next pass finds it where it belongs.
@MainActor
@Test(hostTestLimit)
func failedReadbackAfterAMoveIsConfirmedByTheNextPass() async throws {
  let worker = Worker(visible: all)
  worker.failReadback = (2, AccessError.incomplete("Readback"))
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try #require(await worker.reached() == .tick)
  worker.release()
  #expect(await session.time.idle() == ms(400))
  // Window 1 is undone. Window 2 cannot be read, so its original stays saved.
  #expect(worker.fake.moved == [1, 2, 1])
  #expect(
    try session.journal.load().originals == [WindowSample(id: 2, frame: originals[2]!)])
  #expect(session.manager.automatic)
  worker.failReadback = nil
  try await session.pass(worker)
  #expect(worker.fake.moved == [1, 2, 1, 1, 3])
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

/// The windows are put back each time, and after three times the app is left alone.
@MainActor
@Test(hostTestLimit)
func repeatedlyFailedMovesSetTheAppAside() async throws {
  let worker = Worker(visible: all)
  worker.fake.failMove = 2
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  let manager = session.manager
  for attempt in 1...3 {
    try #require(await worker.reached() == .tick)
    worker.fake.moved = []
    worker.release()
    let due = await session.time.idle()
    #expect(worker.fake.moved == [1, 2, 1])
    #expect(manager.session.setAside.isEmpty == (attempt < 3))
    #expect(worker.fake.frames == originals)
    session.time.advance(by: due - session.time.now)
  }
  #expect(manager.automatic)
  #expect(manager.session.setAside == [fakeApp])
  #expect(manager.tracker.slots.isEmpty)
  #expect(manager.activity.transcript.contains("Stopped tiling this app"))
  #expect(manager.message.contains("1 set aside, see the log"))
  #expect(try session.journal.load().isEmpty)
  #expect(session.sources.watched.isEmpty)
  let steps = worker.steps.count
  for _ in 0..<60 {
    session.send(.app(fakeApp))
    session.time.advance(by: .seconds(1))
    _ = await session.time.idle()
  }
  #expect(worker.steps.count == steps, "It is not even read again")

  // Turning it off and on tries again.
  worker.fake.failMove = nil
  let app = try #require(manager.apps.first)
  manager.include(app, false)
  session.time.advance(by: ms(100))
  _ = await session.time.idle()
  #expect(manager.session.setAside.isEmpty)
  manager.include(app, true)
  session.time.advance(by: ms(400))
  try #require(await worker.reached() == .tick)
  worker.fake.moved = []
  worker.release()
  _ = await session.time.idle()
  #expect(worker.fake.moved == all)
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

@MainActor
@Test(hostTestLimit, arguments: [false, true])
func unsettledReadsAreRetriedMoreAndMoreRarely(movedDuringRead: Bool) async throws {
  let worker = Worker(visible: all)
  if movedDuringRead {
    worker.disturb = 1
  } else {
    worker.failConnect = AccessError.incomplete("Read")
  }
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  var expected = Duration.zero
  for (attempt, delay) in [400, 800, 1600, 3200, 6400, 12800, 25600, 30000, 30000].enumerated() {
    try #require(await worker.reached() == .tick)
    worker.release()
    _ = await session.time.idle()
    #expect(session.time.now == expected)
    #expect(
      session.manager.activity.latestError?.contains("attempt \(min(attempt + 1, 4))") == true)
    let steps = worker.steps.count
    // Neither events nor shortcuts bring the retry forward.
    for _ in 0..<20 { session.send(.app(fakeApp)) }
    session.keys.action?(.widerGap)
    session.time.advance(by: ms(delay - 1))
    _ = await session.time.idle()
    #expect(worker.steps.count == steps)
    session.time.advance(by: ms(1))
    expected += ms(delay)
  }
  try #require(await worker.reached() == .tick)
  #expect(session.manager.automatic)
  #expect(session.manager.message.contains("1 not responding"))
  #expect(worker.fake.moves == 0)
  worker.disturb = nil
  worker.failConnect = nil
  worker.release()
  _ = await session.time.idle()
  #expect(worker.fake.moved == all)
  #expect(session.manager.activity.transcript.contains("Fake App can be tiled again"))
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

@MainActor
@Test(hostTestLimit)
func focusSurvivesARetryAndItsRefusalDoesNotEndTheSession() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try await session.tileOnce(worker)
  worker.failConnect = AccessError.incomplete("Read")
  session.keys.action?(.focusNext)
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
  session.keys.action?(.focusPrevious)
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
@Test(hostTestLimit)
func missingNotificationsDegradeToPolling() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try await session.tileOnce(worker)
  #expect(session.sources.starts == 1)
  for _ in 0..<3 { session.send(.notifications(fakeApp, false)) }
  let notes = session.manager.activity.entries.filter { $0.line.contains("notifications") }
  #expect(notes.count == 1)
  #expect(session.manager.automatic)
  worker.visible = [1, 2]
  // The app keeps the closed window, as many do, so its original is kept too.
  worker.existing = [3]
  for pass in 1...4 {
    #expect(await session.time.idle() == ms(400 * pass))
    session.time.advance(by: ms(400))
    try #require(await worker.reached() == .tick)
    worker.release()
  }
  _ = await session.time.idle()
  // Polling alone still notices the closed window.
  #expect(session.manager.tracker.slots.count == 2)
  // The log tells that a notification was lost.
  let closed = session.manager.activity.entries.filter { $0.line.contains("Closed window") }
  #expect(closed.count == 1)
  #expect(
    closed.first?.line.contains("Fake App · noticed by a poll · certain after 1.20 s") == true)
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

@MainActor
@Test(hostTestLimit)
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
@Test(hostTestLimit)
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
  session.keys.action?(.widerGap)
  #expect(session.time.armed)
  session.keys.action?(.stop)
  try await session.expectRestored(worker)
}

@MainActor
@Test(hostTestLimit)
func applicationExitRetiresItsSlotsAndKeepsTheSession() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try await session.tileOnce(worker)
  session.desktop.presence = .exited
  session.send(.apps)
  session.time.advance(by: ms(400))
  _ = await session.time.idle()
  #expect(worker.steps == [.tick], "Nothing is left to read")
  #expect(session.manager.tracker.slots.isEmpty)
  #expect(session.manager.automatic)
  #expect(try session.journal.load().isEmpty)
  #expect(session.sources.watched.isEmpty)
  session.keys.action?(.stop)
  await withCheckedContinuation { done in session.manager.quitting = { done.resume() } }
  #expect(session.manager.message == "Automatic tiling stopped.")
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

private let first = ProcessIdentity(pid: 1, launchedAt: 1)
private let second = ProcessIdentity(pid: 2, launchedAt: 1)

@MainActor
@Test(hostTestLimit)
func eventThreadCoalescesCallbacksAndEndsOnStop() async throws {
  let received = Received()
  let posted = DispatchSemaphore(value: 0)
  let finished = AsyncStream<Void>.makeStream()
  let thread = EventThread(
    register: { process, thread in
      for _ in 0..<1000 { thread.changed(process) }
      posted.signal()
      return .init(source: source(), owner: nil, complete: true)
    }, { received.add($0) })
  thread.watch([first])
  thread.start(finished: { finished.continuation.yield() })
  block(until: posted)
  #expect(await received.next() == .app(first))
  #expect(await received.next() == .notifications(first, true))
  #expect(received.events.count == 2)
  // Another app is added while the thread runs. Nothing is said about the first one.
  thread.watch([first, second])
  block(until: posted)
  #expect(await received.next() == .app(second))
  #expect(await received.next() == .notifications(second, true))
  thread.watch([second])
  thread.changed(first)
  thread.changed(second)
  #expect(await received.next() == .app(second))
  thread.stop()
  for await _ in finished.stream { break }
  thread.changed(second)
  thread.degraded(second)
  await flush()
  #expect(received.events.count == 5)
}

/// Runs after everything already queued for the main thread.
@MainActor private func flush() async {
  await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
}

@MainActor
@Test(hostTestLimit)
func eventThreadStoppedDuringRegistrationNeverReports() async throws {
  let received = Received()
  let entered = DispatchSemaphore(value: 0)
  let gate = DispatchSemaphore(value: 0)
  let finished = AsyncStream<Void>.makeStream()
  let thread = EventThread(
    register: { process, thread in
      entered.signal()
      gate.wait()
      thread.changed(process)
      return .init(source: source(), owner: nil, complete: true)
    }, { received.add($0) })
  thread.watch([first])
  thread.start(finished: { finished.continuation.yield() })
  block(until: entered)
  thread.stop()
  gate.signal()
  for await _ in finished.stream { break }
  await flush()
  #expect(received.events.isEmpty)
}

/// An app that runs nowhere.
private final class LaunchedApp: NSRunningApplication, @unchecked Sendable {
  override var processIdentifier: pid_t { 4321 }
  override var launchDate: Date? { Date(timeIntervalSince1970: 1_000) }
  override var isTerminated: Bool { false }
}

/// Like Finder, which macOS gives no launch date.
private final class UndatedApp: NSRunningApplication, @unchecked Sendable {
  let pid: pid_t
  let hasExited: Bool
  init(pid: pid_t, hasExited: Bool = false) {
    (self.pid, self.hasExited) = (pid, hasExited)
    super.init()
  }
  override var processIdentifier: pid_t { pid }
  override var launchDate: Date? { nil }
  override var isTerminated: Bool { hasExited }
}

@Test func anAppWithoutALaunchDateIsKnownByTheStartOfItsProcess() throws {
  let process = try #require(ProcessIdentity(UndatedApp(pid: getpid())))
  #expect(process.pid == getpid())
  #expect(process == ProcessIdentity(UndatedApp(pid: getpid())), "Every read has to agree")
  let now = UInt64(Date().timeIntervalSince1970 * 1000)
  #expect(process.launchedAt <= now && process.launchedAt > now - 86_400_000)
  #expect(ProcessIdentity(UndatedApp(pid: getpid(), hasExited: true)) == nil)
}

@Test func aProcessThatIsGoneHasNoStart() throws {
  let child = Process()
  child.executableURL = URL(filePath: "/usr/bin/true")
  try child.run()
  child.waitUntilExit()
  #expect(ProcessIdentity(UndatedApp(pid: child.processIdentifier)) == nil)
}

/// Private notification centers stand in for the workspace, and no window is registered.
@MainActor
@Test(hostTestLimit)
func systemNotificationsBecomeEvents() async throws {
  let workspace = NotificationCenter()
  let application = NotificationCenter()
  let locks = NotificationCenter()
  let received = Received()
  let sources = SystemSources(
    workspace: workspace, application: application, locks: locks, register: { _, _ in nil })
  // A build machine may run no app with a launch date.
  let app = LaunchedApp()
  let process = try #require(ProcessIdentity(app))
  func post(_ name: Notification.Name) {
    workspace.post(
      name: name, object: nil, userInfo: [NSWorkspace.applicationUserInfoKey: app])
  }
  func postAll() {
    post(NSWorkspace.didLaunchApplicationNotification)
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
    .sleep, .wake, .sleep, .wake, .displays, .locked, .unlocked, .space, .locked, .unlocked,
  ]
  let expected = [.apps, .apps] + Array(repeating: .app(process), count: 3) + system
  sources.start { received.add($0) }
  postAll()
  // Delivered before the post returns, so a pass is stopped before the Mac sleeps.
  #expect(received.events == expected)
  sources.stop()
  postAll()
  await flush()
  #expect(received.events == expected)
}

@MainActor
@Test(hostTestLimit, arguments: [ObservationEvent.sleep, .locked])
func missingWindowGetsAFullSettlePeriodAfterWake(_ event: ObservationEvent) async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try await session.tileOnce(worker)
  worker.visible = [1, 2]
  worker.existing = [3]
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

/// Another app is registered while the first one fails, and the first is tried again.
@MainActor
@Test(hostTestLimit)
func failedRegistrationReportsPollingAndIsRepeated() async throws {
  let received = Received()
  let attempts = OSAllocatedUnfairLock(initialState: 0)
  let thread = EventThread(
    register: { process, _ in
      let fails =
        process == first
        && attempts.withLock { count in
          count += 1
          return count == 1
        }
      return fails ? nil : .init(source: source(), owner: nil, complete: true)
    }, { received.add($0) })
  thread.watch([first, second])
  thread.start()
  #expect(await received.next() == .notifications(first, false))
  #expect(await received.next() == .notifications(second, true))
  #expect(await received.next() == .notifications(first, true))
  thread.stop()
}

@MainActor
@Test(hostTestLimit)
func stopRestoresFromMemoryWhenTheJournalDisappearedBetweenPasses() async throws {
  let worker = Worker(visible: all)
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try await session.tileOnce(worker)
  try session.journal.save(RecoveryRecord())
  session.manager.stopAutomatic()
  try await session.expectRestored(worker)
}
