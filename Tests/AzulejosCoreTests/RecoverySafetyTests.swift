import CoreGraphics
import Testing

@testable import Azulejos
@testable import AzulejosCore

private let homeFrame = CGRect(x: 80, y: 90, width: 500, height: 400)

@Test func discardedClosureKeepsTheOriginalUntilConfirmed() throws {
  let w = World()
  let p = app(1)
  w.open(1, in: p, at: homeFrame)
  try w.pass()
  let tile = try #require(w.frame(1))
  w.close(1, in: p)
  try w.pass()
  do { try w.pass(isDiscarded: true) } catch is Superseded {}
  #expect(w.engine.tracker.slots.count == 1)
  #expect(w.record[p].first?.frame == homeFrame)
  w.open(1, in: p, at: tile, home: homeFrame)
  try w.pass()
  try w.stop()
  #expect(w.frame(1) == homeFrame)
}

@Test func rejoiningAfterFailedReleaseSurvivesOneEmptyRead() throws {
  let w = World()
  let p = app(1)
  w.open(1, in: p, at: homeFrame)
  try w.pass()
  let tile = try #require(w.frame(1))
  w.apps[p]?.hidden = true
  try w.pass([], released: [p])
  #expect(w.record.count == 1)
  w.apps[p]?.hidden = false
  w.close(1, in: p)
  try w.pass()
  #expect(w.record[p].first?.frame == homeFrame)
  w.open(1, in: p, at: tile, home: homeFrame)
  try w.pass()
  try w.stop()
  #expect(w.frame(1) == homeFrame)
}

@Test func aSliverOnAnotherDisplayDoesNotPermitRestoration() throws {
  let w = World()
  let p = app(1)
  let old = CGRect(x: 80, y: -395, width: 500, height: 400)
  w.displays.append(Display(id: 3, area: CGRect(x: 0, y: -800, width: 1200, height: 800)))
  w.open(1, in: p, at: old)
  try w.pass()
  #expect(w.record.count == 1)
  let upper = w.displays.removeLast()
  let tile = w.frame(1)
  let left = try w.stop()
  #expect(left.first?.errors.first as? MoveError == .displayMissing(old))
  #expect(w.frame(1) == tile)
  #expect(w.record.count == 1)
  w.displays.append(upper)
  try w.stop()
  #expect(w.frame(1) == old)
  #expect(w.record.isEmpty)
}

@Test func writeChecksRespectSpaceMembershipEvenWithAnAXHandle() {
  let shown = Spaces.Shown(display: "Main", current: 1, desktops: [1, 2], fullscreen: [3])
  let located = Spaces.locate([(1, [1]), (2, [2]), (3, [3]), (4, [1, 2])], [shown])
  let unknown: Accessibility.Locations = ([:], [])
  for (id, expected) in [(UInt32(2), Exclusion.elsewhere), (3, .fullscreen), (4, .everywhere)] {
    #expect(
      Accessibility.writeExclusion(id, observed: located, current: unknown) { nil } == expected)
    #expect(
      Accessibility.writeExclusion(id, observed: unknown, current: located) { nil } == expected)
  }
  #expect(Accessibility.writeExclusion(1, observed: located, current: located) { nil } == nil)
  #expect(Accessibility.writeExclusion(1, observed: located, current: located) { .modal } == .modal)
}
