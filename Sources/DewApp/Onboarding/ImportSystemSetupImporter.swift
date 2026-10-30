import AppKit
import DewCore

/// The setup's import pages (`SetupImporting`) on today's `ImportSystem`: its locator, Keychain provider, reader and
/// applier. The one place the setup knows how imports work, so it can move onto another importer by changing this file.
///
/// - Browsers: those installed with data left on this Mac, the system default first. Only Arc's summary is read before a
///   pick (its sidebar file needs no permission); the others say what they bring.
/// - Rows: Arc's sidebar shown as its spaces, pinned tabs, favorites, folders and splits (one kind); open tabs,
///   bookmarks, logins (cookies), history and extensions. Counts are read only where no macOS prompt comes with them.
/// - Running: one kind after another (each read off the main actor, then applied), so progress moves per kind.
/// - Arc lands one to one: its favorites become the applets (up to six) instead of a "Favorites (Arc)" workspace, and
///   the first space takes the empty starter workspace's place.
@MainActor
final class ImportSystemSetupImporter: SetupImporting {
  let importer: ImportSystem
  /// The window setup runs in (its library and actions).
  weak var app: AppState?

  init(importer: ImportSystem, app: AppState?) {
    self.importer = importer
    self.app = app
  }

  // MARK: Browsers

  func sources() async -> [SetupImportSource] {
    let systemDefault = DefaultBrowser.systemDefaultBrowser().flatMap { Bundle(url: $0)?.bundleIdentifier }
      .flatMap(ImportBrowser.forBundleIdentifier)
    var found: [SetupImportSource] = []
    for browser in ImportBrowser.allCases {
      guard let appURL = Self.appURL(browser), importer.hasData(browser) else { continue }
      found.append(SetupImportSource(id: browser.rawValue, name: browser.displayName, summary: summary(browser), appURL: appURL,
                                     isSystemDefault: browser == systemDefault, bringsApplets: browser == .arc))
    }
    return found.filter(\.isSystemDefault) + found.filter { !$0.isSystemDefault }
  }

  static func appURL(_ browser: ImportBrowser) -> URL? {
    browser.bundleIdentifiers.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
  }

  /// macOS 27 asks before another app's data folder is read (Chrome, Brave, Edge, Firefox): nothing is read before the
  /// user picks one and goes on.
  private static func folderIsProtected(_ browser: ImportBrowser) -> Bool {
    guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 else { return false }
    return [.chrome, .brave, .edge, .firefox].contains(browser)
  }

  private func summary(_ browser: ImportBrowser) -> String {
    if browser == .arc, let arc = arcSidebar() {
      return [Self.count(arc.spaces, "space", "spaces"), Self.count(arc.pinned, "pinned", "pinned"),
              Self.count(arc.favorites, "favorite", "favorites")].compactMap { $0 }.joined(separator: " · ")
    }
    switch browser.family {
    case .safari: return "Bookmarks, history and tabs"
    case .firefox: return "Tabs, bookmarks and history"
    case .chromium: return browser == .arc ? "Spaces, pinned tabs and history" : "Tabs, bookmarks and logins"
    }
  }

  // MARK: What comes over

  func items(for source: SetupImportSource) async -> [SetupImportItem] {
    guard let browser = ImportBrowser(rawValue: source.id) else { return [] }
    let types = browser.supportedTypes
    let readable = !Self.folderIsProtected(browser) && browser != .safari
    let profile = readable ? importer.locator.profiles(for: browser).first : nil
    let folderPermission: SetupImportPermission? = browser == .safari ? .fullDiskAccess : Self.folderIsProtected(browser) ? .browserData : nil
    var items: [SetupImportItem] = []
    if browser == .arc, types.contains(.session) {
      let arc = arcSidebar()
      // In the picture's order, top to bottom: applets, workspaces, locked pages, folders; then splits.
      items += [
        SetupImportItem(id: "favorites", kind: .sidebar, symbol: "star.fill", title: "Favorites", landsAs: "Applets",
                        count: arc.map { "\($0.favorites)" }, target: .applets),
        SetupImportItem(id: "spaces", kind: .sidebar, symbol: "square.stack.3d.up.fill", title: "Spaces", landsAs: "Workspaces",
                        count: arc.map { "\($0.spaces)" }, target: .workspaces),
        SetupImportItem(id: "pinned", kind: .sidebar, symbol: "lock.fill", title: "Pinned tabs", landsAs: "Locked pages",
                        count: arc.map { "\($0.pinned)" }, target: .lockedPages),
        SetupImportItem(id: "folders", kind: .sidebar, symbol: "folder.fill", title: "Folders", count: arc.map { "\($0.folders)" },
                        target: .folders),
        SetupImportItem(id: "splits", kind: .sidebar, symbol: "rectangle.split.2x1.fill", title: "Split views", landsAs: "Side pages",
                        count: arc.map { "\($0.splits)" }),
      ]
    } else if types.contains(.session) {
      items.append(SetupImportItem(id: "tabs", kind: .openTabs, symbol: "macwindow.on.rectangle", title: "Open tabs", landsAs: "Workspaces",
                                   permission: folderPermission, target: .workspaces))
    }
    if types.contains(.bookmarks) {
      let count = await Self.offMain { profile.flatMap { try? ChromiumImportReader.bookmarks(profile: $0.directory).count } }
      items.append(SetupImportItem(id: "bookmarks", kind: .bookmarks, symbol: "bookmark.fill", title: "Bookmarks",
                                   count: browser.family == .chromium ? count.map(Self.formatted) : nil, permission: folderPermission))
    }
    if types.contains(.cookies) {
      items.append(SetupImportItem(id: "logins", kind: .logins, symbol: "key.fill", title: "Logins",
                                   permission: browser.safeStorageService != nil ? .keychain : folderPermission))
    }
    if types.contains(.history) {
      items.append(SetupImportItem(id: "history", kind: .history, symbol: "clock.arrow.circlepath", title: "History",
                                   permission: folderPermission))
    }
    if types.contains(.extensions) {
      let count = await Self.offMain { profile.flatMap { try? ChromiumImportReader.extensions(profile: $0.directory).count } }
      items.append(SetupImportItem(id: "extensions", kind: .extensions, symbol: "puzzlepiece.extension.fill", title: "Extensions",
                                   count: count.map(Self.formatted), permission: folderPermission, isOnByDefault: false))
    }
    return items
  }

