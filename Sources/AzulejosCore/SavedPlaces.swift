import CoreGraphics
import Foundation

/// Where the windows of every app belong, for the next start of this app or of theirs. It names apps,
/// displays and desktops, and has frames and numbers of its own. It has no titles, document paths or
/// window IDs.
public struct SavedPlaces: Codable, Equatable, Sendable {
  struct Area: Codable, Equatable, Sendable {
    /// The key of the display.
    var uuid: String
    var area: CGRect
    var layout: String
    var desktops: [Desktop]
  }
  struct Desktop: Codable, Equatable, Sendable {
    /// Empty for the first desktop ever made, as macOS has it.
    var uuid: String
    var tiles: Tiling?
    /// The numbers of the floats there.
    var floats: [Int]?
  }
  struct Window: Codable, Equatable, Sendable {
    /// Its number in `tiles` and `floats`.
    var slot: Int
    var app: String
    var frames: [CGRect]
    var float: FloatingWindow?
  }

  var displays: [Area] = []
  var windows: [Window] = []
  /// The apps whose windows floated then. Earlier files have none.
  var floating: [String]?

  public init() {}

  /// Numbers for new slots start after this.
  var last: Int { windows.map(\.slot).max() ?? 0 }

  /// Every number is used once, and every tile and float has a window. Negative numbers in a tree are
  /// no windows.
  var isValid: Bool {
    let desktops = displays.flatMap(\.desktops)
    let tiles = desktops.flatMap { $0.tiles?.tree.slots.filter { $0 >= 0 } ?? [] }
    let floats = desktops.flatMap { $0.floats ?? [] }
    return Set(displays.map(\.uuid)).count == displays.count
      && displays.allSatisfy { display in
        TileLayout(word: display.layout) != nil && Room(area: display.area, gaps: Gaps()) != nil
          && Set(display.desktops.map(\.uuid)).count == display.desktops.count
      }
      && tiles.sorted() == windows.filter { $0.float == nil }.map(\.slot).sorted()
      && floats.sorted() == windows.filter { $0.float != nil }.map(\.slot).sorted()
      && Set(windows.map(\.slot)).count == windows.count
      && windows.allSatisfy { window in
        (1...1_000_000_000).contains(window.slot) && !window.app.isEmpty
          && !window.frames.isEmpty && window.frames.allSatisfy(\.isUsable)
          && window.float?.isUsable != false
      }
  }
}

extension Arrangement {
  /// Every saved place waits for its app, and every display to be connected.
  init(_ saved: SavedPlaces) {
    var homes: [Int: Home] = [:]
    for (index, area) in saved.displays.enumerated() {
      // `recognize` replaces these numbers. No display or Space has one near them.
      let id = UInt32.max - UInt32(index)
      let spaces = area.desktops.indices.map { UInt64.max - UInt64($0) }
      known[id] = Display(
        id: id, area: area.area, space: spaces.first ?? 0, desktops: spaces, key: area.uuid,
        desktopKeys: area.desktops.map(\.uuid))
      rooms[id] = Room(area: area.area, gaps: Gaps())
      layouts[id] = TileLayout(word: area.layout)
      for (space, desktop) in zip(spaces, area.desktops) {
        let home = Home(display: id, space: space)
        tilings[home] = desktop.tiles
        for slot in (desktop.tiles?.tree.slots ?? []) + (desktop.floats ?? []) {
          homes[slot] = home
        }
      }
    }
    floating = Set(saved.floating ?? [])
    departed = saved.windows.compactMap { window in
      homes[window.slot].map {
        Departed(
          id: window.slot, app: window.app, home: $0, frames: window.frames, float: window.float)
      }
    }
  }

  /// What waits, and `live`, the places of the windows that are here. One that is minimized and gave
  /// way to an empty place has none, so it is left out.
  func saved(with live: [Departed]) -> SavedPlaces {
    let places = departed + live
    var saved = SavedPlaces()
    saved.floating = floating.isEmpty ? nil : floating.sorted()
    for display in known.values.sorted(by: { $0.key < $1.key }) {
      let own = places.filter { $0.home.display == display.id }
      let spaces = Set(own.map(\.home.space)).union(
        tilings.keys.filter { $0.display == display.id }.map(\.space))
      var desktops: [SavedPlaces.Desktop] = []
      for (space, key) in zip(display.desktops, display.desktopKeys) where spaces.contains(space) {
        let here = own.filter { $0.home.space == space }
        let floating = here.filter { $0.float != nil }.map(\.id)
        let tiles = tiles(
          of: Home(display: display.id, space: space),
          with: here.filter { $0.float == nil && !unplaced.contains($0.id) }.map(\.id))
        guard tiles != nil || !floating.isEmpty else { continue }
        desktops.append(.init(uuid: key, tiles: tiles, floats: floating.isEmpty ? nil : floating))
      }
      guard !desktops.isEmpty else { continue }
      saved.displays.append(
        .init(
          uuid: display.key, area: display.area, layout: layout(on: display.id).word,
          desktops: desktops))
    }
    let named = Set(
      saved.displays.flatMap(\.desktops).flatMap {
        ($0.tiles?.tree.slots ?? []) + ($0.floats ?? [])
      }
    )
    saved.windows = places.filter { named.contains($0.id) }.map {
      .init(slot: $0.id, app: $0.app, frames: $0.frames, float: $0.float?.settled)
    }
    return saved
  }

  /// The tree without what belongs to running windows only, and without apps that have no bundle
  /// identifier to be known by later.
  private func tiles(of home: Home, with places: [Int]) -> Tiling? {
    guard let tiling = tilings[home], let room = rooms[home.display] else { return nil }
    var tiles = Tiling(tiling.tree, main: tiling.main)
    tiles.isFullscreen = tiling.isFullscreen
    tiles.sync(places, beside: nil, layout: layout(on: home.display), in: room)
    // The file says that for the display.
    tiles.isStacked = false
    return tiles.tree.isEmpty ? nil : tiles
  }
}

/// `places.json` beside the settings. It is a convenience: tiling and recovery work without it.
public struct PlacesFile: Sendable {
  private struct Contents: Codable {
    var version = 1
    var places: SavedPlaces

    enum CodingKeys: CodingKey { case version }
    init(_ places: SavedPlaces) { self.places = places }

    init(from decoder: any Decoder) throws {
      let keys = try decoder.container(keyedBy: CodingKeys.self)
      // Another version can mean anything by the rest.
      guard try keys.decode(Int.self, forKey: .version) == version else {
        throw SettingsError.invalid
      }
      places = try SavedPlaces(from: decoder)
    }

    func encode(to encoder: any Encoder) throws {
      var keys = encoder.container(keyedBy: CodingKeys.self)
      try keys.encode(version, forKey: .version)
      try places.encode(to: encoder)
    }
  }

  private let file: URL
  public init(directory: URL) { file = directory.appendingPathComponent("places.json") }

  /// Empty if the file does not exist.
  public func load() throws -> SavedPlaces {
    let data: Data
    do { data = try Data(contentsOf: file) } catch CocoaError.fileReadNoSuchFile {
      return SavedPlaces()
    }
    guard let contents = try? JSONDecoder().decode(Contents.self, from: data),
      contents.places.isValid
    else { throw SettingsError.invalid }
    return contents.places
  }

  public func save(_ places: SavedPlaces) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let target = file.resolvingSymlinksInPath()
    try encoder.encode(Contents(places)).write(to: target, options: .atomic)
    // The folder may be one that others can read, unlike the one in Application Support.
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
  }
}
