import CoreGraphics
import Foundation
import Testing

@testable import AzulejosCore

// What the tests know for certain, whatever the app under test has recorded. `World` keeps it and
// judges every native write, every save and every command by it. See "Invariants" in
// docs/architecture.md.

enum Invariant: String {
  case original = "A. A window never inherits the original of another one"
  case recovery = "B. Recovery survives an interruption at every point"
  case command = "C. A command keeps its subject and never runs after it expired"
  case lease = "D. After its lease was revoked nobody starts another move"
}

/// Open bugs that break an invariant. Each is recognized by exactly what it does, and
/// `everyKnownBugIsStillThere` fails once that no longer happens. Remove the case then. The compiler
/// names every place that made an exception for it.
enum KnownBug: String, CaseIterable, Sendable {
  case unmarkedReturn =
    "B21 A write of a restore or an undo is not marked, so the original goes before it arrives"
}

/// What happens to one native write or one save. All of them are things that macOS, an app or the
/// disk can do, see docs/macos-behavior.md.
enum Interruption: String, CaseIterable, Sendable {
  /// The write times out and never arrives.
  case lost
  /// It times out and arrives later, see `World.App.answersInOrder`.
  case queued
  /// It arrives, but the answer times out. A save is on disk, but reports an error.
  case unanswered
  /// It fails and changes nothing. A save fails like that on a full disk.
  case refused
  /// It works, and meanwhile the lease ends, as when the Mac locks.
  case revoked
  /// This process dies before it, after it, or while the app has yet to get to it.
  case crashBefore, crashAfter, crashQueued

  static let ofSaves: [Interruption] = [
    .refused, .unanswered, .revoked, .crashBefore, .crashAfter,
  ]
  var isCrash: Bool { [.crashBefore, .crashAfter, .crashQueued].contains(self) }
}

/// This process has died. Nothing works until `World.relaunch`.
struct Crashed: Error {}

/// One Accessibility call that changes a window. A move has three or four of them.
struct NativeWrite {
  enum Part {
    case size(CGSize)
    case position(CGPoint)
  }
  let process: ProcessIdentity
  let window: UInt32
  let part: Part
  /// Its number within the move.
  let index: Int
  /// Where the window was before the move.
  let source: CGRect
  /// Puts a window back, for a restore or the undo of a batch.
  let isReturn: Bool
  /// Part of a restore, but with a size that is not the one of the original. See `Moves.detour`.
  let isDetour: Bool
}

/// The knowledge itself. Only `World` changes it.
struct Truth {
  struct Key: Hashable {
    let process: ProcessIdentity
    let window: UInt32
  }
  /// Changed by a native write of ours and not known to be back.
  var ours: Set<Key> = []
  /// Where a native write or macOS put a window last. Elsewhere, the user or its app moved it.
  var placed: [Key: CGRect] = [:]

  struct Outstanding {
    let write: NativeWrite
    /// Someone else changed the window since, which is no different from a write that arrived.
    var isOverruled = false
    /// Where the window was when it arrived. Nil until then.
    var before: CGRect?
  }
  /// Native writes that timed out and can still arrive, oldest first.
  var outstanding: [Outstanding] = []
  /// Late writes that were the last to change their windows.
  var late: [Key: Outstanding] = [:]
  /// Windows of which the app never sees that a write arrived. Their entries may stay until they
  /// close: "There is no safe deadline for discarding its original", docs/architecture.md#move-batches.
  var lost: Set<Key> = []

  /// Pairs that one read of this session showed to be separate windows.
  var separate: Set<Set<Key>> = []
  /// Where a window was itself when it was last seen separate from another one.
  var beside: [Key: [Key: CGRect]] = [:]
  /// Where a window was at the first read of this session, and at the latest one.
  var appeared: [Key: CGRect] = [:]
  var seen: [Key: CGRect] = [:]
  /// The homes of windows that came back as tall as macOS allows.
  var shortened: [Key: CGRect] = [:]
  /// Every original that was ever saved.
  var saved: [Key: CGRect] = [:]
  /// The record that was judged last.
  var judged = RecoveryRecord()

