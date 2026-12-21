#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// An extension whose site access is withheld (On click, or only some sites, set on its details page) waits on each page
/// for a click. When what waits needs the page loaded again (a webRequest listener's, a content script at
/// document_start), Chrome's click grants the page, opens nothing and asks to reload it, and asks again on each click
/// until the page reloads; the next click then opens the popup. Dew has no Chrome toolbar: Chrome's ask comes to Dew
/// (engine patch 0032 v3) and Dew asks on its own card over the window. Without it, the click showed nothing.
extension UISuites {
  func addExtensionReloadAskTests(_ s: E2ESuite) {
    s.test("extension reload ask: with its site access On click, a click on its button asks to reload the page and shows no popup; Not now keeps the page, the next click asks again, Reload runs what waited, and the next click shows its popup",
           timeout: 180, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      try ctx.requireExtensionActionPatch()
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let extensions = try ctx.unwrap(app.extensions, "extensions")
      let engine = ctx.engine.extensions
      let id = try await engine.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/site-access"))
      ctx.onCleanup {
        if extensions.popup != nil { extensions.closePopup() }
        try? await engine.uninstall(id)
      }
      await engine.refresh()
      try await ctx.waitUntil("Dew lists the extension", timeout: 10) { extensions.model.info(id) != nil }
      extensions.model.dismissNewExtension()
      let ran = "document.documentElement.getAttribute('data-dewsiteaccess') === 'cs-ran'"
      try await self.reloadAskSteps(ctx, d: d, w: w, app: app, extensions: extensions, id: id, ran: ran, popupText: "Site access popup")
    }
  }

  /// The steps, for extension `id` (installed and listed): its site access set to On click, a page opened and its button
  /// pinned, then click, Not now, click, Reload, click. `ran`: a script that's true on the page once what the extension
  /// waited to run there has run; `popupText`: the text of its popup page's `#hello`.
  @MainActor
  func reloadAskSteps(_ ctx: E2EContext, d: any E2EShellDriving, w: NSWindow, app: AppState, extensions: ExtensionsSystem, id: String,
                      ran: String?, popupText: String?) async throws {
    let engine = ctx.engine.extensions
    // On click, as its details page sets it.
    let access: String
    do {
      access = try await engine.evaluateInManagementPage("""
        (async () => {
          await chrome.developerPrivate.updateExtensionConfiguration({extensionId: \(ctx.jsString(id)), hostAccess: 'ON_CLICK'});
          const info = await chrome.developerPrivate.getExtensionInfo(\(ctx.jsString(id)));
          return info.permissions.runtimeHostPermissions.hostAccess;
        })()
        """)?.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) ?? ""
    } catch {
      try ctx.envBlocked("the engine's extensions page doesn't answer: \(error)")
    }
    try ctx.require(access == "ON_CLICK", "its site access is On click", access)

    let t = try await ctx.workspace(d, "Site access on click", tree: [("m", [])], urls: [try ctx.fixture("/nav/a.html")])
    ctx.onCleanup { await d.e2eDeleteWorkspace(id: t.ws) }
    let ws = try ctx.unwrap(UUID(uuidString: t.ws), "workspace id")
    let tab = try ctx.unwrap(UUID(uuidString: t["m"]).flatMap { app.library.tab(withID: $0) }, "tab")
    try await ctx.clickRow(d, w, t["m"])
    try await ctx.waitUntil("the page loaded", timeout: 30) { tab.liveState.loadState == .loaded(nil) }
    let page = try ctx.unwrap(d.e2eBrowser(tabID: t["m"]), "the page")
    extensions.model.setPinned(id, in: ws, pinned: true)
    if let ran { try ctx.require(try await ctx.js(page, ran).bool == false, "what it runs on the page waits for a click") }
    // Gone once the page loads again.
    _ = try await ctx.js(page, "(window.__dewReloadAskMark = 1) === 1")
    @MainActor func sameLoad() async -> Bool { (try? await ctx.js(page, "window.__dewReloadAskMark === 1").bool) == true }

    let watched = DewEngineBootstrap.viewsDialogWatcherInstalled
    let dialogsBefore = DewEngineBootstrap.viewsDialogWindowsMade
    @MainActor func reloadAsk() -> Bool {
      extensions.pendingPrompt?.kind == .reload && E2EViewFrames.frame("promptModal.button.Reload", in: w) != nil
    }
    @MainActor func clickButton() async throws {
      if extensions.popup != nil { extensions.closePopup(); await ctx.sleep(0.5) }
      let frame = try await ctx.visibleControl("extension.pinned.\(ws.uuidString).\(id)", in: w, "its pinned button")
      await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
    }
    @MainActor func press(_ title: String) async throws {
      // A yes within a double-click interval of the card showing is ignored (input protection): past it.
      await ctx.sleep(max(0.6, NSEvent.doubleClickInterval + 0.2))
      let frame = try ctx.unwrap(E2EViewFrames.frame("promptModal.button.\(title)", in: w), "its \(title) button")
      await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
    }

