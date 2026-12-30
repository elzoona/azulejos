import AppKit
import AzulejosCore
import Carbon
import SwiftUI

@MainActor
final class Manager: ObservableObject {
  let activity = ActivityLog()
  let menuTitles = MenuTitles()
  let menuFocus = MenuFocus()
  @Published private(set) var menuFront: ProcessIdentity?
  private(set) var menuGeneration = UUID()
  typealias Snapshot = @Sendable (ProcessIdentity) throws -> WindowRead
  private let snapshot: Snapshot
  private let readFocus: @Sendable (ProcessIdentity) -> UInt32?
  /// Called on a background worker, which must not let the connection escape.
  typealias Connect =
    @Sendable (_ process: ProcessIdentity, _ restoring: Bool) throws -> any WindowConnection
  private let connect: Connect
  private let running: @MainActor () -> [AppEntry]
  private let frontmost: @MainActor () -> ProcessIdentity?
  private let activate: @MainActor (ProcessIdentity) -> Void
  private let screens: @MainActor () -> [Display]

  /// Every app that could be tiled.
  @Published private(set) var apps: [AppEntry] = []
  /// Kept after an app exits, for the log.
  private var names: [ProcessIdentity: String] = [:]
  @Published private(set) var choice = AppChoice()
  /// Decisions about apps without a bundle identifier.
  @Published private var unnamed: [ProcessIdentity: Bool] = [:]
  /// What the user chose. A running session follows through the command queue.
  @Published private var arranged = LayoutSettings()
  private var badMainApps: [String: String] = [:]
  /// What the menu shows of the windows.
  @Published var menuShows = MenuWindows.floats {
    didSet {
      guard menuShows != oldValue else { return }
      badWords["menuWindows"] = nil
      saveSettings()
    }
  }
  @Published var whenQuitting = QuitChoice.restore {
    didSet {
      guard whenQuitting != oldValue else { return }
      badWords["whenQuitting"] = nil
      saveSettings()
    }
  }
  private var badWords: [String: String] = [:]
  private var badWindows: [String] = []
  /// The user turned tiling off and the session is about to end.
  private var isStopping = false
  /// Whether a quit now leaves the windows in their tiles. After Stop they are restored anyway.
  var leavesWindows: Bool {
    whenQuitting == .leave && (automatic ? !isStopping : wantsTiling)
  }
  /// A preview is read or a restore is due, so the layout cannot change now.
  var fixesLayout: Bool { !automatic && (busy || !pending.isEmpty) }
  /// For displays without a layout of their own.
  var layout: TileLayout {
    get { arranged.layout }
    set { perform(.defaultLayout(newValue)) }
  }
  /// Also before the first preview and after a stop.
  var connected: [Display] { displays.isEmpty ? screens() : displays }
  /// Nil if the display follows the default.
  func ownLayout(of display: Display) -> TileLayout? { arranged.layouts[display.key] }
  var gap: CGFloat {
    get { arranged.gap }
    set { perform(.gap(newValue)) }
  }
  @Published private(set) var keys = ShortcutSettings()
  /// Shortcuts that do not work, and why. Refusals by macOS are known only while tiling is on.
  @Published private(set) var shortcutProblems: [Command: ShortcutProblem] = [:]
  /// macOS may withhold keys from us, for example while a password is typed.
  @Published private(set) var isInputSecure = false
  /// The previewed or running session.
  @Published private(set) var session = Automatic()
  /// What the last preview read. Windows of excluded apps are never in it.
  private var evidence: [(process: ProcessIdentity, read: WindowRead)] = []
  /// Included apps that the last preview or pass could not read.
  @Published private(set) var unreadable: Set<ProcessIdentity> = []
  @Published private(set) var displays: [Display] = []
  @Published var message = "Tiling is off."
  @Published var busy = false
  @Published var pending = RecoveryRecord()
  @Published var confirmed = false
  @Published private(set) var automatic = false
  /// The user wants tiling, also while something keeps it from starting.
  @Published private(set) var wantsTiling = false
  @Published private(set) var needsAccess = false
  /// The steps before a start that were tried and must not repeat at once.
  private var triedRestore = false
  private var triedPreview = false
  private var cancelWait: (@MainActor () -> Void)?
  /// Where the settings window is, and how often something asked to show it.
  @Published var tab = SettingsTab.general
  let settingsRequests = SettingsRequests()
  /// Failed passes in a row of each app that fails now.
  private var failing: [ProcessIdentity: Int] = [:]
  private var loop: ObservationLoop?
  private let worker = SerialWorker()
  private let time: any LoopTime
  private let sources: any ObservationSources
  private let held: @MainActor () -> Bool
  private let pointer: @MainActor () -> CGPoint
  private let windows: @MainActor () -> [WindowSample]
  private let showLanding: @MainActor (CGRect?) -> Void
  private let locked: @MainActor () -> Bool
  private let transition: @MainActor ([Display]) -> Spaces.Transition?
  private let presence: @MainActor (ProcessIdentity) -> Presence
  private let trusted: @MainActor () -> Bool
  private let askAccess: @MainActor () -> Void
  private let rival: @MainActor () -> String?
  private let shortcuts: any ShortcutRegistration
  private let keyboard: any KeyboardSource
  private let secureInput: @MainActor () -> Bool
  /// The app that last had the keyboard, other than this one.
  private var front: ProcessIdentity?
  @Published var blocked = false
  private(set) var restoreOnQuit = false
  /// A restore left windows alone only because they are on another Space.
  private var awaitsSpace = false
  @Published private(set) var hasPreview = false
  private var lock: Int32 = -1
  /// Keep earlier copies of the app from managing windows at the same time.
  private var earlierLocks: [Int32] = []
  /// Where all files are. It is a place that dotfile managers know.
  static let home = URL.homeDirectory.appending(
    path: ".config/azulejos", directoryHint: .isDirectory)
  /// Whether changes are lost, because the file could not be read or written.
  @Published private(set) var settingsFailed = false
  private let journal: FileJournal
  private let settings: SettingsFile
  let settingsURL: URL
  /// Off while the file is not the one in force, because it could not be loaded or was edited since, so
  /// nothing overwrites what the user typed. A second copy never saves.
  private(set) var savesSettings = false
  /// Valid settings are in force, or no file existed. Without them no app may be tiled, because the
  /// user may have excluded it.
  private(set) var knowsSettings = false
  /// Tiling was to start, but only the settings were missing.
  private var startsOnceLoaded = false
  /// Off if another copy has the files, or the recovery record blocks everything since the launch.
  private var opensSettings = false
  private let placesFile: PlacesFile
  /// The same for the places of windows.
  private var savesPlaces = false
  private var placesFailed = false
  /// As the last pass that counts left them.
  private var places = SavedPlaces()
  var quitting: (() -> Void)?

