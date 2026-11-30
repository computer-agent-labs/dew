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
    XCTAssertNil(TestLaunch.value("ui-date", in: ["Dew", "--ui-date="]), "an empty value is none, as LaunchOptions reads it")
  }

  func testADevCopyHoldsNoMenuAndNothingWhileItsDesktopIsInUse() {
    // `E2EBackground` hides a held window until it's on the kept desktop: a dev copy's submenus never showed.
    let dev: UInt64 = 30, other: UInt64 = 4, menu = DesktopHold.menuLevel, normal = 0, floating = 3
    let cases: [(devCopy: Bool, level: Int, active: UInt64?, appActive: Bool, holds: Bool, why: String)] = [
      (false, normal, other, false, true, "background mode: a window waits for the test desktop"),
      (false, menu, dev, true, true, "background mode: menus too, and on the test desktop too"),
      (true, normal, other, true, true, "dev copy, its desktop not in use: a new window still goes there"),
      (true, normal, nil, false, true, "dev copy, the desktop in use unknown: as before"),
      (true, menu, other, true, false, "dev copy, the active app: its menu bar's menu opens where the person is"),
      (true, menu + 1, other, true, false, "dev copy, the active app: above the menu level"),
      (true, menu, other, false, true, "dev copy not active: an agent's menu stays off the person's desktop"),
      (true, normal, dev, false, false, "dev copy on its desktop: a popover shows at once"),
      (true, floating, dev, false, false, "dev copy on its desktop: a panel or tooltip shows at once"),
    ]
    for c in cases {
      let holds = DesktopHold.holds(devCopy: c.devCopy, level: c.level, desktop: dev, active: c.active, appActive: c.appActive)
      XCTAssertEqual(holds, c.holds, c.why)
    }
    // A window on every desktop (Picture in Picture), the person elsewhere and the copy not active.
    XCTAssertFalse(DesktopHold.holds(devCopy: true, level: floating, joinsAllSpaces: true, desktop: dev, active: other,
                                     appActive: false), "dev copy: never on its desktop alone, so never held")
    XCTAssertTrue(DesktopHold.holds(devCopy: false, level: floating, joinsAllSpaces: true, desktop: dev, active: other,
                                    appActive: false), "background mode: held, as before")
  }

  func testSkipOnboardingIsHonouredOnlyOffTheRealAppsID() {
    let arguments = ["Dew", "--skip-onboarding"]
    XCTAssertFalse(DevLaunch.skipsOnboarding(arguments, isProduction: true), "the real app always onboards")
    XCTAssertTrue(DevLaunch.skipsOnboarding(arguments, isProduction: false))
    XCTAssertFalse(DevLaunch.skipsOnboarding(["Dew"], isProduction: false))
  }
}
