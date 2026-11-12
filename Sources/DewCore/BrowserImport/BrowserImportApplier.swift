import Foundation
import GRDB

/// Writes a `BrowserImportPayload` into Dew (the "import" half of the old migrators), without `try!` or main-thread
/// database work:
/// - history → history items + visits (score 100 per visit, like a real visit), de-duplicated on (URL, time) so a
///   re-import adds nothing;
/// - bookmarks → history items: short titles
///   (< 3 words) become the page's overridden title; a bookmarks bar with fewer than 30 pages also becomes a
///   "Favorites" ⭐️ workspace;
/// - open tabs → one workspace per window / Arc or Zen space (pinned → locked pages, folders → folders, the folders in
///   them → dividers, split views → side pages);
/// - Arc favorites / Zen essentials → applets (the shared set; what doesn't fit goes in a "Favorites" folder of the
///   first new workspace, locked);
/// - cookies → `cookieSink` (the engine's `setCookies`) with every attribute, in batches;
/// - passwords → `passwordSink` (Dew Keychain).
@MainActor
public struct BrowserImportApplier {
  /// Old threshold for turning the bookmarks bar into a workspace.
  public static let favoritesWorkspaceLimit = 30
  static let cookieBatchSize = 500

  public let library: BrowserLibrary
  public let database: AppDatabase

  public init(library: BrowserLibrary, database: AppDatabase) {
    self.library = library
    self.database = database
  }

  /// Applies everything in `payload`. `cookieSink` receives `HTTPCookie`s and returns how many were stored;
  /// `passwordSink` the logins, returning how many were saved.
  public func apply(_ payload: BrowserImportPayload, cookieSink: (([HTTPCookie]) async -> Int)? = nil,
                    passwordSink: (([ImportedPassword]) async -> Int)? = nil) async throws -> BrowserImportSummary {
    var summary = BrowserImportSummary(browser: payload.browser)
    summary.succeeded = payload.succeeded
    summary.failures = payload.failures
    summary.extensions = payload.extensions

    let history = payload.history
    let bookmarks = payload.bookmarks
    let browserTag = payload.browser.displayName.lowercased()
    if !history.isEmpty || bookmarks != nil {
      let counts = try await database.writer.write { db in
        let historyCounts = try Self.writeHistory(history, in: db)
        let bookmarkCounts = try bookmarks.map { try Self.writeBookmarks($0, browserTag: browserTag, in: db) } ?? (bookmarks: 0, tags: 0)
        return (historyCounts.items, historyCounts.visits, bookmarkCounts.bookmarks, bookmarkCounts.tags)
      }
      summary.historyItems = counts.0
      summary.visits = counts.1
      summary.bookmarks = counts.2
      summary.tags = counts.3
    }

    var created: [Workspace] = []
    if let bookmarks, let favorites = favoritesWorkspace(bookmarks) { created.append(favorites) }
    var unnamedFolders: [UUID] = []
    created += payload.session.map { makeWorkspace($0, unnamedFolders: &unnamedFolders) }
    // A second import of the same windows or spaces (setup's import, then Import from Browser; or the same browser
    // twice) adds nothing for them: history and bookmarks already de-duplicate.
    created.removeAll(where: isAlreadyImported)
    // Favorites past the applet places that an earlier import already made locked pages (its "Favorites" folder) don't
    // come in again: with every space already imported, they'd make a new "Favorites" workspace each time.
    let lockedPages = Set(library.workspacesArray.flatMap(\.tabs).filter(\.locked).compactMap { ($0.lockedURL ?? $0.url).map(Self.pageKey) })
    let overflow = addApplets(payload.applets, summary: &summary).filter { !lockedPages.contains(Self.pageKey($0.url)) }
    if !overflow.isEmpty {
      let target = created.first { !payload.session.isEmpty && $0.title != "Favorites" } ?? {
        let workspace = Workspace(title: "Favorites", icon: "⭐️")
        created.append(workspace)
        return workspace
      }()
      addFavoritesFolder(overflow, to: target)
    }
    var index = CreateWorkspaceUseCase.insertionIndex(in: library)
    for workspace in created {
      library.insertIntoWorkspaces(workspace, at: index)
      index += 1
      summary.tabs += workspace.tabs.count
      summary.lockedPages += workspace.tabs.filter(\.locked).count
      summary.sidePages += workspace.tabs.filter(\.displayInSideView).count
      summary.folders += workspace.folders.count
    }
    summary.workspaces = created.count
    // Only folders whose workspace came in (one already imported was left out, and its folder with it).
    let createdFolders = Set(created.flatMap(\.folders).map(\.id))
    summary.unnamedFolders = unnamedFolders.filter(createdFolders.contains)
    if library.currentWorkspace == nil, let first = created.first { library.currentWorkspace = first }

    if let cookieSink, !payload.cookies.isEmpty {
      let cookies = payload.cookies.compactMap(\.httpCookie)
      var stored = 0
      for start in stride(from: 0, to: cookies.count, by: Self.cookieBatchSize) {
        stored += await cookieSink(Array(cookies[start..<min(start + Self.cookieBatchSize, cookies.count)]))
      }
      summary.cookies = stored
    }
    if let passwordSink, !payload.passwords.isEmpty {
      summary.passwords = await passwordSink(payload.passwords)
    }
    return summary
  }

