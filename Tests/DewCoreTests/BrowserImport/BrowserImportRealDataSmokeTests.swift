import XCTest
@testable import DewCore

/// Opt-in smoke test against the browsers installed on the developer's Mac (`touch /tmp/dew-browser-import-smoke`).
/// Reads copies only, never cookies or passwords (no Keychain prompt), and logs counts only — never user data. Skips
/// Safari and the browsers macOS 27 protects (their first read brings up a prompt); the app's
/// `--ui-import-browser=<browser>` run covers those.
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
    for browser in ImportBrowser.allCases where locator.hasData(for: browser) && browser != .safari && !browser.dataFolderIsProtected {
      let profiles = locator.profiles(for: browser)
      for (index, profile) in profiles.enumerated() {
        let types = Set(browser.supportedTypes).subtracting([.cookies, .passwords])
        let started = Date()
        let scan = importer.scan(browser: browser, profile: profile)
        let payload = importer.read(browser: browser, profile: profile, types: types)
        let failures = payload.failures.map { "\($0.key.rawValue): \(Self.kind($0.value))" }.sorted()
        let counts = scan.counts.map { "\($0.key.rawValue)=\($0.value)" }.sorted().joined(separator: ",")
        print("""
          [browser-import-smoke] \(browser.rawValue) profile#\(index)/\(profiles.count) scan[\(counts)] \
          visits=\(payload.history.count) bookmarks=\(payload.bookmarks?.importableCount ?? 0) \
          workspaces=\(payload.session.count) tabs=\(payload.session.reduce(0) { $0 + $1.tabs.count }) \
          locked=\(payload.session.reduce(0) { $0 + $1.tabs.filter(\.locked).count }) applets=\(payload.applets.count) \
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
    case .cancelled: return "cancelled"
    }
  }
}
