import AppKit
import Observation
import XCTest
@testable import DewCore

@MainActor
final class PaletteTests: XCTestCase {
  private let colorful = PageColors(sampledTop: RGBA(hex: "202124"), themeColor: RGBA(hex: "3B5998"))

  // MARK: Setting

  func testColorSchemeSettingSavedValuesAndDefault() {
    XCTAssertEqual(ColorSchemeSetting.default, .magic)
    XCTAssertEqual(ColorSchemeSetting.allCases.map(\.rawValue), ["light", "dark", "system", "magic", "custom"])
    XCTAssertNil(ColorSchemeSetting.custom.webViewColorScheme, "Personal's own Light / Dark / Auto decides (its appearance)")
    XCTAssertNil(ColorSchemeSetting.magic.webViewColorScheme)
    XCTAssertEqual(ColorSchemeSetting.dark.webViewColorScheme, .dark)
  }

  func testNonMagicReturnsBrandColors() {
    let palette = Palette(setting: .light)
    palette.apply(page: colorful)
    XCTAssertEqual(palette.background, .staticBackground)
    XCTAssertEqual(palette.accent, .accentMain)
    XCTAssertEqual(palette.accentAlt, .accentSide)
    XCTAssertEqual(palette.accentComplement, .accentComplement)
    XCTAssertEqual(palette.accentHereModifier, Swatch.raspberry)
    XCTAssertEqual(palette.preferredColorScheme, .light)
    // The title bar is Background 2, a soft gray a step from the background, never a tint of it (design rule C16).
    assertHex(palette.titleBar.rgba(for: Appearances.light), "F5F2EF", tolerance: 0)
    assertHex(palette.titleBar.rgba(for: Appearances.dark), "1C1E27", tolerance: 0)
    XCTAssertEqual(palette.levels, .fixed)

    palette.setting = .dark
    XCTAssertEqual(palette.preferredColorScheme, .dark)
    palette.setting = .system
    XCTAssertNil(palette.preferredColorScheme)
    XCTAssertNil(palette.titleBarColorScheme)
  }

  // MARK: Magic accent

  func testMagicUsesColorfulThemeColorAsAccent() {
    let palette = Palette(setting: .magic)
    palette.apply(page: PageColors(themeColor: RGBA(hex: "3B5998")))
    let expected = RGBA(hex: "3B5998")!.roundedToAccent(targetSaturation: palette.colorfulTargetSaturation)!
    assertHex(palette.accent.rgba(for: Appearances.light), expected.hex)
    assertHex(palette.accentComplement.rgba(for: Appearances.dark), expected.hex)
  }

  func testMagicAccentFallsBackToSampledTopThenFavicon() {
    let fromTop = PageColors(sampledTop: RGBA(hex: "FF6600"), themeColor: RGBA(hex: "808080"))
    assertHex(fromTop.accentCandidate(), RGBA(hex: "FF6600")!.roundedToAccent()!.hex)
    let fromFavicon = PageColors(themeColor: RGBA(hex: "808080"), faviconAccent: RGBA(hex: "42CA7C"))
    assertHex(fromFavicon.accentCandidate(), "42CA7C", tolerance: 0)
    let overridden = PageColors(themeColor: RGBA(hex: "3B5998"), accentOverride: RGBA(hex: "FF6600"))
    assertHex(overridden.accentCandidate(), RGBA(hex: "FF6600")!.roundedToAccent()!.hex)
  }

  func testMonochromeAccentRejectedUnlessFaviconColorIncluded() {
    let palette = Palette(setting: .magic)
    palette.apply(page: PageColors(background: RGBA(hex: "FFFFFF"), faviconAccent: RGBA(hex: "808080")))
    XCTAssertEqual(palette.accent, .accentMain)
    XCTAssertEqual(palette.accentHereModifier, Swatch.raspberry)

    palette.includeFaviconColor = true
    XCTAssertNotEqual(palette.accent, .accentMain)
    // monoChromeSafe gray: readable lightness per appearance.
    XCTAssertLessThan(palette.accent.rgba(for: Appearances.light).hsluv.lightness, 50)
    XCTAssertGreaterThan(palette.accent.rgba(for: Appearances.dark).hsluv.lightness, 50)
    // Monochrome accent → accentAlt stays fig.
    XCTAssertEqual(palette.accentAlt, .accentSide)
  }

