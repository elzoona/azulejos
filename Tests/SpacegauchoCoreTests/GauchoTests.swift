import AppKit
import Testing

@testable import Spacegaucho

@MainActor
@Test func gauchoMenuMarkIsAnEighteenPointTemplate() {
  let mark = MenuBarIcon.mark
  #expect(mark.isTemplate)
  #expect(mark.size == NSSize(width: 18, height: 18))
  #expect(!mark.representations.isEmpty)
}

@MainActor
@Test func boinaIsSolidFromCrownToScarf() throws {
  let bitmap = try #require(
    NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 100, pixelsHigh: 100, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0))
  let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
  NSGraphicsContext.saveGraphicsState()
  defer { NSGraphicsContext.restoreGraphicsState() }
  NSGraphicsContext.current = context
  let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
  context.cgContext.clear(bounds)
  MenuBarIcon.mark.draw(in: bounds)
  #expect(bitmap.colorAt(x: 0, y: 0)?.alphaComponent == 0)
  for y in 14...86 {
    #expect(bitmap.colorAt(x: 48, y: y)?.alphaComponent == 1)
  }
}
