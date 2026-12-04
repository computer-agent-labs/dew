import AppKit
import XCTest
@testable import DewCore

/// Lab vs product, and Dew's only glass. The product (plain `make test`) is our
/// glass, the desktop picture and colour set c3, fixed: no launch argument
/// or `DEW_GLASS*` variable changes it, strict, proof, the census, the glow switch and the tests are off, and it has no
/// Apple's glass to fall back to: where ours can't draw it shows our flat colour. The lab (`make test GLASS=lab`:
/// `DEW_MAX_GLASS_LAB`) still reads its switches and keeps Apple's arm for benchmarks.
final class MaxGlassProductTests: XCTestCase {
  /// Every glass switch the code reads through `MaxGlass.value`, each with a value that would change the product.
  private let switches: [(prefix: String, argument: String, variable: String)] = [
    ("--dew-glass=", "--dew-glass=system", "DEW_GLASS"),
    ("--dew-glass=", "--dew-glass=off", "DEW_GLASS"),
    ("--dew-glass=", "--dew-glass=offall", "DEW_GLASS"),
    ("--dew-glass-backdrop=", "--dew-glass-backdrop=apple", "DEW_GLASS_BACKDROP"),
    ("--dew-glass-backdrop=", "--dew-glass-backdrop=live", "DEW_GLASS_BACKDROP"),
    ("--dew-glass-colour=", "--dew-glass-colour=old", "DEW_GLASS_COLOUR"),
    ("--dew-glass-scale=", "--dew-glass-scale=0.25", "DEW_GLASS_SCALE"),
    ("--dew-glass-filter=", "--dew-glass-filter=apple", "DEW_GLASS_FILTER"),
    ("--dew-glass-fill=", "--dew-glass-fill=0.5", "DEW_GLASS_FILL"),
    ("--dew-glass-proof=", "--dew-glass-proof=/tmp/proof", "DEW_GLASS_PROOF"),
    ("--dew-glass-census=", "--dew-glass-census=/tmp/census", "DEW_GLASS_CENSUS"),
    ("--dew-glass-test=", "--dew-glass-test=seethrough", "DEW_GLASS_TEST"),
    ("--dew-glass-test=", "--dew-glass-test=unsupported", "DEW_GLASS_TEST"),
    ("--dew-glass-test=", "--dew-glass-test=reducetransparency", "DEW_GLASS_TEST"),
    ("--dew-glass-test=", "--dew-glass-test=increasecontrast", "DEW_GLASS_TEST"),
  ]

  /// Never Apple's glass, supported or not: where the private classes are missing, or Reduce Transparency is on, every
  /// glass is our flat colour (grey 0.17 dark, 0.93 light). `MaxGlassView` passes `drawsFlat` to the recipe as its
  /// "reduce transparency", so both cases draw what this checks.
  func testWhereOursCantDrawItIsOurFlatColour() {
    XCTAssertTrue(MaxGlassRecipe.drawsFlat(reduceTransparency: false, supported: false))
    XCTAssertTrue(MaxGlassRecipe.drawsFlat(reduceTransparency: true, supported: true))
    XCTAssertFalse(MaxGlassRecipe.drawsFlat(reduceTransparency: false, supported: true))
    XCTAssertEqual(MaxGlass.drawsFlat, MaxGlass.reducesTransparency || !MaxGlass.isSupported)
    // A plain layer, as `makeBackdrop` gives where the classes are missing: no filter on it, our grey over it.
    let backdrop = CALayer(), tone = CALayer()
    for dark in [false, true] {
      MaxGlassRecipe.apply(to: backdrop, tone: tone, dark: dark, reduceTransparency: true)
      XCTAssertNil(backdrop.filters, "dark \(dark)")
      XCTAssertEqual(tone.backgroundColor, MaxGlassRecipe.reducedFill(dark: dark), "dark \(dark)")
      XCTAssertEqual(MaxGlass.flatColour(dark: dark), MaxGlassRecipe.reducedFill(dark: dark))
      XCTAssertEqual(tone.backgroundColor?.components?.first ?? -1, dark ? 0.17 : 0.93, accuracy: 1e-6)
      XCTAssertEqual(tone.backgroundColor?.alpha, 1)   // opaque: never an empty or see-through glass
    }
    XCTAssertEqual(MaxGlass.mode, .own)   // the arm stays ours either way
  }

  /// Glass over the desktop goes clear only over the picture (or the plain frame), never over the flat colour: there
  /// each glass draws the flat colour itself, opaque, so nothing under it reads through.
  @MainActor func testGlassIsNeverClearOverTheFlatColour() {
    XCTAssertTrue(MaxGlassWallpaper.clearsOverDesktop(shows: "wallpaper"))
    XCTAssertTrue(MaxGlassWallpaper.clearsOverDesktop(shows: "plain"))
    XCTAssertFalse(MaxGlassWallpaper.clearsOverDesktop(shows: "solid"))
    XCTAssertFalse(MaxGlassWallpaper.clearsOverDesktop(shows: "live"))
    XCTAssertTrue(MaxGlassWallpaper.backed(shows: "solid"))   // the window itself stays opaque
  }

