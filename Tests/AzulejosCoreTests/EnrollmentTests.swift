import AppKit
import CoreGraphics
import SwiftUI
import Testing

@testable import Azulejos
@testable import AzulejosCore

private let mailApp = AppEntry(process: app(1), name: "Mail", bundle: "test.Mail")
private let notesApp = AppEntry(process: app(2), name: "Notes", bundle: "test.notes")
/// A bare executable.
private let toolApp = AppEntry(process: app(3), name: "Tool", bundle: nil)

/// A manager for the apps of a `World`, driven through its normal consent path.
@MainActor
private final class Session {
  let world = World()
  let keys = FakeKeys()
  let time = ManualTime()
  let sources = FakeSources()
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var running = [mailApp, notesApp, toolApp]
  var frontmost: ProcessIdentity? = mailApp.process
  var activated: [ProcessIdentity] = []
  var displays: [Display]
  var locked = false
  var held = false
  var pointer = CGPoint(x: 600, y: 400)
  var interrupted = false
  var transition: Spaces.Transition?
  /// Whether macOS says which windows are in front of others.
  var knowsStack = true
  /// The next pass is discarded, because a Space slides when it returns.
  var discardsNext = false
  /// What the outline was told to show, in order.
  var landings: [CGRect?] = []

  init() throws {
    displays = world.displays
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    world.file = FileJournal(directory: folder)
    for (process, first) in [(1, 11), (2, 21), (3, 31)] as [(Int, UInt32)] {
      for index in 0..<2 as Range<UInt32> {
        let x = CGFloat(first + index) * 20
        world.open(
          first + index, in: app(process), at: CGRect(x: x, y: 50, width: 400, height: 300))
      }
    }
    world.apps[mailApp.process]?.focused = 11
    world.allowed = [mailApp.process, notesApp.process, toolApp.process]
  }
  deinit { try? FileManager.default.removeItem(at: folder) }

  private var current: Manager?
  var manager: Manager {
    if current == nil { current = makeManager() }
    return current!
  }

  /// Quit, and open the app again.
  func relaunch() {
    current = nil
  }

  private func makeManager() -> Manager {
    Manager(
      folder: folder, shortcuts: keys, keyboard: FakeKeyboard(), secureInput: { false },
      snapshot: { [world] in try world.connect($0).evidence },
      connect: { [world] process, _ in try world.connect(process) },
      running: { [unowned self] in running }, frontmost: { [unowned self] in frontmost },
      activate: { [unowned self] in activated.append($0) },
      screens: { [unowned self] in displays }, time: time, sources: sources,
      held: { [unowned self] in held }, pointer: { [unowned self] in pointer },
      windows: { [unowned self, world] in
        !knowsStack
          ? []
          : world.all.flatMap { process in
            world.apps[process]!.windows.map { WindowSample(id: $0.key, frame: $0.value.frame) }
          }
      }, showLanding: { [unowned self] in landings.append($0) },
      locked: { [unowned self] in locked },
      transition: { [unowned self] _ in slides() ? .slide : transition },
      presence: { [unowned self] process in
        running.contains { $0.process == process } ? .running : .exited
      })
  }

  /// The loop asks before and after a pass. In between the pass has read something.
  private var readsBefore: Int?
  private func slides() -> Bool {
    guard discardsNext else { return false }
    guard let before = readsBefore, world.reads.count > before else {
      readsBefore = world.reads.count
      return false
    }
    (discardsNext, readsBefore) = (false, nil)
    return true
  }

  func start() async throws {
    if !manager.hasPreview { await manager.preview()?.value }
    manager.confirmed = true
    try #require(manager.canStart)
    manager.startAutomatic()
    try #require(manager.automatic)
    _ = await time.idle()
  }

  /// Let every pass run that is due in this time.
  func advance(_ duration: Duration) async {
    let end = time.now + duration
    while true {
      let due = await time.idle()
      // Cancelling the stream ends idle without delivering a deadline.
      guard !Task.isCancelled else { return }
      guard due <= end else { break }
      time.advance(by: due - time.now)
    }
    time.advance(by: end - time.now)
  }

  func idle() async { await waitWhile { manager.busy } }
  func stop() async {
    keys.action?(.stop)
    await idle()
  }
  func frames(_ app: AppEntry) -> [CGRect] {
    world.apps[app.process]!.windows.sorted { $0.key < $1.key }.map(\.value.frame)
  }
  func homes(_ app: AppEntry) -> [CGRect] {
    world.apps[app.process]!.windows.sorted { $0.key < $1.key }.map(\.value.home)
  }
  var plan: Set<UInt32> { Set(manager.plan.map(\.window.id)) }
}

@MainActor
@Test(hostTestLimit)
func cancellingAdvanceLeavesTheClockAtTheLastDeliveredTime() async throws {
  let session = try Session()
  session.time.advance(by: .seconds(2))
  let advancing = Task { await session.advance(.seconds(10)) }
  await waitWhile { !session.time.isWaiting }
  advancing.cancel()
  await advancing.value
  #expect(session.time.now == .seconds(2))
  #expect(!session.time.isWaiting)
}

// MARK: Before the start

@MainActor
@Test(hostTestLimit)
func thePreviewShowsTheExactSetAndExcludedAppsAreNeverRead() async throws {
  let session = try Session()
  let manager = session.manager
  manager.includeAll(false)
  await manager.preview()?.value
  #expect(session.world.reads.isEmpty)
  #expect(manager.apps == [mailApp, notesApp, toolApp])
  #expect(manager.apps.allSatisfy { manager.windowCount($0.process) == nil })
  manager.confirmed = true
  #expect(!manager.canStart, "Nothing is included")

  // `World` fails on a read or write of any other app from here on.
  session.world.allowed = [mailApp.process]
  manager.include(mailApp, true)
  await session.idle()
  #expect(manager.windowCount(mailApp.process) == 2)
  #expect(session.plan == [11, 12])
  #expect(!manager.confirmed, "A change needs another confirmation")
  #expect(!manager.canStart)
  try await session.start()
  await session.advance(.seconds(30))
  #expect(Set(session.world.reads) == [mailApp.process])
  #expect(session.sources.watched == [mailApp.process])
  #expect(session.frames(notesApp) == session.homes(notesApp))
  #expect(session.frames(mailApp) != session.homes(mailApp))
  await session.stop()
  #expect(session.frames(mailApp) == session.homes(mailApp))
  #expect(session.world.record.isEmpty)
}

@MainActor
@Test(hostTestLimit)
func excludingInThePreviewNeedsNoOtherReadAndResetsTheConfirmation() async throws {
  let session = try Session()
  let manager = session.manager
  await manager.preview()?.value
  #expect(session.plan == [11, 12, 21, 22, 31, 32])
  let reads = session.world.reads.count
  manager.confirmed = true
  manager.include(notesApp, false)
  #expect(!manager.confirmed)
  #expect(!manager.busy)
  #expect(session.plan == [11, 12, 31, 32])
  #expect(session.world.reads.count == reads)
  #expect(session.world.writes.isEmpty)
}

@MainActor
@Test(hostTestLimit)
func anAppThatStartsAfterThePreviewNeedsAnotherConfirmation() async throws {
  let session = try Session()
  let manager = session.manager
  session.running = [mailApp]
  await manager.preview()?.value
  manager.confirmed = true
  session.running = [mailApp, notesApp]
  manager.startAutomatic()
  #expect(!manager.automatic)
  #expect(session.keys.action == nil)
  await session.idle()
  #expect(!manager.canStart)
  #expect(session.world.writes.isEmpty)
  #expect(session.plan == [11, 12, 21, 22])
  try await session.start()
  await session.stop()
}

@MainActor
@Test(hostTestLimit)
func anUnreadableAppIsShownAndDoesNotStopTheOthers() async throws {
  let session = try Session()
  session.world.apps[notesApp.process]?.hangs = true
  let manager = session.manager
  await manager.preview()?.value
  #expect(manager.unreadable == [notesApp.process])
  #expect(manager.windowCount(notesApp.process) == nil)
  #expect(manager.message.contains("1 app(s) could not be read"))
  try await session.start()
  #expect(session.plan == [11, 12, 31, 32])
  #expect(manager.message.contains("1 not responding"))
  session.world.apps[notesApp.process]?.hangs = false
  await session.advance(.seconds(2))
  #expect(session.plan.count == 6)
  #expect(manager.unreadable.isEmpty)
  await session.stop()
}

// MARK: While it runs

