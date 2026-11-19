import XCTest
@testable import DewCore

/// The icon pickers' emoji search over the bundled `SidebarEmojis.tsv` (Unicode's Emoji 15.1 list with CLDR 49's English
/// names and keywords, made by `scripts/generate-sidebar-emojis.py`), and its word-start matching.
final class EmojiSearchTests: XCTestCase {
  static let rows: [EmojiSearch.Row] = {
    // This file is Tests/DewCoreTests/UI/EmojiSearchTests.swift.
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let tsv = root.appendingPathComponent("Sources/DewApp/Sidebar/Rows/Resources/SidebarEmojis.tsv")
    return EmojiSearch.rows(tsv: (try? String(contentsOf: tsv, encoding: .utf8)) ?? "")
  }()

  func found(_ query: String) -> [String] { EmojiSearch.search(Self.rows, query: query).map(\.emoji) }

  func testTableIsTheWholeEmojiList() {
    XCTAssertEqual(Self.rows.count, 1902, "every Emoji 15.1 emoji without a skin tone, plus the four hair styles")
    XCTAssertEqual(Set(Self.rows.map(\.emoji)).count, Self.rows.count, "each emoji once")
    XCTAssertEqual(Self.rows.first?.emoji, "😀")
    XCTAssertEqual(Self.rows.last?.emoji, "🏴󠁧󠁢󠁷󠁬󠁳󠁿")
    XCTAssertEqual(Self.rows.filter { $0.group == 2 }.map(\.emoji), ["🦰", "🦱", "🦳", "🦲"])
    XCTAssert(Self.rows.allSatisfy { (0...9).contains($0.group) })
    // A few have only their name in CLDR (⛲ "fountain", 📎 "paperclip").
    for row in Self.rows { XCTAssertFalse(row.words.isEmpty, "\(row.emoji) has a name") }
  }

  func testCommonQueriesFindTheirEmoji() {
    let expected: [String: [String]] = [
      "happy": ["😀", "😃", "😄", "😂", "🥳"],
      "yay": ["😃", "👏"],
      "lol": ["😂", "🤣"],
      "heart": ["❤️", "💔", "🥰", "😍"],
      "party": ["🥳", "🎉", "🎊"],
      "thumbs": ["👍", "👎"],
      "dog": ["🐶", "🐕", "🦮", "🐩"],
      "fire": ["🔥", "🚒", "🧯"],
      "flag": ["🏁", "🚩", "🇯🇵", "🇺🇸", "🏳️‍🌈"],
      "japan": ["🇯🇵", "🗾"],
      "united states": ["🇺🇸"],
      "cat": ["🐱", "🐈", "😺"],
      "ok": ["👌", "🆗"],
      "coffee": ["☕"],
      "code": ["🧑‍💻"],
      "rocket": ["🚀"],
      "red heart": ["❤️"],
    ]
    for (query, emoji) in expected {
      let results = found(query)
      for e in emoji { XCTAssert(results.contains(e), "\"\(query)\" finds \(e): \(results.joined())") }
    }
  }

  /// Word starts, not substrings: CLDR's keywords carry "unhappy", "education", "broken".
  func testWordsMatchFromTheirStart() {
    XCTAssertFalse(found("happy").contains("😢"), "not through \"unhappy\"")
    XCTAssertFalse(found("cat").contains("🎓"), "not through \"education\"")
    XCTAssertFalse(found("ok").contains("💔"), "not through \"broken\"")
    XCTAssert(found("thu").contains("👍"), "a word typed so far matches")
    XCTAssert(found("HEART").contains("❤️"), "case doesn't matter")
    XCTAssertEqual(found("flag japan"), ["🎌", "🇯🇵"], "every word typed has to match (🎌's keywords: flags, japanese)")
    XCTAssertEqual(found("  dog  "), found("dog"))
  }

  func testEmojiItselfAndEmptyQuery() {
    XCTAssertEqual(found("🐶"), ["🐶"])
    XCTAssertEqual(found("❤️"), ["❤️"])
    XCTAssertEqual(found(""), [])
    XCTAssertEqual(found("   "), [])
    XCTAssertEqual(found("zzqx"), [])
  }

  /// Keycaps "#" and "*" have no letters to start a word with ("keycap: #"): such a query matches anywhere.
  func testQueryWithoutLettersMatchesAnywhere() {
    XCTAssertEqual(found("#"), ["#️⃣"])
    XCTAssert(found("*").contains("*️⃣"), found("*").joined())
    XCTAssert(found("+").contains("➕"), found("+").joined())
    XCTAssert(found("1").contains("1️⃣"), "digits are words: \(found("1").joined())")
  }

  /// A pasted emoji finds itself without its emoji-style selector, and with a skin tone its base.
  func testPastedEmojiVariants() {
    XCTAssertEqual(found("❤"), ["❤️"], "no U+FE0F")
    XCTAssertEqual(found("❤️"), ["❤️"])
    XCTAssertEqual(found("👍🏽"), ["👍"], "skin tone")
    XCTAssertEqual(found("🧑🏿‍💻"), ["🧑‍💻"], "skin tone inside a sequence")
    XCTAssertEqual(found("☺"), ["☺️"])
    XCTAssertEqual(found("1️⃣"), ["1️⃣"], "a keycap, not every emoji with a word starting \"1\"")
    XCTAssertEqual(found("#️⃣"), ["#️⃣"])
  }

  func testAccentsAreIgnored() {
    XCTAssertEqual(found("cote"), ["🇨🇮"])
    XCTAssertEqual(found("turkiye"), ["🇹🇷"])
    XCTAssertEqual(found("sao tome"), ["🇸🇹"])
    XCTAssertEqual(found("reunion"), ["🇷🇪"])
    XCTAssertEqual(found("gyoza"), ["🥟"])
    XCTAssert(found("crepe").contains("🥞"))
    XCTAssert(found("piñata").contains("🪅"), "an accent typed still matches")
    XCTAssertEqual(found("Côte"), ["🇨🇮"])
  }

  func testWordsSplitAtPunctuation() {
    XCTAssertEqual(EmojiSearch.words("flag: Japan flag"), ["flag", "japan", "flag"])
    XCTAssertEqual(EmojiSearch.words("woman’s hat"), EmojiSearch.words("woman's hat"))
    XCTAssertEqual(EmojiSearch.words("flag: Côte d’Ivoire"), ["flag", "cote", "d", "ivoire"])
    let parsed = EmojiSearch.rows(tsv: "😀\t0\t😀 grinning face\nbad line\n🐶\tx\tdog")
    XCTAssertEqual(parsed.map(\.emoji), ["😀"])
    XCTAssertEqual(parsed.first?.words, ["grinning", "face"], "the leading emoji isn't a keyword")
    XCTAssertEqual(parsed.first?.text, "grinning face")
  }
}
