import Foundation

public struct SavedSettings: Equatable, Sendable {
  public static let gaps: ClosedRange<CGFloat> = 0...48
  public var axis: Axis
  public var gap: CGFloat
  public init(axis: Axis = .columns, gap: CGFloat = 8) {
    self.axis = axis
    self.gap = gap
  }
}

public enum SettingsError: Error { case invalid }

/// A plain, versioned JSON file. Its words are independent of the labels in the UI.
public struct SettingsFile: Sendable {
  private struct Contents: Codable {
    var version = 1
    var layout: String
    var gap: CGFloat
  }

  private let file: URL
  public init(directory: URL) { file = directory.appendingPathComponent("settings.json") }

  /// Returns nil if the file does not exist.
  public func load() throws -> SavedSettings? {
    let data: Data
    do { data = try Data(contentsOf: file) } catch CocoaError.fileReadNoSuchFile { return nil }
    guard let contents = try? JSONDecoder().decode(Contents.self, from: data),
      contents.version == 1, SavedSettings.gaps.contains(contents.gap)
    else { throw SettingsError.invalid }
    let axis: Axis
    switch contents.layout {
    case "columns": axis = .columns
    case "rows": axis = .rows
    default: throw SettingsError.invalid
    }
    return SavedSettings(axis: axis, gap: contents.gap)
  }

  public func save(_ settings: SavedSettings) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let layout = settings.axis == .columns ? "columns" : "rows"
    try encoder.encode(Contents(layout: layout, gap: settings.gap)).write(
      to: file, options: .atomic)
  }
}
