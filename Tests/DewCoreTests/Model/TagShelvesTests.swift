import GRDB
import XCTest
@testable import DewCore

/// Tags become shelves (`TagShelves`): each tag a shelf in order with its color as a dot, a page with several tags on
/// each shelf, an older import's browser tag only for its loose pages, shelves already there filled rather than
/// twinned, and a second run adding nothing.
@MainActor
final class TagShelvesTests: XCTestCase {
  private let t0 = Date(timeIntervalSince1970: 1_790_000_000)

  private func tag(_ name: String, _ color: String = "blue", _ order: Double) -> TagShelves.Tag {
    TagShelves.Tag(id: UUID().uuidString, name: name, color: color, sortKey: order)
  }

  private func titles(_ library: BrowserLibrary, _ shelf: String) -> [String] {
    guard let id = library.shelves.first(where: { $0.title == shelf })?.id else { return [] }
    return library.shelfChildren(of: id).map(\.displayTitle)
  }

  func testEachTagBecomesAShelfInOrderWithItsPagesAndColor() {
    let work = tag("Work", "red", 1), read = tag("Reading", "teal", 0), quick = tag("Quick", "quick", 2)
    let source = TagShelves.Source(tags: [work, read, quick], pages: [
      TagShelves.Page(url: "https://docs.example.com/a", title: "Spec", lastVisit: t0, tagIDs: [work.id, read.id]),
      TagShelves.Page(url: "https://news.example.com", title: "", lastVisit: nil, tagIDs: [read.id]),
    ])
    let library = BrowserLibrary()
    let counts = library.shelveTags(source, now: t0 + 100)

    XCTAssertEqual(library.shelves.map(\.title), ["Reading", "Work", "Quick"], "in the tags' order")
    XCTAssertEqual(library.shelves.map(\.icon), ["🩵", "🔴", "⚪️"], "each color as a dot")
    XCTAssertEqual(titles(library, "Work"), ["Spec"])
    XCTAssertEqual(titles(library, "Reading"), ["Spec", "news.example.com"], "a page with two tags is on both shelves")
    XCTAssertEqual(titles(library, "Quick"), [], "a tag without pages still makes its shelf")
    XCTAssertNil(library.unsortedShelf, "nothing goes to Unsorted, so nothing fades")
    let spec = library.shelvedPages(for: URL(string: "https://docs.example.com/a")!)
    XCTAssertEqual(spec.map(\.addedAt), [t0, t0], "kept since it was last open")
    XCTAssertEqual(library.shelvedPages(for: URL(string: "https://news.example.com")!).first?.addedAt, t0 + 100, "else now")
    XCTAssertTrue(library.shelfItems.values.allSatisfy { $0.source == nil }, "not from a browser")
    XCTAssertEqual(counts.pages, 3)
    XCTAssertEqual(counts.shelves, 3)
  }

  func testTheBrowserTagKeepsOnlyItsLoosePagesNotAlreadyShelved() {
    let chrome = tag("chrome", "orange", 0), folder = tag("Recipes", "green", 1), own = tag("Chrome", "pink", 2)
    let library = BrowserLibrary()
    library.saveToUnsorted(url: URL(string: "https://kept.example.com")!, title: "Kept", at: t0)
    let source = TagShelves.Source(tags: [chrome, folder, own], pages: [
      TagShelves.Page(url: "https://loose.example.com", title: "Loose", tagIDs: [chrome.id]),
      TagShelves.Page(url: "https://bread.example.com", title: "Bread", tagIDs: [chrome.id, folder.id]),
      TagShelves.Page(url: "https://kept.example.com", title: "Kept", tagIDs: [chrome.id]),
    ])
    library.shelveTags(source, now: t0)

    XCTAssertEqual(library.shelves.map(\.title), ["Chrome", "Recipes"],
                   "the browser's tag is named as the browser; \"Chrome\" in any case is the browser's tag too")
    XCTAssertEqual(titles(library, "Chrome"), ["Loose"], "only the page no other tag files, and not one Shelves already keeps")
    XCTAssertEqual(titles(library, "Recipes"), ["Bread"])
    XCTAssertEqual(library.unsortedPages.map(\.title), ["Kept"])
  }

