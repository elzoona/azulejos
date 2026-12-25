import Foundation

/// A folder that had the state before `~/.config/azulejos`: that of the preview in Application Support,
/// and the one under its earlier name, Spacegaucho.
public enum EarlierFolder {
  /// The record of originals goes first, because it matters most if this is interrupted.
  static let files = ["restore.json", "settings.json", "places.json"]

  /// Moves the files that `folder` does not have yet. The caller holds the lock of `folder`.
  /// Returns the held lock of the earlier folder, so that both apps never manage windows at once.
  /// Reserve even a missing folder so a later launch cannot take a separate lock.
  public static func adopt(_ earlier: URL, into folder: URL) throws -> Int32? {
    let manager = FileManager.default
    do {
      try manager.createDirectory(
        at: earlier, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    } catch { throw RecoveryError.unreadable }
    let lock = open(
      earlier.appendingPathComponent("session.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard lock >= 0 else { throw RecoveryError.unreadable }
    do {
      guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw RecoveryError.inUse }
      for name in files {
        let source = earlier.appendingPathComponent(name)
        let target = folder.appendingPathComponent(name)
        guard manager.fileExists(atPath: source.path) else { continue }
        if manager.fileExists(atPath: target.path) {
          // Two sets of originals cannot be merged. Other files here are newer.
          if name == files[0] { throw RecoveryError.earlierRecord }
          continue
        }
        do { try manager.moveItem(at: source, to: target) } catch {
          throw RecoveryError.unreadable
        }
      }
      return lock
    } catch {
      close(lock)
      throw error
    }
  }
}