  // MARK: Bringing it over

  func run(_ source: SetupImportSource, kinds: Set<SetupImportKind>,
           progress: @escaping @MainActor (SetupImportProgress) -> Void) async -> SetupImportResult {
    var result = SetupImportResult(sourceName: source.name)
    guard let browser = ImportBrowser(rawValue: source.id) else { return result }
    // The kinds in the order the page lists them, each with the data types it reads.
    let order: [SetupImportKind] = [.sidebar, .openTabs, .bookmarks, .logins, .history, .extensions].filter(kinds.contains)
    let workspacesBefore = Set((app?.library.workspaces ?? []).map(\.id))
    var done: Set<SetupImportKind> = []
    var extensions: [ImportedExtension] = []
    for (index, kind) in order.enumerated() {
      progress(SetupImportProgress(fraction: Double(index) / Double(order.count), current: kind, done: done))
      guard let type = Self.type(for: kind), browser.supportedTypes.contains(type) else { continue }
      if browser == .safari, !safariReadable(type) {
        result.failed[kind] = "macOS keeps Safari’s data private: allow Dew in Full Disk Access, then try again."
        continue
      }
      let reader = BrowserImporter(locator: importer.locator, keyProvider: importer.keyProvider)
      let payload = await Task.detached(priority: .userInitiated) { reader.read(browser: browser, profile: nil, types: [type]) }.value
      if let error = payload.failures[type] {
        result.failed[kind] = Self.reason(error, kind: kind, browser: browser)
        continue
      }
      do {
        let engine = importer.engine
        let summary = try await BrowserImportApplier(library: importer.library, database: importer.database).apply(payload) { cookies in
          await engine?.setCookies(cookies, profile: .shared) ?? 0
        }
        importer.onImportApplied(summary)
        extensions += summary.extensions
        result.landed.insert(kind)
        done.insert(kind)
      } catch {
        result.failed[kind] = "Something went wrong bringing \(kind.title) over."
      }
    }
    if kinds.contains(.history) || kinds.contains(.bookmarks), !result.landed.isDisjoint(with: [.history, .bookmarks]) {
      importer.commands.prewarmLazySearch()
    }
    if browser == .arc, result.landed.contains(.sidebar) { result.appletsAdded = arcFavoritesToApplets(createdAfter: workspacesBefore) }
    showFirstImportedWorkspace(createdAfter: workspacesBefore)
    offerExtensions(extensions)
    progress(SetupImportProgress(fraction: 1, done: done))
    return result
  }