  /// A browser's tag whose loose pages are all bookmarklets (nothing Dew can open) makes no empty browser shelf; a tag of
  /// the person's own with only bookmarklets still names its shelf.
  func testABrowserTagWithOnlyBookmarkletsMakesNoShelf() {
    let chrome = tag("chrome", "orange", 0), own = tag("Tools", "red", 1)
    let source = TagShelves.Source(tags: [chrome, own], pages: [
      TagShelves.Page(url: "javascript:alert(1)", title: "Bookmarklet", tagIDs: [chrome.id]),
      TagShelves.Page(url: "javascript:alert(2)", title: "Another", tagIDs: [own.id]),
    ])
    let library = BrowserLibrary()
    library.shelveTags(source, now: t0)
    XCTAssertEqual(library.shelves.map(\.title), ["Tools"])
  }

  func testTheBrowserTagWithNothingLeftMakesNoShelf() {
    let safari = tag("safari", "blue", 0), folder = tag("Work", "red", 1)
    let source = TagShelves.Source(tags: [safari, folder], pages: [
      TagShelves.Page(url: "https://a.example.com", title: "A", tagIDs: [safari.id, folder.id]),
    ])
    let library = BrowserLibrary()
    library.shelveTags(source, now: t0)
    XCTAssertEqual(library.shelves.map(\.title), ["Work"])
  }

  func testAShelfOfTheSameNameTakesThePagesItLacks() {
    let library = BrowserLibrary()
    let existing = library.addShelf(title: "Work", icon: "💼", at: t0)
    library.placePage(url: URL(string: "https://a.example.com")!, title: "A", in: existing.id, at: t0)
    let work = tag("work", "red", 0)
    let source = TagShelves.Source(tags: [work], pages: [
      TagShelves.Page(url: "https://a.example.com/", title: "A again", tagIDs: [work.id]),
      TagShelves.Page(url: "https://b.example.com", title: "B", tagIDs: [work.id]),
    ])
    library.shelveTags(source, now: t0)
    XCTAssertEqual(library.shelves.map(\.title), ["Work"], "names matched ignoring case: no second Work")
    XCTAssertEqual(library.shelves.first?.icon, "💼", "its own icon stays")
    XCTAssertEqual(titles(library, "Work"), ["A", "B"], "only the page it didn't have")
  }

  func testASecondRunAddsNothingEvenAfterARename() throws {
    let read = tag("Reading", "teal", 0)
    let source = TagShelves.Source(tags: [read], pages: [
      TagShelves.Page(url: "https://a.example.com", title: "A", tagIDs: [read.id]),
    ])
    let library = BrowserLibrary()
    library.shelveTags(source, now: t0)
    let shelf = try XCTUnwrap(library.shelves.first)
    library.renameShelfItem(shelf.id, to: "Later")
    let before = library.shelfItems.count
    let counts = library.shelveTags(source, now: t0 + 1)
    XCTAssertEqual(library.shelfItems.count, before)
    XCTAssertEqual(library.shelves.map(\.title), ["Later"], "found by the tag's id, whatever it's called now")
    XCTAssertEqual(counts.pages, 0)
  }

  func testPagesDewCantOpenAreLeftOut() {
    let work = tag("Work", "red", 0)
    let source = TagShelves.Source(tags: [work], pages: [
      TagShelves.Page(url: "javascript:alert(1)", title: "Bookmarklet", tagIDs: [work.id]),
      TagShelves.Page(url: "https://a.example.com", title: "A", tagIDs: [work.id]),
    ])
    let library = BrowserLibrary()
    library.shelveTags(source, now: t0)
    XCTAssertEqual(titles(library, "Work"), ["A"])
  }

  /// A bookmark in Chrome's and Safari's loose bookmarks carries both browser tags; it lands on one
  /// browser shelf (the first in the tags' order), not on none.
  func testAPageWithTwoBrowserTagsLandsOnOneBrowserShelf() {
    let safari = tag("safari", "blue", 0), chrome = tag("chrome", "orange", 1)
    let source = TagShelves.Source(tags: [safari, chrome], pages: [
      TagShelves.Page(url: "https://both.example.com", title: "Both", tagIDs: [chrome.id, safari.id]),
      TagShelves.Page(url: "https://chrome-only.example.com", title: "Chrome only", tagIDs: [chrome.id]),
    ])
    let library = BrowserLibrary()
    library.shelveTags(source, now: t0)
    XCTAssertEqual(library.shelves.map(\.title), ["Safari", "Chrome"])
    XCTAssertEqual(titles(library, "Safari"), ["Both"], "on the first browser shelf in the tags' order")
    XCTAssertEqual(titles(library, "Chrome"), ["Chrome only"], "and not on the other too")
  }

