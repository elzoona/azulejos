import Foundation
import Testing

@testable import Azulejos
@testable import AzulejosCore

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

/// The Fullscreen layout is saved like any other, with the one to go back to.
@Test @MainActor func theLayoutBeforeFullscreenIsSaved() throws {
  try withFolder { folder, file in
    let settings = SettingsFile(directory: folder)
    var arranged = LayoutSettings(layout: .columns, layouts: ["a": .rows, "b": .fullscreen])
    arranged.apply(.displayLayout("a", .fullscreen))
    arranged.apply(.defaultLayout(.fullscreen))
    try settings.save(SavedSettings(arranged))
    let loaded = try #require(try settings.load()).arranged
    #expect(loaded == arranged)
    let display = Display(id: 1, area: CGRect(x: 0, y: 0, width: 900, height: 600), key: "a")
    #expect(loaded.layout(of: display) == .fullscreen && loaded.beneath(display) == .rows)
    // A mistake there costs only that.
    try Data(
      #"{"version":1,"layout":"rows","layouts":{"a":"fullscreen"},"gap":1,"beforeFullscreen":{"a":7}}"#
        .utf8
    ).write(to: file)
    let repaired = try #require(try settings.load()).arranged
    #expect(repaired.layout(of: display) == .fullscreen && repaired.beneath(display) == .rows)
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
      // It cannot be wider than about 740 points, so a tile would keep an empty strip.
      #expect(manager.rule(for: "com.apple.systempreferences") == .float)
      #expect(manager.rule(for: "com.apple.finder") == .tile)
      manager.setRule(.tile, for: "com.apple.calculator")
      manager.setRule(.float, for: "test.Player")
      manager.setRule(.ignore, for: "test.Editor")
    }
    let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
    #expect(manager.rule(for: "com.apple.Calculator") == .tile)
    #expect(manager.rule(for: "test.player") == .float)
    #expect(manager.rule(for: "test.editor") == .ignore)
    #expect(manager.rule(for: "com.apple.Stickies") == .float)
    for bundle in ["com.apple.calculator", "test.player", "test.editor"] {
      #expect(manager.choice.isChanged(bundle))
      manager.resetRule(for: bundle)
      #expect(!manager.choice.isChanged(bundle))
    }
    #expect(manager.choice == AppChoice())
  }
}

