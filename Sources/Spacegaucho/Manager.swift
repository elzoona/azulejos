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
  private let screens: @MainActor () -> [Display]

  @Published var apps: [ProcessIdentity: String] = [:]
  @Published var selection: ProcessIdentity? { didSet { reset() } }
  @Published var axis = Axis.columns { didSet { if axis != oldValue { arrange() } } }
  @Published var gap: CGFloat = 8 { didSet { if gap != oldValue { arrange() } } }
  @Published var chosen: Set<Int> = []
  @Published var layout = Layout()
  @Published var tracker = WindowTracker()
  @Published var displays: [Display] = []
  @Published var message = "Choose an app and preview its windows."
  @Published var busy = false
  @Published var pending = RecoveryRecord()
  @Published var confirmed = false
  @Published var includeNew = false
  @Published private(set) var automatic = false
  private var loop: ObservationLoop?
  private let worker = SerialWorker()
  private let time: any LoopTime
  private let sources: any ObservationSources
  private let held: @MainActor () -> Bool
  private let locked: @MainActor () -> Bool
  private let presence: @MainActor (ProcessIdentity) -> Presence
  private let shortcuts: any ShortcutRegistration
  private var focusStep = 0
  @Published var blocked = false
  private(set) var restoreOnQuit = false
  @Published var hasPreview = false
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
    screens: @escaping @MainActor () -> [Display] = { Manager.currentScreens() },
    time: any LoopTime = SystemTime(),
    sources: any ObservationSources = SystemSources(),
    held: @escaping @MainActor () -> Bool = { NSEvent.pressedMouseButtons != 0 },
    locked: @escaping @MainActor () -> Bool = { SessionState.locked() },
    presence: @escaping @MainActor (ProcessIdentity) -> Presence = { Presence($0) }
  ) {
    self.snapshot = snapshot
    self.connect = connect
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
        axis = saved.axis
        gap = saved.gap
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
    do { try settings.save(SavedSettings(axis: axis, gap: gap)) } catch {
      activity.failure("Save settings", error)
    }
  }

  private func arrange() {
    saveSettings()
    loop?.receive(.command)
  }

  func refreshApps() {
    apps.removeAll()
    for app in NSWorkspace.shared.runningApplications
    where app.activationPolicy == .regular && app != .current {
      if let key = ProcessIdentity(app), let name = app.localizedName { apps[key] = name }
    }
    if let selection, apps[selection] == nil { self.selection = nil }
  }

  private func reset() {
    tracker = WindowTracker()
    layout = Layout()
    chosen = []
    confirmed = false
    includeNew = false
    displays = []
    hasPreview = false
    message = "Preview to inspect the current layout."
  }

  private static func currentScreens() -> [Display] {
    let top = NSScreen.screens.first?.frame.maxY ?? 0
    return NSScreen.screens.compactMap { screen in
      guard
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
      else { return nil }
      var area = screen.visibleFrame
      area.origin.y = top - area.maxY
      return Display(id: number.uint32Value, area: area)
    }
  }

  var plan: [Placement] {
    layout.plan(
      tracker.slots.filter { chosen.contains($0.id) }, displays: displays, axis: axis, gap: gap)
  }

  @discardableResult
  func preview() -> Task<Void, Never>? {
    guard !busy, pending.isEmpty, !blocked else { return nil }
    confirmed = false
    includeNew = false
    chosen = []
    hasPreview = false
    let process = selection
    let target = process.flatMap { apps[$0] }
    let read = snapshot
    activity.record(process == nil ? "Simulation requested" : "Preview requested")
    busy = true
    return Task {
      defer { finish() }
      do {
        let evidence = try await worker.run { () -> Evidence in
          if let process {
            return try read(process)
          }
          return .complete(
            windows: (1...3).map {
              WindowSample(
                id: UInt32($0), frame: CGRect(x: 40 * $0, y: 60, width: 500, height: 400))
            }, focused: 1, allowsTabReplacement: true)
        }
        let key = process ?? ProcessIdentity(pid: 0, launchedAt: 0)
        displays = screens()
        _ = try tracker.observe(
          cycle: tracker.revision + 1,
          applications: [(key, evidence)])
        layout.update(tracker.slots, displays: displays, focused: evidence.focused)
        hasPreview = true
        activity.record(
          ([
            "Snapshot complete", "\(evidence.windows.count) eligible windows",
            "\(displays.count) displays",
          ] + Self.count(evidence.excluded.values)).joined(separator: " · "))
        if process == nil { chosen = Set(tracker.slots.map(\.id)) }
        message =
          process == nil
          ? "Simulation only. Select an app to manage real windows."
          : (evidence.windows.isEmpty
            ? (evidence == .hidden
              ? "The app is hidden. Show it, then preview again." : "No eligible windows found.")
            : "Select only disposable windows. Coordinates are in points.")
      } catch let error as AccessError where error.isPermissionLoss {
        activity.failure("Preview", target: target, error)
        message = "Allow Accessibility in System Settings, then preview again."
      } catch {
        activity.failure("Preview", target: target, error)
        message = "Could not get a complete snapshot. Open Log for details."
      }
    }
  }

  /// How many windows each reason excludes, such as "2 minimized". Safe to log.
  private static func count(_ reasons: some Sequence<Exclusion>) -> [String] {
    Exclusion.allCases.compactMap { reason in
      let number = reasons.filter { $0 == reason }.count
      return number == 0 ? nil : "\(number) \(reason.rawValue)"
    }
  }

  func tile() {
    let targets = plan
    guard let process = selection, hasPreview, confirmed, !busy, !blocked, pending.isEmpty,
      !targets.isEmpty, targets.count == chosen.count
    else { return }
    guard displays == screens(),
      targets.allSatisfy({ item in displays.contains { $0.area.intersects(item.window.frame) } })
    else {
      activity.record("Tile cancelled — display or window geometry changed", isError: true)
      message = "Displays changed. Preview again."
      confirmed = false
      return
    }
    let target = apps[process]
    activity.record("Tile once · \(targets.count) windows")
    busy = true
    restoreOnQuit = true
    hasPreview = false
    confirmed = false
    let batch = MoveBatch(
      targets.map { Move(process: process, window: $0.window, target: $0.target) },
      displays: displays)
    let journal = journal
    let connect = connect
    let lease = PassLease()
    sources.start(process) { event in
      switch event {
      case .displays, .sleep, .locked: lease.revoke()
      case .changed, .command, .wake, .unlocked, .notifications: break
      }
    }
    Task {
      var interrupted = false
      do {
        let results = try await worker.run {
          try batch.apply(connect: { try connect($0, false) }, journal: journal, lease: lease)
        }
        // The change may be visible here before its event arrives.
        guard batch.displays == screens() else { throw Superseded() }
        let refused = results.filter(\.refused).count
        activity.record(
          "Tile once completed" + (refused == 0 ? "" : " · \(refused) kept another size"))
        message =
          refused == 0
          ? "Tiled. Restore before changing the layout."
          : "Tiled, but \(refused) window(s) kept another size and may overlap. Restore before changing the layout."
      } catch is Superseded {
        interrupted = true
        activity.record("Tile once stopped — displays changed, sleep or lock", isError: true)
        message = Self.interruption
      } catch {
        activity.failure("Tile once", target: target, error)
        message = "Could not tile all windows. Preview again."
      }
      sources.stop()
      reload()
      if pending.isEmpty { chosen = [] }
      // What it moved is restored with the displays as they are now.
      restoreOrFinish(interrupted ? Self.interruption : nil)
    }
  }

  private static let interruption =
    "Tiling stopped because the displays changed, or the Mac slept or was locked."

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
          activity.failure("Restore", target: apps[left.process], left.error)
        }
        if unrestored.isEmpty { activity.record("Original frames restored") }
        message = Self.outcome(unrestored.map(\.error), reason: reason)
      } catch {
        activity.failure("Restore", error)
        message = Self.incomplete
      }
      reload()
      chosen = []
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

