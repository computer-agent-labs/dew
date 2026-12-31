import Foundation
import GRDB

/// Everything the command bar needs from history, captured off the main actor (`HistoryStore.indexSnapshot()`).
public struct HistoryIndexSnapshot: Sendable {
  /// Items sorted by `visitScore` descending.
  public var entries: [HistoryEntry]
  public var itemIDs: [Int64]
  /// Summed visit score per workspace and item (+ latest visit).
  public var workspaceScores: [UUID: [Int64: WorkspaceScore]]
  /// The newest visit it counts (nil: none): visits recorded before the index loaded and already in it aren't counted again.
  public var lastVisitID: Int64? = nil
  /// The latest visit `(visitedAt, id)` for each history item (matches `HistoryStore.updateTitle`'s ordering so a late
  /// older visit never makes the index drop a newer visit's delayed title).
  public var latestVisitByItem: [Int64: VisitOrder] = [:]

  public struct VisitOrder: Sendable, Equatable {
    public var visitedAt: Date
    public var id: Int64
    public init(visitedAt: Date, id: Int64) { self.visitedAt = visitedAt; self.id = id }
    public func isNewerOrSame(as other: VisitOrder) -> Bool {
      visitedAt != other.visitedAt ? visitedAt > other.visitedAt : id >= other.id
    }
  }
  /// Prebuilt lookup tables populated off-main in `HistoryStore.indexSnapshot()` so `HistoryIndex.apply` swaps in O(1).
  public var idByURL: [URL: UUID]? = nil
  public var entryByItemID: [Int64: HistoryEntry]? = nil
  public var itemIDByURL: [String: Int64]? = nil
  public var indexByItemID: [Int64: Int]? = nil
  /// The store's count of removals when it was read (`HistoryStore.removals`).
  public var storeRemovals = 0

  public struct WorkspaceScore: Sendable, Equatable {
    public var score: Double
    public var lastVisit: Date
  }
}

/// In-memory mirror of the history the command bar reads on every presentation: items pre-sorted by visit score,
/// per-workspace scores (empty-state Top Hits). Loaded off-main at launch, then updated incrementally for every
/// recorded visit — `entries` is an O(1) read.
@MainActor
public final class HistoryIndex {
  public private(set) var entries: [HistoryEntry] = []
  public private(set) var isLoaded = false
  private var itemIDs: [Int64] = []
  private var indexByItemID: [Int64: Int] = [:]
  private var itemIDByURL: [String: Int64] = [:]
  private var latestVisitByItem: [Int64: HistoryIndexSnapshot.VisitOrder] = [:]
  private var entryByItemID: [Int64: HistoryEntry] = [:]
  private var idByURL: [URL: UUID] = [:]
  private var workspaceScores: [UUID: [Int64: HistoryIndexSnapshot.WorkspaceScore]] = [:]
  private var cachedWorkspaceTopHits: [UUID: (limit: Int, entries: [HistoryEntry])] = [:]
  private enum PendingUpdate {
    case local(AddToHistoryUseCase.Result, tabID: UUID?)
    case synced(HistoryStore.SyncedItemChange)
    var visitID: Int64? {
      switch self {
      case let .local(result, _): return result.visit.id
      case let .synced(change): return change.maxVisitID
      }
    }
  }
  /// Visits and synced item changes that arrived before initial load finished or while a reload snapshot was in flight.
  private var pending: [PendingUpdate] = []
  /// Delayed title updates that arrived before load finished or while a reload snapshot was being read.
  private var pendingTitles: [(visitID: Int64, url: URL, title: String)] = []
  /// Number of `store.indexSnapshot()` reads currently in flight.
  private var activeSnapshotReads = 0
  /// Bumped whenever `removeItems` runs so an in-flight `applySyncedItems(_:from:)` falls back to a clean reload.
  private var removalGeneration = 0
  /// Called after `entries` changed; the command bar re-indexes history off the main actor. `reloaded`: pages may be gone
  /// (a load, a reload, removals), so what it indexed before isn't read again; not for a recorded visit or pages synced in,
  /// which only add or move pages.
  public var didChange: ((_ reloaded: Bool) -> Void)?
  /// A reload under way may hold removals: the reload that's applied (the latest) reports `reloaded`, even one that only
  /// adds pages (`reload(from:keepsIndexedHistory:)`).
  private var reloadRemoves = false
  /// The store's count of removals in the snapshot applied last (nil: none yet).
  private var appliedStoreRemovals: Int?

