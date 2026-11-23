import AppKit
import XCTest
@testable import DewCore

/// The member card's look: a fixed mascot, landscape and window per user id that never move (the expected rows were
/// computed outside Swift, with Python's hashlib, from the v4 rule: SHA-256 of salt + id, first eight bytes big-endian,
/// modulo the pool), Nibbles on a starry night in the arch without an id, and each mascot's pet name and words.
final class MemberMascotTests: XCTestCase {
  func testEachIdKeepsItsLook() {
    let rows: [(id: String?, mascot: String, landscape: MemberLandscape, window: MemberWindow)] = [
      (nil, "raccoon-cookie", .night, .arch),
      ("", "raccoon-cookie", .night, .arch),
      ("user_1", "raccoon-watermelon", .moon, .arch),
      ("a1b2c3d4-0000-4000-8000-000000000001", "raccoon-gift", .aurora, .arch),
      ("google-oauth2|1234567890", "raccoon-bike", .night, .arch),
      ("Ünïcode-ü", "raccoon-skateboard", .deep, .arch),
      ("42", "raccoon-telescope", .moon, .arch),
      // A new space thing, a kept one, and a raccoon on a daytime landscape.
      ("user_2", "starry-helmet", .galaxy, .arch),
      ("user_4", "crescent-star", .night, .arch),
      ("user_5", "raccoon-sushi", .dawn, .ticket),
      // The setup snapshots' accounts: Nibbles in the ticket, and in the arch.
      ("snapshot-member-177", "raccoon-cookie", .night, .ticket),
      ("snapshot-member-1469", "raccoon-cookie", .aurora, .arch),
    ]
    for row in rows {
      let look = MemberMascot.look(for: row.id)
      XCTAssertEqual(look, MemberLook(mascot: row.mascot, landscape: row.landscape, window: row.window), String(describing: row.id))
      XCTAssertEqual(MemberMascot.key(for: row.id), row.mascot)
    }
  }

  /// Over many ids: every mascot and both windows turn up, space things only ever get the six night and space
  /// landscapes, and raccoons get all eight.
  func testSpaceThingsStayInSpace() {
    var mascots = Set<String>(), windows = Set<MemberWindow>()
    var landscapes: [Bool: Set<MemberLandscape>] = [true: [], false: []]
    for n in 0..<10_000 {
      let look = MemberMascot.look(for: "member-test-\(n)")
      mascots.insert(look.mascot)
      windows.insert(look.window)
      landscapes[MemberMascot.isSpace(look.mascot), default: []].insert(look.landscape)
    }
    XCTAssertEqual(mascots, Set(MemberMascot.keys))
    XCTAssertEqual(windows, Set(MemberWindow.allCases))
    XCTAssertEqual(landscapes[true], [.night, .aurora, .nebula, .moon, .deep, .galaxy])
    XCTAssertEqual(landscapes[false], Set(MemberLandscape.allCases))
  }

  func testEachMascotHasItsWords() {
    XCTAssertEqual(MemberMascot.raccoons.count, 81)
    XCTAssertEqual(MemberMascot.space.count, 81)
    XCTAssertEqual(Set(MemberMascot.keys).count, 162)
    XCTAssertEqual(Set(MemberMascot.all.map { $0.name.lowercased() }).count, 162, "pet names are unique")
    for mascot in MemberMascot.all {
      // The tag's pixel font: one short word of plain letters.
      XCTAssert((1...10).contains(mascot.name.count) && mascot.name.allSatisfy { $0.isASCII && $0.isLetter }, mascot.name)
      XCTAssertFalse(mascot.description.isEmpty, mascot.key)
    }
    XCTAssertEqual(MemberMascot.name("raccoon-cookie"), "Nibbles")
    XCTAssertEqual(MemberMascot.accessibilityLabel("raccoon-cookie"), "Nibbles, raccoon with a cookie")
    XCTAssertEqual(MemberMascot.accessibilityLabel("ringed-planet"), "Bonbon, ringed planet")
  }

