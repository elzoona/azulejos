import Foundation
import SpacegauchoCore
import Testing

private let app = ProcessIdentity(pid: 42, launchedAt: 1000)
private func sample(_ id: UInt32, x: CGFloat = 0) -> WindowSample {
  WindowSample(id: id, frame: CGRect(x: x, y: 0, width: 1440, height: 900))
}
private func complete(_ windows: [WindowSample], focus: UInt32? = nil, tabs: Bool = true)
  -> Evidence
{
  .complete(windows: windows, focused: focus, allowsTabReplacement: tabs)
}

private func seeded() throws -> WindowTracker {
  var tracker = WindowTracker()
  _ = try tracker.observe(cycle: 1, applications: [(app, complete([sample(101)], focus: 101))])
  return tracker
}

@Test func incompleteEvidenceNeverExpiresOrDuplicatesASlot() throws {
  var tracker = try seeded()
  for cycle in 2...4 {
    _ = try tracker.observe(cycle: UInt64(cycle), applications: [(app, complete([]))])
  }
  _ = try tracker.observe(cycle: 100, applications: [(app, .incomplete)])
  _ = try tracker.observe(cycle: 101, applications: [])
  #expect(tracker.slots.count == 1)
  #expect(tracker.slots.first?.binding == nil)
  let changes = try tracker.observe(cycle: 102, applications: [(app, complete([sample(101)]))])
  #expect(changes.isEmpty)
  #expect(tracker.slots.first?.binding?.id == 101)
  #expect(tracker.slots.first?.id == 1)
}

@Test func ambiguityCanResolveBeforeExpiry() throws {
  var tracker = try seeded()
  let ambiguous = complete([sample(102), sample(103)], focus: 102)
  let held = try tracker.observe(cycle: 2, applications: [(app, ambiguous)])
  #expect(held.isEmpty)
  #expect(tracker.slots.first?.binding == nil)
  let settled = try tracker.observe(
    cycle: 3, applications: [(app, complete([sample(102, x: 2)], focus: 102))])
  #expect(settled == [.replaced(slot: 1, previous: 101, current: 102)])
}

@Test func weakEvidenceCannotInheritSlot() throws {
  for evidence in [
    complete([sample(102)]),
    complete([sample(102, x: 3)], focus: 102),
    complete([sample(102)], focus: 102, tabs: false),
  ] {
    var tracker = try seeded()
    for cycle in 2...4 {
      let changes = try tracker.observe(cycle: UInt64(cycle), applications: [(app, evidence)])
      #expect(changes.isEmpty)
    }
    let changes = try tracker.observe(cycle: 5, applications: [(app, evidence)])
    #expect(changes == [.removed(slot: 1), .inserted(slot: 2, window: 102)])
  }
}

@Test func reusedPIDAndWindowIDAreSeparate() throws {
  var tracker = try seeded()
  let other = ProcessIdentity(pid: 42, launchedAt: 2000)
  _ = try tracker.observe(cycle: 2, applications: [(other, complete([sample(101)]))])
  _ = try tracker.observe(cycle: 3, applications: [(app, complete([sample(102)], focus: 102))])
  #expect(tracker.slots.map(\.id) == [1, 2])
  #expect(tracker.slots.map { $0.binding?.id } == [102, 101])
}

@Test func invalidBatchRollsBackEarlierApplications() throws {
  var tracker = try seeded()
  let other = ProcessIdentity(pid: 43, launchedAt: 1000)
  let original = tracker.slots
  #expect(throws: ObservationError.duplicateWindow) {
    try tracker.observe(
      cycle: 2,
      applications: [
        (app, complete([])), (other, complete([sample(1), sample(1)])),
      ])
  }
  #expect(throws: ObservationError.duplicateProcess) {
    try tracker.observe(cycle: 2, applications: [(app, complete([])), (app, .incomplete)])
  }
  #expect(throws: ObservationError.staleCycle) {
    try tracker.observe(cycle: 1, applications: [(app, complete([]))])
  }
  #expect(tracker.slots == original)
  #expect(tracker.revision == 1)
}
