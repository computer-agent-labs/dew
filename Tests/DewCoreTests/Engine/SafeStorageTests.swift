import XCTest
@testable import DewCore

/// Chromium's data key item (`SafeStorage`): only someone's own Dew uses the real item; a dev or test copy never reads
/// or replaces it.
final class SafeStorageTests: XCTestCase {
  func testOnlyTheRealAppUsesTheRealItem() {
    XCTAssertEqual(SafeStorage.names(bundleIdentifier: "com.dewbrowser.macos"), SafeStorage.production)
    for id in ["com.dewbrowser.macos.dev", "com.dewbrowser.macos.updatetest", nil] as [String?] {
      XCTAssertEqual(SafeStorage.names(bundleIdentifier: id), SafeStorage.development, id ?? "nil")
    }
    XCTAssertNotEqual(SafeStorage.production.service, SafeStorage.development.service)
  }
}
