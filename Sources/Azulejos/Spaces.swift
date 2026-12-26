import AppKit
import AzulejosCore

/// Which Spaces the displays show and which one each window is on, as the window server says.
///
/// macOS has no public API for this. These calls only read, need no permission and work on windows
/// that are out of sight, where Accessibility sees nothing. If one is missing, everything counts as
/// one Space, and windows on others are treated as before: kept while no window of their app is
/// listed.
enum Spaces {
  struct Calls: Sendable {
    typealias Connection = @convention(c) () -> Int32
    typealias Managed = @convention(c) (Int32) -> Unmanaged<CFArray>?
    typealias OfWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    typealias Animating = @convention(c) (Int32, CFString) -> Bool

    let connection: Int32?
    let managed: Managed?
    let ofWindows: OfWindows?
    let animating: Animating?

    init(_ find: PrivateCalls.Find) {
      func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        find(name).map { unsafeBitCast($0, to: type) }
      }
      connection = symbol("CGSMainConnectionID", Connection.self)?()
      managed = symbol("CGSCopyManagedDisplaySpaces", Managed.self)
      ofWindows = symbol("CGSCopySpacesForWindows", OfWindows.self)
      animating = symbol("SLSManagedDisplayIsAnimating", Animating.self)
    }

    static let system = Calls(PrivateCalls.find)
  }

  /// The Spaces of one display, or of all if they do not have separate ones.
  struct Shown: Equatable, Sendable {
    /// The UUID of the display, or `Main` for all.
    let display: String
    let current: UInt64
    let desktops: [UInt64]
    /// The UUIDs of the desktops, which macOS keeps when it restarts. That of the first one ever made
    /// is empty.
    var keys: [String]?
    /// Those of fullscreen windows.
    var fullscreen: [UInt64] = []
  }

  static func shown(_ calls: Calls = .system) -> [Shown] {
    guard let connection = calls.connection, let managed = calls.managed, calls.ofWindows != nil,
      let list = managed(connection)?.takeRetainedValue() as? [[String: Any]]
    else { return [] }
    return parse(list)
  }

  static func parse(_ list: [[String: Any]]) -> [Shown] {
    func id(_ space: [String: Any]) -> UInt64? {
      (space["ManagedSpaceID"] as? NSNumber)?.uint64Value
    }
    return list.compactMap { entry in
      guard let display = entry["Display Identifier"] as? String,
        let current = (entry["Current Space"] as? [String: Any]).flatMap(id),
        let spaces = entry["Spaces"] as? [[String: Any]]
      else { return nil }
      let isDesktop = { (space: [String: Any]) in (space["type"] as? NSNumber)?.intValue == 0 }
      let own = spaces.filter { isDesktop($0) && id($0) != nil }
      let desktops = own.compactMap(id)
      let keys = own.compactMap { $0["uuid"] as? String }
      return desktops.isEmpty
        ? nil
        : Shown(
          display: display, current: current, desktops: desktops,
          keys: Set(keys).count == desktops.count ? keys : nil,
          fullscreen: spaces.filter { !isDesktop($0) }.compactMap(id))
    }
  }

  /// The entry for a display. A single one that names no display is for all of them.
  static func entry(for uuid: String?, in shown: [Shown]) -> Shown? {
    shown.first { $0.display == uuid }
      ?? (shown.count == 1 ? shown.first { $0.display == "Main" } : nil)
  }

  /// Windows on every Space, those on none, and the only Space of all others. A window of which that is
  /// not known is in none of them.
  typealias Locations = (
    single: [UInt32: WindowSpace], everywhere: Set<UInt32>, nowhere: Set<UInt32>
  )

  static func locate(
    _ windows: some Sequence<UInt32>, _ calls: Calls = .system
  ) -> Locations {
    let shown = shown(calls)
    guard !shown.isEmpty, let connection = calls.connection, let ofWindows = calls.ofWindows
    else { return ([:], [], []) }
    // One call per window, because the answer for several does not say which is where.
    let spaces = windows.compactMap { window in
      let answer = ofWindows(connection, 7, [NSNumber(value: window)] as CFArray)
      return (answer?.takeRetainedValue() as? [UInt64]).map { (window, $0) }
    }
    return locate(spaces, shown)
  }

  static func locate(
    _ windows: [(window: UInt32, spaces: [UInt64])], _ shown: [Shown]
  ) -> Locations {
    let current = Set(shown.map(\.current))
    let desktops = Set(shown.flatMap(\.desktops))
    // One that belongs to no display is unknown, as while a display comes back.
    let known = desktops.union(shown.flatMap(\.fullscreen))
    var single: [UInt32: WindowSpace] = [:]
    var (everywhere, nowhere): (Set<UInt32>, Set<UInt32>) = ([], [])
    for (window, spaces) in windows {
      if spaces.count > 1 {
        everywhere.insert(window)
      } else if spaces.isEmpty {
        nowhere.insert(window)
      } else if let space = spaces.first, known.contains(space) {
        single[window] = WindowSpace(
          id: desktops.contains(space) ? space : nil, isShown: current.contains(space))
      }
    }
    return (single, everywhere, nowhere)
  }

  // MARK: Transitions

  /// Whether a display slides from one Space to another now.
  static func isSliding(_ calls: Calls = .system) -> Bool {
    guard let connection = calls.connection, let animating = calls.animating else { return false }
    return shown(calls).contains { animating(connection, $0.display as CFString) }
  }

  /// Mission Control, App Exposé or Show Desktop. They cover a display with a surface of the Dock at
  /// layer 18, or from macOS 27 of the window manager at 18 or 19. Stage Manager has small ones.
  static func isOverview(layer: Int, bundle: String?, frame: CGRect, displays: [CGRect]) -> Bool {
    let owns =
      switch bundle {
      case "com.apple.dock": layer == 18
      case "com.apple.WindowManager": layer == 18 || layer == 19
      default: false
      }
    return owns && displays.contains { frame.insetBy(dx: -1, dy: -1).contains($0) }
  }

  private static func isOverviewOpen(_ displays: [CGRect]) -> Bool {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[CFString: Any]]
    else { return false }
    return list.contains { window in
      guard let layer = (window[kCGWindowLayer] as? NSNumber)?.intValue, (18...19).contains(layer),
        let pid = (window[kCGWindowOwnerPID] as? NSNumber)?.int32Value,
        let bounds = window[kCGWindowBounds] as? NSDictionary,
        let frame = CGRect(dictionaryRepresentation: bounds)
      else { return false }
      let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
      return isOverview(layer: layer, bundle: bundle, frame: frame, displays: displays)
    }
  }

  /// What keeps windows from being where they will stay.
  enum Transition: Equatable, Sendable { case slide, overview }

  @MainActor static func transition(_ displays: [Display]) -> Transition? {
    if isOverviewOpen(displays.map(\.bounds)) { return .overview }
    return isSliding() ? .slide : nil
  }
}
