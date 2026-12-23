/// Why a window that exists is not tiled. An excluded window is never written.
public enum Exclusion: String, CaseIterable, Sendable {
  case hidden, minimized, fullscreen
  /// A dialog, panel or overlay.
  case auxiliary
  case modal
  /// The app does not let it be moved or resized.
  case fixed
  /// On a Space that no display shows now. Accessibility cannot reach it there.
  case elsewhere = "on another Space"
  /// Assigned to all Spaces, so it belongs to no single arrangement.
  case everywhere = "on every Space"

  /// Siblings fill the space of a window that left the desktop. A window that is still in its tile
  /// keeps the space, because siblings would cover it.
  public var freesTile: Bool {
    switch self {
    case .hidden, .minimized, .fullscreen, .elsewhere, .everywhere: true
    case .auxiliary, .modal, .fixed: false
    }
  }

  /// The only eligibility rule. Returns nil for a window that can be tiled. Attributes are read in
  /// order and only when needed, because some windows do not answer for all of them.
  ///
  /// Minimized comes before the window kind, since AppKit can report a minimized standard window as
  /// a dialog.
  public static func classify(
    hidden: Bool, minimized: @autoclosure () throws -> Bool,
    fullscreen: @autoclosure () throws -> Bool, standard: Bool, normalLevel: Bool,
    modal: @autoclosure () throws -> Bool, movable: @autoclosure () throws -> Bool,
    resizable: @autoclosure () throws -> Bool
  ) rethrows -> Exclusion? {
    if hidden { return .hidden }
    if try minimized() { return .minimized }
    if try fullscreen() { return .fullscreen }
    guard standard, normalLevel else { return .auxiliary }
    if try modal() { return .modal }
    guard try movable(), try resizable() else { return .fixed }
    return nil
  }
}
