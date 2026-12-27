# Learn Swift by following a window

Drag a window to the top-left corner. It takes a quarter of the display. Open a second window. Which empty space does it get?

Run this test from the repository root with Swift 6 on macOS 15 or later. It uses a fake desktop, so you can leave Azulejos closed.

```sh
scripts/test --filter theNextWindowFillsTheEmptyPlace
```

The Swift snippets below are excerpts. Follow their links to see the surrounding code.

## 1. Read the test as a user story

[SnapTests.swift](../Tests/AzulejosCoreTests/SnapTests.swift) sets up a 1200 × 800 point display with no gaps.

```swift
@Test(arguments: TileLayout.allCases)
func theNextWindowFillsTheEmptyPlace(_ layout: TileLayout) throws {
  let world = try desk(1, layout: layout)
  try take(1, to: 0, 0, world)
  world.open(2, in: one, at: home(2))
  try world.settle()
  #expect(world.frame(2) == right, "The largest")
  #expect(world.frame(1) == CGRect(x: 0, y: 0, width: 600, height: 400))
```

**Window 2 gets the entire right half.** That leaves a smaller opening below window 1. The next few lines of the test open window 3 there.

```text
After the drag       After opening 2      After opening 3
+-------+-------+    +-------+-------+    +-------+-------+
|   1   |       |    |   1   |       |    |   1   |       |
+-------+ empty |    +-------+   2   |    +-------+   2   |
| empty |       |    | empty |       |    |   3   |       |
+-------+-------+    +-------+-------+    +-------+-------+
```

- `@Test(arguments:)` runs the function once per layout. `TileLayout` conforms to `CaseIterable`, so Swift supplies `allCases` for Dwindle, Columns, Rows, Main and Stacked.
- `let` fixes the reference to [World](../Tests/AzulejosCoreTests/World.swift). It's a class, so methods can still change the simulated desktop.
- `throws` lets the test pass an error to the test runner. `try` marks each call that can throw. `#expect` checks a result.

Now trace what happens inside `settle()`. Each pass reads windows, updates the layout and applies any moves. A drag and a new window can each trigger several passes.

## 2. Decide when to read

The [package](../Package.swift) splits the work in two. **Azulejos** owns the SwiftUI controls, AppKit events and macOS Accessibility (AX) calls. **AzulejosCore** decides what to do with the values it receives. The test supplies those values itself.

In [Manager.swift](../Sources/Azulejos/Manager.swift), look for this property.

```swift
private let screens: @MainActor () -> [Display]
```

Read the type from left to right. This function runs on the main actor, takes no arguments and returns an array of displays. The manager captures screen geometry there. A worker makes synchronous AX calls so a slow app won't block the UI. Native handles stay on the worker.

An event asks [ObservationSchedule](../Sources/AzulejosCore/ObservationSchedule.swift) for a fresh read. The schedule groups bursts of events and pauses during sleep or lock. [Automatic](../Sources/AzulejosCore/Automatic.swift) reads each due app. If a layout change would move a window from another app, it reads that app in the same pass before writing.

## 3. Identify the window

[WindowTracker](../Sources/AzulejosCore/WindowTracker.swift) distinguishes three identities.

| Identity | What it answers |
| --- | --- |
| Process ID and launch time | Is this the same run of the app? |
| Physical window ID | Which window can AX move now? |
| Logical slot | Which place in the layout belongs to it? |

Why keep a slot? Changing tabs can change the physical ID. In the [Ghostty replay](../Tests/AzulejosCoreTests/ReplayTests.swift), window 101 becomes 102. The test checks the slots after every observation and the binding at the end.

```swift
#expect(tracker.slots.map(\.id) == [1])
#expect(tracker.slots.first?.binding?.id == 102)
```

`map(\.id)` collects one ID per slot. Each `?.` stops the lookup and returns `nil` if that value is absent. A slot can temporarily have no binding.

