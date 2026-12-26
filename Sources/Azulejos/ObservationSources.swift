import AppKit
import ApplicationServices
import AzulejosCore
import os

@MainActor
protocol ObservationSources {
  func start(_ receive: @escaping @MainActor @Sendable (ObservationEvent) -> Void)
  /// Report window changes of exactly these processes from now on.
  func watch(_ processes: Set<ProcessIdentity>)
  func stop()
}

/// Window notifications of the watched processes, application, display and power notifications, and
/// drags with the pointer.
@MainActor
final class SystemSources: ObservationSources {
  private let workspace: NotificationCenter
  private let application: NotificationCenter
  private let locks: NotificationCenter
  private let register: EventThread.Register
  private var lockObserver: LockObserver?
  private var windows: EventThread?
  private var drags: Any?
  private var tokens: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

  init(
    workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
    application: NotificationCenter = .default,
    locks: NotificationCenter = DistributedNotificationCenter.default(),
    register: @escaping EventThread.Register = { WindowNotifications.register($0, on: $1) }
  ) {
    self.workspace = workspace
    self.application = application
    self.locks = locks
    self.register = register
  }

  func start(_ receive: @escaping @MainActor @Sendable (ObservationEvent) -> Void) {
    stop()
    for name in [
      NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
      NSWorkspace.didActivateApplicationNotification,
    ] {
      let token = workspace.addObserver(forName: name, object: nil, queue: .main) { note in
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard let process = app.flatMap({ ProcessIdentity($0) }) else { return }
        MainActor.assumeIsolated { receive(.app(process)) }
      }
      tokens.append((workspace, token))
    }
    // Displays can sleep without the Mac. Windows are not reliably readable then either.
    let events: [(NotificationCenter, Notification.Name, ObservationEvent)] = [
      (workspace, NSWorkspace.didLaunchApplicationNotification, .apps),
      (workspace, NSWorkspace.didTerminateApplicationNotification, .apps),
      (workspace, NSWorkspace.willSleepNotification, .sleep),
      (workspace, NSWorkspace.screensDidSleepNotification, .sleep),
      (workspace, NSWorkspace.didWakeNotification, .wake),
      (workspace, NSWorkspace.screensDidWakeNotification, .wake),
      // Fast user switching. Another user is on screen.
      (workspace, NSWorkspace.sessionDidResignActiveNotification, .locked),
      (workspace, NSWorkspace.sessionDidBecomeActiveNotification, .unlocked),
      // Windows on the Space that was left disappear from Accessibility.
      (workspace, NSWorkspace.activeSpaceDidChangeNotification, .space),
      (application, NSApplication.didChangeScreenParametersNotification, .displays),
    ]
    for (center, name, event) in events {
      let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { receive(event) }
      }
      tokens.append((center, token))
    }
    lockObserver = LockObserver(locks, receive)
    // A tab that is dragged moves no window, so no notification tells of it. This only listens, and
    // for the pointer it needs no permission.
    drags = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { _ in
      MainActor.assumeIsolated { receive(.drag) }
    }
    let thread = EventThread(register: register, receive)
    thread.start()
    windows = thread
  }

  func watch(_ processes: Set<ProcessIdentity>) { windows?.watch(processes) }

  func stop() {
    windows?.stop()
    windows = nil
    lockObserver?.stop()
    lockObserver = nil
    if let drags { NSEvent.removeMonitor(drags) }
    drags = nil
    for (center, token) in tokens { center.removeObserver(token) }
    tokens = []
  }
}

/// The lock screen's distributed notifications. Apple does not document them, so they only save
/// time and `SessionState` has the final say.
@MainActor
private final class LockObserver: NSObject {
  private let center: NotificationCenter
  private let receive: @MainActor @Sendable (ObservationEvent) -> Void