  struct Press {
    let command: Command
    let at: Duration
    /// The window that had the keyboard, as the user saw it. Nil if none of ours did or if an earlier
    /// command was still to change that.
    var window: Key?
    /// Where that window was at first, which it shares with its tabs.
    var home: CGRect?
    /// That earlier command.
    var leader: UInt64?
    var display: Display?
    /// A pass got to the app while this window had the keyboard. Before that nobody could know, because
    /// focus is read by passes and not by shortcuts.
    var isSeen = false
  }
  /// Commands in the queue, by their number there.
  var presses: [UInt64: Press] = [:]
  /// Commands that never got to their window.
  var givenUp: Set<UInt64> = []
  /// The window that had focus at the latest complete read of its app, or was raised since.
  var focus: [ProcessIdentity: UInt32] = [:]
  /// The window that has the keyboard as a pass starts.
  var front: Key?
  /// Windows of which nothing could tell whose tabs they are as the entries of those went. They stay
  /// new, also if they come back to the place of one.
  var untold: Set<Key> = []
  /// Where the record on disk says that each window was last, or may be once a write arrives.
  var recorded: [Key: [CGRect]] = [:]
  /// Where a write was to put each window, as long as the record says that it can still arrive.
  var sent: [Key: CGRect] = [:]
  /// Where the saved places had each window with an entry, as this session began.
  var remembered: [Key: [CGRect]] = [:]
  /// A test changed the record from outside, so it says nothing about the app.
  var isTampered = false

  /// Windows that an app was asked to raise and has not, as of the start of a pass.
  var raising: Set<Key> = []

  /// Bugs that were met.
  var bugs: Set<KnownBug> = []
  /// Cases in which the docs say that nothing can tell.
  var limits: [String] = []
}

// MARK: Judging

extension World {
  typealias Key = Truth.Key

  func violate(
    _ invariant: Invariant, _ detail: String, known bug: KnownBug? = nil
  ) {
    if let bug {
      truth.bugs.insert(bug)
    } else {
      Issue.record(
        "\(invariant.rawValue): \(detail) [\(label)] \(log.suffix(20).joined(separator: "\n"))")
    }
  }

  /// As close to the home as macOS lets a window get. See "Moving and resizing" in
  /// docs/macos-behavior.md. A window too tall for its display is home at the height that fits.
  func isHome(_ frame: CGRect, _ home: CGRect) -> Bool {
    guard frame.origin == home.origin, frame.width == home.width else { return false }
    if (0...1).contains(home.height - frame.height) { return true }
    guard let area = displays.area(holding: home) else { return false }
    return home.height > area.height && frame.height >= area.height - 1
      && frame.height < home.height
  }

  /// The same place, as far as the app can tell.
  private static func matches(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2
      && abs(a.height - b.height) <= 2
  }

  private func isTab(_ window: Key, of other: Key, home: CGRect) -> Bool {
    window.process == other.process && truth.saved[other] == home
      && apps[window.process]?.windows[window.window]?.home == home
  }

