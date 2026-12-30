import AppKit
import XCTest
@testable import DewCore

final class FirstLaunchIntroTests: XCTestCase {
  private let timing = IntroTiming.current

  // MARK: The table

  func testChosenTimingIsTheMocksFinal() throws {
    let parsed = try IntroTiming(json: IntroTiming.chosen)
    XCTAssertEqual(parsed, timing)
    XCTAssertEqual(timing.signStart, 6)
    XCTAssertEqual(timing.glassStart, 8.22)
    XCTAssertEqual(timing.glassDur, 0.85)
    XCTAssertEqual(timing.nameScale, 2)
    XCTAssertEqual(timing.nameX, 465)
    XCTAssertEqual(timing.nameY, 196)
    XCTAssertEqual(timing.inkWipeStart, 8.4)
    XCTAssertEqual(timing.inkShadowOpacity, 0.28)
    XCTAssertEqual(timing.glassBlurLeadDark, 0.35)
    XCTAssertEqual(timing.darkTintDur, 0.8)
    // The build, on the ripple's clock: buttons 9.68, stoplights 9.70, preview 9.80, rows 9.83, page 9.90, footer 9.92.
    for (beat, at) in [(timing.buttons, 9.68), (timing.lights, 9.7), (timing.window, 9.8), (timing.rowStart, 9.83),
                       (timing.page, 9.9), (timing.footer, 9.92)] {
      XCTAssertEqual(beat + timing.signStart, at, accuracy: 1e-9)
    }
    XCTAssertEqual(timing.end, 6.6)
    // Not in FINAL: the mock's defaults.
    XCTAssertEqual(timing.titleScale, 1.12)
    XCTAssertEqual(timing.titleY, 312)
    // The welcome waits with the light on the wall.
    XCTAssertEqual(timing.holdAt, 7.6)
    XCTAssertEqual(timing.welcome, 2.5)
    // The ring wiping the dew shows the mark at the glass's middle; "Dew" types in beside it as the ring is done (6.3 s),
    // the pair rises, then the line types in under it.
    XCTAssertEqual(timing.nameByRing, 1)
    XCTAssertEqual(timing.dewType + timing.signStart, 6.3, accuracy: 1e-9)
    XCTAssertGreaterThanOrEqual(timing.lift, timing.dewType + 2 * timing.dewPerChar + timing.charFade, "Dew is typed before it rises")
    XCTAssertGreaterThan(timing.type, timing.lift, "the line comes once the pair is rising")
  }

