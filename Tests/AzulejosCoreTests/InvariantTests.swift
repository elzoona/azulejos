import CoreGraphics
import Foundation
import Testing

@testable import AzulejosCore

// Every short story about an interruption, a command or a window that looks like another one. `Truth`
// judges each step, so these only have to tell the stories and look at how they end. See
// "Invariants" in docs/architecture.md.

private let one = app(1)
private let two = app(2)
private let isStress = ProcessInfo.processInfo.environment["AZULEJOS_STRESS"] == "1"

/// All sequences of up to so many events.
private func sequences<Event>(of events: [Event], upTo length: Int) -> [[Event]] {
  var all: [[Event]] = [[]]
  var latest = all
  for _ in 0..<length {
    latest = latest.flatMap { start in events.map { start + [$0] } }
    all += latest
  }
  return all
}

// MARK: Interruptions

/// What is under way when something goes wrong.
enum Work: String, CaseIterable, Sendable { case tile, reflow, command, release, stop }

/// How it goes on.
enum Aftermath: String, CaseIterable, Sendable {
  case stop, goOn, startAgain
  /// The app quits or dies with the windows in their tiles, and the next session takes over.
  case leave
}

/// Four kinds of windows, by how they come back: as they were, one point short because they fill
/// their display, on a character grid, and with a part below the usable area.
///
/// Or two that ignore small changes, like Firefox, and whose tiles are nearly as tall as they were.
private func interruptible(
  inOrder: Bool, layout: TileLayout, ignoresSmallChanges: Bool = false
) -> World {
  let world = World()
  world.layout = layout
  defer {
    // Accessibility never promises that a write which timed out is gone.
    for process in world.all {
      world.apps[process]?.queuesMoves = true
      world.apps[process]?.answersInOrder = inOrder
    }
    world.frontmost = one
    world.apps[one]?.focused = 11
  }
  if ignoresSmallChanges {
    world.open(11, in: one, at: CGRect(x: 10, y: 2, width: 1100, height: 790)) {
      $0.ignoresLessThan = 10
    }
    world.open(21, in: two, at: CGRect(x: 1210, y: 2, width: 900, height: 890)) {
      $0.ignoresLessThan = 10
    }
    return world
  }
  world.clipsResizes = true
  world.open(11, in: one, at: CGRect(x: 30, y: 40, width: 400, height: 300))
  world.open(12, in: one, at: CGRect(x: 60, y: 0, width: 500, height: 800))
  world.open(21, in: two, at: CGRect(x: 90, y: 50, width: 405, height: 304)) {
    $0.grid = CGSize(width: 9, height: 19)
  }
  world.open(22, in: two, at: CGRect(x: 1300, y: 500, width: 450, height: 600))
  return world
}

extension World {
  /// Go on as the host does. A pass that lost its lease is repeated. After any other error, or if
  /// this process died, the session starts again from its files.
  fileprivate func survive(_ body: () throws -> Void) throws {
    var ended = false
    do { try body() } catch is Superseded {} catch { ended = true }
    interruptions = [:]
    if crashed || ended { try relaunch() }
    lease = PassLease()
  }

  fileprivate func carryOut(_ work: Work) throws {
    switch work {
    case .tile: try pass()
    case .reflow:
      gap = 20
      try pass()
    case .command: try pass(commands: [.sendNext])
    case .release: try pass([two], released: [one])
    case .stop: try stop()
    }
  }

  /// Everything still outstanding arrives, and then every window can go home.
  fileprivate func expectHome() throws {
    interruptions = [:]
    try stop()
    deliver()
    try stop()
    let lost = Set(truth.lost.map(\.window))
    #expect(
      Set(record.sessions.flatMap { $0.originals.map(\.id) }).isSubset(of: lost),
      "An entry is left: \(label)")
    for (process, app) in apps {
      for (id, window) in app.windows {
        // `judge` makes a frame that is one point short the home once the entry goes. While a write can
        // still arrive the entry stays, although macOS gives no more height back.
        let isPending = record[process].contains { $0.id == id }
        #expect(
          window.frame == window.home || isPending && isHome(window.frame, window.home),
          "Window \(id) is not back: \(label)")
        // Not a point more is lost each time.
        if let home = truth.shortened[Key(process: process, window: id)] {
          #expect(home.height - window.frame.height <= 1, "Window \(id): \(label)")
        }
      }
    }
  }
}

