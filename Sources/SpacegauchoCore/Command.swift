import CoreGraphics

/// Everything the user can ask of a running session. Shortcuts, the menu bar and the window all send
/// these.
public enum Command: Hashable, Sendable {
  /// Focus the tile that way, also on the next display.
  case focus(Direction)
  /// In tree order, then the floats.
  case focusNext, focusPrevious
  /// Move the window that way, also onto the next display.
  case move(Direction)
  /// To another display. Focus goes with the window.
  case sendNext, sendPrevious
  case larger, smaller, balance
  /// Flip the outermost split of the display.
  case turn
  case fullscreen
  /// Lift a tile out of the layout, or put it back.
  case float
  /// Float, and refuse to be moved or tiled by other commands.
  case pin
  case layout(TileLayout)
  case nextLayout
  case gap(CGFloat)
  case widerGap, narrowerGap
  /// Stop tiling and restore the windows. It never waits in the queue.
  case stop

  /// Those a shortcut can be assigned to, in the order in which they are listed.
  public static let assignable: [Command] =
    Direction.allCases.map { .focus($0) } + [.focusNext, .focusPrevious]
    + Direction.allCases.map { .move($0) } + [
      .sendPrevious, .sendNext, .larger, .smaller, .balance, .turn, .fullscreen, .float, .pin,
      .nextLayout, .layout(.dwindle), .layout(.columns), .layout(.rows), .widerGap, .narrowerGap,
      .stop,
    ]

  /// Its name in the settings file. Independent of the labels in the UI.
  public var word: String {
    switch self {
    case .focus(let direction): "focus-\(direction.word)"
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
    case .float: "float"
    case .pin: "pin"
    case .layout(.dwindle): "layout-dwindle"
    case .layout(.columns): "layout-columns"
    case .layout(.rows): "layout-rows"
    case .nextLayout: "layout-next"
    case .gap: "gap"
    case .widerGap: "gap-wider"
    case .narrowerGap: "gap-narrower"
    case .stop: "stop"
    }
  }

  /// Whether raising a window is all it does. That cannot be undone by discarding a pass.
  var onlyFocuses: Bool {
    switch self {
    case .focus, .focusNext, .focusPrevious: true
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
  public var layout: TileLayout
  public var gap: CGFloat

  public init(layout: TileLayout = .dwindle, gap: CGFloat = 8) {
    self.layout = layout
    self.gap = gap
  }

  /// Returns false for a command that is not about these.
  @discardableResult
  public mutating func apply(_ command: Command) -> Bool {
    let gaps = SavedSettings.gaps
    switch command {
    case .layout(let new): layout = new
    case .nextLayout:
      let all = TileLayout.allCases
      layout = all[((all.firstIndex(of: layout) ?? 0) + 1) % all.count]
    case .gap(let new): gap = min(max(new, gaps.lowerBound), gaps.upperBound)
    case .widerGap: gap = min(gap + Self.gapStep, gaps.upperBound)
    case .narrowerGap: gap = max(gap - Self.gapStep, gaps.lowerBound)
    default: return false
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
    /// The window it was found to be about. A discarded pass may have moved focus since.
    public var subject: Int?
    /// When it first had to wait for an app.
    public var waitingSince: Duration?

    public init(id: UInt64, command: Command, subject: Int? = nil) {
      self.id = id
      self.command = command
      self.subject = subject
    }
  }

  /// Why a command changed nothing.
  public enum Refusal: String, Sendable {
    case noWindow = "no managed window has focus"
    case nothingThere = "nothing is that way"
    case noDisplay = "no other display shows a desktop"
    case floating = "the window floats"
    case pinned = "the window is pinned"
    case fullscreen = "Fullscreen Layout is on"
    case unchanged = "there is nothing to change"
  }

  public enum Outcome: Equatable, Sendable {
    case done
    case refused(Refusal)
    /// An app that it needs does not answer.
    case waiting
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

  /// Returns false if the queue is full, and then the command is dropped.
  @discardableResult
  public mutating func add(_ command: Command) -> Bool {
    // Only the last value counts.
    if case .gap = command, case .gap = entries.last?.command { entries.removeLast() }
    let isRepeated =
      entries.count >= Self.repeats
      && entries.suffix(Self.repeats).allSatisfy { $0.command == command }
    guard entries.count < Self.limit, !isRepeated else { return false }
    entries.append(Entry(id: nextID, command: command))
    nextID += 1
    return true
  }

  public mutating func clear() { entries = [] }

  /// Take over what a pass did with the entries it was given. Returns the commands given up on.
  ///
  /// The layout of a discarded pass is gone, so its commands stay, each for the window it was about.
  /// A window that it raised stays raised, so what only asked for that is complete.
  public mutating func settle(_ report: Automatic.Report, isDiscarded: Bool, at now: Duration)
    -> [Command]
  {
    var expired: [Command] = []
    let raised = report.focused != nil || report.focusFailure != nil
    entries = entries.compactMap { entry in
      guard let outcome = report.outcomes[entry.id] else { return entry }
      var entry = entry
      switch outcome {
      case .done, .refused:
        guard isDiscarded, !(raised && entry.command.onlyFocuses) else { return nil }
        entry.subject = report.subjects[entry.id] ?? entry.subject
      case .waiting:
        let since = entry.waitingSince ?? now
        guard now - since < Self.patience else {
          expired.append(entry.command)
          return nil
        }
        entry.waitingSince = since
      }
      return entry
    }
    return expired
  }
}
