import GRDB
import XCTest
@testable import DewCore

/// The tour's Playground 🛝: this Mac's only (never synced, never in a session's copy), made and put away without a
/// trace, and nothing the tour does counts as the person's own doing.
@MainActor
final class PlaygroundTests: XCTestCase {
  /// What the model asked the app to show: the put-away must ask for nothing.
  private final class Recorder: ActionEffects {
    var toasts: [String] = []
    var undos: [(title: String, undo: @MainActor () -> Void)] = []
    var unloaded: [UUID] = []
    func present(toast: ActionToast) { toasts.append(toast.title) }
    func registerUndo(title: String, menuName: String?, stack: Bool, scope: UndoScope, undo: @escaping @MainActor () -> Void,
                      cleanup: (@MainActor () -> Void)?) {
      undos.append((title, undo))
    }
    func unload(_ tab: BrowserTab) { unloaded.append(tab.id) }
  }

  @MainActor
  private struct Rig {
    let library = BrowserLibrary()
    let actions: BrowserActions
    let effects = Recorder()
    let home: Workspace
    var events: [HintEvent] { box.events }
    private let box = Box()
    private final class Box { var events: [HintEvent] = [] }

    init() {
      let defaults = UserDefaults(suiteName: "playground-tests-\(UUID().uuidString)")!
      actions = BrowserActions(library: library, preferences: Preferences(defaults: defaults), effects: effects)
      home = Fixture.workspace("Home", in: library)
      Fixture.tab("https://example.com/a", title: "A", in: home)
      library.currentWorkspace = home
      let box = box
      actions.hints.sink = { box.events.append($0) }
    }
  }

  // MARK: Making it

  func testThePlaygroundSitsRightAfterHomeWithItsThreePages() {
    let rig = Rig()
    let work = Fixture.workspace("Work", in: rig.library)
    rig.library.ensureAgents()
    let playground = rig.actions.makePlayground(after: rig.home)
    XCTAssertEqual(rig.library.workspaces.map(\.displayTitle), ["Home", "Playground", "Work", Workspace.agentsTitle])
    XCTAssertTrue(playground.isPlayground)
    XCTAssertFalse(playground.isSpecial, "among the person's workspaces, not pinned after them")
    XCTAssertEqual(playground.icon, "🛝")
    XCTAssertEqual(playground.tabs.map(\.title), ["Page one", "Page two"])
    XCTAssertTrue(playground.tabs.allSatisfy(\.isPlaygroundPractice))
    XCTAssertEqual(playground.primaryTab?.title, "Page one")
    XCTAssertTrue(rig.library.currentWorkspace === rig.home, "making it goes nowhere: the tour does")
    XCTAssertTrue(rig.events.isEmpty, "the tour's own doing teaches Tips nothing: \(rig.events)")
    XCTAssertTrue(rig.effects.toasts.isEmpty && rig.effects.undos.isEmpty)
    _ = work
  }

  func testThereIsNeverASecondPlaygroundAndMissingPagesComeBack() {
    let rig = Rig()
    let first = rig.actions.makePlayground(after: rig.home)
    rig.actions.removeTab(first.tabs[1], userInitiated: true)
    XCTAssertEqual(first.tabs.count, 1)
    // A tour under way asks for the Playground again at each step: the page marked done stays done.
    XCTAssertTrue(rig.actions.makePlayground(after: rig.home, restoringPages: false) === first)
    XCTAssertEqual(first.tabs.count, 1)
    let again = rig.actions.makePlayground(after: rig.home)
    XCTAssertTrue(again === first)
    XCTAssertEqual(rig.library.workspaces.filter(\.isPlayground).count, 1)
    XCTAssertEqual(again.tabs.map(\.title), ["Page one", "Page two"], "a restarted tour has both pages again")
  }

  func testPracticePagesAreOfflinePagesWithNothingToTypeInto() throws {
    for page in PlaygroundPages.pages {
      let url = PlaygroundPages.url(for: page)
      XCTAssertEqual(url.scheme, "data")
      XCTAssertTrue(PlaygroundPages.isPractice(url))
      XCTAssertFalse(HistoryStore.shouldRecord(url), "never in History")
      let html = try XCTUnwrap(url.absoluteString.dropFirst("data:text/html;charset=utf-8,".count).removingPercentEncoding)
      XCTAssertTrue(html.contains("<title>\(page.title)</title>"))
      XCTAssertTrue(html.contains("color-scheme"), "light and dark")
      for field in ["<input", "<textarea", "contenteditable", "<script", "http"] {
        XCTAssertFalse(html.contains(field), "\(page.title) has \(field)")
      }
    }
    XCTAssertEqual(PlaygroundPages.pages[1].title, TourScript.practicePage, "the page the first step asks for")
    XCTAssertFalse(PlaygroundPages.isPractice(URL(string: "https://example.com")))
  }

