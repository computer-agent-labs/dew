@testable import DewCore
import XCTest

final class DeferredPicksTests: XCTestCase {
  func testAPickRunsOnceWhenItsPopoverGoesAndItsFallbackFindsNothing() {
    var picks = DeferredPicks<String>()
    let (number, earlier) = picks.pick("folder")
    XCTAssertNil(earlier)
    XCTAssertEqual(picks.take(nil), "folder", "the popover went: it runs")
    XCTAssertNil(picks.take(number), "its fallback later finds it ran")
    XCTAssertNil(picks.take(nil))
  }

  func testAPickRunsByItsFallbackWhenThePopoverGoesSilently() {
    var picks = DeferredPicks<String>()
    let (number, _) = picks.pick("page")
    XCTAssertEqual(picks.take(number), "page")
    XCTAssertNil(picks.take(nil), "once")
  }

  /// The first pick ran as its popover went; the menu opened again and a second pick waits for its own
  /// popover to go. The first pick's late fallback must not run the second one early.
  func testAnEarlierFallbackNeverRunsALaterPickBeforeItsPopoverGoes() {
    var picks = DeferredPicks<String>()
    let first = picks.pick("folder").number
    XCTAssertEqual(picks.take(nil), "folder")
    let second = picks.pick("workspace")
    XCTAssertNil(second.earlier)
    XCTAssertNil(picks.take(first), "the first pick's fallback leaves the second alone")
    XCTAssertEqual(picks.waiting?.item, "workspace", "still waiting for its popover")
    XCTAssertEqual(picks.take(nil), "workspace", "its popover went: it runs")
    XCTAssertNil(picks.take(second.number))
  }

  /// A popover that went without saying so: its pick still waits when the next pick comes. It runs first, then the next.
  func testAPickStillWaitingRunsFirstWhenTheNextComes() {
    var picks = DeferredPicks<String>()
    let first = picks.pick("folder").number
    let second = picks.pick("page")
    XCTAssertEqual(second.earlier, "folder")
    XCTAssertNil(picks.take(first))
    XCTAssertEqual(picks.take(second.number), "page")
  }
}
