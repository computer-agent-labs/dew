import XCTest
@testable import DewCore

/// A docked popup's ‹ Back closes its page only once a frame made after a commit holding the list was shown, and once
/// whichever way it ends.
@MainActor
final class SidePopupBackCloseTests: XCTestCase {
  func testThePageClosesOnlyAfterAShownFrameOfACommitWithTheListAndOnce() {
    let back = SidePopupBackClose()
    XCTAssertEqual(back.committed(), .wait, "a commit before the list is in: the page stays")
    XCTAssertEqual(back.shown(), .wait, "a frame of a commit without the list: the page stays")
    back.noteListJoined()
    XCTAssertEqual(back.committed(), .watchDisplay, "the first commit with the list: wait for its frame")
    XCTAssertEqual(back.committed(), .wait, "watched once")
    XCTAssertEqual(back.shown(), .closeAndShowManager, "its frame shown: close, then Extensions")
    XCTAssertEqual(back.shown(), .wait, "only once")
    XCTAssertEqual(back.capReached(), .wait, "the cap after it closes nothing more")
    XCTAssertFalse(back.cancel(), "nothing left to close")
  }

  func testTheCapClosesWhenTheListNeverCame() {
    let back = SidePopupBackClose()
    XCTAssertEqual(back.capReached(), .closeAndShowManager)
    back.noteListJoined()
    XCTAssertEqual(back.committed(), .wait, "closed by the cap: a later commit closes nothing")
    XCTAssertEqual(back.shown(), .wait)
  }

  func testEndedAnotherWayClosesOnceAndNothingAfter() {
    let back = SidePopupBackClose()
    back.noteListJoined()
    XCTAssertEqual(back.committed(), .watchDisplay)
    XCTAssertTrue(back.cancel(), "another popup docking: the page closes now")
    XCTAssertFalse(back.cancel(), "only once")
    XCTAssertEqual(back.shown(), .wait)
    XCTAssertEqual(back.capReached(), .wait)
  }
}
