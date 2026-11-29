import AppKit
import SwiftUI
import XCTest
@testable import DewCore

final class BrandAssetsTests: XCTestCase {
  func testAllBrandColorsLoadFromFrameworkCatalog() {
    for color in BrandColor.allCases {
      XCTAssertNotNil(NSColor(named: color.rawValue, bundle: .dewCore), color.rawValue)
    }
  }

  func testStaticBackgroundResolvesPerAppearance() {
    assertHex(Color.staticBackground.rgba(for: Appearances.light), "FFFCFA", tolerance: 0)
    assertHex(Color.staticBackground.rgba(for: Appearances.dark), "15171E", tolerance: 0)
    assertHex(Color.alert.rgba(for: Appearances.light), "EA1942", tolerance: 1)
    assertHex(Color.brandOrange.rgba(for: Appearances.dark), "F79C6D", tolerance: 0)
    XCTAssertEqual(Color.heavyShadow.rgba(for: Appearances.dark).a, 0, accuracy: 0.001)
    XCTAssertEqual(Color.heavyShadow.rgba(for: Appearances.light).a, 0.18, accuracy: 0.001)
  }

  func testDisplayP3BrandColoursKeepP3Components() {
    // Theme maths reads the raw P3 components (old getRed behaviour)...
    assertHex(Swatch.mandarin.rgba(for: Appearances.light), "F75C00", tolerance: 0)
    assertHex(Swatch.mandarin.rgba(for: Appearances.dark), "FF9957", tolerance: 0)
    // ...while the engine-facing conversion maps them into sRGB (mandarin is out of gamut).
    let srgb = Swatch.mandarin.srgbRGBA(for: Appearances.light)
    XCTAssertLessThan(srgb.g, 0.34) // P3 green 0.361 is about 0.30 in sRGB
    // The accent is the brand's mandarin, and its marks read at 3:1 on the light glass; so do raspberry's and fig's
    // (design rule C10: icons and state marks 3:1).
    assertHex(Color.accentMain.rgba(for: Appearances.light), "F75C00", tolerance: 0)
    assertHex(Color.accentMain.rgba(for: Appearances.dark), "FF9957", tolerance: 0)
    for (name, color) in [("mandarin", Color.accentMain), ("raspberry", Swatch.raspberry), ("fig", Swatch.fig)] {
      XCTAssertGreaterThanOrEqual(color.srgbRGBA(for: Appearances.light).contrastRatio(with: Palette.lightGlass), 3,
                                  "\(name) readable on the light glass")
    }
    assertHex(Swatch.raspberry.rgba(for: Appearances.light), "FF405C", tolerance: 0)
    assertHex(Swatch.raspberry.rgba(for: Appearances.dark), "FF859E", tolerance: 0)
    assertHex(Swatch.fig.rgba(for: Appearances.light), "9C6BFF", tolerance: 0)
    assertHex(Swatch.fig.rgba(for: Appearances.dark), "C7A8FF", tolerance: 0)
    // The brand's mandarin re-hued to 273.2 (raw P3 components).
    let alt = Swatch.mandarin.withHue(273.2)
    XCTAssertEqual(alt.hsluv(for: Appearances.light).hue, 273.2, accuracy: 0.05)
    assertHex(alt.rgba(for: Appearances.light), "9B77FF")
  }

  func testFixedCatalogColoursIgnoreTheAppearanceTheyAreDrawnIn() {
    // `color(dark:)`: one appearance's value, the same whatever the view's appearance (the sign-in spark, incognito's tag).
    let lightMandarin = BrandColor.mandarin.color(dark: false)
    assertHex(lightMandarin.rgba(for: Appearances.dark), "F75C00", tolerance: 0)
    assertHex(BrandColor.fig.color(dark: true).rgba(for: Appearances.light), "C7A8FF", tolerance: 1)
  }

  func testCustomSymbolsAndImagesLoad() {
    for symbol in DewSymbol.allCases {
      XCTAssertNotNil(DewImage.nsImage(named: symbol.rawValue), symbol.rawValue)
    }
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
