import Foundation

/// When to check again after a background update check failed (the Mac fell asleep mid-download, the network
/// dropped): 5 minutes, then twice as long each time, never longer than Sparkle's own hourly check.
public struct UpdateRetry: Sendable {
  public private(set) var failures = 0

  public init() {}

  /// Records a failure; returns the wait before the next try.
  public mutating func failed() -> Duration {
    failures += 1
    return .seconds(min(5 * 60 * (1 << min(failures - 1, 4)), 60 * 60))
  }

  public mutating func succeeded() { failures = 0 }
}
