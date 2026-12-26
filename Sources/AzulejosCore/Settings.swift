import Foundation

/// What the menu shows of the windows.
public enum MenuWindows: String, CaseIterable, Sendable {
  /// Each with a button that floats or tiles it.
  case floats
  case names, hidden
}

/// What happens to the tiled windows when the app quits. Stop always restores them.
public enum QuitChoice: String, CaseIterable, Sendable {
  case restore
  /// They stay, and their originals wait on disk for the next session.
  case leave
}

public struct SavedSettings: Equatable, Sendable {
  public static let gaps: ClosedRange<CGFloat> = 0...48
  /// Less than half would not be the main window, and more leaves no useful stack.
  public static let mainPercents = 50...90
  public var arranged: LayoutSettings
  public var choice: AppChoice
  public var shortcuts: ShortcutSettings
  /// Entries of `mainApps` that mean nothing, as text. They are ignored, and stay in the file until
  /// the user changes them.
  public var badMainApps: [String: String]
  public var menuWindows: MenuWindows
  public var whenQuitting: QuitChoice
  public init(
    _ arranged: LayoutSettings = LayoutSettings(), choice: AppChoice = AppChoice(),
    shortcuts: ShortcutSettings = ShortcutSettings(), badMainApps: [String: String] = [:],
    menuWindows: MenuWindows = .floats, whenQuitting: QuitChoice = .restore
  ) {
    self.arranged = arranged
    self.choice = choice
    self.shortcuts = shortcuts
    self.badMainApps = badMainApps
    self.menuWindows = menuWindows
    self.whenQuitting = whenQuitting
  }
}

/// Which apps are tiled and which of them float. Apps are named by bundle identifier, whose case does not matter.
public struct AppChoice: Equatable, Sendable {
  /// Whether an app is tiled that the user did not decide about.
  public var newApps = true
  /// The decisions, which outlive the app and this process.
  public private(set) var decided: [String: Bool]
  /// Apps whose windows float when they are included.
  public private(set) var floating: Set<String>
  /// Small Apple utilities, which float until the user decides otherwise.
  public static let utilities: Set<String> = [
    "com.apple.calculator", "com.apple.digitalcolormeter", "com.apple.stickies",
  ]

  public init(
    newApps: Bool = true, included: [String] = [], excluded: [String] = [],
    floating: some Sequence<String> = AppChoice.utilities
  ) {
    self.newApps = newApps
    self.floating = Set(floating.map { $0.lowercased() })
    decided = [:]
    for id in included { self[id] = true }
    // An app in both lists is ignored.
    for id in excluded { self[id] = false }
  }

  public subscript(bundle: String) -> Bool {
    get { decided[bundle.lowercased()] ?? newApps }
    set { decided[bundle.lowercased()] = newValue }
  }

  /// Change the default. `states` is what apps have to be afterwards. A decision is added for one only
  /// if nothing else gives it that state, so that the file has no choices the user never made.
  public mutating func setDefault(_ newApps: Bool, keeping states: [String: Bool]) {
    self.newApps = newApps
    for (bundle, isIncluded) in states where self[bundle] != isIncluded {
      decided[bundle.lowercased()] = isIncluded == newApps ? nil : isIncluded
    }
  }

  public func floats(_ bundle: String) -> Bool { floating.contains(bundle.lowercased()) }
  public mutating func float(_ bundle: String, _ floats: Bool) {
    if floats {
      floating.insert(bundle.lowercased())
    } else {
      floating.remove(bundle.lowercased())
    }
  }

  /// Whether the user decided anything about an app.
  public func isChanged(_ bundle: String) -> Bool {
    let bundle = bundle.lowercased()
    return decided[bundle] != nil || floating.contains(bundle) != Self.utilities.contains(bundle)
  }
  public mutating func reset(_ bundle: String) {
    decided[bundle.lowercased()] = nil
    float(bundle, Self.utilities.contains(bundle.lowercased()))
  }

  public var included: [String] { decided.filter(\.value).keys.sorted() }
  public var excluded: [String] { decided.filter { !$0.value }.keys.sorted() }
}

public enum SettingsError: Error { case invalid }

extension TileLayout {
  /// Its name in the files of this app.
  var word: String {
    switch self {
    case .dwindle: "dwindle"
    case .columns: "columns"
    case .rows: "rows"
    case .main: "main"
    case .stacked: "stacked"
    }
  }

  init?(word: String) {
    guard let layout = Self.allCases.first(where: { $0.word == word }) else { return nil }
    self = layout
  }
}