  /// The importer reused a tag ignoring case, so the browser's tag can be "Chrome"; it's still the
  /// browser's tag (no shelf of every bookmark).
  func testTheBrowserTagIsFoundInAnyCase() {
    let chrome = tag("Chrome", "orange", 0), work = tag("Work", "red", 1)
    let source = TagShelves.Source(tags: [chrome, work], pages: [
      TagShelves.Page(url: "https://loose.example.com", title: "Loose", tagIDs: [chrome.id]),
      TagShelves.Page(url: "https://filed.example.com", title: "Filed", tagIDs: [chrome.id, work.id]),
    ])
    let library = BrowserLibrary()
    library.shelveTags(source, now: t0)
    XCTAssertEqual(titles(library, "Chrome"), ["Loose"])
    XCTAssertEqual(titles(library, "Work"), ["Filed"])
    // SigmaOS is a source, but no import tagged pages with its name: a "SigmaOS" tag is a person's own, kept whole.
    XCTAssertNil(TagShelves.importBrowser(taggedAs: "sigmaos"))
    // Nor a channel's or fork's: none of them tagged pages, so a "Chromium" or "Waterfox" tag is a person's own too.
    XCTAssertEqual(TagShelves.importBrowser(taggedAs: "chrome"), .chrome)
    XCTAssertNil(TagShelves.importBrowser(taggedAs: "Chromium"))
    XCTAssertNil(TagShelves.importBrowser(taggedAs: "waterfox"))
  }

  /// An older import tagged a page in Bar › Work › Projects "Work" and "Projects"; a re-import since
  /// made Work a shelf with a Projects folder. The page isn't added to Work again, nor to a new Projects shelf; a page of
  /// the tag that isn't in a Projects folder yet makes one with only that page.
  func testAPageAlreadyNestedInAReimportedShelfIsntAddedAgain() throws {
    let library = BrowserLibrary()
    let workShelf = library.addShelf(title: "Work", at: t0)
    let projects = try XCTUnwrap(library.addShelfFolder(title: "Projects", in: workShelf.id, at: t0))
    library.placePage(url: URL(string: "https://p.example.com/spec")!, title: "Spec", in: projects.id, at: t0)
    let work = tag("work", "red", 0), projectsTag = tag("Projects", "green", 1), notes = tag("Notes", "blue", 2)
    let source = TagShelves.Source(tags: [work, projectsTag, notes], pages: [
      TagShelves.Page(url: "https://p.example.com/spec/", title: "Spec", tagIDs: [work.id, projectsTag.id]),
      TagShelves.Page(url: "https://n.example.com", title: "Note", tagIDs: [notes.id]),
    ])
    let before = library.shelfItems.count
    library.shelveTags(source, now: t0)
    XCTAssertEqual(library.shelves.map(\.title), ["Work", "Notes"], "no Projects shelf: its one page is in a Projects folder")
    XCTAssertEqual(library.shelfChildren(of: workShelf.id).map(\.title), ["Projects"], "nothing added at Work's top level")
    XCTAssertEqual(library.shelfItems.count, before + 2, "only Notes and its page")

    let more = TagShelves.Source(tags: [projectsTag], pages: [
      TagShelves.Page(url: "https://p.example.com/spec", title: "Spec", tagIDs: [projectsTag.id]),
      TagShelves.Page(url: "https://p.example.com/plan", title: "Plan", tagIDs: [projectsTag.id]),
    ])
    library.shelveTags(more, now: t0)
    XCTAssertEqual(titles(library, "Projects"), ["Plan"], "a page not in a Projects folder yet: a shelf with only that page")
  }

