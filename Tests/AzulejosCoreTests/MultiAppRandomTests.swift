import CoreGraphics
import Foundation
import Testing

@testable import Azulejos
@testable import AzulejosCore

/// Apps that open, close, hang, exit and return at random on displays that come and go. `World`
/// checks every write as it happens and `check` every state in between.
private struct Simulation {
  var dice: Dice
  let world = World()
  let displays: [Display]
  var log: [String] { world.log }
  /// The user excluded these.
  var excluded: Set<ProcessIdentity> = []
  private var exited: Set<ProcessIdentity> = []
  private var nextWindow: UInt32 = 1
  private var nextApp = 1
  private var lastDisplays: [Display] = []
  /// Windows the user dragged since the last pass that counted. A float may be snapped then.
  private var dragged: Set<UInt32> = []
  /// Windows that their app or a late write moved since they were read. With the button down that looks
  /// like a drag if the pointer is there.
  private var moved: Set<UInt32> = []

  /// Whether apps can be told to float.
  private let hasRules: Bool

  /// Whether windows can be of a kind that has a rule of its own.
  private let hasKinds: Bool

  /// Whether the session starts again while windows wait, and tabs change meanwhile.
  private let takesOver: Bool

  /// Whether writes and saves fail, arrive late or are the last thing before this process dies, and
  /// time passes between a shortcut and the pass that carries it out.
  private var isInterruptible: Bool

  /// Whether the pointer is at the title bar of a window that is dragged, so that edges snap it. Older
  /// sessions put it anywhere, which finds windows that move while something else is dragged.
  private let holdsTitles: Bool
  private let choices: Choices

  init(
    seed: UInt64, spaces: Bool = false, rules: Bool = false, kinds: Bool = false,
    takesOver: Bool = false,
    interrupted: Bool = false, holdsTitles: Bool = false, choices: Choices = .recorded
  ) {
    self.holdsTitles = holdsTitles
    self.choices = choices
    world.settings.cycle = TileLayout.allCases.filter(choices.layouts.contains)
    hasRules = rules
    hasKinds = kinds
    self.takesOver = takesOver
    isInterruptible = interrupted
    dice = Dice(state: seed)
    // Also displays above and to the left of the main one, and areas that end between points.
    if seed % 3 == 1 {
      world.displays[1] = Display(id: 2, area: CGRect(x: -1000, y: -150, width: 1000, height: 900))
    }
    if seed % 3 == 2 {
      world.displays[0] = Display(id: 1, area: CGRect(x: 0, y: 24.5, width: 1199.5, height: 775))
    }
    if spaces {
      world.displays = world.displays.map {
        let first = UInt64($0.id * 10)
        return Display(
          id: $0.id, area: $0.area, bounds: $0.bounds, space: first, desktops: [first, first + 1])
      }
    }
    displays = world.displays
    for _ in 0..<3 { launch() }
  }

  private mutating func chance(_ percent: Int) -> Bool {
    Int.random(in: 0..<100, using: &dice) < percent
  }

  /// Most apps answer in order, and some change their windows later.
  private mutating func fresh() -> World.App {
    guard isInterruptible else { return World.App() }
    return World.App(queuesMoves: true, answersInOrder: chance(70))
  }

  private mutating func launch() {
    let process = app(nextApp)
    nextApp += 1
    world.apps[process] = fresh()
    for _ in 0..<Int.random(in: 0...2, using: &dice) { open(in: process) }
  }

  private mutating func open(in process: ProcessIdentity, at frame: CGRect? = nil) {
    guard world.apps.values.reduce(0, { $0 + $1.windows.count }) < 14,
      let area = world.displays.filter(\.showsDesktop).randomElement(using: &dice)?.area
    else { return }
    // Sizes that every kind of window below accepts, or it could not be restored. The position is
    // never that of a tile.
    let origin = CGPoint(
      x: area.minX + CGFloat(nextWindow) * 7 + 1, y: area.minY + CGFloat(nextWindow) * 3 + 1)
    let usual = CGRect(origin: origin, size: CGSize(width: 405, height: 304))
    let isUsable = world.displays.display(holding: frame ?? usual)?.showsDesktop == true
    let kind = frame == nil ? Int.random(in: 0..<6, using: &dice) : 6
    world.open(nextWindow, in: process, at: isUsable ? frame ?? usual : usual) { window in
      if kind == 0 { window.grid = CGSize(width: 9, height: 19) }
      if kind == 1 { window.minimum = CGSize(width: 400, height: 250) }
      if kind == 2 { window.maximum = CGSize(width: 700, height: 600) }
    }
    nextWindow += 1
  }

