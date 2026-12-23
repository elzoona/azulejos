import CoreGraphics
import Foundation

/// Names a display across reconnects and restarts. `Display.id` cannot: macOS may give the same
/// display another number, or its number to another display. The host reads this one with
/// `CGDisplayCreateUUIDFromDisplayID`. The type leaves no room for a product name in saved state.
public struct DisplayKey: Hashable, Sendable {
  public let uuid: UUID
  public init(_ uuid: UUID) { self.uuid = uuid }
}

public enum Step: CaseIterable, Sendable { case next, previous }

/// The displays connected now. This is the only place where a lasting key meets a number of the
/// running system, so nothing saved can hold a stale number.
public struct WorkspaceDisplays: Equatable, Sendable {
  public struct Member: Equatable, Sendable {
    public let key: DisplayKey
    public let display: Display
    public init(key: DisplayKey, display: Display) {
      self.key = key
      self.display = display
    }
  }

  /// Left to right, then top to bottom, whatever order macOS reports.
  public let members: [Member]
  public let main: DisplayKey?

  /// For example during sleep, or while displays are being swapped.
  public static let none = WorkspaceDisplays()
  private init() {
    members = []
    main = nil
  }

  /// Nil if the list contradicts itself or an area cannot hold a tile. The caller then keeps the
  /// last displays and reads again.
  ///
  /// Displays with the same area are mirrors. One of them counts, the main one if it is there. The
  /// others are treated as disconnected, so they get their workspaces back afterwards.
  public init?(_ members: [Member], main: DisplayKey) {
    guard members.contains(where: { $0.key == main }),
      Set(members.map(\.key)).count == members.count,
      Set(members.map(\.display.id)).count == members.count,
      members.allSatisfy({ Room(area: $0.display.area, gaps: Gaps()) != nil })
    else { return nil }
    let sorted = members.sorted {
      let (a, b) = ($0.display.area, $1.display.area)
      return (a.minX, a.minY, $0.key.uuid.uuidString) < (b.minX, b.minY, $1.key.uuid.uuidString)
    }
    var distinct: [Member] = []
    for member in sorted.filter({ $0.key == main }) + sorted
    where !distinct.contains(where: { $0.display.area == member.display.area }) {
      distinct.append(member)
    }
    self.members = sorted.filter { distinct.contains($0) }
    self.main = main
  }

  /// The first one beside the main display. macOS promises no order, so the position decides.
  public var secondary: DisplayKey? { members.first { $0.key != main }?.key }

  public subscript(key: DisplayKey) -> Display? { members.first { $0.key == key }?.display }

  public func key(of id: UInt32) -> DisplayKey? { members.first { $0.display.id == id }?.key }

  /// The display beside this one in order. It wraps, so one key reaches every display.
  public func neighbor(of key: DisplayKey, _ step: Step) -> DisplayKey? {
    guard members.count > 1, let index = members.firstIndex(where: { $0.key == key }) else {
      return nil
    }
    let offset = step == .next ? 1 : members.count - 1
    return members[(index + offset) % members.count].key
  }

  /// Where a home is now. A missing display is stood in for by the main one, without changing the
  /// home itself. Nil only while no display is connected.
  func resolve(_ home: WorkspaceHome) -> DisplayKey? {
    switch home {
    case .main: main
    case .secondary: secondary ?? main
    case .display(let key): self[key] == nil ? main : key
    }
  }

  /// The home to give a workspace that the user moves to this display. The first two displays get a
  /// role, so a different monitor on the same desk takes their workspaces.
  func home(for key: DisplayKey) -> WorkspaceHome {
    key == main ? .main : key == secondary ? .secondary : .display(key)
  }

  func holding(_ point: CGPoint) -> DisplayKey? {
    members.first { $0.display.area.contains(point) }?.key
  }
}