  public init() {}

  /// Stable UUID for an INTEGER history item id.
  public nonisolated static func uuid(forItemID id: Int64) -> UUID {
    var bytes = [UInt8](repeating: 0, count: 16)
    bytes[0] = 0x51; bytes[1] = 0x6D // "Qm" marker
    withUnsafeBytes(of: id.bigEndian) { raw in for (i, b) in raw.enumerated() { bytes[8 + i] = b } }
    return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                       bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
  }

  public func load(from store: HistoryStore) async {
    reloadGeneration += 1
    let generation = reloadGeneration
    activeSnapshotReads += 1
    let snapshot = try? await store.indexSnapshot()
    activeSnapshotReads -= 1
    guard let snapshot, generation == reloadGeneration else {
      if snapshot == nil, generation == reloadGeneration { isLoaded = true }
      if activeSnapshotReads == 0 {
        pending = []
        pendingTitles = []
      }
      return
    }
    apply(snapshot)
  }

  public func apply(_ snapshot: HistoryIndexSnapshot) {
    apply(snapshot, reloaded: true)
  }

  private func apply(_ snapshot: HistoryIndexSnapshot, reloaded: Bool) {
    reloadRemoves = false
    appliedStoreRemovals = snapshot.storeRemovals
    entries = snapshot.entries
    itemIDs = snapshot.itemIDs
    workspaceScores = snapshot.workspaceScores
    latestVisitByItem = snapshot.latestVisitByItem
    cachedWorkspaceTopHits.removeAll(keepingCapacity: true)
    if let prebuiltURL = snapshot.idByURL, let prebuiltItems = snapshot.entryByItemID,
       let prebuiltItemIDs = snapshot.itemIDByURL, let prebuiltIndices = snapshot.indexByItemID {
      idByURL = prebuiltURL
      entryByItemID = prebuiltItems
      itemIDByURL = prebuiltItemIDs
      indexByItemID = prebuiltIndices
    } else {
      var byURL: [URL: UUID] = [:]
      var byItemID: [Int64: HistoryEntry] = [:]
      var idForURL: [String: Int64] = [:]
      var idxByItemID: [Int64: Int] = [:]
      byURL.reserveCapacity(entries.count)
      byItemID.reserveCapacity(entries.count)
      idForURL.reserveCapacity(entries.count)
      idxByItemID.reserveCapacity(entries.count)
      for (i, entry) in entries.enumerated() {
        let key = entry.url.baseURL == nil ? entry.url : entry.url.absoluteURL
        if byURL[key] == nil { byURL[key] = entry.id }
        if i < itemIDs.count {
          let itemID = itemIDs[i]
          if byItemID[itemID] == nil { byItemID[itemID] = entry }
          if idForURL[entry.url.absoluteString] == nil { idForURL[entry.url.absoluteString] = itemID }
          if idxByItemID[itemID] == nil { idxByItemID[itemID] = i }
        }
      }
      idByURL = byURL
      entryByItemID = byItemID
      itemIDByURL = idForURL
      indexByItemID = idxByItemID
    }
    isLoaded = true
    let queued = pending
    let queuedTitles = pendingTitles
    if activeSnapshotReads == 0 {
      pending = []
      pendingTitles = []
    }
    // Only those the snapshot doesn't have: the others are in its scores already.
    for update in queued where !Self.isCounted(update.visitID, through: snapshot.lastVisitID) {
      switch update {
      case let .local(result, tabID):
        applyNoteVisit(result, tabID: tabID, notify: false)
      case let .synced(change):
        applyItemUpdate(change.item, visitOrder: change.latestVisit, tabID: nil, workspaceVisit: nil)
      }
    }
    for update in queuedTitles {
      _ = applyTitleUpdate(update.title, forVisitID: update.visitID, url: update.url)
    }
    didChange?(reloaded)
  }

  /// History entry id for a page URL (joins open tabs with their history item).
  public func entryID(for url: URL?) -> UUID? {
    guard let url else { return nil }
    return idByURL[url.baseURL == nil ? url : url.absoluteURL]
  }

