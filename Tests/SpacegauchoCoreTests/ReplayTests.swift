import Foundation
import SpacegauchoCore
import Testing

// Keep the reference file format out of the Swift engine.
private struct Replay: Decodable {
  struct Settings: Decodable { let frameTolerance: CGFloat }
  struct Step: Decodable {
    let cycle: UInt64
    let applications: [Application]
  }
  struct Identity: Decodable, Equatable {
    let pid: Int32
    let launchedAt: UInt64
  }
  struct App: Decodable { let id: Identity }
  struct WindowID: Decodable {
    let app: Identity
    let windowId: UInt32
  }
  struct Frame: Decodable { let x, y, width, height: CGFloat }
  struct Window: Decodable {
    let id: WindowID
    let frame: Frame
  }
  struct Application: Decodable {
    let status: String
    let app: App
    let focused: WindowID?
    let windows: [Window]
  }
  let settings: Settings
  let observations: [Step]
}

@Test func ghosttyReplayPreservesSlot() throws {
  let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent()
  let decoder = JSONDecoder()
  decoder.keyDecodingStrategy = .convertFromSnakeCase
  let replay = try decoder.decode(
    Replay.self,
    from: Data(contentsOf: tests.appendingPathComponent("Fixtures/ghostty-tab-replacement.json")))
  var tracker = WindowTracker(frameTolerance: replay.settings.frameTolerance)
  var history: [[Change]] = []
  for step in replay.observations {
    let batch = try step.applications.map { observation -> (ProcessIdentity, Evidence) in
      let identity = observation.app.id
      try #require(observation.status == "complete")
      try #require(observation.focused?.app == identity)
      let windows = try observation.windows.map { window in
        try #require(window.id.app == identity)
        let frame = window.frame
        return WindowSample(
          id: window.id.windowId,
          frame: CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height))
      }
      return (
        ProcessIdentity(pid: identity.pid, launchedAt: identity.launchedAt),
        .complete(
          windows: windows, focused: observation.focused?.windowId, allowsTabReplacement: true)
      )
    }
    history.append(try tracker.observe(cycle: step.cycle, applications: batch))
    #expect(tracker.slots.map(\.id) == [1])
  }
  #expect(
    history == [
      [.inserted(slot: 1, window: 101)], [.replaced(slot: 1, previous: 101, current: 102)],
    ])
  #expect(tracker.slots.first?.binding?.id == 102)
}
