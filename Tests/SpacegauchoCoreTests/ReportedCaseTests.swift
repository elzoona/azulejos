import CoreGraphics
import Foundation
import SpacegauchoCore
import Testing

private let app = ProcessIdentity(pid: 42, launchedAt: 1000)
private let screen = Display(id: 1, area: CGRect(x: 0, y: 0, width: 1200, height: 900))

/// The windows of one app and what a complete read reports about them. Every write is checked here,
/// so no replay can move an excluded window without failing.
final class Stage: WindowBackend, Journal {
  struct Window {
    var frame: CGRect
    /// Where the user had this window, or its tab group, before it was first tiled.
    let home: CGRect
    var exclusion: Exclusion?
    var listed = true
  }

  var windows: [UInt32: Window] = [:]
  var order: [UInt32] = []
  var focused: UInt32?
  var hidden = false
  var axis = Axis.columns
  var engine = Automatic(process: app)
  private(set) var saved: Session?
  private(set) var writes: [UInt32] = []
  /// IDs that a different window took over after a close. The saved frame is still the old one.
  var reused: Set<UInt32> = []
  private var now = Duration.zero

  func open(_ id: UInt32, at frame: CGRect, home: CGRect? = nil) {
    windows[id] = Window(frame: frame, home: home ?? frame)
    order.append(id)
  }

  func close(_ id: UInt32) {
    windows[id] = nil
    order.removeAll { $0 == id }
  }

  var evidence: Evidence {
    if hidden { return .hidden }
    let listed = order.filter { windows[$0]?.listed == true }
    var excluded: [UInt32: Exclusion] = [:]
    for id in listed { excluded[id] = windows[id]?.exclusion }
    return .complete(
      windows: listed.filter { excluded[$0] == nil }.map {
        WindowSample(id: $0, frame: windows[$0]!.frame)
      }, excluded: excluded, existing: Set(windows.keys), focused: focused,
      allowsTabReplacement: true)
  }

  /// One pass, 400 ms after the last one, followed by the invariants.
  func pass(sourceLocation: SourceLocation = #_sourceLocation) throws {
    now += .milliseconds(400)
    let before = engine.layout.order
    writes = []
    try engine.reflow(
      evidence, displays: [screen], axis: axis, gap: 8, backend: self, journal: self,
      during: now...now)
    checkInvariants(engine, evidence, sourceLocation: sourceLocation)
    let after = engine.layout.order
    #expect(
      after.filter(before.contains) == before.filter(after.contains),
      "Slots changed places", sourceLocation: sourceLocation)
    for tile in engine.plan {
      #expect(windows[tile.window.id]?.frame == tile.target, sourceLocation: sourceLocation)
    }
    for entry in saved?.originals ?? [] where !reused.contains(entry.id) {
      guard let window = windows[entry.id] else { continue }
      #expect(
        entry.frame == window.home, "Window \(entry.id) lost its first original",
        sourceLocation: sourceLocation)
    }
  }

  /// The adapter has no handle for a window that Accessibility does not list.
  private struct Unlisted: Error {}
  private func reach(_ id: UInt32) throws -> Window {
    guard let window = windows[id], window.listed else { throw Unlisted() }
    return window
  }

  func exclusion(_ id: UInt32) throws -> Exclusion? { try hidden ? .hidden : reach(id).exclusion }
  func frame(_ id: UInt32) throws -> CGRect { try reach(id).frame }
  func move(_ id: UInt32, to frame: CGRect) throws {
    let window = try reach(id)
    #expect(!hidden && window.exclusion == nil, "Window \(id) must not be written")
    windows[id]?.frame = frame
    writes.append(id)
  }
  func load() throws -> Session? { saved }
  func save(_ session: Session?) throws { saved = session }
}

/// Holds after every pass, whatever happened: one slot per window, one tile per slot, no overlap,
/// and only windows that this read found eligible.
func checkInvariants(
  _ engine: Automatic, _ evidence: Evidence, sourceLocation: SourceLocation = #_sourceLocation
) {
  let slots = engine.tracker.slots
  let plan = engine.plan
  let eligible = Set(evidence.windows.map(\.id))
  #expect(Set(slots.map(\.lastSeen.id)).count == slots.count, sourceLocation: sourceLocation)
  #expect(Set(slots.map(\.id)).count == slots.count, sourceLocation: sourceLocation)
  #expect(Set(engine.layout.order) == Set(slots.map(\.id)), sourceLocation: sourceLocation)
  #expect(engine.layout.order.count == slots.count, sourceLocation: sourceLocation)
  #expect(Set(plan.map(\.slot)).count == plan.count, sourceLocation: sourceLocation)
  #expect(Set(plan.map(\.window.id)).count == plan.count, sourceLocation: sourceLocation)
  #expect(plan.allSatisfy { eligible.contains($0.window.id) }, sourceLocation: sourceLocation)
  for (index, tile) in plan.enumerated() {
    for other in plan[(index + 1)...] where other.display == tile.display {
      let shared = tile.target.intersection(other.target)
      #expect(shared.isNull || shared.isEmpty, "Tiles overlap", sourceLocation: sourceLocation)
    }
  }
}

