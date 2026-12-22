import XCTest
@testable import DewCore

/// The cross-presentation caches behind `LazySearchSnapshot.capture` must give exactly the snapshot an uncached build
/// gives for the same app state.
@MainActor
final class LazySearchSnapshotCacheTests: XCTestCase {
  private var context: PreviewCommandContext!
  private var env: CommandEnvironment!

  override func setUp() async throws {
    context = PreviewCommandContext.sample()
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
  }

  // MARK: Helpers

  private func entry(_ i: Int, score: Double, host: String = "example.com", linked: [UUID] = []) -> HistoryEntry {
    HistoryEntry(url: URL(string: "https://\(host)/page/\(i)")!, lastVisitTitle: "Page \(i) of \(host)", visitScore: score,
                 lastVisit: Date(timeIntervalSince1970: 1_700_000_000 - Double(i) * 60), linkedTabIDs: linked)
  }

  private func describe(_ candidates: [LazySearchRanking.SearchCandidate]) -> [String] {
    candidates.map {
      "\($0.key)|\($0.title)|\($0.url?.absoluteString ?? "-")|\($0.visitCountScore)|\($0.isSaved)|\($0.hasOverriddenTitle)|"
        + "\($0.isInCurrentWorkspace)|\($0.isOpenTab)|\($0.titleTokens.tokens)|\($0.hostTokens.tokens)"
    }
  }

  /// What the snapshot derives, for comparisons.
  private func describe(_ snapshot: LazySearchSnapshot) -> [String] {
    ["history " + snapshot.history.map(\.id.uuidString).joined(separator: ","),
     "tabEntryIndex " + snapshot.tabEntryIndex.map { $0.map(String.init) ?? "-" }.joined(separator: ","),
     "pending " + snapshot.pendingTabIDs.map(\.uuidString).sorted().joined(separator: ","),
     "domains " + snapshot.domains.joined(separator: ","),
     "commands " + snapshot.commands.map { "\($0.id.rawValue):\($0.tokens.tokens):\($0.titleTokens.tokens):\($0.keycaps)" }.joined(separator: ",")]
      + describe(snapshot.tabCandidates) + describe(snapshot.historyCandidates)
  }

  /// The snapshot built without any cache (public initializer) from the same app state.
  private func uncachedSnapshot() -> LazySearchSnapshot {
    let history = (context.historyEntries() + env.syntheticHistory).enumerated().sorted { a, b in
      a.element.visitScore != b.element.visitScore ? a.element.visitScore > b.element.visitScore : a.offset < b.offset
    }.map(\.element)
    return LazySearchSnapshot(
      workspaces: context.workspaces, currentWorkspaceID: context.currentWorkspaceID, tabs: context.tabs,
      recentlyClosedTabs: context.recentlyClosedTabs, primaryTabID: context.primaryTabID, secondaryTabID: context.secondaryTabID,
      history: history,
      currentWorkspaceTopHits: context.currentWorkspaceID.map { context.workspaceTopHits($0) } ?? [],
      commands: env.commandBarCommands().map { .init(id: $0.id, row: $0.row, keycaps: $0.shortcutStrings) }, extensions: context.activeExtensions,
      searchEngine: env.settings.settings.preferredSearchEngine,
      walkthroughOnPagesStep: context.chrome.walkthroughOnPagesStep, now: env.now())
  }

  /// A context with ties in scores, and tabs that are linked, unlinked (URL fallback), linked to a missing
  /// entry, new pages, pending deletion and recently closed.
  private func makeLargeState() {
    let ws = context.workspaces[0]
    var history: [HistoryEntry] = []
    for i in 0..<300 {
      history.append(entry(i, score: Double(i % 7) * 10, host: ["a.com", "b.org", "docs.c.io"][i % 3]))
    }
    var tabs: [TabSummary] = []
    for i in 0..<40 {
      let e = history[i * 5]
      tabs.append(TabSummary(workspaceID: i % 2 == 0 ? ws.id : context.workspaces[1].id, title: i % 4 == 0 ? "" : "Tab \(i)", url: e.url,
                             isPendingDeletion: i == 7, historyEntryID: i % 3 == 0 ? nil : e.id))
      history[i * 5].linkedTabIDs = [tabs[i].id]
    }
    // Linked to an entry that doesn't exist, with a URL an unlinked tab also shows (falls back to the URL).
    tabs.append(TabSummary(workspaceID: ws.id, title: "Stale", url: history[0].url, historyEntryID: UUID()))
    // Linked to a missing entry, URL of no unlinked tab (no entry).
    tabs.append(TabSummary(workspaceID: ws.id, title: "Stale 2", url: history[10].url, historyEntryID: UUID()))
    tabs.append(TabSummary(workspaceID: ws.id, title: "New", url: URL(string: "dew://newpage")))
    tabs.append(TabSummary(workspaceID: ws.id, title: "No URL"))
    context.tabs = tabs
    context.recentlyClosedTabs = [TabSummary(title: "Closed", url: history[3].url, isPendingDeletion: true)]
    history[3].linkedTabIDs = [context.recentlyClosedTabs[0].id]
    context.history = history
  }

  // MARK: Merge

  func testStableMergeEqualsStableSortOfConcatenation() {
    var generator = SystemRandomNumberGenerator()
    for _ in 0..<20 {
      let a = (0..<Int.random(in: 0..<60, using: &generator)).map { entry($0, score: Double(Int.random(in: 0..<8, using: &generator))) }
      let b = (0..<Int.random(in: 0..<60, using: &generator)).map { entry(1000 + $0, score: Double(Int.random(in: 0..<8, using: &generator))) }
      let sortedA = LazySearchRanking.stableSorted(a) { $0.visitScore > $1.visitScore }
      let sortedB = LazySearchRanking.stableSorted(b) { $0.visitScore > $1.visitScore }
      let expected = LazySearchRanking.stableSorted(sortedA + sortedB) { $0.visitScore > $1.visitScore }.map(\.id)
      XCTAssertEqual(LazySearchRanking.stableMergedByScore(sortedA, sortedB).map(\.id), expected)
      // Unsorted inputs fall back to the stable sort.
      XCTAssertEqual(LazySearchRanking.stableMergedByScore(a, b).map(\.id),
                     LazySearchRanking.stableSorted(a + b) { $0.visitScore > $1.visitScore }.map(\.id))
    }
  }

