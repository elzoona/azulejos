import ApplicationServices

enum AccessError: Error, CustomStringConvertible {
  case denied, unsupported, exited
  case incomplete(String)
  case write(String)

  var description: String {
    switch self {
    case .denied: "AXIsProcessTrusted() returned false"
    case .unsupported: "_AXUIElementGetWindow is unavailable"
    case .exited: "The selected process exited or its launch identity changed"
    case .incomplete(let detail), .write(let detail): detail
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
    throw writing ? AccessError.write(detail) : AccessError.incomplete(detail)
  }
}
