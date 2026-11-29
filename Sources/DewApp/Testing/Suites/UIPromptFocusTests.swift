#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A page's sign-in card and its prompt() card take the keys when they show: the page had them, so what the person typed
/// went to the page under the card and Return signed in with nothing.
extension UISuites {
  func addPromptFocusTests(_ s: E2ESuite) {
    s.test("prompt cards: the sign-in card takes the keys from the page", timeout: 60,
           requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { [self] ctx in
      let (app, w, tab, browser) = try await Self.promptPage(ctx, "Sign-in focus")
      browser.focusContent()
      browser.load(try ctx.fixture("/auth/basic", ["user": "dew", "pass": "os"]))
      try await ctx.waitUntil("the sign-in card shows", timeout: 10) {
        if case .httpAuth? = app.modals.current { return true } else { return false }
      }
      await ctx.sleep(0.5)
      // Tab and ⇧Tab move between its fields (its layer sits outside the window's key-view loop, where Tab stayed put).
      // The card's first Tab is an agent's (`dew ui key tab`: the field's Tab command, no key event), then the keyboard's.
      @MainActor func inPassword() -> Bool { (w.firstResponder as? NSTextView)?.delegate is NSSecureTextField }
      let (dew, _) = try await dewTool(ctx, try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate"))
      await E2EInput.type("dew", in: w)
      ctx.expectEqual(await dew(["ui", "key", "tab"]).status, 0, "dew ui key tab")
      try await ctx.waitUntil("dew ui key tab: the password field", timeout: 2) { inPassword() }
      await E2EInput.type("os", in: w)
      // Forget the agent's Tab links: the keyboard's ⇧Tab and Tab below must link the fields themselves.
      if let password = (w.firstResponder as? NSTextView)?.delegate as? NSView, let user = password.previousKeyView {
        user.nextKeyView = nil
        password.nextKeyView = nil
      }
      await E2EInput.press(.tab, modifiers: .shift, in: w)
      try await ctx.waitUntil("⇧Tab: the username field", timeout: 2) { !inPassword() }
      await E2EInput.press(.tab, in: w)
      try await ctx.waitUntil("Tab: the password field", timeout: 2) { inPassword() }
      ctx.capture(w, "sign-in-card-tab-to-password")
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("signed in with what was typed", timeout: 10) { tab.title == "Authorized" }
    }

    s.test("prompt cards: prompt()'s card takes the keys from the page", timeout: 60,
           requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (app, w, tab, browser) = try await Self.promptPage(ctx, "Prompt focus")
      browser.focusContent()
      _ = try await ctx.js(browser, """
        setTimeout(function () { var a = prompt('Name?', ''); document.title = 'Answered ' + a; }, 0), true
        """)
      try await ctx.waitUntil("prompt()'s card shows", timeout: 10) {
        if case .jsDialog? = app.modals.current { return true } else { return false }
      }
      await ctx.sleep(0.5)
      await E2EInput.type("dew\n", in: w)
      try await ctx.waitUntil("the page got the answer", timeout: 10) { tab.title == "Answered dew" }
    }

    // After an update, What's new is up before the page has the keyboard, and closing it gave nothing the
    // keyboard back: the window kept it, so letters typed next ran Modern's single-key shortcuts (d closed the page).
    s.test("prompt cards: closing the update card gives the page the keyboard: a letter typed after Got it goes into the page, not to a shortcut",
           timeout: 60, requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (app, w, _, browser) = try await Self.promptPage(ctx, "Update card focus")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      ctx.onCleanup { app.modals.remove(id: "whatsNew"); env.modals.dismiss() }
      for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
      _ = try await ctx.js(browser, "(document.body.innerHTML = '<input id=\"f\">', document.getElementById('f').focus(), true)")
      // As at launch after an update: the card is up before the page has the keyboard, and the page's focus pass (and the
      // engine's ask) come while it's up.
      w.makeFirstResponder(nil)
      app.modals.present(.whatsNew(WhatsNewCard(version: "0.0.151", build: 186,
                                                releases: [.init(build: 186, version: "0.0.151", notes: ["A note"])],
                                                fromVersion: "0.0.150", fixesAfter: 185, fixesThrough: 186, afterUpdate: true)))
      try await ctx.waitUntil("the update card shows", timeout: 5) { E2EViewFrames.frame("whatsNew.title", in: w) != nil }
      browser.focusContent()
      app.refreshDisplayedTabs(immediately: true)
      await ctx.sleep(0.3)
      ctx.expect(w.firstResponder === w, "while the card is up the page doesn't take the keyboard")
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("Got it closes the card", timeout: 5) { app.modals.current == nil }
      @MainActor func pageHasKeyboard() -> Bool { w.firstResponder.map { app.webArea(containing: $0) != nil } ?? false }
      try? await ctx.waitUntil("the page has the keyboard", timeout: 3) { pageHasKeyboard() }
      ctx.expect(pageHasKeyboard(), "after Got it the page has the keyboard",
                 w.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")
      // "c" is Modern's Cheat sheet while the window holds the keyboard; here it is typed into the page's field.
      await E2EInput.type("c", in: w)
      _ = try? await ctx.waitForJS(browser, "document.getElementById('f').value === 'c'", timeout: 2)
      await ctx.sleep(0.4)
      ctx.capture(w, "update-card-closed-then-c-typed")
      let value = try await ctx.js(browser, "document.getElementById('f').value")
      ctx.expectEqual(value, .string("c"), "the letter is in the page's field")
      ctx.expect(env.modals.modal == nil, "no shortcut ran")
    }

    // A page's prompt() answered: the page has the keyboard after, whether it had it before or the window did (the launch
    // and stuck states: nothing to give back, and the card's field may still hold the keyboard as it goes).
    s.test("prompt cards: once prompt()'s card is answered the page has the keyboard, whether it or the window had it before",
           timeout: 60, requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (app, w, tab, browser) = try await Self.promptPage(ctx, "Answered focus")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      ctx.onCleanup { env.modals.dismiss() }
      _ = try await ctx.js(browser, "(document.body.innerHTML = '<input id=\"f\">', document.getElementById('f').focus(), true)")
      @MainActor func pageHasKeyboard() -> Bool { w.firstResponder.map { app.webArea(containing: $0) != nil } ?? false }
      for (label, pageHadIt) in [("the page had it", true), ("the window had it", false)] {
        // The window holding it: as a surface of Dew's keeping it there (the page would take it back, `KeyboardHome`).
        if pageHadIt { browser.focusContent() } else { KeyboardHome.shared.keepOnWindow(w, by: try ctx.unwrap(w.contentView, "the content view")) }
        await ctx.sleep(0.2)
        let answer = pageHadIt ? "one" : "two"
        _ = try await ctx.js(browser, """
          setTimeout(function () { var a = prompt('Name?', ''); document.title = 'Answered ' + a; }, 0), true
          """)
        try await ctx.waitUntil("\(label): prompt()'s card shows", timeout: 10) {
          if case .jsDialog? = app.modals.current { return true } else { return false }
        }
        await ctx.sleep(0.5)
        await E2EInput.type("\(answer)\n", in: w)
        try await ctx.waitUntil("\(label): the page got the answer", timeout: 10) { tab.title == "Answered \(answer)" }
        try? await ctx.waitUntil("\(label): the page has the keyboard", timeout: 3) { pageHasKeyboard() }
        ctx.expect(pageHasKeyboard(), "\(label): the page has the keyboard once the card is answered",
                   w.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")
        _ = try await ctx.js(browser, "(document.getElementById('f').value = '', document.getElementById('f').focus(), true)")
        await E2EInput.type("c", in: w)
        _ = try? await ctx.waitForJS(browser, "document.getElementById('f').value === 'c'", timeout: 2)
        let value = try await ctx.js(browser, "document.getElementById('f').value")
        ctx.expectEqual(value, .string("c"), "\(label): a letter typed after goes into the page")
        ctx.expect(env.modals.modal == nil, "\(label): no shortcut ran")
        env.modals.dismiss()
      }
    }

    // Design rule M12: a page's question gives the keyboard back to where it was before, a field of Dew's included,
    // rather than to the page.
    s.test("prompt cards: the find bar's field has the keyboard back once a page's prompt() card is answered", timeout: 60,
           requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (app, w, tab, browser) = try await Self.promptPage(ctx, "Field focus")
      let live = tab.liveState
      ctx.onCleanup { live.isFinding = false; live.findQuery = "" }
      @MainActor func keyboard(_ label: String) {
        var name = "nil"
        if let editor = w.firstResponder as? NSTextView, editor.isFieldEditor, let field = editor.delegate {
          name = "field editor of \(String(describing: type(of: field)))"
        } else if let responder = w.firstResponder {
          name = String(describing: type(of: responder))
        }
        ctx.log("\(label): keyboard with \(name), finding \(live.isFinding), query '\(live.findQuery)'")
      }
      browser.focusContent()
      await E2EInput.press("f", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘F: the find bar's field has the keyboard", timeout: 5) { live.isFinding && w.firstResponder is NSTextView }
      await E2EInput.type("ab", in: w)
      try await ctx.waitUntil("typed in the find bar", timeout: 3) { live.findQuery == "ab" }
      keyboard("before the question")
      _ = try await ctx.js(browser, """
        setTimeout(function () { var a = prompt('Name?', ''); document.title = 'Answered ' + a; }, 0), true
        """)
      try await ctx.waitUntil("prompt()'s card shows", timeout: 10) {
        if case .jsDialog? = app.modals.current { return true } else { return false }
      }
      await ctx.sleep(0.5)
      keyboard("the question up")
      await E2EInput.type("dew\n", in: w)
      try await ctx.waitUntil("the page got the answer", timeout: 10) { tab.title == "Answered dew" }
      try await ctx.waitUntil("the card is gone", timeout: 5) { app.modals.current == nil }
      await ctx.sleep(0.3)   // the hand-back is on the next turn
      keyboard("answered")
      ctx.capture(w, "find-bar-after-prompt-answered")
      await E2EInput.type("c", in: w)
      try await ctx.waitUntil("typing goes on in the find bar", timeout: 3) { live.findQuery == "abc" }
      ctx.expectEqual(live.findQuery, "abc", "the find bar has the keyboard back")
    }
  }

  /// A fixture page in the shell: the app, its window, the tab and its browser. The card is dismissed at the end.
  @MainActor private static func promptPage(_ ctx: E2EContext, _ name: String) async throws
    -> (AppState, NSWindow, BrowserTab, any BrowserHandle) {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let ids = try await ctx.workspace(d, name, tree: [("t", [])], urls: [try ctx.fixture("/nav/a.html")])
    let tabID = try ctx.unwrap(ids["t"], "tab")
    try await ctx.clickRow(d, w, tabID)
    let browser = try await ctx.readyBrowser(d, w, tabID)
    let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tabID), "tab id")), "tab")
    ctx.onCleanup { app.modals.dismiss() }
    return (app, w, tab, browser)
  }
}