  /// A window without an entry has not been moved by the session, so this is where the user has it. A
  /// tab that took the place of another keeps the home of that as long as it has the size of its tile.
  private func settle(_ id: UInt32, in process: ProcessIdentity, from old: CGRect) {
    guard let window = world.window(id), !world.record[process].contains(where: { $0.id == id }),
      old == window.home || window.frame.size != old.size
    else { return }
    world.apps[process]?.windows[id]?.home = window.frame
  }

  private func moved(_ id: UInt32, in process: ProcessIdentity, to frame: CGRect) {
    guard let old = world.frame(id) else { return }
    world.apps[process]?.windows[id]?.frame = frame
    if let window = world.window(id), window.space != nil, world.isShown(window) {
      world.apps[process]?.windows[id]?.space = world.space(at: frame)
    }
    settle(id, in: process, from: old)
  }

  private mutating func anyWindow() -> (ProcessIdentity, UInt32)? {
    let windows = world.all.flatMap { process in
      (world.apps[process]?.order ?? []).map { (process, $0) }
    }
    return windows.randomElement(using: &dice)
  }

  // MARK: Spaces

  private var hasSpaces: Bool { displays[0].space != 0 }

  /// Windows of these Spaces go with them to another display.
  private func carry(_ spaces: [UInt64], from old: CGRect, to new: CGRect) {
    for process in world.all {
      for (id, window) in world.apps[process]!.windows where spaces.contains(window.space ?? 0) {
        let frame = CGRect(
          x: new.minX + min(max(0, window.frame.minX - old.minX), new.width - 100),
          y: new.minY + min(max(0, window.frame.minY - old.minY), new.height - 100),
          width: window.frame.width, height: window.frame.height)
        world.apps[process]?.windows[id]?.frame = frame
        settle(id, in: process, from: window.frame)
      }
    }
  }

  /// macOS gives the Spaces of a display that leaves to the other one.
  private mutating func plug() {
    if world.displays.count == 2 {
      let gone = world.displays.remove(at: Int.random(in: 0...1, using: &dice))
      let rest = world.displays[0]
      world.displays = [
        Display(
          id: rest.id, area: rest.area, bounds: rest.bounds, space: rest.space,
          desktops: rest.desktops + gone.desktops)
      ]
      carry(gone.desktops, from: gone.area, to: rest.area)
    } else {
      let rest = world.displays[0]
      world.displays = displays
      for back in displays where back.id != rest.id {
        carry(back.desktops, from: rest.area, to: back.area)
      }
    }
  }

  private mutating func show() {
    let index = world.displays.indices.randomElement(using: &dice)!
    let old = world.displays[index]
    let space = chance(20) ? UInt64(900 + old.id) : old.desktops.randomElement(using: &dice)!
    world.displays[index] = Display(
      id: old.id, area: old.area, bounds: old.bounds, space: space, desktops: old.desktops)
    world.log.append("show \(space) on \(old.id)")
  }

  /// The user drags a window to a Space in Mission Control.
  private mutating func take() {
    guard let (process, id) = anyWindow(), let window = world.window(id),
      let owner = world.displays.randomElement(using: &dice),
      let space = owner.desktops.randomElement(using: &dice)
    else { return }
    world.overview = true
    world.apps[process]?.windows[id]?.space = space
    if !owner.area.contains(window.frame.origin) {
      let frame = CGRect(
        x: owner.area.minX + CGFloat(id) * 7 + 2, y: owner.area.minY + 40,
        width: window.frame.width, height: window.frame.height)
      world.apps[process]?.windows[id]?.frame = frame
      settle(id, in: process, from: window.frame)
    }
    world.log.append("take \(id) to \(space)")
  }

  /// Every Space, two at a time.
  private func eachPair(_ body: () throws -> Void) rethrows {
    guard hasSpaces else { return try body() }
    for index in 0...1 {
      world.show(displays[0].desktops[index], displays[1].desktops[index])
      try body()
    }
  }

  /// Every app answers and every window can be reached.
  private func showEverything() {
    for process in world.all {
      world.apps[process]?.hangs = false
      world.apps[process]?.hidden = false
      world.apps[process]?.stuck = []
      for id in world.apps[process]!.order { world.apps[process]?.windows[id]?.exclusion = nil }
    }
  }

