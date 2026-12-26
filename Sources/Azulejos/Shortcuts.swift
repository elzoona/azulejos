import AzulejosCore
import Carbon

private let signature: OSType = 0x5347_5056

@MainActor
protocol ShortcutRegistration {
  /// Replace every shortcut. Returns what macOS refused. The others work.
  func register(_ presses: [Command: Press], _ action: @escaping (Command) -> Void)
    -> [Command: ShortcutProblem]
  func stop()
}

/// Global shortcuts through Carbon, which needs no permission. macOS can also accept a shortcut that
/// another app has, and then both receive it.
@MainActor
final class Shortcuts: ShortcutRegistration {
  private var keys: [EventHotKeyRef] = []
  private var commands: [Command] = []
  private var handler: EventHandlerRef?
  private var action: ((Command) -> Void)?

  func register(_ presses: [Command: Press], _ action: @escaping (Command) -> Void)
    -> [Command: ShortcutProblem]
  {
    stop()
    var kind = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let target = GetApplicationEventTarget()
    let status = InstallEventHandler(
      target,
      { _, event, context in
        var id = EventHotKeyID()
        guard let context,
          GetEventParameter(
            event, EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            == noErr, id.signature == signature
        else { return OSStatus(eventNotHandledErr) }
        let (owner, number) = (Unmanaged<Shortcuts>.fromOpaque(context), Int(id.id))
        // Carbon calls on the main thread. Commands must keep the order of the keys.
        MainActor.assumeIsolated { owner.takeUnretainedValue().press(number) }
        return noErr
      }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
    guard status == noErr else { return presses.mapValues { _ in .refused(code: status) } }
    self.action = action
    var problems: [Command: ShortcutProblem] = [:]
    for (command, press) in presses {
      var ref: EventHotKeyRef?
      let id = EventHotKeyID(signature: signature, id: UInt32(commands.count))
      let status = RegisterEventHotKey(
        UInt32(press.code), UInt32(press.modifiers.carbon), id, target, 0, &ref)
      guard status == noErr, let ref else {
        problems[command] = .refused(code: status)
        continue
      }
      keys.append(ref)
      commands.append(command)
    }
    return problems
  }

  private func press(_ number: Int) {
    guard commands.indices.contains(number) else { return }
    action?(commands[number])
  }

  func stop() {
    action = nil
    for key in keys { UnregisterEventHotKey(key) }
    keys = []
    commands = []
    if let handler { RemoveEventHandler(handler) }
    handler = nil
  }
}

extension Modifiers {
  private static let flags: [(Modifiers, Int)] = [
    (.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey),
  ]
  var carbon: Int { Self.flags.reduce(0) { contains($1.0) ? $0 | $1.1 : $0 } }
  init(carbon: Int) {
    self = Self.flags.reduce(into: []) { if carbon & $1.1 != 0 { $0.insert($1.0) } }
  }
}

// MARK: Keyboard

@MainActor
protocol KeyboardSource {
  func read() -> Keyboard
  /// Call back when the input source changes.
  func watch(_ changed: @escaping @MainActor @Sendable () -> Void)
}

/// The current input source, read from Text Input Sources, which must stay on the main thread.
@MainActor
final class SystemKeyboard: KeyboardSource {
  private var token: (any NSObjectProtocol)?

  func read() -> Keyboard {
    // An input method such as Japanese has no key table, but it names the layout below it.
    let current = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
    let latin = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()
    let fallback = latin.flatMap(Self.layout)
    return Keyboard(
      layout: current.flatMap(Self.layout) ?? fallback ?? KeyboardLayout(plain: [:]),
      latin: fallback, system: Self.systemShortcuts())
  }

  func watch(_ changed: @escaping @MainActor @Sendable () -> Void) {
    if let token { DistributedNotificationCenter.default().removeObserver(token) }
    token = DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
      object: nil, queue: .main
    ) { _ in MainActor.assumeIsolated { changed() } }
  }

  private static func layout(_ source: TISInputSource) -> KeyboardLayout? {
    guard let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
      return nil
    }
    let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
    let type = UInt32(LMGetKbdType())
    func layer(_ modifiers: Int) -> [UInt16: String] {
      data.withUnsafeBytes { bytes in
        guard let table = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
          return [:]
        }
        return (0..<128 as Range<UInt16>).reduce(into: [:]) { all, code in
          var dead: UInt32 = 0
          var length = 0
          var text = [UniChar](repeating: 0, count: 4)
          let status = UCKeyTranslate(
            table, code, UInt16(kUCKeyActionDown), UInt32(modifiers >> 8), type,
            OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, text.count, &length, &text)
          if status == noErr, length > 0 {
            all[code] = String(utf16CodeUnits: text, count: length)
          }
        }
      }
    }
    return KeyboardLayout(
      plain: layer(0), shifted: layer(shiftKey), optioned: layer(optionKey),
      optionShifted: layer(optionKey | shiftKey))
  }

  /// Those turned on in System Settings under Keyboard. macOS does not say what they are for.
  private static func systemShortcuts() -> Set<Press> {
    var list: Unmanaged<CFArray>?
    guard CopySymbolicHotKeys(&list) == noErr,
      let entries = list?.takeRetainedValue() as? [[String: Any]]
    else { return [] }
    return Set(
      entries.compactMap { entry in
        guard entry[kHISymbolicHotKeyEnabled as String] as? Bool == true,
          let code = entry[kHISymbolicHotKeyCode as String] as? Int,
          let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int,
          let code = UInt16(exactly: code)
        else { return nil }
        return Press(code: code, modifiers: Modifiers(carbon: modifiers))
      })
  }
}