  func testMergedHistoryIsCachedWhileInputsAreUnchanged() {
    let cache = LazySearchIndexCache()
    var real = [entry(1, score: 50), entry(2, score: 10)]
    let extra = [entry(3, score: 30)]
    let first = cache.history(real, merging: extra)
    XCTAssertEqual(first.map(\.visitScore), [50, 30, 10])
    XCTAssertTrue(ArrayIdentity(first).matches(cache.history(real, merging: extra)), "same inputs → the cached array")
    real.append(entry(4, score: 20))
    XCTAssertEqual(cache.history(real, merging: extra).map(\.visitScore), [50, 30, 20, 10], "a changed input is merged again")
    XCTAssertTrue(ArrayIdentity(real).matches(cache.history(real, merging: [])), "nothing to merge → the app's own array")
  }

  func testArrayIdentity() {
    var a = [entry(1, score: 1), entry(2, score: 2)]
    let identity = ArrayIdentity(a)
    XCTAssertTrue(identity.matches(a))
    XCTAssertFalse(identity.matches([entry(1, score: 1), entry(2, score: 2)]), "equal contents, other storage")
    a[0].visitScore = 99   // copy-on-write: the identity keeps the old storage alive
    XCTAssertFalse(identity.matches(a))
    XCTAssertFalse(ArrayIdentity<HistoryEntry>().matches([]))
  }

  // MARK: Snapshot equivalence

  func testCapturedSnapshotsMatchUncachedSnapshot() {
    makeLargeState()
    let first = LazySearchSnapshot.capture(env)
    XCTAssertEqual(describe(first), describe(uncachedSnapshot()))
    let second = LazySearchSnapshot.capture(env)   // everything from the caches
    XCTAssertEqual(describe(second), describe(uncachedSnapshot()))
    XCTAssertNotNil(second.tabEntryIndex[40])
    XCTAssertEqual(second.tabEntryIndex[40], second.tabEntryIndex[0], "stale link falls back to the URL an unlinked tab shows")
    XCTAssertNil(second.tabEntryIndex[41], "stale link without an unlinked tab on that URL has no entry")

    // Retitled tab, closed tab (pending set changes), new history entry.
    context.tabs[1].title = "Renamed tab"
    context.tabs[2].isPendingDeletion = true
    var history = context.history
    history.append(entry(999, score: 30, host: "new.dev"))
    context.history = history
    XCTAssertEqual(describe(LazySearchSnapshot.capture(env)), describe(uncachedSnapshot()))
  }

  func testSyntheticHistoryIsMergedLikeAStableSort() {
    makeLargeState()
    env.syntheticHistory = (0..<200).map { entry(5000 + $0, score: Double(($0 * 7) % 9) * 10, host: "synthetic.test") }
      .enumerated().sorted { a, b in
        a.element.visitScore != b.element.visitScore ? a.element.visitScore > b.element.visitScore : a.offset < b.offset
      }.map(\.element)
    XCTAssertEqual(describe(LazySearchSnapshot.capture(env)), describe(uncachedSnapshot()))
    XCTAssertEqual(describe(LazySearchSnapshot.capture(env)), describe(uncachedSnapshot()))
  }

  func testPrewarmedCachesGiveTheSameSnapshot() async {
    makeLargeState()
    await LazySearchSnapshot.prewarm(env)
    XCTAssertEqual(describe(LazySearchSnapshot.capture(env)), describe(uncachedSnapshot()))
  }

  // MARK: An opening reads the history as last indexed (indexing first would hold typing after a rename)

  /// A visit recorded since history was last indexed: an opening that may read the indexed history does, as an uncached
  /// build of it would, with its sites, and leaves the new one to the prewarm; once that's indexed, openings read it.
  func testAnOpeningReadsTheLastIndexedHistoryWhileANewerOneWaits() async {
    makeLargeState()
    await LazySearchSnapshot.prewarm(env)
    let indexed = describe(uncachedSnapshot())
    context.history.append(entry(900, score: 1000, host: "new.example"))

    let behind = LazySearchSnapshot.capture(env, indexedHistoryOnly: true)
    XCTAssertTrue(behind.historyBehind)
    XCTAssertEqual(describe(behind), indexed, "the history as last indexed")
    XCTAssertNotNil(behind.siteIndex, "its sites, indexed with it")
    XCTAssertFalse(env.lazySearchCache.isIndexed(context.historyEntries()), "the newer history isn't indexed in the opening")

    await LazySearchSnapshot.prewarm(env)
    let caughtUp = LazySearchSnapshot.capture(env, indexedHistoryOnly: true)
    XCTAssertFalse(caughtUp.historyBehind)
    XCTAssertEqual(describe(caughtUp), describe(uncachedSnapshot()), "the new history once indexed")
  }