  /// Judge the record on disk and every window by what is known to have happened. Runs after every
  /// save, delivery and pass, also one that was given up.
  func judge() {
    guard !truth.isTampered else { return }
    noticeOthers()
    let (old, next) = (truth.judged, record)
    truth.judged = next
    for session in next.sessions {
      for entry in session.originals {
        let key = Key(process: session.process, window: entry.id)
        // The write arrived, and before anyone looked the user moved the window back to where it says
        // nothing. The entry stays for good then, like after one that never arrives.
        if entry.awaitingWrite == true, let frame = frame(entry.id), truth.placed[key] != frame,
          frame == entry.frame || frame == entry.pendingSource
        {
          truth.lost.insert(key)
        }
        if let window = apps[session.process]?.windows[entry.id], entry.frame != window.home {
          judge(entry.frame, savedFor: key, window)
        }
        if truth.saved[key] == nil,
          truth.lost.contains(where: { isTab(key, of: $0, home: entry.frame) })
        {
          // The next tab takes over the marker of a write too.
          truth.lost.insert(key)
        }
        truth.saved[key] = entry.frame
        truth.recorded[key] = [entry.place, entry.pendingSource, entry.pendingTarget]
          .compactMap { $0 }
        truth.sent[key] = entry.pendingTarget
      }
    }
    for session in old.sessions {
      for entry in session.originals
      where !next[session.process].contains(where: { $0.id == entry.id }) {
        retired(Key(process: session.process, window: entry.id), in: next)
        for (id, window) in apps[session.process]?.windows ?? [:] where window.home == entry.frame {
          let key = Key(process: session.process, window: id)
          if truth.saved[key] == nil, isNewToAll(key, window) { truth.untold.insert(key) }
        }
      }
    }
    for key in truth.ours where !next[key.process].contains(where: { $0.id == key.window }) {
      guard let window = apps[key.process]?.windows[key.window] else {
        truth.ours.remove(key)
        continue
      }
      // A tab in the background goes where the one in front goes, which has the entry.
      if hasHeir(key, in: next) { continue }
      if !isHome(window.frame, window.home), truth.placed[key] == window.frame {
        if let write = truth.late[key] {
          arrivedLate(write, window)
        } else {
          violate(.recovery, "Window \(key.window) is at \(window.frame) without an original")
        }
        // Nothing can bring it back, so the session goes on from there.
        apps[key.process]?.windows[key.window]?.home = window.frame
      } else if window.frame != window.home, isHome(window.frame, window.home) {
        // Its height that macOS does not give back is forgotten, see B15 in docs/roadmap.md.
        apps[key.process]?.windows[key.window]?.home = window.frame
        truth.shortened[key] = window.home
      }
      truth.ours.remove(key)
    }
  }

  private func hasHeir(_ key: Key, in record: RecoveryRecord) -> Bool {
    guard let home = truth.saved[key] else { return false }
    return record[key.process].contains {
      $0.frame == home && isTab(Key(process: key.process, window: $0.id), of: key, home: home)
    }
  }

  /// A tab that followed a window of an earlier session, while the record could not tell that. It can if
  /// this one alone was in the place of that window at the first read, and has another size than at the
  /// original.
  func isNewToAll(_ key: Key, _ window: Window) -> Bool {
    if truth.untold.contains(key) { return true }
    guard let appeared = truth.appeared[key] else { return false }
    let gone = truth.saved.keys.filter { other in
      other.process == key.process && other != key
        && apps[key.process]?.windows[other.window]?.listed != true
    }
    guard gone.contains(where: { truth.saved[$0] == window.home }) else { return false }
    let places = gone.filter { other in
      // The saved places count until this session has seen the window itself.
      let remembered = truth.appeared[other] == nil ? truth.remembered[other] ?? [] : []
      return ((truth.recorded[other] ?? []) + remembered).contains { Self.matches($0, appeared) }
    }
    let rivals = truth.appeared.filter {
      $0.key.process == key.process && $0.key != key && Self.matches($0.value, appeared)
        && !gone.contains($0.key)
    }
    // It can have been in one of two places if a write could still arrive. Then another window that is new
    // to all in the other place is as likely to be its next tab.
    let isClaimed = places.contains { other in
      truth.appeared.contains { rival, frame in
        rival.process == key.process && rival != key && !gone.contains(rival)
          && (truth.saved[rival].map { Self.matches($0, frame) } ?? true)
          && !Self.matches(frame, appeared)
          && (truth.recorded[other] ?? []).contains { Self.matches($0, frame) }
      }
    }
    let isOriginalSize = Self.matches(
      CGRect(origin: .zero, size: appeared.size), CGRect(origin: .zero, size: window.home.size))
    return Set(places.compactMap { truth.saved[$0] }).count != 1 || !rivals.isEmpty
      || isClaimed || isOriginalSize
  }