  /// The page's name as history lists it (`HistoryEntry.displayTitle`), whether or not `url` ends in the slash history
  /// has it with; nil when it has none.
  public func title(for url: URL) -> String? {
    let text = url.absoluteString
    let other = text.hasSuffix("/") ? String(text.dropLast()) : text + "/"
    for key in [text, other] {
      if let itemID = itemIDByURL[key], let title = entryByItemID[itemID]?.displayTitle, !title.isEmpty { return title }
    }
    return nil
  }

  /// A visit was recorded: update the item's score/title/favicon/linked tabs and keep `entries` sorted.
  public func noteVisit(_ result: AddToHistoryUseCase.Result, tabID: UUID?) {
    guard isLoaded else { pending.append(.local(result, tabID: tabID)); return }
    if activeSnapshotReads > 0 { pending.append(.local(result, tabID: tabID)) }
    applyNoteVisit(result, tabID: tabID, notify: true)
  }

  /// Another Mac's visits went in: re-fetch the touched items from SQLite (omitting any cleared or removed since
  /// sync took them in) and apply them in place without reloading all of history or clearing the search index cache.
  public func applySyncedItems(_ itemMaxVisitIDs: [Int64: Int64], from store: HistoryStore) async {
    guard !itemMaxVisitIDs.isEmpty else { return }
    if !isLoaded {
      if activeSnapshotReads > 0 { await reload(from: store) }
      return
    }
    if activeSnapshotReads > 0 {
      await reload(from: store)
      return
    }
    let removeGen = removalGeneration
    let reloadGen = reloadGeneration
    guard let changes = try? await store.syncedItemChanges(for: itemMaxVisitIDs) else {
      await reload(from: store)
      return
    }
    guard removeGen == removalGeneration, reloadGen == reloadGeneration, activeSnapshotReads == 0 else {
      await reload(from: store)
      return
    }
    applySyncedItems(changes)
  }

  /// Applies already-fetched synced item changes in place without reloading all of history or clearing the search
  /// index cache (`didChange?(false)`). Multi-item batches merge in one linear pass instead of per-item array shifts.
  public func applySyncedItems(_ changes: [HistoryStore.SyncedItemChange]) {
    guard !changes.isEmpty else { return }
    guard isLoaded else { pending.append(contentsOf: changes.map(PendingUpdate.synced)); return }
    if activeSnapshotReads > 0 { pending.append(contentsOf: changes.map(PendingUpdate.synced)) }
    if changes.count == 1 {
      let change = changes[0]
      applyItemUpdate(change.item, visitOrder: change.latestVisit, tabID: nil, workspaceVisit: nil)
    } else {
      applySyncedBatch(changes)
    }
    didChange?(false)
  }

  /// Returns the deleted item IDs when every removed visit's item was deleted (so `removeItems(_:)` is exact),
  /// or `nil` when an unmoved tagged item was kept with its visits cleared (caller falls back to `reload(from:)`).
  public static func removableItemIDs(for removed: HistoryStore.Removed) -> Set<Int64>? {
    let deletedIDs = Set(removed.items.compactMap(\.id))
    let keptTaggedItems = Set(removed.visits.map(\.itemId)).subtracting(deletedIDs)
    return keptTaggedItems.isEmpty ? deletedIDs : nil
  }

  /// History items were deleted from the store: drop them in place without re-reading the database. Returns false when
  /// the index hasn't loaded yet or a snapshot reload is in flight (caller falls back to `reload(from:)`).
  @discardableResult
  public func removeItems(_ ids: Set<Int64>) -> Bool {
    guard isLoaded, activeSnapshotReads == 0 else { return false }
    guard !ids.isEmpty else { return true }
    removalGeneration += 1
    var firstRemoved: Int?
    for id in ids {
      guard let idx = indexByItemID.removeValue(forKey: id) else { continue }
      firstRemoved = firstRemoved.map { min($0, idx) } ?? idx
      if let entry = entryByItemID.removeValue(forKey: id) {
        let urlKey = entry.url.baseURL == nil ? entry.url : entry.url.absoluteURL
        if idByURL[urlKey] == entry.id { idByURL.removeValue(forKey: urlKey) }
        if itemIDByURL[entry.url.absoluteString] == id { itemIDByURL.removeValue(forKey: entry.url.absoluteString) }
      }
      latestVisitByItem.removeValue(forKey: id)
    }
    guard let start = firstRemoved else {
      // A reload already dropped them here; what Lazy Search indexed before it may still hold them.
      didChange?(true)
      return true
    }
    var write = start
    for read in start..<entries.count {
      let itemID = itemIDs[read]
      if ids.contains(itemID) { continue }
      if write != read {
        entries[write] = entries[read]
        itemIDs[write] = itemID
      }
      indexByItemID[itemID] = write
      write += 1
    }
    entries.removeSubrange(write..<entries.count)
    itemIDs.removeSubrange(write..<itemIDs.count)
    for wsID in Array(workspaceScores.keys) {
      var scores = workspaceScores[wsID]!
      var changed = false
      for id in ids where scores.removeValue(forKey: id) != nil { changed = true }
      if changed {
        if scores.isEmpty { workspaceScores.removeValue(forKey: wsID) } else { workspaceScores[wsID] = scores }
      }
    }
    cachedWorkspaceTopHits.removeAll(keepingCapacity: true)
    didChange?(true)
    return true
  }

