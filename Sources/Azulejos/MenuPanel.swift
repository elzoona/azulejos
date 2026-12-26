import AppKit
import AzulejosCore
import SwiftUI

/// The menu bar item and the panel it opens. A menu has no room for controls beside a window's name,
/// and SwiftUI's own panel can neither be opened nor closed by the app.
@MainActor
final class MenuPanel: NSObject, NSPopoverDelegate {
  private static let identifier = NSUserInterfaceItemIdentifier("menu")
  /// Whether a window of this app has the keyboard. The panel does not count, because what it shows
  /// is about the app before it.
  static var ownsKeyWindow: Bool {
    guard let window = NSApp?.keyWindow else { return false }
    return window.identifier != identifier
  }

  let item: NSStatusItem
  let popover = NSPopover()
  private let model: Manager
  private let room = PanelRoom()

  init(_ state: MenuState, _ model: Manager) {
    self.model = model
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    super.init()
    let content = NSHostingController(
      rootView: PanelView(state: state, room: room, model: model) { [weak self] in self?.close() })
    content.sizingOptions = .preferredContentSize
    popover.contentViewController = content
    popover.behavior = .transient
    popover.animates = false
    guard let button = item.button else { return }
    button.image = MenuBarIcon.mark
    button.setAccessibilityLabel("Azulejos")
    button.target = self
    button.action = #selector(toggle)
    // This view exists as long as the app runs, so it opens the settings for everyone.
    let opener = NSHostingView(rootView: SettingsOpener(requests: model.settingsRequests))
    opener.frame = .zero
    button.addSubview(opener)
  }

  @objc func toggle() {
    if popover.isShown { return close() }
    guard let button = item.button else { return }
    model.updateMenuFront(ownsKeyWindow: Self.ownsKeyWindow)
    room.height = max((button.window?.screen ?? .main)?.visibleFrame.height ?? 0, 480) - 160
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    let window = popover.contentViewController?.view.window
    window?.identifier = Self.identifier
    window?.makeKey()
    model.refreshMenuFocus(ownsKeyWindow: Self.ownsKeyWindow)
  }

  func close() { popover.performClose(nil) }
}

/// How tall the list of windows can get on the display with the panel.
@MainActor
final class PanelRoom: ObservableObject {
  @Published var height: CGFloat = 600
}

struct PanelView: View {
  @ObservedObject var state: MenuState
  @ObservedObject var room: PanelRoom
  /// Not observed.
  let model: Manager
  let close: () -> Void

  var body: some View {
    let content = state.content
    VStack(alignment: .leading, spacing: 0) {
      ViewThatFits(in: .vertical) {
        PanelScreens(content: content, model: model, close: close)
        ScrollView { PanelScreens(content: content, model: model, close: close) }
      }.frame(maxHeight: room.height)
      PanelDivider()
      if content.isInputSecure {
        Label("Secure input is on. Shortcuts may not work.", systemImage: "lock")
          .modifier(PanelItem.Inset())
      }
      switch content.main {
      // Always enabled. The manager is busy during a whole session.
      case .stop: Button("Stop Tiling") { model.perform(.stop) }
      case .review: Button("Review Recovery…") { settings(.general) }
      case .waiting: Button("Waiting to Tile…") { settings(.general) }
      case .start: Button("Start Tiling") { model.begin() }.disabled(!content.canStart)
      }
      if !content.groups.isEmpty {
        Menu {
          WindowCommands(state: state) {
            close()
            model.perform($0)
          }
        } label: {
          HStack {
            Text("Window Commands")
            Spacer()
            Image(systemName: "chevron.right").fontWeight(.semibold).imageScale(.small)
              .accessibilityHidden(true)
          }
        }.menuStyle(.button).menuIndicator(.hidden)
      }
      PanelDivider()
      Button("Settings…") { settings() }
      Button("Quit Azulejos") { NSApp.terminate(nil) }
    }.buttonStyle(PanelItem()).font(Font(NSFont.menuFont(ofSize: 0)))
      .padding(6).frame(width: 360)
  }

  private func settings(_ tab: SettingsTab? = nil) {
    close()
    model.showSettings(tab)
  }
}