  private func judge(_ original: CGRect, savedFor key: Key, _ window: Window) {
    let donors = truth.saved.filter {
      $0.key.process == key.process && $0.key != key && $0.value == original
    }.keys
    if donors.isEmpty, original == truth.shortened[key] {
      // The entry of a window that came back too short is there again, because the app was told that it
      // could not be removed.
      truth.shortened[key] = nil
      apps[key.process]?.windows[key.window]?.home = original
      return
    }
    let detail =
      "Window \(key.window) from \(window.home) has the original \(original) of \(donors.map(\.window))"
    if donors.isEmpty, truth.saved[key] == nil, window.frame == original,
      isNewToAll(key, window)
    {
      // "It is tiled like a new one", docs/architecture.md#take-over-an-earlier-session.
      truth.limits.append("new")
      apps[key.process]?.windows[key.window]?.home = original
      return
    }
    guard !donors.isEmpty else {
      return violate(.original, "Window \(key.window) from \(window.home) has \(original) saved")
    }
    let separate = donors.filter { truth.separate.contains([$0, key]) }
    if separate.count == donors.count {
      // One closed, and this one came to exactly its place before the next read. That looks as if the
      // user had merged them into tabs first, docs/architecture.md#windows-and-tabs.
      let joined = separate.contains { donor in
        apps[donor.process]?.windows[donor.window] == nil
          && truth.seen[donor].map { Self.matches($0, window.frame) } == true
          && truth.beside[key]?[donor].map { !Self.matches($0, window.frame) } == true
      }
      if joined { truth.limits.append("joined") } else { violate(.original, detail) }
    } else if let appeared = truth.appeared[key],
      !donors.contains(where: { donor in
        [truth.seen[donor], truth.placed[donor]].contains { place in
          place.map { Self.matches($0, appeared) } == true
        }
      })
    {
      // One of them closed before this session saw it, and a write was to put it exactly here. Nobody
      // can know whether that arrived, docs/architecture.md#take-over-an-earlier-session.
      guard
        donors.contains(where: { donor in
          apps[donor.process]?.windows[donor.window] == nil && truth.appeared[donor] == nil
            && truth.sent[donor].map { Self.matches($0, appeared) } == true
        })
      else { return violate(.original, detail + ", which was elsewhere") }
      truth.limits.append("unarrived")
    } else {
      // "A tab and a window cannot be told apart if a new window opens in the place of another one
      // between the same two reads in which that one leaves", docs/architecture.md#windows-and-tabs.
      truth.limits.append("inherited")
    }
    // The session goes on with it.
    apps[key.process]?.windows[key.window]?.home = original
  }

  /// An entry may only go when its window is back for good, is gone, or left it to its next tab.
  private func retired(_ key: Key, in next: RecoveryRecord) {
    guard let window = apps[key.process]?.windows[key.window], !hasHeir(key, in: next) else {
      return
    }
    // Most writes that put a window back can arrive again without harm.
    let harmful = truth.outstanding.filter {
      $0.write.process == key.process && $0.write.window == key.window
        && !isHome(changed(window, by: $0.write).frame, window.home)
    }
    if let last = harmful.last {
      arrivedLate(last, window)
      // Go on as if it never arrived, or the window would be lost for the rest of the session.
      truth.outstanding.removeAll {
        $0.write.process == key.process && $0.write.window == key.window
      }
    }
  }

  /// The original of a window went while a write could still arrive, or just before it did.
  private func arrivedLate(_ late: Truth.Outstanding, _ window: Window) {
    let write = late.write
    let detail = "Window \(write.window) loses its original before write \(write.index) arrives"
    // One that answered a read has done everything that was asked before.
    guard apps[write.process]?.answersInOrder == false else {
      return violate(.recovery, detail + ", in an app that answers in order")
    }
    if late.isOverruled { return truth.limits.append("overruled") }
    // "A manual move or a partial AX update before delivery can look like completion, so a later write
    // could still arrive after recovery clears", docs/architecture.md#move-batches.
    if write.index > 1, !write.isReturn || write.isDetour { return truth.limits.append("partial") }
    violate(.recovery, detail, known: write.isReturn && !write.isDetour ? .unmarkedReturn : nil)
  }

  /// Whoever changes a window beside us leaves it at a frame that we did not cause.
  func noticeOthers() {
    for index in truth.outstanding.indices {
      let write = truth.outstanding[index].write
      let key = Key(process: write.process, window: write.window)
      if let window = apps[write.process]?.windows[write.window],
        truth.placed[key] != window.frame
      {
        truth.outstanding[index].isOverruled = true
      }
    }
  }

