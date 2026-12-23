import AppKit
import Foundation
import SpacegauchoCore
import Testing
import os

@testable import Spacegaucho

@MainActor
@Test func simulationAndExclusiveRecovery() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let journal = FileJournal(directory: folder)
  let session = RecoveryRecord([
    Session(
      process: ProcessIdentity(pid: 42, launchedAt: 100),
      originals: [
        WindowSample(id: 1, frame: CGRect(x: 0, y: 0, width: 600, height: 400))
      ])
  ])
  do {
    let manager = Manager(
      folder: folder, keyboard: FakeKeyboard(), running: { [] }, screens: { Screen().displays })
    #expect(!manager.blocked)
    manager.simulate()
    #expect(manager.hasPreview)
    #expect(manager.plan.count == 3)
    manager.confirmed = true
    #expect(!manager.canStart)
    manager.startAutomatic()
    #expect(!manager.busy)
    #expect(try journal.load().isEmpty)
    try journal.save(session)
    let duplicate = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
    #expect(duplicate.blocked)
    withExtendedLifetime(manager) {}
  }
  let restarted = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
  #expect(!restarted.blocked)
  #expect(restarted.pending == session)
  #expect(!restarted.restoreOnQuit)
  #expect(restarted.preview() == nil)
  restarted.restore()
  #expect(!restarted.busy)
  #expect(try journal.load() == session)
}

@MainActor
final class FakeKeys: ShortcutRegistration {
  /// macOS refuses these.
  var refused: Set<Command> = []
  private(set) var presses: [Command: Press] = [:]
  private(set) var registrations = 0
  var action: ((Command) -> Void)?
  func register(_ presses: [Command: Press], _ action: @escaping (Command) -> Void)
    -> [Command: ShortcutProblem]
  {
    registrations += 1
    self.presses = presses.filter { !refused.contains($0.key) }
    self.action = action
    return presses.filter { refused.contains($0.key) }.mapValues { _ in .refused(code: -9878) }
  }
  func stop() {
    action = nil
    presses = [:]
  }
}

/// An American keyboard, unless a test switches it. Never the one of the Mac that runs the tests.
@MainActor
final class FakeKeyboard: KeyboardSource {
  var keyboard = Keyboard(layout: .american)
  private(set) var changed: (@MainActor @Sendable () -> Void)?
  func read() -> Keyboard { keyboard }
  func watch(_ changed: @escaping @MainActor @Sendable () -> Void) { self.changed = changed }
}

@MainActor
@Test func automaticRequiresConsentAndStopsBeforeFirstTick() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let keys = FakeKeys()
  let process = ProcessIdentity(pid: 123, launchedAt: 1)
  let frame = CGRect(x: 0, y: 0, width: 1000, height: 600)
  let manager = Manager(
    folder: folder, shortcuts: keys, keyboard: FakeKeyboard(), secureInput: { false },
    snapshot: { _ in
      .complete(
        windows: [WindowSample(id: 1, frame: frame)], focused: 1, allowsTabReplacement: true)
    },
    connect: { _, _ in throw AccessError.exited },
    running: { [AppEntry(process: process, name: "Fake App", bundle: "test.fake")] },
    frontmost: { process }, activate: { _ in },
    screens: { [Display(id: 1, area: frame)] }, sources: FakeSources(), held: { false },
    locked: { false }, presence: { _ in .running })
  manager.confirmed = true
  #expect(!manager.canStart, "Nothing was shown yet")
  await manager.preview()?.value
  #expect(!manager.canStart, "A preview needs its own confirmation")
  manager.startAutomatic()
  #expect(!manager.automatic)
  manager.confirmed = true
  #expect(manager.canStart)
  #expect(keys.registrations == 0)
  manager.startAutomatic()
  #expect(manager.automatic)
  var layouts: [TileLayout] = [manager.layout]
  for _ in 0..<3 {
    keys.action?(.nextLayout)
    layouts.append(manager.layout)
  }
  #expect(layouts == [.dwindle, .columns, .rows, .dwindle])
  for _ in 0..<32 { keys.action?(.widerGap) }
  #expect(manager.gap == 48)
  for _ in 0..<32 { keys.action?(.narrowerGap) }
  #expect(manager.gap == 0)
  keys.action?(.stop)
  #expect(keys.action == nil)
  await withCheckedContinuation { continuation in
    manager.quitting = { continuation.resume() }
  }
  #expect(!manager.busy)
  #expect(!manager.automatic)
  #expect(manager.pending.isEmpty)
}

