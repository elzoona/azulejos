import CoreGraphics

/// Why a new window goes to a display. Decided once, when it is first seen, because the focus can be
/// elsewhere a moment later.
public enum Opening: Equatable, Sendable {
  /// It goes to the display that had the focus before it.
  case followsFocus(UInt32)
  /// The others stay where their app opened them.
  case background, dragged, severalAtLaunch, unknownFocus

  /// How long after the button was last seen down a new window under the pointer still counts as
  /// dropped there. Longer than `Gesture.memory`, because the app first has to open the window, and
  /// then to answer a read, which can fail while it is busy.
  static let memory = Duration.seconds(3)

  var display: UInt32? {
    if case .followsFocus(let display) = self { display } else { nil }
  }
}

public struct Opened: Equatable, Sendable {
  public let process: ProcessIdentity
  public let display: UInt32
  public let opening: Opening
}

extension Automatic {
  /// Why the windows that a read found go where they go. Nil if they are not new: they were there
  /// when tiling started, or were only out of sight.
  static func openings(
    of windows: [WindowSample], in process: ProcessIdentity, unseen: Set<UInt32>?,
    request: Request, now: Duration, focus: ([UInt32]) -> UInt32?
  ) -> [UInt32: Opening] {
    // An app that was launched meanwhile has not been read before either.
    guard unseen != nil || process.launchedAt >= request.startedAt else { return [:] }
    let new = windows.filter { unseen?.contains($0.id) != true }
    let display = focus(new.map(\.id))
    func opening(_ window: WindowSample) -> Opening {
      if request.frontmost != process { return .background }
      // It restores what it had, and knows better where.
      if unseen == nil, new.count > 1 { return .severalAtLaunch }
      // A tab that was dragged out is under the pointer. A menu or the Dock is not in the window.
      if let heldAt = request.heldAt, now - heldAt <= Opening.memory,
        let pointer = request.pointer, window.frame.contains(pointer)
      {
        return .dragged
      }
      return display.map(Opening.followsFocus) ?? .unknownFocus
    }
    return Dictionary(uniqueKeysWithValues: new.map { ($0.id, opening($0)) })
  }
}