  /// The Space of a fullscreen window goes with it. macOS takes any others there to a desktop.
  private func leaveFullscreen() {
    let desktops = displays.flatMap(\.desktops)
    for process in world.all {
      for (id, window) in world.apps[process]!.windows {
        guard let space = window.space, !desktops.contains(space) else { continue }
        world.apps[process]?.windows[id]?.space =
          displays.first { $0.id == UInt32(space - 900) }?.space
      }
    }
  }

  /// Stop and start again. The host does that only once every window is restored.
  private mutating func restart() throws {
    let canRestore = world.record.sessions.allSatisfy { session in
      session.originals.allSatisfy { world.apps[session.process]?.windows[$0.id] != nil }
    }
    guard canRestore, world.displays.count == 2 else { return }
    showEverything()
    world.deliver()
    let shown = world.displays
    try eachPair { try world.stop() }
    world.displays = shown
    let isRestored = try world.restart()
    #expect(
      isRestored || !world.truth.lost.isEmpty,
      "\(world.record) \(log.suffix(30).joined(separator: "\n"))")
    world.check("Restart")
    lastDisplays = []
    world.log.append("restart")
  }

  /// Stop and start again with whatever is on screen now.
  private mutating func takeOver() throws {
    var changes: [String] = []
    try world.restart {
      for _ in 0..<Int.random(in: 0...2, using: &dice) {
        guard let (process, id) = anyWindow(), let old = world.window(id) else { continue }
        if chance(30) {
          world.close(id, in: process)
          changes.append("close \(id)")
          continue
        }
        // The tab in front closes and another one takes its place. If the window moved after the last
        // pass, or two were in one place, nothing could tell whose original that one should get. A
        // float can move before it is read, and its size says nothing.
        let places = world.engine.places.windows.filter { $0.frames[0] == old.frame }
        let isKnown =
          places.count == 1 && places[0].frames.last == old.home && places[0].float == nil
        let isAlone = world.apps[process]!.windows.allSatisfy { other, window in
          other == id || window.frame.size != old.frame.size
        }
        guard old.exclusion == nil, old.frame == old.home || isKnown && isAlone else { continue }
        world.open(nextWindow, in: process, at: old.frame, home: old.home) {
          $0.space = old.space
          ($0.grid, $0.minimum, $0.maximum) = (old.grid, old.minimum, old.maximum)
        }
        changes.append("tab \(id) to \(nextWindow)")
        nextWindow += 1
        world.close(id, in: process)
      }
    }
    world.check("Takeover")
    lastDisplays = []
    world.log.append("take over \(changes), left \(world.record.count)")
  }

  /// Also for an app that is not running, or for a kind of windows.
  private mutating func rule() {
    if hasKinds, chance(30) {
      if let (process, id) = anyWindow(), chance(60) {
        world.apps[process]?.windows[id]?.kind = .finderCopy
        world.log.append("kind of \(id)")
      } else {
        world.tiledKinds.formSymmetricDifference([.finderCopy])
        world.log.append("tiled \(world.tiledKinds)")
      }
      return
    }
    let app = "test.app\(Int.random(in: 1..<nextApp, using: &dice))"
    if world.floating.remove(app) == nil { world.floating.insert(app) }
    world.log.append("float \(world.floating.sorted())")
  }

  /// Something goes wrong at one of the next native writes or saves.
  private mutating func interrupt() {
    world.interruptions = [:]
    guard isInterruptible, chance(25) else { return }
    let point = world.point + Int.random(in: 1...10, using: &dice)
    let interruption = Interruption.allCases.filter { $0 != .lost }.randomElement(using: &dice)!
    world.interruptions[point] = interruption
    world.busyFor = Int.random(in: 0...8, using: &dice)
    world.log.append("\(interruption) at \(point)")
  }

  /// This process has died, or a pass ended the session.
  private mutating func relaunch() throws {
    world.log.append("relaunch")
    try world.relaunch()
    world.check("Relaunch")
    (lastDisplays, dragged, moved) = ([], [], [])
  }

  /// What can happen only in sessions with interruptions.
  private mutating func disturb() throws {
    if chance(35) { world.deliver() }
    if chance(20), let command = choices.pressed.randomElement(using: &dice) {
      world.press(command)
      world.log.append("press \(command.word)")
    }
    if chance(4) {
      world.now += .seconds(6)
      world.log.append("wait")
    }
    if chance(4) {
      // Stop, or the host ends the session.
      interrupt()
      _ = try? world.stop()
      try relaunch()
    }
  }

  private mutating func change() throws {
    if isInterruptible { try disturb() }
    if takesOver, chance(8) { return try takeOver() }
    if chance(4) { return try restart() }
    if hasRules, chance(8) { return rule() }
    if hasSpaces, chance(25) { return chance(60) ? show() : take() }
    let process = world.all.randomElement(using: &dice)
    switch Int.random(in: 0..<23, using: &dice) {
    case 0:
      if world.apps.count < 6 { launch() }
      world.log.append("launch")
    case 1:
      guard world.apps.count > 1, let process else { return }
      let old = world.apps[process]!
      world.apps[process] = nil
      exited.insert(process)
      excluded.remove(process)
      world.log.append("exit \(process.pid)")
      if chance(50) {
        let again = ProcessIdentity(pid: process.pid, launchedAt: process.launchedAt + 1)
        world.apps[again] = fresh()
        // Often with windows where they were, but not exactly on a tile of another one.
        for window in old.windows.sorted(by: { $0.key < $1.key }).map(\.value) where chance(60) {
          var frame = window.frame.offsetBy(dx: 3, dy: 3)
          // One with the size of a tile can be taken for a tab of that.
          if takesOver { frame.size.width -= 10 }
          open(in: again, at: frame)
        }
        if chance(50) { open(in: again) }
      }
    case 2...5:
      guard let process else { return }
      open(in: process)
      world.log.append("open in \(process.pid)")
    case 6, 7:
      guard let (process, id) = anyWindow() else { return }
      world.close(id, in: process)
      world.log.append("close \(id)")
    case 8:
      guard let process else { return }
      world.apps[process]?.hangs.toggle()
      world.log.append("hang \(process.pid)")
    case 9:
      guard let process else { return }
      world.apps[process]?.hidden.toggle()
      world.log.append("hide \(process.pid)")
    case 10, 11:
      guard let (process, id) = anyWindow() else { return }
      let old = world.apps[process]?.windows[id]?.exclusion
      world.apps[process]?.windows[id]?.exclusion =
        old == nil ? Exclusion.allCases.dropFirst().randomElement(using: &dice) : nil
      world.log.append("exclusion of \(id)")
    case 12, 13:
      if hasSpaces {
        plug()
      } else if world.displays.count == 2 {
        let gone = world.displays.remove(at: Int.random(in: 0...1, using: &dice))
        let shift = world.displays[0].area.minX - gone.area.minX
        for process in world.all {
          for (id, window) in world.apps[process]!.windows
          where gone.area.intersects(window.frame) {
            var frame = window.frame.offsetBy(dx: shift, dy: 0)
            frame.origin.x = min(frame.minX, world.displays[0].area.maxX - 100)
            // Keep the title bar reachable when the remaining display starts lower.
            // This scenario expects every original to be restorable at the end.
            frame.origin.y = max(frame.minY, world.displays[0].area.minY)
            // Also when it ends higher. The older sessions have hardly any window that low.
            if holdsTitles {
              frame.origin.y = min(frame.minY, world.displays[0].area.maxY - 100)
            }
            moved(id, in: process, to: frame)
          }
        }
      } else {
        world.displays = displays
      }
      world.log.append("displays \(world.displays.map(\.id))")
    case 14:
      guard let (process, id) = anyWindow(), let area = world.displays.first?.area,
        world.displays[0].showsDesktop, world.window(id).map(world.isShown) == true
      else { return }
      let origin = CGPoint(x: area.minX + CGFloat(id) * 11 + 3, y: area.minY + 5)
      moved(id, in: process, to: CGRect(origin: origin, size: CGSize(width: 405, height: 304)))
      moved.insert(id)
      world.log.append("move \(id)")
    case 20...22:
      // The user drags an edge or the whole window.
      guard let (process, id) = anyWindow(), var frame = world.frame(id),
        world.window(id).map(world.isShown) == true
      else { return }
      let isEdge = chance(50)
      let (x, y) = (
        CGFloat(Int.random(in: -300...300, using: &dice)),
        CGFloat(Int.random(in: -200...200, using: &dice))
      )
      if isEdge {
        if chance(50) { frame.origin.x += x }
        frame.size.width = max(200, frame.width - x)
        frame.size.height = max(150, frame.height + y)
      } else {
        let area = world.displays.randomElement(using: &dice)!.area
        frame.origin = CGPoint(x: area.midX - frame.width / 2 + x, y: area.midY - 200 + y)
      }
      frame = world.window(id)!.answer(to: frame)
      guard world.displays.display(holding: frame) != nil,
        world.space(at: frame).map({ space in
          world.displays.contains { $0.space == space && $0.showsDesktop }
        }) ?? true
      else { return }
      world.heldAt = world.now + ms(400)
      dragged.insert(id)
      // Often at an edge.
      let bounds = world.displays.randomElement(using: &dice)?.bounds ?? .zero
      world.pointer = CGPoint(
        x: [bounds.minX, bounds.minX + bounds.width / 4, bounds.midX, bounds.maxX - 1]
          .randomElement(using: &dice)!,
        y: [bounds.minY, bounds.midY, bounds.maxY - 1].randomElement(using: &dice)!)
      if holdsTitles, !isEdge, let pointer = world.pointer {
        let origin = CGPoint(x: (pointer.x - frame.width / 2).rounded(), y: pointer.y)
        let held = CGRect(origin: origin, size: frame.size)
        // It has to be on a desktop, like any window in these sessions.
        let isOnDesktop =
          world.space(at: held).map { space in
            world.displays.contains { $0.space == space && $0.showsDesktop }
          } ?? true
        if isOnDesktop, world.displays.display(holding: held)?.showsDesktop == true { frame = held }
      }
      moved(id, in: process, to: frame)
      world.log.append("drag \(id) to \(frame)")
    case 15:
      // Of all displays that have none of their own, or of one.
      let next = choices.layouts.randomElement(using: &dice) ?? .dwindle
      if chance(50) {
        world.layout = next
      } else if let display = world.displays.randomElement(using: &dice) {
        world.settings.layouts[display.key] = chance(70) ? next : nil
      }
      world.gap = CGFloat(Int.random(in: 0...10, using: &dice) * 2)
      world.log.append("\(world.layout), \(world.settings.layouts) with gap \(world.gap)")
    case 16:
      guard let process else { return }
      if excluded.remove(process) == nil { excluded.insert(process) }
      world.log.append("exclude \(process.pid)")
    case 17:
      guard let (process, id) = anyWindow() else { return }
      if world.apps[process]?.stuck.remove(id) == nil { world.apps[process]?.stuck.insert(id) }
      world.log.append("stuck \(id)")
    default:
      guard let (process, id) = anyWindow() else { return }
      world.frontmost = process
      world.apps[process]?.focused = id
      world.log.append("focus \(id)")
    }
  }

  private var managed: [ProcessIdentity] { world.all.filter { !excluded.contains($0) } }

  /// One pass as the host does it, including one that loses its lease and is discarded.
  private mutating func pass(_ isInterrupted: Bool, all: Bool = false) throws {
    let isFinal = all
    let managed = managed
    let gone = world.engine.members.union(world.engine.setAside).subtracting(managed)
    let released = gone.filter { world.apps[$0] != nil }
    let floats = world.engine.arrangement.floats
    var left = Int.random(in: 0...3, using: &dice)
    world.lease = PassLease()
    world.beforeMove = { [unowned world] _, _ in
      if isInterrupted, left == 0 { world.lease.revoke() }
      left -= 1
    }
    // Some of them only, as after an event.
    var reads = managed.filter { _ in all || chance(60) }
    if isInterruptible, let front = world.frontmost, managed.contains(front), !reads.contains(front)
    {
      reads.append(front)
    }
    let commands: [Command] =
      !isFinal && chance(35)
      ? (0..<Int.random(in: 1...3, using: &dice)).map { _ in
        choices.commands.randomElement(using: &dice)!
      } : []
    if !commands.isEmpty { world.log.append("commands \(commands.map(\.word))") }
    defer { (world.heldAt, world.interruptions) = (nil, [:]) }
    moved.formUnion(world.truth.late.keys.map(\.window))
    if world.heldAt != nil { dragged.formUnion(moved) }
    // Also those pressed before. Two of them can send a float away and back.
    let isIdle = commands.isEmpty && world.queue.entries.isEmpty
    interrupt()
    do {
      try world.pass(
        managed, reads: Set(reads),
        exited: gone.union(world.engine.unrestored).filter { world.apps[$0] == nil },
        released: released,
        commands: commands, isDiscarded: isInterrupted && chance(30))
    } catch is Superseded {
      world.log.append("pass discarded after \(world.writes)")
      if world.crashed { try relaunch() }
      return
    } catch {
      guard isInterruptible else { throw error }
      world.log.append("pass failed after \(world.writes): \(error)")
      return try relaunch()
    }
    if world.crashed { return try relaunch() }
    world.log.append("pass read \(reads.map(\.pid)) wrote \(world.writes)")
    if !isFinal, isIdle, world.displays == lastDisplays {
      for (slot, float) in floats
      where float.pending == nil && float == world.engine.arrangement.floats[slot] {
        let window = world.engine.tracker.slots.first { $0.id == slot }?.lastSeen.id
        #expect(
          !world.writes.contains { $0 == window && !dragged.contains($0) },
          "Float \(slot) is written without a reason: \(log.suffix(12))")
      }
    }
    // The drag of a window whose app was not read is found by a later pass.
    let unread = world.all.filter { !world.reads.contains($0) }
    func isUnread(_ id: UInt32) -> Bool {
      unread.contains { world.apps[$0]?.windows[id] != nil }
    }
    (dragged, moved) = (dragged.filter(isUnread), moved.filter(isUnread))
    lastDisplays = world.displays
    world.overview = false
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
    if hasSpaces, world.displays.count == 1 { plug() }
    world.displays = displays
    showEverything()
    if hasSpaces { leaveFullscreen() }
    world.deliver()
    let isInterruptible = isInterruptible
    self.isInterruptible = false
    var placed: Set<UInt32> = []
    // A tile that reaches onto the other display is seen only while both its own Space and the one
    // that macOS counts it on are shown.
    for (first, second) in hasSpaces ? [(0, 1), (1, 0), (0, 0), (1, 1)] : [(0, 0)] {
      if hasSpaces { world.show(displays[0].desktops[first], displays[1].desktops[second]) }
      var quiet = 0
      for _ in 0..<30 where quiet < 5 {
        try pass(false, all: true)
        quiet = world.writes.isEmpty ? quiet + 1 : 0
        world.now += .seconds(6)
      }
      #expect(
        quiet == 5, "Windows are written without end: \(log.suffix(40).joined(separator: "\n"))")
      placed.formUnion(world.engine.plan.map(\.window.id))
    }
    if hasSpaces {
      world.show(displays[0].desktops[0], displays[1].desktops[0])
      try pass(false, all: true)
      #expect(world.writes.isEmpty, "Coming back changes something: \(log.suffix(20))")
    }
    let floating = world.engine.tracker.slots.filter {
      world.engine.arrangement.floats[$0.id] != nil
    }
    let tiled = placed.union(floating.map(\.lastSeen.id))
    for process in managed where !world.engine.setAside.contains(process) {
      // One outside every display is ignored unless it had a tile before.
      let visible = world.apps[process]!.order.filter { id in
        displays.contains { $0.area.intersects(world.frame(id)!) }
      }
      #expect(Set(visible).isSubset(of: tiled), "A window has no tile")
    }
    let forgotten = world.engine.unrestored
    var left: [Unrestored] = []
    try eachPair { left = try world.stop() }
    // Nobody reads an app that was released, so a window closed there keeps its entry.
    let lost = isInterruptible ? world.truth.lost : []
    #expect(Set(left.map(\.process)).isSubset(of: forgotten.union(lost.map(\.process))))
    for session in world.record.sessions {
      for entry in session.originals {
        #expect(
          world.apps[session.process]?.windows[entry.id] == nil
            || lost.contains(.init(process: session.process, window: entry.id)),
          "Entry \(entry) stays, window \(world.frame(entry.id) ?? .zero): \(log.suffix(60).joined(separator: "\n"))"
        )
      }
    }
    for (process, app) in world.apps {
      for (id, window) in app.windows {
        // Nor does it find out that a tab changed there while nothing was tiled.
        if takesOver, forgotten.contains(process) { continue }
        // It counts as new, and is where it was.
        let key = World.Key(process: process, window: id)
        if world.truth.saved[key] == nil, world.isNewToAll(key, window) { continue }
        #expect(window.frame == window.home, "Window \(id) was not restored")
      }
    }
  }
}