@MainActor
@Test(hostTestLimit)
func excludingARunningAppRestoresItAndSavesTheChoice() async throws {
  let session = try Session()
  let manager = session.manager
  try await session.start()
  #expect(session.frames(notesApp) != session.homes(notesApp))
  manager.include(notesApp, false)
  await session.advance(.seconds(1))
  #expect(session.frames(notesApp) == session.homes(notesApp))
  #expect(session.world.record.sessions.map(\.process) == [mailApp.process, toolApp.process])
  #expect(manager.automatic)
  #expect(manager.activity.transcript.contains("Notes is no longer tiled"))
  #expect(session.sources.watched == [mailApp.process, toolApp.process])
  let saved = try SettingsFile(directory: session.folder).load()
  #expect(saved?.choice.excluded == ["test.notes"])

  session.world.allowed.remove(notesApp.process)
  for event in [ObservationEvent.changed, .app(notesApp.process), .apps] {
    session.sources.receive?(event)
    await session.advance(.seconds(10))
  }
  session.world.allowed.insert(notesApp.process)
  manager.include(notesApp, true)
  await session.advance(.seconds(1))
  #expect(session.plan.count == 6)
  await session.stop()
  #expect(session.frames(notesApp) == session.homes(notesApp))
}

@MainActor
@Test(hostTestLimit)
func anAppSetToFloatLeavesTheLayoutAndTheChoiceIsSaved() async throws {
  let session = try Session()
  await session.manager.preview()?.value
  let reads = session.world.reads.count
  #expect(session.manager.message == "6 window(s) would be moved as shown.")
  #expect(session.manager.canFloat(notesApp))
  #expect(!session.manager.canFloat(toolApp), "It could not be known again")
  session.manager.float(notesApp, true)
  #expect(session.manager.floats(notesApp) && !session.manager.floats(mailApp))
  #expect(session.plan == [11, 12, 31, 32])
  #expect(session.manager.message == "4 window(s) would be moved as shown. 2 would float.")
  #expect(session.world.reads.count == reads, "Nothing has to be read again")
  try await session.start()
  await session.advance(.seconds(1))
  #expect(session.frames(notesApp) == session.homes(notesApp))
  #expect(session.world.record.sessions.map(\.process) == [mailApp.process, toolApp.process])

  session.manager.float(notesApp, false)
  await session.advance(.seconds(1))
  #expect(session.plan.count == 6)
  session.manager.float(notesApp, true)
  await session.advance(.seconds(1))
  #expect(session.plan == [11, 12, 31, 32])
  await session.stop()
  #expect(session.frames(notesApp) == session.homes(notesApp))

  session.relaunch()
  #expect(!session.manager.blocked)
  #expect(session.manager.floats(notesApp))
  await session.manager.preview()?.value
  #expect(session.plan == [11, 12, 31, 32])
}

@MainActor
@Test(hostTestLimit, arguments: [true, false])
func anAppOpenedLaterFollowsTheSetting(isIncluded: Bool) async throws {
  let session = try Session()
  let manager = session.manager
  session.running = [mailApp]
  await manager.preview()?.value
  manager.includeNewApps(isIncluded)
  #expect(manager.isIncluded(mailApp), "Apps in the list keep their state")
  try await session.start()
  session.world.allowed = isIncluded ? [mailApp.process, notesApp.process] : [mailApp.process]
  session.running = [mailApp, notesApp]
  session.sources.receive?(.apps)
  await session.advance(.seconds(1))
  #expect(session.plan == (isIncluded ? [11, 12, 21, 22] : [11, 12]))

  // It quits and starts again.
  let again = AppEntry(process: app(2, launch: 2), name: "Notes", bundle: "test.notes")
  session.world.apps[again.process] = session.world.apps.removeValue(forKey: notesApp.process)
  if isIncluded { session.world.allowed = [mailApp.process, again.process] }
  for (id, window) in session.world.apps[again.process]!.windows {
    session.world.apps[again.process]?.windows[id]?.frame = window.home
  }
  session.running = [mailApp, again]
  session.sources.receive?(.apps)
  await session.advance(.seconds(1))
  #expect(session.plan == (isIncluded ? [11, 12, 21, 22] : [11, 12]))
  #expect(session.world.record[notesApp.process].isEmpty)
  await session.stop()
  #expect(session.frames(again) == session.homes(again))
  #expect(session.world.record.isEmpty)
}

@MainActor
@Test(hostTestLimit)
func anAppWithoutABundleIsExcludedOnlyUntilItExits() async throws {
  let session = try Session()
  let manager = session.manager
  await manager.preview()?.value
  manager.include(toolApp, false)
  #expect(!manager.isIncluded(toolApp))
  let saved = try SettingsFile(directory: session.folder).load()
  #expect(saved?.choice == AppChoice())
  let again = AppEntry(process: app(3, launch: 2), name: "Tool", bundle: nil)
  session.running = [mailApp, notesApp, again]
  manager.refreshApps()
  #expect(manager.isIncluded(again))
}

/// Focus shortcuts lead back to a tile. The others have no window to act on.
@MainActor
@Test(hostTestLimit)
func shortcutsNeverReachAnIgnoredAppInFront() async throws {
  let session = try Session()
  session.manager.setRule(.ignore, for: "test.notes")
  // `World` fails on any read or write of the ignored app.
  session.world.allowed = [mailApp.process, toolApp.process]
  try await session.start()
  await session.advance(.seconds(3))
  session.frontmost = notesApp.process
  session.world.frontmost = notesApp.process
  session.world.apps[notesApp.process]?.focused = 21
  session.sources.receive?(.apps)
  await session.advance(.seconds(3))
  let plan = session.manager.plan
  let writes = session.world.writes.count
  let commands: [Command] = [
    .move(.left), .move(.right), .sendNext, .sendPrevious, .larger, .smaller, .float,
  ]
  for command in commands {
    session.keys.action?(command)
    await session.advance(.seconds(1))
    #expect(session.manager.plan == plan && session.world.writes.count == writes)
  }
  #expect(session.frames(notesApp) == session.homes(notesApp))
  #expect(session.world.raised.isEmpty)
  session.keys.action?(.focusNext)
  await session.advance(.seconds(1))
  #expect(session.world.raised.count == 1 && session.world.raised != [21])
  #expect(session.frames(notesApp) == session.homes(notesApp))
  await session.stop()
}

/// The note from R1 in T3.
@MainActor
@Test(hostTestLimit)
func aFocusCommandSurvivesADiscardedPass() async throws {
  let session = try Session()
  try await session.start()
  await session.advance(.seconds(3))
  let next = session.manager.plan[1].window.id
  // The display changes without an event while the pass runs, before anything is raised.
  session.keys.action?(.focusNext)
  session.sources.receive?(.displays)
  _ = await session.time.idle()
  #expect(session.world.raised.isEmpty)
  await session.advance(.seconds(1))
  #expect(session.activated.count == 1)
  #expect(session.world.apps.values.contains { $0.focused == next })
  await session.stop()
}

/// The tree of a discarded pass is gone, so the command is carried out again, and only once.
@MainActor
@Test(hostTestLimit)
func aTileCommandIsCarriedOutOnceAfterADiscardedPass() async throws {
  let session = try Session()
  try await session.start()
  await session.advance(.seconds(3))
  let before = session.manager.plan.first { $0.window.id == 11 }?.target
  session.world.beforeMove = { [unowned session, world = session.world] _, _ in
    world.beforeMove = nil
    DispatchQueue.main.sync {
      MainActor.assumeIsolated { session.sources.receive?(.displays) }
    }
  }
  session.keys.action?(.sendNext)
  await session.advance(.seconds(3))
  let tile = try #require(session.manager.plan.first { $0.window.id == 11 })
  #expect(tile.display == 2, "A second time would bring it back")
  #expect(tile.target != before)
  #expect(session.world.frame(11) == tile.target)
  await session.stop()
  #expect(session.frames(mailApp) == session.homes(mailApp))
}

/// A click on our own window makes this app the frontmost one.
@MainActor
@Test(hostTestLimit)
func buttonsActOnTheWindowThatHadFocusBefore() async throws {
  let session = try Session()
  try await session.start()
  await session.advance(.seconds(3))
  session.frontmost = ProcessIdentity(pid: getpid(), launchedAt: 1)
  session.manager.perform(.float)
  await session.advance(.seconds(1))
  #expect(session.plan == [12, 21, 22, 31, 32])
  #expect(session.manager.session.arrangement.floats.count == 1)
  session.frontmost = app(9)
  session.manager.perform(.float)
  await session.advance(.seconds(1))
  #expect(session.manager.session.arrangement.floats.count == 1)
  #expect(
    session.manager.activity.entries.contains { $0.line.contains("no managed window has focus") })
  await session.stop()
}