  /// An opaque interior cutout (e.g. a Mini Window's web page) splits the backdrop into up to four non-overlapping
  /// strips covering the visible chrome with zero gaps and zero overlap with the interior.
  @MainActor func testOpaqueCutoutSplitsIntoNonOverlappingStrips() {
    let bounds = CGRect(x: 0, y: 0, width: 600, height: 600)
    let cutout = CGRect(x: 17, y: 63, width: 566, height: 512)
    let strips = MaxGlassCutout(page: cutout).regions(in: bounds)
    XCTAssertEqual(strips?.count, 4)
    if let strips {
      for (i, a) in strips.enumerated() {
        XCTAssertTrue(bounds.contains(a), "strip \(i) stays within bounds")
        XCTAssertTrue(a.intersection(cutout).isEmpty, "strip \(i) never overlaps opaque interior")
        for b in strips.dropFirst(i + 1) {
          XCTAssertTrue(a.intersection(b).isEmpty, "strips never overlap each other")
        }
      }
      let stripArea = strips.reduce(0) { $0 + $1.width * $1.height }
      let totalArea = bounds.width * bounds.height
      XCTAssertEqual(stripArea + cutout.width * cutout.height, totalArea, accuracy: 0.5)
      XCTAssertLessThan(stripArea / totalArea, 0.25)
    }

    // Degenerate or tiny cutouts fall back to a single full-bounds backdrop.
    XCTAssertNil(MaxGlassCutout(page: CGRect(x: 100, y: 100, width: 20, height: 20)).regions(in: bounds))
    XCTAssertNil(MaxGlassCutout(page: cutout).regions(in: .zero))

    // Fractional cutouts snap inward so strips slightly widen rather than leaving sub-pixel seams.
    let fractional = MaxGlassCutout(page: CGRect(x: 16.4, y: 62.6, width: 566.2, height: 512.2)).regions(in: bounds)
    XCTAssertEqual(fractional?.count, 4)
    if let fractional {
      let snapped = CGRect(x: 17, y: 63, width: 565, height: 511)
      let area = fractional.reduce(0) { $0 + $1.width * $1.height }
      XCTAssertEqual(area + snapped.width * snapped.height, bounds.width * bounds.height, accuracy: 0.5)
    }

    let rounded = MaxGlassCutout(page: cutout, cornerRadius: 9)
    let corners = [
      CGRect(x: 17, y: 63, width: 14, height: 14), CGRect(x: 17, y: 561, width: 14, height: 14),
      CGRect(x: 569, y: 63, width: 14, height: 14), CGRect(x: 569, y: 561, width: 14, height: 14),
    ]
    XCTAssertEqual(rounded.regions(in: bounds), (strips ?? []) + corners)
  }

  @MainActor func testPageCutoutKeepsCaptureGroupsOutOfThePageInterior() throws {
    guard !MaxGlassRecipe.drawsFlat, !MaxGlassSpatial.liveTrial else { throw XCTSkip("Live strip backdrops unavailable") }
    let bounds = CGRect(x: 0, y: 0, width: 600, height: 600)
    let cutout = MaxGlassCutout(page: CGRect(x: 9, y: 45, width: 582, height: 546), cornerRadius: 9)
    func regions(in view: MaxGlassView) -> [CALayer] {
      (view.layer?.sublayers ?? []).filter { !$0.isHidden && $0.frame != bounds }
    }
    func groups(in view: MaxGlassView) throws -> [String: CGRect] {
      var groups: [String: CGRect] = [:]
      for layer in regions(in: view) {
        let group = try XCTUnwrap(layer.value(forKey: "groupName") as? String)
        groups[group] = (groups[group] ?? .null).union(layer.frame)
      }
      return groups
    }
    let view = MaxGlassView(frame: bounds)
    let otherView = MaxGlassView(frame: bounds)
    for glass in [view, otherView] {
      glass.opaqueCutout = cutout
      glass.layoutSubtreeIfNeeded()
      XCTAssertEqual(regions(in: glass).map(\.frame), cutout.regions(in: bounds))
      let pageInterior = cutout.page.insetBy(dx: 14, dy: 14)
      for capture in try groups(in: glass).values {
        XCTAssertTrue(capture.intersection(pageInterior).isEmpty, "Opposite strips must have separate capture groups")
      }
    }
    XCTAssertTrue(try Set(groups(in: view).keys).isDisjoint(with: groups(in: otherView).keys))

    view.opaqueCutout = nil
    view.layoutSubtreeIfNeeded()
    XCTAssertTrue(regions(in: view).isEmpty)
    XCTAssertFalse(regions(in: otherView).isEmpty)
  }

  #if DEW_MAX_GLASS_LAB
  func testTheLabReadsItsSwitches() {
    for s in switches {
      let value = String(s.argument.dropFirst(s.prefix.count))
      XCTAssertEqual(MaxGlass.value(s.prefix, arguments: [s.argument], environment: [:]), value, s.argument)
      XCTAssertEqual(MaxGlass.value(s.prefix, arguments: [], environment: [s.variable: value]), value, s.variable)
    }
  }

