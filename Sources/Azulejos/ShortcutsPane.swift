import AppKit
import AzulejosCore
import SwiftUI

/// Every command with its shortcut, and what is wrong with it.
struct ShortcutsPane: View {
  @ObservedObject var model: Manager
  @StateObject private var recorder = Recorder()

  var body: some View {
    Form {
      Section {
        ForEach(Command.assignable, id: \.self) { command in
          HStack {
            VStack(alignment: .leading) {
              Text(command.name)
              if let problem = model.shortcutProblems[command] {
                Text(problem.explanation).font(.caption)
                  .foregroundStyle(problem.isWarning ? Color.secondary : .red)
              }
            }
            Spacer()
            Button(title(command)) {
              recorder.command == command
                ? recorder.stop(model) : recorder.start(command, model)
            }
            .frame(minWidth: 110)
            Button("Clear") { model.setShortcut(nil, for: command) }
              .disabled(model.keys.chord(for: command) == nil && !model.keys.isChanged(command))
            Button("Reset") { model.resetShortcut(command) }
              .disabled(!model.keys.isChanged(command))
          }.disabled(recorder.command != nil && recorder.command != command)
        }
      }
      Section {
        HStack {
          Text(
            "Quit Rectangle and other window managers. macOS can give both apps the same key without telling either."
          ).font(.caption).foregroundStyle(.secondary)
          Spacer()
          Button("Reset All") { model.resetShortcuts() }.disabled(recorder.command != nil)
        }
      }
    }.formStyle(.grouped).onDisappear { recorder.stop(model) }
  }

  private func title(_ command: Command) -> String {
    recorder.command == command
      ? "Press keys…" : model.keys.chord(for: command)?.symbols ?? "None"
  }
}

/// Reads one shortcut from the keys pressed in our own window, which needs no permission.
@MainActor
final class Recorder: ObservableObject {
  @Published private(set) var command: Command?
  private var monitor: Any?

  func start(_ command: Command, _ model: Manager) {
    stop(model)
    self.command = command
    model.recordShortcut(true)
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      let modifiers = Modifiers(event.modifierFlags)
      let plain = event.characters(byApplyingModifiers: [])
      let code = event.keyCode
      MainActor.assumeIsolated {
        self?.press(code: code, plain: plain, modifiers: modifiers, model)
      }
      return nil
    }
  }

  /// Escape alone cancels. A key that cannot be a shortcut is ignored.
  func press(code: UInt16, plain: String?, modifiers: Modifiers, _ model: Manager) {
    guard let command else { return }
    if modifiers.isEmpty, code == SpecialKey.escape.code { return stop(model) }
    guard let chord = Chord(code: code, plain: plain, modifiers: modifiers) else { return }
    model.setShortcut(chord, for: command)
    stop(model)
  }

  func stop(_ model: Manager) {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    guard command != nil else { return }
    command = nil
    model.recordShortcut(false)
  }
}

extension Modifiers {
  init(_ flags: NSEvent.ModifierFlags) {
    self = []
    if flags.contains(.control) { insert(.control) }
    if flags.contains(.option) { insert(.option) }
    if flags.contains(.shift) { insert(.shift) }
    if flags.contains(.command) { insert(.command) }
  }
}