/// A saved list is complete only for the defaults that its version had.
@Test(arguments: [#"["com.apple.stickies"]"#, "[]"])
@MainActor func aNewDefaultFloatReachesSavedSettingsOnce(_ floating: String) throws {
  try withFolder { folder, file in
    let settings = "com.apple.systempreferences"
    func write(_ rest: String) throws {
      try Data(#"{"version":1,"layout":"rows","gap":12,"floating":\#(floating)\#(rest)}"#.utf8)
        .write(to: file)
    }
    @MainActor func launched() -> Manager {
      Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
    }
    try write("")
    do {
      let manager = launched()
      #expect(manager.rule(for: settings) == .float)
      #expect(manager.rule(for: "com.apple.calculator") == .tile, "The user turned that one off")
      let saved = try #require(try SettingsFile(directory: folder).load())
      #expect(saved.choice == manager.choice, "The file says what is in force")
      #expect(try String(contentsOf: file, encoding: .utf8).contains(settings))
    }
    do {
      let manager = launched()
      #expect(manager.rule(for: settings) == .float)
      manager.setRule(.tile, for: settings)
    }
    #expect(launched().rule(for: settings) == .tile, "It does not come back")
    // A reload takes the file as it is and does not write it.
    do {
      let manager = launched()
      try write("")
      let text = try String(contentsOf: file, encoding: .utf8)
      manager.perform(.reload)
      #expect(manager.rule(for: settings) == .tile)
      #expect(try String(contentsOf: file, encoding: .utf8) == text)
    }
    // Whoever decided about it before keeps that.
    try write(#","included":["com.apple.SystemPreferences"]"#)
    #expect(launched().rule(for: settings) == .tile)
    try write(#","excluded":["com.apple.systempreferences"]"#)
    #expect(launched().rule(for: settings) == .ignore)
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

@Test @MainActor func whatTheMenuShowsIsSavedAndAMistakeCostsNothingElse() throws {
  try withFolder { folder, file in
    do {
      let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
      #expect(manager.menuShows == .floats && manager.whenQuitting == .restore)
      manager.gap = 20
      #expect(try !String(contentsOf: file, encoding: .utf8).contains("menuWindows"))
      #expect(try !String(contentsOf: file, encoding: .utf8).contains("whenQuitting"))
      manager.menuShows = .hidden
      manager.whenQuitting = .leave
    }
    do {
      let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
      #expect(manager.menuShows == .hidden && manager.whenQuitting == .leave)
    }
    try Data(#"{"version":1,"layout":"rows","gap":12,"menuWindows":3,"whenQuitting":"no"}"#.utf8)
      .write(to: file)
    let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
    #expect(
      manager.menuShows == .floats && manager.whenQuitting == .restore && manager.gap == 12
        && manager.savesSettings)
  }
}

private let known: @Sendable (String) -> InstalledApp? = {
  $0 == "com.apple.calculator"
    ? InstalledApp(name: "Calculator", url: URL(filePath: "/Calculator.app")) : nil
}
private func entry(_ pid: Int32, _ name: String, _ bundle: String?) -> AppEntry {
  AppEntry(process: ProcessIdentity(pid: pid, launchedAt: 1), name: name, bundle: bundle)
}

@Test @MainActor func settingsListOnlyTheExceptions() throws {
  try withFolder { folder, _ in
    let zed = entry(1, "Zed", "test.Zed")
    let edit = entry(2, "Edit", "test.edit")
    let manager = Manager(
      folder: folder, keyboard: FakeKeyboard(), running: { [zed, edit, entry(3, "bare", nil)] })
    #expect(manager.exceptions(installed: known).isEmpty)
    #expect(manager.defaultFloats(installed: known).map(\.name) == ["Calculator"])
    #expect(manager.addableApps.map(\.name) == ["Edit", "Zed"])

    manager.setRule(.ignore, for: "test.gone")
    manager.addException("test.Zed")
    #expect(manager.rule(for: "test.zed") == .float)
    #expect(manager.exceptions(installed: known).map(\.name) == ["test.gone", "Zed"])
    #expect(manager.addableApps.map(\.name) == ["Edit"])
    manager.addException("test.gone")
    #expect(manager.rule(for: "test.gone") == .ignore, "Adding it again changes nothing")

    // Without its rule an app is like all others.
    manager.resetRule(for: "test.gone")
    manager.resetRule(for: "test.zed")
    #expect(manager.exceptions(installed: known).isEmpty)
    #expect(manager.choice == AppChoice())

    // A utility that is tiled stays where it can be changed back.
    manager.setRule(.tile, for: "com.apple.calculator")
    #expect(manager.rule(for: "com.apple.calculator") == .tile)
    #expect(manager.exceptions(installed: known).isEmpty)
    #expect(manager.defaultFloats(installed: known).map(\.name) == ["Calculator"])
  }
}

@Test @MainActor func anOlderFileKeepsItsEffectAndListsWhatItExcludes() throws {
  try withFolder { folder, file in
    try Data(
      #"""
      {"version":1,"layout":"rows","gap":12,"newApps":true,
      "included":["test.on","test.floats"],"excluded":["test.off","test.gone"],
      "floating":["com.apple.stickies","test.floats"]}
      """#.utf8
    ).write(to: file)
    let running = [entry(1, "On", "test.on"), entry(2, "Off", "test.off")]
    let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { running })
    #expect(running.map(manager.isIncluded) == [true, false])
    #expect(
      manager.exceptions(installed: known).map(\.bundle) == [
        "test.off", "test.floats", "test.gone",
      ])
    #expect(manager.rule(for: "test.floats") == .float && manager.rule(for: "test.off") == .ignore)
    #expect(manager.rule(for: "com.apple.calculator") == .tile)
    manager.gap = 20
    let saved = try #require(try SettingsFile(directory: folder).load())
    #expect(saved.choice.included == ["test.floats", "test.on"])
    #expect(saved.choice.excluded == ["test.gone", "test.off"])
  }
}

@Test @MainActor func withoutNewAppsTheListHasEveryDecisionAndAWayBack() throws {
  try withFolder { folder, file in
    try Data(
      #"""
      {"version":1,"layout":"rows","gap":12,"newApps":false,"included":["test.on"],
      "excluded":["test.off"]}
      """#.utf8
    ).write(to: file)
    let running = [
      entry(1, "On", "test.on"), entry(2, "Off", "test.off"), entry(3, "Other", "test.other"),
      entry(4, "bare", nil),
    ]
    let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { running })
    #expect(running.map(manager.isIncluded) == [true, false, false, false])
    #expect(manager.exceptions(installed: known).map(\.name) == ["Off", "On"])
    #expect(manager.defaultFloats(installed: known).isEmpty, "They are ignored like all others")
    #expect(manager.addableApps.map(\.name) == ["Other"])
    manager.addException("test.other")
    #expect(manager.rule(for: "test.other") == .tile)
    manager.resetRule(for: "test.other")
    #expect(manager.rule(for: "test.other") == .ignore)

    manager.tileByDefault()
    #expect(running.map(manager.isIncluded) == [true, false, true, true])
    #expect(manager.exceptions(installed: known).map(\.name) == ["Off"])
  }
}

/// Only what the default does not give is saved, and what runs now stays as it is.
@Test @MainActor func changingTheDefaultSavesNoChoiceThatNobodyMade() throws {
  try withFolder { folder, _ in
    let running = [entry(1, "A", "test.a"), entry(2, "B", "test.b"), entry(3, "bare", nil)]
    let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { running })
    manager.includeNewApps(true)
    #expect(manager.choice == AppChoice())
    manager.setRule(.ignore, for: "test.b")
    manager.includeAll(false)
    #expect(!running.contains(where: manager.isIncluded))
    #expect(manager.choice == AppChoice(newApps: false, excluded: ["test.b"]))
    manager.includeAll(true)
    #expect(running.allSatisfy(manager.isIncluded))
    #expect(manager.choice == AppChoice())

    manager.setRule(.ignore, for: "test.b")
    manager.includeNewApps(false)
    #expect(running.map(manager.isIncluded) == [true, false, true])
    #expect(
      manager.choice == AppChoice(newApps: false, included: ["test.a"], excluded: ["test.b"]))
    manager.includeNewApps(true)
    #expect(running.map(manager.isIncluded) == [true, false, true])
  }
}

/// Only the kinds that the user tiles are in the file. So one that a later version adds floats.
@Test @MainActor func tiledKindsAreSavedAndAMistakeCostsNothingElse() throws {
  try withFolder { folder, file in
    @MainActor func launched() -> Manager {
      Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
    }
    do {
      let manager = launched()
      #expect(WindowKind.allCases.allSatisfy(manager.floats))
      manager.gap = 20
      #expect(try !String(contentsOf: file, encoding: .utf8).contains("tiledWindows"))
      manager.float(.finderCopy, false)
    }
    do {
      let manager = launched()
      #expect(!manager.floats(.finderCopy) && manager.floats(.update))
      manager.float(.finderCopy, true)
      #expect(try !String(contentsOf: file, encoding: .utf8).contains("tiledWindows"))
    }
    try Data(#"{"version":1,"layout":"rows","gap":12,"tiledWindows":["appUpdate","odd",3]}"#.utf8)
      .write(to: file)
    let manager = launched()
    #expect(!manager.floats(.update) && manager.floats(.finderCopy) && manager.gap == 12)
    let errors = manager.activity.entries.filter(\.isError).map(\.line)
    #expect(errors.count == 2 && errors.contains { $0.contains("“odd”") })
    // What is wrong stays in the file, as a later version may know it.
    manager.float(.update, true)
    let saved = try #require(try SettingsFile(directory: folder).load())
    #expect(saved.choice.tiledKinds.isEmpty && saved.badWindows == ["odd", "3"])
  }
}

// MARK: Reload

@Test @MainActor func aReloadReportsEachMistakeAndKeepsTheRest() throws {
  try withFolder { folder, file in
    let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
    let text = """
      {"version":1,"layout":"rows","gap":12,"mainApps":{"test.big":120,"test.good":60},\
      "shortcuts":{"turn":"what","dance":"f5","balance":""},"menuWindows":"nmaes","whenQuitting":3}
      """
    try Data(text.utf8).write(to: file)
    manager.perform(.reload)
    let errors = manager.activity.entries.filter(\.isError).map(\.line)
    for word in ["test.big", "“what”", "“dance”", "“nmaes”", "“3”"] {
      #expect(errors.count { $0.contains(word) } == 1, "\(word)")
    }
    #expect(errors.count == 5)
    #expect(manager.gap == 12 && manager.mainPercent("test.good") == 60)
    #expect(manager.menuShows == .floats && manager.whenQuitting == .restore)
    #expect(manager.keys.chord(for: .balance) == nil && !manager.settingsFailed)
    #expect(try String(contentsOf: file, encoding: .utf8) == text)
    // What is wrong stays until the user chooses something else.
    manager.menuShows = .names
    let saved = try #require(try SettingsFile(directory: folder).load())
    #expect(saved.menuWindows == .names && saved.badWords == ["whenQuitting": "3"])
    #expect(saved.shortcuts.changes["turn"] == "what" && saved.badMainApps["test.big"] == "120")
  }
}

/// A change in the app would write the whole file, and with it over what the user typed.
@Test(arguments: [
  #"{"version":1,"layout":"rows","gap":12}"#, #"{"version":1,"layout":"rows","#,
])
@MainActor func anEditThatWasNotReloadedIsNeverOverwritten(_ text: String) throws {
  try withFolder { folder, file in
    let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
    manager.gap = 20
    try Data(text.utf8).write(to: file)
    manager.gap = 30
    manager.menuShows = .hidden
    #expect(try String(contentsOf: file, encoding: .utf8) == text)
    #expect(manager.gap == 30 && manager.menuShows == .hidden && manager.settingsFailed)
    let errors = manager.activity.entries.filter { $0.isError && $0.line.contains("not reloaded") }
    #expect(errors.count == 1, "It is said once")

    // A reload takes the file, and from then on changes are saved again.
    let whole = #"{"version":1,"layout":"rows","gap":12}"#
    try Data(whole.utf8).write(to: file)
    manager.perform(.reload)
    #expect(manager.gap == 12 && manager.menuShows == .floats && !manager.settingsFailed)
    #expect(try String(contentsOf: file, encoding: .utf8) == whole)
    manager.gap = 24
    #expect(try SettingsFile(directory: folder).load()?.arranged.gap == 24)
  }
}

@Test @MainActor func aFileThatAppearedOrOnlyLooksNewIsToldApart() throws {
  try withFolder { folder, file in
    let settings = SettingsFile(directory: folder)
    #expect(try settings.load() == nil)
    try Data(#"{"version":1,"layout":"rows","gap":12}"#.utf8).write(to: file)
    #expect(throws: SettingsError.changed) { try settings.save(SavedSettings()) }
    var saved = try #require(try settings.load())
    // The same text again, as from a dotfile manager.
    try Data(contentsOf: file).write(to: file, options: .atomic)
    saved.arranged.gap = 20
    try settings.save(saved)
    #expect(try settings.load() == saved)
    // There is nothing to lose in a file that is gone.
    try FileManager.default.removeItem(at: file)
    try settings.save(saved)
    #expect(try settings.load() == saved)
  }
}

@Test @MainActor func aSecondCopyReloadsAndWritesNothing() throws {
  try withFolder { folder, file in
    let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
    let second = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
    let text = #"{"version":1,"layout":"rows","gap":12}"#
    try Data(text.utf8).write(to: file)
    second.perform(.reload)
    second.gap = 30
    #expect(second.activity.latestError?.contains("Reload settings") == true)
    #expect(try String(contentsOf: file, encoding: .utf8) == text)
    withExtendedLifetime(manager) {}
  }
}

@Test(arguments: [
  ("{\n\"version\":1,\n\"gap\":x}", "line 3"), ("{\"version\":1,", "complete JSON"),
  (#"{"version":1,"layout":"rows"}"#, "“gap” is missing"),
  (#"{"version":1,"layout":"rows","gap":"8"}"#, "“gap” has the wrong kind"),
  (#"{"version":1,"layout":"rows","gap":8,"layouts":{"a":3}}"#, "“layouts.a” has the wrong kind"),
  (#"{"version":2,"layout":"rows","gap":8}"#, "version 2"), ("[]", "the file has the wrong kind"),
  (#"{"version":1,"layout":"spiral","gap":8}"#, "“spiral”"),
  (#"{"version":1,"layout":"rows","gap":80}"#, "0 to 48"),
])
func aFileThatCannotBeUsedSaysWhy(_ text: String, _ reason: String) throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  try Data(text.utf8).write(to: folder.appendingPathComponent("settings.json"))
  do {
    _ = try SettingsFile(directory: folder).load()
    Issue.record("It was loaded")
  } catch SettingsError.wrong(let found) { #expect(found.contains(reason), "\(found)") }
}