  deinit {
    if lock >= 0 { close(lock) }
    for held in earlierLocks { close(held) }
  }

  init(
    folder: URL = Manager.home,
    earlier: [URL] = [],
    shortcuts: any ShortcutRegistration = Shortcuts(),
    keyboard: any KeyboardSource = SystemKeyboard(),
    secureInput: @escaping @MainActor () -> Bool = { IsSecureEventInputEnabled() },
    snapshot: Snapshot? = nil,
    connect: Connect? = nil,
    running: @escaping @MainActor () -> [AppEntry] = { Desktop.apps() },
    frontmost: @escaping @MainActor () -> ProcessIdentity? = { Desktop.frontmost() },
    activate: @escaping @MainActor (ProcessIdentity) -> Void = { Desktop.activate($0) },
    screens: @escaping @MainActor () -> [Display] = { Desktop.screens() },
    time: any LoopTime = SystemTime(),
    sources: any ObservationSources = SystemSources(),
    held: @escaping @MainActor () -> Bool = { NSEvent.pressedMouseButtons != 0 },
    pointer: @escaping @MainActor () -> CGPoint = { Desktop.pointer() },
    windows: @escaping @MainActor () -> [WindowSample] = { Desktop.windows() },
    showLanding: @escaping @MainActor (CGRect?) -> Void = { LandingOutline.shared.show($0) },
    locked: @escaping @MainActor () -> Bool = { SessionState.locked() },
    transition: @escaping @MainActor ([Display]) -> Spaces.Transition? = { Spaces.transition($0) },
    presence: @escaping @MainActor (ProcessIdentity) -> Presence = { Presence($0) },
    trusted: @escaping @MainActor () -> Bool = { AXIsProcessTrusted() },
    askAccess: @escaping @MainActor () -> Void = { Desktop.askAccess() },
    rival: @escaping @MainActor () -> String? = { Desktop.rival() }
  ) {
    if let snapshot {
      readFocus = { try? snapshot($0).evidence.focused }
    } else {
      readFocus = { Accessibility.focusedWindow(of: $0) }
    }
    self.snapshot =
      snapshot ?? { [menuTitles] process in
        let connection = try Accessibility(process)
        connection.readMenuTitles(into: menuTitles)
        return WindowRead(connection)
      }
    let openConnection: Connect =
      connect ?? { [menuTitles] process, restoring in
        let connection = try Accessibility(process, restoring: restoring)
        if !restoring { connection.readMenuTitles(into: menuTitles) }
        return connection
      }
    self.connect = { [menuFocus] process, restoring in
      let connection = try openConnection(process, restoring)
      if !restoring { menuFocus.record(connection.evidence.focused, for: process) }
      return connection
    }
    self.running = running
    self.frontmost = frontmost
    self.activate = activate
    self.screens = screens
    self.time = time
    self.sources = sources
    self.held = held
    self.pointer = pointer
    self.windows = windows
    self.showLanding = showLanding
    self.locked = locked
    self.transition = transition
    self.presence = presence
    self.trusted = trusted
    self.askAccess = askAccess
    self.rival = rival
    self.shortcuts = shortcuts
    self.keyboard = keyboard
    self.secureInput = secureInput
    journal = FileJournal(directory: folder)
    settings = SettingsFile(directory: folder)
    settingsURL = folder.appendingPathComponent("settings.json")
    placesFile = PlacesFile(directory: folder)
    do {
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      lock = open(folder.appendingPathComponent("session.lock").path, O_CREAT | O_RDWR, 0o600)
      guard lock >= 0 else { throw RecoveryError.unreadable }
      guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw RecoveryError.inUse }
      // The newest first, because a file that is here already stays.
      for earlier in earlier {
        if let held = try EarlierFolder.adopt(earlier, into: folder) { earlierLocks.append(held) }
      }
      pending = try journal.load()
      activity.record(
        pending.isEmpty ? "Azulejos started" : "Azulejos started with pending restoration")
      if !pending.isEmpty { message = "A previous session needs restoration." }
    } catch {
      activity.failure("Open recovery session", error)
      blocked = true
      message = Self.explain(error)
    }
    if !blocked {
      opensSettings = true
      loadSettings(isReload: false)
      loadPlaces()
      updateShortcuts()
    }
    keyboard.watch { [weak self] in self?.updateShortcuts() }
    refreshApps()
  }

  /// What stops every move until it is resolved. The file is never changed in these cases.
  static func explain(_ error: any Error) -> String {
    switch error as? RecoveryError {
    case .inUse:
      "Another or an earlier copy of Azulejos is running. Quit it, then reopen this one."
    case .unknownVersion(let version):
      "The recovery file uses version \(version), which this copy does not know. Restore with the copy that wrote it. No windows will be moved."
    case .damaged:
      "The recovery file is damaged and was left unchanged. No windows will be moved."
    case .invalid:
      "The recovery file has entries that cannot be right. It was left unchanged and no windows will be moved."
    case .earlierRecord:
      "An earlier copy of Azulejos also has windows to restore. Restore them with that copy, then reopen this one. No windows will be moved."
    case .unreadable, nil:
      "Cannot open the recovery file or its folder. Check its permissions. No windows will be moved."
    }
  }

  // MARK: Settings file

  private var inForce: SavedSettings {
    SavedSettings(
      arranged, choice: choice, shortcuts: keys, badMainApps: badMainApps,
      menuWindows: menuShows, whenQuitting: whenQuitting, badWords: badWords,
      badWindows: badWindows)
  }

  /// Put the settings file in force again, as if the user had made its changes here. This never
  /// writes the file.
  private func reloadSettings() {
    guard opensSettings else {
      return activity.record(
        "Reload settings — Azulejos could not open its files when it started. See Settings → General.",
        isError: true)
    }
    loadSettings(isReload: true)
    guard knowsSettings, startsOnceLoaded else { return }
    startsOnceLoaded = false
    begin()
  }

  private func loadSettings(isReload: Bool) {
    let operation = isReload ? "Reload settings" : "Load settings"
    let saved: SavedSettings?
    var added: [String] = []
    do {
      if isReload {
        saved = try settings.load()
      } else {
        let loaded = try settings.loadWithNewDefaults()
        (saved, added) = (loaded?.settings, loaded?.added ?? [])
      }
    } catch {
      // Changes stay in this session from now on. Saving them would destroy what the user typed.
      savesSettings = false
      settingsFailed = true
      return activity.record(
        "\(operation) — settings.json was not loaded: \(Self.reason(error)). It stays as it is. \(knowsSettings ? "The settings in force stay too" : "Using defaults"), and changes are not saved until you repair it and choose Reload Settings.",
        isError: true)
    }
    guard let saved else { return startWithoutFile(isReload) }
    let before = inForce
    putInForce(saved)
    if !added.isEmpty {
      activity.record(
        "Load settings — new apps that float by default were added to settings.json: \(added.joined(separator: ", "))."
      )
      saveSettings()
    }
    if isReload {
      activity.record("Settings reloaded" + (saved == before ? " · nothing changed" : ""))
    }
    guard saved != before else { return }
    reportMistakes(operation)
    follow(since: before)
  }

  private static func reason(_ error: any Error) -> String {
    switch error as? SettingsError {
    case .wrong(let reason): reason
    case .unreadable: "it cannot be read"
    case .invalid, .changed, nil: "it is invalid"
    }
  }

  /// Nothing is left that a change could overwrite.
  ///
  /// Defaults would tile apps that the user excluded, and a dotfile manager may just be replacing the
  /// file. So settings that are in force stay, and only a first start uses defaults.
  private func startWithoutFile(_ isReload: Bool) {
    if isReload {
      activity.record(
        "Reload settings — there is no settings.json. \(knowsSettings ? "The settings in force stay" : "Using defaults"), and the next change saves it again.",
        isError: true)
    }
    (savesSettings, knowsSettings, settingsFailed) = (true, true, false)
    if !isReload { saveSettings() }
  }

  private func putInForce(_ saved: SavedSettings) {
    // Not even the observers of a property may save now.
    savesSettings = false
    if saved != inForce {
      arranged = saved.arranged
      choice = saved.choice
      keys = saved.shortcuts
      badMainApps = saved.badMainApps
      menuShows = saved.menuWindows
      whenQuitting = saved.whenQuitting
      badWords = saved.badWords
      badWindows = saved.badWindows
    }
    (savesSettings, knowsSettings, settingsFailed) = (true, true, false)
  }

  /// Those in `shortcuts` are reported when the keys are resolved.
  private func reportMistakes(_ operation: String) {
    for app in badMainApps.keys.sorted() {
      activity.record(
        "\(operation) — the main app “\(app)” needs a whole number from 50 to 90. It is ignored.",
        isError: true)
    }
    for (key, word) in badWords.sorted(by: { $0.key < $1.key }) {
      activity.record(
        "\(operation) — “\(key)” cannot be “\(word)”. Its default is used.", isError: true)
    }
    for word in badWindows {
      activity.record(
        "\(operation) — “tiledWindows” does not know “\(word)”. It is ignored.", isError: true)
    }
    for word in keys.unknown {
      activity.record("\(operation) — no command is called “\(word)”", isError: true)
    }
  }

  /// Let a preview or a running session follow what changed. At launch there is neither.
  private func follow(since before: SavedSettings) {
    if arranged != before.arranged || choice != before.choice {
      // A pass also releases apps and applies float rules, so one is enough for everything.
      loop?.replace(arranged)
      if choice != before.choice {
        previewChoice()
      } else if !automatic, hasPreview {
        replan()
      }
    }
    if keys != before.shortcuts { updateShortcuts() }
  }

  private func saveSettings() {
    guard savesSettings else { return }
    do {
      try settings.save(inForce)
      settingsFailed = false
    } catch SettingsError.changed {
      // Only a reload can tell what the user meant.
      savesSettings = false
      settingsFailed = true
      activity.record(
        "Save settings — settings.json was edited and not reloaded. It stays as it is, and changes made here are not saved until you choose Reload Settings, which puts the file in force instead.",
        isError: true)
    } catch {
      settingsFailed = true
      activity.failure("Save settings", error)
    }
  }

  // MARK: Places

  private func loadPlaces() {
    do {
      places = try placesFile.load()
      savesPlaces = true
    } catch {
      activity.record(
        "Load places — places.json is invalid, unreadable or from a newer version. Windows do not return to earlier places, and the file is left unchanged.",
        isError: true)
    }
  }

  private func remember(_ next: SavedPlaces) {
    guard next != places else { return }
    places = next
    guard savesPlaces else { return }
    let file = placesFile
    worker.start { [weak self] in
      let result = Result { try file.save(next) }
      Task { @MainActor in self?.savedPlaces(result) }
    }
  }

  /// Nothing depends on this file, so tiling goes on. It is saved again with the next change.
  private func savedPlaces(_ result: Result<Void, any Error>) {
    switch result {
    case .success: placesFailed = false
    case .failure(let error):
      // Once is enough for a disk that stays full.
      if !placesFailed { activity.failure("Save places", error) }
      placesFailed = true
    }
  }

  // MARK: Commands

  /// Everything that shortcuts, the menu bar and the window ask for goes through here.
  func perform(_ command: Command) {
    if command == .stop { return stopAutomatic() }
    if command == .reload { return reloadSettings() }
    var next = arranged
    if next.apply(command) {
      guard next != arranged else { return }
      arranged = next
      saveSettings()
      if !automatic, hasPreview { replan() }
    }
    guard automatic else { return }
    if loop?.send(command) != true {
      activity.record("Ignored “\(command.name)” — too many commands are waiting", isError: true)
    }
  }

  func focus(_ row: MenuWindow) {
    let process = row.process
    let window = row.window
    guard row.generation == menuGeneration, !blocked, included.contains(process),
      session.tracker.slots.contains(where: {
        $0.id == row.id && $0.process == process && $0.binding?.id == window
      })
    else { return }
    if automatic {
      perform(.focusWindow(slot: row.id, process: process, window: window))
      return
    }
    // A preview has no observation loop. Raise only, without starting a tiling pass.
    guard hasPreview, !busy, pending.isEmpty, !locked(),
      running().contains(where: { $0.process == process })
    else { return }
    busy = true
    Task { [connect] in
      defer { finish() }
      do {
        let raised = try await worker.run {
          let connection = try connect(process, false)
          guard connection.evidence.windows.contains(where: { $0.id == window }),
            try connection.exclusion(window) == nil
          else { return false }
          try connection.raise(window)
          return true
        }
        if raised && quitting == nil { activate(process) }
      } catch { activity.failure("Focus", error) }
    }
  }

  /// Float or tile the app of a window in the menu from now on, as in the settings. Only the window
  /// changes if its app cannot have a rule or already has this one. It does not get the focus.
  func float(_ row: MenuWindow, _ floats: Bool) {
    guard automatic, row.generation == menuGeneration else { return }
    if let app = apps.first(where: { $0.process == row.process }), canFloat(app),
      self.floats(app) != floats
    {
      return float(app, floats)
    }
    perform(.floatWindow(slot: row.id, process: row.process, window: row.window, floats: floats))
  }

  private func pressed(_ command: Command) {
    guard automatic else { return }
    // A reload has a line of its own.
    if command != .reload { activity.record("Shortcut · \(command.name)") }
    perform(command)
  }

  /// A command from our own window is about the window the user had before.
  private func currentFront() -> ProcessIdentity? {
    let current = frontmost()
    if current?.pid != getpid() { front = current }
    return front
  }

  /// Menu tracking may temporarily make this process frontmost without a key window.
  /// A real Azulejos window has focus in its own right, so no managed row is checked.
  func updateMenuFront(ownsKeyWindow: Bool) {
    let current = frontmost()
    if current?.pid != getpid() { front = current }
    menuFront = current?.pid == getpid() && ownsKeyWindow ? nil : front
  }

  @discardableResult
  func refreshMenuFocus(ownsKeyWindow: Bool = false) -> Task<Void, Never>? {
    updateMenuFront(ownsKeyWindow: ownsKeyWindow)
    guard let process = menuFront, session.members.contains(process),
      included.contains(process), !locked(), !blocked, automatic || !busy
    else { return nil }
    let generation = menuGeneration
    return Task { [readFocus] in
      let focused = await worker.run { readFocus(process) }
      guard generation == menuGeneration, menuFront == process, session.members.contains(process)
      else { return }
      menuFocus.record(focused, for: process)
      objectWillChange.send()
    }
  }

  // MARK: Shortcuts

  /// The shortcut of a command, if it works.
  func working(_ command: Command) -> Chord? {
    shortcutProblems[command]?.isWarning != false ? keys.chord(for: command) : nil
  }

  func setShortcut(_ chord: Chord?, for command: Command) {
    keys.set(chord, for: command)
    shortcutsChanged()
  }

  func resetShortcut(_ command: Command) {
    keys.reset(command)
    shortcutsChanged()
  }

  func resetShortcuts() {
    keys.resetAll()
    shortcutsChanged()
  }

  private func shortcutsChanged() {
    saveSettings()
    updateShortcuts()
  }

  private var recordsShortcut = false

  /// While a new shortcut is recorded, the old ones must not act on it.
  func recordShortcut(_ isRecording: Bool) {
    recordsShortcut = isRecording
    if isRecording { shortcuts.stop() } else { updateShortcuts() }
  }

  /// Find the keys on the current keyboard, and register them while tiling is on.
  private func updateShortcuts() {
    // This runs again once the recording ends.
    guard !recordsShortcut else { return }
    let (presses, found) = keys.resolve(on: keyboard.read())
    var problems = found
    if automatic, !isStopping {
      problems.merge(shortcuts.register(presses) { [weak self] in self?.pressed($0) }) { $1 }
    }
    guard problems != shortcutProblems else { return }
    for command in Command.assignable {
      guard let problem = problems[command], problem != shortcutProblems[command] else { continue }
      activity.record(
        "Shortcut for “\(command.name)” — \(problem.explanation)", isError: !problem.isWarning)
    }
    shortcutProblems = problems
  }

  private func checkSecureInput() {
    let isSecure = secureInput()
    guard isSecure != isInputSecure else { return }
    isInputSecure = isSecure
    if isSecure {
      activity.record(
        "Secure input is on, as in a password field. Shortcuts may not work until it ends.")
    } else {
      activity.record("Secure input ended")
      if automatic { updateShortcuts() }
    }
  }

  // MARK: Apps

  func refreshApps() {
    let running = running()
    guard running != apps else { return }
    apps = running
    names.merge(apps.map { ($0.process, $0.name) }) { _, new in new }
    unnamed = unnamed.filter { process, _ in apps.contains { $0.process == process } }
  }

  /// Whether an app is, or would be, tiled.
  func isIncluded(_ app: AppEntry) -> Bool {
    app.bundle.map { choice[$0] } ?? unnamed[app.process] ?? choice.newApps
  }

  private var included: [ProcessIdentity] { apps.filter(isIncluded).map(\.process) }

  private var bundles: [ProcessIdentity: String] {
    Dictionary(apps.compactMap { app in app.bundle.map { (app.process, $0) } }) { first, _ in first
    }
  }

  func include(_ app: AppEntry, _ isIncluded: Bool) {
    decide(app, isIncluded)
    choiceChanged()
  }

  /// Whether new windows of an app float. Without a bundle identifier it could not be known again.
  func canFloat(_ app: AppEntry) -> Bool { app.bundle != nil }
  func floats(_ app: AppEntry) -> Bool { app.bundle.map(choice.floats) ?? false }

  /// This also changes the windows that are open now.
  func float(_ app: AppEntry, _ floats: Bool) {
    guard let bundle = app.bundle, choice.floats(bundle) != floats else { return }
    choice.float(bundle, floats)
    floatsChanged()
  }

  func floats(_ kind: WindowKind) -> Bool { choice.floats(kind) }
  func float(_ kind: WindowKind, _ floats: Bool) {
    guard choice.floats(kind) != floats else { return }
    choice.float(kind, floats)
    floatsChanged()
  }

  private func floatsChanged() {
    saveSettings()
    if automatic {
      loop?.receive(.apps)
    } else if hasPreview {
      replan()
    }
  }

  // MARK: Rules, also for apps that are not running

  func rule(for bundle: String) -> AppRule {
    !choice[bundle] ? .ignore : choice.floats(bundle) ? .float : .tile
  }

  /// An ignored app keeps its float for when it is included again.
  func setRule(_ rule: AppRule, for bundle: String) {
    change(bundle) { choice in
      choice[bundle] = rule != .ignore
      if rule != .ignore { choice.float(bundle, rule == .float) }
    }
  }

  func resetRule(for bundle: String) { change(bundle) { $0.reset(bundle) } }

  private func change(_ bundle: String, _ edit: (inout AppChoice) -> Void) {
    let before = choice
    edit(&choice)
    guard choice != before else { return }
    // Which windows are managed needs consent again. What happens to them does not.
    if choice[bundle] != before[bundle] { choiceChanged() } else { floatsChanged() }
  }

  /// The apps that are not treated like all others, by name. The utilities have their own list.
  ///
  /// While other apps are not tiled, nothing floats without a decision, so all decisions are here.
  func exceptions(installed: (String) -> InstalledApp?) -> [RuleRow] {
    guard choice.newApps else { return rows(Set(choice.decided.keys), installed) }
    let bundles = choice.floating.union(choice.decided.keys).subtracting(AppChoice.utilities)
    return rows(bundles.filter { rule(for: $0) != .tile }, installed)
  }

  /// The apps that float by default, whatever the user chose for them. Those that this Mac does not
  /// have are left out.
  func defaultFloats(installed: (String) -> InstalledApp?) -> [RuleRow] {
    guard choice.newApps else { return [] }
    return rows(AppChoice.utilities, installed).filter { row in
      row.url != nil || choice.isChanged(row.bundle)
        || apps.contains { $0.bundle?.lowercased() == row.bundle }
    }
  }

  /// Running apps that can be added to the exceptions.
  var addableApps: [RuleRow] {
    let listed = choice.newApps ? AppChoice.utilities : Set(choice.decided.keys)
    let bundles = Set(apps.compactMap { $0.bundle?.lowercased() }).subtracting(listed)
    return rows(choice.newApps ? bundles.filter { rule(for: $0) == .tile } : bundles) { _ in nil }
  }

  /// Make an app an exception. One that is already keeps its rule.
  func addException(_ bundle: String) {
    if choice.newApps {
      // Whoever looks for an app wants it out of the layout.
      if rule(for: bundle) == .tile { setRule(.float, for: bundle) }
    } else if choice.decided[bundle.lowercased()] == nil {
      setRule(.tile, for: bundle)
    }
  }

  private func rows(
    _ bundles: Set<String>, _ installed: (String) -> InstalledApp?
  ) -> [RuleRow] {
    let running = Dictionary(apps.compactMap { app in app.bundle.map { ($0.lowercased(), app) } }) {
      first, _ in first
    }
    return bundles.map { bundle in
      let found = installed(bundle)
      return RuleRow(
        bundle: bundle, name: running[bundle]?.name ?? found?.name ?? bundle, url: found?.url)
    }.sorted { ($0.name.lowercased(), $0.bundle) < ($1.name.lowercased(), $1.bundle) }
  }

  // MARK: Main apps

  func mainApps(installed: (String) -> InstalledApp?) -> [RuleRow] {
    rows(Set(arranged.mainApps.keys), installed)
  }

  func mainPercent(_ bundle: String) -> Int {
    arranged.mainApps[bundle.lowercased()] ?? Int(MainTile.share * 100)
  }

  /// Nil takes the app off the list.
  func setMainPercent(_ percent: Int?, for bundle: String) {
    let hadBad = badMainApps.contains { $0.key.lowercased() == bundle.lowercased() }
    badMainApps = badMainApps.filter { $0.key.lowercased() != bundle.lowercased() }
    let before = arranged
    perform(.mainApp(bundle, percent))
    if hadBad, arranged == before { saveSettings() }
  }

  /// One that is there already keeps its share.
  func addMainApp(_ bundle: String) {
    guard arranged.mainApps[bundle.lowercased()] == nil else { return }
    setMainPercent(mainPercent(bundle), for: bundle)
  }

  /// Running apps that can be main. Only a tile can.
  var addableMainApps: [RuleRow] {
    let bundles = Set(apps.compactMap { $0.bundle?.lowercased() })
    return rows(bundles.filter { arranged.mainApps[$0] == nil && rule(for: $0) == .tile }) { _ in
      nil
    }
  }

  /// Turn every app in the list on or off, and those opened later.
  func includeAll(_ isIncluded: Bool) {
    setDefault(isIncluded) { _ in isIncluded }
  }

  /// Decide about apps opened later. Those in the list stay as they are.
  func includeNewApps(_ isIncluded: Bool) {
    setDefault(isIncluded, self.isIncluded)
  }

  /// Tile every app without a decision, also those that run now.
  func tileByDefault() {
    choice.newApps = true
    unnamed = [:]
    choiceChanged()
  }

  private func setDefault(_ newApps: Bool, _ state: (AppEntry) -> Bool) {
    let states = apps.map { ($0, state($0)) }
    choice.setDefault(
      newApps,
      keeping: Dictionary(states.compactMap { app, on in app.bundle.map { ($0, on) } }) { $1 })
    for (app, isIncluded) in states where app.bundle == nil {
      unnamed[app.process] = isIncluded == newApps ? nil : isIncluded
    }
    choiceChanged()
  }

  private func decide(_ app: AppEntry, _ isIncluded: Bool) {
    if let bundle = app.bundle {
      choice[bundle] = isIncluded
    } else {
      unnamed[app.process] = isIncluded
    }
  }

  private func choiceChanged() {
    // Revoke before saving settings, which can take time.
    if automatic { loop?.membershipChanged() }
    saveSettings()
    previewChoice()
  }

  private func previewChoice() {
    confirmed = false
    guard !automatic, hasPreview else { return }
    // An app that was excluded so far has not been read yet.
    if Set(included).isSubset(of: previewed) { replan() } else { preview() }
  }

  /// Eligible windows of an app, or nil if it was not read.
  func windowCount(_ process: ProcessIdentity) -> Int? {
    guard hasPreview || automatic, session.members.contains(process),
      !unreadable.contains(process)
    else { return nil }
    return session.tracker.slots.count { $0.process == process && $0.binding != nil }
  }

  /// The planned tiles for the diagram, by the name of their app.
  var tiles: [Diagram.Tile] {
    let names = Dictionary(apps.map { ($0.process, $0.name) }) { first, _ in first }
    return session.plan.map {
      Diagram.Tile(display: $0.display, frame: $0.target, app: names[$0.process] ?? "App")
    }
  }

  // MARK: Preview

  private var previewed: Set<ProcessIdentity> {
    unreadable.union(evidence.map(\.process))
  }

  private func reset() {
    menuGeneration = UUID()
    menuTitles.retain([])
    menuFocus.retain([])
    menuFront = nil
    session = Automatic()
    evidence = []
    unreadable = []
    confirmed = false
    displays = []
    hasPreview = false
    message = "Tiling is off."
  }

  /// Arrange what the preview read, without the apps that were excluded since.
  private func replan() {
    let included = Set(included)
    menuTitles.retain(included)
    menuFocus.retain(included)
    evidence.removeAll { !included.contains($0.process) }
    unreadable.formIntersection(included)
    do {
      session = try Automatic(
        previewing: evidence.map { ($0.process, $0.read.evidence) },
        kinds: evidence.reduce(into: [:]) { $0.merge($1.read.kinds) { $1 } }, displays: displays,
        settings: arranged, remembering: places, bundles: bundles,
        floating: choice.floating, tiledKinds: choice.tiledKinds)
      describePreview()
    } catch {
      activity.failure("Preview", error)
      hasPreview = false
      message = "Could not get a complete snapshot. Open Log for details."
    }
  }

  /// Read the included apps and show where their windows would go. Moves nothing.
  @discardableResult
  func preview() -> Task<Void, Never>? {
    guard !busy, !automatic, pending.isEmpty || triedRestore, !blocked else { return nil }
    refreshApps()
    reset()
    let processes = included
    let read = snapshot
    activity.record("Preview requested · \(processes.count) apps")
    busy = true
    return Task {
      defer { finish() }
      var results: [(process: ProcessIdentity, result: Result<WindowRead, any Error>)] = []
      for process in processes {
        let result = await worker.run { Result { try read(process) } }
        results.append((process, result))
        guard case .failure(let error) = result else { continue }
        activity.failure("Preview", target: names[process], error)
        if (error as? any SessionError)?.endsSession == true {
          message = "Allow Accessibility in System Settings, then preview again."
          return
        }
      }
      for (process, result) in results {
        switch result {
        case .success(let read): evidence.append((process, read))
        case .failure: unreadable.insert(process)
        }
      }
      for item in evidence { menuFocus.record(item.read.evidence.focused, for: item.process) }
      updateMenuFront(ownsKeyWindow: NSApp?.keyWindow != nil)
      displays = screens()
      hasPreview = true
      let windows = evidence.reduce(0) { $0 + $1.read.evidence.windows.count }
      activity.record(
        ([
          "Snapshot complete", "\(windows) eligible windows", "\(displays.count) displays",
        ] + Self.count(evidence.flatMap(\.read.evidence.excluded.values))).joined(separator: " · "))
      replan()
    }
  }

  private func describePreview() {
    let floats = session.arrangement.floats.count
    let tiles = session.tracker.slots.count - floats
    if previewed.isEmpty {
      message = "No app is included. Turn on the ones to tile."
    } else if tiles + floats == 0 {
      message = "The included apps have no windows to tile now."
    } else {
      message =
        tiles == 0 ? "No window would be tiled." : "\(tiles) window(s) would be moved as shown."
      if floats > 0 { message += " \(floats) would float." }
    }
    if !unreadable.isEmpty {
      message += " \(unreadable.count) app(s) could not be read. Open Log for details."
    }
  }

  /// How many windows each reason excludes, such as "2 minimized". Safe to log.
  private static func count(_ reasons: some Sequence<Exclusion>) -> [String] {
    Exclusion.allCases.compactMap { reason in
      let number = reasons.filter { $0 == reason }.count
      return number == 0 ? nil : "\(number) \(reason.rawValue)"
    }
  }

  // MARK: Recovery

  /// End an operation that may leave windows to restore. A quit restores them itself.
  private func restoreOrFinish(_ reason: String?) {
    guard let reason, !pending.isEmpty, !blocked, quitting == nil else { return finish() }
    busy = false
    restore(reason: reason)
  }

  private func reload() {
    do { pending = try journal.load() } catch {
      activity.failure("Reload recovery session", error)
      blocked = true
      message = Self.explain(error)
    }
  }

  private func finish() {
    busy = false
    let done = quitting
    quitting = nil
    if let done { done() } else { advance() }
  }

  /// The user asks for it, so this is tried again also after an incomplete restore.
  func restoreNow() {
    confirmed = true
    restore()
  }

  func restore(reason: String = "") {
    guard !pending.isEmpty, !busy, !blocked, restoreOnQuit || confirmed else { return }
    let displays = screens()
    guard !locked(), !displays.isEmpty, transition(displays) == nil else {
      message =
        "Originals are saved. Unlock the Mac and wait for the desktop to settle before restoring."
      // A quit must still reply to AppKit when no restore task can be started. Tiling that is
      // wanted waits for the desktop, and then restores. Nothing was tried yet.
      if wantsTiling { triedRestore = false }
      if quitting != nil || wantsTiling { finish() }
      return
    }
    let record = pending
    let journal = journal
    let connect = connect
    restoreOnQuit = true
    triedRestore = true
    activity.record("Restore requested · " + Self.count(record, names))
    busy = true
    Task {
      defer { finish() }
      do {
        // The serial AX queue checks with the main actor before each window.
        // The caller awaits the worker without blocking the main queue.
        let lease = PassLease { [self] in
          DispatchQueue.main.sync {
            MainActor.assumeIsolated {
              !locked() && screens() == displays && transition(displays) == nil
            }
          }
        }
        let (unrestored, shortened) = try await worker.run {
          var shortened: [Shortened] = []
          let left = try Moves.restore(
            record, displays: displays,
            connect: { LeasedBackend(try connect($0, true), lease: lease) }, journal: journal,
            shortened: &shortened)
          return (left, shortened)
        }
        shortened.forEach(show)
        unrestored.forEach(show)
        awaitsSpace = unrestored.flatMap(\.errors).contains { error in
          switch error {
          case MoveError.excluded(.elsewhere), MoveError.displayCovered: true
          default: false
          }
        }
        if unrestored.contains(where: { $0.errors.contains { $0 is Superseded } }) {
          triedRestore = false
        }
        if unrestored.isEmpty { activity.record("Original frames restored") }
        message = Self.outcome(unrestored.flatMap(\.errors), reason: reason)
      } catch {
        if case MoveError.stale = error {
          blocked = true
          // Keep the in-memory originals. Repair only an absent journal, never
          // overwrite a replacement supplied by another writer.
          do {
            if try journal.load().isEmpty {
              try journal.replace(RecoveryRecord(), with: record)
            }
          } catch { activity.failure("Rebuild missing recovery record", error) }
          activity.failure("Restore", error)
          message = Self.incomplete
          return
        }
        activity.failure("Restore", error)
        message = Self.incomplete
      }
      reload()
      if !pending.isEmpty, !blocked {
        activity.record("Still to be restored · " + Self.count(pending, names))
      }
      confirmed = false
    }
  }

  /// For example `iTerm2 2 · Notes 1`, in windows.
  private static func count(_ record: RecoveryRecord, _ names: [ProcessIdentity: String]) -> String
  {
    record.sessions.map { "\(names[$0.process] ?? "an app") \($0.originals.count)" }
      .joined(separator: " · ")
  }

  private func show(_ window: Shortened) {
    let steps = window.steps.isEmpty ? "" : " · steps: " + window.steps.joined(separator: ", ")
    activity.record(
      "Restored a window of \(name(window.process)) as tall as its display allows · was \(window.original.readable) · is \(window.frame.readable)"
        + steps)
  }

  /// Accessibility reaches windows on a Space only while it is shown. So a restore that the user
  /// asked for goes on as soon as they get there.
  func spaceChanged() {
    guard awaitsSpace else { return }
    let started = time.now
    _ = time.wake(at: started + ObservationSchedule.slide) { [weak self] in
      guard let self, awaitsSpace, !automatic, !pending.isEmpty else { return }
      guard transition(screens()) == nil else { return spaceChanged() }
      restore()
    }
  }

  /// Every window that was not put back, each with its own reason.
  private func show(_ left: Unrestored) {
    for error in left.errors { activity.failure("Restore", target: names[left.process], error) }
  }

  private static let incomplete =
    "Restoration incomplete. Reconnect displays, show minimized, hidden and fullscreen windows, then retry."

  private static func outcome(_ errors: [any Error], reason: String) -> String {
    if errors.isEmpty {
      return reason.isEmpty ? "Original frames restored." : reason + " Original frames restored."
    }
    if errors.contains(where: { ($0 as? AccessError)?.isPermissionLoss == true }) {
      return
        "Accessibility access is off. Original frames are saved. Allow access in System Settings, then restore."
    }
    if errors.contains(where: { if case MoveError.awaitingWrite = $0 { true } else { false } }) {
      return MoveError.awaitingWrite.description
    }
    let excluded = errors.allSatisfy { if case MoveError.excluded = $0 { true } else { false } }
    if excluded {
      return
        "Some windows are minimized, hidden, in fullscreen or on another Space and were left alone. Their frames are saved. Show them, then restore."
    }
    let misplaced = errors.contains { if case MoveError.misplaced = $0 { true } else { false } }
    return misplaced
      ? "Some windows did not get their original size or position back. Their frames are saved. The log shows what was wanted and what they got."
      : incomplete
  }

  /// Drop the entries of processes that certainly exited. All others stay.
  func clearExited() {
    guard !pending.isEmpty, !busy, !blocked else { return }
    let states = pending.sessions.map { ($0.process, presence($0.process)) }
    guard states.contains(where: { $0.1 == .exited }) else {
      message =
        states.contains { $0.1 == .running }
        ? "The original app is still running. Restore its windows first."
        : "Could not confirm that the app exited."
      return
    }
    var remaining = pending
    for (process, state) in states where state == .exited { remaining[process] = [] }
    do {
      try journal.replace(pending, with: remaining)
      pending = remaining
      activity.record("Cleared recovery for an exited process")
      if remaining.isEmpty { reset() }
      refreshApps()
      message =
        remaining.isEmpty
        ? "The original app exited. Its session was cleared."
        : "Cleared the apps that exited. \(remaining.count) window(s) of other apps still need restoration."
    } catch {
      if case MoveError.stale = error { blocked = true }
      activity.failure("Clear recovery", error)
      message = "Could not clear the session."
    }
  }
}

