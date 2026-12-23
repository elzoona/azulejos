import AppKit
import ApplicationServices
import SpacegauchoCore
import os

@MainActor
protocol ObservationSources {
  func start(
    _ process: ProcessIdentity, _ receive: @escaping @MainActor @Sendable (ObservationEvent) -> Void
  )
  func stop()
}

/// Window, application, display and power notifications for one process.
@MainActor
final class SystemSources: ObservationSources {
  typealias Register = @Sendable (_ pid: Int32, EventThread) -> EventThread.Registration?
  private let workspace: NotificationCenter
  private let application: NotificationCenter
  private let locks: NotificationCenter
  private let register: Register
  private var lockObserver: LockObserver?
  private var windows: EventThread?
  private var tokens: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

  init(
    workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
    application: NotificationCenter = .default,
    locks: NotificationCenter = DistributedNotificationCenter.default(),
    register: @escaping Register = { WindowNotifications.register($0, on: $1) }
  ) {
    self.workspace = workspace
    self.application = application
    self.locks = locks
    self.register = register
  }

  func start(
    _ process: ProcessIdentity, _ receive: @escaping @MainActor @Sendable (ObservationEvent) -> Void
  ) {
    stop()
    for name in [
      NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didHideApplicationNotification,
      NSWorkspace.didUnhideApplicationNotification, NSWorkspace.didActivateApplicationNotification,
    ] {
      let token = workspace.addObserver(forName: name, object: nil, queue: .main) { note in
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard app?.processIdentifier == process.pid else { return }
        MainActor.assumeIsolated { receive(.changed) }
      }
      tokens.append((workspace, token))
    }
    // Displays can sleep without the Mac. Windows are not reliably readable then either.
    let events: [(NotificationCenter, Notification.Name, ObservationEvent)] = [
      (workspace, NSWorkspace.willSleepNotification, .sleep),
      (workspace, NSWorkspace.screensDidSleepNotification, .sleep),
      (workspace, NSWorkspace.didWakeNotification, .wake),
      (workspace, NSWorkspace.screensDidWakeNotification, .wake),
      // Fast user switching. Another user is on screen.
      (workspace, NSWorkspace.sessionDidResignActiveNotification, .locked),
      (workspace, NSWorkspace.sessionDidBecomeActiveNotification, .unlocked),
      // Windows on the Space that was left disappear from Accessibility.
      (workspace, NSWorkspace.activeSpaceDidChangeNotification, .changed),
      (application, NSApplication.didChangeScreenParametersNotification, .displays),
    ]
    for (center, name, event) in events {
      let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { receive(event) }
      }
      tokens.append((center, token))
    }
    lockObserver = LockObserver(locks, receive)
    let thread = EventThread(receive)
    let register = register
    thread.start(register: { register(process.pid, thread) })
    windows = thread
  }

  func stop() {
    windows?.stop()
    windows = nil
    lockObserver?.stop()
    lockObserver = nil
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

/// A dedicated run loop for native window callbacks. Handles stay on this thread. Only events
/// cross to the main actor, and none arrive after `stop`.
final class EventThread: Sendable {
  struct Registration {
    let source: CFRunLoopSource
    /// Kept alive until the run loop ends.
    let owner: AnyObject?
    /// False when some notifications are missing and polling must cover for them.
    let complete: Bool
  }

  private struct State {
    var loop: CFRunLoop?
    var stopped = false
    var queued = false
  }

  private let state = OSAllocatedUnfairLock(uncheckedState: State())
  private let receive: @MainActor @Sendable (ObservationEvent) -> Void

  init(_ receive: @escaping @MainActor @Sendable (ObservationEvent) -> Void) {
    self.receive = receive
  }

  var stopped: Bool { state.withLock { $0.stopped } }

  /// Registers on the new thread. Returning nil leaves the session on polling.
  func start(
    finished: @escaping @Sendable () -> Void = {},
    register: @escaping @Sendable () -> Registration?
  ) {
    let thread = Thread { [self] in
      autoreleasepool { run(register) }
      finished()
    }
    thread.name = "Spacegaucho window notifications"
    thread.start()
  }

  private func run(_ register: () -> Registration?) {
    guard !stopped, let registration = register() else { return send(.notifications(false)) }
    let loop = CFRunLoopGetCurrent()
    CFRunLoopAddSource(loop, registration.source, .defaultMode)
    let live = state.withLockUnchecked { state in
      if !state.stopped { state.loop = loop }
      return !state.stopped
    }
    if live {
      send(.notifications(registration.complete))
      CFRunLoopRun()
    }
    CFRunLoopRemoveSource(loop, registration.source, .defaultMode)
    CFRunLoopSourceInvalidate(registration.source)
    withExtendedLifetime(registration.owner) {}
  }

  func stop() {
    let loop = state.withLockUnchecked { state in
      state.stopped = true
      defer { state.loop = nil }
      return state.loop
    }
    guard let loop else { return }
    // A block also works in the moment before the loop starts, when CFRunLoopStop does nothing.
    CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) {
      CFRunLoopStop(CFRunLoopGetCurrent())
    }
    CFRunLoopWakeUp(loop)
  }

  /// Report a change. At most one is in flight, however fast callbacks arrive.
  func changed() {
    let first = state.withLock { state in
      defer { state.queued = true }
      return !state.queued
    }
    guard first else { return }
    DispatchQueue.main.async { [self] in
      state.withLock { $0.queued = false }
      deliver(.changed)
    }
  }

  func degraded() { send(.notifications(false)) }

  private func send(_ event: ObservationEvent) {
    DispatchQueue.main.async { [self] in deliver(event) }
  }

  private func deliver(_ event: ObservationEvent) {
    MainActor.assumeIsolated { if !stopped { receive(event) } }
  }
}

private enum WindowNotifications {
  /// Runs on the event thread. The thread outlives the observer, so callbacks can borrow it.
  static func register(_ pid: Int32, on thread: EventThread) -> EventThread.Registration? {
    var created: AXObserver?
    let status = AXObserverCreate(
      pid,
      { observer, element, name, context in
        guard let context else { return }
        let thread = Unmanaged<EventThread>.fromOpaque(context).takeUnretainedValue()
        thread.changed()
        if name as String == kAXWindowCreatedNotification,
          !WindowNotifications.watch(element, observer, thread)
        {
          thread.degraded()
        }
      }, &created)
    guard status == .success, let observer = created else { return nil }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.5)
    for name in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification] {
      guard add(name, app, observer, thread) else { return nil }
    }
    var raw: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw) == .success,
      let windows = raw as? [AXUIElement]
    else { return nil }
    var complete = true
    for window in windows {
      guard !thread.stopped else { return nil }
      if !watch(window, observer, thread) { complete = false }
    }
    return EventThread.Registration(
      source: AXObserverGetRunLoopSource(observer), owner: observer, complete: complete)
  }

  /// Closing a window during registration is not a failure.
  static func watch(_ window: AXUIElement, _ observer: AXObserver, _ thread: EventThread) -> Bool {
    AXUIElementSetMessagingTimeout(window, 0.5)
    return [
      kAXUIElementDestroyedNotification, kAXMovedNotification, kAXResizedNotification,
      kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
    ].allSatisfy { add($0, window, observer, thread) }
  }

  private static func add(
    _ name: String, _ element: AXUIElement, _ observer: AXObserver, _ thread: EventThread
  ) -> Bool {
    let context = Unmanaged.passUnretained(thread).toOpaque()
    switch AXObserverAddNotification(observer, element, name as CFString, context) {
    case .success, .notificationAlreadyRegistered, .invalidUIElement: return true
    default: return false
    }
  }
}
