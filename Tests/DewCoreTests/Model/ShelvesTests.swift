import GRDB
import XCTest
@testable import DewCore

/// Shelves (`BrowserLibrary+Shelves`): the store, Unsorted's aging, a card's sections, the picker's places, Open,
/// persistence, the Save commands, and a 20k-bookmark load.
@MainActor
final class ShelvesTests: XCTestCase {
  private let day: TimeInterval = 86_400
  private let t0 = Date(timeIntervalSince1970: 1_790_000_000)

  private func url(_ s: String) -> URL { URL(string: s)! }

  // MARK: Unsorted

  func testSaveKeepsPagesAtTheTopOfUnsortedAndASecondSaveMovesItUp() {
    let library = BrowserLibrary()
    XCTAssertNil(library.unsortedShelf)
    library.saveToUnsorted(url: url("https://a.com"), title: "A", at: t0)
    library.saveToUnsorted(url: url("https://b.com"), title: "B", at: t0 + 1)
    XCTAssertEqual(library.unsortedPages.map(\.title), ["B", "A"])
    XCTAssertEqual(library.unsortedShelf?.id, ShelfItem.unsortedID)

    library.saveToUnsorted(url: url("https://a.com/"), title: "A again", at: t0 + 2)
    XCTAssertEqual(library.unsortedPages.map(\.title), ["A again", "B"], "the same address (a trailing slash aside) moves up")
    XCTAssertEqual(library.unsortedPages.first?.addedAt, t0 + 2, "and starts aging again")
    XCTAssertEqual(library.shelfItems.count, 3, "Unsorted and two pages")
    XCTAssertTrue(library.shelves.isEmpty, "Unsorted isn't among the shelves")
  }

  func testAgingStages() {
    func stage(_ days: Double) -> ShelfAging { ShelfAging(addedAt: t0, now: t0 + days * day) }
    XCTAssertEqual(stage(0), .fresh)
    XCTAssertEqual(stage(7), .fresh)
    XCTAssertEqual(stage(7.5), .aging)
    XCTAssertEqual(stage(30), .aging)
    XCTAssertEqual(stage(31), .faded)
    XCTAssertEqual([ShelfAging.fresh, .aging, .faded].map(\.opacity), [1, 0.6, 0.35])
  }

  // MARK: Shelves and the picker

  /// A shelf "Docs" with a loose page, "API" › "Webhooks" › "Retries", and an empty folder.
  private func docsShelf(in library: BrowserLibrary) -> ShelfItem {
    let docs = library.addShelf(title: "Docs", icon: "📘", at: t0)
    func folder(_ title: String, in parent: String, _ key: Double) -> ShelfItem {
      let f = ShelfItem(parentID: parent, sortKey: key, kind: .folder, title: title, addedAt: t0)
      library.restoreRemovedShelfItems([f])
      return f
    }
    func page(_ s: String, in parent: String, _ key: Double) {
      library.restoreRemovedShelfItems([ShelfItem(parentID: parent, sortKey: key, kind: .page, title: s, url: url("https://\(s).com"), addedAt: t0)])
    }
    let api = folder("API", in: docs.id, 1)
    page("loose", in: docs.id, 2)
    _ = folder("Empty", in: docs.id, 3)
    page("auth", in: api.id, 0)
    let hooks = folder("Webhooks", in: api.id, 1)
    page("hooks", in: hooks.id, 0)
    let retries = folder("Retries", in: hooks.id, 1)
    page("retry", in: retries.id, 0)
    return docs
  }

  func testACardListsLoosePagesFirstThenFoldersNamedByTheirPath() {
    let library = BrowserLibrary()
    let docs = docsShelf(in: library)
    let sections = library.shelfSections(docs.id)
    XCTAssertEqual(sections.map(\.title), [nil, "API", "API › Webhooks", "API › Webhooks › Retries"])
    XCTAssertEqual(sections.map { $0.pages.map(\.title) }, [["loose"], ["auth"], ["hooks"], ["retry"]])
    XCTAssertEqual(library.shelfPageCount(docs.id), 4)
  }

  func testThePickerOffersUnsortedThenEachShelfWithItsFolders() {
    let library = BrowserLibrary()
    _ = docsShelf(in: library)
    library.addShelf(title: "Recipes", at: t0)
    XCTAssertEqual(library.shelfPlaces.map(\.path),
                   ["Unsorted", "Docs", "Docs › API", "Docs › API › Webhooks", "Docs › API › Webhooks › Retries", "Docs › Empty", "Recipes"])
    XCTAssertEqual(library.shelfPlaces.map(\.icon).prefix(3), ["📥", "📘", "📘"])
  }

