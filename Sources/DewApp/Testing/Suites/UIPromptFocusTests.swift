import AppKit
import DewCore

/// A page's sign-in card and its prompt() card take the keys when they show: the page had them, so what the person typed
/// went to the page under the card and Return signed in with nothing.
extension UISuites {
  func addPromptFocusTests(_ s: E2ESuite) {
    s.test("prompt cards: the sign-in card takes the keys from the page", timeout: 60,
           requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (app, w, tab, browser) = try await Self.promptPage(ctx, "Sign-in focus")
      browser.focusContent()
      browser.load(try ctx.fixture("/auth/basic", ["user": "dew", "pass": "os"]))
      try await ctx.waitUntil("the sign-in card shows", timeout: 10) {
        if case .httpAuth? = app.modals.current { return true } else { return false }
      }
      await ctx.sleep(0.5)
      await E2EInput.type("dew", in: w)
      await E2EInput.press(.tab, in: w)
      await E2EInput.type("os\n", in: w)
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
