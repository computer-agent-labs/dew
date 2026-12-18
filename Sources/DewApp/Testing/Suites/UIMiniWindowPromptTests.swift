#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Found: a sign-in page opened from another app's link shows in a mini-window, and when it sent the user back to
/// the app ("Open T3 Code?") the question appeared in the main window, behind it. What a page asks (another app, JS
/// dialogs, permissions, sign-in pop-ups) shows over the page in its mini-window,
/// follows the page when it goes back to the main window, and is answered no when the page is done.
extension UISuites {
  func addMiniWindowPromptTests(_ s: E2ESuite) {
    s.test("mini-window: what its page asks (alert, open another app, a sign-in pop-up) shows there, not in the main window",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let (app, tab, mini) = try await ctx.externalMiniWindow(d, "/dialogs/index.html")
      // A toast left up by an earlier test shows in this key window, over the page's lower part: the click on the
      // sign-in button went to the toast's card instead.
      app.toasts.clearAll()
      let id = tab.id.uuidString
      let questions = PageCards.presenter(for: tab.id)
      let b = try ctx.unwrap(d.e2eBrowser(tabID: id), "page browser")
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
      // Its steps act in the mini-window, so that's the window each step's foreground check holds: checked against the main
      // window, the check brought the main window in front again before each step, and the pop-up's field was clicked in a
      // mini-window the main window covered, where Chromium rightly keeps the pop-up's page hidden.
      ctx.guardWindow = mini
      // A sign-in pop-up left open by a failed step must not cover the next tests' main window.
      ctx.onCleanup {
        for presenter in app.cards.presentersWithMiniWindows + PageCards.allPresenters {
          while case .popup(let handle, _)? = presenter.current {
            app.runtime.closePopup(handle)
            presenter.dismissPopup(browserID: handle.id)
          }
        }
      }

      try await ctx.step("alert() shows in the mini-window; Return answers it there") {
        _ = try await ctx.js(b, "(setTimeout(function () { document.getElementById('alert').click(); }, 0), true)")
        try await ctx.waitUntil("the alert shows in the mini-window", timeout: 5) {
          if case .jsDialog? = questions.current { return true } else { return false }
        }
        ctx.expect(app.modals.all.isEmpty, "nothing is asked in the main window")
        await ctx.sleep(0.4)   // the 0.2 s fade-in
        ctx.capture(mini, "mini-window-alert")
        await E2EInput.press(.returnKey, in: mini)
        try await ctx.waitUntil("Return answers it", timeout: 3) { questions.current == nil }
        try await ctx.waitForJS(b, "window.__result.alertDone === true", timeout: 5)
      }

      try await ctx.step("a link to another app asks \"Open <app>?\" over the mini-window's page; the tip hides meanwhile; Esc cancels") {
        let mailto = "mailto:e2e@example.invalid"
        guard NSWorkspace.shared.urlForApplication(toOpen: URL(string: mailto)!) != nil else {
          ctx.log("no mailto: handler on this Mac: the open-app question isn't checked")
          return
        }
        _ = try await ctx.js(b, """
          (function () { var a = document.createElement('a'); a.href = \(ctx.jsString(mailto));
            document.body.appendChild(a); a.click(); return true; })()
          """, userGesture: true)
        // Its page's own card, centered over the page (`PageCards`).
        try await ctx.waitUntil("\"Open <app>?\" shows in the mini-window", timeout: 5) {
          if case .externalProtocol? = questions.current { return true } else { return false }
        }
        ctx.expect(app.modals.all.isEmpty, "nothing is asked in the main window")
        let controller = try ctx.unwrap(app.effects.miniWindows.controller(for: mini), "the mini-window's controller")
        ctx.expect(!controller.canShowOverlayTip, "its tip hides while the card shows")
        await ctx.sleep(0.4)
        ctx.capture(mini, "mini-window-open-app")
        // Its answers wait out a double-click interval after it came up (`PageCards.answerWaiting`), Esc's Cancel too.
        await ctx.sleep(NSEvent.doubleClickInterval)
        await E2EInput.press(.escape, in: mini)
        try await ctx.waitUntil("Esc cancels", timeout: 3) { questions.current == nil }
      }

      var popupID = ""
      try await ctx.step("a sign-in pop-up shows in the mini-window, inside it") {
        try await ctx.loadFixture(b, "/popup/opener.html")
        await E2EInput.click(at: try await ctx.windowPoint(for: "#open-manual", handle: b), in: mini)
        try await ctx.waitUntil("the pop-up shows in the mini-window", timeout: 5) { questions.current?.isPopup == true }
        popupID = try ctx.unwrap(d.e2ePresentedPopupTabID(), "pop-up")
        let popup = try ctx.unwrap(d.e2eBrowser(tabID: popupID), "pop-up browser")
        try await ctx.waitUntil("the pop-up page is hosted in the mini-window", timeout: 3) { popup.view.window === mini }
        ctx.expect(app.modals.all.isEmpty, "nothing is asked in the main window")
        let frame = popup.view.convert(popup.view.bounds, to: nil)
        let bounds = try ctx.unwrap(mini.contentView?.bounds, "mini-window content")
        ctx.expect(bounds.contains(frame), "the pop-up fits in the mini-window", "\(frame) in \(bounds)")
        try await ctx.waitForJS(popup, "window.__ready === true", timeout: 10)
        await ctx.sleep(0.4)
        ctx.capture(mini, "mini-window-popup")
      }

      try await ctx.step("what the pop-up asks shows in the mini-window too; Return answers it") {
        let popup = try ctx.unwrap(d.e2eBrowser(tabID: popupID), "pop-up browser")
        _ = try await ctx.js(popup, "(setTimeout(function () { alert('From the pop-up'); window.__alertDone = true; }, 0), true)")
        try await ctx.waitUntil("the pop-up's alert shows in the mini-window", timeout: 5) {
          if case .jsDialog? = questions.current { return true } else { return false }
        }
        ctx.expect(app.modals.all.isEmpty, "nothing is asked in the main window")
        await ctx.sleep(0.4)
        ctx.capture(mini, "mini-window-popup-alert")
        await E2EInput.press(.returnKey, in: mini)
        try await ctx.waitUntil("Return answers it; the pop-up shows again", timeout: 3) { questions.current?.isPopup == true }
        try await ctx.waitForJS(popup, "window.__alertDone === true", timeout: 5)
      }

      // Chromium's occlusion checker counted a mini-window in front of the key main window as covered when the main
      // window's frame contains it: the pop-up, shown there again after its question, stayed hidden, and the first click
      // on its field only made the mini-window key.
      try await ctx.step("in front of the key main window, one click on the pop-up's field focuses it") {
        let popup = try ctx.unwrap(d.e2eBrowser(tabID: popupID), "pop-up browser")
        _ = try await ctx.js(popup, """
          (function () { var i = document.createElement('input'); i.id = 'e2e-user'; document.body.prepend(i); return true; })()
          """)
        if !w.frame.contains(mini.frame), w.frame.width >= mini.frame.width, w.frame.height >= mini.frame.height {
          mini.setFrameOrigin(NSPoint(x: w.frame.midX - mini.frame.width / 2, y: w.frame.midY - mini.frame.height / 2))
        }
        ctx.expect(w.frame.contains(mini.frame), "the main window's frame contains the mini-window's", "\(mini.frame) in \(w.frame)")
        w.makeKeyAndOrderFront(nil)
        mini.orderFront(nil)
        try await ctx.waitUntil("the mini-window is in front of the key main window", timeout: 3) {
          let order = NSWindow.windowNumbers(options: []) ?? []
          guard let m = order.firstIndex(of: NSNumber(value: mini.windowNumber)),
                let k = order.firstIndex(of: NSNumber(value: w.windowNumber)) else { return false }
          return m < k && w.isKeyWindow && !mini.isKeyWindow && mini.occlusionState.contains(.visible)
        }
        _ = try await ctx.js(popup, "(setTimeout(function () { alert('Again'); window.__againDone = true; }, 0), true)")
        try await ctx.waitUntil("the pop-up's alert shows in the mini-window", timeout: 5) {
          if case .jsDialog? = questions.current { return true } else { return false }
        }
        // Return is the card's to answer (its own key monitor, `modalKeyHandling`), which exists once the card is in
        // the window: posted before that, the Return reached nothing and the alert stayed up.
        func keyMonitors(_ view: NSView?) -> Int {
          guard let view else { return 0 }
          return (view is ContentKeyMonitor.MonitorView ? 1 : 0) + view.subviews.reduce(0) { $0 + keyMonitors($1) }
        }
        try await ctx.waitUntil("the alert's card takes keys in the mini-window", timeout: 3) { keyMonitors(mini.contentView?.superview) > 0 }
        await E2EInput.press(.returnKey, in: mini)
        try await ctx.waitUntil("Return answers it; the pop-up shows again", timeout: 3) { questions.current?.isPopup == true }
        try await ctx.waitForJS(popup, "window.__againDone === true", timeout: 5)
        ctx.expect(w.isKeyWindow && !mini.isKeyWindow, "the main window keeps the keyboard until the click")
        await E2EInput.click(at: try await ctx.windowPoint(for: "#e2e-user", handle: popup), in: mini)
        try await ctx.waitForJS(popup, "document.activeElement && document.activeElement.id === 'e2e-user'", timeout: 3)
      }

      try await ctx.step("typing in the pop-up's field is text, not the pop-up's shortcuts (D closes it)") {
        let popup = try ctx.unwrap(d.e2eBrowser(tabID: popupID), "pop-up browser")
        await E2EInput.click(at: try await ctx.windowPoint(for: "#e2e-user", handle: popup), in: mini)
        try await ctx.waitForJS(popup, "document.activeElement && document.activeElement.id === 'e2e-user'", timeout: 3)
        try await ctx.waitUntil("the engine reports the field focused", timeout: 3) { popup.state.isEditableFocused }
        await E2EInput.type("dd", in: mini)
        try await ctx.waitForJS(popup, "document.getElementById('e2e-user').value === 'dd'", timeout: 3)
        ctx.expect(questions.current?.isPopup == true, "the pop-up stays")
      }

      ctx.guardWindow = w   // this step ends in the main window
      try await ctx.step("the page goes back to the main window and out again: its pop-up follows; finishing the sign-in closes it") {
        let popup = try ctx.unwrap(d.e2eBrowser(tabID: popupID), "pop-up browser")
        app.effects.returnFromMiniWindow(tab)
        try await ctx.waitUntil("the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: id) == nil }
        try await ctx.waitUntil("the pop-up shows in the main window", timeout: 3) {
          questions.current?.isPopup == true && popup.view.window === w
        }
        await ctx.sleep(0.4)
        ctx.capture(w, "popup-followed-the-page")
        app.effects.openMiniWindows(for: [tab])
        let again = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "the page's new mini-window")
        ctx.env.registerOwnWindow(again)
        try await ctx.waitUntil("the pop-up is back in the mini-window", timeout: 3) {
          PageCards.presenter(for: tab.id).current?.isPopup == true && popup.view.window === again
        }
        ctx.expect(app.modals.current == nil, "nothing is left in the main window")
        // pip.exit again (the close light leaves it with its page, unseen: the next test).
        app.effects.returnFromMiniWindow(tab)
        try await ctx.waitUntil("the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: id) == nil }
        try await ctx.waitUntil("the pop-up shows in the main window again", timeout: 3) {
          questions.current?.isPopup == true && popup.view.window === w
        }
        try await ctx.waitForJS(popup, "window.__ready === true", timeout: 10)
        // Typing in its field in the main window is text too.
        await E2EInput.click(at: try await ctx.windowPoint(for: "#e2e-user", handle: popup), in: w)
        try await ctx.waitUntil("the engine reports the field focused (main window)", timeout: 3) { popup.state.isEditableFocused }
        await E2EInput.type("dd", in: w)
        try await ctx.waitForJS(popup, "document.getElementById('e2e-user').value === 'dddd'", timeout: 3)
        ctx.expect(questions.current?.isPopup == true, "the pop-up stays (main window)")
        await E2EInput.click(at: try await ctx.windowPoint(for: "#authorize", handle: popup), in: w)
        try await ctx.waitForJS(b, "window.__result.pass === true", timeout: 15)
        try await ctx.waitUntil("the pop-up closes", timeout: 4) { d.e2ePresentedPopupTabID() == nil }
      }
      ctx.checkTree(d, "after the mini-window's questions")
    }

    // A page says it's ready (a script sets `__ready`) before it has painted, and until its first paint Chromium keeps
    // showing the page before it and drops clicks on the new one ("paint holding"): a click sent the moment the page
    // was ready never reached it. `loadFixture` waits for that paint.
    s.test("mini-window: a click on a page just loaded there, sent once loadFixture returns, reaches the page",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, _) = try await ctx.shell()
      let (_, tab, mini) = try await ctx.externalMiniWindow(d, "/dialogs/index.html")
      let b = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "page browser")
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
      ctx.guardWindow = mini
      // Ready at once; nothing to paint for 250 ms.
      try await ctx.loadFixture(b, "/focus/late-paint.html")
      await E2EInput.click(at: b.view.convert(NSPoint(x: b.view.bounds.midX, y: b.view.bounds.midY), to: nil), in: mini)
      try await ctx.waitForJS(b, "window.__downs === 1", timeout: 2)
    }

