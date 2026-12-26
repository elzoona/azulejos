import CoreGraphics

/// Everything the user can ask of a running session. Shortcuts, the menu bar and the window all send
/// these.
public enum Command: Hashable, Sendable {
  /// Focus the tile that way, also on the next display.
  case focus(Direction)
  /// A menu selection names both the logical slot and the exact binding the user saw.
  case focusWindow(slot: Int, process: ProcessIdentity, window: UInt32)
  /// Float or tile exactly this window, whatever has focus. It says which, so a repeat changes nothing.
  case floatWindow(slot: Int, process: ProcessIdentity, window: UInt32, floats: Bool)
  /// In tree order, then the floats.
  case focusNext, focusPrevious
  /// Move the window that way, also onto the next display.
  case move(Direction)
  /// To another display. Focus goes with the window.
  case sendNext, sendPrevious
  case larger, smaller, balance
  /// Flip the outermost split of the display.
  case turn
  /// Give the display with focus the Fullscreen layout, or the one it had before that.
  case fullscreen
  /// Swap the window with the main one of its display.
  case makeMain
  /// Take a window out of the layout, or put it back.
  case float
  /// Arrange the display that has focus this way.
  case layout(TileLayout)
  case nextLayout
  /// The same for the display with this key. Nil makes it follow the default again.
  case displayLayout(String, TileLayout?)
  /// For all displays without a layout of their own, also those that are connected later.
  case defaultLayout(TileLayout)
  case gap(CGFloat)
  /// Make the first window of this app the main one, with this many percent. Nil takes it off the list.
  case mainApp(String, Int?)
  case widerGap, narrowerGap
  /// Read the settings file again. The host does it, also while nothing is tiled.
  case reload
  /// Stop tiling and restore the windows. It never waits in the queue.
  case stop

  /// Those a shortcut can be assigned to, in the order in which they are listed.
  public static let assignable: [Command] =
    Direction.allCases.map { .focus($0) } + [.focusNext, .focusPrevious]
    + Direction.allCases.map { .move($0) } + [
      .sendPrevious, .sendNext, .larger, .smaller, .balance, .turn, .fullscreen, .makeMain, .float,
      .nextLayout, .layout(.dwindle), .layout(.columns), .layout(.rows), .layout(.main),
      .layout(.stacked), .widerGap, .narrowerGap, .reload, .stop,
    ]

  /// Its name in the settings file. Independent of the labels in the UI.
  public var word: String {
    switch self {
    case .focus(let direction): "focus-\(direction.word)"
    case .focusWindow: "focus-window"
    case .floatWindow: "float-window"
    case .focusNext: "focus-next"
    case .focusPrevious: "focus-previous"
    case .move(let direction): "move-\(direction.word)"
    case .sendNext: "send-next-display"
    case .sendPrevious: "send-previous-display"
    case .larger: "larger"
    case .smaller: "smaller"
    case .balance: "balance"
    case .turn: "turn"
    case .fullscreen: "fullscreen-layout"
    case .makeMain: "make-main"
    case .float: "float"
    case .layout(.dwindle): "layout-dwindle"
    case .layout(.columns): "layout-columns"
    case .layout(.rows): "layout-rows"
    case .layout(.main): "layout-main"
    case .layout(.stacked): "layout-stacked"
    case .layout(.fullscreen): "layout-fullscreen"
    case .nextLayout: "layout-next"
    case .displayLayout: "layout-display"
    case .defaultLayout: "layout-default"
    case .gap: "gap"
    case .mainApp: "main-app"
    case .widerGap: "gap-wider"
    case .narrowerGap: "gap-narrower"
    case .reload: "reload-settings"
    case .stop: "stop"
    }
  }

  /// Whether it changes `LayoutSettings` whatever has focus. The host has saved such a change already,
  /// so the session must never lose it. Without a default here, a new command has to decide.
  var isSetting: Bool {
    switch self {
    case .displayLayout, .defaultLayout, .gap, .widerGap, .narrowerGap, .mainApp: true
    // `layout`, `nextLayout` and `fullscreen` are about the display with focus.
    case .focus, .focusWindow, .floatWindow, .focusNext, .focusPrevious, .move, .sendNext,
      .sendPrevious, .larger,
      .smaller, .balance, .turn, .fullscreen, .makeMain, .float, .layout, .nextLayout,
      .reload, .stop:
      false
    }
  }

  /// Whether carrying it out can change `LayoutSettings`, also if a pass has to say for which display.
  var changesSettings: Bool {
    switch self {
    case .layout, .nextLayout, .fullscreen: true
    default: isSetting
    }
  }

