import AppKit

enum TabIcon {
  /// A symbol for a tab of the settings that stays in its place. Some symbols are aligned by half
  /// points, and on a display that is not Retina they jump by a pixel between redraws. See
  /// docs/macos-behavior.md.
  static func image(_ symbol: String) -> NSImage {
    guard
      let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.copy()
        as? NSImage
    else { return NSImage() }
    image.alignmentRect = NSRect(origin: .zero, size: image.size)
    return image
  }
}
