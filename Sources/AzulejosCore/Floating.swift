import CoreGraphics

/// A managed window outside the tree. The user moves and sizes it. It is written only when it is sent
/// to another display, taken to an edge of one or away from there, or when its display goes away or
/// returns.
public struct FloatingWindow: Equatable, Sendable {
  /// The display its center is on. Kept while that is away.
  public internal(set) var home: UInt32
  /// Where it stays meanwhile.
  var host: UInt32?
  /// From the top left of its home, because a display can get other coordinates.
  private var offset: CGPoint
  private var size: CGSize
  /// The size it had before it was snapped to an edge. It gets that back when it is taken away.
  private(set) var unsnapped: CGSize?
  /// The frame it should be given. Nil as soon as it was there once.
  var pending: CGRect?

  init(_ frame: CGRect, on display: Display) {
    home = display.id
    offset = CGPoint(x: frame.minX - display.area.minX, y: frame.minY - display.area.minY)
    size = frame.size
  }

  mutating func place(_ frame: CGRect, on display: Display) {
    let kept = frame.size == size ? unsnapped : nil
    self = FloatingWindow(frame, on: display)
    unsnapped = kept
  }

  mutating func snap(to frame: CGRect, on display: Display) {
    let before = unsnapped ?? size
    self = FloatingWindow(frame, on: display)
    unsnapped = before
    pending = frame
  }

  /// The app chose another size than it was asked for. It is still snapped.
  mutating func adjust(to frame: CGRect, on display: Display) {
    let kept = unsnapped
    self = FloatingWindow(frame, on: display)
    unsnapped = kept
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

/// Saved without its display, which the desktop it is listed under tells.
extension FloatingWindow: Codable {
  private enum CodingKeys: CodingKey { case offset, size, unsnapped }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    home = 0
    offset = try values.decode(CGPoint.self, forKey: .offset)
    size = try values.decode(CGSize.self, forKey: .size)
    unsnapped = try values.decodeIfPresent(CGSize.self, forKey: .unsnapped)
  }

  public func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(offset, forKey: .offset)
    try values.encode(size, forKey: .size)
    try values.encodeIfPresent(unsnapped, forKey: .unsnapped)
  }

  /// Only what is saved.
  var settled: FloatingWindow {
    var float = self
    (float.home, float.host, float.pending) = (0, nil, nil)
    return float
  }

  var isUsable: Bool {
    [size, unsnapped ?? size].allSatisfy { CGRect(origin: offset, size: $0).isUsable }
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
  package func shownDisplay(of slot: Int) -> UInt32? {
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

  /// The user took a float to an edge of a display, or a snapped one away from there. Returns false if
  /// it stays where it was dropped. While its own display is away it keeps its place on that.
  mutating func snapFloat(_ slot: Int, at pointer: CGPoint, dropped frame: CGRect) -> Bool {
    // An edge would give it another size.
    guard var float = floats[slot], !fixed.contains(slot),
      let display = displays.first(where: { $0.bounds.contains(pointer) }), display.showsDesktop
    else { return false }
    let isHome = self.display(float.home) != nil
    if let part = Gesture.snap(at: pointer, of: display), let room = rooms[display.id] {
      let target = room.frame(of: part)
      if isHome {
        float.snap(to: target, on: display)
      } else {
        float.host = display.id
        float.pending = target
      }
    } else if isHome, let size = float.unsnapped, frame.width > 0,
      let home = self.display(float.home)
    {
      // The pointer keeps its place along the title bar.
      let share = min(max((pointer.x - frame.minX) / frame.width, 0), 1)
      let target = CGRect(
        origin: CGPoint(x: (pointer.x - share * size.width).rounded(), y: frame.minY), size: size)
      float.place(target, on: home)
      float.pending = target
    } else {
      return false
    }
    floats[slot] = float
    return true
  }

  /// A float was given its frame, or keeps another one. If it is larger than asked, it is moved once
  /// more so that it does not reach past its display.
  mutating func settleFloat(_ slot: Int, at frame: CGRect) {
    guard var float = floats[slot], let asked = float.pending else { return }
    float.pending = nil
    if float.unsnapped != nil, frame.size != asked.size, let display = display(float.home) {
      float.adjust(to: frame, on: display)
      let inside = float.frame(in: display.area)
      if inside != frame { float.pending = inside }
    }
    floats[slot] = float
  }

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

  /// Put a float back beside the tile that had focus last on its display.
  mutating func retile(_ slot: Int) -> Bool {
    guard floats[slot] != nil, !fixed.contains(slot), let display = shownDisplay(of: slot) else {
      return false
    }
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