  /// Every accent reads alike on a light window's glass, 3:1 at least: mandarin, a light page's own (Magic), a Custom
  /// theme's; a deep one stays as it is, and dark windows keep theirs.
  func testEveryAccentReadsOnTheLightGlass() {
    func lightContrast(_ palette: Palette) -> Double {
      palette.accent.srgbRGBA(for: Appearances.light).contrastRatio(with: Palette.lightGlass)
    }
    let mandarin = Palette(setting: .light)
    XCTAssertGreaterThanOrEqual(lightContrast(mandarin), 3, "mandarin")
    let magic = Palette(setting: .magic)
    let yellow = RGBA(hex: "FFD000")!
    magic.apply(page: PageColors(themeColor: RGBA(hex: "FFFFFF"), accentOverride: yellow))
    XCTAssertGreaterThanOrEqual(lightContrast(magic), 2.99, "a light page accent, deepened")
    let source = try! XCTUnwrap(PageColors(themeColor: RGBA(hex: "FFFFFF"), accentOverride: yellow).accentCandidate())
    XCTAssertEqual(magic.accent.rgba(for: Appearances.light).hsluv.hue, source.hsluv.hue, accuracy: 1, "its hue kept")
    assertHex(magic.accent.rgba(for: Appearances.dark), source.hex)   // dark windows keep it
    let deep = Palette(setting: .magic)
    deep.apply(page: PageColors(themeColor: RGBA(hex: "3B5998")))
    let expected = RGBA(hex: "3B5998")!.roundedToAccent(targetSaturation: deep.colorfulTargetSaturation)!
    assertHex(deep.accent.rgba(for: Appearances.light), expected.hex)   // a deep accent stays as it is
    let custom = Palette(setting: .custom)
    // A Custom theme's own accent: an orange (its light accent sits lightest, 66) and a yellow.
    for hue in [40.0, 87.0] {
      custom.customTheme = CustomTheme(dots: [.init(hue: hue, chroma: 0.8)], appearance: .light)
      XCTAssertGreaterThanOrEqual(lightContrast(custom), 2.99, "a Custom theme's own accent, hue \(hue)")
    }
  }

  func testAccentAltIsAccentRehuedTo273() {
    let palette = Palette(setting: .magic)
    palette.apply(page: PageColors(themeColor: RGBA(hex: "3B5998")))
    XCTAssertEqual(palette.accentAlt.rgba(for: Appearances.light).hsluv.hue, 273.2, accuracy: 0.05)
    XCTAssertEqual(palette.accentAlt.rgba(for: Appearances.light).hsluv.lightness, palette.accent.rgba(for: Appearances.light).hsluv.lightness, accuracy: 0.05)

    // No page accent: fig itself, as Light and Dark (mandarin re-hued reads as a washed lavender, as on the Side drop
    // area).
    palette.apply(page: nil)
    XCTAssertEqual(palette.accent, .accentMain)
    XCTAssertEqual(palette.accentAlt, NSColor.accentSide)
  }

  // MARK: Magic background & appearance

  func testDarkPageColorGivesDarkScheme() {
    let palette = Palette(setting: .magic)
    palette.apply(page: PageColors(sampledTop: RGBA(hex: "202124")))
    XCTAssertEqual(palette.preferredColorScheme, .dark)
    XCTAssertEqual(palette.titleBarColorScheme, .dark)
    let expected = RGBA(hex: "202124")!.roundedToHPLuv().highlighted(.low)
    assertHex(palette.background.rgba(for: Appearances.dark), expected.hex)
    // Title bar is the quantised sampled top color (not highlighted).
    assertHex(palette.titleBar.rgba(for: Appearances.dark), RGBA(hex: "202124")!.roundedToHPLuv().hex)
  }

  func testWhitePageUsesStaticBackgroundHueMatchedToAccent() {
    let palette = Palette(setting: .magic)
    palette.apply(page: PageColors(sampledTop: RGBA(hex: "FFFFFF")))
    XCTAssertEqual(PageColors(sampledTop: RGBA(hex: "FFFFFF")).pageColor(systemIsDark: false), .staticBackground)
    XCTAssertNil(palette.preferredColorScheme, "static background follows the system")
    assertHex(palette.background.rgba(for: Appearances.light), "FFFCFA")
    assertHex(palette.background.rgba(for: Appearances.dark), "1D1611")
    // Title bar: sampled top (white) as is.
    assertHex(palette.titleBar.rgba(for: Appearances.light), "FFFFFF", tolerance: 0)
  }

  func testLightPageOnDarkSystemFallsBackToStaticBackground() {
    let page = PageColors(themeColor: RGBA(hex: "E8F0FE"))
    XCTAssertEqual(page.pageColor(systemIsDark: true), .staticBackground)
    guard case .color(let color)? = page.pageColor(systemIsDark: false) else { return XCTFail("expected a color") }
    assertHex(color, RGBA(hex: "E8F0FE")!.roundedToHPLuv().highlighted(.low).hex)

    let palette = Palette(setting: .magic, systemIsDark: false)
    palette.apply(page: page)
    XCTAssertEqual(palette.preferredColorScheme, .light)
    palette.systemIsDark = true
    XCTAssertNil(palette.preferredColorScheme)
  }

  func testPreviousPageColorsAreRememberedUntilCleared() {
    let palette = Palette(setting: .magic)
    palette.apply(page: PageColors(sampledTop: RGBA(hex: "202124")))
    let dark = palette.background.rgba(for: Appearances.dark)
    // A page without colors yet keeps the previous page's colors...
    palette.apply(page: PageColors())
    assertHex(palette.background.rgba(for: Appearances.dark), dark.hex, tolerance: 0)
    XCTAssertEqual(palette.preferredColorScheme, .dark)
    // ...a new page / no tab clears them.
    palette.apply(page: nil)
    XCTAssertNil(palette.preferredColorScheme)
    assertHex(palette.background.rgba(for: Appearances.light), "FFFCFA", tolerance: 0)
    assertHex(palette.titleBar.rgba(for: Appearances.light), "F5F2EF", tolerance: 0)
    XCTAssertEqual(palette.levels, .fixed, "no page: the fixed levels")
  }

