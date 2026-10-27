import AppKit
import DewCore

/// ⌃⌘F pressed again while the window was still leaving full screen left it windowed
/// with the app believing it was in full screen (`AppState.isFullScreen`): no stoplights of its own, the system's shown
/// instead, a solid frame, and the next launch opening in full screen. macOS announces the new entry
/// (`windowWillEnterFullScreen`) and then gives it up (`windowDidFailToEnterFullScreen`), which nothing handled.
extension UISuites {
  func addWindowFullScreenTests(_ s: E2ESuite) {
    s.test("window full screen: ⌃⌘F again while it leaves full screen, the app's full-screen state follows the window",
           requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      @MainActor final class Transitions { var inFlight = 0 }
      let transitions = Transitions()
      let center = NotificationCenter.default
      var tokens: [NSObjectProtocol] = []
      for (name, delta) in [(NSWindow.willEnterFullScreenNotification, 1), (NSWindow.didEnterFullScreenNotification, -1),
                            (NSWindow.willExitFullScreenNotification, 1), (NSWindow.didExitFullScreenNotification, -1)] {
        tokens.append(center.addObserver(forName: name, object: w, queue: .main) { _ in
          MainActor.assumeIsolated { transitions.inFlight = max(0, transitions.inFlight + delta) }
        })
      }
      ctx.onCleanup {
        tokens.forEach(center.removeObserver)
        if w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
      }
      /// No transition left (a failed one announces no end: at most 6 s), then a moment for the app to follow.
      @MainActor func settle() async {
        _ = await ctx.poll(timeout: 6) { transitions.inFlight == 0 }
        transitions.inFlight = 0
        await ctx.sleep(1.5)
      }
      if w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil); await settle() }
      var mismatches: [String] = []
      for round in 1...5 {
        await E2EInput.press("f", modifiers: [.control, .command], in: w)
        try await ctx.waitUntil("round \(round): in full screen", timeout: 6) { w.styleMask.contains(.fullScreen) && transitions.inFlight == 0 }
        await ctx.sleep(0.6)
        // Out, and again 250 ms into the animation.
        await E2EInput.press("f", modifiers: [.control, .command], in: w)
        await ctx.sleep(0.25)
        await E2EInput.press("f", modifiers: [.control, .command], in: w)
        await settle()
        let fs = w.styleMask.contains(.fullScreen)
        let systemStoplights = w.standardWindowButton(.closeButton).map { !$0.isHidden } ?? false
        ctx.log("round \(round): window full screen \(fs), app \(app.isFullScreen), system stoplights shown \(systemStoplights)")
        if app.isFullScreen != fs || systemStoplights != fs {
          mismatches.append("round \(round): window \(fs), app \(app.isFullScreen), system stoplights \(systemStoplights)")
        }
        if fs { await E2EInput.press("f", modifiers: [.control, .command], in: w); await settle() }
      }
      ctx.expect(mismatches.isEmpty, "the app's full-screen state and the stoplights match the window after each round",
                 mismatches.joined(separator: "; "))
    }
  }
}