    // Found hand-testing: the close light put the page back in its workspace unseen, but its sign-in pop-up
    // was left over the main window, on top of another page.
    s.test("mini-window: the close light leaves its page's pop-up with the page, unseen; it shows again with the page",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let main = try ctx.unwrap(delegate.appState, "app state")
      // A page of its own in the main window, as in the report.
      let home = try await AccountDataSuites.openPage(ctx, main, try ctx.fixture("/popup/links.html", ["via": "main-page"]))
      let (app, tab, mini) = try await ctx.externalMiniWindow(d, "/popup/opener.html")
      let id = tab.id.uuidString
      let questions = PageCards.presenter(for: tab.id)
      let b = try ctx.unwrap(d.e2eBrowser(tabID: id), "page browser")
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
      ctx.onCleanup { if let popup = app.runtime.popupHandle(for: tab) { app.runtime.closePopup(popup); PageCards.popupDidClose(popup) } }

      _ = try await ctx.js(b, "(document.getElementById('open-manual').click(), true)", userGesture: true)
      try await ctx.waitUntil("the pop-up shows in the mini-window", timeout: 5) { questions.current?.isPopup == true }
      let popup = try ctx.unwrap(d.e2eBrowser(tabID: try ctx.unwrap(d.e2ePresentedPopupTabID(), "pop-up")), "pop-up browser")
      try await ctx.waitUntil("the pop-up page is hosted in the mini-window", timeout: 3) { popup.view.window === mini }

      try await ctx.step("the close light: no pop-up over the main window's page; it stays open with its page") {
        let light = try ctx.unwrap(E2EViewFrames.frame("miniWindow.trafficLights.close", in: mini), "close light")
        await E2EInput.hover(to: NSPoint(x: light.midX, y: light.midY), in: mini)
        await E2EInput.click(at: NSPoint(x: light.midX, y: light.midY), in: mini)
        try await ctx.waitUntil("the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: id) == nil }
        await ctx.sleep(0.4)
        ctx.capture(w, "main-window-after-close-light")
        ctx.expect(app.modals.current?.isPopup != true, "no pop-up over the main window's page")
        ctx.expect(popup.view.window == nil, "the pop-up isn't on screen")
        ctx.expect(app.runtime.popupHandle(for: tab) === popup, "the pop-up stays open with its page")
        ctx.expect(home.view.window === w, "the main window still shows its page")
      }

      try await ctx.step("popped out again, the page has its pop-up back in its mini-window") {
        app.effects.openMiniWindows(for: [tab])
        let again = try ctx.unwrap(d.e2eMiniWindow(tabID: id), "the page's mini-window, popped out again")
        ctx.env.registerOwnWindow(again)
        try await ctx.waitUntil("the pop-up is back in the mini-window", timeout: 3) {
          PageCards.presenter(for: tab.id).current?.isPopup == true && popup.view.window === again
        }
        ctx.expect(app.modals.current?.isPopup != true, "nothing in the main window")
        // The native close button (shown in full screen) is the close light too.
        again.performClose(nil)
        try await ctx.waitUntil("the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: id) == nil }
        ctx.expect(app.modals.current?.isPopup != true, "no pop-up over the main window's page (native close)")
        ctx.expect(app.runtime.popupHandle(for: tab) === popup, "still open with its page")
      }

      try await ctx.step("shown in the main window, the page has its pop-up over it there") {
        app.actions.goToTab(tab)
        try await ctx.waitUntil("the pop-up shows over its page in the main window", timeout: 3) {
          questions.current?.isPopup == true && popup.view.window === w
        }
        await ctx.sleep(0.4)
        ctx.capture(w, "main-window-page-shown-with-its-popup")
        _ = try await ctx.js(popup, "(document.getElementById('authorize').click(), true)", userGesture: true)
        try await ctx.waitForJS(b, "window.__result.pass === true", timeout: 15)
        try await ctx.waitUntil("the pop-up closes", timeout: 4) { d.e2ePresentedPopupTabID() == nil }
      }
      ctx.checkTree(d, "after the close light with a pop-up")
    }

    // A link's page in a mini-window asked for a passkey and Bitwarden's window went to the main window's sidebar,
    // behind the mini-window, so nothing seemed to happen.
    s.test("mini-window: a window an extension opens (a passkey prompt) shows over its page, not in the main window; it goes when the extension closes it",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, _) = try await ctx.shell()
      _ = try await ctx.probeExtension()
      let (app, tab, mini) = try await ctx.externalMiniWindow(d, "/popup/opener.html")
      let questions = PageCards.presenter(for: tab.id)
      let b = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "page browser")
      try await ctx.waitForJS(b, "document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 15)
      @MainActor func sidebarPages() -> Int { app.library.workspaces.reduce(0) { $0 + $1.tabs.count } }
      let pagesBefore = sidebarPages()
      let mainQuestions = app.modals.all.count

      let windowURL = try ctx.fixture("/popup/child.html", ["via": "chrome-windows-create"])
      _ = try await ctx.js(b, "(window.postMessage({type: 'dewprobe-request', what: 'open-window', url: '\(windowURL.absoluteString)'}, '*'), true)")
      try await ctx.waitUntil("the extension's window shows in the mini-window", timeout: 15) { questions.current?.isPopup == true }
      let ext = try ctx.unwrap(d.e2eBrowser(tabID: d.e2ePresentedPopupTabID() ?? ""), "extension window browser")
      try await ctx.waitUntil("it's hosted in the mini-window", timeout: 5) { ext.view.window === mini }
      // Its address can come a moment after its card is hosted (CEF 158: nil when read at once, as in ui/popup).
      try await ctx.waitUntil("it's the extension's window", timeout: 5) {
        ext.state.url?.query?.contains("chrome-windows-create") == true
      }
      ctx.expectEqual(sidebarPages(), pagesBefore, "not a page in the sidebar")
      ctx.expectEqual(app.modals.all.count, mainQuestions, "nothing in the main window")
      try await ctx.waitForJS(ext, "document.readyState === 'complete' && document.visibilityState === 'visible'", timeout: 10)
      // Its card is the size it asked for (400 wide), within the mini-window's page; the page fills it: no blank strip
      // beside the extension's page.
      let asked = try ctx.unwrap(app.runtime.popupContentSize(of: ext), "the size the window asked for")
      ctx.expectEqual(asked.width, 400, "Chrome lays it out 400 wide")
      @MainActor func card() -> CGSize { ext.view.bounds.size }
      try await ctx.waitUntil("the card is no wider than the window asked for", timeout: 5) {
        card().width <= asked.width + 1 && card().width > 0
      }
      try await ctx.waitForJS(ext, "Math.abs(innerWidth - \(Int(card().width))) <= 1", timeout: 5)
      await ctx.sleep(0.4)
      ctx.capture(mini, "mini-window-extension-window")

      _ = try await ctx.js(b, "(window.postMessage({type: 'dewprobe-request', what: 'close-window'}, '*'), true)")
      try await ctx.waitUntil("its card goes", timeout: 10) { questions.current == nil }
      ctx.expect(b.view.window === mini, "the page is still in the mini-window")
      ctx.expectEqual(sidebarPages(), pagesBefore, "still no page in the sidebar")
    }

    s.test("mini-window: with no window key, an extension's popup window shows over the mini-window that was key last; its tab is a page",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, _) = try await ctx.shell()
      guard NSApp.keyWindow == nil else { try ctx.skip("a window is key: this is for Dew behind another app") }
      _ = try await ctx.probeExtension()
      let (app, tab, mini) = try await ctx.externalMiniWindow(d, "/popup/opener.html", makeKey: false)
      // It can't become key behind another app: what `MiniWindowRegistry` hears when it does.
      NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: mini)
      let questions = PageCards.presenter(for: tab.id)
      let b = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "page browser")
      try await ctx.waitForJS(b, "document.documentElement.getAttribute('data-dewprobe') === 'cs-ran'", timeout: 15)

      let tabURL = try ctx.fixture("/popup/child.html", ["via": "chrome-tabs-create"])
      _ = try await ctx.js(b, "(window.postMessage({type: 'dewprobe-request', what: 'open-tab', url: '\(tabURL.absoluteString)'}, '*'), true)")
      @MainActor func extensionTab() -> BrowserTab? { app.library.workspaces.flatMap(\.tabs).first { $0.url == tabURL } }
      try await ctx.waitUntil("the extension's tab is a page in the sidebar", timeout: 15) { extensionTab() != nil }
      ctx.expect(questions.current == nil, "no card over the page")
      app.actions.removeTab(try ctx.unwrap(extensionTab(), "the extension's tab"), canUndo: false)

      let windowURL = try ctx.fixture("/popup/child.html", ["via": "chrome-windows-create"])
      _ = try await ctx.js(b, "(window.postMessage({type: 'dewprobe-request', what: 'open-window', url: '\(windowURL.absoluteString)'}, '*'), true)")
      try await ctx.waitUntil("the extension's window shows in the mini-window", timeout: 15) { questions.current?.isPopup == true }
      let ext = try ctx.unwrap(d.e2eBrowser(tabID: d.e2ePresentedPopupTabID() ?? ""), "extension window browser")
      try await ctx.waitUntil("it's hosted in the mini-window", timeout: 5) { ext.view.window === mini }
      ctx.expect(app.library.workspaces.flatMap(\.tabs).allSatisfy { $0.url != windowURL }, "not a page in the sidebar")
      // Its card is the size it asked for (400 wide), or the mini-window's page less a margin; the page fills it: no
      // blank strip beside the extension's page.
      let asked = try ctx.unwrap(app.runtime.popupContentSize(of: ext), "the size the window asked for")
      @MainActor func card() -> CGSize { ext.view.bounds.size }
      try await ctx.waitUntil("the card is no wider than the window asked for", timeout: 5) {
        card().width <= asked.width + 1 && card().width > 0
      }
      try await ctx.waitForJS(ext, "document.readyState === 'complete'", timeout: 10)
      try await ctx.waitForJS(ext, "Math.abs(innerWidth - \(Int(card().width))) <= 1", timeout: 5)
      await ctx.sleep(0.3)
      ctx.capture(mini, "mini-window-extension-window-sized")

      _ = try await ctx.js(b, "(window.postMessage({type: 'dewprobe-request', what: 'close-window'}, '*'), true)")
      try await ctx.waitUntil("its card goes", timeout: 10) { questions.current == nil }
    }

    s.test("mini-window: Done answers what its page was asking no; nothing moves to the main window",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, _) = try await ctx.shell()
      let (app, tab, mini) = try await ctx.externalMiniWindow(d, "/dialogs/index.html")
      let mainQuestions = app.modals.all.count
      let id = tab.id.uuidString
      let questions = PageCards.presenter(for: tab.id)
      let b = try ctx.unwrap(d.e2eBrowser(tabID: id), "page browser")
      try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)

      _ = try await ctx.js(b, "(setTimeout(function () { document.getElementById('confirm').click(); }, 0), true)")
      try await ctx.waitUntil("confirm() shows in the mini-window", timeout: 5) {
        if case .jsDialog? = questions.current { return true } else { return false }
      }
      let done = try ctx.unwrap(E2EViewFrames.frame("miniWindow.done.\(id)", in: mini), "Done")
      await E2EInput.click(at: NSPoint(x: done.midX, y: done.midY), in: mini)
      try await ctx.waitUntil("the mini-window closes", timeout: 3) { d.e2eMiniWindow(tabID: id) == nil }
      ctx.expect(questions.current == nil, "the question went with the page")
      ctx.expectEqual(app.modals.all.count, mainQuestions, "nothing moved to the main window")
      ctx.checkTree(d, "after Done")
    }

    // The close light puts the page back in its workspace unseen; its card waits with it, unanswered, never over
    // whatever page the main window shows. Back with its page shown, it shows over the page there.
    s.test("mini-window: the close light leaves its page's card with the page, unanswered; back with its page shown, the card shows over it",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, _) = try await ctx.shell()
      var asked: [ModalPresenter.Modal] = []
      ctx.onCleanup {
        for modal in asked { for list in PageCards.allPresenters { list.remove(id: modal.id) } }
      }
      @MainActor func chooser(for tab: BrowserTab) -> (StandInChooser, ModalPresenter.Modal) {
        let chooser = StandInChooser()
        let modal = ModalPresenter.Modal.deviceChooser(chooser)
        PageCards.presenter(for: tab.id).present(modal, for: tab.id)
        asked.append(modal)
        return (chooser, modal)
      }

      let (app, quiet, _) = try await ctx.externalMiniWindow(d, "/nav/a.html")
      let quietQuestions = PageCards.presenter(for: quiet.id)
      let (quietChooser, quietModal) = chooser(for: quiet)
      ctx.expect(quietQuestions.current?.id == quietModal.id && !quietQuestions.isInCorner(quietModal), "its page's card, centered over the page")
      app.effects.closeMiniWindow(quiet)
      try await ctx.waitUntil("the close light closes it", timeout: 5) { d.e2eMiniWindow(tabID: quiet.id.uuidString) == nil }
      ctx.expect(!app.modals.owns(quietModal.id) && !app.cards.anyShownInWindow, "nothing over the main window")
      ctx.expect(quietQuestions.owns(quietModal.id), "its card waits with its page")
      ctx.expect(quietChooser.answers.isEmpty, "unanswered", "\(quietChooser.answers)")

      let (_, shown, _) = try await ctx.externalMiniWindow(d, "/nav/b.html")
      let (shownChooser, shownModal) = chooser(for: shown)
      app.effects.returnFromMiniWindow(shown)
      try await ctx.waitUntil("its page back in the main window", timeout: 5) { d.e2eMiniWindow(tabID: shown.id.uuidString) == nil }
      try await ctx.waitUntil("its page shows there", timeout: 5) { [app.displayedPrimaryTab, app.displayedSecondaryTab].contains { $0 === shown } }
      ctx.expect(PageCards.existingPresenter(for: shown.id)?.current?.id == shownModal.id && app.cards.anyShownInWindow,
                 "its card shows over it in the main window")
      ctx.expect(!app.modals.owns(shownModal.id), "its page's own, not the window's")
      ctx.expect(shownChooser.answers.isEmpty, "unanswered", "\(shownChooser.answers)")
    }
  }
}