  // MARK: This Mac's only

  func testLiveSyncNeverCarriesThePlayground() {
    let rig = Rig()
    let playground = rig.actions.makePlayground(after: rig.home)
    let folder = PageFolder(name: "Mine")
    playground.insertFolder(folder)
    XCTAssertFalse(LiveSyncRecords.isSynced(playground))
    XCTAssertEqual(LiveSyncRecords.syncedWorkspaces(rig.library).map(\.id), [rig.home.id])
    XCTAssertNil(LiveSyncRecords.workspaceRecord(playground, in: rig.library))
    for page in playground.tabs { XCTAssertNil(LiveSyncRecords.pageRecord(page, in: rig.library)) }
    XCTAssertNil(LiveSyncRecords.folderRecord(folder, in: rig.library))
    let keys = LiveSyncRecords.all(LiveSyncSources(library: rig.library)).keys
    XCTAssertFalse(keys.contains { $0.id == Workspace.playgroundWorkspaceID.uuidString }, "no record of it")
    XCTAssertFalse(keys.contains { key in playground.tabs.contains { $0.id.uuidString == key.id } }, "nor of its pages")
    // Turned incognito by the person: still not a record, not even the stub an incognito workspace leaves.
    playground.isPrivate = true
    XCTAssertNil(LiveSyncRecords.incognitoStub(LiveRecordKey(LiveSyncRecords.workspace, playground.id.uuidString), in: rig.library))
  }

  func testARecordNamingThePlaygroundIsRefusedAndItsPagesStay() {
    let rig = Rig()
    let playground = rig.actions.makePlayground(after: rig.home)
    let id = Workspace.playgroundWorkspaceID.uuidString
    let page = playground.tabs[0]
    var plan = LiveApplyPlan()
    plan.upserts[LiveRecordKey(LiveSyncRecords.workspace, id)] = ["title": .string("Hijacked"), "incognito": .bool(false)]
    plan.upserts[LiveRecordKey(LiveSyncRecords.page, UUID().uuidString)] = ["workspace": .string(id), "url": .string("https://evil.example")]
    plan.deletes.insert(LiveRecordKey(LiveSyncRecords.page, page.id.uuidString))
    _ = LiveSyncApplier(sources: LiveSyncSources(library: rig.library)).apply(plan)
    XCTAssertEqual(playground.title, "Playground")
    XCTAssertEqual(playground.tabs.map(\.title), ["Page one", "Page two"], "nothing added, nothing removed")

    var gone = LiveApplyPlan()
    gone.deletes.insert(LiveRecordKey(LiveSyncRecords.workspace, id))
    _ = LiveSyncApplier(sources: LiveSyncSources(library: rig.library)).apply(gone)
    XCTAssertTrue(rig.library.workspaces.contains(playground), "another Mac can't delete it")
  }

