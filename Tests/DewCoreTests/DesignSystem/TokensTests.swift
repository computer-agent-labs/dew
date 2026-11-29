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
    // The member card's pixel font (the mascot's pet name).
    XCTAssertEqual(NSFont(name: DewFont.pixelPostScriptName, size: 9)?.fontName, DewFont.pixelPostScriptName)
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
    let saved = (Motion.factor, Motion.reduceMotionOverride, AnimationPolicy.app, Motion.developerFactor, Motion.developerClockFactor)
    defer { (Motion.factor, Motion.reduceMotionOverride, AnimationPolicy.app, Motion.developerFactor, Motion.developerClockFactor) = saved }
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
      let (fast, slow) = (Animation.fastSnapResponse * 0.75, Animation.slowSmoothResponse * 0.75)   // 0.09 s, 0.3 s
      XCTAssertEqual(Motion.fastSnap, Animation.interpolatingSpring(stiffness: pow(2 * .pi / fast, 2), damping: 4 * .pi / fast))
      XCTAssertEqual(Motion.slowSmooth, Animation.interpolatingSpring(stiffness: pow(2 * .pi / slow, 2), damping: 4 * .pi / slow))
      // A loop keeps its period.
      let pulse = Animation.spring(response: 1, dampingFraction: 0)
      XCTAssertEqual(AnimationPolicy.enabled.loop(pulse), pulse)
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

  /// Developer mode's Animation speed multiplies the app's length, Reduce Motion or not, keeps loops' periods, and
  /// changes nothing at Normal; it follows the preference, which reads Normal once developer mode is off.
  func testDeveloperAnimationSpeedMultipliesTheAppsLength() {
    withMotion {
      Motion.developerFactor = DeveloperSpeed.fourTimesSlower.lengthFactor
      XCTAssertEqual(Motion.duration(0.2), 0.6, accuracy: 1e-12, "0.2 × 0.75 × 4")
      XCTAssertEqual(AnimationPolicy.enabled(.slowSmooth), Animation.slowSmooth.speed(1 / 3.0))
      let pulse = Animation.spring(response: 1, dampingFraction: 0)
      XCTAssertEqual(AnimationPolicy.enabled.loop(pulse), pulse, "a loop keeps its period")
      Motion.reduceMotionOverride = true
      XCTAssertEqual(Motion.duration(0.2), 0.8, accuracy: 1e-12, "Reduce Motion: as designed, then the developer's speed")
      Motion.reduceMotionOverride = false
      Motion.developerFactor = DeveloperSpeed.twiceFaster.lengthFactor
      XCTAssertEqual(Motion.response(0.4), 0.15, accuracy: 1e-12)

      let defaults = UserDefaults(suiteName: "MotionTests.developer")!
      defaults.removePersistentDomain(forName: "MotionTests.developer")
      let prefs = Preferences(defaults: defaults)
      prefs.developerModeShown = true
      prefs.developerMode = true
      prefs.developerAnimationSpeed = .tenTimesSlower
      prefs.developerSlowMotion = .fourTimesSlower
      DeveloperSpeed.applyMotionFactors(prefs)
      XCTAssertEqual(Motion.developerFactor, 10)
      XCTAssertEqual(Motion.developerClockFactor, 4)
      prefs.developerMode = false
      DeveloperSpeed.applyMotionFactors(prefs)
      XCTAssertEqual(Motion.developerFactor, 1, "developer mode off: Normal")
      XCTAssertEqual(Motion.developerClockFactor, 1, "developer mode off: Normal")
      XCTAssertEqual(Motion.duration(0.2), 0.15, accuracy: 1e-12, "Normal is today's app")
      XCTAssertEqual(AnimationPolicy.enabled(.slowSmooth), Animation.slowSmooth.speed(4.0 / 3), "Normal is today's app")
    }
  }

  /// Slow motion's SwiftUI part stretches SwiftUI's own animations (the policy's, `Motion.scaled`), on top of the app's
  /// length and Animation speed; what runs on the layer clock (`duration`, `response`) never takes it: the window's
  /// clock slows that already.
  func testSlowMotionStretchesSwiftUIOnly() {
    withMotion {
      Motion.developerClockFactor = DeveloperSpeed.fourTimesSlower.lengthFactor
      XCTAssertEqual(AnimationPolicy.enabled(.slowSmooth), Animation.slowSmooth.speed(1 / 3.0), "0.75 × 4")
      XCTAssertEqual(Motion.duration(0.2), 0.15, accuracy: 1e-12, "the layer clock's length: untouched")
      XCTAssertEqual(Motion.response(0.4), 0.3, accuracy: 1e-12)
      Motion.developerFactor = DeveloperSpeed.twiceSlower.lengthFactor
      XCTAssertEqual(AnimationPolicy.enabled(.slowSmooth), Animation.slowSmooth.speed(1 / 6.0), "both: 0.75 × 2 × 4")
      XCTAssertEqual(Motion.duration(0.2), 0.3, accuracy: 1e-12, "Animation speed only")
      let pulse = Animation.spring(response: 1, dampingFraction: 0)
      XCTAssertEqual(AnimationPolicy.enabled.loop(pulse), pulse, "a loop keeps its period")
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
