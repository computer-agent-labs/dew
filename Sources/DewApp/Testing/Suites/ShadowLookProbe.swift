import AppKit
import DewCore

/// Look (design rules G9, G17): the surfaces wearing the shared panel and card shadows, light and dark, one capture each,
/// for before/after comparisons. The page card's levitation (`CardLevitationShadow`), the floating sidebar over the page
/// (`FloatingSidebarShadow`), Lazy Search (`PressedGlassPanelShadow`), a list picker and the sign-in modal
/// (`glassPanelShadow()`), and the signed-out window's card at rest, the intro's card, whose app preview keeps the
/// intro's frozen shadow (the same before and after). Explicit only.
final class ShadowLookProbe: E2ESuiteProvider {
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
        ctx.onCleanup {
          env.modals.dismiss()
          app.setLeftPanel(showing: shown, floating: floating)
          app.colorScheme = scheme
        }
        @MainActor func shoot(_ name: String, settle: TimeInterval = 1) async {
          for dark in [false, true] {
            app.colorScheme = dark ? .dark : .light
            await ctx.sleep(settle)
            ctx.capture(w, "shadow-look/\(name)-\(dark ? "dark" : "light")")
          }
        }

        // The page card at rest, the sidebar docked.
        await shoot("page-card")

        // The floating sidebar over the page, revealed as the edge hover does.
        app.setLeftPanel(showing: false, floating: true)
        await ctx.sleep(1)
        withAppAnimation(.fastSnap) { layout.showLeftPanel = true }
        app.updateMouseShield()
        try await ctx.waitUntil("the floating panel shows", timeout: 3) {
          (E2EViewFrames.frame("sidebar", in: w, pastLeftEdge: true)?.maxX ?? 0) > 0
        }
        await shoot("floating-sidebar")
        app.setLeftPanel(showing: shown, floating: floating)
        await ctx.sleep(1)

        // Lazy Search.
        env.modals.present(.lazySearch(LazySearchRequest()))
        try await ctx.waitUntil("Lazy Search open", timeout: 3) { app.commandSystem?.currentLazySearchModel != nil }
        await shoot("lazy-search")
        env.modals.dismiss()
        await ctx.sleep(0.6)

        // A list picker (Move to workspace), a command modal on `glassPanelShadow()`.
        let tab = try ctx.unwrap(UUID(uuidString: tabID), "tab id")
        env.modals.present(.workspaceMoveView(.tab(tab)))
        await shoot("list-picker")
        env.modals.dismiss()
        await ctx.sleep(0.6)

        // The sign-in modal, a command modal on `glassPanelShadow()`.
        env.modals.present(.signIn)
        await shoot("sign-in-modal", settle: 1.6)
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
        await shoot("welcome-card", settle: 1.2)
      }
    }]
  }
}
