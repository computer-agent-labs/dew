import AppKit
import SwiftUI
import XCTest
@testable import DewCore

final class TokensTests: XCTestCase {
  func testBrandFontRegistersFromFrameworkBundle() {
    XCTAssertTrue(DewFont.registerBundledFonts())
    XCTAssertTrue(DewFont.registerBundledFonts(), "idempotent")
    for weight in [Font.Weight.light, .regular, .medium, .semibold, .bold, .heavy] {
      let name = DewFont.brandPostScriptName(for: weight)
      XCTAssertEqual(NSFont(name: name, size: 12)?.fontName, name)
    }
  }

  func testAnimationPolicyHonoursPreference() {
    XCTAssertNotNil(AnimationPolicy.enabled(.fastSnap))
    XCTAssertNil(AnimationPolicy.disabled(.slowSmooth))
    XCTAssertNil(AnimationPolicy.enabled(.instant))
    XCTAssertEqual(EnvironmentValues().animationPolicy, .enabled)
  }
}
