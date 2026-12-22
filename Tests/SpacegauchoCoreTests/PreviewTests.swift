import AppKit
import Foundation
import SpacegauchoCore
import Testing

@testable import Spacegaucho

@MainActor
@Test func simulationAndExclusiveRecovery() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let journal = FileJournal(directory: folder)
  let session = Session(
    process: ProcessIdentity(pid: 42, launchedAt: 100),
    originals: [
      WindowSample(id: 1, frame: CGRect(x: 0, y: 0, width: 600, height: 400))
    ])
  do {
    let manager = Manager(folder: folder)
    #expect(!manager.blocked)
    await manager.preview()?.value
    #expect(manager.hasPreview)
    #expect(manager.chosen.count == 3)
    manager.displays = [Display(id: 1, area: CGRect(x: 0, y: 0, width: 900, height: 600))]
    #expect(manager.plan.count == 3)
    manager.confirmed = true
    manager.tile()
    #expect(!manager.busy)
    #expect(try journal.load() == nil)
    try journal.save(session)
    let duplicate = Manager(folder: folder)
    #expect(duplicate.blocked)
    withExtendedLifetime(manager) {}
  }
  let restarted = Manager(folder: folder)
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
  var available = false
  var action: ((Shortcut) -> Void)?
  func start(_ action: @escaping (Shortcut) -> Void) -> Bool {
    if available { self.action = action }
    return available
  }
  func stop() { action = nil }
}

@MainActor
@Test func automaticRequiresConsentAndShortcutsAndStopsBeforeFirstTick() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let keys = FakeKeys()
  let manager = Manager(folder: folder, shortcuts: keys)
  let process = ProcessIdentity(pid: 123, launchedAt: 1)
  manager.selection = process
  let frame = CGRect(x: 0, y: 0, width: 1000, height: 600)
  manager.displays = [Display(id: 1, area: frame)]
  _ = try manager.tracker.observe(
    cycle: 1,
    applications: [
      (
        process,
        .complete(
          windows: [WindowSample(id: 1, frame: frame)], focused: 1, allowsTabReplacement: true)
      )
    ])
  manager.layout.update(manager.tracker.slots, displays: manager.displays, focused: 1)
  manager.hasPreview = true
  manager.chosen = [1]
  manager.confirmed = true
  #expect(!manager.canStart)
  manager.includeNew = true
  #expect(manager.canStart)
  manager.startAutomatic()
  #expect(!manager.automatic)
  keys.available = true
  manager.startAutomatic()
  #expect(manager.automatic)
  keys.action?(.flip)
  #expect(manager.axis == .rows)
  for _ in 0..<32 { keys.action?(.increase) }
  #expect(manager.gap == 48)
  for _ in 0..<32 { keys.action?(.decrease) }
  #expect(manager.gap == 0)
  keys.action?(.stop)
  #expect(keys.action == nil)
  await withCheckedContinuation { continuation in
    manager.quitting = { continuation.resume() }
  }
  #expect(!manager.busy)
  #expect(!manager.automatic)
  #expect(manager.pending == nil)
  #expect(Set(Shortcut.allCases.map(\.key)).count == Shortcut.allCases.count)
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
  /// Also block an automatic pass before it writes this window.
  var holdMove: UInt32?
  private(set) var steps: [Step] = []
  private(set) var usedMainThread = false
  private let gate = DispatchSemaphore(value: 0)
  private let arrivals = AsyncStream<Step>.makeStream()

  init(visible: [UInt32]) { self.visible = visible }

  var samples: [WindowSample] {
    visible.compactMap { id in fake.frames[id].map { WindowSample(id: id, frame: $0) } }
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

  func connect(restoring: Bool) -> any WindowConnection {
    block(at: restoring ? .restore : .tick)
    return Connection(worker: self, restoring: restoring, samples: samples)
  }

  private struct Connection: WindowConnection {
    let worker: Worker
    let restoring: Bool
    let samples: [WindowSample]
    let focused: UInt32? = 2

    func frame(_ id: UInt32) throws -> CGRect { try worker.fake.frame(id) }
    func move(_ id: UInt32, to frame: CGRect) throws {
      if !restoring && id == worker.holdMove { worker.block(at: .move(id)) }
      try worker.fake.move(id, to: frame)
    }
    func raise(_ id: UInt32) throws {}
  }
}

/// A manager previewed and started through its normal consent path, with fake windows and displays.
@MainActor
struct AutomaticSession {
  let manager: Manager
  let keys = FakeKeys()
  let journal: FileJournal
  private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString)
  private let worker: Worker

  init(_ worker: Worker) async throws {
    self.worker = worker
    journal = FileJournal(directory: folder)
    keys.available = true
    manager = Manager(
      folder: folder, shortcuts: keys,
      snapshot: { _ in (worker.samples, 2) },
      connect: { _, restoring in worker.connect(restoring: restoring) },
      screens: {
        [
          Display(id: 1, area: CGRect(x: -1000, y: 24, width: 1000, height: 800)),
          Display(id: 2, area: CGRect(x: 0, y: 0, width: 1200, height: 900)),
        ]
      })
    manager.selection = ProcessIdentity(pid: 73, launchedAt: 99)
    await manager.preview()?.value
    manager.chosen = Set(manager.tracker.slots.map(\.id))
    manager.includeNew = true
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
  let saved = try #require(try session.journal.load())
  #expect(saved.originals.map(\.id) == [1, 2, 3])

  session.keys.action?(.stop)
  #expect(session.keys.action == nil)
  #expect(manager.busy)
  manager.restore()
  #expect(worker.steps == [.tick, .move(2)])
  #expect(worker.fake.moved == [1])
  worker.release()

  try #require(await worker.reached() == .restore)
  #expect(worker.fake.moved == [1, 2, 3])
  #expect(!manager.automatic)
  #expect(manager.pending == saved)
  await session.releaseAndFinish()
  #expect(worker.steps == [.tick, .move(2), .restore])
  #expect(worker.fake.frames == Fake().frames)
  #expect(manager.pending == nil)
  #expect(try session.journal.load() == nil)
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
  #expect(worker.fake.moved == (scenario == .failedTick ? [1, 2] : [1, 2, 3]))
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
    let left = try #require(try session.journal.load())
    #expect(left.originals == [WindowSample(id: 1, frame: try #require(original[1]))])
    #expect(worker.fake.frames[2] == original[2])
    #expect(worker.fake.frames[3] == original[3])
  } else {
    #expect(worker.fake.frames == original)
    #expect(try session.journal.load() == nil)
    #expect(delegate.applicationShouldTerminate(.shared) == .terminateNow)
  }
}
