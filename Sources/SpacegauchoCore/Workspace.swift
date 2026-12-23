import CoreGraphics

/// Opaque, and never reused. Numbers and letters are only attributes of a workspace, so a mode with
/// several workspaces called 1 needs no other identity.
public struct WorkspaceID: Hashable, Comparable, Sendable {
  let raw: Int
  public static func < (a: Self, b: Self) -> Bool { a.raw < b.raw }
}

/// 1 to 10 or A to Z.
public struct WorkspaceName: Hashable, Comparable, Sendable {
  public let text: String
  private let rank: Int

  public init?(_ text: String) {
    if let number = Int(text), (1...10).contains(number), String(number) == text {
      rank = number
    } else if text.utf8.count == 1, let letter = text.utf8.first, (65...90).contains(letter) {
      rank = Int(letter)
    } else {
      return nil
    }
    self.text = text
  }

  public static let numbers = (1...10).map { WorkspaceName(String($0))! }
  public var isLetter: Bool { rank > 10 }
  public static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }

  /// 6 to 10 belong to the secondary display. Letters start on the main one.
  public var defaultHome: WorkspaceHome { (6...10).contains(rank) ? .secondary : .main }
}

/// The display a workspace belongs to, connected or not.
public enum WorkspaceHome: Hashable, Sendable {
  case main, secondary
  case display(DisplayKey)
}

public enum WorkspaceMode: String, CaseIterable, Codable, Sendable {
  /// Numbers and letters, each used once across all displays.
  case shared
  /// Every display has one workspace and nothing is hidden.
  case onePerDisplay
}

/// A window beside the tiles. Its size is its own.
public struct FloatingSlot: Equatable, Sendable {
  public let slot: Int
  /// Where it was seen last, and the display area it was in. Nil if the host has not said.
  var seen: Seen?

  struct Seen: Equatable, Sendable {
    var frame: CGRect
    var area: CGRect

    init?(_ frame: CGRect, in area: CGRect) {
      guard Cell(frame) != nil, frame.width > 0, frame.height > 0,
        Room(area: area, gaps: Gaps()) != nil
      else {
        return nil
      }
      self.frame = frame
      self.area = area
    }
  }

  /// On its own display the frame is exact, even partly off the edge. On another one it keeps its
  /// size and its place on the display (#152, #405), with the top left corner in reach.
  func frame(in area: CGRect) -> CGRect? {
    guard let seen, seen.area != area else { return seen?.frame }
    let size = seen.frame.size
    func place(_ start: CGFloat, _ from: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
      min(max(low + start - from, low), max(low, high))
    }
    return CGRect(
      origin: CGPoint(
        x: place(seen.frame.minX, seen.area.minX, area.minX, area.maxX - size.width),
        y: place(seen.frame.minY, seen.area.minY, area.minY, area.maxY - size.height)),
      size: size)
  }
}

public struct Workspace: Identifiable, Equatable, Sendable {
  public let id: WorkspaceID
  /// The mode it exists in.
  public let mode: WorkspaceMode
  /// Nil for a workspace that only stands for its display.
  public let name: WorkspaceName?
  public internal(set) var home: WorkspaceHome
  public internal(set) var tiling = Tiling()
  public internal(set) var floats: [FloatingSlot] = []
  /// Every slot here, the last focused first. Slots that never had focus are at the end.
  public internal(set) var recency: [Int] = []
  /// A dormant workspace owns nothing. Its slots are in active ones, and it remembers their places
  /// until its mode or display returns.
  var isDormant = false
  /// The tree before slots of a missing display joined it, and with them. Taking them out again
  /// could turn other splits. It is not saved, since it only makes their leaving exact.
  private var visited: Visit?

  private struct Visit: Equatable {
    let before: LayoutTree
    let after: LayoutTree
  }

  init(id: WorkspaceID, mode: WorkspaceMode, name: WorkspaceName? = nil, home: WorkspaceHome) {
    self.id = id
    self.mode = mode
    self.name = name
    self.home = home
  }

  public var isEmpty: Bool { recency.isEmpty }
  /// Tiles in tree order, then floats.
  public var slots: [Int] { tiling.tree.slots + floats.map(\.slot) }

  /// New tiles go beside the tile that had focus last, not beside a float.
  var anchor: Int? {
    let tiles = Set(tiling.tree.slots)
    return recency.first(where: tiles.contains)
  }

  mutating func add(
    tiles: [Int], floats new: [FloatingSlot] = [], beside anchor: Int? = nil, layout: TileLayout,
    in room: Room
  ) {
    tiling.sync(
      tiling.tree.slots + tiles, beside: anchor ?? self.anchor, layout: layout, in: room)
    floats += new
    recency += tiles + new.map(\.slot)
  }

  mutating func remove(_ gone: Set<Int>, layout: TileLayout, in room: Room) {
    guard !gone.isDisjoint(with: recency) else { return }
    recency.removeAll(where: gone.contains)
    floats.removeAll { gone.contains($0.slot) }
    let anchor = anchor
    tiling.sync(
      tiling.tree.slots.filter { !gone.contains($0) }, beside: anchor, layout: layout, in: room)
  }

  /// Take in the slots of a workspace that is no longer in use.
  mutating func host(_ guests: Workspace, layout: TileLayout, in room: Room) {
    let tree = tiling.tree
    if isEmpty {
      tiling = guests.tiling
      floats = guests.floats
      recency = guests.recency
    } else {
      let order = recency + guests.recency
      add(tiles: guests.tiling.tree.slots, floats: guests.floats, layout: layout, in: room)
      recency = order
    }
    visited = Visit(before: visited?.after == tree ? visited!.before : tree, after: tiling.tree)
  }

  /// Let guests go. If nothing else changed since they came, the old tree returns.
  mutating func release(_ guests: Set<Int>, layout: TileLayout, in room: Room) {
    guard !guests.isDisjoint(with: recency) else { return }
    let known = visited?.after == tiling.tree ? visited : nil
    remove(guests, layout: layout, in: room)
    visited = nil
    guard let before = known?.before else { return }
    if Set(before.slots) == Set(tiling.tree.slots) {
      var old = Tiling(before)
      old.isFullscreen = tiling.isFullscreen
      old.minimums = tiling.minimums
      tiling = old
    } else {
      visited = Visit(before: before, after: tiling.tree)
    }
  }

  /// The present tree is the one to keep.
  mutating func settle() { visited = nil }

  mutating func touch(_ slot: Int) {
    guard let index = recency.firstIndex(of: slot) else { return }
    recency.insert(recency.remove(at: index), at: 0)
  }

  mutating func replace(_ slot: Int, with new: Int) {
    tiling.replace(slot, with: new)
    floats = floats.map { $0.slot == slot ? FloatingSlot(slot: new, seen: $0.seen) : $0 }
    recency = recency.map { $0 == slot ? new : $0 }
  }
}
