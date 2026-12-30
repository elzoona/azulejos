import Foundation
import Testing

@testable import Azulejos
@testable import AzulejosCore

private let safari = ProcessIdentity(pid: 7, launchedAt: 1)
private let area = CGRect(x: 0, y: 0, width: 1000, height: 600)

/// The app as it is opened at login, with one app that has two windows.
@MainActor
private final class Launch {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let world = World()
  let time = ManualTime()
  let keys = FakeKeys()
  var trusted = true
  var locked = false
  /// Lock the Mac at the moment that tiling ends.
  var locksWhenTilingEnds = false
  var transition: Spaces.Transition?
  var asked = 0
  var rival: String?
  var running = [AppEntry(process: safari, name: "Safari", bundle: "test.safari")]

  init() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    world.file = FileJournal(directory: folder)
    world.open(1, in: safari, at: CGRect(x: 10, y: 50, width: 400, height: 300))
    world.open(2, in: safari, at: CGRect(x: 90, y: 50, width: 400, height: 300))
    world.allowed = [safari]
  }
  deinit { try? FileManager.default.removeItem(at: folder) }

  private var current: Manager?
  var manager: Manager {
    if current == nil { current = makeManager() }
    return current!
  }
  /// Quit, and open the app again. A test must not keep the manager, which has the lock.
  func relaunch() { current = nil }

  private func makeManager() -> Manager {
    Manager(
      folder: folder, shortcuts: keys, keyboard: FakeKeyboard(), secureInput: { false },
      snapshot: { [world] in try WindowRead(world.connect($0)) },
      connect: { [world] process, _ in try world.connect(process) },
      running: { [unowned self] in running }, frontmost: { safari }, activate: { _ in },
      screens: { [world] in world.displays }, time: time, sources: FakeSources(), held: { false },
      windows: { [] }, showLanding: { _ in },
      locked: { [unowned self] in locked || (locksWhenTilingEnds && !manager.automatic) },
      transition: { [unowned self] _ in transition },
      presence: { [unowned self] process in
        running.contains { $0.process == process } ? .running : .exited
      },
      trusted: { [unowned self] in trusted }, askAccess: { [unowned self] in asked += 1 },
      rival: { [unowned self] in rival })
  }

  func settle() async { await waitWhile { manager.busy && !manager.automatic } }
  /// Let the next check run.
  func wait() async {
    time.advance(by: .seconds(3))
    await settle()
  }
}

@MainActor
@Test(hostTestLimit)
func tilingStartsByItselfUntilTheUserStopsIt() async throws {
  let launch = try Launch()
  let manager = launch.manager
  #expect(!manager.wantsTiling && !manager.automatic)
  manager.begin()
  await launch.settle()
  #expect(manager.automatic && manager.wantsTiling)
  #expect(launch.asked == 0)
  _ = await launch.time.idle()
  #expect(!launch.world.writes.isEmpty)
  manager.perform(.stop)
  await waitWhile { manager.busy }
  #expect(!manager.automatic && !manager.wantsTiling && manager.pending.isEmpty)
  await launch.wait()
  #expect(!manager.automatic, "It stays off")
  manager.begin()
  await launch.settle()
  #expect(manager.automatic)
  manager.perform(.stop)
  await waitWhile { manager.busy }
}

@MainActor
@Test(hostTestLimit)
func tilingWaitsForAccessibilityAndAsksOnce() async throws {
  let launch = try Launch()
  let manager = launch.manager
  launch.trusted = false
  manager.begin()
  for _ in 0..<3 { await launch.wait() }
  #expect(manager.needsAccess && !manager.automatic && launch.asked == 1)
  #expect(launch.world.reads.isEmpty)
  launch.trusted = true
  await launch.wait()
  #expect(manager.automatic && !manager.needsAccess)
  manager.perform(.stop)
  await waitWhile { manager.busy }
}

