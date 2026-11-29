import Foundation
import GRDB

/// Maps a `LegacySnapshot` (a SigmaOS Core Data store) into Dew's model + history.
///
/// Best-effort and idempotent: UUIDs are preserved, workspaces/tabs that already exist are skipped, and the source
/// store UUID is recorded so a re-run doesn't duplicate. The special "Shared with me" workspace is imported only when it
/// has pages (as Dew's inbox). Cookies are handled separately (engine `setCookies`).
@MainActor
public struct LegacyImportService {
  public struct Summary: Equatable, Sendable {
    public var workspaces = 0
    public var archivedWorkspaces = 0
    public var tabs = 0
    public var historyItems = 0
    public var visits = 0
    public var pagePreferences = 0
    public var skippedExisting = 0
    public var alreadyImported = false

    /// What came over, for the toast: "1 workspace, 2 pages, 3 history items and 1 login." `logins`: nil when there were none
    /// to bring.
    public func text(logins: Int? = nil) -> String {
      func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n) " + (n == 1 ? one : many) }
      var parts = [count(workspaces + archivedWorkspaces, "workspace", "workspaces"), count(tabs, "page", "pages"),
                   count(historyItems, "history item", "history items")]
      if let logins { parts.append(count(logins, "login", "logins")) }
      return parts.dropLast().joined(separator: ", ") + " and " + parts.last! + "."
    }
  }

  public let library: BrowserLibrary
  public let database: AppDatabase

  public init(library: BrowserLibrary, database: AppDatabase) {
    self.library = library
    self.database = database
  }

  public static func importedMarker(_ snapshot: LegacySnapshot) -> String? { snapshot.sourceStoreUUID }

  /// Records that a login import read every SigmaOS login store it found (`AppStateKey.legacyLoginsMarker`).
  public static func markLoginsRead(in database: AppDatabase) async {
    try? await database.writer.write { db in try AppStateRecord(key: AppStateKey.legacyLoginsMarker, value: "1").upsert(db) }
  }

  /// Applies the snapshot. `force` re-imports even when this source store was imported before.
  @discardableResult
  public func apply(_ snapshot: LegacySnapshot, force: Bool = false) throws -> Summary {
    var summary = Summary()
    if !force, let marker = snapshot.sourceStoreUUID,
       let existing = try database.writer.read({ db in try AppStateRecord.fetchOne(db, key: AppStateKey.legacyImportMarker)?.value }),
       existing == marker {
      summary.alreadyImported = true
      return summary
    }

    let existingTabIDs = Set(library.allTabs.map(\.id) + library.archivedWorkspaces.flatMap(\.tabs).map(\.id) + library.allApplets.map(\.id))
    for lw in snapshot.workspaces {
      if library.workspace(withID: lw.id) != nil { summary.skippedExisting += 1; continue }
      if lw.isSharedWithMe && lw.tabs.isEmpty { continue }
      // SigmaOS's quick workspaces: ordinary workspaces now, except an unused one no site names, the
      // "+" a window was left on, which goes.
      if lw.autoClosing, !lw.isPrivate, !lw.isArchived, lw.tabs.allSatisfy({ ($0.url ?? "").hasPrefix(BrowserTab.newPageURLPrefix) }),
         !snapshot.pagePreferences.contains(where: { $0.openIn == lw.id.uuidString }) { continue }
      let ws = Workspace(id: lw.id, title: lw.title, icon: lw.icon)
      ws.iconURL = lw.iconURL.flatMap(URL.init(string:))
      ws.isPrivate = lw.isPrivate
      // SigmaOS's Separate Profiles: a profile of its own, keyed by the workspace's id (its Chromium profile's).
      if !lw.isPrivate && lw.separateCookies { ws.profileID = ws.id }
      ws.closesWhenEmpty = lw.autoClosing && lw.isPrivate
      ws.showBadge = lw.showBadge
      ws.pinnedExtensionIds = Array(lw.pinnedExtensionIDs.prefix(3))
      ws.activeExtensionIds = lw.activeExtensionIDs
      if lw.isArchived {
        library.addToArchivedWorkspaces(ws)
        ws.archivedTimestamp = lw.archivedTimestamp ?? Date()
        summary.archivedWorkspaces += 1
      } else {
        library.insertIntoWorkspaces(ws, at: CreateWorkspaceUseCase.insertionIndex(in: library))
        summary.workspaces += 1
      }
      var byID: [UUID: BrowserTab] = [:]
      for lt in lw.tabs where !existingTabIDs.contains(lt.id) {
        let tab = BrowserTab(id: lt.id, url: lt.url.flatMap(URL.init(string:)), title: lt.title)
        tab.overriddenTitle = lt.overriddenTitle
        tab.faviconURL = lt.faviconURL.flatMap(URL.init(string:))
        tab.displayInSideView = lt.displayInSideView
        tab.locked = lt.locked
        tab.lockedURL = lt.lockedURL.flatMap(URL.init(string:))
        tab.collapseChildren = lt.collapseChildren
        ws.addToTabs(tab)
        tab.parent = lt.parentID.flatMap { byID[$0] }
        byID[lt.id] = tab
        summary.tabs += 1
      }
      ws.primaryTab = lw.primaryTabID.flatMap { byID[$0] }
      ws.secondaryTab = lw.secondaryTabID.flatMap { byID[$0] }
    }
    if let currentID = snapshot.currentWorkspaceID, let current = library.workspaces.first(where: { $0.id == currentID }),
       library.currentWorkspace == nil || library.currentWorkspace?.tabs.isEmpty == true {
      library.currentWorkspace = current
    }

    for lp in snapshot.pagePreferences {
      guard let host = lp.host else {
        // The default row (Preferences › External links, Websites › Default), unless it was already changed here.
        let current = library.defaultPagePreference
        guard SitePreferenceRules.matchesDefault(current, defaultPreference: current) else { continue }
        Self.applyDefault(lp, to: current)
        continue
      }
      if library.pagePreferences.contains(where: { PagePreference.normalizedHost($0.host) == PagePreference.normalizedHost(host) }) { continue }
      let p = PagePreference(id: lp.id ?? UUID(), host: host)
      p.camera = lp.camera.flatMap(PagePreference.Permission.init(rawValue:))
      p.microphone = lp.microphone.flatMap(PagePreference.Permission.init(rawValue:))
      p.location = lp.location.flatMap(PagePreference.Permission.init(rawValue:))
      p.notifications = lp.notifications.flatMap(PagePreference.Permission.init(rawValue:))
      p.autoPlay = lp.autoplay.flatMap(PagePreference.Permission.init(rawValue:))
      p.adBlockSetting = lp.adBlocker.map { $0 == 1 ? .on : .off }
      p.zoomFactor = lp.zoomFactor
      p.userAgent = lp.userAgent
      p.openInWorkspace = PagePreference.OpenInWorkspace(stringValue: lp.openIn)
      library.addPagePreference(p)
      summary.pagePreferences += 1
    }
    // SigmaOS's "Add to workspace" rows become "always open in" rules, and its "Preview links" switch the preview mode.
    library.adoptLegacyLinkRules()
    if library.defaultPagePreference.popOutSetting == .off, library.linkPreviewMode == .always { library.linkPreviewMode = .never }

    let history = snapshot.history
    let tags = snapshot.tags
    let marker = snapshot.sourceStoreUUID
    let counts = try database.writer.write { db -> (Int, Int) in
      var items = 0, visits = 0
      let now = Date()
      for h in history {
        let stored = try HistoryItemRecord.filter(Column("url") == h.url).fetchOne(db)
        var item = stored
          ?? HistoryItemRecord(id: nil, url: h.url, title: nil, overriddenTitle: nil, faviconURL: nil, visitCountScore: 0, visitCount: 0, lastVisitAt: nil)
        // The visits to bring: a time a corrupt store can't have is left out, and so is a visit already here (the same
        // history brought before under another marker: the cloud session after the local store or the other way round,
        // a store without its metadata, `force`).
        var known = Set<String>()
        if let id = stored?.id {
          let rows = try Row.fetchCursor(db, sql: "SELECT visitedAt FROM historyVisit WHERE itemId = ?", arguments: [id])
          while let row = try rows.next() { known.insert(BrowserImportApplier.visitKey(h.url, stored: row["visitedAt"])) }
        }
        let timed = h.visits.map { (visit: $0, time: $0.time ?? h.lastVisitTime ?? now) }
          .filter { BrowserImportApplier.isPlausibleVisitDate($0.time, now: now) }
        let fresh = timed.filter { !known.contains(BrowserImportApplier.visitKey(h.url, $0.time)) }
        // The counts come with the visits: an item seen before adds only the new visits' share of them, and nothing when
        // it brings no visits (the store's visits unreadable): its counts can't be told apart from the ones already here.
        let share = stored == nil ? 1 : (h.visits.isEmpty ? 0 : Double(fresh.count) / Double(h.visits.count))
        item.overriddenTitle = item.overriddenTitle ?? h.overriddenTitle
        item.faviconURL = item.faviconURL ?? h.faviconURL
        item.title = item.title ?? h.visits.last(where: { $0.title?.isEmpty == false })?.title
        item.visitCountScore += h.visitCountScore * share
        item.visitCount += Int((Double(h.visitCount) * share).rounded())
        let lastVisit = h.lastVisitTime.flatMap { BrowserImportApplier.isPlausibleVisitDate($0, now: now) ? $0 : nil }
        if let lastVisit { item.lastVisitAt = max(item.lastVisitAt ?? .distantPast, lastVisit) }
        try item.save(db)
        items += 1
        for v in fresh {
          var visit = HistoryVisitRecord(id: nil, itemId: item.id!, visitedAt: v.time, title: v.visit.title, score: v.visit.score,
                                         workspaceId: nil, tabId: nil)
          try visit.insert(db)
          visits += 1
        }
      }
      if let marker { try AppStateRecord(key: AppStateKey.legacyImportMarker, value: marker).upsert(db) }
      return (items, visits)
    }
    summary.historyItems = counts.0
    summary.visits = counts.1
    // Its tags go on Shelves, as this Mac's own did (`TagShelves`), in the old order (the reader's).
    library.shelveTags(Self.tagShelfSource(tags: tags, history: history))
    return summary
  }

  /// SigmaOS's tags and tagged pages for `BrowserLibrary.shelveTags`.
  static func tagShelfSource(tags: [LegacyTag], history: [LegacyHistoryItem]) -> TagShelves.Source {
    let known = Set(tags.map(\.id))
    return TagShelves.Source(
      tags: tags.enumerated().map { index, tag in
        TagShelves.Tag(id: tag.id.uuidString, name: tag.name ?? "Tag", color: tag.color ?? "quick", sortKey: Double(index))
      },
      pages: history.compactMap { h in
        let tagIDs = h.tagIDs.filter(known.contains).map(\.uuidString)
        guard !tagIDs.isEmpty else { return nil }
        let title = h.overriddenTitle ?? h.visits.last(where: { $0.title?.isEmpty == false })?.title ?? ""
        return TagShelves.Page(url: h.url, title: title, keepsTitle: h.overriddenTitle != nil, lastVisit: h.lastVisitTime, tagIDs: tagIDs)
      })
  }

  /// The imported default row onto the library's: the settings it sets replace the base defaults, the ones it leaves
  /// unset ("inherit", i.e. the base default) stay.
  private static func applyDefault(_ lp: LegacyPagePreference, to p: PagePreference) {
    if let v = lp.camera.flatMap(PagePreference.Permission.init(rawValue:)) { p.camera = v }
    if let v = lp.microphone.flatMap(PagePreference.Permission.init(rawValue:)) { p.microphone = v }
    if let v = lp.location.flatMap(PagePreference.Permission.init(rawValue:)) { p.location = v }
    if let v = lp.notifications.flatMap(PagePreference.Permission.init(rawValue:)) { p.notifications = v }
    if let v = lp.autoplay.flatMap(PagePreference.Permission.init(rawValue:)) { p.autoPlay = v }
    if let v = lp.adBlocker { p.adBlockSetting = v == 1 ? .on : .off }
    if let v = lp.popOutsEnabled { p.popOutSetting = v ? .on : .off }
    if let v = lp.zoomFactor { p.zoomFactor = v }
    if let v = lp.userAgent { p.userAgent = v }
    if let v = PagePreference.OpenInWorkspace(stringValue: lp.openIn) { p.openInWorkspace = v }
  }
}
