import Foundation

/// When a WebKit page's Chromium stand-in may load its placeholder (patch 0077): only once Chromium has marked it a
/// stand-in. The mark reaches each of its frames before any document the stand-in commits after it, and a marked frame
/// runs no extension code (content scripts, `executeScript`): those go to the WebKit page. A placeholder loaded before
/// the mark could commit first and run every matching content script in the stand-in, where a script that touches the
/// page's storage would end the stand-ins' shared process.
///
/// So the placeholder a page asks for waits until the mark succeeds (the latest one asked for), and none ever loads once
/// it failed.
public struct StandInPlaceholderGate<Placeholder> {
  public enum Mark: Equatable { case pending, marked, failed }

  public private(set) var mark = Mark.pending
  /// The placeholder asked for while the mark was pending: loaded once it succeeds.
  public private(set) var pending: Placeholder?

  public init() {}

  /// Whether the stand-in is marked (calls to it can run).
  public var marked: Bool { mark == .marked }

  /// The page asks for `placeholder`: returned when it may load now, else kept (pending) or dropped (failed).
  public mutating func request(_ placeholder: Placeholder) -> Placeholder? {
    switch mark {
    case .marked: return placeholder
    case .pending: pending = placeholder; return nil
    case .failed: return nil
    }
  }

  /// How the mark went: on success, the placeholder that waited for it, to load now; on failure, nothing, now or later.
  public mutating func markEnded(succeeded: Bool) -> Placeholder? {
    guard mark == .pending else { return nil }
    mark = succeeded ? .marked : .failed
    defer { pending = nil }
    return succeeded ? pending : nil
  }
}
