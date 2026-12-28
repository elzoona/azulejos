import AppKit
import Testing
import os

@testable import Azulejos
@testable import AzulejosCore

private let area = CGRect(x: 0, y: 0, width: 1000, height: 600)

@Test(arguments: [true, false], [true, false])
func timedOutWriteThatLandsAfterRollbackStillHasAnOriginal(stopBeforeDelivery: Bool, reflow: Bool)
  throws
{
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
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  // Once the write starts, even a full disk cannot undo its protection.
  let writes = OSAllocatedUnfairLock(initialState: 0)
  let journal = FileJournal(directory: folder) { step in
    if step == .replace
      && writes.withLock({
        $0 += 1
        return $0 > 1
      })
    {
      throw POSIXError(.ENOSPC)
    }
  }
  let displays = World().displays
  let p = app(1)
  var prior = RecoveryRecord()
  if reflow {
    prior[p] = [WindowSample(id: 1, frame: area)]
    try FileJournal(directory: folder).save(prior)
    backend.frameNow = area.insetBy(dx: 10, dy: 10)
  }
  let move = Move(
    process: p, window: WindowSample(id: 1, frame: backend.frameNow),
    target: area.insetBy(dx: 30, dy: 30))
  #expect(throws: AccessError.self) {
    try MoveBatch([move], displays: displays).apply(
      continuing: prior, connect: { _ in backend }, journal: journal, lease: PassLease())
  }
  let reopened = FileJournal(directory: folder)
  var record = try reopened.load()
  #expect(record[p].first?.frame == area)
  #expect(record[p].first?.pendingTarget == move.target)
  #expect(record[p].first?.pendingSource == move.window.frame)
  #expect(writes.withLock { $0 } == 1)
  var shortened: [Shortened] = []
  if stopBeforeDelivery {
    let left = try Moves.restore(
      record, displays: displays, connect: { _ in backend }, journal: reopened,
      shortened: &shortened)
    #expect(left.count == 1)
    #expect(backend.frameNow == area)
    #expect(try reopened.load().withoutPlaces == record.withoutPlaces)
    record = try reopened.load()
  }
  backend.frameNow = try #require(backend.pending)
  _ = try Moves.restore(
    record, displays: displays, connect: { _ in backend }, journal: reopened, shortened: &shortened)
  #expect(backend.frameNow == area)
  #expect(try reopened.load().isEmpty)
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
    snapshot: { _ in
      WindowRead(.complete(windows: [], focused: nil, allowsTabReplacement: false))
    },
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
  await waitWhile { m.busy }
  #expect(w.writes.isEmpty && w.record == saved)
  desktop.locked = false
  desktop.transition = .overview
  m.confirmed = true
  m.restore()
  await waitWhile { m.busy }
  #expect(w.writes.isEmpty && w.record == saved)
  desktop.transition = nil
  m.confirmed = true
  m.restore()
  await waitWhile { m.busy }
  #expect(w.frame(1) == area && w.record.isEmpty)
}

@MainActor private final class DesktopStateForRecovery {
  var locked = true
  var transition: Spaces.Transition?
}

@MainActor @Test(hostTestLimit) func lockingDuringRestoreStopsTheNextWrite() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let j = FileJournal(directory: folder)
  let saved = RecoveryRecord([
    Session(
      process: app(1),
      originals: [WindowSample(id: 1, frame: area), WindowSample(id: 2, frame: area)])
  ])
  try j.save(saved)
  let w = World()
  w.allowed = [app(1)]
  w.file = j
  w.open(1, in: app(1), at: area.insetBy(dx: 20, dy: 20), home: area)
  w.open(2, in: app(1), at: area.insetBy(dx: 20, dy: 20), home: area)
  let lock = OSAllocatedUnfairLock(initialState: false)
  w.beforeMove = { _, _ in lock.withLock { $0 = true } }
  let m = Manager(
    folder: folder, shortcuts: FakeKeys(), keyboard: FakeKeyboard(),
    connect: { p, _ in try w.connect(p) }, running: { [] }, screens: { w.displays },
    locked: { lock.withLock { $0 } }, transition: { _ in nil })
  m.confirmed = true
  m.restore()
  await waitWhile { m.busy }
  #expect(w.writes == [1])
  #expect(w.record[app(1)].map(\.id) == [2])
  w.beforeMove = nil
  lock.withLock { $0 = false }
  m.restoreNow()
  await waitWhile { m.busy }
  #expect(w.writes == [1, 2])
  #expect(w.record.isEmpty)
}

