import CoreGraphics
import Foundation
import Testing

@testable import AzulejosCore

func ms(_ value: Int) -> Duration { .milliseconds(value) }

func app(_ number: Int, launch: UInt64 = 1) -> ProcessIdentity {
  ProcessIdentity(pid: Int32(number), launchedAt: launch)
}

/// Any number of fake apps on any displays, and a session that manages them. Every write is checked
/// as it happens: its original is on disk, the lease holds and the window may be moved.
final class World: Journal, @unchecked Sendable {
  struct Window {
    var frame: CGRect
    /// Where the user had it, or its tab group, before it was first tiled.
    var home: CGRect
    var minimum = CGSize.zero
    var maximum = CGSize(width: CGFloat.infinity, height: CGFloat.infinity)
    /// The app rounds sizes up to this, like a terminal.
    var grid: CGSize?
    var exclusion: Exclusion?
    var listed = true
    /// The window server shows it. One that is not listed either has closed or is a tab in the
    /// background.
    var onScreen = true
    /// The Space it is on. Nil in worlds where macOS does not say.
    var space: UInt64?
  }
  struct App {
    var windows: [UInt32: Window] = [:]
    var order: [UInt32] = []
    var focused: UInt32?
    var hidden = false
    /// Every call fails, as after a timeout.
    var hangs = false
    /// Moves of these fail.
    var stuck: Set<UInt32> = []
    /// A move that times out can still take effect later.
    var queuesMoves = false
  }
  struct Timeout: WindowWriteError { var mayApplyLater = false }
  /// What every app throws while this is set, such as after access was lost.
  var refusal: (any Error)?

  var apps: [ProcessIdentity: App] = [:]
  var displays = [
    Display(id: 1, area: CGRect(x: 0, y: 0, width: 1200, height: 800)),
    Display(id: 2, area: CGRect(x: 1200, y: 0, width: 1000, height: 900)),
  ]
  var engine = Automatic()
  var settings = LayoutSettings()
  var layout: TileLayout {
    get { settings.layout }
    set { settings.layout = newValue }
  }
  var gap: CGFloat {
    get { settings.gap }
    set { settings.gap = newValue }
  }
  var frontmost: ProcessIdentity?
  var lease = PassLease()
  /// As the host keeps it, across passes that are discarded.
  var queue = CommandQueue()
  /// When a mouse button was last seen down.
  var heldAt: Duration?
  var pointer: CGPoint?
  /// When tiling started. Apps are launched at 1 unless a test says otherwise.
  var startedAt: UInt64 = 2
  /// Windows by when they were last in front, the latest last. Also those of apps that no test
  /// lets the session read.
  var raises: [UInt32] = []
  /// On screen, front to back.
  var stack: [WindowSample] {
    let front = frontmost.flatMap { apps[$0]?.focused }
    let order = raises.filter { $0 != front } + [front].compactMap { $0 }
    return order.reversed().compactMap { id in
      window(id).flatMap { $0.listed && isShown($0) ? WindowSample(id: id, frame: $0.frame) : nil }
    }
  }
  /// The same for every launch of an app.
  var bundles: [ProcessIdentity: String] {
    Dictionary(
      uniqueKeysWithValues: apps.keys.filter { !unnamed.contains($0.pid) }.map {
        ($0, "test.App\($0.pid)")
      })
  }
  /// Bundle identifiers of apps whose windows float.
  var floating: Set<String> = []
  /// Bare executables, by PID.
  var unnamed: Set<Int32> = []
  /// Processes that the session may write or restore now.
  var allowed: Set<ProcessIdentity> = []
  /// Runs before every write.
  var beforeMove: ((ProcessIdentity, UInt32) -> Void)?
  /// The host keeps its record in a file.
  var file: FileJournal?
  private var memory = RecoveryRecord()
  var record: RecoveryRecord { file.flatMap { try? $0.load() } ?? memory }
  private(set) var saves = 0
  /// What the current or latest pass did.
  private(set) var writes: [UInt32] = []
  private(set) var reads: [ProcessIdentity] = []
  private(set) var raised: [UInt32] = []
  var now = Duration.zero

