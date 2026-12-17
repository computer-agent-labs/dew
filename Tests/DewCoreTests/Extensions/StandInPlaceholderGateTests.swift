import XCTest
@testable import DewCore

/// A stand-in loads its placeholder only once Chromium has marked it (`StandInPlaceholderGate`): a document it commits
/// before the mark would run extensions' content scripts in the stand-in instead of on the WebKit page.
final class StandInPlaceholderGateTests: XCTestCase {
  func testNothingLoadsBeforeTheMarkAndTheLatestAskedLoadsOnceAfterIt() {
    var gate = StandInPlaceholderGate<String>()
    XCTAssertNil(gate.request("a"), "pending: held")
    XCTAssertNil(gate.request("b"), "pending: held, the latest kept")
    XCTAssertFalse(gate.marked)
    XCTAssertEqual(gate.markEnded(succeeded: true), "b", "the mark took: the latest one asked for loads")
    XCTAssertTrue(gate.marked)
    XCTAssertNil(gate.markEnded(succeeded: true), "it loads once")
    XCTAssertEqual(gate.request("c"), "c", "marked: loads at once")
  }

  func testAFailedMarkNeverLoadsOne() {
    var gate = StandInPlaceholderGate<String>()
    XCTAssertNil(gate.request("a"))
    XCTAssertNil(gate.markEnded(succeeded: false), "the waiting one is dropped")
    XCTAssertNil(gate.request("b"), "nor any asked for later")
    XCTAssertNil(gate.markEnded(succeeded: true), "a later success can't undo the failure")
    XCTAssertNil(gate.request("c"))
    XCTAssertFalse(gate.marked)
  }

  func testAMarkWithNothingWaitingLoadsNothing() {
    var gate = StandInPlaceholderGate<String>()
    XCTAssertNil(gate.markEnded(succeeded: true))
    XCTAssertEqual(gate.request("a"), "a")
  }
}
