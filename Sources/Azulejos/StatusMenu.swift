import AppKit
import AzulejosCore
import Combine
import SwiftUI

/// The menu bar item and its menu. The menu is built when it opens and its items stay as they are until
/// it closes, so nothing moves under the pointer and no submenu closes by itself. Only what the rows of
/// windows say follows. Clicks act on the state of the manager at that time.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
  private final class Item: NSMenuItem {
    let run: () -> Void
    init(_ title: String, isEnabled: Bool = true, _ run: @escaping () -> Void) {
      self.run = run
      super.init(title: title, action: #selector(clicked), keyEquivalent: "")
      target = self
      self.isEnabled = isEnabled
    }
    required init(coder: NSCoder) { fatalError("Not in a file") }
    @objc private func clicked() { run() }
  }

  let menu = NSMenu()
  private let item: NSStatusItem?
  private let model: Manager
  private var rows: [MenuWindow.Key: WindowRow] = [:]
  private var changes: AnyCancellable?
  private var isDue = false

  /// Tests have no item in the menu bar.
  init(_ model: Manager, isShown: Bool = true) {
    self.model = model
    item = isShown ? NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) : nil
    super.init()
    menu.autoenablesItems = false
    menu.delegate = self
    item?.menu = menu
    guard let button = item?.button else { return }
    button.image = MenuBarIcon.mark
    button.setAccessibilityLabel("Azulejos")
    // This view exists as long as the app runs, so it opens the settings for everyone.
    let opener = NSHostingView(rootView: SettingsOpener(requests: model.settingsRequests))
    opener.frame = .zero
    button.addSubview(opener)
  }

  // MARK: Following the manager

  func menuNeedsUpdate(_ menu: NSMenu) {
    model.updateMenuFront(ownsKeyWindow: NSApp?.keyWindow != nil)
    build(MenuContent(model))
  }

  func menuWillOpen(_ menu: NSMenu) {
    // It is announced before the change, so look afterwards.
    changes = model.objectWillChange.sink { [weak self] in
      MainActor.assumeIsolated { self?.changed() }
    }
    model.refreshMenuFocus(ownsKeyWindow: NSApp?.keyWindow != nil)
  }

  func menuDidClose(_ menu: NSMenu) { changes = nil }

  func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
    for row in rows.values { row.isLit = item != nil && row.enclosingMenuItem === item }
  }

  private func changed() {
    guard !isDue else { return }
    isDue = true
    Task { [weak self] in
      self?.isDue = false
      self?.follow()
    }
  }

  private func follow() {
    guard changes != nil else { return }
    let windows = Dictionary(uniqueKeysWithValues: model.menuWindows.map { ($0.key, $0) })
    for (key, row) in rows {
      row.isFocused = windows[key]?.isFocused == true
      // One that is gone keeps what it said.
      if let window = windows[key] { row.isFloating = window.isFloating }
    }
  }

  // MARK: Items

  private func build(_ content: MenuContent) {
    menu.removeAllItems()
    rows = [:]
    for screen in content.screens {
      menu.addItem(.sectionHeader(title: screen.title))
      guard content.shows != .hidden else { continue }
      if screen.rows.isEmpty { menu.addItem(note(content.empty)) }
      for row in screen.rows { menu.addItem(window(row, content)) }
    }
    menu.addItem(.separator())
    switch content.main {
    // Always enabled. The manager is busy during a whole session.
    case .stop: add("Stop Tiling") { $0.perform(.stop) }
    case .review: add("Review Recovery…") { $0.showSettings(.general) }
    case .waiting: add("Waiting to Tile…") { $0.showSettings(.general) }
    case .start: add("Start Tiling", isEnabled: content.canStart) { $0.begin() }
    }
    if content.isInputSecure {
      menu.addItem(note("Secure input is on. Shortcuts may not work."))
    }
    add("Layout", isEnabled: !content.isLayoutFixed, layouts(content.layouts))
    if !content.groups.isEmpty {
      let groups = content.groups.map { group in
        let item = NSMenuItem(title: group.name, action: nil, keyEquivalent: "")
        item.submenu = submenu(
          group.items.map { entry in
            Item(entry.title) { [model] in model.perform(entry.command) }
          })
        return item
      }
      add("Window Commands", submenu(groups))
    }
    menu.addItem(.separator())
    add("Settings…") { $0.showSettings() }
    add("Reload Settings") { $0.perform(.reload) }
    add("Quit Azulejos") { _ in NSApp.terminate(nil) }
  }

  private func add(
    _ title: String, isEnabled: Bool = true, _ run: @escaping @MainActor (Manager) -> Void
  ) {
    menu.addItem(Item(title, isEnabled: isEnabled) { [model] in run(model) })
  }

  private func add(_ title: String, isEnabled: Bool = true, _ submenu: NSMenu) {
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    item.submenu = submenu
    item.isEnabled = isEnabled
    menu.addItem(item)
  }

  private func submenu(_ items: [NSMenuItem]) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    items.forEach(menu.addItem)
    return menu
  }

  private func note(_ text: String) -> NSMenuItem {
    let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
    item.isEnabled = false
    return item
  }

  private func window(_ window: MenuWindow, _ content: MenuContent) -> NSMenuItem {
    let item = NSMenuItem(title: window.label, action: nil, keyEquivalent: "")
    guard !content.areRowsDisabled else {
      item.isEnabled = false
      return item
    }
    let row = WindowRow(
      label: window.label, icon: window.icon,
      focus: { [model, weak self] in
        self?.menu.cancelTracking()
        model.focus(window)
      },
      float: content.canFloat ? { [model] in model.float(window, $0) } : nil)
    (row.isFocused, row.isFloating) = (window.isFocused, window.isFloating)
    item.view = row
    rows[window.key] = row
    return item
  }

  private func layouts(_ choices: LayoutChoices) -> NSMenu {
    func choice(_ name: String, isOn: Bool, _ command: Command) -> NSMenuItem {
      let item = Item(name) { [model] in
        // This may have changed since the menu opened.
        if !model.fixesLayout { model.perform(command) }
      }
      item.state = isOn ? .on : .off
      return item
    }
    func display(_ name: String, _ items: [NSMenuItem]) -> NSMenuItem {
      let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
      item.submenu = submenu(items)
      return item
    }
    let screens = choices.screens.map { screen in
      display(
        screen.name,
        [
          choice(
            choices.usual, isOn: screen.layout == nil, .displayLayout(screen.key, nil)),
          .separator(),
        ]
          + TileLayout.allCases.map {
            choice($0.name, isOn: screen.layout == $0, .displayLayout(screen.key, $0))
          })
    }
    let usual = display(
      "Default layout",
      TileLayout.allCases.map { choice($0.name, isOn: choices.layout == $0, .defaultLayout($0)) })
    return submenu(screens + [.separator(), usual])
  }
}
