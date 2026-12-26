import AppKit
import Testing

@testable import Azulejos

/// With half points the toolbar draws an icon now on one pixel and now on the next.
@MainActor
@Test(arguments: ["gearshape", "rectangle.split.3x1", "square.grid.2x2", "keyboard", "hammer"])
func theIconsOfTheSettingsTabsAreAlignedToWholePoints(_ symbol: String) {
  let image = TabIcon.image(symbol)
  #expect(image.isValid && image.isTemplate)
  #expect(
    image.size == NSSize(width: image.size.width.rounded(), height: image.size.height.rounded()))
  #expect(image.alignmentRect == NSRect(origin: .zero, size: image.size))
}