// MARK: Automatic tiling

extension Manager {
  var canStart: Bool {
    knowsSettings && !busy && !blocked && !automatic && (pending.isEmpty || triedRestore)
      && hasPreview
      && confirmed && !included.isEmpty && previewed == Set(included)
  }

  /// Tile from now on. Whatever keeps it from starting is waited for.
  func begin() {
    guard !wantsTiling, !automatic else { return }
    wantsTiling = true
    (triedRestore, triedPreview) = (false, false)
    if !busy, hasPreview { reset() }
    advance()
    if needsAccess { askAccess() }
  }

  /// Take the next step to a start. Everything that ends an operation comes here.
  private func advance() {
    cancelWait?()
    cancelWait = nil
    guard wantsTiling, !automatic, !busy, !blocked else { return }
    needsAccess = !trusted()
    if needsAccess {
      triedRestore = false
      return wait("Allow Accessibility access for Azulejos in System Settings. Tiling starts then.")
    }
    if let rival = rival() {
      return wait("\(rival) also arranges windows. Quit it, and tiling starts.")
    }
    let displays = screens()
    guard !locked(), !displays.isEmpty, transition(displays) == nil else {
      return wait("Waiting for an unlocked, settled desktop before restoring or tiling.")
    }
    if !pending.isEmpty {
      if pending.sessions.contains(where: { presence($0.process) == .exited }) { clearExited() }
    }
    if !pending.isEmpty {
      // The windows are still in their tiles, so they would only jump there and back.
      if whenQuitting == .leave { triedRestore = true }
      // What cannot be put back now, such as a window on another Space, does not hold up the rest.
      // The session takes over its original.
      if !triedRestore { return restoreNow() }
    }
    // A broken settings file must not turn excluded apps into automatic tiles.
    // Pending restoration above remains available even without preferences.
    guard knowsSettings else {
      (wantsTiling, startsOnceLoaded) = (false, true)
      message = "Tiling is off. Repair settings.json, then choose Reload Settings in the menu."
      return
    }
    refreshApps()
    confirmed = true
    if canStart { return startAutomatic() }
    confirmed = false
    guard !triedPreview else {
      triedPreview = false
      return wait("Could not read the windows. Trying again.")
    }
    triedPreview = true
    preview()
  }