/// Interrupt one kind of work at every native write and every save, in every way that is possible
/// there. What was only delayed arrives at every later point too. Stops early if `until` says so.
private func interruptEverywhere(
  _ work: Work, _ aftermath: Aftermath, inOrder: Bool, layout: TileLayout = .dwindle,
  ignoresSmallChanges: Bool = false,
  until isFound: (World) -> Bool = { _ in false }
) throws {
  func start() throws -> World {
    let world = interruptible(
      inOrder: inOrder, layout: layout, ignoresSmallChanges: ignoresSmallChanges)
    if work != .tile { try world.settle() }
    return world
  }
  /// Returns whether `until` was met.
  func tell(_ interruptions: [Int: Interruption], late delay: Int = 0) throws -> Bool {
    let world = try start()
    world.label =
      "\(work) \(aftermath), \(interruptions.mapValues(\.rawValue)), late by \(delay), in order \(inOrder)"
    world.interruptions = interruptions
    // An app that answers in order misses so many calls. The other kind answers them.
    world.busyFor = delay == 1 ? .max : delay
    world.deliverAt =
      inOrder ? nil : delay > 1 ? interruptions.keys.max().map { $0 + delay - 1 } : nil
    try world.survive { try world.carryOut(work) }
    if delay == 1 { world.deliver() }
    // A session does not go on after Stop. It can only start again.
    switch work == .stop && aftermath == .goOn ? .startAgain : aftermath {
    case .stop: break
    case .goOn: for _ in 0..<2 { try world.survive { try world.pass() } }
    case .startAgain, .leave:
      try world.relaunch(restores: aftermath != .leave)
      try world.survive { try world.pass() }
    }
    try world.expectHome()
    return isFound(world)
  }
  let whole = try start()
  let first = whole.point + 1
  try whole.carryOut(work)
  #expect(whole.point >= first, "Nothing happens that could be interrupted")

  for point in first...whole.point {
    let isSave = whole.savePoints.contains(point)
    for interruption in isSave ? Interruption.ofSaves : Interruption.allCases {
      // After a crash the session starts again anyway, so one aftermath is enough.
      if interruption.isCrash, !isStress, aftermath != .goOn { continue }
      let isLate = [.queued, .crashQueued].contains(interruption)
      // An app that answers in order gets to it at the next call, once the work has ended, or after so
      // many calls. The other kind at the end, once the work has ended, or at a point on the way.
      for delay in 0...(isLate ? isStress ? 40 : 2 : 0) {
        if try tell([point: interruption], late: delay) { return }
      }
    }
    // One that fails is undone, and then the writes of that can go wrong.
    guard !isSave, isStress || aftermath == .goOn else { continue }
    for next in point + 1...point + (isStress ? 12 : 4) {
      for interruption in isStress ? Interruption.allCases : [.queued, .revoked] {
        if try tell([point: .refused, next: interruption]) { return }
      }
    }
  }
}

@Test(arguments: Work.allCases, [true, false])
func everyInterruptionIsRecoverable(_ work: Work, inOrder: Bool) throws {
  for aftermath in isStress
    ? Aftermath.allCases : inOrder ? [.goOn, .leave] : [.goOn, .stop, .leave]
  {
    try interruptEverywhere(work, aftermath, inOrder: inOrder)
  }
}

/// In a stack every window changes when one comes or goes.
@Test(arguments: Work.allCases, [true, false])
func everyInterruptionOfAStackIsRecoverable(_ work: Work, inOrder: Bool) throws {
  try interruptEverywhere(work, .goOn, inOrder: inOrder, layout: .stacked)
}

/// On the way to its size such a window gets one that is clearly smaller, also when it is restored.
@Test(arguments: Work.allCases, [true, false])
func everyInterruptionOfADetourIsRecoverable(_ work: Work, inOrder: Bool) throws {
  for aftermath in [Aftermath.goOn, .stop, .leave] {
    try interruptEverywhere(work, aftermath, inOrder: inOrder, ignoresSmallChanges: true)
  }
}

// MARK: Commands

/// What can happen between a shortcut and the pass that carries it out.
private enum Meanwhile: String, CaseIterable {
  case pass, discarded, cutShort, hang, answer, hide, minimize, close, click, tab, wait
  /// The display shows another desktop.
  case leave
}

/// How things were when the user pressed the shortcut.
private enum Before: String, CaseIterable {
  case known, silent, newAndSilent
  /// It follows one that has already waited for four seconds, and that leads to another window.
  case led
  /// The focus moved to it, and the only pass that saw that was discarded before the app hung.
  case justFocused
}