/// A plain, versioned JSON file. Its words are independent of the labels in the UI.
public struct SettingsFile: Sendable {
  /// Files of earlier previews lack everything from `newApps` on.
  private struct Contents: Codable {
    var version = 1
    var layout: String
    /// By the UUID of the display.
    var layouts: [String: String]?
    var gap: CGFloat
    var newApps: Bool?
    var included: [String]?
    var excluded: [String]?
    var floating: [String]?
    var shortcuts: [String: Entry]?
    /// Percent by bundle identifier.
    var mainApps: [String: Entry]?
    var menuWindows: Entry?
    var whenQuitting: Entry?
  }

  /// An entry of a list, by its text whatever it is. So a mistake can be reported and does not cost
  /// the user all settings.
  private struct Entry: Codable {
    let text: String
    /// Whether to write a number again if it is one.
    var isNumber = false
    init(_ text: String, isNumber: Bool = false) {
      self.text = text
      self.isNumber = isNumber
    }

    init(from decoder: any Decoder) throws {
      let value = try decoder.singleValueContainer()
      if let text = try? value.decode(String.self) {
        self.text = text
      } else if let number = try? value.decode(Double.self) {
        text = Int(exactly: number).map(String.init) ?? "\(number)"
      } else if let bool = try? value.decode(Bool.self) {
        text = "\(bool)"
      } else if value.decodeNil() {
        text = ""
      } else {
        text = "unreadable"
      }
    }

    func encode(to encoder: any Encoder) throws {
      var value = encoder.singleValueContainer()
      if isNumber, let number = Int(text) {
        try value.encode(number)
      } else if isNumber, let number = Double(text), number.isFinite {
        try value.encode(number)
      } else {
        try value.encode(text)
      }
    }
  }

  private let file: URL
  public init(directory: URL) { file = directory.appendingPathComponent("settings.json") }

  private static func layout(_ name: String) throws -> TileLayout {
    guard let layout = TileLayout(word: name) else { throw SettingsError.invalid }
    return layout
  }

  /// Returns nil if the file does not exist.
  public func load() throws -> SavedSettings? {
    let data: Data
    do { data = try Data(contentsOf: file) } catch CocoaError.fileReadNoSuchFile { return nil }
    guard let contents = try? JSONDecoder().decode(Contents.self, from: data),
      contents.version == 1, SavedSettings.gaps.contains(contents.gap)
    else { throw SettingsError.invalid }
    let entries = (contents.mainApps ?? [:]).mapValues(\.text)
    let percents = entries.compactMapValues { Int($0) }.filter {
      !$0.key.isEmpty && SavedSettings.mainPercents.contains($0.value)
    }
    return SavedSettings(
      LayoutSettings(
        layout: try Self.layout(contents.layout),
        layouts: try (contents.layouts ?? [:]).mapValues(Self.layout), gap: contents.gap,
        mainApps: percents),
      choice: AppChoice(
        newApps: contents.newApps ?? true, included: contents.included ?? [],
        excluded: contents.excluded ?? [],
        // The list is complete, so utilities that this copy adds never change a saved choice.
        floating: contents.floating ?? AppChoice.utilities.sorted()),
      shortcuts: ShortcutSettings(changes: contents.shortcuts?.mapValues(\.text) ?? [:]),
      badMainApps: entries.filter { percents[$0.key] == nil },
      // A mistake in one of these costs nothing else.
      menuWindows: contents.menuWindows.flatMap { MenuWindows(rawValue: $0.text) } ?? .floats,
      whenQuitting: contents.whenQuitting.flatMap { QuitChoice(rawValue: $0.text) } ?? .restore)
  }

  public func save(_ settings: SavedSettings) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let arranged = settings.arranged
    let mainApps = settings.badMainApps.merging(arranged.mainApps.mapValues(String.init)) { $1 }
    let contents = Contents(
      layout: arranged.layout.word,
      layouts: arranged.layouts.isEmpty ? nil : arranged.layouts.mapValues(\.word),
      gap: arranged.gap, newApps: settings.choice.newApps,
      included: settings.choice.included, excluded: settings.choice.excluded,
      floating: settings.choice.floating.sorted(),
      shortcuts: settings.shortcuts.changes.isEmpty
        ? nil : settings.shortcuts.changes.mapValues { Entry($0) },
      mainApps: mainApps.isEmpty ? nil : mainApps.mapValues { Entry($0, isNumber: true) },
      menuWindows: settings.menuWindows == .floats ? nil : Entry(settings.menuWindows.rawValue),
      whenQuitting: settings.whenQuitting == .restore
        ? nil : Entry(settings.whenQuitting.rawValue))
    // An atomic write replaces a link, which would cut the file off from a dotfile manager.
    try encoder.encode(contents).write(to: file.resolvingSymlinksInPath(), options: .atomic)
  }
}