  func testEveryNameInTheJSONIsKnown() throws {
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(IntroTiming.chosen.utf8)) as? [String: Any])
    XCTAssertEqual(Set(object.keys).subtracting(IntroTiming.fields.keys), [])
    XCTAssertThrowsError(try IntroTiming(json: #"{"glassStrat": 8}"#)) { error in
      XCTAssertEqual(error as? IntroTiming.UnknownName, IntroTiming.UnknownName(name: "glassStrat"))
    }
  }

  func testAFieldSetsItsValue() throws {
    XCTAssertEqual(try IntroTiming(json: #"{"buttons": 3.5, "rowStep": 0.03}"#).buttons, 3.5)
    XCTAssertEqual(try IntroTiming(json: #"{"buttons": 3.5}"#).rowStep, IntroTiming().rowStep, "a name left out keeps its default")
  }

  // MARK: Easing

  func testEasing() {
    XCTAssertEqual(IntroEase.progress(5, 4, 2), 0.5)
    XCTAssertEqual(IntroEase.progress(-.infinity, 4, 2), 0)
    XCTAssertEqual(IntroEase.progress(.infinity, 4, 2), 1)
    XCTAssertEqual(IntroEase.easeOutCubic(0.5), 0.875)
    XCTAssertEqual(IntroEase.easeInOutCubic(0.5), 0.5)
    XCTAssertEqual(IntroEase.easeOutBack(0, 2.6), 0, accuracy: 1e-12)
    XCTAssertEqual(IntroEase.easeOutBack(1, 2.6), 1, accuracy: 1e-12)
    XCTAssertGreaterThan(IntroEase.easeOutBack(0.7, 2.6), 1, "it overshoots")
    XCTAssertEqual(IntroEase.smoothstep(0.5), 0.5)
  }

  func testBezier() {
    XCTAssertEqual(IntroEase.bezier(0.4, 0, 0.2, 1, 0), 0)
    XCTAssertEqual(IntroEase.bezier(0.4, 0, 0.2, 1, 1), 1)
    XCTAssertEqual(IntroEase.bezier(0.42, 0, 0.58, 1, 0.5), 0.5, accuracy: 1e-6, "symmetric ease in-out")
    XCTAssertEqual(IntroEase.bezier(0.33, 0.33, 0.67, 0.67, 0.3), 0.3, accuracy: 1e-6, "on the diagonal: linear")
    // CSS's ease-out (0, 0, 0.58, 1) runs ahead of linear.
    XCTAssertGreaterThan(IntroEase.bezier(0, 0, 0.58, 1, 0.3), 0.3)
  }

  // MARK: The glass, the ink and the ripple's sheet

  func testGlassComesInWithTheRipplesLift() {
    // 8.22 → 9.07 on a smoothstep, as the ripple's lift (`undimMid`, `undimEnd` in the sign-in look).
    XCTAssertEqual(timing.glass(at: 8.0), 0)
    XCTAssertEqual(timing.glass(at: 8.22), 0)
    XCTAssertEqual(timing.glass(at: 8.22 + 0.425), 0.5, accuracy: 1e-9, "smoothstep's midpoint")
    XCTAssertEqual(timing.glass(at: 9.07), 1, accuracy: 1e-9)
    XCTAssertEqual(timing.glass(at: 12), 1)
  }

  func testSheetLeavesAsTheGlassArrives() {
    for tr in stride(from: 7.0, through: 10, by: 0.05) {
      XCTAssertEqual(timing.sheet(at: tr), 1 - timing.glass(at: tr), accuracy: 1e-12)
    }
    XCTAssertEqual(timing.rippleEnd, 9.07, accuracy: 1e-9)
    var own = timing
    own.rippleFadeStart = 11.4
    XCTAssertEqual(own.sheet(at: 11), 1)
    XCTAssertEqual(own.sheet(at: 12), 0)
    XCTAssertEqual(own.rippleEnd, 12, accuracy: 1e-9)
  }

  func testInkTurnsBetweenItsPointsOfTheGlass() {
    XCTAssertEqual(timing.ink(at: 8.0), 0, "white on the ripple's glass")
    // Halfway between inkFrom and inkTo of the glass.
    let mid = (timing.inkFrom + timing.inkTo) / 2
    let halfway = stride(from: 8.22, through: 9.07, by: 0.0005).min { abs(timing.glass(at: $0) - mid) < abs(timing.glass(at: $1) - mid) }!
    XCTAssertEqual(timing.ink(at: halfway), 0.5, accuracy: 0.01)
    XCTAssertEqual(timing.ink(at: 9.07), 1, "the card's text color once the glass is in")
  }

  func testDarkFrostLeadsTheTint() {
    XCTAssertEqual(timing.frost(at: 8.4), timing.glass(at: 8.4 + timing.glassBlurLeadDark), accuracy: 1e-12)
    XCTAssertGreaterThan(timing.frost(at: 8.4), timing.glass(at: 8.4))
  }

  func testBandAndGlow() throws {
    XCTAssertNil(timing.band(at: 8.19, dark: false))
    let band = try XCTUnwrap(timing.band(at: 8.6, dark: false))
    XCTAssertEqual(band.position, 0.5, accuracy: 1e-9, "linear travel")
    XCTAssertEqual(band.width, 188)
    XCTAssertEqual(band.strength, 0.15)
    XCTAssertEqual(try XCTUnwrap(timing.band(at: 8.6, dark: true)).strength, 0.1)
    XCTAssertNil(timing.band(at: 9.01, dark: false))
    // The glow holds with the glass until 8.62, then fades on a smoothstep, gone by 9.12 (dark's by 8.92).
    XCTAssertEqual(timing.sunGlow(at: 8.62, dark: false, glass: 1).strength, 0.35, accuracy: 1e-9)
    XCTAssertEqual(timing.sunGlow(at: 8.87, dark: false, glass: 1).strength, 0.35 / 2, accuracy: 1e-9)
    XCTAssertEqual(timing.sunGlow(at: 9.12, dark: false, glass: 1).strength, 0, accuracy: 1e-12)
    let dark = timing.sunGlow(at: 8.62, dark: true, glass: 1)
    XCTAssertEqual(dark.strength, 0.08, accuracy: 1e-9)
    XCTAssertTrue(dark.dark)
    XCTAssertEqual(timing.sunGlow(at: 8.92, dark: true, glass: 1).strength, 0, accuracy: 1e-12, "dark's is gone sooner")
    XCTAssertGreaterThan(timing.sunGlow(at: 8.92, dark: false, glass: 1).strength, 0)
    XCTAssertEqual(timing.sunGlow(at: 8.5, dark: false, glass: 0).strength, 0, "none without the card's glass")
  }

  func testInkWipesGlyphByGlyphTheLinesSideBySide() {
    // Lines start 0.03 apart from 8.40, glyphs 0.018 apart within a line.
    XCTAssertEqual(timing.inkGlyphStart(0), 8.4, accuracy: 1e-12, "the mark (no ink) leads its line")
    XCTAssertEqual(timing.inkGlyphStart(1), 8.418, accuracy: 1e-12, "S")
    XCTAssertEqual(timing.inkGlyphStart(8), 8.43, accuracy: 1e-12, "w, the second line")
    XCTAssertEqual(timing.inkGlyphStart(15), 8.46, accuracy: 1e-12, "h, the third line")
    XCTAssertEqual(timing.inkGlyphStart(18), 8.46 + 3 * 0.018, accuracy: 1e-12)
    for i in 0..<19 {
      let start = timing.inkGlyphStart(i)
      XCTAssertEqual(timing.inkGlyph(i, at: start), 0)
      XCTAssertEqual(timing.inkGlyph(i, at: start + timing.inkWipeDur / 2), 0.5, accuracy: 1e-9, "ease in-out cubic")
      XCTAssertEqual(timing.inkGlyph(i, at: start + timing.inkWipeDur), 1, accuracy: 1e-9)
    }
    XCTAssertGreaterThan(timing.inkGlyph(1, at: 8.45), timing.inkGlyph(7, at: 8.45), "left to right")
    XCTAssertEqual(timing.inkWipe(at: 8.4), 0)
    XCTAssertEqual(timing.inkWipe(at: timing.inkGlyphStart(14) + timing.inkWipeDur), 1, accuracy: 1e-9,
                   "\"welcome\" turns last (its 7 letters)")
    var whole = timing
    whole.inkWipeStart = -1
    XCTAssertEqual(whole.inkGlyph(9, at: 8.7), whole.ink(at: 8.7), "no wipe: one ink, with the glass")
  }

  func testTheWhiteTypesShadowHoldsUntilTheWipeIsMostlyDone() {
    XCTAssertEqual(timing.inkShadow(at: 7), 1)
    let end = timing.inkGlyphStart(14) + timing.inkWipeDur
    let at80 = timing.inkWipeStart + 0.8 * (end - timing.inkWipeStart)
    XCTAssertEqual(timing.inkShadow(at: at80 - 0.001), 1)
    XCTAssertEqual(timing.inkShadow(at: timing.inkWipeStart + 0.9 * (end - timing.inkWipeStart)), 0.5, accuracy: 1e-6)
    XCTAssertEqual(timing.inkShadow(at: end), 0, accuracy: 1e-9)
  }

  func testDarkTintRunsOnItsOwnRamp() {
    XCTAssertEqual(timing.darkTint(at: timing.glassStart, glass: 0), 0)
    XCTAssertEqual(timing.darkTint(at: timing.glassStart + 0.4, glass: 0.6), 0.5, accuracy: 1e-9, "smoothstep over 0.8 s")
    XCTAssertEqual(timing.darkTint(at: timing.glassStart + 0.8, glass: 0.9), 1, accuracy: 1e-9, "ahead of the glass")
    var withGlass = timing
    withGlass.darkTintDur = 0
    XCTAssertEqual(withGlass.darkTint(at: 8.5, glass: 0.3), 0.3)
  }

  // MARK: The card's parts

  func testRevealsRunFromHiddenToInPlace() {
    let parts: [IntroPart] = [.button(0, filled: false), .button(3, filled: true), .footer, .preview, .previewStoplights,
                              .previewToolbar, .workspace(2), .workspacePlus, .favorite(5), .previewTitle,
                              .row(3, folder: true), .row(8, folder: false), .page]
    let settled = timing.settled() + 1e-6
    for part in parts {
      XCTAssertEqual(timing.state(part, at: -.infinity).opacity, 0, "\(part) hidden before the sign-in starts")
      XCTAssertEqual(timing.state(part, at: settled), .shown, "\(part) in place once the card settles")
      XCTAssertEqual(timing.state(part, at: .infinity), .shown)
    }
  }

  func testButtonsRiseOneAfterAnotherAndFilledOnesNeverBlur() {
    let t = timing.buttons + 0.1
    let google = timing.state(.button(0, filled: false), at: t)
    XCTAssertGreaterThan(google.blur, 0)
    XCTAssertGreaterThan(google.dy, 0)
    XCTAssertEqual(timing.state(.button(1, filled: true), at: t).blur, 0)
    XCTAssertGreaterThan(timing.state(.button(0, filled: false), at: t).opacity, timing.state(.button(2, filled: false), at: t).opacity)
  }

  func testPreviewSlidesInFromTheRight() {
    let state = timing.state(.preview, at: timing.window + 0.1)
    XCTAssertGreaterThan(state.dx, 0)
    XCTAssertLessThan(state.scale, 1)
    XCTAssertGreaterThan(state.blur, 0)
  }

  func testStoplightsComeWithTheBuild() {
    XCTAssertEqual(timing.stoplights(at: timing.lights), 0)
    XCTAssertEqual(timing.stoplights(at: timing.lights + timing.footerDur), 1)
  }

  func testNameAndTitle() {
    XCTAssertEqual(timing.mark(at: timing.name).opacity, 0)
    XCTAssertEqual(timing.mark(at: timing.name).rotation, -140)
    let mark = timing.mark(at: timing.name + 0.6)
    XCTAssertEqual(mark.rotation, 0, accuracy: 1e-12)
    XCTAssertEqual(mark.scale, 1, accuracy: 1e-12)
    XCTAssertNil(timing.word(at: 0).mask, "the name blurs in rather than wiping in")
    XCTAssertEqual(timing.word(at: timing.name + timing.wordDelay + timing.wordDur).opacity, 1, accuracy: 1e-9)
    // "home" waits for the line's pause.
    let firstOfHome = timing.type + 7 * timing.perChar + timing.linePause
    XCTAssertEqual(timing.letterOpacity(at: firstOfHome, index: 7, line: 1), 0)
    XCTAssertEqual(timing.letterOpacity(at: firstOfHome + timing.charFade, index: 7, line: 1), 1, accuracy: 1e-9)
    XCTAssertEqual(timing.stroke(at: timing.spark, index: 0).opacity, 0)
    XCTAssertEqual(timing.stroke(at: timing.spark + timing.sparkDur, index: 0).scale, 1, accuracy: 1e-12)
    XCTAssertEqual(timing.glide(at: timing.move), 0)
    XCTAssertEqual(timing.glide(at: timing.move + timing.moveDur), 1, accuracy: 1e-9)
  }

  func testSettlesBeforeTheMocksLastFrame() {
    let settled = timing.settled()
    XCTAssertEqual(settled, timing.rowStart + 8 * timing.rowStep + 0.5, accuracy: 1e-9, "the last row lands last (a folder's time allowed)")
    XCTAssertLessThanOrEqual(settled, timing.end)
  }

  // MARK: The clock

  func testClockFollowsTheGlass() {
    var timing = timing
    timing.holdAt = -1
    let clock = FirstLaunchIntroClock(timing: timing)
    let first = clock.frame(rippleTime: 0)
    XCTAssertEqual(first.glass, 0)
    XCTAssertTrue(first.showsRipple)
    XCTAssertFalse(first.isFinished)
    XCTAssertLessThan(first.signTime, 0, "the card waits for the name")
    let atSix = clock.frame(rippleTime: 6.5)
    XCTAssertEqual(atSix.signTime, 0.5, accuracy: 1e-9)
    XCTAssertEqual(atSix.ink, 0)
    XCTAssertEqual(atSix.sheet, 1)
    let glassIn = clock.frame(rippleTime: 9.1)
    XCTAssertEqual(glassIn.glass, 1)
    XCTAssertEqual(glassIn.sheet, 0)
    XCTAssertFalse(glassIn.showsRipple, "the glass goes once its sheet has left")
    XCTAssertFalse(clock.frame(rippleTime: timing.signStart + clock.settledAt - 0.01).isFinished)
    XCTAssertEqual(clock.frame(rippleTime: timing.signStart + clock.settledAt + 0.001), .settled)
  }

  func testDewTypesBesideTheMarkThenRises() {
    let t0 = timing.dewType
    XCTAssertEqual(timing.dewTyped(at: t0 - 0.01), 0, "the mark alone")
    XCTAssertEqual(timing.dewLetterOpacity(at: t0 - 0.01, index: 0), 0)
    XCTAssertEqual(timing.dewLetterOpacity(at: t0 + timing.dewPerChar, index: 2), 0, "a letter at a time")
    XCTAssertEqual(timing.dewLetterOpacity(at: t0 + 2 * timing.dewPerChar + timing.charFade, index: 2), 1, accuracy: 1e-9)
    XCTAssertEqual(timing.dewTyped(at: t0 + 2 * timing.dewPerChar + timing.charFade), 1, accuracy: 1e-9)
    XCTAssertEqual(timing.dewLift(at: timing.lift), 0)
    XCTAssertEqual(timing.dewLift(at: timing.lift + timing.liftDur), 1, accuracy: 1e-9)
    var off = timing
    off.dewType = -1
    XCTAssertEqual(off.dewTyped(at: 0), 1)
    XCTAssertEqual(off.dewLetterOpacity(at: 0, index: 1), 1)
    XCTAssertEqual(off.dewLift(at: 0), 1)
  }

  func testTheWelcomeWaitsForGetStarted() {
    var clock = FirstLaunchIntroClock(timing: timing)
    let hold = timing.holdAt
    // Before the wait, one clock.
    let before = clock.frame(rippleTime: hold - 0.5)
    XCTAssertEqual(before.rippleTime, hold - 0.5, accuracy: 1e-9)
    XCTAssertEqual(before.writeTime, before.signTime, accuracy: 1e-9)
    XCTAssertFalse(before.holding)
    // Then the story stops, the writing runs on, and the button comes in once the words are written.
    XCTAssertFalse(clock.resume(at: timing.signStart + timing.welcome - 0.05), "no button yet")
    let waiting = clock.frame(rippleTime: 30)
    XCTAssertTrue(waiting.holding)
    XCTAssertEqual(waiting.rippleTime, hold)
    XCTAssertEqual(waiting.writeTime, 30 - timing.signStart, accuracy: 1e-9)
    XCTAssertEqual(waiting.welcome, 1)
    XCTAssertEqual(waiting.glass, 0, "the card's glass waits too")
    XCTAssertEqual(waiting.sheet, 1)
    XCTAssertFalse(waiting.isFinished)
    let writtenBy = timing.spark + 2 * timing.sparkStep + timing.sparkDur + timing.signStart
    XCTAssertLessThanOrEqual(writtenBy, timing.signStart + timing.welcome, "the words are written before the button comes")
    XCTAssertLessThan(hold, timing.glassStart, "the wait comes before anything of the ending")
    // Pressed: the story runs on from the wait, the button goes.
    XCTAssertTrue(clock.resume(at: 30))
    XCTAssertFalse(clock.resume(at: 31), "once")
    let after = clock.frame(rippleTime: 31)
    XCTAssertFalse(after.holding)
    XCTAssertEqual(after.rippleTime, hold + 1, accuracy: 1e-9)
    XCTAssertEqual(after.welcome, 0)
    XCTAssertEqual(clock.frame(rippleTime: 30 + timing.glassStart + timing.glassDur - hold).glass, 1, accuracy: 1e-9)
    XCTAssertEqual(clock.frame(rippleTime: 30 + timing.signStart + clock.settledAt - hold + 0.01), .settled)
  }

  func testJumpStopsAtWelcomeAndGetStartedPlaysTheEnding() {
    for start in [0.0, timing.holdAt - 1, timing.holdAt + 0.1] {
      var clock = FirstLaunchIntroClock(timing: timing)
      XCTAssertTrue(clock.jumpToWelcome(at: start))
      let frame = clock.frame(rippleTime: start)
      XCTAssertTrue(frame.holding)
      XCTAssertEqual(frame.rippleTime, timing.holdAt)
      XCTAssertEqual(frame.welcome, 1, accuracy: 1e-9)
      XCTAssertGreaterThanOrEqual(frame.writeTime, timing.welcome)
      XCTAssertFalse(clock.jumpToWelcome(at: start + 1))
      XCTAssertTrue(clock.frame(rippleTime: start + 40).holding)
      XCTAssertTrue(clock.resume(at: start + 40))
      XCTAssertFalse(clock.jumpToWelcome(at: start + 40.1))
      XCTAssertEqual(clock.storyTime(start + 41), timing.holdAt + 1, accuracy: 1e-9)
      XCTAssertEqual(clock.frame(rippleTime: start + 60), .settled)
    }
  }

  func testSkipIntroShowsOnlyWhileThereIsSomethingToSkip() {
    let getStarted = timing.signStart + timing.welcome
    var clock = FirstLaunchIntroClock(timing: timing)
    XCTAssertEqual(clock.skip(at: 0), 0)
    XCTAssertEqual(clock.frame(rippleTime: 1).skip, 1, accuracy: 1e-9)
    XCTAssertEqual(clock.skip(at: getStarted - 0.3), 1, accuracy: 1e-9)
    XCTAssertEqual(clock.skip(at: getStarted), 0, accuracy: 1e-9, "gone before Get started comes")
    XCTAssertEqual(clock.skip(at: 60), 0)
    // Skipped early it goes at once; late (Escape as Get started comes in) it doesn't come back.
    for start in [2.0, getStarted + 0.2] {
      clock = FirstLaunchIntroClock(timing: timing)
      XCTAssertTrue(clock.jumpToWelcome(at: start))
      XCTAssertEqual(clock.skip(at: start), start < getStarted ? 1 : 0, accuracy: 1e-9)
      XCTAssertEqual(clock.skip(at: start + 0.3), 0, accuracy: 1e-9)
      XCTAssertEqual(clock.skip(at: start + 20), 0, accuracy: 1e-9)
    }
    // No welcome to go to: nothing to press.
    var straight = timing
    straight.holdAt = -1
    XCTAssertEqual(FirstLaunchIntroClock(timing: straight).skip(at: 2), 0)
  }

  func testSkipGoesStraightToTheEnd() {
    var clock = FirstLaunchIntroClock(timing: timing)
    XCTAssertFalse(clock.frame(rippleTime: 3).isFinished)
    clock.skip()
    XCTAssertEqual(clock.frame(rippleTime: 3.1), .settled)
    XCTAssertEqual(clock.frame(rippleTime: 7), .settled)
    XCTAssertTrue(IntroFrame.settled.isFinished)
    XCTAssertNil(IntroFrame.settled.ink, "the card's own text color")
    XCTAssertEqual(IntroFrame.settled.glass, 1)
  }

  func testAClickOrAKeyIsAPress() {
    for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown] {
      XCTAssertTrue(FirstLaunchIntro.isPress(type), "\(type)")
    }
    for type in [NSEvent.EventType.mouseMoved, .scrollWheel, .flagsChanged, .keyUp, .leftMouseUp, .leftMouseDragged] {
      XCTAssertFalse(FirstLaunchIntro.isPress(type), "\(type)")
    }
  }

  func testHiddenShowsNothing() {
    for part in [IntroPart.footer, .preview, .button(0, filled: false), .page] {
      XCTAssertEqual(timing.state(part, at: IntroFrame.hidden.signTime).opacity, 0)
    }
    XCTAssertEqual(IntroFrame.hidden.glass, 0)
    XCTAssertEqual(timing.mark(at: IntroFrame.hidden.signTime).opacity, 0)
  }

  /// The name brought in by the ring shows only where the ring has passed: hidden, never open, while the ring or the
  /// name's place isn't known yet (a card laid out while a macOS prompt held the intro back showed the mark at once).
  func testOnlyTheRingShowsTheName() {
    let ring = (start: 3.5, speed: 100.0, soft: 20.0)
    func mask(_ t: Double, ring: (start: Double, speed: Double, soft: Double)?, reach: Double?, complete: Bool = false)
      -> IntroNameMask {
      IntroNameMask.at(isComplete: complete, nameByRing: 1, rippleTime: t, ring: ring, scale: 2, reach: reach)
    }
    XCTAssertEqual(mask(1, ring: nil, reach: 100), .hidden)
    XCTAssertEqual(mask(4, ring: ring, reach: nil), .hidden)
    XCTAssertEqual(mask(IntroFrame.hidden.rippleTime, ring: ring, reach: 100), .hidden)
    XCTAssertEqual(mask(3.4, ring: ring, reach: 100), .hidden)
    XCTAssertEqual(mask(4, ring: ring, reach: 100), .ring(radius: 25, soft: 10))
    XCTAssertEqual(mask(8, ring: ring, reach: 100), .open)
    XCTAssertEqual(mask(1, ring: nil, reach: nil, complete: true), .open)
    // A look without a ring: one that has passed everything from the glass's first frame.
    let passed = (start: 0.0, speed: Double.infinity, soft: 0.0)
    XCTAssertEqual(mask(IntroFrame.hidden.rippleTime, ring: passed, reach: 100), .hidden)
    XCTAssertEqual(mask(0.02, ring: passed, reach: 100), .open)
  }

  // MARK: When it plays

  func testPlaysOnlyOnAFirstLaunchSignedOutWithoutAutomation() {
    XCTAssertEqual(FirstLaunchIntro.mode(signedOut: true, firstLaunch: true, automated: false, reduceMotion: false), .ripple)
    XCTAssertEqual(FirstLaunchIntro.mode(signedOut: false, firstLaunch: true, automated: false, reduceMotion: false), .none)
    XCTAssertEqual(FirstLaunchIntro.mode(signedOut: true, firstLaunch: false, automated: false, reduceMotion: false), .none)
    XCTAssertEqual(FirstLaunchIntro.mode(signedOut: true, firstLaunch: true, automated: true, reduceMotion: false), .none)
    XCTAssertEqual(FirstLaunchIntro.mode(signedOut: true, firstLaunch: true, automated: true, reduceMotion: true), .none)
  }

  /// Developer mode's replay plays what a first launch would on this Mac now, whatever the first launch's gates say
  /// (signed in, past the first launch, a dev copy): the ripple, Reduce Motion's fade (or the fade without the GPU for the
  /// ripple), the card as it is with the app's animations off. Its clock runs at Speed, either way Speed slows, within
  /// Speed's range; a Core Animation move of it is stretched only where the window's clock doesn't slow it already.
  func testAReplayPlaysWhatAFirstLaunchWouldAtSpeed() {
    XCTAssertEqual(IntroReplay.mode(animationsAllowed: true, reduceMotion: false, canDrawRipple: true), .ripple)
    XCTAssertEqual(IntroReplay.mode(animationsAllowed: true, reduceMotion: true, canDrawRipple: true), .fade)
    XCTAssertEqual(IntroReplay.mode(animationsAllowed: true, reduceMotion: false, canDrawRipple: false), .fade)
    XCTAssertEqual(IntroReplay.mode(animationsAllowed: false, reduceMotion: false, canDrawRipple: true), .none)
    for (factor, rate) in [(1.0, 1.0), (10, 0.1), (0.5, 2), (1000, 0.01), (0, 2)] {
      XCTAssertEqual(IntroReplay.rate(speedFactor: factor), rate, accuracy: 1e-12, "Speed \(factor)")
    }
    XCTAssertEqual(IntroReplay.layerStretch(speedFactor: 10, slowsWholeClock: true), 1, "the window's clock slows it")
    XCTAssertEqual(IntroReplay.layerStretch(speedFactor: 10, slowsWholeClock: false), 10, accuracy: 1e-12)
  }

  /// At the intro's end only prompts come in front of the card with the focus: an agent's window or a prompt owner's,
  /// never an ordinary app's (otherwise Get started would give the focus back to the app they were on).
  func testOnlyPromptsArePopups() {
    let owners: Set<String> = ["CoreServicesUIAgent", "SecurityAgent"]
    XCTAssertTrue(FirstLaunchIntro.isPopup(ownerIsRegularApp: false, ownerName: "UserNotificationCenter", promptOwners: owners))
    XCTAssertTrue(FirstLaunchIntro.isPopup(ownerIsRegularApp: true, ownerName: "SecurityAgent", promptOwners: owners))
    XCTAssertFalse(FirstLaunchIntro.isPopup(ownerIsRegularApp: true, ownerName: "Calculator", promptOwners: owners))
    XCTAssertFalse(FirstLaunchIntro.isPopup(ownerIsRegularApp: true, ownerName: nil, promptOwners: owners))
  }

  /// A prompt already up as the intro begins is a pop-up at its end, as one that came while it played: the intro doesn't
  /// wait for it. Every other window there at the start stays where it is.
  func testAPromptUpAtTheStartIsHeldAsAPopup() {
    let owners: Set<String> = ["CoreServicesUIAgent", "SecurityAgent", "UserNotificationCenter"]
    let windows: [(number: Int, owner: String?)] = [(11, "Finder"), (12, "SecurityAgent"), (13, nil), (14, "UserNotificationCenter"),
                                                    (15, "Calculator")]
    XCTAssertEqual(FirstLaunchIntro.windowsAtStart(windows, promptOwners: owners), [11, 13, 15])
    XCTAssertEqual(FirstLaunchIntro.windowsAtStart(windows, promptOwners: []), [11, 12, 13, 14, 15])
    XCTAssertEqual(FirstLaunchIntro.windowsAtStart([], promptOwners: owners), [])
  }

  func testNotWithTheAppsAnimationsOff() {
    // The app's Allow Animations off shows the card as it is: no glass, no fade either.
    XCTAssertEqual(FirstLaunchIntro.mode(signedOut: true, firstLaunch: true, automated: false, animationsAllowed: false, reduceMotion: false), .none)
    XCTAssertEqual(FirstLaunchIntro.mode(signedOut: true, firstLaunch: true, automated: false, animationsAllowed: false, reduceMotion: true), .none)
  }

  func testReduceMotionFadesTheCardIn() {
    XCTAssertEqual(FirstLaunchIntro.mode(signedOut: true, firstLaunch: true, automated: false, reduceMotion: true), .fade)
    XCTAssertEqual(FirstLaunchIntro.mode(signedOut: false, firstLaunch: true, automated: false, reduceMotion: true), .none)
    XCTAssertEqual(FirstLaunchIntro.fadeDuration, 0.3)
    XCTAssertEqual(FirstLaunchIntro.mode(signedOut: true, firstLaunch: true, automated: false, reduceMotion: false, canDrawRipple: false), .fade,
                   "no GPU for the ripple: the fade")
  }

  func testAutomationSwitches() {
    XCTAssertTrue(FirstLaunchIntro.isAutomated(arguments: ["Dew", "--e2e=account"]))
    XCTAssertTrue(FirstLaunchIntro.isAutomated(arguments: ["Dew", "--e2e-background"]))
    XCTAssertTrue(FirstLaunchIntro.isAutomated(arguments: ["Dew", "--ui-demo", "--mock-engine"]))
    XCTAssertTrue(FirstLaunchIntro.isAutomated(arguments: ["Dew", "--skip-onboarding"]))
    XCTAssertTrue(FirstLaunchIntro.isAutomated(arguments: ["Dew", "--skip-intro"]))
    XCTAssertFalse(FirstLaunchIntro.isAutomated(arguments: ["Dew", "--use-mock-keychain", "--user-data-dir=/tmp/x", "--reset-state"]))
    XCTAssertFalse(FirstLaunchIntro.isAutomated(arguments: ["Dew", "--intro-frames=/tmp/shots"]))
  }

  func testHeldBackInDevCopiesAndBackgroundLaunches() {
    let plain = ["Dew", "--user-data-dir=/tmp/x"]
    XCTAssertFalse(FirstLaunchIntro.isHeldBack(devOrTest: false, background: false, arguments: plain), "someone's own app")
    XCTAssertTrue(FirstLaunchIntro.isHeldBack(devOrTest: true, background: false, arguments: plain), "a dev copy in front")
    XCTAssertTrue(FirstLaunchIntro.isHeldBack(devOrTest: false, background: true, arguments: plain + ["--background"]),
                  "the dew tool's launch of someone's own app")
    XCTAssertTrue(FirstLaunchIntro.isHeldBack(devOrTest: true, background: true, arguments: plain + ["--no-activate"]))
    XCTAssertFalse(FirstLaunchIntro.isHeldBack(devOrTest: true, background: true, arguments: plain + ["--intro"]), "asked for")
    XCTAssertEqual(FirstLaunchIntro.isHeldBack(devOrTest: true, background: false, arguments: plain + ["--intro-frames=/tmp/shots"]),
                   !TestLaunch.isCompiled, "captures play it, only where they exist")
    XCTAssertTrue(FirstLaunchIntro.isHeldBack(devOrTest: true, background: false, arguments: plain + ["--intro-reduce-motion"]))
  }

  func testPlaysOncePerProfile() throws {
    let suite = TestDefaults.name("FirstLaunchIntroTests.")
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { TestDefaults.clear(suite) }
    let store = FirstLaunchIntroStore(defaults: defaults)
    XCTAssertTrue(store.isFirstLaunch(setupCompleted: false))
    XCTAssertFalse(store.isFirstLaunch(setupCompleted: true), "an existing profile that finished setup")
    store.markPlayed()
    XCTAssertTrue(store.hasPlayed)
    XCTAssertFalse(store.isFirstLaunch(setupCompleted: false))
    XCTAssertTrue(FirstLaunchIntroStore(defaults: defaults).hasPlayed, "kept in the profile's defaults")
  }
}
