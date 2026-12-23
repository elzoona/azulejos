import AppKit
import ApplicationServices
import Foundation
import Testing

@testable import Spacegaucho

@MainActor
@Test func failedSnapshotIsCopyableAfterAnotherEvent() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = Manager(
    folder: folder,
    snapshot: { _ in
      try AccessError.check(.cannotComplete, "AXUIElementCopyAttributeValue(AXWindows)")
      return .incomplete
    })
  model.apps[.init(pid: 1, launchedAt: 1)] = "Example"
  model.selection = .init(pid: 1, launchedAt: 1)
  await model.preview()?.value
  #expect(!model.hasPreview)
  let line = try #require(model.activity.latestError)
  #expect(line.contains("Preview (Example) — "))
  #expect(line.contains("AXUIElementCopyAttributeValue(AXWindows)"))
  #expect(line.contains("kAXErrorCannotComplete (-25204)"))
  model.selection = nil
  await model.preview()?.value
  #expect(model.activity.latestError == line)
  #expect(model.activity.transcript.contains(line))
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  model.activity.copy(line, to: board)
  #expect(board.string(forType: .string) == line)
}

@MainActor
@Test func activityIsBoundedAndDoesNotCopyErrorPayloads() {
  let log = ActivityLog()
  log.failure(
    "Restore",
    NSError(domain: "sensitive", code: 34, userInfo: [NSLocalizedDescriptionKey: "sensitive"]))
  #expect(!log.transcript.contains("sensitive"))
  for index in 0..<250 { log.record("Event \(index)") }
  #expect(log.entries.count == 200)
  #expect(log.latestError == nil)
  log.clear()
  #expect(log.transcript.isEmpty)
}
