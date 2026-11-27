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
