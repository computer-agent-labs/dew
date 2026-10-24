import Foundation

/// A browser Dew can import from. Declaration order is the import grid
/// order: Safari, Chrome, Brave, Arc, Firefox, then the other Chromium browsers.
public enum ImportBrowser: String, CaseIterable, Sendable, Identifiable, Codable, Hashable {
  case safari, chrome, brave, arc, firefox, opera, sidekick, vivaldi, edge

  public enum Family: Sendable { case safari, chromium, firefox }

  public var id: String { rawValue }

  public var displayName: String {
    switch self {
    case .safari: return "Safari"
    case .chrome: return "Chrome"
    case .brave: return "Brave"
    case .arc: return "Arc"
    case .firefox: return "Firefox"
    case .opera: return "Opera"
    case .sidekick: return "Sidekick"
    case .vivaldi: return "Vivaldi"
    case .edge: return "Edge"
    }
  }

  public var family: Family {
    switch self {
    case .safari: return .safari
    case .firefox: return .firefox
    default: return .chromium
    }
  }

  /// Old `iconFallback` SF Symbols (shown when the app's icon isn't available).
  public var iconFallback: String {
    switch self {
    case .safari: return "safari.fill"
    case .chrome: return "line.3.crossed.swirl.circle.fill"
    case .brave: return "flame.fill"
    case .arc: return "a.square.fill"
    case .opera: return "o.circle.fill"
    case .sidekick: return "bolt.fill"
    case .vivaldi: return "v.circle.fill"
    case .edge: return "e.circle.fill"
    case .firefox: return "f.circle.fill"
    }
  }

  /// Bundle identifiers of the app (its icon; the system default browser pre-selects its tile in onboarding).
  public var bundleIdentifiers: [String] {
    switch self {
    case .safari: return ["com.apple.Safari"]
    case .chrome: return ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary"]
    case .brave: return ["com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.nightly"]
    case .arc: return ["company.thebrowser.Browser"]
    case .firefox: return ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly"]
    case .opera: return ["com.operasoftware.Opera"]
    case .sidekick: return ["com.pushplaylabs.sidekick"]
    case .vivaldi: return ["com.vivaldi.Vivaldi"]
    case .edge: return ["com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev"]
    }
  }

  public static func forBundleIdentifier(_ bundleID: String) -> ImportBrowser? {
    allCases.first { $0.bundleIdentifiers.contains { $0.caseInsensitiveCompare(bundleID) == .orderedSame } }
  }

  /// User data directory relative to the home directory.
  public var dataDirectoryPath: String {
    switch self {
    case .safari: return "Library/Safari"
    case .chrome: return "Library/Application Support/Google/Chrome"
    case .brave: return "Library/Application Support/BraveSoftware/Brave-Browser"
    case .arc: return "Library/Application Support/Arc/User Data"
    case .firefox: return "Library/Application Support/Firefox"
    case .opera: return "Library/Application Support/com.operasoftware.Opera"
    case .sidekick: return "Library/Application Support/Sidekick"
    case .vivaldi: return "Library/Application Support/Vivaldi"
    case .edge: return "Library/Application Support/Microsoft Edge"
    }
  }

  /// Keychain generic-password service holding the cookie encryption password (Chromium family). The old importer
  /// used "Edge Safe Storage", which doesn't exist.
  public var safeStorageService: String? {
    switch self {
    case .safari, .firefox: return nil
    case .edge: return "Microsoft Edge Safe Storage"
    default: return "\(displayName) Safe Storage"
    }
  }

  /// What can be imported, in the options popover order.
  public var supportedTypes: [ImportDataType] {
    switch self {
    case .arc: return [.history, .cookies, .session, .extensions]
    case .safari, .firefox: return [.history, .cookies, .bookmarks, .session]
    default: return [.history, .cookies, .bookmarks, .session, .extensions]
    }
  }
}

/// Old `Migration.Option`.
public enum ImportDataType: String, CaseIterable, Sendable, Hashable, Codable {
  case history, cookies, bookmarks, session, extensions

  public var emoji: String {
    switch self {
    case .history: return "🕰"
    case .cookies: return "🍪"
    case .bookmarks: return "🏷"
    case .session: return "✨"
    case .extensions: return "🧩"
    }
  }

  public var title: String {
    switch self {
    case .history: return "History"
    case .cookies: return "Cookies & Logins"
    case .bookmarks: return "Bookmarks"
    case .session: return "Active tabs"
    case .extensions: return "Extensions (beta)"
    }
  }

  public var subtitle: String {
    switch self {
    case .history, .session: return ""
    case .cookies: return "Stay logged in to your favorite sites in Dew - no need to re-login."
    case .bookmarks: return "Your bookmarks bar will become a workspace, and your folders will become tags."
    case .extensions: return "Imported extensions will be disabled by default, activate them later in the workspaces you need them in."
    }
  }
}

/// A browser profile (Chromium `Default` / `Profile N`, a Firefox profile, or Safari's single store).
public struct ImportProfile: Sendable, Hashable, Identifiable {
  public var id: String { directory.path }
  public var name: String
  public var directory: URL
  public init(name: String, directory: URL) {
    self.name = name
    self.directory = directory
  }
}

// MARK: - Imported data (value types, read off the main actor)

public struct ImportedVisit: Sendable, Equatable {
  public var url: String
  public var title: String
  public var date: Date
  public init(url: String, title: String, date: Date) {
    self.url = url
    self.title = title
    self.date = date
  }
}

