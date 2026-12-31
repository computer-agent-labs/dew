import XCTest
import GRDB
@testable import DewCore

/// The command bar's in-memory history mirror (`HistoryIndex`) and the recently-closed list.
@MainActor
final class HistoryIndexTests: XCTestCase {
  private func makeStore() throws -> (HistoryStore, AppDatabase) {
    let db = try AppDatabase.inMemory()
    return (HistoryStore(database: db), db)
  }

  func testSnapshotSortsByScoreAndLinksTabsAndWorkspaces() async throws {
    let (store, _) = try makeStore()
    let ws = UUID(), tab1 = UUID(), tab2 = UUID()
    let a = URL(string: "https://a.com")!, b = URL(string: "https://b.com")!
    try await store.recordVisit(.init(url: a, title: "A", visitTime: Date(timeIntervalSince1970: 10), workspaceId: ws, tabId: tab1))
    try await store.recordVisit(.init(url: b, title: "B", visitTime: Date(timeIntervalSince1970: 20), workspaceId: ws, tabId: tab1))
    try await store.recordVisit(.init(url: b, title: "", visitTime: Date(timeIntervalSince1970: 30), workspaceId: nil, tabId: tab2))

    let index = HistoryIndex()
    await index.load(from: store)
    XCTAssertEqual(index.entries.map(\.url), [b, a], "sorted by visit score")
    XCTAssertEqual(index.entries[0].visitScore, 200)
    XCTAssertEqual(index.entries[0].lastVisitTitle, "B", "empty visit titles don't overwrite")
    XCTAssertEqual(index.entries[0].linkedTabIDs, [tab1, tab2], "oldest → newest tab")
    XCTAssertEqual(index.workspaceTopHits(ws).map(\.url).sorted { $0.absoluteString < $1.absoluteString }, [a, b])
    XCTAssertEqual(index.workspaceTopHits(ws).map(\.visitScore), [100, 100], "per-workspace sums")
    XCTAssertEqual(index.entryID(for: a), index.entries[1].id)
    XCTAssertEqual(index.title(for: a), index.entries[1].displayTitle)
    XCTAssertEqual(index.title(for: URL(string: a.absoluteString + "/")!), index.entries[1].displayTitle, "but for its last slash")
    XCTAssertNil(index.title(for: URL(string: "https://never.example/")!))
    XCTAssertEqual(index.entries[1].id, HistoryIndex.uuid(forItemID: 1))
  }

  func testNoteVisitKeepsOrderIncrementally() async throws {
    let (store, _) = try makeStore()
    let a = URL(string: "https://a.com")!, b = URL(string: "https://b.com")!, c = URL(string: "https://c.com")!
    try await store.recordVisit(.init(url: a, title: "A"))
    try await store.recordVisit(.init(url: a, title: "A"))
    try await store.recordVisit(.init(url: b, title: "B"))
    let index = HistoryIndex()
    // A reload can drop pages (the command bar stops reading what it indexed before); a visit only adds or moves one.
    var changes: [Bool] = []
    index.didChange = { changes.append($0) }
    await index.load(from: store)
    XCTAssertEqual(index.entries.map(\.url), [a, b])
    XCTAssertEqual(changes, [true], "a load is a reload")

    let ws = UUID(), tab = UUID()
    for _ in 0..<2 {
      let r = try await store.recordVisit(.init(url: b, title: "B2", workspaceId: ws, tabId: tab))!
      index.noteVisit(r, tabID: tab)
    }
    XCTAssertEqual(index.entries.map(\.url), [b, a], "b (300) overtakes a (200)")
    XCTAssertEqual(index.entries[0].lastVisitTitle, "B2")
    XCTAssertEqual(index.entries[0].linkedTabIDs, [tab])
    XCTAssertEqual(index.workspaceTopHits(ws).first?.visitScore, 200)

    let rc = try await store.recordVisit(.init(url: c, title: "C"))!
    index.noteVisit(rc, tabID: nil)
    XCTAssertEqual(index.entries.map(\.url), [b, a, c], "new item inserted after equal/higher scores")
    XCTAssertEqual(changes, [true, false, false, false], "visits aren't reloads")
    let fresh = try await store.indexSnapshot()
    XCTAssertEqual(fresh.entries.map(\.url), index.entries.map(\.url), "incremental == reload")
    XCTAssertEqual(fresh.idByURL?[a], fresh.entries.first(where: { $0.url == a })?.id, "snapshot prebuilds idByURL off-main")
    XCTAssertEqual(fresh.entryByItemID?.count, fresh.entries.count, "snapshot prebuilds entryByItemID off-main")
  }