  /// A title the person gave a page (SigmaOS's, an older import's short bookmark name) is marked kept on its rows.
  func testACustomTitleIsKeptOnTheShelfRows() {
    let work = tag("Work", "red", 0), read = tag("Reading", "teal", 1)
    let source = TagShelves.Source(tags: [work, read], pages: [
      TagShelves.Page(url: "https://a.example.com", title: "My name for it", keepsTitle: true, tagIDs: [work.id, read.id]),
      TagShelves.Page(url: "https://b.example.com", title: "Its own title", tagIDs: [work.id]),
    ])
    let library = BrowserLibrary()
    library.shelveTags(source, now: t0)
    XCTAssertEqual(library.shelvedPages(for: URL(string: "https://a.example.com")!).map(\.keepsTitle), [true, true])
    XCTAssertEqual(library.shelvedPages(for: URL(string: "https://b.example.com")!).map(\.keepsTitle), [false])
  }

  /// The move is marked done only once its rows are saved. A write that fails leaves it unmarked; the
  /// next launch (a fresh library) moves them again and saves them.
  func testAFailedSaveLeavesTheMoveToRunAgain() async throws {
    let db = try AppDatabase.inMemory()
    let history = HistoryStore(database: db)
    let t0 = self.t0
    try await db.writer.write { db in
      try TagRecord(id: "T", name: "Work", color: "red", sortKey: 0).insert(db)
      var item = HistoryItemRecord(id: nil, url: "https://a.example.com", title: "A", overriddenTitle: nil, faviconURL: nil,
                                   visitCountScore: 100, visitCount: 1, lastVisitAt: t0)
      try item.insert(db)
      try HistoryItemTagRecord(itemId: item.id!, tagId: "T").insert(db)
      try db.execute(sql: "CREATE TRIGGER failBookmarks BEFORE INSERT ON bookmark BEGIN SELECT RAISE(ABORT, 'test'); END")
    }
    let first = SessionStore(database: db, library: BrowserLibrary())
    let failed = await TagShelves.settle(history: history, library: first.library, session: first)
    XCTAssertFalse(failed)
    XCTAssertNil(first.readAppState(AppStateKey.didShelveTags), "not marked: the rows weren't saved")

    try await db.writer.write { db in try db.execute(sql: "DROP TRIGGER failBookmarks") }
    let relaunched = SessionStore(database: db, library: try SessionStore.loadLibrary(from: db))
    let done = await TagShelves.settle(history: history, library: relaunched.library, session: relaunched)
    XCTAssertTrue(done)
    XCTAssertNotNil(relaunched.readAppState(AppStateKey.didShelveTags))
    XCTAssertEqual(try SessionStore.loadLibrary(from: db).shelves.map(\.title), ["Work"], "saved this time")
  }

  /// A migrated row the person took off before the save was checked doesn't hold the move back
  /// (it's not saved, and requiring it would leave the move to run again and put it back at the next launch).
  func testARowDeletedBeforeTheSaveIsCheckedDoesntComeBack() async throws {
    let db = try AppDatabase.inMemory()
    let history = HistoryStore(database: db)
    let t0 = self.t0
    try await db.writer.write { db in
      try TagRecord(id: "W", name: "Work", color: "red", sortKey: 0).insert(db)
      try TagRecord(id: "R", name: "Reading", color: "teal", sortKey: 1).insert(db)
      for (url, tag) in [("https://a.example.com", "W"), ("https://b.example.com", "R")] {
        var item = HistoryItemRecord(id: nil, url: url, title: "Page", overriddenTitle: nil, faviconURL: nil,
                                     visitCountScore: 100, visitCount: 1, lastVisitAt: t0)
        try item.insert(db)
        try HistoryItemTagRecord(itemId: item.id!, tagId: tag).insert(db)
      }
    }
    let session = SessionStore(database: db, library: BrowserLibrary())
    let library = session.library
    let done = await TagShelves.settle(history: history, library: library, session: session) {
      // Reading deleted in the moments after the move.
      if let reading = library.shelves.first(where: { $0.title == "Reading" }) { library.removeShelfItems([reading.id]) }
    }
    XCTAssertTrue(done, "marked: what's still on Shelves was saved")
    XCTAssertNotNil(session.readAppState(AppStateKey.didShelveTags))
    let relaunched = SessionStore(database: db, library: try SessionStore.loadLibrary(from: db))
    await TagShelves.settle(history: history, library: relaunched.library, session: relaunched)
    XCTAssertEqual(relaunched.library.shelves.map(\.title), ["Work"], "the next launch doesn't put Reading back")
  }