  private func applyNoteVisit(_ result: AddToHistoryUseCase.Result, tabID: UUID?, notify: Bool) {
    let visitOrder = result.visit.id.map { HistoryIndexSnapshot.VisitOrder(visitedAt: result.visit.visitedAt, id: $0) }
    let workspaceVisit = result.visit.workspaceId.flatMap(UUID.init(uuidString:)).map {
      (workspaceID: $0, score: result.visit.score, visitedAt: result.visit.visitedAt)
    }
    applyItemUpdate(result.item, visitOrder: visitOrder, tabID: tabID, workspaceVisit: workspaceVisit)
    if notify { didChange?(false) }
  }

  private func applyItemUpdate(_ item: HistoryItemRecord, visitOrder: HistoryIndexSnapshot.VisitOrder?,
                               tabID: UUID?, workspaceVisit: (workspaceID: UUID, score: Double, visitedAt: Date)?) {
    guard let itemID = item.id, let url = URL(string: item.url) else { return }
    let oldIndex = indexByItemID[itemID]
    var entry: HistoryEntry
    if let oldIndex {
      entry = entries[oldIndex]
    } else {
      entry = HistoryEntry(id: Self.uuid(forItemID: itemID), url: url)
      idByURL[url.baseURL == nil ? url : url.absoluteURL] = entry.id
    }
    itemIDByURL[url.absoluteString] = itemID
    if let visitOrder {
      if latestVisitByItem[itemID].map({ visitOrder.isNewerOrSame(as: $0) }) ?? true {
        latestVisitByItem[itemID] = visitOrder
      }
    }
    // A concurrent synced batch can arrive on the main actor after a newer local visit already bumped this item's
    // score (or vice versa): never let an earlier DB snapshot regress score, title, or lastVisit.
    let isStaleRecord = oldIndex.map { item.visitCountScore < entries[$0].visitScore } ?? false
    if !isStaleRecord {
      entry.overriddenTitle = item.overriddenTitle
      entry.lastVisitTitle = item.title ?? entry.lastVisitTitle
      entry.visitScore = item.visitCountScore
      entry.lastVisit = item.lastVisitAt
      entry.faviconURL = item.faviconURL.flatMap(URL.init(string:))
    }
    if let tabID {
      entry.linkedTabIDs.removeAll { $0 == tabID }
      entry.linkedTabIDs.append(tabID)
    }
    if let oldIndex {
      if isStaleRecord {
        if tabID != nil { entries[oldIndex] = entry }
      } else {
        let staysAfterPrev = oldIndex == 0
          || entries[oldIndex - 1].visitScore > entry.visitScore
          || (entries[oldIndex - 1].visitScore == entry.visitScore && itemIDs[oldIndex - 1] < itemID)
        let staysBeforeNext = oldIndex + 1 == entries.count
          || entries[oldIndex + 1].visitScore < entry.visitScore
          || (entries[oldIndex + 1].visitScore == entry.visitScore && itemIDs[oldIndex + 1] > itemID)
        if staysAfterPrev && staysBeforeNext {
          entries[oldIndex] = entry
        } else {
          entries.remove(at: oldIndex)
          itemIDs.remove(at: oldIndex)
          let insertAt = Self.insertionIndex(in: entries, itemIDs: itemIDs, score: entry.visitScore, itemID: itemID)
          entries.insert(entry, at: insertAt)
          itemIDs.insert(itemID, at: insertAt)
          for i in min(oldIndex, insertAt)...max(oldIndex, insertAt) {
            indexByItemID[itemIDs[i]] = i
          }
        }
      }
    } else {
      let insertAt = Self.insertionIndex(in: entries, itemIDs: itemIDs, score: entry.visitScore, itemID: itemID)
      entries.insert(entry, at: insertAt)
      itemIDs.insert(itemID, at: insertAt)
      for i in insertAt..<itemIDs.count {
        indexByItemID[itemIDs[i]] = i
      }
    }
    entryByItemID[itemID] = entry
    cachedWorkspaceTopHits.removeAll(keepingCapacity: true)
    if let ws = workspaceVisit {
      var scores = workspaceScores[ws.workspaceID] ?? [:]
      var current = scores[itemID] ?? .init(score: 0, lastVisit: ws.visitedAt)
      current.score += ws.score
      current.lastVisit = max(current.lastVisit, ws.visitedAt)
      scores[itemID] = current
      workspaceScores[ws.workspaceID] = scores
    }
  }

