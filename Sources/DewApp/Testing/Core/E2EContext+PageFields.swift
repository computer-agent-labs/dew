#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// A page's text field from E2E: its view, focusing a field in it and typing into it (with a key-window override for a
// foreground run that lost the front). Shared by the typing suites (KeyboardTypingSuites)
// and the account suites (DewAccountTests), in a file of its own so the suites the app runs build without the
// typing suites, which wait for their surface there.
extension E2EContext {
  /// The page's `RenderWidgetHostViewCocoa` inside a browser's view.
  func pageView(in view: NSView) -> NSView? {
    if NSStringFromClass(type(of: view)).contains("RenderWidgetHostViewCocoa") { return view }
    for sub in view.subviews { if let found = pageView(in: sub) { return found } }
    return nil
  }

  /// Focuses a field of a page / popup and makes its view the window's first responder.
  func focusField(_ id: String, in browser: any BrowserHandle, window w: NSWindow) async throws {
    _ = try await js(browser, "(function(){ var el = document.getElementById('\(id)'); el.focus(); return document.activeElement === el; })()")
    if let view = pageView(in: browser.view), w.firstResponder !== view { w.makeFirstResponder(view) }
    await sleep(0.15)
  }

  /// Types `text`: real posted key events when the app is in front; otherwise straight to the window while it reports
  /// itself key. That is no stand-in for the front: a window that never really became key leaves the page's view without
  /// Chromium's focus, so the keys don't reach a page field, and these keys skip Dew's own key monitor. Tests that type
  /// into a page keep `.foreground`.
  func typeKeys(_ text: String, in w: NSWindow) async {
    if NSApp.isActive && w.isKeyWindow {
      await E2EInput.type(text, in: w, interval: 0.03)
      await sleep(0.2)
      return
    }
    log("app not frontmost: keys sent to the window directly (window reports key)")
    E2EKeyWindowOverride.install()
    E2EKeyWindowOverride.forced = w
    defer { E2EKeyWindowOverride.forced = nil }
    for character in text {
      guard let key = E2EInput.Key.character(character) else { continue }
      if let e = E2EInput.keyEvent(.keyDown, key: key, modifiers: [], in: w) { w.sendEvent(e) }
      await sleep(0.03)
      if let e = E2EInput.keyEvent(.keyUp, key: key, modifiers: [], in: w) { w.sendEvent(e) }
      await sleep(0.04)
    }
    await sleep(0.2)
  }
}

/// Test-only: makes one window answer `isKeyWindow == true` while keys are sent to it in background runs (Chromium only
/// re-dispatches unhandled keys of a key window).
@MainActor
enum E2EKeyWindowOverride {
  static weak var forced: NSWindow?
  private static var installed = false

  static func install() {
    guard !installed else { return }
    installed = true
    let selector = #selector(getter: NSWindow.isKeyWindow)
    guard let method = class_getInstanceMethod(NSWindow.self, selector) else { return }
    typealias Getter = @convention(c) (NSWindow, Selector) -> Bool
    let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
    let replacement: @convention(block) (NSWindow) -> Bool = { window in
      MainActor.assumeIsolated { window === forced } || original(window, selector)
    }
    method_setImplementation(method, imp_implementationWithBlock(replacement))
  }
}
