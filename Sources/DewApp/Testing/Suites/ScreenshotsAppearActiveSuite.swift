import AppKit
import DewCore
import SwiftUI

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

/// What SwiftUI hands a view as its `controlActiveState`.
private final class ActiveStateBox { var state: ControlActiveState? }
private struct ActiveStateReader: View {
  let box: ActiveStateBox
  @Environment(\.controlActiveState) private var state
  var body: some View {
    box.state = state
    return Color.clear.frame(width: 4, height: 4)
  }
}

extension SelfTestSuites {
  /// Background mode with and without `--e2e-screenshots-appear-active`: off, Dew reads itself as not in front (as
  /// background mode always did); on, as in front: active, its front window key and main.
  static func addScreenshotsAppearActiveTest(_ s: E2ESuite) {
    s.test("background: --e2e-screenshots-appear-active makes Dew's own reads say it's in front, and only with it", requires: [.shellDriver]) { ctx in
      if !E2EBackground.enabled { try ctx.skip("background mode only (in front, Dew is active either way)") }
      let (_, w) = try await ctx.shell()
      let box = ActiveStateBox()
      let host = NSHostingView(rootView: ActiveStateReader(box: box).e2eAppearsActive())
      host.frame = NSRect(x: 0, y: 0, width: 4, height: 4)
      try ctx.unwrap(w.contentView, "content view").addSubview(host)
      defer { host.removeFromSuperview() }
      host.layoutSubtreeIfNeeded()
      await ctx.sleep(0.3)
      let front = E2EScreenshotsAppearActive.frontWindow
      ctx.log("appear active \(E2EScreenshotsAppearActive.enabled): active \(NSApp.isActive), front window is the test's \(front === w), key \(w.isKeyWindow), main \(w.isMainWindow), SwiftUI \(String(describing: box.state))")
      if E2EScreenshotsAppearActive.enabled {
        ctx.expect(NSApp.isActive, "Dew reads itself active")
        ctx.expect(front === w && w.isKeyWindow && w.isMainWindow && NSApp.keyWindow === w, "its front window is key and main")
        ctx.expect(box.state == .key, "SwiftUI's controlActiveState is .key", String(describing: box.state))
        ctx.expect(NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                   "macOS still has another app in front (only Dew's own reads changed)")
      } else {
        ctx.expect(!NSApp.isActive && !w.isKeyWindow, "without the switch: not active, its window not key")
        ctx.expect(box.state != .key, "without the switch: SwiftUI's controlActiveState isn't .key", String(describing: box.state))
      }
    }
  }
}