  /// Applies multiple synced item changes in O(N + K log K) with a single merge pass instead of K per-item array shifts.
  private func applySyncedBatch(_ changes: [HistoryStore.SyncedItemChange]) {
    var movedByID: [Int64: HistoryEntry] = [:]
    for change in changes {
      let item = change.item
      guard let itemID = item.id, let url = URL(string: item.url) else { continue }
      if let visitOrder = change.latestVisit {
        if latestVisitByItem[itemID].map({ visitOrder.isNewerOrSame(as: $0) }) ?? true {
          latestVisitByItem[itemID] = visitOrder
        }
      }
      if let existing = entryByItemID[itemID] {
        // Never let an earlier DB snapshot regress score, title, or lastVisit.
        if item.visitCountScore < existing.visitScore { continue }
        var entry = existing
        entry.overriddenTitle = item.overriddenTitle
        entry.lastVisitTitle = item.title ?? entry.lastVisitTitle
        entry.visitScore = item.visitCountScore
        entry.lastVisit = item.lastVisitAt
        entry.faviconURL = item.faviconURL.flatMap(URL.init(string:))
        itemIDByURL[url.absoluteString] = itemID
        entryByItemID[itemID] = entry
        if movedByID[itemID] != nil || entry.visitScore != existing.visitScore {
          movedByID[itemID] = entry
        } else if let idx = indexByItemID[itemID] {
          entries[idx] = entry
        }
      } else {
        var entry = HistoryEntry(id: Self.uuid(forItemID: itemID), url: url)
        entry.overriddenTitle = item.overriddenTitle
        entry.lastVisitTitle = item.title ?? ""
        entry.visitScore = item.visitCountScore
        entry.lastVisit = item.lastVisitAt
        entry.faviconURL = item.faviconURL.flatMap(URL.init(string:))
        idByURL[url.baseURL == nil ? url : url.absoluteURL] = entry.id
        itemIDByURL[url.absoluteString] = itemID
        entryByItemID[itemID] = entry
        movedByID[itemID] = entry
      }
    }
    cachedWorkspaceTopHits.removeAll(keepingCapacity: true)
    guard !movedByID.isEmpty else { return }

    let moved = movedByID
      .map { (itemID: $0.key, entry: $0.value) }
      .sorted { $0.entry.visitScore != $1.entry.visitScore ? $0.entry.visitScore > $1.entry.visitScore : $0.itemID < $1.itemID }

    var mergedEntries: [HistoryEntry] = []
    var mergedIDs: [Int64] = []
    let capacity = entries.count + moved.count
    mergedEntries.reserveCapacity(capacity)
    mergedIDs.reserveCapacity(capacity)
    var newIndexByItemID: [Int64: Int] = [:]
    newIndexByItemID.reserveCapacity(capacity)

    var i = 0, j = 0
    while i < entries.count || j < moved.count {
      if i < entries.count, movedByID[itemIDs[i]] != nil {
        i += 1
        continue
      }
      let takeMoved: Bool
      if i >= entries.count {
        takeMoved = true
      } else if j >= moved.count {
        takeMoved = false
      } else {
        let e = entries[i], m = moved[j].entry
        takeMoved = m.visitScore > e.visitScore || (m.visitScore == e.visitScore && moved[j].itemID < itemIDs[i])
      }
      let idx = mergedEntries.count
      if takeMoved {
        mergedEntries.append(moved[j].entry)
        mergedIDs.append(moved[j].itemID)
        newIndexByItemID[moved[j].itemID] = idx
        j += 1
      } else {
        mergedEntries.append(entries[i])
        mergedIDs.append(itemIDs[i])
        newIndexByItemID[itemIDs[i]] = idx
        i += 1
      }
    }
    entries = mergedEntries
    itemIDs = mergedIDs
    indexByItemID = newIndexByItemID
  }

