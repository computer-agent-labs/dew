#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A page card's toolbar band crossfades to a new colour only when the change can be seen (`ToolbarBandFade`, past ΔE76 2):
/// a busy page's top is sampled again every 1-8 s, mostly to a colour that looks the same, and each sample replayed the
/// 0.2 s crossfade (a new layer and an animation). Small changes take the new colour at once on the layer shown.
/// `DEW_BAND_FADE_EVERY_SAMPLE=1` (or `DEW_PANE_TOP_SEED_ALWAYS=1` / `DEW_PANE_ATTACH_OLD=1`, the ladder) fades every
/// step, the old way: the test then checks that instead.
extension UISuites {
  func addBandFadeTests(_ s: E2ESuite) {
    s.test("band: a page top stepping by colours no one can tell apart makes no crossfade; one big step still fades",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { try ctx.skip("Reduce Motion is on: the band never fades") }
      let everySample = ToolbarBandFillView.fadesEverySample
      if everySample {
        ctx.log("DEW_BAND_FADE_EVERY_SAMPLE=1 (or DEW_PANE_TOP_SEED_ALWAYS=1 / DEW_PANE_ATTACH_OLD=1): every step fades (old way)")
      }
      // Two 8-bit steps of green at a time (ΔE76 ≈ 1.19 each, under 2), then #ffe680 (ΔE76 ≈ 35). All light, same ink.
      let small = ["#ffca00", "#ffc800", "#ffc600", "#ffc400", "#ffc200"]
      let big = "#ffe680"
      let tree = try await ctx.workspace(d, "Band steps", tree: [("band", [])], urls: [try ctx.fixture("/theme/band-steps.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
      let id = try ctx.unwrap(UUID(uuidString: tree["band"]), "page id")
      let tab = try ctx.unwrap(app.findTab(id), "page")
      try await ctx.clickRow(d, w, tree["band"])
      let b = try await ctx.readyBrowser(d, w, tree["band"])
      if app.palette.incognito { try ctx.skip("a private window's band is the ink band, not the page's top") }

      // The page's sampled top: the band's look, not its layer (the step counters are what the band did with it).
      @MainActor func shown() -> RGBA? {
        if case .solid(let c)? = tab.liveState.toolbarAppearance { return c }
        return nil
      }
      func distance(_ a: RGBA?, _ b: RGBA?) -> Double {
        guard let a, let b else { return .infinity }
        return ToolbarBandFade.distance([a], [b])
      }
      let start = try ctx.unwrap(RGBA(hex: "ffcc00"), "start colour")
      // The sampled top may be off sRGB by a little (the display's colour space): near, not exact.
      try await ctx.waitUntil("the page's sampled top reads #ffcc00", timeout: 10) { distance(shown(), start) < 4 }
      await ctx.sleep(0.5)   // past the first colour's fade

      ShellPerfCounters.enabled = true
      ShellPerfCounters.reset()
      ctx.onCleanup {
        ShellPerfCounters.enabled = false
        ShellPerfCounters.reset()
      }
      var colours: [RGBA] = [try ctx.unwrap(shown(), "the page's first sampled top")]
      for hex in small + [big] {
        let before = tab.liveState.toolbarAppearance
        _ = try await ctx.js(b, "setTop('\(hex)')")
        try await ctx.waitUntil("the page's sampled top follows it to \(hex)", timeout: 6) {
          tab.liveState.toolbarAppearance != before && shown() != nil
        }
        await ctx.sleep(0.4)   // past a fade (0.2 s), and a resample of the same colour if one comes
        colours.append(try ctx.unwrap(shown(), "the page's sampled top after \(hex)"))
      }
      let steps = ShellPerfCounters.bandSteps[id] ?? [:]
      ShellPerfCounters.enabled = false
      let fades = steps[.fade] ?? 0, snaps = steps[.snap] ?? 0, skips = steps[.skip] ?? 0
      let measured = zip(colours, colours.dropFirst()).map { distance($0, $1) }
      ctx.log("band steps: \(fades) crossfade(s), \(snaps) at once, \(skips) left as drawn; measured ΔE76 "
              + measured.map { String(format: "%.2f", $0) }.joined(separator: ", "))

      // The case under test: the page's small steps measured small, its last one big, with the same controls on the band.
      try ctx.require(measured.dropLast().allSatisfy { $0 <= ToolbarBandFade.fadeDistance && $0 >= ToolbarBandFade.skipDistance },
                      "each small step measured between ΔE76 \(ToolbarBandFade.skipDistance) and \(ToolbarBandFade.fadeDistance)")
      try ctx.require((measured.last ?? 0) > ToolbarBandFade.fadeDistance, "the big step measured past ΔE76 2")
      let lastSmall = colours[colours.count - 2], last = colours[colours.count - 1]
      try ctx.require(lastSmall.prefersLightScheme == last.prefersLightScheme
                        && ToolbarInk(backgrounds: [lastSmall], isDark: !lastSmall.prefersLightScheme).strong
                          == ToolbarInk(backgrounds: [last], isDark: !last.prefersLightScheme).strong,
                      "the band's controls look the same on both sides of the big step (else it switches at once)")

      if everySample {
        ctx.expect(fades >= small.count + 1, "every step crossfades (kill switch on)", "\(fades) for \(small.count + 1) steps")
      } else {
        ctx.expectEqual(fades, 1, "only the big step crossfades")
        ctx.expect(snaps >= small.count, "each small step takes its colour at once", "\(snaps) for \(small.count)")
      }
      // Same look: the band ends on the page's colour either way.
      let target = try ctx.unwrap(RGBA(hex: "ffe680"), "big step colour")
      ctx.expect(distance(last, target) < 4, "the page's sampled top ends on the big step's colour (the band's look; its layer isn't read here)", String(format: "ΔE76 %.2f", distance(last, target)))
    }
  }
}
