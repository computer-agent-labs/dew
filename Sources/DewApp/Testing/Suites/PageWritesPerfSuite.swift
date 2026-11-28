#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// What the shell is told while a page runs (explicit only): a shown page whose iframe loads another document every 50 ms
/// beside an animation, as Speedometer's runner does, for 16 s. Each subframe load flips the page's load phase
/// (loading ↔ loaded) with its pill full and Reload shown both ways. With `DEW_TWIN_COUNTS=1` the twin prints what its
/// views did meanwhile (`twin.counts … | unchanged … | writes …`); the spec itself records how often the phase flipped and
/// how often the values the shell shows from it changed. Fails only on harness problems.
final class PageWritesPerfSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("perf-page-writes", explicitOnly: true) { s in
      s.summary = "A shown page loading an iframe every 50 ms for 16 s: load-phase flips and what the shell shows from them."
      s.test("iframe reloads at 20 Hz: phase flips vs shown changes", timeout: 120,
             requires: [.shellDriver, .foreground, .realEngine, .fixtures]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((d as? E2EShellAdapter)?.app, "app state")
        let ids = try await ctx.workspace(d, "Page writes", tree: [("busy", [])])
        let id = try ctx.unwrap(ids["busy"], "tab")
        await d.e2eSelectTab(id: id)
        let browser = try await ctx.readyBrowser(d, w, id)
        let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: id), "tab id")), "tab")
        let frame = try ctx.fixture("/stress/frame.html")
        _ = try await ctx.js(browser, """
          (() => { const f = document.createElement('iframe'); f.width = 160; f.height = 90; document.body.appendChild(f);
            const box = document.createElement('div'); box.style.cssText = 'width:40px;height:40px;background:#c63';
            document.body.appendChild(box); let n = 0;
            (function spin(t) { box.style.transform = 'rotate(' + (t / 4 % 360) + 'deg)'; requestAnimationFrame(spin); })(0);
            setInterval(() => { f.src = \(ctx.jsString(frame.absoluteString)) + '?i=' + (n++); }, 50); return true })()
          """)
        let live = tab.liveState
        var flips = 0, fills = 0, stops = 0
        var loading = live.isLoading, fill = live.displayedLoadProgress, stop = live.displaysLoading
        let t0 = Date()
        while Date().timeIntervalSince(t0) < 16 {
          await ctx.sleep(0.005)
          if live.isLoading != loading { loading = live.isLoading; flips += 1 }
          if live.displayedLoadProgress != fill { fill = live.displayedLoadProgress; fills += 1 }
          if live.displaysLoading != stop { stop = live.displaysLoading; stops += 1 }
        }
        ctx.metric("pw.phase_flips_per_s", Double(flips) / 16, unit: "1/s")
        ctx.metric("pw.fill_changes_per_s", Double(fills) / 16, unit: "1/s")
        ctx.metric("pw.stop_changes_per_s", Double(stops) / 16, unit: "1/s")
        ctx.log("phase flips \(flips), fill changes \(fills), Stop/Reload changes \(stops) in 16 s")
        _ = try? await ctx.js(browser, "location.reload(); true")
      }
    }]
  }
}
