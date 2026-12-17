import Foundation

/// Whether a WebKit page's Chromium stand-in comes back after its renderer ends (a crash, or its process ended): the
/// same stand-in loads its placeholder again, so extensions see the tab reloaded under the same id. Up to `limit` times
/// in `window`; an end past that leaves it down (a crash loop doesn't spin) until its page's next document.
public struct StandInRevival {
  public let limit: Int
  public let window: TimeInterval
  /// When its renderer ended, within the last `window`.
  public private(set) var ends: [Date] = []

  public init(limit: Int = 3, window: TimeInterval = 60) {
    self.limit = limit
    self.window = window
  }

  /// Its renderer ended at `now`: true to bring it back, false to leave it down.
  public mutating func rendererEnded(at now: Date) -> Bool {
    ends = ends.filter { now.timeIntervalSince($0) < window }
    ends.append(now)
    return ends.count <= limit
  }
}
