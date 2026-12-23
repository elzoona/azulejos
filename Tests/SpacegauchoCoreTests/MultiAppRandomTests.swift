import CoreGraphics
import Testing

@testable import Spacegaucho
@testable import SpacegauchoCore

/// Apps that open, close, hang, exit and return at random on displays that come and go. `World`
/// checks every write as it happens and `check` every state in between.
private struct Simulation {
  var dice: Dice
  let world = World()
  let displays: [Display]
  var log: [String] = []
  /// The user excluded these.
  var excluded: Set<ProcessIdentity> = []
  private var exited: Set<ProcessIdentity> = []
  private var nextWindow: UInt32 = 1
  private var nextApp = 1

  init(seed: UInt64) {
    dice = Dice(state: seed)
    displays = world.displays
    for _ in 0..<3 { launch() }
  }

  private mutating func chance(_ percent: Int) -> Bool {
    Int.random(in: 0..<100, using: &dice) < percent
  }

  private mutating func launch() {
    let process = app(nextApp)
    nextApp += 1
    world.apps[process] = World.App()
    for _ in 0..<Int.random(in: 0...2, using: &dice) { open(in: process) }
  }

  private mutating func open(in process: ProcessIdentity) {
    guard world.apps.values.reduce(0, { $0 + $1.windows.count }) < 14,
      let area = world.displays.randomElement(using: &dice)?.area
    else { return }
    // Sizes that every kind of window below accepts, or it could not be restored. The position is
    // never that of a tile.
    let origin = CGPoint(
      x: area.minX + CGFloat(nextWindow) * 7 + 1, y: area.minY + CGFloat(nextWindow) * 3 + 1)
    let kind = Int.random(in: 0..<6, using: &dice)
    world.open(
      nextWindow, in: process, at: CGRect(origin: origin, size: CGSize(width: 405, height: 304))
    ) { window in
      if kind == 0 { window.grid = CGSize(width: 9, height: 19) }
      if kind == 1 { window.minimum = CGSize(width: 400, height: 250) }
      if kind == 2 { window.maximum = CGSize(width: 700, height: 600) }
    }
    nextWindow += 1
  }

  /// A window without an entry has not been moved by the session, so this is where the user has it.
  private func moved(_ id: UInt32, in process: ProcessIdentity, to frame: CGRect) {
    world.apps[process]?.windows[id]?.frame = frame
    if !world.record[process].contains(where: { $0.id == id }) {
      world.apps[process]?.windows[id]?.home = frame
    }
  }

  private mutating func anyWindow() -> (ProcessIdentity, UInt32)? {
    let windows = world.all.flatMap { process in
      (world.apps[process]?.order ?? []).map { (process, $0) }
    }
    return windows.randomElement(using: &dice)
  }

  private mutating func change() throws {
    let process = world.all.randomElement(using: &dice)
    switch Int.random(in: 0..<20, using: &dice) {
    case 0:
      if world.apps.count < 6 { launch() }
      log.append("launch")
    case 1:
      guard world.apps.count > 1, let process else { return }
      world.apps[process] = nil
      exited.insert(process)
      excluded.remove(process)
      log.append("exit \(process.pid)")
      if chance(50) {
        let again = ProcessIdentity(pid: process.pid, launchedAt: process.launchedAt + 1)
        world.apps[again] = World.App()
        open(in: again)
      }
    case 2...5:
      guard let process else { return }
      open(in: process)
      log.append("open in \(process.pid)")
    case 6, 7:
      guard let (process, id) = anyWindow() else { return }
      world.close(id, in: process)
      log.append("close \(id)")
    case 8:
      guard let process else { return }
      world.apps[process]?.hangs.toggle()
      log.append("hang \(process.pid)")
    case 9:
      guard let process else { return }
      world.apps[process]?.hidden.toggle()
      log.append("hide \(process.pid)")
    case 10, 11:
      guard let (process, id) = anyWindow() else { return }
      let old = world.apps[process]?.windows[id]?.exclusion
      world.apps[process]?.windows[id]?.exclusion =
        old == nil ? Exclusion.allCases.dropFirst().randomElement(using: &dice) : nil
      log.append("exclusion of \(id)")
    case 12, 13:
      if world.displays.count == 2 {
        let gone = world.displays.remove(at: Int.random(in: 0...1, using: &dice))
        let shift = world.displays[0].area.minX - gone.area.minX
        for process in world.all {
          for (id, window) in world.apps[process]!.windows
          where gone.area.intersects(window.frame) {
            var frame = window.frame.offsetBy(dx: shift, dy: 0)
            frame.origin.x = min(frame.minX, world.displays[0].area.maxX - 100)
            moved(id, in: process, to: frame)
          }
        }
      } else {
        world.displays = displays
      }
      log.append("displays \(world.displays.map(\.id))")
    case 14:
      guard let (process, id) = anyWindow(), let area = world.displays.first?.area else { return }
      let origin = CGPoint(x: area.minX + CGFloat(id) * 11 + 3, y: area.minY + 5)
      moved(id, in: process, to: CGRect(origin: origin, size: CGSize(width: 405, height: 304)))
      log.append("move \(id)")
    case 15:
      world.layout = TileLayout.allCases.randomElement(using: &dice) ?? .dwindle
      world.gap = CGFloat(Int.random(in: 0...10, using: &dice) * 2)
      log.append("\(world.layout) with gap \(world.gap)")
    case 16:
      guard let process else { return }
      if excluded.remove(process) == nil { excluded.insert(process) }
      log.append("exclude \(process.pid)")
    case 17:
      guard let (process, id) = anyWindow() else { return }
      if world.apps[process]?.stuck.remove(id) == nil { world.apps[process]?.stuck.insert(id) }
      log.append("stuck \(id)")
    default:
      guard let (process, id) = anyWindow() else { return }
      world.frontmost = process
      world.apps[process]?.focused = id
      log.append("focus \(id)")
    }
  }

