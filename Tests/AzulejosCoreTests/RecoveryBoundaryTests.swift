import AppKit
import Testing

@testable import Azulejos
@testable import AzulejosCore

private let area = CGRect(x: 0, y: 0, width: 1000, height: 600)

@Test func timedOutWriteThatLandsAfterRollbackStillHasAnOriginal() throws {
  final class Delayed: WindowBackend {
    var frameNow = area
    var pending: CGRect?
    func frame(_ id: UInt32) throws -> CGRect { frameNow }
    func exclusion(_ id: UInt32) throws -> Exclusion? { nil }
    func move(_ id: UInt32, to frame: CGRect, within: CGRect?) throws {
      if frame == area {
        frameNow = frame
        return
      }
      pending = frame
      try AccessError.check(.cannotComplete, "test write", writing: true)
    }
  }
  let backend = Delayed()
  let w = World()
  let p = app(1)
  let move = Move(
    process: p, window: WindowSample(id: 1, frame: area), target: area.insetBy(dx: 30, dy: 30))
  #expect(throws: AccessError.self) {
    try MoveBatch([move], displays: w.displays).apply(
      connect: { _ in backend }, journal: w, lease: PassLease())
  }
  backend.frameNow = try #require(backend.pending)
  #expect(w.record[p].first?.frame == area)
  var shortened: [Shortened] = []
  _ = try Moves.restore(
    w.record, displays: w.displays, connect: { _ in backend }, journal: w, shortened: &shortened)
  #expect(backend.frameNow == area && w.record.isEmpty)
}

@Test func restoreCannotRetireAConcurrentRecord() throws {
  let w = World()
  let p = app(1)
  w.open(1, in: p, at: area)
  try w.pass()
  var added = w.record
  added[app(2)] = [WindowSample(id: 2, frame: area)]
  w.beforeMove = { _, _ in try! w.save(added) }
  #expect(throws: MoveError.stale) { try w.stop() }
  #expect(w.record == added)
}

@MainActor @Test func clearExitedCannotEraseANewerRecord() throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let j = FileJournal(directory: folder)
  let sample = WindowSample(id: 7, frame: area)
  try j.save(RecoveryRecord([Session(process: app(99), originals: [sample])]))
  let m = Manager(
    folder: folder, shortcuts: FakeKeys(), keyboard: FakeKeyboard(), running: { [] },
    presence: { _ in .exited })
  let fresh = RecoveryRecord([Session(process: app(1), originals: [sample])])
  try j.save(fresh)
  m.clearExited()
  #expect(try j.load() == fresh)
  #expect(m.blocked)
}

@MainActor @Test func invalidGapCannotEnableAnExcludedApp() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("settings.json")
  let data = Data(#"{"version":1,"layout":"rows","gap":49,"excluded":["test.safari"]}"#.utf8)
  try data.write(to: file)
  let m = Manager(
    folder: folder, shortcuts: FakeKeys(), keyboard: FakeKeyboard(),
    snapshot: { _ in .complete(windows: [], focused: nil, allowsTabReplacement: false) },
    running: { [AppEntry(process: app(1), name: "Safari", bundle: "test.safari")] },
    frontmost: { nil }, screens: { [Display(id: 1, area: area)] })
  await m.preview()?.value
  m.confirmed = true
  #expect(!m.canStart)
  #expect(try Data(contentsOf: file) == data)
}

@MainActor @Test func lockedRecoveryWaitsForAUsableDesktop() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let j = FileJournal(directory: folder)
  let saved = RecoveryRecord([
    Session(process: app(1), originals: [WindowSample(id: 1, frame: area)])
  ])
  try j.save(saved)
  let w = World()
  w.allowed = [app(1)]
  w.file = j
  w.open(1, in: app(1), at: area.insetBy(dx: 20, dy: 20), home: area)
  let desktop = DesktopStateForRecovery()
  let m = Manager(
    folder: folder, shortcuts: FakeKeys(), keyboard: FakeKeyboard(),
    connect: { p, _ in try w.connect(p) }, running: { [] }, screens: { w.displays },
    locked: { desktop.locked }, transition: { _ in desktop.transition })
  m.confirmed = true
  m.restore()
  while m.busy { await Task.yield() }
  #expect(w.writes.isEmpty && w.record == saved)
  desktop.locked = false
  desktop.transition = .overview
  m.confirmed = true
  m.restore()
  while m.busy { await Task.yield() }
  #expect(w.writes.isEmpty && w.record == saved)
  desktop.transition = nil
  m.confirmed = true
  m.restore()
  while m.busy { await Task.yield() }
  #expect(w.frame(1) == area && w.record.isEmpty)
}

@MainActor private final class DesktopStateForRecovery {
  var locked = true
  var transition: Spaces.Transition?
}
