import XCTest
@testable import DewCore

/// A page's `print()` in a loop gets the print sheet at most at Chromium's pace: [2, 2, 2, 4, 8, 16, 32, 32] s apart.
final class ScriptedPrintThrottleTests: XCTestCase {
  func testAPageThatPrintsInALoopWaitsLongerEachTimeUpTo32Seconds() {
    var throttle = ScriptedPrintThrottle()
    var now = Date(timeIntervalSinceReferenceDate: 0)
    XCTAssertTrue(throttle.allows(at: now), "the first print")
    for wait in [2.0, 2, 2, 4, 8, 16, 32, 32] {
      XCTAssertFalse(throttle.allows(at: now.addingTimeInterval(wait - 0.1)), "ignored before \(wait) s")
      now = now.addingTimeInterval(wait)
      XCTAssertTrue(throttle.allows(at: now), "let through at \(wait) s")
    }
  }
}
