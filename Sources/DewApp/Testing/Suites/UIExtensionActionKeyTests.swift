#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// An extension's "Activate the extension" key (its manifest's `_execute_action` command, shown at
/// dew://extensions/shortcuts): Chrome runs it from its toolbar's extensions container, which Dew's pages don't have, so
/// the key reached the page and nothing opened. Dew reads the key from the page's profile and runs it as a click on the
/// extension's button: its popup opens, the key again closes it, and an action without a popup runs
/// (`action.onClicked`). A key changed at dew://extensions/shortcuts counts at once. The extension's named commands stay
/// Chromium's: Dew passes their keys on to the page.
///
/// Keys go through the pipeline with the window's own focus snapshot (what a real key there gets), so the test needs no
/// foreground.
extension UISuites {
  func addExtensionActionKeyTests(_ s: E2ESuite) {
    s.test("extensions: an extension's Activate the extension key opens its popup and closes it, runs a popup-less action, and follows a key set at dew://extensions/shortcuts",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let extensions = try ctx.unwrap(app.extensions, "extensions")
      let model = extensions.model
      try ctx.requireExtensionActionPatch()

      let ids = try await ctx.workspace(d, "Action key", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let workspace = try ctx.unwrap(UUID(uuidString: ids.ws), "workspace id")
      await d.e2eSelectWorkspace(id: ids.ws)
      try await ctx.clickSettledRow(d, w, ids["a"])
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: ids["a"]), "tab id")), "tab")
      try await ctx.waitUntil("the page loaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }
      let page = try ctx.unwrap(app.runtime.browser(for: tab), "the page's browser")

      @MainActor func loaded(_ folder: String, _ name: String) async throws -> ExtensionInfo {
        await ctx.engine.extensions.refresh()
        let info: ExtensionInfo
        if let e = ctx.engine.extensions.installed.first(where: { $0.name == name }) {
          info = e
        } else {
          let id = try await ctx.engine.extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/\(folder)"))
          await ctx.engine.extensions.refresh()
          info = try ctx.unwrap(ctx.engine.extensions.installed.first { $0.id == id }, "\(name) loaded (\(id))")
        }
        try await ctx.waitUntil("Dew lists \(name)", timeout: 10) { model.info(info.id) != nil }
        model.move(info.id, to: .global, from: workspace)
        return info
      }
      let popupKey = try await loaded("action-key", "Dew E2E Action Key")
      let clickKey = try await loaded("action-key-click", "Dew E2E Action Key Click")
      await model.syncChromeEnabledState(for: workspace)
      ctx.onCleanup {
        if extensions.popup != nil { extensions.closePopup() }
        Task { @MainActor in
          for id in [popupKey.id, clickKey.id] { try? await ctx.engine.extensions.uninstall(id) }
        }
      }

      /// `key` with ⌥⇧ as a real key-down and key-up in the window, with what has the keyboard there now.
      @MainActor func press(_ key: Character) -> (KeyDispatch, KeyboardFocusSnapshot) {
        let code = USKeyLayout.keyCode(for: key) ?? 0
        let mods: ShortcutModifiers = [.option, .shift]
        let now = ProcessInfo.processInfo.systemUptime
        let snapshot = system.resolver.snapshot(for: w)
        let typed = String(key).uppercased()
        let dispatch = system.pipeline.handleKeyDown(KeyEvent(keyCode: code, modifiers: mods, characters: typed, timestamp: now), snapshot: snapshot)
        _ = system.pipeline.handleKeyUp(KeyEvent(keyCode: code, modifiers: mods, characters: typed, timestamp: now + 0.05), snapshot: snapshot)
        return (dispatch, snapshot)
      }
      /// The keyboard in the page.
      @MainActor func focusPage() throws {
        let center = NSPoint(x: page.view.bounds.midX, y: page.view.bounds.midY)
        let hit = try ctx.unwrap(page.view.hitTest(page.view.convert(center, to: page.view.superview)), "the page's view")
        w.makeFirstResponder(hit)
      }
      @MainActor func shortcut(_ key: Character) -> Shortcut { Shortcut(key, [.option, .shift]) }

      try await ctx.step("Dew reads the keys Chrome gave the extensions: their action keys, not the named command's") {
        try await ctx.waitUntil("both action keys read from the page's profile", timeout: 10) {
          Set(extensions.actionShortcuts) == [ExtensionActionShortcut(extensionID: popupKey.id, shortcut: shortcut("y")),
                                              ExtensionActionShortcut(extensionID: clickKey.id, shortcut: shortcut("g"))]
        }
      }

      try await ctx.step("the key with the page's keyboard opens the popup, as a click on its button does") {
        try focusPage()
        let (dispatch, snapshot) = press("y")
        ctx.expect(snapshot.isWebContent, "the page had the keyboard", "\(snapshot.responder)")
        ctx.expectEqual(dispatch, .consume, "Dew took ⌥⇧Y from the page")
        try await ctx.waitUntil("its popup is open", timeout: 15) {
          extensions.popup?.extensionID == popupKey.id && extensions.popup?.handle != nil
        }
        let popup = try ctx.unwrap(extensions.popup?.handle, "the popup's page")
        _ = try await ctx.waitForJS(popup, "document.readyState === 'complete' && !!document.getElementById('state')", timeout: 10)
        await ctx.sleep(1.5)
        _ = ctx.capture(w, "extension-action-key-popup")
      }

      try await ctx.step("the key again closes it, with only the window focused (as an open popup can leave it)") {
        w.makeFirstResponder(nil)
        let (dispatch, snapshot) = press("y")
        ctx.expectEqual(snapshot.responder, .window, "the window had the keyboard")
        ctx.expectEqual(dispatch, .consume, "Dew took ⌥⇧Y")
        try await ctx.waitUntil("its popup closed", timeout: 5) { extensions.popup == nil }
      }

      try await ctx.step("the named command's key goes on to the page (Chromium runs those)") {
        try focusPage()
        ctx.expectEqual(press("p").0, .passThrough, "⌥⇧P, the extension's ping command, is the page's")
        ctx.expect(extensions.popup == nil, "no popup from it")
      }

      try await ctx.step("a popup-less action runs (action.onClicked)") {
        guard extensions.controller.reportsActionChanges else {
          ctx.log("this engine doesn't read action state (no Chromium patch 0013): the click's badge isn't checked")
          return
        }
        try focusPage()
        ctx.expectEqual(press("g").0, .consume, "Dew took ⌥⇧G")
        try await ctx.waitUntil("its action ran once (its badge counts it)", timeout: 10) {
          extensions.controller.actionState(clickKey.id, for: page)?.badgeText == "1"
        }
        ctx.expect(extensions.popup == nil, "no popup for it")
      }

      try await ctx.step("a key set at dew://extensions/shortcuts counts at once; the old one is the page's again") {
        let script = """
          new Promise((resolve) => chrome.developerPrivate.updateExtensionCommand(
            {extensionId: \(ctx.jsString(popupKey.id)), commandName: '_execute_action', keybinding: 'Alt+Shift+U'},
            () => resolve(chrome.runtime.lastError ? chrome.runtime.lastError.message : 'ok')))
          """
        let answer = try await extensions.controller.evaluateInManagementPage(script)
        ctx.expectEqual(answer, "\"ok\"", "Chrome took the new key")
        try await ctx.waitUntil("Dew reads the new key", timeout: 5) {
          extensions.actionShortcuts.contains(ExtensionActionShortcut(extensionID: popupKey.id, shortcut: shortcut("u")))
        }
        try focusPage()
        ctx.expectEqual(press("y").0, .passThrough, "⌥⇧Y is the page's now")
        ctx.expectEqual(press("u").0, .consume, "⌥⇧U opens it")
        try await ctx.waitUntil("its popup is open from the new key", timeout: 15) { extensions.popup?.extensionID == popupKey.id }
        extensions.closePopup()
      }

      try await ctx.step("keys delivered to the window: the action key opens the popup, the named command reaches the extension") {
        try focusPage()
        await E2EInput.press("u", modifiers: [.option, .shift], in: w)
        try await ctx.waitUntil("its popup is open from a delivered key", timeout: 15) { extensions.popup?.extensionID == popupKey.id }
        extensions.closePopup()
        try await ctx.waitUntil("closed", timeout: 5) { extensions.popup == nil }
        guard extensions.controller.reportsActionChanges else { return }
        try focusPage()
        await E2EInput.press("p", modifiers: [.option, .shift], in: w)
        try await ctx.waitUntil("its ping command ran in Chromium (its badge says so)", timeout: 10) {
          extensions.controller.actionState(popupKey.id, for: page)?.badgeText == "cmd"
        }
        ctx.expect(extensions.popup == nil, "no popup from the named command")
      }

      try await ctx.step("off in this workspace, its key does nothing and goes to the page") {
        model.move(popupKey.id, to: .disabled, from: workspace)
        await model.syncChromeEnabledState(for: workspace)
        try focusPage()
        ctx.expectEqual(press("u").0, .passThrough, "⌥⇧U with the extension off")
        ctx.expect(extensions.popup == nil, "no popup")
      }
    }
  }
}
