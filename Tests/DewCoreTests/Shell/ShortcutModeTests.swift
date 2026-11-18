import XCTest
@testable import DewCore

/// `ShortcutMode` and `ShortcutMode.Preference`.
@MainActor
final class ShortcutModeTests: XCTestCase {
  // MARK: - Preference init(mode:)

  func testPreference_fromMode_preferDew() {
    XCTAssertEqual(ShortcutMode.Preference(mode: .preferDew), .preferDew)
  }

  func testPreference_fromMode_preferWebsite() {
    XCTAssertEqual(ShortcutMode.Preference(mode: .preferWebsite), .preferWebsite)
  }
}