@MainActor
@Test(hostTestLimit)
func aDragIsReadOnceTheButtonIsReleased() async throws {
  let session = try Session()
  try await session.start()
  await session.advance(.seconds(3))
  let start = try #require(session.world.frame(11))
  session.held = true
  for step in 1...20 {
    session.world.apps[mailApp.process]?.windows[11]?.frame.size.width =
      start.width - CGFloat(step) * 5
    session.sources.receive?(.app(mailApp.process))
    session.time.advance(by: ms(20))
  }
  #expect(session.manager.plan.first { $0.window.id == 11 }?.target == start)
  session.held = false
  await session.advance(.seconds(1))
  #expect(session.world.frame(11)?.width == start.width - 100)
  #expect(session.manager.plan.allSatisfy { session.world.frame($0.window.id) == $0.target })
  // The same change without the button is undone.
  session.world.apps[mailApp.process]?.windows[11]?.frame.size.width = start.width + 40
  session.sources.receive?(.app(mailApp.process))
  await session.advance(.seconds(2))
  #expect(session.world.frame(11)?.width == start.width - 100)
  await session.stop()
}

@MainActor
@Test(hostTestLimit, arguments: [ObservationEvent.locked, .sleep, .displays])
func anInterruptionBetweenTheWritesOfTwoAppsKeepsBothRecoverable(
  _ event: ObservationEvent
) async throws {
  let session = try Session()
  await session.manager.preview()?.value
  session.world.beforeMove = { [unowned session, world = session.world] _, id in
    guard id == 22 else { return }
    world.beforeMove = nil
    DispatchQueue.main.sync {
      MainActor.assumeIsolated {
        session.sources.receive?(event)
        session.interrupted = true
      }
    }
  }
  session.manager.confirmed = true
  session.manager.startAutomatic()
  await waitWhile { !session.interrupted }
  try Task.checkCancellation()
  if event == .sleep { session.sources.receive?(.wake) }
  if event == .locked { session.sources.receive?(.unlocked) }
  _ = await session.time.idle()
  #expect(session.frames(toolApp) == session.homes(toolApp), "The pass did not go on")
  await session.advance(.seconds(3))
  #expect(session.plan.count == 6)
  #expect(session.manager.plan.allSatisfy { session.world.frame($0.window.id) == $0.target })
  await session.stop()
  for app in [mailApp, notesApp, toolApp] {
    #expect(session.frames(app) == session.homes(app))
  }
  #expect(session.world.record.isEmpty)
}

// MARK: Choice, identity and settings

@Test func appChoicesNameBundlesInAnyCase() {
  var choice = AppChoice(included: ["a.b", "Both"], excluded: ["C.D", "both"], floating: [])
  #expect(choice["A.B"] && !choice["c.d"] && choice["other"])
  #expect(!choice["both"], "An app in both lists is ignored")
  choice.newApps = false
  #expect(choice["a.b"] && !choice["other"])
  choice["C.D"] = true
  #expect(choice.included == ["a.b", "c.d"])
  #expect(choice.excluded == ["both"])
  #expect(!choice.floats("a.b"))
  choice.float("A.B", true)
  #expect(choice.floats("a.b") && choice.floating == ["a.b"])
  choice.float("a.B", false)
  #expect(choice.floating.isEmpty)
}

@MainActor
@Test func thisAppIsNeverManaged() {
  func manageable(_ bundle: String?, regular: Bool = true) -> Bool {
    Desktop.isManageable(bundle: bundle, regular: regular, own: "test.Own")
  }
  #expect(!manageable("test.own"))
  #expect(manageable("test.other"))
  #expect(manageable(nil))
  #expect(!manageable("test.other", regular: false))
  #expect(!Desktop.apps().contains { $0.process.pid == getpid() })
}

@Test func aDisplayKeepsItsIdentityWhenItReturnsWithAnotherID() {
  var identities = DisplayIdentities()
  #expect(identities.stable([(1, "A"), (5, "B")]) == [1, 5])
  #expect(identities.stable([(1, "A")]) == [1])
  #expect(identities.stable([(1, "A"), (9, "B")]) == [1, 5])
  // Another display now has the old ID, or no UUID can be read.
  #expect(identities.stable([(5, "C"), (9, "B")]) == [6, 5])
  #expect(identities.stable([(5, nil), (1, "A")]) == [7, 1])
  #expect(identities.stable([(3, "D"), (4, "D")]).count == 2)
}

@Test(arguments: [
  (
    #"{"version":1,"layout":"rows","gap":12}"#,
    SavedSettings(LayoutSettings(layout: .rows, gap: 12))
  ),
  (
    #"{"version":1,"layout":"columns","gap":0}"#,
    SavedSettings(LayoutSettings(layout: .columns, gap: 0))
  ),
  (
    #"{"version":1,"layout":"dwindle","gap":8,"newApps":false,"included":["a"],"excluded":["B"]}"#,
    SavedSettings(choice: AppChoice(newApps: false, included: ["a"], excluded: ["b"]))
  ),
  (
    #"{"version":1,"layout":"dwindle","gap":8,"floating":["A.b"]}"#,
    SavedSettings(choice: AppChoice(floating: ["a.b"]))
  ),
])
func settingsOfEarlierPreviewsStillLoad(_ text: String, _ expected: SavedSettings) throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  let file = SettingsFile(directory: folder)
  try Data(text.utf8).write(to: folder.appendingPathComponent("settings.json"))
  #expect(try file.load() == expected)
  try file.save(expected)
  #expect(try file.load() == expected)
}

@MainActor
@Test(hostTestLimit)
func theLastPointerWithTheButtonDownDecidesASnap() async throws {
  let session = try Session()
  try await session.start()
  await session.advance(.seconds(3))
  let area = session.displays[0].area
  session.held = true
  session.world.apps[mailApp.process]?.windows[11]?.frame.origin.x += 80
  session.pointer = CGPoint(x: area.maxX - 1, y: area.midY)
  session.sources.receive?(.app(mailApp.process))
  await session.advance(ms(300))
  session.held = false
  session.pointer = CGPoint(x: area.midX, y: area.midY)
  await session.advance(.seconds(1))
  let frame = try #require(session.world.frame(11))
  #expect(frame.minX >= area.midX && frame.height > area.height * 0.9)
  await session.stop()
}

@MainActor
@Test(hostTestLimit)
func theOutlineFollowsADragAndShowsWhatTheReleaseDoes() async throws {
  let session = try Session()
  try await session.start()
  await session.advance(.seconds(3))
  let area = session.displays[0].area
  let tile = try #require(session.world.frame(11))
  session.held = true
  // A click alone shows nothing.
  session.sources.receive?(.app(mailApp.process))
  session.time.advance(by: ms(100))
  #expect(session.landings.isEmpty)
  session.world.apps[mailApp.process]?.windows[11]?.frame.origin.x += 30
  session.time.advance(by: ms(20))
  #expect(session.landings == [tile])
  // Only the pointer moves, so no event arrives. The window is still in the way of the menu bar.
  session.pointer = CGPoint(x: area.maxX - 1, y: area.midY)
  let reads = session.world.reads.count
  session.time.advance(by: .seconds(3))
  #expect(session.landings.count == 2, "The same place is shown once")
  #expect(session.world.reads.count == reads, "No app is asked during a drag")
  let landing = try #require(session.landings.last ?? nil)
  session.held = false
  session.time.advance(by: ms(20))
  #expect(session.landings == [tile, landing, nil])
  await session.advance(.seconds(1))
  #expect(session.world.frame(11) == landing)
  #expect(session.landings.count == 3)
  await session.stop()
}