  private func wait(_ reason: String) {
    message = reason
    cancelWait = time.wake(at: time.now + .seconds(2)) { [weak self] in self?.advance() }
  }

  /// Show the settings window, which the menu bar item opens.
  func showSettings(_ tab: SettingsTab? = nil) {
    if let tab { self.tab = tab }
    settingsRequests.count += 1
  }

  func startAutomatic() {
    guard canStart else { return }
    refreshApps()
    guard previewed == Set(included) else {
      activity.record("Start cancelled — the running apps changed", isError: true)
      preview()
      message = "The running apps changed. Check the list and confirm again."
      return
    }
    automatic = true
    (triedRestore, triedPreview) = (false, false)
    busy = true
    restoreOnQuit = true
    confirmed = false
    failing = [:]
    message = "Automatic tiling is on."
    // One that is missing is named. The menu bar and the window can always stop.
    updateShortcuts()
    activity.record("Automatic tiling is on · \(included.count) apps")
    if !pending.isEmpty {
      session.takeOver(pending, bundles: bundles)
      activity.record("Keeps the originals of an earlier session · " + Self.count(pending, names))
      // From here on the session has them, and its end reads them again.
      pending = RecoveryRecord()
      awaitsSpace = false
    }
    loop = ObservationLoop(
      engine: session, settings: arranged, journal: journal, connect: connect, worker: worker,
      time: time,
      sources: sources, screens: screens, held: held, pointer: pointer, windows: windows,
      rival: rival, locked: locked,
      transition: transition,
      presence: presence,
      request: { [weak self] in
        guard let self else { return nil }
        refreshApps()
        checkSecureInput()
        return .init(
          apps: included, frontmost: currentFront(), bundles: bundles, floating: choice.floating,
          tiledKinds: choice.tiledKinds)
      },
      report: { [weak self] in self?.handle($0) })
  }

