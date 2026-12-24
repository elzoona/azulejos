import AppKit
import SpacegauchoCore
import SwiftUI
import os

/// Only shortened menu text crosses from the AX worker to the UI.
final class MenuTitles: Sendable {
  private let values = OSAllocatedUnfairLock(initialState: [ProcessIdentity: [UInt32: String]]())

  static func short(_ title: String) -> String? {
    guard !title.contains("/"), !title.contains("\\") else { return nil }
    let text = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard !text.isEmpty else { return nil }
    return text.count > 36 ? String(text.prefix(35)) + "…" : text
  }

  func replace(for process: ProcessIdentity, with titles: [UInt32: String]) {
    let labels = titles.compactMapValues(Self.short)
    values.withLock { $0[process] = labels }
  }

  func retain(_ processes: Set<ProcessIdentity>) {
    values.withLock { $0 = $0.filter { processes.contains($0.key) } }
  }

  func label(for process: ProcessIdentity, window: UInt32) -> String? {
    values.withLock { $0[process]?[window] }
  }
}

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

/// A focused window belongs to a process launch. Background apps also report a focused window.
final class MenuFocus: Sendable {
  private let windows = OSAllocatedUnfairLock(initialState: [ProcessIdentity: UInt32]())

  func record(_ window: UInt32?, for process: ProcessIdentity) {
    windows.withLock { $0[process] = window }
  }

  func retain(_ processes: Set<ProcessIdentity>) {
    windows.withLock { $0 = $0.filter { processes.contains($0.key) } }
  }

  func window(in process: ProcessIdentity) -> UInt32? {
    windows.withLock { $0[process] }
  }
}

struct MenuWindow: Identifiable {
  struct Key: Hashable {
    let generation: UUID
    let process: ProcessIdentity
    let slot: Int
    let window: UInt32
  }
  var key: Key { Key(generation: generation, process: process, slot: id, window: window) }
  let isFocused: Bool
  let id: Int
  let generation: UUID
  let window: UInt32
  let display: UInt32
  let process: ProcessIdentity
  let label: String

  @MainActor var icon: Image {
    guard let app = NSRunningApplication(processIdentifier: process.pid),
      ProcessIdentity(app) == process, let image = app.icon?.copy() as? NSImage
    else { return Image(systemName: "macwindow") }
    image.size = NSSize(width: 16, height: 16)
    return Image(nsImage: image)
  }
}

extension Manager {
  var menuWindows: [MenuWindow] {
    let names = Dictionary(apps.map { ($0.process, $0.name) }) { first, _ in first }
    let focused = menuFront.flatMap { menuFocus.window(in: $0) }
    let slots = session.tracker.slots.filter { $0.binding != nil }
    let counts = Dictionary(grouping: slots, by: \.process)
    var indices: [ProcessIdentity: Int] = [:]
    return slots.compactMap { slot in
      guard let window = slot.binding, let display = session.arrangement.shownDisplay(of: slot.id),
        let name = names[slot.process]
      else { return nil }
      let index = indices[slot.process, default: 0] + 1
      indices[slot.process] = index
      let suffix = counts[slot.process]?.count == 1 ? "" : " \(index)"
      let short = name.count > 28 ? String(name.prefix(27)) + "…" : name
      let title = menuTitles.label(for: slot.process, window: window.id)
      return MenuWindow(
        isFocused: slot.process == menuFront && window.id == focused,
        id: slot.id, generation: menuGeneration, window: window.id, display: display,
        process: slot.process, label: title ?? (short + suffix))
    }
  }
}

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
    let names = Desktop.displayNames()
    let windows = model.menuWindows
    ForEach(model.connected, id: \.id) { display in
      let layout = model.ownLayout(of: display) ?? model.layout
      let fullscreen = model.session.arrangement.view(display.id).isFullscreen
      let rows = windows.filter { $0.display == display.id }
      Section("\(names[display.id] ?? "Display") · \(fullscreen ? "Fullscreen" : layout.name)") {
        if rows.isEmpty { Text(model.hasPreview ? "No managed windows" : "No preview") }
        ForEach(rows, id: \.key) { row in
          Toggle(isOn: Binding(get: { row.isFocused }, set: { _ in model.focus(row) })) {
            Label {
              Text(verbatim: row.label)
            } icon: {
              row.icon
            }
          }.disabled(model.paused || (!model.automatic && model.busy))
        }
      }
    }
    Divider()
    if model.automatic {
      Button("Pause Tiling") { model.pause() }.disabled(model.paused)
      if model.isInputSecure { Text("Secure input is on. Shortcuts may not work.") }
    } else if model.blocked || !model.pending.isEmpty {
      Button("Review Recovery…") { open() }
    } else if model.paused {
      Button("Resume Tiling") {
        Task {
          await model.resume()?.value
          if !model.automatic { open() }
        }
      }.disabled(model.busy)
    } else {
      Button(model.canStart ? "Start Automatic Tiling" : "Preview and Start…") {
        if model.canStart { model.startAutomatic() } else { open() }
      }.disabled(model.busy)
    }
    Menu("Layout") { LayoutPickers(model: model) }.disabled(
      !model.automatic && (model.busy || !model.pending.isEmpty))
    if model.automatic {
      Menu("Window Commands") {
        ForEach(Self.groups, id: \.name) { group in
          Menu(group.name) {
            ForEach(group.commands, id: \.self) { CommandButton(model: model, command: $0) }
          }
        }
      }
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