extension E2EContext {
  /// A fixture page opened from another app: its mini-window, key, with the page in it.
  func externalMiniWindow(_ d: any E2EShellDriving, _ path: String, makeKey: Bool = true) async throws -> (AppState, BrowserTab, NSWindow) {
    let delegate = try unwrap(NSApp.delegate as? AppDelegate, "app delegate")
    let app = try unwrap(delegate.appState, "app state")
    let url = try fixture(path, ["via": "external-\(UUID().uuidString.prefix(8))"])
    if OpenInWorkspaceUseCase.externalLinkPlan(for: url, in: app.library).closePopOut {
      try skip("this profile opens links from other apps in the main window")
    }
    delegate.open(url)
    try await waitUntil("the link's mini-window is open", timeout: 3) { app.effects.miniWindowTabs.contains { $0.url == url } }
    let tab = try unwrap(app.effects.miniWindowTabs.first { $0.url == url }, "the link's page")
    onCleanup { app.actions.removeTab(tab, canUndo: false) }
    let mini = try unwrap(d.e2eMiniWindow(tabID: tab.id.uuidString), "mini-window")
    env.registerOwnWindow(mini)
    if makeKey {
      mini.makeKeyAndOrderFront(nil)
      try await waitUntil("the mini-window is key", timeout: 3) { mini.isKeyWindow }
    }
    let b = try unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "page browser")
    try await waitUntil("the page shows in the mini-window", timeout: 3) { b.view.window === mini }
    return (app, tab, mini)
  }
}