  func testVisitsBeforeLoadAreQueued() async throws {
    let (store, _) = try makeStore()
    let index = HistoryIndex()
    let r = try await store.recordVisit(.init(url: URL(string: "https://q.com")!, title: "Q"))!
    index.noteVisit(r, tabID: nil)
    XCTAssertTrue(index.entries.isEmpty)
    await index.load(from: store)
    XCTAssertEqual(index.entries.count, 1, "queued visit folded into the loaded snapshot, not duplicated")
  }

  /// A visit recorded before the first load is in the snapshot already: its score counts once, in the workspace's Top
  /// Hits too. One recorded after the snapshot was read still counts.
  func testQueuedVisitAlreadyInSnapshotCountsOnce() async throws {
    let (store, _) = try makeStore()
    let ws = UUID(), tab = UUID()
    let url = URL(string: "https://q.com")!
    let index = HistoryIndex()
    let first = try await store.recordVisit(.init(url: url, title: "Q", workspaceId: ws, tabId: tab))!
    index.noteVisit(first, tabID: tab)
    let snapshot = try await store.indexSnapshot()
    let later = try await store.recordVisit(.init(url: url, title: "Q", workspaceId: ws, tabId: tab))!
    index.noteVisit(later, tabID: tab)
    index.apply(snapshot)
    XCTAssertEqual(index.workspaceTopHits(ws).first?.visitScore, 200, "first counted once (snapshot), later once (queued)")
    XCTAssertEqual(index.entries.first?.visitScore, 200)
  }

  /// A delayed title arriving before the initial load or while a reload snapshot is being read survives `apply`,
  /// while a stale older visit's title never overwrites a newer visit.
  func testDelayedTitleSurvivesPreLoadAndStaleSnapshot() async throws {
    let (store, _) = try makeStore()
    let url = URL(string: "https://app.slack.com/client/T01NORTH/C02ROAD")!
    let first = try await store.recordVisit(.init(url: url, title: "", visitTime: Date(timeIntervalSince1970: 10)))!
    let staleSnapshot = try await store.indexSnapshot()
    let index = HistoryIndex()
    index.noteVisit(first, tabID: nil)
    // Title arrives before `apply(staleSnapshot)` installs the snapshot read before `updateTitle`.
    _ = try await store.updateTitle("roadmap (Channel) - Northwind - Slack", forVisitID: first.visit.id!, url: url)
    index.updateTitle("roadmap (Channel) - Northwind - Slack", forVisitID: first.visit.id!, url: url)
    index.apply(staleSnapshot)
    XCTAssertEqual(index.entries.first?.lastVisitTitle, "roadmap (Channel) - Northwind - Slack")

    // A newer visit arrives with a new title; a late update for the older visit id is ignored.
    let second = try await store.recordVisit(.init(url: url, title: "roadmap-v2 (Channel) - Northwind - Slack",
                                                   visitTime: Date(timeIntervalSince1970: 20)))!
    index.noteVisit(second, tabID: nil)
    index.updateTitle("stale-old-title", forVisitID: first.visit.id!, url: url)
    XCTAssertEqual(index.entries.first?.lastVisitTitle, "roadmap-v2 (Channel) - Northwind - Slack")

    // An older-timestamp visit written AFTER a newer-timestamp visit does not displace the newer visit as latest.
    let outOfOrderURL = URL(string: "https://app.slack.com/client/T01NORTH/C08ORDER")!
    let newer = try await store.recordVisit(.init(url: outOfOrderURL, title: "", visitTime: Date(timeIntervalSince1970: 200)))!
    index.noteVisit(newer, tabID: nil)
    let older = try await store.recordVisit(.init(url: outOfOrderURL, title: "", visitTime: Date(timeIntervalSince1970: 100)))!
    index.noteVisit(older, tabID: nil)
    index.updateTitle("older-title", forVisitID: older.visit.id!, url: outOfOrderURL)
    XCTAssertEqual(index.entries.first { $0.url == outOfOrderURL }?.lastVisitTitle, "")
    index.updateTitle("newer-title", forVisitID: newer.visit.id!, url: outOfOrderURL)
    XCTAssertEqual(index.entries.first { $0.url == outOfOrderURL }?.lastVisitTitle, "newer-title")
  }

  func testRecentVisitsNewestFirst() async throws {
    let (store, db) = try makeStore()
    try await store.recordVisit(.init(url: URL(string: "https://a.com")!, title: "A", visitTime: Date(timeIntervalSince1970: 1)))
    try await store.recordVisit(.init(url: URL(string: "https://b.com")!, title: "", visitTime: Date(timeIntervalSince1970: 2)))
    let visits = try HistoryStore.recentVisits(in: db)
    XCTAssertEqual(visits.map(\.url.host), ["b.com", "a.com"])
  }

