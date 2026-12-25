import AppKit
import AzulejosCore
import Combine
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

struct MenuBarIcon: View {
  // The signed app carries the vector in Contents/Resources. SwiftPM uses a resource bundle.
  static let mark: NSImage = {
    let url =
      Bundle.main.url(forResource: "MenuTile", withExtension: "svg")
      ?? Bundle.module.url(forResource: "MenuTile", withExtension: "svg")
    let image = url.flatMap(NSImage.init(contentsOf:)) ?? NSImage()
    image.size = NSSize(width: 18, height: 18)
    image.isTemplate = true
    return image
  }()

  @Environment(\.openSettings) private var openSettings
  /// Not the manager, which would draw the item again at every pass.
  @ObservedObject var requests: SettingsRequests

  /// This view exists as long as the app runs, so it opens the settings for everyone.
  var body: some View {
    Image(nsImage: Self.mark)
      .accessibilityLabel("Azulejos")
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
    let windows = model.menuWindows
    screens = model.connected.map { display in
      let layout = model.ownLayout(of: display) ?? model.layout
      let fullscreen = model.session.arrangement.view(display.id).isFullscreen
      return Screen(
        id: display.id,
        title: "\(names[display.id] ?? "Display") · \(fullscreen ? "Fullscreen" : layout.name)",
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

  /// The same rows with the checkmark where it is in `new`.
  func checked(as new: MenuContent) -> MenuContent {
    let focused = Set(new.screens.flatMap(\.rows).filter(\.isFocused).map(\.key))
    var next = self
    for screen in next.screens.indices {
      for row in next.screens[screen].rows.indices {
        next.screens[screen].rows[row].isFocused = focused.contains(
          next.screens[screen].rows[row].key)
      }
    }
    return next
  }
}

/// Publishes only what changes the menu. At every update SwiftUI takes the submenu off each item and
/// puts it back, even if nothing in it changed, and that closes an open one. The manager announces
/// changes at every pass.
@MainActor
final class MenuState: ObservableObject {
  @Published private(set) var content: MenuContent
  private let model: Manager
  private weak var open: NSMenu?
  private var changes: AnyCancellable?
  private var isDue = false

  init(_ model: Manager) {
    self.model = model
    content = MenuContent(model)
    // It is announced before the change, so look afterwards.
    changes = model.objectWillChange.sink { [weak self] in
      MainActor.assumeIsolated { self?.changed() }
    }
  }

  private func changed() {
    guard !isDue else { return }
    isDue = true
    Task { [weak self] in
      self?.isDue = false
      self?.refresh()
    }
  }

  func opened(_ menu: NSMenu) {
    open = nil
    refresh()
    open = menu
  }

  func closed(_ menu: NSMenu) {
    guard menu === open else { return }
    open = nil
    // The click that closed it comes first.
    changed()
  }

  /// While the menu is open its items stay where they are, also for the pointer. Only the checkmark
  /// follows, because the focus is read when the menu opens. An update also takes the highlight away,
  /// so it has to wait while there is one.
  private func refresh() {
    var next = MenuContent(model)
    if let open {
      guard open.highlightedItem == nil else { return }
      next = content.checked(as: next)
    }
    if next != content { content = next }
  }
}

struct MenuBar: View {
  @ObservedObject var state: MenuState
  /// Not observed.
  let model: Manager

  var body: some View {
    let content = state.content
    ForEach(content.screens) { screen in
      Section(screen.title) {
        if screen.rows.isEmpty { Text(content.empty) }
        ForEach(screen.rows, id: \.key) { row in
          Toggle(isOn: Binding(get: { row.isFocused }, set: { _ in model.focus(row) })) {
            Label {
              Text(verbatim: row.label)
            } icon: {
              row.icon
            }
          }.disabled(content.areRowsDisabled)
        }
      }
    }
    Divider()
    switch content.main {
    case .stop:
      // Always enabled. The manager is busy during a whole session.
      Button("Stop Tiling") { model.perform(.stop) }
      if content.isInputSecure { Text("Secure input is on. Shortcuts may not work.") }
    case .review: Button("Review Recovery…") { model.showSettings(.general) }
    case .waiting: Button("Waiting to Tile…") { model.showSettings(.general) }
    case .start: Button("Start Tiling") { model.begin() }.disabled(!content.canStart)
    }
    Menu("Layout") {
      LayoutPickers(choices: content.layouts) { command in
        // This may have changed since the menu opened.
        if !model.fixesLayout { model.perform(command) }
      }
    }.disabled(content.isLayoutFixed)
    if !content.groups.isEmpty {
      Menu("Window Commands") {
        ForEach(content.groups, id: \.name) { group in
          Menu(group.name) {
            ForEach(group.items, id: \.command) { item in
              Button(item.title) { model.perform(item.command) }
            }
          }
        }
      }
    }
    Divider()
    Button("Settings…") { model.showSettings() }
    Button("Quit Azulejos") { NSApp.terminate(nil) }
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
