import Foundation

/// A page's own `print()` calls, throttled as Chromium throttles them (`ScriptingThrottler`): after one, the next is
/// ignored for 2 s, the first three times, then 4, 8, 16 and at most 32 s, each counted from the last print let
/// through. A page that prints again as its sheet closes can't keep the window under a print sheet. Dew's own print
/// (⌘P, the menu) isn't counted. The count is the page's for its life: a reload or a new document doesn't reset it.
public struct ScriptedPrintThrottle {
  private var count = 0
  private var last: Date?

  public init() {}

  /// Whether a page's `print()` at `now` goes ahead; one that does is counted.
  public mutating func allows(at now: Date) -> Bool {
    if count > 0, let last {
      let wait = count > 3 ? min(2 << (count - 3), 32) : 2
      if now.timeIntervalSince(last) < Double(wait) { return false }
    }
    count += 1
    last = now
    return true
  }
}
