#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// A page draws when its window comes on screen: a window that comes up covered, a mini-window opened while another app
/// is in front, a page's Document Picture-in-Picture panel, and a window back from minimized or hidden. Whichever tells
/// it first, its view landing in the window as the window lays out, a key or occlusion change, or the window's own word
/// (`HostWindowShown`); nothing looks for the window meanwhile.
extension UISuites {
  func addWindowShownTests(_ s: E2ESuite) {
    // Before, each page looked for its window every 4-16 ms until the window showed, and while the window stayed
    // minimized or Dew hidden it never stopped. Here: a second window opened behind the first (covered, never key), a
    // mini-window opened while another app is in front, and a window minimized, then Dew hidden, each shown again; each
    // page draws. While the window is out of sight the app wakes far less than the look did (~60 times a second for
    // each page, on top of the rest).
    s.test("windows: a page shows in a window that comes up covered or while Dew is in the background, and again after the window is minimized or Dew hidden",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((d as? E2EShellAdapter)?.app, "app")
      let windows = try ctx.unwrap(app.services.windows, "windows")
      let url = try ctx.fixture("/tab", ["n": "hidden-window"])
      let t = try await ctx.workspace(d, "Hidden window", tree: [("page", [])], urls: [url])
      let id = try ctx.unwrap(t["page"], "page")
      let mainTab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
      // Selected in code: nothing here is about the click, and a row's frame can be missing while another app is in front.
      app.actions.goToTab(mainTab)
      _ = try await ctx.readyBrowser(d, w, id)
      ctx.onCleanup {
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        if w.isMiniaturized { w.deminiaturize(nil) }
      }
      @MainActor func drawing(_ tab: BrowserTab) -> Bool {
        guard let b = app.runtime.browser(for: tab) else { return false }
        return DewEngineBootstrap.diagnostics(b)["ghostVisible"] as? Bool == true
      }
      @MainActor func wakeups() -> UInt64 {
        var info = rusage_info_v4()
        let read = withUnsafeMutablePointer(to: &info) { ptr in
          ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        // Interrupt wakeups alone: package idle wakeups (Intel) are those of them that woke the whole package, so adding
        // them would count those twice.
        return read == 0 ? info.ri_interrupt_wkups : 0
      }

      // A second window behind the first and inside it, so wholly covered (at the same frame, the first's rounded corners
      // leave it on screen, and AppKit says so), and never key: its page draws all the same.
      let behind = app.actions.createWorkspace(title: "E2E Behind \(Int.random(in: 100...999))", icon: "", goTo: false)
      let page = try ctx.unwrap(app.actions.createTab(in: behind, url: try ctx.fixture("/tab", ["n": "behind"]), switchToTab: true,
                                                      placement: .end), "page behind")
      ctx.onCleanup { app.deleteWorkspace(behind.id, undoable: false) }
      let second = windows.openWindow(showing: behind, frame: w.frame.insetBy(dx: 80, dy: 80), makeKey: false)
      let w2 = try ctx.unwrap(second.window, "the second window")
      ctx.env.registerOwnWindow(w2)
      ctx.onCleanup { w2.close() }
      try await ctx.waitUntil("the second window is behind the first", timeout: 5) {
        guard let front = NSApp.orderedWindows.firstIndex(of: w), let back = NSApp.orderedWindows.firstIndex(of: w2) else { return false }
        return w2.isVisible && !w2.isKeyWindow && front < back
      }
      // Occlusion comes in after the order-in: logged once it reads covered, or after a second (a front window with
      // see-through glass may never cover it).
      _ = await ctx.poll(timeout: 1) { !w2.occlusionState.contains(.visible) }
      ctx.log("the second window's occlusion: \(w2.occlusionState.contains(.visible) ? "on screen" : "covered")")
      try await ctx.waitUntil("its page draws, covered", timeout: 10) { drawing(page) }
      w2.close()

      // A mini-window opened while another app is in front.
      let finder = try ctx.unwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first, "Finder")
      let wasActive = NSApp.isActive
      finder.activate()
      try await ctx.waitUntil("another app is in front", timeout: 5) { !NSApp.isActive }
      let miniTab = try ctx.unwrap(app.actions.createTab(in: try ctx.unwrap(app.currentWorkspace, "workspace"),
                                                         url: try ctx.fixture("/tab", ["n": "mini-behind"]), switchToTab: false,
                                                         placement: .end), "mini-window page")
      ctx.onCleanup {
        app.services.miniWindows.close(tabID: miniTab.id)
        app.actions.removeTab(miniTab, userInitiated: false, canUndo: false)
      }
      await d.e2eOpenMiniWindow(tabID: miniTab.id.uuidString)
      try await ctx.waitUntil("the mini-window is open", timeout: 5) { d.e2eMiniWindow(tabID: miniTab.id.uuidString)?.isVisible == true }
      try await ctx.waitUntil("its page draws, Dew not in front", timeout: 10) { drawing(miniTab) }
      app.services.miniWindows.close(tabID: miniTab.id)
      if wasActive { AppActivation.activate(ignoringOtherApps: true) }
      try await ctx.waitUntil("Dew is in front again", timeout: 5) { !wasActive || NSApp.isActive }

      // Minimized, then hidden: nothing looks for the window meanwhile (the process's wakeups for the record), and the
      // page draws again when it's back.
      app.actions.goToTab(mainTab)
      _ = try await ctx.readyBrowser(d, w, id)
      @MainActor func quiet(_ name: String) async {
        await ctx.sleep(4)
        let w0 = wakeups()
        await ctx.sleep(3)
        let rate = Double(wakeups() - w0) / 3
        ctx.metric("hidden_window.\(name).wakeups_per_s", rate, unit: "count")
        // About 45 to 60 a second for the whole app in a test launch now, against 90 to 110 with the look (about 60 a
        // second for each page): a line between them.
        ctx.expect(rate < 75, "\(name): the app doesn't keep waking to look for its window", String(format: "%.0f a second", rate))
      }
      w.miniaturize(nil)
      try await ctx.waitUntil("the window is minimized", timeout: 5) { w.isMiniaturized }
      await quiet("minimized")
      w.deminiaturize(nil)
      try await ctx.waitUntil("the window is back", timeout: 5) { !w.isMiniaturized && w.isVisible }
      try await ctx.waitUntil("its page draws again", timeout: 10) { drawing(mainTab) }
      NSApp.hide(nil)
      try await ctx.waitUntil("Dew is hidden", timeout: 5) { NSApp.isHidden }
      await quiet("hidden")
      NSApp.unhideWithoutActivation()
      try await ctx.waitUntil("Dew shows again", timeout: 5) { !NSApp.isHidden && w.isVisible }
      try await ctx.waitUntil("its page draws again, unhidden", timeout: 10) { drawing(mainTab) }
      if wasActive { AppActivation.activate(ignoringOtherApps: true) }
    }

    // A page's Document Picture-in-Picture window is a panel that doesn't take the keyboard: no key or main change, and
    // maybe no occlusion change, tells its page it's on screen, so the panel says so (`HostWindowShown`). Its page draws:
    // animation frames run in it.
    s.test("windows: a page's Document Picture-in-Picture window draws its page",
           timeout: 60, requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let url = try ctx.fixture("/media/docpip.html")
      let t = try await ctx.workspace(d, "Document PiP", tree: [("page", [])], urls: [url])
      let id = try ctx.unwrap(t["page"], "page")
      try await ctx.clickRow(d, w, id)
      let b = try await ctx.readyBrowser(d, w, id)
      try await ctx.waitForJS(b, "'documentPictureInPicture' in window", timeout: 5)
      await E2EInput.click(at: try await ctx.windowPoint(for: "#open", handle: b), in: w)
      try await ctx.waitForJS(b, "window.__result.open === true || !!window.__result.openError", timeout: 10)
      ctx.onCleanup { _ = try? await b.evaluateJavaScript("documentPictureInPicture.window && documentPictureInPicture.window.close()") }
      _ = try await b.evaluateJavaScript("window.__pipFrames = 0; (function frame() { window.__pipFrames++; " +
                                         "documentPictureInPicture.window && documentPictureInPicture.window.requestAnimationFrame(frame); })(); 1")
      try await ctx.waitForJS(b, "window.__pipFrames > 10", timeout: 5)
    }
  }
}