  /// History reloaded (pages removed, cleared): what was indexed before is never read again, and a capture that isn't
  /// allowed the indexed one reads the app's as before.
  func testRemovedPagesAreNeverReadFromTheLastIndexedHistory() async {
    makeLargeState()
    await LazySearchSnapshot.prewarm(env)
    context.history.removeFirst(10)
    XCTAssertEqual(describe(LazySearchSnapshot.capture(env)), describe(uncachedSnapshot()), "not allowed: the app's history")
    await LazySearchSnapshot.prewarm(env)
    context.history.removeFirst(10)
    env.lazySearchCache.forgetIndexedHistory()
    let snapshot = LazySearchSnapshot.capture(env, indexedHistoryOnly: true)
    XCTAssertFalse(snapshot.historyBehind)
    XCTAssertEqual(describe(snapshot), describe(uncachedSnapshot()), "the removed pages aren't read")

    // A re-index under way when history is reloaded publishes nothing: built from the list before, it holds them.
    let cache = env.lazySearchCache
    let before = context.history
    cache.builtForTests = { [unowned self] in
      self.context.history.removeFirst(10)
      cache.forgetIndexedHistory()
    }
    await cache.prewarmIndexes(history: before, pendingTabIDs: [], now: Date())
    cache.builtForTests = nil
    XCTAssertNil(cache.indexedHistory, "the re-index the reload overtook isn't read")
    XCTAssertFalse(cache.isIndexed(before))

    // Nor one the reload overtakes before it starts, when what it was asked for is indexed already.
    let indexed = context.historyEntries()
    await cache.prewarmIndexes(history: indexed, pendingTabIDs: [], now: Date())
    XCTAssertTrue(cache.isIndexed(indexed))
    let late = Task { await cache.prewarmIndexes(history: indexed, pendingTabIDs: [], now: Date()) }
    let reload = Task { cache.forgetIndexedHistory() }
    await late.value
    await reload.value
    XCTAssertNil(cache.indexedHistory, "the history before the reload isn't read again")
  }

  /// A re-index asked for while one for the same reload is building waits for it, then finds the history built: it
  /// builds nothing, and every candidate keeps the table's tokens. Two building at once each tokenized the new pages,
  /// and the later one's copies, in no table, were freed on the main actor when the next re-index replaced them.
  func testAReindexAskedForWhileOneBuildsWaitsAndBuildsNothing() async {
    makeLargeState()
    let cache = env.lazySearchCache
    let history = context.historyEntries()
    var builds = 0
    cache.builtForTests = { builds += 1 }
    let first = Task { await cache.prewarmIndexes(history: history, pendingTabIDs: [], now: Date()) }
    let second = Task { await cache.prewarmIndexes(history: history, pendingTabIDs: [], now: Date()) }
    await first.value
    await second.value
    cache.builtForTests = nil
    XCTAssertEqual(builds, 1, "the second found the history built")
    XCTAssertTrue(cache.isIndexed(history))
    let pages = cache.historyCandidates(history, pendingTabIDs: []).pages
    XCTAssertFalse(pages.isEmpty)
    let unshared = pages.filter { page in
      guard let index = Int(page.key.dropFirst()), let cached = cache.table[history[index].id] else { return true }
      return cached.tokens.text.withUnsafeBufferPointer(\.baseAddress) != page.textUTF8.withUnsafeBufferPointer(\.baseAddress)
    }
    XCTAssertEqual(unshared.count, 0, "every candidate's tokens are the table's")
  }

  /// A change Lazy Search can go on reading past waits for browsing to settle before history is re-indexed; one that
  /// forgot what it indexed (a reload) re-indexes soon, and a visit meanwhile doesn't push that out: until then the next
  /// opening indexes all of history in its key handler.
  func testHistoryIsReindexedSoonOnlyAfterItsIndexWasForgotten() async {
    makeLargeState()
    await LazySearchSnapshot.prewarm(env)
    env.timing.historyRewarm = 3600
    env.timing.historyRewarmAfterForget = 0

    context.history.append(entry(901, score: 1000, host: "visit.example"))
    env.historyDidChange(reloaded: false)
    XCTAssertEqual(env.scheduledHistoryRewarm, 3600, "a visit: once browsing settles")
    XCTAssertNotNil(env.lazySearchCache.indexedHistory, "an opening reads the history as last indexed meanwhile")

    context.history.removeFirst(10)
    env.historyDidChange(reloaded: true)
    XCTAssertNil(env.lazySearchCache.indexedHistory)
    context.history.append(entry(902, score: 1000, host: "visit.example"))
    env.historyDidChange(reloaded: false)
    XCTAssertEqual(env.scheduledHistoryRewarm, 0, "a visit after the reload keeps the re-index soon")
    await env.historyRewarmSettled()
    XCTAssertEqual(env.lazySearchCache.indexedHistory?.count, context.history.count, "indexed again, without an opening")

    env.historyDidChange(reloaded: false)
    XCTAssertEqual(env.scheduledHistoryRewarm, 3600, "once it ran, visits wait again")
    env.historyDidChange(reloaded: true)
    env.cancelHistoryRewarm()
    env.historyDidChange(reloaded: false)
    XCTAssertEqual(env.scheduledHistoryRewarm, 3600, "the launch's own prewarm took over the re-index")
    env.cancelHistoryRewarm()
  }

  func testModelResultsUnchangedWithCaches() {
    makeLargeState()
    func results(_ text: String) -> [String] {
      let model = LazySearchModel(env: env, request: LazySearchRequest(text: text))
      return model.flatOptions.map { "\($0.id)|\($0.title)|\($0.subtitle ?? "")" }
    }
    for text in ["", "page", "page 1", "b.org", "tab", "#", "docs"] {
      let cold = results(text)
      XCTAssertEqual(results(text), cold, "second presentation (cached) for \(text.debugDescription)")
    }
  }

  // MARK: Page indexes worked out later (an opening's card first)

  /// Worked out later, the pages' indexes are those of the moment the snapshot was made: the same as worked out at once,
  /// whatever changed in the app meanwhile; and the next snapshot starts from their tokens once they're made.
  func testTabIndexesWorkedOutLaterAreThoseOfTheCapture() {
    makeLargeState()
    context.primaryTabID = context.tabs[4].id
    let atOnce = LazySearchSnapshot.capture(env)
    let later = LazySearchSnapshot.capture(env, tabIndexesLater: true)
    XCTAssertFalse(later.tabIndexesMade, "nothing worked out yet")
    XCTAssertEqual(later.frontTab(context.tabs[4].id)?.id, context.tabs[4].id, "the page in front without the indexes")
    XCTAssertFalse(later.tabIndexesMade, "the page in front doesn't work them out")
    let copy = later
    // The app changes before they're worked out.
    context.tabs[1].title = "Renamed meanwhile"
    context.tabs.removeLast(3)
    XCTAssertEqual(describe(later), describe(atOnce))
    XCTAssertTrue(later.tabIndexesMade && copy.tabIndexesMade, "worked out once, for every copy")
    XCTAssertEqual(later.tabByID.keys.sorted { $0.uuidString < $1.uuidString }, atOnce.tabByID.keys.sorted { $0.uuidString < $1.uuidString })
    XCTAssertEqual(later.openTabByKey, atOnce.openTabByKey)
    XCTAssertEqual(describe(LazySearchSnapshot.capture(env)), describe(uncachedSnapshot()), "the next snapshot, from its tokens")
  }

