@testable import AzulejosCore

/// What a random session can draw. A seed only repeats the session it was recorded for while it draws
/// from the same lists, so a new layout or command never goes into `recorded`. It gets seeds of its own.
struct Choices {
  let layouts: [TileLayout]
  let commands: [Command]

  /// Those of 2026-12-25, before the Main layout.
  static let recorded = Choices(
    layouts: [.dwindle, .columns, .rows],
    commands: [
      .focus(.left), .focus(.right), .focus(.up), .focus(.down), .focusNext, .focusPrevious,
      .move(.left), .move(.right), .move(.up), .move(.down), .sendPrevious, .sendNext, .larger,
      .smaller, .balance, .turn, .fullscreen, .float, .nextLayout, .layout(.dwindle),
      .layout(.columns), .layout(.rows), .widerGap, .narrowerGap,
    ])
  /// All there are now. Main is drawn more often, because it is what these seeds are for.
  static let current = Choices(
    layouts: TileLayout.allCases + [.main, .main],
    commands: Command.assignable.filter { !$0.isForHost } + [.layout(.main), .makeMain, .makeMain])
}
