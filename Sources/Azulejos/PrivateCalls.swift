import Foundation

/// The calls that macOS has but does not document. They are looked up by name when the app runs, so
/// one that is gone does not keep the app from starting.
enum PrivateCalls {
  typealias Find = (String) -> UnsafeMutableRawPointer?

  /// Every one that the app uses.
  static let names = [
    "_AXUIElementGetWindow", "CGSMainConnectionID", "CGSCopyManagedDisplaySpaces",
    "CGSCopySpacesForWindows", "SLSManagedDisplayIsAnimating",
  ]

  static func find(_ name: String) -> UnsafeMutableRawPointer? {
    dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)
  }
}