  func testFrontTabFollowsTheSnapshotsOwnValues() {
    let a = TabSummary(title: "A", url: URL(string: "https://a.com")), b = TabSummary(title: "B", url: URL(string: "https://b.com"))
    var snapshot = LazySearchSnapshot(tabs: [a, b], primaryTabID: a.id)
    XCTAssertEqual(snapshot.frontTab(a.id)?.title, "A")
    XCTAssertNil(snapshot.frontTab(nil))
    snapshot.primaryTabID = b.id
    XCTAssertEqual(snapshot.frontTab(b.id)?.title, "B", "another page put in front later: from tabByID")
    XCTAssertNil(LazySearchSnapshot(tabs: [a], primaryTabID: UUID()).frontTab(UUID()))
  }

  /// An open page on Shelves keeps the small lift a tagged page had (`SearchCandidate.isSaved`, `setShelves`), the same
  /// whether the tab indexes are worked out at once or later (`tabIndexesLater`).
  func testAnOpenPageOnShelvesIsSavedWithIndexesWorkedOutLater() throws {
    makeLargeState()
    let url = try XCTUnwrap(LazySearchSnapshot.capture(env).tabCandidates.first?.url)
    let library = BrowserLibrary()
    context.shelfLibrary = library
    library.saveToUnsorted(url: url, title: "Saved", at: Date())
    let atOnce = LazySearchSnapshot.capture(env)
    let later = LazySearchSnapshot.capture(env, tabIndexesLater: true)
    XCTAssertFalse(later.tabIndexesMade, "nothing worked out yet")
    XCTAssertTrue(atOnce.tabCandidates.contains { $0.url == url && $0.isSaved }, "the open page on Shelves has the lift")
    XCTAssertEqual(describe(later.tabCandidates), describe(atOnce.tabCandidates), "the same, worked out later")
    XCTAssertTrue(later.tabCandidates.filter { $0.url != url }.allSatisfy { !$0.isSaved }, "only that page")
  }

  /// An opening's model: the empty bar (Lazy Search, the command list) doesn't work the indexes out; typing does; and
  /// every list is the one worked out at once (`DEW_COMMAND_OPEN_OLD=1`).
  func testOpeningListsAreTheSameWithIndexesWorkedOutLater() {
    makeLargeState()
    context.primaryTabID = context.tabs[4].id
    // An agent at work on a listed page, one on a page the bar doesn't list (shown without it).
    let unlisted = UUID()
    env.lazySearchAgents = {
      [LazySearchAgent(id: "a", name: "Agent A", status: "on a page", tabID: self.context.tabs[6].id, isAsking: false),
       LazySearchAgent(id: "b", name: "Agent B", status: "on a page", tabID: unlisted, isAsking: true)]
    }
    let was = LazySearchSnapshot.buildsTabIndexesLater
    defer { LazySearchSnapshot.buildsTabIndexesLater = was }
    func results(_ text: String, _ filter: LazySearchFilter?, later: Bool) -> (options: [String], made: Bool) {
      LazySearchSnapshot.buildsTabIndexesLater = later
      let model = LazySearchModel(env: env, request: LazySearchRequest(text: text, filter: filter))
      let made = model.snapshot.tabIndexesMade
      return (model.flatOptions.map { "\($0.id)|\($0.title)|\($0.subtitle ?? "")" }, made)
    }
    for filter in [nil, LazySearchFilter.command] {
      let old = results("", filter, later: false)
      let new = results("", filter, later: true)
      XCTAssertEqual(new.options, old.options, "empty bar, filter \(String(describing: filter))")
      XCTAssertTrue(old.made)
      XCTAssertFalse(new.made, "the empty bar (filter \(String(describing: filter))) reads no page index")
    }
    for text in ["page", "page 1", "b.org", "tab", "#", "docs"] {
      XCTAssertEqual(results(text, nil, later: true).options, results(text, nil, later: false).options, "typed \(text.debugDescription)")
    }
    LazySearchSnapshot.buildsTabIndexesLater = true
    let model = LazySearchModel(env: env, request: LazySearchRequest())
    XCTAssertEqual(model.snapshot.agents.map(\.tabID), [context.tabs[6].id, nil], "the agent on a page the bar doesn't list, without it")
    XCTAssertFalse(model.snapshot.tabIndexesMade, "agents on pages don't work them out")
    model.makeSnapshotIndexes()
    XCTAssertTrue(model.snapshot.tabIndexesMade)
    XCTAssertNotNil(model.snapshotIndexesMs)
  }

