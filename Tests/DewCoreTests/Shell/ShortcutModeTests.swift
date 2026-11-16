import XCTest
@testable import DewCore

/// `ShortcutMode` and `ShortcutMode.Preference`.
@MainActor
final class ShortcutModeTests: XCTestCase {
  // MARK: - Preference raw values

  func testPreference_rawValues() {
    XCTAssertEqual(ShortcutMode.Preference.preferDew.rawValue, 1)
    XCTAssertEqual(ShortcutMode.Preference.preferWebsite.rawValue, -1)
    XCTAssertEqual(ShortcutMode.Preference.preferWebsiteInFocusMode.rawValue, 0)
  }

  // MARK: - Preference init(mode:)

  func testPreference_fromMode_preferDew() {
    XCTAssertEqual(ShortcutMode.Preference(mode: .preferDew), .preferDew)
  }

  func testPreference_fromMode_preferWebsite() {
    XCTAssertEqual(ShortcutMode.Preference(mode: .preferWebsite), .preferWebsite)
  }
}
