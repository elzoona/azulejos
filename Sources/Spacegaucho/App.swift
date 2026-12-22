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
    }.defaultSize(width: 620, height: 560)
    Window("Activity Log", id: "activity") {
      ActivityWindow(log: delegate.manager.activity)
    }.defaultSize(width: 780, height: 440)
      .keyboardShortcut("l", modifiers: [.command, .shift])
    Settings { Preferences(model: delegate.manager).padding().frame(width: 360) }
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

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard manager.busy || (manager.pending != nil && manager.restoreOnQuit && !manager.blocked)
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
    guard manager.pending != nil, manager.restoreOnQuit, !manager.blocked else {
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
      Picker("Layout", selection: $model.axis) {
        ForEach(Axis.allCases, id: \.self) { Text($0.rawValue) }
      }.pickerStyle(.segmented)
      Stepper("Gap \(Int(model.gap)) pt", value: $model.gap, in: SavedSettings.gaps, step: 2)
    }.disabled(!model.automatic && (model.busy || model.pending != nil))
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
      HStack {
        Picker("App", selection: $model.selection) {
          Text("Simulation").tag(nil as ProcessIdentity?)
          ForEach(
            model.apps.keys.sorted { model.apps[$0, default: ""] < model.apps[$1, default: ""] },
            id: \.self
          ) { key in
            Text(model.apps[key] ?? "").tag(Optional(key))
          }
        }
        Button("Refresh apps") { model.refreshApps() }
        Button("Preview") { model.preview() }.keyboardShortcut("p")
      }.disabled(model.busy || model.pending != nil || model.blocked)
      Preferences(model: model)
      Diagram(model: model).frame(height: 132)
      Text(model.message).font(.callout).foregroundStyle(.secondary)
      if model.automatic {
        VStack(alignment: .leading, spacing: 8) {
          Text("Global shortcuts").font(.headline)
          Text(
            "Hold ⌃⌥⌘ and press ← or → to focus, Space to flip the layout, ↑ or ↓ to change gaps, or Esc to stop and restore."
          )
          Button("Stop and restore") { model.stopAutomatic() }.buttonStyle(.borderedProminent)
        }
        Spacer()
      } else if let pending = model.pending {
        Text("\(pending.originals.count) window(s) saved for restoration").font(.headline)
        Spacer()
        HStack {
          if !model.restoreOnQuit {
            Toggle("Other managers are off", isOn: $model.confirmed)
          }
          Button("Clear if app exited") { model.clearExited() }
          Spacer()
          Button("Restore originals") { model.restore() }.disabled(
            !model.restoreOnQuit && !model.confirmed
          ).buttonStyle(.borderedProminent)
        }.disabled(model.busy || model.blocked)
      } else {
        List(model.tracker.slots.filter { model.hasPreview && $0.binding != nil }) { slot in
          HStack {
            Toggle(
              "Window \(slot.id)",
              isOn: Binding(
                get: { model.chosen.contains(slot.id) },
                set: { value in
                  if value { model.chosen.insert(slot.id) } else { model.chosen.remove(slot.id) }
                  model.includeNew = false
                  model.confirmed = false
                }))
            Spacer()
            Text(summary(slot.lastSeen.frame))
            if let target = model.plan.first(where: { $0.slot == slot.id }) {
              Text("→ " + summary(target.target)).foregroundStyle(.secondary)
            }
          }.monospacedDigit()
        }.disabled(model.busy)
        Toggle(
          "Include all current and future eligible windows of this app",
          isOn: Binding(
            get: { model.includeNew },
            set: { enabled in
              model.includeNew = enabled
              model.confirmed = false
              if enabled {
                model.chosen = Set(model.tracker.slots.filter { $0.binding != nil }.map(\.id))
              }
            })
        ).disabled(model.busy || model.selection == nil || !model.hasPreview || model.blocked)
        HStack {
          Toggle("Other managers are off. Test windows only.", isOn: $model.confirmed)
          Spacer()
          if model.includeNew {
            Button("Start automatic tiling") { model.startAutomatic() }
              .disabled(!model.canStart).buttonStyle(.borderedProminent)
          } else {
            Button("Tile once") { model.tile() }.buttonStyle(.borderedProminent)
              .disabled(
                !model.confirmed || model.plan.isEmpty || model.plan.count != model.chosen.count)
          }
        }.disabled(model.busy || model.selection == nil || model.blocked)
      }
    }.padding(22).frame(minWidth: 600, minHeight: 530)
      .onDisappear { dismissWindow(id: "activity") }
      .onAppear { if !model.blocked && model.pending == nil { model.preview() } }
  }

  func summary(_ frame: CGRect) -> String {
    String(format: "%.0f × %.0f at %.0f, %.0f", frame.width, frame.height, frame.minX, frame.minY)
  }
}

struct Diagram: View {
  @ObservedObject var model: Manager
  var body: some View {
    let displays = model.displays
    let plan = model.plan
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