/// A step changes the desktop, then runs `reads` passes. Absent expectations are not checked.
/// Expected writes are those of all the step's passes.
private struct Case: Decodable, CustomTestStringConvertible, Sendable {
  struct Tab: Decodable { let from, to: UInt32 }
  struct Detach: Decodable {
    let window: UInt32
    let to: [CGFloat]
    let shows: UInt32
  }
  /// A frame, or the ID of a window whose frame and tab group are shared.
  enum Place: Decodable {
    case frame([CGFloat])
    case on(UInt32)
    init(from decoder: Decoder) throws {
      let value = try decoder.singleValueContainer()
      if let id = try? value.decode(String.self) {
        self = .on(try #require(UInt32(id)))
      } else {
        self = .frame(try value.decode([CGFloat].self))
      }
    }
  }
  struct Step: Decodable {
    let `do`: String
    let open: [String: Place]?
    let tab: Tab?
    let detach: Detach?
    let close: [UInt32]?
    let exclude: [String: String]?
    let include: [UInt32]?
    /// Known to the window server only: a background tab, or a window on another Space.
    let background: [UInt32]?
    let elsewhere: [UInt32]?
    let here: [UInt32]?
    let move: [String: [CGFloat]]?
    let order: [UInt32]?
    let hidden: Bool?
    let axis: String?
    let reads: Int?
    let reused: [UInt32]?
    let owners: [String: UInt32]?
    let slots: [Int]?
    let tiles: [UInt32]?
    let writes: [UInt32]?
    let focus: UInt32?
    /// Absent leaves the focus alone and null clears it.
    let clearsFocus: Bool

    enum CodingKeys: String, CodingKey {
      case `do`, open, tab, detach, close, exclude, include, background, elsewhere, here, move
      case order, hidden, axis, reads, reused, owners, slots, tiles, writes, focus
    }
    init(from decoder: Decoder) throws {
      let keys = try decoder.container(keyedBy: CodingKeys.self)
      func read<T: Decodable>(_ key: CodingKeys) throws -> T? {
        try keys.decodeIfPresent(T.self, forKey: key)
      }
      `do` = try keys.decode(String.self, forKey: .do)
      (open, tab, detach, close) = try (read(.open), read(.tab), read(.detach), read(.close))
      (exclude, include) = try (read(.exclude), read(.include))
      (background, elsewhere, here) = try (read(.background), read(.elsewhere), read(.here))
      (move, order, hidden, axis) = try (read(.move), read(.order), read(.hidden), read(.axis))
      (reads, reused, owners) = try (read(.reads), read(.reused), read(.owners))
      (slots, tiles, writes, focus) = try (
        read(.slots), read(.tiles), read(.writes), read(.focus)
      )
      clearsFocus = keys.contains(.focus) && focus == nil
    }
  }
  let name: String
  let source: String
  let steps: [Step]
  var testDescription: String { name }

  static let all: [Case] = {
    struct File: Decodable { let cases: [Case] }
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Fixtures/reported-cases.json")
    return try! JSONDecoder().decode(File.self, from: Data(contentsOf: url)).cases
  }()
}

private func rect(_ values: [CGFloat]) -> CGRect {
  CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
}

extension Stage {
  fileprivate func apply(_ step: Case.Step) throws {
    if let tab = step.tab {
      let old = try #require(windows[tab.from])
      windows[tab.from]?.listed = false
      open(tab.to, at: old.frame, home: old.home)
    }
    if let detach = step.detach {
      let group = try #require(windows[detach.window])
      windows[detach.window]?.frame = rect(detach.to)
      open(detach.shows, at: group.frame, home: group.home)
    }
    for (key, place) in (step.open ?? [:]).sorted(by: { $0.key < $1.key }) {
      let id = try #require(UInt32(key))
      switch place {
      case .frame(let values): open(id, at: rect(values))
      case .on(let other):
        let group = try #require(windows[other])
        open(id, at: group.frame, home: group.home)
      }
    }
    for id in step.close ?? [] { close(id) }
    for (key, reason) in step.exclude ?? [:] {
      windows[try #require(UInt32(key))]?.exclusion = try #require(Exclusion(rawValue: reason))
    }
    for id in step.include ?? [] { windows[id]?.exclusion = nil }
    for id in (step.background ?? []) + (step.elsewhere ?? []) { windows[id]?.listed = false }
    for id in step.here ?? [] { windows[id]?.listed = true }
    for (key, values) in step.move ?? [:] {
      windows[try #require(UInt32(key))]?.frame = rect(values)
    }
    if let order = step.order { self.order = order }
    if let hidden = step.hidden { self.hidden = hidden }
    if let axis = step.axis { self.axis = axis == "rows" ? .rows : .columns }
    reused.formUnion(step.reused ?? [])
    if step.focus != nil || step.clearsFocus { focused = step.focus }
  }
}

@Test(arguments: Case.all)
private func reportedCaseReplay(_ replay: Case) throws {
  let stage = Stage()
  for step in replay.steps {
    let label = Comment(rawValue: "\(replay.name): \(step.do)")
    try stage.apply(step)
    var writes: [UInt32] = []
    for _ in 0..<(step.reads ?? 1) {
      try stage.pass()
      writes += stage.writes
    }
    let slots = stage.engine.tracker.slots
    if let owners = step.owners {
      let bound = slots.compactMap { slot in slot.binding.map { (String(slot.id), $0.id) } }
      #expect(Dictionary(uniqueKeysWithValues: bound) == owners, label)
    }
    if let expected = step.slots { #expect(slots.map(\.id) == expected, label) }
    if let tiles = step.tiles { #expect(stage.engine.plan.map(\.window.id) == tiles, label) }
    if let expected = step.writes { #expect(writes == expected, label) }
  }

  // Whatever was set aside, showing it again and restoring puts every open window back.
  stage.hidden = false
  guard let session = stage.saved else { return }
  try? Moves.restore(session, backend: stage, journal: stage)
  for entry in session.originals {
    guard let window = stage.windows[entry.id], !stage.reused.contains(entry.id) else { continue }
    if window.exclusion == nil && window.listed {
      #expect(window.frame == window.home, "Window \(entry.id) was not restored")
    }
  }
}