/// Fake windows behind a gate. Each connection blocks its background thread until released, so the
/// test and the worker never touch the fake at the same time.
final class Worker: @unchecked Sendable {
  enum Step: Equatable {
    case tick, restore
    case move(UInt32)
  }

  let fake = Fake()
  var visible: [UInt32]
  var focused: UInt32? = 2
  /// Set by the app as a whole, so its windows are not listed one by one.
  var hidden = false
  /// What the window server still knows, as on another Space.
  var existing: Set<UInt32> = []
  /// Also block an automatic pass before it writes this window.
  var holdMove: UInt32?
  /// Fail the next connections, including restores.
  var failConnect: (any Error)?
  /// Fail this window's readback once an automatic pass has moved it.
  var failReadback: (id: UInt32, error: any Error)?
  var failRaise: (any Error)?
  /// Change a window between the sample and the check before writing.
  var disturb: UInt32?
  private(set) var raised: [UInt32] = []
  private(set) var overlapped = false
  private var open = 0
  private(set) var steps: [Step] = []
  private(set) var usedMainThread = false
  private let gate = DispatchSemaphore(value: 0)
  private let arrivals = AsyncStream<Step>.makeStream()

  init(visible: [UInt32]) { self.visible = visible }

  /// Listed windows, split the way the adapter reports them.
  var evidence: Evidence {
    if hidden { return .hidden }
    return .complete(
      windows: visible.filter { fake.excluded[$0] == nil }.compactMap { id in
        fake.frames[id].map { WindowSample(id: id, frame: $0) }
      }, excluded: fake.excluded.filter { visible.contains($0.key) }, existing: existing,
      focused: focused, allowsTabReplacement: true)
  }

  func reached() async -> Step? {
    for await step in arrivals.stream { return step }
    return nil
  }

  func release() { gate.signal() }

  fileprivate func block(at step: Step) {
    steps.append(step)
    arrivals.continuation.yield(step)
    // Waiting on the main thread would hang the suite instead of failing it.
    if Thread.isMainThread { usedMainThread = true } else { gate.wait() }
  }

  func connect(restoring: Bool) throws -> any WindowConnection {
    if open > 0 { overlapped = true }
    open += 1
    block(at: restoring ? .restore : .tick)
    if let failConnect {
      open -= 1
      throw failConnect
    }
    return Connection(worker: self, restoring: restoring, evidence: evidence)
  }

  private final class Connection: WindowConnection {
    let worker: Worker
    let restoring: Bool
    let evidence: Evidence
    private var moved: Set<UInt32> = []

    init(worker: Worker, restoring: Bool, evidence: Evidence) {
      self.worker = worker
      self.restoring = restoring
      self.evidence = evidence
    }
    deinit { worker.open -= 1 }

    func exclusion(_ id: UInt32) throws -> Exclusion? {
      worker.hidden ? .hidden : try worker.fake.exclusion(id)
    }
    func frame(_ id: UInt32) throws -> CGRect {
      if let failure = worker.failReadback, failure.id == id, moved.contains(id) {
        throw failure.error
      }
      let frame = try worker.fake.frame(id)
      return id == worker.disturb && !restoring ? frame.offsetBy(dx: 1, dy: 0) : frame
    }
    func move(_ id: UInt32, to frame: CGRect) throws {
      if !restoring && id == worker.holdMove { worker.block(at: .move(id)) }
      if !restoring { moved.insert(id) }
      try worker.fake.move(id, to: frame)
    }
    func raise(_ id: UInt32) throws {
      if let failure = worker.failRaise { throw failure }
      worker.raised.append(id)
    }
  }
}

