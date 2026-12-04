#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

private struct Opening { var syncMs: Double; var rootLayouts: Int; var rootMs: Double; var hostLayouts: Int; var hostMs: Double; var draws: Int }

/// Settings › Appearance › Theme's pictures as stills (`SettingsLookPicture`).
///
/// 1. Cost: opens Settings › Appearance 1 + 6 times and logs, per opening, the main-thread time of the opening turn (present,
///    lay out the modal host, draw the window) and the root and modal-host layout passes in the 0.5 s after. The first
///    opening (pictures not drawn yet) is reported apart. Run it with and without `DEW_SETTINGS_LIVE_PREVIEWS=1` and
///    compare the two runs' `settings_open.*` metrics.
/// 2. Look: in Light and in Dark, the five cards are on screen, each picture is drawn for that appearance, and each
///    card's pixels are logged against the live copy's (the same Settings, opened again with the live copy). The still's
///    words, emoji and favicons are softer than live (5.6–6.9 % of pixels off on the front E2E), accepted, so the
///    bound only catches a broken picture: at most 15 % off the live copy (a blank picture, or one
///    in the wrong appearance, is far more), and Magic's Light and Dark stills differ from each other by more than that.
///    Captures `settings-theme-{light,dark}-{still,live}`.
/// 3. Each still has the app in it, in Dark and in Light: as the cards draw them (not with `DEW_SETTINGS_LIVE_PREVIEWS=1`,
///    which draws none), and drawn from a laid-out live copy and without one (a window made for the draw, whose subviews'
///    layers aren't in its tree yet). The app covers 37–52 % of a still's pixels and an empty still none, so each needs
///    a quarter; the two draws of a look must match (at most 1 % of pixels apart), so a picture drawn without a live copy
///    can't be upside down, misplaced or missing Custom's theme. Reads the stills, not the screen, so it runs in the
///    background.
extension UISuites {
  /// The standard deviation of a region's luminance (0…255): a few for one flat colour, tens for a picture.
  static func luminanceSpread(_ region: E2ERegion) -> Double {
    guard region.count > 0 else { return 0 }
    var sum = 0.0, squares = 0.0
    for i in 0..<region.count {
      let l = 0.2126 * Double(region.pixels[i * 4]) + 0.7152 * Double(region.pixels[i * 4 + 1]) + 0.0722 * Double(region.pixels[i * 4 + 2])
      sum += l
      squares += l * l
    }
    let mean = sum / Double(region.count)
    return (max(0, squares / Double(region.count) - mean * mean)).squareRoot()
  }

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
        env.modals.present(.accountPreferences(.appearance))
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

