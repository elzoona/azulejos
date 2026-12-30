import AppKit
import AzulejosCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// What happens to the windows of an app.
enum AppRule: CaseIterable {
  case tile, float, ignore
  var name: String {
    switch self {
    case .tile: "Tile"
    case .float: "Float"
    case .ignore: "Ignore"
    }
  }
  var detail: String {
    switch self {
    case .tile: "Arranges its windows automatically."
    case .float:
      "Keeps the size and place you give its windows. Shortcuts still work, except for resizing."
    case .ignore:
      "Never touches its windows. Shortcuts can’t move, resize or float them either."
    }
  }
}

extension WindowKind {
  var name: String {
    switch self {
    case .finderCopy: "Finder copy window"
    case .update: "App update windows"
    }
  }
  var detail: String {
    switch self {
    case .finderCopy: "Shows the progress and asks before it replaces a file."
    case .update: "For apps that update themselves with Sparkle, such as iTerm2."
    }
  }
  /// The app whose icon it gets. An unknown one has the icon of apps in general.
  fileprivate var app: String? { self == .finderCopy ? "com.apple.finder" : nil }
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

enum SettingsTab { case general, layout, apps, shortcuts, developer }

struct SettingsView: View {
  @ObservedObject var model: Manager
  var body: some View {
    TabView(selection: $model.tab) {
      GeneralPane(model: model).frame(width: 560, height: 540)
        .tabItem { label("General", "gearshape") }.tag(SettingsTab.general)
      LayoutPane(model: model).frame(width: 560, height: 540)
        .tabItem { label("Layout", "rectangle.split.3x1") }.tag(SettingsTab.layout)
      AppsPane(model: model).frame(width: 560, height: 540)
        .tabItem { label("Apps", "square.grid.2x2") }.tag(SettingsTab.apps)
      ShortcutsPane(model: model).frame(width: 560, height: 540)
        .tabItem { label("Shortcuts", "keyboard") }.tag(SettingsTab.shortcuts)
      DeveloperPane(model: model).frame(width: 640, height: 700)
        .tabItem { label("Developer", "hammer") }.tag(SettingsTab.developer)
    }
  }

  private func label(_ title: String, _ symbol: String) -> some View {
    Label {
      Text(title)
    } icon: {
      Image(nsImage: TabIcon.image(symbol))
    }
  }
}

struct GeneralPane: View {
  @Environment(\.openWindow) private var openWindow
  @ObservedObject var model: Manager
  @StateObject private var login = LoginItem()

  var body: some View {
    Form {
      Section {
        Toggle(
          isOn: Binding(
            get: { model.automatic || model.wantsTiling },
            set: { $0 ? model.begin() : model.perform(.stop) })
        ) {
          Text("Tile windows")
          Text(model.message)
        }.disabled(model.blocked)
        if model.needsAccess {
          LabeledContent("Accessibility access is off") {
            Button("Open System Settings…") { Desktop.openAccessSettings() }
          }
        }
      } footer: {
        Text("Windows get their original size and position back when you turn this off.")
      }
      if !model.automatic, !model.pending.isEmpty {
        Section("Recovery") {
          LabeledContent("\(model.pending.count) window(s) to restore") {
            HStack {
              Button("Clear exited apps") { model.clearExited() }
              Button("Restore originals") { model.restoreNow() }
            }
          }
        }.disabled(model.busy || model.blocked)
      }
      Section {
        Toggle(isOn: Binding(get: { login.isOn }, set: { login.set($0) })) {
          Text("Open at login")
          if let note = login.note { Text(note) }
        }
      }
      Section {
        Picker(selection: $model.whenQuitting) {
          Text("Restore windows").tag(QuitChoice.restore)
          Text("Leave windows in place").tag(QuitChoice.leave)
        } label: {
          Text("When you quit Azulejos")
          Text(
            model.whenQuitting == .restore
              ? "Windows get their original size and position back."
              : "Windows stay in their tiles. You can still turn tiling off later to get the originals back."
          )
        }
      }
      Section {
        Picker(selection: $model.menuShows) {
          Text("With float buttons").tag(MenuWindows.floats)
          Text("Names only").tag(MenuWindows.names)
          Text("Hidden").tag(MenuWindows.hidden)
        } label: {
          Text("Windows in the menu")
          Text("A float button sets an app to float or tiles it again, as in Apps.")
        }
      }
      Section {
        LabeledContent("Activity log") {
          Button("Show Log") { openWindow(id: "activity") }
        }
        LabeledContent("Version", value: Self.version)
      }
    }.formStyle(.grouped).onAppear { login.refresh() }
  }