A unique focused replacement at matching geometry can inherit the missing slot when tab matching is enabled. An incomplete read never counts as a close. Normally the fourth spaced complete miss retires the slot. A minimized window [keeps its slot](architecture.md#excluded-windows) while its neighbors use the space.

## 4. Turn the drag into a layout

[Arrangement.swift](../Sources/AzulejosCore/Arrangement.swift) stores the layouts in a dictionary.

```swift
public internal(set) var tilings: [Home: Tiling] = [:]
```

`[:]` starts empty. Each `Home` combines a display ID and a macOS Space ID. It conforms to `Hashable` so it can serve as a key. Other modules can read the dictionary. Only the core can assign to it. Spaces on the same display share a layout preference but keep separate trees.

[Gesture](../Sources/AzulejosCore/Gesture.swift) compares the observed frame with the last placement and checks recent mouse activity. The pointer at the top-left corner selects a quarter. [Snap.swift](../Sources/AzulejosCore/Snap.swift) represents the possible targets with an enum.

```swift
public enum Snap: Equatable, Sendable {
  case half(Direction)
  /// At the left or right, and at the top or bottom.
  case quarter(Direction, Direction)
  case whole
}
```

Each case carries exactly the directions it needs. For example, `.quarter(.left, .up)` carries two. `Equatable` allows comparison with `==`. `Sendable` means the value can safely cross concurrency boundaries.

Keyboard and menu actions enter through the [command queue](../Sources/AzulejosCore/Command.swift). [CarryOut](../Sources/AzulejosCore/CarryOut.swift) applies them in order after pointer edits. A focus command changes which window to raise after placement. A [float](architecture.md#floats) can snap independently without dividing the tiled area.

## 5. Calculate the rectangles

[Tiling](../Sources/AzulejosCore/Tiling.swift) keeps a weighted split tree and learned size limits. In the diagram the root splits left from right. The left child splits top from bottom. Empty leaves have negative IDs, so they occupy space until a new window fills the largest opening.

Look at the start of the tree edit in [Snap.swift](../Sources/AzulejosCore/Snap.swift).

```swift
public mutating func snap(_ slot: Int, to part: Snap) -> Bool {
  guard slots.contains(slot), part != .whole else { return false }
  var rest = self
```

Unlike `World`, `LayoutTree` is a struct. Assigning `self` to `rest` gives the method an independent value to edit. `mutating` allows the method to change the original tree too. The `guard` exits early if the slot is missing or the request belongs to `Tiling`, which handles whole-area snaps.

Here's the entire public frame calculation in [LayoutTree.swift](../Sources/AzulejosCore/LayoutTree.swift).

```swift
public func frames(in room: Room) -> [TileFrame] { places(in: room).filter { $0.slot >= 0 } }
```

[Room](../Sources/AzulejosCore/Room.swift) accounts for usable space and gaps. `places` computes every rectangle. `filter` runs the closure in braces on each result. `$0` is the current result. Keeping only nonnegative IDs explains how the right half can stay empty without generating a move.

## 6. Move, verify and recover

[MoveBatch](../Sources/AzulejosCore/MoveBatch.swift) checks the saved record, process identities, displays and current frames. It prepares a copy of the record with any new originals, then checks that the pass is still valid.

```swift
try lease.check()
if saved != record { try journal.save(saved) }
```

If either call throws, execution leaves this path before the first move. The [Journal protocol](../Sources/AzulejosCore/Recovery.swift) lets the same code use [FileJournal](../Sources/AzulejosCore/FileJournal.swift) in Azulejos and an in-memory record in tests.

After each write the backend reads the frame back. If an app enforces a minimum size, the core can adjust the layout. If a move fails, the batch tries to undo that app's moves. Two different frames matter here.

- **Undo a failed pass** returns window 1 to its position just before that pass, perhaps the top-left quarter.
- **Stop or quit** tries to restore the first frame saved before tiling. Unconfirmed entries stay on disk for [recovery](architecture.md#restoration).

## Try a failure

Run the [rollback test](../Tests/AzulejosCoreTests/MultiAppTests.swift) and the tab replay.

```sh
scripts/test --filter anAppWhoseMovesFailIsUndoneThenSetAside
scripts/test --filter ghosttyReplayPreservesSlot
```

Find `stuck = [12]`. Window 12 refuses every move. Why does the test check both `world.frame(11)` and `world.record`? The first checks that the earlier move of the same app was undone. The second checks that this app left no recovery work behind, while the other app stays tiled.

Continue with [design choices](design.md), the [full pass and failure rules](architecture.md#one-pass) or the [macOS observations behind them](macos-behavior.md).
