import CoreGraphics

/// Apps whose windows float, by bundle identifier in lowercase.
///
/// A rule is about windows without a place. It changes the others once, when it is made or removed, so
/// that the user can still tile or float a single window afterwards. The rules in force are saved with
/// the places, because they can change while nothing is tiled.
extension Arrangement {
  mutating func follow(
    _ rules: Set<String>, _ slots: [Slot], apps: [ProcessIdentity: String]
  ) {
    let changed = rules.symmetricDifference(floating)
    guard !changed.isEmpty else { return }
    floating = rules
    for slot in slots {
      guard let app = apps[slot.process], changed.contains(app) else { continue }
      if rules.contains(app) {
        guard homes[slot.id] != nil else { continue }
        remove(slot.id)
        float(slot)
      } else if !fixed.contains(slot.id), !updates.contains(slot.id),
        let float = floats.removeValue(forKey: slot.id)
      {
        homes[slot.id] = home(of: float, in: slot.space)
      }
    }
    // Its next windows are new, and the rule decides about them.
    func isStale(_ place: Departed) -> Bool {
      changed.contains(place.app) && (place.float == nil) == rules.contains(place.app)
    }
    departed.removeAll(where: isStale)
    closed.removeAll { isStale($0.place) }
  }

  /// Float the tiles that cannot be resized any more, if their apps have a rule. The user tiled them
  /// while they could be. The windows of other apps keep their tiles, because they are set aside.
  mutating func floatFixed(_ slots: [Slot], apps: [ProcessIdentity: String]) {
    for slot in slots where fixed.contains(slot.id) && homes[slot.id] != nil {
      let frame = slot.lastSeen.frame
      guard let app = apps[slot.process], floating.contains(app),
        display(at: CGPoint(x: frame.midX, y: frame.midY)) != nil
      else { continue }
      remove(slot.id)
      float(slot)
    }
  }

  /// Float the windows without a place that have a rule or offer an update. They stay where they opened, unless they go
  /// to the display with focus.
  mutating func floatNew(
    _ slots: [Slot], apps: [ProcessIdentity: String], opened: [Int: UInt32]
  ) {
    for slot in slots where homes[slot.id] == nil && floats[slot.id] == nil {
      guard updates.contains(slot.id) || apps[slot.process].map(floating.contains) == true
      else { continue }
      float(slot)
      if let wanted = opened[slot.id].flatMap(display), wanted.showsDesktop,
        floats[slot.id]?.home != wanted.id
      {
        _ = sendFloat(slot.id, to: wanted.id)
      }
    }
  }

  private mutating func float(_ slot: Slot) {
    let frame = slot.lastSeen.frame
    guard let display = display(at: CGPoint(x: frame.midX, y: frame.midY)) else { return }
    floats[slot.id] = FloatingWindow(frame, on: display)
  }

  /// The desktop on which a float gets a tile.
  private func home(of float: FloatingWindow, in space: UInt64?) -> Home {
    guard let display = display(float.home) else {
      return Home(display: float.home, space: known[float.home]?.space ?? 0)
    }
    guard let space, display.desktops.contains(space) else { return home(on: display.id) }
    return Home(display: display.id, space: space)
  }
}