  func stopAutomatic() {
    wantsTiling = false
    startsOnceLoaded = false
    needsAccess = false
    cancelWait?()
    cancelWait = nil
    guard automatic else {
      if !blocked, pending.isEmpty, !busy { message = "Tiling is off." }
      return
    }
    isStopping = true
    shortcuts.stop()
    loop?.stop()
    message = "Stopping automatic tiling…"
  }

  private func handle(_ report: ObservationLoop.Report) {
    switch report {
    case .update(let update): show(update)
    case .failure(let error): activity.failure("Automatic tiling", error)
    case .polling(let process):
      activity.record(
        "Some window notifications of \(name(process)) are unavailable. Checking it more often.")
    case .landing(let frame): showLanding(frame)
    case .ended(let end): endAutomatic(end)
    }
  }

  private func name(_ process: ProcessIdentity) -> String { names[process] ?? "an app" }

  private func show(_ update: ObservationLoop.Update) {
    let plan = update.engine.plan
    let report = update.report
    if update.changed {
      let layouts = update.displays.map { update.settings.layout(of: $0).name }
      activity.record(
        "Reflow · \(plan.count) windows · \(layouts.joined(separator: ", ")) · gap \(Int(update.settings.gap)) pt"
      )
    }
    for window in update.closed {
      let after = String(format: "%.2f s", window.after / .seconds(1))
      activity.record(
        "Closed window · \(name(window.process)) · noticed by "
          + (window.isPolled ? "a poll" : "an event") + " · certain after \(after)")
    }
    let screens = report.opened.isEmpty ? [:] : Desktop.displayNames()
    for window in report.opened {
      activity.record(
        "New window · \(name(window.process)) · \(screens[window.display] ?? "a display") · "
          + window.opening.reason)
    }
    // A shortcut changes the display with focus, and only the pass knew which one that is.
    if update.wanted != arranged {
      arranged = update.wanted
      saveSettings()
    }
    if let process = report.focused { activate(process) }
    for (command, reason) in update.refused {
      activity.record("“\(command.name)” did nothing — \(reason.rawValue)")
    }
    for command in update.givenUp {
      activity.record(
        "Gave up on “\(command.name)” — it waited too long, or a command before it lost its window",
        isError: true)
    }
    if let failure = report.focusFailure { activity.failure("Focus", failure) }
    // A failing app is retried for as long as it runs, so only the first times are news.
    for (process, attempt) in update.failures.sorted(by: { $0.key.pid < $1.key.pid }) {
      guard attempt > 0, let error = report.failures[process] else { continue }
      failing[process] = attempt
      if attempt <= 4 {
        activity.failure("Automatic tiling, attempt \(attempt)", target: names[process], error)
      }
    }
    for process in report.read where report.failures[process] == nil {
      if failing.removeValue(forKey: process) != nil {
        activity.record("\(name(process)) can be tiled again")
      }
    }
    for (process, error) in report.setAside {
      failing[process] = nil
      activity.failure(
        "Stopped tiling this app", target: names[process], error)
    }
    report.shortened.forEach(show)
    report.unrestored.forEach(show)
    for process in session.members.subtracting(update.engine.members)
    where report.setAside[process] == nil {
      failing[process] = nil
      activity.record("\(name(process)) is no longer tiled")
    }
    let aside = Self.count(update.engine.tracker.slots.compactMap(\.exclusion))
    if aside != Self.count(session.tracker.slots.compactMap(\.exclusion)) {
      activity.record(
        aside.isEmpty
          ? "No managed windows set aside" : "Set aside · " + aside.joined(separator: " · "))
    }
    updateMenuFront(ownsKeyWindow: NSApp?.keyWindow != nil)
    menuFocus.retain(update.engine.members)
    for process in failing.keys { menuFocus.record(nil, for: process) }
    menuTitles.retain(Set(update.engine.members))
    session = update.engine
    remember(session.places)
    displays = update.displays
    unreadable = Set(failing.keys)
    message = "Automatic tiling · \(plan.count) windows · \(session.members.count) apps"
    if !failing.isEmpty { message += " · \(failing.count) not responding" }
    if !session.setAside.isEmpty {
      message += " · \(session.setAside.count) set aside, see the log"
    }
  }

