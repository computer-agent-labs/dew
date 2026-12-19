import XCTest
@testable import DewCore

/// A WebKit page's Find answers as the find bar's result: WebKit's count and place, its "more than the cap", and a
/// WebKit without the count.
final class WebKitFindResultsTests: XCTestCase {
  func testWebKitsCountAndPlaceAreTheFindBars() {
    XCTAssertEqual(WebKitFindResults.found(matches: 12, index: 2), FindResult(matchCount: 12, activeMatchOrdinal: 3, isFinal: true))
    XCTAssertEqual(FindInPageCopy.matchLabel(for: WebKitFindResults.found(matches: 12, index: 2)), "3 of 12 matches")
    XCTAssertEqual(FindInPageCopy.matchLabel(for: WebKitFindResults.notFound), "No matches")
  }

  func testPastTheCapItSaysMoreThan1000() {
    // WebKit counts to the cap it's given, and says "more" with an all-ones count.
    for matches in [UInt(1001), UInt(UInt32.max), UInt.max] {
      let result = WebKitFindResults.found(matches: matches, index: 0)
      XCTAssertEqual(result.matchCount, 1001)
      XCTAssertEqual(FindInPageCopy.matchLabel(for: result), "More than 1000 matches")
    }
    XCTAssertEqual(WebKitFindResults.found(matches: 1000, index: 999).activeMatchOrdinal, 1000)
  }

  func testAnUnknownPlaceIsNoPlace() {
    XCTAssertEqual(WebKitFindResults.found(matches: 4, index: -1).activeMatchOrdinal, 0)
    XCTAssertEqual(WebKitFindResults.found(matches: 4, index: Int.max).activeMatchOrdinal, 0)
    // A match WebKit didn't count is still one.
    XCTAssertEqual(WebKitFindResults.found(matches: 0, index: 0).matchCount, 1)
  }

  func testWithoutTheFindDelegateNoCountIsMadeUp() {
    XCTAssertEqual(FindInPageCopy.matchLabel(for: WebKitFindResults.uncounted(found: true)), "Found")
    XCTAssertEqual(FindInPageCopy.matchLabel(for: WebKitFindResults.uncounted(found: false)), "No matches")
  }
}