/// Whether a process launch still exists. Its entries may be dropped only if it certainly does not.
enum Presence: Sendable {
  case running, exited, unknown

  @MainActor
  init(_ process: ProcessIdentity) {
    if let app = NSRunningApplication(processIdentifier: process.pid) {
      // Another launch can reuse the PID.
      let identity = ProcessIdentity(app)
      self = identity == nil || identity == process ? .running : .exited
    } else {
      self = kill(process.pid, 0) == -1 && errno == ESRCH ? .exited : .unknown
    }
  }
}

extension Manager {
  var canStart: Bool {
    let eligible = Set(tracker.slots.filter { $0.binding != nil }.map(\.id))
    return selection != nil && !busy && !blocked && pending.isEmpty && hasPreview && confirmed
      && includeNew && !eligible.isEmpty && eligible == chosen && plan.count == eligible.count
  }

  func startAutomatic() {
    guard canStart, let process = selection else { return }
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
    includeNew = false
    focusStep = 0
    message = "Automatic tiling is on."
    activity.record(message)
    loop = ObservationLoop(
      engine: Automatic(process: process, tracker: tracker, layout: layout),
      journal: journal, connect: connect, worker: worker, time: time, sources: sources,
      screens: screens, held: held, locked: locked,
      request: { [weak self] in
        guard let self else { return nil }
        defer { focusStep = 0 }
        return .init(axis: axis, gap: gap, direction: focusStep)
      },
      report: { [weak self] in self?.handle($0, for: process) })
  }

