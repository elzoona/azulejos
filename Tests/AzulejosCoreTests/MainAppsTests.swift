import CoreGraphics
import Foundation
import Testing

@testable import Azulejos
@testable import AzulejosCore

private let web = app(1)
private let terminal = app(2)
private let post = app(3)
private let area = CGRect(x: 0, y: 0, width: 1600, height: 900)
private let home = CGRect(x: 40, y: 50, width: 400, height: 300)

/// The part of the display that a window has in the main place.
private func main(_ percent: CGFloat) -> CGRect {
  CGRect(x: 0, y: 0, width: 16 * percent, height: 900)
}

/// One display without gaps and the Main layout. The browser is on the list with 80%.
private func desk(
  _ layout: TileLayout = .main, listed: [String: Int] = ["test.app1": 80],
  displays: [Display] = [Display(id: 1, area: area)]
) -> World {
  let world = World()
  world.displays = displays
  world.settings = LayoutSettings(layout: layout, gap: 0, mainApps: listed)
  for process in [web, terminal, post] { world.apps[process] = World.App() }
  return world
}

private func focus(_ id: UInt32, _ world: World) throws {
  let process = try #require(world.all.first { world.apps[$0]?.windows[id] != nil })
  world.frontmost = process
  world.apps[process]?.focused = id
  world.now += .seconds(2)
  try world.settle()
}

private func open(_ id: UInt32, in process: ProcessIdentity, _ world: World) throws {
  world.open(id, in: process, at: home)
  try focus(id, world)
}

private func close(_ id: UInt32, in process: ProcessIdentity, _ world: World) throws {
  world.close(id, in: process)
  for _ in 0..<6 { try world.pass() }
  try world.settle()
}

private func quit(_ process: ProcessIdentity, _ world: World) throws {
  world.apps[process] = nil
  try world.pass(exited: [process])
  try world.settle()
}

// MARK: Opening

@Test func theFirstWindowOfAListedAppBecomesMain() throws {
  let world = desk()
  try open(2, in: terminal, world)
  try open(3, in: terminal, world)
  #expect(world.frame(2) == main(75))
  try open(1, in: web, world)
  #expect(world.frame(1) == main(80))
  // Another window of that app is like any other.
  try open(4, in: web, world)
  try open(5, in: terminal, world)
  #expect(world.frame(1) == main(80))
  world.check()
}

@Test func aListedAppAloneHasItsShareForTheNextWindow() throws {
  let world = desk()
  try open(1, in: web, world)
  try open(2, in: terminal, world)
  #expect(world.frame(1) == main(80))
}

@Test func whenTilingStartsAListedAppGoesBeforeTheFocus() throws {
  let world = desk()
  for (id, process) in [(2, terminal), (1, web), (3, post), (4, web)] {
    world.open(UInt32(id), in: process, at: home)
  }
  try focus(2, world)
  #expect(world.frame(1) == main(80))
}

@Test func theFirstListedAppKeepsThePlace() throws {
  let world = desk(listed: ["test.app1": 80, "test.app3": 60])
  try open(2, in: terminal, world)
  try open(3, in: post, world)
  try open(1, in: web, world)
  #expect(world.frame(3) == main(60))
  // When it closes, the stack takes over. The next first window of a listed app can be main again.
  try close(3, in: post, world)
  try focus(2, world)
  try world.pass(commands: [.makeMain])
  try open(4, in: post, world)
  #expect(world.frame(4) == main(60))
}

@Test func otherLayoutsIgnoreTheList() throws {
  let world = desk(.columns)
  try open(2, in: terminal, world)
  try open(1, in: web, world)
  #expect(world.frame(2) == main(50))
}

@Test func eachDisplayCountsItsOwnWindows() throws {
  let right = CGRect(x: 1600, y: 0, width: 1600, height: 900)
  let world = desk(displays: [Display(id: 1, area: area), Display(id: 2, area: right)])
  world.open(2, in: terminal, at: home)
  world.open(3, in: terminal, at: home.offsetBy(dx: 1600, dy: 0))
  try focus(2, world)
  try open(1, in: web, world)
  #expect(world.frame(1) == main(80) && world.frame(3) == right)
  // The next one opens on the display with focus, and is the first there.
  try focus(3, world)
  try open(4, in: web, world)
  #expect(world.frame(4) == main(80).offsetBy(dx: 1600, dy: 0))
  #expect(world.frame(1) == main(80))
}

