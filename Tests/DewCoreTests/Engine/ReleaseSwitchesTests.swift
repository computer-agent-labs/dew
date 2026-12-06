import XCTest
@testable import DewCore

/// What a Release build passes on to the engine from its arguments (`EngineWiring`), and that a Debug build keeps them.
final class ReleaseSwitchesTests: XCTestCase {
  private let asked = ReleaseSwitches.Engine(
    remoteDebuggingPort: 9222,
    unpackedExtensions: [URL(fileURLWithPath: "/tmp/ext")],
    chromiumSwitches: [
      "remote-debugging-pipe": nil, "remote-debugging-address": "0.0.0.0", "remote-allow-origins": "*",
      "no-sandbox": nil, "disable-web-security": nil, "disable-features": "IsolateOrigins",
      "skip-onboarding": nil,  // Dew's own: read from the arguments, never needed by Chromium
      "disable-renderer-backgrounding": nil, "use-fake-device-for-media-stream": nil, "mute-audio": nil,
      "component-updater": "disable-background-downloads,fast-update",  // dev copies and self-tests
    ])

  func testReleaseKeepsOnlyAllowedSwitchesAndNoDeveloperTools() {
    let (kept, ignored, notPassed) = ReleaseSwitches.filtering(asked, release: true)
    XCTAssertNil(kept.remoteDebuggingPort)
    XCTAssertEqual(kept.unpackedExtensions, [])
    XCTAssertEqual(Set(kept.chromiumSwitches.keys),
                   ["disable-renderer-backgrounding", "use-fake-device-for-media-stream", "mute-audio", "component-updater"])
    XCTAssertEqual(kept.chromiumSwitches["component-updater"], "disable-background-downloads,fast-update")
    XCTAssertEqual(ignored, ["load-extension", "no-sandbox", "remote-allow-origins", "remote-debugging-address",
                             "remote-debugging-pipe", "remote-debugging-port"])
    XCTAssertEqual(notPassed, ["disable-features", "disable-web-security", "skip-onboarding"])
  }

  /// The component updater passes only without its background downloader: never pointed at another server.
  func testReleasePassesTheComponentUpdaterOnlyWithAllowedValues() {
    XCTAssertTrue(ReleaseSwitches.passes("component-updater", "disable-background-downloads"))
    for value in ["url-source=http://127.0.0.1:1/", "disable-background-downloads,url-source=http://127.0.0.1:1/",
                  "disable-background-downloads,", "", nil] as [String?] {
      XCTAssertFalse(ReleaseSwitches.passes("component-updater", value), "\(value ?? "nil")")
    }
  }

  func testReleaseAllowlistOpensNothingAndKeepsTheSandbox() {
    XCTAssertTrue(ReleaseSwitches.chromiumAllowed.isDisjoint(with: ReleaseSwitches.developerTools))
    XCTAssertTrue(ReleaseSwitches.chromiumAllowed.isDisjoint(with: ReleaseSwitches.sandboxOff))
  }

  /// Someone's own Dew relaunched with `--dew-api` (or the mock keychain…) by another program reads none of them: only a
  /// test run with the released app's id does, and any copy with another id.
  func testTheReleasedAppsIDReadsTestRunSwitchesOnlyInATestRun() {
    let cases: [(isProduction: Bool, harness: Bool, ownProfile: Bool, honours: Bool, why: String)] = [
      (true, false, false, false, "released Dew on its own profile"),
      (true, false, true, false, "released Dew with --user-data-dir: no harness, never"),
      (true, true, false, false, "a build with the harness on the default profile"),
      (true, true, true, true, "an E2E, UI scenario, self-test or perf run (ReleaseE2E with the released id)"),
      (false, false, false, true, "a dev copy (.dev id)"),
      (false, true, true, true, "a dev copy's own E2E run"),
    ]
    for c in cases {
      XCTAssertEqual(ReleaseSwitches.honoursTestRunSwitches(isProduction: c.isProduction, harness: c.harness,
                                                           ownProfile: c.ownProfile), c.honours, c.why)
    }
    // What the runners pass (scripts/run-e2e.sh, run-perf.sh; IntroLaunchTests' copies), named for the log.
    let runner = ["Dew", "--use-mock-keychain", "--user-data-dir=/tmp/p", "--e2e=ui/x", "--fixtures-url=http://127.0.0.1:1",
                  "--dew-api=http://127.0.0.1:1/mock-api", "--passwords-test-store", "--account-data=off", "--analytics",
                  "--", "--dew-api=http://after-end-of-options"]
    XCTAssertEqual(ReleaseSwitches.testRunSwitches(in: runner),
                   ["account-data", "analytics", "dew-api", "passwords-test-store", "use-mock-keychain"])
    XCTAssertEqual(ReleaseSwitches.testRunSwitches(in: ["Dew", "--user-data-dir=/tmp/p", "--reset-state", "-dew-api", "x"]), [],
                   "--user-data-dir and the rest stay, and a Cocoa default isn't a switch")
    XCTAssertTrue(ReleaseSwitches.testRunOnly.isDisjoint(with: ReleaseSwitches.chromiumAllowed))
  }

  func testDebugKeepsEverything() {
    let (kept, ignored, notPassed) = ReleaseSwitches.filtering(asked, release: false)
    XCTAssertEqual(kept, asked)
    XCTAssertEqual(ignored, [])
    XCTAssertEqual(notPassed, [])
  }
}
