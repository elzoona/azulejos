@testable import AzulejosCore

/// What a random session can draw. A seed only repeats the session it was recorded for while it draws
/// from the same lists, so a new layout or command never goes into `recorded`. It gets seeds of its own.
struct Choices {
  let layouts: [TileLayout]
  let commands: [Command]
  /// Those that are pressed between passes when a session is interrupted.
  let pressed: [Command]

  /// Those of 2026-12-25, before the Main layout.
  static let recorded = Choices(
    layouts: [.dwindle, .columns, .rows],
    commands: [
      .focus(.left), .focus(.right), .focus(.up), .focus(.down), .focusNext, .focusPrevious,
      .move(.left), .move(.right), .move(.up), .move(.down), .sendPrevious, .sendNext, .larger,
      .smaller, .balance, .turn, .fullscreen, .float, .nextLayout, .layout(.dwindle),
      .layout(.columns), .layout(.rows), .widerGap, .narrowerGap,
    ], pressed: beforeStacked)
  /// Later on 2026-12-25, before the Stacked layout. Main is drawn more often, because it is what these
  /// seeds are for.
  static let withMain = Choices(
    layouts: [.dwindle, .columns, .rows, .main, .main, .main],
    commands: beforeStacked + [.layout(.main), .makeMain, .makeMain], pressed: beforeStacked)
  /// Those of 2026-12-26, before Fullscreen was a layout. Stacked is drawn more often.
  static let withStacked = Choices(
    layouts: [.dwindle, .columns, .rows, .main] + Array(repeating: .stacked, count: 6),
    commands: assignable + [.layout(.stacked), .layout(.stacked)], pressed: assignable)
  /// All there are now, and Fullscreen more often.
  static let current = Choices(
    layouts: TileLayout.allCases + [.fullscreen, .fullscreen],
    commands: assignable + [.fullscreen, .fullscreen, .layout(.fullscreen)], pressed: assignable)

  private static let assignable = Command.assignable.filter { !$0.isForHost }
  private static let beforeStacked: [Command] =
    Direction.allCases.map { .focus($0) } + [.focusNext, .focusPrevious]
    + Direction.allCases.map { .move($0) } + [
      .sendPrevious, .sendNext, .larger, .smaller, .balance, .turn, .fullscreen, .makeMain, .float,
      .nextLayout, .layout(.dwindle), .layout(.columns), .layout(.rows), .layout(.main), .widerGap,
      .narrowerGap,
    ]
}
