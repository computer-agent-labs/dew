#if DEW_MAX_GLASS
import XCTest
@testable import DewCore

/// Lab vs product. The product build
/// (`make test GLASS=own`: `DEW_MAX_GLASS` alone) is our glass, the desktop picture and colour set c3, fixed: no launch
/// argument or `DEW_GLASS*` variable changes it, and strict, proof, the glow switch and the tests are off. The lab
/// (`GLASS=max`: `DEW_MAX_GLASS_LAB` too) still reads its switches.
final class MaxGlassProductTests: XCTestCase {
  private let switches: [(prefix: String, argument: String, variable: String)] = [
    ("--dew-glass=", "--dew-glass=system", "DEW_GLASS"),
    ("--dew-glass-backdrop=", "--dew-glass-backdrop=live", "DEW_GLASS_BACKDROP"),
    ("--dew-glass-colour=", "--dew-glass-colour=old", "DEW_GLASS_COLOUR"),
    ("--dew-glass-scale=", "--dew-glass-scale=0.25", "DEW_GLASS_SCALE"),
    ("--dew-glass-filter=", "--dew-glass-filter=apple", "DEW_GLASS_FILTER"),
    ("--dew-glass-fill=", "--dew-glass-fill=0.5", "DEW_GLASS_FILL"),
    ("--dew-glass-proof=", "--dew-glass-proof=/tmp/proof", "DEW_GLASS_PROOF"),
    ("--dew-glass-test=", "--dew-glass-test=seethrough", "DEW_GLASS_TEST"),
  ]

  #if DEW_MAX_GLASS_LAB
  func testTheLabReadsItsSwitches() {
    for s in switches {
      let value = String(s.argument.dropFirst(s.prefix.count))
      XCTAssertEqual(MaxGlass.value(s.prefix, arguments: [s.argument], environment: [:]), value, s.argument)
      XCTAssertEqual(MaxGlass.value(s.prefix, arguments: [], environment: [s.variable: value]), value, s.variable)
    }
  }
  #else
  func testTheProductIgnoresEverySwitch() {
    for s in switches {
      let value = String(s.argument.dropFirst(s.prefix.count))
      XCTAssertNil(MaxGlass.value(s.prefix, arguments: [s.argument], environment: [s.variable: value]), s.argument)
    }
  }

  func testTheProductIsOurGlassOnTheDesktopPictureInC3() {
    XCTAssertEqual(MaxGlass.mode, MaxGlassRecipe.isSupported ? .own : .system)   // Apple's only where ours can't draw
    XCTAssertEqual(MaxGlass.initialBackdrop, .wallpaper)
    XCTAssertEqual(MaxGlassColour.launchConstants, .run4Spatial)
    XCTAssertEqual(MaxGlassColour.launchConstants.rawValue, "c3")
    XCTAssertEqual(MaxGlass.filter, .own)
    XCTAssertEqual(MaxGlass.scale, 0.5)
    XCTAssertNil(MaxGlass.fill)
  }

  func testTheProductHasNoMeasuringSwitches() {
    XCTAssertFalse(MaxGlass.strict)
    XCTAssertNil(MaxGlass.proofFile)
    XCTAssertFalse(MaxGlass.glowAlways)
    XCTAssertTrue(MaxGlass.tests.isEmpty)
    XCTAssertNil(MaxGlass.colourAsked)
  }
  #endif
}
#endif
