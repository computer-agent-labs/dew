import Foundation

/// A WebKit page's Find answers (WebKit's private find delegate) as Dew's `FindResult`: WebKit counts up to the cap it's
/// given and says it found more than that with an all-ones count, and the current match's place from 0 (negative when it
/// didn't work it out). Counted to one past Chromium's limit, as Chromium's find bar is ("More than 1000 matches").
public enum WebKitFindResults {
  /// The most WebKit is asked to count: one more than the find bar shows.
  public static let maxCount = FindInPageCopy.maxMatches + 1

  /// WebKit found `matches` (capped, or all ones past the cap), the current one at `index` (from 0).
  public static func found(matches: UInt, index: Int) -> FindResult {
    let count = matches > UInt(maxCount) ? maxCount : max(Int(matches), 1)
    let ordinal = index >= 0 && index < count ? index + 1 : 0
    return FindResult(matchCount: count, activeMatchOrdinal: ordinal, isFinal: true)
  }

  /// WebKit found none.
  public static let notFound = FindResult(matchCount: 0, activeMatchOrdinal: 0, isFinal: true)

  /// A WebKit without its find delegate: public API says only whether there's a match.
  public static func uncounted(found: Bool) -> FindResult {
    FindResult(matchCount: found ? 1 : 0, activeMatchOrdinal: found ? 1 : 0, isFinal: true, isCounted: false)
  }
}
