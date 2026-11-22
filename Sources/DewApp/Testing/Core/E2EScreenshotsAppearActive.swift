import AppKit
import ObjectiveC
import SwiftUI

/// `--e2e-screenshots-appear-active` (run-e2e.sh `--screenshots-appear-active`): a screenshot run in background mode draws
/// Dew as it looks in front. In background mode Dew is never the active app, so AppKit and SwiftUI draw the inactive look
/// (grey switches and accents, grey window buttons, the inactive window material, the inactive window's dim), and window
/// captures there didn't match the foreground's. With this switch, for the whole run:
/// - AppKit's "draw active" answers say yes for Dew's visible windows (`_hasActiveAppearance`,
///   `_hasActiveAppearanceIgnoringKeyFocus`; a visual effect view's `_shouldUseActiveAppearance`), and the key window's
///   own look only for the window that would be key (`_hasKeyAppearance`, `_hasActiveControls`, and its controls told
///   to draw active, `_setForceActiveControls:`: the switches' accent), as in front;
/// - `NSApplication.isActive` is true (Dew's own inactive dim, SwiftUI's state);
/// - the window that would be key in front answers `isKeyWindow`: the one the run last made key (`makeKey`,
///   `makeKeyAndOrderFront:`), else the frontmost of Dew's visible windows that can be key;
/// - SwiftUI's `controlActiveState` is `.key` under the root and the command modals' layer (`e2eAppearsActive()`);
/// - before each test and each capture, windows are told their key state changed (`_sendForcedWindowChangedKeyState`)
///   and drawn, so what drew before redraws. No notifications are posted: Dew's own observers of key and main changes
///   never hear of it.
/// Everything that reads `isActive` or `isKeyWindow` behaves as in front, not only the look (see the PR's list: the
/// guide player plays, web pages see focus). macOS's routing is unchanged (another app stays in front); inside Dew, keys
/// may follow the faked key window. Only in an E2E run (`--e2e=`) that passes the switch; nothing is replaced otherwise,
/// so tests that check activity aren't affected. For runs whose captures are for people, never for focus tests.
@MainActor
enum E2EScreenshotsAppearActive {
  nonisolated static let switchName = "--e2e-screenshots-appear-active"
  /// The switch is passed in an E2E run.
  nonisolated static let enabled: Bool = {
    let args = ProcessInfo.processInfo.arguments
    return args.contains(switchName) && args.contains { $0.hasPrefix("--e2e=") }
  }()

  private static var installed = false
  /// The window the run last made key (only while `installed`).
  private static weak var madeKey: NSWindow?
  /// The frontmost suitable window, as of the last refresh (the fallback when none was made key).
  private static weak var frontAtRefresh: NSWindow?
  /// `NSApplication.isActive` as it was before it was replaced.
  private static var originalIsActive: (@convention(c) (AnyObject, Selector) -> Bool)?

  /// Whether macOS really has Dew as the active app (background mode's own checks: the hand-back, the active-time
  /// count), whatever this switch makes Dew's own reads say.
  static var realIsActive: Bool {
    guard let originalIsActive else { return NSApp.isActive }
    return originalIsActive(NSApp, #selector(getter: NSApplication.isActive))
  }

  /// The window that would be key in front.
  static var frontWindow: NSWindow? {
    // Until it closes, or is hidden after it showed (⌥⌘N's panel is ordered out and kept); not shown yet, it still is
    // (background mode orders a new window out and in again as it moves it to the test desktop).
    if let madeKey {
      if madeKey.isVisible { shownSinceMadeKey = true; return madeKey }
      if !shownSinceMadeKey { return madeKey }
    }
    return frontAtRefresh
  }
  /// The window made key has been visible since it was made key.
  private static var shownSinceMadeKey = false

  private static func suitableFront() -> NSWindow? {
    NSApp.orderedWindows.first { $0.isVisible && $0.canBecomeKey && !($0 is NSPanel) }
  }

  static func install() {
    guard enabled, !installed else { return }
    installed = true
    frontAtRefresh = suitableFront()
    for name in ["_hasActiveAppearance", "_hasActiveAppearanceIgnoringKeyFocus"] {
      forceBool(NSWindow.self, name) { object in (object as? NSWindow)?.isVisible == true }
    }
    // The key window's own look (its controls' accent) only on the window that would be key, as in front.
    for name in ["_hasKeyAppearance", "_hasActiveControls"] {
      forceBool(NSWindow.self, name) { object in (object as? NSWindow).map { $0 === frontWindow } ?? false }
    }
    forceBool(NSVisualEffectView.self, "_shouldUseActiveAppearance") { _ in true }
    originalIsActive = forceBool(NSApplication.self, "isActive") { _ in true }
    // Only the window in front is key: with `isActive` true, AppKit's own make-key call really makes a window key
    // inside Dew, and a window made key while background mode still moves it to the test desktop doesn't take that
    // over, so AppKit's answer alone had two key windows.
    forceBool(NSWindow.self, "isKeyWindow", exclusive: true) { object in (object as? NSWindow).map { $0 === frontWindow } ?? false }
    // The window the run makes key is the one in front (a mini-window, a second window).
    noteMadeKey()
    // The window made key closes (or is miniaturized): the frontmost suitable one is again the one in front. Not on an
    // order-out: background mode orders a new window out and in again as it moves it to the test desktop.
    for name in [NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
        let window = note.object as? NSWindow
        MainActor.assumeIsolated { if window === madeKey { madeKey = nil; frontAtRefresh = suitableFront() } }
      }
    }
    e2eLog.notice("\(switchName, privacy: .public): Dew draws as in front")
  }

