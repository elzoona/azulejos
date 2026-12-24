import Foundation
import SpacegauchoCore
import Testing

@testable import Spacegaucho

@MainActor
private func withFolder(_ body: (URL, URL) throws -> Void) throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try body(folder, folder.appendingPathComponent("settings.json"))
}

@MainActor
@Test func settingsStartWithDefaultsAndSurviveRelaunch() throws {
  try withFolder { folder, file in
    do {
      let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
      #expect(manager.layout == .dwindle)
      #expect(manager.gap == 8)
      #expect(try SettingsFile(directory: folder).load() == SavedSettings())
      manager.layout = .rows
      manager.gap = 12
      let duplicate = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
      #expect(duplicate.blocked)
      duplicate.gap = 30
    }
    let text = try String(contentsOf: file, encoding: .utf8)
    #expect(text.contains("\"layout\" : \"rows\""))
    let restarted = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
    #expect(restarted.layout == .rows)
    #expect(restarted.gap == 12)
  }
}

@MainActor
@Test(arguments: [
  "bad", #"{"version":2,"layout":"rows","gap":12}"#, #"{"version":1,"layout":"spiral","gap":12}"#,
  #"{"version":1,"layout":"rows","gap":49}"#, #"{"version":1,"layout":"rows","gap":-1}"#,
  #"{"version":1,"layout":"rows","layouts":{"a":"spiral"},"gap":1}"#,
])
func invalidSettingsUseDefaultsAndStayUntouched(_ text: String) throws {
  try withFolder { folder, file in
    try Data(text.utf8).write(to: file)
    let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
    #expect(!manager.blocked)
    #expect(manager.layout == .dwindle)
    #expect(manager.gap == 8)
    #expect(manager.activity.latestError?.contains("settings.json") == true)
    manager.gap = 20
    #expect(try String(contentsOf: file, encoding: .utf8) == text)
  }
}