  /// An embedded New Page search opening empty renders 0 rows while empty, so full snapshot capture (tabs, commands,
  /// history, suggestions) waits until typing, entering a mode, choosing, or post-commit `makeSnapshotIndexes()`.
  func testEmbeddedEmptyNewPageSearchDefersFullSnapshotUntilNeeded() {
    makeLargeState()
    let newPage = TabSummary(workspaceID: context.workspaces[0].id, title: "New Page", url: URL(string: "dew://newpage"), isFreshNewPage: true)
    context.tabs.append(newPage)
    context.primaryTabID = newPage.id
    let was = LazySearchSnapshot.buildsTabIndexesLater
    defer { LazySearchSnapshot.buildsTabIndexesLater = was }
    LazySearchSnapshot.buildsTabIndexesLater = true

    let request = LazySearchRequest(createLastTab: true, newPageID: newPage.id)
    let deferred = LazySearchModel(env: env, request: request)
    XCTAssertTrue(deferred.snapshotDeferred, "empty embedded New Page search defers full capture")
    XCTAssertTrue(deferred.snapshot.tabs.isEmpty, "tabs aren't summarized on open")
    XCTAssertTrue(deferred.snapshot.commands.isEmpty, "commands aren't mapped on open")
    XCTAssertTrue(deferred.flatOptions.isEmpty, "no empty-bar rows built while embedded & empty")
    XCTAssertEqual(deferred.keyboardOptionCount, 1, "Enter remains active while embedded snapshot is deferred")
    XCTAssertNil(deferred.tabTarget, "Tab is the toggle's")
    XCTAssertEqual(deferred.newPageMode, .search)
    XCTAssertEqual(deferred.modifierChips, [], "no key chips in the New Page's own field")

    // Typing materializes the full snapshot and produces the exact same options as a non-deferred opening.
    LazySearchSnapshot.buildsTabIndexesLater = false
    let eager = LazySearchModel(env: env, request: request)
    eager.searchText = "page"
    LazySearchSnapshot.buildsTabIndexesLater = true
    deferred.searchText = "page"
    XCTAssertFalse(deferred.snapshotDeferred)
    XCTAssertEqual(deferred.keyboardOptionCount, deferred.flatOptions.count)
    XCTAssertEqual(deferred.flatOptions.map { "\($0.id)|\($0.title)" },
                   eager.flatOptions.map { "\($0.id)|\($0.title)" },
                   "typing after deferred capture produces identical rows")

    // Closing a kept bar releases snapshot and cached results while preserving `wasLeftEmpty`, and marks the snapshot
    // deferred so any later reuse rebuilds it lazily rather than running on an emptied snapshot.
    deferred.searchText = "missing quarterly report"
    XCTAssertTrue(deferred.wasLeftEmpty)
    deferred.releaseClosedState()
    XCTAssertTrue(deferred.snapshotDeferred)
    XCTAssertTrue(deferred.snapshot.tabs.isEmpty)
    XCTAssertTrue(deferred.snapshot.history.isEmpty)
    XCTAssertTrue(deferred.flatOptions.isEmpty)
    XCTAssertTrue(deferred.sections.isEmpty)
    XCTAssertTrue(deferred.wasLeftEmpty, "wasLeftEmpty survives releaseClosedState")
    deferred.searchText = "page"
    XCTAssertFalse(deferred.snapshotDeferred, "typing after releaseClosedState rebuilds the snapshot")
    XCTAssertFalse(deferred.flatOptions.isEmpty)

    // Going to Commands materializes the full command list: ⇥ shows none of it yet, ⌘K all.
    let forTab = LazySearchModel(env: env, request: request)
    XCTAssertTrue(forTab.snapshotDeferred)
    XCTAssertTrue(forTab.handleTab(backward: true))
    XCTAssertFalse(forTab.snapshotDeferred)
    XCTAssertEqual(forTab.filter, .command)
    XCTAssertFalse(forTab.snapshot.commands.isEmpty)
    XCTAssertTrue(forTab.flatOptions.isEmpty)
    forTab.enterMode(.filter(.command))
    XCTAssertFalse(forTab.flatOptions.isEmpty)

    // Post-commit `makeSnapshotIndexes()` materializes full snapshot + tab indexes without blocking open.
    let postCommit = LazySearchModel(env: env, request: request)
    XCTAssertTrue(postCommit.snapshotDeferred)
    postCommit.makeSnapshotIndexes()
    XCTAssertFalse(postCommit.snapshotDeferred)
    XCTAssertTrue(postCommit.snapshot.tabIndexesMade)
    XCTAssertFalse(postCommit.snapshot.tabs.isEmpty)
    XCTAssertFalse(postCommit.snapshot.commands.isEmpty)
    XCTAssertEqual(postCommit.keyboardOptionCount, 1, "Enter remains active after post-commit warm while still empty")
    XCTAssertNil(postCommit.tabTarget, "Tab is still the toggle's after post-commit warm")
    postCommit.choose(at: 0)
    XCTAssertTrue(postCommit.performedAny, "choosing row 0 after post-commit warm materializes and runs it")

    // Walkthrough pages step hides empty-bar rows, so keyboardOptionCount stays 0.
    context.chrome.walkthroughOnPagesStep = true
    defer { context.chrome.walkthroughOnPagesStep = false }
    let walkthrough = LazySearchModel(env: env, request: request)
    XCTAssertEqual(walkthrough.keyboardOptionCount, 0)
  }

