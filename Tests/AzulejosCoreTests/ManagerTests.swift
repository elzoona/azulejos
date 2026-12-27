import CoreGraphics
import Foundation
import Testing

@testable import Azulejos
@testable import AzulejosCore

private let key = ProcessIdentity(pid: 73, launchedAt: 99)
private let windows = [
  WindowSample(id: 1, frame: CGRect(x: -600, y: 60, width: 500, height: 500)),
  WindowSample(id: 2, frame: CGRect(x: 100, y: 60, width: 500, height: 500)),
  WindowSample(id: 3, frame: CGRect(x: 200, y: 60, width: 500, height: 500)),
]

extension MoveBatch {
  func apply(backend: WindowBackend, journal: Journal) throws {
    _ = try apply(connect: { _ in backend }, journal: journal, lease: PassLease())
  }
}

final class Fake: WindowBackend, Journal {
  var saved = RecoveryRecord()
  var frames = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0.frame) })
  var failMove: UInt32?
  /// The smallest widths that windows accept.
  var minimums: [UInt32: CGFloat] = [:]
  /// Windows that are open but must never be written.
  var excluded: [UInt32: Exclusion] = [:]
  var moved: [UInt32] = []
  var moves: Int { moved.count }
  func exclusion(_ id: UInt32) throws -> Exclusion? { excluded[id] }
  func frame(_ id: UInt32) throws -> CGRect { try #require(frames[id]) }
  func move(_ id: UInt32, to frame: CGRect, within area: CGRect?) throws {
    moved.append(id)
    if id == failMove { throw Failure.failed }
    var frame = frame
    frame.size.width = max(frame.width, minimums[id] ?? 0)
    frames[id] = frame
  }
  func load() throws -> RecoveryRecord { saved }
  func save(_ record: RecoveryRecord) throws {
    saved = record
  }
}

extension Moves {
  /// For tests in which no window is too tall.
  static func restore(
    _ record: RecoveryRecord, displays: [Display], connect: Connect, journal: Journal
  ) throws -> [Unrestored] {
    var shortened: [Shortened] = []
    let left = try restore(
      record, displays: displays, connect: connect, journal: journal, shortened: &shortened)
    #expect(shortened.isEmpty)
    return left
  }

  /// One backend for everything, every display connected. Throws the first reason, if any.
  static func restore(
    _ record: RecoveryRecord, backend: WindowBackend, journal: Journal
  ) throws {
    let everywhere = Display(id: 0, area: CGRect(x: -5000, y: -5000, width: 10000, height: 10000))
    let unrestored = try restore(
      record, displays: [everywhere], connect: { _ in backend }, journal: journal)
    let errors = unrestored.flatMap(\.errors)
    func isExcluded(_ error: any Error) -> Bool {
      if case MoveError.excluded = error { true } else { false }
    }
    if let error = errors.first(where: { !isExcluded($0) }) ?? errors.first { throw error }
  }
}

extension RecoveryRecord {
  /// Entries of every process.
  var originals: [WindowSample] { sessions.flatMap(\.originals) }
}

/// macOS clips a resize at the bottom of the display, measured from the window's current position.
@Test func tallTargetSurvivesResizeClippingAtOldPosition() throws {
  let bottom: CGFloat = 0
  var frame = CGRect(x: 3773, y: -1194, width: 420, height: 292)
  let target = CGRect(x: 2776, y: -1401, width: 843, height: 1393)
  try Moves.place(
    target,
    resize: { size in
      frame.size = CGSize(width: size.width, height: min(size.height, bottom - frame.minY))
    },
    reposition: { frame.origin = $0 })
  #expect(frame == target)
}

/// macOS clips a resize one point above the Dock or the bottom of the display, measured from the
/// window's current position, and keeps windows below the menu bar.
private final class Clipping: WindowBackend, Journal {
  let display: Display
  var window: CGRect
  var saved: RecoveryRecord
  var positions: [CGPoint] = []
  var shortened: [Shortened] = []
  /// An app that keeps its windows lower than macOS would.
  var limit = CGFloat.infinity

  init(_ display: Display, window: CGRect, original: CGRect) {
    self.display = display
    self.window = window
    saved = RecoveryRecord([
      Session(process: key, originals: [WindowSample(id: 1, frame: original)])
    ])
  }

  var steps: [String] { ["a step"] }
  func exclusion(_ id: UInt32) throws -> Exclusion? { nil }
  func frame(_ id: UInt32) throws -> CGRect { window }
  func move(_ id: UInt32, to frame: CGRect, within area: CGRect?) throws {
    try Moves.place(
      frame, within: area,
      resize: { size in
        let room = display.area.maxY - 1 - window.minY
        window.size = CGSize(width: size.width, height: min(size.height, room, limit))
      },
      reposition: {
        positions.append($0)
        window.origin = CGPoint(x: $0.x, y: max($0.y, display.area.minY))
      })
  }
  func load() throws -> RecoveryRecord { saved }
  func save(_ record: RecoveryRecord) throws { saved = record }