  /// Remember what a complete read shows. Two windows that are on screen at once, or on different
  /// Spaces, are no tabs of each other. A tab in the background is off screen, and on a Space that is
  /// not shown it can look like a window, see "Windows and tabs" in docs/architecture.md.
  func noteRead(_ process: ProcessIdentity, _ app: App, listed: [UInt32]) {
    let windows = app.windows.filter { listed.contains($0.key) || $0.value.space != nil }
    for (id, window) in windows {
      let key = Key(process: process, window: id)
      if truth.appeared[key] == nil { truth.appeared[key] = window.frame }
      truth.seen[key] = window.frame
      for (other, beside) in windows where other > id && window.home != beside.home {
        guard let space = window.space, let next = beside.space else { continue }
        let areOnScreen =
          window.onScreen && beside.onScreen && isShown(window) && isShown(beside)
          && listed.contains(id) && listed.contains(other)
        if space != next || areOnScreen {
          let next = Key(process: process, window: other)
          truth.separate.insert([key, next])
          truth.beside[key, default: [:]][next] = window.frame
          truth.beside[next, default: [:]][key] = beside.frame
        }
      }
    }
    truth.focus[process] = app.focused.flatMap { listed.contains($0) ? $0 : nil }
  }
}

// MARK: Native writes

extension World {
  /// The number of native writes and saves so far.
  private func reachPoint(isSave: Bool) -> Interruption? {
    point += 1
    if isSave { savePoints.insert(point) }
    if deliverAt == point { deliver(unseen: true) }
    return interruptions[point]
  }

  /// Every move goes through the placement of the app itself, one Accessibility call after another.
  func place(
    _ window: UInt32, in process: ProcessIdentity, at frame: CGRect, within area: CGRect?,
    wasRevoked: Bool
  ) throws {
    var index = 0
    let source = apps[process]?.windows[window]?.frame ?? frame
    func write(_ part: NativeWrite.Part) -> NativeWrite {
      index += 1
      return NativeWrite(
        process: process, window: window, part: part, index: index, source: source,
        isReturn: area != nil, isDetour: isDetour)
    }
    let home = apps[process]?.windows[window]?.home
    let isDetour =
      area != nil && home?.origin == frame.origin
      && home.map { max($0.width - frame.width, $0.height - frame.height) > 50 } == true
    defer { join(window, in: process, meant: frame) }
    try Moves.place(
      frame, within: area,
      resize: { try send(write(.size($0)), wasRevoked) },
      reposition: { try send(write(.position($0)), wasRevoked) })
  }

  private func send(_ write: NativeWrite, _ wasRevoked: Bool) throws {
    let key = Key(process: write.process, window: write.window)
    let interruption = reachPoint(isSave: false)
    guard !crashed else { throw Crashed() }
    let app = apps[write.process]
    // The move under way may end, see "Observation loop" in docs/architecture.md. Between the check and
    // the first call nothing can stop it either.
    if wasRevoked, write.index == 1 {
      violate(.lease, "A move of window \(write.window) starts without a lease")
    }
    nativeWrites += 1
    noticeOthers()
    if let app, app.answersInOrder {
      if app.busy > 0 {
        // It waits behind the others.
        apps[write.process]?.busy -= 1
        truth.outstanding.append(.init(write: write))
        throw Timeout(mayApplyLater: true)
      }
      deliver(of: write.process)
    }
    // It may be the undo of a write that is still marked.
    if interruption?.isCrash == true, write.isReturn { keepsMarkers() }
    switch interruption {
    case nil: break
    case .refused: throw Timeout()
    case .crashBefore:
      truth.lost.insert(key)
      crashed = true
      throw Crashed()
    case .lost:
      truth.lost.insert(key)
      throw Timeout(mayApplyLater: true)
    case .queued, .crashQueued:
      truth.placed[key] = frame(write.window)
      truth.outstanding.append(.init(write: write))
      apps[write.process]?.busy = busyFor
      if interruption == .crashQueued { crashed = true }
      throw crashed ? Crashed() : Timeout(mayApplyLater: true)
    case .unanswered, .crashAfter, .revoked: break
    }
    apply(write)
    if [.unanswered, .crashAfter].contains(interruption) { arrivedSilently(write) }
    switch interruption {
    case .unanswered: throw Timeout(mayApplyLater: true)
    case .crashAfter:
      crashed = true
      throw Crashed()
    case .revoked: governing.revoke()
    default: break
    }
  }

