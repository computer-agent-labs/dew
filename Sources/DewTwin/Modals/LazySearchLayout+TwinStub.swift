import AppKit
import DewCore

/// What CommandTrackSuites' `lazySearchLayoutTests` reads (`LazySearchView`'s switch and height helpers, and
/// `CommandModalHostingView`'s layout counters), declared until the twin's own Lazy Search port brings them.
/// The height helpers are the twin card's own; the counters aren't counted yet.
enum LazySearchView {
  static let layoutEveryKey = ProcessInfo.processInfo.environment["DEW_LAZY_SEARCH_LAYOUT_EVERY_KEY"] == "1"

  static func showsHeaders(_ filter: LazySearchFilter?) -> Bool { TwinLazySearch.showsHeaders(filter) }

  static func snappedMaxHeight(_ sections: [LazySearchSection], headers: Bool) -> (height: CGFloat, capped: Bool) {
    TwinLazySearch.snappedMaxHeight(sections, headers: headers)
  }

  /// Nil: the list is measured.
  static func rowsHeight(_ sections: [LazySearchSection], headers: Bool) -> CGFloat? { nil }
}

@MainActor enum CommandModalHostingView {
  static var layouts = 0
  static var layoutMs = 0.0
}
