import AppKit
import Testing

@testable import Azulejos

@MainActor
@Test func tileMenuMarkIsAnEighteenPointTemplate() {
  let mark = MenuBarIcon.mark
  #expect(mark.isTemplate)
  #expect(mark.size == NSSize(width: 18, height: 18))
  #expect(!mark.representations.isEmpty)
}

@MainActor
@Test(arguments: [1, 2]) func tileMenuMarkKeepsOpenPetals(scale: Int) throws {
  let size = 18 * scale
  let bitmap = try #require(
    NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0))
  let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
  NSGraphicsContext.saveGraphicsState()
  defer { NSGraphicsContext.restoreGraphicsState() }
  NSGraphicsContext.current = context
  let bounds = CGRect(x: 0, y: 0, width: CGFloat(size), height: CGFloat(size))
  context.cgContext.clear(bounds)
  MenuBarIcon.mark.draw(in: bounds)
  func opacity(_ x: Int, _ y: Int) throws -> CGFloat {
    try #require(bitmap.colorAt(x: x * scale, y: y * scale)).alphaComponent
  }
  #expect(try opacity(0, 0) == 0)
  #expect(try opacity(2, 2) > 0.8)
  #expect(try opacity(9, 9) > 0.8)
  for offset in [4, 13] {
    #expect(try opacity(9, offset) < 0.2)
    #expect(try opacity(offset, 9) < 0.2)
    #expect(try opacity(11, offset) > 0.7)
    #expect(try opacity(offset, 11) > 0.7)
  }
}