  /// The New Page's toggle: ⇥ and ⇧⇥ go round its modes, only while nothing is typed; Esc steps out to Search; Ask is
  /// left out where Dew Agent can't be asked, and nothing of it shows on another bar.
  func testNewPageModesGoRoundWithTab() throws {
    makeLargeState()
    let newPage = TabSummary(workspaceID: context.workspaces[0].id, title: "New Page", url: URL(string: "dew://newpage"), isFreshNewPage: true)
    context.tabs.append(newPage)
    context.primaryTabID = newPage.id
    func open(isPrivate: Bool = false) -> LazySearchModel {
      LazySearchModel(env: env, request: LazySearchRequest(createLastTab: true, isPrivate: isPrivate, newPageID: newPage.id))
    }
    let model = open()
    var changes = 0
    model.onNewPageModeChange = { changes += 1 }
    XCTAssertEqual(model.newPageModes, [.search, .ask, .commands])
    var seen: [NewPageSearchMode?] = []
    for _ in 0..<3 {
      XCTAssertTrue(model.handleTab())
      seen.append(model.newPageMode)
    }
    XCTAssertEqual(seen, [.ask, .commands, .search])
    XCTAssertEqual(changes, 3, "the field follows each in the key that did it")
    XCTAssertTrue(model.handleTab(backward: true))
    XCTAssertEqual(model.newPageMode, .commands)
    XCTAssertTrue(model.flatOptions.isEmpty, "Commands from the toggle lists nothing yet")
    XCTAssertEqual(model.keyboardOptionCount, 0, "and Enter runs nothing")
    XCTAssertFalse(model.frostsItsNewPage)
    model.searchText = "new"
    XCTAssertFalse(model.flatOptions.isEmpty, "its rows come with the first letter")
    XCTAssertTrue(model.frostsItsNewPage)
    model.searchText = ""
    XCTAssertTrue(model.flatOptions.isEmpty)
    // ⌘K's lists them all, from there too, until the toggle is used again.
    model.enterMode(.filter(.command))
    XCTAssertFalse(model.flatOptions.isEmpty, "⌘K lists every command")
    XCTAssertFalse(model.newPageWaitsForWords)
    XCTAssertEqual(model.nextNewPageMode(), .search)
    XCTAssertTrue(model.stepOutOnEscape())
    XCTAssertEqual(model.newPageMode, .search)

    // Typed: ⇥ is the search's own again, and the field's end is its key chips'.
    model.searchText = "page"
    XCTAssertFalse(model.stepsNewPageMode)
    _ = model.handleTab()
    XCTAssertNotEqual(model.newPageMode, .ask)

    // Words typed in another mode go along to Ask's own field, once.
    let asking = open()
    asking.setNewPageMode(.commands)
    asking.searchText = "what changed"
    asking.setNewPageMode(.ask)
    XCTAssertFalse(asking.frostsItsNewPage, "asking keeps the page clear")
    XCTAssertEqual(asking.takeWordsForAsk()?.words, "what changed")
    XCTAssertNil(asking.takeWordsForAsk())
    XCTAssertEqual(asking.searchText, "")

    // A page left in Commands comes back as it was: closed from the toggle, listed from ⌘K.
    for listed in [false, true] {
      let left = open()
      left.setNewPageMode(.commands)
      if listed { left.enterMode(.filter(.command)) }
      let back = open()
      back.restore(try XCTUnwrap(left.draft))
      XCTAssertEqual(back.newPageMode, .commands)
      XCTAssertEqual(back.flatOptions.isEmpty, !listed)
    }

    // Out of a list of its own, straight to a mode.
    let elsewhere = open()
    elsewhere.enterMode(.filter(.history))
    XCTAssertNil(elsewhere.newPageMode)
    elsewhere.setNewPageMode(.ask)
    XCTAssertEqual(elsewhere.newPageMode, .ask)

    // Where Dew Agent can't be asked.
    let incognito = open(isPrivate: true)
    XCTAssertEqual(incognito.newPageModes, [.search, .commands])
    incognito.setNewPageMode(.ask)
    XCTAssertEqual(incognito.newPageMode, .search)
    env.newPageAsksDew = { false }
    XCTAssertEqual(open().newPageModes, [.search, .commands])
    env.newPageAsksDew = { true }
    XCTAssertNil(LazySearchModel(env: env, request: LazySearchRequest()).newPageMode, "only a New Page's own search")
  }

  // MARK: Command rows

  func testCommandRowTokensAreReusedOnlyForUnchangedText() {
    let row = CommandRow(title: "Close page", icon: .symbol("xmark"), category: .pages, keywords: "tab remove")
    let original = LazySearchSnapshot.CommandRowSnapshot(id: .closePopup, row: row, keycaps: [])
    var renamed = row
    renamed.title = "Close tab"
    let reused = LazySearchSnapshot.CommandRowSnapshot(id: .closePopup, row: row, keycaps: ["w"], previous: original)
    XCTAssertEqual(reused.tokens, original.tokens)
    XCTAssertEqual(reused.keycaps, ["w"])
    let fresh = LazySearchSnapshot.CommandRowSnapshot(id: .closePopup, row: renamed, keycaps: [], previous: original)
    XCTAssertEqual(fresh.tokens, SearchTokens(renamed.searchText))
    XCTAssertEqual(fresh.titleTokens, SearchTokens("close tab"))
  }

  // MARK: Misc

  func testSymbolNameCheckIsStable() {
    XCTAssertTrue(IconText.isSFSymbol("star.fill"))
    XCTAssertTrue(IconText.isSFSymbol("star.fill"))
    XCTAssertFalse(IconText.isSFSymbol("definitely.not.a.symbol.name"))
    XCTAssertFalse(IconText.isSFSymbol("definitely.not.a.symbol.name"))
    XCTAssertFalse(IconText.isSFSymbol(""))
  }

  func testTabsInWorkspaceDefault() {
    let ws = context.workspaces[0].id
    XCTAssertEqual(context.tabs(inWorkspace: ws).map(\.id), context.tabs.filter { $0.workspaceID == ws }.map(\.id))
    XCTAssertEqual(context.searchTabs.map(\.id), context.tabs.map(\.id))
  }

  /// Tabs in a private workspace carry `isPrivate` into `LazySearchSnapshot` and are excluded when a normal workspace
  /// is current while preserved (with `isPrivate == true`) when that private workspace is current.
  func testSearchTabsPrivateWorkspacePropagation() {
    let secretWS = WorkspaceSummary(title: "Private", icon: "✋", isPrivate: true, tabCount: 1)
    let secretTab = TabSummary(workspaceID: secretWS.id, title: "Secret doc", url: URL(string: "https://secret.example"),
                               isPrivate: true, privateWorkspaceID: secretWS.id)
    context.workspaces.append(secretWS)
    context.tabs.append(secretTab)

    let normalSnapshot = LazySearchSnapshot.capture(env)
    XCTAssertFalse(normalSnapshot.tabs.contains { $0.id == secretTab.id })

    context.currentWorkspaceID = secretWS.id
    let privateSnapshot = LazySearchSnapshot.capture(env)
    let kept = privateSnapshot.tabs.first { $0.id == secretTab.id }
    XCTAssertEqual(kept?.isPrivate, true)
  }

