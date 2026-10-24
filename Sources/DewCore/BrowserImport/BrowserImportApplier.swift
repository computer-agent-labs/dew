import Foundation
import GRDB

/// Writes a `BrowserImportPayload` into Dew (the "import" half of the old migrators), without `try!` or main-thread
/// database work:
/// - history → history items + visits (score 100 per visit, like a real visit), de-duplicated on (URL, time) so a
///   re-import adds nothing;
/// - bookmarks → history items: short titles
///   (< 3 words) become the page's overridden title; a bookmarks bar with fewer than 30 pages also becomes a
///   "Favorites" ⭐️ workspace;
/// - open tabs → one workspace per window / Arc space (Arc folders → a locked parent page, split views → side);
/// - cookies → `cookieSink` (the engine's `setCookies`) with every attribute, in batches.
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

  /// Applies everything in `payload`. `cookieSink` receives `HTTPCookie`s and returns how many were stored.
  public func apply(_ payload: BrowserImportPayload, cookieSink: (([HTTPCookie]) async -> Int)? = nil) async throws -> BrowserImportSummary {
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
    created += payload.session.map(makeWorkspace)
    var index = CreateWorkspaceUseCase.insertionIndex(in: library)
    for workspace in created {
      library.insertIntoWorkspaces(workspace, at: index)
      index += 1
      summary.tabs += workspace.tabs.count
    }
    summary.workspaces = created.count
    if library.currentWorkspace == nil, let first = created.first { library.currentWorkspace = first }

    if let cookieSink, !payload.cookies.isEmpty {
      let cookies = payload.cookies.compactMap(\.httpCookie)
      var stored = 0
      for start in stride(from: 0, to: cookies.count, by: Self.cookieBatchSize) {
        stored += await cookieSink(Array(cookies[start..<min(start + Self.cookieBatchSize, cookies.count)]))
      }
      summary.cookies = stored
    }
    return summary
  }

  // MARK: History

  nonisolated static func visitKey(_ url: String, _ date: Date) -> String {
    "\(url)\u{1}\(Int64((date.timeIntervalSince1970 * 1000).rounded()))"
  }

  nonisolated static func writeHistory(_ visits: [ImportedVisit], in db: Database) throws -> (items: Int, visits: Int) {
    guard !visits.isEmpty else { return (0, 0) }
    var existing = Set<String>()
    let rows = try Row.fetchCursor(db, sql: "SELECT historyItem.url AS url, historyVisit.visitedAt AS date FROM historyVisit JOIN historyItem ON historyItem.id = historyVisit.itemId")
    while let row = try rows.next() {
      if let url: String = row["url"], let date: Date = row["date"] { existing.insert(visitKey(url, date)) }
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

  /// An Arc space (or a browser window). Arc's folders become folders (`PageFolder`), and the folders inside them
  /// dividers there (one level of folders; deeper ones are named by their path below the folder).
  func makeWorkspace(_ source: ImportedSessionWorkspace) -> Workspace {
    let workspace = Workspace(title: source.title, icon: source.icon)
    var folders: [String: PageFolder] = [:]
    for tabSource in source.tabs {
      let tab = BrowserTab(url: tabSource.url, title: tabSource.title ?? "")
      tab.overriddenTitle = tabSource.overriddenTitle
      tab.displayInSideView = tabSource.displayInSideView
      tab.locked = tabSource.locked
      if tabSource.locked { tab.lockedURL = tabSource.url }
      workspace.addToTabs(tab)
      let path = (tabSource.folderPath ?? "").split(separator: "/", omittingEmptySubsequences: true).map(String.init)
      guard let name = path.first, !tab.displayInSideView else { continue }
      let folder: PageFolder
      if let existing = folders[name] {
        folder = existing
      } else {
        folder = PageFolder(name: name)
        workspace.insertFolder(folder)
        folders[name] = folder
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