/// Reported on 2026-12-26 with Firefox. No window changes while a tab is dragged, so nothing but the
/// drag itself tells that the button is down. The app can take a while to show the new window.
@MainActor
@Test(hostTestLimit, arguments: [100, 1500])
func aTabThatIsDraggedOutBetweenTwoPollsStaysWhereItIsDropped(opensAfter: Int) async throws {
  let session = try Session()
  try await session.start()
  for app in session.running { session.sources.receive?(.notifications(app.process, true)) }
  await session.advance(.seconds(5))
  // Right after a poll. The next one is far off.
  let reads = session.world.reads.count
  while session.world.reads.count == reads { await session.advance(ms(50)) }
  await session.advance(ms(300))
  let before = session.world.reads.count
  session.held = true
  session.sources.receive?(.drag)
  await session.advance(ms(500))
  session.pointer = CGPoint(x: 1450, y: 70)
  await session.advance(ms(100))
  session.held = false
  #expect(session.world.reads.count == before, "No poll helped to see the button")
  await session.advance(ms(opensAfter))
  session.world.open(
    13, in: mailApp.process, at: CGRect(x: 1300, y: 60, width: 400, height: 300))
  session.world.apps[mailApp.process]?.focused = 13
  session.sources.receive?(.app(mailApp.process))
  await session.advance(.seconds(3))
  #expect(session.manager.plan.first { $0.window.id == 13 }?.display == 2)
  await session.stop()
}

@MainActor
@Test(hostTestLimit)
func theOutlineIsGoneInMissionControlAndAfterAStop() async throws {
  let session = try Session()
  try await session.start()
  await session.advance(.seconds(3))
  session.held = true
  session.world.apps[mailApp.process]?.windows[11]?.frame.origin.x += 30
  session.sources.receive?(.app(mailApp.process))
  session.time.advance(by: ms(20))
  session.transition = .overview
  session.time.advance(by: ms(20))
  #expect(session.landings.count == 2 && session.landings.last == .some(nil))
  session.transition = nil
  session.time.advance(by: ms(20))
  #expect(session.landings.count == 3 && session.landings.last != .some(nil))
  await session.stop()
  #expect(session.landings.count == 4 && session.landings.last == .some(nil))
  session.time.advance(by: .seconds(1))
  #expect(session.landings.count == 4)
}

// MARK: Commands that have to wait

@MainActor
@Test(hostTestLimit, arguments: [false, true])
func aCommandGivenInMissionControlIsCarriedOutOnlySoonAfter(isSoon: Bool) async throws {
  let session = try Session()
  let manager = session.manager
  try await session.start()
  await session.advance(.seconds(3))
  let gap = manager.gap
  session.transition = .overview
  session.keys.action?(.float)
  session.keys.action?(.widerGap)
  await session.advance(isSoon ? .seconds(1) : .seconds(6))
  #expect(manager.tracker.slots.count == session.plan.count)
  session.transition = nil
  await session.advance(.seconds(2))
  #expect(session.plan.contains(11) == !isSoon)
  #expect(manager.gap == gap + 2, "The gap is a setting")
  #expect(session.frames(mailApp) != session.homes(mailApp))
  #expect(manager.activity.transcript.contains("Gave up on") == !isSoon)
  await session.stop()
}

/// The app in front was just launched and does not answer. By the time it does the user is in another one.
@MainActor
@Test(hostTestLimit)
func aWaitingCommandDoesNotFollowTheUserToAnotherApp() async throws {
  let session = try Session()
  let manager = session.manager
  session.knowsStack = false
  session.running = [mailApp, notesApp]
  try await session.start()
  await session.advance(.seconds(3))
  session.running = [mailApp, notesApp, toolApp]
  session.world.apps[toolApp.process]?.hangs = true
  session.world.apps[toolApp.process]?.focused = 31
  session.frontmost = toolApp.process
  session.keys.action?(.float)
  await session.advance(ms(50))
  session.world.apps[notesApp.process]?.focused = 21
  session.frontmost = notesApp.process
  session.world.apps[toolApp.process]?.hangs = false
  await session.advance(.seconds(2))
  #expect(session.plan == [11, 12, 21, 22, 31, 32], "Nothing floats")
  #expect(manager.activity.transcript.contains("its window is no longer available"))
  await session.stop()
}

/// The user minimizes the window before the discarded pass is repeated.
@MainActor
@Test(hostTestLimit)
func aCommandWhoseWindowIsGoneTurnsToNoOther() async throws {
  let session = try Session()
  let manager = session.manager
  try await session.start()
  await session.advance(.seconds(3))
  session.discardsNext = true
  session.keys.action?(.float)
  session.keys.action?(.sendNext)
  await session.advance(ms(300))
  #expect(!session.discardsNext && session.plan.contains(11), "The first pass does not count")
  session.world.apps[mailApp.process]?.windows[11]?.exclusion = .minimized
  session.world.apps[mailApp.process]?.focused = 12
  await session.advance(.seconds(2))
  #expect(session.plan == [12, 21, 22, 31, 32])
  #expect(manager.plan.allSatisfy { $0.display == 1 })
  #expect(manager.activity.transcript.contains("its window is no longer available"))
  await session.stop()
}

@MainActor
@Test(hostTestLimit)
func aCommandToASilentAppIsAboutTheFocusThatADiscardedPassSaw() async throws {
  let session = try Session()
  try await session.start()
  await session.advance(.seconds(3))
  session.discardsNext = true
  session.world.apps[mailApp.process]?.focused = 12
  session.sources.receive?(.app(mailApp.process))
  await session.advance(ms(300))
  #expect(!session.discardsNext)
  session.world.apps[mailApp.process]?.hangs = true
  session.keys.action?(.float)
  await session.advance(.seconds(2))
  #expect(session.plan == [11, 21, 22, 31, 32])
  await session.stop()
}

/// Its age would not count, because the clock of the loop stops during sleep.
@MainActor
@Test(hostTestLimit)
func sleepDropsWindowCommandsAndKeepsSettings() async throws {
  let session = try Session()
  let manager = session.manager
  try await session.start()
  await session.advance(.seconds(3))
  let gap = manager.gap
  session.held = true
  session.keys.action?(.float)
  session.keys.action?(.widerGap)
  session.sources.receive?(.sleep)
  session.held = false
  session.sources.receive?(.wake)
  await session.advance(.seconds(2))
  #expect(session.plan.contains(11))
  #expect(manager.gap == gap + 2)
  await session.stop()
}

@MainActor
@Test func theOutlineTakesNoClicksOrFocus() {
  let panel = LandingOutline().panel
  #expect(panel.ignoresMouseEvents && !panel.canBecomeKey && !panel.canBecomeMain)
  #expect(!panel.hidesOnDeactivate && !panel.canHide)
  #expect(panel.level > .normal && !panel.isOpaque)
}

@MainActor
@Test(hostTestLimit)
func aShortcutSavesTheLayoutOfTheDisplayWithFocus() async throws {
  let session = try Session()
  let (left, right) = (session.displays[0], session.displays[1])
  try await session.start()
  await session.advance(.seconds(3))
  let manager = session.manager
  session.keys.action?(.nextLayout)
  #expect(manager.ownLayout(of: left) == nil, "Only a pass knows which display that is")
  // A choice in the window shows at once, also while the shortcut waits.
  manager.perform(.displayLayout(right.key, .rows))
  #expect(manager.ownLayout(of: right) == .rows)
  await session.advance(.seconds(1))
  #expect(manager.ownLayout(of: left) == .columns && manager.ownLayout(of: right) == .rows)
  #expect(manager.layout == .dwindle)
  let saved = try #require(try SettingsFile(directory: session.folder).load())
  #expect(saved.arranged.layouts == [left.key: .columns, right.key: .rows])
  // Of two for the same display the later one counts.
  session.keys.action?(.nextLayout)
  manager.perform(.displayLayout(left.key, nil))
  await session.advance(.seconds(1))
  #expect(manager.ownLayout(of: left) == nil)
  await session.stop()
  #expect(manager.connected == session.displays)
}

/// The pass under way knows nothing of it, and its result must not turn the control back.
@MainActor
@Test(hostTestLimit)
func aChoiceMadeDuringAPassStaysVisible() async throws {
  let session = try Session()
  try await session.start()
  await session.advance(.seconds(3))
  session.sources.receive?(.app(mailApp.process))
  session.time.advance(by: .seconds(1))
  #expect(!session.time.armed, "A pass is running")
  session.manager.gap = 20
  await waitWhile {
    #expect(session.manager.gap == 20)
    return !session.time.armed
  }
  try Task.checkCancellation()
  await session.advance(.seconds(1))
  #expect(session.manager.gap == 20)
  await session.stop()
}

