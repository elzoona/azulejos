import AppKit
import SpacegauchoCore
import SwiftUI

@MainActor
final class Manager: ObservableObject {
  let activity = ActivityLog()
  typealias Snapshot = @Sendable (ProcessIdentity) throws -> Evidence
  private let snapshot: Snapshot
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
  @Published var layout = TileLayout.dwindle { didSet { if layout != oldValue { arrange() } } }
  @Published var gap: CGFloat = 8 { didSet { if gap != oldValue { arrange() } } }
  /// The previewed or running session.
  @Published private(set) var session = Automatic()
  /// What the last preview read. Windows of excluded apps are never in it.
  private var evidence: [(process: ProcessIdentity, evidence: Evidence)] = []
  /// Included apps that the last preview or pass could not read.
  @Published private(set) var unreadable: Set<ProcessIdentity> = []
  @Published private(set) var displays: [Display] = []
  @Published var message = "Preview to see which windows would be tiled."
  @Published var busy = false
  @Published var pending = RecoveryRecord()
  @Published var confirmed = false
  @Published private(set) var automatic = false
  @Published private(set) var simulated = false
  /// Failed passes in a row of each app that fails now.
  private var failing: [ProcessIdentity: Int] = [:]
  private var loop: ObservationLoop?
  private let worker = SerialWorker()
  private let time: any LoopTime
  private let sources: any ObservationSources
  private let held: @MainActor () -> Bool
  private let locked: @MainActor () -> Bool
  private let presence: @MainActor (ProcessIdentity) -> Presence
  private let shortcuts: any ShortcutRegistration
  @Published var blocked = false
  private(set) var restoreOnQuit = false
  @Published private(set) var hasPreview = false
  private var lock: Int32 = -1
  private let journal: FileJournal
  private let settings: SettingsFile
  /// Off until loading succeeds, so an invalid file or a second copy never overwrites settings.
  private var savesSettings = false
  var quitting: (() -> Void)?

  deinit {
    if lock >= 0 { close(lock) }
  }