/// Time that only tests advance. Workers read it from their own threads.
final class ManualTime: LoopTime, @unchecked Sendable {
  private let current = OSAllocatedUnfairLock(initialState: Duration.zero)
  @MainActor private var timers: [(id: Int, due: Duration, action: @MainActor () -> Void)] = []
  @MainActor private var next = 0
  @MainActor private var waiter: AsyncStream<Duration>.Continuation?

  var now: Duration { current.withLock { $0 } }

  func wake(at time: Duration, _ action: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
    next += 1
    let id = next
    timers.append((id, time, action))
    if time <= now {
      Task { fire(id) }
    } else {
      waiter?.yield(time)
      waiter = nil
    }
    return { [self] in timers.removeAll { $0.id == id } }
  }

  @MainActor private func fire(_ id: Int) {
    guard let index = timers.firstIndex(where: { $0.id == id }) else { return }
    timers.remove(at: index).action()
  }

  /// Wait for the loop to finish its work and report when it will wake next.
  @MainActor func idle() async -> Duration {
    if let due = timers.first?.due, due > now { return due }
    let (stream, continuation) = AsyncStream<Duration>.makeStream()
    waiter = continuation
    for await due in stream { return due }
    return .zero
  }

  /// False while a pass runs or the loop is suspended or over. Unlike the worker's steps, this
  /// shows at once whether a pass began.
  @MainActor var armed: Bool { !timers.isEmpty }

  @MainActor func advance(by duration: Duration) {
    let target = now + duration
    while let timer = timers.filter({ $0.due <= target }).min(by: { $0.due < $1.due }) {
      current.withLock { $0 = max($0, timer.due) }
      fire(timer.id)
    }
    current.withLock { $0 = target }
  }
}

@MainActor
final class FakeSources: ObservationSources {
  private(set) var starts = 0
  private(set) var watched: Set<ProcessIdentity> = []
  private(set) var receive: (@MainActor @Sendable (ObservationEvent) -> Void)?
  func start(_ receive: @escaping @MainActor @Sendable (ObservationEvent) -> Void) {
    starts += 1
    self.receive = receive
  }
  func watch(_ processes: Set<ProcessIdentity>) { watched = processes }
  func stop() { receive = nil }
}

/// What the main actor would read from AppKit.
@MainActor
final class Screen {
  var held = false
  var secure = false
  var locked = false
  var presence = Presence.running
  var activated: [ProcessIdentity] = []
  /// Goes up whenever a pass is due.
  private(set) var reads = 0
  func read() -> [Display] {
    reads += 1
    return displays
  }
  var displays = [
    Display(id: 1, area: CGRect(x: -1000, y: 24, width: 1000, height: 800)),
    Display(id: 2, area: CGRect(x: 0, y: 0, width: 1200, height: 900)),
  ]
}

