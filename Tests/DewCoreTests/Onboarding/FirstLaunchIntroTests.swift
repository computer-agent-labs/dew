import AppKit
import XCTest
@testable import DewCore

final class FirstLaunchIntroTests: XCTestCase {
  private let timing = IntroTiming.current

  // MARK: The table

  func testChosenTimingIsTheMocksL() throws {
    let parsed = try IntroTiming(json: IntroTiming.chosen)
    XCTAssertEqual(parsed, timing)
    XCTAssertEqual(timing.signStart, 6)
    XCTAssertEqual(timing.glassStart, 8.1)
    XCTAssertEqual(timing.glassDur, 0.85)
    XCTAssertEqual(timing.nameScale, 2)
    XCTAssertEqual(timing.nameX, 465)
    XCTAssertEqual(timing.nameY, 196)
    XCTAssertEqual(timing.inkFrom, 0.12)
    XCTAssertEqual(timing.inkTo, 0.38)
    XCTAssertEqual(timing.lights, timing.window, "the stoplights come with the preview")
    XCTAssertEqual(timing.glassBlurLeadDark, 0.25)
    XCTAssertEqual(timing.end, 6.4)
    // Not in L: the mock's defaults.
    XCTAssertEqual(timing.titleScale, 1.12)
    XCTAssertEqual(timing.titleY, 312)
    XCTAssertEqual(timing.lead, 0.4)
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
    XCTAssertEqual(timing.glass(at: 8.0), 0)
    XCTAssertEqual(timing.glass(at: 8.1), 0)
    XCTAssertEqual(timing.glass(at: 8.1 + 0.425), 0.5, accuracy: 1e-9, "smoothstep's midpoint")
    XCTAssertEqual(timing.glass(at: 8.95), 1, accuracy: 1e-9)
    XCTAssertEqual(timing.glass(at: 12), 1)
  }

  func testSheetLeavesAsTheGlassArrives() {
    for tr in stride(from: 7.0, through: 10, by: 0.05) {
      XCTAssertEqual(timing.sheet(at: tr), 1 - timing.glass(at: tr), accuracy: 1e-12)
    }
    XCTAssertEqual(timing.rippleEnd, 8.95, accuracy: 1e-9)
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
    let halfway = stride(from: 8.1, through: 8.95, by: 0.0005).min { abs(timing.glass(at: $0) - mid) < abs(timing.glass(at: $1) - mid) }!
    XCTAssertEqual(timing.ink(at: halfway), 0.5, accuracy: 0.01)
    XCTAssertEqual(timing.ink(at: 9.0), 1, "the card's text colour once the glass is in")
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
    XCTAssertEqual(band.strength, 0.18)
    XCTAssertEqual(try XCTUnwrap(timing.band(at: 8.6, dark: true)).strength, 0.06)
    XCTAssertNil(timing.band(at: 9.01, dark: false))
    // The glow peaks as the glass settles and is gone by its end.
    XCTAssertEqual(timing.sunGlow(at: 8.95, dark: false, glass: 1).strength, 0.35, accuracy: 1e-9)
    XCTAssertEqual(timing.sunGlow(at: 9.4, dark: false, glass: 1).strength, 0)
    let dark = timing.sunGlow(at: 8.95, dark: true, glass: 1)
    XCTAssertEqual(dark.strength, 0.08, accuracy: 1e-9)
    XCTAssertTrue(dark.dark)
    XCTAssertEqual(timing.sunGlow(at: 9.0, dark: true, glass: 1).strength, 0, "dark's is gone sooner")
    XCTAssertGreaterThan(timing.sunGlow(at: 9.0, dark: false, glass: 1).strength, 0.1)
    XCTAssertEqual(timing.sunGlow(at: 8.5, dark: false, glass: 0).strength, 0, "none without the card's glass")
  }

  // MARK: The card's parts

