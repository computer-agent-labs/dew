import XCTest
@testable import DewCore

/// The Welcome card's mascot: a fixed pick per user id that never moves (the expected keys were computed outside Swift
/// from the rule: SHA-256 of "member-mascot-v2:" + id, first eight bytes big-endian, modulo 100), the raccoon with a
/// cookie without an id, and the words under the name.
final class MemberMascotTests: XCTestCase {
  func testEachIdKeepsItsMascot() {
    let rows: [(id: String?, key: String)] = [
      (nil, "raccoon-cookie"),
      ("", "raccoon-cookie"),
      ("user_1", "orbits"),
      ("a1b2c3d4-0000-4000-8000-000000000001", "raccoon-candle"),
      ("google-oauth2|1234567890", "meteor"),
      ("Ünïcode-ü", "raccoon-flower"),
      ("42", "raccoon-noodles"),
      // The setup snapshots' account.
      ("snapshot-member-575", "raccoon-cookie"),
    ]
    for row in rows {
      XCTAssertEqual(MemberMascot.key(for: row.id), row.key, String(describing: row.id))
    }
  }

  func testEachMascotHasItsWords() {
    XCTAssertEqual(MemberMascot.name("raccoon-coffee"), "Raccoon with a coffee")
    XCTAssertEqual(MemberMascot.name("ringed-planet"), "Ringed planet")
    XCTAssertFalse(MemberMascot.all.contains { $0.name.isEmpty })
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
