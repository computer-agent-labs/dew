import XCTest
@testable import DewCore

/// `UIPointBook` and `UIPointing`: what agents point out in Dew's own UI (`dew point --ui`).
final class UIPointingTests: XCTestCase {
  typealias Book = UIPointBook<String, Int>

  func entry(_ key: String, window: Int = 1, anchor: String = "topbar.dewAgent", until: Date = .distantFuture) -> Book.Entry {
    Book.Entry(key: key, window: window, anchor: anchor, text: nil, note: false, until: until)
  }

  func testOnePerAgentAndThreeInAWindow() {
    var book = Book()
    XCTAssertEqual(book.put(entry("a")), .placed(replaced: false))
    XCTAssertEqual(book.put(entry("a", window: 2, anchor: "topbar.splitScreen")), .placed(replaced: true), "a new one replaces the agent's, in any window")
    XCTAssertEqual(book.entries.count, 1)
    XCTAssertEqual(book.entry(of: "a")?.window, 2)
    XCTAssertEqual(book.put(entry("b", window: 2)), .placed(replaced: false))
    XCTAssertEqual(book.put(entry("c", window: 2)), .placed(replaced: false))
    XCTAssertEqual(book.put(entry("d", window: 2)), .full, "a fourth in one window is refused")
    XCTAssertEqual(book.put(entry("d", window: 1)), .placed(replaced: false), "another window has room")
    XCTAssertEqual(book.put(entry("c", window: 2, anchor: "sidebar.tidy")), .placed(replaced: true), "an agent already there can move its own")
    XCTAssertEqual(book.entries.count, 4)
  }

  func testClearingAndExpiring() {
    var book = Book()
    let now = Date()
    _ = book.put(entry("a", until: now.addingTimeInterval(30)))
    _ = book.put(entry("b", until: now.addingTimeInterval(5)))
    _ = book.put(entry("c", window: 2))
    XCTAssertFalse(book.expire(now: now))
    XCTAssertTrue(book.expire(now: now.addingTimeInterval(6)))
    XCTAssertNil(book.entry(of: "b"))
    XCTAssertEqual(book.clear(["a", "x"]), 1)
    XCTAssertEqual(book.clear(window: 2), 1)
    XCTAssertTrue(book.entries.isEmpty)
  }

  func testLife() {
    XCTAssertEqual(try UIPointing.life(nil).get(), 30, "30 s by default")
    XCTAssertEqual(try UIPointing.life("120").get(), 120)
    XCTAssertEqual(try UIPointing.life("5").get(), 5)
    for bad in ["4", "121", "x", "nan", "inf"] { XCTAssertThrowsError(try UIPointing.life(bad).get(), bad) }
  }

  /// An agent's point never passes for Dew's: no accent, nothing like Dew Agent's colour, no Dew name.
  func testAPointIsPlainlyTheAgents() {
    XCTAssertEqual(UIPointing.colour(nil), .amaranth, "no colour: a fixed agent colour, not Dew's accent")
    XCTAssertEqual(UIPointing.colour(.hexflame), .amaranth, "hexflame is nearly Dew Agent's fig")
    XCTAssertEqual(UIPointing.colour(.sky), .sky)
    for name in ["Dew", "dew help", "Dew's Helper", LegacyNames.agentName, "Help", "  ", "DEW-assistant"] {
      XCTAssertEqual(UIPointing.shownName(name, isDewAgent: false), "An agent", name)
    }
    XCTAssertEqual(UIPointing.shownName("Claude Code", isDewAgent: false), "Claude Code")
    XCTAssertEqual(UIPointing.shownName("Dewey's bot", isDewAgent: false), "Dewey's bot", "a word, not a substring")
    XCTAssertEqual(UIPointing.shownName("Dew Agent", isDewAgent: true), "Dew Agent")
  }
}