  init(
    folder: URL = URL.applicationSupportDirectory.appendingPathComponent(
      "Spacegaucho Swift Preview", isDirectory: true),
    shortcuts: any ShortcutRegistration = Shortcuts(),
    snapshot: @escaping Snapshot = { try Accessibility($0).evidence },
    connect: @escaping Connect = { try Accessibility($0, restoring: $1) },
    running: @escaping @MainActor () -> [AppEntry] = { Desktop.apps() },
    frontmost: @escaping @MainActor () -> ProcessIdentity? = { Desktop.frontmost() },
    activate: @escaping @MainActor (ProcessIdentity) -> Void = { Desktop.activate($0) },
    screens: @escaping @MainActor () -> [Display] = { Desktop.screens() },
    time: any LoopTime = SystemTime(),
    sources: any ObservationSources = SystemSources(),
    held: @escaping @MainActor () -> Bool = { NSEvent.pressedMouseButtons != 0 },
    locked: @escaping @MainActor () -> Bool = { SessionState.locked() },
    presence: @escaping @MainActor (ProcessIdentity) -> Presence = { Presence($0) }
  ) {
    self.snapshot = snapshot
    self.connect = connect
    self.running = running
    self.frontmost = frontmost
    self.activate = activate
    self.screens = screens
    self.time = time
    self.sources = sources
    self.held = held
    self.locked = locked
    self.presence = presence
    self.shortcuts = shortcuts
    journal = FileJournal(directory: folder)
    settings = SettingsFile(directory: folder)
    do {
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      lock = open(folder.appendingPathComponent("session.lock").path, O_CREAT | O_RDWR, 0o600)
      guard lock >= 0 else { throw RecoveryError.unreadable }
      guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw RecoveryError.inUse }
      pending = try journal.load()
      activity.record(
        pending.isEmpty ? "Preview started" : "Preview started with pending restoration")
      if !pending.isEmpty { message = "A previous session needs restoration." }
    } catch {
      activity.failure("Open recovery session", error)
      blocked = true
      message = Self.explain(error)
    }
    if !blocked { loadSettings() }
    refreshApps()
  }

  /// What stops every move until it is resolved. The file is never changed in these cases.
  static func explain(_ error: any Error) -> String {
    switch error as? RecoveryError {
    case .inUse: "Another copy of the preview is running. Quit it, then reopen this one."
    case .unknownVersion(let version):
      "The recovery file uses version \(version), which this copy does not know. Restore with the copy that wrote it. No windows will be moved."
    case .damaged:
      "The recovery file is damaged and was left unchanged. No windows will be moved."
    case .invalid:
      "The recovery file has entries that cannot be right. It was left unchanged and no windows will be moved."
    case .unreadable, nil:
      "Cannot open the recovery file or its folder. Check its permissions. No windows will be moved."
    }
  }

  private func loadSettings() {
    do {
      let saved = try settings.load()
      if let saved {
        layout = saved.layout
        gap = saved.gap
        choice = saved.choice
      }
      savesSettings = true
      if saved == nil { saveSettings() }
    } catch {
      activity.record(
        "Load settings — settings.json is invalid or unreadable. Using defaults and leaving it unchanged.",
        isError: true)
    }
  }

  private func saveSettings() {
    guard savesSettings else { return }
    do { try settings.save(SavedSettings(layout: layout, gap: gap, choice: choice)) } catch {
      activity.failure("Save settings", error)
    }
  }

  private func arrange() {
    saveSettings()
    if automatic { loop?.receive(.command) } else if hasPreview { replan() }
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

  func include(_ app: AppEntry, _ isIncluded: Bool) {
    decide(app, isIncluded)
    choiceChanged()
  }

  /// Decide about every app in the list, and about those opened later.
  func includeAll(_ isIncluded: Bool) {
    for app in apps { decide(app, isIncluded) }
    choice.newApps = isIncluded
    choiceChanged()
  }

  /// Decide about apps opened later. Those in the list stay as they are.
  func includeNewApps(_ isIncluded: Bool) {
    for app in apps { decide(app, self.isIncluded(app)) }
    choice.newApps = isIncluded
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
    saveSettings()
    confirmed = false
    if automatic { return loop?.receive(.apps) ?? () }
    guard hasPreview, !simulated else { return }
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

  // MARK: Preview

  private var previewed: Set<ProcessIdentity> {
    unreadable.union(evidence.map(\.process))
  }

  private func reset() {
    session = Automatic()
    evidence = []
    unreadable = []
    confirmed = false
    displays = []
    hasPreview = false
    simulated = false
    message = "Preview to see which windows would be tiled."
  }

  /// Arrange what the preview read, without the apps that were excluded since.
  private func replan() {
    let included = Set(included)
    if !simulated {
      evidence.removeAll { !included.contains($0.process) }
      unreadable.formIntersection(included)
    }
    do {
      session = try Automatic(
        previewing: evidence.map { ($0.process, $0.evidence) }, displays: displays,
        layout: layout, gap: gap)
    } catch {
      activity.failure("Preview", error)
      hasPreview = false
      message = "Could not get a complete snapshot. Open Log for details."
    }
  }

  /// Show the layout with synthetic windows. Reads no app.
  func simulate() {
    guard !busy, pending.isEmpty, !blocked else { return }
    reset()
    activity.record("Simulation requested")
    let frame = CGRect(x: 40, y: 60, width: 500, height: 400)
    evidence = (UInt32(1)...3).map { id in
      let window = WindowSample(id: id, frame: frame.offsetBy(dx: CGFloat(id) * 40, dy: 0))
      return (
        ProcessIdentity(pid: -Int32(id), launchedAt: 0),
        .complete(windows: [window], focused: nil, allowsTabReplacement: false)
      )
    }
    displays = screens()
    simulated = true
    hasPreview = true
    message = "Simulation only. Preview to see real windows."
    replan()
  }

  /// Read the included apps and show where their windows would go. Moves nothing.
  @discardableResult
  func preview() -> Task<Void, Never>? {
    guard !busy, !automatic, pending.isEmpty, !blocked else { return nil }
    refreshApps()
    reset()
    let processes = included
    let read = snapshot
    activity.record("Preview requested · \(processes.count) apps")
    busy = true
    return Task {
      defer { finish() }
      var results: [(process: ProcessIdentity, result: Result<Evidence, any Error>)] = []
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
      displays = screens()
      hasPreview = true
      let windows = evidence.reduce(0) { $0 + $1.evidence.windows.count }
      message =
        processes.isEmpty
        ? "No app is included. Turn on the ones to tile."
        : windows == 0
          ? "The included apps have no windows to tile now."
          : "\(windows) window(s) would be moved as shown."
      if !unreadable.isEmpty {
        message += " \(unreadable.count) app(s) could not be read. Open Log for details."
      }
      activity.record(
        ([
          "Snapshot complete", "\(windows) eligible windows", "\(displays.count) displays",
        ] + Self.count(evidence.flatMap(\.evidence.excluded.values))).joined(separator: " · "))
      replan()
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
    done?()
  }

  func restore(reason: String = "") {
    guard !pending.isEmpty, !busy, !blocked, restoreOnQuit || confirmed else { return }
    let record = pending
    let journal = journal
    let connect = connect
    restoreOnQuit = true
    let screens = screens()
    activity.record("Restore requested · \(record.count) windows")
    busy = true
    Task {
      defer { finish() }
      do {
        let unrestored = try await worker.run {
          try Moves.restore(
            record, displays: screens, connect: { try connect($0, true) }, journal: journal)
        }
        for left in unrestored {
          activity.failure("Restore", target: names[left.process], left.error)
        }
        if unrestored.isEmpty { activity.record("Original frames restored") }
        message = Self.outcome(unrestored.map(\.error), reason: reason)
      } catch {
        activity.failure("Restore", error)
        message = Self.incomplete
      }
      reload()
      confirmed = false
    }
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
    let excluded = errors.allSatisfy { if case MoveError.excluded = $0 { true } else { false } }
    return excluded
      ? "Some windows are minimized, hidden or in fullscreen and were left alone. Their frames are saved. Show them, then restore."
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
      try journal.save(remaining)
      pending = remaining
      activity.record("Cleared recovery for an exited process")
      if remaining.isEmpty { reset() }
      refreshApps()
      message =
        remaining.isEmpty
        ? "The original app exited. Its session was cleared."
        : "Cleared the apps that exited. \(remaining.count) window(s) of other apps still need restoration."
    } catch {
      activity.failure("Clear recovery", error)
      message = "Could not clear the session."
    }
  }
}

// MARK: Automatic tiling

extension Manager {
  var canStart: Bool {
    !busy && !blocked && !automatic && pending.isEmpty && hasPreview && !simulated && confirmed
      && !included.isEmpty && previewed == Set(included)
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
    guard shortcuts.start({ [weak self] in self?.handle($0) }) else {
      activity.record(
        shortcuts.failureDetail ?? "Global shortcut registration failed", isError: true)
      message = "A global shortcut is unavailable. Automatic tiling did not start."
      return
    }
    automatic = true
    busy = true
    restoreOnQuit = true
    confirmed = false
    failing = [:]
    message = "Automatic tiling is on."
    activity.record("Automatic tiling is on · \(included.count) apps")
    loop = ObservationLoop(
      engine: session, journal: journal, connect: connect, worker: worker, time: time,
      sources: sources, screens: screens, held: held, locked: locked, presence: presence,
      request: { [weak self] in
        guard let self else { return nil }
        refreshApps()
        return .init(layout: layout, gap: gap, apps: included, frontmost: frontmost())
      },
      report: { [weak self] in self?.handle($0) })
  }

  func handle(_ command: Shortcut) {
    guard automatic else { return }
    activity.record("Shortcut · \(command)")
    switch command {
    case .previous: loop?.focus(by: -1)
    case .next: loop?.focus(by: 1)
    case .flip:
      let all = TileLayout.allCases
      layout = all[((all.firstIndex(of: layout) ?? 0) + 1) % all.count]
    case .increase: gap = min(SavedSettings.gaps.upperBound, gap + 2)
    case .decrease: gap = max(SavedSettings.gaps.lowerBound, gap - 2)
    case .stop: stopAutomatic()
    }
  }

  func stopAutomatic() {
    guard automatic else { return }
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
    case .ended(let end): endAutomatic(end)
    }
  }

  private func name(_ process: ProcessIdentity) -> String { names[process] ?? "an app" }

  private func show(_ update: ObservationLoop.Update) {
    let plan = update.engine.plan
    let report = update.report
    if update.changed {
      activity.record(
        "Reflow · \(plan.count) windows · \(update.request.layout.name) · gap \(Int(update.request.gap)) pt"
      )
    }
    if let process = report.focused { activate(process) }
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
        "Stopped tiling this app after repeated failures", target: names[process], error)
    }
    for left in report.unrestored {
      activity.failure("Restore", target: names[left.process], left.error)
    }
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
    session = update.engine
    displays = update.displays
    unreadable = Set(failing.keys)
    message = "Automatic tiling · \(plan.count) windows · \(session.members.count) apps"
    if !failing.isEmpty { message += " · \(failing.count) not responding" }
    if !session.setAside.isEmpty {
      message += " · \(session.setAside.count) set aside after failed moves"
    }
  }

  private func endAutomatic(_ end: ObservationLoop.End) {
    let reason =
      switch end {
      case .stopped: "Automatic tiling stopped."
      case .denied: "Automatic tiling stopped because Accessibility access was lost."
      case .failed: "Automatic tiling stopped because the recovery file could not be used."
      }
    shortcuts.stop()
    loop = nil
    automatic = false
    reset()
    reload()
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
    }
  }
}
