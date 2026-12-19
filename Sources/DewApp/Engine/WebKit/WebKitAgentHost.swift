import AppKit
import DewCore

/// The window a WebKit page that isn't showing is lent to while an agent drives it (`WebKitBrowserHandle.drive`): WebKit
/// runs a page as shown only in a window on a screen the person is looking at, and stops a hidden one's timers and
/// animation frames, so clicks, keys and screenshots on a background tab, a covered window's page or a hidden Dew would
/// wait on a page that doesn't run. Nobody sees this window and nothing else notices it:
/// - transparent, click-through, with no shadow, and above every window, where macOS always counts it as shown (below
///   them, it reads as covered once every pixel of it is under opaque windows, and a full-screen app's desktop has no
///   desktop picture to be below), with nothing to see and nothing to click: another app's window under it still reads
///   as uncovered and runs at its frame rate, a full-screen app's frames come as often, and screenshots, screen
///   recordings, Mission Control, App Exposé and the app switcher look as they do without it;
/// - on every desktop, and up while Dew is hidden (none is lent where Dew keeps its windows on a desktop of their own:
///   `WebKitDrivePlace`);
/// - never key or main (`NSApp.keyWindow`, the person's window, their keyboard and the menu bar stay as they are, and Dew
///   isn't brought forward), out of the Window menu, ⌘` and Mission Control, and not in accessibility: the window answers
///   as no element and with no children (with only the first, AppKit lists the web view as a window).
/// Its page doesn't have the focus (`document.hasFocus()` is false, as for a page behind another window): WebKit takes a
/// page's focus from its window being key, and a window that only says it's key also makes WebKit turn on macOS's secure
/// keyboard input, for every app, whenever a password field has the focus, and leave it on once the page goes back.
/// Fields still take the focus, and keys and text, as in a window that isn't in front.
/// WebKit's own pop-ups for the page (a form's "fill out this field" bubble, the date and time picker, a field's
/// suggestions, the color picker) come as child windows of this one, opaque and clickable at its level: above every
/// window, they'd show over the person's apps. Each is ordered out as it comes (`addChildWindow`): the agent sees the
/// field's state in the page, not in the pop-up, as a background run's page would.
/// One per lent page, at that page's size, so the page lays out as it did, and gone when the page goes back.
@MainActor
final class WebKitAgentHost: NSWindow {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
  override func isAccessibilityElement() -> Bool { false }
  override func isAccessibilityFocused() -> Bool { false }
  override func accessibilityChildren() -> [Any]? { [] }

  /// The screen the person is using: the page's window's, else the one with the key window, else the first.
  static func screen(for window: NSWindow?) -> NSScreen? {
    window?.screen ?? NSApp.keyWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
  }

  init(size: NSSize, on screen: NSScreen?) {
    let origin = screen?.frame.origin ?? .zero
    super.init(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    alphaValue = 0
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    ignoresMouseEvents = true
    canHide = false
    animationBehavior = .none
    isExcludedFromWindowsMenu = true
    level = .statusBar
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
    contentView = NSView(frame: NSRect(origin: .zero, size: size))
  }

  /// A pop-up of WebKit's for the page: transparent and click-through, and ordered out (which also takes it off this
  /// window's children, so it doesn't come back when this one is ordered front).
  override func addChildWindow(_ child: NSWindow, ordered place: NSWindow.OrderingMode) {
    super.addChildWindow(child, ordered: place)
    child.alphaValue = 0
    child.ignoresMouseEvents = true
    child.orderOut(nil)
  }
}
