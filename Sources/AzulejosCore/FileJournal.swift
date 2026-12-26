import Foundation

/// One private JSON file. A reader sees the previous record or the next one, never a mixture.
public struct FileJournal: Journal, Sendable {
  /// Everything in a save that the disk can refuse.
  enum Step: CaseIterable, Sendable { case create, write, replace, remove, commit }

  private struct Contents: Codable {
    static let current = 2
    var version = current
    let processes: [Session]

    init(_ record: RecoveryRecord) { processes = record.sessions }

    init(from decoder: Decoder) throws {
      let keys = try decoder.container(keyedBy: CodingKeys.self)
      guard keys.contains(.version) else {
        // The first format was a single process without a version.
        processes = [try Session(from: decoder)]
        return
      }
      version = try keys.decode(Int.self, forKey: .version)
      // Read nothing else, because another version can mean anything by it.
      guard version == Self.current else { throw RecoveryError.unknownVersion(version) }
      processes = try keys.decode([Session].self, forKey: .processes)
    }
  }

  private let directory: URL
  private let file: URL
  /// Lets tests fail each step.
  private let before: @Sendable (Step) throws -> Void

  public init(directory: URL) { self.init(directory: directory, before: { _ in }) }

  init(directory: URL, before: @escaping @Sendable (Step) throws -> Void) {
    self.directory = directory
    file = directory.appendingPathComponent("restore.json")
    self.before = before
  }

  public func load() throws -> RecoveryRecord {
    let data: Data
    do { data = try Data(contentsOf: file) } catch CocoaError.fileReadNoSuchFile {
      return RecoveryRecord()
    } catch { throw RecoveryError.unreadable }
    let record: RecoveryRecord
    do {
      record = RecoveryRecord(try JSONDecoder().decode(Contents.self, from: data).processes)
    } catch let error as RecoveryError { throw error } catch { throw RecoveryError.damaged }
    // Nothing is saved without a window, so an empty record has lost something.
    guard record.isValid, !record.isEmpty else { throw RecoveryError.invalid }
    return record
  }

  public func save(_ record: RecoveryRecord) throws {
    try replace(try load(), with: record)
  }

  public func replace(_ saved: RecoveryRecord, with record: RecoveryRecord) throws {
    guard record.isValid else { throw RecoveryError.invalid }
    let folder = open(directory.path, O_RDONLY | O_DIRECTORY)
    guard folder >= 0 else { throw Self.failure() }
    defer { close(folder) }
    // Stage slow writes outside the lock. Serialize the comparison and mutation
    // across file adapters, including when restore.json does not exist yet.
    func verify() throws {
      guard flock(folder, LOCK_EX) == 0 else { throw Self.failure() }
      guard try load() == saved else { throw MoveError.stale }
    }
    if !record.isEmpty {
      try replace(with: JSONEncoder.forFiles.encode(Contents(record)), verify: verify)
    } else if !saved.isEmpty {
      try before(.remove)
      try verify()
      guard unlink(file.path) == 0 else { throw Self.failure() }
    } else {
      try verify()
    }
    try before(.commit)
    guard fsync(folder) == 0 else { throw Self.failure() }
  }

  private func replace(with data: Data, verify: () throws -> Void) throws {
    let temporary = directory.appendingPathComponent(UUID().uuidString)
    try before(.create)
    let raw = open(temporary.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
    guard raw >= 0 else { throw Self.failure() }
    defer { unlink(temporary.path) }
    let handle = FileHandle(fileDescriptor: raw, closeOnDealloc: true)
    try before(.write)
    try handle.write(contentsOf: data)
    try handle.synchronize()
    try handle.close()
    try before(.replace)
    try verify()
    guard rename(temporary.path, file.path) == 0 else { throw Self.failure() }
  }

  private static func failure() -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
}
