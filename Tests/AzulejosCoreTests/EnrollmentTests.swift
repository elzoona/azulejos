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

/// The commands menu of the panel as SwiftUI builds it, with the pointer where a test puts it. It is never shown.
@MainActor
private final class HostedMenu {
  final class Tracked: NSMenu {
    var item: NSMenuItem?
    override var highlightedItem: NSMenuItem? { item }
  }
  let state: MenuState
  let menu: NSMenu
  let tracked = Tracked()
  /// How often an item lost its submenu, which closes that if it is open.
  private(set) var detached = 0
  private var watches: [NSKeyValueObservation] = []

  /// The menu looks at the session once more after the last change, so it keeps the session.
  init(_ session: Session) {
    state = MenuState(session.manager)
    menu = NSHostingMenu(rootView: WindowCommands(state: state) { session.manager.perform($0) })
  }

  func item(_ title: String) throws -> NSMenuItem {
    try #require(menu.items.first { $0.title == title })
  }
  func watch() throws {
    watches = try ["Focus", "Move Window", "Size"].map {
      try item($0).observe(\.submenu, options: [.new]) { [weak self] _, change in
        guard change.newValue == .some(nil) else { return }
        MainActor.assumeIsolated { self?.detached += 1 }
      }
    }
  }
  /// SwiftUI updates the items in a later turn.
  func draw() async throws { try await Task.sleep(for: .milliseconds(100)) }
  var labels: [String] { state.content.screens.flatMap(\.rows).map(\.label) }
  var checked: [UInt32] {
    state.content.screens.flatMap(\.rows).filter(\.isFocused).map(\.window)
  }
}

/// Each pass announces changes of the manager, also if nothing changed.
@MainActor
@Test(hostTestLimit, arguments: [true, false])
func quietPassesLeaveTheMenuAlone(_ isOpen: Bool) async throws {
  let session = try Session()
  let manager = session.manager
  try await session.start()
  let hosted = HostedMenu(session)
  if isOpen { hosted.state.opened(hosted.tracked) }
  try await hosted.draw()
  try hosted.watch()
  var announced = 0
  let count = manager.objectWillChange.sink { announced += 1 }
  await session.advance(.seconds(10))
  await manager.refreshMenuFocus()?.value
  try await hosted.draw()
  #expect(announced > 0 && hosted.detached == 0)
  count.cancel()
  await session.stop()
}

@MainActor
@Test(hostTestLimit)
func anOpenSubmenuStaysWhileWindowsChange() async throws {
  let session = try Session()
  let manager = session.manager
  try await session.start()
  let hosted = HostedMenu(session)
  hosted.state.opened(hosted.tracked)
  try await hosted.draw()
  let before = hosted.state.content
  let gone = try #require(before.screens.flatMap(\.rows).first { $0.window == 22 })
  hosted.tracked.item = try hosted.item("Focus")
  try hosted.watch()

  // A window opens, another one closes and the focus goes to another app.
  session.world.open(
    13, in: mailApp.process, at: CGRect(x: 40, y: 60, width: 400, height: 300))
  session.world.close(22, in: notesApp.process)
  session.frontmost = notesApp.process
  session.world.apps[notesApp.process]?.focused = 21
  await session.advance(.seconds(3))
  await manager.refreshMenuFocus()?.value
  try await hosted.draw()
  #expect(hosted.detached == 0 && hosted.state.content == before)
  #expect(Set(manager.menuWindows.map(\.window)) == [11, 12, 13, 21, 31, 32])

  // A click acts on what is there now.
  let raised = session.world.raised
  manager.focus(gone)
  await session.advance(.seconds(1))
  #expect(session.world.raised == raised)

  hosted.state.closed(NSMenu())
  #expect(hosted.state.content == before, "Another menu closed")
  hosted.state.closed(hosted.tracked)
  try await hosted.draw()
  #expect(hosted.state.content == MenuContent(manager))
  #expect(hosted.labels.count == 6 && hosted.checked == [21])
  #expect(hosted.detached > 0, "Otherwise this test would not see an update")
  await session.stop()
}

@MainActor
@Test(hostTestLimit)
func theCheckmarkFollowsInAnOpenMenuUntilAnItemIsHighlighted() async throws {
  let session = try Session()
  let manager = session.manager
  try await session.start()
  let hosted = HostedMenu(session)
  hosted.state.opened(hosted.tracked)
  #expect(hosted.checked == [11])
  func focus(_ id: UInt32) async throws {
    session.world.apps[mailApp.process]?.focused = id
    await manager.refreshMenuFocus()?.value
    try await hosted.draw()
  }
  try await focus(12)
  #expect(hosted.checked == [12])
  hosted.tracked.item = try hosted.item("Size")
  try await focus(11)
  #expect(hosted.checked == [12])
  hosted.state.closed(hosted.tracked)
  try await hosted.draw()
  #expect(hosted.checked == [11])
  await session.stop()
}