@MainActor
@Test func theDiagramNamesDisplaysAndAppsOnly() async throws {
  let session = try Session()
  await session.manager.preview()?.value
  let tiles = session.manager.tiles
  #expect(tiles.map(\.app).sorted() == ["Mail", "Mail", "Notes", "Notes", "Tool", "Tool"])
  #expect(tiles.map(\.frame) == session.manager.session.plan.map(\.target))
  let diagram = Diagram(
    displays: [Display(id: 1, area: .zero), Display(id: 2, area: .zero)], names: [1: "Built-in"],
    tiles: [.init(display: 1, frame: .zero, app: "Mail")])
  #expect(diagram.summary == "Built-in: Mail. Display: no windows")
}

// MARK: Places

extension Session {
  fileprivate var file: URL { folder.appendingPathComponent("places.json") }
  fileprivate var changed: Date? {
    try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
  }
}

@MainActor
@Test(hostTestLimit, arguments: [true, false])
func placesAreSavedOnChangesAndUsedByTheNextStart(_ relaunches: Bool) async throws {
  let session = try Session()
  session.manager.includeAll(true)
  try await session.start()
  await session.advance(.seconds(2))
  session.keys.action?(.larger)
  session.keys.action?(.sendNext)
  await session.advance(.seconds(2))
  let frames = [mailApp, notesApp, toolApp].map(session.frames)
  let saved = try PlacesFile(directory: session.folder).load()
  #expect(saved == session.manager.session.places)
  #expect(saved.windows.map(\.app) == ["test.mail", "test.mail", "test.notes", "test.notes"])
  let before = session.changed
  await session.advance(.seconds(30))
  #expect(session.changed == before, "Nothing changed, so nothing is written")

  await session.stop()
  #expect(session.changed == before)
  #expect(session.frames(mailApp) == session.homes(mailApp))
  if relaunches { session.relaunch() }
  #expect(!session.manager.blocked)
  await session.manager.preview()?.value
  // The preview shows where the windows will go.
  let plan = session.manager.plan.map(\.target)
  try await session.start()
  await session.advance(.seconds(2))
  #expect(session.manager.plan.map(\.target) == plan)
  #expect([mailApp, notesApp].map(session.frames) == Array(frames[..<2]))
  await session.stop()
}

@MainActor
@Test(hostTestLimit)
func aRelaunchedAppGetsItsPlaceBackInTheHost() async throws {
  let session = try Session()
  try await session.start()
  await session.advance(.seconds(2))
  let frames = session.frames(notesApp)
  session.running = [mailApp, toolApp]
  session.world.apps[notesApp.process] = nil
  session.sources.receive?(.apps)
  await session.advance(.seconds(5))
  #expect(session.plan == [11, 12, 31, 32])

  let again = AppEntry(process: app(2, launch: 2), name: "Notes", bundle: "Test.Notes")
  for (id, frame) in zip([41, 42] as [UInt32], frames) {
    session.world.open(id, in: again.process, at: frame)
  }
  session.world.allowed.insert(again.process)
  session.running = [mailApp, again, toolApp]
  session.sources.receive?(.apps)
  await session.advance(.seconds(5))
  #expect(session.plan == [11, 12, 31, 32, 41, 42])
  #expect(session.frames(again) == frames)
  await session.stop()
}

@MainActor
@Test(
  hostTestLimit,
  arguments: ["bad", #"{"version":2,"displays":[],"windows":[]}"#, #"{"version":1}"#])
func unusablePlacesStayUntouchedAndStopNothing(_ text: String) async throws {
  let session = try Session()
  try Data(text.utf8).write(to: session.file)
  #expect(!session.manager.blocked)
  #expect(session.manager.activity.latestError?.contains("places.json") == true)
  try await session.start()
  await session.advance(.seconds(2))
  #expect(session.plan.count == 6)
  await session.stop()
  #expect(session.manager.pending.isEmpty)
  #expect(try String(contentsOf: session.file, encoding: .utf8) == text)
}

@MainActor
@Test(hostTestLimit)
func placesThatCannotBeSavedAreReportedOnceAndTilingGoesOn() async throws {
  let session = try Session()
  _ = session.manager
  // Nothing can replace a folder that is not empty.
  try FileManager.default.createDirectory(
    at: session.file.appendingPathComponent("full"), withIntermediateDirectories: true)
  try await session.start()
  for _ in 0..<3 {
    session.keys.action?(.larger)
    await session.advance(.seconds(2))
  }
  #expect(session.manager.automatic)
  #expect(session.plan.count == 6)
  let errors = session.manager.activity.entries.filter { $0.line.contains("Save places") }
  #expect(errors.count == 1)
  await session.stop()
  #expect(session.manager.pending.isEmpty)
}

@MainActor
@Test(hostTestLimit)
func menuListsManagedWindows() async throws {
  let session = try Session()
  let manager = session.manager
  try await session.start()
  #expect(
    manager.menuWindows.map(\.label).sorted() == [
      "Mail 1", "Mail 2", "Notes 1", "Notes 2", "Tool 1", "Tool 2",
    ])
  let first = try #require(manager.session.plan.first)
  let title = String(repeating: "a", count: 45)
  manager.menuTitles.replace(for: first.process, with: [first.window.id: title])
  #expect(
    manager.menuWindows.first { $0.id == first.slot }?.label == String(title.prefix(35)) + "…")
  manager.menuTitles.replace(for: first.process, with: [first.window.id: "  /  "])
  #expect(manager.menuWindows.first { $0.id == first.slot }?.label.contains("/") == false)
  #expect(MenuTitles.short("  ") == nil)
  #expect(MenuTitles.short("  A\nB  ") == "A B")
  for tile in manager.session.plan {
    #expect(manager.menuWindows.contains { $0.id == tile.slot && $0.display == tile.display })
  }
  manager.perform(.float)
  await session.advance(.seconds(1))
  #expect(manager.session.arrangement.floats.count == 1)
  #expect(manager.menuWindows.count == 6)
  await session.stop()
  #expect(manager.pending.isEmpty)
  #expect(session.frames(mailApp) == session.homes(mailApp))
  #expect(manager.menuWindows.isEmpty)
}

@MainActor
@Test(hostTestLimit)
func menuFocusRaisesOnlyTheSelectedBindingIncludingFloats() async throws {
  let session = try Session()
  let manager = session.manager
  await manager.preview()?.value
  let preview = try #require(manager.menuWindows.first { $0.window == 21 })
  manager.focus(preview)
  await session.idle()
  #expect(session.world.raised == [21])
  #expect(session.activated == [notesApp.process])
  #expect(session.world.writes.isEmpty)
  session.world.apps[notesApp.process]?.hidden = true
  manager.focus(preview)
  await session.idle()
  #expect(session.world.raised == [21])
  session.world.apps[notesApp.process]?.hidden = false
  session.running[1] = AppEntry(process: app(2, launch: 2), name: "Notes", bundle: notesApp.bundle)
  manager.focus(preview)
  await session.idle()
  #expect(session.world.raised == [21])
  session.running[1] = notesApp
  await manager.preview()?.value
  manager.focus(preview)
  await session.idle()
  #expect(session.world.raised == [21])

  try await session.start()
  let tile = try #require(manager.menuWindows.first { $0.window == 12 })
  manager.focus(tile)
  await session.advance(.milliseconds(100))
  #expect(session.world.raised.last == 12)
  manager.perform(.float)
  await session.advance(.milliseconds(100))
  try #require(manager.session.arrangement.floats[tile.id] != nil)
  let floating = try #require(manager.menuWindows.first { $0.id == tile.id })
  let other = try #require(manager.menuWindows.first { $0.window == 22 })
  manager.focus(other)
  await session.advance(.milliseconds(100))
  #expect(session.world.raised.last == 22)
  manager.focus(floating)
  await session.advance(.milliseconds(100))
  #expect(session.world.raised.last == 12)
  #expect(session.activated.last == mailApp.process)

  let before = session.world.raised
  let previous = try #require(session.world.window(22))
  session.world.close(22, in: notesApp.process)
  session.world.open(23, in: notesApp.process, at: previous.frame, home: previous.home)
  session.world.apps[notesApp.process]?.focused = 23
  manager.focus(other)
  await session.advance(.seconds(1))
  #expect(session.world.raised == before)
  #expect(manager.menuWindows.contains { $0.id == other.id && $0.window == 23 })
  manager.focus(other)
  await session.advance(.seconds(1))
  #expect(session.world.raised == before)
  await session.stop()
}

