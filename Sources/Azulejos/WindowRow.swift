import AppKit

/// The view of a menu item for a window: what a normal item with a checkmark and an icon looks like,
/// and a button at the end that floats the window. A normal item has no room for a button.
final class WindowRow: NSView {
  private static let height: CGFloat = 24
  private let label: String
  private let focus: () -> Void
  /// Nil if the row has no button.
  private let float: ((Bool) -> Void)?
  private let highlight = NSVisualEffectView()
  private let check = NSImageView()
  private let title: NSTextField
  private let button = NSImageView()
  private let glow = NSView()
  private var isOverButton = false { didSet { restyle() } }

  /// Whether the menu highlights this item. It says so just before `isHighlighted` changes.
  var isLit = false { didSet { restyle() } }
  var isFocused = false { didSet { restyle() } }
  var isFloating = false { didSet { restyle() } }

  init(
    label: String, icon: NSImage, focus: @escaping () -> Void, float: ((Bool) -> Void)?
  ) {
    (self.label, self.focus, self.float) = (label, focus, float)
    title = NSTextField(labelWithString: label)
    super.init(frame: CGRect(x: 0, y: 0, width: 300, height: Self.height))
    autoresizingMask = .width
    highlight.material = .selection
    highlight.state = .active
    highlight.isEmphasized = true
    highlight.wantsLayer = true
    highlight.layer?.cornerRadius = 5
    glow.wantsLayer = true
    glow.layer?.cornerRadius = 4
    check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
    title.font = .menuFont(ofSize: 0)
    title.lineBreakMode = .byTruncatingTail
    let image = NSImageView(image: icon)
    for view in [highlight, check, image, title, glow, button] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
      view.setAccessibilityElement(false)
      if view !== highlight {
        view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
      }
    }
    title.setContentCompressionResistancePriority(.required, for: .horizontal)
    NSLayoutConstraint.activate([
      highlight.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
      highlight.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
      highlight.topAnchor.constraint(equalTo: topAnchor),
      highlight.bottomAnchor.constraint(equalTo: bottomAnchor),
      check.centerXAnchor.constraint(equalTo: leadingAnchor, constant: 17),
      image.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 29),
      image.widthAnchor.constraint(equalToConstant: 16),
      title.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
      glow.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 16),
      glow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
      glow.widthAnchor.constraint(equalToConstant: 26),
      glow.heightAnchor.constraint(equalToConstant: 18),
      button.centerXAnchor.constraint(equalTo: glow.centerXAnchor),
    ])
    (glow.isHidden, button.isHidden) = (float == nil, float == nil)
    setAccessibilityElement(true)
    setAccessibilityRole(.menuItem)
    restyle()
    frame.size.width = fittingSize.width
  }

  required init?(coder: NSCoder) { nil }

  private func restyle() {
    let text = isLit ? NSColor.selectedMenuItemTextColor : .labelColor
    highlight.isHidden = !isLit
    check.isHidden = !isFocused
    check.contentTintColor = text
    title.textColor = text
    button.image = NSImage(
      systemSymbolName: isFloating ? "rectangle.on.rectangle.fill" : "rectangle.on.rectangle",
      accessibilityDescription: nil)
    button.contentTintColor =
      isLit ? text : isFloating ? .controlAccentColor : .secondaryLabelColor
    effectiveAppearance.performAsCurrentDrawingAppearance {
      glow.layer?.backgroundColor =
        isOverButton ? text.withAlphaComponent(isLit ? 0.25 : 0.12).cgColor : nil
    }
    let action = isFloating ? "Tile" : "Float"
    toolTip = isOverButton ? "\(action) this window" : nil
    setAccessibilityLabel(isFloating ? label + ", floating" : label)
    setAccessibilityValue(isFocused ? "Focused" : nil)
    guard float != nil else { return }
    setAccessibilityCustomActions([
      NSAccessibilityCustomAction(name: action) { [weak self] in
        self?.press()
        return self != nil
      }
    ])
  }

  private func press() { float?(!isFloating) }

  /// Everything right of the title, so that a click just beside the button does not raise the window.
  private func isOverButton(_ event: NSEvent) -> Bool {
    float != nil && convert(event.locationInWindow, from: nil).x >= glow.frame.minX - 4
  }

  override func updateTrackingAreas() {
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
        owner: self))
    super.updateTrackingAreas()
  }
  override func mouseEntered(with event: NSEvent) { isOverButton = isOverButton(event) }
  override func mouseMoved(with event: NSEvent) { isOverButton = isOverButton(event) }
  override func mouseExited(with event: NSEvent) { isOverButton = false }
  override func mouseDown(with event: NSEvent) {}
  /// The button may have been pressed on the menu bar item.
  override func mouseUp(with event: NSEvent) {
    guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    isOverButton(event) ? press() : focus()
  }

  override var acceptsFirstResponder: Bool { true }
  override func keyDown(with event: NSEvent) {
    switch event.charactersIgnoringModifiers {
    case "\r", "\u{3}": focus()
    case " ": press()
    default: super.keyDown(with: event)
    }
  }
  override func accessibilityPerformPress() -> Bool {
    focus()
    return true
  }
}
