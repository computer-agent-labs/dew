import AppKit
import DewCore
import WebKit

/// A shown page's web view (today's `LockedWebView`): it takes a click in a window that isn't in front, as the
/// chat's own controls do, and passes the scroll wheel on to the chat while the whole page shows.
final class TwinLockedWebView: WKWebView {
  /// The page is taller than the view: the wheel scrolls it. Otherwise the chat scrolls past it.
  var scrollsInside = false

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  // Pointer action: none — passes scrolls through a locked view
  override func scrollWheel(with event: NSEvent) {
    if scrollsInside { super.scrollWheel(with: event) } else { nextResponder?.scrollWheel(with: event) }
  }
}
