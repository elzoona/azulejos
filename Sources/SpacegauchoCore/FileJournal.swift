import Foundation

public struct FileJournal: Journal, Sendable {
  private let file: URL
  public init(directory: URL) {
    file = directory.appendingPathComponent("restore.json")
  }

  public func load() throws -> Session? {
    do {
      let session = try JSONDecoder().decode(Session.self, from: Data(contentsOf: file))
      guard session.process.pid > 0, !session.originals.isEmpty,
        Set(session.originals.map(\.id)).count == session.originals.count,
        session.originals.allSatisfy({
          $0.id != 0 && $0.frame.size.width > 0 && $0.frame.size.height > 0
        })
      else { throw MoveError.invalid }
      return session
    } catch CocoaError.fileReadNoSuchFile { return nil }
  }

  public func save(_ session: Session?) throws {
    let directory = file.deletingLastPathComponent()
    let fd = open(directory.path, O_RDONLY | O_DIRECTORY)
    guard fd >= 0 else { throw MoveError.failed }
    defer { close(fd) }
    if let session {
      let temporary = directory.appendingPathComponent(UUID().uuidString)
      let raw = open(temporary.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
      guard raw >= 0 else { throw MoveError.failed }
      defer { unlink(temporary.path) }
      let handle = FileHandle(fileDescriptor: raw, closeOnDealloc: true)
      try handle.write(contentsOf: JSONEncoder().encode(session))
      try handle.synchronize()
      try handle.close()
      guard rename(temporary.path, file.path) == 0 else { throw MoveError.failed }
    } else {
      try FileManager.default.removeItem(at: file)
    }
    guard fsync(fd) == 0 else { throw MoveError.failed }
  }
}