/// To the next window of the app, if that has one.
private func moveFocus(_ world: World, _ process: ProcessIdentity, from window: UInt32) {
  let app = world.apps[process]
  world.apps[process]?.focused = app?.order.first { id in
    id != window && app?.windows[id]?.exclusion == nil
  }
}

/// Two windows of the app in front, one of another app, and one on the second display.
private func pressing(
  _ command: Command, _ before: Before, _ events: [Meanwhile]
) throws -> World {
  let world = World()
  world.displays = [
    Display(
      id: 1, area: CGRect(x: 0, y: 0, width: 1200, height: 800), space: 10, desktops: [10, 11]),
    Display(
      id: 2, area: CGRect(x: 1200, y: 0, width: 1000, height: 900), space: 20, desktops: [20]),
  ]
  world.layout = .columns
  for (id, process, x) in [(11, one, 30), (12, one, 60), (21, two, 90), (22, two, 1300)]
    as [(UInt32, ProcessIdentity, CGFloat)]
  {
    world.open(id, in: process, at: CGRect(x: x, y: 40, width: 300, height: 200))
  }
  world.frontmost = one
  world.apps[one]?.focused = 11
  world.apps[two]?.focused = 21
  try world.settle()
  var process = one
  var window: UInt32 = 11
  if before == .newAndSilent {
    (process, window) = (app(3), 31)
    world.open(window, in: process, at: CGRect(x: 120, y: 40, width: 300, height: 200))
    world.frontmost = process
    world.apps[process]?.focused = window
  }
  if before == .led {
    // The window to the right is of an app that does not answer.
    world.apps[one]?.focused = 12
    world.now += .seconds(2)
    try world.pass()
    (process, window) = (two, 21)
  }
  if before == .justFocused {
    world.now += .seconds(2)
    try world.pass()
    window = 12
    world.apps[one]?.focused = window
    #expect(throws: Superseded.self) { try world.pass(isDiscarded: true) }
  }
  if before != .known { world.apps[process]?.hangs = true }
  world.label = "\(command.word), \(before), \(events)"
  if before == .led {
    world.press(.focus(.right))
    try world.pass()
    world.now += .seconds(4)
  }
  world.press(command)
  for event in events {
    switch event {
    case .pass: try world.pass()
    case .discarded: #expect(throws: Superseded.self) { try world.pass(isDiscarded: true) }
    case .cutShort:
      // Before it reads anything.
      world.lease.revoke()
      #expect(throws: Superseded.self) { try world.pass() }
      world.lease = PassLease()
    case .hang: world.apps[process]?.hangs = true
    case .answer: world.apps[process]?.hangs = false
    // The keyboard goes to what is left, in the same app or in another one.
    case .hide:
      world.apps[process]?.hidden = true
      world.frontmost = world.all.first { $0 != process && world.apps[$0]?.focused != nil }
    case .minimize:
      world.apps[process]?.windows[window]?.exclusion = .minimized
      moveFocus(world, process, from: window)
    case .close:
      world.close(window, in: process)
      moveFocus(world, process, from: window)
    case .click:
      world.frontmost = two
      world.apps[two]?.focused = 22
    case .leave: world.show(11, 20)
    case .tab:
      guard let old = world.apps[process]?.windows[window] else { continue }
      world.open(window + 60, in: process, at: old.frame, home: old.home)
      world.close(window, in: process)
      window += 60
      world.apps[process]?.focused = window
    case .wait: world.now += CommandQueue.patience
    }
  }
  world.apps[process]?.hangs = false
  for _ in 0..<2 { try world.pass() }
  return world
}

private let pressed: [Command] = [
  .sendNext, .float, .larger, .move(.right), .focus(.right), .focusNext, .fullscreen,
  .layout(.rows), .widerGap,
]

@Test(arguments: pressed)
func aCommandKeepsItsSubjectWhateverHappensMeanwhile(_ command: Command) throws {
  // One that moves a window and one that marks it go through longer stories.
  let length = isStress ? 3 : [.sendNext, .float].contains(command) ? 2 : 1
  for before in Before.allCases {
    for events in sequences(of: Meanwhile.allCases, upTo: length) {
      let world = try pressing(command, before, events)
      #expect(world.queue.entries.isEmpty, "\(world.label)")
    }
  }
}

// MARK: Windows that look alike

