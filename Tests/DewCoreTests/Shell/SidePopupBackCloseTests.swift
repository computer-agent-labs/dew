import XCTest
@testable import DewCore

/// A docked popup's ‹ Back closes its page only after a commit already holds the list, and once whichever way it ends.
@MainActor
final class SidePopupBackCloseTests: XCTestCase {
  func testThePageClosesOnlyAfterACommitHoldsTheListAndOnce() {
    let back = SidePopupBackClose()
    XCTAssertEqual(back.committed(), .wait, "a commit before the list is in: the page stays")
    back.noteListJoined()
    XCTAssertEqual(back.committed(), .closeAndShowManager, "the first commit with the list: close, then Extensions")
    XCTAssertEqual(back.committed(), .wait, "only once")
    XCTAssertEqual(back.capReached(), .wait, "the cap after it closes nothing more")
    XCTAssertFalse(back.cancel(), "nothing left to close")
  }

  func testTheCapClosesWhenTheListNeverCame() {
    let back = SidePopupBackClose()
    XCTAssertEqual(back.capReached(), .closeAndShowManager)
    back.noteListJoined()
    XCTAssertEqual(back.committed(), .wait, "closed by the cap: a later commit closes nothing")
  }

  func testEndedAnotherWayClosesOnceAndNothingAfter() {
    let back = SidePopupBackClose()
    back.noteListJoined()
    XCTAssertTrue(back.cancel(), "another popup docking: the page closes now")
    XCTAssertFalse(back.cancel(), "only once")
    XCTAssertEqual(back.committed(), .wait)
    XCTAssertEqual(back.capReached(), .wait)
  }
}
