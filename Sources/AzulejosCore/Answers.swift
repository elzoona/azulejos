import CoreGraphics

/// What each window did with the last frame it was given. A window that keeps another frame is not
/// given the same one forever.
public struct Answers: Sendable {
  /// Some apps accept a size and correct it a moment later.
  static let late = Duration.seconds(1)
  /// Writes of one target before the window keeps what it has.
  static let attempts = 3
  /// A window that was left alone this long changed for a new reason, such as the user.
  static let calm = Duration.seconds(5)

  private struct Answer {
    var target: CGRect
    /// The frame right after the write.
    var got: CGRect
    /// The frame that is accepted for this target. Nil asks for one more try.
    var accepted: CGRect?
    var writes: Int
    var at: Duration
    /// The window has had another target since then, and fits it.
    var isPast = false
  }
  private var answers: [Int: Answer] = [:]
  /// Those that kept their size also after a detour, see `Moves.detour`. It would only flicker.
  private(set) var direct: Set<Int> = []

  public init() {}

  /// Whether a window should be given its target, now that it was seen at a frame.
  func wants(_ target: CGRect, for slot: Int, at frame: CGRect, now: Duration) -> Bool {
    guard frame != target else { return false }
    guard let answer = answers[slot], answer.target == target, !answer.isPast
    else { return true }
    if frame == answer.accepted { return false }
    // After the last attempt `saw` accepts whatever the window has, so this ends.
    return answer.accepted != nil || now - answer.at >= WindowTracker.settleSpacing
  }

  /// A window fits its target. If it refused another one before, it is asked again should that return.
  /// If it got there by itself before it was asked once more, that is settled.
  mutating func fits(_ target: CGRect, _ slot: Int) {
    guard let answer = answers[slot] else { return }
    if answer.target != target {
      answers[slot]?.isPast = true
    } else if answer.accepted == nil {
      answers[slot]?.accepted = target
    }
  }

  mutating func detourWasUseless(_ slot: Int) { direct.insert(slot) }

  /// Whether a slot needs another look soon.
  func isUnsettled(_ slot: Int) -> Bool {
    guard let answer = answers[slot], !answer.isPast else { return false }
    return answer.accepted == nil && answer.writes < Self.attempts
  }

  /// When a slot was written last. A gesture before that is over.
  func writtenAt(_ slot: Int) -> Duration? { answers[slot]?.at }

  /// Whether a window had this size already the last time it was given this target. Then it is not
  /// just slow.
  func repeats(_ slot: Int, _ target: CGRect, got frame: CGRect) -> Bool {
    answers[slot].map { !$0.isPast && $0.target == target && $0.got.size == frame.size } ?? false
  }

  /// `again` if the frame is not the app's own choice, so it should be asked once more.
  mutating func wrote(
    _ slot: Int, _ target: CGRect, got frame: CGRect, again: Bool = false, now: Duration
  ) {
    let old = answers[slot].flatMap {
      !$0.isPast && $0.target == target && now - $0.at <= Self.calm ? $0.writes : nil
    }
    let writes = (old ?? 0) + 1
    answers[slot] = Answer(
      target: target, got: frame, accepted: again && writes < Self.attempts ? nil : frame,
      writes: writes,
      at: now)
  }

  /// Look at a window that was written before. Returns the target it answers and the frame it had until
  /// then, if the frame is a late answer and not a new change. Only the size can be one: a window that also moved was moved.
  mutating func saw(_ slot: Int, at frame: CGRect, now: Duration) -> (
    target: CGRect, before: CGRect
  )? {
    guard let answer = answers[slot], let accepted = answer.accepted, frame != accepted else {
      return nil
    }
    let isLate = now - answer.at < Self.late && frame.origin == accepted.origin
    let isGivenUp = answer.writes >= Self.attempts && now - answer.at <= Self.calm
    guard isLate || isGivenUp else { return nil }
    answers[slot]?.accepted = frame
    return isLate ? (answer.target, accepted) : nil
  }

  mutating func keep(_ slots: some Sequence<Int>) {
    let kept = Set(slots)
    answers = answers.filter { kept.contains($0.key) }
    direct.formIntersection(kept)
  }

  mutating func clear() { (answers, direct) = ([:], []) }
}
