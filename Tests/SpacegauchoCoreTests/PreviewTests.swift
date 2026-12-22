import Foundation
import SpacegauchoCore
import Testing

@testable import Spacegaucho

@MainActor
@Test func simulationAndExclusiveRecovery() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let journal = FileJournal(directory: folder)
  let session = Session(
    process: ProcessIdentity(pid: 42, launchedAt: 100),
    originals: [
      WindowSample(id: 1, frame: CGRect(x: 0, y: 0, width: 600, height: 400))
    ])
  do {
    let manager = Manager(folder: folder)
    #expect(!manager.blocked)
    await manager.preview()?.value
    #expect(manager.hasPreview)
    #expect(manager.chosen.count == 3)
    manager.displays = [Display(id: 1, area: CGRect(x: 0, y: 0, width: 900, height: 600))]
    #expect(manager.plan.count == 3)
    manager.confirmed = true
    manager.tile()
    #expect(!manager.busy)
    #expect(try journal.load() == nil)
    try journal.save(session)
    let duplicate = Manager(folder: folder)
    #expect(duplicate.blocked)
    withExtendedLifetime(manager) {}
  }
  let restarted = Manager(folder: folder)
  #expect(!restarted.blocked)
  #expect(restarted.pending == session)
  #expect(!restarted.restoreOnQuit)
  #expect(restarted.preview() == nil)
  restarted.restore()
  #expect(!restarted.busy)
  #expect(try journal.load() == session)
}

@MainActor
private final class FakeKeys: ShortcutRegistration {
  var available = false
  var action: ((Shortcut) -> Void)?
  func start(_ action: @escaping (Shortcut) -> Void) -> Bool {
    if available { self.action = action }
    return available
  }
  func stop() { action = nil }
}

@MainActor
@Test func automaticRequiresConsentAndShortcutsAndStopsBeforeFirstTick() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let keys = FakeKeys()
  let manager = Manager(folder: folder, shortcuts: keys)
  let process = ProcessIdentity(pid: 123, launchedAt: 1)
  manager.selection = process
  let frame = CGRect(x: 0, y: 0, width: 1000, height: 600)
  manager.displays = [Display(id: 1, area: frame)]
  _ = try manager.tracker.observe(
    cycle: 1,
    applications: [
      (
        process,
        .complete(
          windows: [WindowSample(id: 1, frame: frame)], focused: 1, allowsTabReplacement: true)
      )
    ])
  manager.layout.update(manager.tracker.slots, displays: manager.displays, focused: 1)
  manager.hasPreview = true
  manager.chosen = [1]
  manager.confirmed = true
  #expect(!manager.canStart)
  manager.includeNew = true
  #expect(manager.canStart)
  manager.startAutomatic()
  #expect(!manager.automatic)
  keys.available = true
  manager.startAutomatic()
  #expect(manager.automatic)
  keys.action?(.flip)
  #expect(manager.axis == .rows)
  for _ in 0..<32 { keys.action?(.increase) }
  #expect(manager.gap == 48)
  for _ in 0..<32 { keys.action?(.decrease) }
  #expect(manager.gap == 0)
  keys.action?(.stop)
  #expect(keys.action == nil)
  await withCheckedContinuation { continuation in
    manager.quitting = { continuation.resume() }
  }
  #expect(!manager.busy)
  #expect(!manager.automatic)
  #expect(manager.pending == nil)
  #expect(Set(Shortcut.allCases.map(\.key)).count == Shortcut.allCases.count)
}