/// A manager previewed and started through its normal consent path, with fake windows and displays.
@MainActor
struct AutomaticSession {
  let manager: Manager
  let keys = FakeKeys()
  let keyboard = FakeKeyboard()
  let time = ManualTime()
  let sources = FakeSources()
  let desktop = Screen()
  let journal: FileJournal
  private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString)
  private let worker: Worker

  /// Most tests expect the frames of columns.
  init(_ worker: Worker, refused: Set<Command> = []) async throws {
    self.worker = worker
    keys.refused = refused
    journal = FileJournal(directory: folder)
    let desktop = desktop
    manager = Manager(
      folder: folder, shortcuts: keys, keyboard: keyboard,
      secureInput: { desktop.secure },
      snapshot: { _ in worker.evidence },
      connect: { _, restoring in try worker.connect(restoring: restoring) },
      running: {
        desktop.presence == .running
          ? [AppEntry(process: fakeApp, name: "Fake App", bundle: "test.fake")] : []
      },
      frontmost: { fakeApp }, activate: { desktop.activated.append($0) },
      screens: { desktop.read() }, time: time, sources: sources, held: { desktop.held },
      locked: { desktop.locked }, presence: { _ in desktop.presence })
    manager.layout = .columns
    await manager.preview()?.value
    manager.confirmed = true
    try #require(manager.canStart)
    manager.startAutomatic()
    try #require(manager.automatic)
  }

  /// Release the current worker and wait until the manager is idle.
  func releaseAndFinish() async {
    let done = AsyncStream<Void>.makeStream()
    manager.quitting = { done.continuation.yield() }
    worker.release()
    for await _ in done.stream { return }
  }

  func remove() { try? FileManager.default.removeItem(at: folder) }
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func stopDuringTickReleasesShortcutsThenRestoresAfterTheWorkerFinishes() async throws {
  let worker = Worker(visible: [1, 2, 3])
  worker.holdMove = 2
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  let manager = session.manager
  try #require(await worker.reached() == .tick)
  worker.release()
  try #require(await worker.reached() == .move(2))
  let saved = try session.journal.load()
  #expect(saved.originals.map(\.id) == [1, 2, 3])

  session.keys.action?(.stop)
  #expect(session.keys.action == nil)
  #expect(manager.busy)
  manager.restore()
  #expect(worker.steps == [.tick, .move(2)])
  #expect(worker.fake.moved == [1])
  worker.release()

  // The move under way completes. The rest of the pass does not run.
  try #require(await worker.reached() == .restore)
  #expect(worker.fake.moved == [1, 2])
  #expect(!manager.automatic)
  // Window 3 was never written and needs no entry.
  #expect(manager.pending.originals == Array(saved.originals[...1]))
  await session.releaseAndFinish()
  #expect(worker.steps == [.tick, .move(2), .restore])
  #expect(worker.fake.frames == Fake().frames)
  #expect(manager.pending.isEmpty)
  #expect(try session.journal.load().isEmpty)
  #expect(!manager.busy)
  #expect(!worker.usedMainThread)
}

enum QuitCase: CaseIterable, Sendable { case clean, stoppedFirst, failedTick, failedRestore }

@MainActor
@Test(.timeLimit(.minutes(1)), arguments: QuitCase.allCases)
func quitDuringTickRepliesOnceAfterRestoration(_ scenario: QuitCase) async throws {
  let worker = Worker(visible: [1, 2, 3])
  worker.holdMove = 2
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  let manager = session.manager
  let replies = AsyncStream<Bool>.makeStream()
  var answers: [Bool] = []
  let delegate = Delegate(manager: manager) {
    answers.append($0)
    replies.continuation.yield($0)
  }
  try #require(await worker.reached() == .tick)
  worker.release()
  try #require(await worker.reached() == .move(2))

  if scenario == .stoppedFirst { session.keys.action?(.stop) }
  #expect(delegate.applicationShouldTerminate(.shared) == .terminateLater)
  #expect(session.keys.action == nil)
  #expect(worker.steps == [.tick, .move(2)])
  if scenario == .failedTick { worker.fake.failMove = 2 }
  worker.release()

  try #require(await worker.reached() == .restore)
  #expect(answers.isEmpty)
  #expect(worker.fake.moved == [1, 2])
  worker.fake.failMove = scenario == .failedRestore ? 1 : nil
  worker.release()
  for await _ in replies.stream { break }

  #expect(answers == [true])
  #expect(worker.steps == [.tick, .move(2), .restore])
  #expect(!manager.busy)
  #expect(!worker.usedMainThread)
  let original = Fake().frames
  if scenario == .failedRestore {
    // Quitting proceeds, but the next launch still knows which window is displaced.
    let left = try session.journal.load()
    #expect(left.originals == [WindowSample(id: 1, frame: try #require(original[1]))])
    #expect(worker.fake.frames[2] == original[2])
    #expect(worker.fake.frames[3] == original[3])
  } else {
    #expect(worker.fake.frames == original)
    #expect(try session.journal.load().isEmpty)
    #expect(delegate.applicationShouldTerminate(.shared) == .terminateNow)
  }
}