  private func changed(_ window: Window, by write: NativeWrite) -> Window {
    var window = window
    switch write.part {
    case .position(let origin): window.frame.origin = origin
    case .size(let size):
      window.frame.size = window.answer(to: CGRect(origin: window.frame.origin, size: size)).size
      // "A resize is cut off one point above the Dock, or above the bottom of a display", measured
      // from where the window is at that moment. See docs/macos-behavior.md#moving-and-resizing.
      if clipsResizes, let area = displays.area(holding: window.frame) {
        let room = area.maxY - 1 - window.frame.minY
        if room > window.minimum.height {
          window.frame.size.height = min(window.frame.height, room)
        }
      }
    }
    return window
  }

  private func apply(_ write: NativeWrite) {
    guard let old = apps[write.process]?.windows[write.window] else { return }
    let window = changed(old, by: write)
    apps[write.process]?.windows[write.window] = window
    let key = Key(process: write.process, window: write.window)
    truth.placed[key] = window.frame
    truth.late[key] = nil
    truth.ours.insert(key)
  }

  /// Nobody was told that a write arrived. If it leaves the window where it was before the move, or at
  /// its original, it looks like one that did not.
  private func arrivedSilently(_ write: NativeWrite) {
    guard let window = apps[write.process]?.windows[write.window],
      window.frame == write.source || window.frame == window.home
    else { return }
    truth.lost.insert(Key(process: write.process, window: write.window))
  }

  /// A window that is moved to another display joins the Space that it shows.
  private func join(
    _ id: UInt32, in process: ProcessIdentity, meant frame: CGRect, isLate: Bool = false
  ) {
    guard let window = apps[process]?.windows[id], window.space != nil else { return }
    // One that is larger than asked can reach far onto the next display. It does not join the Space of
    // a fullscreen window by that.
    let reached = space(at: window.frame)
    let isDesktop = displays.contains { $0.space == reached && $0.showsDesktop }
    let space = isDesktop ? reached : space(at: frame)
    let isBehind = !displays.contains { $0.space == space && $0.showsDesktop }
    // One that arrives late can do so while a fullscreen window is shown, and stays where it was.
    if isLate, isBehind { return }
    apps[process]?.windows[id]?.space = space
    #expect(!isBehind, "Window \(id) is moved behind a fullscreen window")
  }

  /// Every request of an app that answers in order waits until those before it are done.
  func ask(_ process: ProcessIdentity) throws {
    guard !crashed else { throw Crashed() }
    guard let app = apps[process], app.answersInOrder else { return }
    if app.busy > 0 {
      apps[process]?.busy -= 1
      throw Timeout()
    }
    deliver(of: process)
  }

  /// The apps get to what they still have to do, in the order in which it was asked. `unseen` if the
  /// next write can hide it before anyone looks.
  func deliver(of process: ProcessIdentity? = nil, unseen: Bool = false) {
    for other in all where process == nil || other == process {
      apps[other]?.busy = 0
      if let id = apps[other]?.raising, apps[other]?.windows[id] != nil { focus(id, in: other) }
      apps[other]?.raising = nil
    }
    let isDue = { (item: Truth.Outstanding) in process == nil || item.write.process == process }
    guard truth.outstanding.contains(where: isDue) else { return }
    noticeOthers()
    let waiting = truth.outstanding.filter(isDue)
    truth.outstanding.removeAll(where: isDue)
    for var item in waiting {
      item.before = frame(item.write.window)
      apply(item.write)
      arrivedSilently(item.write)
      log.append("write \(item.write.index) of \(item.write.window) arrives")
      let key = Key(process: item.write.process, window: item.write.window)
      truth.late[key] = item
      if unseen { truth.lost.insert(key) }
      if let frame = frame(item.write.window) {
        join(item.write.window, in: item.write.process, meant: frame, isLate: true)
      }
    }
    judge()
  }

  /// "A crash or failed cleanup leaves the in-flight call marked", also one that was never sent or was
  /// refused, docs/architecture.md#move-batches.
  private func keepsMarkers() {
    for session in record.sessions {
      for entry in session.originals where entry.awaitingWrite == true {
        truth.lost.insert(Key(process: session.process, window: entry.id))
      }
    }
  }

