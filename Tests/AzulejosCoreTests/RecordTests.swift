import CoreGraphics
import Foundation
import Testing

@testable import Azulejos
@testable import AzulejosCore

private let first = Session(
  process: ProcessIdentity(pid: 42, launchedAt: 100),
  originals: [
    WindowSample(id: 1, frame: CGRect(x: -300, y: 20.5, width: 600, height: 400)),
    WindowSample(id: 2, frame: CGRect(x: 0, y: 0, width: 500, height: 300)),
  ])
/// The same PID and window ID from a later launch.
private let second = Session(
  process: ProcessIdentity(pid: 42, launchedAt: 200),
  originals: [WindowSample(id: 1, frame: CGRect(x: 10, y: 10, width: 300, height: 200))])
private let third = Session(
  process: ProcessIdentity(pid: 7, launchedAt: 300),
  originals: [WindowSample(id: 9, frame: CGRect(x: 40, y: 40, width: 300, height: 200))])

/// What the preview wrote before records had a version.
private let old =
  #"{"process":{"pid":42,"launchedAt":100},"originals":[{"id":1,"frame":[[-300,20.5],[600,400]]},{"id":2,"frame":[[0,0],[500,300]]}]}"#

private struct Folder: ~Copyable {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var file: URL { url.appendingPathComponent("restore.json") }
  init() throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
  }
  deinit { try? FileManager.default.removeItem(at: url) }
  func write(_ text: String) throws { try Data(text.utf8).write(to: file) }
  func contents() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
  }
}

@Test func recordKeepsProcessesApart() {
  var record = RecoveryRecord([first, second])
  #expect(record.isValid)
  #expect(record.count == 3)
  #expect(record[second.process] == second.originals)
  #expect(record[third.process].isEmpty)
  record[third.process] = third.originals
  record[first.process] = []
  #expect(record.sessions == [second, third])
  record[second.process] = []
  record[third.process] = []
  #expect(record.isEmpty)
  #expect(record == RecoveryRecord())
}

/// People read these files. One written on a single line by an earlier version is formatted by the
/// next save.
@Test func everyFileIsFormatted() throws {
  let folder = try Folder()
  try folder.write(
    #"{"version":2,"processes":[{"process":{"pid":7,"launchedAt":300},"originals":[{"id":9,"frame":[[1,1],[300,200]]}]}]}"#
  )
  let journal = FileJournal(directory: folder.url)
  #expect(try journal.load()[third.process].map(\.id) == [9])
  try journal.save(RecoveryRecord([first, second]))
  try PlacesFile(directory: folder.url).save(SavedPlaces())
  try SettingsFile(directory: folder.url).save(SavedSettings())
  let files = try folder.contents()
  #expect(files == ["places.json", "restore.json", "settings.json"])
  for name in files {
    let data = try Data(contentsOf: folder.url.appendingPathComponent(name))
    let formatted = try JSONSerialization.data(
      withJSONObject: JSONSerialization.jsonObject(with: data),
      options: [.prettyPrinted, .sortedKeys])
    #expect(data == formatted, "\(name)")
    #expect(data.contains(UInt8(ascii: "\n")), "\(name)")
  }
}

@Test func severalProcessesSurviveARelaunch() throws {
  let folder = try Folder()
  let record = RecoveryRecord([first, second, third])
  try FileJournal(directory: folder.url).save(record)
  #expect(try FileJournal(directory: folder.url).load() == record)
  #expect(try folder.contents() == ["restore.json"])
  let text = try String(contentsOf: folder.file, encoding: .utf8)
  #expect(text.contains(#""version" : 2"#))
  let attributes = try FileManager.default.attributesOfItem(atPath: folder.file.path)
  #expect(attributes[.posixPermissions] as? Int == 0o600)
}

@Test func recordWithoutAVersionLoadsAndIsRewrittenOnlyByASave() throws {
  let folder = try Folder()
  try folder.write(old)
  let journal = FileJournal(directory: folder.url)
  let record = try journal.load()
  #expect(record == RecoveryRecord([first]))
  #expect(try String(contentsOf: folder.file, encoding: .utf8) == old)
  try journal.save(record)
  #expect(try String(contentsOf: folder.file, encoding: .utf8).contains(#""version" : 2"#))
  #expect(try journal.load() == record)
}