  func open(
    _ id: UInt32, in process: ProcessIdentity, at frame: CGRect, home: CGRect? = nil,
    change: (inout Window) -> Void = { _ in }
  ) {
    var window = Window(frame: frame, home: home ?? frame)
    window.space = space(at: frame)
    change(&window)
    apps[process, default: App()].windows[id] = window
    apps[process]?.order.append(id)
    raises.append(id)
  }

  func close(_ id: UInt32, in process: ProcessIdentity) {
    apps[process]?.windows[id] = nil
    apps[process]?.order.removeAll { $0 == id }
    if apps[process]?.focused == id { apps[process]?.focused = nil }
  }

  /// The Space that is shown where most of a frame is, in worlds that have them.
  func space(at frame: CGRect) -> UInt64? {
    func overlap(_ display: Display) -> CGFloat {
      let shared = display.area.intersection(frame)
      return shared.isNull ? 0 : shared.width * shared.height
    }
    let space = displays.max { overlap($0) < overlap($1) }?.space
    return space == 0 ? nil : space
  }

  /// Show other Spaces, in the order of the displays.
  func show(_ spaces: UInt64...) {
    displays = zip(displays, spaces).map {
      Display(id: $0.id, area: $0.area, bounds: $0.bounds, space: $1, desktops: $0.desktops)
    }
  }

  /// Accessibility lists only what is on screen.
  func isShown(_ window: Window) -> Bool {
    window.space.map { space in displays.contains { $0.space == space } } ?? true
  }

  /// Mission Control was open since the last pass.
  var overview = false

  func window(_ id: UInt32) -> Window? { apps.values.lazy.compactMap { $0.windows[id] }.first }
  func frame(_ id: UInt32) -> CGRect? { window(id)?.frame }

  /// The apps by PID, which is the order in which they are managed.
  var all: [ProcessIdentity] { apps.keys.sorted { $0.pid < $1.pid } }

  /// One pass, 500 ms after the last one. `isDiscarded` if the host finds afterwards that it no
  /// longer counts. It throws then, like one that lost its lease.
  @discardableResult
  func pass(
    _ managed: [ProcessIdentity]? = nil, reads due: Set<ProcessIdentity>? = nil,
    resting: Set<ProcessIdentity> = [], exited: Set<ProcessIdentity> = [],
    released: Set<ProcessIdentity> = [], commands: [Command] = [],
    isDiscarded: Bool = false
  ) throws -> Automatic.Report {
    now += ms(500)
    if let front = frontmost.flatMap({ apps[$0]?.focused }) {
      raises.removeAll { $0 == front }
      raises.append(front)
    }
    let managed = managed ?? all
    allowed = Set(managed).union(released)
    (writes, reads, raised) = ([], [], [])
    for command in commands { queue.add(command) }
    let committed = engine
    var report = Automatic.Report()
    do {
      try run(managed, due, resting, exited, released, &report)
      if isDiscarded { throw Superseded() }
      try report.commitRetirements(to: self)
    } catch is Superseded {
      _ = queue.settle(report, isDiscarded: true, at: now)
      let stale = engine
      engine = committed
      engine.carry(stale, at: now)
      throw Superseded()
    }
    for entry in queue.entries {
      guard let outcome = report.outcomes[entry.id], outcome != .waiting else { continue }
      settings.apply(report.resolved[entry.id] ?? entry.command)
    }
    expired += queue.settle(report, isDiscarded: false, at: now)
    return report
  }
  private(set) var expired: [Command] = []

  private func run(
    _ managed: [ProcessIdentity], _ due: Set<ProcessIdentity>?, _ resting: Set<ProcessIdentity>,
    _ exited: Set<ProcessIdentity>, _ released: Set<ProcessIdentity>,
    _ report: inout Automatic.Report
  ) throws {
    try engine.run(
      .init(
        displays: displays, settings: settings, apps: managed, reads: due, resting: resting,
        exited: exited, released: released, frontmost: frontmost,
        commands: queue.entries, heldAt: heldAt, pointer: pointer, overview: overview,
        bundles: bundles, floating: floating, stack: stack, startedAt: startedAt),
      journal: self, lease: lease, time: { self.now }, report: &report,
      open: { process, restoring in try self.connect(process) })
  }

