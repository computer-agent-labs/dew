import XCTest
@testable import DewCore

/// A stand-in whose renderer ended comes back (`StandInRevival`), but not in a loop: past the limit within the window it
/// stays down.
final class StandInRevivalTests: XCTestCase {
  func testRevivesUpToTheLimitInTheWindowThenStaysDown() {
    var revival = StandInRevival(limit: 3, window: 60)
    let t0 = Date(timeIntervalSince1970: 1_000)
    XCTAssertTrue(revival.rendererEnded(at: t0))
    XCTAssertTrue(revival.rendererEnded(at: t0 + 10))
    XCTAssertTrue(revival.rendererEnded(at: t0 + 20))
    XCTAssertFalse(revival.rendererEnded(at: t0 + 30), "a fourth end within the minute: left down")
  }

  func testEndsOlderThanTheWindowDontCount() {
    var revival = StandInRevival(limit: 3, window: 60)
    let t0 = Date(timeIntervalSince1970: 1_000)
    XCTAssertTrue(revival.rendererEnded(at: t0))
    XCTAssertTrue(revival.rendererEnded(at: t0 + 30))
    XCTAssertTrue(revival.rendererEnded(at: t0 + 31))
    XCTAssertTrue(revival.rendererEnded(at: t0 + 61), "the first end is over a minute old: three in the minute, it comes back")
    XCTAssertFalse(revival.rendererEnded(at: t0 + 62), "four in the minute: left down")
  }
}