@Test func aFloatingAppIsNeverMain() throws {
  let world = desk()
  world.floating = ["test.app1"]
  try open(2, in: terminal, world)
  try open(1, in: web, world)
  #expect(world.frame(1) == home && world.frame(2) == area)
}

@Test func itBecomesMainOnceWhenAPassIsDiscarded() throws {
  let world = desk()
  try open(2, in: terminal, world)
  world.open(1, in: web, at: home)
  world.frontmost = web
  world.apps[web]?.focused = 1
  #expect(throws: (any Error).self) { try world.pass(isDiscarded: true) }
  try world.settle()
  #expect(world.frame(1) == main(80))
}

@Test func itBecomesMainBehindFullscreenLayout() throws {
  let world = desk()
  try open(2, in: terminal, world)
  try world.pass(commands: [.fullscreen])
  try open(1, in: web, world)
  try world.pass(commands: [.fullscreen])
  try world.settle()
  #expect(world.frame(1) == main(80))
}

// MARK: The user goes first

@Test func makeMainGoesBeforeTheList() throws {
  let world = desk()
  try open(1, in: web, world)
  try open(2, in: terminal, world)
  try world.pass(commands: [.makeMain])
  try world.settle()
  #expect(world.frame(2) == main(75), "The share was the one of the listed app")
  try open(4, in: web, world)
  #expect(world.frame(2) == main(75))
  // Also after the app was away, and after a restart.
  try quit(web, world)
  let again = app(1, launch: 2)
  world.open(8, in: again, at: home)
  try focus(8, world)
  #expect(world.frame(2) == main(75))
  try world.restart()
  try world.settle()
  #expect(world.frame(2) == main(75))
  try focus(8, world)
  try world.pass(commands: [.makeMain])
  try world.settle()
  #expect(world.frame(8) == main(80))
}

@Test func choosingMainGoesBeforeTheList() throws {
  let world = desk(.columns)
  try open(1, in: web, world)
  try open(2, in: terminal, world)
  try world.pass(commands: [.layout(.main)])
  try world.settle()
  #expect(world.frame(2) == main(75))
  try focus(1, world)
  try world.pass(commands: [.layout(.columns), .layout(.main)])
  try world.settle()
  #expect(world.frame(1) == main(80))
}

@Test func aShareChangedByHandLastsWhileThatAppIsMain() throws {
  let world = desk()
  try open(2, in: terminal, world)
  try open(1, in: web, world)
  try world.pass(commands: [.smaller])
  try world.settle()
  let frame = CGRect(x: 0, y: 0, width: 1230, height: 900)
  #expect(world.frame(1) == frame)
  try open(3, in: terminal, world)
  try world.restart()
  try world.settle()
  #expect(world.frame(1) == frame)
  try focus(2, world)
  try world.pass(commands: [.makeMain])
  try world.settle()
  #expect(world.frame(2) == main(75))
  try focus(1, world)
  try world.pass(commands: [.makeMain])
  try world.settle()
  #expect(world.frame(1) == main(80))
}

@Test func theUsualShareChangedByHandReturns() throws {
  let world = desk()
  try open(2, in: terminal, world)
  try open(3, in: terminal, world)
  try focus(2, world)
  try world.pass(commands: [.smaller])
  try open(1, in: web, world)
  #expect(world.frame(1) == main(80))
  try close(1, in: web, world)
  let widths = [2, 3].compactMap { world.frame($0)?.width }
  #expect(widths.max() == 1150)
}

@Test func aMinimizedMainAppGetsItsPlaceBack() throws {
  let world = desk()
  try open(2, in: terminal, world)
  try open(3, in: terminal, world)
  try open(1, in: web, world)
  world.apps[web]?.windows[1]?.exclusion = .minimized
  try focus(2, world)
  try open(4, in: web, world)
  world.apps[web]?.windows[1]?.exclusion = nil
  try focus(1, world)
  #expect(world.frame(1) == main(80))
}

