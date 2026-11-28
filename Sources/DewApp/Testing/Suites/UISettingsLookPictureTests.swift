#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

private struct Opening { var syncMs: Double; var rootLayouts: Int; var rootMs: Double; var hostLayouts: Int; var hostMs: Double; var draws: Int }

/// Settings › General › Theme's pictures as stills (`SettingsLookPicture`).
///
/// 1. Cost: opens Settings › General 1 + 6 times and logs, per opening, the main-thread time of the opening turn (present,
///    lay out the modal host, draw the window) and the root and modal-host layout passes in the 0.5 s after. The first
///    opening (pictures not drawn yet) is reported apart. Run it with and without `DEW_SETTINGS_LIVE_PREVIEWS=1` and
///    compare the two runs' `settings_open.*` metrics.
/// 2. Look: in Light and in Dark, the five cards are on screen, each picture is drawn for that appearance, and each
///    card's pixels are logged against the live copy's (the same Settings, opened again with the live copy). The still's
///    words, emoji and favicons are softer than live (5.6–6.9 % of pixels off on the front E2E), accepted, so the
///    bound only catches a broken picture: at most 15 % off the live copy (a blank picture, or one
///    in the wrong appearance, is far more), and Magic's Light and Dark stills differ from each other by more than that.
///    Captures `settings-theme-{light,dark}-{still,live}`.
extension UISuites {
  func addSettingsLookPictureTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver]

    s.test("settings: theme pictures are stills; opening General costs (switch on/off)", timeout: 90,
           requires: shell.union([.foreground])) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      defer { env.modals.dismiss() }
      ctx.log(SettingsLookPictures.live ? "live pictures (DEW_SETTINGS_LIVE_PREVIEWS=1)" : "still pictures")
      SettingsLookPictures.reset()
      if let content = w.contentView { await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 6, y: 6), in: w) }

      @MainActor func open() async throws -> Opening {
        let root0 = (SidebarCellCounters.rootLayouts, SidebarCellCounters.rootLayoutMs)
        let host0 = (CommandModalHostingView.layouts, CommandModalHostingView.layoutMs)
        let draws0 = SettingsLookPictures.draws
        let t0 = CACurrentMediaTime()
        env.modals.present(.accountPreferences(.general))
        system.modalHostingView?.layoutSubtreeIfNeeded()
        w.displayIfNeeded()
        CATransaction.flush()
        let syncMs = (CACurrentMediaTime() - t0) * 1000
        try await ctx.waitUntil("the theme cards are on screen", timeout: 3) { E2EViewFrames.frame("preferences.theme.magic", in: w) != nil }
        await ctx.sleep(0.5)
        let opening = Opening(syncMs: syncMs, rootLayouts: SidebarCellCounters.rootLayouts - root0.0,
                              rootMs: SidebarCellCounters.rootLayoutMs - root0.1,
                              hostLayouts: CommandModalHostingView.layouts - host0.0, hostMs: CommandModalHostingView.layoutMs - host0.1,
                              draws: SettingsLookPictures.draws - draws0)
        env.modals.dismiss()
        try await ctx.waitUntil("Settings closed", timeout: 2) { env.modals.modal == nil }
        await ctx.sleep(0.4)
        return opening
      }
      func describe(_ o: Opening) -> String {
        String(format: "turn %.1f ms, root layouts %d (%.1f ms), host layouts %d (%.1f ms), pictures drawn %d",
               o.syncMs, o.rootLayouts, o.rootMs, o.hostLayouts, o.hostMs, o.draws)
      }

      let first = try await open()
      ctx.log("first opening: " + describe(first))
      ctx.metric("settings_open.first.turn_ms", first.syncMs)
      ctx.metric("settings_open.first.host_layout_ms", first.hostMs)
      var warm: [Opening] = []
      for i in 1...6 {
        let o = try await open()
        ctx.log("opening \(i): " + describe(o))
        warm.append(o)
      }
      ctx.metric("settings_open.turn_ms", samples: warm.map(\.syncMs))
      ctx.metric("settings_open.root_layouts", samples: warm.map { Double($0.rootLayouts) }, unit: "count")
      ctx.metric("settings_open.root_layout_ms", samples: warm.map(\.rootMs))
      ctx.metric("settings_open.host_layouts", samples: warm.map { Double($0.hostLayouts) }, unit: "count")
      ctx.metric("settings_open.host_layout_ms", samples: warm.map(\.hostMs))
      if !SettingsLookPictures.live {
        ctx.expect(warm.allSatisfy { $0.draws == 0 }, "later openings draw no picture again", warm.map { "\($0.draws)" }.joined(separator: ","))
      }
    }

    s.test("settings: theme pictures look like the live copy in Light and Dark", timeout: 90,
           requires: shell.union([.foreground, .captures])) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      if SettingsLookPictures.liveFromEnvironment { try ctx.skip("DEW_SETTINGS_LIVE_PREVIEWS=1: no stills to compare") }
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let previous = app.preferences.colorScheme
      defer {
        env.modals.dismiss()
        SettingsLookPictures.liveForTests = false
        app.preferences.colorScheme = previous
        app.updatePalette()
      }
      if let content = w.contentView { await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 6, y: 6), in: w) }

      /// Each card's picture's pixels (with its shadow's 3 pt), from a capture of the open General page: the card's title,
      /// subtitle and check are the same in both, so they'd dilute the limit.
      @MainActor func cards(_ name: String) async throws -> [ColorSchemeSetting: E2ERegion] {
        env.modals.present(.accountPreferences(.general))
        _ = try await ctx.visibleControl("preferences.theme.custom", in: w, "Custom's card", scrollingIn: "preferences.general.list")
        await ctx.sleep(0.6)
        let image = try ctx.unwrap(ctx.capture(w, name), "window capture")
        let scale = CGFloat(image.width) / w.frame.width
        var regions: [ColorSchemeSetting: E2ERegion] = [:]
        for look in ColorSchemeSetting.allCases {
          let frame = try ctx.unwrap(E2EViewFrames.frame("preferences.theme.\(look.rawValue)", in: w), "\(look.rawValue)'s card")
          // The picture is the card's top, inside its padding (window coordinates: bottom-left origin). DewCore's
          // `ThemePickerRow.tilePadding` (9) and `pictureWidth` (its 135 pt card less that padding each side).
          let pad: CGFloat = 9, width = frame.width - 2 * pad, height = width * 69 / 130
          let picture = NSRect(x: frame.minX + pad, y: frame.maxY - pad - height, width: width, height: height).insetBy(dx: -3, dy: -3)
          regions[look] = try ctx.unwrap(E2ERegion(image, picture, windowHeight: w.frame.height, scale: scale), "\(look.rawValue)'s pixels")
        }
        env.modals.dismiss()
        try await ctx.waitUntil("Settings closed", timeout: 2) { env.modals.modal == nil }
        await ctx.sleep(0.3)
        return regions
      }

      /// A broken picture's bound: the accepted softness is 5.6–6.9 %; blank or the wrong appearance is far more.
      let limit = 0.15
      var stills: [ColorSchemeSetting: [ColorSchemeSetting: E2ERegion]] = [:]
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.preferences.colorScheme = scheme
        app.updatePalette()
        await ctx.sleep(0.6)
        let dark = scheme == .dark
        SettingsLookPictures.liveForTests = false
        // Once to draw the pictures, then the capture shows stills only.
        _ = try await cards("settings-theme-\(scheme.rawValue)-warm")
        ctx.expect(SettingsLookPictures.drawnCount(dark: dark) == ColorSchemeSetting.allCases.count,
                   "a picture of each look is drawn for \(scheme.rawValue)", "\(SettingsLookPictures.drawnCount(dark: dark))")
        let still = try await cards("settings-theme-\(scheme.rawValue)-still")
        stills[scheme] = still
        SettingsLookPictures.liveForTests = true
        let live = try await cards("settings-theme-\(scheme.rawValue)-live")
        SettingsLookPictures.liveForTests = false
        for look in ColorSchemeSetting.allCases {
          guard let a = still[look], let b = live[look] else { continue }
          let differing = a.fractionDiffering(from: b, by: 10)
          ctx.log(String(format: "%@ %@: %.2f %% of pixels differ from live", scheme.rawValue, look.rawValue, differing * 100))
          ctx.metric("settings_theme.\(scheme.rawValue).\(look.rawValue).differing_pct", differing * 100, unit: "%")
          ctx.expect(differing <= limit, "\(look.rawValue)'s still looks like its live copy in \(scheme.rawValue)",
                     String(format: "%.2f %% (limit %.0f %%)", differing * 100, limit * 100))
        }
      }
      // Magic's window follows the appearance: its Light and Dark stills must not be the same picture.
      if let a = stills[.light]?[.magic], let b = stills[.dark]?[.magic] {
        let apart = a.fractionDiffering(from: b, by: 10)
        ctx.log(String(format: "magic: Light and Dark stills differ by %.2f %% of pixels", apart * 100))
        ctx.expect(a.count == b.count && apart > limit, "Magic's Light and Dark stills differ",
                   String(format: "%.2f %% (%d vs %d pixels)", apart * 100, a.count, b.count))
      } else {
        ctx.expect(false, "Magic's Light and Dark stills were captured", "missing")
      }
    }
  }
}
