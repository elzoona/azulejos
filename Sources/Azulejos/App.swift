import AppKit
import ApplicationServices
import AzulejosCore
import SwiftUI

@main
enum PreviewEntry {
  @MainActor
  static func main() {
    if CommandLine.arguments.contains("--check-accessibility") {
      DispatchQueue.global().async {
        print(AXIsProcessTrusted() ? "granted" : "denied")
        exit(0)
      }
      dispatchMain()
    }
    AzulejosApp.main()
  }
}

struct AzulejosApp: App {
  @NSApplicationDelegateAdaptor(Delegate.self) var delegate

  /// The menu bar item is not a scene, so these are the only ones. Neither opens at launch.
  var body: some Scene {
    Settings { SettingsView(model: delegate.manager) }.defaultLaunchBehavior(.suppressed)
    Window("Activity Log", id: "activity") {
      ActivityWindow(log: delegate.manager.activity)
    }.defaultSize(width: 780, height: 440)
      .keyboardShortcut("l", modifiers: [.command, .shift])
      .defaultLaunchBehavior(.suppressed)
  }
}

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
  let manager: Manager
  let menu: MenuState
  private var panel: MenuPanel?
  private let reply: (Bool) -> Void
  /// Where the app kept its files, the newest first. It moved to `~/.config` and was renamed before
  /// that, both on 2026-12-24.
  private static let earlier = ["Azulejos Swift Preview", "Spacegaucho Swift Preview"].map {
    URL.applicationSupportDirectory.appendingPathComponent($0, isDirectory: true)
  }

  override convenience init() {
    self.init(manager: Manager(earlier: Self.earlier)) {
      NSApp.reply(toApplicationShouldTerminate: $0)
    }
  }

  init(manager: Manager, reply: @escaping (Bool) -> Void) {
    self.manager = manager
    menu = MenuState(manager)
    self.reply = reply
    super.init()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    panel = MenuPanel(menu, manager)
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.manager.updateMenuFront(ownsKeyWindow: MenuPanel.ownsKeyWindow)
      }
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(menuOpened(_:)), name: NSMenu.didBeginTrackingNotification,
      object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(menuClosed(_:)), name: NSMenu.didEndTrackingNotification,
      object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.manager.spaceChanged() }
    }
    manager.begin()
    if manager.blocked || manager.needsAccess { manager.showSettings(.general) }
  }

  /// Opening the app again is the way in when the menu bar has no room for its item.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    manager.showSettings()
    return false
  }

  @objc private func menuOpened(_ notification: Notification) {
    guard let menu = notification.object as? NSMenu, menu.supermenu == nil else { return }
    self.menu.opened(menu)
    manager.refreshMenuFocus(ownsKeyWindow: MenuPanel.ownsKeyWindow)
  }

  @objc private func menuClosed(_ notification: Notification) {
    if let menu = notification.object as? NSMenu { self.menu.closed(menu) }
  }

  /// The menu bar item stays, and a running session must not end by closing a window.
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard manager.busy || (!manager.pending.isEmpty && manager.restoreOnQuit && !manager.blocked)
    else { return .terminateNow }
    manager.stopAutomatic()
    if manager.busy {
      manager.quitting = { self.restoreAndQuit() }
    } else {
      restoreAndQuit()
    }
    return .terminateLater
  }

  private func restoreAndQuit() {
    guard !manager.pending.isEmpty, manager.restoreOnQuit, !manager.blocked else {
      reply(true)
      return
    }
    manager.quitting = { self.reply(true) }
    manager.restore()
  }
}

/// The layout of every connected display, and that of all others.
struct LayoutChoices: Equatable {
  struct Screen: Equatable, Identifiable {
    let id: UInt32
    let key: String
    let name: String
    /// Nil if it follows the default.
    let layout: TileLayout?
  }
  let screens: [Screen]
  let layout: TileLayout

  @MainActor init(_ model: Manager) {
    let names = Desktop.displayNames()
    screens = model.connected.map {
      Screen(
        id: $0.id, key: $0.key, name: names[$0.id] ?? "Display", layout: model.ownLayout(of: $0))
    }
    layout = model.layout
  }
}