  /// A page's title arrived after its visit was recorded (single-page apps update `document.title` after `pushState` or
  /// `load`): keep the in-memory index aligned so App Scopes and search see the real title immediately.
  public func updateTitle(_ title: String, forVisitID visitID: Int64, url: URL) {
    guard !title.isEmpty else { return }
    if !isLoaded {
      pendingTitles.append((visitID, url, title))
      return
    }
    if activeSnapshotReads > 0 {
      pendingTitles.append((visitID, url, title))
    }
    if applyTitleUpdate(title, forVisitID: visitID, url: url) {
      didChange?(false)
    }
  }

  private func applyTitleUpdate(_ title: String, forVisitID visitID: Int64, url: URL) -> Bool {
    guard !title.isEmpty else { return false }
    let urlKey = url.baseURL == nil ? url : url.absoluteURL
    let itemID = itemIDByURL[url.absoluteString]
    let index: Int
    if let itemID, let idx = indexByItemID[itemID] {
      index = idx
    } else if let id = idByURL[urlKey], let idx = entries.firstIndex(where: { $0.id == id }) {
      index = idx
    } else {
      return false
    }
    if let itemID, let latest = latestVisitByItem[itemID], latest.id != visitID {
      return false
    }
    guard entries[index].lastVisitTitle != title else { return false }
    entries[index].lastVisitTitle = title
    if let itemID {
      entryByItemID[itemID] = entries[index]
      cachedWorkspaceTopHits.removeAll(keepingCapacity: true)
    }
    return true
  }

  static func isCounted(_ visitID: Int64?, through lastVisitID: Int64?) -> Bool {
    guard let visitID, let lastVisitID else { return false }
    return visitID <= lastVisitID
  }

  static func insertionIndex(in entries: [HistoryEntry], itemIDs: [Int64], score: Double, itemID: Int64) -> Int {
    var lo = 0, hi = entries.count
    while lo < hi {
      let mid = (lo + hi) / 2
      let midScore = entries[mid].visitScore
      if midScore > score || (midScore == score && itemIDs[mid] < itemID) { lo = mid + 1 } else { hi = mid }
    }
    return lo
  }

  /// Items visited in a workspace, summed score descending (`visitScore` = the workspace sum).
  public func workspaceTopHits(_ workspaceID: UUID, limit: Int = 50) -> [HistoryEntry] {
    if let cached = cachedWorkspaceTopHits[workspaceID], cached.limit == limit { return cached.entries }
    guard let scores = workspaceScores[workspaceID], !scores.isEmpty, limit > 0 else { return [] }
    let top = scores.sorted { $0.value.score != $1.value.score ? $0.value.score > $1.value.score : $0.key < $1.key }.prefix(limit)
    let result: [HistoryEntry] = top.compactMap { itemID, score in
      guard var entry = entryByItemID[itemID] else { return nil }
      entry.visitScore = score.score
      return entry
    }
    cachedWorkspaceTopHits[workspaceID] = (limit, result)
    return result
  }

  private var reloadGeneration = 0

  /// History changed in the store: re-read it (only the latest of overlapping reloads is applied). `keepsIndexedHistory`:
  /// the change only added pages (another Mac's, too many to apply in place), so Lazy Search may go on reading what it
  /// indexed until the new history is indexed; unless a reload that may remove pages is under way with it, or pages left
  /// the store since the snapshot this index holds (`HistoryStore.removals`).
  public func reload(from store: HistoryStore, keepsIndexedHistory: Bool = false) async {
    if !keepsIndexedHistory { reloadRemoves = true }
    reloadGeneration += 1
    let generation = reloadGeneration
    activeSnapshotReads += 1
    let snapshot = try? await store.indexSnapshot()
    activeSnapshotReads -= 1
    guard let snapshot, generation == reloadGeneration else {
      if activeSnapshotReads == 0 {
        pending = []
        pendingTitles = []
      }
      return
    }
    // Pages left the store since the snapshot applied last (History's Remove before it drops them here, a clear), or
    // this is the first snapshot: what Lazy Search indexed may hold pages this one doesn't, so it goes too.
    apply(snapshot, reloaded: reloadRemoves || snapshot.storeRemovals != appliedStoreRemovals)
  }
}

