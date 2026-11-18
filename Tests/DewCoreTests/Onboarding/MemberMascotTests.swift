import XCTest
@testable import DewCore

/// The Welcome card's mascot: a fixed pick per user id that never moves (the expected keys were computed outside Swift
/// from the rule: SHA-256 of "member-mascot-v1:" + id, first eight bytes big-endian, modulo 100), and the raccoon
/// without an id.
final class MemberMascotTests: XCTestCase {
  func testEachIdKeepsItsMascot() {
    let rows: [(id: String?, key: String)] = [
      (nil, "raccoon"),
      ("", "raccoon"),
      ("user_1", "red-panda-dumpling"),
      ("a1b2c3d4-0000-4000-8000-000000000001", "walrus-tea"),
      ("google-oauth2|1234567890", "bat-moon"),
      ("Ünïcode-ü", "lightning"),
      ("42", "polar-bear-snowball"),
      // The setup snapshots' account.
      ("snapshot-member-52", "raccoon"),
    ]
    for row in rows {
      XCTAssertEqual(MemberMascot.key(for: row.id), row.key, String(describing: row.id))
    }
  }
}