/// What can happen around a window that waits in its tile on another Space.
enum Neighbor: String, CaseIterable, Sendable {
  /// Another window at the same frame: on the Space that is shown, minimized there, on one that is
  /// not shown, or beside it.
  case open, openMinimized, openElsewhere, openBeside
  case unminimize, move
  /// The one that waits closes, or another tab of it comes to the front.
  case close, tab
  case show, restart, discarded
}

/// Tell a story, with a pass after every change or only at its end.
private func changing(
  _ changes: [Neighbor], passes: Bool, isAlone: Bool = false, layout: TileLayout = .dwindle
) throws -> World {
  let world = World()
  world.layout = layout
  let home = CGRect(x: 20, y: 60, width: 400, height: 300)
  world.displays = [
    Display(
      id: 1, area: CGRect(x: 0, y: 0, width: 1200, height: 800), space: 11, desktops: [10, 11, 12])
  ]
  world.open(12, in: one, at: home)
  // Without gaps a tile that is alone looks like a window that the user zoomed.
  world.gap = isAlone ? 0 : 8
  if !isAlone { world.open(21, in: two, at: home.offsetBy(dx: 280, dy: 0)) }
  try world.settle()
  world.show(10)
  world.open(11, in: one, at: home.offsetBy(dx: 80, dy: 0))
  try world.settle()
  world.label = "\(changes), passes \(passes), alone \(isAlone)"

  var (front, next) = (UInt32(12), UInt32(90))
  var added: [UInt32] = []
  func change(_ id: UInt32, _ edit: (inout World.Window) -> Void) {
    guard var window = world.apps[one]?.windows[id] else { return }
    edit(&window)
    world.apps[one]?.windows[id] = window
  }
  for event in changes {
    let old = world.apps[one]?.windows[front]
    switch event {
    case .open, .openMinimized, .openElsewhere, .openBeside:
      guard let old else { continue }
      world.open(next, in: one, at: old.frame) {
        $0.space =
          switch event {
          case .openBeside: old.space
          case .openElsewhere: 12
          default: world.displays[0].space
          }
        $0.exclusion = event == .openMinimized ? .minimized : nil
        $0.onScreen = event != .openMinimized
      }
      added.append(next)
      next += 1
    case .unminimize: for id in added { change(id) { ($0.exclusion, $0.onScreen) = (nil, true) } }
    case .move:
      for id in added where world.window(id).map(world.isShown) == true {
        change(id) { window in
          window.frame = window.frame.offsetBy(dx: 40, dy: 30)
          // Until it has an original this is where the user has it.
          if !world.record[one].contains(where: { $0.id == id }) { window.home = window.frame }
        }
      }
    case .close: world.close(front, in: one)
    case .tab:
      guard let old else { continue }
      world.open(next, in: one, at: old.frame, home: old.home) { $0.space = old.space }
      world.close(front, in: one)
      (front, next) = (next, next + 1)
    case .show: world.show(world.displays[0].space == 10 ? 11 : 10)
    case .restart: try world.restart()
    case .discarded: #expect(throws: Superseded.self) { try world.pass(isDiscarded: true) }
    }
    if passes { try world.pass() }
  }
  for id in added { change(id) { ($0.exclusion, $0.onScreen) = (nil, true) } }
  for space in [10, 11, 12] as [UInt64] {
    try world.stop()
    world.show(space)
  }
  try world.stop()
  return world
}

@Test(arguments: Neighbor.allCases, [true, false])
func aWindowKeepsItsOriginalWhateverStandsBesideIt(_ first: Neighbor, _ passes: Bool) throws {
  for isAlone in [true, false] {
    for rest in sequences(of: Neighbor.allCases, upTo: isStress ? 3 : passes && !isAlone ? 2 : 1) {
      _ = try changing([first] + rest, passes: passes, isAlone: isAlone)
    }
  }
}

/// In a stack all windows have the same size and are close to each other.
@Test(arguments: Neighbor.allCases, [true, false])
func aStackedWindowKeepsItsOriginalToo(_ first: Neighbor, _ passes: Bool) throws {
  for rest in sequences(of: Neighbor.allCases, upTo: isStress ? 2 : 1) {
    _ = try changing([first] + rest, passes: passes, layout: .stacked)
  }
}

// MARK: Known bugs

extension KnownBug {
  /// Go through the stories until this bug shows up.
  fileprivate func isFound() throws -> Bool {
    var isFound = false
    func look(_ world: World) -> Bool {
      isFound = isFound || world.truth.bugs.contains(self)
      return isFound
    }
    switch self {
    case .unmarkedReturn:
      for aftermath in [.goOn, .stop] as [Aftermath] {
        for work in Work.allCases where !isFound {
          try interruptEverywhere(work, aftermath, inOrder: false, until: look)
        }
      }
    }
    return isFound
  }
}