  /// A swipe's preview works out another window's colors ahead: a palette told what that window's keeps (`kept`) gives,
  /// for the page the window will show, the colors the window gives once it shows it. A page with nothing of its own
  /// keeps the colors the window had, from the page before it or further back (a white page after a white page keeps
  /// the green page's accent before them).
  func testKeepingAnotherPalettesPagesGivesItsColors() {
    let green = PageColors(sampledTop: RGBA(hex: "1E7B3A"), themeColor: RGBA(hex: "1E7B3A"))
    let white = PageColors(sampledTop: RGBA(hex: "FFFFFF"), background: RGBA(hex: "FFFFFF"))
    let red = PageColors(sampledTop: RGBA(hex: "C0392B"), themeColor: RGBA(hex: "C0392B"))
    let cases: [(name: String, before: [PageColors?], shown: PageColors?)] = [
      ("a white page after a green one", [green], white),
      ("a white page after a white one after a green one", [green, white], white),
      ("a page without colors yet", [red, white], PageColors()),
      ("a page with colors of its own", [green, white], red),
      ("a white page after a New Page", [green, nil], white),
      ("a New Page", [green], nil),
    ]
    for (name, before, shown) in cases {
      for systemIsDark in [false, true] {
        let window = Palette(setting: .magic, systemIsDark: systemIsDark)
        before.forEach { window.apply(page: $0) }
        let preview = Palette(setting: .magic, systemIsDark: systemIsDark, colorfulTargetSaturation: window.colorfulTargetSaturation)
        preview.apply(page: shown, keeping: window.kept)
        window.apply(page: shown)
        let label = "\(name), \(systemIsDark ? "dark" : "light") Mac"
        for look in [Appearances.light, Appearances.dark] {
          XCTAssertEqual(preview.accent.rgba(for: look).hex, window.accent.rgba(for: look).hex, "\(label): accent")
          XCTAssertEqual(preview.background.rgba(for: look).hex, window.background.rgba(for: look).hex, "\(label): background")
          XCTAssertEqual(preview.titleBar.rgba(for: look).hex, window.titleBar.rgba(for: look).hex, "\(label): title bar")
        }
        XCTAssertEqual(preview.preferredColorScheme, window.preferredColorScheme, label)
      }
    }
  }

  func testWallpaperDrivesColorsWhileShown() {
    let wallpaper = WallpaperColors(average: RGBA(hex: "1B2636"), neutral: RGBA(hex: "E9F0FC"), neutralDark: RGBA(hex: "1F2536"), accent: RGBA(hex: "FF6600"))
    let palette = Palette(setting: .magic, systemIsDark: true)
    palette.apply(wallpaper: wallpaper)
    XCTAssertEqual(palette.accent, .accentMain, "wallpaper ignored until shown")

    palette.showsWallpaper = true
    // A dark average on a dark Mac: the average is the frame.
    assertHex(palette.background.rgba(for: Appearances.dark), "1B2636", tolerance: 0)
    XCTAssertEqual(palette.preferredColorScheme, .dark)
    assertHex(palette.accent.rgba(for: Appearances.dark), "FF6600", tolerance: 0)
    // A light window reads it a little deeper (3:1 on the light glass), its hue kept.
    XCTAssertGreaterThanOrEqual(palette.accent.srgbRGBA(for: Appearances.light).contrastRatio(with: Palette.lightGlass), 2.99)
    XCTAssertEqual(palette.accent.rgba(for: Appearances.light).hsluv.hue, RGBA(hex: "FF6600")!.hsluv.hue, accuracy: 1)
    // The title bar takes the dark neutral, with its appearance, whatever appearance resolves it.
    assertHex(palette.titleBar.rgba(for: Appearances.light), ColorLevels(base: RGBA(hex: "1F2536")!).backgrounds[1].hex)
    assertHex(palette.titleBar.rgba(for: Appearances.dark), ColorLevels(base: RGBA(hex: "1F2536")!).backgrounds[1].hex)
    XCTAssertEqual(palette.titleBarColorScheme, .dark)

    // Two backgrounds on screen (a Dew Agent chat's tab and the one replacing it): the first going away leaves the
    // wallpaper on under the other; it goes off with the last.
    palette.showsWallpaper = false
    palette.backdropAppeared()
    palette.backdropAppeared()
    palette.backdropDisappeared()
    assertHex(palette.background.rgba(for: Appearances.dark), "1B2636", tolerance: 0)
    palette.backdropDisappeared()
    XCTAssertFalse(palette.showsWallpaper)
    XCTAssertEqual(palette.accent, .accentMain)
  }