  func openSettings(for permission: SetupImportPermission) {
    switch permission {
    case .fullDiskAccess: importer.openFullDiskAccessSettings()
    case .browserData: NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!)
    case .keychain: NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Keychain Access.app"))
    }
  }

  // MARK: Arc

  private struct ArcCounts { var spaces = 0, pinned = 0, favorites = 0, folders = 0, splits = 0 }

  /// Arc's sidebar, counted (its `StorableSidebar.json`, read without a prompt).
  private func arcSidebar() -> ArcCounts? {
    let locator = importer.locator
    guard let data = try? Data(contentsOf: locator.arcSidebarFile) else { return nil }
    let profile = locator.profiles(for: .arc).first?.directory.lastPathComponent ?? "Default"
    guard let workspaces = ArcSidebarParser.workspaces(from: data, profileDirectoryName: profile) else { return nil }
    var counts = ArcCounts()
    for workspace in workspaces {
      if workspace.title == Self.arcFavoritesTitle {
        counts.favorites += workspace.tabs.count
        continue
      }
      counts.spaces += 1
      counts.pinned += workspace.tabs.filter(\.locked).count
      counts.folders += Set(workspace.tabs.compactMap { $0.folderPath?.split(separator: "/").first }).count
      counts.splits += workspace.tabs.filter(\.displayInSideView).count
    }
    return counts
  }

  /// The workspace today's Arc import makes of its favorites (`ArcSidebarParser`).
  private static let arcFavoritesTitle = "Favorites (Arc)"

  /// Arc's favorites become the applets (as many as there's room for); the workspace they came in goes when it's empty.
  private func arcFavoritesToApplets(createdAfter before: Set<UUID>) -> Int {
    guard let app, let favorites = app.library.workspaces.first(where: { !before.contains($0.id) && $0.title == Self.arcFavoritesTitle })
    else { return 0 }
    var pinned = 0
    for tab in favorites.tabs where app.actions.canPinAsApplet(tab) {
      tab.locked = false
      if app.actions.pinAsApplet(tab) { pinned += 1 }
    }
    if favorites.tabs.isEmpty { app.actions.deleteWorkspace(favorites, undoable: false, userInitiated: false) }
    return pinned
  }

  // MARK: After

  /// A fresh profile's empty starter workspace gives way to what came over: the first new workspace is shown, and the
  /// starter goes.
  private func showFirstImportedWorkspace(createdAfter before: Set<UUID>) {
    guard let app else { return }
    Self.replaceEmptyStarter(in: app, with: app.library.workspaces.first { !before.contains($0.id) && !$0.tabs.isEmpty })
  }

  /// The current workspace, when it's an empty starter (nothing but a fresh new page), gives way to `first`.
  static func replaceEmptyStarter(in app: AppState, with first: Workspace?) {
    guard let first, let starter = app.library.currentWorkspace, starter !== first, starter.onlyContainsFreshNewPage,
          !starter.isPrivate, !starter.isSpecial else { return }
    app.actions.goToWorkspace(first, userInitiated: false)
    app.actions.deleteWorkspace(starter, undoable: false, userInitiated: false)
  }

  /// Extensions come from the Chrome Web Store: their pages open, once each, behind setup.
  private func offerExtensions(_ extensions: [ImportedExtension]) {
    let pending = extensions.filter { !importer.isInstalled($0.id) }
    guard !pending.isEmpty else { return }
    let flow = ImportFlow(presetTypes: nil)
    for item in pending { importer.requestInstall(item.id, in: flow, switchToTab: false) }
  }

  // MARK: Helpers

  private static func type(for kind: SetupImportKind) -> ImportDataType? {
    switch kind {
    case .sidebar, .openTabs: return .session
    case .bookmarks: return .bookmarks
    case .logins: return .cookies
    case .history: return .history
    case .extensions: return .extensions
    case .passwords: return nil
    }
  }

  private func safariReadable(_ type: ImportDataType) -> Bool {
    let reader = BrowserImporter(locator: importer.locator, keyProvider: importer.keyProvider)
    return !reader.safariLocations(for: [type]).contains(where: ImportFileAccess.needsAuthorization)
  }

  private static func reason(_ error: BrowserImportError, kind: SetupImportKind, browser: ImportBrowser) -> String {
    switch error {
    case .keychainDenied: return "Your Mac’s password wasn’t given, so \(kind.title) stayed in \(browser.displayName)."
    case .permissionDenied: return "macOS didn’t let Dew read \(browser.displayName)’s \(kind.title)."
    case .notFound: return "\(browser.displayName) had no \(kind.title) to bring."
    case .unsupported: return "\(browser.displayName)’s \(kind.title) can’t come over yet."
    case .unreadable: return "\(browser.displayName)’s \(kind.title) couldn’t be read."
    }
  }

  private static func count(_ n: Int, _ singular: String, _ plural: String) -> String? {
    n > 0 ? "\(formatted(n)) \(n == 1 ? singular : plural)" : nil
  }

  private static func formatted(_ n: Int) -> String { n.formatted(.number) }

  private static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await Task.detached(priority: .userInitiated, operation: work).value
  }
}

extension SetupImportKind {
  /// In a sentence ("logins stayed in Chrome").
  var title: String {
    switch self {
    case .sidebar: return "spaces"
    case .openTabs: return "open tabs"
    case .bookmarks: return "bookmarks"
    case .logins: return "logins"
    case .passwords: return "passwords"
    case .history: return "history"
    case .extensions: return "extensions"
    }
  }
}
