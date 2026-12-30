import Foundation
import os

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
  /// The same for `menuWindows` and `whenQuitting`, by their key.
  public var badWords: [String: String]
  /// The same for `tiledWindows`.
  public var badWindows: [String]
  public init(
    _ arranged: LayoutSettings = LayoutSettings(), choice: AppChoice = AppChoice(),
    shortcuts: ShortcutSettings = ShortcutSettings(), badMainApps: [String: String] = [:],
    menuWindows: MenuWindows = .floats, whenQuitting: QuitChoice = .restore,
    badWords: [String: String] = [:], badWindows: [String] = []
  ) {
    self.arranged = arranged
    self.choice = choice
    self.shortcuts = shortcuts
    self.badMainApps = badMainApps
    self.menuWindows = menuWindows
    self.whenQuitting = whenQuitting
    self.badWords = badWords
    self.badWindows = badWindows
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
  /// Windows that float by default, but not for this user.
  public private(set) var tiledKinds: Set<WindowKind>
  /// Small Apple apps, which float until the user decides otherwise. System Settings cannot be wider
  /// than about 740 points, so a tile would keep an empty strip beside it.
  public static let utilities: Set<String> = firstUtilities.union(["com.apple.systempreferences"])
  /// Those that files without `knownFloats` were saved with. Never add to these.
  static let firstUtilities: Set<String> = [
    "com.apple.calculator", "com.apple.digitalcolormeter", "com.apple.stickies",
  ]

  public init(
    newApps: Bool = true, included: [String] = [], excluded: [String] = [],
    floating: some Sequence<String> = AppChoice.utilities, tiledKinds: Set<WindowKind> = []
  ) {
    self.tiledKinds = tiledKinds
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

  /// Float the utilities that a saved choice did not know yet, unless the user decided about them.
  /// Returns those that did not float before.
  mutating func addUtilities(knowing known: Set<String>) -> [String] {
    let new = Self.utilities.subtracting(known).subtracting(floating).filter { decided[$0] == nil }
    floating.formUnion(new)
    return new.sorted()
  }

  public func floats(_ bundle: String) -> Bool { floating.contains(bundle.lowercased()) }
  public mutating func float(_ bundle: String, _ floats: Bool) {
    if floats {
      floating.insert(bundle.lowercased())
    } else {
      floating.remove(bundle.lowercased())
    }
  }

  public func floats(_ kind: WindowKind) -> Bool { !tiledKinds.contains(kind) }
  public mutating func float(_ kind: WindowKind, _ floats: Bool) {
    if floats { tiledKinds.remove(kind) } else { tiledKinds.insert(kind) }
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

public enum SettingsError: Error, Equatable {
  case invalid, unreadable
  /// Someone else changed the file since it was last read or written here.
  case changed
  /// What is wrong with the file, for the user who edits it.
  case wrong(String)
}

extension TileLayout {
  /// Its name in the files of this app.
  var word: String {
    switch self {
    case .dwindle: "dwindle"
    case .columns: "columns"
    case .rows: "rows"
    case .main: "main"
    case .stacked: "stacked"
    case .fullscreen: "fullscreen"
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
    /// What displays had before Fullscreen, and the default under `default`.
    var beforeFullscreen: [String: Entry]?
    var gap: CGFloat
    var newApps: Bool?
    var included: [String]?
    var excluded: [String]?
    var floating: [String]?
    /// The default floats of the version that saved `floating`. One that is missing there was then
    /// turned off by the user.
    var knownFloats: [String]?
    /// The kinds of windows that would float by default.
    var tiledWindows: [Entry]?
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
  /// What the file had when this was last read or written. Nil if it did not exist. Shared by copies.
  private let seen = OSAllocatedUnfairLock<Data?>(initialState: nil)
  public init(directory: URL) { file = directory.appendingPathComponent("settings.json") }

  private static let usual = "default"

  private static func layout(_ name: String) throws -> TileLayout {
    guard let layout = TileLayout(word: name) else {
      throw SettingsError.wrong("no layout is called “\(name)”")
    }
    return layout
  }

  /// What the file says and nothing else. Returns nil if it does not exist.
  public func load() throws -> SavedSettings? { try read()?.settings }

  /// The same with the default floats that this version adds. If there are any, save it, so that the
  /// file says what is in force.
  public func loadWithNewDefaults() throws -> (settings: SavedSettings, added: [String])? {
    guard let saved = try read() else { return nil }
    var settings = saved.settings
    let added = settings.choice.addUtilities(knowing: saved.knownFloats)
    return (settings, added)
  }

  /// Nil if there is no file.
  private func text() throws -> Data? {
    do { return try Data(contentsOf: file) } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      throw SettingsError.unreadable
    }
  }

  private func read() throws -> (settings: SavedSettings, knownFloats: Set<String>)? {
    guard let data = try text() else {
      seen.withLock { $0 = nil }
      return nil
    }
    let contents: Contents
    do { contents = try JSONDecoder().decode(Contents.self, from: data) } catch {
      throw SettingsError.wrong(Self.explain(error, in: data))
    }
    guard contents.version == 1 else {
      throw SettingsError.wrong("this copy does not know version \(contents.version)")
    }
    guard SavedSettings.gaps.contains(contents.gap) else {
      throw SettingsError.wrong("“gap” has to be from 0 to 48")
    }
    let entries = (contents.mainApps ?? [:]).mapValues(\.text)
    let percents = entries.compactMapValues { Int($0) }.filter {
      !$0.key.isEmpty && SavedSettings.mainPercents.contains($0.value)
    }
    let menuWindows = contents.menuWindows.flatMap { MenuWindows(rawValue: $0.text) }
    let whenQuitting = contents.whenQuitting.flatMap { QuitChoice(rawValue: $0.text) }
    var arranged = LayoutSettings(
      layout: try Self.layout(contents.layout),
      layouts: try (contents.layouts ?? [:]).mapValues(Self.layout), gap: contents.gap,
      mainApps: percents)
    // Only ⌃⌥↩ needs these, so a mistake there costs no more than that.
    arranged.before = (contents.beforeFullscreen ?? [:]).compactMapValues {
      TileLayout(word: $0.text)
    }.filter { $0.value != .fullscreen }
    arranged.usualBefore = arranged.before.removeValue(forKey: Self.usual)
    let windows = (contents.tiledWindows ?? []).map(\.text)
    var badWords: [String: String] = [:]
    if menuWindows == nil { badWords["menuWindows"] = contents.menuWindows?.text }
    if whenQuitting == nil { badWords["whenQuitting"] = contents.whenQuitting?.text }
    let settings = SavedSettings(
      arranged,
      choice: AppChoice(
        newApps: contents.newApps ?? true, included: contents.included ?? [],
        excluded: contents.excluded ?? [],
        floating: contents.floating ?? AppChoice.utilities.sorted(),
        tiledKinds: Set(windows.compactMap(WindowKind.init(rawValue:)))),
      shortcuts: ShortcutSettings(changes: contents.shortcuts?.mapValues(\.text) ?? [:]),
      badMainApps: entries.filter { percents[$0.key] == nil },
      // A mistake in one of these costs nothing else.
      menuWindows: menuWindows ?? .floats, whenQuitting: whenQuitting ?? .restore,
      badWords: badWords, badWindows: windows.filter { WindowKind(rawValue: $0) == nil })
    let known = contents.knownFloats.map { Set($0.map { $0.lowercased() }) }
    seen.withLock { $0 = data }
    return (settings, known ?? AppChoice.firstUtilities)
  }

  /// Names keys of the file and never repeats the text of the system.
  private static func explain(_ error: any Error, in data: Data) -> String {
    func name(_ path: [any CodingKey]) -> String {
      path.isEmpty ? "the file" : "“\(path.map(\.stringValue).joined(separator: "."))”"
    }
    switch error {
    case DecodingError.keyNotFound(let key, let context):
      return "\(name(context.codingPath + [key])) is missing"
    case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context):
      return "\(name(context.codingPath)) has the wrong kind of value"
    case DecodingError.dataCorrupted(let context):
      let index = (context.underlyingError as? NSError)?.userInfo["NSJSONSerializationErrorIndex"]
      guard let index = index as? Int, data.indices.contains(index) else {
        return "it is not complete JSON"
      }
      let line = data[..<index].count { $0 == UInt8(ascii: "\n") } + 1
      return "it is not JSON, see line \(line)"
    default: return "it is not JSON"
    }
  }

  /// Throws `changed` instead of replacing what the user typed and did not load yet.
  public func save(_ settings: SavedSettings) throws {
    if let found = try text(), found != seen.withLock({ $0 }) { throw SettingsError.changed }
    let encoder = JSONEncoder.forFiles
    let arranged = settings.arranged
    let mainApps = settings.badMainApps.merging(arranged.mainApps.mapValues(String.init)) { $1 }
    var before = arranged.before
    before[Self.usual] = arranged.usualBefore
    let windows = settings.choice.tiledKinds.map(\.rawValue).sorted() + settings.badWindows
    let contents = Contents(
      layout: arranged.layout.word,
      layouts: arranged.layouts.isEmpty ? nil : arranged.layouts.mapValues(\.word),
      beforeFullscreen: before.isEmpty ? nil : before.mapValues { Entry($0.word) },
      gap: arranged.gap, newApps: settings.choice.newApps,
      included: settings.choice.included, excluded: settings.choice.excluded,
      floating: settings.choice.floating.sorted(), knownFloats: AppChoice.utilities.sorted(),
      tiledWindows: windows.isEmpty ? nil : windows.map { Entry($0, isNumber: true) },
      shortcuts: settings.shortcuts.changes.isEmpty
        ? nil : settings.shortcuts.changes.mapValues { Entry($0) },
      mainApps: mainApps.isEmpty ? nil : mainApps.mapValues { Entry($0, isNumber: true) },
      menuWindows: settings.menuWindows == .floats
        ? settings.badWords["menuWindows"].map { Entry($0, isNumber: true) }
        : Entry(settings.menuWindows.rawValue),
      whenQuitting: settings.whenQuitting == .restore
        ? settings.badWords["whenQuitting"].map { Entry($0, isNumber: true) }
        : Entry(settings.whenQuitting.rawValue))
    // An atomic write replaces a link, which would cut the file off from a dotfile manager.
    let data = try encoder.encode(contents)
    try data.write(to: file.resolvingSymlinksInPath(), options: .atomic)
    seen.withLock { $0 = data }
  }
}

extension JSONEncoder {
  /// For every file that we write. People read them, so they have lines and a fixed order.
  static var forFiles: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return encoder
  }
}
