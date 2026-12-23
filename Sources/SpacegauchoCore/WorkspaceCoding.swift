import CoreGraphics
import Foundation

/// The saved form. It is checked as it is read, and a damaged one is refused as a whole. It holds
/// no displays: call `connect` after reading it. Learned minimum sizes are not saved either.
extension WorkspaceModel: Codable {
  private enum Key: String, CodingKey { case version, mode, workspaces, history, order, nextID }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: Key.self)
    guard try values.decode(Int.self, forKey: .version) == 1 else {
      throw DecodingError.dataCorruptedError(
        forKey: .version, in: values, debugDescription: "Unknown version")
    }
    self.init(
      mode: try values.decode(WorkspaceMode.self, forKey: .mode),
      all: try values.decode([Workspace].self, forKey: .workspaces),
      history: try values.decode([WorkspaceID].self, forKey: .history),
      order: try values.decodeIfPresent([WorkspaceName].self, forKey: .order) ?? [],
      nextID: try values.decode(Int.self, forKey: .nextID))
    if let problem {
      throw DecodingError.dataCorrupted(
        .init(codingPath: decoder.codingPath, debugDescription: problem))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: Key.self)
    try values.encode(1, forKey: .version)
    try values.encode(mode, forKey: .mode)
    try values.encode(all, forKey: .workspaces)
    try values.encode(history, forKey: .history)
    if !order.isEmpty { try values.encode(order, forKey: .order) }
    try values.encode(nextID, forKey: .nextID)
  }

  /// The first rule this state breaks. Every operation keeps them all.
  var problem: String? {
    func repeats<T: Hashable>(_ values: [T]) -> Bool { Set(values).count != values.count }
    let ids = all.map(\.id)
    let (active, dormant) = (all.filter { !$0.isDormant }, all.filter(\.isDormant))
    let shared = all.filter { $0.mode == .shared }
    let single = all.filter { $0.mode == .onePerDisplay }
    let names = shared.compactMap(\.name)
    let owned = active.flatMap(\.recency)

    // The upper limit only keeps later additions far from overflow.
    guard (1...1_000_000).contains(nextID) else { return "Next identity" }
    if repeats(ids) || ids.contains(where: { !(1..<nextID).contains($0.raw) }) {
      return "Workspace identity"
    }
    if repeats(history) || !Set(history).isSubset(of: ids) { return "History" }
    if repeats(order) { return "Order" }
    if repeats(names) || !Set(WorkspaceName.numbers).isSubset(of: names) { return "Names" }
    let sorted = names == names.sorted() && all.prefix(names.count).allSatisfy { $0.name != nil }
    if !sorted { return "Workspaces out of order" }
    for workspace in single {
      guard workspace.name == nil, case .display = workspace.home else {
        return "A display's only workspace with a name or role"
      }
    }
    if repeats(single.map(\.home)) { return "Two workspaces for one display" }
    // The mode of the active ones can lag behind while no display is connected.
    guard let current = active.first?.mode, active.allSatisfy({ $0.mode == current }) else {
      return "Active workspaces of no or several modes"
    }
    if current == .shared, shared.contains(where: \.isDormant) { return "Dormant name" }
    if repeats(owned) { return "Slot in several workspaces" }
    for mode in WorkspaceMode.allCases {
      let places = dormant.filter { $0.mode == mode }.flatMap(\.recency)
      if repeats(places) || !Set(places).isSubset(of: owned) { return "Remembered places" }
    }
    for workspace in all {
      let slots = workspace.slots
      if repeats(slots) { return "Slot both tiled and floating" }
      if repeats(workspace.recency) || Set(workspace.recency) != Set(slots) {
        return "Last focus differs from the slots"
      }
      if workspace.tiling.isFullscreen, workspace.tiling.tree.isEmpty {
        return "Fullscreen Layout without a tile"
      }
    }
    return nil
  }
}

extension Workspace: Codable {
  private enum Key: String, CodingKey {
    case id, mode, name, home, tiling, floats, recency, dormant
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: Key.self)
    self.init(
      id: try values.decode(WorkspaceID.self, forKey: .id),
      mode: try values.decode(WorkspaceMode.self, forKey: .mode),
      name: try values.decodeIfPresent(WorkspaceName.self, forKey: .name),
      home: try values.decode(WorkspaceHome.self, forKey: .home))
    tiling = try values.decode(Tiling.self, forKey: .tiling)
    floats = try values.decode([FloatingSlot].self, forKey: .floats)
    recency = try values.decode([Int].self, forKey: .recency)
    isDormant = try values.decodeIfPresent(Bool.self, forKey: .dormant) ?? false
  }

  public func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: Key.self)
    try values.encode(id, forKey: .id)
    try values.encode(mode, forKey: .mode)
    try values.encodeIfPresent(name, forKey: .name)
    try values.encode(home, forKey: .home)
    try values.encode(tiling, forKey: .tiling)
    try values.encode(floats, forKey: .floats)
    try values.encode(recency, forKey: .recency)
    if isDormant { try values.encode(true, forKey: .dormant) }
  }
}

extension FloatingSlot: Codable {
  private enum Key: String, CodingKey { case slot, frame, area }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: Key.self)
    slot = try values.decode(Int.self, forKey: .slot)
    guard values.contains(.frame) || values.contains(.area) else { return }
    let frame = try values.decode(CGRect.self, forKey: .frame)
    seen = Seen(frame, in: try values.decode(CGRect.self, forKey: .area))
    if seen == nil {
      throw DecodingError.dataCorruptedError(
        forKey: .frame, in: values, debugDescription: "Unusable frame")
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: Key.self)
    try values.encode(slot, forKey: .slot)
    try values.encodeIfPresent(seen?.frame, forKey: .frame)
    try values.encodeIfPresent(seen?.area, forKey: .area)
  }
}

extension WorkspaceID: Codable {
  public init(from decoder: any Decoder) throws {
    raw = try decoder.singleValueContainer().decode(Int.self)
  }
  public func encode(to encoder: any Encoder) throws {
    var value = encoder.singleValueContainer()
    try value.encode(raw)
  }
}

extension WorkspaceName: Codable {
  public init(from decoder: any Decoder) throws {
    let value = try decoder.singleValueContainer()
    guard let name = WorkspaceName(try value.decode(String.self)) else {
      throw DecodingError.dataCorruptedError(in: value, debugDescription: "Unknown name")
    }
    self = name
  }
  public func encode(to encoder: any Encoder) throws {
    var value = encoder.singleValueContainer()
    try value.encode(text)
  }
}

/// `main`, `secondary` or the display's UUID.
extension WorkspaceHome: Codable {
  public init(from decoder: any Decoder) throws {
    let value = try decoder.singleValueContainer()
    switch try value.decode(String.self) {
    case "main": self = .main
    case "secondary": self = .secondary
    case let text:
      guard let uuid = UUID(uuidString: text) else {
        throw DecodingError.dataCorruptedError(in: value, debugDescription: "Unknown home")
      }
      self = .display(DisplayKey(uuid))
    }
  }
  public func encode(to encoder: any Encoder) throws {
    var value = encoder.singleValueContainer()
    switch self {
    case .main: try value.encode("main")
    case .secondary: try value.encode("secondary")
    case .display(let key): try value.encode(key.uuid.uuidString)
    }
  }
}