  private static var version: String {
    let info = Bundle.main.infoDictionary
    return "\(info?["CFBundleShortVersionString"] as? String ?? "Development") beta"
  }
}

/// macOS keeps this choice, and the user can also change it in System Settings.
@MainActor
final class LoginItem: ObservableObject {
  @Published private(set) var isOn = false
  @Published private(set) var note: String?

  func refresh() {
    let status = SMAppService.mainApp.status
    isOn = status == .enabled || status == .requiresApproval
    note =
      status == .requiresApproval
      ? "Allow it in System Settings under General, Login Items & Extensions." : nil
  }

  func set(_ on: Bool) {
    do {
      if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
      refresh()
    } catch {
      refresh()
      note = "macOS refused: \(error.localizedDescription)"
    }
  }
}

struct LayoutPane: View {
  @ObservedObject var model: Manager
  @StateObject private var state = AppsPaneState()
  var body: some View {
    Form {
      Section("Layout") {
        LayoutPickers(choices: LayoutChoices(model)) { model.perform($0) }
      }.disabled(model.fixesLayout)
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
      MainAppsSection(model: model, state: state).disabled(model.fixesLayout)
      Section("Settings file") { FileRow(model: model) }
    }.formStyle(.grouped)
      .onAppear { model.refreshApps() }
      .picksApp(state) { model.addMainApp($0) }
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
        "Back up this file to keep your settings. The others in its folder belong to this Mac. If you edit it, choose Reload Settings in the menu afterwards."
      )
    }
    if model.settingsFailed || model.blocked {
      Label(
        "The file could not be read or written, or was edited and not reloaded, so changes may not be saved. Open Log for the reason. Then choose Reload Settings in the menu.",
        systemImage: "exclamationmark.triangle"
      ).foregroundStyle(.red)
    }
  }
}

/// `@State` is a macro that the Command Line Tools cannot expand.
@MainActor
final class AppsPaneState: ObservableObject {
  @Published var picks = false
}

/// The apps that are not treated like all others.
struct AppsPane: View {
  @ObservedObject var model: Manager
  @StateObject private var state = AppsPaneState()

  var body: some View {
    let exceptions = model.exceptions(installed: InstalledApp.init(bundle:))
    let floats = model.defaultFloats(installed: InstalledApp.init(bundle:))
    Form {
      Section {
        ForEach(exceptions) { RuleRowView(model: model, row: $0, isRemovable: true) }
        if exceptions.isEmpty {
          Text(model.choice.newApps ? "No exceptions" : "No apps").foregroundStyle(.secondary)
        }
        AddAppMenu(rows: model.addableApps, state: state) { model.addException($0) }
      } header: {
        VStack(alignment: .leading, spacing: 6) {
          if model.choice.newApps {
            Text("Azulejos tiles every app except these")
          } else {
            Text("Azulejos ignores every app except those set to Tile or Float here")
            Text("This is because “newApps” is off in settings.json.")
              .modifier(Explanation())
            Button("Tile All Other Apps") { model.tileByDefault() }
              .font(.body)
          }
          VStack(alignment: .leading, spacing: 3) {
            ForEach(AppRule.allCases, id: \.self) { rule in
              Text("\(Text(rule.name).bold()): \(rule.detail)")
            }
          }.modifier(Explanation())
        }
      }
      Section {
        ForEach(floats) { RuleRowView(model: model, row: $0, isRemovable: false) }
        ForEach(WindowKind.allCases, id: \.self) { KindRow(model: model, kind: $0) }
      } header: {
        VStack(alignment: .leading, spacing: 6) {
          Text("Float by default")
          Text(
            floats.isEmpty
              ? "These windows float unless you choose something else, also if their app is tiled."
              : "Small Apple apps float unless you choose something else. So do these windows, also if their app is tiled."
          ).modifier(Explanation())
        }
      }
    }.formStyle(.grouped)
      .onAppear { model.refreshApps() }
      .picksApp(state) { model.addException($0) }
  }
}

extension View {
  fileprivate func picksApp(
    _ state: AppsPaneState, _ add: @escaping (String) -> Void
  ) -> some View {
    fileImporter(
      isPresented: Binding(get: { state.picks }, set: { state.picks = $0 }),
      allowedContentTypes: [.application]
    ) { result in
      guard case .success(let url) = result, let bundle = Bundle(url: url)?.bundleIdentifier
      else { return }
      add(bundle)
    }.fileDialogDefaultDirectory(URL(filePath: "/Applications"))
  }
}

