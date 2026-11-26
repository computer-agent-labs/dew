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
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "closed-\(UUID())")!), effects: effects)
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
}
