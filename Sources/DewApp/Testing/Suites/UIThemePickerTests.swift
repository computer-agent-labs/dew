import AppKit
import DewCore

/// The Custom theme's picker (on Magic's HSLuv rails; `ThemePickerPanel`): Lazy Search's Edit theme shows it over
/// the window and switches to Custom; its controls change the window as they're used; a click outside or Esc puts it
/// away, and the theme stays.
extension UISuites {
  func addThemePickerTests(_ s: E2ESuite) {
    s.test("theme picker: Edit theme opens it on Custom; a preset, a new dot and Dark recolour the window; Esc puts it away",
           requires: [.shellDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let previousScheme = app.preferences.colorScheme
      let previousTheme = app.preferences.customTheme
      ctx.onCleanup {
        app.showsThemePicker = false
        app.customTheme = previousTheme
        app.colorScheme = previousScheme
      }
      @MainActor func click(_ id: String, _ what: String) async throws {
        let frame = try await ctx.visibleControl(id, in: w, what)
        await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
      }

      app.colorScheme = .magic
      app.customTheme = .default
      env.run(.editTheme)
      try await ctx.waitUntil("the picker shows", timeout: 3) { E2EViewFrames.frame("themePicker", in: w) != nil }
      ctx.expectEqual(app.preferences.colorScheme, .custom, "Edit theme switches to Custom")
      // Over the window's bottom-left corner (AppKit coordinates: y from the bottom).
      if let panel = E2EViewFrames.frame("themePicker", in: w) {
        ctx.expect(panel.minX < 40 && panel.minY < 40, "bottom-left", "\(panel)")
      }
      await ctx.sleep(0.4)
      ctx.capture(w, "theme-picker-1-open")

      // A gradient preset: the frame turns into its gradient.
      try await click("themePicker.presets.next", "the gradient presets")
      try await click("themePicker.preset.Dusk", "Dusk")
      try await ctx.waitUntil("Dusk's colours", timeout: 2) { app.preferences.customTheme.uses(CustomTheme.gradientPresets[4]) }
      try await ctx.waitUntil("the frame is a gradient", timeout: 2) { app.palette.frameGradient != nil }
      await ctx.sleep(0.4)
      ctx.capture(w, "theme-picker-2-dusk")

      // + adds a third dot.
      try await click("themePicker.add", "+")
      try await ctx.waitUntil("three dots", timeout: 2) { app.preferences.customTheme.dots.count == 3 }
      let hues = app.preferences.customTheme.dots.map(\.hue)
      let closest = hues.indices.flatMap { a in hues.indices.filter { $0 > a }.map { b in CustomTheme.hueDistance(hues[a], hues[b]) } }.min() ?? 0
      ctx.expect(closest >= 60, "the new dot lands in a gap, not on another dot", "\(hues)")

      // 🌙: the window goes dark whatever the Mac is.
      try await click("themePicker.appearance.dark", "Dark")
      try await ctx.waitUntil("a dark window", timeout: 3) { w.effectiveAppearance.isDark }
      ctx.expectEqual(app.palette.preferredColorScheme, .dark, "the palette asks for dark")
      await ctx.sleep(0.4)
      ctx.capture(w, "theme-picker-3-dark-three-dots")

      // Esc puts it away; the theme stays.
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("the picker is gone", timeout: 3) { !app.showsThemePicker }
      ctx.expectEqual(app.preferences.colorScheme, .custom, "still Custom")
      ctx.expectEqual(app.preferences.customTheme.dots.count, 3, "the theme stays as picked")
      await ctx.sleep(0.4)
      ctx.capture(w, "theme-picker-4-closed")
    }
  }
}