// All sessions run the same simulation with other options, and mostly find the same faults. So a normal
// run has four of them, and `AZULEJOS_STRESS=1` all. See "Random sessions" in docs/architecture.md.

private let isStress = ProcessInfo.processInfo.environment["AZULEJOS_STRESS"] == "1"
private let onlyInStress: ConditionTrait = .enabled(if: isStress, "Runs with AZULEJOS_STRESS=1")

@Test(arguments: 0..<300 as Range<UInt64>)
func longRandomSessionsKeepEveryInvariant(seed: UInt64) throws {
  var simulation = Simulation(seed: seed)
  do { try simulation.run(steps: 80) } catch {
    Issue.record("Seed \(seed): \(error)\n\(simulation.log.joined(separator: "\n"))")
  }
}

/// The same with two Spaces on every display, fullscreen windows and Mission Control. Seed 200 once
/// found a Space that changes display with its windows.
@Test(arguments: isStress ? Array(0..<300) : [200] as [UInt64])
func longRandomSessionsAcrossSpacesKeepEveryInvariant(seed: UInt64) throws {
  var simulation = Simulation(seed: seed, spaces: true)
  do { try simulation.run(steps: 80) } catch {
    Issue.record("Seed \(seed): \(error)\n\(simulation.log.joined(separator: "\n"))")
  }
}

