import CoreGraphics

/// A managed window outside the tree. The user moves and sizes it. It is written only when it is sent
/// to another display, or when its display goes away or returns.
public struct FloatingWindow: Equatable, Sendable {
  /// Commands leave it where it is.
  public internal(set) var isPinned = false
  /// The display its center is on. Kept while that is away.
  public internal(set) var home: UInt32
  /// Where it stays meanwhile.
  var host: UInt32?
  /// From the top left of its home, because a display can get other coordinates.
  private var offset: CGPoint
  private var size: CGSize
  /// The frame it should be given. Nil as soon as it was there once.
  var pending: CGRect?

  init(_ frame: CGRect, on display: Display) {
    home = display.id
    offset = CGPoint(x: frame.minX - display.area.minX, y: frame.minY - display.area.minY)
    size = frame.size
  }

  mutating func place(_ frame: CGRect, on display: Display) {
    let isPinned = isPinned
    self = FloatingWindow(frame, on: display)
    self.isPinned = isPinned
  }

  /// Its size and place in an area. It is moved as far as needed to be visible, never resized.
  func frame(in area: CGRect) -> CGRect {
    func fit(_ start: CGFloat, _ length: CGFloat, _ least: CGFloat, _ end: CGFloat) -> CGFloat {
      max(least, min(start, end - length))
    }
    return CGRect(
      x: fit(area.minX + offset.x, size.width, area.minX, area.maxX),
      y: fit(area.minY + offset.y, size.height, area.minY, area.maxY), width: size.width,
      height: size.height)
  }
}

extension Arrangement {
  func display(_ id: UInt32) -> Display? { displays.first { $0.id == id } }

  /// The display that a window with this center belongs to. The center can be behind the menu bar or
  /// the Dock, which are outside the area (#393).
  func display(at center: CGPoint) -> Display? {
    func distance(_ area: CGRect) -> CGFloat {
      let x = max(area.minX - center.x, 0, center.x - area.maxX)
      let y = max(area.minY - center.y, 0, center.y - area.maxY)
      return x * x + y * y
    }
    return displays.min { distance($0.area) < distance($1.area) }
  }

  /// Where a slot is on screen now.
  func shownDisplay(of slot: Int) -> UInt32? {
    if let float = floats[slot] { return display(float.home)?.id ?? float.host }
    return (hosts[slot] ?? homes[slot])?.display
  }

  /// Displays came, went or changed. macOS moves windows itself then, so frames show no wish of the
  /// user. A float returns to its place when its display does (#405).
  mutating func replaceFloats(_ slots: [Slot]) {
    for slot in slots {
      guard var float = floats[slot.id] else { continue }
      let frame = slot.lastSeen.frame
      let center = CGPoint(x: frame.midX, y: frame.midY)
      if let home = display(float.home) {
        if float.host == nil, float.pending == nil, display(at: center) == home {
          float.place(frame, on: home)
        } else {
          float.pending = float.frame(in: home.area)
        }
        float.host = nil
      } else if let host = float.host.flatMap(display) ?? display(at: center) {
        float.host = host.id
        float.pending = float.frame(in: host.area)
      }
      floats[slot.id] = float
    }
  }

  /// The user put a float there. While its display is away it keeps its place on that.
  mutating func moveFloat(_ slot: Int, to frame: CGRect) {
    guard var float = floats[slot] else { return }
    float.pending = nil
    if display(float.home) != nil,
      let display = display(at: CGPoint(x: frame.midX, y: frame.midY))
    {
      float.place(frame, on: display)
    }
    floats[slot] = float
  }

  /// A float was given its frame, or keeps another one.
  mutating func settleFloat(_ slot: Int) { floats[slot]?.pending = nil }

  /// Floats to write now.
  func strays(_ slots: [Slot]) -> [Placement] {
    slots.compactMap { slot in
      guard let target = floats[slot.id]?.pending, let window = slot.binding,
        let display = shownDisplay(of: slot.id),
        // Behind a fullscreen window it could not be seen. It waits for the desktop.
        self.display(display)?.showsDesktop == true
      else { return nil }
      return Placement(
        slot: slot.id, process: slot.process, display: display, window: window, target: target)
    }
  }

  /// Lift a tile out of the tree. The window stays where it is.
  mutating func float(_ slot: Int, at frame: CGRect) -> Bool {
    guard homes[slot] != nil, let display = shownDisplay(of: slot).flatMap(display) else {
      return false
    }
    remove(slot)
    floats[slot] = FloatingWindow(frame, on: display)
    return true
  }

  mutating func pin(_ slot: Int, _ isPinned: Bool) { floats[slot]?.isPinned = isPinned }

  /// Put a float back beside the tile that had focus last on its display.
  mutating func retile(_ slot: Int) -> Bool {
    guard floats[slot] != nil, let display = shownDisplay(of: slot) else { return false }
    floats[slot] = nil
    place(slot, on: display, beside: nil)
    return true
  }

  mutating func sendFloat(_ slot: Int, to display: UInt32) -> Bool {
    guard var float = floats[slot], let display = self.display(display) else { return false }
    let frame = float.frame(in: display.area)
    float.place(frame, on: display)
    float.pending = frame
    floats[slot] = float
    return true
  }
}