extension HistoryStore {
  /// Reads the command bar's history index in one pass (items, visit → workspace/tab links).
  public func indexSnapshot() throws -> HistoryIndexSnapshot {
    try database.writer.read { db in
      // Sequential table scan (no `ORDER BY`): avoids random rowid lookups across the visit table.
      // `latestVisitByItem` and `workspaceScores` are order-independent; per-item tab links keep each tab's newest
      // visit order and sort only the small per-item list when an item has more than one tab.
      var linkedOrder: [Int64: [(UUID, HistoryIndexSnapshot.VisitOrder)]] = [:]
      var latestVisitByItem: [Int64: HistoryIndexSnapshot.VisitOrder] = [:]
      var workspaceScores: [UUID: [Int64: HistoryIndexSnapshot.WorkspaceScore]] = [:]
      var wsUUIDs: [String: UUID] = [:]
      var tabUUIDs: [String: UUID] = [:]
      var lastVisitID: Int64?

      func recordTab(_ list: inout [(UUID, HistoryIndexSnapshot.VisitOrder)], tabID: UUID, order: HistoryIndexSnapshot.VisitOrder) {
        if let idx = list.firstIndex(where: { $0.0 == tabID }) {
          if order.isNewerOrSame(as: list[idx].1) { list[idx].1 = order }
        } else {
          list.append((tabID, order))
        }
      }

      let visits = try Row.fetchCursor(db, sql: "SELECT id, itemId, visitedAt, score, workspaceId, tabId FROM historyVisit")
      while let row = try visits.next() {
        let visitID: Int64? = row[0]
        let itemID: Int64 = row[1]
        let visitedAt: Date? = row[2]
        if let visitID {
          if let prev = lastVisitID {
            if visitID > prev { lastVisitID = visitID }
          } else {
            lastVisitID = visitID
          }
        }
        let order: HistoryIndexSnapshot.VisitOrder?
        if let visitID, let visitedAt {
          let currentOrder = HistoryIndexSnapshot.VisitOrder(visitedAt: visitedAt, id: visitID)
          order = currentOrder
          if latestVisitByItem[itemID].map({ currentOrder.isNewerOrSame(as: $0) }) ?? true {
            latestVisitByItem[itemID] = currentOrder
          }
        } else {
          order = nil
        }
        if let tab: String = row[5], let order {
          let tabID: UUID?
          if let cached = tabUUIDs[tab] {
            tabID = cached
          } else if let parsed = UUID(uuidString: tab) {
            tabUUIDs[tab] = parsed
            tabID = parsed
          } else {
            tabID = nil
          }
          if let tabID {
            recordTab(&linkedOrder[itemID, default: []], tabID: tabID, order: order)
          }
        }
        if let ws: String = row[4], let visitedAt {
          let wsID: UUID?
          if let cached = wsUUIDs[ws] {
            wsID = cached
          } else if let parsed = UUID(uuidString: ws) {
            wsUUIDs[ws] = parsed
            wsID = parsed
          } else {
            wsID = nil
          }
          if let wsID {
            let score: Double = row[3]
            var current = workspaceScores[wsID]?[itemID] ?? .init(score: 0, lastVisit: visitedAt)
            current.score += score
            current.lastVisit = max(current.lastVisit, visitedAt)
            workspaceScores[wsID, default: [:]][itemID] = current
          }
        }
      }

      // Include `sqlite_sequence` so even after a full clear or deleting the latest visit, `lastVisitID` never drops
      // below already-assigned visit IDs and pre-clear queued visits can't replay onto a post-clear snapshot.
      if let seq = try Int64.fetchOne(db, sql: "SELECT seq FROM sqlite_sequence WHERE name = 'historyVisit'") {
        lastVisitID = max(lastVisitID ?? seq, seq)
      }

      var entries: [HistoryEntry] = []
      var itemIDs: [Int64] = []
      let itemCount = try HistoryItemRecord.fetchCount(db)
      entries.reserveCapacity(itemCount)
      itemIDs.reserveCapacity(itemCount)
      var idByURL: [URL: UUID] = [:]
      var entryByItemID: [Int64: HistoryEntry] = [:]
      var itemIDByURL: [String: Int64] = [:]
      var indexByItemID: [Int64: Int] = [:]
      idByURL.reserveCapacity(itemCount)
      entryByItemID.reserveCapacity(itemCount)
      itemIDByURL.reserveCapacity(itemCount)
      indexByItemID.reserveCapacity(itemCount)
      // One URL per distinct favicon: a site's pages share it (a URL is a reference, so copies share its storage).
      var favicons: [String: URL] = [:]
      func favicon(_ string: String?) -> URL? {
        guard let string else { return nil }
        if let url = favicons[string] { return url }
        let url = URL(string: string)
        favicons[string] = url
        return url
      }
      // Uses `historyItem_on_visitCountScore_id` (no TEMP B-TREE sort).
      let items = try HistoryItemRecord.order(Column("visitCountScore").desc, Column("id")).fetchCursor(db)
      while let item = try items.next() {
        guard let id = item.id, let url = URL(string: item.url) else { continue }
        let linkedTabs: [UUID]
        if let pairs = linkedOrder[id] {
          linkedTabs = pairs.count <= 1 ? pairs.map(\.0) : pairs.sorted { !$0.1.isNewerOrSame(as: $1.1) }.map(\.0)
        } else {
          linkedTabs = []
        }
        let entry = HistoryEntry(id: HistoryIndex.uuid(forItemID: id), url: url, overriddenTitle: item.overriddenTitle,
                                 lastVisitTitle: item.title ?? "", visitScore: item.visitCountScore, lastVisit: item.lastVisitAt,
                                 faviconURL: favicon(item.faviconURL),
                                 linkedTabIDs: linkedTabs)
        let idx = entries.count
        entries.append(entry)
        itemIDs.append(id)
        let key = url.baseURL == nil ? url : url.absoluteURL
        if idByURL[key] == nil { idByURL[key] = entry.id }
        if entryByItemID[id] == nil { entryByItemID[id] = entry }
        if itemIDByURL[url.absoluteString] == nil { itemIDByURL[url.absoluteString] = id }
        if indexByItemID[id] == nil { indexByItemID[id] = idx }
      }
      return HistoryIndexSnapshot(entries: entries, itemIDs: itemIDs, workspaceScores: workspaceScores,
                                  lastVisitID: lastVisitID, latestVisitByItem: latestVisitByItem,
                                  idByURL: idByURL, entryByItemID: entryByItemID,
                                  itemIDByURL: itemIDByURL, indexByItemID: indexByItemID, storeRemovals: removals)
    }
  }