  /// Tells Dew's windows their key state changed and draws them (before a test, before a capture), so what drew before
  /// redraws with the faked state.
  static func refresh() {
    guard installed else { return }
    frontAtRefresh = suitableFront()
    let forceActiveControls = NSSelectorFromString("_setForceActiveControls:")
    let forced = NSSelectorFromString("_sendForcedWindowChangedKeyState")
    let front = frontWindow
    for window in NSApp.windows where window.isVisible {
      // Only the window that would be key draws its controls active; another one made key before goes back.
      if window.responds(to: forceActiveControls) { window.perform(forceActiveControls, with: NSNumber(value: window === front)) }
      if window.responds(to: forced) { window.perform(forced) }
      window.displayIfNeeded()
    }
  }

  /// A method `cls` itself defines (not one it inherits: replacing that would change its superclass).
  private static func ownMethod(_ cls: AnyClass, _ selector: Selector) -> Method? {
    var count: UInt32 = 0
    guard let list = class_copyMethodList(cls, &count) else { return nil }
    defer { free(list) }
    return (0..<Int(count)).map { list[$0] }.first { method_getName($0) == selector }
  }

  /// `name`'s getter on `cls` answers `when(object)` or, when that's false (or off the main thread), what it answered
  /// before; `exclusive`: `when(object)` alone on the main thread. Returns the original.
  @discardableResult
  private static func forceBool(_ cls: AnyClass, _ name: String, exclusive: Bool = false,
                                when: @escaping @MainActor (AnyObject) -> Bool) -> (@convention(c) (AnyObject, Selector) -> Bool)? {
    let selector = NSSelectorFromString(name)
    guard let method = ownMethod(cls, selector) else { return nil }
    typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
    let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
    let replacement: @convention(block) (AnyObject) -> Bool = { object in
      guard Thread.isMainThread else { return original(object, selector) }
      let forced = MainActor.assumeIsolated { when(object) }
      return exclusive ? forced : forced || original(object, selector)
    }
    method_setImplementation(method, imp_implementationWithBlock(replacement))
    return original
  }

  /// `makeKeyWindow` and `makeKeyAndOrderFront:` note their window as the one made key, then do what they did.
  private static func noteMadeKey() {
    func note(_ window: NSWindow) {
      if Thread.isMainThread, window.canBecomeKey { MainActor.assumeIsolated { madeKey = window; shownSinceMadeKey = false } }
    }
    let makeKey = #selector(NSWindow.makeKey)
    if let method = ownMethod(NSWindow.self, makeKey) {
      typealias Call = @convention(c) (NSWindow, Selector) -> Void
      let original = unsafeBitCast(method_getImplementation(method), to: Call.self)
      let replacement: @convention(block) (NSWindow) -> Void = { window in note(window); original(window, makeKey) }
      method_setImplementation(method, imp_implementationWithBlock(replacement))
    }
    let makeKeyAndFront = #selector(NSWindow.makeKeyAndOrderFront(_:))
    if let method = ownMethod(NSWindow.self, makeKeyAndFront) {
      typealias Call = @convention(c) (NSWindow, Selector, Any?) -> Void
      let original = unsafeBitCast(method_getImplementation(method), to: Call.self)
      let replacement: @convention(block) (NSWindow, Any?) -> Void = { window, sender in note(window); original(window, makeKeyAndFront, sender) }
      method_setImplementation(method, imp_implementationWithBlock(replacement))
    }
  }
}

/// SwiftUI's `controlActiveState` as in front while `E2EScreenshotsAppearActive` is on; otherwise nothing.
private struct E2EAppearsActiveModifier: ViewModifier {
  func body(content: Content) -> some View {
    if E2EScreenshotsAppearActive.enabled {
      content.environment(\.controlActiveState, .key)
    } else {
      content
    }
  }
}

extension View {
  /// `controlActiveState` is `.key` in a screenshot run that asks Dew to look as in front (`E2EScreenshotsAppearActive`).
  func e2eAppearsActive() -> some View { modifier(E2EAppearsActiveModifier()) }
}