/// The same with rules that make apps float and are removed again, with and without Spaces. Seeds 873
/// and 1421 once took a window for a tab of another one.
@Test(arguments: (isStress ? Array(0..<200) : []) + [873, 1421] as [UInt64])
func longRandomSessionsWithFloatRulesKeepEveryInvariant(seed: UInt64) throws {
  var simulation = Simulation(seed: seed, spaces: seed % 2 == 1, rules: true)
  do { try simulation.run(steps: 80) } catch {
    Issue.record("Seed \(seed): \(error)\n\(simulation.log.joined(separator: "\n"))")
  }
}

/// The same where the session often starts again before every window could be put back.
@Test(onlyInStress, arguments: 0..<200 as Range<UInt64>)
func longRandomSessionsWithTakeoversKeepEveryInvariant(seed: UInt64) throws {
  var simulation = Simulation(seed: seed, spaces: seed % 4 != 3, takesOver: true)
  do { try simulation.run(steps: 80) } catch {
    Issue.record("Seed \(seed): \(error)\n\(simulation.log.joined(separator: "\n"))")
  }
}

/// Combine takeover, float rules and changing Spaces within the same session.
private let mixedSeeds: [UInt64] =
  isStress
  ? Array(0..<1500) + [5546, 7624, 9432]
  : Array(0..<200) + [
    351, 504, 745, 837, 861, 886, 898, 922, 948, 977, 1153, 1165, 1229, 1281, 1303, 1304, 1344,
    1361,
    1363, 5546, 7624, 9432,
  ]

