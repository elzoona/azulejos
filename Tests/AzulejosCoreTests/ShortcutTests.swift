import AzulejosCore
import CoreGraphics
import Foundation
import Testing

@testable import Azulejos

private let american = Keyboard(layout: .american)
private let german = Keyboard(layout: .german, latin: .american)
private let russian = Keyboard(layout: .russian, latin: .american)

private func press(_ text: String, _ keyboard: Keyboard) -> Press? {
  ShortcutSettings(changes: ["fullscreen-layout": text]).resolve(on: keyboard).presses[.fullscreen]
}

// MARK: Shortcuts

@Test func defaultsAreDistinctAndWorkOnEveryKeyboard() {
  let expected: [Command: String] = [
    .move(.left): "⌃⌥←", .focus(.left): "⌃⌥⌘H", .focus(.down): "⌃⌥⌘J",
    .focus(.up): "⌃⌥⌘K", .focus(.right): "⌃⌥⌘L", .sendPrevious: "⌃⌥⌘←", .sendNext: "⌃⌥⌘→",
    .fullscreen: "⌃⌥↩", .larger: "⌃⌥=", .smaller: "⌃⌥-", .balance: "⌃⌥⌫", .makeMain: "⌃⌥⌘↩",
    .reload: "⌃⌥⌘R", .stop: "⌃⌥⌘⎋",
  ]
  for (command, symbols) in expected {
    #expect(ShortcutSettings.defaults[command]?.symbols == symbols)
  }
  for keyboard in [american, german, russian] {
    let (presses, problems) = ShortcutSettings().resolve(on: keyboard)
    #expect(problems.isEmpty)
    #expect(Set(presses.keys) == Set(ShortcutSettings.defaults.keys))
    #expect(Set(presses.values).count == presses.count)
  }
  // The settings pane lists these, so each of them can be changed there.
  #expect(Set(ShortcutSettings.defaults.keys).isSubset(of: Command.assignable))
  // Every command that can be assigned has its own word.
  #expect(Set(Command.assignable.map(\.word)).count == Command.assignable.count)
}

@Test func chordsAreReadAsTheyAreWritten() {
  for chord in ShortcutSettings.defaults.values { #expect(Chord(chord.text) == chord) }
  #expect(Chord("control+option+plus")?.key == .character("+"))
  #expect(Chord("Control + Option + K")?.text == "control+option+k")
  for text in ["", "control+", "control+control+a", "hyper+a", "control+ab", "+", "control++"] {
    #expect(Chord(text) == nil, "\(text)")
  }
  #expect(Chord(code: 0x7B, plain: "\u{F702}", modifiers: .control)?.text == "control+left")
  #expect(Chord(code: 0x06, plain: "Y", modifiers: .option)?.text == "option+y")
  #expect(Chord(code: 0x06, plain: "y", modifiers: .shift) == nil, "It would be lost for typing")
  #expect(Chord(code: 0x7A, plain: nil, modifiers: [])?.text == "f1")
}

/// Reference issues #783 and #974.
@Test func characterKeysFollowTheInputSource() {
  #expect(press("control+option+z", american)?.code == 0x06)
  #expect(press("control+option+z", german)?.code == 0x10)
  // There the key needs Shift, which the user presses without being told.
  #expect(
    press("control+option+/", german) == Press(code: 0x1A, modifiers: [.control, .option, .shift]))
  #expect(press("control+option+/", american) == Press(code: 0x2C, modifiers: [.control, .option]))
  // A Latin letter is where the Latin layout has it, and punctuation that is nowhere keeps its key.
  #expect(press("control+option+t", russian)?.code == 0x11)
  #expect(press("control+option+;", Keyboard(layout: .russian))?.code == 0x29)
  #expect(press("control+option+t", Keyboard(layout: .russian)) == nil)
  // The keypad has the same characters.
  #expect(press("control+option+=", american)?.code == 0x18)
}

