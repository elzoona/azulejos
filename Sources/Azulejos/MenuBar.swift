import AppKit
import AzulejosCore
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

@MainActor
final class SettingsRequests: ObservableObject {
  @Published var count = 0
}

enum MenuBarIcon {
  // The signed app carries the vector in Contents/Resources. SwiftPM uses a resource bundle.
  @MainActor static let mark: NSImage = {
    let url =
      Bundle.main.url(forResource: "MenuTile", withExtension: "svg")
      ?? Bundle.module.url(forResource: "MenuTile", withExtension: "svg")
    let image = url.flatMap(NSImage.init(contentsOf:)) ?? NSImage()
    image.size = NSSize(width: 18, height: 18)
    image.isTemplate = true
    return image
  }()
}

/// Only a SwiftUI view can open the settings.
struct SettingsOpener: View {
  @Environment(\.openSettings) private var openSettings
  /// Not the manager, which would draw the item again at every pass.
  @ObservedObject var requests: SettingsRequests

  var body: some View {
    Color.clear
      .onChange(of: requests.count, initial: true) {
        guard requests.count > 0 else { return }
        openSettings()
        NSApp.activate(ignoringOtherApps: true)
      }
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

struct MenuWindow: Identifiable, Equatable {
  struct Key: Hashable {
    let generation: UUID
    let process: ProcessIdentity
    let slot: Int
    let window: UInt32
  }
  var key: Key { Key(generation: generation, process: process, slot: id, window: window) }
  var isFocused: Bool
  let isFloating: Bool
  let id: Int
  let generation: UUID
  let window: UInt32
  let display: UInt32
  let process: ProcessIdentity
  let label: String

  @MainActor var icon: NSImage {
    guard let app = NSRunningApplication(processIdentifier: process.pid),
      ProcessIdentity(app) == process, let image = app.icon?.copy() as? NSImage
    else {
      return NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil) ?? NSImage()
    }
    image.size = NSSize(width: 16, height: 16)
    return image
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
        isFloating: session.arrangement.floats[slot.id] != nil,
        id: slot.id, generation: menuGeneration, window: window.id, display: display,
        process: slot.process, label: title ?? (short + suffix))
    }
  }
}

/// Everything the menu shows. Clicks do not act on it but on the state of the manager at that time.
struct MenuContent: Equatable {
  struct Screen: Equatable, Identifiable {
    let id: UInt32
    let title: String
    var rows: [MenuWindow]
  }
  struct Group: Equatable {
    let name: String
    let items: [Item]
  }
  struct Item: Equatable {
    let command: Command
    let title: String
  }
  enum Main: Equatable { case stop, review, waiting, start }

  var screens: [Screen]
  let shows: MenuWindows
  /// Whether each window has a button to float or tile it. Only a running session can do that.
  let canFloat: Bool
  let empty: String
  let main: Main
  let canStart: Bool
  let areRowsDisabled: Bool
  let isInputSecure: Bool
  let layouts: LayoutChoices
  let isLayoutFixed: Bool
  /// Empty while nothing is tiled.
  let groups: [Group]

  private static let commands: [(name: String, commands: [Command])] = [
    ("Focus", Direction.allCases.map { .focus($0) } + [.focusNext, .focusPrevious]),
    (
      "Move Window",
      Direction.allCases.map { .move($0) } + [.sendPrevious, .sendNext, .makeMain, .float]
    ),
    ("Size", [.larger, .smaller, .balance, .turn, .fullscreen]),
  ]

  @MainActor init(_ model: Manager) {
    let names = Desktop.displayNames()
    shows = model.menuShows
    canFloat = model.automatic && model.menuShows == .floats
    let windows = model.menuShows == .hidden ? [] : model.menuWindows
    screens = model.connected.map { display in
      let isFullscreen = model.session.arrangement.view(display.id).isFullscreen
      let layout = isFullscreen ? "Fullscreen" : (model.ownLayout(of: display) ?? model.layout).name
      return Screen(
        id: display.id, title: "\(names[display.id] ?? "Display") · \(layout)",
        rows: windows.filter { $0.display == display.id })
    }
    empty = model.automatic || model.hasPreview ? "No managed windows" : "Not tiled"
    main =
      if model.automatic {
        .stop
      } else if model.blocked || !model.pending.isEmpty {
        .review
      } else if model.wantsTiling {
        .waiting
      } else {
        .start
      }
    canStart = !model.busy
    areRowsDisabled = !model.automatic && model.busy
    isInputSecure = model.automatic && model.isInputSecure
    layouts = LayoutChoices(model)
    isLayoutFixed = model.fixesLayout
    groups =
      model.automatic
      ? Self.commands.map { group in
        Group(
          name: group.name,
          items: group.commands.map { command in
            // Plain text, because a key equivalent would work a second time while the menu is open.
            let keys = model.working(command).map { "   \($0.symbols)" } ?? ""
            return Item(command: command, title: command.name + keys)
          })
      } : []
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