@Test(arguments: mixedSeeds)
func mixedRecoverySessions(seed: UInt64) throws {
  var simulation = Simulation(seed: seed, spaces: true, rules: true, takesOver: true)
  do { try simulation.run(steps: 100) } catch {
    Issue.record("Seed \(seed): \(error)\n\(simulation.log.joined(separator: "\n"))")
  }
}

/// The same where the pointer drags windows by their title bars.
@Test(arguments: 0..<(isStress ? 1500 : 60) as Range<UInt64>)
func mixedSessionsWithRealDragsKeepEveryInvariant(seed: UInt64) throws {
  var simulation = Simulation(
    seed: seed, spaces: seed % 2 == 1, rules: true, takesOver: seed % 3 == 0, holdsTitles: true,
    choices: .current)
  do { try simulation.run(steps: 100) } catch {
    Issue.record("Seed \(seed): \(error)\n\(simulation.log.joined(separator: "\n"))")
  }
}

/// The same with kinds of windows that float by default, and the user tiles and floats them again.
@Test(arguments: 0..<(isStress ? 3000 : 60) as Range<UInt64>)
func longRandomSessionsWithWindowKindsKeepEveryInvariant(seed: UInt64) throws {
  var simulation = Simulation(
    seed: seed, spaces: seed % 2 == 1, rules: true, kinds: true, takesOver: seed % 3 == 0)
  do { try simulation.run(steps: 100) } catch {
    Issue.record("Seed \(seed): \(error)\n\(simulation.log.joined(separator: "\n"))")
  }
}