@Test func aChordNeededForTypingIsReportedAndNotTaken() {
  let settings = ShortcutSettings(changes: [
    "fullscreen-layout": "option+l", "float": "option+shift+7",
  ])
  let onGerman = settings.resolve(on: german)
  #expect(onGerman.problems == [.fullscreen: .types("@"), .float: .types("\\")])
  #expect(onGerman.presses[.fullscreen] == nil && onGerman.presses[.float] == nil)
  #expect(settings.resolve(on: american).problems == [.fullscreen: .types("¬")])
  // Arrows and Space type nothing that is worth keeping.
  let harmless = ShortcutSettings(changes: [
    "fullscreen-layout": "option+left", "float": "option+space",
  ])
  #expect(harmless.resolve(on: american).problems.isEmpty)
}

@Test func oneBadBindingCostsOnlyItself() {
  let settings = ShortcutSettings(changes: [
    "fullscreen-layout": "nonsense", "float": "control+option+left", "turn": "k", "balance": "",
    "later": "f5",
  ])
  let (presses, problems) = settings.resolve(on: american)
  #expect(
    problems == [
      .fullscreen: .unreadable("nonsense"), .turn: .needsModifier, .move(.left): .taken(.float),
    ])
  #expect(presses[.float]?.code == 0x7B, "The user's choice goes before a default")
  #expect(presses[.balance] == nil)
  #expect(presses.count == ShortcutSettings.defaults.count - 4)
  #expect(settings.unknown == ["later"])
  let system = Keyboard(
    layout: .american, system: [Press(code: 0x7B, modifiers: [.control, .option])])
  let warned = ShortcutSettings().resolve(on: system)
  #expect(warned.problems == [.move(.left): .system])
  #expect(warned.presses[.move(.left)] != nil, "macOS does not say whether it would keep the key")
}

@Test func changesAreSetAndReset() {
  var settings = ShortcutSettings()
  settings.set(nil, for: .fullscreen)
  #expect(settings.chord(for: .fullscreen) == nil && settings.isChanged(.fullscreen))
  settings.set(Chord("f5"), for: .stop)
  #expect(settings.chord(for: .stop)?.symbols == "F5")
  settings.reset(.fullscreen)
  #expect(settings.chord(for: .fullscreen) == ShortcutSettings.defaults[.fullscreen])
  // Choosing the default again is no change.
  settings.set(ShortcutSettings.defaults[.stop], for: .stop)
  #expect(settings == ShortcutSettings())
}

@Test func shortcutsAreSavedWithMistakesInPlace() throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  let file = SettingsFile(directory: folder)
  let url = folder.appendingPathComponent("settings.json")
  let text = """
    {"version":1,"layout":"rows","gap":4,"shortcuts":{"fullscreen-layout":"control+option+k","float":7,\
    "turn":"what","new":"f5","balance":""}}
    """
  try Data(text.utf8).write(to: url)
  var saved = try #require(try file.load())
  #expect(saved.arranged.layout == .rows)
  #expect(saved.shortcuts.chord(for: .fullscreen)?.symbols == "⌃⌥K")
  #expect(saved.shortcuts.resolve(on: american).problems[.turn] == .unreadable("what"))
  #expect(saved.shortcuts.resolve(on: american).problems[.float] != nil)
  saved.shortcuts.reset(.float)
  try file.save(saved)
  #expect(try file.load() == saved)
  #expect(saved.shortcuts.changes["turn"] == "what" && saved.shortcuts.changes["new"] == "f5")
  try Data(#"{"version":1,"layout":"rows","gap":4,"shortcuts":5}"#.utf8).write(to: url)
  #expect(throws: SettingsError.self) { try file.load() }
}

// MARK: Host

