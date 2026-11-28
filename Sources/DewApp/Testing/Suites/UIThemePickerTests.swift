#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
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

    // Incognito's window keeps its own dark look, so in an incognito workspace the picker shows a message
    // in place of its controls, and nothing there changes the theme: Edit theme (which elsewhere switches to Custom),
    // Change color scheme, a write from the picker's binding, `dew settings`. Back in a regular workspace, it's the picker.
    s.test("theme picker: in an incognito workspace it says the theme changes elsewhere, and nothing there changes it",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let from = try ctx.unwrap(app.currentWorkspace, "current workspace")
      let previousScheme = app.preferences.colorScheme
      let previousTheme = app.preferences.customTheme
      app.colorScheme = .magic
      app.customTheme = .default
      let incognito = app.actions.createPrivateWorkspace()
      ctx.onCleanup {
        app.showsThemePicker = false
        env.modals.dismiss()
        app.actions.goToWorkspace(from)
        await d.e2eDeleteWorkspace(id: incognito.id.uuidString)
        // Straight to the preferences: the context's setters take no writes while incognito is still current.
        app.preferences.customTheme = previousTheme
        app.preferences.colorScheme = previousScheme
        app.updatePalette()
      }
      _ = try ctx.unwrap(app.actions.createTab(in: incognito, url: try ctx.fixture("/tab"), switchToTab: true), "incognito page")
      app.actions.goToWorkspace(incognito)
      try await ctx.waitUntil("the incognito workspace is current", timeout: 3) { app.showsIncognito }

      env.run(.editTheme)
      try await ctx.waitUntil("the picker shows its message", timeout: 3) { E2EViewFrames.frame("themePicker.incognito", in: w) != nil }
      ctx.expect(E2EViewFrames.frame("themePicker.presets.next", in: w) == nil, "none of its controls")
      ctx.expectEqual(app.preferences.colorScheme, .magic, "Edit theme leaves the theme in use (not Custom)")
      await ctx.sleep(0.4)
      ctx.capture(w, "theme-picker-incognito")

      app.showsThemePicker = false
      env.run(.changeColorScheme)
      try await ctx.waitUntil("Change color scheme shows the picker's message", timeout: 3) {
        E2EViewFrames.frame("themePicker.incognito", in: w) != nil
      }
      ctx.expect(env.modals.modal == nil, "no colour scheme choices", "\(String(describing: env.modals.modal.map(\.screenName)))")

      app.colorScheme = .dark
      app.customTheme = CustomTheme.default.taking(CustomTheme.gradientPresets[0])
      ctx.expect((try? DewSettings.set("theme", to: "light", env: env)) == nil, "dew settings set theme is refused")
      ctx.expect((try? DewSettings.set("theme-colors", to: #"{"dots":[{"hue":200,"chroma":0.6}]}"#, env: env)) == nil,
                 "dew settings set theme-colors is refused")
      ctx.expectEqual(app.preferences.colorScheme, .magic, "the theme is unchanged")
      ctx.expectEqual(app.preferences.customTheme, .default, "the Personal theme's colours are unchanged")

      // A regular workspace: the picker's controls, and the theme changes again.
      app.actions.goToWorkspace(from)
      try await ctx.waitUntil("the picker's controls", timeout: 3) {
        E2EViewFrames.frame("themePicker.presets.next", in: w) != nil && E2EViewFrames.frame("themePicker.incognito", in: w) == nil
      }
      app.colorScheme = .dark
      ctx.expectEqual(app.preferences.colorScheme, .dark, "the theme changes in a regular workspace")
    }
  }
}