  /// An ⌥ copy keeps the title's flag, and a pick onto any copy's place keeps the title and its flag
  /// on the copy it keeps, so visits still put the title back.
  func testAKeptTitleSurvivesAnOptionCopyAndAPickOntoIt() {
    let library = BrowserLibrary()
    let page = URL(string: "https://a.example.com")!
    let work = library.addShelf(title: "Work", at: t0)
    let reading = library.addShelf(title: "Reading", at: t0)
    let later = library.addShelf(title: "Later", at: t0)
    library.addShelfItems([ShelfItem(parentID: work.id, sortKey: 1, kind: .page, title: "My name for it", url: page, addedAt: t0,
                                     keepsTitle: true)])
    let copy = library.alsoPlacePage(url: page, title: "Its own title", in: reading.id, at: t0)
    XCTAssertEqual(copy?.keepsTitle, true, "the ⌥ copy keeps the flag")
    XCTAssertEqual(copy?.title, "My name for it")
    library.movePage(url: page, title: "Its own title", to: reading.id, at: t0)
    XCTAssertEqual(library.shelvedPages(for: page).map(\.keepsTitle), [true])

    // An unflagged copy already in the place picked takes the flag and the title from the one it replaces.
    library.addShelfItems([ShelfItem(parentID: later.id, sortKey: 1, kind: .page, title: "Its own title", url: page, addedAt: t0)])
    library.movePage(url: page, title: "Its own title", to: later.id, at: t0)
    let kept = library.shelvedPages(for: page)
    XCTAssertEqual(kept.compactMap(\.parentID), [later.id])
    XCTAssertEqual(kept.map(\.keepsTitle), [true])
    XCTAssertEqual(kept.map(\.title), ["My name for it"])
  }

  /// An older import of 20,000 bookmarks with folder and profile tags (60,000 links), moved onto Shelves
  /// that are empty, and onto Shelves a re-import already filled with the same tree; at launch it goes in slices, and no
  /// slice holds the main actor long: its CPU time, so a busy Mac doesn't fail it, and the clock, far looser, for a slice
  /// that waits.
  func testTwentyThousandTaggedBookmarks() async {
    let chrome = tag("chrome", "orange", 0)
    let profiles = [tag("Personal", "blue", 1), tag("Work profile", "green", 2)]
    let folders = (0..<200).map { tag("Folder \($0)", "red", Double(3 + $0)) }
    var pages: [TagShelves.Page] = []
    for i in 0..<20_000 {
      pages.append(TagShelves.Page(url: "https://site\(i % 900).example.com/page/\(i)", title: "Page \(i)", lastVisit: t0,
                                   tagIDs: [chrome.id, folders[i % 200].id, profiles[i % 2].id]))
    }
    let source = TagShelves.Source(tags: [chrome] + profiles + folders, pages: pages)

    let empty = BrowserLibrary()
    let start = Date()
    let moved = await empty.shelveTagsInSlices(source, now: t0)
    let onEmpty = Date().timeIntervalSince(start)
    XCTAssertEqual(moved.ids.count - 202, 40_000, "each page on its folder's shelf and its profile's (202 shelves made)")

    let reimported = BrowserLibrary()
    var rows: [ShelfItem] = []
    for f in 0..<200 {
      let shelf = ShelfItem(parentID: nil, sortKey: Double(f), kind: .folder, title: "Folder \(f)", addedAt: t0)
      rows.append(shelf)
      for i in stride(from: f, to: 20_000, by: 200) {
        rows.append(ShelfItem(parentID: shelf.id, sortKey: Double(i), kind: .page, title: "Page \(i)",
                              url: URL(string: "https://site\(i % 900).example.com/page/\(i)"), addedAt: t0))
      }
    }
    reimported.addShelfItems(rows)
    let again = Date()
    let added = await reimported.shelveTagsInSlices(source, now: t0)
    let onFilled = Date().timeIntervalSince(again)
    XCTAssertEqual(added.ids.count - 2, 20_000, "only the profile shelves get pages: the folders' are there")
    func ms(_ t: (cpu: TimeInterval, clock: TimeInterval)) -> String { "\(Int(t.cpu * 1000)) ms CPU (\(Int(t.clock * 1000)) ms)" }
    print("TagShelvesTests 20k: 60,000 links; onto empty Shelves \(Int(onEmpty * 1000)) ms in all, longest slice "
          + "\(ms(moved.longestSlice)); onto a re-import \(Int(onFilled * 1000)) ms, longest slice \(ms(added.longestSlice))")
    // (120 to 225 ms of a slice's CPU on a test Mac: a slip that does many times the work still fails it.)
    XCTAssertLessThan(moved.longestSlice.cpu, 1)
    XCTAssertLessThan(added.longestSlice.cpu, 1)
    // CPU time misses a slice that waits (a save or a lock on the main actor), so the clock backs it. 5 s is about four
    // times the 1.2 s a slice took a test Mac with 8 busy processes per core, so load alone doesn't fail it; a slice
    // that waits seconds, with the window stuck, still does.
    XCTAssertLessThan(moved.longestSlice.clock, 5)
    XCTAssertLessThan(added.longestSlice.clock, 5)
  }

