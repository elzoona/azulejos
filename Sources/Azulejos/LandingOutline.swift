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

  private var isShown = false

  /// In the coordinates of Accessibility, or nil to hide it. It fades in and out, and glides from one
  /// place to the next unless Reduce Motion is on. Another call takes over from where it is.
  func show(_ frame: CGRect?) {
    let wasShown = isShown
    isShown = frame != nil
    guard let frame else {
      animate(0.12) {
        $0.alphaValue = 0
      } then: { [weak self] in
        if let self, !isShown { panel.orderOut(nil) }
      }
      return
    }
    let target = Desktop.appKitFrame(frame)
    // With separate Spaces a window is cut off at the edge of its display, so it cannot glide over.
    let glides =
      wasShown && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      && NSScreen.screens.contains { $0.frame.contains(panel.frame) && $0.frame.contains(target) }
    if !wasShown { animate(0) { $0.alphaValue = 0 } }
    // Without a duration this also ends an animation that is still running.
    animate(glides ? 0.15 : 0) { $0.setFrame(target, display: true) }
    if !panel.isVisible { panel.orderFrontRegardless() }
    animate(0.12) { $0.alphaValue = 1 }
  }

  private func animate(
    _ seconds: TimeInterval, _ change: (NSPanel) -> Void,
    then done: (@MainActor @Sendable () -> Void)? = nil
  ) {
    NSAnimationContext.runAnimationGroup { context in
      context.duration = seconds
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      change(panel.animator())
    } completionHandler: {
      MainActor.assumeIsolated { done?() }
    }
  }
}
