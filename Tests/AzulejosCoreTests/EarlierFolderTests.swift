import Foundation
import Testing

@testable import Azulejos
@testable import AzulejosCore

/// An earlier and a current state folder, both temporary.
private final class Folders {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var earlier: URL { root.appendingPathComponent("earlier") }
  var current: URL { root.appendingPathComponent("current") }

  init() throws {
    for folder in [earlier, current] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
  }

  deinit { try? FileManager.default.removeItem(at: root) }

  func write(_ text: String, _ name: String, in folder: URL) throws {
    try Data(text.utf8).write(to: folder.appendingPathComponent(name))
  }

  func read(_ name: String, in folder: URL) -> String? {
    (try? Data(contentsOf: folder.appendingPathComponent(name))).map {
      String(decoding: $0, as: UTF8.self)
    }
  }
}

@Test func theEarlierFilesMoveOnceAndNeverReplaceNewerOnes() throws {
  let folders = try Folders()
  try folders.write("original", "restore.json", in: folders.earlier)
  try folders.write("old", "settings.json", in: folders.earlier)
  try folders.write("old", "places.json", in: folders.earlier)
  try folders.write("new", "settings.json", in: folders.current)

  let lock = try #require(try EarlierFolder.adopt(folders.earlier, into: folders.current))
  defer { close(lock) }

  #expect(folders.read("restore.json", in: folders.current) == "original")
  #expect(folders.read("restore.json", in: folders.earlier) == nil)
  #expect(folders.read("places.json", in: folders.current) == "old")
  #expect(folders.read("settings.json", in: folders.current) == "new")
  #expect(folders.read("settings.json", in: folders.earlier) == "old")
}

@MainActor @Test func anEarlierCopyCannotStartAfterAFreshInstall() throws {
  let folders = try Folders()
  try FileManager.default.removeItem(at: folders.earlier)
  let current = Manager(
    folder: folders.current, earlier: [folders.earlier], keyboard: FakeKeyboard(), running: { [] })
  #expect(!current.blocked)
  let previous = Manager(folder: folders.earlier, keyboard: FakeKeyboard(), running: { [] })
  #expect(previous.blocked)
  withExtendedLifetime(current) {}
}

@Test func nothingMovesWhileTheEarlierAppRuns() throws {
  let folders = try Folders()
  try folders.write("original", "restore.json", in: folders.earlier)
  let running = open(
    folders.earlier.appendingPathComponent("session.lock").path, O_CREAT | O_RDWR, 0o600)
  defer { close(running) }
  #expect(flock(running, LOCK_EX | LOCK_NB) == 0)

  #expect(throws: RecoveryError.inUse) {
    try EarlierFolder.adopt(folders.earlier, into: folders.current)
  }
  #expect(folders.read("restore.json", in: folders.earlier) == "original")
  #expect(folders.read("restore.json", in: folders.current) == nil)
}

@Test func twoRecordsOfOriginalsBothStay() throws {
  let folders = try Folders()
  try folders.write("first", "restore.json", in: folders.earlier)
  try folders.write("second", "restore.json", in: folders.current)
  #expect(throws: RecoveryError.earlierRecord) {
    try EarlierFolder.adopt(folders.earlier, into: folders.current)
  }
  #expect(folders.read("restore.json", in: folders.earlier) == "first")
  #expect(folders.read("restore.json", in: folders.current) == "second")
}

/// The folder in Application Support of this app is newer than the one under its earlier name.
@MainActor
@Test func theHostTakesEachFileFromTheNewestFolderThatHasIt() throws {
  let folders = try Folders()
  let oldest = folders.root.appendingPathComponent("oldest")
  try FileManager.default.createDirectory(at: oldest, withIntermediateDirectories: true)
  let settings = { (gap: Int) in #"{"version":1,"layout":"rows","gap":\#(gap)}"# }
  try folders.write(settings(12), "settings.json", in: folders.earlier)
  try folders.write(settings(20), "settings.json", in: oldest)
  try folders.write(#"{"version":1,"displays":[],"windows":[]}"#, "places.json", in: oldest)

  let manager = Manager(
    folder: folders.current, earlier: [folders.earlier, oldest], keyboard: FakeKeyboard(),
    running: { [] })

  #expect(!manager.blocked && manager.gap == 12)
  #expect(folders.read("settings.json", in: folders.earlier) == nil)
  #expect(folders.read("places.json", in: folders.current) != nil)
  for folder in [folders.earlier, oldest] {
    let second = open(folder.appendingPathComponent("session.lock").path, O_RDWR)
    defer { close(second) }
    #expect(flock(second, LOCK_EX | LOCK_NB) != 0, "No earlier copy can start meanwhile")
  }
  withExtendedLifetime(manager) {}
}

@MainActor
@Test func theFilesLiveWhereDotfilesDo() {
  #expect(Manager.home.path == NSHomeDirectory() + "/.config/azulejos")
}

@MainActor
@Test func theHostOffersToRestoreWhatTheEarlierAppMoved() throws {
  let folders = try Folders()
  try folders.write(
    #"{"version":2,"processes":[{"process":{"pid":42,"launchedAt":100},"originals":[{"id":1,"frame":[[0,0],[600,400]]}]}]}"#,
    "restore.json", in: folders.earlier)

  let manager = Manager(
    folder: folders.current, earlier: [folders.earlier], keyboard: FakeKeyboard(), running: { [] })

  #expect(!manager.blocked)
  #expect(!manager.pending.isEmpty)
  // The earlier app cannot start tiling while this one runs.
  let second = open(folders.earlier.appendingPathComponent("session.lock").path, O_RDWR)
  defer { close(second) }
  #expect(flock(second, LOCK_EX | LOCK_NB) != 0)
  withExtendedLifetime(manager) {}
}
