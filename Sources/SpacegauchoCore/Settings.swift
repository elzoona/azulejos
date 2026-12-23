import Foundation

public struct SavedSettings: Equatable, Sendable {
  public static let gaps: ClosedRange<CGFloat> = 0...48
  public var layout: TileLayout
  public var gap: CGFloat
  public var choice: AppChoice
  public init(layout: TileLayout = .dwindle, gap: CGFloat = 8, choice: AppChoice = AppChoice()) {
    self.layout = layout
    self.gap = gap
    self.choice = choice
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

/// A plain, versioned JSON file. Its words are independent of the labels in the UI.
public struct SettingsFile: Sendable {
  /// Files of earlier previews lack the last three.
  private struct Contents: Codable {
    var version = 1
    var layout: String
    var gap: CGFloat
    var newApps: Bool?
    var included: [String]?
    var excluded: [String]?
  }

  private static let layouts: [(name: String, layout: TileLayout)] = [
    ("dwindle", .dwindle), ("columns", .columns), ("rows", .rows),
  ]

  private let file: URL
  public init(directory: URL) { file = directory.appendingPathComponent("settings.json") }

  /// Returns nil if the file does not exist.
  public func load() throws -> SavedSettings? {
    let data: Data
    do { data = try Data(contentsOf: file) } catch CocoaError.fileReadNoSuchFile { return nil }
    guard let contents = try? JSONDecoder().decode(Contents.self, from: data),
      contents.version == 1, SavedSettings.gaps.contains(contents.gap),
      let layout = Self.layouts.first(where: { $0.name == contents.layout })?.layout
    else { throw SettingsError.invalid }
    return SavedSettings(
      layout: layout, gap: contents.gap,
      choice: AppChoice(
        newApps: contents.newApps ?? true, included: contents.included ?? [],
        excluded: contents.excluded ?? []))
  }

  public func save(_ settings: SavedSettings) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let name = Self.layouts.first { $0.layout == settings.layout }?.name ?? "dwindle"
    let contents = Contents(
      layout: name, gap: settings.gap, newApps: settings.choice.newApps,
      included: settings.choice.included, excluded: settings.choice.excluded)
    try encoder.encode(contents).write(to: file, options: .atomic)
  }
}
