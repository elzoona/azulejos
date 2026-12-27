import AppKit
import ApplicationServices
import AzulejosCore
import os

extension ProcessIdentity {
  init?(_ app: NSRunningApplication) {
    let pid = app.processIdentifier
    guard !app.isTerminated else { return nil }
    // Saved records have the launch date, and the two differ by some milliseconds. So it goes first.
    let date = app.launchDate.map { UInt64($0.timeIntervalSince1970 * 1000) }
    guard let launchedAt = date ?? Self.processStart(pid) else { return nil }
    self.init(pid: pid, launchedAt: launchedAt)
  }

  /// When the kernel started a process, in milliseconds. macOS gives no launch date to Finder and to
  /// apps that something other than Launch Services started.
  private static func processStart(_ pid: pid_t) -> UInt64? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
    let start = info.kp_proc.p_starttime
    return UInt64(start.tv_sec) * 1000 + UInt64(start.tv_usec) / 1000
  }
}

/// Which windows exist on every Space, their levels and frames, and which are on screen. Needs no Screen Recording access, because
/// it reads neither names nor contents. One answer serves the apps that are read right after it.
private final class WindowList: Sendable {
  static let shared = WindowList()
  /// Shorter than `WindowTracker.closeSpacing`, so the second look at a closed window is a new one.
  private static let age = Duration.milliseconds(50)

  struct Entry {
    let level: Int
    let surface: Surface
  }
  private typealias Windows = [Int32: [UInt32: Entry]]
  private let latest = OSAllocatedUnfairLock<(at: ContinuousClock.Instant, windows: Windows)?>(
    initialState: nil)

  /// `fresh` asks again, because a window was not in the last answer.
  func windows(_ pid: Int32, fresh: Bool = false) throws -> [UInt32: Entry] {
    if !fresh, let latest = latest.withLock({ $0 }), latest.at.duration(to: .now) < Self.age {
      return latest.windows[pid] ?? [:]
    }
    let now = ContinuousClock.now
    guard
      let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[CFString: Any]]
    else { throw AccessError.incomplete("CGWindowListCopyWindowInfo returned no list") }
    var windows: Windows = [:]
    for window in list {
      guard let owner = (window[kCGWindowOwnerPID] as? NSNumber)?.int32Value,
        let id = (window[kCGWindowNumber] as? NSNumber)?.uint32Value
      else { continue }
      let frame = (window[kCGWindowBounds] as? NSDictionary).flatMap {
        CGRect(dictionaryRepresentation: $0)
      }
      windows[owner, default: [:]][id] = Entry(
        level: (window[kCGWindowLayer] as? NSNumber)?.intValue ?? 0,
        surface: Surface(
          frame: frame ?? .null,
          isOnScreen: (window[kCGWindowIsOnscreen] as? NSNumber)?.boolValue == true))
    }
    let result = windows
    latest.withLock { $0 = (now, result) }
    return result[pid] ?? [:]
  }
}

/// Created and destroyed within a single background operation. No AX values leave it.
final class Accessibility: WindowConnection {
  private let process: ProcessIdentity
  private let app: AXUIElement
  private var handles: [UInt32: AXUIElement] = [:]
  private var known: [UInt32: WindowList.Entry] = [:]
  typealias Locations = Spaces.Locations
  private var locations: Locations = ([:], [], [])

  private static func spaceExclusion(_ id: UInt32, in locations: Locations) -> Exclusion? {
    if locations.everywhere.contains(id) { return .everywhere }
    guard let space = locations.single[id] else { return nil }
    if space.id == nil { return .fullscreen }
    return space.isShown ? nil : .elsewhere
  }
  private(set) var evidence = Evidence.incomplete
  private(set) var fixedSizes: [UInt32: CGRect] = [:]
  private(set) var updates: Set<UInt32> = []
  private(set) var steps: [String] = []

  private static func read<T>(_ element: AXUIElement, _ attribute: String) throws -> T {
    var raw: CFTypeRef?
    let operation = "AXUIElementCopyAttributeValue(\(attribute))"
    try AccessError.check(
      AXUIElementCopyAttributeValue(element, attribute as CFString, &raw), operation)
    guard let result = raw as? T else {
      throw AccessError.incomplete(
        "\(operation) returned no value or unexpected type, expected \(T.self)")
    }
    return result
  }

