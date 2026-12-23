import CoreGraphics
import Foundation
import Testing

@testable import SpacegauchoCore

/// SplitMix64. The same seed gives the same sequence on every machine.
private struct Dice: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
  mutating func roll(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &self) }
  mutating func chance(_ sides: Int) -> Bool { roll(1...sides) == 1 }
  mutating func pick<T>(_ values: [T]) -> T { values[roll(0...values.count - 1)] }
}

private struct Broken: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

private func demand(_ condition: Bool, _ reason: String) throws {
  if !condition { throw Broken(reason) }
}

private let arrangements: [WorkspaceDisplays] = {
  let portrait = WorkspaceDisplays.Member(
    key: Screens.c, display: Display(id: 30, area: box(-900, -300, 900, 1440)))
  let mirror = Screens.member(Screens.b, x: 0, id: 12)
  return [
    .none, Screens.one, Screens.two, Screens.two, Screens.three,
    WorkspaceDisplays([Screens.first, Screens.second], main: Screens.b)!,
    WorkspaceDisplays([Screens.second, portrait], main: Screens.c)!,
    WorkspaceDisplays([Screens.first, Screens.second, portrait], main: Screens.a)!,
    WorkspaceDisplays([Screens.first, mirror], main: Screens.a)!,
  ]
}()

/// Check the state against the list of open slots, which the test keeps itself.
private func inspect(_ model: WorkspaceModel, holding open: Set<Int>, floats: Set<Int>) throws {
  if let problem = model.problem { throw Broken(problem) }
  let owned = model.workspaces.flatMap(\.slots)
  try demand(owned.count == open.count, "a slot is lost or has two owners")
  try demand(Set(owned) == open, "slots \(owned.sorted()) are not \(open.sorted())")
  try demand(
    Set(model.workspaces.flatMap(\.floats).map(\.slot)) == floats, "tiles and floats are mixed up")

  let plan = model.plan()
  let members = model.displays.members
  try demand(plan.screens.map(\.display) == members.map(\.key), "a display shows nothing")
  try demand(
    Set(plan.screens.map(\.workspace)).count == members.count, "a workspace is on two displays")
  try demand((plan.visible + plan.hidden).sorted() == open.sorted(), "visible and hidden")
  if model.mode == .onePerDisplay, !members.isEmpty {
    try demand(plan.hidden.isEmpty, "a slot is hidden in One per display")
  }
  for (screen, member) in zip(plan.screens, members) {
    try demand(model.display(of: screen.workspace) == member.key, "shown away from its display")
    for tile in screen.tiles {
      try demand(member.display.area.contains(tile.frame), "tile \(tile) leaves its display")
    }
    let whole = screen.tiles.reduce(CGRect.null) { $0.union($1.frame) }
    try demand(whole.isNull || whole == member.display.area, "tiles do not fill the display")
  }

  try demand((plan.focus == nil) == members.isEmpty, "focus without a display, or none")
  if let focus = plan.focus {
    let screen = plan.screens.first { $0.workspace == focus.workspace }
    try demand(screen?.display == focus.display, "focus is not on screen")
    let there = (screen?.tiles.map(\.slot) ?? []) + (screen?.floats.map(\.slot) ?? [])
    try demand(focus.slot.map(there.contains) ?? there.isEmpty, "focus is not on a visible slot")
  }

  // Everything but learned minimum sizes survives a restart.
  var kept = model
  for index in kept.all.indices { kept.all[index].tiling.minimums = [:] }
  var restored = try JSONDecoder().decode(
    WorkspaceModel.self, from: try JSONEncoder().encode(model))
  restored.connect(model.displays)
  restored.gaps = model.gaps
  restored.layout = model.layout
  let (shapes, expected) = (restored.all.map(\.tiling.tree), kept.all.map(\.tiling.tree))
  try demand(shapes == expected, "a tree is lost in saving")
  try demand(restored.history == kept.history, "history is lost in saving")
  try demand(restored.workspaces.map(\.id) == kept.workspaces.map(\.id), "order lost in saving")
  try demand(restored.workspaces.map(\.floats) == kept.workspaces.map(\.floats), "floats lost")
  try demand(restored.workspaces.map(\.recency) == kept.workspaces.map(\.recency), "focus lost")
}