@Test(arguments: [FileJournal.Step.remove, .replace])
func concurrentReplacementPreventsStaleJournalMutation(_ mutation: FileJournal.Step) throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let j = FileJournal(directory: folder)
  let x = WindowSample(id: 1, frame: area)
  let old = RecoveryRecord([Session(process: app(1), originals: [x])])
  let newer = RecoveryRecord([Session(process: app(2), originals: [x])])
  try j.save(old)
  let race = FileJournal(directory: folder) { step in if step == mutation { try j.save(newer) } }
  let next = mutation == .remove ? RecoveryRecord() : old
  #expect(throws: MoveError.stale) { try race.replace(old, with: next) }
  #expect(try j.load() == newer)
}

@MainActor @Test(hostTestLimit, arguments: [false, true])
func failedRestoreCannotForgetAChangedJournal(replaced: Bool) async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let j = FileJournal(directory: folder)
  let p = app(1)
  let saved = RecoveryRecord([Session(process: p, originals: [WindowSample(id: 1, frame: area)])])
  try j.save(saved)
  let w = World()
  w.allowed = [p]
  w.file = j
  w.open(1, in: p, at: area.insetBy(dx: 50, dy: 50), home: area)
  w.apps[p]?.hidden = true
  let other = RecoveryRecord([
    Session(process: app(2), originals: [WindowSample(id: 2, frame: area)])
  ])
  let m = Manager(
    folder: folder, shortcuts: FakeKeys(), keyboard: FakeKeyboard(),
    connect: { p, _ in
      if replaced {
        try j.save(other)
      } else {
        try FileManager.default.removeItem(at: folder.appendingPathComponent("restore.json"))
      }
      return try w.connect(p)
    }, running: { [] }, screens: { w.displays }, locked: { false }, transition: { _ in nil })
  m.restoreNow()
  await waitWhile { m.busy }
  #expect(m.blocked && m.pending == saved)
  #expect(try j.load() == (replaced ? other : saved))
}

private final class InterruptedBatch: WindowBackend {
  let journal = World()
  var frames: [UInt32: CGRect] = [1: area, 2: area]
  var snapshot: RecoveryRecord?
  var queued: CGRect?
  var writes: [UInt32] = []
  func exclusion(_ id: UInt32) throws -> Exclusion? { nil }
  func frame(_ id: UInt32) throws -> CGRect { try #require(frames[id]) }
  func move(_ id: UInt32, to frame: CGRect, within: CGRect?) throws {
    writes.append(id)
    if snapshot == nil { snapshot = journal.record }
    if id == 1, within == nil {
      queued = frame
      throw AccessError.writeTimeout("delayed")
    }
    frames[id] = frame
  }
  func batch() throws -> [MoveResult] {
    let moves = try [UInt32(1), 2].map { id in
      Move(
        process: app(Int(id)), window: WindowSample(id: id, frame: try frame(id)),
        target: area.insetBy(dx: 30, dy: 30))
    }
    return try MoveBatch(moves, displays: journal.displays).apply(
      continuing: journal.record,
      connect: { _ in self }, journal: journal, lease: PassLease())
  }
  func restore() throws -> [Unrestored] {
    var shortened: [Shortened] = []
    return try Moves.restore(
      journal.record, displays: journal.displays,
      connect: { _ in self }, journal: journal, shortened: &shortened)
  }
}

@Test(arguments: [CGFloat(-7), 45, 0])
func aLateWriteCanBeRoundedConstrainedOrMovedByTheUser(_ adjustment: CGFloat) throws {
  let backend = InterruptedBatch()
  #expect(throws: AccessError.self) { try backend.batch() }
  var actual = try #require(backend.queued)
  if adjustment == 0 { actual.origin.x += 91 } else { actual.size.width += adjustment }
  backend.frames[1] = actual
  #expect(try backend.restore().isEmpty)
  #expect(backend.frames[1] == area && backend.journal.record.isEmpty)
}

@Test func aCrashDuringTheFirstWriteLeavesLaterWindowsRestorable() throws {
  let backend = InterruptedBatch()
  let prior = area.insetBy(dx: 12, dy: 12)
  backend.frames[2] = prior
  let second = Session(process: app(2), originals: [WindowSample(id: 2, frame: area)])
  try backend.journal.save(RecoveryRecord([second]))
  #expect(throws: AccessError.self) { try backend.batch() }
  try backend.journal.save(try #require(backend.snapshot))
  #expect(try backend.restore().map(\.process) == [app(1)])
  #expect(backend.frames[2] == area && backend.journal.record[app(2)].isEmpty)
  backend.frames[1] = backend.queued
  #expect(try backend.restore().isEmpty)
}

@Test func anUndeliveredWriteDoesNotStopAnotherApp() throws {
  let backend = InterruptedBatch()
  #expect(throws: AccessError.self) { try backend.batch() }
  let first = backend.journal.record[app(1)]
  let results = try backend.batch()
  try #require(results.count == 2)
  #expect(results[0].deferred && !results[0].refused && !results[1].deferred)
  #expect(backend.writes == [1, 2])
  #expect(backend.journal.record[app(1)] == first)
  #expect(backend.frames[2] != area)
}