private func versioned(_ processes: String, _ version: String = "2") -> String {
  #"{"version":\#(version),"processes":[\#(processes)]}"#
}
private func entry(_ originals: String) -> String { entry(42, originals) }
private func entry(_ pid: Int, _ originals: String) -> String {
  #"{"process":{"pid":\#(pid),"launchedAt":100},"originals":[\#(originals)]}"#
}
private let good = #"{"id":1,"frame":[[0,0],[600,400]]}"#

private let unusable: [(String, RecoveryError)] = [
  (versioned(entry(good), "3"), .unknownVersion(3)),
  (versioned(entry(good), "1"), .unknownVersion(1)),
  // A later format may look nothing like this one.
  (#"{"version":9,"entries":"other"}"#, .unknownVersion(9)),
  ("", .damaged),
  ("bad", .damaged),
  ("[]", .damaged),
  ("{}", .damaged),
  (String(old.dropLast(10)), .damaged),
  (#"{"version":2}"#, .damaged),
  (versioned(entry(good), #""2""#), .damaged),
  (versioned(entry(good), "null"), .damaged),
  (versioned(entry(#"{"id":-1,"frame":[[0,0],[600,400]]}"#)), .damaged),
  (versioned(""), .invalid),
  (versioned(entry("")), .invalid),
  (versioned(entry(0, good)), .invalid),
  (versioned(entry(good + "," + good)), .invalid),
  (versioned(entry(good) + "," + entry(good)), .invalid),
  (versioned(entry(#"{"id":0,"frame":[[0,0],[600,400]]}"#)), .invalid),
  (versioned(entry(#"{"id":1,"frame":[[0,0],[0,400]]}"#)), .invalid),
  (versioned(entry(#"{"id":1,"frame":[[0,0],[600,-400]]}"#)), .invalid),
  // One bad entry blocks everything, also in the old format.
  (versioned(entry(good) + "," + entry(43, "")), .invalid),
  (entry(0, good), .invalid),
]

@MainActor
@Test(arguments: unusable.indices)
func unusableRecordBlocksMovesAndStaysUntouched(_ index: Int) throws {
  let (text, expected) = unusable[index]
  let folder = try Folder()
  try folder.write(text)
  let journal = FileJournal(directory: folder.url)
  #expect(throws: expected) { try journal.load() }
  // Not even a caller that forgot to look can replace it.
  #expect(throws: expected) { try journal.save(RecoveryRecord([third])) }
  #expect(throws: expected) { try journal.save(RecoveryRecord()) }

  let manager = Manager(folder: folder.url, keyboard: FakeKeyboard(), running: { [] })
  #expect(manager.blocked)
  #expect(manager.pending.isEmpty)
  #expect(manager.preview() == nil)
  manager.confirmed = true
  manager.restore()
  manager.clearExited()
  #expect(!manager.busy)
  #expect(manager.message == Manager.explain(expected))
  #expect(manager.activity.latestError?.hasSuffix(Manager.explain(expected)) == true)
  #expect(try String(contentsOf: folder.file, encoding: .utf8) == text)
}

@MainActor
@Test func everyRecoveryProblemHasItsOwnMessage() {
  let problems: [RecoveryError] = [.inUse, .unreadable, .damaged, .invalid, .unknownVersion(3)]
  #expect(Set(problems.map(Manager.explain)).count == problems.count)
}

@MainActor
@Test func aSecondCopyIsToldApartAndNeverTouchesTheRecord() throws {
  let folder = try Folder()
  try folder.write(old)
  do {
    let manager = Manager(folder: folder.url, keyboard: FakeKeyboard(), running: { [] })
    #expect(manager.pending == RecoveryRecord([first]))
    let duplicate = Manager(folder: folder.url, keyboard: FakeKeyboard(), running: { [] })
    #expect(duplicate.blocked)
    #expect(duplicate.message == Manager.explain(RecoveryError.inUse))
    #expect(duplicate.pending.isEmpty)
    duplicate.confirmed = true
    duplicate.restore()
    duplicate.clearExited()
    #expect(!duplicate.busy)
    withExtendedLifetime(manager) {}
  }
  #expect(try String(contentsOf: folder.file, encoding: .utf8) == old)
  #expect(!Manager(folder: folder.url, keyboard: FakeKeyboard(), running: { [] }).blocked)
}

@Test func invalidRecordIsNeverWritten() throws {
  let folder = try Folder()
  let journal = FileJournal(directory: folder.url)
  try journal.save(RecoveryRecord([first]))
  let broken = [
    RecoveryRecord([first, first]),
    RecoveryRecord([
      Session(
        process: first.process,
        originals: [WindowSample(id: 1, frame: CGRect(x: 0, y: 0, width: CGFloat.nan, height: 1))])
    ]),
    RecoveryRecord([
      Session(
        process: first.process,
        originals: [
          WindowSample(id: 1, frame: CGRect(x: CGFloat.infinity, y: 0, width: 1, height: 1))
        ])
    ]),
  ]
  for record in broken {
    #expect(throws: RecoveryError.invalid) { try journal.save(record) }
  }
  #expect(try journal.load() == RecoveryRecord([first]))
}

@Test func interruptedReplacementLeavesTheOldRecord() throws {
  let folder = try Folder()
  let journal = FileJournal(directory: folder.url)
  let record = RecoveryRecord([first, third])
  try journal.save(record)
  // The process died while it wrote the next version.
  let partial = folder.url.appendingPathComponent(UUID().uuidString)
  try Data(#"{"version":2,"proc"#.utf8).write(to: partial)
  #expect(try journal.load() == record)
  try journal.save(RecoveryRecord([third]))
  #expect(try journal.load() == RecoveryRecord([third]))
}

private struct DiskFull: Error {}

@Test(arguments: FileJournal.Step.allCases)
func diskErrorLeavesOneWholeRecordAndCanBeRetried(_ step: FileJournal.Step) throws {
  let before = RecoveryRecord([first, third])
  for after in [RecoveryRecord([third]), RecoveryRecord()] {
    let folder = try Folder()
    let journal = FileJournal(directory: folder.url)
    try journal.save(before)
    var reached = false
    let failing = FileJournal(directory: folder.url) {
      if $0 == step { throw DiskFull() }
    }
    do { try failing.save(after) } catch is DiskFull { reached = true }
    #expect(
      reached
        == (after.isEmpty ? step != .create && step != .write && step != .replace : step != .remove)
    )
    // Only the last step can fail after the change is visible.
    #expect(try journal.load() == (reached && step != .commit ? before : after))
    #expect(try folder.contents().count == (try journal.load().isEmpty ? 0 : 1))
    try journal.save(after)
    #expect(try journal.load() == after)
  }
}

@Test func realFileErrorsAreReported() throws {
  let folder = try Folder()
  let journal = FileJournal(directory: folder.url)
  try journal.save(RecoveryRecord())
  #expect(try folder.contents().isEmpty)
  try journal.save(RecoveryRecord([first]))
  let manager = FileManager.default
  try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.url.path)
  #expect(throws: POSIXError.self) { try journal.save(RecoveryRecord([third])) }
  #expect(throws: POSIXError.self) { try journal.save(RecoveryRecord()) }
  try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.url.path)
  #expect(try journal.load() == RecoveryRecord([first]))
  try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.file.path)
  #expect(throws: RecoveryError.unreadable) { try journal.load() }
  #expect(throws: RecoveryError.unreadable) { try journal.save(RecoveryRecord()) }
  try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folder.file.path)
  #expect(try journal.load() == RecoveryRecord([first]))
  let gone = FileJournal(directory: folder.url.appendingPathComponent("missing"))
  #expect(throws: POSIXError.self) { try gone.save(RecoveryRecord([first])) }
}
