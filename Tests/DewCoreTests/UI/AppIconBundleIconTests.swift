import XCTest
@testable import DewCore

/// Finder's picture of Dew follows the pick, and Dew never changes or clears a picture it didn't put there.
final class AppIconBundleIconTests: XCTestCase {
  func testStepForEachBundleState() {
    typealias Step = AppIconBundleIcon.Step
    let rows: [(String, want: String?, remembered: String?, picture: AppIconBundleIcon.Picture, writable: Bool, Step)] = [
      ("an alternate picked on a clean bundle", "luna-light", nil, .none, true, .set("luna-light")),
      ("the Mac turned dark", "luna-dark", "luna-light", .dews, true, .set("luna-dark")),
      ("another alternate", "mars-light", "luna-light", .dews, true, .set("mars-light")),
      ("already on the bundle", "luna-light", "luna-light", .dews, true, .none),
      ("an update brought a clean bundle", "luna-light", "luna-light", .none, true, .set("luna-light")),
      ("a picture pasted in Get Info, then an alternate", "luna-light", nil, .someoneElses, true, .none),
      ("pasted over Dew's, then the Mac turned dark", "luna-dark", "luna-light", .someoneElses, true, .forget),
      ("pasted over Dew's, then Dew's own", nil, "luna-light", .someoneElses, true, .forget),
      ("not this person's bundle", "luna-light", nil, .none, false, .none),
      ("back to Dew's own", nil, "luna-light", .dews, true, .clear),
      ("back to Dew's own after an update", nil, "luna-light", .none, true, .forget),
      ("back to Dew's own on a bundle they can't write", nil, "luna-light", .dews, false, .none),
      ("Dew's own, with a picture pasted in Get Info", nil, nil, .someoneElses, true, .none),
      ("Dew's own on a clean bundle", nil, nil, .none, true, .none),
    ]
    for (label, want, remembered, picture, writable, expected) in rows {
      XCTAssertEqual(AppIconBundleIcon.step(want: want, remembered: remembered, picture: picture, writable: writable),
                     expected, label)
    }
  }

  /// A bundle moved or renamed with Dew's picture on it is still Dew's (found by the picture's fingerprint), so picking
  /// Dew's own clears it; entries for bundles no longer there go, and a copy keeps its own.
  func testMovedBundleKeepsDewsPicture() {
    let old = "/Applications/Dew.app", moved = "/Users/someone/Applications/Dew.app"
    let luna = AppIconBundleIcon.Remembered(name: "luna-light", fingerprint: "ab12").stored
    let record = [old: luna, "/Volumes/Gone/Dew.app": "mars-dark cd34"]

    let (found, tidied) = AppIconBundleIcon.remembered(at: moved, fingerprint: "ab12", in: record, exists: { $0 == moved })
    XCTAssertEqual(found?.name, "luna-light", "moved bundle: Dew's picture found by its fingerprint")
    XCTAssertEqual(tidied, [moved: luna], "its entry moves with it; entries for paths no longer there go")
    let picture = AppIconBundleIcon.picture(fingerprint: "ab12", remembered: found)
    XCTAssertEqual(AppIconBundleIcon.step(want: nil, remembered: found?.name, picture: picture, writable: true), .clear,
                   "moved bundle, Dew's own picked")

    let (copied, both) = AppIconBundleIcon.remembered(at: moved, fingerprint: "ab12", in: [old: luna], exists: { _ in true })
    XCTAssertEqual(copied?.name, "luna-light")
    XCTAssertEqual(both, [old: luna, moved: luna], "a copy: the old path is still there, so both keep an entry")

    let (other, _) = AppIconBundleIcon.remembered(at: moved, fingerprint: "ef56", in: [old: luna], exists: { _ in true })
    XCTAssertNil(other, "another picture on the moved bundle isn't Dew's")
  }

  /// Dew's picture is the one whose fingerprint it remembers; anything else on the bundle is someone else's.
  func testPictureIsDewsOnlyByItsFingerprint() {
    let dews = AppIconBundleIcon.Remembered(stored: AppIconBundleIcon.Remembered(name: "luna-dark", fingerprint: "ab12").stored)
    XCTAssertEqual(dews?.name, "luna-dark", "kept and read back")
    XCTAssertEqual(AppIconBundleIcon.picture(fingerprint: nil, remembered: dews), .none)
    XCTAssertEqual(AppIconBundleIcon.picture(fingerprint: "ab12", remembered: dews), .dews)
    XCTAssertEqual(AppIconBundleIcon.picture(fingerprint: "cd34", remembered: dews), .someoneElses, "pasted over Dew's")
    XCTAssertEqual(AppIconBundleIcon.picture(fingerprint: "ab12", remembered: nil), .someoneElses, "nothing remembered")
    XCTAssertNil(AppIconBundleIcon.Remembered(stored: "luna-dark"), "a value with no fingerprint counts as none")
  }
}
