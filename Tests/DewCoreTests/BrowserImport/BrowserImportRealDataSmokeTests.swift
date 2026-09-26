import XCTest
@testable import DewCore

/// Opt-in smoke test against the browsers installed on the developer's Mac (`touch /tmp/dew-browser-import-smoke`).
/// Reads copies only, never cookies (no Keychain prompt), and logs counts only — never user data.
final class BrowserImportRealDataSmokeTests: XCTestCase {
  func testInstalledBrowsersParse() throws {
    guard FileManager.default.fileExists(atPath: "/tmp/dew-browser-import-smoke") else {
      throw XCTSkip("Opt-in: touch /tmp/dew-browser-import-smoke")
    }
    struct NoKeychain: SafeStorageKeyProvider {
      func safeStoragePassword(for browser: ImportBrowser) throws(BrowserImportError) -> String { throw .keychainDenied }
    }
    let locator = BrowserImportLocator()
    let importer = BrowserImporter(locator: locator, keyProvider: NoKeychain())
    for browser in ImportBrowser.allCases where locator.hasData(for: browser) {
      for profile in locator.profiles(for: browser) {
        let types = Set(browser.supportedTypes).subtracting([.cookies])
        let started = Date()
        let payload = importer.read(browser: browser, profile: profile, types: types)
        let failures = payload.failures.map { "\($0.key.rawValue): \(Self.kind($0.value))" }.sorted()
        print("""
          [browser-import-smoke] \(browser.rawValue) profile#\(locator.profiles(for: browser).firstIndex(of: profile) ?? -1) \
          visits=\(payload.history.count) bookmarks=\(payload.bookmarks?.count ?? 0) \
          workspaces=\(payload.session.count) tabs=\(payload.session.reduce(0) { $0 + $1.tabs.count }) \
          extensions=\(payload.extensions.count) failures=\(failures) \
          \(String(format: "%.2fs", Date().timeIntervalSince(started)))
          """)
      }
    }
  }

  private static func kind(_ error: BrowserImportError) -> String {
    switch error {
    case .notFound: return "notFound"
    case .permissionDenied: return "permissionDenied"
    case .keychainDenied: return "keychainDenied"
    case .unreadable: return "unreadable"
    case .unsupported: return "unsupported"
    }
  }
}
