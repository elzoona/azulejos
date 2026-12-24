import AzulejosCore
import Foundation
import Testing

@testable import Azulejos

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

/// Dotfile managers can put a link here. Replacing it would detach the copy that is backed up.
@Test @MainActor func savingKeepsALinkToTheSettings() throws {
  try withFolder { folder, file in
    let dotfiles = folder.appendingPathComponent("dotfiles.json")
    try Data(#"{"version":1,"layout":"rows","gap":12}"#.utf8).write(to: dotfiles)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: dotfiles)
    let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
    manager.gap = 20
    #expect(
      try FileManager.default.destinationOfSymbolicLink(atPath: file.path) == dotfiles.path)
    #expect(try String(contentsOf: dotfiles, encoding: .utf8).contains("\"gap\" : 20"))
  }
}

@Test @MainActor func onlySmallUtilitiesFloatUntilTheUserDecides() throws {
  try withFolder { folder, file in
    try Data(#"{"version":1,"layout":"rows","gap":12}"#.utf8).write(to: file)
    do {
      let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
      #expect(manager.rule(for: "com.apple.calculator") == .float)
      #expect(manager.rule(for: "com.apple.stickies") == .float)
      #expect(manager.rule(for: "com.apple.systempreferences") == .tile)
      manager.setRule(.tile, for: "com.apple.calculator")
      manager.setRule(.float, for: "test.Player")
      manager.setRule(.leave, for: "test.Editor")
    }
    let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
    #expect(manager.rule(for: "com.apple.Calculator") == .tile)
    #expect(manager.rule(for: "test.player") == .float)
    #expect(manager.rule(for: "test.editor") == .leave)
    #expect(manager.rule(for: "com.apple.Stickies") == .float)
    for bundle in ["com.apple.calculator", "test.player", "test.editor"] {
      #expect(manager.choice.isChanged(bundle))
      manager.resetRule(for: bundle)
      #expect(!manager.choice.isChanged(bundle))
    }
    #expect(manager.choice == AppChoice())
  }
}

/// An empty list is a decision too.
@Test @MainActor func noDefaultFloatComesBack() throws {
  try withFolder { folder, _ in
    do {
      let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
      for bundle in AppChoice.utilities { manager.setRule(.tile, for: bundle) }
    }
    let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
    #expect(manager.choice.floating.isEmpty)
  }
}

@Test @MainActor func settingsListRunningAppsAndThoseWithARule() throws {
  try withFolder { folder, _ in
    let app = AppEntry(
      process: ProcessIdentity(pid: 1, launchedAt: 1), name: "Zed", bundle: "test.Zed")
    let bare = AppEntry(
      process: ProcessIdentity(pid: 2, launchedAt: 1), name: "bare", bundle: nil)
    let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [app, app, bare] })
    manager.setRule(.leave, for: "test.gone")
    let known: (String) -> InstalledApp? = {
      $0 == "com.apple.calculator" ? InstalledApp(name: "Calculator", url: nil) : nil
    }
    let rows = manager.ruleRows(installed: known)
    #expect(rows.map(\.name) == ["Calculator", "test.gone", "Zed"])
    #expect(rows.map(\.bundle) == ["com.apple.calculator", "test.gone", "test.zed"])
  }
}