@Test(arguments: 0..<200 as Range<UInt64>)
func longRandomSessionsNeverLoseASlot(seed: UInt64) throws {
  var dice = Dice(state: seed)
  var model = WorkspaceModel(mode: dice.pick(WorkspaceMode.allCases))
  var open: Set<Int> = []
  var floats: Set<Int> = []
  var next = 1
  var log: [String] = []
  let letters = ["A", "M", "Z"].map { WorkspaceName($0)! }

  do {
    for _ in 0..<150 {
      let slot = open.isEmpty ? 0 : dice.pick(open.sorted())
      // Also identities that are dormant or unknown.
      let id = WorkspaceID(raw: dice.roll(1...model.nextID))
      let display = dice.pick([Screens.a, Screens.b, Screens.c])
      let step = dice.roll(0...19)
      log.append("\(step) slot \(slot) workspace \(id.raw) display \(display.uuid)")
      switch step {
      case 0, 1:
        let new = Array(next...next + dice.roll(0...2))
        next += new.count
        let floating = dice.chance(4)
        if model.insert(new, into: dice.chance(2) ? id : nil, floating: floating) {
          open.formUnion(new)
          if floating { floats.formUnion(new) }
        }
      case 2:
        let gone = open.filter { $0 == slot || $0 % 11 == 0 }
        model.remove(gone)
        open.subtract(gone)
        floats.subtract(gone)
      case 3:
        if model.replace(slot, with: next) {
          open.remove(slot)
          open.insert(next)
          if floats.remove(slot) != nil { floats.insert(next) }
          next += 1
        }
      case 4, 5: model.show(id)
      case 6: model.showPrevious()
      case 7: model.show(dice.pick(Step.allCases))
      case 8: model.focus(slot)
      case 9: model.send(slot, to: id, beside: open.randomElement(using: &dice))
      case 10: model.send(slot, toDisplay: display)
      case 11: model.move(id, toDisplay: display)
      case 12: model.assign(id, to: dice.pick([.main, .secondary, .display(display)]))
      case 13:
        let frame = box(CGFloat(dice.roll(-500...2500)), CGFloat(dice.roll(-300...900)), 400, 300)
        if model.float(slot, at: dice.chance(2) ? frame : nil) { floats.insert(slot) }
        model.moveFloat(slot, to: frame)
      case 14: if model.retile(slot) { floats.remove(slot) }
      case 15:
        let points = dice.roll(-200...200)
        let direction = dice.pick(Direction.allCases)
        model.edit(id) { tiling, room in
          tiling.isFullscreen = points > 150
          tiling.resize(slot, by: points, in: room)
          _ = tiling.move(slot, toward: direction, in: room)
        }
      case 16: model.enable(letters: Set(letters.filter { _ in dice.chance(2) }))
      case 17:
        model.setOrder(letters.shuffled(using: &dice) + WorkspaceName.numbers)
        model.layout = dice.pick(TileLayout.allCases)
      case 18:
        // A change that is taken back at once, in any state.
        let before = model
        model.connect(dice.pick(arrangements))
        try inspect(model, holding: open, floats: floats)
        model.connect(before.displays)
        // Slots that are guests already may find another host, so that is no way back.
        let hasGuests = before.all.contains {
          $0.isDormant && $0.mode == .onePerDisplay && !$0.isEmpty && before.mode == $0.mode
        }
        if before.displays != .none, !hasGuests {
          // A display seen for the first time leaves an empty workspace of its own behind.
          let after = model.workspaces.filter { before[$0.id] != nil }
          try demand(after.map(\.id) == before.workspaces.map(\.id), "other workspaces")
          try demand(
            model.plan().focus == before.plan().focus || before.plan().focus?.slot == nil,
            "focus did not return \(String(describing: model.plan().focus)) was \(String(describing: before.plan().focus)) \(before.history) "
          )
          for (new, old) in zip(after, before.workspaces) {
            try demand(new.floats == old.floats || before.mode == .onePerDisplay, "floats moved")
            try demand(
              Set(new.slots) == Set(old.slots), "slots did not return \(new.slots) was \(old.slots)"
            )
            try demand(
              new.tiling.tree == old.tiling.tree,
              "a tree did not return")
            try demand(new.recency == old.recency, "the focus order did not return")
          }
        }
        if dice.chance(2) { model.connect(dice.pick(arrangements)) }
      default: model.setMode(dice.pick(WorkspaceMode.allCases))
      }
      try inspect(model, holding: open, floats: floats)
    }
  } catch {
    Issue.record("seed \(seed), step \(log.count)\n\(error)\n\(log.joined(separator: "\n"))")
  }
}
