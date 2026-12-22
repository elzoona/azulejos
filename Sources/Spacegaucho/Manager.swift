import AppKit
import SpacegauchoCore
import SwiftUI

@MainActor
final class Manager: ObservableObject {
  let activity = ActivityLog()
  typealias Snapshot = @Sendable (ProcessIdentity) throws -> ([WindowSample], UInt32?)
  private let snapshot: Snapshot
  /// Called on a background worker, which must not let the connection escape.
  typealias Connect =
    @Sendable (_ process: ProcessIdentity, _ restoring: Bool) throws -> any WindowConnection
  private let connect: Connect
  private let screens: @MainActor () -> [Display]

  @Published var apps: [ProcessIdentity: String] = [:]
  @Published var selection: ProcessIdentity? { didSet { reset() } }
  @Published var axis = Axis.columns { didSet { if axis != oldValue { saveSettings() } } }
  @Published var gap: CGFloat = 8 { didSet { if gap != oldValue { saveSettings() } } }
  @Published var chosen: Set<Int> = []
  @Published var layout = Layout()
  @Published var tracker = WindowTracker()
  @Published var displays: [Display] = []
  @Published var message = "Choose an app and preview its windows."
  @Published var busy = false
  @Published var pending: Session?
  @Published var confirmed = false
  @Published var includeNew = false
  @Published private(set) var automatic = false
  private var loop: Task<Void, Never>?
  private let shortcuts: any ShortcutRegistration
  private var delay: Task<Void, Never>?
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
    snapshot: @escaping Snapshot = { process in
      let backend = try Accessibility(process)
      return (backend.samples, backend.focused)
    },
    connect: @escaping Connect = { try Accessibility($0, restoring: $1) },
    screens: @escaping @MainActor () -> [Display] = { Manager.currentScreens() }
  ) {
    self.snapshot = snapshot
    self.connect = connect
    self.screens = screens
    self.shortcuts = shortcuts
    journal = FileJournal(directory: folder)
    settings = SettingsFile(directory: folder)
    do {
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      lock = open(folder.appendingPathComponent("session.lock").path, O_CREAT | O_RDWR, 0o600)
      guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw MoveError.pending }
      pending = try journal.load()
      activity.record(
        pending == nil ? "Preview started" : "Preview started with pending restoration")
      if pending != nil { message = "A previous session needs restoration." }
    } catch {
      activity.failure("Open recovery session", error)
      blocked = true
      message = "Cannot open recovery state. Check for a second copy or damaged session."
    }
    if !blocked { loadSettings() }
    refreshApps()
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
    guard !busy, pending == nil, !blocked else { return nil }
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
        let snapshot = try await Task.detached {
          if let process {
            return try read(process)
          }
          return (
            (1...3).map {
              WindowSample(
                id: UInt32($0), frame: CGRect(x: 40 * $0, y: 60, width: 500, height: 400))
            }, UInt32(1)
          )
        }.value
        let key = process ?? ProcessIdentity(pid: 0, launchedAt: 0)
        displays = screens()
        _ = try tracker.observe(
          cycle: tracker.revision + 1,
          applications: [
            (key, .complete(windows: snapshot.0, focused: snapshot.1, allowsTabReplacement: true))
          ])
        layout.update(tracker.slots, displays: displays, focused: snapshot.1)
        hasPreview = true
        activity.record(
          "Snapshot complete · \(snapshot.0.count) eligible windows · \(displays.count) displays")
        if process == nil { chosen = Set(tracker.slots.map(\.id)) }
        message =
          process == nil
          ? "Simulation only. Select an app to manage real windows."
          : (snapshot.0.isEmpty
            ? "No eligible windows found."
            : "Select only disposable windows. Coordinates are in points.")
      } catch AccessError.denied {
        activity.failure("Preview", target: target, AccessError.denied)
        message = "Allow Accessibility in System Settings, then preview again."
      } catch {
        activity.failure("Preview", target: target, error)
        message = "Could not get a complete snapshot. Open Log for details."
      }
    }
  }

  func tile() {
    let targets = plan
    guard let process = selection, hasPreview, confirmed, !busy, !blocked, pending == nil,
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
    let journal = journal
    let connect = connect
    Task {
      defer { finish() }
      do {
        try await Task.detached {
          let backend = try connect(process, false)
          try Moves.apply(targets, process: process, backend: backend, journal: journal)
        }.value
        activity.record("Tile once completed")
        message = "Tiled. Restore before changing the layout."
      } catch {
        activity.failure("Tile once", target: target, error)
        message = "Could not tile all windows. Preview again or try a different size."
      }
      reload()
      if pending == nil { chosen = [] }
    }
  }

  private func reload() {
    do { pending = try journal.load() } catch {
      activity.failure("Reload recovery session", error)
      blocked = true
      message = "Cannot read recovery state. No further changes will be made."
    }
  }

  private func finish() {
    busy = false
    let done = quitting
    quitting = nil
    done?()
  }

  func restore(reason: String = "") {
    guard let session = pending, !busy, !blocked, restoreOnQuit || confirmed else { return }
    let journal = journal
    let connect = connect
    restoreOnQuit = true
    let screens = screens()
    let target = apps[session.process]
    activity.record("Restore requested · \(session.originals.count) windows")
    busy = true
    Task {
      defer { finish() }
      do {
        try await Task.detached {
          guard
            session.originals.allSatisfy({ sample in
              screens.contains { $0.area.intersects(sample.frame) }
            })
          else { throw MoveError.invalid }
          let backend = try connect(session.process, true)
          try Moves.restore(session, backend: backend, journal: journal)
        }.value
        activity.record("Original frames restored")
        message =
          reason.isEmpty ? "Original frames restored." : reason + " Original frames restored."
      } catch {
        activity.failure("Restore", target: target, error)
        message = "Restoration incomplete. Reconnect displays, unminimize windows and retry."
      }
      reload()
      chosen = []
      confirmed = false
    }
  }

  func clearExited() {
    guard let pending, !busy, !blocked else { return }
    if let running = NSRunningApplication(processIdentifier: pending.process.pid) {
      guard let identity = ProcessIdentity(running), identity != pending.process else {
        message = "The original app is still running. Restore its windows first."
        return
      }
    } else {
      guard kill(pending.process.pid, 0) == -1 && errno == ESRCH else {
        message = "Could not confirm that the app exited."
        return
      }
    }
    do {
      try journal.save(nil)
      self.pending = nil
      activity.record("Cleared recovery for an exited process")
      message = "The original app exited. Its session was cleared."
      reset()
      refreshApps()
    } catch {
      activity.failure("Clear recovery", error)
      message = "Could not clear the session."
    }
  }
}