  /// The lab keeps Apple's glass for benchmarks (APPLE-ARM): the arms and the backdrop.
  func testTheLabKeepsApplesArm() {
    XCTAssertEqual(MaxGlass.Mode(rawValue: "system"), .system)
    XCTAssertEqual(MaxGlass.Backdrop(rawValue: "apple"), .apple)
    XCTAssertEqual(MaxGlass.Filter(rawValue: "apple"), .apple)
  }

  /// The arm line says it's the lab, and the lab logs the desktop in full.
  func testTheLabSaysSoAndLogsTheDesktopInFull() {
    XCTAssertEqual(MaxGlass.build, "lab")
    let picture = MaxGlassDesktop.Source.file(URL(fileURLWithPath: "/Users/someone/Pictures/x.heic"))
    XCTAssertEqual(picture.logged, "\(picture)")
  }
  #else
  /// Every glass switch and variable, given both ways: none is read. The readers outside `MaxGlass.value` are fixed off
  /// at compile time (`testTheProductHasNoMeasuringSwitches`).
  func testTheProductIgnoresEverySwitch() {
    for s in switches {
      let value = String(s.argument.dropFirst(s.prefix.count))
      XCTAssertNil(MaxGlass.value(s.prefix, arguments: [s.argument], environment: [s.variable: value]), s.argument)
      XCTAssertNil(MaxGlass.value(s.prefix, arguments: [], environment: [s.variable: value]), s.variable)
      XCTAssertNil(MaxGlass.value(s.prefix, arguments: [s.argument], environment: [:]), s.argument)
    }
    // What they'd have changed, as this run reads it.
    XCTAssertEqual(MaxGlass.mode, .own)
    XCTAssertEqual(MaxGlass.initialBackdrop, .wallpaper)
    XCTAssertEqual(MaxGlass.filter, .own)
    XCTAssertTrue(MaxGlass.tests.isEmpty)
    XCTAssertFalse(MaxGlass.tests.contains("unsupported"))
    XCTAssertFalse(MaxGlass.tests.contains("reducetransparency"))
    XCTAssertEqual(MaxGlass.reducesTransparency, NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
    XCTAssertFalse(MaxGlass.tests.contains("increasecontrast"))
    XCTAssertEqual(MaxGlass.increasesContrast, NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
  }

  /// No Apple's glass to choose: the product's arm, backdrop and filter have no Apple's case at all.
  func testTheProductHasNoApplesGlass() {
    for name in ["system", "off", "offall"] { XCTAssertNil(MaxGlass.Mode(rawValue: name), name) }
    XCTAssertNil(MaxGlass.Backdrop(rawValue: "apple"))
    XCTAssertEqual(MaxGlass.Backdrop.allCases, [.wallpaper, .live, .plain])
    XCTAssertNil(MaxGlass.Filter(rawValue: "apple"))
  }

  func testTheProductIsOurGlassOnTheDesktopPictureInC3() {
    XCTAssertEqual(MaxGlass.mode, .own)   // never Apple's: where ours can't draw, our flat colour
    XCTAssertEqual(MaxGlass.initialBackdrop, .wallpaper)
    XCTAssertEqual(MaxGlassColour.launchConstants, .run4Spatial)
    XCTAssertEqual(MaxGlassColour.launchConstants.rawValue, "c3")
    XCTAssertEqual(MaxGlass.filter, .own)
    XCTAssertEqual(MaxGlass.scale, 0.5)
    XCTAssertNil(MaxGlass.fill)
  }

  /// The arm line says it's the product, and the product logs the kind of desktop, never a path from the home folder.
  func testTheProductSaysSoAndLogsOnlyTheKindOfDesktop() {
    XCTAssertEqual(MaxGlass.build, "product")
    let home = "/Users/someone/Pictures/x.heic"
    let sources: [(MaxGlassDesktop.Source, String)] = [
      (.file(URL(fileURLWithPath: home)), "picture"),
      (.image(URL(fileURLWithPath: home), index: 2, look: "dark"), "picture"),
      (.aerial(URL(fileURLWithPath: home), name: "Golden Gate"), "Aerial"),
      (.colour(red: 0, green: 0, blue: 1), "colour"),
      (.unreadable("unreadable file: picture \(home)"), "fallback: Dew couldn't read your desktop picture"),
    ]
    for (source, kind) in sources {
      XCTAssertEqual(source.logged, kind)
      XCTAssertFalse(source.logged.contains("/"), source.logged)
    }
  }

  func testTheProductHasNoMeasuringSwitches() {
    XCTAssertFalse(MaxGlass.strict)
    XCTAssertNil(MaxGlass.proofFile)
    XCTAssertTrue(MaxGlass.tests.isEmpty)
    XCTAssertNil(MaxGlass.colourAsked)
  }
  #endif
}