  /// The host carries it out itself, so it is never in a queue.
  var isForHost: Bool { self == .reload || self == .stop }

  /// Whether it says which window it is for, so focus has no part in it.
  var namesWindow: Bool {
    switch self {
    case .focusWindow, .floatWindow: true
    default: false
    }
  }

  /// Whether raising a window is all it does. That cannot be undone by discarding a pass.
  var onlyFocuses: Bool {
    switch self {
    case .focus, .focusWindow, .focusNext, .focusPrevious: true
    default: false
    }
  }
}

extension Direction {
  var word: String {
    switch self {
    case .left: "left"
    case .right: "right"
    case .up: "up"
    case .down: "down"
    }
  }
}

/// What the layout commands change. The host applies them at once, so its controls never lag, and a
/// pass applies them again in the order in which they were sent.
public struct LayoutSettings: Equatable, Sendable {
  public static let gapStep: CGFloat = 2
  /// For displays without one of their own.
  public var layout: TileLayout
  /// Those that the user chose, by the key of the display. All its Spaces share it.
  public var layouts: [String: TileLayout]
  /// What displays with the Fullscreen layout had before. One that followed the default is missing.
  var before: [String: TileLayout] = [:]
  /// The same for the default.
  var usualBefore: TileLayout?
  public var gap: CGFloat
  /// The order of `nextLayout`. Tests that repeat recorded sessions leave out later layouts.
  var cycle = TileLayout.allCases
  /// The apps for the Main layout with their percent. See `MainRule`.
  public private(set) var mainApps: [String: Int]

  public init(
    layout: TileLayout = .dwindle, layouts: [String: TileLayout] = [:], gap: CGFloat = 8,
    mainApps: [String: Int] = [:]
  ) {
    self.layout = layout
    self.layouts = layouts
    self.gap = gap
    self.mainApps = [:]
    for app in mainApps.keys.sorted() { apply(.mainApp(app, mainApps[app])) }
  }

  public func layout(of display: Display) -> TileLayout { layouts[display.key] ?? layout }

  /// The default, or what it was before Fullscreen.
  private var usual: TileLayout { layout == .fullscreen ? usualBefore ?? .dwindle : layout }

  /// The layout of the tiles that the Fullscreen layout covers, and otherwise the one of the display.
  func beneath(_ display: Display) -> TileLayout {
    let own = layouts[display.key]
    return (own == .fullscreen ? before[display.key] : own == nil ? usual : own) ?? usual
  }

  /// What `layout`, `nextLayout` and `fullscreen` mean for this display. Others stay as they are.
  func resolve(_ command: Command, on display: Display) -> Command {
    switch command {
    case .layout(let new): return .displayLayout(display.key, new)
    case .nextLayout:
      let next = ((cycle.firstIndex(of: layout(of: display)) ?? 0) + 1) % cycle.count
      return .displayLayout(display.key, cycle[next])
    case .fullscreen:
      guard layout(of: display) == .fullscreen else {
        return .displayLayout(display.key, .fullscreen)
      }
      // Without an own one before it followed the default, unless that is Fullscreen too.
      let old = before[display.key] ?? (layout == .fullscreen ? usual : nil)
      return .displayLayout(display.key, old)
    default: return command
    }
  }

  /// Returns false for a command that is not about these, or that a pass has to resolve first.
  @discardableResult
  public mutating func apply(_ command: Command) -> Bool {
    let gaps = SavedSettings.gaps
    switch command {
    case .displayLayout(let display, let new):
      if new != .fullscreen {
        before[display] = nil
      } else if layouts[display] != .fullscreen {
        before[display] = layouts[display]
      }
      layouts[display] = new
    case .defaultLayout(let new):
      if new != .fullscreen {
        usualBefore = nil
      } else if layout != .fullscreen {
        usualBefore = layout
      }
      layout = new
    case .gap(let new): gap = min(max(new, gaps.lowerBound), gaps.upperBound)
    case .widerGap: gap = min(gap + Self.gapStep, gaps.upperBound)
    case .narrowerGap: gap = max(gap - Self.gapStep, gaps.lowerBound)
    case .mainApp(let app, let percent):
      let range = SavedSettings.mainPercents
      mainApps[app.lowercased()] = percent.map {
        min(max($0, range.lowerBound), range.upperBound)
      }
    default:
      assert(!command.isSetting, "A setting has to change something here")
      return false
    }
    return true
  }
}