  // MARK: Applets

  /// Arc favorites / Zen essentials into the shared applets (pages already there are skipped); returns the ones that
  /// didn't fit.
  func addApplets(_ sources: [ImportedSessionTab], summary: inout BrowserImportSummary) -> [ImportedSessionTab] {
    var overflow: [ImportedSessionTab] = []
    var known = Set(library.applets(in: .shared).compactMap { $0.url.map(Self.pageKey) })
    for source in sources where known.insert(Self.pageKey(source.url)).inserted {
      guard library.applets(in: .shared).count < BrowserLibrary.maxApplets else {
        overflow.append(source)
        continue
      }
      let tab = BrowserTab(url: source.url, title: source.title ?? "")
      tab.overriddenTitle = source.overriddenTitle
      library.insertApplet(tab, in: .shared)
      summary.applets += 1
    }
    return overflow
  }

  /// Favorites past the applet places: locked pages in a "Favorites" folder at the top of `workspace`.
  func addFavoritesFolder(_ sources: [ImportedSessionTab], to workspace: Workspace) {
    let folder = PageFolder(name: "Favorites", icon: "star.fill")
    workspace.insertFolder(folder)
    for (offset, source) in sources.enumerated() {
      let tab = BrowserTab(url: source.url, title: source.title ?? "")
      tab.overriddenTitle = source.overriddenTitle
      tab.locked = true
      tab.lockedURL = source.url
      workspace.insertIntoTabs(tab, at: offset)
      tab.setMembership(FolderMembership(folderID: folder.id))
    }
    FolderLayout.normalize(workspace)
    workspace.primaryTab = workspace.primaryTabs.first
  }

  /// The library already has a workspace of this name holding every page of `workspace` (it came from an earlier
  /// import, maybe rearranged since; an empty space, any of that name). A window that gained pages, or a renamed
  /// workspace, still comes in.
  func isAlreadyImported(_ workspace: Workspace) -> Bool {
    let pages = Set(workspace.tabs.compactMap { ($0.lockedURL ?? $0.url).map(Self.pageKey) })
    guard let title = workspace.title else { return false }
    return library.workspacesArray.contains { existing in
      existing !== workspace && existing.title?.caseInsensitiveCompare(title) == .orderedSame
        && pages.isSubset(of: Set(existing.tabs.compactMap { ($0.lockedURL ?? $0.url).map(Self.pageKey) }))
    }
  }

  nonisolated static func pageKey(_ url: URL) -> String {
    var string = url.absoluteString.lowercased()
    if string.hasSuffix("/") { string.removeLast() }
    return string
  }

  // MARK: History

