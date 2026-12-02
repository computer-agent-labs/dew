#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Look: an empty workspace with each new page background's dithered picture, in the
/// Light and the Dark theme, one capture each: the 4 daily ones (`NewPageLook.pinnedDate` set to each day in turn), then
/// the Custom presets that have one (`CustomTheme.backdropArt`). Explicit only.
final class DitherLookProbe: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("dither-look", explicitOnly: true) { s in
      s.test("each new page background's picture", timeout: 480, requires: [.shellDriver, .captures]) { ctx in
        let (d, w) = try await ctx.shell()
        await ctx.pinnedSectionOn()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
        let content = try ctx.unwrap(w.contentView, "content view")
        await E2EInput.move(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)   // off the sidebar
        _ = try await ctx.workspace(d, "Empty", tree: [])
        let (pinned, scheme, theme) = (NewPageLook.pinnedDate, app.colorScheme, app.customTheme)
        defer {
          NewPageLook.pinnedDate = pinned
          app.customTheme = theme
          app.colorScheme = scheme
        }
        @MainActor func shoot(_ name: String, _ expected: String?) async {
          let look = NewPageBackgroundView.look(app.palette)
          ctx.expect(look.art == expected && look.picture != nil, "\(name) shows its picture", "\(look.art ?? "no picture") vs \(expected ?? "-")")
          await ctx.sleep(1)
          ctx.capture(w, name)
        }
        // Day 1 of a year is the first background, day 2 the second, and so on (`NewPageBackdrop.pick`). The theme
        // changes for every capture, which redraws the page with the pinned day.
        for (index, backdrop) in NewPageBackdrop.all.enumerated() {
          app.colorScheme = .system
          NewPageLook.pinnedDate = Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: index + 1, hour: 12))
          for dark in [false, true] {
            app.colorScheme = dark ? .dark : .light
            await shoot("daily-\(backdrop.name)-\(dark ? "dark" : "light")", backdrop.look(dark: dark).art)
          }
        }
        app.colorScheme = .custom
        for (preset, scene) in CustomTheme.backdropArt {
          for dark in [false, true] {
            var theme = CustomTheme.default.taking(preset)
            theme.appearance = dark ? .dark : .light
            app.customTheme = theme
            await shoot("custom-\(preset.name)-\(dark ? "dark" : "light")", "backdrop-\(scene)-\(dark ? "dark" : "light")")
          }
        }
      }
    }]
  }
}