@MainActor
@Test(hostTestLimit)
func menuChecksOnlyTheFrontAppsObservedWindowIncludingFloats() async throws {
  let session = try Session()
  let manager = session.manager
  func checked() -> [UInt32] { manager.menuWindows.filter(\.isFocused).map(\.window) }
  session.world.apps[notesApp.process]?.focused = 21
  await manager.preview()?.value
  #expect(checked() == [11])
  session.frontmost = notesApp.process
  await manager.refreshMenuFocus()?.value
  #expect(checked() == [21])
  session.world.apps[notesApp.process]?.focused = 22
  session.frontmost = ProcessIdentity(pid: getpid(), launchedAt: 1)
  await manager.refreshMenuFocus(ownsKeyWindow: false)?.value
  #expect(checked() == [22])
  await manager.refreshMenuFocus(ownsKeyWindow: true)?.value
  #expect(checked().isEmpty)
  session.frontmost = app(42)
  await manager.refreshMenuFocus()?.value
  #expect(checked().isEmpty)
  session.frontmost = notesApp.process
  session.world.apps[notesApp.process]?.focused = nil
  await manager.refreshMenuFocus()?.value
  #expect(checked().isEmpty)
  session.frontmost = mailApp.process
  try await session.start()
  manager.perform(.float)
  await session.advance(.seconds(1))
  let row = try #require(manager.menuWindows.first { $0.window == 11 })
  #expect(manager.session.arrangement.floats[row.id] != nil)
  #expect(checked() == [11])
  session.world.apps[mailApp.process]?.focused = 12
  session.sources.receive?(.app(mailApp.process))
  await session.advance(.seconds(1))
  #expect(checked() == [12])
  await session.stop()
  #expect(checked().isEmpty)
}

@MainActor @Test(hostTestLimit) func ignoringAnAppStopsItsMovesInTheCurrentPass() async throws {
  let session = try Session()
  await session.manager.preview()?.value
  session.world.beforeMove = { [unowned session, world = session.world] _, id in
    guard id == 12 else { return }
    world.beforeMove = nil
    DispatchQueue.main.sync {
      MainActor.assumeIsolated {
        session.manager.setRule(.ignore, for: "test.notes")
        session.interrupted = true
      }
    }
  }
  session.manager.confirmed = true
  session.manager.startAutomatic()
  _ = await session.time.idle()
  #expect(session.interrupted)
  #expect(session.frames(notesApp) == session.homes(notesApp))
  await session.stop()
}

/// The menu as the app builds it. It is never shown.
@MainActor
private final class HostedMenu {
  let session: Session
  let status: StatusMenu
  init(_ session: Session) {
    self.session = session
    // A menu sends its actions through this, and a test process has none until something asks for it.
    _ = NSApplication.shared
    status = StatusMenu(session.manager, isShown: false)
  }
  func open() {
    status.menuNeedsUpdate(status.menu)
    status.menuWillOpen(status.menu)
  }
  func close() { status.menuDidClose(status.menu) }
  /// The rows follow in a later turn.
  func draw() async throws { try await Task.sleep(for: .milliseconds(50)) }
  /// What the items say, with those of a submenu behind its title.
  func titles(_ path: String...) throws -> [String] {
    var menu = status.menu
    for title in path { menu = try #require(menu.item(withTitle: title)?.submenu) }
    return menu.items.map(\.title)
  }
  func click(_ path: String...) throws {
    var menu = status.menu
    for title in path.dropLast() { menu = try #require(menu.item(withTitle: title)?.submenu) }
    let index = try #require(menu.items.firstIndex { $0.title.hasPrefix(path.last!) })
    try #require(menu.items[index].isEnabled)
    menu.performActionForItem(at: index)
  }
  var rows: [WindowRow] { status.menu.items.compactMap { $0.view as? WindowRow } }
  func row(_ label: String) throws -> WindowRow {
    try #require(rows.first { $0.enclosingMenuItem?.title == label })
  }
  var checked: [String] { rows.filter(\.isFocused).compactMap { $0.enclosingMenuItem?.title } }
}

/// Each pass announces changes of the manager. Items that move or a submenu that is replaced would
/// close what the user has open.
@MainActor
@Test(hostTestLimit)
func theItemsOfAnOpenMenuStayWhileWindowsChange() async throws {
  let session = try Session()
  let manager = session.manager
  try await session.start()
  let hosted = HostedMenu(session)
  hosted.open()
  let items = hosted.status.menu.items
  let commands = try #require(hosted.status.menu.item(withTitle: "Window Commands")?.submenu)
  let gone = try hosted.row("Notes 2")
  #expect(hosted.checked == ["Mail 1"])

  // A window opens, another one closes and the focus goes to another app.
  session.world.open(
    13, in: mailApp.process, at: CGRect(x: 40, y: 60, width: 400, height: 300))
  session.world.close(22, in: notesApp.process)
  session.frontmost = notesApp.process
  session.world.apps[notesApp.process]?.focused = 21
  await session.advance(.seconds(3))
  await manager.refreshMenuFocus()?.value
  try await hosted.draw()
  #expect(hosted.status.menu.items == items && hosted.rows.count == 6)
  #expect(hosted.status.menu.item(withTitle: "Window Commands")?.submenu === commands)
  #expect(hosted.checked == ["Notes 1"], "The checkmark follows")
  #expect(Set(manager.menuWindows.map(\.window)) == [11, 12, 13, 21, 31, 32])

  // A click acts on what is there now.
  let raised = session.world.raised
  _ = gone.accessibilityPerformPress()
  await session.advance(.seconds(1))
  #expect(session.world.raised == raised)

  hosted.close()
  hosted.open()
  #expect(hosted.rows.count == 6 && hosted.rows.allSatisfy { $0 !== gone })
  hosted.close()
  await session.stop()
}

@MainActor
@Test(hostTestLimit)
func theItemsOfTheMenuDoWhatTheySay() async throws {
  let session = try Session()
  let manager = session.manager
  try await session.start()
  let hosted = HostedMenu(session)
  hosted.open()
  let screens = LayoutChoices(manager).screens
  #expect(try hosted.titles("Window Commands") == ["Focus", "Move Window", "Size"])
  #expect(try hosted.titles("Layout") == screens.map(\.name) + ["", "Default layout"])

  try hosted.click("Layout", "Default layout", "Rows")
  #expect(manager.layout == .rows)
  try hosted.click("Window Commands", "Move Window", Command.float.name)
  await session.advance(.seconds(1))
  hosted.close()
  hosted.open()
  #expect(try hosted.row("Mail 1").isFloating && hosted.rows.filter(\.isFloating).count == 1)
  #expect(
    hosted.status.menu.item(withTitle: "Layout")?.submenu?.item(withTitle: "Default layout")?
      .submenu?.item(withTitle: "Rows")?.state == .on)

  // The menu can still say what was true when it opened.
  session.world.close(12, in: mailApp.process)
  await session.advance(.seconds(2))
  try hosted.click("Stop Tiling")
  try hosted.click("Stop Tiling")
  await session.idle()
  #expect(!manager.automatic && !manager.wantsTiling && manager.pending.isEmpty)
  #expect(session.frames(notesApp) == session.homes(notesApp))
  hosted.close()
  hosted.open()
  let titles = try hosted.titles()
  #expect(titles.contains("Start Tiling") && !titles.contains("Window Commands"))
  hosted.close()
}

/// The button is at the end of the row. The rest of it raises the window.
@MainActor
@Test(hostTestLimit)
func aRowFloatsItsWindowWithTheButtonOrSpace() async throws {
  var (focused, floated) = (0, [Bool]())
  func make(_ hasButton: Bool) -> (WindowRow, NSWindow) {
    let row = WindowRow(
      label: "Notes", icon: NSImage(), focus: { focused += 1 },
      float: hasButton ? { floated.append($0) } : nil)
    let window = NSWindow(
      contentRect: CGRect(x: -9000, y: -9000, width: 300, height: 24), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.contentView = row
    row.layoutSubtreeIfNeeded()
    return (row, window)
  }
  func release(_ row: WindowRow, _ x: CGFloat) throws {
    row.mouseUp(
      with: try #require(
        NSEvent.mouseEvent(
          with: .leftMouseUp, location: CGPoint(x: x, y: 12), modifierFlags: [], timestamp: 0,
          windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 0)))
  }
  func type(_ row: WindowRow, _ key: String) throws {
    row.keyDown(
      with: try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
          context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false,
          keyCode: 0)))
  }
  let (row, window) = make(true)
  try release(row, 280)
  #expect(floated == [true] && focused == 0)
  row.isFloating = true
  try type(row, " ")
  #expect(floated == [true, false] && focused == 0)
  #expect(row.accessibilityLabel() == "Notes, floating")
  try release(row, 60)
  try type(row, "\r")
  try release(row, 400)
  #expect(focused == 2 && floated.count == 2, "Outside the row nothing happens")

  let (plain, other) = make(false)
  try release(plain, 280)
  #expect(focused == 3 && floated.count == 2)
  withExtendedLifetime((window, other)) {}
}

