import XCTest
@testable import DewCore

/// Quick, the one inbox: one fixed workspace, Dew's own, last; Q goes there and Esc stays on its
/// last page, or closes it back where the window was when it's empty;
/// nothing in it is pinned; its name, icon, profile and place are Dew's; it never goes.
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
    PinnedSection.isEnabled = true
  }

  // MARK: One Quick, first of Dew's own

  func testEnsureQuickMakesOneVisibleJunkDrawer() {
    let quick = actions.ensureQuick()
    XCTAssertTrue(actions.ensureQuick() === quick)
    XCTAssertTrue(library.ensureQuick() === quick)
    XCTAssertEqual(library.workspaces.filter(\.isQuick).count, 1)
    XCTAssertEqual(quick.id, Workspace.quickWorkspaceId)
    XCTAssertEqual(quick.title, Workspace.quickTitle)
    XCTAssertEqual(quick.icon, Workspace.quickIcon)

    let work = actions.createWorkspace(title: "Work", icon: "💼", goTo: false)
    XCTAssertEqual(library.workspaces.map(\.id), [home.id, work.id, quick.id])
    XCTAssertTrue(quick.isSpecial)
    XCTAssertTrue(library.visibleWorkspaces.contains(quick), "in the sidebar, empty and in no window")
    XCTAssertTrue(quick.isGrayedOut, "grayed out while empty")
    Fixture.tab("https://a.example", in: quick)
    XCTAssertFalse(quick.isGrayedOut)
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

  // MARK: Nothing pinned in Quick

  /// A move into Quick lets go of the pages' locks; its Undo gives them back.
  func testMovingAPinnedPageIntoQuickLetsGoAndUndoGivesThemBack() {
    let quick = actions.ensureQuick()
    let page = Fixture.tab("https://locked.example/a", in: home)
    let sub = Fixture.tab("https://locked.example/b", in: home, parent: page)
    page.pinned = true
    page.pinnedURL = page.url
    sub.pinned = true

    actions.moveTab(page, to: quick)
    XCTAssertTrue(page.workspace === quick && sub.workspace === quick)
    for moved in [page, sub] {
      XCTAssertFalse(moved.pinned)
      XCTAssertNil(moved.pinnedURL)
    }

    effects.performUndo()
    XCTAssertTrue(page.workspace === home && sub.workspace === home)
    XCTAssertTrue(page.pinned && sub.pinned)
    XCTAssertEqual(page.pinnedURL, URL(string: "https://locked.example/a"))
  }

  /// Locking is refused in Quick, with or without the Pinned section (Classic sidebar).
  func testPinningIsRefusedInQuick() throws {
    let quick = actions.ensureQuick()
    for enabled in [true, false] {
      PinnedSection.isEnabled = enabled
      let page = Fixture.tab("https://page\(enabled ? 1 : 2).example", in: quick)
      actions.togglePin(page, notify: false)
      XCTAssertFalse(page.pinned, "Lock, LockedSection.isEnabled \(enabled)")
      XCTAssertEqual(effects.toasts.last?.title, "Pinning is off in \(Workspace.quickTitle)")
      XCTAssertEqual(effects.toasts.last?.subtitle, BrowserActions.moveOutOfQuickFirst)
      actions.pinTabs([page], pinned: true)
      XCTAssertFalse(page.pinned, "Lock all, LockedSection.isEnabled \(enabled)")
      actions.applyPin(true, to: page)
      XCTAssertFalse(page.pinned, "a drop above the hairline, LockedSection.isEnabled \(enabled)")

      let folder = try XCTUnwrap(actions.createFolder(in: quick, pinned: true))
      XCTAssertFalse(folder.isPinned, "a folder made locked in Quick isn't, LockedSection.isEnabled \(enabled)")
      actions.setPinned(true, for: folder)
      actions.applyPin(true, toFolder: folder)
      XCTAssertFalse(folder.isPinned)
      XCTAssertTrue(page.workspace === quick)
    }
  }

  /// Whatever way a page comes in (an Undo, an unpinned favorite, another Mac), it lets go; Quick's own repair takes what's
  /// left (a Mac on a build from before Quick), recorded so the other Macs get it.
  func testAPageComingIntoQuickAnyWayLetsGoAndTheRepairGetsRecorded() {
    let quick = actions.ensureQuick()
    let coming = BrowserTab(url: URL(string: "https://coming.example")!, title: "Coming")
    coming.pinned = true
    coming.pinnedURL = coming.url
    quick.insertIntoTabs(coming, at: 0)
    XCTAssertFalse(coming.pinned)
    XCTAssertNil(coming.pinnedURL)

    let left = Fixture.tab("https://left.example", in: quick)
    left.pinned = true
    let folder = PageFolder(name: "F")
    quick.insertFolder(folder)
    folder.isPinned = true
    _ = library.changeLog.drain()
    XCTAssertTrue(quick.settleQuick())
    XCTAssertFalse(left.pinned)
    XCTAssertFalse(folder.isPinned)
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
  /// forth); `title` and `icon` differences across builds never ping-pong, while Dew's structural fields (such as
  /// `incognito`) get this Mac's record back.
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
    XCTAssertTrue(renamed.republish.isEmpty, "title differences across builds must not ping-pong")
    XCTAssertEqual(quick.title, Workspace.quickTitle)
    fields["incognito"] = .bool(true)
    let (_, invalid) = applier.apply(LiveApplyPlan(upserts: [key: fields]))
    XCTAssertEqual(invalid.republish, [Workspace.quickWorkspaceId])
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

  /// ⌘↓ / ⌘↑ and the row's swipes step through one list, every workspace with a tile, Dew's own too: an empty Quick, an
  /// idle Agent hub. The swipes and ⌘ arrows always follow each other, and a grayed Quick or Agents isn't passed over.
  func testNextAndPreviousStepOntoDewsOwnWorkspaces() {
    let work = actions.createWorkspace(title: "Work", icon: "💼", goTo: false)
    let quick = actions.ensureQuick()
    let agents = actions.ensureAgents()
    XCTAssertTrue(quick.isGrayedOut && agents.isGrayedOut, "an empty Quick, an idle Agents")
    library.currentWorkspace = home
    var down: [Workspace] = []
    for _ in 0..<4 { actions.goToNextWorkspace(); down.append(library.currentWorkspace!) }
    XCTAssertEqual(down.map(\.id), [work, quick, agents, home].map(\.id), "⌘↓ wraps after Agent hub")
    XCTAssertTrue(quick.tabs.isEmpty, "passing through Quick makes no page")
    var up: [Workspace] = []
    for _ in 0..<4 { actions.goToPreviousWorkspace(); up.append(library.currentWorkspace!) }
    XCTAssertEqual(up.map(\.id), [agents, quick, work, home].map(\.id), "⌘↑ the other way")
  }

  /// Last accessed with nothing used before (where a window goes when its workspace goes away) steps onto an empty
  /// Quick, as ⌘↓ does.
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
    let quick = actions.ensureQuick()
    let agents = actions.ensureAgents()
    for (number, expected) in [(1, home!), (2, work), (3, play), (4, quick), (5, agents)] {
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

  // MARK: When switching workspaces = New page

  /// Default (`.lastVisited`) lands on the destination workspace's last visited page without opening a New Page.
  /// With `.newPage`, switching lands on a fresh New Page with its command bar without activating the last visited
  /// page; Esc stays in that workspace (never returning to the previous workspace as Quick does) and loads that page.
  func testWorkspaceSwitchLandingNewPageAndEscRestoresLastVisitedInPlace() throws {
    let work = actions.createWorkspace(title: "Work", icon: "💼", goTo: false)
    let homePage = Fixture.tab("https://home.example", in: home)
    let older = Fixture.tab("https://older.example", in: work)
    let kept = Fixture.tab("https://kept.example", in: work)
    actions.goToTab(older)
    actions.goToTab(kept)
    actions.goToTab(homePage)
    XCTAssertEqual(actions.preferences.workspaceSwitchLanding, .lastVisited)

    // Default: lands directly on `kept`, no New Page.
    actions.goToWorkspace(work)
    XCTAssertTrue(library.currentWorkspace === work)
    XCTAssertTrue(work.primaryTab === kept)
    XCTAssertFalse(work.tabs.contains(where: \.isFreshNewPage))
    XCTAssertEqual(effects.newPageCommandBarRequests, [])

    actions.goToWorkspace(home)
    actions.preferences.workspaceSwitchLanding = .newPage
    let activatedBefore = effects.activated.count

    // Switch to Work: lands on a fresh New Page without activating `kept`.
    actions.goToWorkspace(work)
    XCTAssertTrue(library.currentWorkspace === work)
    let fresh = try XCTUnwrap(work.primaryTab)
    XCTAssertTrue(fresh.isFreshNewPage, "lands on a fresh New Page")
    XCTAssertNil(fresh.liveState.quickSource, "never carries Quick's return-to-previous-workspace source")
    XCTAssertEqual(effects.newPageCommandBarRequests, [false], "opens the New Page's search")
    XCTAssertFalse(effects.activated.dropFirst(activatedBefore).contains { $0 === kept },
                   "last visited page is not activated until Esc")

    // Esc: stays in Work, prunes the unused New Page, and activates `kept`.
    actions.discardNewPage(fresh)
    XCTAssertTrue(library.currentWorkspace === work, "stays in the destination workspace")
    XCTAssertTrue(work.primaryTab === kept, "restores the last visited page")
    XCTAssertEqual(work.tabs, [older, kept], "unused New Page is pruned")
    XCTAssertTrue(effects.activated.last === kept, "last visited page activates on Esc")
  }

  /// Switching away from a workspace that landed on a New Page without pressing Esc prunes the unused New Page and
  /// restores that workspace's last visited page silently (never activating it).
  func testSwitchingAwayWithoutEscRestoresPreviousWorkspacesLastVisitedSilently() throws {
    let work = actions.createWorkspace(title: "Work", icon: "💼", goTo: false)
    let play = actions.createWorkspace(title: "Play", icon: "🎲", goTo: false)
    let homePage = Fixture.tab("https://home.example", in: home)
    let workPage = Fixture.tab("https://work.example", in: work)
    let playPage = Fixture.tab("https://play.example", in: play)
    actions.goToTab(workPage)
    actions.goToTab(playPage)
    actions.goToTab(homePage)

    actions.preferences.workspaceSwitchLanding = .newPage
    let activatedBefore = effects.activated.count
    actions.goToNextWorkspace() // Home -> Work
    XCTAssertTrue(library.currentWorkspace === work)
    XCTAssertTrue(work.primaryTab?.isFreshNewPage == true)

    actions.goToNextWorkspace() // Work -> Play without Esc
    XCTAssertTrue(library.currentWorkspace === play)
    XCTAssertTrue(play.primaryTab?.isFreshNewPage == true)
    XCTAssertTrue(work.primaryTab === workPage, "Work's last visited page is restored")
    XCTAssertFalse(work.tabs.contains(where: \.isFreshNewPage), "Work's unused New Page is pruned")
    XCTAssertFalse(effects.activated.dropFirst(activatedBefore).contains { $0 === workPage },
                   "Work's page was never activated while passing through")
  }

  /// With "Allow multiple empty pages" on, a New Page Dew opens on the way (a workspace switch landing on one, Q's) still
  /// goes when it's left unused and Esc still goes back; one the person asked for stays, and is landed on again.
  func testPagesThatOpenByThemselvesStillGoWithMultipleEmptyPagesOn() throws {
    let work = actions.createWorkspace(title: "Work", icon: "💼", goTo: false)
    let homePage = Fixture.tab("https://home.example", in: home)
    let workPage = Fixture.tab("https://work.example", in: work)
    actions.goToTab(workPage)
    actions.goToTab(homePage)
    actions.preferences.multipleEmptyPages = true
    actions.preferences.workspaceSwitchLanding = .newPage

    actions.goToWorkspace(work)
    XCTAssertTrue(work.primaryTab?.isFreshNewPage == true)
    actions.goToWorkspace(home, opensNewPage: false)
    XCTAssertEqual(work.tabs, [workPage], "passing through leaves none behind")

    // ⌘T on the page landed on: both are the person's now.
    actions.goToWorkspace(work)
    let asked = try XCTUnwrap(actions.newPage(openCommandBar: false))
    actions.goToWorkspace(home, opensNewPage: false)
    XCTAssertEqual(work.tabs.filter(\.isFreshNewPage).count, 2)
    actions.goToWorkspace(work)
    XCTAssertTrue(work.primaryTab === asked, "an empty page shown there already is the one landed on")
    XCTAssertEqual(work.tabs.filter(\.isFreshNewPage).count, 2)
    actions.goToWorkspace(home, opensNewPage: false)

    let quick = actions.ensureQuick()
    let page = try XCTUnwrap(actions.openQuick())
    XCTAssertTrue(actions.openQuick() === page, "Q again: the one waiting")
    actions.discardNewPage(page)
    XCTAssertTrue(quick.tabs.isEmpty)
    XCTAssertTrue(library.currentWorkspace === home, "Esc goes back where Q was pressed")

    // Something typed in its search: left for another workspace it stays, and Q goes back to it.
    let env = CommandEnvironment(context: PreviewCommandContext.sample(), settingsPersistence: InMemorySettingsPersistence())
    let search = LazySearchModel(env: env, request: LazySearchRequest(createLastTab: true))
    search.searchText = "later"
    let typed = try XCTUnwrap(actions.openQuick())
    typed.liveState.searchModel = search
    actions.goToWorkspace(home, opensNewPage: false)
    XCTAssertEqual(quick.tabs, [typed])
    XCTAssertTrue(actions.openQuick() === typed)
    actions.discardNewPage(typed)
    XCTAssertTrue(quick.tabs.isEmpty, "Esc still gives it up")
    actions.preferences.multipleEmptyPages = false
    let off = try XCTUnwrap(actions.openQuick())
    off.liveState.searchDraft = search.draft
    XCTAssertNil(off.takeSearchDraft(), "the switch off: no text comes back")
    off.liveState.searchModel = search
    actions.goToWorkspace(home, opensNewPage: false)
    XCTAssertTrue(quick.tabs.isEmpty, "and the page goes, as ever")
  }

  /// Empty workspace, attached side page, and excluded transitions (`goToTab`, Agents, Playground, other window,
  /// `openQuick`, `createWorkspace`, same workspace) all behave cleanly under `.newPage`.
  func testWorkspaceSwitchLandingEdgeCases() throws {
    let work = actions.createWorkspace(title: "Work", icon: "💼", goTo: false)
    let empty = actions.createWorkspace(title: "Empty", icon: "📭", goTo: false)
    let agents = actions.ensureAgents()
    let homePage = Fixture.tab("https://home.example", in: home)
    let workMain = Fixture.tab("https://work.example", in: work)
    let workSide = Fixture.tab("https://side.example", in: work)
    actions.goToTab(workMain)
    XCTAssertTrue(actions.attach(workSide, to: workMain))
    XCTAssertTrue(work.secondaryTab === workSide)
    actions.goToTab(homePage)

    actions.preferences.workspaceSwitchLanding = .newPage
    let barCountBefore = effects.newPageCommandBarRequests.count

    // Attached side page stays hidden on the New Page and returns when Esc restores its main page.
    actions.goToWorkspace(work)
    let fresh = try XCTUnwrap(work.primaryTab)
    XCTAssertTrue(fresh.isFreshNewPage)
    XCTAssertNil(work.secondaryTab, "attached side page is not shown beside the fresh New Page")
    actions.discardNewPage(fresh)
    XCTAssertTrue(work.primaryTab === workMain)
    XCTAssertTrue(work.secondaryTab === workSide, "attached side page returns with its main page on Esc")

    // Switching to an empty workspace creates a fresh New Page and stays in that workspace.
    actions.goToWorkspace(empty)
    XCTAssertTrue(library.currentWorkspace === empty)
    XCTAssertTrue(empty.primaryTab?.isFreshNewPage == true)

    // Re-selecting the current workspace does not open a second bar.
    let beforeSame = effects.newPageCommandBarRequests.count
    actions.goToWorkspace(empty)
    XCTAssertEqual(effects.newPageCommandBarRequests.count, beforeSame)

    // Agents hub never opens a browser New Page.
    let beforeAgents = effects.newPageCommandBarRequests.count
    actions.goToWorkspace(agents)
    XCTAssertTrue(library.currentWorkspace === agents)
    XCTAssertFalse(agents.tabs.contains(where: \.isFreshNewPage))
    XCTAssertEqual(effects.newPageCommandBarRequests.count, beforeAgents)

    // Stepping into Quick (Junk drawer) preserves Quick's existing landing behavior without creating a New Page.
    let quick = actions.ensureQuick()
    let quickTab = Fixture.tab("https://quick.example", in: quick)
    quick.primaryTab = quickTab
    let beforeQuickStep = effects.newPageCommandBarRequests.count
    actions.goToWorkspace(quick)
    XCTAssertTrue(library.currentWorkspace === quick)
    XCTAssertTrue(quick.primaryTab === quickTab)
    XCTAssertFalse(quick.tabs.contains(where: \.isFreshNewPage))
    XCTAssertEqual(effects.newPageCommandBarRequests.count, beforeQuickStep)

    // Jumping directly to a page in another workspace (`goToTab`) lands on that page, not a New Page.
    let beforeGoToTab = effects.newPageCommandBarRequests.count
    actions.goToTab(homePage)
    XCTAssertTrue(library.currentWorkspace === home)
    XCTAssertTrue(home.primaryTab === homePage)
    XCTAssertEqual(effects.newPageCommandBarRequests.count, beforeGoToTab)

    // CLI/automation next/previous (`opensNewPage: false`) land on the destination's last visited page without a New Page.
    let beforeStepOptOut = effects.newPageCommandBarRequests.count
    actions.goToNextWorkspace(opensNewPage: false)
    XCTAssertTrue(library.currentWorkspace === work)
    XCTAssertTrue(work.primaryTab === workMain)
    XCTAssertFalse(work.tabs.contains(where: \.isFreshNewPage))
    actions.goToPreviousWorkspace(opensNewPage: false)
    XCTAssertTrue(library.currentWorkspace === home)
    XCTAssertTrue(home.primaryTab === homePage)
    XCTAssertEqual(effects.newPageCommandBarRequests.count, beforeStepOptOut)

    // Quick (`openQuick`) still sets `quickSource` and does not double-open a bar.
    let beforeQuick = effects.newPageCommandBarRequests.count
    let quickPage = try XCTUnwrap(actions.openQuick())
    XCTAssertTrue(quickPage.liveState.quickSource?.workspace === home)
    XCTAssertEqual(effects.newPageCommandBarRequests.count, beforeQuick, "openQuick leaves presenting the bar to its caller")
    XCTAssertGreaterThan(beforeQuick, barCountBefore)

    // A workspace shown in another window comes forward as it is without creating a New Page.
    actions.goToTab(homePage)
    library.otherWindowsWorkspaces = [work]
    let beforeOtherWin = effects.newPageCommandBarRequests.count
    actions.goToWorkspace(work)
    XCTAssertTrue(work.primaryTab === workMain)
    XCTAssertEqual(effects.newPageCommandBarRequests.count, beforeOtherWin)
    library.otherWindowsWorkspaces = []
  }
}
