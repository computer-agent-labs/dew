import AppKit
import XCTest
@testable import DewCore

/// Every key cap draws a key from `KeyGlyph`: a saved name like "arrow.right" is a right arrow, never the words.
@MainActor
final class KeyGlyphTests: XCTestCase {
  func testArrowsAreArrowIconsNotChevronsOrNames() {
    for token in ["arrow.right", "\u{F703}", "→"] { XCTAssertEqual(KeyGlyph.face(for: token), .symbol("arrow.right"), token) }
    for token in ["arrow.left", "\u{F702}", "←"] { XCTAssertEqual(KeyGlyph.face(for: token), .symbol("arrow.left"), token) }
    for token in ["arrow.up", "\u{F700}", "↑"] { XCTAssertEqual(KeyGlyph.face(for: token), .symbol("arrow.up"), token) }
    for token in ["arrow.down", "\u{F701}", "↓"] { XCTAssertEqual(KeyGlyph.face(for: token), .symbol("arrow.down"), token) }
  }

  func testAngleBracketKeysAreTheirCharactersNotChevrons() {
    XCTAssertEqual(KeyGlyph.face(for: ">"), .text(">"))
    XCTAssertEqual(KeyGlyph.face(for: "<"), .text("<"))
  }

  func testModifiersAndEditingKeysAreTheirIcons() {
    XCTAssertEqual(KeyGlyph.face(for: "command"), .symbol("command"))
    XCTAssertEqual(KeyGlyph.face(for: "⌘"), .symbol("command"))
    XCTAssertEqual(KeyGlyph.face(for: "option"), .symbol("option"))
    XCTAssertEqual(KeyGlyph.face(for: "shift"), .symbol("shift"))
    XCTAssertEqual(KeyGlyph.face(for: "control"), .symbol("control"))
    XCTAssertEqual(KeyGlyph.face(for: "function"), .symbol("globe"))
    XCTAssertEqual(KeyGlyph.face(for: "return"), .symbol("return"))
    XCTAssertEqual(KeyGlyph.face(for: "\r"), .symbol("return"))
    XCTAssertEqual(KeyGlyph.face(for: "delete"), .symbol("delete.left"))
    XCTAssertEqual(KeyGlyph.face(for: "\u{7F}"), .symbol("delete.left"))
    XCTAssertEqual(KeyGlyph.face(for: "deleteForward"), .symbol("delete.right"))
  }

  func testKeysAMacLabelsWithAWordAreWords() {
    XCTAssertEqual(KeyGlyph.face(for: "space"), .text("space"))
    XCTAssertEqual(KeyGlyph.face(for: " "), .text("space"))
    XCTAssertEqual(KeyGlyph.face(for: "tab"), .text("tab"))
    XCTAssertEqual(KeyGlyph.face(for: "\t"), .text("tab"))
    XCTAssertEqual(KeyGlyph.face(for: "escape"), .text("esc"))
    XCTAssertEqual(KeyGlyph.face(for: "esc"), .text("esc"))
  }

  func testPageKeysAreSFSymbolsLikeTheOtherKeyIcons() {
    XCTAssertEqual(KeyGlyph.face(for: "pageUp"), .symbol("arrow.up.to.line"))
    XCTAssertEqual(KeyGlyph.face(for: "pageDown"), .symbol("arrow.down.to.line"))
    XCTAssertEqual(KeyGlyph.face(for: "home"), .symbol("arrow.up.left"))
    XCTAssertEqual(KeyGlyph.face(for: "end"), .symbol("arrow.down.right"))
    XCTAssertEqual(KeyGlyph.face(for: "clear"), .symbol("clear"))
  }

  func testEveryIconIsARealSFSymbol() {
    for name in KeyGlyph.symbolNames {
      XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
    }
  }

  func testLettersAreUpperCaseAndEverySavedTokenHasAFace() {
    XCTAssertEqual(KeyGlyph.face(for: "k"), .text("K"))
    XCTAssertEqual(KeyGlyph.face(for: "1"), .text("1"))
    // Every key the app saves draws an icon or a short glyph, never its token name.
    let keys: [ShortcutKey] = ShortcutKey.arrowKeys + [.space, .escape, .return, .delete, .deleteForward, .tab, .pageUp,
                                                       .pageDown, .home, .end, .clear]
    for key in keys {
      switch KeyGlyph.face(for: key.string) {
      case .symbol(let name): XCTAssertTrue(KeyGlyph.symbolNames.contains(name), key.string)
      case .text(let text): XCTAssertTrue(KeyGlyph.words.contains(text), "\(key.string) drew \(text)")
      }
      XCTAssertEqual(KeyGlyph.face(for: key.string), KeyGlyph.face(for: String(key.character)), key.string)
    }
  }

  func testMenuTextWritesOutPageKeys() {
    XCTAssertEqual(Shortcut(.pageDown, .option).glyphDescription, "⌥Page Down")
    XCTAssertEqual(Shortcut(.deleteForward).glyphDescription, "⌦")
    XCTAssertEqual(Shortcut(.rightArrow, .command).glyphDescription, "⌘→")
  }
}
