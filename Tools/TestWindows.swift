import AppKit

@MainActor
final class Host: NSObject, NSApplicationDelegate {
  var windows: [NSWindow] = []
  func applicationDidFinishLaunching(_ notification: Notification) {
    let menu = NSMenu()
    let item = NSMenuItem()
    menu.addItem(item)
    let actions = NSMenu()
    item.submenu = actions
    actions.addItem(withTitle: "New test window", action: #selector(addWindow), keyEquivalent: "n")
      .target = self
    actions.addItem(
      withTitle: "Close window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    actions.addItem(
      withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    NSApp.mainMenu = menu
    for _ in 1...3 { addWindow() }
    NSApp.activate(ignoringOtherApps: true)
  }

  @objc func addWindow() {
    let number = windows.count + 1
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 260),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let label = NSTextField(labelWithString: "Test \(number)")
    label.font = .systemFont(ofSize: 34, weight: .semibold)
    label.alignment = .center
    label.translatesAutoresizingMaskIntoConstraints = false
    let content = window.contentView!
    content.addSubview(label)
    NSLayoutConstraint.activate([
      label.centerXAnchor.constraint(equalTo: content.centerXAnchor),
      label.centerYAnchor.constraint(equalTo: content.centerYAnchor),
    ])
    window.center()
    let delta = CGFloat((number - 1) % 3 - 1) * 65
    window.setFrameOrigin(NSPoint(x: window.frame.minX + delta, y: window.frame.minY - delta))
    window.makeKeyAndOrderFront(nil)
    windows.append(window)
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
let host = Host()
app.delegate = host
app.run()