@Test func anAppThatReturnsDoesNotTakeMainFromAListedOne() throws {
  let world = desk(listed: [:])
  try open(2, in: terminal, world)
  try open(1, in: web, world)
  try open(3, in: post, world)
  try world.pass(commands: [.mainApp("test.app1", 80)])
  try quit(terminal, world)
  #expect(world.frame(1) == main(80))
  // Also if the terminal quits again, and after a restart.
  for launch: UInt64 in 2...3 {
    let again = app(2, launch: launch)
    world.open(UInt32(8 + launch), in: again, at: home)
    try focus(UInt32(8 + launch), world)
    #expect(world.frame(1) == main(80))
    try quit(again, world)
    try world.restart()
    try world.settle()
  }
  world.check()
}

@Test func aPlaceTheUserMadeMainWaitsAlsoForAnAppThatIsNotListed() throws {
  let world = desk()
  try open(1, in: web, world)
  try open(2, in: terminal, world)
  try open(3, in: post, world)
  try world.pass(commands: [.makeMain])
  try world.settle()
  try quit(post, world)
  world.open(8, in: app(3, launch: 2), at: home)
  try focus(8, world)
  #expect(world.frame(8) == main(75))
}

// MARK: Changing the list

@Test func anAppAddedToTheListIsMainWhenItOpensNext() throws {
  let world = desk(listed: [:])
  try open(2, in: terminal, world)
  try open(1, in: web, world)
  try world.pass(commands: [.mainApp("test.App1", 80)])
  try world.settle()
  #expect(world.frame(2) == main(75), "Open windows stay")
  // Its place in the stack was not a choice against the list.
  try quit(web, world)
  world.open(8, in: app(1, launch: 2), at: home)
  try focus(8, world)
  #expect(world.frame(8) == main(80))
}

@Test func aShareChangedInTheListAppliesAtOnce() throws {
  let world = desk()
  try open(2, in: terminal, world)
  try open(1, in: web, world)
  try world.pass(commands: [.mainApp("test.app1", 60)])
  try world.settle()
  #expect(world.frame(1) == main(60))
  try world.pass(commands: [.mainApp("test.app1", nil)])
  try world.settle()
  #expect(world.frame(1) == main(75), "It stays main without the share of the list")
}

@Test func afterALoginTheMainAppCanStartLast() throws {
  let world = desk(listed: ["test.app1": 80, "test.app3": 60])
  try open(1, in: web, world)
  try open(2, in: terminal, world)
  try open(3, in: post, world)
  let old = world.apps.removeValue(forKey: web)
  #expect(old != nil)
  try world.pass(exited: [web])
  try world.restart()
  try world.settle()
  world.open(8, in: app(1, launch: 2), at: home)
  try focus(8, world)
  #expect(world.frame(8) == main(80))
}

@Test func aRivalCostsNoSetting() {
  let settings: [Command] = [
    .defaultLayout(.main), .displayLayout("1", .rows), .gap(12), .widerGap, .narrowerGap,
    .mainApp("org.example.a", 75), .mainApp("org.example.b", nil),
  ]
  let others = Command.assignable.filter { !settings.contains($0) }
  var queue = CommandQueue()
  for command in settings { queue.add(command, at: .zero) }
  for command in others.prefix(8) { queue.add(command, at: .zero) }
  queue.discardWindowCommands()
  #expect(queue.entries.map(\.command) == settings)
  // The three places that ask agree.
  for command in settings + others {
    var changed = LayoutSettings()
    #expect(
      changed.apply(command) == command.isSetting && settings.contains(command) == command.isSetting
    )
  }
}

@Test func onlyTheLastShareOfAnAppWaits() {
  var queue = CommandQueue()
  for command: Command in [
    .mainApp("a", 70), .mainApp("a", 75), .mainApp("b", 60), .mainApp("a", nil),
  ] {
    queue.add(command, at: .zero)
  }
  #expect(
    queue.entries.map(\.command) == [.mainApp("a", 75), .mainApp("b", 60), .mainApp("a", nil)])
}

// MARK: Random

