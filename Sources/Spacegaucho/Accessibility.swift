import AppKit
import ApplicationServices
import SpacegauchoCore

extension ProcessIdentity {
  init?(_ app: NSRunningApplication) {
    guard let date = app.launchDate, !app.isTerminated else { return nil }
    self.init(pid: app.processIdentifier, launchedAt: UInt64(date.timeIntervalSince1970 * 1000))
  }
}

/// One process's windows, opened, used and released within a single background operation.
protocol WindowConnection: WindowBackend {
  var samples: [WindowSample] { get }
  var focused: UInt32? { get }
  func raise(_ id: UInt32) throws
}

/// Created and destroyed within a single background operation. No AX values leave it.
final class Accessibility: WindowConnection {
  private let process: ProcessIdentity
  private var handles: [UInt32: AXUIElement] = [:]
  private(set) var samples: [WindowSample] = []
  private(set) var focused: UInt32?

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

  init(_ process: ProcessIdentity, restoring: Bool = false) throws {
    self.process = process
    guard AXIsProcessTrusted() else { throw AccessError.denied }
    try validate()
    // macOS has no public AX attribute for the corresponding CGWindowID.
    typealias Lookup = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow")
    else { throw AccessError.unsupported }
    let lookup = unsafeBitCast(symbol, to: Lookup.self)
    let app = AXUIElementCreateApplication(process.pid)
    AXUIElementSetMessagingTimeout(app, 0.5)
    let windows: [AXUIElement] = try Self.read(app, kAXWindowsAttribute)
    let active: AXUIElement? = try? Self.read(app, kAXFocusedWindowAttribute)
    for (index, window) in windows.enumerated() {
      AXUIElementSetMessagingTimeout(window, 0.5)
      do {
        let role: String = try Self.read(window, kAXSubroleAttribute)
        let minimized: Bool = try Self.read(window, kAXMinimizedAttribute)
        guard role == kAXStandardWindowSubrole, !minimized else { continue }
        var fullscreen: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &fullscreen)
        if status != .attributeUnsupported {
          try AccessError.check(status, "AXUIElementCopyAttributeValue(AXFullScreen)")
          guard let full = fullscreen as? Bool else {
            throw AccessError.incomplete("AXFullScreen did not return a Boolean")
          }
          if full { continue }
        }
        var movable = DarwinBoolean(false)
        var resizable = DarwinBoolean(false)
        try AccessError.check(
          AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &movable),
          "AXUIElementIsAttributeSettable(AXPosition)")
        try AccessError.check(
          AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &resizable),
          "AXUIElementIsAttributeSettable(AXSize)")
        guard movable.boolValue && resizable.boolValue else { continue }
        var id: UInt32 = 0
        try AccessError.check(lookup(window, &id), "_AXUIElementGetWindow")
        guard id != 0 else { throw AccessError.incomplete("_AXUIElementGetWindow returned zero") }
        guard handles[id] == nil else {
          throw AccessError.incomplete("Duplicate window in AXWindows")
        }
        handles[id] = window
        samples.append(WindowSample(id: id, frame: try frame(id)))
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
    try validate()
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
    try AccessError.check(
      AXUIElementPerformAction(window, kAXRaiseAction as CFString),
      "AXUIElementPerformAction(AXRaise)")
  }

  func move(_ id: UInt32, to frame: CGRect) throws {
    try validate()
    guard let window = handles[id] else {
      throw AccessError.incomplete("No eligible binding for the requested window")
    }
    var origin = frame.origin
    var size = frame.size
    guard let position = AXValueCreate(.cgPoint, &origin),
      let dimensions = AXValueCreate(.cgSize, &size)
    else { throw AccessError.write("AXValueCreate failed for target frame") }
    try Moves.place(
      frame,
      resize: { _ in
        try AccessError.check(
          AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, dimensions),
          "AXUIElementSetAttributeValue(AXSize)", writing: true)
      },
      reposition: { _ in
        try AccessError.check(
          AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position),
          "AXUIElementSetAttributeValue(AXPosition)", writing: true)
      })
  }
}