  /// The name: whole at 42 pt when it fits the window's width; a long one breaks at a space, or a long single word
  /// (an email's name part) after its last ".", "_" or "-" or anywhere, into two lines of one size that both stay
  /// inside the window's right edge, never under 0.6x ("Montgomery" ran past it; review: one long word
  /// was cut off with "…").
  func testTheNameKeepsOneSizeInsideTheWindowsWidth() throws {
    XCTAssertEqual(MemberCard.nameLayout("Ava").lines, ["Ava"])
    XCTAssertEqual(MemberCard.nameLayout("Ava").size, MemberCard.nameSize)
    let font = try XCTUnwrap(NSFont(name: DewFont.brandPostScriptName(for: .heavy), size: MemberCard.nameSize))
    let rows: [(name: String, joined: String)] = [
      ("Mascot Tester", " "), ("Alexandria Montgomery", " "), ("Maria del Carmen Fernández", " "),
      ("alexandria.montgomery", ""), ("john.appleseed.2024", ""), ("Wolfeschlegelsteinhausen", ""),
      ("j.montgomeryfitzgerald", ""), ("anna_wolfeschlegelsteinhausen", ""),
    ]
    for row in rows {
      let layout = MemberCard.nameLayout(row.name)
      XCTAssertEqual(layout.lines.joined(separator: row.joined), row.name)
      XCTAssertLessThanOrEqual(layout.lines.count, 2, row.name)
      XCTAssertGreaterThanOrEqual(layout.size, (MemberCard.nameSize * 0.6).rounded(), row.name)
      let scaled = try XCTUnwrap(NSFont(name: font.fontName, size: layout.size))
      for line in layout.lines {
        let width = (line as NSString).size(withAttributes: [.font: scaled, .kern: MemberCard.nameTracking]).width
        XCTAssertLessThanOrEqual(width, MemberCard.window.width, "\(row.name): \(line)")
      }
    }
    XCTAssertEqual(MemberCard.nameLayout("Alexandria Montgomery").lines, ["Alexandria", "Montgomery"])
    XCTAssertEqual(MemberCard.nameLayout("alexandria.montgomery").lines, ["alexandria.", "montgomery"])
  }

  /// Share and download's picture: 512 × 848 px in each look, the card itself solid, its notched corners clear.
  @MainActor func testTheCardsPictureIsSolidWithClearNotches() throws {
    for dark in [false, true] {
      let png = try XCTUnwrap(MemberCard.png(name: "Ada", memberSince: Date(timeIntervalSince1970: 1_790_000_000),
                                             look: MemberMascot.look(for: nil), dark: dark, logo: nil))
      let rep = try XCTUnwrap(NSBitmapImageRep(data: png))
      XCTAssertEqual(rep.pixelsWide, 512)
      XCTAssertEqual(rep.pixelsHigh, 848)
      // 144 dpi: it pastes at the card's own size.
      XCTAssertEqual(rep.size, MemberCard.size)
      // The card's fill itself (right of the window, clear of everything on it), not something drawn on it.
      XCTAssertEqual(rep.colorAt(x: 500, y: 40)?.alphaComponent ?? 0, 1, accuracy: 0.01, "solid, dark \(dark)")
      XCTAssertEqual(rep.colorAt(x: 1, y: 1)?.alphaComponent ?? 1, 0, accuracy: 0.01, "a clear notch, dark \(dark)")
    }
  }

  /// Its file: no "/" or ":" in the name, and a taken name gets " (2)".
  func testTheCardsFileName() throws {
    XCTAssertEqual(MemberCard.fileName(for: "Ana/Bo: C"), "Ana-Bo- C's Dew member card.png")
    XCTAssertEqual(MemberCard.fileName(for: "..hidden"), "hidden's Dew member card.png")
    XCTAssertEqual(MemberCard.fileName(for: " .x"), "x's Dew member card.png")
    XCTAssertEqual(MemberCard.fileName(for: ".."), "My Dew member card.png")
    XCTAssertLessThanOrEqual(MemberCard.fileName(for: String(repeating: "👨‍👩‍👧‍👦", count: 100)).utf8.count, 255)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let name = MemberCard.fileName(for: "Ana")
    XCTAssertEqual(MemberCard.freeURL(in: folder, fileName: name).lastPathComponent, name)
    try Data().write(to: folder.appendingPathComponent(name))
    XCTAssertEqual(MemberCard.freeURL(in: folder, fileName: name).lastPathComponent, "Ana's Dew member card (2).png")
  }

  /// The card's name, on Welcome and in Settings › Account: the profile's name, else the email before "@", else "friend".
  func testTheCardsName() {
    let rows: [(profile: DewAccount.Profile?, name: String)] = [
      (DewAccount.Profile(email: "ada@example.com", name: " Ada Rowan "), "Ada Rowan"),
      (DewAccount.Profile(email: "ada@example.com", name: "  "), "ada"),
      (nil, "friend"),
    ]
    for row in rows { XCTAssertEqual(MemberCard.name(for: row.profile), row.name) }
  }
}
