import XCTest
@testable import DewCore

/// `dew type`'s keys and how text is split between keys and insertions (`DewTyping`).
final class DewTypingTests: XCTestCase {
  /// The page reads `keyCode` from the Windows key code: a character's own ASCII value is another key ("." is 46, Delete).
  func testCharactersGoAsTheirUSKeys() throws {
    let rows: [(Character, String, String, Int, Bool)] = [
      ("a", "a", "KeyA", 65, false), ("A", "A", "KeyA", 65, true), ("7", "7", "Digit7", 55, false),
      (".", ".", "Period", 190, false), ("-", "-", "Minus", 189, false), ("/", "/", "Slash", 191, false),
      (";", ";", "Semicolon", 186, false), ("(", "(", "Digit9", 57, true), ("_", "_", "Minus", 189, true),
      ("@", "@", "Digit2", 50, true), ("\"", "\"", "Quote", 222, true), (" ", " ", "Space", 32, false),
    ]
    for (character, key, code, keyCode, shift) in rows {
      let stroke = try XCTUnwrap(DewTyping.stroke(for: character), "\(character)")
      XCTAssertEqual([stroke.key, stroke.code], [key, code], "\(character)")
      XCTAssertEqual(stroke.windowsVirtualKeyCode, keyCode, "\(character)")
      XCTAssertEqual(stroke.shift, shift, "\(character)")
    }
    XCTAssertEqual(DewTyping.shifted("1"), "!")
    XCTAssertEqual(DewTyping.shifted("é"), "é")
  }

  func testControlCharactersAndCharactersWithoutAKeyHaveNoStroke() {
    for character: Character in ["\n", "\r", "\t", "\r\n", "\u{1B}", "é", "日", "🎉", "€"] {
      XCTAssertNil(DewTyping.stroke(for: character), "\(character.unicodeScalars.map { $0.value })")
    }
  }

  func testShortTextInAOneLineFieldGoesKeyByKey() {
    XCTAssertEqual(DewTyping.plan("ab.", editor: .input, mode: .auto), [.key("a"), .key("b"), .key(".")])
    // Graphemes with no key go on their own, never as keys, and a new line is never Return.
    XCTAssertEqual(DewTyping.plan("a🎉\nb", editor: .input, mode: .auto), [.key("a"), .insert("🎉"), .insert("\n"), .key("b")])
    XCTAssertEqual(DewTyping.plan("x", editor: .widget, mode: .auto), [.key("x")])
    let limit = String(repeating: "x", count: DewTyping.keyByKeyLimit)
    XCTAssertEqual(DewTyping.plan(limit, editor: .input, mode: .auto).count, DewTyping.keyByKeyLimit)
  }

  func testLongTextTextAreasAndEditableBoxesGoAtOnceWithTheLastCharacterAsAKey() {
    let long = String(repeating: "x", count: DewTyping.keyByKeyLimit) + "y"
    XCTAssertEqual(DewTyping.plan(long, editor: .input, mode: .auto), [.insert(String(repeating: "x", count: DewTyping.keyByKeyLimit)), .key("y")])
    XCTAssertEqual(DewTyping.plan("one\ntwo", editor: .textarea, mode: .auto), [.insert("one\ntw"), .key("o")])
    XCTAssertEqual(DewTyping.plan("hi", editor: .editable, mode: .auto), [.insert("h"), .key("i")])
    // Another site's frame: one insertion, as Dew can't follow the focus inside it from key to key.
    XCTAssertEqual(DewTyping.plan("ab", editor: .frame, mode: .auto), [.insert("ab")])
    // A last character with no key, or a control character, goes with the rest.
    XCTAssertEqual(DewTyping.plan("日本語", editor: .textarea, mode: .auto), [.insert("日本語")])
    XCTAssertEqual(DewTyping.plan("line\n", editor: .editable, mode: .auto), [.insert("line\n")])
  }

  func testKeysAndPasteForceTheirWay() {
    XCTAssertEqual(DewTyping.plan("a\tb", editor: .textarea, mode: .keys), [.key("a"), .insert("\t"), .key("b")])
    XCTAssertEqual(DewTyping.plan("abc", editor: .input, mode: .paste), [.insert("abc")])
    XCTAssertEqual(DewTyping.plan("", editor: .input, mode: .auto), [])
  }

  /// A field's value is said only when the page script gave it (never a secret's).
  func testReadBackShowsAValueOnlyWhenGiven() {
    XCTAssertTrue(DewTyping.summary(typed: 10, field: "Phone", readBack: .modified, value: "(555) 123-4567").contains("(555) 123-4567"))
    XCTAssertFalse(DewTyping.summary(typed: 1, field: "Password", readBack: .modified).contains("reads"))
  }
}
