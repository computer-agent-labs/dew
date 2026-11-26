import XCTest
@testable import DewCore

/// ★ Bookmarks in the revamped Lazy Search: a mode like an app's scope. `*` (or "bookmarks", or a shelf's name) offers
/// it with the tab key; inside, shelves and folders are rows Tab or Enter steps into (the chip names the place), ⌫
/// steps back out, pages sit under their path, and a page's ✕ takes it off Shelves. Saved pages score with the typed
/// list like tagged ones and carry their place as a bubble.
@MainActor
final class LazySearchShelvesTests: XCTestCase {
  private var context: PreviewCommandContext!
  private var env: CommandEnvironment!
  private var library: BrowserLibrary!
  private var baking: ShelfItem!
  private let now = Date()

  override func setUp() async throws {
    context = PreviewCommandContext.sample()
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    library = BrowserLibrary()
    context.shelfLibrary = library
    func url(_ s: String) -> URL { URL(string: s)! }
    library.saveToUnsorted(url: url("https://www.quantamagazine.org/"), title: "Quanta Magazine", at: now - 3 * 86_400)
    library.saveToUnsorted(url: url("https://github.com"), title: "GitHub", at: now)  // open in the sample's Work
    let recipes = library.addShelf(title: "Recipes", icon: "🍞")
    library.placePage(url: url("https://www.seriouseats.com/"), title: "Serious Eats", in: recipes.id)
    baking = library.addShelfFolder(title: "Baking", in: recipes.id)
    library.placePage(url: url("https://www.kingarthurbaking.com/recipes"), title: "King Arthur Baking recipes", in: baking.id)
    let bread = library.addShelfFolder(title: "Bread", in: baking.id)!
    library.placePage(url: url("https://www.theperfectloaf.com/"), title: "The Perfect Loaf: sourdough", in: bread.id)
    let swift = library.addShelf(title: "Swift", icon: "🦅")
    library.placePage(url: url("https://www.swift.org/documentation/"), title: "Swift.org – Documentation", in: swift.id)
  }

  private func makeModel(_ request: LazySearchRequest = LazySearchRequest()) -> LazySearchModel {
    env.modals.present(.lazySearch(request))
    return LazySearchModel(env: env, request: request)
  }

  private func rows(_ model: LazySearchModel, _ section: String) -> [LazySearchOption] {
    model.sections.first { $0.title == section }?.options ?? []
  }

  func testStarOffersBookmarksWithTheTabKeyAndTabEntersIt() throws {
    let model = makeModel()
    model.searchText = "*"
    let lead = try XCTUnwrap(model.flatOptions.first)
    XCTAssertEqual(lead.title, "Bookmarks", "the keyword leads, as / does for Commands")
    XCTAssertEqual(model.tabTargetIndex, 0, "the tab key is on it")
    XCTAssertTrue(model.handleTab())
    XCTAssertEqual(model.filter, .bookmarks(scopeID: nil, path: nil))
    XCTAssertEqual(model.filter?.chipName, "Bookmarks")
    XCTAssertEqual(model.filter?.icon, .symbol("star.fill"), "the chip's star")
    XCTAssertEqual(model.text, "")
    XCTAssertEqual(rows(model, "Shelf").map(\.title), ["Unsorted", "Recipes", "Swift"])
    XCTAssertEqual(rows(model, "Shelf").map(\.subtitle), ["– 2 pages", "– 3 pages", "– 1 page"])
    XCTAssertEqual(model.sections.map(\.title), ["Shelf", "Unsorted", "Recipes", "Recipes › Baking", "Recipes › Baking › Bread", "Swift"])
  }

