import AppKit
import DewCore

/// Magic theme: the palette follows the displayed page's sampled top colour as soon as the engine reports it. The
/// sample is taken after the page shows, so a page without `<meta name="theme-color">` must not have to wait for a tab
/// switch (the palette used to be re-applied only on theme-colour changes and tab switches).
extension UISuites {
  func addMagicPaletteTests(_ s: E2ESuite) {
    s.test("magic: the palette takes a page's sampled top colour without a tab switch",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previous = app.preferences.colorScheme
      app.preferences.colorScheme = .magic
      defer { app.preferences.colorScheme = previous }
      let ids = try await ctx.workspace(d, "Magic", tree: [("t", [])], urls: [try ctx.fixture("/theme/none.html")])
      try await ctx.clickRow(d, w, ids["t"])
      // No further switches or clicks: the sample (after load / after show) has to reach the palette by itself.
      try await ctx.waitUntil("palette has the page's sampled top colour (#ffcc00)", timeout: 8) {
        guard let top = app.palette.appliedPage?.sampledTop else { return false }
        return abs(top.r - 1) < 0.08 && abs(top.g - 0.8) < 0.08 && top.b < 0.3
      }
    }
  }
}