@MainActor
@Test(hostTestLimit)
func tilingWaitsForAnotherWindowManagerToQuit() async throws {
  let launch = try Launch()
  let manager = launch.manager
  launch.rival = "Other Tiler"
  manager.begin()
  await launch.wait()
  #expect(!manager.automatic && manager.message.contains("Other Tiler"))
  #expect(launch.world.writes.isEmpty)
  // Turning it off while it waits counts too.
  manager.perform(.stop)
  launch.rival = nil
  await launch.wait()
  #expect(!manager.automatic)
  manager.begin()
  await launch.settle()
  #expect(manager.automatic)
  manager.perform(.stop)
  await waitWhile { manager.busy }
}

/// After a crash the windows go back first, so their true originals are saved again.
@MainActor
@Test(hostTestLimit)
func anInterruptedSessionIsRestoredBeforeTilingStarts() async throws {
  let launch = try Launch()
  let home = try #require(launch.world.frame(1))
  // The earlier session left it in a tile.
  launch.world.apps[safari]?.windows[1]?.frame = CGRect(x: 0, y: 0, width: 500, height: 600)
  let gone = ProcessIdentity(pid: 99, launchedAt: 1)
  try FileJournal(directory: launch.folder).save(
    RecoveryRecord([
      Session(process: safari, originals: [WindowSample(id: 1, frame: home)]),
      Session(process: gone, originals: [WindowSample(id: 5, frame: home)]),
    ]))
  let manager = launch.manager
  #expect(manager.pending.count == 2)
  manager.begin()
  await launch.settle()
  #expect(manager.automatic)
  _ = await launch.time.idle()
  let saved = try FileJournal(directory: launch.folder).load()
  #expect(saved[safari].first { $0.id == 1 }?.frame == home)
  #expect(saved[gone].isEmpty)
  manager.perform(.stop)
  await waitWhile { manager.busy }
  #expect(launch.world.frame(1) == home)
}

/// What cannot be put back now does not hold up the rest, and its original stays the first one.
@MainActor
@Test(hostTestLimit, arguments: [true, false])
func tilingStartsAlthoughAWindowOnAnotherSpaceWaits(_ quits: Bool) async throws {
  let launch = try Launch()
  let home = try #require(launch.world.frame(1))
  let tile = CGRect(x: 0, y: 0, width: 500, height: 600)
  launch.world.displays = [
    Display(id: 1, area: area, space: 10, desktops: [10, 11])
  ]
  launch.world.apps[safari]?.windows[1]?.space = 11
  launch.world.apps[safari]?.windows[1]?.frame = tile
  launch.world.apps[safari]?.windows[2]?.space = 10
  try FileJournal(directory: launch.folder).save(
    RecoveryRecord([Session(process: safari, originals: [WindowSample(id: 1, frame: home)])]))
  let manager = launch.manager
  manager.begin()
  await launch.settle()
  #expect(manager.automatic)
  _ = await launch.time.idle()
  #expect(manager.plan.map(\.window.id) == [2])
  #expect(launch.world.frame(1) == tile)
  #expect(launch.world.record[safari].first { $0.id == 1 }?.frame == home)

  // It ends while the window still cannot be reached.
  var hasQuit = false
  if quits { manager.quitting = { hasQuit = true } }
  manager.perform(.stop)
  await waitWhile { manager.busy }
  #expect(hasQuit == quits)
  if quits {
    // The host restores once more before it lets the app go.
    manager.restore()
    await waitWhile { manager.busy }
  }
  #expect(launch.world.frame(2) == launch.world.window(2)?.home)
  #expect(launch.world.record[safari].map(\.original) == [WindowSample(id: 1, frame: home)])
  #expect(manager.pending == launch.world.record && !manager.blocked)

  // The next start takes it over again, and this time the user goes there.
  manager.begin()
  await launch.settle()
  #expect(manager.automatic)
  _ = await launch.time.idle()
  launch.world.show(11)
  await launch.wait()
  _ = await launch.time.idle()
  #expect(manager.plan.map(\.window.id) == [1])
  #expect(launch.world.record[safari].first { $0.id == 1 }?.frame == home)
  manager.perform(.stop)
  await waitWhile { manager.busy }
  #expect(launch.world.frame(1) == home)
}