struct LayoutPicker: View {
  let screen: LayoutChoices.Screen
  /// The default layout.
  let usual: TileLayout
  let perform: @MainActor (Command) -> Void
  var body: some View {
    Picker(
      screen.name,
      selection: Binding(
        get: { screen.layout }, set: { perform(.displayLayout(screen.key, $0)) })
    ) {
      Text("Default (\(usual.name))").tag(TileLayout?.none)
      ForEach(TileLayout.allCases, id: \.self) { Text($0.name).tag(TileLayout?.some($0)) }
    }
  }
}

struct LayoutPickers: View {
  let choices: LayoutChoices
  let perform: @MainActor (Command) -> Void
  var body: some View {
    ForEach(choices.screens) { screen in
      LayoutPicker(screen: screen, usual: choices.layout, perform: perform)
    }
    Picker(
      "Default layout",
      selection: Binding(get: { choices.layout }, set: { perform(.defaultLayout($0)) })
    ) {
      ForEach(TileLayout.allCases, id: \.self) { Text($0.name) }
    }
  }
}

/// What would be tiled and where, for trying a part of the apps by hand.
struct DeveloperPane: View {
  @ObservedObject var model: Manager
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Diagram(displays: model.displays, names: Desktop.displayNames(), tiles: model.tiles)
        .frame(height: 200)
      Text(model.message).font(.callout).foregroundStyle(.secondary)
      if !model.savesSettings && !model.blocked {
        Text(
          "Tiling is off because settings.json could not be loaded. Repair the file and reopen Azulejos."
        )
      }
      if model.automatic { CommandBar(model: model) }
      AppList(model: model).disabled(!model.automatic && (model.busy || model.blocked))
      HStack {
        if model.automatic || model.wantsTiling {
          Text("Turn tiling off to preview without moving windows.").font(.callout)
            .foregroundStyle(.secondary)
          Spacer()
          Button("Stop and restore") { model.perform(.stop) }
        } else {
          Toggle("Other window managers are off", isOn: $model.confirmed)
            .disabled(!model.hasPreview)
          Spacer()
          Button("Preview") { model.preview() }.keyboardShortcut("p")
          Button("Start with these apps") { model.startAutomatic() }.disabled(!model.canStart)
        }
      }.disabled(!model.automatic && (model.busy || model.blocked || !model.pending.isEmpty))
    }.padding(20)
  }
}

/// Every app that could be tiled, with its windows, whether it is included and whether it floats.
struct AppList: View {
  @ObservedObject var model: Manager
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Apps").font(.headline)
        Spacer()
        Button("Include none") { model.includeAll(false) }
        Button("Include all") { model.includeAll(true) }
      }
      List(model.apps) { app in
        HStack {
          Toggle(
            app.name,
            isOn: Binding(
              get: { model.isIncluded(app) }, set: { model.include(app, $0) }))
          Spacer()
          Text(status(app)).foregroundStyle(.secondary).monospacedDigit()
          Toggle(
            "Float",
            isOn: Binding(get: { model.floats(app) }, set: { model.float(app, $0) })
          )
          .disabled(!model.isIncluded(app) || !model.canFloat(app))
          .help("Leave the windows of this app out of the layout")
          .accessibilityLabel("Float \(app.name)")
        }
      }.frame(minHeight: 150)
      Toggle(
        "Also tile apps that are opened later",
        isOn: Binding(get: { model.choice.newApps }, set: { model.includeNewApps($0) }))
    }
  }

  private func status(_ app: AppEntry) -> String {
    guard model.isIncluded(app) else { return "Ignored" }
    if model.session.setAside.contains(app.process) {
      return "Set aside, see the log. Turn it off and on, or reopen the app"
    }
    if model.unreadable.contains(app.process) { return "Not responding" }
    return switch model.windowCount(app.process) {
    case nil: ""
    case 1: "1 window"
    case let count?: "\(count) windows"
    }
  }
}