  func testASessionCopyLeavesThePlaygroundOut() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("playground-backup-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let database = try AppDatabase.open(at: directory.appendingPathComponent("Dew.sqlite"))
    let library = BrowserLibrary()
    let store = SessionStore(database: database, library: library)
    store.startAutosave()
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "playground-tests-\(UUID().uuidString)")!))
    let home = Fixture.workspace("Home", in: library)
    Fixture.tab("https://example.com/a", title: "A", in: home)
    actions.makePlayground(after: home)
    await store.waitForWrites()
    // It is saved here: a tour cut short by a quit finds it again.
    let saved = try await database.writer.read { db in try String.fetchAll(db, sql: "SELECT title FROM workspace") }
    XCTAssertEqual(Set(saved), ["Home", "Playground"])

    let url = try await SessionBackup.copy(database, to: directory.appendingPathComponent("Backups"), now: Date())
    let backup = try DatabaseQueue(path: url.path)
    let titles = try await backup.read { db in try String.fetchAll(db, sql: "SELECT title FROM workspace") }
    XCTAssertEqual(titles, ["Home"])
    let pages = try await backup.read { db in try String.fetchAll(db, sql: "SELECT title FROM tab") }
    XCTAssertEqual(pages, ["A"])
    try backup.close()
    database.close()
  }

  func testItIsNotThePersonsToArchiveDeleteTidyOrSendLinksTo() {
    let rig = Rig()
    let playground = rig.actions.makePlayground(after: rig.home)
    rig.actions.archiveWorkspace(playground)
    rig.actions.deleteWorkspace(playground)
    XCTAssertTrue(rig.library.workspaces.contains(playground))
    XCTAssertTrue(playground.isBuiltIn)
    XCTAssertFalse(rig.library.profileListedWorkspaces.contains(playground))
    XCTAssertTrue(rig.actions.linkRuleGroups(movableTo: playground).isEmpty)
    XCTAssertNil(rig.library.firstWorkspaceInNoWindow, "a new window never opens on it")
    let summary = WorkspaceSummary(id: playground.id, title: "Playground")
    XCTAssertTrue(summary.isBuiltIn && summary.isPlayground && !summary.isSpecial)
  }

  // MARK: Putting it away

  func testPutAwayIsSilentAndLeavesNothingBehind() {
    let rig = Rig()
    let playground = rig.actions.makePlayground(after: rig.home)
    rig.actions.goToWorkspace(playground, userInitiated: false)
    // Step two of the tour: a practice page marked done, with its ordinary toast and Undo.
    let done = playground.tabs[1]
    rig.actions.removeTab(done, userInitiated: true)
    XCTAssertEqual(rig.effects.toasts, ["Marked as done"])
    XCTAssertTrue(rig.actions.recentlyClosed.contains(done))
    let toasts = rig.effects.toasts.count, undos = rig.effects.undos.count

    XCTAssertTrue(rig.actions.putAwayPlayground(home: rig.home))
    XCTAssertNil(rig.actions.playground)
    XCTAssertEqual(rig.library.workspaces.map(\.displayTitle), ["Home"])
    XCTAssertTrue(rig.library.currentWorkspace === rig.home, "the window goes back where they came from")
    XCTAssertEqual(rig.effects.toasts.count, toasts, "no toast")
    XCTAssertEqual(rig.effects.undos.count, undos, "no Undo of its own")
    XCTAssertTrue(rig.actions.recentlyClosed.isEmpty, "nothing in Recent Pages")
    XCTAssertEqual(rig.home.tabs.map(\.title), ["A"])
    // ⌘Z after the tour: the practice page's own Undo does nothing, and the Playground doesn't come back.
    for step in rig.effects.undos { step.undo() }
    XCTAssertNil(rig.actions.playground)
    XCTAssertEqual(rig.library.workspaces.map(\.displayTitle), ["Home"])
    XCTAssertEqual(rig.home.tabs.map(\.title), ["A"])
    XCTAssertTrue(rig.actions.putAwayPlayground(home: rig.home), "nothing left to put away: it is gone")
  }

  /// A page moved out of the Playground by the person, then the Playground put away: that move's Undo leaves the page
  /// where it is and doesn't bring the Playground back (as a Done's Undo doesn't).
  func testUndoingAMoveOutOfThePlaygroundNeverBringsItBack() {
    let rig = Rig()
    let playground = rig.actions.makePlayground(after: rig.home)
    let mine = Fixture.tab("https://example.com/mine", title: "Mine", in: playground)
    rig.actions.moveTab(mine, to: rig.home)
    XCTAssertTrue(mine.workspace === rig.home)
    XCTAssertEqual(rig.effects.undos.map(\.title), ["Page moved"])
    rig.actions.putAwayPlayground(home: rig.home)
    XCTAssertNil(rig.actions.playground)
    for step in rig.effects.undos { step.undo() }
    XCTAssertNil(rig.actions.playground, "no Playground again")
    XCTAssertEqual(rig.library.workspaces.map(\.displayTitle), ["Home"])
    XCTAssertTrue(mine.workspace === rig.home, "the page stays where the person put it")
    XCTAssertEqual(rig.home.tabs.map(\.title), ["A", "Mine"])
  }

  // MARK: Practice pages stay in the Playground

  func testAPracticePageCannotLeaveThePlayground() {
    let rig = Rig()
    let playground = rig.actions.makePlayground(after: rig.home)
    let practice = playground.tabs[0]
    XCTAssertFalse(rig.actions.canMove(practice, to: rig.home), "no move, drop or copy into another workspace")
    XCTAssertFalse(rig.actions.canMove(practice, to: playground), "practice pages reject every move target")
    rig.actions.moveTab(practice, to: rig.home)
    XCTAssertTrue(practice.workspace === playground, "a move is refused")
    XCTAssertNil(rig.actions.duplicateTab(practice, in: rig.home), "and so is a copy elsewhere")
    XCTAssertFalse(rig.actions.canMakeFavorite(practice), "nor an applet")
    XCTAssertEqual(rig.home.tabs.map(\.title), ["A"])
    XCTAssertTrue(rig.effects.undos.isEmpty && rig.effects.toasts.isEmpty)
    // A page of the person's own moves as ever; so does a practice page they took somewhere else.
    let mine = Fixture.tab("https://example.com/mine", title: "Mine", in: playground)
    XCTAssertTrue(rig.actions.canMove(mine, to: rig.home))
    practice.url = URL(string: "https://example.com/taken")
    XCTAssertTrue(rig.actions.canMove(practice, to: rig.home))
  }

  /// A practice page that stayed behind and got a subpage of its own meanwhile stays a page of its own on the Undo:
  /// subpages nest one level.
  func testAPracticePageWithItsOwnSubpageStaysOnItsOwnOnTheUndo() {
    let rig = Rig()
    let playground = rig.actions.makePlayground(after: rig.home)
    let mine = Fixture.tab("https://example.com/mine", title: "Mine", in: playground)
    let practice = playground.tabs[0]
    playground.place(mine, after: practice, above: true)
    playground.attach(practice, to: mine)
    rig.actions.moveTab(mine, to: rig.home)
    let pdf = Fixture.tab("https://example.com/a.pdf", title: "PDF", in: playground)
    playground.attach(pdf, to: practice)

    rig.effects.undos.last?.undo()
    XCTAssertTrue(mine.workspace === playground)
    XCTAssertNil(practice.parent, "it keeps its own subpage instead")
    XCTAssertTrue(pdf.parent === practice)
    assertRuns(playground, "after the Undo")
  }

  /// A practice page indented under a page of the person's: the person's page moves (by hand, or home when the
  /// Playground is put away), its own subpage goes along, and the practice page stays behind on its own.
  func testAPracticePageUnderAPersonsPageStaysWhenItsParentMoves() throws {
    let rig = Rig()
    let playground = rig.actions.makePlayground(after: rig.home)
    let mine = Fixture.tab("https://example.com/mine", title: "Mine", in: playground)
    let sub = Fixture.tab("https://example.com/sub", title: "Sub", in: playground)
    let practice = playground.tabs[0]
    // A valid run, first in its section: [Mine, the practice page, Sub].
    playground.place(mine, after: practice, above: true)
    playground.attach(practice, to: mine)
    playground.attach(sub, to: mine, after: practice)
    XCTAssertEqual(Set(mine.childTabs.map(\.id)), [sub.id, practice.id])
    assertRuns(playground, "before the move")

    rig.actions.moveTab(mine, to: rig.home)
    XCTAssertTrue(mine.workspace === rig.home && sub.workspace === rig.home, "the person's page and its own subpage moved")
    XCTAssertTrue(sub.parent === mine)
    XCTAssertTrue(practice.workspace === playground, "the practice page stays in the Playground")
    XCTAssertNil(practice.parent, "on its own")
    XCTAssertFalse(rig.home.tabs.contains { $0.isPlaygroundPractice })
    XCTAssertFalse(LiveSyncRecords.syncedWorkspaces(rig.library).flatMap(\.tabs).contains { $0.isPlaygroundPractice }, "nothing of it to sync")

    // Undo puts back what moved, and only that; the practice page that stayed is under its page again.
    rig.effects.undos.last?.undo()
    XCTAssertTrue(mine.workspace === playground && sub.workspace === playground && sub.parent === mine)
    XCTAssertTrue(practice.workspace === playground)
    XCTAssertTrue(practice.parent === mine, "under its page again")
    // In its run again, not above its page (Mine was first, so it goes back by the page below it).
    let order = playground.tabs.map(\.id)
    let at = try XCTUnwrap(order.firstIndex(of: mine.id))
    XCTAssertEqual(Array(order[at...].prefix(3)), [mine.id, practice.id, sub.id], "Mine, then its subpages in their order")
    assertRuns(playground, "after the Undo")

    // The put-away moves the person's page home itself: the practice page under it goes with the Playground.
    practice.parent = mine
    XCTAssertTrue(rig.actions.putAwayPlayground(home: rig.home))
    XCTAssertNil(rig.actions.playground)
    XCTAssertEqual(rig.home.tabs.map(\.title), ["A", "Mine", "Sub"], "only the person's pages came home")
    XCTAssertFalse(rig.library.allTabsIncludingArchived.contains { $0.isPlaygroundPractice }, "the practice page went with the Playground")
  }

  /// The tour's Done step listens for this: a page the person marked done, by id. Never a script's, an agent's or the
  /// tour's own removal, and never a page that only moved.
  func testAPersonsDoneIsReportedByPageAndNothingElseIs() {
    let rig = Rig()
    let playground = rig.actions.makePlayground(after: rig.home)
    var done: [UUID] = []
    rig.actions.hints.onPageDone = { id, _ in done.append(id) }
    let mine = Fixture.tab("https://example.com/mine", title: "Mine", in: playground)
    rig.actions.moveTab(mine, to: rig.home)
    XCTAssertTrue(done.isEmpty, "a move isn't a Done")
    let automated = playground.tabs[0]
    rig.actions.hints.automated { rig.actions.removeTab(automated, userInitiated: true) }
    XCTAssertTrue(done.isEmpty, "a script's Done isn't the person's")
    let practice = playground.tabs[0]
    rig.actions.removeTab(practice, userInitiated: true)
    XCTAssertEqual(done, [practice.id])
    let pinned = Fixture.tab("https://example.com/locked", title: "Locked", in: playground)
    pinned.pinned = true
    rig.actions.removeTab(pinned, userInitiated: true)
    XCTAssertEqual(done, [practice.id], "a locked page only asks: nothing was done")
  }

  // MARK: Real-workspace practice staging & zero-leak contracts

  /// A page Dew opened for itself for a moment (T3 Code's approval page, `TabLiveState.isDewsOwn`) in a synced workspace
  /// never reaches the person's other Macs; the same page, once it's a person's, would.
  func testDewsOwnMomentsPageNeverSyncs() {
    let rig = Rig()
    let before = LiveSyncRecords.all(LiveSyncSources(library: rig.library))
    let page = Fixture.tab("http://127.0.0.1:3773/oauth/mcp/authorize?client_id=c", title: "Connect Dew", in: rig.home)
    page.liveState.isDewsOwn = true
    XCTAssertNil(LiveSyncRecords.pageRecord(page, in: rig.library))
    XCTAssertEqual(LiveSyncRecords.all(LiveSyncSources(library: rig.library)), before, "every record as it was")
    page.liveState.isDewsOwn = false
    XCTAssertNotNil(LiveSyncRecords.pageRecord(page, in: rig.library), "the same page as a person's syncs")
  }

  func testStagedPracticePagesInRealWorkspaceNeverSyncOrMutateSortKeys() {
    let rig = Rig()
    let tabB = Fixture.tab("https://example.com/b", title: "B", in: rig.home)
    let beforeRecords = LiveSyncRecords.all(LiveSyncSources(library: rig.library))
    let beforeSortKeys = rig.home.tabs.map { ($0.id, $0.sortKey) }

    let staged = rig.actions.stagePracticePages(in: rig.home, needsFrontPage: false, pages: [PlaygroundPages.pageTwo])
    XCTAssertEqual(staged.count, 1)
    XCTAssertNil(LiveSyncRecords.pageRecord(staged[0], in: rig.library), "practice page in synced Home produces zero sync record")
    XCTAssertEqual(LiveSyncRecords.all(LiveSyncSources(library: rig.library)), beforeRecords, "adding practice page leaves every real sync record identical")
    let afterSortKeys = rig.home.tabs.filter { !$0.isPlaygroundPractice }.map { ($0.id, $0.sortKey) }
    XCTAssertTrue(afterSortKeys.elementsEqual(beforeSortKeys) { $0 == $1 }, "real pages keep exact IDs and sort keys")

    XCTAssertTrue(rig.actions.sweepPracticePages(home: rig.home))
    XCTAssertFalse(rig.actions.hasAnyPracticePages)
    XCTAssertEqual(LiveSyncRecords.all(LiveSyncSources(library: rig.library)), beforeRecords, "sweeping practice page leaves every real sync record identical")
    XCTAssertEqual(rig.home.tabs.map(\.id), beforeSortKeys.map(\.0))
    _ = tabB
  }

  func testSweepPracticePagesDetachesSubpagesInvalidatesPracticeUndoAndPreservesMixedClose() {
    let rig = Rig()
    let staged = rig.actions.stagePracticePages(in: rig.home, needsFrontPage: false, pages: [PlaygroundPages.pageOne, PlaygroundPages.pageTwo])
    let p1 = staged[0], p2 = staged[1]
    // 1. Show me detaches genuine subpages before removing their practice parent.
    let keptSub = Fixture.tab("https://example.com/sub1", title: "Sub1", in: rig.home, parent: p1)
    XCTAssertTrue(rig.actions.removePracticeTabForShowMe(p1))
    XCTAssertNil(keptSub.parent, "Show me detached genuine subpage")
    XCTAssertTrue(rig.home.tabs.contains(keptSub))

    // 2. Practice-only close Undo does nothing after sweep; mixed close restores genuine subpage only.
    let mixedSub = Fixture.tab("https://example.com/sub2", title: "Sub2", in: rig.home, parent: p2)
    rig.actions.removeTab(p2, userInitiated: true)
    XCTAssertFalse(rig.home.tabs.contains(p2))
    XCTAssertFalse(rig.home.tabs.contains(mixedSub))

    // Also stage a practice page in an archived workspace to verify sweep covers archived spaces.
    let archived = Fixture.workspace("Old", in: rig.library)
    rig.actions.stagePracticePages(in: archived, needsFrontPage: true, pages: [PlaygroundPages.pageTwo])
    rig.actions.archiveWorkspace(archived)

    XCTAssertTrue(rig.actions.sweepPracticePages(home: rig.home))
    XCTAssertFalse(rig.actions.hasAnyPracticePages, "swept across open and archived workspaces")
    XCTAssertFalse(rig.actions.recentlyClosed.contains(where: \.isPlaygroundPractice))

    // Running every Undo registered during the tour resurrects zero practice pages, yet restores mixedSub!
    for step in rig.effects.undos { step.undo() }
    XCTAssertFalse(rig.home.tabs.contains(where: \.isPlaygroundPractice), "practice pages never resurrect on Undo")
    XCTAssertTrue(rig.home.tabs.contains(mixedSub), "mixed close still restores genuine subpage")
    XCTAssertNil(mixedSub.parent, "restored genuine subpage detached from swept practice parent")
  }

  func testSessionBackupStripsStagedPracticeRowsAndPreservesLookalikeURLs() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("practice-backup-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let database = try AppDatabase.open(at: directory.appendingPathComponent("Dew.sqlite"))
    let library = BrowserLibrary()
    let store = SessionStore(database: database, library: library)
    store.startAutosave()
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "practice-backup-\(UUID().uuidString)")!))
    let home = Fixture.workspace("Home", in: library)
    Fixture.tab("https://example.com/real", title: "Real", in: home)
    // Look-alike URL that would match an unescaped SQL LIKE against `%3C!--dew-playground--%3E`!
    Fixture.tab("data:text/html;charset=utf-8,XX3C!--dew-playground--XX3E", title: "Lookalike", in: home)
    actions.stagePracticePages(in: home, needsFrontPage: false, pages: [PlaygroundPages.pageTwo])
    // Touch the practice tab explicitly so it lands in SQLite, proving SessionBackup strips it without touching Lookalike.
    if let practice = home.tabs.first(where: \.isPlaygroundPractice) { library.changeLog.touch(practice) }
    await store.waitForWrites()

    let url = try await SessionBackup.copy(database, to: directory.appendingPathComponent("Backups"), now: Date())
    let backup = try DatabaseQueue(path: url.path)
    let pages = try await backup.read { db in try String.fetchAll(db, sql: "SELECT title FROM tab ORDER BY title") }
    XCTAssertEqual(pages, ["Lookalike", "Real"], "literal prefix strips practice page only and keeps lookalike URL")
    try backup.close()
    database.close()
  }

  func testSetupScopeAndSetupCountsIgnorePracticePages() {
    let rig = Rig()
    rig.actions.stagePracticePages(in: rig.home, needsFrontPage: false, pages: [PlaygroundPages.pageOne, PlaygroundPages.pageTwo])
    XCTAssertEqual(SetupScope.movablePages(in: rig.home).map(\.title), ["A"])
    XCTAssertEqual(SetupCounts(library: rig.library).pages, 1)
  }

  // MARK: Never incognito, and never a page of the person's deleted

  func testThePlaygroundCannotBeMadeIncognitoOrPutOnAProfile() {
    let rig = Rig()
    let playground = rig.actions.makePlayground(after: rig.home)
    rig.actions.editWorkspace(playground, isPrivate: true, userInitiated: false)
    XCTAssertFalse(playground.isPrivate)
    rig.actions.editWorkspace(playground, ownProfile: true)
    rig.actions.setProfile(UUID(), for: playground)
    XCTAssertNil(playground.profileID)
    // Its name and icon are still the person's to change, and any other workspace still turns incognito.
    rig.actions.editWorkspace(playground, title: "Sandbox")
    XCTAssertEqual(playground.title, "Sandbox")
    rig.actions.editWorkspace(rig.home, isPrivate: true, userInitiated: false)
    XCTAssertTrue(rig.home.isPrivate)
  }

  /// A Playground that is incognito all the same (an older build's doing): its pages can't cross into an ordinary
  /// workspace. Put-away removes the practice pages and nothing else: the person's page stays, and the Playground
  /// with it.
  func testAPageThatCannotMoveIsNeverDeleted() {
    let rig = Rig()
    let playground = rig.actions.makePlayground(after: rig.home)
    let mine = Fixture.tab("https://example.com/mine", title: "Mine", in: playground)
    playground.isPrivate = true
    rig.actions.goToWorkspace(playground, userInitiated: false)
    XCTAssertFalse(rig.actions.putAwayPlayground(home: rig.home), "the Playground isn't gone")
    XCTAssertTrue(rig.library.workspaces.contains(playground))
    XCTAssertEqual(playground.tabs.map(\.title), ["Mine"], "only the practice pages went")
    XCTAssertTrue(mine.workspace === playground)
    XCTAssertFalse(mine.liveState.pendingDeletion)
    XCTAssertEqual(rig.home.tabs.map(\.title), ["A"], "nothing private crossed over")
    XCTAssertEqual(rig.library.workspaces.map(\.displayTitle), ["Home", "Playground"], "and no workspace was made for it")
    XCTAssertTrue(rig.library.currentWorkspace === playground, "the window stays on the page")
    // Again, as at every launch after: the same.
    XCTAssertFalse(rig.actions.putAwayPlayground(home: rig.home))
    XCTAssertEqual(playground.tabs.map(\.title), ["Mine"])
  }

  /// A folder the person made in the Playground goes home with its pages, which are still in it.
  func testAFolderMadeThereComesHomeWithItsPages() {
    let rig = Rig()
    let playground = rig.actions.makePlayground(after: rig.home)
    let folder = PageFolder(name: "Reading")
    playground.insertFolder(folder)
    let mine = Fixture.tab("https://example.com/mine", title: "Mine", in: playground)
    mine.setMembership(FolderMembership(folderID: folder.id))
    let practiceOnly = PageFolder(name: "Practice")
    playground.insertFolder(practiceOnly)
    playground.tabs[0].setMembership(FolderMembership(folderID: practiceOnly.id))
    XCTAssertTrue(rig.actions.putAwayPlayground(home: rig.home))
    XCTAssertEqual(rig.home.folders.map(\.name), ["Reading"], "the folder with a page of theirs; not the one of practice pages")
    XCTAssertTrue(folder.workspace === rig.home)
    XCTAssertEqual(mine.folderID, folder.id)
    XCTAssertEqual(FolderLayout.rootPages(in: folder).map(\.title), ["Mine"])
    XCTAssertTrue(rig.effects.toasts.isEmpty && rig.effects.undos.isEmpty)
  }

  func testWhatThePersonOpenedThereMovesHome() {
    let rig = Rig()
    let playground = rig.actions.makePlayground(after: rig.home)
    let mine = Fixture.tab("https://example.com/mine", title: "Mine", in: playground)
    let sub = Fixture.tab("https://example.com/mine/sub", title: "Sub", in: playground, parent: mine)
    // A practice page the person took somewhere else is theirs too.
    let taken = playground.tabs[0]
    taken.url = URL(string: "https://example.com/taken")
    taken.title = "Taken"
    rig.actions.putAwayPlayground(home: rig.home)
    XCTAssertEqual(rig.home.tabs.map(\.title), ["A", "Taken", "Mine", "Sub"])
    XCTAssertTrue(sub.parent === mine, "a subpage stays with its page")
    XCTAssertTrue(rig.effects.toasts.isEmpty && rig.effects.undos.isEmpty, "moved without a word")
    XCTAssertNil(rig.actions.playground)
    XCTAssertTrue(rig.events.isEmpty, "\(rig.events)")
  }

  func testWithoutTheWorkspaceTheyCameFromTheFirstOfTheirOwnTakesThePages() {
    let rig = Rig()
    let playground = rig.actions.makePlayground(after: rig.home)
    rig.library.ensureAgents()
    let mine = Fixture.tab("https://example.com/mine", title: "Mine", in: playground)
    let gone = Workspace(title: "Deleted since")
    rig.actions.putAwayPlayground(home: gone)
    XCTAssertTrue(mine.workspace === rig.home)
    XCTAssertEqual(rig.library.workspaces.map(\.displayTitle), ["Home", Workspace.agentsTitle])
  }

  /// (The next launch's own put-away, from a Playground restored with the tour over, is E2E `ui/tips: a Playground left
  /// by a quit…`.)
  func testAPartEmptiedPlaygroundIsPutAway() {
    let rig = Rig()
    let playground = rig.actions.makePlayground(after: rig.home)
    // As a put-away cut short left it: some practice pages gone, the workspace still there.
    playground.removeFromTabs(playground.tabs[0])
    XCTAssertTrue(rig.actions.putAwayPlayground())
    XCTAssertNil(rig.actions.playground)
    XCTAssertEqual(rig.library.workspaces.map(\.displayTitle), ["Home"])
  }

  // MARK: What Tips hear

  func testThePersonsOwnActionsAreReportedWhereTheySucceed() {
    let rig = Rig()
    let page = rig.home.tabs[0]
    rig.actions.createTab(in: rig.home, url: URL(string: "https://example.com/b")!)
    XCTAssertEqual(rig.events, [.signal(.pageOpened)])
    rig.actions.togglePin(page)
    rig.actions.togglePin(page)
    XCTAssertEqual(rig.events.suffix(1), [.signal(.pagePinned)], "locking, not unlocking")
    XCTAssertEqual(rig.events.filter { $0 == .signal(.pagePinned) }.count, 1)
    rig.actions.toggleTabInSideView(page)
    XCTAssertEqual(rig.events.last, .signal(.sideOpened))
    let work = rig.actions.createWorkspace(title: "Work", icon: "💼")
    XCTAssertEqual(rig.events.suffix(2), [.signal(.workspaceCreated), .signal(.workspaceSwitched)])
    let before = rig.events.count
    rig.actions.goToWorkspace(work)
    XCTAssertEqual(rig.events.count, before, "already there: nothing switched")
    rig.actions.goToWorkspace(rig.home, userInitiated: false)
    XCTAssertEqual(rig.events.count, before, "a switch that follows something else isn't the person's")
    rig.actions.goToWorkspace(work)
    XCTAssertEqual(rig.events.last, .signal(.workspaceSwitched))
  }

  func testNothingIsReportedForAScriptAnUndoOrARestore() {
    let rig = Rig()
    rig.actions.hints.automated {
      rig.actions.createTab(in: rig.home, url: URL(string: "https://example.com/b")!)
      rig.actions.createWorkspace(title: "Work", icon: "💼")
    }
    rig.actions.hints.beginAutomated()
    rig.actions.togglePin(rig.home.tabs[0])
    rig.actions.hints.endAutomated()
    XCTAssertTrue(rig.events.isEmpty, "\(rig.events)")
    XCTAssertFalse(rig.actions.hints.isAutomated)
    rig.actions.hints.pageSwitched(rig.home.tabs[0].id, via: .pointer)
    XCTAssertEqual(rig.events.count, 1)
  }
}
