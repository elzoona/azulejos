/// Modifier keys, in the order in which macOS shows them.
public struct Modifiers: OptionSet, Hashable, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  public static let control = Modifiers(rawValue: 1)
  public static let option = Modifiers(rawValue: 2)
  public static let shift = Modifiers(rawValue: 4)
  public static let command = Modifiers(rawValue: 8)

  static let words: [(word: String, symbol: String, value: Modifiers)] = [
    ("control", "⌃", .control), ("option", "⌥", .option), ("shift", "⇧", .shift),
    ("command", "⌘", .command),
  ]
}

/// A key that is in the same place on every keyboard.
public enum SpecialKey: String, CaseIterable, Sendable {
  case left, right, up, down, `return`, delete, escape, space, tab
  case forwardDelete = "forward-delete"
  case home, end
  case pageUp = "page-up"
  case pageDown = "page-down"
  case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12, f13, f14, f15, f16, f17, f18, f19, f20

  /// The virtual key codes of macOS.
  public var code: UInt16 {
    switch self {
    case .left: 0x7B
    case .right: 0x7C
    case .down: 0x7D
    case .up: 0x7E
    case .return: 0x24
    case .delete: 0x33
    case .escape: 0x35
    case .space: 0x31
    case .tab: 0x30
    case .forwardDelete: 0x75
    case .home: 0x73
    case .end: 0x77
    case .pageUp: 0x74
    case .pageDown: 0x79
    case .f1: 0x7A
    case .f2: 0x78
    case .f3: 0x63
    case .f4: 0x76
    case .f5: 0x60
    case .f6: 0x61
    case .f7: 0x62
    case .f8: 0x64
    case .f9: 0x65
    case .f10: 0x6D
    case .f11: 0x67
    case .f12: 0x6F
    case .f13: 0x69
    case .f14: 0x6B
    case .f15: 0x71
    case .f16: 0x6A
    case .f17: 0x40
    case .f18: 0x4F
    case .f19: 0x50
    case .f20: 0x5A
    }
  }

  public var symbol: String {
    switch self {
    case .left: "←"
    case .right: "→"
    case .up: "↑"
    case .down: "↓"
    case .return: "↩"
    case .delete: "⌫"
    case .escape: "⎋"
    case .space: "Space"
    case .tab: "⇥"
    case .forwardDelete: "⌦"
    case .home: "↖"
    case .end: "↘"
    case .pageUp: "⇞"
    case .pageDown: "⇟"
    default: rawValue.uppercased()
    }
  }

  var isFunction: Bool { rawValue.first == "f" && rawValue.dropFirst().allSatisfy(\.isNumber) }
}

/// A shortcut as the user means it. Character keys are named by what they type, because that key is
/// elsewhere on other keyboards.
public struct Chord: Hashable, Sendable {
  public enum Key: Hashable, Sendable {
    case special(SpecialKey)
    /// What the key types, in lower case.
    case character(String)
  }
  public var key: Key
  public var modifiers: Modifiers

  public init(_ modifiers: Modifiers, _ key: Key) {
    self.key = key
    self.modifiers = modifiers
  }

  /// A key as it was pressed. `plain` is what it types without modifiers. Nil if this cannot be a
  /// shortcut, because the key would be lost for typing.
  public init?(code: UInt16, plain: String?, modifiers: Modifiers) {
    if let special = SpecialKey.allCases.first(where: { $0.code == code }) {
      key = .special(special)
    } else if let plain = plain?.lowercased(), plain.count == 1, plain != " " {
      key = .character(plain)
    } else {
      return nil
    }
    self.modifiers = modifiers
    if needsModifier { return nil }
  }

  /// One of these is needed.
  private static let leading: Modifiers = [.control, .option, .command]
  private var canStandAlone: Bool {
    if case .special(let key) = key { key.isFunction } else { false }
  }
  var needsModifier: Bool { !canStandAlone && modifiers.isDisjoint(with: Self.leading) }

  /// The form in the settings file, such as `control+option+left`.
  public var text: String {
    let name =
      switch key {
      case .special(let key): key.rawValue
      case .character("+"): "plus"
      case .character(let character): character
      }
    return (Modifiers.words.filter { modifiers.contains($0.value) }.map(\.word) + [name])
      .joined(separator: "+")
  }

