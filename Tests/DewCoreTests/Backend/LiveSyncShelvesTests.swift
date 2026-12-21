import GRDB
import XCTest
@testable import DewCore

/// Shelves sync between Macs: the `bookmark` collection, its first meeting with the account's, and its merge cases.
@MainActor
final class LiveSyncShelvesTests: XCTestCase {
  private var server: FakeLiveServer!

  override func setUp() async throws {
    server = FakeLiveServer()
  }

  private let day: TimeInterval = 86_400

  /// What import makes of a Chrome-like tree (`ShelfImportPlan`), with the browser's ids: a Bar shelf (no id), a Work
  /// shelf (Docs folder inside) and Reading.
  @discardableResult
  private func importChrome(into library: BrowserLibrary, now: Date, extra: [ImportedBookmarkNode] = []) -> ShelfImportPlan {
    var plan = ShelfImportPlan(library: library, source: "chrome", now: now)
    plan.shelf(named: "Bar", icon: "⭐️", children: [.bookmark(title: "Swift", url: "https://swift.org", added: now - 30 * day, id: "g-swift")])
    plan.shelf(named: "Work", icon: nil, children: [
      .bookmark(title: "Tracker", url: "https://tracker.example/board", added: now - 20 * day, id: "g-tracker"),
      .folder(title: "Docs", children: [
        .bookmark(title: "API", url: "https://docs.example/api", added: now - 10 * day, id: "g-api"),
        .bookmark(title: "Guide", url: "https://docs.example/guide", added: now - 9 * day, id: "g-guide"),
      ], id: "g-docs"),
    ] + extra, sourceID: "g-work")
    plan.shelf(named: "Reading", icon: nil, children: [.bookmark(title: "Essay", url: "https://essay.example", added: now - 5 * day, id: "g-essay")],
               sourceID: "g-reading")
    library.addShelfItems(plan.items)
    return plan
  }

  private func titles(_ library: BrowserLibrary, in parent: String?) -> [String] { library.shelfChildren(of: parent).map(\.title) }

  private func page(_ library: BrowserLibrary, _ title: String) -> ShelfItem? { library.shelfItems.values.first { $0.isPage && $0.title == title } }

  private func shelf(_ library: BrowserLibrary, _ title: String) -> ShelfItem? { library.shelfChildren(of: nil).first { $0.title == title } }

  private func date(_ mac: LiveMac) -> Date { Date(timeIntervalSince1970: mac.clock) }

  // MARK: Records

  func testANewMacGetsTheShelvesWithTheirTreeOrderAndDates() async throws {
    let a = await LiveMac("mac-a", server: server)
    importChrome(into: a.library, now: date(a))
    a.library.saveToUnsorted(url: URL(string: "https://kept.example/old")!, title: "Old", at: date(a) - 40 * day)
    a.library.saveToUnsorted(url: URL(string: "https://kept.example/new")!, title: "New", at: date(a))
    a.library.setShelfIcon(try XCTUnwrap(shelf(a.library, "Work")).id, to: "💼")
    try await a.start()
    try await a.round()
    XCTAssertEqual(server.rows(LiveSyncRecords.bookmark).count, a.library.shelfItems.count, "every row went up")

    let b = await LiveMac("mac-b", server: server)
    try await b.start()
    XCTAssertEqual(b.library.shelfItems, a.library.shelfItems, "the same rows: tree, order, titles, icons, dates, source and ids")
    XCTAssertEqual(titles(b.library, in: nil), titles(a.library, in: nil))
    XCTAssertEqual(b.library.shelves.map(\.title), ["Bar", "Work", "Reading"])
    XCTAssertEqual(b.library.unsortedPages.map(\.title), ["New", "Old"], "Unsorted newest first")
    XCTAssertEqual(ShelfAging(addedAt: try XCTUnwrap(page(b.library, "Old")).addedAt, now: date(b)), .faded, "an old one stays faded")
    try await b.round()
    XCTAssertTrue(server.rows(LiveSyncRecords.bookmark).allSatisfy { $0.device == "mac-a" }, "nothing of B's went back up")
  }

  func testMovesRenamesAndSavesFollowBothWays() async throws {
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server)
    importChrome(into: a.library, now: date(a))
    try await a.start()
    try await a.round()
    try await b.start()
    try await b.round()

    // A moves a page to Reading and renames Work; B saves a page and puts it in Docs.
    let reading = try XCTUnwrap(shelf(a.library, "Reading"))
    a.library.placePage(url: URL(string: "https://tracker.example/board")!, title: "Tracker", in: reading.id, at: date(a))
    a.library.renameShelfItem(try XCTUnwrap(shelf(a.library, "Work")).id, to: "Job")
    let docs = try XCTUnwrap(b.library.shelfItems.values.first { $0.title == "Docs" })
    b.library.placePage(url: URL(string: "https://docs.example/faq")!, title: "FAQ", in: docs.id, at: date(b))
    try await a.round()
    try await b.round()
    try await a.round()

