#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Look (design rules G9, G17): the surfaces wearing the shared panel and card shadows, light and dark, one capture
/// each, for before/after comparisons. The page card's levitation (`CardLevitationShadow`), the floating sidebar over
/// the page (`FloatingSidebarShadow`), Lazy Search with a fixed query (`PressedGlassPanelShadow`), a list picker and
/// the sign-in modal (`glassPanelShadow()`), and the signed-out window's card at rest, the intro's card, whose app
/// preview keeps the intro's frozen shadow (design rule X8: the same before and after). Each surface's frame in the
/// window goes into `shadow-look-frames.json` (points, top-left origin, with the capture's scale), so crops follow each
/// card's own edges. Explicit only.
final class ShadowLookProbe: E2ESuiteProvider {
  /// What Lazy Search shows: a fixed query, so both runs list the same rows (no clipboard row, no history).
  static let query = "theme"

  override func suites() -> [E2ESuite] {
    [E2ESuite("shadow-look", explicitOnly: true) { s in
      s.test("every surface with a panel or card shadow", timeout: 300,
             requires: [.shellDriver, .commandDriver, .fixtures, .realEngine, .captures]) { ctx in
        if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        let layout = app.layout
        let ids = try await ctx.workspace(d, "Shadows", tree: [("a", []), ("b", [])])
        let tabID = try ctx.unwrap(ids["a"], "tab")
        try await ctx.clickRow(d, w, tabID)
        try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
        let content = try ctx.unwrap(w.contentView, "content view")
        await E2EInput.move(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
        let (scheme, floating, shown) = (app.colorScheme, layout.leftPanelFloatingEnabled, layout.showLeftPanel)
        var frames: [String: [Double]] = [:]
        ctx.onCleanup {
          env.modals.dismiss()
          app.setLeftPanel(showing: shown, floating: floating)
          app.colorScheme = scheme
        }
        /// Captures the window light and dark; `card` (window coordinates) is the surface's frame, recorded per capture.
        @MainActor func shoot(_ name: String, settle: TimeInterval = 1, card: @MainActor () -> NSRect?) async {
          for dark in [false, true] {
            app.colorScheme = dark ? .dark : .light
            await ctx.sleep(settle)
            let file = "\(name)-\(dark ? "dark" : "light")"
            guard let image = ctx.capture(w, "shadow-look/\(file)") else { continue }
            if let rect = card() {
              let scale = Double(image.width) / Double(w.frame.width)
              frames[file] = [rect.minX, w.frame.height - rect.maxY, rect.width, rect.height, scale].map { Double($0) }
            } else {
              ctx.log("shadow-look: no frame for \(file)")
            }
          }
        }
        let browser = try ctx.unwrap(d.e2eBrowser(tabID: tabID), "browser")

        // The page card at rest, the sidebar docked.
        await shoot("page-card") { browser.view.superview.map { $0.convert($0.bounds, to: nil) } }

        // The floating sidebar over the page, revealed as the edge hover does.
        app.setLeftPanel(showing: false, floating: true)
        await ctx.sleep(1)
        withAppAnimation(.fastSnap) { layout.showLeftPanel = true }
        app.updateMouseShield()
        try await ctx.waitUntil("the floating panel shows", timeout: 3) {
          (E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true)?.maxX ?? 0) > 0
        }
        await shoot("floating-sidebar") { E2EViewFrames.frame("sidebar", in: w) }
        app.setLeftPanel(showing: shown, floating: floating)
        await ctx.sleep(1)

        // Lazy Search with a fixed query, once its rows have settled (the same count twice in a row).
        env.modals.present(.lazySearch(LazySearchRequest()))
        try await ctx.waitUntil("Lazy Search open", timeout: 3) { app.commandSystem?.currentLazySearchModel != nil }
        try await ctx.waitUntil("the field has the keys", timeout: 3) { w.firstResponder is NSTextView }
        let model = try ctx.unwrap(app.commandSystem?.currentLazySearchModel, "Lazy Search")
        let editor = try ctx.unwrap(w.firstResponder as? NSTextView, "the field editor")
        editor.insertText(Self.query, replacementRange: editor.selectedRange())
        try await ctx.waitUntil("the query is in", timeout: 3) { model.searchText == Self.query }
        var last = -1, steady = 0
        try await ctx.waitUntil("its rows settle", timeout: 8, poll: 0.25) {
          let count = model.flatOptions.count
          steady = count == last && count > 0 ? steady + 1 : 0
          last = count
          return steady >= 3
        }
        ctx.log("shadow-look: Lazy Search '\(Self.query)' lists \(last) rows")
        await shoot("lazy-search") { E2EViewFrames.frame("lazySearch.card", in: w) }
        env.modals.dismiss()
        await ctx.sleep(0.6)

        // A list picker (Move to workspace), a command modal on `glassPanelShadow()`.
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        env.modals.present(.workspaceMoveView(.tab(tab)))
        await shoot("list-picker") { E2EViewFrames.frame("glassPanel.shadow", in: w) }
        env.modals.dismiss()
        await ctx.sleep(0.6)

        // The sign-in modal, a command modal on `glassPanelShadow()`.
        env.modals.present(.signIn)
        await shoot("sign-in-modal", settle: 1.6) { E2EViewFrames.frame("glassPanel.shadow", in: w) }
        env.modals.dismiss()
        await ctx.sleep(0.6)

        // The signed-out window's card at rest (the intro's card, no intro playing), as the settings sweep shows it: its
        // app preview keeps the intro's shadow, so it is the same before and after.
        let backend = try E2EDew.backend(ctx)
        let (gate, onboarding, frame) = (app.enforcesAccountGate, app.onboarding, w.frame)
        ctx.onCleanup {
          app.enforcesAccountGate = gate
          app.onboarding = onboarding
          backend.account.resetSignIn()
          backend.account.logOut()
          w.setFrame(frame, display: true)
          app.refreshDisplayedTabs(immediately: true)
        }
        backend.account.logOut()
        app.onboarding = nil
        app.enforcesAccountGate = true
        try await ctx.waitUntil("the signed-out card at rest", timeout: 12) { UIAnchors.frame("signin.welcomeReady", in: w) != nil }
        await shoot("welcome-card", settle: 1.2) { UIAnchors.frame("signin.welcomeWindow", in: w) }

        if let json = try? JSONSerialization.data(withJSONObject: frames, options: [.prettyPrinted, .sortedKeys]) {
          ctx.attach(json, name: "shadow-look-frames.json")
        }
      }
    }]
  }
}