  public init?(_ text: String) {
    var parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false)
      .map { $0.filter { $0 != " " } }
    guard let last = parts.popLast(), !last.isEmpty else { return nil }
    modifiers = []
    for part in parts {
      guard let modifier = Modifiers.words.first(where: { $0.word == part })?.value,
        modifiers.insert(modifier).inserted
      else { return nil }
    }
    if let special = SpecialKey(rawValue: last) {
      key = .special(special)
    } else if last == "plus" {
      key = .character("+")
    } else if last.count == 1 {
      key = .character(last)
    } else {
      return nil
    }
  }

  /// As macOS shows it, such as `⌃⌥←`.
  public var symbols: String {
    let name =
      switch key {
      case .special(let key): key.symbol
      case .character(let character): character.uppercased()
      }
    return Modifiers.words.filter { modifiers.contains($0.value) }.map(\.symbol).joined() + name
  }
}

/// A key on the keyboard with modifiers, which is what macOS can register.
public struct Press: Hashable, Sendable {
  public let code: UInt16
  public let modifiers: Modifiers
  public init(code: UInt16, modifiers: Modifiers) {
    self.code = code
    self.modifiers = modifiers
  }
}

/// What each key types. The host reads it from the current input source.
public struct KeyboardLayout: Equatable, Sendable {
  public var plain: [UInt16: String]
  public var shifted: [UInt16: String]
  public var optioned: [UInt16: String]
  public var optionShifted: [UInt16: String]

  public init(
    plain: [UInt16: String], shifted: [UInt16: String] = [:], optioned: [UInt16: String] = [:],
    optionShifted: [UInt16: String] = [:]
  ) {
    self.plain = plain
    self.shifted = shifted
    self.optioned = optioned
    self.optionShifted = optionShifted
  }

  private static let keypad: ClosedRange<UInt16> = 0x41...0x5C

  /// The key that types a character, and whether it takes Shift. The main keys go before the keypad.
  func key(typing character: String) -> (code: UInt16, needsShift: Bool)? {
    func find(_ layer: [UInt16: String]) -> UInt16? {
      layer.filter { $0.value.lowercased() == character }.keys
        .min { (Self.keypad.contains($0) ? 1 : 0, $0) < (Self.keypad.contains($1) ? 1 : 0, $1) }
    }
    if let code = find(plain) { return (code, false) }
    // The upper case of a letter is no other character.
    return find(shifted.filter { $0.value.lowercased() != plain[$0.key]?.lowercased() })
      .map { ($0, true) }
  }

  /// What a press writes into a text field, or nil if it writes nothing. Control and Command never
  /// do. Option is how many keyboards reach characters such as @ and [.
  func text(typedBy press: Press) -> String? {
    let layer: [UInt16: String]
    switch press.modifiers {
    case .option: layer = optioned
    case [.option, .shift]: layer = optionShifted
    default: return nil
    }
    let text = layer[press.code] ?? ""
    let isPrintable = !text.isEmpty && text.unicodeScalars.allSatisfy { !$0.properties.isControl }
    return isPrintable && text != " " && text != "\u{A0}" ? text : nil
  }

  /// Where punctuation is on an American keyboard. A layout that cannot type it at all still has
  /// these keys.
  static let american: [String: UInt16] = [
    "`": 0x32, "-": 0x1B, "=": 0x18, "[": 0x21, "]": 0x1E, ";": 0x29, "'": 0x27, ",": 0x2B,
    ".": 0x2F, "/": 0x2C, "\\": 0x2A,
  ]
}

extension Unicode.Scalar.Properties {
  /// Function and arrow keys type private characters.
  fileprivate var isControl: Bool { generalCategory == .control || generalCategory == .privateUse }
}

public struct Keyboard: Equatable, Sendable {
  public var layout: KeyboardLayout
  /// Used for letters that the current input source does not have, such as Latin ones in Cyrillic.
  public var latin: KeyboardLayout?
  /// Shortcuts of macOS itself that are turned on.
  public var system: Set<Press>

  public init(layout: KeyboardLayout, latin: KeyboardLayout? = nil, system: Set<Press> = []) {
    self.layout = layout
    self.latin = latin
    self.system = system
  }

  func press(for chord: Chord) -> Press? {
    switch chord.key {
    case .special(let key): return Press(code: key.code, modifiers: chord.modifiers)
    case .character(let character):
      if let key = layout.key(typing: character) ?? latin?.key(typing: character) {
        return Press(
          code: key.code,
          modifiers: key.needsShift ? chord.modifiers.union(.shift) : chord.modifiers)
      }
      return KeyboardLayout.american[character].map { Press(code: $0, modifiers: chord.modifiers) }
    }
  }
}