@MainActor
@Test(hostTestLimit)
func theFloatButtonIsAboutTheAppFromThenOn() async throws {
  let session = try Session()
  // Not kept in a variable, because it holds the lock until it is gone.
  var manager: Manager { session.manager }
  try await session.start()
  func row(_ window: UInt32) throws -> MenuWindow {
    try #require(manager.menuWindows.first { $0.window == window })
  }
  func floating() -> Set<UInt32> { Set(manager.menuWindows.filter(\.isFloating).map(\.window)) }
  func listed() -> [String] { manager.exceptions(installed: { _ in nil }).map(\.bundle) }
  let raised = session.world.raised
  let old = try row(22)
  manager.float(old, true)
  await session.advance(.seconds(1))
  #expect(floating() == [21, 22] && manager.floats(notesApp))
  #expect(listed().map { $0.lowercased() } == ["test.notes"])
  // A row that is out of date says what the user wants, so it changes nothing.
  manager.float(old, true)
  await session.advance(.seconds(1))
  #expect(floating() == [21, 22])
  #expect(
    session.world.raised == raised && manager.menuWindows.first(where: \.isFocused)?.window == 11)

  // A new window of the app floats too, and so do all of them after the next launch.
  session.world.open(
    23, in: notesApp.process, at: CGRect(x: 300, y: 90, width: 400, height: 300))
  await session.advance(.seconds(3))
  #expect(floating() == [21, 22, 23])
  await session.stop()
  session.relaunch()
  #expect(manager.floats(notesApp))
  try await session.start()
  let floats = manager.menuWindows.filter(\.isFloating)
  #expect(Set(floats.map(\.window)) == [21, 22, 23])

  manager.float(try #require(floats.first), false)
  await session.advance(.seconds(1))
  #expect(manager.menuWindows.allSatisfy { !$0.isFloating } && !manager.floats(notesApp))
  #expect(manager.exceptions(installed: { _ in nil }).isEmpty)
  await session.stop()
  manager.float(floats[0], true)
  #expect(!manager.floats(notesApp), "Nothing is tiled")
}

