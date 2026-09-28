import AppKit
import DewCore

/// Found: leaving focus mode flickered the right side, shrank the page and resized it back. The page's container
/// animated (sidebar docking back, top bar docking) every display frame, while the page inside was framed once for the
/// final layout. Sampled every run-loop turn: the page must cover its container throughout.
extension UISuites {
  func addFocusModeResizeTests(_ s: E2ESuite) {
    s.test("focus mode: leaving it, the page follows its card on every frame (no blank strip)",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Focus", tree: [("t", [])], urls: [try ctx.fixture("/theme/none.html")])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")
      let sidebarWasShown = app.layout.showLeftPanel
      app.setFocusMode(true)
      await ctx.sleep(1.2)
      let container = try ctx.unwrap(browser.view.superview, "page container")

      final class Gaps { var worst: CGFloat = 0; var samples = 0 }
      let gaps = Gaps()
      let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
        MainActor.assumeIsolated {
          // A blank strip = container area right of / below the page (the page may extend past the top / left).
          let right = container.bounds.width - browser.view.frame.maxX
          let bottom = container.bounds.height - browser.view.frame.maxY
          gaps.worst = max(gaps.worst, right, bottom)
          gaps.samples += 1
        }
      }
      CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
      app.setFocusMode(false)
      await ctx.sleep(1.5)
      CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
      ctx.log(String(format: "%d samples, largest blank strip %.1f pt (sidebar shown before: %@)", gaps.samples, gaps.worst, sidebarWasShown ? "yes" : "no"))
      ctx.expect(gaps.samples > 10, "sampled through the animation", "\(gaps.samples)")
      ctx.expect(gaps.worst <= 0.5, "the page covers its card on every frame while leaving focus mode", String(format: "%.1f pt", gaps.worst))
    }
  }
}
