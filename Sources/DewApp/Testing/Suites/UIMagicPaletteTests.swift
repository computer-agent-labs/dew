#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Magic theme: the palette follows the displayed page's sampled top colour as soon as the engine reports
/// it. The sample is taken after the page shows, so a page without `<meta name="theme-color">` must not have to wait
/// for a tab switch or a theme-colour change.
extension UISuites {
  func addMagicPaletteTests(_ s: E2ESuite) {
    s.test("magic: the palette takes a page's sampled top colour without a tab switch",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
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
    s.test("magic: app appearance reaches existing and newly created profiles", requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previous = app.preferences.colorScheme
      defer { app.colorScheme = previous }
      app.colorScheme = .magic
      let ids = try await ctx.workspace(d, "Appearance audit", tree: [("t", [])], urls: [try ctx.fixture("/theme/none.html")])
      let id = try ctx.unwrap(ids["t"], "tab id")
      await d.e2eSelectTab(id: id)
      let browser = try await ctx.readyBrowser(d, w, id)
      let systemDark = try await browser.evaluateJavaScript("matchMedia('(prefers-color-scheme: dark)').matches")
      let profiles: [ProfileKind] = [.shared, .isolated(id: "magic-existing"), .incognito(id: "magic-existing")]
      var existing: [E2EBrowser] = []
      for profile in profiles {
        existing.append(try await ctx.openBrowser(try ctx.fixture("/theme/none.html"), profile: profile, foreground: false))
      }
      for setting in [ColorSchemeSetting.light, .dark, .system, .magic] {
        app.colorScheme = setting
        let expected = setting == .light ? "false" : setting == .dark ? "true" : systemDark
        try await ctx.waitUntil("shell page follows \(setting)", timeout: 5) {
          (try? await browser.evaluateJavaScript("matchMedia('(prefers-color-scheme: dark)').matches")) == expected
        }
        if setting == .light || setting == .dark {
          try await ctx.waitUntil("native window follows \(setting)", timeout: 5) {
            w.effectiveAppearance.isDark == (setting == .dark)
          }
          ctx.expect(w.effectiveAppearance.isDark == (setting == .dark), "native UI follows \(setting)")
        }
        for page in existing {
          try await ctx.waitUntil("loaded \(page.handle.profile) follows \(setting)", timeout: 5) {
            (try? await page.handle.evaluateJavaScript("matchMedia('(prefers-color-scheme: dark)').matches")) == expected
          }
        }
        for profile in [ProfileKind.shared, .isolated(id: "magic-new-\(setting)"), .incognito(id: "magic-new-\(setting)")] {
          let page = try await ctx.openBrowser(try ctx.fixture("/theme/none.html"), profile: profile, foreground: false)
          let actual = try await page.handle.evaluateJavaScript("matchMedia('(prefers-color-scheme: dark)').matches")
          ctx.expect(actual == expected, "new \(profile) follows \(setting)", actual ?? "nil")
          page.handle.close(force: true)
          page.host.close()
        }
      }
    }
    s.test("magic: effective app appearance updates the system input", requires: [.shellDriver]) { ctx in
      let (_, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previous = NSApp.appearance
      let previousSetting = app.preferences.colorScheme
      app.colorScheme = .magic
      defer { NSApp.appearance = previous; app.colorScheme = previousSetting }
      let expectedDark = !app.palette.systemIsDark
      NSApp.appearance = NSAppearance(named: expectedDark ? .darkAqua : .aqua)
      await ctx.sleep(0.8)
      ctx.log("NSApp.effectiveAppearance.isDark=\(NSApp.effectiveAppearance.isDark) palette.systemIsDark=\(app.palette.systemIsDark)")
      ctx.expect(NSApp.effectiveAppearance.isDark == expectedDark, "appearance change was applied")
      ctx.expect(app.palette.systemIsDark == expectedDark, "Magic system input updates")
    }
    s.test("magic: header and site theme changes replace or clear the sampled top", requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previous = app.preferences.colorScheme
      defer { app.colorScheme = previous }
      app.colorScheme = .magic
      let ids = try await ctx.workspace(d, "Sample audit", tree: [("t", [])], urls: [try ctx.fixture("/theme/none.html")])
      let id = try ctx.unwrap(ids["t"], "tab id")
      await d.e2eSelectTab(id: id)
      let browser = try await ctx.readyBrowser(d, w, id)
      try await ctx.waitUntil("initial sampled top", timeout: 8) { browser.state.pageTopColor != nil }
      await ctx.sleep(1.5)
      _ = try await browser.evaluateJavaScript("const style = document.createElement('style'); style.textContent = '[data-theme=green] #band { background:#008800 }'; document.head.appendChild(style); 'style'")
      await ctx.sleep(0.4)
      _ = try await browser.evaluateJavaScript("document.documentElement.dataset.theme = 'green'; 'header'")
      try await ctx.waitUntil("header-only change updates the sample", timeout: 5) {
        guard let c = browser.state.pageTopColor else { return false }
        return c.r < 0.1 && c.g > 0.4 && c.g < 0.65 && c.b < 0.1
      }
      ctx.expect(browser.state.pageBackgroundColor?.r ?? 0 > 0.9, "body remains white after header-only change")
      _ = try await browser.evaluateJavaScript("document.documentElement.style.background = '#202124'; document.body.style.background = '#202124'; document.querySelectorAll('body *').forEach(e => e.style.background = '#202124'); 'changed'")
      try await ctx.waitUntil("dark page reaches the palette", timeout: 5) {
        guard let c = app.palette.appliedPage?.sampledTop, let bg = browser.state.pageBackgroundColor else { return false }
        return c.r > 0.08 && c.r < 0.2 && c.g < 0.2 && c.b < 0.2 && bg.r < 0.2
      }
      let rendered = try await browser.evaluateJavaScript("getComputedStyle(document.body).backgroundColor")
      ctx.log("rendered=\(rendered ?? "nil") sampledTop=\(browser.state.pageTopColor?.hex ?? "nil") background=\(browser.state.pageBackgroundColor?.hex ?? "nil") paletteTop=\(app.palette.appliedPage?.sampledTop?.hex ?? "nil")")
      ctx.expect(browser.state.pageBackgroundColor?.r ?? 1 < 0.2, "background observer received new dark colour")
      ctx.expect(browser.state.pageTopColor?.r ?? 1 < 0.2, "top sample received new dark colour")
      ctx.expect(app.palette.appliedPage?.sampledTop?.r ?? 1 < 0.2, "Magic uses new dark colour")
      ctx.capture(w, "updated-top-after-theme-change")

      _ = try await browser.evaluateJavaScript("document.body.innerHTML = '<div style=\"position:fixed;inset:0;background:linear-gradient(to right,#ff0000 50%,#0000ff 50%)\"></div>'; 'mixed'")
      try await ctx.waitUntil("nonuniform top clears the sample", timeout: 5) { browser.state.pageTopColor == nil }
      ctx.log("after nonuniform re-sample sampledTop=\(browser.state.pageTopColor?.hex ?? "nil")")
      ctx.expect(browser.state.pageTopColor == nil, "nonuniform top clears old sample")
    }

    s.test("magic: late fixed overlay appended to body updates and reverts under ongoing DOM churn",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previous = app.preferences.colorScheme
      defer { app.colorScheme = previous }
      app.colorScheme = .magic
      let ids = try await ctx.workspace(d, "Late overlay", tree: [("t", [])], urls: [try ctx.fixture("/theme/none.html")])
      let id = try ctx.unwrap(ids["t"], "tab id")
      await d.e2eSelectTab(id: id)
      let browser = try await ctx.readyBrowser(d, w, id)
      try await ctx.waitUntil("initial yellow sampled top", timeout: 8) {
        guard let c = browser.state.pageTopColor else { return false }
        return c.r > 0.9 && c.g > 0.7 && c.b < 0.3
      }
      // Keep mutating an unrelated bottom node so a trailing debounce would be starved, then append a non-animated
      // fixed overlay to the end of <body>.
      _ = try await browser.evaluateJavaScript("""
        (() => {
          const churn = document.createElement('div');
          churn.id = 'churn';
          churn.style.marginTop = '600px';
          document.body.appendChild(churn);
          let n = 0;
          window.__churnTimer = setInterval(() => {
            const p = document.createElement('span');
            p.textContent = String(++n);
            churn.replaceChildren(p);
          }, 50);
          const o = document.createElement('div');
          o.id = 'late-overlay';
          o.style.cssText = 'position:fixed;inset:0;background:#1133cc;z-index:9999';
          document.body.appendChild(o);
          return 'added';
        })()
        """)
      try await ctx.waitUntil("late fixed overlay updates sampled top to blue despite DOM churn", timeout: 5) {
        guard let c = browser.state.pageTopColor else { return false }
        return c.r < 0.25 && c.g < 0.35 && c.b > 0.65
      }
      _ = try await browser.evaluateJavaScript("document.getElementById('late-overlay')?.remove(); clearInterval(window.__churnTimer); 'removed'")
      try await ctx.waitUntil("removing late fixed overlay reverts sampled top to yellow", timeout: 5) {
        guard let c = browser.state.pageTopColor else { return false }
        return c.r > 0.9 && c.g > 0.7 && c.b < 0.3
      }
    }
  }
}
