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

  /// Found (ed3d5bd9e): the applet tiles, the page favicons and the footer's workspace title share one
  /// left edge, 10 pt in from the tab column's edge, where a row's favicon starts.
  func testTabContentInsetIsTheFaviconsEdge() {
    XCTAssertEqual(Metrics.tabContentInset, 10)
  }

  func testAnimationPolicyHonoursPreference() {
    XCTAssertNotNil(AnimationPolicy.enabled(.fastSnap))
    XCTAssertNil(AnimationPolicy.disabled(.slowSmooth))
    XCTAssertNil(AnimationPolicy.enabled(.instant))
    XCTAssertEqual(EnvironmentValues().animationPolicy, .enabled)
  }
}

// MARK: Motion (every animation 25 % shorter, 17 Nov 2026)

@MainActor
final class MotionTests: XCTestCase {
  /// Runs `body` with Reduce Motion off (or `reduce`), the factor restored after.
  private func withMotion(reduce: Bool = false, factor: Double = 0.75, _ body: () -> Void) {
    let saved = (Motion.factor, Motion.reduceMotionOverride, AnimationPolicy.app)
    defer { (Motion.factor, Motion.reduceMotionOverride, AnimationPolicy.app) = saved }
    AnimationPolicy.app = .enabled
    Motion.factor = factor
    Motion.reduceMotionOverride = reduce
    body()
  }

  func testEveryAnimationIsAQuarterShorter() {
    XCTAssertEqual(Motion.factor, 0.75)
    withMotion {
      XCTAssertEqual(Motion.duration(0.2), 0.15, accuracy: 1e-12)
      XCTAssertEqual(Motion.response(0.12), 0.09, accuracy: 1e-12)
      XCTAssertEqual(Motion.speed, 4.0 / 3, accuracy: 1e-12)
      // Through the policy: played 4/3 as fast. Equal to the same token scaled, so LayerSymbol's token match holds.
      XCTAssertEqual(AnimationPolicy.enabled(.fastSnap), Motion.scaled(.fastSnap))
      XCTAssertEqual(AnimationPolicy.enabled(.slowSmooth), Animation.slowSmooth.speed(4.0 / 3))
      XCTAssertNotEqual(AnimationPolicy.enabled(.fastSnap), .fastSnap)
      XCTAssertNotEqual(Motion.scaled(Animation.fastSnap), Motion.scaled(Animation.slowSmooth))
      // AppKit's preset twins: the same spring at the shorter response.
      XCTAssertEqual(Motion.fastSnap,
                     Animation.interpolatingSpring(stiffness: pow(2 * .pi / 0.09, 2), damping: 4 * .pi / 0.09))
      XCTAssertEqual(Motion.slowSmooth,
                     Animation.interpolatingSpring(stiffness: pow(2 * .pi / 0.3, 2), damping: 4 * .pi / 0.3))
      // A loop keeps its period.
      let pulse = Animation.spring(response: 1, dampingFraction: 0)
      XCTAssertEqual(AnimationPolicy.enabled.loop(pulse), pulse)
      // The first-launch intro keeps its designed length until `introScaled` is flipped.
      XCTAssertFalse(Motion.introScaled)
      XCTAssertEqual(Motion.intro(6), 6)
    }
  }

  func testAllowAnimationsOffStaysInstant() {
    withMotion {
      XCTAssertNil(AnimationPolicy.disabled(.fastSnap))
      XCTAssertNil(AnimationPolicy.disabled.loop(.easeInOut(duration: 1)))
      XCTAssertNil(AnimationPolicy.enabled(.instant))
      XCTAssertNil(Motion.scaled(Animation?.none))
      // What animates anyway with animations off (AppKit's, `Motion.scaled`) keeps the unscaled length.
      AnimationPolicy.app = .disabled
      XCTAssertFalse(Motion.animationsAllowed)
      XCTAssertEqual(Motion.effectiveFactor, 1)
      XCTAssertEqual(Motion.scaled(Animation.easeOut(duration: 0.2)), .easeOut(duration: 0.2))
      XCTAssertEqual(Motion.slowSmooth, .slowSmooth)
      XCTAssertEqual(Motion.duration(0.12), 0.12)
      AnimationPolicy.app = .enabled
      XCTAssertTrue(Motion.animationsAllowed)
      XCTAssertEqual(Motion.duration(0.12), 0.09, accuracy: 1e-12)
    }
  }

  func testReduceMotionKeepsTodaysLengths() {
    withMotion(reduce: true) {
      XCTAssertEqual(Motion.effectiveFactor, 1)
      XCTAssertEqual(AnimationPolicy.enabled(.fastSnap), .fastSnap)
      XCTAssertEqual(AnimationPolicy.enabled(.easeOut(duration: 0.15)), .easeOut(duration: 0.15))
      XCTAssertEqual(Motion.duration(0.2), 0.2)
      XCTAssertEqual(Motion.response(0.42), 0.42)
      XCTAssertEqual(Motion.fastSnap, .fastSnap)
    }
  }

  func testFactorOneIsTodaysApp() {
    withMotion(factor: 1) {
      XCTAssertEqual(AnimationPolicy.enabled(.slowSmooth), .slowSmooth)
      XCTAssertEqual(Motion.slowSmooth, .slowSmooth)
      XCTAssertEqual(Motion.duration(0.5), 0.5)
    }
  }
}
