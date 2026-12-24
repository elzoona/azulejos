import AppKit
import SpacegauchoCore
import SwiftUI

struct MenuBarIcon: View {
  // The signed app carries the vector in Contents/Resources. SwiftPM uses a resource bundle.
  static let mark: NSImage = {
    let url =
      Bundle.main.url(forResource: "Gaucho", withExtension: "svg")
      ?? Bundle.module.url(forResource: "Gaucho", withExtension: "svg")
    let image = url.flatMap(NSImage.init(contentsOf:)) ?? NSImage()
    image.size = NSSize(width: 18, height: 18)
    image.isTemplate = true
    return image
  }()

  var body: some View {
    Image(nsImage: Self.mark)
      .accessibilityLabel("Spacegaucho")
  }
}

/// Status, the main commands with their shortcuts, and a way to stop that needs no shortcut.
struct MenuBar: View {
  @Environment(\.openWindow) private var openWindow
  @ObservedObject var model: Manager

  private static let groups: [(name: String, commands: [Command])] = [
    ("Focus", Direction.allCases.map { .focus($0) } + [.focusNext, .focusPrevious]),
    (
      "Move Window",
      Direction.allCases.map { .move($0) } + [.sendPrevious, .sendNext, .float]
    ),
    ("Size", [.larger, .smaller, .balance, .turn, .fullscreen]),
  ]

  var body: some View {
    Text(model.message)
    if model.automatic, model.isInputSecure { Text("Secure input is on. Shortcuts may not work.") }
    Divider()
    if model.automatic {
      CommandButton(model: model, command: .stop)
    } else {
      // The preview and the confirmation come first, and those need the window.
      Button(model.canStart ? "Start Automatic Tiling" : "Preview and Start…") {
        if model.canStart { model.startAutomatic() } else { open() }
      }
    }
    Divider()
    Menu("Layout") { LayoutPickers(model: model) }.disabled(
      !model.automatic && (model.busy || !model.pending.isEmpty))
    ForEach(Self.groups, id: \.name) { group in
      Menu(group.name) {
        ForEach(group.commands, id: \.self) { CommandButton(model: model, command: $0) }
      }.disabled(!model.automatic)
    }
    Divider()
    Button("Open Spacegaucho") { open() }
    SettingsLink { Text("Settings…") }
    Button("Quit Spacegaucho") { NSApp.terminate(nil) }
  }

  private func open() {
    openWindow(id: "manager")
    NSApp.activate(ignoringOtherApps: true)
  }
}

/// A command with the shortcut that works for it now.
struct CommandButton: View {
  @ObservedObject var model: Manager
  let command: Command
  var body: some View {
    // Plain text, because a key equivalent would work a second time while the menu is open.
    Button(command.name + (model.working(command).map { "   \($0.symbols)" } ?? "")) {
      model.perform(command)
    }
  }
}

/// The commands for the window that had focus before this one, for use without shortcuts.
struct CommandBar: View {
  @ObservedObject var model: Manager
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Last focused window").font(.headline)
      HStack {
        ForEach([Command.float, .fullscreen, .balance], id: \.self) { command in
          Button(command.name) { model.perform(command) }
            .help(model.working(command)?.symbols ?? "No shortcut")
        }
      }.controlSize(.small)
      if model.isInputSecure {
        Label("Secure input is on. Shortcuts may not work.", systemImage: "lock")
      }
      let unavailable = Command.assignable.filter {
        model.shortcutProblems[$0]?.isWarning == false
      }
      if !unavailable.isEmpty {
        Label(
          "Unavailable shortcuts: " + unavailable.map(\.name).joined(separator: ", "),
          systemImage: "exclamationmark.triangle"
        ).fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}