    s.test("settings: theme pictures show the app in Dark and Light", timeout: 60, requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let host = try ctx.unwrap(w.contentView, "the window's content")
      let previous = app.preferences.colorScheme
      defer {
        env.modals.dismiss()
        SettingsLookPictures.reset()
        app.preferences.colorScheme = previous
        app.updatePalette()
      }
      let least = 0.25, apart = 0.01
      let width = ThemePickerRow.pictureWidth
      for scheme in [ColorSchemeSetting.dark, .light] {
        app.preferences.colorScheme = scheme
        app.updatePalette()
        await ctx.sleep(0.4)
        let dark = scheme == .dark
        @MainActor func key(_ look: ColorSchemeSetting) -> SettingsLookPictures.Key {
          SettingsLookPictures.Key(look: look, width: width, dark: dark, scale: w.backingScaleFactor,
                                   custom: look == .custom ? app.palette.customTheme : nil,
                                   workspaceRow: app.preferences.pinnedSectionEnabled)
        }
        @MainActor func stills(_ look: ColorSchemeSetting, _ how: String) -> [CGImage] {
          let images = SettingsLookPictures.stills(for: key(look)) ?? []
          let inked = images.map { Self.inkedFraction($0) }
          let shown = inked.map { String(format: "%.1f %%", $0 * 100) }.joined(separator: ", ")
          ctx.log("\(scheme.rawValue) \(look.rawValue) (\(how)): app on \(shown) of the picture")
          ctx.expect(!inked.isEmpty && inked.allSatisfy { $0 >= least },
                     "\(look.rawValue)'s picture shows the app in \(scheme.rawValue) (\(how))", shown.isEmpty ? "no picture" : shown)
          return images
        }
        if SettingsLookPictures.liveFromEnvironment {
          ctx.log("DEW_SETTINGS_LIVE_PREVIEWS=1: the cards draw no stills, so only the draws below are checked")
        } else {
          SettingsLookPictures.reset()
          env.modals.present(.accountPreferences(.appearance))
          _ = try await ctx.visibleControl("preferences.theme.custom", in: w, "Custom's card", scrollingIn: "preferences.appearance.list")
          try await ctx.waitUntil("each look's picture is drawn for \(scheme.rawValue)", timeout: 5) {
            SettingsLookPictures.drawnCount(dark: dark) == ColorSchemeSetting.allCases.count
          }
          for look in ColorSchemeSetting.allCases { _ = stills(look, "the cards") }
          env.modals.dismiss()
          try await ctx.waitUntil("Settings closed", timeout: 2) { env.modals.modal == nil }
        }
        for look in ColorSchemeSetting.allCases {
          // A live copy as the card shows it, laid out and through a display cycle, so its layers are in its tree, and the
          // draw must take it (else both draws would be fresh and match without testing anything).
          var spec = SetupPreviewSpec.example
          spec.workspaceRow = app.preferences.pinnedSectionEnabled
          let live = SetupLookThumbnail(app: app, look: look, spec: spec, magicTint: SetupLookThumbnail.defaultMagicTint, width: width)
          live.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
          live.frame = CGRect(origin: .zero, size: SettingsLookPictures.pictureSize(width: width))
          host.addSubview(live)
          live.layoutSubtreeIfNeeded()
          try await ctx.waitUntil("\(look.rawValue)'s live copy has its layers in its tree", timeout: 2) {
            let apps = Self.appViews(in: live)
            return !apps.isEmpty && apps.allSatisfy { $0.layer?.sublayers?.isEmpty == false }
          }
          SettingsLookPictures.reset()
          let lentBefore = SettingsLookPictures.lentDraws
          SettingsLookPictures.drawStills(key(look), app: app, on: host, live: live)
          ctx.expect(SettingsLookPictures.lentDraws == lentBefore + 1, "\(look.rawValue)'s still is drawn from its live copy")
          let lent = stills(look, "from its live copy")
          live.removeFromSuperview()
          SettingsLookPictures.reset()
          SettingsLookPictures.drawStills(key(look), app: app, on: host, live: nil)
          let made = stills(look, "no live copy")
          let differing = zip(lent, made).map { Self.differingFraction($0, $1) }
          let shown = differing.map { String(format: "%.2f %%", $0 * 100) }.joined(separator: ", ")
          ctx.log("\(scheme.rawValue) \(look.rawValue): the two draws differ on \(shown) of pixels")
          ctx.expect(lent.count == made.count && differing.allSatisfy { $0 <= apart },
                     "\(look.rawValue)'s picture without a live copy matches its live copy's in \(scheme.rawValue)",
                     "\(shown) (limit \(Int(apart * 100)) %; \(lent.count) vs \(made.count) windows)")
        }
      }

      // The sidebar the person has (the workspace row with the Pinned section, as tests start; the workspace column with
      // Classic sidebar on): turning Classic sidebar on while Settings is open draws the cards again with the column, and
      // the two pictures differ.
      if !SettingsLookPictures.liveFromEnvironment {
        let row = app.preferences.pinnedSectionEnabled
        try ctx.require(row, "the sidebar people have to start from")
        let dark = ColorMath.isDark(w.effectiveAppearance)
        @MainActor func light(_ row: Bool) -> [CGImage]? {
          SettingsLookPictures.stills(for: SettingsLookPictures.Key(look: .light, width: width, dark: dark, scale: w.backingScaleFactor,
                                                                    custom: nil, workspaceRow: row))
        }
        SettingsLookPictures.reset()
        env.modals.present(.accountPreferences(.appearance))
        _ = try await ctx.visibleControl("preferences.theme.custom", in: w, "Custom's card", scrollingIn: "preferences.appearance.list")
        try await ctx.waitUntil("Light's picture of the sidebar the person has", timeout: 5) { light(row) != nil }
        // Kept now: a card keeps the latest picture only, so the other sidebar's replaces it.
        let a = try ctx.unwrap(light(row)?.first, "the first picture")
        await ctx.classicSidebarOn()
        try await ctx.waitUntil("Light's picture drawn again with the other sidebar", timeout: 5) { light(!row) != nil }
        let b = try ctx.unwrap(light(!row)?.first, "the second")
        let apart = Self.differingFraction(a, b)
        ctx.log(String(format: "Light: the column and the workspace row pictures differ on %.2f %% of pixels", apart * 100))
        ctx.expect(apart > 0.01, "the picture follows the sidebar", String(format: "%.2f %%", apart * 100))
        env.modals.dismiss()
        try await ctx.waitUntil("Settings closed", timeout: 2) { env.modals.modal == nil }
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
        env.modals.present(.accountPreferences(.appearance))
        _ = try await ctx.visibleControl("preferences.theme.custom", in: w, "Custom's card", scrollingIn: "preferences.appearance.list")
        /// Each card's picture (with its shadow's 3 pt) in `image`, and whether every one shows a picture: a card shows
        /// its still or its live copy a turn or more after the page opens (later on a busy Mac), a flat fill until then.
        @MainActor func pictures(_ image: CGImage) throws -> (regions: [ColorSchemeSetting: E2ERegion], shown: Bool) {
          let scale = CGFloat(image.width) / w.frame.width
          var regions: [ColorSchemeSetting: E2ERegion] = [:], shown = true
          for look in ColorSchemeSetting.allCases {
            let frame = try ctx.unwrap(E2EViewFrames.frame("preferences.theme.\(look.rawValue)", in: w), "\(look.rawValue)'s card")
            // The picture is the card's top, inside its padding (window coordinates: bottom-left origin). DewCore's
            // `ThemePickerRow.tilePadding` (9) and `pictureWidth` (its 135 pt card less that padding each side).
            let pad: CGFloat = 9, width = frame.width - 2 * pad, height = width * 69 / 130
            let picture = NSRect(x: frame.minX + pad, y: frame.maxY - pad - height, width: width, height: height)
            regions[look] = try ctx.unwrap(E2ERegion(image, picture.insetBy(dx: -3, dy: -3), windowHeight: w.frame.height, scale: scale),
                                           "\(look.rawValue)'s pixels")
            // Inside the picture, clear of its edge: a flat fill's luminance hardly varies; the app's window in it does.
            let inside = try ctx.unwrap(E2ERegion(image, picture.insetBy(dx: 6, dy: 6), windowHeight: w.frame.height, scale: scale),
                                        "\(look.rawValue)'s inside")
            if Self.luminanceSpread(inside) < 8 { shown = false }
          }
          return (regions, shown)
        }
        // At most 5 s: a card still blank then is captured as it is, and fails the comparison below.
        let start = CACurrentMediaTime()
        while CACurrentMediaTime() - start < 5 {
          if try pictures(try ctx.unwrap(E2ECapture.windowImage(w), "window capture")).shown { break }
          await ctx.sleep(0.1)
        }
        let shot = try pictures(try ctx.unwrap(ctx.capture(w, name), "window capture"))
        let regions = shot.regions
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

extension UISuites {
  /// The app windows (`PreviewWindow`) in `view`'s tree.
  @MainActor static func appViews(in view: NSView) -> [PreviewWindow] {
    view.subviews.flatMap { ($0 as? PreviewWindow).map { [$0] } ?? appViews(in: $0) }
  }

  /// `image` as 8-bit sRGB RGBA pixels (premultiplied).
  static func rgba(_ image: CGImage) -> [UInt8] {
    let width = image.width, height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    pixels.withUnsafeMutableBytes { buffer in
      guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    return pixels
  }

  /// The share of `image`'s pixels with anything drawn on them (alpha over 10 %).
  static func inkedFraction(_ image: CGImage) -> Double {
    let pixels = rgba(image), count = image.width * image.height
    guard count > 0 else { return 0 }
    var inked = 0
    for i in 0..<count where pixels[i * 4 + 3] > 25 { inked += 1 }
    return Double(inked) / Double(count)
  }

  /// The share of pixels where `a` and `b` differ by more than 10 in a channel (1 when their sizes differ).
  static func differingFraction(_ a: CGImage, _ b: CGImage) -> Double {
    guard a.width == b.width, a.height == b.height, a.width * a.height > 0 else { return 1 }
    let p = rgba(a), q = rgba(b), count = a.width * a.height
    var differing = 0
    for i in 0..<count where (0..<4).contains(where: { abs(Int(p[i * 4 + $0]) - Int(q[i * 4 + $0])) > 10 }) { differing += 1 }
    return Double(differing) / Double(count)
  }
}