    // 1. The click asks to reload, and shows no popup.
    try await clickButton()
    let asked = await ctx.poll(timeout: 5, interval: 0.1) { reloadAsk() }
    await ctx.sleep(0.5)
    let dialogs = DewEngineBootstrap.viewsDialogWindowsMade - dialogsBefore
    ctx.log("the first click: \(asked ? "the reload ask" : "no ask"), \(extensions.popup == nil ? "no popup" : "a popup"), "
            + "\(watched ? "\(dialogs) Chrome dialog window(s) made" : "Chrome's dialog windows not counted")")
    _ = ctx.capture(w, "1-first-click")
    if !asked, !DewEngineBootstrap.asksReloadsForExtensions {
      try ctx.envBlocked("this engine doesn't send Chrome's ask to reload to Dew (Chromium patch 0032 v3): the click showed "
                         + "\(extensions.popup == nil ? "nothing" : "a popup")")
    }
    try ctx.require(asked, "the click asks to reload the page", extensions.pendingPrompt.map { "\($0.kind)" } ?? "nothing asked")
    try await E2EWindowHelpers.captureBothAppearances(ctx, w, "reload-ask", always: true)
    ctx.expect(extensions.popup == nil, "the asking click shows no popup")
    if watched { ctx.expectEqual(dialogs, 0, "Chrome makes no dialog window of its own") }

    // 2. Not now: nothing happens to the page.
    try await press("Not now")
    try await ctx.waitUntil("the ask went", timeout: 5) { !reloadAsk() && extensions.pendingPrompt == nil }
    await ctx.sleep(1)
    _ = ctx.capture(w, "2-not-now")
    ctx.expect(await sameLoad(), "Not now: the page didn't load again")
    if let ran { ctx.expect((try? await ctx.js(page, ran).bool) == false, "Not now: what waited still waits") }
    ctx.expect(extensions.popup == nil, "Not now: no popup")

    // 3. The next click asks again.
    try await clickButton()
    ctx.expect(await ctx.poll(timeout: 5, interval: 0.1) { reloadAsk() }, "the next click asks again")
    await ctx.sleep(0.5)
    _ = ctx.capture(w, "3-next-click")
    ctx.expect(extensions.popup == nil, "the next click: no popup")

    // 4. Reload: the page loads again and runs what waited; no popup opens by itself.
    try await press("Reload")
    try await ctx.waitUntil("the ask went", timeout: 5) { !reloadAsk() && extensions.pendingPrompt == nil }
    ctx.expect(await ctx.poll(timeout: 15) { !(await sameLoad()) }, "Reload: the page loaded again")
    try await ctx.waitUntil("the page loaded", timeout: 30) { tab.liveState.loadState == .loaded(nil) }
    if let ran { ctx.expect(await ctx.poll(timeout: 15) { (try? await ctx.js(page, ran).bool) == true }, "Reload: what waited ran") }
    await ctx.sleep(1)
    _ = ctx.capture(w, "4-reloaded")
    ctx.expect(extensions.popup == nil, "Reload: no popup opens by itself")

    // 5. The click after the reload shows its popup.
    try await clickButton()
    @MainActor func popupShown() -> Bool {
      guard let view = extensions.popup?.handle?.view, view.window === w else { return false }
      return w.contentView?.bounds.intersects(view.convert(view.bounds, to: nil)) == true
    }
    let shown = await ctx.poll(timeout: 10, interval: 0.1) { popupShown() }
    ctx.expect(shown, "the click after the reload shows its popup", extensions.popup.map { "\($0.placement)" } ?? "no popup")
    ctx.expect(!reloadAsk(), "the click after the reload doesn't ask")
    if shown, let popupText, let popup = extensions.popup?.handle {
      let text = try? await ctx.waitForJS(popup, "document.getElementById('hello') && document.getElementById('hello').textContent", timeout: 10)
      ctx.expectEqual(text?.string, popupText, "the popup shows its own page")
    }
    await ctx.sleep(1)
    _ = ctx.capture(w, "5-click-after-reload")
  }
}
