import XCTest
@testable import DewCore

/// `dew fill`'s fields, its keys, and how a value is split between keys and insertions (`DewFill`).
final class DewFillTests: XCTestCase {
  /// The page reads `keyCode` from the Windows key code: a character's own ASCII value is another key ("." is 46, Delete).
  func testCharactersGoAsTheirUSKeys() throws {
    let rows: [(Character, String, String, Int, Bool)] = [
      ("a", "a", "KeyA", 65, false), ("A", "A", "KeyA", 65, true), ("7", "7", "Digit7", 55, false),
      (".", ".", "Period", 190, false), ("-", "-", "Minus", 189, false), ("/", "/", "Slash", 191, false),
      (";", ";", "Semicolon", 186, false), ("(", "(", "Digit9", 57, true), ("_", "_", "Minus", 189, true),
      ("@", "@", "Digit2", 50, true), ("\"", "\"", "Quote", 222, true), (" ", " ", "Space", 32, false),
    ]
    for (character, key, code, keyCode, shift) in rows {
      let stroke = try XCTUnwrap(DewFill.stroke(for: character), "\(character)")
      XCTAssertEqual([stroke.key, stroke.code], [key, code], "\(character)")
      XCTAssertEqual(stroke.windowsVirtualKeyCode, keyCode, "\(character)")
      XCTAssertEqual(stroke.shift, shift, "\(character)")
    }
  }

  func testControlCharactersAndCharactersWithoutAKeyHaveNoStroke() {
    for character: Character in ["\n", "\r", "\t", "\r\n", "\u{1B}", "é", "日", "🎉", "€"] {
      XCTAssertNil(DewFill.stroke(for: character), "\(character.unicodeScalars.map { $0.value })")
    }
  }

  func testShortTextInAOneLineFieldGoesKeyByKey() {
    XCTAssertEqual(DewFill.plan("ab.", editor: .input), [.key("a"), .key("b"), .key(".")])
    // Graphemes with no key go on their own, never as keys, and a new line is never Return.
    XCTAssertEqual(DewFill.plan("a🎉\nb", editor: .input), [.key("a"), .insert("🎉"), .insert("\n"), .key("b")])
    XCTAssertEqual(DewFill.plan("x", editor: .widget), [.key("x")])
    let limit = String(repeating: "x", count: DewFill.keyByKeyLimit)
    XCTAssertEqual(DewFill.plan(limit, editor: .input).count, DewFill.keyByKeyLimit)
  }

  func testLongTextTextAreasAndEditableBoxesGoAtOnceWithTheLastCharacterAsAKey() {
    let long = String(repeating: "x", count: DewFill.keyByKeyLimit) + "y"
    XCTAssertEqual(DewFill.plan(long, editor: .input), [.insert(String(repeating: "x", count: DewFill.keyByKeyLimit)), .key("y")])
    XCTAssertEqual(DewFill.plan("one\ntwo", editor: .textarea), [.insert("one\ntw"), .key("o")])
    XCTAssertEqual(DewFill.plan("hi", editor: .editable), [.insert("h"), .key("i")])
    // A last character with no key, or a control character, goes with the rest.
    XCTAssertEqual(DewFill.plan("日本語", editor: .textarea), [.insert("日本語")])
    XCTAssertEqual(DewFill.plan("line\n", editor: .editable), [.insert("line\n")])
  }

  /// Pairs, in the order written; a word left over means every value after it would go to the wrong field.
  func testFieldsArePairsInOrder() throws {
    let fields = try DewFill.fields(["@9", "a b", "text=Country", "Norway", "#notes", ""])
    XCTAssertEqual(fields.map(\.target), ["@9", "text=Country", "#notes"])
    XCTAssertEqual(fields.map(\.value), ["a b", "Norway", ""])
    let refused: [([String], String)] = [([], "give each field"), (["@1"], "no pair"), (["@1", "a", "@2"], "no pair"), (["", "a"], "no name"),
                                         (["@x", "a"], "isn't a ref"), (["nan,1", "a"], "usable point"), (["@1", "a", "@1", "b"], "twice")]
    for (words, why) in refused {
      XCTAssertThrowsError(try DewFill.fields(words), "\(words)") { XCTAssertTrue("\($0)".contains(why), "\(words): \($0)") }
    }
  }

  /// A field's value is said only when the page script gave it (never a secret's).
  func testTheLineShowsAValueOnlyWhenGiven() {
    XCTAssertEqual(DewFill.line(field: "Phone", .modified, value: "(555) 010-4567"), #""Phone": the page changed it, it reads "(555) 010-4567""#)
    XCTAssertFalse(DewFill.line(field: "Password", .modified).contains("reads"))
    XCTAssertTrue(DewFill.line(field: "Name", .unchanged).contains("didn't take its value"))
  }
}