  init(
    _ center: NotificationCenter,
    _ receive: @escaping @MainActor @Sendable (ObservationEvent) -> Void
  ) {
    self.center = center
    self.receive = receive
    super.init()
    for (name, action) in [
      ("com.apple.screenIsLocked", #selector(lock)),
      ("com.apple.screenIsUnlocked", #selector(unlock)),
    ] {
      let name = Notification.Name(name)
      if let center = center as? DistributedNotificationCenter {
        // AppKit otherwise holds these back until this app is active.
        center.addObserver(
          self, selector: action, name: name, object: nil, suspensionBehavior: .deliverImmediately)
      } else {
        center.addObserver(self, selector: action, name: name, object: nil)
      }
    }
  }

  func stop() { center.removeObserver(self) }
  @objc private func lock() { receive(.locked) }
  @objc private func unlock() { receive(.unlocked) }
}

/// Whether windows can be read reliably. Reads can complete and still list nothing behind a lock
/// screen, for another user's session or while every display is off, as in a dark wake.
enum SessionState {
  @MainActor static func locked() -> Bool {
    var count: UInt32 = 0
    var ids = [CGDirectDisplayID](repeating: 0, count: 32)
    let known = CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success
    return locked(
      session: CGSessionCopyCurrentDictionary() as? [String: Any],
      frontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
      asleep: known ? ids.prefix(Int(count)).map { CGDisplayIsAsleep($0) != 0 } : nil)
  }

  /// The console and display values are documented. The lock key and the lock screen's bundle ID are
  /// not. If both change, a locked session looks unlocked, unless its notification still arrives.
  static func locked(session: [String: Any]?, frontmost: String?, asleep: [Bool]?) -> Bool {
    guard let session else { return true }
    if session[kCGSessionOnConsoleKey] as? Bool == false { return true }
    if session["CGSSessionScreenIsLocked"] as? Bool == true { return true }
    if frontmost == "com.apple.loginwindow" { return true }
    return asleep?.allSatisfy { $0 } ?? false
  }
}

/// One run loop for the window callbacks of all watched apps. Handles stay on its thread. Only
/// events cross to the main actor, and none arrive after `stop`.
///
/// Registering talks to the app, which may hang. Then the callbacks of others wait for its timeout,
/// so a failed registration is not repeated soon. Until it works the app is polled.
final class EventThread: Sendable {
  struct Registration {
    let source: CFRunLoopSource
    /// Kept alive until the registration is removed.
    let owner: AnyObject?
    /// False when some notifications are missing and polling must cover for them.
    let complete: Bool
  }

  /// Runs on the event thread. Returning nil leaves the app on polling until the next try.
  typealias Register = @Sendable (_ process: ProcessIdentity, EventThread) -> Registration?

  /// The first delay before registering again. It doubles up to the longest.
  private static let retry: CFTimeInterval = 0.5
  private static let longestRetry: CFTimeInterval = 60

  private struct State {
    var loop: CFRunLoop?
    var wake: CFRunLoopSource?
    var stopped = false
    var watched: Set<ProcessIdentity> = []
    /// Apps whose window created a gap in its notifications.
    var degraded: Set<ProcessIdentity> = []
    /// Apps that changed since the last delivery.
    var changed: Set<ProcessIdentity> = []
  }

  private let state = OSAllocatedUnfairLock(uncheckedState: State())
  private let register: Register
  private let receive: @MainActor @Sendable (ObservationEvent) -> Void

  init(
    register: @escaping Register,
    _ receive: @escaping @MainActor @Sendable (ObservationEvent) -> Void
  ) {
    self.register = register
    self.receive = receive
  }

  func start(finished: @escaping @Sendable () -> Void = {}) {
    let thread = Thread { [self] in
      autoreleasepool { run() }
      finished()
    }
    thread.name = "Azulejos window notifications"
    thread.start()
  }

  func isWatched(_ process: ProcessIdentity) -> Bool {
    state.withLock { !$0.stopped && $0.watched.contains(process) }
  }

  func watch(_ processes: Set<ProcessIdentity>) {
    let changed = state.withLock { state in
      defer { state.watched = processes }
      return state.watched != processes
    }
    if changed { wake() }
  }

  func stop() {
    state.withLock { $0.stopped = true }
    wake()
  }

  private func wake() {
    let (loop, source) = state.withLockUnchecked { ($0.loop, $0.wake) }
    guard let loop, let source else { return }
    CFRunLoopSourceSignal(source)
    CFRunLoopWakeUp(loop)
  }

  private struct Attempt {
    var registration: Registration?
    var delay = EventThread.retry
    /// When to try again, or nil if nothing is missing.
    var due: CFAbsoluteTime?
  }

  private func run() {
    guard let loop = CFRunLoopGetCurrent() else { return }
    var context = CFRunLoopSourceContext()
    context.perform = { _ in }
    guard let wake = CFRunLoopSourceCreate(nil, 0, &context) else { return }
    CFRunLoopAddSource(loop, wake, .defaultMode)
    state.withLockUnchecked {
      $0.loop = loop
      $0.wake = wake
    }
    func remove(_ registration: Registration?) {
      guard let registration else { return }
      CFRunLoopRemoveSource(loop, registration.source, .defaultMode)
      CFRunLoopSourceInvalidate(registration.source)
      withExtendedLifetime(registration.owner) {}
    }
    var attempts: [ProcessIdentity: Attempt] = [:]
    while true {
      let (stopped, watched, degraded) = state.withLock { state in
        defer { state.degraded = [] }
        return (state.stopped, state.watched, state.degraded)
      }
      if stopped { break }
      for (process, attempt) in attempts where !watched.contains(process) {
        remove(attempt.registration)
        attempts[process] = nil
      }
      let now = CFAbsoluteTimeGetCurrent()
      for process in degraded where attempts[process]?.due == nil {
        guard let delay = attempts[process]?.delay else { continue }
        attempts[process]?.due = now + delay
      }
      // One at a time, so that a change of what is watched never waits for more than one app.
      let next = watched.filter { process in
        attempts[process].map { $0.due ?? .infinity <= now } ?? true
      }.min { $0.pid < $1.pid }
      if let process = next {
        var attempt = attempts[process] ?? Attempt()
        remove(attempt.registration)
        attempt.registration = autoreleasepool { register(process, self) }
        if let registration = attempt.registration {
          CFRunLoopAddSource(loop, registration.source, .defaultMode)
        }
        let works = attempt.registration?.complete == true
        attempt.due = works ? nil : CFAbsoluteTimeGetCurrent() + attempt.delay
        attempt.delay = works ? Self.retry : min(attempt.delay * 2, Self.longestRetry)
        attempts[process] = attempt
        send(.notifications(process, works))
      }
      let due = attempts.values.compactMap(\.due).min() ?? .infinity
      let wait = next == nil ? max(0, min(due - CFAbsoluteTimeGetCurrent(), 3600)) : 0
      autoreleasepool { _ = CFRunLoopRunInMode(.defaultMode, wait, true) }
    }
    state.withLockUnchecked {
      $0.loop = nil
      $0.wake = nil
    }
    for attempt in attempts.values { remove(attempt.registration) }
    CFRunLoopSourceInvalidate(wake)
  }

  /// Report a change. At most one delivery is in flight, however fast callbacks arrive.
  func changed(_ process: ProcessIdentity) {
    let first = state.withLock { state in
      defer { state.changed.insert(process) }
      return state.changed.isEmpty
    }
    guard first else { return }
    DispatchQueue.main.async { [self] in
      let changed = state.withLock { state in
        defer { state.changed = [] }
        return state.changed
      }
      for process in changed { deliver(.app(process), of: process) }
    }
  }

  /// A window could not be watched. The app is polled until registering again works.
  func degraded(_ process: ProcessIdentity) {
    _ = state.withLock { $0.degraded.insert(process) }
    send(.notifications(process, false))
    wake()
  }

  private func send(_ event: ObservationEvent) {
    guard case .notifications(let process, _) = event else { return }
    DispatchQueue.main.async { [self] in deliver(event, of: process) }
  }

  private func deliver(_ event: ObservationEvent, of process: ProcessIdentity) {
    MainActor.assumeIsolated { if isWatched(process) { receive(event) } }
  }
}

/// The observer of one app. Callbacks borrow it, and the event thread removes their source before
/// it lets go of this.
private final class WindowNotifications {
  private let process: ProcessIdentity
  private let thread: EventThread
  private var observer: AXObserver?

  private init(_ process: ProcessIdentity, _ thread: EventThread) {
    self.process = process
    self.thread = thread
  }

  /// Runs on the event thread. Gives up at the first failure, which can be a timeout.
  static func register(
    _ process: ProcessIdentity, on thread: EventThread
  ) -> EventThread.Registration? {
    let owner = WindowNotifications(process, thread)
    guard let (source, complete) = owner.observe() else { return nil }
    return EventThread.Registration(source: source, owner: owner, complete: complete)
  }

  private func observe() -> (CFRunLoopSource, complete: Bool)? {
    let status = AXObserverCreate(
      process.pid,
      { _, element, name, context in
        guard let context else { return }
        let owner = Unmanaged<WindowNotifications>.fromOpaque(context).takeUnretainedValue()
        owner.thread.changed(owner.process)
        if name as String == kAXWindowCreatedNotification, !owner.watch(element) {
          owner.thread.degraded(owner.process)
        }
      }, &observer)
    guard status == .success, let observer else { return nil }
    let app = AXUIElementCreateApplication(process.pid)
    AXUIElementSetMessagingTimeout(app, 0.5)
    for name in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification] {
      guard add(name, app) else { return nil }
    }
    var raw: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw) == .success,
      let windows = raw as? [AXUIElement]
    else { return nil }
    let complete = windows.allSatisfy { thread.isWatched(process) && watch($0) }
    return (AXObserverGetRunLoopSource(observer), complete)
  }

  /// Closing a window during registration is not a failure.
  private func watch(_ window: AXUIElement) -> Bool {
    AXUIElementSetMessagingTimeout(window, 0.5)
    return [
      kAXUIElementDestroyedNotification, kAXMovedNotification, kAXResizedNotification,
      kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
    ].allSatisfy { add($0, window) }
  }

  private func add(_ name: String, _ element: AXUIElement) -> Bool {
    guard let observer else { return false }
    let context = Unmanaged.passUnretained(self).toOpaque()
    switch AXObserverAddNotification(observer, element, name as CFString, context) {
    case .success, .notificationAlreadyRegistered, .invalidUIElement: return true
    default: return false
    }
  }
}