/// The same where native writes and saves are interrupted at any point, see `Interruption`. In 11402 and
/// 55600 a float is moved by a late write and by its app while the user drags another window.
@Test(arguments: (isStress ? Array(0..<3000) : []) + [11402, 55600] as [UInt64])
func interruptedRandomSessionsKeepEveryInvariant(seed: UInt64) throws {
  try runInterrupted(seed: seed, choices: .recorded)
}

/// The same with the Main layout too. The last ones found B28 to B32, B39 and B46.
@Test(
  arguments: (isStress ? Array(0..<3000) : [])
    + [
      4880, 5288, 6181, 10249, 13552, 15827, 19857, 9280, 13394, 34484, 29405, 30675, 35359, 36237,
      40171, 43802, 49559, 68117,
    ] as [UInt64])
func interruptedRandomSessionsWithMainKeepEveryInvariant(seed: UInt64) throws {
  try runInterrupted(seed: seed, choices: .withMain)
}

/// The same with the Stacked layout too, and often.
@Test(onlyInStress, arguments: 0..<3000 as Range<UInt64>)
func interruptedRandomSessionsWithStacksKeepEveryInvariant(seed: UInt64) throws {
  try runInterrupted(seed: seed, choices: .withStacked)
}

/// The same with the Fullscreen layout too, and often. In 22518 a tab follows a window whose restore
/// was interrupted while a write could still arrive. In 26325 and 66576 a window stands where a write
/// was to put one that closed, and nothing tells whether it is the next tab of that.
@Test(arguments: Array(0..<(isStress ? 3000 : 60)) + [22518, 26325, 66576] as [UInt64])
func interruptedRandomSessionsWithFullscreenKeepEveryInvariant(seed: UInt64) throws {
  try runInterrupted(seed: seed, choices: .current)
}