  func testRecentlyClosedTracksRemovalAndUndo() {
    let library = Fixture.library()
    let ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    let effects = RecordingEffects()
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("closed-"))!), effects: effects)
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    let b = Fixture.tab("https://b.com", title: "b", in: ws)
    let b1 = Fixture.tab("https://b1.com", title: "b1", in: ws, parent: b)
    actions.removeTab(a)
    actions.removeTab(b)
    XCTAssertEqual(actions.recentlyClosed.map(\.title), ["b", "b1", "a"], "most recent first, children after their parent")
    XCTAssertNotNil(b.liveState.timeDeleted)
    effects.performUndo()
    XCTAssertEqual(actions.recentlyClosed.map(\.title), ["a"], "undo reopens b and its child")
    XCTAssertFalse(b1.liveState.pendingDeletion)
  }

  func testWorkspaceTopHitsCacheRespectsLimitsAndUpdatesOnVisitAndReload() async throws {
    let (store, _) = try makeStore()
    let ws = UUID(), otherWS = UUID()
    let a = URL(string: "https://a.com")!, b = URL(string: "https://b.com")!, c = URL(string: "https://c.com")!
    try await store.recordVisit(.init(url: a, title: "A", visitTime: Date(timeIntervalSince1970: 10), workspaceId: ws))
    try await store.recordVisit(.init(url: b, title: "B", visitTime: Date(timeIntervalSince1970: 20), workspaceId: ws))
    try await store.recordVisit(.init(url: b, title: "B", visitTime: Date(timeIntervalSince1970: 21), workspaceId: ws))

    let index = HistoryIndex()
    await index.load(from: store)
    XCTAssertEqual(index.workspaceTopHits(ws, limit: 1).map(\.url), [b])
    XCTAssertEqual(index.workspaceTopHits(ws, limit: 50).map(\.url), [b, a])
    XCTAssertEqual(index.workspaceTopHits(ws, limit: 50).map(\.url), [b, a], "cached repeat lookup matches")
    XCTAssertEqual(index.workspaceTopHits(ws, limit: 0), [])

    // A new visit in the same workspace updates the cached order and scores.
    for t in [30.0, 31.0, 32.0] {
      let r = try await store.recordVisit(.init(url: c, title: "C", visitTime: Date(timeIntervalSince1970: t), workspaceId: ws))!
      index.noteVisit(r, tabID: nil)
    }
    XCTAssertEqual(index.workspaceTopHits(ws, limit: 50).map(\.url), [c, b, a])
    XCTAssertEqual(index.workspaceTopHits(ws, limit: 50).map(\.visitScore), [300, 200, 100])

    // A title update from another workspace invalidates the cached metadata for `b` in `ws`.
    let retitled = try await store.recordVisit(.init(url: b, title: "B Renamed", visitTime: Date(timeIntervalSince1970: 40), workspaceId: otherWS))!
    index.noteVisit(retitled, tabID: nil)
    XCTAssertEqual(index.workspaceTopHits(ws, limit: 50).first(where: { $0.url == b })?.lastVisitTitle, "B Renamed")

    // Reloading after deletion invalidates the workspace cache (`apply(_:)`).
    _ = try await store.remove(urls: [c])
    await index.reload(from: store)
    XCTAssertEqual(index.workspaceTopHits(ws, limit: 50).map(\.url), [b, a])
  }

  /// `indexSnapshot()` scans `historyVisit` without `ORDER BY` yet preserves exact oldest -> newest `linkedTabIDs`
  /// order (including re-visits by an earlier tab and out-of-order timestamps) and prebuilds lookup tables off-main.
  func testSnapshotPreservesLinkedTabOrderAndPrebuildsLookupTables() async throws {
    let (store, _) = try makeStore()
    let tab1 = UUID(), tab2 = UUID(), tab3 = UUID()
    let url = URL(string: "https://tabs.example/page")!
    // Inserted out of timestamp order: tab1 at t=10, tab2 at t=20, tab1 again at t=30, tab3 at t=5.
    try await store.recordVisit(.init(url: url, title: "P", visitTime: Date(timeIntervalSince1970: 10), tabId: tab1))
    try await store.recordVisit(.init(url: url, title: "P", visitTime: Date(timeIntervalSince1970: 20), tabId: tab2))
    try await store.recordVisit(.init(url: url, title: "P", visitTime: Date(timeIntervalSince1970: 30), tabId: tab1))
    try await store.recordVisit(.init(url: url, title: "P", visitTime: Date(timeIntervalSince1970: 5), tabId: tab3))

    let snapshot = try await store.indexSnapshot()
    XCTAssertEqual(snapshot.entries.first?.linkedTabIDs, [tab3, tab2, tab1])
  }

  /// Synced visits apply incrementally (`applySyncedItems`) without triggering a reload (`didChange?(false)`) and
  /// produce exact parity with a full `reload(from:)` — including multi-visit deduplication, out-of-order timestamps,
  /// score tie-breaking, and delayed title updates.
  func testSyncedVisitsApplyIncrementallyWithFullReloadParity() async throws {
    let (store, _) = try makeStore()
    let ws = UUID(), tab = UUID()
    let a = URL(string: "https://a.example/1")!
    let b = URL(string: "https://b.example/2")!
    let c = URL(string: "https://c.example/3")!
    let firstA = try await store.recordVisit(.init(url: a, title: "A local", visitTime: Date(timeIntervalSince1970: 100), workspaceId: ws, tabId: tab))!
    try await store.recordVisit(.init(url: b, title: "B local", visitTime: Date(timeIntervalSince1970: 50), workspaceId: ws))

    let index = HistoryIndex()
    var reloadFlags: [Bool] = []
    index.didChange = { reloadFlags.append($0) }
    await index.load(from: store)
    XCTAssertEqual(reloadFlags, [true])

    let dupUUID = UUID().uuidString
    let batch = try await store.insertSyncedVisits([
      // Older synced visit for `a`: increments score/count, must NOT overwrite newer title or latestVisit.
      .init(uuid: UUID().uuidString, url: a.absoluteString, title: "A stale", time: Date(timeIntervalSince1970: 40)),
      // Same timestamp as local `b` visit under another uuid: deduped as legacy same visit (not inserted).
      .init(uuid: UUID().uuidString, url: b.absoluteString, title: "B dup", time: Date(timeIntervalSince1970: 50)),
      // Two visits to a brand-new URL `c` plus one duplicate uuid (skipped).
      .init(uuid: dupUUID, url: c.absoluteString, title: "C first", time: Date(timeIntervalSince1970: 60)),
      .init(uuid: dupUUID, url: c.absoluteString, title: "C dup", time: Date(timeIntervalSince1970: 60)),
      .init(uuid: UUID().uuidString, url: c.absoluteString, title: "C newest", time: Date(timeIntervalSince1970: 200)),
      // Two newer visits to `b` so `b` overtakes `a` (300 vs 200).
      .init(uuid: UUID().uuidString, url: b.absoluteString, title: "B synced 1", time: Date(timeIntervalSince1970: 80)),
      .init(uuid: UUID().uuidString, url: b.absoluteString, title: "B synced 2", time: Date(timeIntervalSince1970: 120)),
    ])
    XCTAssertEqual(batch.insertedCount, 5)
    await index.applySyncedItems(batch.itemMaxVisitIDs, from: store)
    XCTAssertEqual(reloadFlags, [true, false], "incremental sync does not wipe the search cache")

    let fresh = try await store.indexSnapshot()
    XCTAssertEqual(index.entries, fresh.entries, "incremental synced apply matches full reload exactly")
    XCTAssertEqual(index.entryID(for: c), fresh.entries.first { $0.url == c }?.id)
    XCTAssertEqual(index.entries.first { $0.url == a }?.linkedTabIDs, [tab], "existing linked tabs preserved")
    XCTAssertEqual(index.entries.first { $0.url == a }?.lastVisitTitle, "A local", "older synced visit keeps newer title")
    XCTAssertEqual(index.workspaceTopHits(ws).map(\.url).sorted { $0.absoluteString < $1.absoluteString }, [a, b])

    // Delayed title for `firstA` still applies because the older synced visit did not displace `firstA` as latest.
    _ = try await store.updateTitle("A refined", forVisitID: firstA.visit.id!, url: a)
    index.updateTitle("A refined", forVisitID: firstA.visit.id!, url: a)
    let afterTitle = try await store.indexSnapshot()
    XCTAssertEqual(index.entries, afterTitle.entries)

    // Too many synced pages to apply in place: a reload that only adds keeps what Lazy Search indexed.
    reloadFlags = []
    _ = try await store.insertSyncedVisits([.init(uuid: UUID().uuidString, url: "https://d.example/4", title: "D", time: Date(timeIntervalSince1970: 300))])
    await index.reload(from: store, keepsIndexedHistory: true)
    XCTAssertEqual(reloadFlags, [false], "pages added: the search cache is kept")
    let afterSync = try await store.indexSnapshot()
    XCTAssertEqual(index.entries, afterSync.entries)

    // One under way beside a reload that may remove pages: whichever is applied says so.
    reloadFlags = []
    let removal = Task { await index.reload(from: store) }
    let synced = Task { await index.reload(from: store, keepsIndexedHistory: true) }
    await removal.value
    await synced.value
    XCTAssertTrue(reloadFlags.contains(true), "a removal's reload overtaken by one that only adds still drops the search cache")
    reloadFlags = []
    await index.reload(from: store, keepsIndexedHistory: true)
    XCTAssertEqual(reloadFlags, [false], "and the next one that only adds keeps it again")

    // History's Remove takes a page from the store at once and from the index 0.8 s later: a reload that only adds,
    // in between, drops the search cache, and so does the removal after it, with nothing left to remove here.
    reloadFlags = []
    let gone = try await store.remove(urls: [c])
    _ = try await store.insertSyncedVisits([.init(uuid: UUID().uuidString, url: "https://e.example/5", title: "E", time: Date(timeIntervalSince1970: 310))])
    await index.reload(from: store, keepsIndexedHistory: true)
    XCTAssertEqual(reloadFlags, [true], "a page removed from the store before a reload that only adds: the search cache goes")
    XCTAssertNil(index.entryID(for: c))
    XCTAssertTrue(index.removeItems(Set(gone.items.compactMap(\.id))))
    XCTAssertEqual(reloadFlags, [true, true], "the removal reaching the index after that reload still drops the search cache")

    // Another Mac's clear lands in the store before an earlier pull's reload reads it: that reload drops the search cache.
    reloadFlags = []
    try await store.clearSyncedVisits(from: Date(timeIntervalSince1970: 0), until: Date(timeIntervalSince1970: 1_000))
    await index.reload(from: store, keepsIndexedHistory: true)
    XCTAssertEqual(reloadFlags, [true], "a clear in the store before a reload that only adds: the search cache goes")
    reloadFlags = []
    await index.reload(from: store, keepsIndexedHistory: true)
    XCTAssertEqual(reloadFlags, [false], "and once that's applied, one that only adds keeps it again")

    // A snapshot read while a removal is under way (its Hindsight forget held here) still has the page; the reload that
    // only adds after the removal's write drops the search cache again, so it can't keep an index built from that one.
    reloadFlags = []
    let (gate, release) = AsyncStream<Void>.makeStream()
    store.hindsightLink.set(Task<HindsightStore?, Never> { for await _ in gate { break }; return nil })
    let removing = Task { try await store.remove(urls: [a]) }
    while await store.removals % 2 == 0 { await Task.yield() }
    await index.reload(from: store, keepsIndexedHistory: true)
    XCTAssertNotNil(index.entryID(for: a), "read before the removal's write")
    release.finish()
    _ = try await removing.value
    await index.reload(from: store, keepsIndexedHistory: true)
    XCTAssertEqual(reloadFlags, [true, true], "a snapshot read during a removal never shares its count with one read after")
    XCTAssertNil(index.entryID(for: a))

    // The launch's load overtaken by a big pull's reload: the first snapshot applied drops the search cache (a prewarm
    // after the discarded load indexed an empty history).
    let launched = HistoryIndex()
    var launchFlags: [Bool] = []
    launched.didChange = { launchFlags.append($0) }
    let load = Task { await launched.load(from: store) }
    let pull = Task { await launched.reload(from: store, keepsIndexedHistory: true) }
    await load.value
    await pull.value
    XCTAssertEqual(launchFlags, [true], "the first snapshot, from a reload that only adds, still drops the search cache")
  }

  /// Synced visits arriving before a snapshot is applied replay only when not already counted in `snapshot.lastVisitID`.
  func testSyncedVisitsQueuedBeforeLoadCountOnce() async throws {
    let (store, _) = try makeStore()
    let a = URL(string: "https://queued-a.example")!
    let b = URL(string: "https://queued-b.example")!
    let early = try await store.insertSyncedVisits([.init(uuid: UUID().uuidString, url: a.absoluteString, title: "A", time: Date(timeIntervalSince1970: 10))])
    let earlyChanges = try await store.syncedItemChanges(for: early.itemMaxVisitIDs)
    let snapshot = try await store.indexSnapshot()
    let late = try await store.insertSyncedVisits([.init(uuid: UUID().uuidString, url: b.absoluteString, title: "B", time: Date(timeIntervalSince1970: 20))])
    let lateChanges = try await store.syncedItemChanges(for: late.itemMaxVisitIDs)

    let index = HistoryIndex()
    index.applySyncedItems(earlyChanges)
    index.applySyncedItems(lateChanges)
    index.apply(snapshot)

    let fresh = try await store.indexSnapshot()
    XCTAssertEqual(index.entries, fresh.entries)
  }

  /// `removeItems` drops deleted items in place (notifying `didChange?(true)` so Lazy Search drops removed pages) and
  /// keeps exact parity with a full reload, including subsequent `noteVisit` and `updateTitle` operations.
  func testRemoveItemsUpdatesIndexInPlaceWithFullReloadParity() async throws {
    let (store, _) = try makeStore()
    let ws = UUID()
    let a = URL(string: "https://rem-a.example")!
    let b = URL(string: "https://rem-b.example")!
    let c = URL(string: "https://rem-c.example")!
    let va = try await store.recordVisit(.init(url: a, title: "A", visitTime: Date(timeIntervalSince1970: 10), workspaceId: ws))!
    try await store.recordVisit(.init(url: b, title: "B", visitTime: Date(timeIntervalSince1970: 20), workspaceId: ws))
    try await store.recordVisit(.init(url: b, title: "B2", visitTime: Date(timeIntervalSince1970: 21), workspaceId: ws))
    let vc = try await store.recordVisit(.init(url: c, title: "C", visitTime: Date(timeIntervalSince1970: 30), workspaceId: ws))!

    let index = HistoryIndex()
    var reloadFlags: [Bool] = []
    index.didChange = { reloadFlags.append($0) }
    await index.load(from: store)

    let removed = try await store.remove(urls: [b])
    XCTAssertTrue(index.removeItems(Set(removed.items.compactMap(\.id))))
    XCTAssertEqual(reloadFlags, [true, true], "removal signals reload so Lazy Search drops the removed page")
    XCTAssertNil(index.entryID(for: b))
    let freshAfterRemove = try await store.indexSnapshot()
    XCTAssertEqual(index.entries, freshAfterRemove.entries)
    XCTAssertEqual(index.workspaceTopHits(ws).map(\.url), [a, c])

    // Index map remains valid after removal: both `updateTitle` and `noteVisit` keep parity with a full reload.
    _ = try await store.updateTitle("C updated", forVisitID: vc.visit.id!, url: c)
    index.updateTitle("C updated", forVisitID: vc.visit.id!, url: c)
    let secondC = try await store.recordVisit(.init(url: c, title: "C again", visitTime: Date(timeIntervalSince1970: 40), workspaceId: ws))!
    index.noteVisit(secondC, tabID: nil)
    _ = try await store.updateTitle("A updated", forVisitID: va.visit.id!, url: a)
    index.updateTitle("A updated", forVisitID: va.visit.id!, url: a)
    let freshFinal = try await store.indexSnapshot()
    XCTAssertEqual(index.entries, freshFinal.entries)
    XCTAssertEqual(index.workspaceTopHits(ws).map(\.url), [c, a])
  }

  /// An earlier synced snapshot arriving after a newer local visit (or interleaved in the pre-load queue) must never
  /// regress score, title, or `lastVisit`; and a later synced visit with an older timestamp still replays via `maxVisitID`.
  func testOutOfOrderSyncedAndLocalUpdatesPreserveLatestState() async throws {
    let (store, _) = try makeStore()
    let url = URL(string: "https://race.example/page")!
    let ws = UUID(), tab = UUID()

    // 1. Live out-of-order arrival: synced commits first (score 100), local commits second (score 200) and reaches
    // `HistoryIndex` first, then the stale synced change arrives.
    let index = HistoryIndex()
    await index.load(from: store)
    let staleSynced = try await store.insertSyncedVisits([
      .init(uuid: UUID().uuidString, url: url.absoluteString, title: "Synced Early", time: Date(timeIntervalSince1970: 100)),
    ])
    let staleChanges = try await store.syncedItemChanges(for: staleSynced.itemMaxVisitIDs)
    let newerLocal = try await store.recordVisit(.init(url: url, title: "Local Newer", visitTime: Date(timeIntervalSince1970: 200),
                                                       workspaceId: ws, tabId: tab))!
    index.noteVisit(newerLocal, tabID: tab)
    index.applySyncedItems(staleChanges)

    let fresh = try await store.indexSnapshot()
    XCTAssertEqual(index.entries, fresh.entries, "stale synced change must not clobber newer local visit")

    // 2. Queued replay before snapshot: a synced batch with an older timestamp inserted AFTER the snapshot still has
    // `maxVisitID > snapshot.lastVisitID` and replays cleanly alongside a subsequent local visit.
    let snapshot = try await store.indexSnapshot()
    let backdatedSynced = try await store.insertSyncedVisits([
      .init(uuid: UUID().uuidString, url: url.absoluteString, title: "Old Backdated", time: Date(timeIntervalSince1970: 50)),
    ])
    let backdatedChanges = try await store.syncedItemChanges(for: backdatedSynced.itemMaxVisitIDs)
    XCTAssertGreaterThan(backdatedChanges[0].maxVisitID, snapshot.lastVisitID ?? 0)
    let latestLocal = try await store.recordVisit(.init(url: url, title: "Local Latest", visitTime: Date(timeIntervalSince1970: 300),
                                                        workspaceId: ws, tabId: tab))!

    let queuedIndex = HistoryIndex()
    queuedIndex.applySyncedItems(backdatedChanges)
    queuedIndex.noteVisit(latestLocal, tabID: tab)
    queuedIndex.apply(snapshot)

    let freshAfterQueue = try await store.indexSnapshot()
    XCTAssertEqual(queuedIndex.entries, freshAfterQueue.entries)

    // 3. `LazySearchIndexCache` detects the mutated `entries` buffer after `applySyncedItems` and indexes the new item.
    let cache = LazySearchIndexCache()
    await cache.prewarmIndexes(history: queuedIndex.entries, pendingTabIDs: [], now: Date(timeIntervalSince1970: 400))
    XCTAssertTrue(cache.isIndexed(queuedIndex.entries))
    let extraURL = URL(string: "https://synced-fresh.example/doc")!
    let extraBatch = try await store.insertSyncedVisits([
      .init(uuid: UUID().uuidString, url: extraURL.absoluteString, title: "Fresh Synced Doc", time: Date(timeIntervalSince1970: 350)),
    ])
    await queuedIndex.applySyncedItems(extraBatch.itemMaxVisitIDs, from: store)
    XCTAssertFalse(cache.isIndexed(queuedIndex.entries), "COW buffer change invalidates ArrayIdentity for next prewarm")
    await cache.prewarmIndexes(history: queuedIndex.entries, pendingTabIDs: [], now: Date(timeIntervalSince1970: 400))
    XCTAssertTrue(cache.isIndexed(queuedIndex.entries))
    let extraID = try XCTUnwrap(queuedIndex.entryID(for: extraURL))
    XCTAssertEqual(cache.table[extraID]?.title, "Fresh Synced Doc")
  }

  /// Cleared or removed pages must never come back into `HistoryIndex` when buffered synced visits are later applied
  /// or when an empty post-clear snapshot is installed.
  func testClearedOrRemovedPagesNeverResurrectOnSyncedApply() async throws {
    let (store, _) = try makeStore()
    let a = URL(string: "https://gone-remove.example/1")!
    let b = URL(string: "https://kept-sync.example/2")!
    let c = URL(string: "https://gone-clear.example/3")!

    let index = HistoryIndex()
    await index.load(from: store)

    // 1. Sync takes in visits for `a` and `b`, then the user removes `a` before `applyUnapplied()` runs.
    let batch1 = try await store.insertSyncedVisits([
      .init(uuid: UUID().uuidString, url: a.absoluteString, title: "Removed", time: Date(timeIntervalSince1970: 100)),
      .init(uuid: UUID().uuidString, url: b.absoluteString, title: "Kept", time: Date(timeIntervalSince1970: 110)),
    ])
    let removed = try await store.remove(urls: [a])
    index.removeItems(Set(removed.items.compactMap(\.id)))
    await index.applySyncedItems(batch1.itemMaxVisitIDs, from: store)

    XCTAssertNil(index.entryID(for: a), "removed page must not resurrect when buffered synced items apply")
    XCTAssertEqual(index.entries.map(\.url), [b])
    let freshAfterRemove = try await store.indexSnapshot()
    XCTAssertEqual(index.entries, freshAfterRemove.entries)

    // 2. Sync takes in a visit for `c`, then the user runs Clear History before `applyUnapplied()` runs.
    let batch2 = try await store.insertSyncedVisits([
      .init(uuid: UUID().uuidString, url: c.absoluteString, title: "Cleared", time: Date(timeIntervalSince1970: 120)),
    ])
    try await store.clear()
    await index.reload(from: store)
    await index.applySyncedItems(batch2.itemMaxVisitIDs, from: store)

    XCTAssertTrue(index.entries.isEmpty, "cleared pages must not resurrect")
    let freshAfterClear = try await store.indexSnapshot()
    XCTAssertEqual(index.entries, freshAfterClear.entries)

    // 3. Pending replay guard after full clear: `sqlite_sequence` keeps `snapshot.lastVisitID` non-nil so a queued
    // pre-clear update never replays onto an empty post-clear snapshot, while a post-clear visit still replays.
    let preClear = try await store.recordVisit(.init(url: a, title: "Pre", visitTime: Date(timeIntervalSince1970: 130)))!
    try await store.clear()
    let emptyPostClearSnapshot = try await store.indexSnapshot()
    let postClear = try await store.recordVisit(.init(url: b, title: "Post", visitTime: Date(timeIntervalSince1970: 140)))!

    let queued = HistoryIndex()
    queued.noteVisit(preClear, tabID: nil)
    queued.noteVisit(postClear, tabID: nil)
    queued.apply(emptyPostClearSnapshot)

    let freshAfterQueued = try await store.indexSnapshot()
    XCTAssertEqual(queued.entries.map(\.url), [b])
    XCTAssertEqual(queued.entries, freshAfterQueued.entries)
  }

  /// Multi-item synced batches merge in one pass and keep exact parity with a full reload across rank changes,
  /// score ties, brand-new items, and subsequent `noteVisit`/`updateTitle` updates.
  func testMultiItemSyncedBatchMergesInOrderWithFullReloadParity() async throws {
    let (store, _) = try makeStore()
    var urls: [URL] = []
    for i in 0..<25 {
      let url = URL(string: "https://batch.example/p\(i)")!
      urls.append(url)
      let visits = (i % 3) + 1
      for v in 0..<visits {
        try await store.recordVisit(.init(url: url, title: "Initial \(i)", visitTime: Date(timeIntervalSince1970: Double(i * 10 + v))))
      }
    }

    let index = HistoryIndex()
    await index.load(from: store)

    var synced: [HistoryStore.SyncedVisit] = []
    // Bump several low-score items so they jump ahead of higher-score items.
    for i in stride(from: 0, to: 18, by: 3) {
      for k in 0..<3 {
        synced.append(.init(uuid: UUID().uuidString, url: urls[i].absoluteString, title: "Bumped \(i)",
                            time: Date(timeIntervalSince1970: Double(1000 + i * 10 + k))))
      }
    }
    // Add brand-new URLs in the same batch.
    for n in 0..<6 {
      let newURL = URL(string: "https://batch-new.example/n\(n)")!
      for k in 0...n {
        synced.append(.init(uuid: UUID().uuidString, url: newURL.absoluteString, title: "New \(n)",
                            time: Date(timeIntervalSince1970: Double(2000 + n * 10 + k))))
      }
    }
    let batch = try await store.insertSyncedVisits(synced)
    XCTAssertGreaterThan(batch.itemMaxVisitIDs.count, 10)
    await index.applySyncedItems(batch.itemMaxVisitIDs, from: store)

    let fresh = try await store.indexSnapshot()
    XCTAssertEqual(index.entries, fresh.entries, "multi-item merge matches full reload exactly")

    // Verify `indexByItemID` stays valid after the single-pass merge.
    let localVisit = try await store.recordVisit(.init(url: urls[1], title: "Local After Batch", visitTime: Date(timeIntervalSince1970: 3000)))!
    index.noteVisit(localVisit, tabID: nil)
    _ = try await store.updateTitle("Local Retitled", forVisitID: localVisit.visit.id!, url: urls[1])
    index.updateTitle("Local Retitled", forVisitID: localVisit.visit.id!, url: urls[1])
    let freshFinal = try await store.indexSnapshot()
    XCTAssertEqual(index.entries, freshFinal.entries)
  }

  /// `removableItemIDs(for:)` uses in-place removal only when every removed visit's item was deleted, and falls back
  /// to a reload when an unmoved tagged item was kept in `historyItem`.
  func testRemovableItemIDsFallsBackWhenTaggedItemKept() async throws {
    let (store, db) = try makeStore()
    let untagged = URL(string: "https://untagged.example/a")!
    let tagged = URL(string: "https://tagged.example/b")!
    let r1 = try await store.recordVisit(.init(url: untagged, title: "Untagged"))!
    let r2 = try await store.recordVisit(.init(url: tagged, title: "Tagged"))!
    try await db.writer.write { conn in
      try conn.execute(sql: "INSERT INTO tag (id, name, color) VALUES ('t1', 'Tag', 'blue')")
      try conn.execute(sql: "INSERT INTO historyItemTag (itemId, tagId) VALUES (?, 't1')", arguments: [r2.item.id!])
    }

    let removedUntagged = try await store.remove(urls: [untagged])
    XCTAssertEqual(HistoryIndex.removableItemIDs(for: removedUntagged), [r1.item.id!])

    let removedTagged = try await store.remove(urls: [tagged])
    XCTAssertTrue(removedTagged.items.isEmpty, "tagged item kept while tags have not moved to Shelves")
    XCTAssertFalse(removedTagged.visits.isEmpty)
    XCTAssertNil(HistoryIndex.removableItemIDs(for: removedTagged), "caller must reload when a tagged item stays behind")
  }
}
