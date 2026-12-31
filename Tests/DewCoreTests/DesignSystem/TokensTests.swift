import AppKit
import XCTest
@testable import DewCore

final class TokensTests: XCTestCase {
  func testBundledFontsRegisterFromFrameworkBundle() {
    XCTAssertTrue(DewFont.registerBundledFonts())
    XCTAssertTrue(DewFont.registerBundledFonts(), "idempotent")
    let weights: [(NSFont.Weight, String)] = [(.light, "Light"), (.regular, "Regular"), (.medium, "Medium"),
                                              (.semibold, "Semibold"), (.bold, "Bold"), (.heavy, "Heavy")]
    XCTAssertEqual(DewFont.hasBrandFont, DewFont.fontURL(DewFont.brandFontResource) != nil,
                   "the brand font registers whenever the build has its file")
    XCTAssertEqual(DewFont.brandFamily != nil, DewFont.hasBrandFont, "its family is read from its file")
    for (weight, name) in weights {
      let display = DewFont.display(12, weight: weight)
      if DewFont.hasBrandFont, let family = DewFont.brandFamily {
        // The brand font's named instances, one per display weight.
        XCTAssertEqual(display.fontName, "\(family)-\(name)")
        XCTAssertEqual(display.familyName, family)
        XCTAssertNotEqual(display.familyName, NSFont.systemFont(ofSize: 12).familyName)
      } else {
        // A public build: the system font at the same weight and size.
        let system = NSFont.systemFont(ofSize: 12, weight: weight)
        XCTAssertEqual(display.fontName, system.fontName, name)
        XCTAssertEqual(display.pointSize, 12)
      }
    }
    // The member card's pixel font (the mascot's pet name).
    XCTAssertEqual(NSFont(name: DewFont.pixelPostScriptName, size: 9)?.fontName, DewFont.pixelPostScriptName)
  }

  func testAnimationPolicyHonorsPreference() {
    XCTAssertNotNil(AnimationPolicy.enabled(.fastSnap))
    XCTAssertNil(AnimationPolicy.disabled(.slowSmooth))
    XCTAssertNil(AnimationPolicy.enabled(.instant))
  }
}

// MARK: Motion (every animation 25 % shorter, 17 Nov 2026)