  /// A saved page you've visited keeps the saved lift: its history row (which has the visits, so it's
  /// the one kept) carries it, and beats a slightly more visited page that isn't saved.
  func testAVisitedSavedPageBeatsAVisitedPageThatIsntSaved() {
    let saved = URL(string: "https://bake.example.com/saved")!, other = URL(string: "https://bake.example.com/other")!
    context.history.append(HistoryEntry(url: other, lastVisitTitle: "Weekend bread plan", visitScore: 150))
    context.history.append(HistoryEntry(url: saved, lastVisitTitle: "Weekend bread list", visitScore: 100))
    library.placePage(url: saved, title: "Weekend bread list", in: baking.id)
    let model = makeModel()
    model.searchText = "weekend bread"
    let pages = model.flatOptions.compactMap(\.url).filter { $0 == saved || $0 == other }
    XCTAssertEqual(pages, [saved, other], "the saved page first, once")
  }

  /// "#", where tags were before they became shelves, leads with Bookmarks as "*" does.
  func testHashOffersBookmarksLikeStar() throws {
    let model = makeModel()
    model.searchText = "#"
    XCTAssertEqual(model.flatOptions.first?.title, "Bookmarks")
    XCTAssertEqual(model.tabTargetIndex, 0)
    XCTAssertTrue(model.handleTab())
    XCTAssertEqual(model.filter, .bookmarks(scopeID: nil, path: nil))
    XCTAssertEqual(model.mode(forKeyword: "#"), .filter(.bookmarks(scopeID: nil, path: nil)))
  }

  func testTabStepsIntoAShelfAndAFolderAndDeleteStepsBackOut() throws {
    let model = makeModel(LazySearchRequest(filter: .bookmarks(scopeID: nil, path: nil)))
    let recipes = try XCTUnwrap(rows(model, "Shelf").firstIndex { $0.title == "Recipes" })
    model.highlightedIndex = model.flatOptions.firstIndex { $0.id == rows(model, "Shelf")[recipes].id }!
    XCTAssertEqual(model.tabTargetIndex, model.highlightedIndex, "the highlighted place takes Tab")
    XCTAssertTrue(model.handleTab())
    XCTAssertEqual(model.filter?.chipName, "Recipes")
    XCTAssertEqual(rows(model, "Folder").map(\.title), ["Baking"])
    XCTAssertEqual(model.sections.map(\.title), ["Folder", "Recipes", "Recipes › Baking", "Recipes › Baking › Bread"])
    // Enter on a folder steps in too.
    model.perform(rows(model, "Folder")[0], sectionTitle: "Folder")
    XCTAssertEqual(model.filter, .bookmarks(scopeID: baking.id, path: "Recipes › Baking"))
    XCTAssertEqual(model.filter?.chipName, "Recipes › Baking")
    XCTAssertEqual(model.sections.flatMap(\.options).filter { $0.shelfItemID != nil }.map(\.title),
                   ["King Arthur Baking recipes", "The Perfect Loaf: sourdough"], "the folder and the ones inside it")
    model.stepBack()
    XCTAssertEqual(model.filter?.chipName, "Recipes", "⌫ goes up one level")
    model.stepBack()
    XCTAssertEqual(model.filter, .bookmarks(scopeID: nil, path: nil))
    model.stepBack()
    XCTAssertNil(model.filter, "then out")
  }

  func testTypingInBookmarksFindsPlacesByNameAndPagesByTitleOrSite() {
    let model = makeModel(LazySearchRequest(filter: .bookmarks(scopeID: nil, path: nil)))
    model.searchText = "bak"
    XCTAssertEqual(rows(model, "Folder").map(\.title), ["Recipes › Baking"], "a place by its own name, with its path")
    XCTAssertEqual(model.sections.flatMap(\.options).filter { $0.shelfItemID != nil }.map(\.title), ["King Arthur Baking recipes"])
    model.searchText = "swift.org"
    XCTAssertEqual(model.sections.flatMap(\.options).map(\.title), ["Swift.org – Documentation"], "by site too")
    model.searchText = ""
    let github = model.sections.flatMap(\.options).first { $0.title == "GitHub" }
    XCTAssertEqual(github?.subtitle, "– already open here", "an open page jumps to its tab")
    XCTAssertEqual(model.sections.flatMap(\.options).first { $0.title == "Quanta Magazine" }?.subtitle, "– kept 3 days ago")
  }

