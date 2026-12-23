import CoreGraphics

/// What should be on screen. A plain value, so the host can compare it with the one it applied and
/// drop a change that was taken back in the meantime.
public struct WorkspacePlan: Equatable, Sendable {
  public struct Screen: Equatable, Sendable {
    public let display: DisplayKey
    /// The number of the display in this session.
    public let id: UInt32
    public let workspace: WorkspaceID
    /// In tree order.
    public let tiles: [TileFrame]
    public let floats: [FloatFrame]
  }

  public struct FloatFrame: Equatable, Sendable {
    public let slot: Int
    /// Nil if the model was never told. The window then returns to where it was.
    public let frame: CGRect?
  }

  public struct Focus: Equatable, Sendable {
    public let workspace: WorkspaceID
    public let display: DisplayKey
    /// Nil if the workspace has no slot that can take focus. The display is still the chosen one.
    public let slot: Int?
  }

  /// One per connected display, left to right.
  public let screens: [Screen]
  /// Slots of workspaces that are not on screen, in ascending order.
  public let hidden: [Int]
  /// Slots without a place on the desktop now. They are neither shown nor hidden.
  public let setAside: [Int]
  /// Nil while no display is connected.
  public let focus: Focus?

  public var visible: [Int] {
    screens.flatMap { $0.tiles.map(\.slot) + $0.floats.map(\.slot) }.sorted()
  }

  public struct Change: Equatable, Sendable {
    public let show: [Int]
    public let hide: [Int]
  }

  /// The slots to show and to hide after `applied`, or from nothing. A slot that was not in the old
  /// plan is listed too. Visible slots may also have other frames, which the screens hold.
  public func change(from applied: WorkspacePlan?) -> Change {
    let (shown, hidden) = (Set(applied?.visible ?? []), Set(applied?.hidden ?? []))
    return Change(
      show: visible.filter { !shown.contains($0) },
      hide: self.hidden.filter { !hidden.contains($0) })
  }
}

extension WorkspaceModel {
  /// `aside` are slots whose windows are minimized, hidden by the user or in native fullscreen.
  /// Siblings fill their tiles and they never become the focus target, which would bring them back
  /// (#496, #633, #743). They keep their places in the tree.
  public func plan(settingAside aside: Set<Int> = []) -> WorkspacePlan {
    let screens = displays.members.compactMap { member -> WorkspacePlan.Screen? in
      guard let workspace = shown(on: member.key).flatMap({ self[$0] }) else { return nil }
      let room = room(for: workspace)
      var tiling = workspace.tiling
      if !aside.isDisjoint(with: tiling.tree.slots) {
        tiling.sync(
          tiling.tree.slots.filter { !aside.contains($0) }, beside: nil, layout: layout, in: room)
      }
      return WorkspacePlan.Screen(
        display: member.key, id: member.display.id, workspace: workspace.id,
        tiles: tiling.frames(in: room),
        floats: workspace.floats.filter { !aside.contains($0.slot) }.map {
          .init(slot: $0.slot, frame: $0.frame(in: member.display.area))
        })
    }
    let onScreen = Set(screens.map(\.workspace))
    let hidden = workspaces.filter { !onScreen.contains($0.id) }.flatMap(\.slots)
    let focus = focused.flatMap { self[$0] }.flatMap { workspace in
      displays.resolve(workspace.home).map {
        WorkspacePlan.Focus(
          workspace: workspace.id, display: $0,
          slot: workspace.recency.first { !aside.contains($0) })
      }
    }
    return WorkspacePlan(
      screens: screens, hidden: hidden.filter { !aside.contains($0) }.sorted(),
      setAside: slots.filter(aside.contains).sorted(), focus: focus)
  }
}