  /// A visit's url and its time as the database keeps it. GRDB stores a date as text ("yyyy-MM-dd HH:mm:ss.SSS", whole
  /// milliseconds), so the key is that text: a key from the time rounded to the millisecond missed about half the visits
  /// already there (Chrome, Firefox and Safari times have finer fractions, which the stored text cuts off) and a
  /// re-import added them again.
  nonisolated static func visitKey(_ url: String, _ date: Date) -> String {
    visitKey(url, stored: date.databaseValue)
  }

  /// A visit row's key from its stored `visitedAt` (text as GRDB writes it; any other storage through its date).
  nonisolated static func visitKey(_ url: String, stored value: DatabaseValue) -> String {
    if let text = String.fromDatabaseValue(value) { return "\(url)\u{1}\(text)" }
    if let date = Date.fromDatabaseValue(value), let text = String.fromDatabaseValue(date.databaseValue) { return "\(url)\u{1}\(text)" }
    return "\(url)\u{1}\(value)"
  }

  /// A time a visit can have: finite, from 1990 to a day from now. A corrupt file's (year 1, Safari's `1e300`, Orion's
  /// `Int64.max`) is left out, so history gets no visits from year 1 or the far future.
  nonisolated static func isPlausibleVisitDate(_ date: Date, now: Date = Date()) -> Bool {
    let t = date.timeIntervalSince1970
    return t.isFinite && t >= 631_152_000 && t <= now.timeIntervalSince1970 + 86_400
  }

  nonisolated static func writeHistory(_ visits: [ImportedVisit], in db: Database) throws -> (items: Int, visits: Int) {
    guard !visits.isEmpty else { return (0, 0) }
    let now = Date()
    let visits = visits.filter { isPlausibleVisitDate($0.date, now: now) }
    guard !visits.isEmpty else { return (0, 0) }
    var existing = Set<String>()
    let rows = try Row.fetchCursor(db, sql: "SELECT historyItem.url AS url, historyVisit.visitedAt AS date FROM historyVisit JOIN historyItem ON historyItem.id = historyVisit.itemId")
    while let row = try rows.next() {
      if let url: String = row["url"] { existing.insert(visitKey(url, stored: row["date"])) }
    }
    var items: [String: HistoryItemRecord] = [:]
    var insertedVisits = 0
    for visit in visits.sorted(by: { $0.date < $1.date }) {
      guard existing.insert(visitKey(visit.url, visit.date)).inserted else { continue }
      var item: HistoryItemRecord
      if let cached = items[visit.url] {
        item = cached
      } else if let stored = try HistoryItemRecord.filter(Column("url") == visit.url).fetchOne(db) {
        item = stored
      } else {
        item = HistoryItemRecord(id: nil, url: visit.url, title: nil, overriddenTitle: nil, faviconURL: nil, visitCountScore: 0, visitCount: 0, lastVisitAt: nil)
        try item.insert(db)
      }
      if !visit.title.isEmpty, visit.date >= (item.lastVisitAt ?? .distantPast) { item.title = visit.title }
      item.visitCountScore += AddToHistoryUseCase.visitScore
      item.visitCount += 1
      item.lastVisitAt = max(item.lastVisitAt ?? .distantPast, visit.date)
      items[visit.url] = item
      var record = HistoryVisitRecord(id: nil, itemId: item.id!, visitedAt: visit.date, title: visit.title.isEmpty ? nil : visit.title,
                                      score: AddToHistoryUseCase.visitScore, workspaceId: nil, tabId: nil)
      try record.insert(db)
      insertedVisits += 1
    }
    for item in items.values { try item.update(db) }
    return (items.count, insertedVisits)
  }

  // MARK: Bookmarks

  /// Old rule: a bookmark title of fewer than three words names the page.
  nonisolated static func overriddenTitle(forBookmark title: String) -> String? {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.split(whereSeparator: \.isWhitespace).count < 3 else { return nil }
    return trimmed
  }