  func testHistoryCandidatesCacheIgnoresUnlinkedPendingTabsAndUpdatesForLinkedTabs() {
    let linkedTab = UUID()
    let unlinkedA = UUID()
    let unlinkedB = UUID()
    let history = [
      HistoryEntry(id: UUID(), url: URL(string: "https://open.example.com")!, lastVisitTitle: "Open", visitScore: 10, linkedTabIDs: [linkedTab]),
      HistoryEntry(id: UUID(), url: URL(string: "https://closed.example.com")!, lastVisitTitle: "Closed", visitScore: 5, linkedTabIDs: []),
    ]
    let cache = LazySearchIndexCache()
    cache.update(history)
    let first = cache.historyCandidates(history, pendingTabIDs: [unlinkedA])
    let second = cache.historyCandidates(history, pendingTabIDs: [unlinkedB])
    XCTAssertEqual(first.pages.map(\.key), ["h1"], "open linked tab excluded")
    XCTAssertEqual(second.pages.map(\.key), ["h1"], "changing only unlinked pending tabs keeps the same candidates")
    let afterClosingLinked = cache.historyCandidates(history, pendingTabIDs: [unlinkedB, linkedTab])
    XCTAssertEqual(afterClosingLinked.pages.map(\.key), ["h0", "h1"], "closing a linked tab restores its history candidate")
  }

  func testOpenTabByKeyStaysLazyAndUsesTabURLWhenLinkedHistoryDiffers() throws {
    let ws = context.workspaces[0]
    let historyURL = try XCTUnwrap(URL(string: "https://example.com/old-redirect"))
    let tabURL = try XCTUnwrap(URL(string: "https://example.com/current-page"))
    let entry = HistoryEntry(id: UUID(), url: historyURL, lastVisitTitle: "Old", visitScore: 10)
    let tab = TabSummary(workspaceID: ws.id, title: "Current", url: tabURL, historyEntryID: entry.id)
    context.history = [entry]
    context.tabs = [tab]
    let library = BrowserLibrary()
    context.shelfLibrary = library
    library.saveToUnsorted(url: tabURL, title: "Saved", at: Date())

    // Warm tabTokens cache first (where tab candidate URL is `entry.url`, different from `tab.url`).
    let first = LazySearchSnapshot.capture(env)
    XCTAssertEqual(first.openTabByKey[ShelfItem.addressKey(tabURL)], tab.id)
    XCTAssertNil(first.openTabByKey[ShelfItem.addressKey(historyURL)], "openTabByKey keys by tab.url, not a differing history entry URL")

    // Second capture with tabIndexesLater: reading openTabByKey must not force tabIndexes and must still key by tab.url.
    let later = LazySearchSnapshot.capture(env, tabIndexesLater: true)
    XCTAssertFalse(later.tabIndexesMade)
    XCTAssertEqual(later.openTabByKey[ShelfItem.addressKey(tabURL)], tab.id)
    XCTAssertNil(later.openTabByKey[ShelfItem.addressKey(historyURL)])
    XCTAssertFalse(later.tabIndexesMade, "reading openTabByKey must not eagerly build tabIndexes")
    _ = later.tabCandidates
    XCTAssertTrue(later.tabIndexesMade)
  }

  func testHistoryPositionsMatchesRelativeAndAbsoluteURLs() throws {
    let base = try XCTUnwrap(URL(string: "https://example.com/docs/"))
    let relative = try XCTUnwrap(URL(string: "guide", relativeTo: base))
    let absolute = try XCTUnwrap(URL(string: "https://example.com/docs/guide"))
    let entry = HistoryEntry(id: UUID(), url: relative, lastVisitTitle: "Guide", visitScore: 10)
    let tab = TabSummary(workspaceID: context.workspaces[0].id, title: "", url: absolute)
    context.history = [entry]
    context.tabs = [tab]
    let snap = LazySearchSnapshot.capture(env)
    XCTAssertEqual(snap.tabEntryIndex, [0], "relative and absolute URLs with the same absoluteString resolve to the same history entry")
  }

  func testDomainSetAndSortedHistoryCachesTrackHourAndArrayChanges() {
    let cache = LazySearchIndexCache()
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let unsorted = [entry(0, score: 1, host: "low.example.com"), entry(1, score: 50, host: "high.example.com")]
    let sorted = cache.sortedByScore(unsorted)
    XCTAssertEqual(sorted.map(\.visitScore), [50, 1])
    XCTAssertEqual(cache.sortedByScore(sorted).map(\.id), sorted.map(\.id))

    let first = cache.rankedDomainsWithSet(sorted, now: now)
    let sameHour = cache.rankedDomainsWithSet(sorted, now: now.addingTimeInterval(60))
    XCTAssertEqual(sameHour.domains, first.domains)
    XCTAssertEqual(sameHour.domainSet, Set(first.domains))
    let nextHour = cache.rankedDomainsWithSet(sorted, now: now.addingTimeInterval(7200))
    XCTAssertEqual(nextHour.domainSet, Set(nextHour.domains))
  }

  func testUnsortedPrewarmedHistoryStillSortsWhenCapturedWithIndexedHistoryOnly() async {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let low = entry(0, score: 1, host: "low.example.com")
    let high = entry(1, score: 50, host: "high.example.com")
    let unsorted = [low, high]
    await env.lazySearchCache.prewarmIndexes(history: unsorted, pendingTabIDs: [], now: now)
    XCTAssertFalse(env.lazySearchCache.isSorted(unsorted), "prewarm must not mark unsorted history as sorted")

    context.history = [low, high, entry(2, score: 2, host: "newest.example.com")]
    let snapshot = LazySearchSnapshot.capture(env, indexedHistoryOnly: true)
    XCTAssertTrue(snapshot.historyBehind)
    XCTAssertEqual(snapshot.history.map(\.visitScore), [50, 1],
                   "indexedHistoryOnly capture must defensively sort unsorted prewarmed history")
  }