// MARK: Words

extension Command {
  var name: String {
    switch self {
    case .focus(let direction): "Focus \(direction.name)"
    case .focusWindow: "Focus selected window"
    case .floatWindow(_, _, _, let floats):
      floats ? "Float selected window" : "Tile selected window"
    case .focusNext: "Focus next window"
    case .focusPrevious: "Focus previous window"
    case .move(let direction): "Move \(direction.name)"
    case .sendNext: "Send to next display"
    case .sendPrevious: "Send to previous display"
    case .larger: "Make tile larger"
    case .smaller: "Make tile smaller"
    case .balance: "Balance the split"
    case .turn: "Turn the outermost split"
    case .fullscreen: "Fullscreen Layout on or off"
    case .makeMain: "Make Main"
    case .float: "Float or return to the layout"
    case .layout(let layout): "\(layout.name) layout on this display"
    case .nextLayout: "Next layout on this display"
    case .displayLayout: "Set the layout of a display"
    case .defaultLayout: "Set the default layout"
    case .mainApp: "Set a main app"
    case .gap: "Set the gap"
    case .widerGap: "Widen gaps"
    case .narrowerGap: "Narrow gaps"
    case .reload: "Reload settings"
    case .stop: "Stop and restore"
    }
  }
}

extension Direction {
  fileprivate var name: String {
    switch self {
    case .left: "left"
    case .right: "right"
    case .up: "up"
    case .down: "down"
    }
  }
}

extension ShortcutProblem {
  var explanation: String {
    switch self {
    case .unreadable(let text): "“\(text)” in settings.json is not a shortcut"
    case .needsModifier: "Needs ⌃, ⌥ or ⌘"
    case .types(let text): "Types “\(text)” on this keyboard"
    case .noKey: "This keyboard has no such key"
    case .taken(let command): "Also used for “\(command.name)”"
    case .system: "macOS lists these keys too, perhaps with the Globe key. They may still work"
    case .refused(let code):
      code == OSStatus(eventHotKeyExistsErr)
        ? "Refused. Another app, such as Rectangle, may own this shortcut"
        : "macOS refused this shortcut (\(code))"
    }
  }
}