/// Looks like an item of a menu: as wide as the panel, and lit under the pointer.
private struct PanelItem: ButtonStyle {
  /// Where the text of an item starts and how tall it is.
  struct Inset: ViewModifier {
    func body(content: Content) -> some View {
      content.lineLimit(1).padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
    }
  }
  @MainActor final class Pointer: ObservableObject { @Published var isOver = false }
  private struct Item: View {
    let configuration: Configuration
    @Environment(\.isEnabled) private var isEnabled
    /// `@State` is a macro that the Command Line Tools cannot expand.
    @StateObject private var pointer = Pointer()

    var body: some View {
      let isLit = isEnabled && (pointer.isOver || configuration.isPressed)
      configuration.label.modifier(Inset()).contentShape(Rectangle())
        .foregroundStyle(
          isLit
            ? Color(nsColor: .selectedMenuItemTextColor)
            : Color(nsColor: isEnabled ? .labelColor : .disabledControlTextColor)
        ).background(
          RoundedRectangle(cornerRadius: 5)
            .fill(isLit ? Color(nsColor: .controlAccentColor) : .clear)
        ).onHover { pointer.isOver = $0 }
    }
  }
  func makeBody(configuration: Configuration) -> some View { Item(configuration: configuration) }
}

private struct PanelDivider: View {
  var body: some View { Divider().padding(.horizontal, 10).padding(.vertical, 5) }
}

/// Every display with its layout and, if the user wants them, its windows.
private struct PanelScreens: View {
  let content: MenuContent
  let model: Manager
  let close: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(content.screens) { screen in
        if screen.id != content.screens.first?.id, content.shows != .hidden { PanelDivider() }
        VStack(alignment: .leading, spacing: 0) {
          HStack {
            Text(screen.name).fontWeight(.semibold).lineLimit(1)
            if screen.isFullscreen { Text("Fullscreen").foregroundStyle(.secondary) }
            Spacer()
            if let choice = content.layouts.screens.first(where: { $0.id == screen.id }) {
              LayoutPicker(screen: choice, usual: content.layouts.layout) { command in
                // This may have changed since it was drawn.
                if !model.fixesLayout { model.perform(command) }
              }.labelsHidden().fixedSize().disabled(content.isLayoutFixed)
            }
          }.padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 3)
          if content.shows != .hidden {
            if screen.rows.isEmpty {
              Text(content.empty).foregroundStyle(.secondary).modifier(PanelItem.Inset())
            }
            ForEach(screen.rows, id: \.key) { row in
              PanelRow(row: row, floats: content.canFloat) {
                close()
                model.focus(row)
              } float: {
                model.float(row, $0)
              }.disabled(content.areRowsDisabled)
            }
          }
        }
      }
    }
  }
}

private struct PanelRow: View {
  let row: MenuWindow
  /// Whether it has the button.
  let floats: Bool
  let focus: () -> Void
  let float: (Bool) -> Void

  var body: some View {
    HStack(spacing: 6) {
      Button(action: focus) {
        HStack(spacing: 6) {
          Image(systemName: "checkmark").fontWeight(.semibold).imageScale(.small)
            .opacity(row.isFocused ? 1 : 0).frame(width: 12).accessibilityHidden(true)
          row.icon.accessibilityHidden(true)
          Text(verbatim: row.label).lineLimit(1)
        }
      }.accessibilityAddTraits(row.isFocused ? .isSelected : [])
      if floats {
        Toggle(isOn: Binding(get: { row.isFloating }, set: float)) {
          Image(systemName: "macwindow.on.rectangle")
        }.toggleStyle(.button).buttonStyle(.automatic).controlSize(.small)
          .help(row.isFloating ? "Floats. Click to tile it" : "Tiled. Click to float it")
          .accessibilityLabel(Text(verbatim: "Float \(row.label)"))
      }
    }.padding(.trailing, floats ? 6 : 0)
  }
}

/// The commands for the window that had focus before the panel opened.
struct WindowCommands: View {
  @ObservedObject var state: MenuState
  let perform: (Command) -> Void
  var body: some View {
    ForEach(state.content.groups, id: \.name) { group in
      Menu(group.name) {
        ForEach(group.items, id: \.command) { item in
          Button(item.title) { perform(item.command) }
        }
      }
    }
  }
}
