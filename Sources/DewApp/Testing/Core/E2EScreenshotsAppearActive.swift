import AppKit
import ObjectiveC
import SwiftUI

/// `--e2e-screenshots-appear-active` (run-e2e.sh `--screenshots-appear-active`): a screenshot run in background mode draws
/// Dew as it looks in front. In background mode Dew is never the active app, so AppKit and SwiftUI draw the inactive look
/// (grey switches and accents, grey window buttons, the inactive window material, the inactive window's dim), and window
/// captures there didn't match the foreground's. With this switch, Dew's own reads of "am I in front" answer yes for the
/// whole run:
/// - `NSApplication.isActive` is true;
/// - the frontmost of Dew's visible windows that can be key (not a panel) is the key and the main window
///   (`isKeyWindow`, `isMainWindow`, `NSApp.keyWindow`, `NSApp.mainWindow`, and AppKit's private `_isKeyWindow`,
///   `_isKeyWindowIgnoringFocus`, `hasKeyAppearance`, `_isActiveApp`), AppKit's private "draw active" answers
///   (`_hasActiveAppearance`, `_hasActiveAppearanceIgnoringKeyFocus`, `_hasKeyAppearance`, `_hasActiveControls`; a visual
///   effect view's `_shouldUseActiveAppearance`) say yes for Dew's visible windows, and their controls are told to draw
///   active (`_setForceActiveControls:`);
/// - SwiftUI's `controlActiveState` is `.key` under the root and the command modals' layer (`e2eAppearsActive()`);
/// - each window is told its key state changed (`_sendForcedWindowChangedKeyState`), so views drawn before redraw.
/// So everything that asks behaves as in front, not only the look: e.g. the guide player plays (it pauses when Dew isn't
/// active), the inactive window's dim and the floating sidebar's override reveal follow the faked state. It never makes
/// Dew active for macOS: keys still go only where background mode sends them, and the window server's own state is
/// unchanged. Only in an E2E run (`--e2e=`) that passes the switch; off otherwise, so tests that check activity aren't
/// affected. Use it for runs whose captures are for people (shots in a PR or a brief), never for focus tests.
@MainActor
enum E2EScreenshotsAppearActive {
  nonisolated static let switchName = "--e2e-screenshots-appear-active"
  /// The switch is passed in an E2E run.
  nonisolated static let enabled: Bool = {
    let args = ProcessInfo.processInfo.arguments
    return args.contains(switchName) && args.contains { $0.hasPrefix("--e2e=") }
  }()

  private static var installed = false

  /// The window that is key and main in front: the frontmost of Dew's visible windows that can be key, not a panel.
  static var frontWindow: NSWindow? {
    NSApp.orderedWindows.first { $0.isVisible && $0.canBecomeKey && !($0 is NSPanel) }
  }

  static func install() {
    guard enabled, !installed else { return }
    installed = true
    for name in ["isActive", "_isActiveApp"] { forceBool(NSApplication.self, name) { _ in true } }
    for name in ["isKeyWindow", "isMainWindow", "_isKeyWindow", "_isKeyWindowIgnoringFocus", "hasKeyAppearance"] {
      forceBool(NSWindow.self, name) { object in (object as? NSWindow).map { $0 === frontWindow } ?? false }
    }
    for name in ["_hasActiveAppearance", "_hasActiveAppearanceIgnoringKeyFocus", "_hasKeyAppearance", "_hasActiveControls"] {
      forceBool(NSWindow.self, name) { object in (object as? NSWindow).map { $0.isVisible } ?? false }
    }
    forceBool(NSVisualEffectView.self, "_shouldUseActiveAppearance") { _ in true }
    for name in ["keyWindow", "mainWindow"] { forceWindow(NSApplication.self, name) { frontWindow } }
    log("on: Dew's own reads say it is in front (\(switchName))")
  }

  /// Tells Dew's windows their key state changed (after a window came or went, before a capture), so what drew before
  /// redraws with the faked state.
  static func refresh() {
    guard installed else { return }
    let forced = NSSelectorFromString("_sendForcedWindowChangedKeyState")
    if let front = frontWindow {
      NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: front)
      NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: front)
    }
    let forceActiveControls = NSSelectorFromString("_setForceActiveControls:")
    for window in NSApp.windows where window.isVisible {
      // Controls draw active (a switch's accent) even where the window server says the window isn't key.
      if window.responds(to: forceActiveControls) { window.perform(forceActiveControls, with: NSNumber(value: true)) }
      if window.responds(to: forced) { window.perform(forced) }
      window.displayIfNeeded()
    }
  }

  private static func log(_ line: String) { e2eLog.notice("\(line, privacy: .public)") }

  /// `name`'s getter answers `when(object)` or, when that's false, what it answered before.
  private static func forceBool(_ cls: AnyClass, _ name: String, when: @escaping @MainActor (AnyObject) -> Bool) {
    let selector = NSSelectorFromString(name)
    guard let method = class_getInstanceMethod(cls, selector) else { return }
    typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
    let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
    let replacement: @convention(block) (AnyObject) -> Bool = { object in
      MainActor.assumeIsolated { when(object) } || original(object, selector)
    }
    method_setImplementation(method, imp_implementationWithBlock(replacement))
  }

  /// `name`'s getter answers `window()` or, when that's nil, what it answered before.
  private static func forceWindow(_ cls: AnyClass, _ name: String, window: @escaping @MainActor () -> NSWindow?) {
    let selector = NSSelectorFromString(name)
    guard let method = class_getInstanceMethod(cls, selector) else { return }
    typealias Getter = @convention(c) (AnyObject, Selector) -> NSWindow?
    let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
    let replacement: @convention(block) (AnyObject) -> NSWindow? = { object in
      MainActor.assumeIsolated { window() } ?? original(object, selector)
    }
    method_setImplementation(method, imp_implementationWithBlock(replacement))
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
