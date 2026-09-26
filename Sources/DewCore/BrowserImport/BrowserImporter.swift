import Foundation

/// Reads everything selected from one browser profile into a `BrowserImportPayload` (the "export" half of the old
/// migrators). Nonisolated and synchronous: call `read` from a background task. Each type succeeds or fails on its
/// own; nothing is written here (see `BrowserImportApplier`).
public struct BrowserImporter: Sendable {
  /// Most recent visits imported (Chrome keeps ~90 days, Safari a year).
  public static let historyVisitLimit = 100_000

  public let locator: BrowserImportLocator
  public let keyProvider: any SafeStorageKeyProvider

  public init(locator: BrowserImportLocator = BrowserImportLocator(), keyProvider: any SafeStorageKeyProvider) {
    self.locator = locator
    self.keyProvider = keyProvider
  }

  /// Pages Dew can open: http, https and file (`chrome://`, `chrome-extension://`, `about:`, `favorites://` stay
  /// behind).
  public static func isImportableURL(_ string: String) -> Bool {
    let lower = string.prefix(8).lowercased()
    return lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("file://")
  }

  /// The files a Safari import needs, for the types selected (to ask for folder access up front).
  public func safariLocations(for types: Set<ImportDataType>) -> [URL] {
    var urls: [URL] = []
    let library = locator.dataDirectory(for: .safari)
    if types.contains(.history) { urls.append(library.appendingPathComponent("History.db")) }
    if types.contains(.bookmarks) { urls.append(library.appendingPathComponent("Bookmarks.plist")) }
    if types.contains(.cookies) {
      // The sandboxed Safari's container, unless only the legacy location has cookies.
      let files = locator.safariCookieFiles
      urls.append(files.first(where: { FileManager.default.fileExists(atPath: $0.path) }) ?? files[0])
    }
    if types.contains(.session) { urls.append(locator.safariTabsDatabase) }
    return urls
  }

  public func read(browser: ImportBrowser, profile: ImportProfile?, types: Set<ImportDataType>, now: Date = Date()) -> BrowserImportPayload {
    var payload = BrowserImportPayload(browser: browser)
    let profile = profile ?? locator.profiles(for: browser).first
    for type in ImportDataType.allCases where types.contains(type) {
      guard browser.supportedTypes.contains(type) else {
        payload.failures[type] = .unsupported
        continue
      }
      do {
        try read(type, browser: browser, profile: profile, into: &payload, now: now)
        payload.succeeded.insert(type)
      } catch let error as BrowserImportError {
        payload.failures[type] = error
      } catch {
        payload.failures[type] = .unreadable(String(describing: error))
      }
    }
    return payload
  }

  private func read(_ type: ImportDataType, browser: ImportBrowser, profile: ImportProfile?, into payload: inout BrowserImportPayload,
                    now: Date) throws {
    switch browser.family {
    case .safari:
      let library = locator.dataDirectory(for: .safari)
      switch type {
      case .history: payload.history = try SafariImportReader.history(libraryDirectory: library)
      case .bookmarks: payload.bookmarks = try SafariImportReader.bookmarks(libraryDirectory: library)
      case .cookies: payload.cookies = try SafariImportReader.cookies(files: locator.safariCookieFiles, now: now)
      case .session:
        let windows = try SafariImportReader.session(tabsDatabase: locator.safariTabsDatabase)
        payload.session = Self.windowWorkspaces(browser: browser, windows: windows.map { $0.map { ($0.url, $0.title, false) } })
      case .extensions: throw BrowserImportError.unsupported
      }

    case .chromium:
      guard let profile else { throw BrowserImportError.notFound(locator.dataDirectory(for: browser).path) }
      switch type {
      case .history: payload.history = try ChromiumImportReader.history(profile: profile.directory)
      case .bookmarks: payload.bookmarks = try ChromiumImportReader.bookmarks(profile: profile.directory)
      case .extensions: payload.extensions = try ChromiumImportReader.extensions(profile: profile.directory)
      case .cookies:
        let cookieDatabase = BrowserImportLocator.chromiumCookieDatabase(in: profile.directory)
        guard FileManager.default.fileExists(atPath: cookieDatabase.path) else { throw BrowserImportError.notFound(cookieDatabase.path) }
        // Keychain prompt: only reached after the user started a cookie import.
        let password = try keyProvider.safeStoragePassword(for: browser)
        let result = try ChromiumImportReader.cookies(profile: profile.directory, decryptor: ChromiumCookieDecryptor(password: password), now: now)
        if result.cookies.isEmpty, result.undecryptable > 0 {
          throw BrowserImportError.unreadable("None of the \(result.undecryptable) cookies could be decrypted")
        }
        payload.cookies = result.cookies
        payload.undecryptableCookies = result.undecryptable
      case .session:
        if browser == .arc {
          let data = try ImportFileAccess.readData(locator.arcSidebarFile)
          guard let workspaces = ArcSidebarParser.workspaces(from: data, profileDirectoryName: profile.directory.lastPathComponent) else {
            throw BrowserImportError.unreadable("Unrecognized Arc sidebar file")
          }
          payload.session = workspaces.filter { !$0.tabs.isEmpty }
        } else {
          guard let file = ChromeSessionParser.latestSessionFile(profile: profile.directory) else {
            throw BrowserImportError.notFound(profile.directory.appendingPathComponent("Sessions").path)
          }
          guard let windows = ChromeSessionParser.parse(try ImportFileAccess.readData(file)) else {
            throw BrowserImportError.unreadable("Unrecognized session file")
          }
          payload.session = Self.windowWorkspaces(browser: browser, windows: windows.map { $0.map { ($0.url, $0.title, $0.pinned) } })
        }
      }

    case .firefox:
      guard let profile else { throw BrowserImportError.notFound(locator.dataDirectory(for: .firefox).path) }
      switch type {
      case .history: payload.history = try FirefoxImportReader.history(profile: profile.directory)
      case .bookmarks: payload.bookmarks = try FirefoxImportReader.bookmarks(profile: profile.directory)
      case .cookies: payload.cookies = try FirefoxImportReader.cookies(profile: profile.directory, now: now)
      case .session:
        guard let file = FirefoxImportReader.sessionFile(profile: profile.directory) else {
          throw BrowserImportError.notFound(profile.directory.appendingPathComponent("sessionstore.jsonlz4").path)
        }
        let windows = try FirefoxImportReader.session(data: try ImportFileAccess.readData(file))
        payload.session = Self.windowWorkspaces(browser: browser, windows: windows)
      case .extensions: throw BrowserImportError.unsupported
      }
    }
  }

  /// One workspace per window with openable tabs: "<Browser> window N", icon "N.circle.fill";
  /// pinned tabs become locked pages.
  static func windowWorkspaces(browser: ImportBrowser, windows: [[(url: String, title: String, pinned: Bool)]]) -> [ImportedSessionWorkspace] {
    var result: [ImportedSessionWorkspace] = []
    for window in windows {
      let tabs = window.compactMap { tab -> ImportedSessionTab? in
        guard isImportableURL(tab.url), let url = URL(string: tab.url) else { return nil }
        return ImportedSessionTab(url: url, title: tab.title.isEmpty ? nil : tab.title, locked: tab.pinned)
      }
      guard !tabs.isEmpty else { continue }
      let number = result.count + 1
      result.append(ImportedSessionWorkspace(title: "\(browser.displayName) window \(number)", icon: "\(min(number, 50)).circle.fill", tabs: tabs))
    }
    return result
  }
}