  /// A save is as much a point at which something can go wrong as a native write.
  func interrupted(_ save: () -> Void) throws {
    let interruption = reachPoint(isSave: true)
    guard !crashed else { throw Crashed() }
    switch interruption {
    case .refused, .lost, .queued:
      keepsMarkers()
      throw POSIXError(.ENOSPC)
    case .crashBefore, .crashQueued:
      keepsMarkers()
      crashed = true
      throw Crashed()
    default: break
    }
    // The app is told that the one before is still there.
    if interruption == .unanswered { keepsMarkers() }
    save()
    if [.unanswered, .crashAfter].contains(interruption) { keepsMarkers() }
    switch interruption {
    // "If this throws, the old or the new one is saved", `Journal.save`.
    case .unanswered: throw POSIXError(.EIO)
    case .crashAfter:
      crashed = true
      throw Crashed()
    case .revoked: governing.revoke()
    default: break
    }
  }
}

// MARK: Commands

extension Command {
  /// The user means it for now. Others only choose a setting. The same as in
  /// `CommandQueue.discardWindowCommands`.
  fileprivate var isAboutNow: Bool {
    switch self {
    case .defaultLayout, .displayLayout, .gap, .widerGap, .narrowerGap, .mainApp, .stop: false
    default: true
    }
  }
  /// The next command is about what this one leads to.
  fileprivate var changesFocus: Bool {
    switch self {
    case .focus, .focusWindow, .focusNext, .focusPrevious, .move, .sendNext, .sendPrevious: true
    default: false
    }
  }
}

extension World {
  /// The user presses a shortcut now. Any time can pass before a pass gets to it.
  func press(_ command: Command) {
    guard queue.add(command, at: now), let id = queue.entries.last?.id else { return }
    var press = Truth.Press(command: command, at: now)
    press.leader = truth.presses.keys.filter { entry in
      truth.presses[entry]?.command.changesFocus == true
        && queue.entries.contains { $0.id == entry }
    }.max()
    if case .floatWindow(_, let process, let window, _) = command {
      // It names its window, so nothing before it and no focus matters.
      (press.leader, press.isSeen) = (nil, true)
      press.window = Key(process: process, window: window)
      press.home = apps[process]?.windows[window]?.home
    } else if press.leader == nil, let process = frontmost, let app = apps[process], !app.hidden,
      let id = app.focused, let window = app.windows[id], window.exclusion == nil, window.listed,
      isShown(window)
    {
      press.window = Key(process: process, window: id)
      press.home = window.home
      press.display = displays.display(holding: window.frame)
    }
    truth.presses[id] = press
  }

  /// The user reloads other settings. What was to change the earlier ones means nothing any more, and
  /// every other command goes on.
  func reload(_ new: LayoutSettings, floating rules: Set<String>) {
    (settings, floating) = (new, rules)
    queue.discardSettings()
    for (entry, press) in truth.presses {
      switch press.command {
      case .layout, .nextLayout, .displayLayout, .defaultLayout, .gap, .widerGap, .narrowerGap,
        .mainApp:
        truth.presses[entry] = nil
      default: break
      }
    }
    #expect(Set(queue.entries.map(\.id)) == Set(truth.presses.keys), "\(label)")
  }

  /// The same window, or another tab of it.
  private func isSame(_ window: Key, _ other: Key, _ home: CGRect?) -> Bool {
    guard window != other else { return true }
    guard let before = apps[other.process]?.windows[other.window] else {
      if let home, window.process == other.process,
        apps[window.process]?.windows[window.window]?.home == home
      {
        return true
      }
      return truth.saved[other].map { isTab(window, of: other, home: $0) } ?? false
    }
    return !before.listed && apps[window.process]?.windows[window.window]?.home == before.home
      && window.process == other.process
  }