  /// The frame over frosted pages (a Dew Agent chat's tab, the Agents hub's) takes the picture's color as the frost shows it,
  /// the average under the veil, but only while every background on screen is frosted: a plain one (a New Page beside it)
  /// keeps the raw average, whichever came or went last (otherwise the hub's raw lavender frame over a warm desktop
  /// cancels to a flat gray-pink sidebar).
  func testFrostedBackgroundsGiveTheFrameTheVeiledAverage() {
    let lavender = RGBA(hex: "B3B6F1")!, night = RGBA(hex: "3E4980")!
    let veiledLight = NewPageBackdrop.Frost.veiled(lavender, dark: false)
    let veiledDark = NewPageBackdrop.Frost.veiled(night, dark: true)
    // Predicted: (221,222,249) light, (31,37,64) dark.
    XCTAssertEqual(veiledLight.r * 255, 221, accuracy: 1); XCTAssertEqual(veiledLight.b * 255, 249, accuracy: 1)
    XCTAssertEqual(veiledDark.r * 255, 31, accuracy: 1); XCTAssertEqual(veiledDark.b * 255, 64, accuracy: 1)

    let light = Palette(setting: .magic, systemIsDark: false)
    light.apply(wallpaper: WallpaperColors(average: lavender))
    light.backdropAppeared(frosted: true)
    assertHex(light.background.rgba(for: Appearances.light), veiledLight.hex)   // frosted alone: the veiled average
    light.backdropAppeared(frosted: false)
    assertHex(light.background.rgba(for: Appearances.light), lavender.hex)   // frosted and plain: the raw average
    // The frosted one leaving first: the plain one's raw average stays.
    light.backdropDisappeared(frosted: true)
    assertHex(light.background.rgba(for: Appearances.light), lavender.hex)   // plain left alone: the raw average
    // Again, the plain one leaving first: the frosted one's color comes back.
    light.backdropAppeared(frosted: true)
    light.backdropDisappeared(frosted: false)
    assertHex(light.background.rgba(for: Appearances.light), veiledLight.hex)   // frosted left alone: the veiled average
    // A background changing kind in place (a reused view): plain, then frosted again.
    light.backdropChangedKind(frosted: false)
    assertHex(light.background.rgba(for: Appearances.light), lavender.hex)   // turned plain in place: the raw average
    light.backdropChangedKind(frosted: true)
    assertHex(light.background.rgba(for: Appearances.light), veiledLight.hex)   // turned frosted in place: the veiled average
    light.backdropDisappeared(frosted: true)
    XCTAssertFalse(light.showsWallpaper, "the last background gone: no wallpaper")

    // Dark: the veil the frost is drawn in (black), reported by the background.
    let dark = Palette(setting: .magic, systemIsDark: true)
    dark.apply(wallpaper: WallpaperColors(average: night))
    dark.frostVeilDark = true
    dark.backdropAppeared(frosted: true)
    assertHex(dark.background.rgba(for: Appearances.dark), veiledDark.hex)   // dark, frosted alone: the average under black
    dark.backdropAppeared(frosted: false)
    assertHex(dark.background.rgba(for: Appearances.dark), night.hex)   // dark, frosted and plain: the raw average
  }

  /// A swipe chain's cover over a chat works out, while the window still shows another page, the colors the chat will
  /// settle to (`frostedFrame`): in Magic, the frame and its levels as frosted backgrounds alone on screen make them.
  /// Each of the wallpaper frame's ways (the average, the neutral, the static background), with and without the
  /// picture's accent, from a white web page, a green page and a New Page.
  func testFrostedFrameIsTheFrameAFrostedChatSettlesTo() {
    let night = RGBA(hex: "1F2536"), light = RGBA(hex: "E9F0FC")
    // A light Mac's veil lightens every average to a light one: only the average there. A dark Mac's veil halves a white
    // average to a light one, so a dark neutral, or else the static background, is the frame.
    let wallpapers: [(String, dark: Bool, WallpaperColors)] = [
      ("average, light Mac", false, WallpaperColors(average: RGBA(hex: "B3B6F1"), neutral: light, neutralDark: night)),
      ("average, dark Mac", true, WallpaperColors(average: RGBA(hex: "3E4980"), neutral: light, neutralDark: night)),
      ("neutral, dark Mac", true, WallpaperColors(average: RGBA(hex: "FFFFFF"), neutral: light, neutralDark: night)),
      ("static background, dark Mac", true, WallpaperColors(average: RGBA(hex: "FFFFFF"), neutral: light, neutralDark: light)),
    ]
    let held: [(String, PageColors?)] = [
      ("a white web page", PageColors(sampledTop: RGBA(hex: "FFFFFF"), background: RGBA(hex: "FFFFFF"))),
      ("a green page", PageColors(sampledTop: RGBA(hex: "1E7B3A"), themeColor: RGBA(hex: "1E7B3A"))),
      ("a New Page", nil),
    ]
    for (way, dark, plain) in wallpapers {
      for accent in [nil, RGBA(hex: "FF6600")] {
        var wallpaper = plain
        wallpaper.accent = accent
        for (page, colors) in held {
          let label = "\(way), \(accent == nil ? "no accent" : "an accent"), from \(page)"
          let palette = Palette(setting: .magic, systemIsDark: dark)
          palette.apply(wallpaper: wallpaper)
          palette.apply(page: colors)
          if colors == nil { palette.backdropAppeared() }
          let ahead = palette.frostedFrame
          // The chain settles on the chat: its page lends no colors, its frosted backdrop replaces whatever showed.
          palette.apply(page: PageColors())
          palette.frostVeilDark = dark
          palette.apply(wallpaper: wallpaper, showsWallpaper: true)
          palette.backdropAppeared(frosted: true)
          if colors == nil { palette.backdropDisappeared() }
          for appearance in [Appearances.light, Appearances.dark] {
            XCTAssertEqual(ahead.background.rgba(for: appearance).hex, palette.background.rgba(for: appearance).hex, label)
          }
          XCTAssertEqual(ahead.levels.light, palette.levels.light, label)
          XCTAssertEqual(ahead.levels.dark, palette.levels.dark, label)
        }
      }
    }
  }