/// Fails with "Known issue was not recorded" once a bug is fixed. Remove its `KnownBug` then, and
/// every exception that the compiler names after that.
@Test(arguments: KnownBug.allCases)
func everyKnownBugIsStillThere(_ bug: KnownBug) throws {
  let isFound = try bug.isFound()
  withKnownIssue("\(bug.rawValue)") { #expect(!isFound) }
}

/// A command that names its window does not follow the focus, whatever happens before it is carried out.
@Test(arguments: [true, false])
func aNamedWindowFloatsWhateverHasFocus(isDiscarded: Bool) throws {
  let world = World()
  let process = app(1)
  world.open(11, in: process, at: CGRect(x: 40, y: 60, width: 400, height: 300))
  world.open(12, in: process, at: CGRect(x: 90, y: 90, width: 500, height: 400))
  world.frontmost = process
  world.apps[process]?.focused = 11
  try world.settle()
  let slot = try #require(world.engine.tracker.slots.first { $0.binding?.id == 12 }?.id)
  world.press(.floatWindow(slot: slot, process: process, window: 12, floats: true))
  if isDiscarded {
    #expect(throws: Superseded.self) { try world.pass(isDiscarded: true) }
    world.apps[process]?.focused = 12
  }
  try world.settle()
  #expect(Set(world.engine.arrangement.floats.keys) == [slot])
  #expect(world.raised.isEmpty)
}

/// The window that had focus when a row was clicked can go before the command is repeated.
@Test func aNamedWindowFloatsAlsoIfTheOneWithFocusIsGone() throws {
  let world = World()
  let (one, two) = (app(1), app(2))
  world.open(11, in: one, at: CGRect(x: 40, y: 60, width: 400, height: 300))
  world.open(21, in: two, at: CGRect(x: 90, y: 90, width: 500, height: 400))
  world.frontmost = one
  world.apps[one]?.focused = 11
  try world.settle()
  let slot = try #require(world.engine.tracker.slots.first { $0.binding?.id == 21 }?.id)
  world.press(.floatWindow(slot: slot, process: two, window: 21, floats: true))
  world.apps[two]?.hangs = true
  #expect(throws: Superseded.self) { try world.pass(isDiscarded: true) }
  world.apps[two]?.hangs = false
  world.close(11, in: one)
  try world.settle()
  #expect(Set(world.engine.arrangement.floats.keys) == [slot])
}

/// What happens between a shortcut and a reload, and between that and the pass after it.
private enum Around: String, CaseIterable { case nothing, pass, discarded, hang, wait }

/// Other settings take the place of all that waits to change the earlier ones, however long the apps
/// are silent. The commands for windows keep theirs.
@Test(arguments: [.float, .sendNext, .larger, .focusNext] as [Command])
func aReloadReplacesEverySettingThatWaitsAndNoOtherCommand(_ command: Command) throws {
  let new = LayoutSettings(layout: .rows, gap: 20)
  for before in Around.allCases {
    for after in Around.allCases {
      let world = interruptible(inOrder: true, layout: .dwindle)
      world.clipsResizes = false
      try world.settle()
      world.label = "\(command.word), \(before), \(after)"
      func happen(_ event: Around) throws {
        switch event {
        case .nothing: break
        case .pass: try world.pass()
        case .discarded: #expect(throws: Superseded.self) { try world.pass(isDiscarded: true) }
        case .hang:
          world.apps[one]?.hangs = true
          try world.pass()
        case .wait: world.now += CommandQueue.patience
        }
      }
      for command in [.nextLayout, .gap(3), command, .widerGap, .layout(.main)] as [Command] {
        world.press(command)
      }
      try happen(before)
      world.reload(new, floating: ["test.app2"])
      try happen(after)
      // The rules and the layout do not wait for the app that is silent.
      try world.pass()
      #expect(world.settings == new, "\(world.label)")
      let floats = Set(world.engine.arrangement.floats.keys)
      let ruled = world.engine.tracker.slots.filter { $0.process == two }.map(\.id)
      #expect(floats.isSuperset(of: ruled), "\(world.label)")
      world.apps[one]?.hangs = false
      try world.settle()
      #expect(world.settings == new && world.queue.entries.isEmpty, "\(world.label)")
      try world.expectHome()
    }
  }
}