  func testRevealsRunFromHiddenToInPlace() {
    let parts: [IntroPart] = [.button(0, filled: false), .button(3, filled: true), .footer, .preview, .previewStoplights,
                              .previewToolbar, .workspace(2), .workspacePlus, .applet(5), .previewTitle,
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

  func testStoplightsComeWithThePreview() {
    XCTAssertEqual(timing.stoplights(at: timing.lights), 0)
    XCTAssertEqual(timing.stoplights(at: timing.lights + timing.footerDur), 1)
  }

  func testNameAndTitle() {
    XCTAssertEqual(timing.mark(at: timing.name).opacity, 0)
    XCTAssertEqual(timing.mark(at: timing.name).rotation, -140)
    let mark = timing.mark(at: timing.name + 0.6)
    XCTAssertEqual(mark.rotation, 0, accuracy: 1e-12)
    XCTAssertEqual(mark.scale, 1, accuracy: 1e-12)
    XCTAssertNil(timing.word(at: 0).mask, "L blurs the name in rather than wiping it")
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

  func testClockStartsAtTheFirstFrameAfterTheLead() {
    var clock = FirstLaunchIntroClock(timing: timing)
    let first = clock.frame(at: 100)
    XCTAssertEqual(first.rippleTime, -timing.lead, accuracy: 1e-12)
    XCTAssertEqual(first.glass, 0)
    XCTAssertTrue(first.showsRipple)
    XCTAssertFalse(first.isFinished)
    let atSix = clock.frame(at: 100 + timing.lead + 6.5)
    XCTAssertEqual(atSix.signTime, 0.5, accuracy: 1e-9)
    XCTAssertEqual(atSix.ink, 0)
    XCTAssertEqual(atSix.sheet, 1)
    let glassIn = clock.frame(at: 100 + timing.lead + 9)
    XCTAssertEqual(glassIn.glass, 1)
    XCTAssertFalse(glassIn.showsRipple, "the overlay goes once the sheet has left")
    XCTAssertEqual(clock.frame(at: 100 + timing.lead + timing.signStart + clock.settledAt + 0.001), .settled)
  }

  func testSkipGoesStraightToTheEnd() {
    var clock = FirstLaunchIntroClock(timing: timing)
    _ = clock.frame(at: 0)
    XCTAssertFalse(clock.frame(at: 3).isFinished)
    clock.skip()
    XCTAssertEqual(clock.frame(at: 3.1), .settled)
    XCTAssertEqual(clock.frame(rippleTime: 7), .settled)
    XCTAssertTrue(IntroFrame.settled.isFinished)
    XCTAssertNil(IntroFrame.settled.ink, "the card's own text colour")
    XCTAssertEqual(IntroFrame.settled.glass, 1)
  }

  func testAClickOrAKeySkips() {
    for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown] {
      XCTAssertTrue(FirstLaunchIntro.skips(type), "\(type)")
    }
    for type in [NSEvent.EventType.mouseMoved, .scrollWheel, .flagsChanged, .keyUp, .leftMouseUp, .leftMouseDragged] {
      XCTAssertFalse(FirstLaunchIntro.skips(type), "\(type)")
    }
  }

  func testHiddenShowsNothing() {
    for part in [IntroPart.footer, .preview, .button(0, filled: false), .page] {
      XCTAssertEqual(timing.state(part, at: IntroFrame.hidden.signTime).opacity, 0)
    }
    XCTAssertEqual(IntroFrame.hidden.glass, 0)
    XCTAssertEqual(timing.mark(at: IntroFrame.hidden.signTime).opacity, 0)
  }

  // MARK: When it plays

  func testPlaysOnlyOnAFirstLaunchSignedOutWithoutAutomation() {
    XCTAssertEqual(FirstLaunchIntro.mode(signedOut: true, firstLaunch: true, automated: false, reduceMotion: false), .ripple)
    XCTAssertEqual(FirstLaunchIntro.mode(signedOut: false, firstLaunch: true, automated: false, reduceMotion: false), .none)
    XCTAssertEqual(FirstLaunchIntro.mode(signedOut: true, firstLaunch: false, automated: false, reduceMotion: false), .none)
    XCTAssertEqual(FirstLaunchIntro.mode(signedOut: true, firstLaunch: true, automated: true, reduceMotion: false), .none)
    XCTAssertEqual(FirstLaunchIntro.mode(signedOut: true, firstLaunch: true, automated: true, reduceMotion: true), .none)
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

  func testPlaysOncePerProfile() throws {
    let suite = "FirstLaunchIntroTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = FirstLaunchIntroStore(defaults: defaults)
    XCTAssertTrue(store.isFirstLaunch(setupCompleted: false))
    XCTAssertFalse(store.isFirstLaunch(setupCompleted: true), "an existing profile that finished setup")
    store.markPlayed()
    XCTAssertTrue(store.hasPlayed)
    XCTAssertFalse(store.isFirstLaunch(setupCompleted: false))
    XCTAssertTrue(FirstLaunchIntroStore(defaults: defaults).hasPlayed, "kept in the profile's defaults")
  }

  // MARK: The ripple's sheet

  func testSheetLiesUnderTheCardOnAnyScreen() {
    // a development Mac's 1710 × 1112 points, the card in the middle: the mock's own numbers.
    let screen = CGRect(x: 0, y: 0, width: 1710, height: 1112)
    let card = CGRect(x: (1710 - 940) / 2, y: (1112 - 560) / 2, width: 940, height: 560)
    let sheet = GlassRippleSheet(card: card, screen: screen, cornerRadius: 16)
    XCTAssertEqual(sheet.halfSize.width, 470 / 1112, accuracy: 1e-12)
    XCTAssertEqual(sheet.halfSize.height, 280 / 1112, accuracy: 1e-12)
    XCTAssertEqual(sheet.cornerRadius, 16 / 1112, accuracy: 1e-12)
    XCTAssertEqual(sheet.center, .zero)
    // A bigger screen to the right of the main one, the card centred on its visible frame (under the menu bar).
    let big = CGRect(x: 1710, y: -200, width: 2560, height: 1440)
    let placed = CGRect(x: 1710 + 810, y: -200 + 420, width: 940, height: 560)
    let other = GlassRippleSheet(card: placed, screen: big, cornerRadius: 26)
    XCTAssertEqual(other.halfSize.width, 470 / 1440, accuracy: 1e-12)
    XCTAssertEqual(other.cornerRadius, 26 / 1440, accuracy: 1e-12)
    XCTAssertEqual(other.center.x, 0, accuracy: 1e-12)
    XCTAssertEqual(other.center.y, (420 + 280 - 720) / 1440, accuracy: 1e-12, "y up, from the screen's centre")
  }

  func testRippleParametersTakeTheSigninVariantAndTheSheet() throws {
    let sheet = GlassRippleSheet(card: CGRect(x: 0, y: 0, width: 940, height: 560), screen: CGRect(x: -385.5, y: -276, width: 1710, height: 1112),
                                 cornerRadius: 16)
    let values = try GlassRippleParameters.values(sheet: sheet, fade: 0.25)
    let index = GlassRippleParameters.index
    XCTAssertEqual(values.count, GlassRippleParameters.defaults.count)
    XCTAssertEqual(Set(GlassRippleParameters.defaults.map(\.name)).count, values.count, "every name once")
    XCTAssertEqual(values[index["horizonY"]!], -0.305, accuracy: 1e-6)
    XCTAssertEqual(values[index["sunFromY"]!], -0.45, accuracy: 1e-6)
    XCTAssertEqual(values[index["roseColB"]!], 0.7201, accuracy: 1e-6)
    XCTAssertEqual(values[index["undimMid"]!], 8.1, accuracy: 1e-6)
    XCTAssertEqual(values[index["dew"]!], 1, "the study's base")
    XCTAssertEqual(values[index["paneHalfX"]!], Float(470.0 / 1112), accuracy: 1e-6)
    XCTAssertEqual(values[index["paneRadius"]!], Float(16.0 / 1112), accuracy: 1e-6)
    XCTAssertEqual(values[index["originX"]!], Float(0.5 / 1112), accuracy: 1e-6)
    XCTAssertEqual(values[index["fade"]!], 0.25)
    XCTAssertEqual(values[index["overlay"]!], 1)
    XCTAssertEqual(values[index["supersample"]!], 1, "one sample per pixel, live")
    XCTAssertThrowsError(try GlassRippleParameters.values(variant: #"{"horizonZ": 1}"#, sheet: sheet))
  }
}
