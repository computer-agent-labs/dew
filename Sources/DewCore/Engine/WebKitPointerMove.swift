import AppKit

/// The event a DevTools pointer move becomes on a WebKit page (the app's `WebKitDevTools`). AppKit has no "moved" with a
/// button down: a held button's moves are dragged events, and only those move a page's own drag (a board, a slider, a
/// selection).
public enum WebKitPointerMove {
  /// `buttons` as DevTools gives them: 1 the left, 2 the right, 4 the middle, 8 and 16 the side ones. The left wins, as
  /// the press a drag begins with.
  public static func eventType(buttons: Int) -> NSEvent.EventType {
    if buttons & 1 != 0 { return .leftMouseDragged }
    if buttons & 2 != 0 { return .rightMouseDragged }
    return buttons & (4 | 8 | 16) != 0 ? .otherMouseDragged : .mouseMoved
  }
}