  func testASavedRowsCrossTakesItOffShelves() throws {
    let model = makeModel(LazySearchRequest(filter: .bookmarks(scopeID: nil, path: nil)))
    let quanta = try XCTUnwrap(model.flatOptions.first { $0.title == "Quanta Magazine" })
    XCTAssertFalse(quanta.isRemovablePage, "not out of history")
    XCTAssertFalse(quanta.isClosablePage)
    XCTAssertTrue(model.removePage(quanta))
    XCTAssertFalse(model.flatOptions.contains { $0.title == "Quanta Magazine" }, "it leaves the list at once")
    XCTAssertFalse(library.isShelved(URL(string: "https://www.quantamagazine.org/")!))
    // The toast's Undo (or ⌘Z) with the bar still open: back on Shelves, and back in the list at once.
    context.undoRemoveFromShelves()
    XCTAssertTrue(library.isShelved(URL(string: "https://www.quantamagazine.org/")!))
    XCTAssertTrue(model.flatOptions.contains { $0.title == "Quanta Magazine" }, "Undo lists it again while the bar is open")
    // ⌘⌫ on a saved row in Bookmarks does the same.
    model.highlightedIndex = try XCTUnwrap(model.flatOptions.firstIndex { $0.title == "Serious Eats" })
    XCTAssertTrue(model.removeHighlightedHistory())
    XCTAssertFalse(library.isShelved(URL(string: "https://www.seriouseats.com/")!))
  }

  func testSavedPagesScoreWithTheTypedListAndCarryTheirPlace() throws {
    let model = makeModel()
    model.searchText = "sourdough"
    let saved = try XCTUnwrap(model.flatOptions.first { $0.title == "The Perfect Loaf: sourdough" })
    XCTAssertEqual(saved.shelfPath, "Recipes › Baking › Bread")
    XCTAssertEqual(saved.action, .historyItem(url: URL(string: "https://www.theperfectloaf.com/")!, openTabID: nil, pendingDeletion: false))
    XCTAssertNil(saved.shelfItemID, "the default list's ✕ keeps its meaning (history)")

    model.searchText = "github"
    let github = model.flatOptions.filter { $0.url?.host == "github.com" }
    XCTAssertEqual(github.count, 1, "the open page is offered once, as its tab")
    XCTAssertEqual(github.first?.shelfPath, "Unsorted")
  }

  func testTypingAShelfsNameOffersItWithTheTabKey() throws {
    let model = makeModel()
    model.searchText = "reci"
    let row = try XCTUnwrap(model.flatOptions.first { $0.title == "Recipes" })
    XCTAssertEqual(row.action, .enterMode(.filter(.bookmarks(scopeID: library.shelves.first { $0.title == "Recipes" }!.id, path: "Recipes"))))
    model.searchText = "re"
    XCTAssertFalse(model.flatOptions.contains { $0.title == "Recipes" && $0.subtitle?.contains("shelf") == true }, "not from two letters")
  }

  /// Shelves named like apps or sites don't push them out of the bar's two mode places; one at most.
  func testAShelfNamedLikeASiteComesAfterItsSiteSearchAndOnlyOnce() {
    for name in ["YouTube", "YouTube Music"] {
      let shelf = library.addShelf(title: name)
      library.placePage(url: URL(string: "https://example.org/\(name.count)")!, title: name, in: shelf.id)
    }
    let model = makeModel()
    model.searchText = "you"
    let modes = model.flatOptions.compactMap { option -> LazySearchMode? in
      if case .enterMode(let mode) = option.action { return mode }; return nil
    }
    func isPlace(_ mode: LazySearchMode) -> Bool { if case .filter(.bookmarks) = mode { return true }; return false }
    // (YouTube is a web app the sample has visited: its app row stands for its site's search.)
    XCTAssertEqual(modes.first.map(isPlace), false, "the app (or site) keeps the first place: \(modes)")
    XCTAssertEqual(modes.filter(isPlace).count, 1, "one place row at most: \(modes)")
  }

