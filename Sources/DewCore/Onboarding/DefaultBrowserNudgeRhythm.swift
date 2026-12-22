import Foundation

/// When the New Page's offer to make Dew the default browser may show again after its ✕ (or a no to macOS), in rounds of
/// 24 hours from a round's first no: that one hides it for two hours, the next for four, the third until the round is
/// over. Then it starts again. Nothing but an answer hides it: left alone, it stays.
public struct DefaultBrowserNudgeRhythm: Codable, Equatable, Sendable {
  public static let round: TimeInterval = 24 * 3600
  /// After the round's first no and its second. A third late in the round rests at least as long as the second.
  public static let rests: [TimeInterval] = [2 * 3600, 4 * 3600]

  /// The round's first no, and how many it has had.
  public private(set) var roundStart: Date?
  public private(set) var declines = 0
  public private(set) var hiddenUntil: Date?

  public init() {}

  public func allows(at now: Date) -> Bool {
    guard let hiddenUntil else { return true }
    // No rest is longer than a round: a time further off was set by a clock that has since gone back.
    return now >= hiddenUntil || hiddenUntil.timeIntervalSince(now) > Self.round
  }

  public mutating func decline(at now: Date) {
    let start: Date
    if let roundStart, (0..<Self.round).contains(now.timeIntervalSince(roundStart)) {
      start = roundStart
    } else {
      start = now
      declines = 0
    }
    roundStart = start
    declines += 1
    hiddenUntil = declines <= Self.rests.count ? now.addingTimeInterval(Self.rests[declines - 1])
      : max(start.addingTimeInterval(Self.round), now.addingTimeInterval(Self.rests[Self.rests.count - 1]))
  }
}