/// The shortcut is about one window, and the button then puts that back in line with its app. An app
/// without a bundle identifier can only have single floats.
@MainActor
@Test(hostTestLimit)
func theFloatButtonIsAboutOneWindowThatDiffersFromItsApp() async throws {
  let session = try Session()
  let manager = session.manager
  try await session.start()
  func click(_ window: UInt32, _ floats: Bool) async throws {
    manager.float(try #require(manager.menuWindows.first { $0.window == window }), floats)
    await session.advance(.seconds(1))
  }
  func floating() -> Set<UInt32> { Set(manager.menuWindows.filter(\.isFloating).map(\.window)) }
  manager.perform(.float)
  await session.advance(.seconds(1))
  #expect(floating() == [11] && !manager.floats(mailApp))
  try await click(11, false)
  #expect(floating().isEmpty && !manager.floats(mailApp))

  try await click(12, true)
  #expect(floating() == [11, 12])
  manager.perform(.float)
  await session.advance(.seconds(1))
  #expect(floating() == [12] && manager.floats(mailApp))
  try await click(11, true)
  #expect(floating() == [11, 12] && manager.floats(mailApp))

  try await click(31, true)
  #expect(floating() == [11, 12, 31])
  await session.stop()
}

@MainActor
@Test(hostTestLimit)
func theMenuShowsAsMuchOfTheWindowsAsTheUserWants() async throws {
  let session = try Session()
  let manager = session.manager
  await manager.preview()?.value
  #expect(!MenuContent(manager).canFloat, "Nothing is tiled yet")
  try await session.start()
  #expect(MenuContent(manager).canFloat)
  manager.menuShows = .names
  let names = MenuContent(manager)
  #expect(!names.canFloat && names.screens.flatMap(\.rows).count == 6)
  manager.menuShows = .hidden
  let hidden = MenuContent(manager)
  #expect(hidden.screens.count == names.screens.count && hidden.screens.allSatisfy(\.rows.isEmpty))
  #expect(hidden.main == .stop && !hidden.groups.isEmpty)
  await session.stop()
}

// MARK: Reload

extension Session {
  fileprivate var settingsFile: URL { folder.appendingPathComponent("settings.json") }
  fileprivate func type(_ text: String) throws { try Data(text.utf8).write(to: settingsFile) }
  fileprivate var text: String? { try? String(contentsOf: settingsFile, encoding: .utf8) }
  fileprivate var log: [String] { manager.activity.entries.map(\.line) }
}

private let otherSettings = """
  {"version":1, "layout":"rows", "gap":20, "excluded":["test.Notes"], "floating":["test.mail"],
  "layouts":{"away":"main"}, "mainApps":{"test.mail":60}, "shortcuts":{"float":"control+option+k"},
  "menuWindows":"names", "whenQuitting":"leave"}
  """

/// A reload of another file: every key at once, with a pass before it, while one moves windows, and
/// while the app in front does not answer.
enum ReloadMoment: CaseIterable, Sendable { case betweenPasses, duringAPass, whileSilent }

@MainActor
@Test(hostTestLimit, arguments: ReloadMoment.allCases)
func aReloadAppliesEveryKeyAndNeverWritesTheFile(_ moment: ReloadMoment) async throws {
  let session = try Session()
  let manager = session.manager
  let mail = session.homes(mailApp)
  func reload() throws {
    // It waits for a pass, and would then change the layout and save that.
    session.keys.action?(.nextLayout)
    manager.perform(.widerGap)
    try session.type(otherSettings)
    session.keys.action?(.reload)
    session.keys.action?(.reload)
  }
  var moves: [UInt32] = []
  if moment == .duringAPass {
    session.world.beforeMove = { [unowned session, world = session.world] _, id in
      guard id == 12 else { return }
      world.beforeMove = { _, id in moves.append(id) }
      DispatchQueue.main.sync {
        MainActor.assumeIsolated {
          session.interrupted = true
          try? reload()
        }
      }
    }
  }
  try await session.start()
  if moment != .duringAPass {
    await session.advance(.seconds(3))
    if moment == .whileSilent { session.world.apps[mailApp.process]?.hangs = true }
    session.world.beforeMove = { _, id in moves.append(id) }
    try reload()
  }
  await session.advance(.seconds(3))
  #expect(session.interrupted == (moment == .duringAPass))
  session.world.apps[mailApp.process]?.hangs = false
  await session.advance(.seconds(20))

  #expect(manager.automatic)
  #expect(manager.layout == .rows && manager.gap == 20)
  #expect(manager.mainPercent("test.mail") == 60)
  #expect(manager.menuShows == .names && manager.whenQuitting == .leave)
  #expect(manager.keys.chord(for: .float)?.symbols == "⌃⌥K")
  #expect(session.keys.presses[.float]?.code == 0x28)
  // The app that is ignored now got its originals back before anything else moved.
  if moment != .duringAPass { #expect(Set(moves.prefix(2)) == [21, 22]) }
  #expect(session.frames(notesApp) == session.homes(notesApp))
  #expect(!session.world.record.sessions.contains { $0.process == notesApp.process })
  #expect(session.plan == [31, 32])
  #expect(Set(manager.menuWindows.filter(\.isFloating).map(\.window)) == [11, 12])
  let tool = session.frames(toolApp)
  #expect(tool[0].minX == tool[1].minX && tool[0].minX == session.displays[0].area.minX + 20)
  #expect(session.text == otherSettings, "Nothing was saved, also not later")
  #expect(session.log.count { $0.contains("Settings reloaded") } == 2)

  // The rule was applied once, so a single window can still be tiled.
  session.keys.action?(.float)
  await session.advance(.seconds(3))
  #expect(session.plan.count == 3)
  // Without its keys the file means the defaults, as at launch.
  try session.type(#"{"version":1,"layout":"dwindle","gap":8}"#)
  manager.perform(.reload)
  await session.advance(.seconds(10))
  #expect(session.plan.count == 6)
  #expect(manager.choice == AppChoice() && manager.keys == ShortcutSettings())
  #expect(manager.menuShows == .floats && manager.whenQuitting == .restore)
  #expect(manager.mainApps { _ in nil }.isEmpty)
  await session.stop()
  #expect(session.frames(mailApp) == mail && session.world.record.isEmpty)
}

@MainActor
@Test(hostTestLimit)
func reloadingAnUnchangedFileOnlySaysSo() async throws {
  let session = try Session()
  try session.type(
    #"{"version":1,"layout":"rows","gap":12,"menuWindows":"odd","mainApps":{"test.a":7},"shortcuts":{"turn":"x y"}}"#
  )
  let manager = session.manager
  try await session.start()
  await session.advance(.seconds(3))
  // The user tiled or floated single windows since.
  session.keys.action?(.float)
  await session.advance(.seconds(3))
  let (text, plan, before) = (session.text, manager.plan, session.log)
  let registrations = session.keys.registrations
  var moves = 0
  session.world.beforeMove = { _, _ in moves += 1 }
  for _ in 0..<2 { session.keys.action?(.reload) }
  #expect(session.log.count == before.count + 2)
  #expect(session.log.prefix(2).allSatisfy { $0.contains("Settings reloaded · nothing changed") })
  await session.advance(.seconds(10))
  #expect(session.log.count == before.count + 2 && moves == 0 && manager.plan == plan)
  #expect(session.keys.registrations == registrations && session.text == text)
  // A command that waits is not lost to it.
  session.keys.action?(.nextLayout)
  manager.perform(.reload)
  await session.advance(.seconds(3))
  #expect(manager.connected.contains { manager.ownLayout(of: $0) != nil })
  session.world.beforeMove = nil
  await session.stop()
}

@MainActor
@Test(hostTestLimit)
func aBrokenFileStaysAndSoDoTheSettingsInForce() async throws {
  let session = try Session()
  let manager = session.manager
  manager.setRule(.ignore, for: "test.notes")
  try await session.start()
  await session.advance(.seconds(3))
  let plan = manager.plan
  let broken = "{\"version\":1,\n\"layout\":\"rows\",\n\"gap\":oops}"
  try session.type(broken)
  session.keys.action?(.reload)
  await session.advance(.seconds(3))
  #expect(manager.automatic && manager.plan == plan && manager.settingsFailed)
  #expect(manager.activity.latestError?.contains("line 3") == true)

  // The user goes on here. That holds until the file is repaired, and never costs its text.
  manager.gap = 30
  manager.menuShows = .hidden
  manager.whenQuitting = .leave
  manager.setShortcut(nil, for: .float)
  manager.setRule(.float, for: "test.mail")
  session.keys.action?(.nextLayout)
  await session.advance(.seconds(3))
  #expect(session.text == broken && manager.gap == 30 && session.plan == [31, 32])
  #expect(session.keys.presses[.float] == nil)

  // Tiling can be turned off and on meanwhile, and what the user ignores stays ignored.
  await session.stop()
  try await session.start()
  await session.advance(.seconds(3))
  #expect(session.plan == [31, 32] && session.text == broken)

  let repaired = broken.replacingOccurrences(of: "oops", with: "20")
  try session.type(repaired)
  manager.perform(.reload)
  await session.advance(.seconds(3))
  #expect(!manager.settingsFailed && manager.gap == 20 && manager.menuShows == .floats)
  #expect(session.plan.count == 6 && session.text == repaired)
  manager.gap = 24
  #expect(try SettingsFile(directory: session.folder).load()?.arranged.gap == 24)
  await session.stop()
}

/// Defaults would tile what the user ignores.
@MainActor
@Test(hostTestLimit)
func withoutAFileTheSettingsInForceStayAndAreSavedWithTheNextChange() async throws {
  let session = try Session()
  let manager = session.manager
  manager.setRule(.ignore, for: "test.notes")
  try await session.start()
  await session.advance(.seconds(3))
  try FileManager.default.removeItem(at: session.settingsFile)
  session.keys.action?(.reload)
  await session.advance(.seconds(3))
  #expect(session.plan == [11, 12, 31, 32] && session.text == nil)
  #expect(manager.activity.latestError?.contains("no settings.json") == true)
  manager.gap = 20
  let saved = try SettingsFile(directory: session.folder).load()
  #expect(saved?.arranged.gap == 20 && saved?.choice.excluded == ["test.notes"])
  await session.stop()
}

enum Hold: CaseIterable, Sendable { case overview, lock, drag }

@MainActor
@Test(hostTestLimit, arguments: Hold.allCases)
func aReloadWaitsWithItsMovesUntilTheDesktopIsReady(_ hold: Hold) async throws {
  let session = try Session()
  let manager = session.manager
  try await session.start()
  await session.advance(.seconds(3))
  switch hold {
  case .overview: session.transition = .overview
  case .lock: session.locked = true
  case .drag: session.held = true
  }
  var moves = 0
  session.world.beforeMove = { _, _ in moves += 1 }
  try session.type(otherSettings)
  session.keys.action?(.reload)
  session.time.advance(by: .seconds(20))
  #expect(manager.gap == 20 && moves == 0)
  session.world.beforeMove = nil
  (session.transition, session.locked, session.held) = (nil, false, false)
  await session.advance(.seconds(20))
  #expect(session.plan == [31, 32] && session.frames(notesApp) == session.homes(notesApp))
  #expect(session.text == otherSettings)
  await session.stop()
}

@MainActor
@Test(hostTestLimit)
func aReloadWhileTilingEndsOnlyCountsForTheNextStart() async throws {
  let session = try Session()
  let manager = session.manager
  try await session.start()
  await session.advance(.seconds(3))
  try session.type(otherSettings)
  session.keys.action?(.stop)
  manager.perform(.reload)
  #expect(session.keys.action == nil, "The shortcuts stay released")
  // Then again while the windows go back.
  var restoring = false
  session.world.beforeMove = { [unowned session, world = session.world] _, _ in
    world.beforeMove = nil
    DispatchQueue.main.sync {
      MainActor.assumeIsolated {
        restoring = !session.manager.automatic
        session.manager.perform(.reload)
      }
    }
  }
  await session.idle()
  #expect(restoring && !manager.automatic && session.world.record.isEmpty)
  for app in [mailApp, notesApp, toolApp] { #expect(session.frames(app) == session.homes(app)) }
  try await session.start()
  await session.advance(.seconds(3))
  #expect(session.plan == [31, 32] && session.text == otherSettings)
  await session.stop()
}

@MainActor
@Test(hostTestLimit)
func aReloadChangesAPreview() async throws {
  let session = try Session()
  let manager = session.manager
  await manager.preview()?.value
  manager.confirmed = true
  try session.type(otherSettings)
  manager.perform(.reload)
  #expect(session.plan == [31, 32] && !manager.confirmed && session.world.writes.isEmpty)
  try session.type(#"{"version":1,"layout":"rows","gap":30}"#)
  manager.perform(.reload)
  await session.idle()
  #expect(session.plan.count == 6 && manager.gap == 30)
}

/// The keys that the user is about to press must not act.
@MainActor
@Test(hostTestLimit)
func aReloadWhileAShortcutIsRecordedRegistersNothing() async throws {
  let session = try Session()
  try await session.start()
  let recorder = Recorder()
  recorder.start(.turn, session.manager)
  try session.type(otherSettings)
  session.manager.perform(.reload)
  #expect(session.keys.action == nil)
  recorder.stop(session.manager)
  #expect(session.keys.presses[.float]?.code == 0x28)
  await session.stop()
}

@MainActor
@Test(hostTestLimit)
func theMenuCanAlwaysReloadTheSettings() async throws {
  let session = try Session()
  let manager = session.manager
  let hosted = HostedMenu(session)
  func reload(_ gap: Int) throws {
    try session.type("{\"version\":1,\"layout\":\"rows\",\"gap\":\(gap)}")
    hosted.open()
    let titles = try hosted.titles()
    #expect(titles.firstIndex(of: "Reload Settings") == titles.firstIndex(of: "Settings…")! + 1)
    try hosted.click("Reload Settings")
    hosted.close()
    #expect(manager.gap == CGFloat(gap))
  }
  try reload(11)
  session.locked = true
  manager.begin()
  #expect(MenuContent(manager).main == .waiting)
  try reload(12)
  manager.perform(.stop)
  session.locked = false
  try await session.start()
  try reload(13)
  await session.stop()
  try reload(14)
}