  func testReportSummariesCacheReflectsChanges() {
    let cache = LazySearchIndexCache()
    let app = DewReport.App(version: "0.0.1", build: 1)
    let mac = DewReport.Mac(model: "Mac", macOS: "26.0")
    let r1 = DewReport(code: "DEW-AAAA", kind: .problem, title: "Sync stall", text: "", status: .received, createdAt: 100, updatedAt: 100, app: app, mac: mac)
    let r2 = DewReport(code: "DEW-BBBB", kind: .idea, title: "Fast tabs", text: "", status: .fixed, createdAt: 200, updatedAt: 200, app: app, mac: mac)
    let a = [r1]
    XCTAssertEqual(cache.reportSummaries(a).map(\.code), ["DEW-AAAA"])
    XCTAssertEqual(cache.reportSummaries(a).map(\.code), ["DEW-AAAA"])
    let b = [r1, r2]
    XCTAssertEqual(cache.reportSummaries(b).map(\.code), ["DEW-AAAA", "DEW-BBBB"])
  }

  func testVisitedAppIDsAndSiteSearchCachesMatchUncachedAndTrackChanges() async {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    env.now = { now }
    let ws = context.workspaces[0]
    let history = [
      HistoryEntry(url: URL(string: "https://app.slack.com/client/T1/C1")!, lastVisitTitle: "Slack", visitScore: 100, lastVisit: now),
      HistoryEntry(url: URL(string: "https://acme.example.com/search?q=roadmap")!, lastVisitTitle: "Roadmap | Acme", visitScore: 80, lastVisit: now),
      HistoryEntry(url: URL(string: "https://acme.example.com/search?q=launch")!, lastVisitTitle: "Launch | Acme", visitScore: 70, lastVisit: now),
    ]
    context.history = history
    context.tabs = [
      // Place default path first for both path-branching hosts (`docs.google.com` and `icloud.com`) so non-default
      // path-based apps (`google sheets`, `google slides`, `apple notes`) would be missed if hosts were deduplicated.
      TabSummary(workspaceID: ws.id, title: "Doc", url: URL(string: "https://docs.google.com/document/d/2")!),
      TabSummary(workspaceID: ws.id, title: "Sheet", url: URL(string: "https://docs.google.com/spreadsheets/d/1")!),
      TabSummary(workspaceID: ws.id, title: "Deck", url: URL(string: "https://docs.google.com/presentation/d/3")!),
      TabSummary(workspaceID: ws.id, title: "Mail", url: URL(string: "https://www.icloud.com/mail")!),
      TabSummary(workspaceID: ws.id, title: "Notes", url: URL(string: "https://www.icloud.com/notes/1")!),
      TabSummary(workspaceID: ws.id, title: "Repo 1", url: URL(string: "https://github.com/a/b")!),
      TabSummary(workspaceID: ws.id, title: "Repo 2", url: URL(string: "https://www.github.com/c/d")!),
    ]
    await LazySearchSnapshot.prewarm(env)

    let m1 = LazySearchModel(env: env)
    XCTAssertNotNil(m1.snapshot.siteIndex, "prewarmed snapshot must hit cached siteIndex")
    let expectedDomainApps = Set(m1.snapshot.domains.compactMap { AppScopes.app(forHost: $0)?.id })
    XCTAssertEqual(m1.snapshot.domainAppIDs, expectedDomainApps)
    XCTAssertTrue(m1.snapshot.domainAppIDs?.contains("slack") == true)
    XCTAssertTrue(m1.visitedAppIDs.contains("slack"))
    XCTAssertTrue(m1.visitedAppIDs.contains("google docs"))
    XCTAssertTrue(m1.visitedAppIDs.contains("google sheets"))
    XCTAssertTrue(m1.visitedAppIDs.contains("google slides"))
    XCTAssertTrue(m1.visitedAppIDs.contains("icloud mail"))
    XCTAssertTrue(m1.visitedAppIDs.contains("apple notes"))
    XCTAssertTrue(m1.visitedAppIDs.contains("github"))
    XCTAssertTrue(m1.learnedSiteSearches.contains { $0.keyword == "acme" })

    // Second presentation hits cross-presentation cache and reflects custom shortcut changes.
    let m2 = LazySearchModel(env: env)
    XCTAssertNotNil(m2.snapshot.siteIndex, "second presentation must share prewarmed siteIndex")
    XCTAssertEqual(m2.learnedSiteSearches.map(\.keyword), m1.learnedSiteSearches.map(\.keyword))
    XCTAssertEqual(m2.modeSiteSearches.map(\.site.keyword), m1.modeSiteSearches.map(\.site.keyword))

    env.settings.settings.siteSearchShortcuts["acme"] = "https://custom.example.com/?q=[searchTerms]"
    XCTAssertFalse(m2.learnedSiteSearches.contains { $0.keyword == "acme" },
                   "custom shortcut overrides learned keyword even when cache is warm")
    XCTAssertTrue(m2.modeSiteSearches.contains { $0.site.keyword == "acme" && $0.site.category == nil })

    // An externally supplied custom `snapshot.siteIndex` must neither read nor poison the shared cache.
    var customSnap = LazySearchSnapshot(history: [], now: now)
    customSnap.siteIndex = SiteSearch.SiteIndex(history: [
      HistoryEntry(url: URL(string: "https://widgets.example.org/search?q=alpha")!, lastVisitTitle: "Alpha | Widgets", visitScore: 90, lastVisit: now),
      HistoryEntry(url: URL(string: "https://widgets.example.org/search?q=beta")!, lastVisitTitle: "Beta | Widgets", visitScore: 80, lastVisit: now),
    ])
    let customModel = LazySearchModel(env: env, snapshot: customSnap)
    XCTAssertTrue(customModel.learnedSiteSearches.contains { $0.keyword == "widgets" })
    let emptyModel = LazySearchModel(env: env, snapshot: LazySearchSnapshot(history: [], now: now))
    XCTAssertFalse(emptyModel.learnedSiteSearches.contains { $0.keyword == "widgets" })
  }
}