  /// Magic with nothing on screen lending a color selects in plain glass, glass tinted by the background, never a
  /// random color: no per-picture or fallback accent on the pill and tile; the accent itself (buttons, Send) stays the
  /// brand's; the secondary accent falls back to fig, as Light and Dark. Once a page lends one, rows take it, the Agents
  /// hub's as a page's rows do, the last page's accent there as on its buttons.
  func testMagicWithNothingLendingAColorSelectsInPlainGlass() {
    let look = NewPageBackdrop.lavenderSky.light
    let palette = Palette(setting: .magic, systemIsDark: false)
    XCTAssertNotNil(palette.neutralSelection, "Magic, nothing on screen: plain glass")
    XCTAssertEqual(palette.accent, .accentMain, "buttons and Send keep the brand's accent")
    XCTAssertEqual(palette.accentAlt, .accentSide, "no accent source: fig itself, not mandarin re-hued")
    palette.apply(wallpaper: look.wallpaperColors)
    palette.backdropAppeared(frosted: true)
    XCTAssertNotNil(palette.neutralSelection, "the hub's frosted picture, no page before it: plain glass")
    // A page lends an accent; then a page with no colors of its own, as the hub's pages: Magic keeps the last page's
    // accent, and the hub's rows take it as a page's rows do.
    palette.apply(page: PageColors(themeColor: RGBA(hex: "1E88E5")))
    palette.apply(page: PageColors())
    XCTAssertNil(palette.neutralSelection, "the hub after a page: the last page's accent, as page rows")
    palette.backdropDisappeared(frosted: true)
    XCTAssertNil(palette.neutralSelection, "a page's workspace: its accent")
    // Off Magic: the section colors as before.
    palette.setting = .light
    XCTAssertNil(palette.neutralSelection, "Light: Dew's own accent")
  }

  /// Personal with a gray color has no accent of its own: its selection is plain glass, as Magic's with nothing to
  /// follow, not Dew's mandarin; buttons keep mandarin. A colorful one tints rows with its accent.
  func testPersonalGraySelectsInPlainGlass() {
    let palette = Palette(setting: .custom)
    palette.customTheme = CustomTheme(dots: [.init(hue: 40, chroma: 0)])
    XCTAssertFalse(palette.customTheme.hasOwnAccent)
    XCTAssertNotNil(palette.neutralSelection, "gray Personal: plain glass")
    XCTAssertEqual(palette.accent, .accentMain, "buttons keep Dew's mandarin")
    palette.customTheme = CustomTheme(dots: [.init(hue: 200, chroma: 0.8)])
    XCTAssertNil(palette.neutralSelection, "a colorful Personal: its accent")
    palette.customTheme = CustomTheme(dots: [.init(hue: 40, chroma: 0)])
    palette.incognito = true
    XCTAssertEqual(palette.neutralSelection?.page, InkGlass.selection, "incognito wins: Ink glass")
  }

  /// With no website to follow, Magic follows the Mac: a wallpaper whose average disagrees with the Mac's appearance
  /// gives the frame its neutral for the Mac's appearance, so an empty workspace isn't light on a dark Mac.
  func testWallpaperFrameFollowsTheMac() {
    let wallpaper = WallpaperColors(average: RGBA(hex: "E4E8EE"), neutral: RGBA(hex: "F2F4F8"), neutralDark: RGBA(hex: "1F2536"))
    let dark = Palette(setting: .magic, systemIsDark: true, showsWallpaper: true)
    dark.apply(wallpaper: wallpaper)
    XCTAssertEqual(dark.preferredColorScheme, .dark)
    assertHex(dark.background.rgba(for: Appearances.dark), "1F2536", tolerance: 0)
    assertHex(dark.titleBar.rgba(for: Appearances.dark), ColorLevels(base: RGBA(hex: "1F2536")!).backgrounds[1].hex)
    XCTAssertEqual(dark.titleBarColorScheme, .dark)

    let light = Palette(setting: .magic, systemIsDark: false, showsWallpaper: true)
    light.apply(wallpaper: wallpaper)
    XCTAssertEqual(light.preferredColorScheme, .light)
    assertHex(light.background.rgba(for: Appearances.light), "E4E8EE", tolerance: 0)
    XCTAssertEqual(light.titleBarColorScheme, .light)

    // No neutral for the Mac's appearance: the static background, which follows the Mac.
    let bare = Palette(setting: .magic, systemIsDark: true, showsWallpaper: true)
    bare.apply(wallpaper: WallpaperColors(average: RGBA(hex: "E4E8EE")))
    XCTAssertNil(bare.preferredColorScheme)
    XCTAssertEqual(bare.resolvedColorScheme, .dark)
  }

