import Foundation

public struct SavedSettings: Equatable, Sendable {
  public static let gaps: ClosedRange<CGFloat> = 0...48
  public var arranged: LayoutSettings
  public var choice: AppChoice
  public var shortcuts: ShortcutSettings
  public init(
    _ arranged: LayoutSettings = LayoutSettings(), choice: AppChoice = AppChoice(),
    shortcuts: ShortcutSettings = ShortcutSettings()
  ) {
    self.arranged = arranged
    self.choice = choice
    self.shortcuts = shortcuts
  }
}

/// Which apps are tiled. Apps are named by bundle identifier, whose case does not matter.
public struct AppChoice: Equatable, Sendable {
  /// Whether an app is tiled that the user did not decide about.
  public var newApps = true
  /// The decisions, which outlive the app and this process.
  public private(set) var decided: [String: Bool]

  public init(newApps: Bool = true, included: [String] = [], excluded: [String] = []) {
    self.newApps = newApps
    decided = [:]
    for id in included { self[id] = true }
    // An app in both lists is left alone.
    for id in excluded { self[id] = false }
  }

  public subscript(bundle: String) -> Bool {
    get { decided[bundle.lowercased()] ?? newApps }
    set { decided[bundle.lowercased()] = newValue }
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
    var shortcuts: [String: Entry]?
  }

  /// A shortcut entry. One that is no text is read as its text, so that it is reported like any other
  /// mistake there and does not cost the user all settings.
  private struct Entry: Codable {
    let text: String
    init(_ text: String) { self.text = text }

    init(from decoder: any Decoder) throws {
      let value = try decoder.singleValueContainer()
      if let text = try? value.decode(String.self) {
        self.text = text
      } else if let number = try? value.decode(Double.self) {
        text = "\(number)"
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
      try value.encode(text)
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
    return SavedSettings(
      LayoutSettings(
        layout: try Self.layout(contents.layout),
        layouts: try (contents.layouts ?? [:]).mapValues(Self.layout), gap: contents.gap),
      choice: AppChoice(
        newApps: contents.newApps ?? true, included: contents.included ?? [],
        excluded: contents.excluded ?? []),
      shortcuts: ShortcutSettings(changes: contents.shortcuts?.mapValues(\.text) ?? [:]))
  }

  public func save(_ settings: SavedSettings) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let arranged = settings.arranged
    let contents = Contents(
      layout: arranged.layout.word,
      layouts: arranged.layouts.isEmpty ? nil : arranged.layouts.mapValues(\.word),
      gap: arranged.gap, newApps: settings.choice.newApps,
      included: settings.choice.included, excluded: settings.choice.excluded,
      shortcuts: settings.shortcuts.changes.isEmpty
        ? nil : settings.shortcuts.changes.mapValues(Entry.init))
    try encoder.encode(contents).write(to: file, options: .atomic)
  }
}