  /// Compare what a pass did about each command with what the user meant.
  func judge(_ report: Automatic.Report) {
    for (id, press) in truth.presses {
      guard let meant = press.window, meant == truth.front,
        report.read.contains(meant.process) || report.failures[meant.process] != nil
      else { continue }
      truth.presses[id]?.isSeen = true
    }
    for (id, outcome) in report.outcomes {
      guard var press = truth.presses[id], press.command.isAboutNow else { continue }
      let slot = report.subjects[id].flatMap { slot in
        engine.tracker.slots.first { $0.id == slot }
      }
      let subject = slot.map { Key(process: $0.process, window: $0.lastSeen.id) }
      if outcome == .done {
        if now - press.at > CommandQueue.patience {
          violate(.command, "\(press.command.word) is carried out after \(now - press.at)")
        }
        if let leader = press.leader, truth.givenUp.contains(leader), press.window == nil {
          violate(
            .command, "\(press.command.word) is carried out without the command before it")
        }
        if case .focusWindow(_, let process, let window) = press.command, let last = raised.last,
          report.outcomes.keys.max() == id
        {
          if last != window || report.focused != process {
            violate(.command, "\(last) is raised instead of \(window)")
          }
        }
      }
      // A refused one counts too. If the pass is discarded, the queue remembers its window.
      if !outcome.losesFollowers, let subject, let meant = press.window,
        !isSame(subject, meant, press.home)
      {
        if !isAboutDisplay(press, id, report) { judge(press, id, meant, subject, report) }
        // Where nothing could tell, or on the same display, it has to stay with this one from now on.
        (press.window, press.home) = (subject, apps[subject.process]?.windows[subject.window]?.home)
      }
      if press.window == nil, let subject { (press.window, press.isSeen) = (subject, true) }
      truth.presses[id] = press
    }
  }

  /// Every command leaves the queue once: carried out, refused or given up. A choice of a setting is
  /// never given up. Runs after the queue has seen the report.
  func judgeQueue(_ report: Automatic.Report) {
    for (entry, press) in truth.presses where report.outcomes[entry] == .waiting {
      if now - press.at >= CommandQueue.patience,
        queue.entries.contains(where: { $0.id == entry })
      {
        violate(.command, "\(press.command.word) still waits after \(now - press.at)")
      }
    }
    for (entry, press) in truth.presses where !queue.entries.contains(where: { $0.id == entry }) {
      let outcome = report.outcomes[entry]
      if outcome?.losesFollowers ?? true { truth.givenUp.insert(entry) }
      if !press.command.isAboutNow, press.command != .stop, outcome != .done {
        violate(.command, "\(press.command.word) is dropped")
      }
      truth.presses[entry] = nil
    }
  }

  /// A layout is chosen for a display, whichever window there has focus.
  private func isAboutDisplay(
    _ press: Truth.Press, _ id: UInt64, _ report: Automatic.Report
  ) -> Bool {
    guard case .displayLayout(let key, _) = report.resolved[id] else { return false }
    return key == press.display?.key
  }

  private func judge(
    _ press: Truth.Press, _ id: UInt64, _ meant: Key, _ subject: Key, _ report: Automatic.Report
  ) {
    // "Just after a focus change Accessibility can still name the window before", so for a second the
    // one that was raised counts. See docs/macos-behavior.md#focus.
    if let raisedBefore, now - raisedBefore.at < Automatic.focusDelay,
      heldAt.map({ $0 < raisedBefore.at }) ?? true, raisedBefore.window == subject.window
    {
      return truth.limits.append("raised")
    }
    // An app that was asked to raise this window has yet to get to it. See docs/macos-behavior.md#focus.
    if truth.raising.contains(subject) { return truth.limits.append("raising") }
    // The host reads the app in front for every command, see `ObservationSchedule.begin`. A test that
    // does not has nothing to compare.
    guard readsFront else { return }
    // While an app does not answer, its last focused window counts. Nothing newer is known. See
    // docs/architecture.md#commands.
    if subject.process == meant.process, !report.read.contains(meant.process),
      truth.focus[meant.process] != meant.window
    {
      return truth.limits.append("focus")
    }
    let remembered = queue.entries.first { $0.id == id }?.subject
    let isLost = remembered != nil && remembered != report.subjects[id]
    // Nor can the next tab of a window be told from any other window of the app, if nobody saw it.
    let isUnknown = subject.process == meant.process && truth.appeared[meant] == nil
    if !isLost, !press.isSeen || isUnknown { return truth.limits.append("unseen") }
    violate(
      .command, "\(press.command.word) is about \(subject.window) and not \(meant.window)")
  }
}