    for mac in [a, b] {
      let library = mac.library
      XCTAssertEqual(titles(library, in: try XCTUnwrap(shelf(library, "Reading")).id), ["Essay", "Tracker"], "the move, at the end")
      XCTAssertNotNil(shelf(library, "Job"))
      XCTAssertEqual(titles(library, in: docs.id), ["API", "Guide", "FAQ"])
    }
    XCTAssertEqual(a.library.shelfItems, b.library.shelfItems)
  }

  /// Deleting a shelf of thousands sends a delete per row (11 pushes for 5,001), and its Undo brings them back.
  func testDeletingAShelfOfThousandsAndItsUndo() async throws {
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server)
    let big = a.library.addShelf(title: "Big", at: date(a))
    a.library.addShelfItems((0..<5000).map {
      ShelfItem(parentID: big.id, sortKey: Double($0), kind: .page, title: "Page \($0)", url: URL(string: "https://big.example/\($0)")!, addedAt: date(a))
    })
    try await a.start()
    try await a.round()
    try await b.start()
    XCTAssertEqual(b.library.shelfPageCount(big.id), 5000)

    let pushes = server.pushes
    var clock = ContinuousClock.now
    let removed = a.library.removeShelfItems([big.id])
    try await a.round()
    let deleteTime = ContinuousClock.now - clock
    XCTAssertEqual(server.pushes - pushes, 11, "5,001 deletes, 500 a push")
    clock = ContinuousClock.now
    try await b.round()
    let applyTime = ContinuousClock.now - clock
    XCTAssertNil(b.library.shelfItem(big.id))
    XCTAssertEqual(b.library.shelfItems.count, a.library.shelfItems.count)

    a.library.restoreRemovedShelfItems(removed)
    clock = ContinuousClock.now
    try await a.round()
    try await b.round()
    let undoTime = ContinuousClock.now - clock
    XCTAssertEqual(b.library.shelfPageCount(big.id), 5000, "Undo brings them back on the other Mac")
    XCTAssertEqual(b.library.shelfItems, a.library.shelfItems)
    print("Shelves sync 5k: delete pushed \(deleteTime), applied on B \(applyTime), Undo there and back \(undoTime)")
  }

  /// Undo before the push sends nothing: the rows are as the server has them.
  func testADeleteUndoneBeforeThePushSendsNothing() async throws {
    let a = await LiveMac("mac-a", server: server)
    importChrome(into: a.library, now: date(a))
    try await a.start()
    try await a.round()
    let pushes = server.pushes
    let removed = a.library.removeShelfItems([try XCTUnwrap(shelf(a.library, "Work")).id])
    a.library.session(flush: a)
    a.library.restoreRemovedShelfItems(removed)
    try await a.round()
    XCTAssertEqual(server.pushes, pushes, "nothing to send")
    XCTAssertTrue(server.rows(LiveSyncRecords.bookmark).allSatisfy { $0.deletedAt == nil })
  }

  /// A page saved into a shelf another Mac deleted meanwhile is kept, in Unsorted, on both.
  func testAPageSavedIntoAShelfDeletedOnTheOtherMacLandsInUnsorted() async throws {
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server)
    importChrome(into: a.library, now: date(a))
    try await a.start()
    try await a.round()
    try await b.start()
    try await b.round()
    let reading = try XCTUnwrap(shelf(a.library, "Reading"))
    a.library.removeShelfItems([reading.id])
    b.library.placePage(url: URL(string: "https://late.example")!, title: "Late", in: reading.id, at: date(b))
    try await a.round()
    try await b.round()
    try await a.round()
    try await b.round()
    for mac in [a, b] {
      XCTAssertNil(mac.library.shelfItem(reading.id))
      XCTAssertEqual(page(mac.library, "Late")?.parentID, ShelfItem.unsortedID)
      XCTAssertNil(page(mac.library, "Essay"))
    }
    XCTAssertEqual(server.row(LiveSyncRecords.bookmark, try XCTUnwrap(page(a.library, "Late")).id)?.fields["parent"] as? String, ShelfItem.unsortedID)
  }

  private func injectRow(_ id: String, parent: String?, kind: String, title: String, at t: Double, clock: Double) {
    server.inject(LiveSyncRecords.bookmark, id, device: "mac-old", create: true,
                  fields: ["parent": parent ?? NSNull(), "order": 0, "kind": kind, "title": title,
                           "url": kind == "page" ? "https://\(id.lowercased()).example" : NSNull(), "icon": NSNull(), "added": clock,
                           "source": NSNull(), "sourceId": NSNull()], at: t)
  }

  /// A page whose folder is on neither this Mac nor the server once a pull reached the end (refused there, or its delete
  /// pruned) moves to Unsorted, instead of waiting for good.
  func testAPageWhoseFolderIsNowhereMovesToUnsorted() async throws {
    let a = await LiveMac("mac-a", server: server)
    try await a.start()
    injectRow("P1", parent: "F1", kind: "page", title: "Orphan", at: a.clock * 1000, clock: a.clock)
    try await a.round()
    try await a.round()
    XCTAssertEqual(a.library.shelfItem("P1")?.parentID, ShelfItem.unsortedID)
    XCTAssertEqual(server.row(LiveSyncRecords.bookmark, "P1")?.fields["parent"] as? String, ShelfItem.unsortedID, "the move went up")
  }

  /// While a pull is cut off half-way, a page whose folder may still come waits, and lands in it once it does.
  func testAPageWaitsForItsFolderWhileAPullIsCutOff() async throws {
    server.pullPageLimit = 20
    let a = await LiveMac("mac-a", server: server)
    try await a.start()
    let t = a.clock * 1000
    injectRow("P1", parent: "F1", kind: "page", title: "Waiting", at: t, clock: a.clock)
    for i in 0..<25 { server.inject(LiveSyncRecords.site, "filler\(i).example", device: "mac-old", create: true, fields: ["zoom": NSNull()], at: t) }
    injectRow("F1", parent: nil, kind: "folder", title: "Later", at: t, clock: a.clock)
    server.pullsBeforeFailing = 1
    try await a.round()
    XCTAssertNil(a.library.shelfItem("P1"), "it waits for its folder")
    server.pullsBeforeFailing = nil
    try await a.round()
    XCTAssertEqual(a.library.shelfItem("P1")?.parentID, "F1")
    XCTAssertEqual(server.row(LiveSyncRecords.bookmark, "P1")?.device, "mac-old", "nothing sent back")
  }

  // MARK: The first meeting

  /// Both Macs imported the same Chrome bookmarks and saved the same page before Shelves synced: one of each, and B's
  /// own extras go up. A renamed its Work shelf meanwhile: B's Work meets it by its browser id.
  func testTwoMacsThatImportedTheSameBookmarksEndWithOneOfEach() async throws {
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server)
    importChrome(into: a.library, now: date(a))
    a.library.renameShelfItem(try XCTUnwrap(shelf(a.library, "Work")).id, to: "Job")
    a.library.saveToUnsorted(url: URL(string: "https://kept.example")!, title: "Kept", at: date(a))
    importChrome(into: b.library, now: date(b) - 3600, extra: [.bookmark(title: "Only B", url: "https://only-b.example", added: date(b), id: "g-only-b")])
    b.library.saveToUnsorted(url: URL(string: "https://kept.example/")!, title: "Kept", at: date(b))
    b.library.saveToUnsorted(url: URL(string: "https://mine.example")!, title: "Mine", at: date(b))
    let side = b.library.addShelf(title: "Side", at: date(b))
    b.library.placePage(url: URL(string: "https://side.example")!, title: "Side page", in: side.id, at: date(b))
    let backups = FileManager.default.temporaryDirectory.appendingPathComponent("LiveSyncShelvesTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: backups) }
    b.configureLive = { $0.backupDirectory = backups }
    try await a.start()
    try await a.round()
    try await b.start()
    try await b.round()
    try await a.round()
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backups.path).filter { $0.hasPrefix("before-account-session-") }.count, 1,
                   "B's database backed up before its rows gave way")

    for mac in [a, b] {
      let library = mac.library
      XCTAssertEqual(library.shelves.map(\.title), ["Bar", "Job", "Reading", "Side"], mac.deviceID)
      let job = try XCTUnwrap(shelf(library, "Job"))
      XCTAssertEqual(titles(library, in: job.id), ["Tracker", "Docs", "Only B"], "B's own page after A's")
      let docs = try XCTUnwrap(library.shelfChildren(of: job.id).first { $0.title == "Docs" })
      XCTAssertEqual(titles(library, in: docs.id), ["API", "Guide"])
      XCTAssertEqual(Set(library.unsortedPages.map(\.title)), ["Kept", "Mine"])
      XCTAssertEqual(library.shelfItems.values.filter(\.isPage).count, 9)
    }
    XCTAssertEqual(a.library.shelfItems, b.library.shelfItems)
    let bRows = server.rows(LiveSyncRecords.bookmark).filter { $0.device == "mac-b" }
    XCTAssertEqual(Set(bRows.compactMap { $0.fields["title"] as? String }), ["Only B", "Mine", "Side", "Side page"], "only B's own went up")
    XCTAssertTrue(server.rows(LiveSyncRecords.bookmark).allSatisfy { $0.deletedAt == nil }, "nothing deleted")
  }

  /// A title the person gave a page (`keepsTitle`, from tags moved to Shelves) goes to the other Mac with it.
  func testAKeptTitleGoesToTheOtherMac() async throws {
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server)
    importChrome(into: a.library, now: date(a))
    let reading = try XCTUnwrap(shelf(a.library, "Reading"))
    a.library.addShelfItems([ShelfItem(id: "kept", parentID: reading.id, sortKey: 5, kind: .page, title: "My name for it",
                                       url: URL(string: "https://named.example"), addedAt: date(a), keepsTitle: true)])
    try await a.start()
    try await a.round()
    XCTAssertEqual(server.rows(LiveSyncRecords.bookmark).first { $0.id == "kept" }?.fields["keepsTitle"] as? Bool, true)
    try await b.start()
    XCTAssertEqual(b.library.shelfItem("kept")?.keepsTitle, true)
    XCTAssertEqual(b.library.shelfItem("kept")?.title, "My name for it")
    XCTAssertEqual(page(b.library, "Essay")?.keepsTitle, false)
    XCTAssertEqual(b.library.shelfItems, a.library.shelfItems)
  }

  /// A page renamed on Shelves (`renameShelfPage`: every copy, marked `keepsTitle`) reaches the other Mac with its mark, and
  /// the page's own title given back unmarks it there too.
  func testAPageRenamedOnShelvesReachesTheOtherMac() async throws {
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server)
    importChrome(into: a.library, now: date(a))
    let swift = URL(string: "https://swift.org")!
    let reading = try XCTUnwrap(shelf(a.library, "Reading"))
    a.library.addShelfItems([ShelfItem(id: "swift-copy", parentID: reading.id, sortKey: 5, kind: .page, title: "Swift", url: swift, addedAt: date(a))])
    try await a.start()
    try await a.round()
    try await b.start()
    try await b.round()

    a.library.renameShelfPage(url: swift, to: "The Swift site", ownTitle: "Swift")
    try await a.round()
    try await b.round()
    XCTAssertEqual(b.library.shelvedPages(for: swift).map(\.title), ["The Swift site", "The Swift site"], "both copies")
    XCTAssertTrue(b.library.shelvedPages(for: swift).allSatisfy(\.keepsTitle))

    a.library.renameShelfPage(url: swift, to: "", ownTitle: "Swift")
    try await a.round()
    try await b.round()
    XCTAssertEqual(b.library.shelvedPages(for: swift).map(\.title), ["Swift", "Swift"])
    XCTAssertFalse(b.library.shelvedPages(for: swift).contains(where: \.keepsTitle))
    XCTAssertEqual(b.library.shelfItems, a.library.shelfItems)
  }

  /// The first meeting: a page of B's that gives way (by browser id or by address) keeps the title the person gave it on
  /// the account's copy, unless that copy has a kept title of its own.
  func testAPageThatGivesWayKeepsItsTitleOnTheAccountsCopy() async throws {
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server)
    importChrome(into: a.library, now: date(a))
    a.library.saveToUnsorted(url: URL(string: "https://kept.example")!, title: "Kept", at: date(a))
    func keep(_ library: BrowserLibrary, _ title: String, as name: String) throws {
      var item = try XCTUnwrap(page(library, title))
      item.title = name
      item.keepsTitle = true
      library.storeShelfItems(removing: [], setting: [item])
    }
    // A renamed its Guide on Shelves (the pencil, `renameShelfPage`), which keeps the name as the moved titles are kept.
    a.library.renameShelfPage(url: URL(string: "https://docs.example/guide")!, to: "A's guide", ownTitle: "Guide")
    importChrome(into: b.library, now: date(b) - 3600)
    b.library.saveToUnsorted(url: URL(string: "https://kept.example/")!, title: "Kept", at: date(b))
    try keep(b.library, "Essay", as: "My essay")
    try keep(b.library, "Kept", as: "My kept")
    try keep(b.library, "Guide", as: "B's guide")
    try await a.start()
    try await a.round()
    try await b.start()
    try await b.round()
    try await a.round()

    for mac in [a, b] {
      let library = mac.library
      XCTAssertEqual(page(library, "My essay")?.keepsTitle, true, "by browser id: \(mac.deviceID)")
      XCTAssertEqual(library.unsortedPages.map(\.title), ["My kept"], "by address in the folder")
      XCTAssertEqual(library.unsortedPages.first?.keepsTitle, true)
      XCTAssertNotNil(page(library, "A's guide"), "the account's own kept title stays")
      XCTAssertNil(page(library, "B's guide"))
      XCTAssertEqual(library.shelfItems.values.filter(\.isPage).count, 6)
    }
    XCTAssertEqual(a.library.shelfItems, b.library.shelfItems)
  }

  /// The same 1,200-page import on two Macs, A's first upload cut off after 500 rows (lid closed, network lost; or a
  /// first upload of 20,000, which takes two syncs): B waits for A's upload to finish before meeting, instead of meeting
  /// the part that came and sending twins of the rest.
  private func importTree(_ mac: LiveMac, shelves: Int = 3, pages: Int = 400) {
    let now = date(mac)
    var plan = ShelfImportPlan(library: mac.library, source: "chrome", now: now)
    for s in 0..<shelves {
      plan.shelf(named: "Shelf \(s)", icon: nil, children: (0..<pages).map { p in
        .bookmark(title: "Page \(s)-\(p)", url: "https://site\(s).example/\(p)", added: now, id: "g-\(s)-\(p)")
      }, sourceID: "g-\(s)")
    }
    mac.library.addShelfItems(plan.items)
  }

  private func pages(_ mac: LiveMac) -> Int { mac.library.shelfItems.values.filter(\.isPage).count }
  private var serverPages: Int { server.rows(LiveSyncRecords.bookmark).filter { $0.deletedAt == nil && $0.fields["kind"] as? String == "page" }.count }

  /// A's upload stops after its first `count` bookmark rows, until `cutOff` is false.
  private func cutOffAfter(_ count: Int) -> () -> Void {
    let srv = server!
    srv.beforePush = { if srv.rows(LiveSyncRecords.bookmark).count >= count { throw URLError(.networkConnectionLost) } }
    return { srv.beforePush = nil }
  }

  private func useSmallBatches(_ macs: LiveMac..., limit: Int = 25) {
    server.maxChangesPerPush = limit
    for mac in macs { mac.live.maxChangesPerPush = limit }
  }

  func testAMeetingWaitsForAnotherMacsUploadToFinish() async throws {
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server)
    useSmallBatches(a, b)
    importTree(a, shelves: 2, pages: 30)
    importTree(b, shelves: 2, pages: 30)
    let resume = cutOffAfter(25)
    try await a.start()
    try await a.round()
    try await a.round()
    resume()
    try await b.start()
    try await b.round()
    XCTAssertFalse(b.live.state.shelvesJoined, "B waits")
    XCTAssertTrue(b.live.waitsForShelves)
    XCTAssertEqual(pages(b), 60, "nothing of A's half-arrived Shelves shows beside B's own")
    XCTAssertFalse(server.rows(LiveSyncRecords.bookmark).contains { $0.device == "mac-b" }, "nothing of B's went up")

    try await a.round()
    try await a.round()
    XCTAssertNotNil(server.row(LiveSyncRecords.shelvesMet, "mac-a"), "A's upload is done")
    try await b.round()
    try await b.round()
    try await a.round()
    XCTAssertTrue(b.live.state.shelvesJoined)
    XCTAssertEqual(pages(a), 60)
    XCTAssertEqual(pages(b), 60)
    XCTAssertEqual(serverPages, 60)
    XCTAssertNotNil(server.row(LiveSyncRecords.shelvesMet, "mac-b"))
  }

  /// A Mac that quit half-way through its upload and doesn't come back keeps B waiting 10 minutes at most; "Sync now"
  /// ends the wait at once. B then meets what came (the rest of A's rows, if A ever sends them, may come twice: the
  /// accepted limit).
  func testAMeetingWaitsTenMinutesAtMostOrUntilSyncNow() async throws {
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server)
    let c = await LiveMac("mac-c", server: server)
    useSmallBatches(a, b, c)
    importTree(a, shelves: 2, pages: 30)
    importTree(b, shelves: 2, pages: 30)
    importTree(c, shelves: 2, pages: 30)
    _ = cutOffAfter(25)
    try await a.start()
    try await a.round()
    server.beforePush = nil
    try await b.start()
    XCTAssertFalse(b.live.state.shelvesJoined)
    try await b.round(after: 300)
    XCTAssertFalse(b.live.state.shelvesJoined, "still waiting after 5 minutes")
    try await b.round(after: 301)
    XCTAssertTrue(b.live.state.shelvesJoined, "met after 10")
    XCTAssertEqual(pages(b), 60, "B's own rows filled what hadn't come")

    try await c.start()
    XCTAssertFalse(c.live.state.shelvesJoined, "C waits for A (B is done)")
    c.live.askWhileWaiting()
    try await c.round()
    XCTAssertTrue(c.live.state.shelvesJoined, "Sync now meets at once")
    XCTAssertEqual(pages(c), 60)
  }

  /// A backup that fails changes nothing: the account's rows aren't applied beside this Mac's (which would show B double
  /// its pages, unmet), and the meeting happens once a backup can be made.
  func testAFailedBackupBeforeTheMeetingChangesNothing() async throws {
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server)
    useSmallBatches(a, b)
    importTree(a, shelves: 2, pages: 30)
    importTree(b, shelves: 2, pages: 30)
    try await a.start()
    try await a.round()
    try await a.round()
    // A folder under a file can't be made.
    let blocker = FileManager.default.temporaryDirectory.appendingPathComponent("LiveSyncShelvesTests-\(UUID().uuidString)")
    try Data().write(to: blocker)
    defer { try? FileManager.default.removeItem(at: blocker) }
    b.configureLive = { $0.backupDirectory = blocker.appendingPathComponent("Backups", isDirectory: true) }
    try await b.start()
    try await b.round()
    XCTAssertFalse(b.live.state.shelvesJoined, "not met without its backup")
    XCTAssertEqual(pages(b), 60, "and nothing of the account's applied beside B's own")
    XCTAssertFalse(server.rows(LiveSyncRecords.bookmark).contains { $0.device == "mac-b" })

    let backups = FileManager.default.temporaryDirectory.appendingPathComponent("LiveSyncShelvesTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: backups) }
    b.live.backupDirectory = backups
    try await b.round(after: 60)
    XCTAssertFalse(b.live.state.shelvesJoined, "a failed backup is tried again an hour later, not with every sync")
    try await b.round(after: 3600)
    try await b.round()
    XCTAssertTrue(b.live.state.shelvesJoined)
    XCTAssertEqual(pages(b), 60)
    XCTAssertEqual(serverPages, 60)
  }

  /// A Mac with no Shelves of its own has nothing to meet twice: it doesn't wait for another Mac's upload, and takes what's
  /// there (the rest comes as it's sent).
  func testAMacWithNoShelvesOfItsOwnDoesNotWait() async throws {
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server)
    useSmallBatches(a, b)
    importTree(a, shelves: 2, pages: 30)
    let resume = cutOffAfter(25)
    try await a.start()
    try await a.round()
    resume()
    try await b.start()
    XCTAssertTrue(b.live.state.shelvesJoined, "met at once")
    XCTAssertFalse(b.live.waitsForShelves)
    XCTAssertGreaterThan(pages(b), 0, "A's rows so far show")
    try await a.round()
    try await a.round()
    try await b.round()
    XCTAssertEqual(pages(b), 60)
    XCTAssertEqual(serverPages, 60)
  }

  /// Live sync turned off during the wait, and on again after more than its 10 minutes, waits again in full for an upload
  /// still cut off; "Sync now" pressed before doesn't carry over.
  func testTheWaitStartsOverWhenLiveSyncStops() async throws {
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server)
    useSmallBatches(a, b)
    importTree(a, shelves: 2, pages: 30)
    importTree(b, shelves: 2, pages: 30)
    // A's upload is cut off, and A doesn't sync again: B's own pushes (its switches' record) still go.
    let resume = cutOffAfter(25)
    try await a.start()
    try await a.round()
    resume()
    try await b.start()
    XCTAssertTrue(b.live.waitsForShelves)
    b.live.askWhileWaiting()
    b.sync.setAutoSync([], showNotification: false)
    b.clock += 660
    b.sync.setAutoSync([.session, .cookies], showNotification: false)
    try await b.settle()
    try await b.round()
    XCTAssertFalse(b.live.state.shelvesJoined, "it waits again, from now")
    XCTAssertTrue(b.live.waitsForShelves)
    XCTAssertEqual(pages(b), 60)
  }

  /// After "Reset account", Shelves meet again, and a Mac waits for the resetting Mac's new upload to finish.
  func testAfterResetAccountShelvesMeetAgainWithoutTwins() async throws {
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server)
    useSmallBatches(a, b)
    importTree(a, shelves: 2, pages: 30)
    try await a.start()
    try await a.round()
    try await b.start()
    try await b.round()
    XCTAssertEqual(pages(b), 60)

    // A resets the account; its upload of the new account is cut off half-way.
    a.live.resettingAccount()
    server.reset()
    let resume = cutOffAfter(25)
    try await a.round()
    try await a.round()
    resume()
    try await b.round()
    try await b.round()
    XCTAssertFalse(b.live.state.shelvesJoined, "B waits for A's new upload")
    try await a.round()
    try await a.round()
    try await b.round()
    try await b.round()
    try await a.round()
    XCTAssertTrue(b.live.state.shelvesJoined)
    XCTAssertEqual(pages(a), 60)
    XCTAssertEqual(pages(b), 60)
    XCTAssertEqual(serverPages, 60)
  }

  /// A sync that hits its per-sync push cap with more to send schedules the next push at once, so what's behind (the
  /// workspaces' changes) doesn't wait for the next poll.
  func testASyncAtItsPushCapGoesOnRightAway() async throws {
    let a = await LiveMac("mac-a", server: server)
    a.configureLive = {
      $0.urgentDelay = .milliseconds(5)
      $0.maxPushesPerSync = 2
      $0.maxChangesPerPush = 5
    }
    let big = a.library.addShelf(title: "Big", at: date(a))
    a.library.addShelfItems((0..<11).map {
      ShelfItem(parentID: big.id, sortKey: Double($0), kind: .page, title: "P\($0)", url: URL(string: "https://big.example/\($0)")!, addedAt: date(a))
    })
    try await a.start()
    for _ in 0..<400 where a.live.state.hasPending || a.live.isSyncing {
      if a.live.isSyncing { await a.live.waitUntilSettled() } else { try await Task.sleep(for: .milliseconds(5)) }
    }
    XCTAssertGreaterThanOrEqual(server.pushes, 3, "exceeded the 2-push cap and continued automatically")
    XCTAssertEqual(server.rows(LiveSyncRecords.bookmark).filter { $0.deletedAt == nil }.count, 12)
    // Deleting it: 12 deletes across 3 pushes; the sync that sends 2 of them schedules the rest.
    let pushesBeforeDelete = server.pushes
    a.library.removeShelfItems([big.id])
    a.session.flush()
    for _ in 0..<400 where a.live.state.hasPending || a.live.isSyncing {
      if a.live.isSyncing { await a.live.waitUntilSettled() } else { try await Task.sleep(for: .milliseconds(5)) }
    }
    XCTAssertFalse(a.live.state.hasPending, "everything went without another round")
    XCTAssertGreaterThanOrEqual(server.pushes - pushesBeforeDelete, 3)
    XCTAssertEqual(server.rows(LiveSyncRecords.bookmark).filter { $0.deletedAt != nil }.count, 12)
  }

  /// After Shelves synced, importing again on the other Mac adds nothing twice: the browser ids came with the rows, so a
  /// page A moved stays where it is.
  func testReimportOnTheOtherMacAddsNothingTwice() async throws {
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server)
    importChrome(into: a.library, now: date(a))
    let reading = try XCTUnwrap(shelf(a.library, "Reading"))
    a.library.placePage(url: URL(string: "https://docs.example/api")!, title: "API", in: reading.id, at: date(a))
    try await a.start()
    try await a.round()
    try await b.start()
    let count = b.library.shelfItems.count
    let plan = importChrome(into: b.library, now: date(b))
    XCTAssertEqual(plan.pages, 0)
    XCTAssertEqual(plan.shelves, 0)
    XCTAssertEqual(b.library.shelfItems.count, count)
  }

  /// A Mac on a build from before Shelves synced took the rows in and left them. Updated (`v16-bookmark-sync`), it
  /// applies them, rather than taking them for rows deleted here and deleting them everywhere.
  func testAMacThatUpdatesTakesTheRowsItsOlderBuildTookIn() async throws {
    let a = await LiveMac("mac-a", server: server)
    let b = await LiveMac("mac-b", server: server)
    importChrome(into: a.library, now: date(a))
    try await a.start()
    try await a.round()
    try await b.start()
    try await b.round()
    // What the older build kept: the rows, taken as applied; no Shelves; no meeting.
    try await b.database.writer.write { db in
      try db.execute(sql: "DELETE FROM bookmark")
      try db.execute(sql: "UPDATE liveRecord SET unapplied = 0, shown = NULL, pending = NULL WHERE \(AppDatabase.bookmarkRecordKeys)")
      try db.execute(sql: "DELETE FROM liveMeta WHERE key = ?", arguments: [LiveMetaRecord.shelvesJoined])
      try AppDatabase.applyLearnedRecords(db, keys: AppDatabase.bookmarkRecordKeys)
    }
    try await b.relaunch()
    try await b.round()
    try await b.round()
    XCTAssertEqual(b.library.shelfItems, a.library.shelfItems)
    XCTAssertTrue(server.rows(LiveSyncRecords.bookmark).allSatisfy { $0.deletedAt == nil && $0.device == "mac-a" })
  }

  // MARK: Pushes

  func testAPushSendsFoldersBeforeTheirPagesAndDeletesDeepestFirst() {
    var state = LiveSyncState()
    state.shelvesJoined = true
    let records: [LiveRecordKey: LiveFields?] = [
      LiveRecordKey(LiveSyncRecords.bookmark, "A-page"): ["parent": .string("Z-folder"), "kind": .string("page")],
      LiveRecordKey(LiveSyncRecords.bookmark, "Z-folder"): ["parent": .string("M-shelf"), "kind": .string("folder")],
      LiveRecordKey(LiveSyncRecords.bookmark, "M-shelf"): ["parent": .null, "kind": .string("folder")],
    ]
    LiveSyncEngine.diff(records, state: &state, now: 10)
    XCTAssertEqual(LiveSyncEngine.changes(state).map(\.id), ["M-shelf", "Z-folder", "A-page"])
    // Confirmed, then all deleted, and a page moved out of the folder before: the move first, then the page, the folder, the shelf.
    let rows = LiveSyncEngine.changes(state).enumerated().map { i, c in
      LiveRow(collection: c.collection, id: c.id, seq: i + 1, device: "mac-a", fields: c.set!.mapValues { $0[0] }, times: c.set!.mapValues { _ in 10 })
    }
    _ = LiveSyncEngine.receive(rows, state: &state)
    state.unapplied = []
    LiveSyncEngine.diff([LiveRecordKey(LiveSyncRecords.bookmark, "A-page"): nil, LiveRecordKey(LiveSyncRecords.bookmark, "Z-folder"): nil,
                         LiveRecordKey(LiveSyncRecords.bookmark, "M-shelf"): nil,
                         LiveRecordKey(LiveSyncRecords.bookmark, "B-moved"): ["parent": .string("unsorted"), "kind": .string("page")]],
                        state: &state, now: 20)
    XCTAssertEqual(LiveSyncEngine.changes(state).map(\.id), ["B-moved", "A-page", "Z-folder", "M-shelf"])
  }

  /// Nothing of this Mac's Shelves is compared or sent before they met the account's.
  func testShelvesWaitForTheirFirstMeeting() {
    var state = LiveSyncState()
    let key = LiveRecordKey(LiveSyncRecords.bookmark, "S")
    LiveSyncEngine.diff([key: ["parent": .null, "kind": .string("folder")]], state: &state, now: 10)
    XCTAssertFalse(state.hasPending)
    state.shelvesJoined = true
    LiveSyncEngine.diff([key: ["parent": .null, "kind": .string("folder")]], state: &state, now: 10)
    XCTAssertEqual(state.pending[key.string]?.create, true)
  }

  // MARK: Cost

  /// Syncs until nothing is pending or syncing (a 20,000-row sync outlasts `LiveMac.settle`'s 10 s).
  private func untilSent(_ mac: LiveMac) async throws {
    for _ in 0..<20 {
      await mac.live.waitUntilSettled()
      guard mac.live.state.hasPending else { return }
      try await mac.round()
    }
  }

  /// 20,000 imported pages: the first upload, a new Mac's download, and then one moved page (one change, one push).
  func testTwentyThousandPages() async throws {
    let a = await LiveMac("mac-a", server: server)
    let now = date(a)
    var nodes: [ImportedBookmarkNode] = []
    for s in 0..<20 {
      nodes.append(.folder(title: "Shelf \(s)", children: (0..<10).map { f in
        .folder(title: "Folder \(f)", children: (0..<100).map { p in
          .bookmark(title: "Page \(s)-\(f)-\(p)", url: "https://site\(s).example/\(f)/\(p)", added: now - Double(p) * 3600, id: "g-\(s)-\(f)-\(p)")
        }, id: "g-\(s)-\(f)")
      }, id: "g-\(s)"))
    }
    var plan = ShelfImportPlan(library: a.library, source: "chrome", now: now)
    for case let .folder(title, children, id) in nodes { plan.shelf(named: title, icon: nil, children: children, sourceID: id) }
    a.library.addShelfItems(plan.items)
    XCTAssertEqual(plan.pages, 20_000)

    // Live sync turned on: the first sync meets the (empty) account's Shelves and goes again with the rows; 20,220 rows
    // are 41 pushes, over the 40 a sync sends, so the next sync sends the rest.
    var clock = ContinuousClock.now
    let uploadWatch = MainThreadWatch()
    try await a.start()
    try await untilSent(a)
    let upload = ContinuousClock.now - clock
    let uploadStall = uploadWatch.stop()
    let uploadPushes = server.pushes
    XCTAssertEqual(server.rows(LiveSyncRecords.bookmark).count, a.library.shelfItems.count)
    let bytes = server.rows(LiveSyncRecords.bookmark).reduce(0) { sum, row in
      sum + FakeLiveServer.estimatedJSONSize(row.fields) + FakeLiveServer.estimatedJSONSize(row.times)
    }

    let b = await LiveMac("mac-b", server: server)
    clock = ContinuousClock.now
    let downloadWatch = MainThreadWatch()
    try await b.start()
    try await untilSent(b)
    let download = ContinuousClock.now - clock
    let downloadStall = downloadWatch.stop()
    XCTAssertEqual(b.library.shelfItems.count, a.library.shelfItems.count)

    // One page moved on A: one change, in one push; B applies it.
    let target = try XCTUnwrap(shelf(a.library, "Shelf 3"))
    a.library.placePage(url: URL(string: "https://site0.example/0/0")!, title: "Page 0-0-0", in: target.id, at: date(a))
    let before = server.pushes
    clock = ContinuousClock.now
    try await a.round()
    let movePush = ContinuousClock.now - clock
    XCTAssertEqual(server.pushes - before, 1)
    clock = ContinuousClock.now
    try await b.round()
    let moveApply = ContinuousClock.now - clock
    XCTAssertEqual(page(b.library, "Page 0-0-0")?.parentID, target.id)

    // A whole library compared with the server's (live sync turned on, a join).
    clock = ContinuousClock.now
    let all = LiveSyncRecords.bookmarkRecords(a.library)
    let records = ContinuousClock.now - clock
    let totalItems = a.library.shelfItems.count
    XCTAssertEqual(all.count, totalItems)

    // Deleting all 20,220 items on A exercises 20k deletes through `changes()` and `bookmarkRank` at production caps
    // (40 pushes/sync × 500 changes/push = 41 pushes).
    let pushesBeforeDelete = server.pushes
    clock = ContinuousClock.now
    a.library.removeShelfItems(a.library.shelves.map(\.id))
    a.session.flush()
    try await untilSent(a)
    let deleteAll = ContinuousClock.now - clock
    let deletePushes = server.pushes - pushesBeforeDelete
    XCTAssertFalse(a.live.state.hasPending, "all 20k deletes pushed without leftovers")
    XCTAssertGreaterThanOrEqual(deletePushes, 41, "20,220 deletes exceed the 40x500 push cap")
    XCTAssertEqual(server.rows(LiveSyncRecords.bookmark).filter { $0.deletedAt != nil }.count, totalItems)

    print("""
      Shelves sync 20k: first upload \(upload) in \(uploadPushes) pushes (main thread late at most \(uploadStall.late) ms, \
      +\(uploadStall.megabytes) MB), \(bytes / 1024) KB of rows on the server; new Mac's download and apply \(download) (main \
      thread late at most \(downloadStall.late) ms, +\(downloadStall.megabytes) MB); one move pushed \(movePush), applied \
      on B \(moveApply); every bookmark record built \(records); delete all \(deleteAll) in \(deletePushes) pushes
      """)
  }
}

/// How late the main thread's 10 ms beat gets during a phase, and how much the footprint grew.
@MainActor
private final class MainThreadWatch {
  private var timer: Timer?
  private var last = ContinuousClock.now
  private var maxLate = 0.0
  private let base = LiveSyncScaleTests.footprint()
  private var peak = 0.0

  init() {
    peak = base
    let beat = Timer(timeInterval: 0.01, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        let now = ContinuousClock.now
        self.maxLate = max(self.maxLate, (now - self.last - .milliseconds(10)) / .milliseconds(1))
        self.last = now
        self.peak = max(self.peak, LiveSyncScaleTests.footprint())
      }
    }
    RunLoop.main.add(beat, forMode: .common)
    timer = beat
  }

  func stop() -> (late: Int, megabytes: Int) {
    timer?.invalidate()
    return (Int(maxLate), Int((max(peak, LiveSyncScaleTests.footprint()) - base) / 1_048_576))
  }
}

private extension BrowserLibrary {
  /// The session store's write-behind, now (as the app's would be, a moment after the change).
  func session(flush mac: LiveMac) { mac.session.flush() }
}
