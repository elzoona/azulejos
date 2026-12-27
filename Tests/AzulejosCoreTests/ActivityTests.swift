import AppKit
import ApplicationServices
import AzulejosCore
import Foundation
import Testing

@testable import Azulejos

@MainActor
@Test func failedSnapshotIsCopyableAfterAnotherEvent() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = Manager(
    folder: folder,
    snapshot: { _ in
      try AccessError.check(.cannotComplete, "AXUIElementCopyAttributeValue(AXWindows)")
      return WindowRead(.incomplete)
    },
    running: {
      [AppEntry(process: .init(pid: 1, launchedAt: 1), name: "Example", bundle: "test.example")]
    }, screens: { Screen().displays })
  await model.preview()?.value
  #expect(model.plan.isEmpty)
  #expect(model.unreadable.count == 1)
  let line = try #require(model.activity.latestError)
  #expect(line.contains("Preview (Example) — "))
  #expect(line.contains("AXUIElementCopyAttributeValue(AXWindows)"))
  #expect(line.contains("kAXErrorCannotComplete (-25204)"))
  model.activity.record("Another event")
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
