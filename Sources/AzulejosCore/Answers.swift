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
    /// The frame that is accepted for this target. Nil asks for one more try.
    var accepted: CGRect?
    var writes: Int
    var at: Duration
  }
  private var answers: [Int: Answer] = [:]

  public init() {}

  /// Whether a window should be given its target, now that it was seen at a frame.
  func wants(_ target: CGRect, for slot: Int, at frame: CGRect, now: Duration) -> Bool {
    guard frame != target else { return false }
    guard let answer = answers[slot], answer.target == target else { return true }
    if frame == answer.accepted { return false }
    // After the last attempt `saw` accepts whatever the window has, so this ends.
    return answer.accepted != nil || now - answer.at >= WindowTracker.settleSpacing
  }

  /// Whether a slot needs another look soon.
  func isUnsettled(_ slot: Int) -> Bool {
    guard let answer = answers[slot] else { return false }
    return answer.accepted == nil && answer.writes < Self.attempts
  }

  /// When a slot was written last. A gesture before that is over.
  func writtenAt(_ slot: Int) -> Duration? { answers[slot]?.at }

  /// `again` if the frame is not the app's own choice, so it should be asked once more.
  mutating func wrote(
    _ slot: Int, _ target: CGRect, got frame: CGRect, again: Bool = false, now: Duration
  ) {
    let old = answers[slot].flatMap {
      $0.target == target && now - $0.at <= Self.calm ? $0.writes : nil
    }
    let writes = (old ?? 0) + 1
    answers[slot] = Answer(
      target: target, accepted: again && writes < Self.attempts ? nil : frame, writes: writes,
      at: now)
  }

  /// Look at a window that was written before. Returns the target it answers, if the frame is a late
  /// answer and not a new change. Only the size can be one: a window that also moved was moved.
  mutating func saw(_ slot: Int, at frame: CGRect, now: Duration) -> CGRect? {
    guard let answer = answers[slot], let accepted = answer.accepted, frame != accepted else {
      return nil
    }
    let isLate = now - answer.at < Self.late && frame.origin == accepted.origin
    let isGivenUp = answer.writes >= Self.attempts && now - answer.at <= Self.calm
    guard isLate || isGivenUp else { return nil }
    answers[slot]?.accepted = frame
    return isLate ? answer.target : nil
  }

  mutating func keep(_ slots: some Sequence<Int>) {
    let kept = Set(slots)
    answers = answers.filter { kept.contains($0.key) }
  }

  mutating func clear() { answers = [:] }
}
