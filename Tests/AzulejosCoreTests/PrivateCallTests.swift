import ApplicationServices
import Testing

@testable import Azulejos
@testable import AzulejosCore

/// Fails on a macOS that has dropped one of them. CI runs it on every supported version.
@Test(arguments: PrivateCalls.names)
func thisMacHasThePrivateCall(_ name: String) {
  #expect(PrivateCalls.find(name) != nil)
}

private let connection: Spaces.Calls.Connection = { 7 }
private let managed: Spaces.Calls.Managed = { connection in
  let spaces = [["ManagedSpaceID": 10, "type": 0], ["ManagedSpaceID": 11, "type": 0]]
  let display: [String: Any] = [
    "Display Identifier": "A", "Current Space": spaces[0], "Spaces": spaces,
  ]
  return connection == 7 ? .passRetained([display] as CFArray) : nil
}
private let ofWindows: Spaces.Calls.OfWindows = { _, _, _ in .passRetained([11] as CFArray) }
private let animating: Spaces.Calls.Animating = { _, _ in true }

/// A window server without one of the calls.
private func calls(without missing: String? = nil) -> Spaces.Calls {
  let all = [
    "CGSMainConnectionID": unsafeBitCast(connection, to: UnsafeMutableRawPointer.self),
    "CGSCopyManagedDisplaySpaces": unsafeBitCast(managed, to: UnsafeMutableRawPointer.self),
    "CGSCopySpacesForWindows": unsafeBitCast(ofWindows, to: UnsafeMutableRawPointer.self),
    "SLSManagedDisplayIsAnimating": unsafeBitCast(animating, to: UnsafeMutableRawPointer.self),
  ]
  return Spaces.Calls { $0 == missing ? nil : all[$0] }
}

@Test func theSpaceCallsAreUsedWhenAllAreThere() {
  let calls = calls()
  #expect(Spaces.shown(calls) == [.init(display: "A", current: 10, desktops: [10, 11])])
  #expect(Spaces.locate([1], calls).single == [1: WindowSpace(id: 11, isShown: false)])
  #expect(Spaces.isSliding(calls))
}

/// Half of the answer would be worse than none: windows would seem to be on no Space.
@Test(arguments: ["CGSMainConnectionID", "CGSCopyManagedDisplaySpaces", "CGSCopySpacesForWindows"])
func withoutASpaceCallEverythingCountsAsOneSpace(_ missing: String) {
  let calls = calls(without: missing)
  #expect(Spaces.shown(calls).isEmpty)
  let located = Spaces.locate([1], calls)
  #expect(located.single.isEmpty && located.everywhere.isEmpty)
  #expect(!Spaces.isSliding(calls))
}

@Test func withoutTheSlideCallSpacesStillWork() {
  let calls = calls(without: "SLSManagedDisplayIsAnimating")
  #expect(!Spaces.isSliding(calls))
  #expect(Spaces.shown(calls).map(\.current) == [10])
  #expect(!Spaces.locate([1], calls).single.isEmpty)
}

/// No window can be told from another without it, so nothing is read or moved.
@Test func withoutTheWindowCallAnAppCannotBeRead() {
  let error = #expect(throws: AccessError.self) { try Accessibility.windowLookup { _ in nil } }
  #expect(error?.description == "_AXUIElementGetWindow is unavailable")
  #expect(error?.endsSession == false)
}