  /// Open from a fresh New Page (which goes when the shelf's first page shows), then Undo: the shelf's
  /// pages close and unload, and the workspace shows a page it still has.
  func testUndoingAnOpenFromAFreshNewPageLeavesAPageThatsThere() throws {
    let library = Fixture.library()
    let ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    let mine = Fixture.tab("https://mine.com", title: "mine", in: ws)
    let fresh = Fixture.tab(BrowserTab.newPageURL.absoluteString, title: "", in: ws)
    ws.primaryTab = fresh
    XCTAssertTrue(fresh.isFreshNewPage)
    let effects = RecordingEffects()
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("shelves-"))!), effects: effects)
    let docs = docsShelf(in: library)
    let earlier = Fixture.tab("https://closed.com", title: "closed", in: ws)
    actions.removingTab(earlier, userInitiated: false, canUndo: false)
    let closedBefore = actions.recentlyClosed.map(\.id)
    let folder = try XCTUnwrap(actions.openShelf(try XCTUnwrap(library.shelfOpenSource(docs.id)))).folder
    XCTAssertFalse(ws.tabs.contains(fresh), "the fresh New Page went")
    let opened = FolderLayout.pages(in: folder)
    try XCTUnwrap(effects.undoStack.last).undo()
    XCTAssertTrue(ws.folders.isEmpty)
    XCTAssertEqual(ws.tabs.map(\.url?.host), ["mine.com"])
    XCTAssertTrue(ws.primaryTab === mine, "a page the workspace still has, not the New Page that went")
    XCTAssertEqual(actions.recentlyClosed.map(\.id).filter { closedBefore.contains($0) }, closedBefore,
                   "what the person closed is still there for Reopen closed page")
    XCTAssertFalse(actions.recentlyClosed.contains { page in opened.contains { $0 === page } })
    XCTAssertTrue(opened.allSatisfy { page in effects.unloaded.contains { $0 === page } })
  }

  func testPlacingAPageMovesItOutOfUnsortedAndBack() throws {
    let library = BrowserLibrary()
    let recipes = library.addShelf(title: "Recipes", at: t0)
    library.saveToUnsorted(url: url("https://bread.com"), title: "Bread", at: t0)
    library.placePage(url: url("https://bread.com"), title: "Bread", in: recipes.id, at: t0 + day)
    XCTAssertTrue(library.unsortedPages.isEmpty)
    let page = try XCTUnwrap(library.shelfChildren(of: recipes.id).first)
    XCTAssertEqual(page.addedAt, t0, "on a shelf it keeps when it was first kept")
    library.placePage(url: url("https://cake.com"), title: "Cake", in: recipes.id, at: t0)
    XCTAssertEqual(library.shelfChildren(of: recipes.id).map(\.title), ["Bread", "Cake"], "a new one goes to the end")

    library.placePage(url: url("https://bread.com"), title: "Bread", in: ShelfItem.unsortedID, at: t0 + 2 * day)
    XCTAssertEqual(library.unsortedPages.map(\.title), ["Bread"])
    XCTAssertEqual(library.unsortedPages.first?.addedAt, t0 + 2 * day, "back in Unsorted it ages from now")
    XCTAssertEqual(library.shelvedPages(for: url("https://bread.com")).count, 1, "moved, not copied")
    XCTAssertNil(library.placePage(url: url("https://x.com"), title: "", in: "nowhere"))
  }

  func testFoldersGoOnShelvesAndInFoldersNotInUnsorted() throws {
    let library = BrowserLibrary()
    let recipes = library.addShelf(title: "Recipes")
    let baking = try XCTUnwrap(library.addShelfFolder(title: "Baking", in: recipes.id))
    let bread = try XCTUnwrap(library.addShelfFolder(title: "Bread", in: baking.id))
    XCTAssertEqual(library.shelf(containing: bread.id)?.id, recipes.id)
    library.saveToUnsorted(url: url("https://a.com"), title: "A")
    XCTAssertNil(library.addShelfFolder(title: "No", in: ShelfItem.unsortedID))
    XCTAssertNil(library.addShelfFolder(title: "No", in: library.unsortedPages[0].id), "a page holds no folder")
  }

  func testRenameIconAndDeleteWithUndo() {
    let library = BrowserLibrary()
    let docs = docsShelf(in: library)
    library.renameShelfItem(docs.id, to: "  Guides ")
    library.setShelfIcon(docs.id, to: "📗")
    XCTAssertEqual(library.shelfItem(docs.id)?.title, "Guides")
    XCTAssertEqual(library.shelfItem(docs.id)?.icon, "📗")
    library.renameShelfItem(ShelfItem.unsortedID, to: "Inbox")
    XCTAssertNil(library.shelfItem(ShelfItem.unsortedID), "Unsorted isn't renamed (or made by a rename)")

    let before = library.shelfItems
    let removed = library.removeShelfItems([docs.id])
    XCTAssertEqual(removed.count, 9, "the shelf, its 4 folders and 4 pages")
    XCTAssertTrue(library.shelfItems.isEmpty)
    library.restoreRemovedShelfItems(removed)
    XCTAssertEqual(library.shelfItems, before)
  }

  // MARK: Open

  /// Open puts the shelf in the current workspace as a folder (its folders as dividers), shows its
  /// first page, and Undo takes it away; a shelf already open there opens that folder instead of a second copy.
  func testOpenPutsTheShelfInThisWorkspaceAsAFolder() throws {
    let library = Fixture.library()
    let ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    let mine = Fixture.tab("https://mine.com", title: "mine", in: ws)
    ws.primaryTab = mine
    let effects = RecordingEffects()
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("shelves-"))!), effects: effects)
    let docs = docsShelf(in: library)
    let before = library.shelfItems
    let source = try XCTUnwrap(library.shelfOpenSource(docs.id))

    let opened = try XCTUnwrap(actions.openShelf(source))
    XCTAssertFalse(opened.existing)
    let folder = opened.folder
    XCTAssertEqual(ws.folders.map(\.name), ["Docs"], "one folder, named after the shelf")
    XCTAssertEqual(folder.icon, "📘")
    XCTAssertEqual(folder.dividers.map(\.name), ["API", "API › Webhooks", "API › Webhooks › Retries"])
    XCTAssertEqual(FolderLayout.pages(in: folder).compactMap { $0.url?.host }, ["loose.com", "auth.com", "hooks.com", "retry.com"])
    XCTAssertNil(FolderLayout.divider(of: FolderLayout.pages(in: folder)[0]), "the shelf's own page is loose in the folder")
    XCTAssertEqual(ws.primaryTab?.url?.host, "loose.com", "its first page is shown")
    XCTAssertTrue(ws.tabs.contains(mine), "the workspace keeps its pages")
    XCTAssertEqual(library.shelfItems, before, "the shelf stays as it is")
    XCTAssertEqual(effects.toasts.last?.title, "Opened Docs")
    XCTAssertEqual(FolderLayout.shownOrder(of: ws).compactMap { $0.url?.host }, ["mine.com", "loose.com", "auth.com", "hooks.com", "retry.com"],
                   "every page shows, under its divider")
    XCTAssertFalse(folder.isCollapsed || folder.dividers.contains(where: \.isCollapsed))
    // As the sidebar lists it: the folder's sections, loose pages first, then each divider with its page.
    let sections = FolderLayout.entries(of: ws).compactMap { entry -> [FolderLayout.Section]? in
      if case .folder(let f, let sections) = entry, f === folder { return sections } else { return nil }
    }.first ?? []
    XCTAssertEqual(sections.map { $0.divider?.name ?? "-" }, ["-", "API", "API › Webhooks", "API › Webhooks › Retries"])
    XCTAssertEqual(sections.map { $0.families.compactMap { $0.root.url?.host } }, [["loose.com"], ["auth.com"], ["hooks.com"], ["retry.com"]])

    let again = try XCTUnwrap(actions.openShelf(source))
    XCTAssertTrue(again.existing, "already open here: that folder, not a second copy")
    XCTAssertTrue(again.folder === folder)
    XCTAssertEqual(ws.folders.count, 1)

    let openedPages = FolderLayout.pages(in: folder)
    try XCTUnwrap(effects.undoStack.last).undo()
    XCTAssertTrue(ws.folders.isEmpty, "Undo takes the folder away")
    XCTAssertEqual(ws.tabs.map(\.url?.host), ["mine.com"], "and its pages")
    XCTAssertTrue(ws.primaryTab === mine)
    XCTAssertTrue(openedPages.allSatisfy { page in effects.unloaded.contains { $0 === page } }, "closed as any page is: unloaded")
    XCTAssertFalse(actions.recentlyClosed.contains { page in openedPages.contains { $0 === page } }, "not in recently closed (Reopen closed page)")
    XCTAssertNil(library.shelfOpenSource(library.addShelf(title: "Empty").id).flatMap { $0.tabs.isEmpty ? nil : $0 }, "nothing to open")
  }

  // MARK: Persistence

  /// An imported row's browser id (`v13-bookmark-source-id`) is saved and read back.
  func testAnImportedRowsBrowserIDComesBackAfterARelaunch() async throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let shelf = ShelfItem(parentID: nil, sortKey: 1, kind: .folder, title: "Work", addedAt: t0, source: "chrome", sourceID: "guid-work")
    library.addShelfItems([shelf, ShelfItem(parentID: shelf.id, sortKey: 0, kind: .page, title: "Tracker", url: url("https://tracker.com"),
                                            addedAt: t0, source: "chrome", sourceID: "guid-tracker")])
    await store.waitForWrites()
    let restored = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(restored.shelfItems, library.shelfItems)
    XCTAssertEqual(Set(restored.shelfItems.values.compactMap(\.sourceID)), ["guid-work", "guid-tracker"])
  }

  func testShelvesComeBackAfterARelaunchAndDeletesStayDeleted() async throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let docs = docsShelf(in: library)
    library.saveToUnsorted(url: url("https://later.com"), title: "Later", at: t0)
    await store.waitForWrites()

    var restored = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(restored.shelfItems, library.shelfItems)
    XCTAssertEqual(restored.shelfSections(docs.id).map(\.title), [nil, "API", "API › Webhooks", "API › Webhooks › Retries"])

    library.removeShelfItems([docs.id])
    await store.waitForWrites()
    restored = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(restored.shelfItems.count, 2, "Unsorted and Later")
    XCTAssertEqual(restored.unsortedPages.first?.addedAt, t0)
  }

  /// Launch deletes no bookmark row. Ones that can't sit where they are move (and the move is saved);
  /// ones this build can't read stay on disk as they are, with what's inside them.
  func testLoadingMovesHomelessRowsAndHoldsUnreadableOnesWithoutDeletingAny() async throws {
    let db = try AppDatabase.inMemory()
    func row(_ id: String, parent: String?, kind: String, url: String? = nil) -> BookmarkRecord {
      BookmarkRecord(id: id, parentId: parent, sortKey: 0, kind: kind, title: id, url: url, icon: nil, addedAt: t0, source: nil)
    }
    let rows = [
      row("shelf", parent: nil, kind: "folder"),
      row("ok", parent: "shelf", kind: "page", url: "https://ok.com"),
      row("orphan", parent: "gone", kind: "page", url: "https://o.com"),
      row("orphanfolder", parent: "gone", kind: "folder"),
      row("inorphanfolder", parent: "orphanfolder", kind: "page", url: "https://in.com"),
      row("toplevelpage", parent: nil, kind: "page", url: "https://t.com"),
      row("underpage", parent: "ok", kind: "page", url: "https://u.com"),
      row("loopA", parent: "loopB", kind: "folder"),
      row("loopB", parent: "loopA", kind: "folder"),
      row("nourl", parent: "shelf", kind: "page"),
      row("separator", parent: "shelf", kind: "separator"),
      row("undernew", parent: "separator", kind: "page", url: "https://n.com"),
    ]
    try await db.writer.write { db in for row in rows { try row.insert(db) } }
    let library = try SessionStore.loadLibrary(from: db)
    let item = { (id: String) in library.shelfItem(id) }
    XCTAssertEqual(item("ok")?.parentID, "shelf")
    XCTAssertEqual(library.unsortedPages.map(\.id).sorted(), ["orphan", "toplevelpage", "underpage"], "homeless pages go to Unsorted")
    XCTAssertEqual(library.unsortedPages.first { $0.id == "orphan" }?.addedAt, t0, "keeping when they were added")
    XCTAssertNil(item("orphanfolder")?.parentID, "a homeless folder becomes a shelf")
    XCTAssertEqual(item("inorphanfolder")?.parentID, "orphanfolder", "with what's in it")
    XCTAssertEqual(Set([item("loopA")?.parentID, item("loopB")?.parentID]), [nil, "loopB"], "a loop is broken once")
    for held in ["nourl", "separator", "undernew"] { XCTAssertNil(item(held), "\(held) isn't loaded") }

    try SessionStore.deleteRowsLeftOut(by: library, in: db)
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    store.flush()
    await store.waitForWrites()
    let saved = try await db.writer.read { try BookmarkRecord.fetchAll($0) }
    XCTAssertEqual(Set(saved.map(\.id)), ["shelf", "ok", "orphan", "orphanfolder", "inorphanfolder", "toplevelpage", "underpage", "loopA", "loopB",
                                          "nourl", "separator", "undernew", ShelfItem.unsortedID], "nothing deleted; Unsorted made")
    let byID = Dictionary(uniqueKeysWithValues: saved.map { ($0.id, $0) })
    XCTAssertEqual(byID["orphan"]?.parentId, ShelfItem.unsortedID, "the move is saved")
    XCTAssertEqual(byID["separator"]?.kind, "separator", "held rows stay as they are")
    XCTAssertEqual(byID["undernew"]?.parentId, "separator")
    XCTAssertEqual(try SessionStore.loadLibrary(from: db).shelfItems, library.shelfItems, "and load the same again")
  }

  func testFoldersPastTheDepthLimitLoadAsShelvesAndDeepDeletesLeaveNothingBehind() {
    var items = [ShelfItem(id: "f0", parentID: nil, sortKey: 0, kind: .folder, title: "0")]
    for d in 1...(ShelfItem.maxDepth + 5) {
      items.append(ShelfItem(id: "f\(d)", parentID: "f\(d - 1)", sortKey: 0, kind: .folder, title: "\(d)"))
    }
    items.append(ShelfItem(id: "deep", parentID: "f\(ShelfItem.maxDepth + 5)", sortKey: 0, kind: .page, title: "deep", url: url("https://deep.com")))
    let library = BrowserLibrary()
    library.restoreShelves(items)
    // A folder goes one less deep than a page, so the deepest folder can still hold pages.
    XCTAssertNil(library.shelfItem("f\(ShelfItem.maxFolderDepth + 1)")?.parentID, "past the limit: a shelf of its own")
    XCTAssertEqual(library.shelfItem("f\(ShelfItem.maxFolderDepth)")?.parentID, "f\(ShelfItem.maxFolderDepth - 1)")
    XCTAssertNil(library.addShelfFolder(title: "too deep", in: "f\(ShelfItem.maxFolderDepth)"))
    XCTAssertNotNil(library.addShelfFolder(title: "deepest", in: "f\(ShelfItem.maxFolderDepth - 1)"))
    let page = library.placePage(url: url("https://deepest.com"), title: "", in: "f\(ShelfItem.maxFolderDepth)")!
    XCTAssertEqual(library.shelfDepth(of: page.id), ShelfItem.maxDepth)
    let reloaded = BrowserLibrary()
    reloaded.restoreShelves(Array(library.shelfItems.values))
    XCTAssertEqual(reloaded.shelfItem(page.id)?.parentID, "f\(ShelfItem.maxFolderDepth)", "a page in the deepest folder loads there")
    library.removeShelfItems(["f0", "f\(ShelfItem.maxFolderDepth + 1)"])
    XCTAssertTrue(library.shelfItems.isEmpty, "every level goes")
  }

  func testAPagesAddressKeepsTheCaseOfItsPath() {
    XCTAssertEqual(ShelfItem.addressKey(url("HTTPS://Example.COM/Docs?Q=1")), "https://example.com/Docs?Q=1")
    XCTAssertEqual(ShelfItem.addressKey(url("https://example.com/")), ShelfItem.addressKey(url("https://EXAMPLE.com")))
    let library = BrowserLibrary()
    library.saveToUnsorted(url: url("https://wiki.example.com/Docs"), title: "Docs")
    XCTAssertTrue(library.isShelved(url("https://WIKI.example.com/Docs/")))
    XCTAssertFalse(library.isShelved(url("https://wiki.example.com/docs")), "another page on a case-sensitive server")
  }

  /// 20,000 bookmarks (Unsorted, 20 shelves of 10 folders, two levels): the launch read and the busiest card. Times are
  /// printed; the bounds (Debug) catch something quadratic, not a few milliseconds. They're on this process's CPU time,
  /// which a busy Mac doesn't stretch as it does the clock (printed beside it); the store is in memory, so there's no
  /// disk wait to miss.
  func testTwentyThousandBookmarksLoadQuickly() throws {
    let db = try AppDatabase.inMemory()
    var rows: [BookmarkRecord] = []
    rows.append(BookmarkRecord(id: ShelfItem.unsortedID, parentId: nil, sortKey: 0, kind: "folder", title: "Unsorted", url: nil, icon: "📥",
                               addedAt: t0, source: nil))
    for i in 0..<500 {
      rows.append(BookmarkRecord(id: "u\(i)", parentId: ShelfItem.unsortedID, sortKey: Double(i), kind: "page", title: "Unsorted \(i)",
                                 url: "https://u\(i).example.com/", icon: nil, addedAt: t0 - Double(i) * 3600, source: nil))
    }
    var pages = 500
    for s in 0..<20 {
      rows.append(BookmarkRecord(id: "s\(s)", parentId: nil, sortKey: Double(s + 1), kind: "folder", title: "Shelf \(s)", url: nil, icon: "📚",
                                 addedAt: t0, source: "chrome"))
      for f in 0..<10 {
        let folder = "s\(s)f\(f)", sub = "s\(s)f\(f)sub"
        rows.append(BookmarkRecord(id: folder, parentId: "s\(s)", sortKey: Double(f), kind: "folder", title: "Folder \(f)", url: nil, icon: nil,
                                   addedAt: t0, source: "chrome"))
        rows.append(BookmarkRecord(id: sub, parentId: folder, sortKey: 1000, kind: "folder", title: "Sub", url: nil, icon: nil,
                                   addedAt: t0, source: "chrome"))
        for p in 0..<97 {
          rows.append(BookmarkRecord(id: "\(folder)p\(p)", parentId: p < 50 ? folder : sub, sortKey: Double(p), kind: "page", title: "Page \(p)",
                                     url: "https://s\(s).example.com/\(f)/\(p)", icon: nil, addedAt: t0, source: "chrome"))
          pages += 1
        }
      }
    }
    XCTAssertGreaterThanOrEqual(rows.count, 20_000)
    try db.writer.write { db in for row in rows { try row.insert(db) } }

    var start = Self.clocks()
    let library = try SessionStore.loadLibrary(from: db)
    let loaded = Self.clocks().since(start)
    XCTAssertEqual(library.shelfItems.count, rows.count)

    start = Self.clocks()
    let sections = library.shelfSections("s0")
    let unsorted = library.unsortedPages
    let places = library.shelfPlaces
    let card = Self.clocks().since(start)
    XCTAssertEqual(sections.reduce(0) { $0 + $1.pages.count }, 970)
    XCTAssertEqual(unsorted.count, 500)
    XCTAssertEqual(places.count, 1 + 20 * 21)

    start = Self.clocks()
    library.saveToUnsorted(url: url("https://new.example.com"), title: "New", at: t0)
    _ = library.unsortedPages
    let save = Self.clocks().since(start)
    print("ShelvesTests 20k: \(rows.count) rows, \(pages) pages; CPU (clock) load \(loaded), card+places \(card), save \(save)")
    XCTAssertLessThan(loaded.cpu, 1, "launch read")
    // CPU time misses a read that waits (on a lock, say), so the clock backs it. 5 s is about three times the 1.8 s it
    // took a test Mac with 8 busy processes per core, so load alone doesn't fail it; a wait of seconds still does.
    XCTAssertLessThan(loaded.wall, 5, "launch read, by the clock")
    XCTAssertLessThan(card.cpu, 1, "a card and the picker's places")
    XCTAssertLessThan(save.cpu, 1, "a save, with the index rebuilt")
  }

  /// This process's CPU time (user and system, every thread) and the clock, in seconds.
  struct Clocks: CustomStringConvertible {
    var cpu: TimeInterval
    var wall: TimeInterval
    func since(_ start: Clocks) -> Clocks { Clocks(cpu: cpu - start.cpu, wall: wall - start.wall) }
    var description: String { "\(Int(cpu * 1000)) ms (\(Int(wall * 1000)) ms)" }
  }

  static func clocks() -> Clocks {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    func seconds(_ t: timeval) -> TimeInterval { TimeInterval(t.tv_sec) + TimeInterval(t.tv_usec) / 1e6 }
    return Clocks(cpu: seconds(usage.ru_utime) + seconds(usage.ru_stime), wall: Date().timeIntervalSinceReferenceDate)
  }

  // MARK: Commands

  func testSavePageSavesThenOpensThePicker() throws {
    let context = PreviewCommandContext.sample()
    let library = BrowserLibrary()
    context.shelfLibrary = library
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let tab = try XCTUnwrap(context.tab(try XCTUnwrap(context.primaryTabID)))
    let page = try XCTUnwrap(tab.url)

    env.run(.savePage, keyboardShortcut: true)
    XCTAssertEqual(library.unsortedPages.map(\.url), [page])
    XCTAssertEqual(context.toasts.last?.title, "Saved to Unsorted")
    XCTAssertEqual(context.toasts.last?.shortcut, Shortcut("s", .command), "it names ⌘S, which works with single keys off")
    XCTAssertNil(env.modals.modal)

    env.run(.savePage, keyboardShortcut: true)
    XCTAssertEqual(env.modals.modal, .shelfPicker(ShelfPickerRequest(url: page, title: tab.overriddenTitle ?? tab.title)))
    XCTAssertEqual(library.unsortedPages.count, 1, "the second press saves nothing more")

    env.modals.dismiss()
    env.run(.showShelves)
    XCTAssertEqual(env.modals.modal, .shelves)
  }

  /// Save page takes every page selected in the sidebar (as Tag page did): the new ones to Unsorted, the first selected on
  /// top; when all are on Shelves already, the picker for all of them. The selection ends.
  func testSavePageTakesTheSidebarSelection() throws {
    let context = PreviewCommandContext.sample()
    let library = BrowserLibrary()
    context.shelfLibrary = library
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let web = context.tabs.filter { $0.url.map(ShelfItem.canSave) ?? false }
    XCTAssertGreaterThanOrEqual(web.count, 3)
    let picked = Array(web.prefix(3))
    library.saveToUnsorted(url: try XCTUnwrap(picked[2].url), title: picked[2].title, at: t0)

    context.selectedTabIDs = picked.map(\.id)
    env.run(.savePage, keyboardShortcut: true)
    XCTAssertEqual(library.unsortedPages.map(\.url), [picked[0].url, picked[1].url, picked[2].url], "the new two on top, in order")
    XCTAssertEqual(context.toasts.last?.title, "Saved 2 pages to Unsorted")
    XCTAssertTrue(context.selectedTabIDs.isEmpty, "the selection ends")
    XCTAssertNil(env.modals.modal)

    context.selectedTabIDs = picked.map(\.id)
    env.run(.savePage, keyboardShortcut: true)
    let pages = picked.map { ShelfPickerRequest.Page(url: $0.url!, title: $0.overriddenTitle ?? $0.title) }
    XCTAssertEqual(env.modals.modal, .shelfPicker(ShelfPickerRequest(pages: pages)), "all saved: the picker, for all three")
  }

  /// The picker's pick moves a page there and only there; its ⌥ pick puts a copy there too, keeping it where it is.
  func testPickingMovesAPageAndOptionPickingAddsACopy() throws {
    let library = BrowserLibrary()
    let page = url("https://a.com/doc")
    let work = library.addShelf(title: "Work", at: t0)
    let reading = library.addShelf(title: "Reading", at: t0)
    library.saveToUnsorted(url: page, title: "Doc", at: t0)

    library.alsoPlacePage(url: page, title: "ignored", in: work.id, at: t0 + 1)
    XCTAssertEqual(Set(library.shelvedPages(for: page).compactMap(\.parentID)), [ShelfItem.unsortedID, work.id], "kept in Unsorted too")
    XCTAssertEqual(library.shelfChildren(of: work.id).first?.title, "Doc", "with the title it has on Shelves")
    XCTAssertEqual(library.shelfChildren(of: work.id).first?.addedAt, t0, "and when it was first kept")
    library.alsoPlacePage(url: page, title: "Doc", in: work.id, at: t0 + 2)
    XCTAssertEqual(library.shelfChildren(of: work.id).count, 1, "nothing new where it is already")

    library.movePage(url: page, title: "Doc", to: reading.id, at: t0 + 3)
    XCTAssertEqual(library.shelvedPages(for: page).compactMap(\.parentID), [reading.id], "a pick: there, and only there")

    library.alsoPlacePage(url: page, title: "Doc", in: work.id, at: t0 + 4)
    library.movePage(url: page, title: "Doc", to: work.id, at: t0 + 5)
    XCTAssertEqual(library.shelvedPages(for: page).compactMap(\.parentID), [work.id], "picking a place it's in keeps that copy")
  }

  /// A pick that takes a page off its other places can be undone: the copies come back as they were,
  /// and a row the pick made goes.
  func testAPickThatRemovesCopiesCanBeUndone() {
    let library = BrowserLibrary()
    let page = url("https://a.com/doc")
    let work = library.addShelf(title: "Work", at: t0)
    let reading = library.addShelf(title: "Reading", at: t0)
    let later = library.addShelf(title: "Later", at: t0)
    library.placePage(url: page, title: "Doc", in: work.id, at: t0)
    library.alsoPlacePage(url: page, title: "Doc", in: reading.id, at: t0)
    let before = library.shelvedPages(for: page).sorted { $0.id < $1.id }

    let move = library.movePages([(page, "Doc")], to: later.id, at: t0 + 1)
    XCTAssertEqual(library.shelvedPages(for: page).compactMap(\.parentID), [later.id])
    XCTAssertEqual(move.removedCopies, 1, "one copy moved, the other taken off")
    XCTAssertTrue(move.made.isEmpty, "a copy moved: no row made")
    library.undoMove(move)
    XCTAssertEqual(library.shelvedPages(for: page).sorted { $0.id < $1.id }, before, "both back where they were")

    // "New shelf: X": Undo takes the shelf the pick made away again, now empty.
    let made = library.addShelf(title: "Made", at: t0)
    let onNew = library.movePages([(page, "Doc")], to: made.id, madeShelf: true, at: t0 + 2)
    XCTAssertEqual(onNew.removedCopies, 1)
    library.undoMove(onNew)
    XCTAssertNil(library.shelfItem(made.id), "the shelf the pick made goes with Undo")
    XCTAssertEqual(library.shelvedPages(for: page).sorted { $0.id < $1.id }, before)

    let single = library.movePages([(url("https://b.com"), "B")], to: later.id, at: t0)
    XCTAssertEqual(single.removedCopies, 0, "a page on no shelf: nothing taken off")
    XCTAssertEqual(single.made.count, 1)
    library.undoMove(single)
    XCTAssertFalse(library.isShelved(url("https://b.com")), "the row the pick made goes")
  }

  /// A row keeps whether its title is one the person gave it (`keepsTitle`) across a relaunch.
  func testAKeptTitleIsSavedAndReadBack() async throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let shelf = library.addShelf(title: "Work", at: t0)
    library.addShelfItems([ShelfItem(parentID: shelf.id, sortKey: 1, kind: .page, title: "Mine", url: url("https://a.com"), addedAt: t0,
                                     keepsTitle: true)])
    await store.waitForWrites()
    let restored = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(restored.shelvedPages(for: url("https://a.com")).map(\.keepsTitle), [true])
  }

  /// A Shelves row's pencil names every copy of the page and marks them `keepsTitle`; an empty name, or the page's own title,
  /// gives the copies the page's own title back and unmarks them.
  func testRenamingAPageOnShelvesNamesEveryCopyAndAnEmptyNameGivesItsOwnTitleBack() {
    let library = BrowserLibrary()
    let url = URL(string: "https://example.com/a")!
    library.saveToUnsorted(url: url, title: "Own title", at: t0)
    let shelf = library.addShelf(title: "Work", at: t0)
    library.alsoPlacePage(url: url, title: "Own title", in: shelf.id, at: t0)
    func copies() -> [ShelfItem] { library.shelvedPages(for: url) }
    XCTAssertEqual(copies().count, 2)

    library.renameShelfPage(url: url, to: "  My name  ", ownTitle: "Own title")
    XCTAssertEqual(copies().map(\.title), ["My name", "My name"], "every copy takes the name, trimmed")
    XCTAssertEqual(copies().map(\.keepsTitle), [true, true])

    library.renameShelfPage(url: url, to: "", ownTitle: "Own title")
    XCTAssertEqual(copies().map(\.title), ["Own title", "Own title"], "empty gives the page's own title back")
    XCTAssertEqual(copies().map(\.keepsTitle), [false, false])

    library.renameShelfPage(url: url, to: "My name", ownTitle: "Own title")
    library.renameShelfPage(url: url, to: "Own title", ownTitle: "Own title")
    XCTAssertEqual(copies().map(\.keepsTitle), [false, false], "the page's own title is no name of the person's")

    library.renameShelfPage(url: url, to: "My name", ownTitle: nil)
    library.renameShelfPage(url: url, to: " ", ownTitle: nil)
    XCTAssertEqual(copies().map(\.title), ["My name", "My name"], "with the page's own title unknown, the name stays as the title")
    XCTAssertEqual(copies().map(\.keepsTitle), [false, false], "but visits no longer give it back")
  }

  /// `b` on a page renamed in the sidebar keeps that name on Shelves, given back on visits; a page with its own title isn't marked.
  func testSavePageKeepsANameGivenInTheSidebar() throws {
    let context = PreviewCommandContext.sample()
    let library = BrowserLibrary()
    context.shelfLibrary = library
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let id = try XCTUnwrap(context.primaryTabID)
    let page = try XCTUnwrap(context.tab(id)?.url)

    env.run(.savePage, keyboardShortcut: true)
    XCTAssertEqual(library.unsortedPages.first?.keepsTitle, false, "saved with the page's own title")

    context.renameTab(id, title: "My name for it")
    env.run(.savePage, keyboardShortcut: true)
    XCTAssertEqual(library.shelvedPages(for: page).map(\.title), ["My name for it"], "b again: the saved copy takes the sidebar's name")
    XCTAssertEqual(library.shelvedPages(for: page).map(\.keepsTitle), [true])
    if case .shelfPicker(let request) = env.modals.modal {
      XCTAssertEqual(request.pages.first?.title, "My name for it")
    } else {
      XCTFail("b again opens the picker")
    }
  }

  /// Only the renamed page: a name left on the tab from the page before, by a visit to a page
  /// with a kept name or by a rename there, isn't this page's name; `b` saves it under its own title, unmarked.
  func testSavePageLeavesANameLeftOnTheTabFromAnotherPage() throws {
    let context = PreviewCommandContext.sample()
    let library = BrowserLibrary()
    context.shelfLibrary = library
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let id = try XCTUnwrap(context.primaryTabID)
    let i = try XCTUnwrap(context.tabs.firstIndex { $0.id == id })
    let tab = context.tabs[i]
    let page = try XCTUnwrap(tab.url)
    context.tabs[i].overriddenTitle = "Foo"   // shown on, but given to the page before
    context.tabs[i].pageName = nil

    env.run(.savePage, keyboardShortcut: true)
    XCTAssertEqual(library.shelvedPages(for: page).map(\.title), [tab.title], "saved under the page's own title")
    XCTAssertEqual(library.shelvedPages(for: page).map(\.keepsTitle), [false])

    env.run(.savePage, keyboardShortcut: true)
    XCTAssertEqual(library.shelvedPages(for: page).map(\.title), [tab.title], "b again renames nothing")
    XCTAssertEqual(env.modals.modal, .shelfPicker(ShelfPickerRequest(url: page, title: tab.title)))
  }

  /// A tab's name is the page's it was given on (a sidebar rename, a visit's kept name): browsing on keeps showing it, but
  /// it's no longer the page's name; back on that page it is again.
  func testATabsNameBelongsToThePageItWasGivenOn() {
    let library = BrowserLibrary()
    let ws = Fixture.workspace("Home", in: library)
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("shelves-"))!),
                                 effects: RecordingEffects())
    let tab = Fixture.tab("https://a.example/one", title: "One", in: ws)
    actions.renameTab(tab, as: "  My name ")
    XCTAssertEqual(tab.pageName, "My name")

    tab.url = URL(string: "https://a.example/two")
    XCTAssertEqual(tab.overriddenTitle, "My name", "the tab still shows it")
    XCTAssertNil(tab.pageName, "but it's not the second page's name")

    tab.url = URL(string: "https://A.example/one/")
    XCTAssertEqual(tab.pageName, "My name", "the same page again, as Shelves matches addresses")

    actions.renameTab(tab, as: "")
    XCTAssertNil(tab.overriddenTitle)
    XCTAssertNil(tab.overriddenTitleAddress)
  }

  func testOnlyWebPagesCanBeSaved() {
    XCTAssertTrue(ShelfItem.canSave(url("https://a.com/x")))
    XCTAssertTrue(ShelfItem.canSave(url("http://a.com")))
    XCTAssertFalse(ShelfItem.canSave(url("dew://newpage")))
    XCTAssertFalse(ShelfItem.canSave(url("about:blank")))
    XCTAssertFalse(ShelfItem.canSave(url("file:///tmp/a.html")))
  }

  /// A new default gives way to a key the person added to another command.
  func testAKeyThePersonAddedBeatsSavePagesNewDefault() {
    let store = ShortcutStore(settings: CommandSettingsStore(persistence: InMemorySettingsPersistence()),
                              remappableOrder: CommandRegistry.standard.remappableOrder)
    XCTAssertTrue((store.shortcuts(for: .savePage)).contains(Shortcut("b")))
    store.setShortcuts([Shortcut("b"), Shortcut("s", .command)], for: .toggleExtensionsManager)
    XCTAssertFalse(store.shortcuts(for: .savePage).contains(Shortcut("b")), "their b wins")
    XCTAssertFalse(store.shortcuts(for: .savePage).contains(Shortcut("s", .command)), "and their ⌘S")
    XCTAssertTrue(store.shortcuts(for: .saveSidePage).contains(Shortcut("b", .shift)), "keys they didn't take stay")
    store.resetToDefault(.toggleExtensionsManager)
    XCTAssertTrue(store.shortcuts(for: .savePage).contains(Shortcut("b")), "and come back with the reset")
    // New Window gives way too in Modern (for the ⌘N it takes), and still takes Save page's place.
    store.settings.settings.shortcutMappingMode = .modern
    store.setShortcuts([Shortcut("b")], for: .newWindow)
    XCTAssertFalse(store.shortcuts(for: .savePage).contains(Shortcut("b")), "their b on New Window wins")
    XCTAssertTrue(store.conflictingShortcuts.isEmpty)
    store.resetToDefault(.newWindow)
    store.settings.settings.remappedCommands["goneCommand"] = [Shortcut("b")]
    store.rebuild()
    XCTAssertTrue(store.shortcuts(for: .savePage).contains(Shortcut("b")), "a remap for a command this Dew doesn't have takes nothing")
  }

  /// Corrupt data nesting folders tens of thousands deep loads (in pieces of at most `maxDepth`)
  /// instead of running the stack out at launch.
  func testAVeryDeepCorruptChainLoadsWithoutRecursingToTheRoot() {
    let count = 50_000
    var items = [ShelfItem(id: "f0", parentID: nil, sortKey: 0, kind: .folder, title: "0")]
    for d in 1..<count { items.append(ShelfItem(id: "f\(d)", parentID: "f\(d - 1)", sortKey: 0, kind: .folder, title: "\(d)")) }
    let library = BrowserLibrary()
    library.restoreShelves(items)
    XCTAssertEqual(library.shelfItems.count, count, "every folder kept")
    XCTAssertLessThanOrEqual(items.map { library.shelfDepth(of: $0.id) }.max() ?? 0, ShelfItem.maxDepth)
  }

  func testShortcutsSavePageOnCommandSPageFirstAndBAsASingleKey() {
    let modern = DefaultShortcuts.modern
    let modernSave = modern[.savePage] ?? []
    XCTAssertTrue(modernSave.contains(Shortcut("b")))
    XCTAssertEqual(modernSave.first { $0 == Shortcut("s", .command) }?.layerBehind, true, "Modern: the page has ⌘S first")
    XCTAssertTrue((modern[.saveSidePage] ?? []).contains(Shortcut("b", .shift)))
    XCTAssertEqual(modern[.showShelves], [Shortcut("b", .option)], "Modern: ⌥B shows Shelves, beside b and ⇧B")
    XCTAssertTrue((modern[.doneMainPage] ?? []).contains(Shortcut("d", .command)), "Modern: ⌘D stays Done")

    let classic = DefaultShortcuts.classicStyle
    let classicSave = classic[.savePage] ?? []
    XCTAssertEqual(classicSave.first { $0 == Shortcut("d", .command) }?.layerBehind, true, "Classic: ⌘D bookmarks (page first)")
    XCTAssertTrue(classicSave.contains(Shortcut("b")))
    XCTAssertTrue((classic[.saveSidePage] ?? []).contains(Shortcut("b", .shift)))
    XCTAssertEqual(classic[.showShelves], [Shortcut("b", [.command, .shift]), Shortcut("b", .option)], "Classic: ⇧⌘B and ⌥B show Shelves")
    XCTAssertEqual(classic[.toggleLeftPanel], [Shortcut("s", .command)], "Classic: ⌘S toggles the sidebar")
    XCTAssertFalse((classic[.doneMainPage] ?? []).contains(Shortcut("d", .command)), "Classic: ⌘D no longer closes the page")
  }

  func testBookmarkFindsSavePage() {
    let registry = CommandRegistry.standard
    let env = CommandEnvironment(context: PreviewCommandContext.sample(), settingsPersistence: InMemorySettingsPersistence())
    XCTAssertTrue(registry[.savePage]?.row?(env)?.keywords?.contains("bookmark") == true)
  }

  /// In a mini-window `b` saves its page (Save page is a mini-window command), and the
  /// second press opens the picker over that page, there; the sidebar's selection is left alone.
  func testSavePageInAMiniWindowSavesItsPageAndShowsThePickerThere() throws {
    XCTAssertTrue(DefaultShortcuts.miniWindowCommands.contains(.savePage))
    let context = PreviewCommandContext.sample()
    let library = BrowserLibrary()
    context.shelfLibrary = library
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let mini = context.tabs[3]
    context.miniWindowTabID = mini.id
    env.modals.miniWindowTabID = { [context] in context.miniWindowTabID }
    let selected = [context.tabs[1].id, context.tabs[2].id]
    context.selectedTabIDs = selected

    env.run(.savePage, keyboardShortcut: true)
    XCTAssertEqual(library.unsortedPages.map(\.url), [mini.url], "the mini-window's page, not the selection")
    XCTAssertEqual(context.selectedTabIDs, selected, "the selection stays")

    env.run(.savePage, keyboardShortcut: true)
    guard case .shelfPicker(let request) = env.modals.modal else { return XCTFail("the picker") }
    XCTAssertEqual(request.tabID, mini.id)
    XCTAssertEqual(env.modals.showingInMiniWindowTabID, mini.id, "shown in the mini-window")
  }
}