/// While a listed app has a window here and the user chose nothing else, it is main.
@Test(arguments: 0..<60 as Range<UInt64>)
func aListedAppIsMainUnlessTheUserChoseAnother(seed: UInt64) throws {
  var random = Dice(state: seed)
  let world = desk()
  var next: UInt32 = 1
  var isOpen: [UInt32: ProcessIdentity] = [:]
  for _ in 0..<25 {
    if isOpen.count < 2 || isOpen.count < 6 && Bool.random(using: &random) {
      let process = [web, terminal, post].randomElement(using: &random) ?? web
      try open(next, in: process, world)
      isOpen[next] = process
      next += 1
    } else if let id = isOpen.keys.sorted().randomElement(using: &random), let process = isOpen[id]
    {
      if Bool.random(using: &random) {
        try focus(id, world)
      } else {
        // Closing the main window gives its place to the stack, so only others close here.
        if process == web { continue }
        try close(id, in: process, world)
        isOpen[id] = nil
      }
    }
    world.check("Seed \(seed)")
    let browsers = isOpen.filter { $0.value == web }.keys.sorted()
    guard let first = browsers.first else { continue }
    #expect(world.frame(first) == (isOpen.count == 1 ? area : main(80)), "Seed \(seed)")
  }
}

// MARK: Settings

@MainActor
private func withFolder(_ body: (URL, URL) throws -> Void) throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try body(folder, folder.appendingPathComponent("settings.json"))
}

@Test @MainActor func mainAppsAreSaved() throws {
  try withFolder { folder, file in
    @MainActor func manager() -> Manager {
      Manager(
        folder: folder, keyboard: FakeKeyboard(),
        running: {
          [
            AppEntry(process: web, name: "Web", bundle: "test.Web"),
            AppEntry(process: post, name: "Mail", bundle: "test.mail"),
          ]
        })
    }
    do {
      let manager = manager()
      let text = try String(contentsOf: file, encoding: .utf8)
      #expect(!text.contains("mainApps"))
      #expect(manager.addableMainApps.map(\.name) == ["Mail", "Web"])
      manager.setRule(.float, for: "test.mail")
      #expect(manager.addableMainApps.map(\.name) == ["Web"], "A float cannot be main")
      manager.addMainApp("test.Web")
      #expect(manager.mainPercent("test.web") == 75)
      manager.setMainPercent(95, for: "test.web")
      manager.addMainApp("test.web")
      manager.addMainApp("test.mail")
      #expect(manager.mainPercent("test.web") == 90)
      manager.setMainPercent(nil, for: "test.mail")
    }
    let again = manager()
    #expect(again.mainApps { _ in nil }.map(\.bundle) == ["test.web"])
    #expect(again.mainPercent("test.web") == 90)
  }
}

@Test @MainActor func aBadMainAppCostsOnlyItself() throws {
  try withFolder { folder, file in
    let text = """
      {"version":1,"layout":"rows","gap":12,"mainApps":{"test.Good":80,"test.big":120,\
      "test.text":"wide","test.half":60.5,"test.none":null,"test.list":[1],"":70}}
      """
    try Data(text.utf8).write(to: file)
    let saved = try #require(try SettingsFile(directory: folder).load())
    #expect(saved.arranged.layout == .rows && saved.arranged.gap == 12)
    #expect(saved.arranged.mainApps == ["test.good": 80])
    let manager = Manager(folder: folder, keyboard: FakeKeyboard(), running: { [] })
    #expect(!manager.settingsFailed)
    #expect(manager.activity.latestError?.contains("main app") == true)
    // They stay until the user changes them.
    manager.gap = 20
    let next = try #require(try SettingsFile(directory: folder).load())
    #expect(next.badMainApps == saved.badMainApps && next.badMainApps["test.big"] == "120")
    let written = try String(contentsOf: file, encoding: .utf8)
    #expect(written.contains("\"test.big\" : 120"))
    manager.setMainPercent(nil, for: "test.big")
    manager.addMainApp("test.half")
    let last = try #require(try SettingsFile(directory: folder).load())
    #expect(last.arranged.mainApps == ["test.good": 80, "test.half": 75])
    #expect(last.badMainApps["test.big"] == nil && last.badMainApps["test.half"] == nil)
  }
}