extension Manager {
  var canStart: Bool {
    let eligible = Set(tracker.slots.filter { $0.binding != nil }.map(\.id))
    return selection != nil && !busy && !blocked && pending == nil && hasPreview && confirmed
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
    loop = Task { await runAutomatic(process) }
  }

  func handle(_ command: Shortcut) {
    guard automatic else { return }
    activity.record("Shortcut · \(command)")
    switch command {
    case .previous: focusStep -= 1
    case .next: focusStep += 1
    case .flip: axis = axis == .columns ? .rows : .columns
    case .increase: gap = min(SavedSettings.gaps.upperBound, gap + 2)
    case .decrease: gap = max(SavedSettings.gaps.lowerBound, gap - 2)
    case .stop: stopAutomatic()
    }
    delay?.cancel()
  }

  func stopAutomatic() {
    guard automatic else { return }
    shortcuts.stop()
    loop?.cancel()
    delay?.cancel()
    message = "Stopping automatic tiling…"
  }

  private func runAutomatic(_ process: ProcessIdentity) async {
    var engine = Automatic(process: process, tracker: tracker, layout: layout)
    var failures = 0
    let journal = journal
    let connect = connect
    let target = apps[process]
    var reason = "Automatic tiling stopped."
    while !Task.isCancelled {
      let screens = screens()
      if NSEvent.pressedMouseButtons == 0 && !screens.isEmpty {
        let direction = focusStep
        focusStep = 0
        let current = engine
        let axis = axis
        let gap = gap
        do {
          let result = try await Task.detached {
            let backend = try connect(process, false)
            var next = current
            try next.reflow(
              windows: backend.samples, focused: backend.focused, displays: screens,
              axis: axis, gap: gap, backend: backend, journal: journal)
            if direction != 0, let id = next.neighbor(of: backend.focused, offset: direction) {
              try backend.raise(id)
            }
            return next
          }.value
          if result.plan.map(\.target) != engine.plan.map(\.target)
            || result.plan.contains(where: { $0.window.frame != $0.target })
          {
            activity.record(
              "Reflow · \(result.plan.count) windows · \(axis.rawValue) · gap \(Int(gap)) pt")
          }
          engine = result
          if direction != 0, let app = NSRunningApplication(processIdentifier: process.pid),
            ProcessIdentity(app) == process && !Task.isCancelled
          {
            app.activate(options: [])
          }
          tracker = result.tracker
          layout = result.layout
          chosen = Set(tracker.slots.map(\.id))
          displays = screens
          failures = 0
          message = "Automatic tiling · \(result.plan.count) windows"
        } catch AccessError.incomplete(let detail) {
          failures += 1
          activity.failure(
            "Automatic snapshot \(failures)/4", target: target, AccessError.incomplete(detail))
          message = "Waiting for a complete window snapshot…"
          if failures >= 4 {
            reason = "Automatic tiling stopped after repeated incomplete reads."
            break
          }
        } catch AccessError.exited {
          reason = "The selected app exited."
          break
        } catch {
          activity.failure("Automatic tiling", target: target, error)
          reason = "Automatic tiling stopped. Check Accessibility and window size constraints."
          break
        }
      }
      if !Task.isCancelled && focusStep == 0 {
        let wait = Task<Void, Never> { try? await Task.sleep(for: .milliseconds(400)) }
        delay = wait
        await wait.value
        delay = nil
      } else if NSEvent.pressedMouseButtons != 0 || screens.isEmpty {
        try? await Task.sleep(for: .milliseconds(100))
      }
    }
    shortcuts.stop()
    loop = nil
    automatic = false
    hasPreview = false
    chosen = []
    reload()
    activity.record(reason)
    message = reason
    if pending != nil && !blocked && quitting == nil {
      busy = false
      restore(reason: reason)
    } else {
      finish()
    }
  }
}