/// One try to restore comes first, also for windows that are hidden and not on another Space.
@MainActor
@Test(hostTestLimit)
func aHiddenAppDoesNotKeepTilingOff() async throws {
  let launch = try Launch()
  let home = try #require(launch.world.frame(1))
  launch.world.apps[safari]?.windows[1]?.frame = CGRect(x: 0, y: 0, width: 500, height: 600)
  let saved = RecoveryRecord([
    Session(process: safari, originals: [WindowSample(id: 1, frame: home)])
  ])
  try FileJournal(directory: launch.folder).save(saved)
  launch.world.apps[safari]?.hidden = true
  let manager = launch.manager
  manager.begin()
  await launch.settle()
  #expect(manager.automatic && launch.world.record == saved)
  launch.world.apps[safari]?.hidden = false
  await launch.wait()
  _ = await launch.time.idle()
  manager.perform(.stop)
  await waitWhile { manager.busy }
  #expect(launch.world.frame(1) == home && launch.world.record.isEmpty)
}

/// Something else deletes our files, so starting again would only repeat it.
@MainActor
@Test(hostTestLimit)
func aRecoveryRecordThatDisappearsTurnsTilingOff() async throws {
  let launch = try Launch()
  let manager = launch.manager
  let home = try #require(launch.world.frame(1))
  manager.begin()
  await launch.settle()
  _ = await launch.time.idle()
  #expect(launch.world.frame(1) != home)
  try FileManager.default.removeItem(at: launch.folder.appendingPathComponent("restore.json"))
  manager.perform(.gap(20))
  for _ in 0..<2000 where manager.wantsTiling || manager.busy {
    launch.time.advance(by: .milliseconds(100))
    await Task.yield()
  }
  #expect(!manager.automatic && !manager.wantsTiling && manager.pending.isEmpty)
  #expect(launch.world.frame(1) == home)
}

