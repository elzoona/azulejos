import AppKit
import AzulejosCore
import SwiftUI
import UniformTypeIdentifiers

/// What happens to the windows of an app.
enum AppRule: CaseIterable {
  case tile, float, leave
  var name: String {
    switch self {
    case .tile: "Tile"
    case .float: "Float"
    case .leave: "Leave alone"
    }
  }
}

struct InstalledApp {
  let name: String
  let url: URL?

  @MainActor
  init?(bundle: String) {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
      return nil
    }
    self.init(name: FileManager.default.displayName(atPath: url.path), url: url)
  }

  init(name: String, url: URL?) {
    self.name = name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    self.url = url
  }
}

struct RuleRow: Identifiable {
  let bundle: String
  let name: String
  let url: URL?
  var id: String { bundle }
}

struct SettingsView: View {
  @ObservedObject var model: Manager
  var body: some View {
    TabView {
      LayoutPane(model: model)
        .tabItem { Label("Layout", systemImage: "rectangle.split.3x1") }
      AppsPane(model: model)
        .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
      ShortcutsPane(model: model)
        .tabItem { Label("Shortcuts", systemImage: "keyboard") }
    }.frame(width: 560, height: 540)
  }
}

struct LayoutPane: View {
  @ObservedObject var model: Manager
  var body: some View {
    Form {
      Section("Layout") { LayoutPickers(model: model) }.disabled(model.fixesLayout)
      Section {
        LabeledContent("Gap between tiles") {
          HStack {
            Text("\(Int(model.gap)) pt").monospacedDigit()
            Stepper(
              "Gap between tiles", value: Binding(get: { model.gap }, set: { model.gap = $0 }),
              in: SavedSettings.gaps, step: LayoutSettings.gapStep
            ).labelsHidden()
          }
        }
      }.disabled(model.fixesLayout)
      Section("Settings file") { FileRow(model: model) }
    }.formStyle(.grouped)
  }
}

private struct FileRow: View {
  @ObservedObject var model: Manager
  var body: some View {
    LabeledContent {
      Button("Show in Finder") {
        NSWorkspace.shared.activateFileViewerSelecting([model.settingsURL])
      }
    } label: {
      Text((model.settingsURL.path as NSString).abbreviatingWithTildeInPath)
        .textSelection(.enabled)
      Text(
        "Back up this file to keep your settings. The others in its folder belong to this Mac.")
    }
    if model.settingsFailed || model.blocked {
      Label(
        "The file could not be read or written, so changes may not be saved. Open Log for details.",
        systemImage: "exclamationmark.triangle"
      ).foregroundStyle(.red)
    }
  }
}

/// `@State` is a macro that the Command Line Tools cannot expand.
@MainActor
final class AppsPaneState: ObservableObject {
  @Published var selection: String?
  @Published var picks = false
}

/// The rule of every running app and of those that have one of their own.
struct AppsPane: View {
  @ObservedObject var model: Manager
  @StateObject private var state = AppsPaneState()

  var body: some View {
    Form {
      Section {
        Picker(
          "Apps opened later",
          selection: Binding(get: { model.choice.newApps }, set: { model.includeNewApps($0) })
        ) {
          Text(AppRule.tile.name).tag(true)
          Text(AppRule.leave.name).tag(false)
        }
      } footer: {
        Text("Apps that float keep the size and place you give them, outside the layout.")
      }
      Section("Apps") {
        List(selection: $state.selection) {
          ForEach(model.ruleRows(installed: InstalledApp.init(bundle:))) { row in
            RuleRowView(model: model, row: row).tag(row.bundle)
          }
        }.frame(height: 290)
        HStack {
          Button("Add App…") { state.picks = true }
          Spacer()
          Button("Use Default") { state.selection.map(model.resetRule(for:)) }
            .disabled(state.selection.map(model.choice.isChanged) != true)
            .help("Forget your rule for the selected app")
        }
      }
    }.formStyle(.grouped)
      .onAppear { model.refreshApps() }
      .fileImporter(isPresented: $state.picks, allowedContentTypes: [.application]) { result in
        guard case .success(let url) = result, let bundle = Bundle(url: url)?.bundleIdentifier
        else { return }
        // Whoever looks for an app that is not running wants it out of the layout.
        model.setRule(.float, for: bundle)
        state.selection = bundle.lowercased()
      }
      .fileDialogDefaultDirectory(URL(filePath: "/Applications"))
  }
}

private struct RuleRowView: View {
  @ObservedObject var model: Manager
  let row: RuleRow
  var body: some View {
    HStack {
      Image(
        nsImage: row.url.map { NSWorkspace.shared.icon(forFile: $0.path) }
          ?? NSWorkspace.shared.icon(for: .application)
      ).resizable().frame(width: 22, height: 22).accessibilityHidden(true)
      Text(row.name)
      Spacer()
      Picker(
        row.name,
        selection: Binding(
          get: { model.rule(for: row.bundle) }, set: { model.setRule($0, for: row.bundle) })
      ) {
        ForEach(AppRule.allCases, id: \.self) { Text($0.name) }
      }.labelsHidden().fixedSize()
    }
  }
}