  /// A Boolean attribute, or false when the element definitely does not have it.
  private static func flag(
    _ element: AXUIElement, _ attribute: String, absent: Set<AXError>
  ) throws -> Bool {
    var raw: CFTypeRef?
    let operation = "AXUIElementCopyAttributeValue(\(attribute))"
    let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &raw)
    if absent.contains(status) { return false }
    try AccessError.check(status, operation)
    guard let value = raw as? Bool else {
      throw AccessError.incomplete("\(operation) did not return a Boolean")
    }
    return value
  }

  private static func settable(_ element: AXUIElement, _ attribute: String) throws -> Bool {
    var result = DarwinBoolean(false)
    try AccessError.check(
      AXUIElementIsAttributeSettable(element, attribute as CFString, &result),
      "AXUIElementIsAttributeSettable(\(attribute))")
    return result.boolValue
  }

  /// Answers that mean an element lacks an attribute, as opposed to a read that failed.
  private static let lacking: Set<AXError> = [
    .attributeUnsupported, .noValue, .notImplemented, .failure,
  ]

  private static func isStandard(_ window: AXUIElement) throws -> Bool {
    var raw: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &raw)
    if status == .attributeUnsupported || status == .noValue { return false }
    try AccessError.check(status, "AXUIElementCopyAttributeValue(AXSubrole)")
    return raw as? String == kAXStandardWindowSubrole
  }

  private static func exclusion(
    _ window: AXUIElement, standard: Bool, level: Int?
  ) throws -> Exclusion? {
    try Exclusion.classify(
      hidden: false,
      minimized: flag(window, kAXMinimizedAttribute, absent: standard ? [] : lacking),
      fullscreen: flag(
        window, "AXFullScreen", absent: standard ? [.attributeUnsupported] : lacking),
      standard: standard, normalLevel: level ?? 0 == 0,
      modal: flag(window, kAXModalAttribute, absent: lacking),
      movable: settable(window, kAXPositionAttribute),
      resizable: settable(window, kAXSizeAttribute))
  }

  /// The name that the developer gave the window in its nib file. Users never see it, and no
  /// translation changes it. Most windows have none.
  private static func identifier(_ window: AXUIElement) throws -> String? {
    var raw: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(window, kAXIdentifierAttribute as CFString, &raw)
    if lacking.contains(status) { return nil }
    try AccessError.check(status, "AXUIElementCopyAttributeValue(AXIdentifier)")
    return raw as? String
  }

  /// Sparkle, which many apps update themselves with, offers the update in a window of this name. It
  /// is a standard window, so nothing else tells it from others.
  static func isUpdate(_ identifier: String?) -> Bool {
    identifier == "SUUpdateAlert"
  }

  private func isHidden() throws -> Bool {
    var raw: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(app, kAXHiddenAttribute as CFString, &raw)
    if status == .success, let hidden = raw as? Bool { return hidden }
    if !Self.lacking.contains(status) {
      try AccessError.check(status, "AXUIElementCopyAttributeValue(AXHidden)")
    }
    return NSRunningApplication(processIdentifier: process.pid)?.isHidden ?? false
  }

  // macOS has no public AX attribute for the corresponding CGWindowID.
  typealias Lookup = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError
  static func windowLookup(_ find: PrivateCalls.Find = PrivateCalls.find) throws -> Lookup {
    guard let symbol = find("_AXUIElementGetWindow") else { throw AccessError.unsupported }
    return unsafeBitCast(symbol, to: Lookup.self)
  }

  /// Menu tracking needs only the current binding, even when automatic tiling is off.
  static func focusedWindow(of process: ProcessIdentity) -> UInt32? {
    guard AXIsProcessTrusted(), let lookup = try? windowLookup(),
      let running = NSRunningApplication(processIdentifier: process.pid),
      ProcessIdentity(running) == process
    else { return nil }
    let app = AXUIElementCreateApplication(process.pid)
    AXUIElementSetMessagingTimeout(app, 0.15)
    guard let window: AXUIElement = try? read(app, kAXFocusedWindowAttribute) else { return nil }
    var id: UInt32 = 0
    guard lookup(window, &id) == .success, id != 0, ProcessIdentity(running) == process else {
      return nil
    }
    return id
  }

  init(_ process: ProcessIdentity, restoring: Bool = false) throws {
    self.process = process
    app = AXUIElementCreateApplication(process.pid)
    guard AXIsProcessTrusted() else { throw AccessError.denied }
    try validate()
    let lookup = try Self.windowLookup()
    AXUIElementSetMessagingTimeout(app, 0.5)
    if try isHidden() {
      evidence = .hidden
      return
    }
    let windows: [AXUIElement] = try Self.read(app, kAXWindowsAttribute)
    let active: AXUIElement? = try? Self.read(app, kAXFocusedWindowAttribute)
    do { known = try WindowList.shared.windows(process.pid) } catch {
      if !restoring { throw error }
    }
    var samples: [WindowSample] = []
    var excluded: [UInt32: Exclusion] = [:]
    var focused: UInt32?
    var refreshed = false
    for (index, window) in windows.enumerated() {
      AXUIElementSetMessagingTimeout(window, 0.5)
      do {
        let standard = try Self.isStandard(window)
        var id: UInt32 = 0
        let status = lookup(window, &id)
        // Some panels and popovers have no window of their own. They can never have been tiled.
        if !standard, status != .apiDisabled, id == 0 || handles[id] != nil { continue }
        try AccessError.check(status, "_AXUIElementGetWindow")
        guard id != 0 else { throw AccessError.incomplete("_AXUIElementGetWindow returned zero") }
        // A real window outranks a panel that reported the same ID.
        if excluded[id] == .auxiliary {
          excluded[id] = nil
          handles[id] = nil
        }
        guard handles[id] == nil else {
          throw AccessError.incomplete("Duplicate window in AXWindows")
        }
        handles[id] = window
        if known[id] == nil, !refreshed {
          refreshed = true
          if let fresh = try? WindowList.shared.windows(process.pid, fresh: true) { known = fresh }
        }
        if let reason = try Self.exclusion(window, standard: standard, level: known[id]?.level) {
          excluded[id] = reason
          // One that does not answer for this stays excluded for now.
          if reason == .fixed, (try? Self.settable(window, kAXPositionAttribute)) == true {
            fixedSizes[id] = try? frame(id)
          }
        } else {
          samples.append(WindowSample(id: id, frame: try frame(id)))
          if Self.isUpdate(try Self.identifier(window)) { updates.insert(id) }
        }
        if let active, CFEqual(active, window) { focused = id }
      } catch let error as AccessError where error.isPermissionLoss {
        throw error
      } catch {
        if !restoring {
          if case AccessError.incomplete(let detail) = error {
            throw AccessError.incomplete("Window \(index+1) of \(windows.count) — \(detail)")
          }
          throw error
        }
      }
    }
    let located = Spaces.locate(Set(known.filter { $0.value.level == 0 }.keys).union(handles.keys))
    locations = located
    // One that is on every Space, or beside a fullscreen window, is left where it is.
    for id in samples.map(\.id) {
      excluded[id] = Self.spaceExclusion(id, in: located)
    }
    samples.removeAll { excluded[$0.id] != nil }
    for id in fixedSizes.keys {
      guard let reason = Self.spaceExclusion(id, in: located) else { continue }
      excluded[id] = reason
      fixedSizes[id] = nil
    }
    // Hiding during the read could make windows look closed or eligible.
    evidence =
      try isHidden()
      ? .hidden
      : .complete(
        windows: samples, excluded: excluded, existing: Set(known.keys), spaces: located.single,
        focused: focused,
        allowsTabReplacement: true,
        surfaces: known.filter { $0.value.level == 0 }.reduce(into: [:]) { surfaces, window in
          let surface = window.value.surface
          surfaces[window.key] = Surface(
            frame: surface.frame, isOnScreen: surface.isOnScreen,
            isOnNoSpace: located.nowhere.contains(window.key))
        })
    try validate()
  }

  /// Optional UI metadata. A slow app costs at most one timeout before we stop asking.
  func readMenuTitles(into cache: MenuTitles) {
    var titles: [UInt32: String] = [:]
    for sample in evidence.windows {
      guard let window = handles[sample.id] else { continue }
      var raw: CFTypeRef?
      let status = AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &raw)
      if status == .cannotComplete { break }
      if status == .success { titles[sample.id] = raw as? String }
    }
    cache.replace(for: process, with: titles)
  }

  func exclusion(_ id: UInt32) throws -> Exclusion? {
    if try isHidden() { return .hidden }
    return try Self.writeExclusion(id, observed: locations, current: Spaces.locate([id])) {
      guard let window = handles[id] else {
        throw AccessError.incomplete("No binding for the requested window")
      }
      let reason = try Self.exclusion(
        window, standard: Self.isStandard(window), level: known[id]?.level)
      return reason == .fixed && fixedSizes[id] != nil ? nil : reason
    }
  }

  /// A valid AX binding alone cannot establish that the window belongs to a visible desktop.
  static func writeExclusion(
    _ id: UInt32, observed: Locations, current: @autoclosure () -> Locations,
    attributes: () throws -> Exclusion?
  ) rethrows -> Exclusion? {
    try spaceExclusion(id, in: observed) ?? spaceExclusion(id, in: current()) ?? attributes()
  }

  private func validate() throws {
    guard let running = NSRunningApplication(processIdentifier: process.pid),
      ProcessIdentity(running) == process
    else { throw AccessError.exited }
  }

  func frame(_ id: UInt32) throws -> CGRect {
    guard let window = handles[id] else {
      throw AccessError.incomplete("No eligible binding for the requested window")
    }
    let position: AXValue = try Self.read(window, kAXPositionAttribute)
    let dimensions: AXValue = try Self.read(window, kAXSizeAttribute)
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(position, .cgPoint, &origin) else {
      throw AccessError.incomplete("AXValueGetValue(AXPosition) expected CGPoint")
    }
    guard AXValueGetValue(dimensions, .cgSize, &size) else {
      throw AccessError.incomplete("AXValueGetValue(AXSize) expected CGSize")
    }
    guard
      origin.x.isFinite, origin.y.isFinite, size.width.isFinite, size.height.isFinite,
      size.width > 0, size.height > 0
    else { throw AccessError.incomplete("AXPosition or AXSize has invalid geometry") }
    return CGRect(origin: origin, size: size)
  }

  func raise(_ id: UInt32) throws {
    try validate()
    guard let window = handles[id] else {
      throw AccessError.incomplete("AXRaise has no eligible binding")
    }
    // The main window is the one that comes forward with the app. Some apps ignore these two, so
    // only raising has to work.
    AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
    AXUIElementSetAttributeValue(window, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    try AccessError.check(
      AXUIElementPerformAction(window, kAXRaiseAction as CFString),
      "AXUIElementPerformAction(AXRaise)")
    // macOS 14 and later can ignore an app in the background that activates another one, but they
    // honor this. The host also activates the app through AppKit, in case it refuses this.
    AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
  }

  func move(_ id: UInt32, to frame: CGRect, within area: CGRect?) throws {
    try validate()
    guard let window = handles[id] else {
      throw AccessError.incomplete("No eligible binding for the requested window")
    }
    steps = []
    // Tiles are written often and need no trace.
    if area != nil, (try? Self.read(app, "AXEnhancedUserInterface") as Bool) == true {
      steps.append("AXEnhancedUserInterface is on")
    }
    func note(_ call: String) {
      guard area != nil else { return }
      steps.append(call + " " + ((try? self.frame(id))?.readable ?? "unreadable"))
    }
    note("start")
    try Self.place(
      window, frame, within: area, resizes: fixedSizes[id] == nil, note: note)
  }

  /// Each call writes the value that it is given. On the way that is not always the final one. An
  /// attempt to resize a window that does not allow it is an error, so without `resizes` it only moves.
  static func place(
    _ window: AXUIElement, _ frame: CGRect, within area: CGRect?, resizes: Bool = true,
    note: (String) -> Void = { _ in }
  ) throws {
    func write(_ attribute: String, _ value: AXValue?) throws {
      guard let value else { throw AccessError.write("AXValueCreate(\(attribute)) failed") }
      try AccessError.check(
        AXUIElementSetAttributeValue(window, attribute as CFString, value),
        "AXUIElementSetAttributeValue(\(attribute))", writing: true)
    }
    try Moves.place(
      frame, within: area,
      resize: { size in
        guard resizes else { return }
        var size = size
        try write(kAXSizeAttribute, AXValueCreate(.cgSize, &size))
        note("sized")
      },
      reposition: { point in
        var point = point
        try write(kAXPositionAttribute, AXValueCreate(.cgPoint, &point))
        note("moved")
      })
  }
}