  /// Passes until nothing is written any more.
  func settle(_ managed: [ProcessIdentity]? = nil, limit: Int = 8) throws {
    for _ in 0..<limit {
      try pass(managed)
      if writes.isEmpty { return }
    }
    Issue.record("Windows are still being written after \(limit) passes")
  }

  func connect(_ process: ProcessIdentity) throws -> any WindowConnection {
    #expect(allowed.contains(process), "\(process.pid) must not be read")
    reads.append(process)
    if let refusal { throw refusal }
    guard let app = apps[process], !app.hangs else { throw Timeout() }
    let listed = app.order.filter { app.windows[$0].map { $0.listed && isShown($0) } == true }
    let spaces = app.windows.compactMapValues { window in
      window.space.map { WindowSpace(id: $0, isShown: isShown(window)) }
    }
    let excluded = listed.reduce(into: [:]) { $0[$1] = app.windows[$1]?.exclusion }
    return Connection(
      world: self, process: process,
      evidence: app.hidden
        ? .hidden
        : .complete(
          windows: listed.filter { excluded[$0] == nil }.map {
            WindowSample(id: $0, frame: app.windows[$0]!.frame)
          }, excluded: excluded, existing: Set(app.windows.keys), spaces: spaces,
          focused: app.focused.flatMap { listed.contains($0) ? $0 : nil },
          allowsTabReplacement: true,
          surfaces: app.windows.mapValues {
            Surface(frame: $0.frame, isOnScreen: $0.onScreen && isShown($0))
          }))
  }

