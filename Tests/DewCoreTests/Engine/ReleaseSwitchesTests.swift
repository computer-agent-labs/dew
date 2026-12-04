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

  func testDebugKeepsEverything() {
    let (kept, ignored, notPassed) = ReleaseSwitches.filtering(asked, release: false)
    XCTAssertEqual(kept, asked)
    XCTAssertEqual(ignored, [])
    XCTAssertEqual(notPassed, [])
  }
}
