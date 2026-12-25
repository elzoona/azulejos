import AppKit
import AzulejosCore

/// A running app that can be tiled.
struct AppEntry: Identifiable, Equatable, Sendable {
  let process: ProcessIdentity
  let name: String
  /// Nil for a bare executable. Such an app can be excluded only until it exits.
  let bundle: String?
  var id: ProcessIdentity { process }
}

/// What the main actor reads from AppKit about apps and displays.
@MainActor
enum Desktop {
  /// Every regular app except this one, by name.
  static func apps() -> [AppEntry] {
    NSWorkspace.shared.runningApplications.compactMap { app in
      guard app != .current,
        isManageable(bundle: app.bundleIdentifier, regular: app.activationPolicy == .regular),
        let process = ProcessIdentity(app), let name = app.localizedName
      else { return nil }
      return AppEntry(process: process, name: name, bundle: app.bundleIdentifier)
    }.sorted { ($0.name.lowercased(), $0.process.pid) < ($1.name.lowercased(), $1.process.pid) }
  }

  /// Another copy of this app is left alone too.
  static func isManageable(
    bundle: String?, regular: Bool, own: String? = Bundle.main.bundleIdentifier
  ) -> Bool {
    regular && (bundle == nil || bundle?.lowercased() != own?.lowercased())
  }

  static func frontmost() -> ProcessIdentity? {
    NSWorkspace.shared.frontmostApplication.flatMap { ProcessIdentity($0) }
  }

  /// Other apps that arrange all windows. Two at once would move the same ones in turns.
  private static let rivals = [
    "bobko.aerospace", "com.amethyst.amethyst", "elzoona.spacegaucho", "anomaly.spaceman",
  ]
  /// The name of one that runs.
  static func rival() -> String? {
    NSWorkspace.shared.runningApplications.first {
      rivals.contains($0.bundleIdentifier?.lowercased() ?? "")
    }.map { $0.localizedName ?? "Another window manager" }
  }

  /// macOS shows its own request once, and lists this app in System Settings.
  static func askAccess() {
    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
  }

  static func openAccessSettings() {
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    {
      NSWorkspace.shared.open(url)
    }
  }

  static func activate(_ process: ProcessIdentity) {
    guard let app = NSRunningApplication(processIdentifier: process.pid),
      ProcessIdentity(app) == process
    else { return }
    app.activate(options: [])
  }

  private static var identities = DisplayIdentities()

  /// As macOS names them, by the same IDs as `screens`.
  static func displayNames() -> [UInt32: String] {
    let names = NSScreen.screens.filter { $0.deviceDescription[.screenNumber] is NSNumber }
      .map(\.localizedName)
    return Dictionary(zip(screens().map(\.id), names)) { first, _ in first }
  }

  /// Usable areas in the coordinates of Accessibility, which start at the top left.
  static func screens() -> [Display] {
    let top = NSScreen.screens.first?.frame.maxY ?? 0
    let screens = NSScreen.screens.compactMap {
      screen -> (id: UInt32, area: CGRect, bounds: CGRect)? in
      guard
        let number = screen.deviceDescription[.screenNumber] as? NSNumber
      else { return nil }
      var (area, bounds) = (screen.visibleFrame, screen.frame)
      area.origin.y = top - area.maxY
      bounds.origin.y = top - bounds.maxY
      return (number.uint32Value, area, bounds)
    }
    let uuids = screens.map { screen in
      let uuid = CGDisplayCreateUUIDFromDisplayID(screen.id)?.takeRetainedValue()
      return uuid.flatMap { CFUUIDCreateString(nil, $0) as String? }
    }
    let ids = identities.stable(zip(screens, uuids).map { ($0.id, $1) })
    let shown = Spaces.shown()
    return screens.indices.map { index in
      let spaces = Spaces.entry(for: uuids[index], in: shown)
      return Display(
        id: ids[index], area: screens[index].area, bounds: screens[index].bounds,
        space: spaces?.current ?? 0, desktops: spaces?.desktops, key: uuids[index],
        // Without UUIDs their order is the best that is left.
        desktopKeys: spaces.map { $0.keys ?? $0.desktops.indices.map { "\($0)" } })
    }
  }

  /// The normal windows on screen of regular apps, front to back, in the same coordinates. Others,
  /// such as Dock tools, show windows that never have the focus. The window server keeps
  /// these frames up to date during a drag, and no app is asked for them. Needs no permission.
  static func windows() -> [WindowSample] {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[CFString: Any]] ?? []
    var regular: [pid_t: Bool] = [:]
    func isRegular(_ pid: pid_t) -> Bool {
      if let known = regular[pid] { return known }
      let answer = NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
      regular[pid] = answer
      return answer
    }
    return list.compactMap { window in
      guard (window[kCGWindowLayer] as? NSNumber)?.intValue == 0,
        let pid = (window[kCGWindowOwnerPID] as? NSNumber)?.int32Value, isRegular(pid),
        let id = (window[kCGWindowNumber] as? NSNumber)?.uint32Value,
        let bounds = window[kCGWindowBounds] as? NSDictionary,
        let frame = CGRect(dictionaryRepresentation: bounds)
      else { return nil }
      return WindowSample(id: id, frame: frame)
    }
  }

  /// The other way around, for a window of this app.
  static func appKitFrame(_ frame: CGRect) -> CGRect {
    let top = NSScreen.screens.first?.frame.maxY ?? 0
    return CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
  }

  /// In the same coordinates as `screens`.
  static func pointer() -> CGPoint {
    let point = NSEvent.mouseLocation
    return CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y)
  }
}

/// macOS can give a display another ID when it is connected again. Its UUID stays, so the first ID
/// seen for a UUID is used for as long as this app runs.
struct DisplayIdentities {
  private var known: [String: UInt32] = [:]

  mutating func stable(_ displays: [(id: UInt32, uuid: String?)]) -> [UInt32] {
    var used: Set<UInt32> = []
    return displays.map { display in
      var id = display.uuid.flatMap { known[$0] } ?? display.id
      let isNew = display.uuid.map { known[$0] == nil } ?? true
      // The ID may have belonged to another display before.
      while used.contains(id) || isNew && known.values.contains(id) { id &+= 1 }
      if isNew, let uuid = display.uuid { known[uuid] = id }
      used.insert(id)
      return id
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
      self = app.isTerminated || identity != nil && identity != process ? .exited : .running
    } else {
      self = kill(process.pid, 0) == -1 && errno == ESRCH ? .exited : .unknown
    }
  }
}

extension NSDeviceDescriptionKey {
  fileprivate static let screenNumber = NSDeviceDescriptionKey("NSScreenNumber")
}