  func testOutputsAreStableWhenInputsDoNotChange() {
    let palette = Palette(setting: .magic)
    palette.apply(page: colorful)
    let background = palette.background, accent = palette.accent, alt = palette.accentAlt
    palette.apply(page: colorful)
    palette.includeFaviconColor = true
    XCTAssertEqual(palette.background, background)
    XCTAssertEqual(palette.accent, accent)
    XCTAssertEqual(palette.accentAlt, alt)
  }

  /// A light ↔ dark change that gives Magic the same outputs (a page color of its own) writes none of them, and the
  /// same appearance again doesn't write `systemIsDark`: an observed write re-renders its readers even when equal.
  func testEqualPaletteUpdatesWriteNothing() {
    func outputsChange(_ palette: Palette, _ change: () -> Void) -> Bool {
      let changed = ShellChangeFlag()
      withObservationTracking {
        _ = (palette.background, palette.titleBar, palette.accent, palette.accentAlt, palette.accentComplement,
             palette.accentHereModifier, palette.frameGradient, palette.frameGrain, palette.frameGlassBoost,
             palette.preferredColorScheme, palette.titleBarColorScheme)
      } onChange: { changed.fired = true }
      change()
      return changed.fired
    }
    func systemChanges(_ palette: Palette, _ change: () -> Void) -> Bool {
      let changed = ShellChangeFlag()
      withObservationTracking { _ = palette.systemIsDark } onChange: { changed.fired = true }
      change()
      return changed.fired
    }
    let palette = Palette(setting: .magic, systemIsDark: false)
    palette.apply(page: colorful)
    let (background, accent, scheme) = (palette.background, palette.accent, palette.preferredColorScheme)
    XCTAssertFalse(outputsChange(palette) { palette.systemIsDark = true }, "the page's own color: dark gives the same outputs")
    XCTAssertFalse(outputsChange(palette) { palette.updateSystemAppearance(Appearances.light) }, "and light again")
    XCTAssertEqual(palette.background, background)
    XCTAssertEqual(palette.accent, accent)
    XCTAssertEqual(palette.preferredColorScheme, scheme)
    XCTAssertFalse(systemChanges(palette) { palette.updateSystemAppearance(Appearances.light) }, "the same appearance writes nothing")
    XCTAssertTrue(systemChanges(palette) { palette.updateSystemAppearance(Appearances.dark) }, "a new appearance is written")

    // A page light enough to give way on a dark Mac still changes the outputs. (Its lightness has to survive
    // `roundedToHPLuv`: a saturated light color such as F4C9A8 is snapped dark there and keeps its own color.)
    let lightPage = PageColors(themeColor: RGBA(hex: "E8F0FE"))
    XCTAssertEqual(lightPage.pageColor(systemIsDark: true), .staticBackground)
    let light = Palette(setting: .magic, systemIsDark: false)
    light.apply(page: lightPage)
    XCTAssertEqual(light.preferredColorScheme, .light)
    XCTAssertTrue(outputsChange(light) { light.systemIsDark = true }, "a light page on a dark Mac: the static background")
    XCTAssertNil(light.preferredColorScheme, "the static background follows the Mac")

    // A wallpaper's neutral title color with no page color follows the Mac: a flip still writes it.
    let wallpaper = Palette(setting: .magic, systemIsDark: false, showsWallpaper: true)
    wallpaper.apply(wallpaper: WallpaperColors(neutral: RGBA(hex: "F2F4F8"), neutralDark: RGBA(hex: "1F2536")))
    XCTAssertEqual(wallpaper.titleBarColorScheme, .light)
    XCTAssertTrue(outputsChange(wallpaper) { wallpaper.systemIsDark = true }, "a wallpaper's neutral title on a dark Mac")
    XCTAssertEqual(wallpaper.titleBarColorScheme, .dark)
  }

  func testEngineStateAndSystemAppearanceInputs() {
    var state = BrowserState()
    state.pageTopColor = RGBA(hex: "202124")
    state.themeColor = RGBA(hex: "3B5998")
    let page = PageColors(state: state)
    XCTAssertEqual(page.sampledTop, state.pageTopColor)
    XCTAssertEqual(page.themeColor, state.themeColor)

    let palette = Palette(setting: .magic)
    palette.updateSystemAppearance(Appearances.dark)
    XCTAssertTrue(palette.systemIsDark)
    palette.updateSystemAppearance(Appearances.light)
    XCTAssertFalse(palette.systemIsDark)
    assertHex(NSColor(hex: "#82B6F5")?.rgba(for: Appearances.light), "82B6F5", tolerance: 0)
    XCTAssertNil(NSColor(hex: "xyz"))
  }

  func testPageTitleColorIgnoresThemeColor() {
    let page = PageColors(themeColor: RGBA(hex: "3B5998"), background: RGBA(hex: "F5F5F5"))
    assertHex(page.pageTitleColor, "F5F5F5", tolerance: 0)
    XCTAssertNil(PageColors(themeColor: RGBA(hex: "3B5998")).pageTitleColor)
    XCTAssertNil(PageColors(faviconAccent: RGBA(hex: "808080")).pageAccentColor(includeFaviconColor: false))
    XCTAssertNotNil(PageColors(faviconAccent: RGBA(hex: "808080")).pageAccentColor(includeFaviconColor: true))
  }