  /// A shelf named "Shelf" (or "Folder") doesn't share an id with the place section.
  func testAShelfNamedShelfKeepsSectionIDsUnique() {
    let odd = library.addShelf(title: "Shelf")
    library.placePage(url: URL(string: "https://example.org/odd")!, title: "Odd one", in: odd.id)
    let model = makeModel(LazySearchRequest(filter: .bookmarks(scopeID: nil, path: nil)))
    XCTAssertEqual(Set(model.sections.map(\.id)).count, model.sections.count, "\(model.sections.map(\.id))")
    XCTAssertTrue(model.sections.contains { $0.title.hasPrefix("Shelf") && $0.options.contains { $0.title == "Odd one" } })
  }

  func testSearchBookmarksOpensTheFilter() {
    env.run(.searchShelves)
    XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest(filter: .bookmarks(scopeID: nil, path: nil))))
  }

  func testNoShelvesNoBookmarksRow() {
    context.shelfLibrary = BrowserLibrary()
    let model = makeModel()
    model.searchText = "*"
    XCTAssertFalse(model.flatOptions.contains { $0.title == "Bookmarks" })
  }

  /// 20,000 shelved pages: taking them into the snapshot cold (tokenising each) and warm (the cache), and a typed ★
  /// search. Printed; loose bounds that catch something quadratic.
  func testTwentyThousandShelvedPagesStayQuick() {
    // Rows as a launch reads them (placing 20k one by one looks each address up across Shelves: an import's job).
    var items: [ShelfItem] = []
    for s in 0..<20 {
      items.append(ShelfItem(id: "s\(s)", parentID: nil, sortKey: Double(s), kind: .folder, title: "Shelf \(s)"))
      for f in 0..<10 {
        items.append(ShelfItem(id: "s\(s)f\(f)", parentID: "s\(s)", sortKey: Double(f), kind: .folder, title: "Folder \(f)"))
        for p in 0..<100 {
          items.append(ShelfItem(id: "s\(s)f\(f)p\(p)", parentID: "s\(s)f\(f)", sortKey: Double(p), kind: .page, title: "Page \(s) \(f) \(p) notes",
                                 url: URL(string: "https://s\(s).example.com/\(f)/\(p)")!))
        }
      }
    }
    let big = BrowserLibrary()
    big.restoreShelves(items)
    context.shelfLibrary = big
    var start = Date()
    var snapshot = LazySearchSnapshot.capture(env)
    let cold = Date().timeIntervalSince(start)
    XCTAssertEqual(snapshot.shelvedPages.count, 20_000)
    start = Date()
    snapshot = LazySearchSnapshot.capture(env)
    let warm = Date().timeIntervalSince(start)
    let model = makeModel(LazySearchRequest(filter: .bookmarks(scopeID: nil, path: nil)))
    start = Date()
    model.searchText = "page 19 9 99"
    let typed = Date().timeIntervalSince(start)
    XCTAssertEqual(model.sections.flatMap(\.options).map(\.title), ["Page 19 9 99 notes"])
    let plain = makeModel()
    start = Date()
    plain.searchText = "page 19 9 99"
    let typedDefault = Date().timeIntervalSince(start)
    XCTAssertTrue(plain.flatOptions.contains { $0.title == "Page 19 9 99 notes" }, "found by the typed list")
    print("LazySearchShelvesTests 20k: capture cold \(Int(cold * 1000)) ms, warm \(Int(warm * 1000)) ms, ★ keystroke \(Int(typed * 1000)) ms, "
          + "default keystroke \(Int(typedDefault * 1000)) ms")
    XCTAssertLessThan(cold, 5)
    XCTAssertLessThan(warm, 0.5, "a warm open doesn't walk Shelves again")
    XCTAssertLessThan(typed, 1)
    XCTAssertLessThan(typedDefault, 1)
  }

  /// A section's id is its title, so places sharing a path share one section.
  func testShelvesSharingANameShareOneSection() {
    let twin = library.addShelf(title: "Swift")
    library.placePage(url: URL(string: "https://www.hackingwithswift.com/")!, title: "Hacking with Swift", in: twin.id)
    let unsortedNamed = library.addShelf(title: "Unsorted")
    library.placePage(url: URL(string: "https://example.org/odd")!, title: "Odd one", in: unsortedNamed.id)
    let model = makeModel(LazySearchRequest(filter: .bookmarks(scopeID: nil, path: nil)))
    let titles = model.sections.map(\.title)
    XCTAssertEqual(titles, ["Shelf", "Unsorted", "Recipes", "Recipes › Baking", "Recipes › Baking › Bread", "Swift"])
    XCTAssertEqual(Set(model.sections.map(\.id)).count, model.sections.count, "no two sections share an id")
    XCTAssertEqual(rows(model, "Swift").map(\.title), ["Swift.org – Documentation", "Hacking with Swift"])
    XCTAssertEqual(rows(model, "Unsorted").last?.title, "Odd one")
  }

  func testAWarmOpenReusesTheIndexUntilShelvesChange() {
    let first = LazySearchSnapshot.capture(env)
    let second = LazySearchSnapshot.capture(env)
    XCTAssertEqual(first.shelf.version, second.shelf.version)
    library.saveToUnsorted(url: URL(string: "https://example.org/new")!, title: "New")
    let third = LazySearchSnapshot.capture(env)
    XCTAssertNotEqual(third.shelf.version, second.shelf.version)
    XCTAssertEqual(third.shelvedPages.first?.page.title, "New")
  }

  func testShelvedPagesInOrderFollowChanges() {
    let before = library.shelvedPagesInOrder
    XCTAssertEqual(before.map(\.pathText), ["Unsorted", "Unsorted", "Recipes", "Recipes › Baking", "Recipes › Baking › Bread", "Swift"])
    XCTAssertEqual(before[4].placeIDs.count, 3, "the shelf, Baking and Bread")
    library.saveToUnsorted(url: URL(string: "https://example.org/new")!, title: "New")
    XCTAssertEqual(library.shelvedPagesInOrder.first?.page.title, "New")
    XCTAssertEqual(library.shelvedPagesInOrder.count, 7)
  }

  // MARK: Import scale

  /// Saved pages are offered newest saved first, so the typed list's 40-match cap and 3,000 inside-word limit keep the
  /// ones kept lately.
  func testSavedCandidatesAreNewestSavedFirst() {
    let snapshot = LazySearchSnapshot.capture(env)
    let titles = snapshot.shelf.candidates.map(\.title)
    XCTAssertEqual(titles.first, "Swift.org – Documentation", "placed last")
    XCTAssertEqual(titles.last, "Quanta Magazine", "saved 3 days ago")
  }

  func testPrewarmBuildsTheIndexOffTheMainActorForTheNextOpen() async {
    await LazySearchSnapshot.prewarmShelves(env)
    XCTAssertEqual(env.lazySearchCache.shelfIndex?.version, library.shelvesVersion)
    library.saveToUnsorted(url: URL(string: "https://example.org/new")!, title: "New")
    XCTAssertNotEqual(env.lazySearchCache.shelfIndex?.version, library.shelvesVersion)
    await LazySearchSnapshot.prewarmShelves(env)
    XCTAssertEqual(env.lazySearchCache.shelfIndex?.version, library.shelvesVersion, "built for the change")
    XCTAssertEqual(LazySearchSnapshot.capture(env).shelvedPages.first?.page.title, "New")
  }

  /// A prewarm still building when a newer index exists (a capture built it for a later change)
  /// doesn't put its older one back.
  func testASlowPrewarmDoesntReplaceANewerIndex() async {
    let cache = env.lazySearchCache
    let library: BrowserLibrary = library, env: CommandEnvironment = env
    let older = library.shelvesVersion
    var newer: Int?
    // While the slow one has its copy and is off the main actor, a change and a capture build the newer index.
    await cache.prewarmShelves(library) {
      library.saveToUnsorted(url: URL(string: "https://example.org/newer")!, title: "Newer")
      XCTAssertEqual(LazySearchSnapshot.capture(env).shelvedPages.first?.page.title, "Newer")
      newer = library.shelvesVersion
    }
    XCTAssertNotNil(newer, "the slow prewarm was building (version \(older))")
    XCTAssertNotEqual(newer, older)
    XCTAssertEqual(cache.shelfIndex?.version, newer, "the older build is dropped")
    XCTAssertEqual(LazySearchSnapshot.capture(env).shelvedPages.first?.page.title, "Newer")
  }

  func testShelvesChangeCallsBackOnceATurn() async {
    var calls = 0
    library.onShelvesChange = { calls += 1 }
    library.saveToUnsorted(url: URL(string: "https://example.org/a")!, title: "A")
    library.saveToUnsorted(url: URL(string: "https://example.org/b")!, title: "B")
    XCTAssertEqual(calls, 0, "after the change is done")
    await Task.yield()
    try? await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertEqual(calls, 1)
  }

  /// 20,000 imported, then ⌘S: the first open after it, with the index prewarmed as the app does after a change, and
  /// without (the capture builds it, reusing the tokens and address keys).
  func testFirstOpenAfterSavingAmongTwentyThousandImported() async throws {
    let shelves = (0..<20).map { s in
      ImportedBookmarkNode.folder(title: "Shelf \(s)", children: (0..<10).map { f in
        .folder(title: "Folder \(f)", children: (0..<100).map { p in
          .bookmark(title: "Page \(s) \(f) \(p) notes", url: "https://s\(s).example.com/\(f)/\(p)", added: now - Double(s * 1000 + f * 100 + p))
        })
      })
    }
    let big = BrowserLibrary()
    context.shelfLibrary = big
    var start = Date()
    BrowserImportApplier(library: big, database: try AppDatabase.inMemory()).shelveBookmarks(ImportedBookmarks(bar: [], other: shelves), source: "chrome")
    let imported = Date().timeIntervalSince(start)
    start = Date()
    await LazySearchSnapshot.prewarmShelves(env)
    let prewarm = Date().timeIntervalSince(start)

    big.saveToUnsorted(url: URL(string: "https://example.org/kept")!, title: "Kept just now")
    start = Date()
    await LazySearchSnapshot.prewarmShelves(env)
    let rewarm = Date().timeIntervalSince(start)
    start = Date()
    var snapshot = LazySearchSnapshot.capture(env)
    let openPrewarmed = Date().timeIntervalSince(start)
    XCTAssertEqual(snapshot.shelvedPages.count, 20_001)
    XCTAssertEqual(snapshot.shelf.candidates.first?.title, "Kept just now")

    big.saveToUnsorted(url: URL(string: "https://example.org/kept2")!, title: "Kept again")
    start = Date()
    snapshot = LazySearchSnapshot.capture(env)
    let openUnwarmed = Date().timeIntervalSince(start)
    XCTAssertEqual(snapshot.shelvedPages.first?.page.title, "Kept again")

    let plain = makeModel()
    start = Date()
    plain.searchText = "notes"
    let typed = Date().timeIntervalSince(start)
    XCTAssertTrue(plain.flatOptions.contains { $0.title == "Page 0 0 0 notes" }, "the newest imported among the 40 kept")
    print("LazySearchShelvesTests 20k imported: import \(Int(imported * 1000)) ms, prewarm \(Int(prewarm * 1000)) ms, "
          + "after ⌘S: prewarm \(Int(rewarm * 1000)) ms, open prewarmed \(Int(openPrewarmed * 1000)) ms, "
          + "open unwarmed \(Int(openUnwarmed * 1000)) ms, keystroke \(Int(typed * 1000)) ms")
    XCTAssertLessThan(openPrewarmed, 0.5, "the open finds the index built")
    XCTAssertLessThan(openUnwarmed, 2)
  }
}