  private struct Connection: WindowConnection {
    var canQueueWrites: Bool { world.apps[process]?.queuesMoves == true }
    let world: World
    let process: ProcessIdentity
    let evidence: Evidence
    private func reach(_ id: UInt32) throws -> Window {
      guard let app = world.apps[process], !app.hangs, let window = app.windows[id],
        window.listed, world.isShown(window)
      else { throw Timeout() }
      return window
    }
    func exclusion(_ id: UInt32) throws -> Exclusion? {
      if let app = world.apps[process], !app.hangs, let window = app.windows[id],
        !world.isShown(window)
      {
        return .elsewhere
      }
      let window = try reach(id)
      return world.apps[process]?.hidden == true ? .hidden : window.exclusion
    }
    func frame(_ id: UInt32) throws -> CGRect { try reach(id).frame }
    func raise(_ id: UInt32) throws {
      _ = try reach(id)
      world.raised.append(id)
      world.raises.removeAll { $0 == id }
      world.raises.append(id)
      world.frontmost = process
      world.apps[process]?.focused = id
    }
    func move(_ id: UInt32, to frame: CGRect, within area: CGRect?) throws {
      world.beforeMove?(process, id)
      var window = try reach(id)
      #expect(world.allowed.contains(process), "\(process.pid) must not be written")
      #expect(window.exclusion == nil && world.apps[process]?.hidden == false)
      #expect(
        world.record[process].first { $0.id == id }?.frame == window.home,
        "Window \(id) moves without its first original on disk")
      world.writes.append(id)
      if world.apps[process]?.stuck.contains(id) == true {
        throw Timeout(mayApplyLater: world.apps[process]?.queuesMoves == true)
      }
      window.frame = window.answer(to: frame)
      // A window that is moved to another display joins the Space that it shows.
      if window.space != nil {
        // One that is larger than asked can reach far onto the next display. It does not join the Space
        // of a fullscreen window by that.
        let reached = world.space(at: window.frame)
        let isDesktop = world.displays.contains { $0.space == reached && $0.showsDesktop }
        window.space = isDesktop ? reached : world.space(at: frame)
        #expect(
          world.displays.contains { $0.space == window.space && $0.showsDesktop },
          "Window \(id) is moved behind a fullscreen window")
      }
      world.apps[process]?.windows[id] = window
    }
  }

  func load() throws -> RecoveryRecord { memory }
  func save(_ next: RecoveryRecord) throws {
    #expect(next.isValid)
    memory = next
    saves += 1
  }

  /// End the session as the host does, with the displays as they are now.
  @discardableResult
  func stop() throws -> [Unrestored] {
    allowed = Set(record.sessions.map(\.process))
    return try Moves.restore(record, displays: displays, connect: connect, journal: self)
  }

  /// Stop, and start again with what the file has. Returns whether every window was restored. The new
  /// session takes over the originals of the others.
  @discardableResult
  func restart(whileOff change: () throws -> Void = {}) throws -> Bool {
    try stop()
    let isRestored = record.isEmpty
    let places = try JSONDecoder().decode(
      SavedPlaces.self, from: JSONEncoder().encode(engine.places))
    #expect(places == engine.places && places.isValid)
    try change()
    engine = Automatic(remembering: places)
    let running = record.sessions.filter { apps[$0.process] != nil }
    if running != record.sessions { try save(RecoveryRecord(running)) }
    engine.takeOver(record, bundles: bundles)
    queue = CommandQueue()
    return isRestored
  }

  /// Holds after every pass that ran to its end.
  func check(_ label: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
    let slots = engine.tracker.slots
    let plan = engine.plan
    func identity(_ process: ProcessIdentity, _ id: UInt32) -> String {
      "\(process.pid).\(process.launchedAt).\(id)"
    }
    #expect(
      Set(slots.map { identity($0.process, $0.lastSeen.id) }).count == slots.count,
      "A window has two slots", sourceLocation: sourceLocation)
    #expect(Set(slots.map(\.process)).isSubset(of: engine.members), label)
    let unplaced = engine.arrangement.unplaced
    #expect(
      (engine.order + unplaced.filter { id in slots.contains { $0.id == id } }).sorted()
        == slots.map(\.id).sorted(), label,
      sourceLocation: sourceLocation)
    #expect(slots.allSatisfy { !unplaced.contains($0.id) || !$0.keepsTile }, label)
    for tiling in engine.arrangement.tilings.values {
      #expect(!tiling.tree.slots.isEmpty, "Only empty places", sourceLocation: sourceLocation)
    }
    #expect(Set(plan.map(\.slot)).count == plan.count, label, sourceLocation: sourceLocation)
    let arrangement = engine.arrangement
    let waiting = arrangement.departed
    #expect(Set(waiting.map(\.id)).isDisjoint(with: slots.map(\.id)), "A place has a window")
    #expect(Set(waiting.map(\.id)).count == waiting.count, label)
    #expect(
      waiting.filter { $0.float == nil }.allSatisfy {
        arrangement.tilings[$0.home]?.tree.slots.contains($0.id)
          != arrangement.unplaced.contains($0.id)
      }, "A place is not in its tree", sourceLocation: sourceLocation)
    #expect(engine.places.isValid, label, sourceLocation: sourceLocation)
    #expect(
      Set(plan.map(\.slot)).isDisjoint(with: arrangement.floats.keys), "A float has a tile",
      sourceLocation: sourceLocation)
    #expect(Set(arrangement.recency).isSubset(of: slots.map(\.id)), label)
    let stacked = Set(displays.map(\.id).filter { arrangement.view($0).isFullscreen })
    for (index, tile) in plan.enumerated() {
      let area = displays.first { $0.id == tile.display }?.area
      #expect(area?.contains(tile.target.origin) == true, label, sourceLocation: sourceLocation)
      for other in plan[(index + 1)...]
      where other.display == tile.display && !stacked.contains(tile.display) {
        let shared = tile.target.intersection(other.target)
        #expect(shared.isNull || shared.isEmpty, "Tiles overlap", sourceLocation: sourceLocation)
      }
    }
    for session in record.sessions {
      for entry in session.originals {
        guard let window = apps[session.process]?.windows[entry.id] else { continue }
        #expect(
          entry.frame == window.home, "Window \(entry.id) lost its first original",
          sourceLocation: sourceLocation)
      }
    }
  }
}

extension World.Window {
  /// What the app makes of a frame.
  func answer(to frame: CGRect) -> CGRect {
    var size = frame.size
    if let grid {
      size.width = (size.width / grid.width).rounded(.up) * grid.width
      size.height = (size.height / grid.height).rounded(.up) * grid.height
    }
    size.width = min(max(size.width, minimum.width), maximum.width)
    size.height = min(max(size.height, minimum.height), maximum.height)
    return CGRect(origin: frame.origin, size: size)
  }
}
