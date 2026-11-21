import XCTest
@testable import DewCore

/// Quick, the one inbox: one fixed workspace, Dew's own, last; Q goes there and Esc stays on its
/// last page, or closes it back where the window was when it's empty;
/// nothing in it is locked; its name, icon, profile and place are Dew's; it never goes.
@MainActor
final class QuickWorkspaceTests: XCTestCase {
  private var library: BrowserLibrary!
  private var home: Workspace!
  private var actions: BrowserActions!
  private var effects: RecordingEffects!

  override func setUp() async throws {
    library = Fixture.library()
    home = Fixture.workspace("Home", in: library)
    library.currentWorkspace = home
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "quick-\(UUID())")!), effects: effects)
  }

  override func tearDown() async throws {
    LockedSection.isEnabled = true
  }

  // MARK: One Quick, first of Dew's own

  func testEnsureQuickMakesOneQuickBeforeSharedWithMe() {
    let quick = actions.ensureQuick()
    XCTAssertTrue(actions.ensureQuick() === quick)
    XCTAssertTrue(library.ensureQuick() === quick)
    XCTAssertEqual(library.workspaces.filter(\.isQuick).count, 1)
    XCTAssertEqual(quick.id, Workspace.quickWorkspaceId)
    XCTAssertEqual(quick.title, Workspace.quickTitle)
    XCTAssertEqual(quick.icon, Workspace.quickIcon)

    let shared = actions.ensureSharedWithMe()
    let work = actions.createWorkspace(title: "Work", icon: "💼", goTo: false)
    XCTAssertEqual(library.workspaces.map(\.id), [home.id, work.id, quick.id, shared.id],
                   "the person's, then Quick, then Shared with me (Quick on the left, Shared with me on the right)")
    XCTAssertEqual([home.specialRank, quick.specialRank, shared.specialRank], [0, 1, 3], "the agent workspace's 2 between them")
    XCTAssertTrue(quick.isSpecial)
    XCTAssertTrue(library.visibleWorkspaces.contains(quick), "in the sidebar, empty and in no window")
    XCTAssertTrue(quick.isGrayedOut, "grayed out while empty")
    Fixture.tab("https://a.example", in: quick)
    XCTAssertFalse(quick.isGrayedOut)
    XCTAssertFalse(shared.isGrayedOut, "Shared with me hides instead")
  }

  /// Its name, icon, profile, privacy and place are Dew's: put back as Dew has them, from the archive too.
  func testEnsureQuickPutsItBackAsDewHasIt() {
    let quick = actions.ensureQuick()
    let work = actions.createProfile(name: "Work")
    quick.title = "Mine"
    quick.icon = "🐸"
    quick.iconURL = URL(string: "https://icons.example/frog.png")
    quick.profileID = work.id
    quick.isPrivate = true
    quick.closesWhenEmpty = true
    library.removeFromWorkspaces(quick)
    library.addToArchivedWorkspaces(quick)
    quick.archivedTimestamp = Date()

    XCTAssertTrue(actions.ensureQuick() === quick, "the same one, back from the archive")
    XCTAssertEqual(quick.title, Workspace.quickTitle)
    XCTAssertEqual(quick.icon, Workspace.quickIcon)
    XCTAssertNil(quick.iconURL)
    XCTAssertNil(quick.profileID, "Personal")
    XCTAssertFalse(quick.isPrivate)
    XCTAssertFalse(quick.closesWhenEmpty)
    XCTAssertNil(quick.archivedTimestamp)
    XCTAssertFalse(library.archivedWorkspaces.contains(quick))
    XCTAssertTrue(library.workspaces.last === quick)
  }

  // MARK: Q and Esc

  /// Esc after Q with other pages in Quick: the window stays in Quick, on the page it showed there last.
  func testEscAfterQWithPagesInQuickStaysOnItsLastPage() throws {
    let quick = actions.ensureQuick()
    let older = Fixture.tab("https://older.example", in: quick)
    let kept = Fixture.tab("https://kept.example", in: quick)
    let a = Fixture.tab("https://a.example", in: home)
    actions.goToTab(older)
    actions.goToTab(kept)
    actions.goToTab(a)
    let page = try XCTUnwrap(actions.openQuick())
    XCTAssertTrue(library.currentWorkspace === quick)
    XCTAssertTrue(page.workspace === quick && page.isFreshNewPage)
    XCTAssertTrue(quick.primaryTab === page)
    XCTAssertTrue(page.liveState.quickSource?.workspace === home)
    XCTAssertEqual(effects.newPageCommandBarRequests, [], "the caller opens the command bar")

    actions.discardNewPage(page)
    XCTAssertTrue(library.currentWorkspace === quick, "Quick holds pages: it stays")
    XCTAssertTrue(quick.primaryTab === kept, "on the page visited there last, not its first or next one")
    XCTAssertEqual(quick.tabs, [older, kept], "the unused New Page goes")
    XCTAssertTrue(home.primaryTab === a)
    XCTAssertTrue(effects.undoStack.isEmpty)
  }

  /// Esc after Q in an empty Quick: Quick closes back to where Q was pressed, on its page.
  func testEscAfterQInAnEmptyQuickGoesBackWhereQWasPressed() throws {
    let quick = actions.ensureQuick()
    let work = Fixture.workspace("Work", in: library)
    let a = Fixture.tab("https://a.example", in: home)
    let b = Fixture.tab("https://b.example", in: work)
    let other = Fixture.tab("https://other.example", in: work)
    actions.goToTab(a)
    actions.goToTab(other)
    actions.goToTab(b)
    let page = try XCTUnwrap(actions.openQuick())
    actions.discardNewPage(page)
    XCTAssertTrue(quick.tabs.isEmpty)
    XCTAssertTrue(quick.isGrayedOut)
    XCTAssertTrue(library.currentWorkspace === work)
    XCTAssertTrue(work.primaryTab === b)
  }

  /// Q pressed in window A while window B showed an empty Quick: B comes forward with the New Page; Esc closes Quick in
  /// B (back where B came from) and brings A forward again.
  func testEscAfterQFromAnotherWindowBringsThatWindowBack() throws {
    let quick = actions.ensureQuick()
    let work = Fixture.workspace("Work", in: library)
    let a = Fixture.tab("https://a.example", in: home)
    let b = Fixture.tab("https://b.example", in: work)
    actions.goToTab(b)
    actions.goToWorkspace(quick)    // window B: Work, then Quick
    XCTAssertTrue(quick.liveState.cameFrom?.workspace === work)
    library.currentWorkspace = home // window A in front, B behind on Quick
    library.otherWindowsWorkspaces = [quick]
    actions.goToTab(a)
    let page = try XCTUnwrap(actions.openQuick())
    XCTAssertTrue(page.liveState.quickSource?.workspace === home)
    XCTAssertTrue(library.currentWorkspace === quick, "B came forward")
    library.otherWindowsWorkspaces = [home]
    actions.discardNewPage(page)
    XCTAssertTrue(quick.tabs.isEmpty)
    XCTAssertTrue(library.currentWorkspace === home, "A in front again, on its workspace")
  }

  /// The same with an unused Side New Page in Quick too: Esc takes both away, and the way back goes with the last one:
  /// A comes forward again once Quick is empty.
  func testEscAfterQFromAnotherWindowWithASideNewPageBringsThatWindowBack() throws {
    let quick = actions.ensureQuick()
    let work = Fixture.workspace("Work", in: library)
    let a = Fixture.tab("https://a.example", in: home)
    let b = Fixture.tab("https://b.example", in: work)
    actions.goToTab(b)
    actions.goToWorkspace(quick)
    let side = try XCTUnwrap(actions.newPage(inSide: true, in: quick, openCommandBar: false))
    XCTAssertTrue(side.workspace === quick && side.isFreshNewPage)
    library.currentWorkspace = home
    library.otherWindowsWorkspaces = [quick]
    actions.goToTab(a)
    let page = try XCTUnwrap(actions.openQuick())
    XCTAssertTrue(library.currentWorkspace === quick)
    library.otherWindowsWorkspaces = [home]
    actions.discardNewPage(page)
    XCTAssertTrue(side.liveState.quickSource?.workspace === home, "the Side New Page carries the way back")
    actions.discardNewPage(side)
    XCTAssertTrue(quick.tabs.isEmpty)
    XCTAssertTrue(library.currentWorkspace === home, "A in front again")
  }

  /// Q pressed in Quick: Esc stays in Quick, on the page it showed.
  func testQPressedInQuickThenEscStaysInQuickOnItsPage() throws {
    let quick = actions.ensureQuick()
    let kept = Fixture.tab("https://kept.example", in: quick)
    actions.goToTab(kept)
    XCTAssertTrue(library.currentWorkspace === quick)
    let page = try XCTUnwrap(actions.openQuick())
    XCTAssertNil(page.liveState.quickSource, "no source: Q was pressed in Quick")
    actions.discardNewPage(page)
    XCTAssertTrue(library.currentWorkspace === quick)
    XCTAssertTrue(quick.primaryTab === kept)
    XCTAssertEqual(quick.tabs, [kept])
  }

  /// Q, then a page copied into Side from its bar (⌘⇧⏎): Q's New Page doesn't stay in Main, Main goes back to the Quick
  /// page it showed. With no other Quick page for Main, the New Page stays. The same for ⌘T's New
  /// Page in another workspace.
  func testAPagePickedIntoSideFromQsBarDropsQsNewPage() throws {
    let quick = actions.ensureQuick()
    let kept = Fixture.tab("https://kept.example", in: quick)
    let a = Fixture.tab("https://a.example", in: home)
    actions.goToTab(kept)
    actions.goToTab(a)
    let page = try XCTUnwrap(actions.openQuick())
    let copy = try XCTUnwrap(actions.duplicateTab(kept, in: quick, switchToTab: true, openInSide: true))
    XCTAssertTrue(quick.primaryTab === page && quick.secondaryTab === copy)
    actions.dropNewPageAfterSidePick(page, sideBefore: nil)
    XCTAssertTrue(library.currentWorkspace === quick)
    XCTAssertTrue(quick.primaryTab === kept, "Main back on Quick's page, not the New Page")
    XCTAssertTrue(quick.secondaryTab === copy)
    XCTAssertEqual(quick.liveState.focusedOn, .secondary, "the keyboard stays on the copy")
    XCTAssertFalse(quick.tabs.contains(page))
    XCTAssertTrue(effects.undoStack.isEmpty)

    // Nothing else for Main in Quick: the New Page stays rather than an empty pane.
    actions.removeTab(kept, canUndo: false)
    let again = try XCTUnwrap(actions.openQuick())
    let other = try XCTUnwrap(actions.duplicateTab(a, in: quick, switchToTab: true, openInSide: true))
    actions.dropNewPageAfterSidePick(again, sideBefore: copy.id)
    XCTAssertTrue(quick.primaryTab === again && quick.secondaryTab === other)

    // Outside Quick: ⌘T's New Page in Home goes the same way, Main back on the page it showed.
    actions.goToTab(a)
    let homeNewPage = try XCTUnwrap(actions.newPage(openCommandBar: false))
    let homeCopy = try XCTUnwrap(actions.duplicateTab(a, in: home, switchToTab: true, openInSide: true))
    actions.dropNewPageAfterSidePick(homeNewPage, sideBefore: homeCopy.id)
    XCTAssertTrue(home.primaryTab === homeNewPage, "Side shows what it showed as the bar opened: the pick put nothing there")
    actions.dropNewPageAfterSidePick(homeNewPage, sideBefore: nil)
    XCTAssertTrue(home.primaryTab === a && home.secondaryTab === homeCopy)
    XCTAssertFalse(home.tabs.contains(homeNewPage))
    XCTAssertEqual(home.liveState.focusedOn, .secondary)

    // ⇧⏎ on the page Main showed before the New Page moves it to Side: Main takes the workspace's other page, never
    // shown yet, as Esc's successor would, not the New Page.
    let work = Fixture.workspace("Work", in: library)
    let shown = Fixture.tab("https://shown.example", in: work)
    let unseen = Fixture.tab("https://unseen.example", in: work)
    actions.goToTab(shown)
    let workNewPage = try XCTUnwrap(actions.newPage(openCommandBar: false))
    actions.toggleTabInSideView(shown)
    XCTAssertTrue(work.primaryTab === workNewPage && work.secondaryTab === shown)
    actions.dropNewPageAfterSidePick(workNewPage, sideBefore: nil)
    XCTAssertTrue(work.primaryTab === unseen && work.secondaryTab === shown)
    XCTAssertFalse(work.tabs.contains(workNewPage))
  }

  /// Q again while Q's New Page waits: that page, not a second one.
  func testQAgainReusesTheUnusedNewPage() throws {
    let a = Fixture.tab("https://a.example", in: home)
    actions.goToTab(a)
    let first = try XCTUnwrap(actions.openQuick())
    let again = try XCTUnwrap(actions.openQuick())
    XCTAssertTrue(first === again)
    XCTAssertEqual(library.workspaces.first(where: \.isQuick)?.tabs.filter(\.isNewPage).count, 1)
    XCTAssertTrue(again.liveState.quickSource?.workspace === home, "Q again in Quick keeps the way back")
    actions.discardNewPage(again)
    XCTAssertTrue(library.currentWorkspace === home)
  }

  /// A New Page made in Quick any other way (⌘T) has no source: Esc stays in Quick, on the page it showed.
  func testANewPageMadeInQuickWithoutQHasNoSource() throws {
    let quick = actions.ensureQuick()
    let kept = Fixture.tab("https://kept.example", in: quick)
    actions.goToTab(kept)
    let page = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertNil(page.liveState.quickSource)
    actions.discardNewPage(page)
    XCTAssertTrue(library.currentWorkspace === quick)
    XCTAssertTrue(quick.primaryTab === kept)
  }

  /// ⌘T in an empty Quick, then Esc: its only page went, so Quick closes back to where the window came from.
  func testEscOnTheOnlyNewPageInQuickClosesQuick() throws {
    let quick = actions.ensureQuick()
    actions.goToWorkspace(quick)
    let page = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertTrue(page.workspace === quick)
    actions.discardNewPage(page)
    XCTAssertTrue(quick.tabs.isEmpty)
    XCTAssertTrue(library.currentWorkspace === home)
  }

  // MARK: Nothing locked in Quick

  /// A move into Quick lets go of the pages' locks; its Undo gives them back.
  func testMovingALockedPageIntoQuickLetsGoAndUndoGivesThemBack() {
    let quick = actions.ensureQuick()
    let page = Fixture.tab("https://locked.example/a", in: home)
    let sub = Fixture.tab("https://locked.example/b", in: home, parent: page)
    page.locked = true
    page.lockedURL = page.url
    sub.locked = true

    actions.moveTab(page, to: quick)
    XCTAssertTrue(page.workspace === quick && sub.workspace === quick)
    for moved in [page, sub] {
      XCTAssertFalse(moved.locked)
      XCTAssertNil(moved.lockedURL)
    }

    effects.performUndo()
    XCTAssertTrue(page.workspace === home && sub.workspace === home)
    XCTAssertTrue(page.locked && sub.locked)
    XCTAssertEqual(page.lockedURL, URL(string: "https://locked.example/a"))
  }

  /// Locking is refused in Quick, with or without the Locked section (Classic sidebar).
  func testLockingIsRefusedInQuick() throws {
    let quick = actions.ensureQuick()
    for enabled in [true, false] {
      LockedSection.isEnabled = enabled
      let page = Fixture.tab("https://page\(enabled ? 1 : 2).example", in: quick)
      actions.toggleLock(page, notify: false)
      XCTAssertFalse(page.locked, "Lock, LockedSection.isEnabled \(enabled)")
      XCTAssertEqual(effects.toasts.last?.title, "Lock is off in Quick")
      XCTAssertEqual(effects.toasts.last?.subtitle, BrowserActions.moveOutOfQuickFirst)
      actions.lockTabs([page], locked: true)
      XCTAssertFalse(page.locked, "Lock all, LockedSection.isEnabled \(enabled)")
      actions.applyLock(true, to: page)
      XCTAssertFalse(page.locked, "a drop above the hairline, LockedSection.isEnabled \(enabled)")

      let folder = try XCTUnwrap(actions.createFolder(in: quick, locked: true))
      XCTAssertFalse(folder.isLocked, "a folder made locked in Quick isn't, LockedSection.isEnabled \(enabled)")
      actions.setLocked(true, for: folder)
      actions.applyLock(true, toFolder: folder)
      XCTAssertFalse(folder.isLocked)
      XCTAssertTrue(page.workspace === quick)
    }
  }

  /// Whatever way a page comes in (an Undo, an unpinned applet, another Mac), it lets go; Quick's own repair takes what's
  /// left (a Mac on a build from before Quick), recorded so the other Macs get it.
  func testAPageComingIntoQuickAnyWayLetsGoAndTheRepairGetsRecorded() {
    let quick = actions.ensureQuick()
    let coming = BrowserTab(url: URL(string: "https://coming.example")!, title: "Coming")
    coming.locked = true
    coming.lockedURL = coming.url
    quick.insertIntoTabs(coming, at: 0)
    XCTAssertFalse(coming.locked)
    XCTAssertNil(coming.lockedURL)

    let left = Fixture.tab("https://left.example", in: quick)
    left.locked = true
    let folder = PageFolder(name: "F")
    quick.insertFolder(folder)
    folder.isLocked = true
    _ = library.changeLog.drain()
    XCTAssertTrue(quick.settleQuick())
    XCTAssertFalse(left.locked)
    XCTAssertFalse(folder.isLocked)
    XCTAssertFalse(library.changeLog.drain().tabs.isEmpty, "recorded, so the other Macs get it")
    XCTAssertFalse(quick.settleQuick(), "nothing more to do")
    XCTAssertFalse(home.settleQuick(), "only Quick")
  }

  // MARK: Dew's own

  /// Quick's name, icon, settings and place are Dew's; it isn't archived or deleted (by the direct
  /// actions too, not only the commands).
  func testQuickRefusesEditsProfilesMovesArchiveAndDelete() {
    let quick = actions.ensureQuick()
    let work = actions.createProfile(name: "Work")
    actions.editWorkspace(quick, title: "Inbox", icon: "📥", ownProfile: true, isPrivate: true)
    XCTAssertEqual(quick.title, Workspace.quickTitle)
    XCTAssertEqual(quick.icon, Workspace.quickIcon)
    XCTAssertFalse(quick.isPrivate)
    XCTAssertNil(quick.profileID)
    actions.setProfile(work.id, for: quick)
    XCTAssertNil(quick.profileID)
    XCTAssertTrue(effects.profileChanges.isEmpty, "no page moved profile")

    actions.moveWorkspace(quick, to: 0)
    actions.moveWorkspaceUp(quick)
    XCTAssertTrue(library.workspaces.last === quick, "it keeps its place")

    actions.archiveWorkspace(quick)
    XCTAssertNil(quick.archivedTimestamp)
    actions.deleteWorkspace(quick)
    XCTAssertTrue(library.workspaces.contains(quick))
  }

  /// Quick's last page closed: Quick "closes". It stays, grayed, and the window goes back to the
  /// workspace it showed before Quick, on the page it showed there. Undo brings the page back in Quick and goes there.
  func testClosingQuicksLastPageGoesBackWhereYouWere() {
    let quick = actions.ensureQuick()
    let work = Fixture.workspace("Work", in: library)
    let a = Fixture.tab("https://a.example", in: home)
    let b = Fixture.tab("https://b.example", in: work)
    let other = Fixture.tab("https://other.example", in: work)
    actions.goToTab(a)
    actions.goToTab(b)
    let page = Fixture.tab("https://only.example", in: quick)
    actions.goToTab(page)
    XCTAssertTrue(library.currentWorkspace === quick)
    actions.removeTab(page)
    XCTAssertTrue(quick.tabs.isEmpty)
    XCTAssertTrue(library.workspaces.contains(quick), "Quick stays")
    XCTAssertTrue(quick.isGrayedOut)
    XCTAssertTrue(library.currentWorkspace === work, "back where it came from, not the workspace used before that")
    XCTAssertTrue(work.primaryTab === b, "on the page it showed")
    XCTAssertEqual(work.tabs, [b, other])

    effects.performUndo()
    XCTAssertTrue(library.currentWorkspace === quick)
    XCTAssertTrue(quick.primaryTab === page)
    actions.removeTab(page)
    XCTAssertTrue(library.currentWorkspace === work, "and back again")
  }

  /// Come to Quick by a ⌥[ walk (not chosen), its last page closed: back to the workspace the walk came from, not the
  /// page used last.
  func testClosingQuicksLastPageAfterAWalkGoesBackWhereTheWalkCameFrom() {
    let quick = actions.ensureQuick()
    let work = Fixture.workspace("Work", in: library)
    let page = Fixture.tab("https://only.example", in: quick)
    let a = Fixture.tab("https://a.example", in: home)
    let b = Fixture.tab("https://b.example", in: work)
    actions.goToTab(page)
    actions.goToTab(a)
    actions.goToTab(b)
    actions.goToPreviousLastAccessedTab(from: b)
    XCTAssertTrue(library.currentWorkspace === home)
    actions.goToPreviousLastAccessedTab(from: a)
    XCTAssertTrue(library.currentWorkspace === quick)
    actions.voluntaryChange = false
    actions.removeTab(page)
    XCTAssertTrue(quick.tabs.isEmpty)
    XCTAssertTrue(library.currentWorkspace === home, "where the walk came from, not the page used last")
    XCTAssertTrue(home.primaryTab === a)
  }

  /// Come to Quick by a ⌥[ walk, its last page moved to another workspace: the window follows the page there.
  func testMovingQuicksLastPageAfterAWalkFollowsThePage() {
    let quick = actions.ensureQuick()
    let work = Fixture.workspace("Work", in: library)
    let page = Fixture.tab("https://only.example", in: quick)
    let a = Fixture.tab("https://a.example", in: home)
    let b = Fixture.tab("https://b.example", in: work)
    actions.goToTab(page)
    actions.goToTab(a)
    actions.goToTab(b)
    actions.goToPreviousLastAccessedTab(from: b)
    actions.goToPreviousLastAccessedTab(from: a)
    XCTAssertTrue(library.currentWorkspace === quick)
    actions.voluntaryChange = false
    actions.moveTab(page, to: work)
    XCTAssertTrue(page.workspace === work)
    XCTAssertTrue(library.currentWorkspace === work, "the window follows the page")
    XCTAssertTrue(work.primaryTab === page)
  }

  /// Not the last page: the window stays in Quick, on its next page.
  func testClosingAPageWithOthersLeftStaysInQuick() {
    let quick = actions.ensureQuick()
    let one = Fixture.tab("https://one.example", in: quick)
    let two = Fixture.tab("https://two.example", in: quick)
    actions.goToTab(one)
    actions.removeTab(one)
    XCTAssertTrue(library.currentWorkspace === quick)
    XCTAssertTrue(quick.primaryTab === two)
  }

  /// The workspace Quick was come to from went since: the workspace used last in this window.
  func testClosingQuicksLastPageWhenWhereYouCameFromWentGoesToTheLastUsed() {
    let quick = actions.ensureQuick()
    let work = Fixture.workspace("Work", in: library)
    actions.goToWorkspace(work)
    actions.goToWorkspace(home)
    actions.goToWorkspace(work)
    let page = Fixture.tab("https://only.example", in: quick)
    actions.goToTab(page)
    actions.deleteWorkspace(work, undoable: false, userInitiated: false)
    XCTAssertTrue(library.currentWorkspace === quick)
    actions.removeTab(page)
    XCTAssertTrue(library.currentWorkspace === home)
    XCTAssertTrue(library.workspaces.contains(quick))
  }

  /// Quick opened with nowhere to go back to (the app started on it): the workspace used last, and Quick, emptied,
  /// still never goes, also once the window leaves it.
  func testQuickStaysWhenItsLastPageClosesWithNowhereRemembered() {
    let quick = actions.ensureQuick()
    actions.goToWorkspace(Fixture.workspace("Work", in: library))
    actions.goToWorkspace(home)
    let page = Fixture.tab("https://only.example", in: quick)
    library.currentWorkspace = quick
    quick.primaryTab = page
    actions.noteNavigation(in: quick)
    actions.removeTab(page)
    XCTAssertTrue(quick.tabs.isEmpty)
    XCTAssertTrue(library.workspaces.contains(quick))
    XCTAssertTrue(library.currentWorkspace === home)
    actions.windowDidLeave(quick)
    XCTAssertTrue(library.workspaces.contains(quick))
  }

  /// A page closed in Quick while the window shows another workspace (Dew Agent, `dew tab close`): the window stays put.
  func testClosingQuicksLastPageFromElsewhereLeavesTheWindowAlone() {
    let quick = actions.ensureQuick()
    let work = Fixture.workspace("Work", in: library)
    let page = Fixture.tab("https://only.example", in: quick)
    actions.goToWorkspace(work)
    actions.removeTab(page, userInitiated: false)
    XCTAssertTrue(library.currentWorkspace === work)
    XCTAssertTrue(quick.tabs.isEmpty)
  }

  /// The person's last workspace deleted: Quick, and no Home is made.
  func testDeletingTheLastRegularWorkspaceLandsOnQuick() {
    let quick = actions.ensureQuick()
    actions.goToWorkspace(home)
    actions.deleteWorkspace(home, undoable: false, userInitiated: false)
    XCTAssertTrue(library.currentWorkspace === quick)
    XCTAssertTrue(actions.ensureWorkspaceExists() === quick)
    library.currentWorkspace = nil
    XCTAssertTrue(actions.ensureWorkspaceExists() === quick)
    XCTAssertEqual(library.workspaces.map(\.id), [quick.id], "no Home made")
  }

  /// Another Mac's Quick record: its order and pinned extensions are taken (two Macs then agree, not sending it back and
  /// forth), and only a field that's Dew's (its name here) gets this Mac's record back.
  func testAnotherMacsQuickRecordIsTakenForItsOrderAndSentBackOnlyForDewsFields() {
    let quick = actions.ensureQuick()
    let applier = LiveSyncApplier(sources: LiveSyncSources(library: library))
    let key = LiveRecordKey(LiveSyncRecords.workspace, Workspace.quickWorkspaceId.uuidString)
    var fields = LiveSyncRecords.workspaceRecord(quick, in: library) ?? [:]
    fields["order"] = .number(quick.sortKey + 7)
    let (_, ordered) = applier.apply(LiveApplyPlan(upserts: [key: fields]))
    XCTAssertTrue(ordered.republish.isEmpty, "the same Quick, in another order: nothing goes back")
    XCTAssertEqual(LiveSyncRecords.workspaceRecord(quick, in: library)?["order"], fields["order"])
    fields["title"] = .string("Renamed")
    let (_, renamed) = applier.apply(LiveApplyPlan(upserts: [key: fields]))
    XCTAssertEqual(renamed.republish, [Workspace.quickWorkspaceId])
    XCTAssertEqual(quick.title, Workspace.quickTitle)
    XCTAssertTrue(library.workspaces.last === quick)
  }

  // MARK: "+" and Move › Create new workspace

  /// A workspace made for pages is an ordinary one named for the first page's site.
  func testAWorkspaceMadeForPagesIsAnOrdinaryOneNamedForTheSite() {
    let a = Fixture.tab("https://www.github.com/x/pull/1", title: "PR", in: home)
    let b = Fixture.tab("https://figma.com/file", title: "Figma", in: home)
    let made = actions.createWorkspace(movingIn: [a, b])
    XCTAssertEqual(made.title, "github.com")
    XCTAssertFalse(made.closesWhenEmpty || made.isSpecial || made.isPrivate)
    XCTAssertEqual(made.tabs, [a, b])
    XCTAssertTrue(library.currentWorkspace === made)
    XCTAssertTrue(made.primaryTab === a)
    let quick = actions.ensureQuick()
    let order = library.workspaces.map(\.displayTitle)
    XCTAssertTrue(library.workspaces.contains(made), "made is open: \(order)")
    XCTAssertLessThan(library.workspaces.firstIndex(of: made) ?? .max, library.workspaces.firstIndex(of: quick) ?? .min, "before Quick: \(order)")
    XCTAssertEqual(effects.undoStack.map { $0.stack }, [false, true], "one Undo for both moves")
    effects.performUndo()
    XCTAssertEqual(home.tabs, [a, b])
    XCTAssertTrue(library.workspaces.contains(made), "emptied, it stays")
  }

  // MARK: Stepping past it

  /// ⌘↓ / ⌘↑ (and the row's swipes, which step through the same list) pass over an empty Quick as if it were closed
  /// (2026-11-17); one with pages is stepped onto like any workspace, and a window on an empty Quick steps away.
  /// Its tile and ⌘ number stay.
  func testNextAndPreviousSkipAnEmptyQuick() {
    let work = actions.createWorkspace(title: "Work", icon: "💼", goTo: false)
    let quick = actions.ensureQuick()
    XCTAssertTrue(quick.isGrayedOut)
    XCTAssertTrue(library.visibleWorkspacesInThisWindow.contains(quick), "its tile stays")
    XCTAssertFalse(library.steppableWorkspacesInThisWindow.contains(quick))
    for _ in 0..<(2 * library.workspaces.count) {
      actions.goToNextWorkspace()
      XCTAssertFalse(library.currentWorkspace === quick, "⌘↓ never lands on an empty Quick")
    }
    for _ in 0..<(2 * library.workspaces.count) {
      actions.goToPreviousWorkspace()
      XCTAssertFalse(library.currentWorkspace === quick, "⌘↑ never lands on an empty Quick")
    }
    actions.goToWorkspace(number: 3)
    XCTAssertTrue(library.currentWorkspace === quick, "its ⌘ number still goes there")
    XCTAssertTrue(library.steppableWorkspacesInThisWindow.contains(quick), "the window on it keeps its place")
    actions.goToNextWorkspace()
    XCTAssertFalse(library.currentWorkspace === quick, "and steps away")
    actions.goToWorkspace(quick)
    actions.goToPreviousWorkspace()
    XCTAssertTrue(library.currentWorkspace === work, "back up from it too")

    let page = Fixture.tab("https://kept.example", in: quick)
    actions.goToWorkspace(home)
    XCTAssertTrue(library.steppableWorkspacesInThisWindow.contains(quick))
    var landed = false
    for _ in 0..<library.workspaces.count where !landed {
      actions.goToNextWorkspace()
      landed = library.currentWorkspace === quick
    }
    XCTAssertTrue(landed, "Quick with pages is stepped onto")
    XCTAssertTrue(quick.primaryTab === page, "on its page, with no New Page made")
    XCTAssertEqual(quick.tabs, [page])
  }

  /// Last accessed with nothing used before (where a window goes when its workspace goes away) still steps onto an
  /// empty Quick: skipping it is only for ⌘↓ / ⌘↑ and swipes.
  func testLastAccessedWithNothingUsedStillStepsOntoAnEmptyQuick() {
    let work = actions.createWorkspace(title: "Work", icon: "💼", goTo: false)
    let quick = actions.ensureQuick()
    library.currentWorkspace = work
    library.workspaces.forEach { $0.liveState.lastAccessed = nil }
    XCTAssertTrue(quick.isGrayedOut)
    actions.goToLastAccessedWorkspace()
    XCTAssertTrue(library.currentWorkspace === quick, "the next one in the window, Quick, as before")
  }

  // MARK: Numbers and ids

  /// ⌘1…⌘9: Dew's own after the person's, so no regular workspace's number moves.
  func testNumbersOfRegularWorkspacesDontMoveWithQuick() {
    let work = actions.createWorkspace(title: "Work", icon: "💼", goTo: false)
    let play = actions.createWorkspace(title: "Play", icon: "🎲", goTo: false)
    let shared = actions.ensureSharedWithMe()
    Fixture.tab("https://shared.example", in: shared)
    let quick = actions.ensureQuick()
    for (number, expected) in [(1, home!), (2, work), (3, play), (4, quick), (5, shared)] {
      actions.goToWorkspace(number: number)
      XCTAssertTrue(library.currentWorkspace === expected, "⌘\(number)")
    }
  }

  /// Q's id before Quick was one inbox is read as `goToQuick` wherever an id comes in (a saved or synced remap, `dew
  /// shortcuts`).
  func testTheOldQIdIsAnAliasOfGoToQuick() throws {
    XCTAssertEqual(CommandID("createEphemeralWorkspace"), .goToQuick)
    XCTAssertEqual(CommandID(rawValue: "createEphemeralWorkspace"), .goToQuick)
    let literal: CommandID = "createEphemeralWorkspace"
    XCTAssertEqual(literal, .goToQuick)
    XCTAssertEqual(CommandID.goToQuick.rawValue, "goToQuick")
    let decoded = try JSONDecoder().decode([CommandID].self, from: Data(#"["createEphemeralWorkspace", "createWorkspace"]"#.utf8))
    XCTAssertEqual(decoded, [.goToQuick, .createWorkspace])
    XCTAssertTrue(CommandID.opensCommandBar.contains(.goToQuick))
  }
}
