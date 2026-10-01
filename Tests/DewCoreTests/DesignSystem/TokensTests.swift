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

  func testMetricsMatchOldConstants() {
    XCTAssertEqual(Metrics.appMargin, 8)
    XCTAssertEqual(Metrics.appCornerRadius, Metrics.appMargin)
    XCTAssertEqual(Metrics.sidebarDefaultWidth, Metrics.sidebarMaxWidth * 0.9)
    XCTAssertEqual(Metrics.topBarHeight, Metrics.topBarTopPadding + Metrics.topBarRowHeight + Metrics.topBarBottomPadding)
    XCTAssertEqual(Metrics.tabRowPitch, Metrics.tabPillHeight + 4)
    // The tab column's content edge (the footer title, the applet tiles' width) is where a row's favicon starts.
    XCTAssertEqual(Metrics.tabContentInset, 10)
    XCTAssertEqual(Metrics.workspaceTilePitch, Metrics.workspaceTileSize + 6)
    XCTAssertEqual(Metrics.handleSize, CGSize(width: 4, height: 40))
    XCTAssertEqual(Metrics.windowMinSize, CGSize(width: 700, height: 400))
    XCTAssertEqual(Metrics.popupModalSize.width, 548)
  }

  func testAnimationPolicyHonoursPreference() {
    XCTAssertNotNil(AnimationPolicy.enabled(.fastSnap))
    XCTAssertNil(AnimationPolicy.disabled(.slowSmooth))
    XCTAssertNil(AnimationPolicy.enabled(.instant))
    XCTAssertEqual(EnvironmentValues().animationPolicy, .enabled)
  }
}
