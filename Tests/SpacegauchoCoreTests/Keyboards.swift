import SpacegauchoCore

/// Key tables as macOS gives them for some input sources, reduced to what the tests look at.
extension KeyboardLayout {
  private static func layer(_ rows: [(UInt16, String)]) -> [UInt16: String] {
    rows.reduce(into: [:]) { $0[$1.0] = $1.1 }
  }
  /// Codes of the letter keys in alphabetical order of what they type on an American keyboard.
  private static let letters: [UInt16] = [
    0x00, 0x0B, 0x08, 0x02, 0x0E, 0x03, 0x05, 0x04, 0x22, 0x26, 0x28, 0x25, 0x2E, 0x2D, 0x1F, 0x23,
    0x0C, 0x0F, 0x01, 0x11, 0x20, 0x09, 0x0D, 0x07, 0x10, 0x06,
  ]
  private static let digits: [UInt16] = [
    0x1D, 0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19,
  ]
  private static func basic(_ alphabet: String, shifted digitsShifted: String) -> KeyboardLayout {
    let codes = letters + digits
    let lower = (alphabet + "0123456789").map(String.init)
    let upper = (alphabet.uppercased() + digitsShifted).map(String.init)
    return KeyboardLayout(
      plain: layer(Array(zip(codes, lower))), shifted: layer(Array(zip(codes, upper))))
  }

  static var american: KeyboardLayout {
    var layout = basic("abcdefghijklmnopqrstuvwxyz", shifted: ")!@#$%^&*(")
    layout.plain.merge([0x18: "=", 0x1B: "-", 0x2C: "/", 0x4E: "-", 0x51: "="]) { $1 }
    layout.shifted.merge([0x18: "+", 0x1B: "_", 0x2C: "?"]) { $1 }
    layout.optioned = [0x25: "¬", 0x31: "\u{A0}", 0x7B: "\u{F702}"]
    return layout
  }

  /// Y and Z are swapped, `=` and `/` need Shift, and Option types @ and brackets.
  static var german: KeyboardLayout {
    var layout = basic("abcdefghijklmnopqrstuvwxzy", shifted: "=!\"§$%&/()")
    layout.plain.merge([0x2C: "-", 0x1E: "+", 0x18: "´"]) { $1 }
    layout.shifted.merge([0x2C: "_", 0x1E: "*"]) { $1 }
    layout.optioned = [0x25: "@", 0x17: "[", 0x16: "]"]
    layout.optionShifted = [0x1A: "\\"]
    return layout
  }

  /// No Latin letter at all.
  static var russian: KeyboardLayout {
    KeyboardLayout(plain: [0x00: "ф", 0x03: "а", 0x11: "е", 0x23: "з", 0x1B: "-", 0x18: "="])
  }
}
