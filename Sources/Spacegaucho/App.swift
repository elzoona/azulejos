import AppKit
import ApplicationServices
import SpacegauchoCore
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
    SpacegauchoApp.main()
  }
}

struct SpacegauchoApp: App {
  @NSApplicationDelegateAdaptor(Delegate.self) var delegate

  var body: some Scene {
    Window("Spacegaucho · Swift Preview", id: "manager") {
      Panel(model: delegate.manager)
    }.defaultSize(width: 680, height: 680)
    Window("Activity Log", id: "activity") {
      ActivityWindow(log: delegate.manager.activity)
    }.defaultSize(width: 780, height: 440)
      .keyboardShortcut("l", modifiers: [.command, .shift])
    Settings {
      TabView {
        Preferences(model: delegate.manager).padding().frame(width: 460)
          .tabItem { Label("Layout", systemImage: "rectangle.split.3x1") }
        ShortcutsPane(model: delegate.manager).frame(width: 560, height: 560)
          .tabItem { Label("Shortcuts", systemImage: "keyboard") }
      }
    }
    MenuBarExtra {
      MenuBar(model: delegate.manager)
    } label: {
      MenuBarIcon(model: delegate.manager)
    }
  }
}

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
  let manager: Manager
  private let reply: (Bool) -> Void

  override convenience init() {
    self.init(manager: Manager()) { NSApp.reply(toApplicationShouldTerminate: $0) }
  }

  init(manager: Manager, reply: @escaping (Bool) -> Void) {
    self.manager = manager
    self.reply = reply
    super.init()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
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

struct Preferences: View {
  @ObservedObject var model: Manager
  var body: some View {
    HStack {
      Picker("Layout", selection: Binding(get: { model.layout }, set: { model.layout = $0 })) {
        ForEach(TileLayout.allCases, id: \.self) { Text($0.name) }
      }.pickerStyle(.segmented)
      Stepper(
        "Gap \(Int(model.gap)) pt", value: Binding(get: { model.gap }, set: { model.gap = $0 }),
        in: SavedSettings.gaps, step: LayoutSettings.gapStep)
    }.disabled(!model.automatic && (model.busy || !model.pending.isEmpty))
  }
}

struct Panel: View {
  @Environment(\.openWindow) private var openWindow
  @Environment(\.dismissWindow) private var dismissWindow
  @ObservedObject var model: Manager
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Label("Window layout", systemImage: "rectangle.split.3x1").font(.title2.bold())
        Spacer()
        Button {
          openWindow(id: "activity")
        } label: {
          Label("Log", systemImage: "list.bullet.rectangle")
        }
        Button("Accessibility…") {
          if let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
          {
            NSWorkspace.shared.open(url)
          }
        }
      }
      Preferences(model: model)
      Diagram(model: model).frame(height: 132)
      Text(model.message).font(.callout).foregroundStyle(.secondary)
      if model.automatic {
        CommandBar(model: model)
        AppList(model: model)
        HStack {
          Spacer()
          Button("Stop and restore") { model.perform(.stop) }.buttonStyle(.borderedProminent)
        }
      } else if !model.pending.isEmpty {
        Text("\(model.pending.count) window(s) saved for restoration").font(.headline)
        Spacer()
        HStack {
          if !model.restoreOnQuit {
            Toggle("Other managers are off", isOn: $model.confirmed)
          }
          Button("Clear exited apps") { model.clearExited() }
          Spacer()
          Button("Restore originals") { model.restore() }.disabled(
            !model.restoreOnQuit && !model.confirmed
          ).buttonStyle(.borderedProminent)
        }.disabled(model.busy || model.blocked)
      } else {
        AppList(model: model).disabled(model.busy || model.blocked)
        Text(
          "Windows of the apps that are turned on will be moved and resized. Their original frames are saved first and restored when you stop or quit."
        ).font(.callout).fixedSize(horizontal: false, vertical: true)
        HStack {
          Toggle("Other window managers are off", isOn: $model.confirmed)
            .disabled(!model.hasPreview || model.simulated)
          Spacer()
          Button("Simulate") { model.simulate() }
          Button("Preview") { model.preview() }.keyboardShortcut("p")
          Button("Start automatic tiling") { model.startAutomatic() }
            .disabled(!model.canStart).buttonStyle(.borderedProminent)
        }.disabled(model.busy || model.blocked)
      }
    }.padding(22).frame(minWidth: 640, minHeight: 600)
      .onDisappear { dismissWindow(id: "activity") }
      .onAppear { if !model.blocked && model.pending.isEmpty { model.preview() } }
  }
}

/// Every app that could be tiled, with its windows and whether it is included.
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
        }
      }.frame(minHeight: 150)
      Toggle(
        "Also tile apps that are opened later",
        isOn: Binding(get: { model.choice.newApps }, set: { model.includeNewApps($0) }))
    }
  }

  private func status(_ app: AppEntry) -> String {
    guard model.isIncluded(app) else { return "Left alone" }
    if model.session.setAside.contains(app.process) {
      return "Set aside after failed moves. Turn off and on to retry"
    }
    if model.unreadable.contains(app.process) { return "Not responding" }
    return switch model.windowCount(app.process) {
    case nil: ""
    case 1: "1 window"
    case let count?: "\(count) windows"
    }
  }
}

struct Diagram: View {
  @ObservedObject var model: Manager
  var body: some View {
    let displays = model.displays
    let plan = model.session.plan
    Canvas { context, size in
      let bounds = displays.reduce(CGRect.null) { $0.union($1.area) }
      guard !bounds.isNull else { return }
      let scale = min(size.width / bounds.width, size.height / bounds.height)
      func project(_ area: CGRect) -> CGRect {
        CGRect(
          x: (area.midX - bounds.midX) * scale + size.width / 2 - area.width * scale / 2,
          y: (area.midY - bounds.midY) * scale + size.height / 2 - area.height * scale / 2,
          width: area.width * scale, height: area.height * scale)
      }
      for display in displays {
        context.fill(Path(project(display.area)), with: .color(.secondary.opacity(0.18)))
      }
      for tile in plan {
        let rect = project(tile.target)
        context.fill(
          Path(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerRadius: 4), with: .color(.accentColor)
        )
        context.draw(
          Text("\(tile.slot)").foregroundColor(.white), at: CGPoint(x: rect.midX, y: rect.midY))
      }
    }
  }
}
