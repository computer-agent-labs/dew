import AppKit
import XCTest
@testable import DewCore

final class BrandAssetsTests: XCTestCase {
  func testAllBrandColorsLoadFromFrameworkCatalog() {
    for color in BrandColor.allCases {
      XCTAssertNotNil(NSColor(named: color.rawValue, bundle: .dewCore), color.rawValue)
    }
  }

  func testStaticBackgroundResolvesPerAppearance() {
    assertHex(NSColor.staticBackground.rgba(for: Appearances.light), "FFFCFA", tolerance: 0)
    assertHex(NSColor.staticBackground.rgba(for: Appearances.dark), "15171E", tolerance: 0)
    assertHex(NSColor.alert.rgba(for: Appearances.light), "EA1942", tolerance: 1)
    // Warning is the role palette's sunrise (#F4810C / #FAA72D); its words read at 4.5:1 on every light level, sunrise itself on
    // the dark ones (design rule C17).
    assertHex(NSColor.warning.rgba(for: Appearances.light), "F4810C", tolerance: 0)
    assertHex(NSColor.warningInk.rgba(for: Appearances.dark), "FAA72D", tolerance: 0)
    for background in ColorLevels(base: ColorLevels.lightZero).backgrounds {
      XCTAssertGreaterThanOrEqual(NSColor.warningInk.srgbRGBA(for: Appearances.light).contrastRatio(with: background), Contrast.text)
    }
  }

  func testDisplayP3BrandColorsKeepP3Components() {
    // Theme maths reads the raw P3 components (old getRed behavior)...
    assertHex(Swatch.mandarin.rgba(for: Appearances.light), "F75C00", tolerance: 0)
    assertHex(Swatch.mandarin.rgba(for: Appearances.dark), "FF7133", tolerance: 0)
    // ...while the engine-facing conversion maps them into sRGB (mandarin is out of gamut).
    let srgb = Swatch.mandarin.srgbRGBA(for: Appearances.light)
    XCTAssertLessThan(srgb.g, 0.34) // P3 green 0.361 is about 0.30 in sRGB
    // The accent is the brand's mandarin, and its marks read at 3:1 on the light glass; so do raspberry's and fig's
    // (design rule C10: icons and state marks 3:1).
    assertHex(NSColor.accentMain.rgba(for: Appearances.light), "F75C00", tolerance: 0)
    assertHex(NSColor.accentMain.rgba(for: Appearances.dark), "FF7133", tolerance: 0)
    for (name, color) in [("mandarin", NSColor.accentMain), ("raspberry", Swatch.raspberry), ("fig", Swatch.fig)] {
      XCTAssertGreaterThanOrEqual(color.srgbRGBA(for: Appearances.light).contrastRatio(with: Palette.lightGlass), 3,
                                  "\(name) readable on the light glass")
    }
    assertHex(Swatch.raspberry.rgba(for: Appearances.light), "FF405C", tolerance: 0)
    assertHex(Swatch.raspberry.rgba(for: Appearances.dark), "FF6673", tolerance: 0)
    assertHex(Swatch.fig.rgba(for: Appearances.light), "9C6BFF", tolerance: 0)
    assertHex(Swatch.fig.rgba(for: Appearances.dark), "A67FFF", tolerance: 0)
    // The brand's mandarin re-hued to 273.2 (raw P3 components).
    let alt = Swatch.mandarin.withHue(273.2)
    XCTAssertEqual(alt.rgba(for: Appearances.light).hsluv.hue, 273.2, accuracy: 0.05)
    assertHex(alt.rgba(for: Appearances.light), "9B77FF")
  }

  func testFixedCatalogColorsIgnoreTheAppearanceTheyAreDrawnIn() {
    // `nsColor(dark:)`: one appearance's value, the same whatever the view's appearance (the sign-in spark, incognito's tag).
    let lightMandarin = BrandColor.mandarin.nsColor(dark: false)
    assertHex(lightMandarin.rgba(for: Appearances.dark), "F75C00", tolerance: 0)
    assertHex(BrandColor.fig.nsColor(dark: true).rgba(for: Appearances.light), "A67FFF", tolerance: 1)
  }

  func testCustomSymbolsAndImagesLoad() {
    for symbol in DewSymbol.allCases {
      XCTAssertNotNil(DewImage.nsImage(named: symbol.rawValue), symbol.rawValue)
    }
    // A custom symbol is a real symbol: it sizes with the point size asked for, as an SF Symbol does (the All workspaces
    // tile's still box, as `SymbolImages` sizes it).
    let box = DewImage.nsImage(named: DewSymbol.clutterBox.rawValue)
    let heights = [CGFloat(16), 64].compactMap { box?.withSymbolConfiguration(.init(pointSize: $0, weight: .regular))?.size.height }
    XCTAssertEqual(heights.count, 2, "clutter.box takes a symbol configuration")
    if heights.count == 2 { XCTAssertEqual(heights[1] / heights[0], 4, accuracy: 0.4, "heights \(heights)") }
    XCTAssertNotNil(DewImage.nsImage(named: "noise"))
    XCTAssertNotNil(DewImage.nsImage(named: "logo_icon"))
    // Every member-card mascot is in the catalog, and the list has no repeats (a repeat would weigh one mascot double).
    XCTAssertEqual(Set(MemberMascot.keys).count, MemberMascot.keys.count)
    for key in MemberMascot.keys {
      XCTAssertNotNil(DewImage.nsImage(named: MemberMascot.assetName(key)), key)
    }
    // And every landscape behind them.
    for landscape in MemberLandscape.allCases {
      XCTAssertNotNil(DewImage.nsImage(named: landscape.assetName), landscape.rawValue)
    }
  }

  /// The Dew mark of each app icon, the small picture (a sidebar row's 15 pt) and the big one (Sign in's 44 pt): the
  /// icon's own art with no tile (its corners are see-through), in a Light and a Dark look.
  func testTheDewMarkIsEachIconsArtWithoutItsTileInLightAndDark() {
    var lights: Set<Data> = []
    for icon in ["dew", "luna", "nebula", "neptune", "mars"] {
      for points: CGFloat in [15, 44] {
        let name = DewImage.markName(icon, points: points)
        guard let image = DewImage.nsImage(named: name) else { XCTFail("no \(name)"); continue }
        let light = Self.bitmap(image, .aqua), dark = Self.bitmap(image, .darkAqua)
        XCTAssertNotEqual(light?.representation(using: .png, properties: [:]), dark?.representation(using: .png, properties: [:]),
                          "\(name) has its Dark look")
        for rep in [light, dark] {
          XCTAssertEqual(rep?.colorAt(x: 0, y: 0)?.alphaComponent ?? 1, 0, accuracy: 0.01, "\(name) has no tile")
          XCTAssertGreaterThan(rep.map { $0.colorAt(x: $0.pixelsWide / 2, y: $0.pixelsHigh / 3)?.alphaComponent ?? 0 } ?? 0, 0.99,
                               "\(name)'s sun")
        }
        if let png = light?.representation(using: .png, properties: [:]) { lights.insert(png) }
      }
    }
    XCTAssertEqual(lights.count, 10, "each icon its own mark, at each size")
  }

  private static func bitmap(_ image: NSImage, _ appearance: NSAppearance.Name) -> NSBitmapImageRep? {
    var rep: NSBitmapImageRep?
    NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
      rep = image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init(cgImage:))
    }
    return rep
  }
}
