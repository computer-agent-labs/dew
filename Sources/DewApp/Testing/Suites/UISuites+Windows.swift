import AppKit
import DewCore

// Window helpers the `ui` suites share (kept out of any one suite's file, so a suite the AppKit twin leaves out for now
// doesn't take them with it).
extension UISuites {
  /// Puts the window clear of the screen's edges. A dev copy can come up filling the screen (its frame is restored
  /// from whichever copy ran last), and with the top bar's last button in the screen's top right corner the hover
  /// didn't reach it on the test Mac (2026-11-11), though the same hover did with the window 120 pt in.
  @MainActor static func keepOffScreenEdges(_ w: NSWindow, _ ctx: E2EContext) async {
    guard let visible = w.screen?.visibleFrame else { return }
    let frame = visible.insetBy(dx: 120, dy: 90)
    guard w.frame != frame else { return }
    w.setFrame(frame, display: true)
    await ctx.sleep(0.4)
  }
}