  /// Unified top bar: the band atop the page's card is the page's own top, unrounded (a rounded color left a seam where
  /// the band met the page); the theme color comes before the background.
  func testToolbarColorIsThePagesTopUnrounded() {
    let top = RGBA(r: 0.961, g: 0.953, b: 0.929), theme = RGBA(hex: "3B5998")!, background = RGBA(hex: "E8F0FE")!
    XCTAssertEqual(PageColors(sampledTop: top, themeColor: theme, background: background).toolbarColor, top)
    XCTAssertNotEqual(top.roundedToHPLuv(), top, "the palette's rounding would have changed it")
    XCTAssertEqual(PageColors(themeColor: theme, background: background).toolbarColor, theme)
    XCTAssertEqual(PageColors(background: background).toolbarColor, background)
    XCTAssertNil(PageColors(faviconAccent: theme).toolbarColor, "the favicon never colors the band")
  }

  // MARK: Liquid Glass frame

  /// On the solid frame, views drawn on it paint the frame color and highlight with Background 2; on the glass frame
  /// they leave the glass clear and highlight with Background 3 see-through: a shade in the frame's hue that over the
  /// frame is Background 3 (a dark page's in any window).
  func testFrameFillAndHighlightFollowTheGlassFrame() {
    let palette = Palette(setting: .magic)
    palette.apply(page: PageColors(themeColor: RGBA(hex: "3B5998")))
    XCTAssertFalse(palette.glassFrame, "off until the app turns it on")
    XCTAssertEqual(palette.frameFill, palette.background)
    let page = palette.background.rgba(for: Appearances.light)
    assertHex(palette.frameHighlight.rgba(for: Appearances.light), ColorLevels(base: page).backgrounds[1].hex, tolerance: 0)

    palette.glassFrame = true
    XCTAssertEqual(palette.frameFill, .clear)
    let onPage = palette.frameHighlight.rgba(for: Appearances.light)
    XCTAssertFalse(page.prefersLightScheme, "a dark page")
    XCTAssertLessThan(onPage.a, 0.5, "see-through")
    assertHex(onPage.composited(over: page), ColorLevels(base: page).backgrounds[2].hex, tolerance: 1)

    let fixed = Palette(setting: .system)
    fixed.glassFrame = true
    for (appearance, levels) in [(Appearances.light, ThemeLevels.fixed.light), (Appearances.dark, ThemeLevels.fixed.dark)] {
      let chip = fixed.frameHighlight.rgba(for: appearance)
      XCTAssertLessThan(chip.a, 0.5, "see-through")
      assertHex(chip.composited(over: levels.base), levels.backgrounds[2].hex, tolerance: 1)
    }
  }

  /// The glass chip changes the frame's lightness at least as much as the solid frame's step (Background 2, in HSLuv
  /// lightness): on the static theme in either appearance and on Magic frames from page colors of every
  /// lightness (snapped to dark or light ones, `roundedToHPLuv`), each over a white and a black desktop. The white chip
  /// it replaced changed a light window's near-white glass by under half a point (found: hovering a workspace
  /// showed nothing).
  func testGlassHighlightIsVisibleOnTheFrame() {
    func over(_ top: RGBA, _ bottom: RGBA) -> RGBA {
      RGBA(r: top.r * top.a + bottom.r * (1 - top.a), g: top.g * top.a + bottom.g * (1 - top.a),
           b: top.b * top.a + bottom.b * (1 - top.a))
    }
    func change(_ a: RGBA, _ b: RGBA) -> Double { abs(a.hsluv.lightness - b.hsluv.lightness) }
    func check(_ palette: Palette, dark: Bool, _ name: String) {
      let appearance = dark ? Appearances.dark : Appearances.light
      let theme = palette.background.rgba(for: appearance)
      let solidStep = change(palette.levels.background2.rgba(for: appearance), theme)
      var tint = theme
      tint.a = Palette.glassFillOpacity(dark: dark)
      for desktop in [RGBA(r: 1, g: 1, b: 1), RGBA(r: 0, g: 0, b: 0)] {
        let frame = over(tint, desktop)
        let hovered = over(palette.frameHighlight.rgba(for: appearance), frame)
        XCTAssertGreaterThanOrEqual(change(hovered, frame), solidStep,
                                    "\(name) (\(theme.hex)), \(dark ? "dark" : "light") window, \(desktop.hex) desktop: the chip moves the frame by at least the solid frame's step")
      }
    }

    let palette = Palette(setting: .system)
    palette.glassFrame = true
    check(palette, dark: false, "static theme")
    check(palette, dark: true, "static theme")

    let magic = Palette(setting: .magic)
    magic.glassFrame = true
    var windows: Set<ColorScheme> = []
    for saturation in [40.0, 80.0] {
      for lightness in stride(from: 5.0, through: 95.0, by: 5.0) {
        magic.apply(page: PageColors(themeColor: RGBA(hsluv: HSLuvColor(hue: 250, saturation: saturation, lightness: lightness))))
        guard let scheme = magic.preferredColorScheme else { continue }
        windows.insert(scheme)
        check(magic, dark: scheme == .dark, "Magic page color, saturation \(Int(saturation)), lightness \(Int(lightness))")
      }
    }
    XCTAssertEqual(windows, [.light, .dark], "Magic frames in both kinds of window")
  }

