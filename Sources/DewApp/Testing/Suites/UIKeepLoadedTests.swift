#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// "Keep loaded" (`BrowserActions.setKeepLoaded`): its warning as the person sees it, the two buttons sharing one row at
/// one width with Keep loaded on the right (design rule K3), in light and in dark. What its buttons do is the unit tests'
/// (`BrowserActionsTests.testKeepLoadedAsksFirst`).
extension UISuites {
  func addKeepLoadedTests(_ s: E2ESuite) {
    s.test("keep loaded: its warning's two buttons share one row at one width, Keep loaded on the right, in light and dark",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Keep", tree: [("a", [])])
      let page = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap(app.findTab), "page a")
      ctx.onCleanup {
        page.keepLoaded = false
        app.cards.topList.dismiss()
      }
      let keep = "promptModal.button.\(BrowserActions.KeepLoadedCopy.confirm)"
      let cancel = "promptModal.button.\(BrowserActions.KeepLoadedCopy.cancel)"
      app.actions.setKeepLoaded(true, for: page)
      try await ctx.waitUntil("the warning", timeout: 3) {
        E2EViewFrames.frame(keep, in: w) != nil && E2EViewFrames.frame(cancel, in: w) != nil
      }
      await ctx.sleep(0.5)
      let k = try ctx.unwrap(E2EViewFrames.frame(keep, in: w), keep)
      let c = try ctx.unwrap(E2EViewFrames.frame(cancel, in: w), cancel)
      ctx.log("Keep loaded \(k), Cancel \(c)")
      ctx.expect(abs(k.width - c.width) < 0.5, "one width", "\(k.width) and \(c.width)")
      ctx.expect(abs(k.midY - c.midY) < 0.5, "one row", "\(k.midY) and \(c.midY)")
      ctx.expect(k.minX > c.maxX, "Keep loaded on the right")
      ctx.expect(!page.keepLoaded, "nothing until the person answers")
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "keep-loaded-warning", always: true)
    }
  }
}