public indirect enum ImportedBookmarkNode: Sendable, Equatable {
  case folder(title: String, children: [ImportedBookmarkNode])
  case bookmark(title: String, url: String)

  /// Bookmarks under this node with the titles of the folders above them (outermost first), depth first.
  public func flattened(path: [String] = []) -> [(bookmark: (title: String, url: String), folders: [String])] {
    switch self {
    case let .bookmark(title, url): return [((title, url), path)]
    case let .folder(title, children):
      let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
      let next = trimmed.isEmpty ? path : path + [trimmed]
      return children.flatMap { $0.flattened(path: next) }
    }
  }
}

/// Bookmarks with their top-level containers removed: the bookmarks bar's contents, and everything else (other /
/// mobile / menu / reading list…). Folder titles inside become tags; container names don't.
public struct ImportedBookmarks: Sendable, Equatable {
  public var bar: [ImportedBookmarkNode]
  public var other: [ImportedBookmarkNode]
  public init(bar: [ImportedBookmarkNode], other: [ImportedBookmarkNode]) {
    self.bar = bar
    self.other = other
  }

  public var count: Int { (bar + other).reduce(0) { $0 + $1.flattened().count } }
}

public struct ImportedSessionTab: Sendable, Equatable {
  public var url: URL
  public var title: String?
  public var overriddenTitle: String?
  public var locked: Bool
  /// Arc folder path ("Folder/Sub"): the page goes in folder "Folder", under its divider "Sub" (`BrowserImportApplier`).
  public var folderPath: String?
  public var displayInSideView: Bool
  public init(url: URL, title: String? = nil, overriddenTitle: String? = nil, locked: Bool = false, folderPath: String? = nil,
              displayInSideView: Bool = false) {
    self.url = url
    self.title = title
    self.overriddenTitle = overriddenTitle
    self.locked = locked
    self.folderPath = folderPath
    self.displayInSideView = displayInSideView
  }
}

/// One workspace to create (a browser window, or an Arc space).
public struct ImportedSessionWorkspace: Sendable, Equatable {
  public var title: String
  public var icon: String
  public var tabs: [ImportedSessionTab]
  public init(title: String, icon: String, tabs: [ImportedSessionTab]) {
    self.title = title
    self.icon = icon
    self.tabs = tabs
  }
}

/// A Web Store extension found in a Chromium profile.
public struct ImportedExtension: Sendable, Equatable, Identifiable {
  public var id: String
  public var name: String
  public var iconFile: URL?
  public init(id: String, name: String, iconFile: URL? = nil) {
    self.id = id
    self.name = name
    self.iconFile = iconFile
  }
}

public enum BrowserImportError: Error, Equatable, Sendable, CustomStringConvertible {
  /// The browser's data isn't there (not installed / never used / profile removed).
  case notFound(String)
  /// macOS privacy protection (Safari data needs the folder to be authorized or Full Disk Access).
  case permissionDenied(String)
  /// The user denied the Keychain prompt for the browser's "Safe Storage" key (cookies).
  case keychainDenied
  case unreadable(String)
  case unsupported

  public var description: String {
    switch self {
    case .notFound(let path): return "Not found: \(path)"
    case .permissionDenied(let path): return "Access denied: \(path)"
    case .keychainDenied: return "Keychain access was denied"
    case .unreadable(let reason): return reason
    case .unsupported: return "Not supported for this browser"
    }
  }
}

/// Everything read from a browser profile. Types that failed carry their error in `failures`.
public struct BrowserImportPayload: Sendable {
  public var browser: ImportBrowser
  public var history: [ImportedVisit] = []
  public var bookmarks: ImportedBookmarks?
  public var session: [ImportedSessionWorkspace] = []
  public var cookies: [LegacyCookie] = []
  public var extensions: [ImportedExtension] = []
  public var succeeded: Set<ImportDataType> = []
  public var failures: [ImportDataType: BrowserImportError] = [:]
  /// Cookie rows that couldn't be decrypted (wrong key, unknown format).
  public var undecryptableCookies = 0

  public init(browser: ImportBrowser) { self.browser = browser }
}

/// What an import changed (shown in the result toast; `extensions` feeds the install offer).
public struct BrowserImportSummary: Sendable, Equatable {
  public var browser: ImportBrowser
  public var historyItems = 0
  public var visits = 0
  public var bookmarks = 0
  public var tags = 0
  public var workspaces = 0
  public var tabs = 0
  public var cookies = 0
  public var extensions: [ImportedExtension] = []
  public var succeeded: Set<ImportDataType> = []
  public var failures: [ImportDataType: BrowserImportError] = [:]

  public init(browser: ImportBrowser) { self.browser = browser }

  /// "1,204 history items · 56 bookmarks · 3 workspaces · 812 cookies".
  public var detailText: String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    func count(_ n: Int, _ singular: String, _ plural: String) -> String? {
      n > 0 ? "\(formatter.string(from: NSNumber(value: n)) ?? "\(n)") \(n == 1 ? singular : plural)" : nil
    }
    return [
      count(historyItems, "history item", "history items"),
      count(bookmarks, "bookmark", "bookmarks"),
      count(workspaces, "workspace", "workspaces"),
      count(cookies, "cookie", "cookies"),
      count(extensions.count, "extension", "extensions"),
    ].compactMap { $0 }.joined(separator: " · ")
  }
}