@MainActor
final class MotionTests: XCTestCase {
  /// Runs `body` with Reduce Motion off (or `reduce`), the factor restored after.
  private func withMotion(reduce: Bool = false, factor: Double = 0.75, _ body: () -> Void) {
    let saved = (Motion.factor, Motion.reduceMotionOverride, AnimationPolicy.app, Motion.developerFactor)
    defer { (Motion.factor, Motion.reduceMotionOverride, AnimationPolicy.app, Motion.developerFactor) = saved }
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
      // The presets' AppKit forms: the same spring at the shorter response.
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

  func testReduceMotionKeepsUnscaledLengths() {
    withMotion(reduce: true) {
      XCTAssertEqual(Motion.effectiveFactor, 1)
      XCTAssertEqual(AnimationPolicy.enabled(.fastSnap), .fastSnap)
      XCTAssertEqual(AnimationPolicy.enabled(.easeOut(duration: 0.15)), .easeOut(duration: 0.15))
      XCTAssertEqual(Motion.duration(0.2), 0.2)
      XCTAssertEqual(Motion.response(0.42), 0.42)
      XCTAssertEqual(Motion.fastSnap, .fastSnap)
    }
  }

  /// A sidebar move under Reduce Motion: nothing moves, and what comes and goes crossfades in 0.15 s (design rule M7).
  func testReduceMotionTurnsASidebarMoveIntoACrossfade() {
    withMotion(reduce: true) {
      let change = Motion.sidebarChange(AnimationPolicy.enabled(.fastSnap), reduceMotion: Motion.reduceMotion)
      XCTAssertNil(change.move, "the cards and the sidebar take their places at once")
      XCTAssertEqual(change.fade, .easeInOut(duration: 0.15))
      XCTAssertEqual(change.fade?.duration ?? 0, 0.15, accuracy: 1e-12)
      XCTAssertTrue(Motion.sidebarChange(nil, reduceMotion: true) == (nil, nil), "no motion (animations off): no fade either")
      Motion.developerFactor = DeveloperSpeed.fourTimesSlower.lengthFactor
      XCTAssertEqual(Motion.sidebarChange(.slowSmooth, reduceMotion: true).fade?.duration ?? 0, 0.6, accuracy: 1e-12,
                     "developer mode's speed slows the fade too")
    }
    withMotion {
      let snap = AnimationPolicy.enabled(.fastSnap)
      XCTAssertTrue(Motion.sidebarChange(snap, reduceMotion: Motion.reduceMotion) == (snap, nil), "Reduce Motion off: the move as it was")
    }
  }

  /// Speed's slider: a log scale from 2× faster to 100× slower, a choice's factor exactly near one, tenths under 10×,
  /// whole numbers above, tenths of how many times faster under Normal; and how a factor reads in the menu.
  func testSpeedSliderScaleAndTitles() {
    XCTAssertEqual(DeveloperSpeed.sliderPosition(lengthFactor: 0.5), 0)
    XCTAssertEqual(DeveloperSpeed.sliderPosition(lengthFactor: 100), 1)
    XCTAssertEqual(DeveloperSpeed.sliderPosition(lengthFactor: 0.1), 0, "past the ends: the ends")
    for choice in DeveloperSpeed.allCases {
      XCTAssertEqual(DeveloperSpeed.lengthFactor(sliderPosition: DeveloperSpeed.sliderPosition(lengthFactor: choice.lengthFactor)),
                     choice.lengthFactor, "\(choice.title) round trips")
    }
    XCTAssertEqual(DeveloperSpeed.lengthFactor(sliderPosition: DeveloperSpeed.sliderPosition(lengthFactor: 9.75)), 10, "near a choice: the choice")
    XCTAssertEqual(DeveloperSpeed.lengthFactor(sliderPosition: DeveloperSpeed.sliderPosition(lengthFactor: 1.02)), 1, "near Normal: Normal")
    XCTAssertEqual(DeveloperSpeed.lengthFactor(sliderPosition: 0.812), 37)
    XCTAssertEqual(DeveloperSpeed.lengthFactor(sliderPosition: 0.3038), 2.5)
    XCTAssertEqual(DeveloperSpeed.lengthFactor(sliderPosition: 0.0673), 1 / 1.4, accuracy: 1e-12)
    for p in stride(from: 0.0, through: 1, by: 0.01) {
      let f = DeveloperSpeed.lengthFactor(sliderPosition: p)
      XCTAssertTrue(DeveloperSpeed.factors.contains(f), "\(p): \(f) on the slider's scale")
    }
    XCTAssertEqual(DeveloperSpeed.title(lengthFactor: 37), "37× slower")
    XCTAssertEqual(DeveloperSpeed.title(lengthFactor: 2.5), "2.5× slower")
    XCTAssertEqual(DeveloperSpeed.title(lengthFactor: 1 / 1.4), "1.4× faster")
    XCTAssertEqual(DeveloperSpeed.sliderLabel(lengthFactor: 37), "37×")
    XCTAssertEqual(DeveloperSpeed.sliderLabel(lengthFactor: 0.5), "2× faster")
    XCTAssertEqual(DeveloperSpeed.sliderLabel(lengthFactor: 1), "Normal")
  }

  /// Developer mode's Speed, slowing Dew's moves, multiplies the app's length, Reduce Motion or not, keeps loops' periods,
  /// and changes nothing at Normal; it follows the preference (none of it while it slows the whole clock), which reads
  /// Normal once developer mode is off.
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

      let suite = TestDefaults.name("MotionTests.developer.")
      let defaults = UserDefaults(suiteName: suite)!
      defer { TestDefaults.clear(suite) }
      let prefs = Preferences(defaults: defaults)
      prefs.developerModeShown = true
      prefs.developerMode = true
      prefs.developerSpeed = .fourTimesSlower
      DeveloperSpeed.applyMotionFactors(prefs)
      XCTAssertEqual(Motion.developerFactor, 1, "the whole clock takes nothing from Motion: the window's clock slows the moves")
      prefs.developerSlowsWholeClock = false
      prefs.developerSpeed = .tenTimesSlower
      DeveloperSpeed.applyMotionFactors(prefs)
      XCTAssertEqual(Motion.developerFactor, 10)
      XCTAssertEqual(Motion.duration(0.2), 1.5, accuracy: 1e-12, "Dew's moves: 0.2 × 0.75 × 10")
      prefs.developerMode = false
      DeveloperSpeed.applyMotionFactors(prefs)
      XCTAssertEqual(Motion.developerFactor, 1, "developer mode off: Normal")
      XCTAssertEqual(Motion.duration(0.2), 0.15, accuracy: 1e-12, "Normal is unscaled")
      XCTAssertEqual(AnimationPolicy.enabled(.slowSmooth), Animation.slowSmooth.speed(4.0 / 3), "Normal is unscaled")
    }
  }

  func testFactorOneIsUnscaled() {
    withMotion(factor: 1) {
      XCTAssertEqual(AnimationPolicy.enabled(.slowSmooth), .slowSmooth)
      XCTAssertEqual(Motion.slowSmooth, .slowSmooth)
      XCTAssertEqual(Motion.duration(0.5), 0.5)
    }
  }
}
