import ApplicationServices
import AzulejosCore

enum AccessError: SessionError, WindowWriteError, CustomStringConvertible {
  case denied, unsupported, exited
  case incomplete(String)
  case write(String)
  case writeTimeout(String)

  var mayApplyLater: Bool {
    if case .writeTimeout = self { return true }
    return false
  }
  /// Accessibility was turned off after the process was found to be trusted.
  case disabled(String)

  var isPermissionLoss: Bool {
    switch self {
    case .denied, .disabled: true
    default: false
    }
  }

  var endsSession: Bool { isPermissionLoss }

  var description: String {
    switch self {
    case .denied: "AXIsProcessTrusted() returned false"
    case .unsupported: "_AXUIElementGetWindow is unavailable"
    case .exited: "The process exited or its launch identity changed"
    case .incomplete(let detail), .write(let detail), .writeTimeout(let detail),
      .disabled(let detail):
      detail
    }
  }

  static func check(_ status: AXError, _ operation: String, writing: Bool = false) throws {
    guard status != .success else { return }
    let name: String =
      switch status {
      case .failure: "kAXErrorFailure"
      case .illegalArgument: "kAXErrorIllegalArgument"
      case .invalidUIElement: "kAXErrorInvalidUIElement"
      case .invalidUIElementObserver: "kAXErrorInvalidUIElementObserver"
      case .cannotComplete: "kAXErrorCannotComplete"
      case .attributeUnsupported: "kAXErrorAttributeUnsupported"
      case .actionUnsupported: "kAXErrorActionUnsupported"
      case .notificationUnsupported: "kAXErrorNotificationUnsupported"
      case .notImplemented: "kAXErrorNotImplemented"
      case .notificationAlreadyRegistered: "kAXErrorNotificationAlreadyRegistered"
      case .notificationNotRegistered: "kAXErrorNotificationNotRegistered"
      case .apiDisabled: "kAXErrorAPIDisabled"
      case .noValue: "kAXErrorNoValue"
      case .parameterizedAttributeUnsupported: "kAXErrorParameterizedAttributeUnsupported"
      case .notEnoughPrecision: "kAXErrorNotEnoughPrecision"
      default: "AXError"
      }
    let detail = "\(operation) returned \(name) (\(status.rawValue))"
    if status == .apiDisabled { throw AccessError.disabled(detail) }
    if writing, status == .cannotComplete { throw AccessError.writeTimeout(detail) }
    throw writing ? AccessError.write(detail) : AccessError.incomplete(detail)
  }
}