@MainActor
@Test(hostTestLimit)
func aRefusedShortcutIsNamedAndTilingStillStartsAndStops() async throws {
  let worker = Worker(visible: [1, 2, 3])
  let session = try await AutomaticSession(worker, refused: [.stop, .float])
  defer { session.remove() }
  let manager = session.manager
  #expect(manager.automatic)
  #expect(Set(manager.shortcutProblems.keys) == [.stop, .float])
  #expect(manager.shortcutProblems[.stop]?.explanation.contains("Rectangle") == true)
  #expect(manager.working(.stop) == nil && manager.working(.fullscreen) != nil)
  let log = manager.activity.entries.map(\.line).joined(separator: "\n")
  #expect(log.contains("Stop and restore") && log.contains("Float or return"))
  #expect(session.keys.presses[.fullscreen] != nil && session.keys.presses[.stop] == nil)
  try #require(await worker.reached() == .tick)
  worker.release()
  _ = await session.time.idle()
  // The window and the menu bar.
  manager.perform(.stop)
  try #require(await worker.reached() == .restore)
  await session.releaseAndFinish()
  #expect(worker.fake.frames == Fake().frames)
  #expect(manager.shortcutProblems.isEmpty, "Nothing is registered any more")
}

@MainActor
@Test(hostTestLimit)
func shortcutsFollowTheKeyboardAndTheSettings() async throws {
  let worker = Worker(visible: [1, 2, 3])
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  let (manager, keys) = (session.manager, session.keys)
  manager.setShortcut(Chord("control+option+z"), for: .fullscreen)
  #expect(keys.presses[.fullscreen]?.code == 0x06)
  session.keyboard.keyboard = german
  session.keyboard.changed?()
  #expect(keys.presses[.fullscreen]?.code == 0x10)
  manager.setShortcut(Chord("option+l"), for: .fullscreen)
  #expect(keys.presses[.fullscreen] == nil)
  #expect(manager.shortcutProblems == [.fullscreen: .types("@")])

  // The key that is being recorded must not act.
  let recorder = Recorder()
  recorder.start(.fullscreen, manager)
  #expect(keys.action == nil)
  recorder.press(code: 0x28, plain: "k", modifiers: [], manager)
  #expect(recorder.command == .fullscreen, "It cannot be a shortcut")
  recorder.press(code: 0x28, plain: "k", modifiers: [.control, .option], manager)
  #expect(recorder.command == nil)
  #expect(keys.presses[.fullscreen]?.code == 0x28)
  #expect(keys.action != nil)
  recorder.start(.fullscreen, manager)
  recorder.press(code: 0x35, plain: nil, modifiers: [], manager)
  #expect(manager.keys.chord(for: .fullscreen)?.symbols == "⌃⌥K")
  manager.resetShortcuts()
  #expect(manager.keys == ShortcutSettings())

  try #require(await worker.reached() == .tick)
  worker.release()
  _ = await session.time.idle()
  keys.action?(.stop)
  try #require(await worker.reached() == .restore)
  await session.releaseAndFinish()
}

@MainActor
@Test(hostTestLimit)
func secureInputIsShownAndEnds() async throws {
  let worker = Worker(visible: [1, 2, 3])
  let session = try await AutomaticSession(worker)
  defer { session.remove() }
  let manager = session.manager
  func pass() async throws {
    try #require(await worker.reached() == .tick)
    worker.release()
    _ = await session.time.idle()
  }
  try await pass()
  #expect(!manager.isInputSecure)
  session.desktop.secure = true
  session.time.advance(by: .seconds(2))
  try await pass()
  #expect(manager.isInputSecure)
  let registrations = session.keys.registrations
  session.desktop.secure = false
  session.time.advance(by: .seconds(2))
  try await pass()
  #expect(!manager.isInputSecure)
  #expect(session.keys.registrations == registrations + 1)
  session.keys.action?(.stop)
  try #require(await worker.reached() == .restore)
  await session.releaseAndFinish()
}

@MainActor
@Test func closingTheWindowDoesNotEndTheApp() throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
  let delegate = Delegate(manager: manager) { _ in }
  #expect(!delegate.applicationShouldTerminateAfterLastWindowClosed(.shared))
}
