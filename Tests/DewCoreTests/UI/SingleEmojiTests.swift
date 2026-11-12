import XCTest
@testable import DewCore

/// `String.isSingleEmoji`, the check an icon string goes through: Dew Agent's workspace emoji, a workspace's or folder's
/// icon, an Arc space's icon on import. Workspace naming's eval found ⌨️ refused in every run: a text-style base below
/// U+238C with U+FE0F after it passed neither of the old tests.
final class SingleEmojiTests: XCTestCase {
  func testEmojiShownAsEmojiByDefault() {
    for icon in ["🥔", "⛩️", "⛩", "🍁", "🇪🇸", "👩‍💻", "🏕️", "🧘", "☺️"] {
      XCTAssertTrue(icon.isSingleEmoji, icon)
    }
  }

  func testTextStyleBaseAskedForAsEmoji() {
    for icon in ["⌨️", "©️", "®️", "‼️", "↔️", "™️", "⏏️", "1️⃣", "#️⃣", "*️⃣"] {
      XCTAssertTrue(icon.isSingleEmoji, icon)
    }
  }

  func testTextAndTextStyleCharactersRefused() {
    for icon in ["a", "1", "#", "⌨", "©", "™", "1\u{FE0F}", "#\u{FE0F}", "\u{FE0F}", "", "ab", "star.fill"] {
      XCTAssertFalse(icon.isSingleEmoji, icon)
    }
  }

  func testMoreThanOneEmojiRefused() {
    for icon in ["🥔🥔", "⌨️⌨️", "⌨️a", "🍁 "] {
      XCTAssertFalse(icon.isSingleEmoji, icon)
    }
  }

  /// ⛩️'s UTF-8 bytes read as Thai (TIS-620), as a model once sent it in an eval.
  func testMojibakeRefused() {
    XCTAssertFalse("โ›ฉ๏ธ".isSingleEmoji)
  }

  func testIconKindAndArcImportUseTheSameRule() {
    XCTAssertEqual(IconTextKind.classify("⌨️"), .emoji("⌨️"))
    XCTAssertTrue(IconTextKind.isSingleEmoji("©️"))
    XCTAssertEqual(ArcSidebarParser.validIcon("⌨️"), "⌨️")
  }
}