/// Commands that no pass has completed yet, in order. A command leaves it exactly once: when a pass
/// that carried it out counts, when it turns out to mean nothing, or when it has waited too long.
public struct CommandQueue: Sendable {
  public struct Entry: Equatable, Sendable {
    public let id: UInt64
    public let command: Command
    /// When the user gave it, on the clock of the passes.
    public let givenAt: Duration
    /// What it was found to be about by the first pass that got to it. Focus may have moved since.
    var origin: Origin?
    public var subject: Int? { origin?.slot }
  }

  struct Origin: Equatable, Sendable {
    /// Nil if no managed window had focus, or if its app did not say which one.
    var slot: Int?
    /// The app that had the keyboard, and the window in front of all others. They have to do while an
    /// app that never answered does not say which window it is.
    let app: ProcessIdentity?
    let window: UInt32?
  }

  /// Why a command changed nothing.
  public enum Refusal: String, Sendable {
    case noWindow = "no managed window has focus"
    case unavailable = "its window is no longer available"
    case nothingThere = "nothing is that way"
    case noDisplay = "no other display shows a desktop"
    case floating = "the window floats"
    case fixedSize = "the window cannot be resized, so it only floats"
    case fullscreen = "the layout of this display is Fullscreen"
    case noMain = "the layout of this display has no main window"
    case stacked = "stacked windows all have the same size"
    case unchanged = "there is nothing to change"
  }

  public enum Outcome: Equatable, Sendable {
    case done
    case refused(Refusal)
    /// An app that it needs does not answer.
    case waiting
    /// It is too old, or it was meant for what a command before it would have led to.
    case givenUp

    /// It never got to its window, so nobody knows what the commands behind it were meant for. Any
    /// other refusal leaves focus where the user sees it, as at the last window of a held key.
    var losesFollowers: Bool { self == .givenUp || self == .refused(.unavailable) }
  }

  /// All of them are carried out in one pass, so only a session that cannot run passes gets here.
  public static let limit = 32
  /// A held key sends one command over and over.
  public static let repeats = 8
  /// A command carried out later than this would surprise the user.
  public static let patience = Duration.seconds(5)

  public private(set) var entries: [Entry] = []
  private var nextID: UInt64 = 1

  public init() {}

  /// Returns false if the queue is full, and then the command is dropped. `now` is when it was given.
  @discardableResult
  public mutating func add(_ command: Command, at now: Duration) -> Bool {
    // Only the last value counts.
    switch (command, entries.last?.command) {
    case (.gap, .gap): entries.removeLast()
    case (.mainApp(let app, _), .mainApp(let last, _)) where app == last: entries.removeLast()
    default: break
    }
    let isRepeated =
      entries.count >= Self.repeats
      && entries.suffix(Self.repeats).allSatisfy { $0.command == command }
    guard entries.count < Self.limit, !isRepeated else { return false }
    entries.append(Entry(id: nextID, command: command, givenAt: now))
    nextID += 1
    return true
  }

  public mutating func clear() { entries = [] }

  /// Preserve explicit preferences, never a command whose subject may have changed.
  public mutating func discardWindowCommands() {
    entries.removeAll { !$0.command.isSetting }
  }

  /// All settings were replaced, so what waits to change the earlier ones is out of date.
  public mutating func discardSettings() {
    entries.removeAll { $0.command.changesSettings }
  }

  /// Take over what a pass did with the entries it was given. Returns the commands given up on.
  ///
  /// The layout of a discarded pass is gone, so its commands stay, each for the window it was about.
  /// A window that it raised stays raised, so what only asked for that is complete.
  public mutating func settle(_ report: Automatic.Report, isDiscarded: Bool) -> [Command] {
    var givenUp: [Command] = []
    let raised = report.focused != nil || report.focusFailure != nil
    // It may have been given while the pass ran, and then the pass did not know of it.
    var isBehindLost = false
    entries = entries.compactMap { entry in
      var entry = entry
      let outcome = report.outcomes[entry.id]
      switch outcome {
      case nil:
        guard isBehindLost, !entry.command.isSetting else { return entry }
        givenUp.append(entry.command)
        return nil
      case .givenUp where isDiscarded: return entry
      case .givenUp:
        givenUp.append(entry.command)
        isBehindLost = true
        return nil
      case .done, .refused:
        guard isDiscarded else {
          isBehindLost = isBehindLost || outcome?.losesFollowers == true
          return nil
        }
        if raised, entry.command.onlyFocuses { return nil }
      case .waiting: break
      }
      var origin = entry.origin ?? Origin(app: report.front.app, window: report.front.window)
      origin.slot = origin.slot ?? report.subjects[entry.id]
      entry.origin = origin
      return entry
    }
    return givenUp
  }
}