/// The menu can still say what was true when it opened.
@MainActor
@Test(hostTestLimit)
func stopWorksInAMenuThatIsOutOfDate() async throws {
  let session = try Session()
  let manager = session.manager
  try await session.start()
  let hosted = HostedMenu(session)
  hosted.state.opened(hosted.tracked)
  try await hosted.draw()
  hosted.tracked.item = try hosted.item("Focus")
  session.world.close(12, in: mailApp.process)
  await session.advance(.seconds(2))
  try await hosted.draw()
  #expect(hosted.state.content.main == .stop)
  // What its item does. A menu that is not shown has no action to send.
  manager.perform(.stop)
  manager.perform(.stop)
  await session.idle()
  #expect(!manager.automatic && !manager.wantsTiling && manager.pending.isEmpty)
  #expect(session.frames(notesApp) == session.homes(notesApp))
  hosted.state.closed(hosted.tracked)
  try await hosted.draw()
  #expect(hosted.state.content.main == .start && hosted.state.content.groups.isEmpty)
}

@MainActor
@Test(hostTestLimit)
func theMenuFloatsAndTilesAWindowWithoutFocusingIt() async throws {
  let session = try Session()
  let manager = session.manager
  try await session.start()
  func row(_ window: UInt32) throws -> MenuWindow {
    try #require(manager.menuWindows.first { $0.window == window })
  }
  let raised = session.world.raised
  let old = try row(22)
  #expect(!old.isFloating)
  manager.float(old, true)
  await session.advance(.seconds(1))
  #expect(try row(22).isFloating && !row(21).isFloating && !row(11).isFloating)
  // A row that is out of date says what the user wants, so it changes nothing.
  manager.float(old, true)
  await session.advance(.seconds(1))
  #expect(try row(22).isFloating)
  #expect(
    session.world.raised == raised && manager.menuWindows.first(where: \.isFocused)?.window == 11)
  manager.float(try row(22), false)
  await session.advance(.seconds(1))
  #expect(try !row(22).isFloating)

  // Its place now has another window.
  let gone = try row(22)
  session.world.close(22, in: notesApp.process)
  await session.advance(.seconds(3))
  manager.float(gone, true)
  await session.advance(.seconds(1))
  #expect(manager.session.arrangement.floats.isEmpty)
  await session.stop()
  manager.float(old, true)
  #expect(manager.menuWindows.allSatisfy { !$0.isFloating })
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

@MainActor
@Test(hostTestLimit)
func thePanelDraws() async throws {
  let session = try Session()
  let manager = session.manager
  try await session.start()
  manager.float(try #require(manager.menuWindows.first { $0.window == 22 }), true)
  await session.advance(.seconds(1))
  let room = PanelRoom()
  func draw(_ name: String) async throws -> CGFloat {
    let view = NSHostingView(
      rootView: panel(of: session, room: room)
        .background(Color(nsColor: .windowBackgroundColor)))
    let window = NSWindow(
      contentRect: CGRect(origin: CGPoint(x: -9000, y: -9000), size: view.fittingSize),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = view
    try await Task.sleep(for: .milliseconds(200))
    if let folder = ProcessInfo.processInfo.environment["PANEL_SHOTS"],
      let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)
    {
      view.cacheDisplay(in: view.bounds, to: image)
      try image.representation(using: .png, properties: [:])?.write(
        to: URL(filePath: folder).appending(path: name + ".png"))
    }
    return view.fittingSize.height
  }
  let full = try await draw("floats")
  room.height = 120
  #expect(try await draw("short") < full - 50)
  room.height = 600
  manager.menuShows = .names
  _ = try await draw("names")
  manager.menuShows = .hidden
  #expect(try await draw("hidden") < full - 100)
  await session.stop()
}

/// The panel looks at the session once more after the last change, so it keeps the session.
@MainActor
private func panel(of session: Session, room: PanelRoom) -> PanelView {
  PanelView(state: MenuState(session.manager), room: room, model: session.manager) { _ = session }
}

/// Closes the first menu that opens and keeps its titles.
@MainActor
private final class OpenedMenu: NSObject {
  var titles: [String] = []
  override init() {
    super.init()
    NotificationCenter.default.addObserver(
      self, selector: #selector(opened(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
  }
  @objc private func opened(_ note: Notification) {
    guard let menu = note.object as? NSMenu else { return }
    titles = menu.items.map(\.title)
    menu.cancelTracking()
  }
}

/// `Window Commands` looks like the other items but opens a menu.
@MainActor
@Test(hostTestLimit)
func aClickOnWindowCommandsOpensThem() async throws {
  let session = try Session()
  try await session.start()
  let view = NSHostingView(
    rootView: panel(of: session, room: PanelRoom()))
  let window = NSWindow(
    contentRect: CGRect(origin: CGPoint(x: -9000, y: -9000), size: view.fittingSize),
    styleMask: .borderless, backing: .buffered, defer: false)
  window.contentView = view
  try await Task.sleep(for: .milliseconds(200))
  // A menu opens only from a window that is shown. This one is beyond every display.
  window.orderFrontRegardless()
  defer { window.orderOut(nil) }
  let opened = OpenedMenu()
  // The third item from the bottom, below which are a divider and two more.
  let point = CGPoint(x: 180, y: 6 + 24 * 2 + 11 + 12)
  for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
    let event = try #require(
      NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
    )
    window.sendEvent(event)
  }
  try await Task.sleep(for: .milliseconds(200))
  #expect(opened.titles.starts(with: ["Focus", "Move Window", "Size"]))
  await session.stop()
}
