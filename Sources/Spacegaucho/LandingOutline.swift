import AppKit

/// Shows where a dragged window will go. It takes no clicks and no focus. It is above every normal
/// window, so that it can be seen also where the dragged one covers it.
@MainActor
final class LandingOutline {
  static let shared = LandingOutline()

  /// Made for the first drag.
  private(set) lazy var panel: NSPanel = {
    let panel = NSPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: true)
    panel.level = .floating
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.animationBehavior = .none
    panel.isReleasedWhenClosed = false
    // This app is in the background during a drag, and it may be hidden.
    panel.hidesOnDeactivate = false
    panel.canHide = false
    panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
    let box = NSBox()
    box.boxType = .custom
    box.titlePosition = .noTitle
    box.cornerRadius = 10
    box.borderWidth = 2
    box.borderColor = .controlAccentColor
    box.fillColor = .controlAccentColor.withAlphaComponent(0.2)
    panel.contentView = box
    return panel
  }()

  /// In the coordinates of Accessibility, or nil to hide it.
  func show(_ frame: CGRect?) {
    guard let frame else { return panel.orderOut(nil) }
    panel.setFrame(Desktop.appKitFrame(frame), display: true)
    if !panel.isVisible { panel.orderFrontRegardless() }
  }
}
