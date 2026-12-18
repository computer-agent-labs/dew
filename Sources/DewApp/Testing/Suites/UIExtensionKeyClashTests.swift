#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// An extension's In Chromium key that is also one of Dew's shortcuts (`ExtensionKeyClashes.swift`): Dew keeps the key
/// over a page, so the extension's command runs only while the person types in the page. Set at dew://extensions/shortcuts, the clash is told once
/// by a toast whose Show opens Settings › Shortcuts on the clashing rows, where Dew's row names the extension's command;
/// gone once either side changes, and not told when Dew's side makes it.
///
/// Keys are delivered to the window (`E2EInput.press`), which needs no foreground.
extension UISuites {
  func addExtensionKeyClashTests(_ s: E2ESuite) {
    s.test("extensions: an extension's key that is also Dew's is told once by a toast, named on Dew's row in Settings › Shortcuts, and gone when either key changes",
           timeout: 150, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let env = system.env
      let extensions = try ctx.unwrap(app.extensions, "extensions")
      let model = extensions.model
      try ctx.requireExtensionActionPatch()
      let savedSettings = env.settings.settings
      let appearance = NSApp.appearance

      let ids = try await ctx.workspace(d, "Key clash", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let workspace = try ctx.unwrap(UUID(uuidString: ids.ws), "workspace id")
      await d.e2eSelectWorkspace(id: ids.ws)
      try await ctx.clickSettledRow(d, w, ids["a"])
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: ids["a"]), "tab id")), "tab")
      try await ctx.waitUntil("the page loaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }
      let page = try ctx.unwrap(app.runtime.browser(for: tab), "the page's browser")

      await ctx.engine.extensions.refresh()
      let info: ExtensionInfo
      if let e = ctx.engine.extensions.installed.first(where: { $0.name == "Dew E2E Action Key" }) {
        info = e
      } else {
        let id = try await ctx.engine.extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/action-key"))
        await ctx.engine.extensions.refresh()
        info = try ctx.unwrap(ctx.engine.extensions.installed.first { $0.id == id }, "the fixture loaded (\(id))")
      }
      try await ctx.waitUntil("Dew lists it", timeout: 10) { model.info(info.id) != nil }
      model.move(info.id, to: .global, from: workspace)
      await model.syncChromeEnabledState(for: workspace)
      ctx.onCleanup {
        env.modals.dismiss()
        env.settings.settings = savedSettings
        NSApp.appearance = appearance
        for toast in app.toasts.toasts where toast.id == "extension.keyClash" { app.toasts.dismiss(id: toast.id) }
        Task { @MainActor in try? await ctx.engine.extensions.uninstall(info.id) }
      }

      /// Sets the ping command's key as dew://extensions/shortcuts does.
      @MainActor func setPingKey(_ keybinding: String, global: Bool = false) async throws {
        var script = """
          new Promise((resolve) => chrome.developerPrivate.updateExtensionCommand(
            {extensionId: \(ctx.jsString(info.id)), commandName: 'ping', keybinding: \(ctx.jsString(keybinding))},
            () => resolve(chrome.runtime.lastError ? chrome.runtime.lastError.message : 'ok')))
          """
        if global {
          script = """
            new Promise((resolve) => chrome.developerPrivate.updateExtensionCommand(
              {extensionId: \(ctx.jsString(info.id)), commandName: 'ping', scope: 'GLOBAL'},
              () => resolve(chrome.runtime.lastError ? chrome.runtime.lastError.message : 'ok')))
            """
        }
        let answer = try await extensions.controller.evaluateInManagementPage(script)
        ctx.expectEqual(answer, "\"ok\"", "Chrome took \(global ? "Global" : keybinding)")
      }
      let dewKey = Shortcut("d", [.option, .shift])
      @MainActor func clash() -> ExtensionShortcutClash? { extensions.keyClashes.first { $0.extensionID == info.id } }
      @MainActor func toast() -> Toast? { app.toasts.toasts.first { $0.id == "extension.keyClash" } }
      /// The texts of the labels in the window, Settings' rows among them.
      @MainActor func labels(_ view: NSView? = nil) -> [String] {
        let view = view ?? w.contentView
        guard let view else { return [] }
        return ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap { labels($0) }
      }
      @MainActor func focusPage() throws {
        let center = NSPoint(x: page.view.bounds.midX, y: page.view.bounds.midY)
        let hit = try ctx.unwrap(page.view.hitTest(page.view.convert(center, to: page.view.superview)), "the page's view")
        w.makeFirstResponder(hit)
      }
      @MainActor func capturesInBothLooks(_ name: String) async {
        for (look, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
          NSApp.appearance = NSAppearance(named: look)
          await ctx.sleep(0.8)
          _ = ctx.capture(w, "\(name)-\(suffix)")
        }
        NSApp.appearance = appearance
      }

      env.settings.settings.shortcutPreference = .preferWebsiteInFocusMode
      ctx.expectEqual(env.commandTakingKeyOverPage(dewKey)?.id, .doneSideSubPages, "⌥⇧D is Dew's Close all side subpages")
      for toast in app.toasts.toasts where toast.id == "extension.keyClash" { app.toasts.dismiss(id: toast.id) }

      try await ctx.step("the ping command set to Dew's ⌥⇧D at dew://extensions/shortcuts: a clash, told by a toast") {
        try await setPingKey("Alt+Shift+D")
        try await ctx.waitUntil("Dew finds the clash", timeout: 10) { clash() != nil }
        let found = try ctx.unwrap(clash(), "the clash")
        ctx.expectEqual(found.dewCommand, .doneSideSubPages, "with Close all side subpages")
        ctx.expectEqual(found.name, "Dew E2E Action Key: Ping", "named as dew://extensions/shortcuts names it")
        try await ctx.waitUntil("its toast", timeout: 5) { toast() != nil }
        let shown = try ctx.unwrap(toast(), "the toast")
        ctx.expectEqual(shown.title, "⌥⇧D is a Dew shortcut", "the toast's title")
        ctx.expectEqual(shown.text, "Dew E2E Action Key's Ping shares these keys. Change it in dew://extensions/shortcuts or Settings.", "its text")
        ctx.expectEqual(shown.action?.title, "Show", "its button")
        app.toasts.update(id: shown.id) { $0.sticky = true }
        try await ctx.waitUntil("the toast is on screen", timeout: 3) { E2EViewFrames.frame("toast.\(shown.id)", in: w) != nil }
        await ctx.sleep(0.4)
        await capturesInBothLooks("extension-key-clash-toast")
      }

      try await ctx.step("over the page Dew's command runs and the extension's doesn't; typing in the page's field, the extension's does") {
        guard extensions.controller.reportsActionChanges else {
          ctx.log("this engine doesn't read action state (no Chromium patch 0013): the extension's badge isn't checked")
          return
        }
        @MainActor func badge() -> String? { extensions.controller.actionState(info.id, for: page)?.badgeText }
        try focusPage()
        await E2EInput.press("d", modifiers: [.option, .shift], in: w)
        try await ctx.waitUntil("Dew ran Close all side subpages", timeout: 5) { env.lastExecutedCommandID == .doneSideSubPages }
        let ran = await ctx.poll(timeout: 2) { badge() == "cmd" }
        ctx.expect(!ran, "the extension's ping didn't run", "badge \(badge() ?? "none")")
        _ = try await ctx.js(page, "(() => { const f = document.createElement('input'); f.id = 'clash-field'; document.body.prepend(f); f.focus(); return true })()")
        try focusPage()
        _ = try await ctx.js(page, "document.getElementById('clash-field').focus()")
        try await ctx.waitUntil("the page's field has the keyboard", timeout: 5) { system.resolver.snapshot(for: w).editableFocused }
        await E2EInput.press("d", modifiers: [.option, .shift], in: w)
        let typed = await ctx.poll(timeout: 3) { badge() == "cmd" }
        ctx.expect(typed, "typing in the page's field, ⌥⇧D runs the extension's ping (so the toast says the keys are shared)", "badge \(badge() ?? "none")")
        _ = try await ctx.js(page, "document.getElementById('clash-field').remove()")
      }

      try await ctx.step("its Show opens Settings › Shortcuts on the clashing rows, the clash named on Dew's row") {
        let shown = try ctx.unwrap(toast(), "the toast")
        shown.action?.perform()
        app.toasts.dismiss(id: shown.id)
        let row = "preferences.shortcuts.clash.\(CommandID.doneSideSubPages.rawValue)"
        try await ctx.waitUntil("Close all side subpages' row names the extension", timeout: 5) { UIAnchors.frame(row, in: w) != nil }
        let texts = labels()
        ctx.expect(texts.contains("Same keys as Dew E2E Action Key: Ping"), "the row's clash line", texts.filter { $0.hasPrefix("Same keys") }.joined(separator: " | "))
        ctx.expect(texts.contains("Clear filter"), "the clashing rows only (Show conflicts on)", "")
        ctx.expect(texts.contains { $0.hasSuffix("share keys.") || $0.hasSuffix("shares its keys.") }, "counted with the clashes", "")
        let visible = UIAnchors.ids(prefix: "preferences.shortcuts.row.", in: w)
        ctx.expect(visible.contains("preferences.shortcuts.row.\(CommandID.doneSideSubPages.rawValue)"), "its row shows", "\(visible.count) rows")
        await capturesInBothLooks("extension-key-clash-settings")
        env.modals.dismiss()
      }

      try await ctx.step("Always the website: the page and the extension have the key first, so no clash; back to the default, it's back, not told again") {
        env.settings.settings.shortcutPreference = .preferWebsite
        try await ctx.waitUntil("no clash", timeout: 5) { clash() == nil }
        env.settings.settings.shortcutPreference = .preferWebsiteInFocusMode
        try await ctx.waitUntil("the clash again", timeout: 5) { clash() != nil }
        let toasted = await ctx.poll(timeout: 1.5) { toast() != nil }
        ctx.expect(!toasted, "a clash Dew's side made isn't told", "")
      }

      try await ctx.step("on dew://extensions/shortcuts in front, the clash is a line under Ping naming Dew's command, with no toast, gone once Ping's key changes") {
        let url = try ctx.unwrap(URL(string: "dew://extensions/shortcuts"), "the address")
        app.runtime.navigate(tab, to: url)
        _ = try await ctx.waitForJS(page, "location.host === 'extensions' && location.pathname === '/shortcuts' && !!document.querySelector('extensions-manager')", timeout: 10)
        try await setPingKey("Alt+Shift+P")
        try await ctx.waitUntil("no clash", timeout: 10) { clash() == nil }
        for toast in app.toasts.toasts where toast.id == "extension.keyClash" { app.toasts.dismiss(id: toast.id) }
        let lines = """
          (() => { const roots = (r, o) => { o.push(r); for (const e of r.querySelectorAll('*')) if (e.shadowRoot) roots(e.shadowRoot, o); return o; };
            return roots(document, []).flatMap((r) => [...r.querySelectorAll('.dew-key-clash')]).map((e) => e.textContent).join('|'); })()
          """
        // The key boxes tinted red: the clashing command's alone.
        let tinted = """
          (() => { const roots = (r, o) => { o.push(r); for (const e of r.querySelectorAll('*')) if (e.shadowRoot) roots(e.shadowRoot, o); return o; };
            return roots(document, []).flatMap((r) => [...r.querySelectorAll('.command-entry')])
              .filter((e) => { const i = e.querySelector('cr-shortcut-input'); return !!i && !!i.style.getPropertyValue('--color-textfield-filled-background'); })
              .map((e) => e.querySelector('select[data-extension-id]')?.dataset.commandName).join(' '); })()
          """
        let inputs = """
          (() => { const roots = (r, o) => { o.push(r); for (const e of r.querySelectorAll('*')) if (e.shadowRoot) roots(e.shadowRoot, o); return o; };
            return roots(document, []).flatMap((r) => [...r.querySelectorAll('.command-entry select[data-extension-id]')])
              .map((e) => e.dataset.extensionId + ':' + e.dataset.commandName).join(' '); })()
          """
        try await setPingKey("Alt+Shift+D")
        try await ctx.waitUntil("the clash again", timeout: 10) { clash() != nil }
        let line = "Same keys as Dew: \(env.commandTitle(for: .doneSideSubPages) ?? "")"
        do {
          _ = try await ctx.waitForJS(page, "\(lines) === \(ctx.jsString(line))", timeout: 10)
        } catch {
          ctx.log("the page's shortcut inputs: \(String(describing: try? await ctx.js(page, inputs))); lines: \(String(describing: try? await ctx.js(page, lines)))")
          throw error
        }
        let toasted = await ctx.poll(timeout: 1.5) { toast() != nil }
        ctx.expect(!toasted, "no toast while dew://extensions/shortcuts is in front: its line says it", "")
        // The page draws a key set elsewhere (here: the hidden management page) at its next load; loaded again, its
        // line comes back with it.
        _ = try await ctx.js(page, "location.reload(), true")
        _ = try await ctx.waitForJS(page, "!!document.querySelector('extensions-manager') && \(lines) === \(ctx.jsString(line))", timeout: 10)
        let tintedBoxes = try await ctx.js(page, tinted).string
        ctx.expectEqual(tintedBoxes, "ping", "only Ping's key box is tinted")
        await capturesInBothLooks("extension-key-clash-page")
        try await setPingKey("Alt+Shift+P")
        _ = try await ctx.waitForJS(page, "\(lines) === '' && \(tinted) === ''", timeout: 10)
        try await setPingKey("Alt+Shift+D")
        try await ctx.waitUntil("the clash again", timeout: 10) { clash() != nil }
      }

      try await ctx.step("made Global, the key is the extension's from any app: no clash") {
        try await setPingKey("", global: true)
        try await ctx.waitUntil("no clash", timeout: 10) { clash() == nil }
      }

      try await ctx.step("back to its own ⌥⇧P: no clash, no toast") {
        try await setPingKey("Alt+Shift+P")
        await ctx.sleep(1)
        ctx.expect(clash() == nil, "no clash at ⌥⇧P", "")
        ctx.expect(toast() == nil, "no toast", "")
      }
    }
  }
}