private func runInterrupted(seed: UInt64, choices: Choices) throws {
  var simulation = Simulation(
    seed: seed, spaces: seed % 2 == 1, rules: seed % 5 == 0, takesOver: seed % 3 == 0,
    interrupted: true, choices: choices)
  simulation.world.label = "seed \(seed)"
  do { try simulation.run(steps: 80) } catch {
    Issue.record("Seed \(seed): \(error)\n\(simulation.log.joined(separator: "\n"))")
  }
}

/// All of these with the Main layout too.
@Test(arguments: 0..<300 as Range<UInt64>)
func longRandomSessionsWithMainKeepEveryInvariant(seed: UInt64) throws {
  try runLong(seed: seed, choices: .withMain)
}

/// All of these with the Stacked layout too, and often.
@Test(onlyInStress, arguments: 0..<300 as Range<UInt64>)
func longRandomSessionsWithStacksKeepEveryInvariant(seed: UInt64) throws {
  try runLong(seed: seed, choices: .withStacked)
}

/// All of these with the Fullscreen layout too, and often.
@Test(onlyInStress, arguments: 0..<300 as Range<UInt64>)
func longRandomSessionsWithFullscreenKeepEveryInvariant(seed: UInt64) throws {
  try runLong(seed: seed, choices: .current)
}

private func runLong(seed: UInt64, choices: Choices) throws {
  var simulation = Simulation(
    seed: seed, spaces: seed % 4 > 1, rules: seed % 3 == 0, takesOver: seed % 5 < 2,
    choices: choices)
  do { try simulation.run(steps: 80) } catch {
    Issue.record("Seed \(seed): \(error)\n\(simulation.log.joined(separator: "\n"))")
  }
}

@Test(arguments: UInt64(0)..<64)
func delayedGridWritesRestoreAcrossSessions(seed: UInt64) throws {
  var dice = Dice(state: seed)
  let world = World()
  let process = app(1)
  let step = CGFloat(dice.roll(7...21))
  let home = CGRect(x: 45, y: 60, width: step * 20, height: step * 15)
  world.open(1, in: process, at: home) { $0.grid = CGSize(width: step, height: step) }
  world.apps[process]?.queuesMoves = true
  if seed.isMultiple(of: 2) {
    try world.pass()
    world.gap += CGFloat(dice.roll(20...35))
  }
  world.apps[process]?.stuck = [1]
  try world.pass()
  let target = try #require(world.record[process].first?.pendingTarget)
  world.apps[process]?.stuck = []
  if !seed.isMultiple(of: 3) {
    try world.stop()
    #expect(!world.record.isEmpty)
  }
  let answer = try #require(world.window(1)).answer(to: target)
  world.apps[process]?.windows[1]?.frame = answer
  try world.stop()
  #expect(world.frame(1) == home && world.record.isEmpty)
}
