import CoreGraphics
import Testing

@testable import Azulejos
@testable import AzulejosCore

/// Includes time spent waiting for the main actor, so it has to be longer than the whole suite takes
/// on a slow CI runner. The job ends after 15 minutes.
let hostTestLimit: TimeLimitTrait = .timeLimit(.minutes(10))

@MainActor
func waitWhile(_ condition: () -> Bool) async {
  while !Task.isCancelled && condition() { await Task.yield() }
}

/// The app of `Fake`, `Worker` and `AutomaticSession`.
let fakeApp = ProcessIdentity(pid: 73, launchedAt: 99)

/// A call of a fake that was told to fail.
enum Failure: Error { case failed }

/// A backend together with what a read of it reports.
struct Listed: WindowConnection {
  let backend: any WindowBackend
  let evidence: Evidence
  func exclusion(_ id: UInt32) throws -> Exclusion? { try backend.exclusion(id) }
  func frame(_ id: UInt32) throws -> CGRect { try backend.frame(id) }
  func move(_ id: UInt32, to frame: CGRect, within area: CGRect?) throws {
    try backend.move(id, to: frame, within: area)
  }
  func raise(_ id: UInt32) throws {}
}

extension Automatic {
  /// One pass of a session with a single app. Throws what went wrong with it. Without a time, every
  /// call is far enough from the last one to count.
  @discardableResult
  mutating func reflow(
    _ evidence: Evidence, of process: ProcessIdentity = fakeApp, displays: [Display],
    layout: TileLayout = .columns, gap: CGFloat, backend: any WindowBackend, journal: any Journal,
    at time: Duration? = nil
  ) throws -> Report {
    let now = time ?? .seconds(10) * Int(tracker.revision)
    var report = Report()
    try run(
      Request(
        displays: displays, settings: LayoutSettings(layout: layout, gap: gap), apps: [process],
        frontmost: process),
      journal: journal, lease: PassLease(), time: { now }, report: &report,
      open: { _, _ in Listed(backend: backend, evidence: evidence) })
    try report.commitRetirements(to: journal)
    if let error = report.failures[process] { throw error }
    return report
  }

  /// Every slot in display and tree order, whether or not its window can be shown, then the floats.
  /// Without the places that wait for an app.
  var order: [Int] {
    arrangement.tilings.sorted { $0.key < $1.key }.flatMap(\.value.tree.slots)
      .filter { slot in !arrangement.departed.contains { $0.id == slot } }
      + arrangement.floats.keys.sorted()
  }
}

extension Manager {
  var tracker: WindowTracker { session.tracker }
  var plan: [Placement] { session.plan }
}

extension WindowSample {
  /// Only what a restore goes by.
  var original: WindowSample { WindowSample(id: id, frame: frame) }
}

extension RecoveryRecord {
  /// Without where the windows were last.
  var withoutPlaces: RecoveryRecord {
    RecoveryRecord(
      sessions.map { session in
        Session(
          process: session.process,
          originals: session.originals.map {
            var entry = $0
            entry.place = nil
            return entry
          })
      })
  }
}