  /// Visits newest first (command bar History filter), bounded. Synchronous read (WAL: never blocks on the writer).
  public nonisolated static func recentVisits(in database: AppDatabase, limit: Int = 5_000) throws -> [HistoryVisitEntry] {
    try database.writer.read { db in
      let rows = try Row.fetchCursor(db, sql: """
        SELECT historyItem.url, historyVisit.title, historyItem.title, historyVisit.visitedAt, historyItem.faviconURL
        FROM historyVisit JOIN historyItem ON historyItem.id = historyVisit.itemId
        ORDER BY historyVisit.visitedAt DESC LIMIT ?
        """, arguments: [limit])
      var urls: [String: URL] = [:]
      var favicons: [String: URL] = [:]
      var result: [HistoryVisitEntry] = []
      while let row = try rows.next() {
        guard let s: String = row[0], let date: Date = row[3] else { continue }
        let url: URL
        if let cached = urls[s] {
          url = cached
        } else if let parsed = URL(string: s) {
          urls[s] = parsed
          url = parsed
        } else {
          continue
        }
        let title: String? = row[1]
        let itemTitle: String? = row[2]
        let faviconString: String? = row[4]
        let faviconURL: URL?
        if let faviconString {
          if let cached = favicons[faviconString] {
            faviconURL = cached
          } else {
            let parsed = URL(string: faviconString)
            favicons[faviconString] = parsed
            faviconURL = parsed
          }
        } else {
          faviconURL = nil
        }
        result.append(HistoryVisitEntry(url: url, title: (title?.isEmpty == false ? title : itemTitle) ?? "",
                                        visitDate: date, faviconURL: faviconURL))
      }
      return result
    }
  }
}
