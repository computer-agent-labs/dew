import XCTest
@testable import DewCore

/// `.text` keys as one tight line (`KeycapView.textGlyphs`): what toasts, the side panel and Settings › Shortcuts read.
@MainActor
final class KeycapTextTests: XCTestCase {
  func testSingleKeyProfileShowsTheLetter() {
    XCTAssertEqual(KeycapView.textGlyphs(["z"]), [.text("Z")])
  }

  func testModifiersAndArrowsAreCharactersInTheLettersFont() {
    XCTAssertEqual(KeycapView.textGlyphs(["option", "e"]), [.text("⌥"), .text("E")])
    XCTAssertEqual(KeycapView.textGlyphs(["command", "["]), [.text("⌘"), .text("[")])
    XCTAssertEqual(KeycapView.textGlyphs(["control", "function", "x"]), [.text("fn"), .text("⌃"), .text("X")])
    XCTAssertEqual(KeycapView.textGlyphs(["command", "click"]), [.text("⌘"), .symbol("cursorarrow.rays")], "no character for a click")
  }

  func testNamedKeysAreWordsSetOffByThinSpaces() {
    XCTAssertEqual(KeycapView.textGlyphs(["option", "space"]), [.text("⌥"), .text("\u{2009}space")])
    XCTAssertEqual(KeycapView.textGlyphs(["space"]), [.text("space")], "alone: no space around it")
    XCTAssertEqual(KeycapView.textGlyphs(["esc"]), [.text("esc")])
    XCTAssertEqual(KeycapView.textGlyphs(["escape"]), [.text("esc")])
    XCTAssertEqual(KeycapView.textGlyphs(["tab", "k"]), [.text("tab\u{2009}"), .text("K")])
  }

  func testShiftIsItsSymbol() {
    XCTAssertEqual(KeycapView.textGlyphs(["shift", "space"]), [.text("⇧"), .text("\u{2009}space")])
    XCTAssertEqual(KeycapView.textGlyphs(["shift", "arrow.right"]), [.text("⇧"), .text("→")])
    XCTAssertEqual(KeycapView.textGlyphs(["shift", "command", "k"]), [.text("⇧"), .text("⌘"), .text("K")])
  }

  func testModifiersInMenuOrderKeyLast() {
    XCTAssertEqual(KeycapView.textGlyphs(["command", "option", "arrow.left"]), [.text("⌥"), .text("⌘"), .text("←")])
    XCTAssertEqual(KeycapView.textGlyphs(["command", "/"]), [.text("⌘"), .text("/")])
  }

  func testVoiceOverSaysTheKeysNames() {
    XCTAssertEqual(KeycapView.spokenKeys(["option", "e"]), "option E")
    XCTAssertEqual(KeycapView.spokenKeys(["command", "option", "arrow.left"]), "option command left arrow")
    XCTAssertEqual(KeycapView.spokenKeys(["shift", "space"]), "shift space")
    XCTAssertEqual(KeycapView.spokenKeys(["command", "+"]), "command +")
  }
}
