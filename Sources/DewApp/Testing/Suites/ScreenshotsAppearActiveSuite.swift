
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// `--e2e-screenshots-appear-active` (`E2EScreenshotsAppearActive`): the same captures in front and in background mode,
/// to compare (explicit: `screenshots-appear-active/front*` in a foreground run, `…/background*` in background mode,
/// with and without the switch), and the self-test of what the switch changes.
final class ScreenshotsAppearActiveSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("screenshots-appear-active", explicitOnly: true) { s in
      s.test("front: the main window and Settings (General, Advanced, Tweaks)", requires: [.shellDriver, .foreground]) { ctx in
        try await Self.scenes(ctx, arm: "front")
      }
      s.test("background: the main window and Settings (General, Advanced, Tweaks)", requires: [.shellDriver]) { ctx in
        try await Self.scenes(ctx, arm: E2EScreenshotsAppearActive.enabled ? "background-appear-active" : "background")
      }
    }]
  }

  @MainActor static func scenes(_ ctx: E2EContext, arm: String) async throws {
    let (_, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
    defer { env.modals.dismiss() }
    ctx.log("background mode \(E2EBackground.enabled), appear active \(E2EScreenshotsAppearActive.enabled); active \(NSApp.isActive), key \(w.isKeyWindow)")
    if let content = w.contentView { await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 6, y: 6), in: w) }
    await ctx.sleep(1)
    ctx.capture(w, "\(arm)-main")
    for (name, pane) in [("general", PreferencesCategory.general), ("advanced", .advanced), ("tweaks", .tweaks)] {
      env.modals.present(.accountPreferences(pane))
      await ctx.sleep(1.5)
      ctx.capture(w, "\(arm)-settings-\(name)")
      env.modals.dismiss()
      try await ctx.waitUntil("Settings closed", timeout: 3) { env.modals.modal == nil }
      await ctx.sleep(0.4)
    }
  }
}

/// What a window's views are handed as "in front" (`SelfTestSuites.activeStateProbe(in:)`): `isKey` nil, as no view in
/// the app reads a key state of its own.
@MainActor
struct ActiveStateProbe {
  let isKey: () -> Bool?
  let described: () -> String
  let remove: () -> Void
}

extension SelfTestSuites {
  /// Background mode with and without `--e2e-screenshots-appear-active`: off, Dew reads itself as not in front (as
  /// background mode always did); on, as in front: active, its front window key and main.
  static func addScreenshotsAppearActiveTest(_ s: E2ESuite) {
    s.test("background: --e2e-screenshots-appear-active makes Dew draw as in front (the window made key is the key one), and only with it", requires: [.shellDriver]) { ctx in
      if !E2EBackground.enabled { try ctx.skip("background mode only (in front, Dew is active either way)") }
      let (_, w) = try await ctx.shell()
      let probe = try Self.activeStateProbe(in: ctx.unwrap(w.contentView, "content view"))
      defer { probe.remove() }
      await ctx.sleep(0.3)
      ctx.log("appear active \(E2EScreenshotsAppearActive.enabled): active \(NSApp.isActive) (really \(E2EScreenshotsAppearActive.realIsActive)), key \(w.isKeyWindow), SwiftUI \(probe.described())")
      ctx.expect(!E2EScreenshotsAppearActive.realIsActive, "macOS doesn't have Dew active (background mode)")
      if E2EScreenshotsAppearActive.enabled {
        ctx.expect(NSApp.isActive, "Dew reads itself active")
        ctx.expect(w.isKeyWindow, "its front window is the key one")
        if let isKey = probe.isKey() { ctx.expect(isKey, "SwiftUI's controlActiveState is .key", probe.described()) }
        // A second window made key (as the run does: `makeKeyAndOrderFront`) is the key one; the first isn't any more.
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let windows = try ctx.unwrap(app.services.windows, "windows")
        let before = windows.open.count
        app.openNewWindow()
        try await ctx.waitUntil("a second window opens", timeout: 4) { windows.open.count == before + 1 }
        let second = try ctx.unwrap(windows.open.last(where: { $0 !== app }), "the second window's state")
        let w2 = try ctx.unwrap(second.window, "the second window")
        ctx.onCleanup { if !second.isClosed { w2.close() } }
        w2.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("the second window is the key one", timeout: 3) { w2.isKeyWindow }
        ctx.expect(!w.isKeyWindow, "the first window isn't key while the second is")
        w2.close()
        w.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("the first window is the key one again", timeout: 3) { w.isKeyWindow }
        // A plain window a test makes key (not one of Dew's), as the page row test does.
        let plain = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 200, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        plain.isReleasedWhenClosed = false
        ctx.onCleanup { plain.close() }
        plain.makeKeyAndOrderFront(nil)
        let plainKey = await ctx.poll(timeout: 2) { !w.isKeyWindow }
        ctx.log("plain window made key: front is it \(E2EScreenshotsAppearActive.frontWindow === plain), canBecomeKey \(plain.canBecomeKey), visible \(plain.isVisible), plain key \(plain.isKeyWindow), main key \(w.isKeyWindow)")
        ctx.expect(plainKey && plain.isKeyWindow, "a plain window a test makes key is the key one")
        plain.close()
        w.makeKeyAndOrderFront(nil)
      } else {
        ctx.expect(!NSApp.isActive && !w.isKeyWindow, "without the switch: not active, its window not key")
        if let isKey = probe.isKey() { ctx.expect(!isKey, "without the switch: SwiftUI's controlActiveState isn't .key", probe.described()) }
      }
    }
  }
}

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// No view in the app reads a key state of its own: they read AppKit's answers (NSApp.isActive, the window's key state),
// which the self-test checks as it is.

extension SelfTestSuites {
  /// Nothing to probe: `isKey` nil, so the self-test's key-state lines are left out.
  @MainActor static func activeStateProbe(in content: NSView) -> ActiveStateProbe {
    ActiveStateProbe(isKey: { nil }, described: { "none in the app" }, remove: {})
  }
}
