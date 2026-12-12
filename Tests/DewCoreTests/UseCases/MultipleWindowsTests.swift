import XCTest
@testable import DewCore

/// More browser windows on one session: the library's current workspace is the active window's and
/// `otherWindowsWorkspaces` the other windows'. The app's `BrowserWindows` keeps them and brings forward the window that
/// shows a workspace switched to (`windowStateDidChange`); these tests set them as it does.
@MainActor
final class MultipleWindowsTests: XCTestCase {
  private var library: BrowserLibrary!
  /// The active window's workspace.
  private var a: Workspace!
  /// Another window's.
  private var b: Workspace!
  /// No window's.
  private var c: Workspace!
  private var actions: BrowserActions!
  private var effects: RecordingEffects!

  override func setUp() async throws {
    library = Fixture.library()
    a = Fixture.workspace("A", in: library)
    b = Fixture.workspace("B", in: library)
    c = Fixture.workspace("C", in: library)
    library.currentWorkspace = a
    library.otherWindowsWorkspaces = [b]
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "windows-\(UUID())")!), effects: effects)
  }

  /// A page closed, then its window: with the workspace in no window, the first Undo shows it in a
  /// window again where it was, and the second brings the page back. With it in front already (a new window went to it)
  /// or gone, the window's step has nothing to show: passed over, the same Undo brings the page back.
  func testUndoOfAClosedWindowShowsItsWorkspaceOrPassesOverToItsPage() {
    func undo() -> [String] { actions.undoPassingOver { effects.performUndo() } }
    let frame = CGRect(x: 10, y: 20, width: 800, height: 600)
    let inB = Fixture.tab("https://example.com/b", in: b)
    actions.removeTab(inB)
    actions.registerWindowClosed(on: b, frame: frame)
    XCTAssertEqual(effects.undoScopes.last, UndoScope(workspaces: [b.id]))
    XCTAssertEqual(undo(), ["Window closed"])
    XCTAssertTrue(effects.windowRequests.last?.workspace === b)
    XCTAssertEqual(effects.windowRequests.last?.frame, frame)
    XCTAssertFalse(b.tabs.contains(inB), "one step: the window")
    _ = undo()
    XCTAssertTrue(b.tabs.contains(inB))

    let inA = Fixture.tab("https://example.com/a", in: a)
    actions.removeTab(inA)
    actions.registerWindowClosed(on: a, frame: nil)
    library.currentWorkspace = a  // a new window went to A (B's page coming back went to B)
    XCTAssertEqual(undo().count, 2, "A in front already: passed over")
    XCTAssertTrue(a.tabs.contains(inA), "the page is back with the same Undo")

    let again = Fixture.tab("https://example.com/b2", in: b)
    actions.removeTab(again)
    actions.registerWindowClosed(on: c, frame: nil)
    actions.deleteWorkspace(c, undoable: false)
    XCTAssertEqual(undo().count, 2, "deleted: passed over")
    XCTAssertTrue(b.tabs.contains(again))
    XCTAssertEqual(effects.windowRequests.count, 1, "only B's window was asked for")

    // Two pages closed together (one step), one picked back from Recent Pages since: one Undo brings the other back and
    // stops there; the close before them stays.
    let earlier = Fixture.tab("https://example.com/earlier", in: b)
    let one = Fixture.tab("https://example.com/one", in: b), two = Fixture.tab("https://example.com/two", in: b)
    actions.removeTab(earlier)
    actions.removeTab(one)
    actions.removeTab(two, stackUndo: true)
    XCTAssertTrue(actions.restoreClosedPage(two))
    XCTAssertEqual(undo(), ["Marked as done"])
    XCTAssertTrue(b.tabs.contains(one))
    XCTAssertFalse(b.tabs.contains(earlier), "the close before the batch stays")
    _ = undo()
    XCTAssertEqual(undo(), [], "an empty stack ends it")
  }

  func testTheAppHearsOfEveryChangeOfTheCurrentWorkspaceAndFavorite() {
    var changes = 0
    library.windowStateDidChange = { changes += 1 }
    library.currentWorkspace = c
    XCTAssertEqual(changes, 1)
    library.currentWorkspace = c
    XCTAssertEqual(changes, 1, "the same workspace again is no change")
    let favorite = BrowserTab(url: URL(string: "https://mail.example/"), title: "Mail")
    library.insertFavorite(favorite, in: .shared)
    library.activeFavorite = favorite
    XCTAssertEqual(changes, 2)
    library.activeFavorite = favorite
    XCTAssertEqual(changes, 2)
  }

  /// Picking B in A's window: B's window comes forward (the app's part); A's window still shows A, so nothing is left
  /// behind there as a switch away would (its fresh New Page, its open favorite).
  func testASwitchToAnotherWindowsWorkspaceLeavesThisWindowsWorkspaceAsItIs() {
    let page = actions.newPage(openCommandBar: false)!
    let favorite = BrowserTab(url: URL(string: "https://mail.example/"), title: "Mail")
    library.insertFavorite(favorite, in: .shared)
    actions.goToFavorite(favorite)
    var switched: [Workspace?] = []
    let library = self.library!
    library.windowStateDidChange = { [weak library] in switched.append(library?.currentWorkspace) }
    actions.goToWorkspace(b)
    XCTAssertTrue(library.currentWorkspace === b, "the switch reaches the library: the app activates B's window")
    XCTAssertEqual(switched.count, 1)
    XCTAssertTrue(switched.first! === b)
    XCTAssertTrue(a.tabs.contains(page), "A's fresh New Page stays: its window still shows it")
    XCTAssertTrue(library.activeFavorite === favorite, "the applet isn't closed by the switch (the app gives each window its own)")
    XCTAssertNil(effects.splitScreenOpen, "B's window comes forward with its split screen as it was")
  }

  /// A side page of another window's workspace (Lazy Search, a page back from its mini-window): that window comes forward
  /// first, so the split screen opens there, not in the window the request came from.
  func testASidePageOfAnotherWindowsWorkspaceOpensTheSplitScreenInItsWindow() {
    let side = Fixture.tab("https://side.example", in: b)
    side.displayInSideView = true
    let order = SplitScreenOrder(library: library)
    actions.effects = order
    actions.goToTab(side)
    XCTAssertEqual(order.log, ["open in B"])
    XCTAssertTrue(b.secondaryTab === side)
  }

  func testQuickStaysWhenAnotherWindowComesForward() {
    let page = actions.openQuick()
    let quick = library.workspaces.first(where: \.isQuick)
    XCTAssertNotNil(page)
    XCTAssertTrue(library.currentWorkspace === quick)
    actions.goToWorkspace(b)
    XCTAssertTrue(library.workspaces.contains { $0 === quick }, "Quick is never deleted")
  }

  /// Q while another window shows Quick: that window comes forward, and no second Quick is made.
  func testQWithQuickInAnotherWindowBringsThatWindowForward() {
    let quick = actions.ensureQuick()
    library.otherWindowsWorkspaces = [b, quick]
    let page = actions.openQuick()
    XCTAssertTrue(library.currentWorkspace === quick)
    XCTAssertTrue(page?.workspace === quick)
    XCTAssertEqual(library.workspaces.filter(\.isQuick).count, 1)
    XCTAssertTrue(page?.liveState.quickSource?.workspace === a, "Esc on it goes back to the window Q was pressed in")
  }

  func testASwitchWithinTheWindowStillLeavesTheWorkspace() {
    let page = actions.newPage(openCommandBar: false)!
    actions.goToWorkspace(c)
    XCTAssertTrue(library.currentWorkspace === c)
    XCTAssertFalse(a.tabs.contains(page), "a fresh New Page goes when its window switches away")
    XCTAssertEqual(effects.splitScreenOpen, false, "C has no side page: the split screen closes")
  }

  func testNextAndPreviousStayInTheWindow() {
    actions.goToNextWorkspace()
    XCTAssertTrue(library.currentWorkspace === c, "B is skipped: another window shows it")
    actions.goToNextWorkspace()
    XCTAssertTrue(library.currentWorkspace === a)
    actions.goToPreviousWorkspace()
    XCTAssertTrue(library.currentWorkspace === c)
  }

  func testLastAccessedSkipsAnotherWindowsWorkspace() {
    c.liveState.lastAccessed = Date(timeIntervalSinceNow: -60)
    b.liveState.lastAccessed = Date()
    actions.goToLastAccessedWorkspace()
    XCTAssertTrue(library.currentWorkspace === c, "B was used last, but in its own window")
  }

  func testNumberShortcutsStillReachAnotherWindowsWorkspace() {
    actions.goToWorkspace(number: 2)
    XCTAssertTrue(library.currentWorkspace === b, "⌘2: B's window comes forward")
  }

  func testDeletingTheWorkspaceFallsBackToOneInThisWindow() {
    actions.deleteWorkspace(a, undoable: false, userInitiated: false)
    XCTAssertTrue(library.currentWorkspace === c, "not B: another window shows it")
  }

  func testANewWindowOpensOnTheFirstWorkspaceNoWindowShows() {
    XCTAssertTrue(library.firstWorkspaceInNoWindow === c)
    library.otherWindowsWorkspaces = [b, c]
    XCTAssertNil(library.firstWorkspaceInNoWindow, "every one is shown: the app makes a new one")
    actions.ensureQuick()
    XCTAssertNil(library.firstWorkspaceInNoWindow, "Quick isn't a first free workspace: the app picks it next (`BrowserWindows`)")
  }

  func testAnEmptyJunkDrawerStaysInTheSidebarAcrossWindows() {
    let inbox = library.ensureQuick()
    XCTAssertTrue(library.visibleWorkspaces.contains(inbox), "visible while empty with no window showing it")
    library.otherWindowsWorkspaces = [b, inbox]
    XCTAssertFalse(library.visibleWorkspacesInThisWindow.contains(inbox))
    XCTAssertTrue(library.visibleWorkspaces.contains(inbox))
  }

  /// A window closing leaves its workspace as a switch away does.
  func testAWindowLeavingItsWorkspaceDropsFreshPagesButQuickStays() {
    let quick = actions.ensureQuick()
    let fresh = actions.newPage(in: quick, openCommandBar: false)!
    let kept = Fixture.tab("https://kept.example", in: c)
    let freshInC = actions.newPage(in: c, openCommandBar: false)!
    actions.windowDidLeave(c)
    XCTAssertEqual(c.tabs, [kept], "the fresh New Page goes, the real page stays")
    XCTAssertFalse(c.tabs.contains(freshInC))
    actions.windowDidLeave(quick)
    XCTAssertTrue(library.workspaces.contains(quick), "Quick stays when emptied")
    XCTAssertFalse(library.allTabs.contains(fresh))
  }

  /// A small window opening behind the active one hides its own sidebar, and the active window's stays as it was; each
  /// window's layout comes back as its own, active or not.
  func testEachWindowsLayoutComesBackAsItsOwn() {
    let defaults = UserDefaults(suiteName: "windows-layout-save-\(UUID())")!
    let (a, b) = (UUID(), UUID())
    let active = LayoutState(store: ShellLayoutStore(defaults: defaults, windowID: a))
    active.updateWindowWidth(1400)
    let other = LayoutState(store: ShellLayoutStore(defaults: defaults, windowID: b))
    other.updateWindowWidth(800)
    XCTAssertFalse(other.showLeftPanel, "small: its sidebar hides")
    XCTAssertTrue(LayoutState(store: ShellLayoutStore(defaults: defaults, windowID: a)).showLeftPanel,
                  "the active window's sidebar is still its own")
    let otherAgain = LayoutState(store: ShellLayoutStore(defaults: defaults, windowID: b))
    XCTAssertTrue(otherAgain.isSmallWindow)
    XCTAssertFalse(otherAgain.showLeftPanel, "the other window's is its own")
  }

  /// Free (unload) by hand on another window's pair (its menu acts without making that window active): the main page and
  /// its attached Side page both leave their panes there, so that window shows neither and makes neither again.
  func testUnloadingAPairShownInAnotherWindowLetsGoOfBoth() {
    let main = Fixture.tab("https://example.com/main", in: b)
    let side = Fixture.tab("https://example.com/side", in: b)
    side.displayInSideView = true
    XCTAssertTrue(actions.attach(side, to: main))
    b.primaryTab = main
    b.secondaryTab = side
    actions.unloadByHand([main])
    XCTAssertNil(b.primaryTab)
    XCTAssertNil(b.secondaryTab, "Side let go of the pair's page in that window too")
    XCTAssertTrue(effects.unloaded.contains { $0 === main } && effects.unloaded.contains { $0 === side })
  }

  /// The favorite open in another window (the library holds only the active window's): Free (unload) closes it there
  /// onto no page, as in the active window, and the active window's own favorite stays open.
  func testUnloadingTheFavoriteOpenInAnotherWindowShowsNoPageThere() {
    let under = Fixture.tab("https://example.com/under", in: b)
    b.primaryTab = under
    let mail = BrowserTab(url: URL(string: "https://mail.example/"), title: "Mail")
    let notes = BrowserTab(url: URL(string: "https://notes.example/"), title: "Notes")
    library.insertFavorite(mail, in: .shared)
    library.insertFavorite(notes, in: .shared)
    library.activeFavorite = notes
    effects.otherWindowsFavorites = [(mail, b)]
    actions.unloadByHand([mail])
    XCTAssertTrue(effects.otherWindowsFavorites.isEmpty, "B's window closed its favorite")
    XCTAssertNil(b.primaryTab, "the page under it isn't brought back")
    XCTAssertTrue(b.liveState.unloadedMain === under)
    XCTAssertTrue(library.activeFavorite === notes, "the active window's favorite stays open")
    XCTAssertTrue(effects.unloaded.contains { $0 === mail })
  }
}

/// Which workspace is current when the split screen opens or closes.
@MainActor
private final class SplitScreenOrder: ActionEffects {
  let library: BrowserLibrary
  var log: [String] = []
  init(library: BrowserLibrary) { self.library = library }
  func setSplitScreen(open: Bool) { log.append("\(open ? "open" : "close") in \(library.currentWorkspace?.title ?? "none")") }
}