  private var managed: [ProcessIdentity] { world.all.filter { !excluded.contains($0) } }

  /// One pass as the host does it, including one that loses its lease and is discarded.
  private mutating func pass(_ isInterrupted: Bool, all: Bool = false) throws {
    let managed = managed
    let gone = world.engine.members.union(world.engine.setAside).subtracting(managed)
    let released = gone.filter { world.apps[$0] != nil }
    let committed = world.engine
    var left = Int.random(in: 0...3, using: &dice)
    world.lease = PassLease()
    world.beforeMove = { [unowned world] _, _ in
      if isInterrupted, left == 0 { world.lease.revoke() }
      left -= 1
    }
    // Some of them only, as after an event.
    let reads = managed.filter { _ in all || chance(60) }
    let steps = chance(15) ? [-1, 1, 2].randomElement(using: &dice)! : 0
    do {
      try world.pass(
        managed, reads: Set(reads),
        exited: gone.union(world.engine.unrestored).filter { world.apps[$0] == nil },
        released: released,
        steps: steps)
    } catch is Superseded {
      let stale = world.engine
      world.engine = committed
      world.engine.carry(stale, at: world.now)
      log.append("pass discarded after \(world.writes)")
      return
    }
    log.append("pass read \(reads.map(\.pid)) wrote \(world.writes)")
    world.check("After \(log.suffix(10).joined(separator: ", "))")
    let writable = world.engine.members.union(released)
    #expect(world.record.sessions.allSatisfy { world.apps[$0.process] != nil })
    #expect(excluded.isDisjoint(with: writable.subtracting(released)))
  }

  mutating func run(steps: Int) throws {
    for _ in 0..<steps {
      for _ in 0..<Int.random(in: 0...2, using: &dice) { try change() }
      try pass(chance(12))
    }
    // Everything answers again, so everything can be tiled and then restored.
    world.displays = displays
    for process in world.all {
      world.apps[process]?.hangs = false
      world.apps[process]?.hidden = false
      world.apps[process]?.stuck = []
      for id in world.apps[process]!.order { world.apps[process]?.windows[id]?.exclusion = nil }
    }
    var quiet = 0
    for _ in 0..<30 where quiet < 5 {
      try pass(false, all: true)
      quiet = world.writes.isEmpty ? quiet + 1 : 0
      world.now += .seconds(6)
    }
    #expect(quiet == 5, "Windows are written without end")
    let tiled = Set(world.engine.plan.map(\.window.id))
    for process in managed where !world.engine.setAside.contains(process) {
      #expect(Set(world.apps[process]!.order).isSubset(of: tiled), "A window has no tile")
    }
    let forgotten = world.engine.unrestored
    let left = try world.stop()
    // Nobody reads an app that was released, so a window closed there keeps its entry.
    #expect(Set(left.map(\.process)).isSubset(of: forgotten))
    for session in world.record.sessions {
      for entry in session.originals {
        #expect(world.apps[session.process]?.windows[entry.id] == nil)
      }
    }
    for app in world.apps.values {
      for (id, window) in app.windows {
        #expect(window.frame == window.home, "Window \(id) was not restored")
      }
    }
  }
}

@Test(arguments: 0..<300 as Range<UInt64>)
func longRandomSessionsKeepEveryInvariant(seed: UInt64) throws {
  var simulation = Simulation(seed: seed)
  do { try simulation.run(steps: 80) } catch {
    Issue.record("Seed \(seed): \(error)\n\(simulation.log.joined(separator: "\n"))")
  }
}
