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

  /// The snapshot built without any cache (public initialiser) from the same app state.
  private func uncachedSnapshot() -> LazySearchSnapshot {
    let history = (context.historyEntries() + env.syntheticHistory).enumerated().sorted { a, b in
      a.element.visitScore != b.element.visitScore ? a.element.visitScore > b.element.visitScore : a.offset < b.offset
    }.map(\.element)
    return LazySearchSnapshot(
      workspaces: context.workspaces, currentWorkspaceID: context.currentWorkspaceID, tabs: context.tabs,
      recentlyClosedTabs: context.recentlyClosedTabs, primaryTabID: context.primaryTabID, secondaryTabID: context.secondaryTabID,
      history: history,
      currentWorkspaceTopHits: context.currentWorkspaceID.map { context.workspaceTopHits($0) } ?? [],
      commands: env.paletteCommands().map { .init(id: $0.id, row: $0.row, keycaps: $0.shortcutStrings) }, extensions: context.activeExtensions,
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
  }
}