  /// The frame color fills 85 % of the glass in a dark window and 65 % in a light one (the views pass the appearance
  /// they're drawn in).
  func testGlassFillByAppearance() {
    XCTAssertEqual(Palette.glassFillOpacity(dark: true), 0.85)
    XCTAssertEqual(Palette.glassFillOpacity(dark: false), 0.65)
  }

  /// Incognito (Ink glass): dark whatever the theme and the Mac's appearance, the ink frame and bands, the brand accents,
  /// no color from the page or the wallpaper in Magic, neutral selections and an almost opaque glass; web content isn't
  /// forced dark. Leaving incognito brings the theme's colors back.
  func testIncognitoIsInkGlassWhateverTheThemeAndPage() {
    for setting in ColorSchemeSetting.allCases {
      for systemIsDark in [false, true] {
        let palette = Palette(setting: setting, systemIsDark: systemIsDark, incognito: true)
        palette.apply(page: colorful)
        palette.apply(wallpaper: WallpaperColors(average: RGBA(hex: "C0392B"), accent: RGBA(hex: "42CA7C")))
        palette.showsWallpaper = true
        let name = "\(setting), \(systemIsDark ? "dark" : "light") Mac"
        XCTAssertEqual(palette.preferredColorScheme, .dark, name)
        XCTAssertEqual(palette.titleBarColorScheme, .dark, name)
        assertHex(palette.background.rgba(for: Appearances.light), "121216", tolerance: 0)
        assertHex(palette.titleBar.rgba(for: Appearances.light), "18181C", tolerance: 0)
        XCTAssertEqual(palette.accent, .accentMain, name)
        XCTAssertEqual(palette.accentAlt, .accentSide, name)
        XCTAssertEqual(palette.webContentColorScheme, setting.webViewColorScheme, "pages keep their own colors: \(name)")
      }
    }
    let palette = Palette(setting: .magic, incognito: true)
    XCTAssertEqual(palette.frameGlassFillOpacity(dark: true), InkGlass.glassFillOpacity)
    XCTAssertEqual(palette.frameGlassFillOpacity(dark: false), InkGlass.glassFillOpacity)
    XCTAssertGreaterThan(InkGlass.glassFillOpacity, Palette.glassFillOpacity(dark: true), "almost opaque: more than a dark window's glass")
    XCTAssertEqual(palette.neutralSelection?.page, InkGlass.selection)
    XCTAssertEqual(palette.neutralSelection?.tile, InkGlass.tileSelection)

    palette.apply(page: PageColors(themeColor: RGBA(hex: "3B5998")))
    palette.incognito = false
    let expected = RGBA(hex: "3B5998")!.roundedToAccent(targetSaturation: palette.colorfulTargetSaturation)!
    assertHex(palette.accent.rgba(for: Appearances.light), expected.hex)
    XCTAssertNil(palette.neutralSelection)
    XCTAssertEqual(palette.frameGlassFillOpacity(dark: true), Palette.glassFillOpacity(dark: true))
  }

  /// Page color order: sampled top → theme color → background for the page
  /// color; the background never becomes the accent. The engine doesn't report the background as the sampled top: that
  /// would put it ahead of the theme color and make it an accent candidate.
  func testPageColorOrder() {
    let theme = RGBA(hex: "3B5998")!, background = RGBA(hex: "E8F0FE")!
    let colors = PageColors(sampledTop: nil, themeColor: theme, background: background)
    XCTAssertEqual(colors.pageColor(systemIsDark: false), .color(theme.roundedToHPLuv().highlighted(.low)), "theme color before the background")
    XCTAssertEqual(PageColors(background: RGBA(hex: "C0392B")!).accentCandidate(), nil, "a background alone is never the accent")
    XCTAssertEqual(PageColors(background: background).pageTitleColor, background.roundedToHPLuv(), "the title bar falls back to the background")
  }

  func testAtomicApplyWallpaperMatchesSequentialUpdates() {
    let wp = WallpaperColors(average: RGBA(hex: "C0392B"), accent: RGBA(hex: "42CA7C"))
    let sequential = Palette(setting: .magic, systemIsDark: false)
    sequential.apply(wallpaper: wp)
    sequential.showsWallpaper = true

    let atomic = Palette(setting: .magic, systemIsDark: false)
    atomic.apply(wallpaper: wp, showsWallpaper: true)

    XCTAssertEqual(atomic.showsWallpaper, sequential.showsWallpaper)
    for appearance in [Appearances.light, Appearances.dark] {
      assertHex(atomic.background.rgba(for: appearance), sequential.background.rgba(for: appearance).hex, tolerance: 0)
      assertHex(atomic.titleBar.rgba(for: appearance), sequential.titleBar.rgba(for: appearance).hex, tolerance: 0)
      assertHex(atomic.accent.rgba(for: appearance), sequential.accent.rgba(for: appearance).hex, tolerance: 0)
    }
    XCTAssertEqual(atomic.preferredColorScheme, sequential.preferredColorScheme)
  }
}
