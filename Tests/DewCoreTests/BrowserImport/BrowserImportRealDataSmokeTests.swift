import XCTest
@testable import DewCore

/// Opt-in smoke test against the browsers installed on the developer's Mac (`touch /tmp/dew-browser-import-smoke`).
/// Reads copies only, never cookies or passwords (no Keychain prompt), and logs counts only — never user data. Skips
/// Safari and the browsers macOS 27 protects (their first read brings up a prompt); the app's
/// `--ui-import-browser=<browser>` run covers those; `testDiaCopyCounts` opens Dia's encrypted tabs.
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
          locked=\(payload.session.reduce(0) { $0 + $1.tabs.filter(\.pinned).count }) applets=\(payload.favorites.count) \
          extensions=\(payload.extensions.count) failures=\(failures) \
          \(String(format: "%.2fs", Date().timeIntervalSince(started)))
          """)
      }
    }
  }

  /// Opt-in: Dia's tabs, bookmarks and history read from a private copy of a real Dia (`DEW_DIA_CHECK_HOME`, a folder
  /// holding `Library/Application Support/Dia/User Data`), its "Dia Safe Storage" password in `DEW_DIA_CHECK_KEY` (piped
  /// from `security`, never written down). Logs counts and structure only — never titles, addresses or names.
  func testDiaCopyCounts() throws {
    let env = ProcessInfo.processInfo.environment
    guard let home = env["DEW_DIA_CHECK_HOME"], let password = env["DEW_DIA_CHECK_KEY"], !password.isEmpty else {
      throw XCTSkip("Opt-in: DEW_DIA_CHECK_HOME and DEW_DIA_CHECK_KEY")
    }
    let locator = BrowserImportLocator(homeDirectory: URL(fileURLWithPath: home))
    let importer = BrowserImporter(locator: locator, keyProvider: StaticSafeStorageKeyProvider(password: password))
    let profiles = locator.profiles(for: .dia)
    for (index, profile) in profiles.enumerated() {
      let payload = importer.read(browser: .dia, profile: profile, types: [.session, .bookmarks, .history])
      let tabs = payload.session.flatMap(\.tabs)
      let folders = Set(tabs.compactMap(\.folders.first)).count
      let dividers = Set(tabs.filter { $0.folders.count > 1 }.map { $0.folders.prefix(2).joined(separator: "/") }).count
      let failures = payload.failures.map { "\($0.key.rawValue): \(Self.kind($0.value))" }.sorted()
      print("""
        [dia-check] profile#\(index + 1)/\(profiles.count)\(profile.isDefault ? " (default)" : "") applets=\(payload.favorites.count) \
        renamedApplets=\(payload.favorites.filter { $0.overriddenTitle != nil }.count) workspaces=\(payload.session.count) \
        tabsPerWorkspace=\(payload.session.map(\.tabs.count)) folders=\(folders) dividers=\(dividers) \
        unnamedFolders=\(Set(tabs.filter(\.folderIsUnnamed).compactMap(\.folders.first)).count) \
        sidePages=\(tabs.filter(\.displayInSideView).count) renamedTabs=\(tabs.filter { $0.overriddenTitle != nil }.count) \
        bookmarks=\(payload.bookmarks?.importableCount ?? 0) history=\(payload.history.count) failures=\(failures)
        """)
    }
  }

  private static func kind(_ error: BrowserImportError) -> String {
    switch error {
    case .notFound: return "notFound"
    case .permissionDenied: return "permissionDenied"
    case .keychainDenied: return "keychainDenied"
    case .unreadable: return "unreadable"
    case .unsupported: return "unsupported"
    // lint: spelling-ok the state's name, as its case (`.cancelled`, Apple's spelling)
    case .cancelled: return "cancelled"
    }
  }
}