@MainActor
@Test(hostTestLimit)
func invalidGapCannotOverrideExclusionsAtLaunch() async throws {
  let launch = try Launch()
  let file = launch.folder.appendingPathComponent("settings.json")
  let data = Data(#"{"version":1,"layout":"rows","gap":49,"excluded":["test.safari"]}"#.utf8)
  try data.write(to: file)
  let manager = launch.manager
  manager.begin()
  await launch.wait()
  #expect(manager.settingsFailed && !manager.automatic && !manager.wantsTiling)
  #expect(launch.world.reads.isEmpty && launch.world.writes.isEmpty)
  #expect(try Data(contentsOf: file) == data)
}

@MainActor
@Test(hostTestLimit)
func launchRecoveryWaitsThroughLockAndTransition() async throws {
  let launch = try Launch()
  let home = try #require(launch.world.frame(1))
  launch.world.apps[safari]?.windows[1]?.frame = area
  let saved = RecoveryRecord([
    Session(process: safari, originals: [WindowSample(id: 1, frame: home)])
  ])
  try FileJournal(directory: launch.folder).save(saved)
  launch.locked = true
  let manager = launch.manager
  manager.begin()
  await launch.wait()
  #expect(launch.world.reads.isEmpty && launch.world.record == saved)
  launch.locked = false
  launch.transition = .slide
  await launch.wait()
  #expect(launch.world.writes.isEmpty && launch.world.record == saved)
  launch.transition = nil
  await launch.wait()
  #expect(manager.automatic)
  _ = await launch.time.idle()
  manager.stopAutomatic()
  await waitWhile { manager.busy }
  #expect(launch.world.frame(1) == home && launch.world.record.isEmpty)
}

/// The restore cannot start then. Nobody asks for it again, so it has to be waited for.
@MainActor
@Test(hostTestLimit)
func tilingComesBackAfterAccessIsLostWhileTheMacIsLocked() async throws {
  let launch = try Launch()
  let manager = launch.manager
  let home = try #require(launch.world.frame(1))
  manager.begin()
  await launch.settle()
  _ = await launch.time.idle()
  #expect(launch.world.frame(1) != home)
  let writes = launch.world.writes.count
  launch.trusted = false
  launch.locksWhenTilingEnds = true
  launch.world.refusal = AccessError.denied
  manager.perform(.gap(20))
  for _ in 0..<2000 where manager.automatic || manager.busy {
    launch.time.advance(by: .milliseconds(100))
    await Task.yield()
  }
  #expect(!manager.automatic && manager.wantsTiling && !manager.pending.isEmpty)
  await launch.wait()
  #expect(launch.world.writes.count == writes)
  #expect(launch.world.record[safari].first { $0.id == 1 }?.frame == home)

  launch.trusted = true
  launch.world.refusal = nil
  await launch.wait()
  #expect(!manager.automatic && launch.world.writes.count == writes, "It is still locked")
  launch.locksWhenTilingEnds = false
  await launch.wait()
  #expect(manager.automatic)
  _ = await launch.time.idle()
  #expect(launch.world.record[safari].first { $0.id == 1 }?.frame == home)
  manager.perform(.stop)
  await waitWhile { manager.busy }
  #expect(launch.world.frame(1) == home && launch.world.record.isEmpty)
}

@MainActor @Test(hostTestLimit) func aRivalStartingLaterSuspendsWritesUntilItExits() async throws {
  let launch = try Launch()
  let manager = launch.manager
  manager.begin()
  await launch.settle()
  _ = await launch.time.idle()
  launch.rival = "Amethyst"
  let prior = launch.world.writes.count
  launch.world.apps[safari]?.windows[1]?.frame.origin.x += 80
  await launch.wait()
  _ = await launch.time.idle()
  #expect(launch.world.writes.count == prior)
  launch.rival = nil
  await launch.wait()
  _ = await launch.time.idle()
  #expect(launch.world.writes.count > prior)
  manager.perform(.stop)
  await waitWhile { manager.busy }
}

@MainActor @Test(hostTestLimit, arguments: [true, false])
func aCommandDuringARivalSessionCannotActOnLaterFocus(_ issue: Bool) async throws {
  let launch = try Launch()
  launch.world.apps[safari]?.focused = 1
  let manager = launch.manager
  manager.begin()
  await launch.settle()
  _ = await launch.time.idle()
  launch.rival = "Amethyst"
  if issue { manager.perform(.float) }
  await launch.wait()
  launch.world.apps[safari]?.focused = 2
  for _ in 0..<20 { await launch.wait() }
  launch.rival = nil
  await launch.wait()
  _ = await launch.time.idle()
  #expect(manager.plan.contains { $0.window.id == 2 })
  #expect(manager.session.arrangement.floats.isEmpty)
  manager.perform(.stop)
  await waitWhile { manager.busy }
}

/// The settings show the change at once, so the session has to have it too when it goes on.
@MainActor @Test(hostTestLimit, arguments: [true, false])
func aMainAppChangedDuringARivalSessionCounts(_ isThere: Bool) async throws {
  let launch = try Launch()
  let manager = launch.manager
  manager.layout = .main
  manager.gap = 0
  manager.begin()
  await launch.settle()
  _ = await launch.time.idle()
  func share() -> CGFloat? {
    let widths = manager.plan.map(\.target.width).sorted()
    return widths.count == 2 ? widths[1] / (widths[0] + widths[1]) : nil
  }
  #expect(share() == 0.75)
  // It starts before the change, or before the session could use that.
  if isThere {
    launch.rival = "Amethyst"
    await launch.wait()
  }
  manager.setMainPercent(80, for: "test.safari")
  launch.rival = "Amethyst"
  for _ in 0..<3 { await launch.wait() }
  #expect(share() == 0.75)
  launch.rival = nil
  await launch.wait()
  _ = await launch.time.idle()
  #expect(share() == 0.8)
  manager.perform(.stop)
  await waitWhile { manager.busy }
}

// MARK: Quitting without restoring

extension Launch {
  /// Quit as AppKit asks for it, and wait for the reply.
  fileprivate func quit() async {
    var answers: [Bool] = []
    let delegate = Delegate(manager: manager) { answers.append($0) }
    if delegate.applicationShouldTerminate(.shared) == .terminateNow { answers.append(true) }
    await waitWhile { answers.isEmpty }
    #expect(answers == [true])
  }
  fileprivate var frames: [CGRect?] { [world.frame(1), world.frame(2)] }
  fileprivate func start() async {
    manager.begin()
    await settle()
    _ = await time.idle()
  }
  fileprivate func stop() async {
    manager.perform(.stop)
    await waitWhile { manager.busy }
  }
}

@MainActor
@Test(hostTestLimit)
func windowsStayInTheirTilesWhenTheUserQuitsAndStopStillRestoresThem() async throws {
  let launch = try Launch()
  let homes = launch.frames
  launch.manager.whenQuitting = .leave
  await launch.start()
  let tiles = launch.frames
  #expect(launch.manager.automatic && tiles != homes)
  var writes = launch.world.writes.count
  await launch.quit()
  #expect(launch.frames == tiles && launch.world.writes.count == writes)
  #expect(launch.world.record[safari].map(\.frame) == homes)

  // The next session goes on without a single move, also after a crash.
  for _ in 0..<2 {
    launch.relaunch()
    #expect(launch.manager.whenQuitting == .leave && launch.manager.pending.count == 2)
    writes = launch.world.writes.count
    await launch.start()
    #expect(launch.manager.automatic && launch.world.writes.count == writes)
    #expect(launch.frames == tiles && launch.world.record[safari].map(\.frame) == homes)
    await launch.quit()
  }
  launch.relaunch()
  await launch.start()
  await launch.stop()
  #expect(launch.frames == homes && launch.world.record.isEmpty)
  // Then there is nothing to leave.
  await launch.quit()
  #expect(launch.frames == homes)
}

/// The setting counts at the moment of the quit.
@MainActor
@Test(hostTestLimit)
func aQuitRestoresIfTheUserWantsThatOrHasStopped() async throws {
  let launch = try Launch()
  let homes = launch.frames
  launch.manager.whenQuitting = .leave
  await launch.start()
  launch.manager.whenQuitting = .restore
  await launch.quit()
  #expect(launch.frames == homes && launch.world.record.isEmpty)

  launch.relaunch()
  launch.manager.whenQuitting = .leave
  await launch.start()
  #expect(launch.frames != homes)
  // The windows are not back yet when the user quits.
  launch.manager.perform(.stop)
  await launch.quit()
  #expect(launch.frames == homes && launch.world.record.isEmpty)

  // Restored after all at the next start, if the user has changed it back by then.
  launch.relaunch()
  await launch.start()
  await launch.quit()
  #expect(launch.frames != homes)
  launch.relaunch()
  launch.manager.whenQuitting = .restore
  let writes = launch.world.writes.count
  await launch.start()
  #expect(launch.world.writes.count > writes)
  #expect(launch.world.record[safari].map(\.frame) == homes)
  await launch.stop()
  #expect(launch.frames == homes)
}

/// What `invalidGapCannotOverrideExclusionsAtLaunch` leaves behind.
@MainActor
@Test(hostTestLimit, arguments: [true, false])
func tilingStartsOnceTheFileIsRepaired(_ wantsTiling: Bool) async throws {
  let launch = try Launch()
  let file = launch.folder.appendingPathComponent("settings.json")
  try Data(#"{"version":1,"layout":"rows","gap":49,"excluded":["test.safari"]}"#.utf8)
    .write(to: file)
  let manager = launch.manager
  manager.begin()
  await launch.wait()
  manager.perform(.reload)
  await launch.wait()
  #expect(!manager.automatic && manager.settingsFailed && launch.world.reads.isEmpty)
  if !wantsTiling { manager.perform(.stop) }

  launch.running.append(AppEntry(process: app(8), name: "Notes", bundle: "test.notes"))
  launch.world.open(3, in: app(8), at: CGRect(x: 60, y: 50, width: 400, height: 300))
  launch.world.allowed = [app(8)]
  let text = #"{"version":1,"layout":"rows","gap":40,"excluded":["test.safari"]}"#
  try Data(text.utf8).write(to: file)
  manager.perform(.reload)
  await launch.settle()
  #expect(manager.automatic == wantsTiling && !manager.settingsFailed && manager.gap == 40)
  if wantsTiling {
    _ = await launch.time.idle()
    // `World` fails if the ignored app is read.
    #expect(manager.plan.map(\.window.id) == [3])
    manager.perform(.stop)
    await waitWhile { manager.busy }
  }
  #expect(try String(contentsOf: file, encoding: .utf8) == text)
}

@MainActor
@Test(hostTestLimit)
func aBrokenFileThatIsDeletedMeansTheDefaults() async throws {
  let launch = try Launch()
  let file = launch.folder.appendingPathComponent("settings.json")
  try Data("bad".utf8).write(to: file)
  let manager = launch.manager
  manager.begin()
  await launch.wait()
  try FileManager.default.removeItem(at: file)
  manager.perform(.reload)
  #expect(!FileManager.default.fileExists(atPath: file.path), "A reload writes nothing")
  await launch.settle()
  #expect(manager.automatic && !manager.settingsFailed)
  manager.gap = 20
  #expect(try SettingsFile(directory: launch.folder).load()?.arranged.gap == 20)
  manager.perform(.stop)
  await waitWhile { manager.busy }
}

/// Like Firefox on 2026-12-27: a file of an earlier version has the original of a window that closed
/// while its app went on running, and nothing says where that window was.
@MainActor
@Test(hostTestLimit)
func aClosedWindowDoesNotKeepItsAppFromBeingTiled() async throws {
  let launch = try Launch()
  try FileJournal(directory: launch.folder).save(
    RecoveryRecord([
      Session(
        process: safari,
        originals: [WindowSample(id: 9, frame: CGRect(x: 30, y: 70, width: 300, height: 250))])
    ]))
  let homes = [launch.world.frame(1), launch.world.frame(2)]
  let manager = launch.manager
  manager.begin()
  await launch.settle()
  _ = await launch.time.idle()
  #expect(manager.automatic && manager.session.setAside.isEmpty)
  #expect(manager.plan.map(\.window.id) == [1, 2])
  await launch.wait()
  _ = await launch.time.idle()
  manager.perform(.stop)
  await waitWhile { manager.busy }
  #expect(manager.pending.isEmpty)
  #expect([launch.world.frame(1), launch.world.frame(2)] == homes)
}

@MainActor
@Test(hostTestLimit)
func aKindThatTheUserTilesCountsForThePreviewAndTheSession() async throws {
  let launch = try Launch()
  launch.world.apps[safari]?.windows[2]?.kind = .update
  let manager = launch.manager
  await manager.preview()?.value
  #expect(manager.plan.map(\.window.id) == [1])
  manager.float(.update, false)
  #expect(manager.plan.map(\.window.id) == [1, 2])
  manager.begin()
  await launch.settle()
  _ = await launch.time.idle()
  #expect(manager.plan.map(\.window.id) == [1, 2])
  manager.float(.update, true)
  await launch.wait()
  _ = await launch.time.idle()
  #expect(manager.plan.map(\.window.id) == [1])
  manager.perform(.stop)
  await waitWhile { manager.busy }
}

@MainActor
@Test(hostTestLimit)
func anUpdateWindowThatIsOpenAtTheStartFloats() async throws {
  let launch = try Launch()
  launch.world.apps[safari]?.windows[2]?.kind = .update
  let before = launch.world.frame(2)
  let manager = launch.manager
  await manager.preview()?.value
  #expect(manager.plan.map(\.window.id) == [1])
  manager.begin()
  await launch.settle()
  _ = await launch.time.idle()
  #expect(manager.plan.map(\.window.id) == [1] && launch.world.frame(2) == before)
  manager.perform(.stop)
  await waitWhile { manager.busy }
}