  /// A page on Shelves with a kept title gets it back when it's visited, from its shelf row, so a Clear
  /// history (which takes the history item and its old custom title) doesn't take it. A saved page without one keeps the
  /// page's own title.
  func testAVisitPutsAKeptTitleBackFromTheShelfRow() async throws {
    let library = Fixture.library()
    let ws = Fixture.workspace("Home", in: library)
    library.currentWorkspace = ws
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("tagshelves-"))!),
                                 effects: RecordingEffects())
    let shelf = library.addShelf(title: "Work", at: t0)
    library.addShelfItems([
      ShelfItem(parentID: shelf.id, sortKey: 1, kind: .page, title: "My name for it", url: URL(string: "https://kept.example")!,
                addedAt: t0, keepsTitle: true),
      ShelfItem(parentID: shelf.id, sortKey: 2, kind: .page, title: "Saved title", url: URL(string: "https://plain.example")!, addedAt: t0),
    ])
    let kept = Fixture.tab("https://kept.example", in: ws)
    let plain = Fixture.tab("https://plain.example", in: ws)
    let runtime = TabRuntime(engine: MockBrowserEngine(loadDuration: .zero), library: library, actions: actions,
                             preferences: actions.preferences, history: HistoryStore(database: try AppDatabase.inMemory()))
    _ = try XCTUnwrap(runtime.ensureBrowser(for: kept))
    _ = try XCTUnwrap(runtime.ensureBrowser(for: plain))
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertEqual(kept.overriddenTitle, "My name for it")
    XCTAssertNil(plain.overriddenTitle, "a page saved with its own title isn't renamed")
  }

  /// The pencil on a Shelves row: the name it gives comes back on a visit, as a migrated custom title
  /// does; a row saved with the page's title leaves the page's own title alone.
  func testAPageRenamedOnShelvesGetsItsNameBackOnAVisit() async throws {
    let library = Fixture.library()
    let ws = Fixture.workspace("Home", in: library)
    library.currentWorkspace = ws
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("tagshelves-"))!),
                                 effects: RecordingEffects())
    let shelf = library.addShelf(title: "Work", at: t0)
    let renamedURL = URL(string: "https://renamed.example")!, plainURL = URL(string: "https://plain.example")!
    library.placePage(url: renamedURL, title: "Saved title", in: shelf.id, at: t0)
    library.placePage(url: plainURL, title: "Saved title", in: shelf.id, at: t0)
    library.renameShelfPage(url: renamedURL, to: "My name for it", ownTitle: "Saved title")
    let renamed = Fixture.tab("https://renamed.example", in: ws)
    let plain = Fixture.tab("https://plain.example", in: ws)
    let runtime = TabRuntime(engine: MockBrowserEngine(loadDuration: .zero), library: library, actions: actions,
                             preferences: actions.preferences, history: HistoryStore(database: try AppDatabase.inMemory()))
    _ = try XCTUnwrap(runtime.ensureBrowser(for: renamed))
    _ = try XCTUnwrap(runtime.ensureBrowser(for: plain))
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertEqual(renamed.overriddenTitle, "My name for it")
    XCTAssertNil(plain.overriddenTitle, "a plain saved row follows the page's own title")
    XCTAssertEqual(renamed.pageName, "My name for it", "the visit's name is that page's (Save page keeps it)")
  }

  /// A visit's kept name is that page's only: the tab shows it there, its next page's own title once it
  /// follows a link, and the name again back on the page (back/forward, a one-page app's route, a new visit). A `#section`
  /// keeps it. It's offered once per arrival: a name the person cleared there stays cleared on a reload. (The fake engine
  /// with no load time answers in the call, so nothing waits.)
  func testAVisitsNameLeavesWithThePageAndComesBack() throws {
    let library = Fixture.library()
    let ws = Fixture.workspace("Home", in: library)
    library.currentWorkspace = ws
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("tagshelves-"))!),
                                 effects: RecordingEffects())
    let shelf = library.addShelf(title: "Work", at: t0)
    library.addShelfItems([ShelfItem(parentID: shelf.id, sortKey: 1, kind: .page, title: "My GitHub",
                                     url: URL(string: "https://github.example")!, addedAt: t0, keepsTitle: true)])
    let tab = Fixture.tab("https://github.example", in: ws)
    let runtime = TabRuntime(engine: MockBrowserEngine(loadDuration: .zero), library: library, actions: actions,
                             preferences: actions.preferences, history: HistoryStore(database: try AppDatabase.inMemory()))
    let browser = try XCTUnwrap(runtime.ensureBrowser(for: tab) as? MockBrowserHandle)
    XCTAssertEqual(tab.titleForTabRow, "My GitHub", "a tab's first load on the page")

    runtime.navigate(tab, to: URL(string: "https://github.example/#readme")!)
    XCTAssertEqual(tab.titleForTabRow, "My GitHub", "moving within the page keeps it")

    runtime.navigate(tab, to: URL(string: "https://other.example/article")!)
    XCTAssertNil(tab.overriddenTitle)
    XCTAssertEqual(tab.titleForTabRow, "Other – article", "the page's own title")

    runtime.goBack(tab)
    XCTAssertEqual(tab.url?.absoluteString, "https://github.example/#readme")
    XCTAssertEqual(tab.titleForTabRow, "My GitHub", "back on the page, its name again")
    runtime.goForward(tab)
    XCTAssertEqual(tab.titleForTabRow, "Other – article")
    runtime.navigate(tab, to: URL(string: "https://github.example")!)
    XCTAssertEqual(tab.titleForTabRow, "My GitHub", "and on a new visit")

    // A one-page app's route (pushState): the address alone changes, no load.
    browser.simulateAddressChange(to: URL(string: "https://github.example/settings")!)
    XCTAssertNil(tab.overriddenTitle, "another page of the app")
    browser.simulateAddressChange(to: URL(string: "https://github.example")!)
    XCTAssertEqual(tab.titleForTabRow, "My GitHub", "routed back to the page")

    // Off the page to one that never loads, and back: the name again, though the history never moved.
    runtime.navigate(tab, to: URL(string: "https://pending.test/slow")!)
    XCTAssertNil(tab.overriddenTitle)
    runtime.goBack(tab)
    XCTAssertEqual(tab.titleForTabRow, "My GitHub")

    // Its rename field opened and left by a click, the name as it was: no rename, it's still the visit's.
    actions.endRename(tab, typed: "My GitHub")
    XCTAssertTrue(tab.overriddenTitleFromVisit)
    runtime.navigate(tab, to: URL(string: "https://other.example/article")!)
    XCTAssertEqual(tab.titleForTabRow, "Other – article", "it goes with the page")
    runtime.goBack(tab)
    XCTAssertEqual(tab.titleForTabRow, "My GitHub")

    // Cleared in the sidebar, it stays cleared on a reload; a name the person gave stays too.
    actions.renameTab(tab, as: "")
    browser.reload(ignoringCache: false)
    XCTAssertNil(tab.overriddenTitle)
    actions.renameTab(tab, as: "Work")
    browser.reload(ignoringCache: false)
    XCTAssertEqual(tab.titleForTabRow, "Work")

    // Renamed in the sidebar, even to the visit's name, it's the person's: it stays.
    actions.renameTab(tab, as: "My GitHub")
    runtime.navigate(tab, to: URL(string: "https://other.example/article")!)
    XCTAssertEqual(tab.titleForTabRow, "My GitHub")
    // Through later visits to the kept page too, whether it's the name kept there or another.
    for name in ["My GitHub", "Work"] {
      actions.renameTab(tab, as: name)
      runtime.navigate(tab, to: URL(string: "https://github.example")!)
      XCTAssertEqual(tab.titleForTabRow, name, "on the kept page")
      XCTAssertFalse(tab.overriddenTitleFromVisit)
      runtime.navigate(tab, to: URL(string: "https://other.example/article")!)
      XCTAssertEqual(tab.titleForTabRow, name, "and off it again")
    }

    // The kept page's own name with no page recorded for it (one a visit left before pages were recorded, or a synced
    // one) is still taken for a visit's.
    tab.overriddenTitle = "My GitHub"
    tab.overriddenTitleAddress = nil
    runtime.navigate(tab, to: URL(string: "https://github.example")!)
    XCTAssertTrue(tab.overriddenTitleFromVisit)
    runtime.navigate(tab, to: URL(string: "https://other.example/article")!)
    XCTAssertEqual(tab.titleForTabRow, "Other – article")
  }

  /// A name the person gave the tab stays as it browses (as before), its kept page's visit name aside.
  func testANameThePersonGaveStaysAsTheTabBrowses() throws {
    let library = Fixture.library()
    let ws = Fixture.workspace("Home", in: library)
    library.currentWorkspace = ws
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("tagshelves-"))!),
                                 effects: RecordingEffects())
    let tab = Fixture.tab("https://a.example/one", in: ws)
    let runtime = TabRuntime(engine: MockBrowserEngine(loadDuration: .zero), library: library, actions: actions,
                             preferences: actions.preferences, history: HistoryStore(database: try AppDatabase.inMemory()))
    _ = try XCTUnwrap(runtime.ensureBrowser(for: tab))
    actions.renameTab(tab, as: "Research")
    runtime.navigate(tab, to: URL(string: "https://b.example/two")!)
    XCTAssertEqual(tab.titleForTabRow, "Research")
    XCTAssertFalse(tab.overriddenTitleFromVisit)
    // A synced name (or a set-up or imported one) is no visit's either.
    tab.overriddenTitle = "From the other Mac"
    tab.url = URL(string: "https://c.example")
    XCTAssertEqual(tab.titleForTabRow, "From the other Mac")
  }

  func testReadsTheTagsAndTaggedPagesFromHistory() throws {
    let db = try AppDatabase.inMemory()
    let workID = UUID().uuidString, readID = UUID().uuidString
    try db.writer.write { db in
      try TagRecord(id: workID, name: "Work", color: "red", sortKey: 1).insert(db)
      try TagRecord(id: readID, name: "Reading", color: "teal", sortKey: 0).insert(db)
      var tagged = HistoryItemRecord(id: nil, url: "https://a.example.com", title: "Page title", overriddenTitle: "Mine", faviconURL: nil,
                                     visitCountScore: 100, visitCount: 1, lastVisitAt: t0)
      try tagged.insert(db)
      var plain = HistoryItemRecord(id: nil, url: "https://b.example.com", title: "B", overriddenTitle: nil, faviconURL: nil,
                                    visitCountScore: 100, visitCount: 1, lastVisitAt: t0)
      try plain.insert(db)
      try HistoryItemTagRecord(itemId: tagged.id!, tagId: workID).insert(db)
      try HistoryItemTagRecord(itemId: tagged.id!, tagId: readID).insert(db)
    }
    let source = try db.writer.read { db in try TagShelves.read(in: db) }
    XCTAssertEqual(source.tags.map(\.name), ["Reading", "Work"])
    XCTAssertEqual(source.pages.count, 1, "untagged history isn't read")
    XCTAssertEqual(source.pages.first?.title, "Mine", "the custom title first")
    XCTAssertEqual(source.pages.first?.keepsTitle, true)
    XCTAssertEqual(source.pages.first?.lastVisit, t0)
    XCTAssertEqual(Set(source.pages.first?.tagIDs ?? []), [workID, readID])

    let empty = try db.writer.write { db -> TagShelves.Source in
      try TagRecord.deleteAll(db)
      return try TagShelves.read(in: db)
    }
    XCTAssertTrue(empty.isEmpty)
  }
}
