/// Apps whose first window on a desktop becomes the main one of the Main layout, by bundle identifier
/// in lowercase, and what part of the display it gets then.
///
/// This is about windows that open. It never moves one that is open already, so whatever the user makes
/// main stays that.
struct MainRule: Codable, Equatable, Sendable {
  var app: String
  var percent: Int
}

extension Arrangement {
  /// Note which slots belong to a listed app, also those of places that wait.
  mutating func list(
    _ percents: [String: Int], _ slots: [Slot], apps: [ProcessIdentity: String]
  ) {
    mainApps = Set(percents.keys)
    let owners = slots.map { ($0.id, apps[$0.process]) } + departed.map { ($0.id, $0.app) }
    mainRules = owners.reduce(into: [:]) { rules, owner in
      guard let app = owner.1, let percent = percents[app] else { return }
      rules[owner.0] = MainRule(app: app, percent: percent)
    }
  }

  /// Make the first window of a listed app the main one, if it has just opened on this desktop.
  /// `returned` are those of the new slots that got the place their app had left.
  /// One that was open already takes the place of an app that quit, which it only filled in for.
  func promote(
    in tiling: inout Tiling, new: Set<Int>, returned: Set<Int>, focused: Int?
  ) {
    guard let main = tiling.main else { return }
    let waiting = Set(departed.map(\.id))
    let waits = waiting.contains(main.slot)
    let isListed = mainRules[main.slot] != nil
    guard !isListed || waits else { return }
    let old = Set(tiling.tree.slots.filter { !new.contains($0) }.compactMap { mainRules[$0]?.app })
    let candidates = tiling.tree.slots.filter { slot in
      guard let app = mainRules[slot]?.app else { return false }
      if waits, !isListed, !waiting.contains(slot) { return !main.over.contains(app) }
      guard new.contains(slot), !old.contains(app) else { return false }
      // Its place may be in the stack because the user wanted another one to be main. After a login
      // the listed app that is main may also start later than this one.
      return !returned.contains(slot) || !isListed && !main.over.contains(app)
    }
    let first =
      candidates.first { $0 == focused } ?? candidates.first { !aside.contains($0) }
      ?? candidates.first
    if let first { tiling.lead(first) }
  }

  /// Give every main tile the share it has by the list. One that has it already keeps what the user
  /// made of it.
  mutating func shareMain() {
    func shared(_ all: [Home: Tiling]) -> [Home: Tiling] {
      var all = all
      for (id, var tiling) in all {
        guard let main = tiling.main, let room = rooms[id.display] else { continue }
        tiling.share(by: mainRules[main.slot], in: room)
        all[id] = tiling
      }
      return all
    }
    tilings = shared(tilings)
    edited = shared(edited)
  }

  /// The user changed the tiles. If another one is main now, that goes before the list.
  func noteChoice(in tiling: inout Tiling, before: Int?) {
    if tiling.main?.slot != before { tiling.choose(over: mainApps) }
  }
}
