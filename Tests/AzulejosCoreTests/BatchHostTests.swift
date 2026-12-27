import AzulejosCore
import CoreGraphics
import Foundation
import Testing

@testable import Azulejos

private let screen = Display(id: 1, area: CGRect(x: 0, y: 0, width: 1000, height: 800))
private let homes = Desk().frames

/// A manager on fake windows of two apps, for restoration.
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
    folder: folder, shortcuts: FakeKeys(), keyboard: FakeKeyboard(),
    snapshot: { [desk] in try WindowRead(desk.connect($0)) },
    connect: { [desk] process, _ in try desk.connect(process) }, running: { [] },
    screens: { [unowned self] in displays }, sources: sources, held: { false }, locked: { false },
    transition: { _ in nil },
    presence: { [unowned self] in presence[$0] ?? .running })

  func idle() async { await waitWhile { manager.busy } }

}

private func session(_ process: ProcessIdentity, _ ids: [UInt32]) -> Session {
  Session(process: process, originals: ids.map { WindowSample(id: $0, frame: homes[$0]!) })
}

@MainActor
@Test(hostTestLimit)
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
  #expect(manager.activity.latestError?.contains("Restore") == true)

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
