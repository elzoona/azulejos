/// Windows that float by default although their app is tiled. The user can tile each kind.
///
/// Accessibility calls them standard windows. Only the identifier that their developers gave them
/// tells them from others. It does not depend on the language. The raw values are in `settings.json`.
public enum WindowKind: String, CaseIterable, Sendable {
  /// Finder shows the progress of a copy in it, and asks there whether to replace a file.
  case finderCopy
  /// Sparkle, which many apps update themselves with, offers the update in it.
  case update = "appUpdate"

  public init?(identifier: String?, bundle: String?) {
    switch (identifier, bundle?.lowercased()) {
    case ("SUUpdateAlert", _): self = .update
    // The name is a common word, so it counts only in Finder.
    case ("Progress", "com.apple.finder"): self = .finderCopy
    default: return nil
    }
  }
}