/// The apps that get the main place of the Main layout.
private struct MainAppsSection: View {
  @ObservedObject var model: Manager
  @ObservedObject var state: AppsPaneState
  var body: some View {
    Section {
      ForEach(model.mainApps(installed: InstalledApp.init(bundle:))) { row in
        MainAppRow(model: model, row: row)
      }
      AddAppMenu(rows: model.addableMainApps, state: state) { model.addMainApp($0) }
    } header: {
      VStack(alignment: .leading, spacing: 6) {
        Text("Main Apps")
        Text(
          "On a display with the Main layout, the first window that one of these apps opens becomes main, unless the main window is already from an app in this list. Its other windows join the stack, and Make Main can still choose any window."
        ).modifier(Explanation())
      }
    }
  }
}

private struct MainAppRow: View {
  @ObservedObject var model: Manager
  let row: RuleRow
  var body: some View {
    let percent = model.mainPercent(row.bundle)
    HStack {
      AppIcon(row: row)
      VStack(alignment: .leading) {
        Text(row.name)
        switch model.rule(for: row.bundle) {
        case .tile: EmptyView()
        case .float: Text("Has no effect while this app floats").modifier(Explanation())
        case .ignore: Text("Has no effect while this app is ignored").modifier(Explanation())
        }
      }
      Spacer()
      Text("\(percent)%").monospacedDigit()
      Stepper(
        "Share of \(row.name)",
        value: Binding(
          get: { percent }, set: { model.setMainPercent($0, for: row.bundle) }),
        in: SavedSettings.mainPercents, step: 5
      ).labelsHidden()
      Button {
        model.setMainPercent(nil, for: row.bundle)
      } label: {
        Image(systemName: "minus.circle")
      }.buttonStyle(.borderless).help("Remove from the main apps")
        .accessibilityLabel("Remove \(row.name)")
    }
  }
}

private struct AppIcon: View {
  let row: RuleRow
  var body: some View {
    Image(
      nsImage: row.url.map { NSWorkspace.shared.icon(forFile: $0.path) }
        ?? NSWorkspace.shared.icon(for: .application)
    ).resizable().frame(width: 22, height: 22).accessibilityHidden(true)
  }
}

private struct Explanation: ViewModifier {
  func body(content: Content) -> some View {
    content.font(.callout).fontWeight(.regular).foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }
}

private struct AddAppMenu: View {
  let rows: [RuleRow]
  @ObservedObject var state: AppsPaneState
  let add: (String) -> Void
  var body: some View {
    Menu("Add App") {
      Section("Open now") {
        ForEach(rows) { row in
          Button(row.name) { add(row.bundle) }
        }
      }
      Button("Choose Another App…") { state.picks = true }
    }.fixedSize()
  }
}

private struct KindRow: View {
  @ObservedObject var model: Manager
  let kind: WindowKind
  var body: some View {
    HStack {
      AppIcon(
        row: RuleRow(
          bundle: kind.rawValue, name: kind.name,
          url: kind.app.flatMap { InstalledApp(bundle: $0)?.url }))
      VStack(alignment: .leading) {
        Text(kind.name)
        Text(kind.detail).modifier(Explanation())
      }
      Spacer()
      Picker(
        kind.name,
        selection: Binding(get: { model.floats(kind) }, set: { model.float(kind, $0) })
      ) {
        Text(AppRule.tile.name).tag(false)
        Text(AppRule.float.name).tag(true)
      }.labelsHidden().fixedSize()
        .help("Has no effect while the app itself is set to Float or Ignore.")
    }
  }
}

private struct RuleRowView: View {
  @ObservedObject var model: Manager
  let row: RuleRow
  /// Whether it can go back to being like all others.
  let isRemovable: Bool
  var body: some View {
    HStack {
      AppIcon(row: row)
      Text(row.name)
      Spacer()
      Picker(
        row.name,
        selection: Binding(
          get: { model.rule(for: row.bundle) }, set: { model.setRule($0, for: row.bundle) })
      ) {
        ForEach(AppRule.allCases, id: \.self) { Text($0.name) }
      }.labelsHidden().fixedSize().help(model.rule(for: row.bundle).detail)
      if isRemovable {
        Button {
          model.resetRule(for: row.bundle)
        } label: {
          Image(systemName: "minus.circle")
        }.buttonStyle(.borderless)
          .help(model.choice.newApps ? "Remove, so it is tiled again" : "Remove, so it is ignored")
          .accessibilityLabel("Remove \(row.name)")
      }
    }
  }
}