  func restore() throws -> [any Error] {
    // The lease wraps the backend during a session and has to pass the area on.
    try Moves.restore(
      saved, displays: [display],
      connect: { _ in LeasedBackend(self, lease: PassLease()) }, journal: self,
      shortened: &shortened
    ).flatMap(\.errors)
  }
}

private let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)
private let withoutDock = Display(
  id: 1, area: CGRect(x: 0, y: 34, width: 1512, height: 948), bounds: laptop)
private let withDock = Display(
  id: 1, area: CGRect(x: 0, y: 34, width: 1512, height: 890), bounds: laptop)

/// Seen twice with the same terminal. It first hung off the bottom of its display and came back 517
/// points tall. Later it reached 7 points below the top of the Dock and came back 881 points tall
/// instead of 888. Its entry was never retired and tiling could not start again.
@Test(arguments: [
  (withoutDock, CGRect(x: -52, y: 465, width: 1506, height: 888)),
  (withDock, CGRect(x: 6, y: 43, width: 1506, height: 888)),
])
func aWindowBelowTheUsableAreaIsRestoredWhole(_ display: Display, _ original: CGRect) throws {
  for start in [
    CGRect(x: 8, y: 42, width: 650, height: 492),
    CGRect(origin: original.origin, size: CGSize(width: 1506, height: 517)),
  ] {
    let backend = Clipping(display, window: start, original: original)
    #expect(try backend.restore().isEmpty)
    #expect(backend.window == original)
    #expect(backend.saved.isEmpty)
  }
}

/// macOS sets at most 889 of the 890 points that a zoomed window has.
@Test func aWindowThatFilledItsDisplayIsRestoredOnePointShort() throws {
  let backend = Clipping(
    withDock, window: CGRect(x: 8, y: 42, width: 650, height: 492), original: withDock.area)
  #expect(try backend.restore().isEmpty)
  #expect(backend.window == CGRect(x: 0, y: 34, width: 1512, height: 889))
  #expect(backend.saved.isEmpty)
}

/// The Dock moved to its display, so it no longer fits.
@Test func aWindowTallerThanItsDisplayIsRestoredAsTallAsPossible() throws {
  let original = CGRect(x: 0, y: 43, width: 700, height: 948)
  let got = CGRect(x: 0, y: 43, width: 700, height: 889)
  let backend = Clipping(
    withDock, window: CGRect(x: 8, y: 42, width: 650, height: 492), original: original)
  #expect(try backend.restore().isEmpty)
  #expect(backend.window == got)
  #expect(backend.saved.isEmpty)
  #expect(
    backend.shortened == [
      Shortened(process: key, original: original, frame: got, steps: ["a step"])
    ])
}

/// This much is macOS's doing only if the window is too tall. Here the detour failed, and accepting
/// that would hide it.
@Test func aWindowThatOnlyReachesTheDockIsNotRestoredIfItWouldFit() throws {
  let original = CGRect(x: 6, y: 43, width: 1506, height: 888)
  let got = CGRect(x: 6, y: 43, width: 1506, height: 881)
  let backend = Clipping(withDock, window: got, original: original)
  backend.limit = 881
  #expect(try backend.restore().count == 1)
  #expect(backend.shortened.isEmpty)
  #expect(backend.saved.originals.map(\.frame) == [original])
}

/// More height was to be had, so the app may still take it later.
@Test func aWindowThatStaysTooShortKeepsItsEntryAndSaysWhy() throws {
  let original = CGRect(x: 0, y: 34, width: 700, height: 948)
  let backend = Clipping(
    withDock, window: CGRect(x: 8, y: 42, width: 650, height: 492), original: original)
  backend.limit = 600
  let errors = try backend.restore()
  #expect(backend.saved.originals.map(\.frame) == [original])
  #expect(backend.shortened.isEmpty)
  #expect(
    errors.map { "\($0)" } == [
      "A window should be 700 × 948 at (0, 34), but is 700 × 600 at (0, 34) after the move. The usable part of its display is 1512 × 890 at (0, 34), which is too short for this window. Steps: a step"
    ])
}

/// The title bar decides, since the rest can hang over another display.
@Test func theAreaIsThatOfTheDisplayWithTheTitleBar() {
  let below = Display(id: 2, area: CGRect(x: 0, y: 982, width: 1512, height: 900))
  let displays = [withDock, below]
  #expect(
    displays.area(holding: CGRect(x: 100, y: 900, width: 500, height: 900)) == withDock.area)
  #expect(displays.area(holding: CGRect(x: 100, y: 990, width: 500, height: 90)) == below.area)
  #expect(displays.area(holding: CGRect(x: 5000, y: 0, width: 500, height: 90)) == nil)
}

/// The detour is visible, so a window that fits never takes it.
@Test func aWindowInsideItsDisplayIsMovedOnce() throws {
  var positions: [CGPoint] = []
  let target = CGRect(x: 0, y: 500, width: 700, height: 481)
  try Moves.place(
    target, within: CGRect(x: 0, y: 0, width: 1512, height: 982), resize: { _ in },
    reposition: { positions.append($0) })
  #expect(positions == [target.origin])
}
