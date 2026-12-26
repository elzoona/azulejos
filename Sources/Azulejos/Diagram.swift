import AzulejosCore
import SwiftUI

/// The displays as they stand, each with its name and the apps in its tiles. Never a window title.
struct Diagram: View {
  struct Tile: Equatable {
    let display: UInt32
    let frame: CGRect
    let app: String
  }

  let displays: [Display]
  let names: [UInt32: String]
  let tiles: [Tile]

  /// Room for the name of a display above its tiles.
  private static let title: CGFloat = 15

  var body: some View {
    Canvas { context, size in
      let bounds = displays.reduce(CGRect.null) { $0.union($1.area) }
      guard !bounds.isNull, bounds.width > 0, bounds.height > 0 else { return }
      let scale = min(size.width / bounds.width, size.height / bounds.height)
      let origin = CGPoint(
        x: (size.width - bounds.width * scale) / 2, y: (size.height - bounds.height * scale) / 2)
      for display in displays {
        let area = display.area
        let screen = CGRect(
          x: origin.x + (area.minX - bounds.minX) * scale,
          y: origin.y + (area.minY - bounds.minY) * scale,
          width: area.width * scale, height: area.height * scale
        ).insetBy(dx: 2, dy: 2)
        context.fill(
          Path(roundedRect: screen, cornerRadius: 5), with: .color(.secondary.opacity(0.18)))
        let head = CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: Self.title)
        draw(names[display.id] ?? "Display", .primary, in: head, context)
        // The tiles take what is left below the name.
        let body = CGRect(
          x: screen.minX, y: head.maxY, width: screen.width,
          height: max(0, screen.height - head.height))
        for tile in tiles where tile.display == display.id {
          let frame = CGRect(
            x: body.minX + (tile.frame.minX - area.minX) / area.width * body.width,
            y: body.minY + (tile.frame.minY - area.minY) / area.height * body.height,
            width: tile.frame.width / area.width * body.width,
            height: tile.frame.height / area.height * body.height
          ).insetBy(dx: 1, dy: 1)
          let shape = Path(roundedRect: frame, cornerRadius: 3)
          context.fill(shape, with: .color(.accentColor))
          // Tiles of a stack lie on each other.
          context.stroke(shape, with: .color(.white.opacity(0.6)), lineWidth: 0.5)
          draw(tile.app, .white, in: frame, context)
        }
      }
    }
    .accessibilityElement()
    .accessibilityLabel(Text(summary))
  }

  /// Centered on one line, and shortened if it is too long.
  private func draw(
    _ text: String, _ color: Color, in frame: CGRect, _ context: GraphicsContext
  ) {
    func resolve(_ text: String) -> GraphicsContext.ResolvedText {
      context.resolve(Text(text).font(.system(size: 10)).foregroundColor(color))
    }
    let space = CGSize(width: CGFloat.infinity, height: .infinity)
    var shown = text
    var label = resolve(shown)
    while label.measure(in: space).width > frame.width - 4 {
      shown.removeLast()
      guard !shown.isEmpty else { return }
      label = resolve(shown + "…")
    }
    guard label.measure(in: space).height <= frame.height else { return }
    context.draw(label, at: CGPoint(x: frame.midX, y: frame.midY))
  }

  var summary: String {
    displays.map { display in
      let apps = tiles.filter { $0.display == display.id }.map(\.app)
      return (names[display.id] ?? "Display") + ": "
        + (apps.isEmpty ? "no windows" : apps.joined(separator: ", "))
    }.joined(separator: ". ")
  }
}
