import XCTest
@testable import DewCore

/// The launch switches as `TestLaunch` and `DevLaunch` read them (the predicates product code asks), in a build with the
/// harness.
final class TestLaunchTests: XCTestCase {
  func testASuiteIsNotBackgroundModeAlone() {
    // What starts the updater, What's new and the account gate: the release gate's background copies are no suite.
    let cases: [([String], Bool)] = [
      (["Dew", "--e2e=selftest/env*", "--e2e-output=/tmp/x"], true),
      (["Dew", "--ui-demo"], true),
      (["Dew", "--e2e-background", "--e2e-space=12"], false),
      (["Dew", "--update-gate", "--skip-onboarding"], false),
      // A dev copy's desktop (scripts/dev-app.sh): its windows' placement alone, not an automated run.
      (["Dew", "--no-activate", "--dev-space=30"], false),
    ]
    for (arguments, suite) in cases {
      XCTAssertEqual(TestLaunch.runsSuite(arguments), suite, "\(arguments)")
      XCTAssertEqual(TestLaunch.isAutomated(arguments), suite || arguments.contains("--e2e-background"), "\(arguments)")
    }
  }

  func testASwitchIsMatchedWholeAndItsValueAfterTheEqualsSign() {
    let arguments = ["Dew", "--e2e=onboarding", "--ui-date=2026-11-22", "--e2e-frames=off"]
    XCTAssertFalse(TestLaunch.has("e2e", in: arguments), "`--e2e=<spec>` isn't a bare `--e2e`")
    XCTAssertTrue(TestLaunch.has("e2e", in: ["Dew", "--e2e"]))
    XCTAssertTrue(TestLaunch.has("e2e-frames=off", in: arguments))
    XCTAssertEqual(TestLaunch.value("ui-date", in: arguments), "2026-11-22")
    XCTAssertNil(TestLaunch.value("e2e-space", in: arguments))
    XCTAssertEqual(TestLaunch.value("dev-space", in: ["Dew", "--dev-space=30"]), "30")
    XCTAssertNil(TestLaunch.value("ui-date", in: ["Dew", "--ui-date="]), "an empty value is none, as LaunchOptions reads it")
  }

  func testSkipOnboardingIsHonouredOnlyOffTheRealAppsID() {
    let arguments = ["Dew", "--skip-onboarding"]
    XCTAssertFalse(DevLaunch.skipsOnboarding(arguments, isProduction: true), "the real app always onboards")
    XCTAssertTrue(DevLaunch.skipsOnboarding(arguments, isProduction: false))
    XCTAssertFalse(DevLaunch.skipsOnboarding(["Dew"], isProduction: false))
  }
}
