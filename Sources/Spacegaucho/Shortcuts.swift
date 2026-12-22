import Carbon

enum Shortcut: UInt32, CaseIterable, Sendable {
  case previous = 1
  case next, flip, increase, decrease, stop

  var key: Int {
    switch self {
    case .previous: kVK_LeftArrow
    case .next: kVK_RightArrow
    case .flip: kVK_Space
    case .increase: kVK_UpArrow
    case .decrease: kVK_DownArrow
    case .stop: kVK_Escape
    }
  }
}

private let signature: OSType = 0x5347_5056

@MainActor
protocol ShortcutRegistration {
  var failureDetail: String? { get }
  func start(_ action: @escaping (Shortcut) -> Void) -> Bool
  func stop()
}

extension ShortcutRegistration { var failureDetail: String? { nil } }

@MainActor
final class Shortcuts: ShortcutRegistration {
  private(set) var failureDetail: String?
  private var keys: [EventHotKeyRef] = []
  private var handler: EventHandlerRef?
  private var action: ((Shortcut) -> Void)?

  func start(_ action: @escaping (Shortcut) -> Void) -> Bool {
    stop()
    failureDetail = nil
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
            == noErr,
          id.signature == signature, let key = Shortcut(rawValue: id.id)
        else { return OSStatus(eventNotHandledErr) }
        let owner = Unmanaged<Shortcuts>.fromOpaque(context).takeUnretainedValue()
        Task { @MainActor in owner.action?(key) }
        return noErr
      }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
    guard status == noErr else {
      failureDetail = "InstallEventHandler returned OSStatus \(status)"
      return false
    }
    self.action = action
    for shortcut in Shortcut.allCases {
      var ref: EventHotKeyRef?
      let id = EventHotKeyID(signature: signature, id: shortcut.rawValue)
      let registration = RegisterEventHotKey(
        UInt32(shortcut.key), UInt32(cmdKey | optionKey | controlKey), id, target, 0, &ref)
      guard registration == noErr, let ref else {
        failureDetail = "RegisterEventHotKey(\(shortcut)) returned OSStatus \(registration)"
        stop()
        return false
      }
      keys.append(ref)
    }
    return true
  }

  func stop() {
    action = nil
    for key in keys { UnregisterEventHotKey(key) }
    keys.removeAll()
    if let handler { RemoveEventHandler(handler) }
    handler = nil
  }
}