  nonisolated static func writeBookmarks(_ bookmarks: ImportedBookmarks, browserTag: String, in db: Database) throws -> (bookmarks: Int, tags: Int) {
    var seen = Set<String>()
    for entry in (bookmarks.bar + bookmarks.other).flatMap({ $0.flattened() }) {
      let url = entry.bookmark.url
      guard BrowserImporter.isImportableURL(url), URL(string: url) != nil else { continue }
      var item = try HistoryItemRecord.filter(Column("url") == url).fetchOne(db)
        ?? HistoryItemRecord(id: nil, url: url, title: nil, overriddenTitle: nil, faviconURL: nil, visitCountScore: 0, visitCount: 0, lastVisitAt: nil)
      let title = entry.bookmark.title.trimmingCharacters(in: .whitespacesAndNewlines)
      if item.title?.isEmpty ?? true, !title.isEmpty { item.title = title }
      if item.overriddenTitle == nil { item.overriddenTitle = overriddenTitle(forBookmark: title) }
      try item.save(db)
      seen.insert(url)
    }
    return (seen.count, 0)
  }

  /// The bookmarks bar as a "Favorites" ⭐️ workspace when it holds 1–29 pages (old behaviour).
  func favoritesWorkspace(_ bookmarks: ImportedBookmarks) -> Workspace? {
    let favorites = bookmarks.bar.flatMap { $0.flattened() }.filter { BrowserImporter.isImportableURL($0.bookmark.url) }
    guard !favorites.isEmpty, favorites.count < Self.favoritesWorkspaceLimit else { return nil }
    let workspace = Workspace(title: "Favorites", icon: "⭐️")
    for favorite in favorites {
      guard let url = URL(string: favorite.bookmark.url) else { continue }
      let tab = BrowserTab(url: url, title: favorite.bookmark.title)
      tab.overriddenTitle = Self.overriddenTitle(forBookmark: favorite.bookmark.title)
      workspace.addToTabs(tab)
    }
    workspace.primaryTab = workspace.primaryTabs.first
    return workspace.tabs.isEmpty ? nil : workspace
  }

  // MARK: Open tabs

  /// An Arc / Zen space (or a browser window). Their folders become folders (`PageFolder`), and the folders inside them
  /// dividers there (one level of folders; deeper ones are named by their path below the folder).
  func makeWorkspace(_ source: ImportedSessionWorkspace) -> Workspace {
    var unnamed: [UUID] = []
    return makeWorkspace(source, unnamedFolders: &unnamed)
  }

  /// As above; `unnamedFolders` gets the folders made from tab groups without a name of their own.
  func makeWorkspace(_ source: ImportedSessionWorkspace, unnamedFolders: inout [UUID]) -> Workspace {
    let workspace = Workspace(title: source.title, icon: source.icon)
    var folders: [String: PageFolder] = [:]
    for tabSource in source.tabs {
      let tab = BrowserTab(url: tabSource.url, title: tabSource.title ?? "")
      tab.overriddenTitle = tabSource.overriddenTitle
      tab.displayInSideView = tabSource.displayInSideView
      tab.locked = tabSource.locked
      if tabSource.locked { tab.lockedURL = tabSource.url }
      workspace.addToTabs(tab)
      let path = tabSource.folders
      guard let name = path.first, !tab.displayInSideView else { continue }
      let folder: PageFolder
      if let existing = folders[name] {
        folder = existing
      } else {
        folder = PageFolder(name: name)
        workspace.insertFolder(folder)
        folders[name] = folder
        if tabSource.folderIsUnnamed { unnamedFolders.append(folder.id) }
      }
      var divider: PageDivider?
      if path.count > 1 {
        let dividerName = path.dropFirst().joined(separator: "/")
        if let existing = folder.dividers.first(where: { $0.name == dividerName }) {
          divider = existing
        } else {
          let new = PageDivider(name: dividerName)
          folder.insertDivider(new, at: folder.dividers.count)
          divider = new
        }
      }
      tab.setMembership(FolderMembership(folderID: folder.id, dividerID: divider?.id))
    }
    FolderLayout.normalize(workspace)
    workspace.primaryTab = workspace.primaryTabs.first
    workspace.secondaryTab = workspace.secondaryTabs.first
    return workspace
  }
}
