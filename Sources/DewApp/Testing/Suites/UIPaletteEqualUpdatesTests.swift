import AppKit
import DewCore

/// A palette update whose outputs come out the same as the current ones writes no
/// state, so the shell doesn't re-render. In Magic, a page with a dark colour of its own gives the same palette on a light
/// and a dark Mac: switching the Mac's appearance runs no root body. `DEW_PALETTE_WRITE_ALWAYS=1` (or `DEW_PEEK_IN_ROOT=1`
/// and the switches below it, the ladder) rewrites the outputs as before: run both arms. Counters are a provisional
/// diagnostic, never a score.
extension UISuites {
  func addPaletteEqualUpdatesTests(_ s: E2ESuite) {
    s.test("palette: light ↔ dark on a page with its own dark colour leaves the palette as it is and doesn't re-render the root",
           timeout: 60, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let always = AppState.paletteWritesAlways
      ctx.log(always ? "DEW_PALETTE_WRITE_ALWAYS=1 (or a later switch of the ladder): every update rewrites the palette"
                     : "equal updates write nothing")
      let previousSetting = app.preferences.colorScheme
      let previousAppearance = NSApp.appearance
      ctx.onCleanup {
        NSApp.appearance = previousAppearance
        app.colorScheme = previousSetting
      }
      app.colorScheme = .magic
      let ids = try await ctx.workspace(d, "Palette", tree: [("t", [])], urls: [try ctx.fixture("/theme/night.html")])
      let id = try ctx.unwrap(ids["t"], "tab id")
      try await ctx.clickRow(d, w, id)
      _ = try await ctx.readyBrowser(d, w, id)
      try await ctx.waitUntil("the palette takes the page's dark colour (#14161c)", timeout: 8) {
        guard let top = app.palette.appliedPage?.sampledTop ?? app.palette.appliedPage?.themeColor else { return false }
        return top.r < 0.15 && top.g < 0.15 && top.b < 0.15 && app.palette.preferredColorScheme == .dark
      }
      await ctx.sleep(0.8)   // the band and frame colours settle
      let scheme = app.palette.preferredColorScheme
      let background = app.palette.background, accent = app.palette.accent

      let startDark = app.palette.systemIsDark
      for (name, dark) in [("flip", !startDark), ("back", startDark)] {
        let (bodies, layouts) = (RootView.bodies, SidebarCellCounters.rootLayouts)
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        try await ctx.waitUntil("the palette has the Mac's appearance (\(name): \(dark ? "dark" : "light"))", timeout: 3) {
          app.palette.systemIsDark == dark
        }
        await ctx.sleep(0.5)
        let rootBodies = RootView.bodies - bodies
        let rootLayouts = SidebarCellCounters.rootLayouts - layouts
        ctx.metric("palette_equal.appearance_\(name).root_bodies", Double(rootBodies), unit: "count")
        ctx.metric("palette_equal.appearance_\(name).root_layouts", Double(rootLayouts), unit: "count")
        ctx.log("appearance \(name) (\(always ? "always written" : "equal skipped")): \(rootBodies) root bodies, \(rootLayouts) root layouts")
        ctx.expect(app.palette.preferredColorScheme == scheme, "the page's colour keeps the window's appearance (\(name))",
                   "\(String(describing: app.palette.preferredColorScheme)) was \(String(describing: scheme))")
        if !always {
          ctx.expect(rootBodies == 0, "an appearance change with the same palette doesn't re-render the root (\(name))",
                     "\(rootBodies) root bodies")
          ctx.expect(app.palette.background == background && app.palette.accent == accent,
                     "the palette's colours weren't written again (\(name))")
        }
      }
    }
  }
}
