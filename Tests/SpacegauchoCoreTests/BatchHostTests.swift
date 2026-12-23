import CoreGraphics
import Foundation
import SpacegauchoCore
import Testing

@testable import Spacegaucho

private let screen = Display(id: 1, area: CGRect(x: 0, y: 0, width: 1000, height: 800))
private let homes = Desk().frames

/// A manager on fake windows of two apps. It manages only one of them at a time.
@MainActor
private final class Host {
  let desk = Desk()
  let sources = FakeSources()
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var displays = [screen]
  var presence: [ProcessIdentity: Presence] = [:]
  var journal: FileJournal { FileJournal(directory: folder) }

  init(_ record: RecoveryRecord = RecoveryRecord()) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try journal.save(record)
    // The desk checks every write against its own journal. The host writes to a file.
    try desk.save(
      RecoveryRecord(
        [mail, notes].map { process in
          Session(
            process: process,
            originals: desk.apps[process]!.sorted { $0.key < $1.key }.map {
              WindowSample(id: $0.key, frame: $0.value.home)
            })
        }))
  }
  deinit { try? FileManager.default.removeItem(at: folder) }

  lazy var manager = Manager(
    folder: folder, shortcuts: FakeKeys(),
    snapshot: { [desk] in try desk.connect($0).evidence },
    connect: { [desk] process, _ in try desk.connect(process) },
    screens: { [unowned self] in displays }, sources: sources, held: { false }, locked: { false },
    presence: { [unowned self] in presence[$0] ?? .running })

  func idle() async { while manager.busy { await Task.yield() } }

  func tile() async throws {
    manager.selection = mail
    await manager.preview()?.value
    manager.chosen = Set(manager.tracker.slots.map(\.id))
    manager.confirmed = true
    manager.tile()
    try #require(manager.busy)
    await idle()
  }

  /// Run on the worker, between two moves.
  func afterMove(of id: UInt32, _ action: @escaping @MainActor @Sendable () -> Void) {
    desk.onMove = { moved in
      if moved == id { DispatchQueue.main.sync { MainActor.assumeIsolated { action() } } }
    }
  }
}

private func session(_ process: ProcessIdentity, _ ids: [UInt32]) -> Session {
  Session(process: process, originals: ids.map { WindowSample(id: $0, frame: homes[$0]!) })
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func tileOnceMovesOneAppAndRestores() async throws {
  let host = try Host()
  try await host.tile()
  #expect(host.desk.moved == [1, 2])
  #expect(host.manager.message == "Tiled. Restore before changing the layout.")
  #expect(host.manager.pending == RecoveryRecord([session(mail, [1, 2])]))
  #expect(try host.journal.load() == host.manager.pending)
  #expect(host.sources.starts == 1)
  #expect(host.sources.receive == nil)
  host.manager.restore()
  await host.idle()
  #expect(host.desk.frames == homes)
  #expect(host.manager.pending.isEmpty)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func tileOnceKeepsARefusedSizeAndSaysSo() async throws {
  let host = try Host()
  host.desk.apps[mail]?[2]?.maximum = 400
  try await host.tile()
  #expect(host.desk.frame(2)?.width == 400)
  #expect(host.manager.message.contains("1 window(s) kept another size"))
  #expect(host.manager.pending.count == 2)
  host.manager.restore()
  await host.idle()
  #expect(host.desk.frames == homes)
}

/// The note from R1. One-time tiling had no lease.
@MainActor
@Test(.timeLimit(.minutes(1)), arguments: [ObservationEvent.displays, .sleep, .locked])
func anInterruptionStopsTileOnceAndRestores(_ event: ObservationEvent) async throws {
  let host = try Host()
  host.afterMove(of: 1) { [sources = host.sources] in sources.receive?(event) }
  try await host.tile()
  // Window 2 is never tiled. Window 1 is put back.
  #expect(host.desk.moved == [1, 1])
  #expect(host.desk.frames == homes)
  #expect(host.manager.pending.isEmpty)
  #expect(try host.journal.load().isEmpty)
  #expect(host.manager.message.hasPrefix("Tiling stopped because the displays changed"))
  #expect(host.manager.message.hasSuffix("Original frames restored."))
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func displayChangeWithoutAnEventUndoesTileOnce() async throws {
  let host = try Host()
  // The original of window 2 is no longer on any display.
  let narrow = Display(id: 1, area: CGRect(x: 0, y: 0, width: 390, height: 800))
  host.afterMove(of: 2) { [unowned host] in host.displays = [narrow] }
  try await host.tile()
  #expect(host.desk.moved == [1, 2, 1])
  #expect(host.manager.pending == RecoveryRecord([session(mail, [2])]))
  #expect(host.manager.message.contains("Reconnect displays"))
  host.displays = [screen]
  host.manager.restore()
  await host.idle()
  #expect(host.desk.frames == homes)
  #expect(host.manager.pending.isEmpty)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func pendingRecordOfTwoAppsRestoresOneAndClearsTheOther() async throws {
  let record = RecoveryRecord([session(mail, [1, 2]), session(notes, [3, 4])])
  let host = try Host(record)
  for id in [1, 2] as [UInt32] { host.desk.apps[mail]?[id]?.frame = screen.area }
  for id in [3, 4] as [UInt32] { host.desk.apps[notes]?[id]?.frame = screen.area }
  let manager = host.manager
  #expect(manager.pending == record)
  #expect(manager.preview() == nil)
  host.desk.apps[mail] = nil
  manager.confirmed = true
  manager.restore()
  await host.idle()
  #expect(host.desk.frames == homes.filter { $0.key > 2 })
  #expect(manager.pending == RecoveryRecord([session(mail, [1, 2])]))
  #expect(try host.journal.load() == manager.pending)

  manager.clearExited()
  #expect(manager.message.contains("still running"))
  host.presence[mail] = .unknown
  manager.clearExited()
  #expect(manager.message.contains("Could not confirm"))
  #expect(try host.journal.load() == manager.pending)
  #expect(!manager.pending.isEmpty)
  host.presence[mail] = .exited
  manager.clearExited()
  #expect(manager.pending.isEmpty)
  #expect(manager.message.contains("Its session was cleared"))
  #expect(try host.journal.load().isEmpty)
}

@MainActor
@Test func clearingAnExitedAppKeepsTheOthers() throws {
  let relaunched = ProcessIdentity(pid: mail.pid, launchedAt: 2)
  let host = try Host(
    RecoveryRecord([session(mail, [1]), session(relaunched, [1]), session(notes, [3])]))
  host.presence = [mail: .exited, relaunched: .running, notes: .unknown]
  host.manager.clearExited()
  #expect(host.manager.pending == RecoveryRecord([session(relaunched, [1]), session(notes, [3])]))
  #expect(try host.journal.load() == host.manager.pending)
  #expect(host.manager.message.contains("2 window(s) of other apps still need restoration"))
}

/// Until the layout can use minimum sizes.
@MainActor
@Test(.timeLimit(.minutes(1)))
func refusedSizeStillEndsAnAutomaticSession() async throws {
  let worker = Worker(visible: [1, 2, 3])
  worker.fake.constrain = 2
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  try #require(await worker.reached() == .tick)
  worker.release()
  try #require(await worker.reached() == .restore)
  #expect(!session.manager.automatic)
  #expect(session.keys.action == nil)
  #expect(session.manager.message.contains("window size constraints"))
  #expect(session.manager.activity.latestError?.contains("MoveError.refused") == true)
  worker.fake.constrain = nil
  await session.releaseAndFinish()
  #expect(worker.fake.frames == Fake().frames)
  #expect(session.manager.pending.isEmpty)
}
