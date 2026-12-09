import XCTest
@testable import DewCore

/// A page's title is drawn on one line everywhere it shows (the title bar's pill, a mini-window's, the sidebar's rows,
/// the window's title, the hover card): line breaks in it read as spaces.
@MainActor
final class PageTitleLineTests: XCTestCase {
  func testLineBreaksInATitleReadAsSpaces() {
    let rows: [(title: String, shown: String)] = [
      ("Line\nbreaks\nhere", "Line breaks here"),
      ("Inbox\r\n(3)", "Inbox (3)"),
      ("Inbox\r(3)", "Inbox (3)"),
      ("  Order   \n\n  shipped  ", "Order shipped"),
      ("A\u{0B}B\u{0C}C", "A B C"),
      ("A\u{2028}B\u{2029}C\u{85}D", "A B C D"),
      ("Tabs\tand  spaces stay", "Tabs\tand  spaces stay"),
    ]
    for row in rows {
      let tab = BrowserTab(url: URL(string: "https://example.com/page?q=1")!, title: row.title)
      XCTAssertEqual(tab.userFacingTitle, row.shown, row.title.debugDescription)
      XCTAssertEqual(tab.drawnTitle, row.shown, row.title.debugDescription)
      XCTAssertEqual(tab.titleForTabRow, row.shown, row.title.debugDescription)
      XCTAssertEqual(tab.titleForWindow, row.shown, row.title.debugDescription)
    }
  }

  func testANameOnlyOfLineBreaksFallsBackToTheAddress() {
    let tab = BrowserTab(url: URL(string: "https://example.com/page")!, title: "\n\r\n")
    XCTAssertNil(tab.userFacingTitle)
    XCTAssertEqual(tab.titleForTabRow, "example.com")
  }

  func testTheNameThePersonGaveIsOneLineToo() {
    let tab = BrowserTab(url: URL(string: "https://example.com/")!, title: "Example")
    tab.overriddenTitle = "My\nshop"
    XCTAssertEqual(tab.drawnTitle, "My shop")
  }
}
