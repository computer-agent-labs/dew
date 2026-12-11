#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// What a Space switch or a window left off the Space looks like while the browser window is in macOS full screen.
@MainActor private final class SpaceWatch {
  var switches = 0
  var offSpace: [String] = []
  var mainOffSpace = 0
  var samples = 0
}

/// An extension's popup and the windows it opens, with the browser window in macOS full screen (a Space of its own):
/// they show on that Space, in the window, and macOS never switches to another Space for them.
extension UISuites {
  func addExtensionFullScreenTests(_ s: E2ESuite) {
    s.test("extensions full screen: a toolbar popup and the window it opens show on the full-screen window's Space, with no Space switch",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let extensions = try ctx.unwrap(app.extensions, "extensions")
      let probe = try await ctx.probeExtension()
      try await ctx.waitUntil("Dew lists the probe", timeout: 10) { extensions.model.info(probe.id) != nil }
      let t = try await ctx.workspace(d, "Full-screen popup", tree: [("m", [])], urls: [try ctx.fixture("/extension/page.html")])
      try await ctx.clickRow(d, w, t["m"])
      try await ctx.waitUntil("the page is shown", timeout: 10) { ctx.isDisplayed(d, w, t["m"]) }

      ctx.onCleanup {
        if extensions.popup != nil { extensions.closePopup() }
        if w.styleMask.contains(.fullScreen) {
          w.toggleFullScreen(nil)
          _ = await ctx.poll(timeout: 6) { !w.styleMask.contains(.fullScreen) }
          await ctx.sleep(1)
        }
      }
      if !w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
      try await ctx.waitUntil("the window is in full screen", timeout: 8) { w.styleMask.contains(.fullScreen) }
      await ctx.sleep(1.5)
      try await ctx.waitUntil("the full-screen window is on the Space showing", timeout: 5) { w.isOnActiveSpace }

      /// Every window of the app as the window server has it (for the log).
      @MainActor func windows() -> String {
        NSApp.windows.filter(\.isVisible).map { win in
          String(format: "%@%@ alpha %.2f level %ld behaviour 0x%lx onSpace %d parent %@ %@", NSStringFromClass(type(of: win)),
                 win === w ? " (main)" : "", win.alphaValue, win.level.rawValue, win.collectionBehavior.rawValue,
                 win.isOnActiveSpace ? 1 : 0, win.parent.map { NSStringFromClass(type(of: $0)) } ?? "none",
                 NSStringFromRect(win.frame))
        }.joined(separator: "\n  ")
      }
      /// Watches for `seconds`: Space switches, the main window leaving the Space showing, and any shown window of the
      /// app that isn't on it.
      @MainActor func watch(_ label: String, for seconds: Double, during body: () async throws -> Void) async throws -> SpaceWatch {
        let watch = SpaceWatch()
        let token = NSWorkspace.shared.notificationCenter.addObserver(
          forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in
          MainActor.assumeIsolated { watch.switches += 1 }
        }
        defer { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        let sampler = Task { @MainActor in
          while !Task.isCancelled {
            watch.samples += 1
            if !w.isOnActiveSpace { watch.mainOffSpace += 1 }
            for win in NSApp.windows where win.isVisible && win.alphaValue > 0.01 && !win.isOnActiveSpace {
              let name = "\(NSStringFromClass(type(of: win))) \(NSStringFromRect(win.frame)) behaviour 0x\(String(win.collectionBehavior.rawValue, radix: 16))"
              if !watch.offSpace.contains(name) { watch.offSpace.append(name) }
            }
            try? await Task.sleep(for: .milliseconds(10))
          }
        }
        defer { sampler.cancel() }
        try await body()
        await ctx.sleep(seconds)
        sampler.cancel()
        ctx.log("\(label): \(watch.switches) Space switch(es), main window off the Space in \(watch.mainOffSpace) of \(watch.samples) samples, windows off it: \(watch.offSpace.isEmpty ? "none" : watch.offSpace.joined(separator: "; "))\n  \(windows())")
        return watch
      }

      // 1. The toolbar button's click (what the icon runs): the popup hangs from it, in the window.
      var popup: (any BrowserHandle)?
      let opened = try await watch("the toolbar popup", for: 2) {
        extensions.togglePopup(probe.id)
        try await ctx.waitUntil("the probe's popup open", timeout: 10) { extensions.popup?.handle != nil }
        popup = extensions.popup?.handle
      }
      let handle = try ctx.unwrap(popup, "the popup's page")
      try await ctx.waitForJS(handle, "document.readyState === 'complete'", timeout: 10)
      ctx.capture(w, "popup")
      ctx.expectEqual(opened.switches, 0, "no Space switch as the popup opens")
      ctx.expectEqual(opened.mainOffSpace, 0, "the full-screen window stays on the Space showing")
      ctx.expect(opened.offSpace.isEmpty, "no window of Dew's shows on another Space", opened.offSpace.joined(separator: "; "))
      ctx.expect(handle.view.window === w, "the popup is in the full-screen window",
                 handle.view.window.map { NSStringFromClass(type(of: $0)) } ?? "no window")

      // 2. The popup opens a window of the extension's (a password manager's pop-out: `windows.create`, type popup,
      // focused). The popup closes as the new window takes the focus, as Chrome's does.
      @MainActor func card(_ prefix: String) -> (any BrowserHandle)? {
        for modal in ModalCards.allPresenters(app).flatMap(\.all) {
          if case .popup(let h, _) = modal, h.state.url?.absoluteString.hasPrefix(prefix) == true { return h }
        }
        return nil
      }
      @MainActor func checkWindow(_ label: String, _ watch: SpaceWatch, _ prefix: String) {
        ctx.expectEqual(watch.switches, 0, "\(label): no Space switch")
        ctx.expectEqual(watch.mainOffSpace, 0, "\(label): the full-screen window stays on the Space showing")
        ctx.expect(watch.offSpace.isEmpty, "\(label): no window of Dew's shows on another Space", watch.offSpace.joined(separator: "; "))
        let shown = card(prefix)
        ctx.log("\(label): card \(shown.map { "in \($0.view.window.map { NSStringFromClass(type(of: $0)) } ?? "no window")" } ?? "none"), top \(String(describing: app.cards.top).prefix(160)), workspace \(app.currentWorkspace?.title ?? "nil")")
        ctx.expect(shown?.view.window === w, "\(label): the extension's window is a card in the full-screen window",
                   shown.map { $0.view.window.map { NSStringFromClass(type(of: $0)) } ?? "no window" } ?? "no card")
        shown?.close(force: true)
      }
      let popoutPage = "chrome-extension://\(probe.id)/popup.html?uilocation=popout"
      let poppedOut = try await watch("the popup's pop-out window", for: 2.5) {
        _ = try? await ctx.js(handle, """
          (chrome.windows.create({url: \(ctx.jsString(popoutPage)), type: 'popup', focused: true, width: 380, height: 630}), true)
          """, timeout: 3)
        _ = await ctx.poll(timeout: 10) { card(popoutPage) != nil }
      }
      ctx.capture(w, "popout-window")
      checkWindow("the popup's pop-out window", poppedOut, popoutPage)
      if extensions.popup != nil { extensions.closePopup() }
      await ctx.sleep(0.5)

      // 3. Bitwarden's "Unlock" window, opened by its service worker for the page (`windows.create` focused, placed
      // from the page's window).
      let browser = try ctx.unwrap(d.e2eBrowser(tabID: t["m"]), "the page's browser")
      try await ctx.waitForJS(browser, "document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 15)
      let unlockPage = "chrome-extension://\(probe.id)/unlock.html"
      let unlocked = try await watch("the unlock window", for: 2.5) {
        let attr = "data-dewprobe-bw-unlock"
        _ = try await ctx.js(browser, "(document.documentElement.removeAttribute('\(attr)'), window.postMessage({type: 'dewprobe-request', what: 'bw-unlock'}, '*'), true)")
        let reply = try await ctx.waitForJS(browser, "document.documentElement.getAttribute('\(attr)')", timeout: 20)
        ctx.log("bw-unlock: \(reply.brief().prefix(600))")
        _ = await ctx.poll(timeout: 10) { card(unlockPage) != nil }
      }
      ctx.capture(w, "unlock-window")
      checkWindow("the unlock window", unlocked, unlockPage)
    }
  }
}