  func handle(_ command: Shortcut) {
    guard automatic else { return }
    activity.record("Shortcut · \(command)")
    switch command {
    case .previous, .next:
      focusStep += command == .next ? 1 : -1
      loop?.receive(.command)
    case .flip: axis = axis == .columns ? .rows : .columns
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

  private func handle(_ report: ObservationLoop.Report, for process: ProcessIdentity) {
    let target = apps[process]
    switch report {
    case .update(let update):
      let plan = update.engine.plan
      if update.changed {
        activity.record(
          "Reflow · \(plan.count) windows · \(update.request.axis.rawValue) · gap \(Int(update.request.gap)) pt"
        )
      }
      if let failure = update.focusFailure {
        activity.failure("Focus", target: target, failure)
      } else if update.request.direction != 0,
        let app = NSRunningApplication(processIdentifier: process.pid),
        ProcessIdentity(app) == process
      {
        app.activate(options: [])
      }
      let aside = Self.count(update.engine.tracker.slots.compactMap(\.exclusion))
      if aside != Self.count(tracker.slots.compactMap(\.exclusion)) {
        activity.record(
          aside.isEmpty
            ? "No managed windows set aside" : "Set aside · " + aside.joined(separator: " · "))
      }
      tracker = update.engine.tracker
      layout = update.engine.layout
      chosen = Set(tracker.slots.map(\.id))
      displays = update.displays
      message = "Automatic tiling · \(plan.count) windows"
    case .retry(let attempt, let error, let request):
      focusStep += request.direction
      activity.failure(
        "Automatic snapshot \(attempt)/\(ObservationSchedule.attempts)", target: target, error)
      message = "Waiting for a complete window snapshot…"
    case .failure(let error): activity.failure("Automatic tiling", target: target, error)
    case .polling:
      activity.record("Some window notifications are unavailable. Checking for changes more often.")
    case .ended(let end): endAutomatic(end)
    }
  }

  private func endAutomatic(_ end: ObservationLoop.End) {
    let reason =
      switch end {
      case .stopped: "Automatic tiling stopped."
      case .incomplete: "Automatic tiling stopped after repeated incomplete reads."
      case .exited: "The selected app exited."
      case .denied: "Automatic tiling stopped because Accessibility access was lost."
      case .failed:
        "Automatic tiling stopped. Check Accessibility and window size constraints."
      }
    shortcuts.stop()
    loop = nil
    automatic = false
    hasPreview = false
    chosen = []
    reload()
    activity.record(reason)
    message = reason
    restoreOrFinish(reason)
  }
}
