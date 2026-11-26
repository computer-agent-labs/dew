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
}