/// Why a shortcut does not work.
public enum ShortcutProblem: Equatable, Sendable {
  /// The settings file has something else than a shortcut here.
  case unreadable(String)
  /// Alone the key would be lost for typing.
  case needsModifier
  /// The user needs it to type this.
  case types(String)
  case noKey
  /// Another command of this app has it.
  case taken(Command)
  /// macOS lists it among its own. It is registered all the same, because macOS does not say what it
  /// is for or whether it would keep the key.
  case system
  /// macOS refused to register it.
  case refused(code: Int32)

  /// The shortcut may still work.
  public var isWarning: Bool { self == .system }
}

/// The shortcuts of all commands: the defaults, and what the user changed.
public struct ShortcutSettings: Equatable, Sendable {
  public static let defaults: [Command: Chord] = {
    let base: Modifiers = [.control, .option]
    let more: Modifiers = [.control, .option, .command]
    var all: [Command: Chord] = [
      .sendNext: Chord(more, .special(.right)), .sendPrevious: Chord(more, .special(.left)),
      .larger: Chord(base, .character("=")), .smaller: Chord(base, .character("-")),
      .balance: Chord(base, .special(.delete)), .fullscreen: Chord(base, .special(.return)),
      .makeMain: Chord(more, .special(.return)),
      .turn: Chord(more, .character("t")), .float: Chord(more, .character("f")),
      .nextLayout: Chord(more, .special(.space)),
      .widerGap: Chord(more, .character("=")), .narrowerGap: Chord(more, .character("-")),
      .reload: Chord(more, .character("r")), .stop: Chord(more, .special(.escape)),
    ]
    // Arrows move windows, as in Rectangle. Letters move focus, as in other tiling managers.
    let directions: [(Direction, SpecialKey, String)] = [
      (.left, .left, "h"), (.down, .down, "j"), (.up, .up, "k"), (.right, .right, "l"),
    ]
    for (direction, key, letter) in directions {
      all[.move(direction)] = Chord(base, .special(key))
      all[.focus(direction)] = Chord(more, .character(letter))
    }
    return all
  }()

  /// What the user chose instead of a default, in the words of the settings file. Kept as it was
  /// read, so that an entry this version does not understand is reported and never lost. Empty text
  /// is no shortcut.
  public private(set) var changes: [String: String]

  public init(changes: [String: String] = [:]) { self.changes = changes }

  public func isChanged(_ command: Command) -> Bool { changes[command.word] != nil }

  /// Nil if the command has none, or one that cannot be read.
  public func chord(for command: Command) -> Chord? {
    changes[command.word].map { Chord($0) } ?? Self.defaults[command]
  }

  /// Nil turns the shortcut off.
  public mutating func set(_ chord: Chord?, for command: Command) {
    changes[command.word] = chord == Self.defaults[command] ? nil : chord?.text ?? ""
  }

  public mutating func reset(_ command: Command) { changes[command.word] = nil }
  public mutating func resetAll() { changes = [:] }

  /// Entries for commands that this version does not have.
  public var unknown: [String] {
    let words = Set(Command.assignable.map(\.word))
    return changes.keys.filter { !words.contains($0) }.sorted()
  }

  /// Which keys to register, and what is wrong with the others. A problem costs one command its
  /// shortcut and no other. What the user chose goes before a default.
  public func resolve(on keyboard: Keyboard) -> (
    presses: [Command: Press], problems: [Command: ShortcutProblem]
  ) {
    var presses: [Command: Press] = [:]
    var problems: [Command: ShortcutProblem] = [:]
    var owners: [Press: Command] = [:]
    let order = Command.assignable.filter(isChanged) + Command.assignable.filter { !isChanged($0) }
    for command in order {
      guard let chord = chord(for: command) else {
        if let text = changes[command.word], !text.isEmpty { problems[command] = .unreadable(text) }
        continue
      }
      guard let press = keyboard.press(for: chord) else {
        problems[command] = .noKey
        continue
      }
      if chord.needsModifier {
        problems[command] = .needsModifier
      } else if let text = keyboard.layout.text(typedBy: press) {
        problems[command] = .types(text)
      } else if let owner = owners[press] {
        problems[command] = .taken(owner)
      } else {
        owners[press] = command
        presses[command] = press
        if keyboard.system.contains(press) { problems[command] = .system }
      }
    }
    return (presses, problems)
  }
}
