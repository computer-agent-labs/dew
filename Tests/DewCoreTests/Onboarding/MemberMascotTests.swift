import AppKit
import XCTest
@testable import DewCore

/// The Welcome card's mascot: a fixed pick per user id that never moves (the expected keys were computed outside Swift
/// from the rule: SHA-256 of "member-mascot-v3:" + id, first eight bytes big-endian, modulo 94), Nibbles (the raccoon
/// with a cookie) without an id, and its pet name and accessibility words.
final class MemberMascotTests: XCTestCase {
  func testEachIdKeepsItsMascot() {
    let rows: [(id: String?, key: String)] = [
      (nil, "raccoon-cookie"),
      ("", "raccoon-cookie"),
      ("user_1", "raccoon-tea"),
      ("a1b2c3d4-0000-4000-8000-000000000001", "constellation"),
      ("google-oauth2|1234567890", "raccoon-magnifier"),
      ("Ünïcode-ü", "raccoon-acorn"),
      ("42", "raccoon-paper-plane"),
      // The setup snapshots' account.
      ("snapshot-member-142", "raccoon-cookie"),
    ]
    for row in rows {
      XCTAssertEqual(MemberMascot.key(for: row.id), row.key, String(describing: row.id))
    }
  }

  func testEachMascotHasItsWords() {
    XCTAssertEqual(MemberMascot.name("raccoon-cookie"), "Nibbles")
    XCTAssertEqual(MemberMascot.accessibilityLabel("raccoon-cookie"), "Nibbles, raccoon with a cookie")
    XCTAssertEqual(MemberMascot.accessibilityLabel("ringed-planet"), "Bonbon, ringed planet")
    // Settings › Account's sentence: its article too.
    XCTAssertEqual(MemberMascot.whatItIs("raccoon-cookie"), "a raccoon with a cookie")
    XCTAssertEqual(MemberMascot.whatItIs("eclipse"), "an eclipse")
    XCTAssertEqual(MemberMascot.whatItIs("little-earth"), "a little Earth")
    XCTAssertFalse(MemberMascot.all.contains { $0.name.isEmpty || $0.description.isEmpty })
  }

  /// The pet-name box lines up with each mascot's own feet: every art is found in its pixels, its bottom in the lower
  /// part of its canvas and its feet inside it (a failed read would put the box at the canvas's corner).
  func testEveryMascotsFeetAreFound() {
    for key in MemberMascot.keys {
      let art = MemberMascotArt.geometry(key)
      XCTAssertNotEqual(art, MemberMascotArt.whole, key)
      XCTAssert((0.6...1).contains(art.bottom), "\(key) bottom \(art.bottom)")
      let feet = art.left(from: art.bottom - 0.13, to: art.bottom)
      XCTAssert((0..<0.9).contains(feet), "\(key) feet from \(feet)")
    }
  }

  /// It never covers the art: with each mascot's own pet name (about 9 pt a letter in its pixel font, plus the box's 22 pt
  /// of padding and border), the box ends at least 8 pt left of the art across its height, its bottom on the art's.
  func testThePetNameBoxNeverCoversItsMascot() {
    for mascot in MemberMascot.all {
      let art = MemberMascotArt.geometry(mascot.key)
      let box = CGSize(width: CGFloat(mascot.name.count) * 9 + 22, height: 30)
      for extra: CGFloat in [0, 30] {
        let side = MemberCardLayout.mascotSide - extra
        let place = MemberCardLayout.place(art: art, side: side, extra: extra, box: box)
        let artLeft = place.mascot.x + side * art.left(from: (side * art.bottom - box.height) / side, to: art.bottom)
        XCTAssertLessThanOrEqual(place.box.x + box.width + 8, artLeft + 0.5, "\(mascot.key) (\(mascot.name)), extra \(extra)")
        XCTAssertEqual(place.box.y + box.height, place.mascot.y + side * art.bottom, accuracy: 0.5, mascot.key)
      }
    }
  }

  /// Share and download's picture: 512 × 808 px in each look, the card itself solid, its notched corners clear.
  @MainActor func testTheCardsPictureIsSolidWithClearNotches() throws {
    for dark in [false, true] {
      let png = try XCTUnwrap(MemberCard.png(name: "Ada", memberSince: Date(timeIntervalSince1970: 1_790_000_000),
                                             mascot: "raccoon-cookie", dark: dark, logo: nil))
      let rep = try XCTUnwrap(NSBitmapImageRep(data: png))
      XCTAssertEqual(rep.pixelsWide, 512)
      XCTAssertEqual(rep.pixelsHigh, 808)
      // 144 dpi: it pastes at the card's own size.
      XCTAssertEqual(rep.size, MemberCard.size)
      // The card's fill itself (top right, clear of the name and the mascot), not something drawn on it.
      XCTAssertEqual(rep.colorAt(x: 470, y: 40)?.alphaComponent ?? 0, 1, accuracy: 0.01, "solid, dark \(dark)")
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
