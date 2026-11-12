import XCTest
@testable import DewCore

/// `.text` keys as one tight line (`KeycapView.textGlyphs`): what toasts, the side panel and Settings › Shortcuts read.
@MainActor
final class KeycapTextTests: XCTestCase {
  func testSingleKeyProfileShowsTheLetter() {
    XCTAssertEqual(KeycapView.textGlyphs(["z"]), [.text("Z")])
  }

  func testShiftIsASymbolAndNamedKeysAWordAfterAThinSpace() {
    XCTAssertEqual(KeycapView.textGlyphs(["shift", "space"]), [.symbol("shift"), .text("\u{2009}space")])
    XCTAssertEqual(KeycapView.textGlyphs(["space"]), [.text("space")], "first key: no space before it")
    XCTAssertEqual(KeycapView.textGlyphs(["command", "["]), [.symbol("command"), .text("[")])
  }

  func testModifiersInMenuOrderKeyLast() {
    XCTAssertEqual(KeycapView.textGlyphs(["command", "option", "arrow.left"]),
                   [.symbol("option"), .symbol("command"), .symbol("arrow.left")])
    XCTAssertEqual(KeycapView.textGlyphs(["shift", "command", "k"]), [.symbol("shift"), .symbol("command"), .text("K")])
    XCTAssertEqual(KeycapView.textGlyphs(["command", "/"]), [.symbol("command"), .text("/")])
  }
}
