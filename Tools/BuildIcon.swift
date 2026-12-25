import AppKit

// Render the website tile at each app icon size with transparent margins.
let source = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
guard let mark = NSImage(contentsOf: source) else { throw CocoaError(.fileReadCorruptFile) }

@MainActor
func render(_ size: Int) throws -> Data {
  guard
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0),
    let context = NSGraphicsContext(bitmapImageRep: bitmap)
  else { throw CocoaError(.fileWriteUnknown) }
  NSGraphicsContext.saveGraphicsState()
  defer { NSGraphicsContext.restoreGraphicsState() }
  NSGraphicsContext.current = context
  let side = CGFloat(size)
  let bounds = NSRect(x: 0, y: 0, width: side, height: side)
  context.cgContext.clear(bounds)
  let padding = side * (size <= 32 ? 0.025 : 0.065)
  mark.draw(in: bounds.insetBy(dx: padding, dy: padding))
  guard let data = bitmap.representation(using: .png, properties: [:]) else {
    throw CocoaError(.fileWriteUnknown)
  }
  return data
}

for points in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let suffix = scale == 1 ? "" : "@2x"
    let name = "icon_\(points)x\(points)\(suffix).png"
    try render(points * scale).write(to: output.appendingPathComponent(name))
  }
}