  private func endAutomatic(_ end: ObservationLoop.End) {
    let reason: String
    switch end {
    case .stopped:
      // Also without the user, when the recovery record disappeared. Do not start over then.
      wantsTiling = false
      reason = "Automatic tiling stopped."
    case .denied:
      reason = "Automatic tiling stopped because Accessibility access was lost."
    case .failed:
      wantsTiling = false
      reason = "Automatic tiling stopped because the recovery file could not be used."
    }
    shortcuts.stop()
    loop = nil
    (automatic, isStopping) = (false, false)
    updateShortcuts()
    reset()
    reload()
    if case .stopped(let expected) = end, !blocked, pending != expected {
      guard pending.isEmpty else {
        blocked = true
        message = "The recovery record changed unexpectedly. No windows were moved during recovery."
        return finish()
      }
      do {
        try journal.replace(pending, with: expected)
        pending = expected
      } catch {
        blocked = true
        activity.failure("Rebuild missing recovery record", error)
        message = Self.explain(error)
        return finish()
      }
    }
    activity.record(reason)
    message = reason
    restoreOrFinish(reason)
  }
}

extension TileLayout {
  var name: String {
    switch self {
    case .dwindle: "Dwindle"
    case .columns: "Columns"
    case .rows: "Rows"
    case .main: "Main"
    case .stacked: "Stacked"
    case .fullscreen: "Fullscreen"
    }
  }
}

extension Opening {
  /// For the log.
  fileprivate var reason: String {
    switch self {
    case .followsFocus: "the display with focus"
    case .background: "where it opened, because its app is in the background"
    case .dragged: "where it was dropped"
    case .severalAtLaunch: "where it opened, because its app opened several at launch"
    case .unknownFocus: "where it opened, because no other window is on screen"
    }
  }
}
