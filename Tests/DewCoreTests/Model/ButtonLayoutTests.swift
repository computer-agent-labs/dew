import XCTest
@testable import DewCore

/// "Your buttons" (`ButtonLayout`, `Preferences.buttonLayout`): Dew's fixed buttons as the default, adding, removing,
/// reordering and resetting, what's stored, layouts from other builds, and the synced record.
@MainActor
final class ButtonLayoutTests: XCTestCase {
  private var suite: String!
  private var defaults: UserDefaults!

  override func setUp() async throws {
    suite = "button-layout-\(UUID())"
    defaults = UserDefaults(suiteName: suite)!
  }

  override func tearDown() async throws {
    defaults.removePersistentDomain(forName: suite)
  }

  private let copyLink = CommandID.copyLinkMainPage
  /// Ask Dew's token.
  private let dewAgent = ButtonLayout.BuiltIn.dewAgent.rawValue
  private let lock = CommandID.pinMainPage

  // MARK: Migration from the fixed buttons

  func testNothingStoredIsTheStandardLayout() {
    let prefs = Preferences(defaults: defaults)
    XCTAssertEqual(prefs.buttonLayout, .standard)
    XCTAssertEqual(prefs.buttonLayout.topBar, [.builtIn(.focusMode), .builtIn(.downloads), .builtIn(.splitScreen)],
                   "the fixed cluster's order")
    XCTAssertEqual(prefs.buttonLayout.sidebar, [.builtIn(.sidebarToggle), .builtIn(.dewAgent)],
                   "the sidebar button, then Ask Dew")
    XCTAssertEqual(prefs.buttonLayout.titleBar, [.builtIn(.backForward), .builtIn(.reload), .builtIn(.copyLink)])
    XCTAssertEqual(prefs.buttonLayout.sidebarBottom, [.builtIn(.allWorkspaces), .builtIn(.recentWorkspace), .builtIn(.junkDrawer),
                                                      .builtIn(.agentHub), .builtIn(.create)],
                   "main's bottom row: All workspaces, the recent workspace, Dew's own workspaces in their rank's order, New")
    XCTAssertEqual(prefs.buttonLayout.sidebarActions, [.builtIn(.tidy), .builtIn(.clear)])
    XCTAssertEqual(prefs.buttonLayout.pageRow, [.builtIn(.pageMenu), .builtIn(.pagePin), .builtIn(.pageDone)], "main's row: ⋯, the pin, ✓")
    XCTAssertTrue(prefs.buttonLayout.removed.isEmpty)
    XCTAssertNil(defaults.object(forKey: Preferences.Keys.buttonLayout), "reading doesn't store anything")
  }

  /// A layout stored before Dew Agent's rename names Ask Dew by an earlier token, known only by its digest
  /// (`EarlierNames.agentID`): it reads as Ask Dew wherever it is, a place's list or the removed ones. A stand-in token and
  /// its digest take the earlier one's place here; the lookup is the same.
  func testAskDewsEarlierTokenReadsAsAskDew() {
    let earlier = "earlier-ask-token"
    XCTAssertEqual(ButtonLayout.renamedToken(earlier, earlierAgentID: EarlierNames.digest(earlier)), dewAgent)
    XCTAssertEqual(ButtonLayout.renamedToken("focusMode", earlierAgentID: EarlierNames.digest(earlier)), "focusMode", "others as they are")
    XCTAssertEqual(ButtonLayout.renamedToken("externalLinks"), "recentWorkspace")
    XCTAssertEqual(ButtonLayout.renamedToken(dewAgent), dewAgent)
    XCTAssertNotEqual(EarlierNames.digest(dewAgent), EarlierNames.agentID, "the token now isn't the earlier one")
  }

  func testNotALayoutIsTheStandardLayout() {
    defaults.set("focusMode", forKey: Preferences.Keys.buttonLayout)
    XCTAssertEqual(Preferences(defaults: defaults).buttonLayout, .standard)
    defaults.set(["topBar": [dewAgent]], forKey: Preferences.Keys.buttonLayout)
    XCTAssertEqual(Preferences(defaults: defaults).buttonLayout, .standard, "no title bar list")
  }

  func testABuiltInALayoutPredatesShowsInItsDefaultPlace() {
    // Stored before downloads was in the layout: neither listed nor removed, so it comes back in its default place, first
    // (focus mode, the one before it by default, is removed). Dew Agent stays where the person had it.
    let layout = ButtonLayout(storage: ["topBar": ["splitScreen", "command:pinMainPage", dewAgent], "titleBar": ["copyLink"], "removed": ["focusMode"]])
    XCTAssertEqual(layout?.topBar, [.builtIn(.downloads), .builtIn(.splitScreen), .command(lock), .builtIn(.dewAgent)])
    XCTAssertEqual(layout?.sidebar, [.builtIn(.sidebarToggle)])
    XCTAssertEqual(layout?.titleBar, [.builtIn(.backForward), .builtIn(.reload), .builtIn(.copyLink)])
    XCTAssertFalse(layout?.contains(.focusMode) ?? true, "a removed one stays removed")
    // From before the sidebar's other rows were places: theirs, as main draws them.
    XCTAssertEqual(layout?.sidebarBottom, ButtonLayout.standard.sidebarBottom)
    XCTAssertEqual(layout?.sidebarActions, ButtonLayout.standard.sidebarActions)
  }

  func testTheSidebarsRowsGoUpAndComeBackAsTheyWere() {
    var layout = ButtonLayout.standard
    XCTAssertNil(layout.place(.builtIn(.dewAgent), in: .sidebarBottom, before: .builtIn(.create)))
    XCTAssertTrue(layout.add(lock, to: .sidebarActions))
    layout.set(.addFavorites, hidden: true)
    layout.remove(.builtIn(.clear), from: .sidebarActions)
    let stored = layout.storage
    XCTAssertEqual(stored["sidebarBottom"], ["allWorkspaces", "recentWorkspace", "junkDrawer", "agentHub", dewAgent, "create"])
    XCTAssertEqual(stored["sidebarActions"], ["tidy", "command:pinMainPage"])
    XCTAssertEqual(ButtonLayout(storage: stored), layout)
    // An older build (no such places, no such built-ins): the rows are a newer build's lists, Ask Dew stays out of the
    // sidebar's top row, and the names in `removed` are kept, so the layout goes back up as it came.
    var older = stored
    older["sidebarBottom"] = nil
    older["sidebarActions"] = nil
    older["laterRow"] = ["allWorkspaces", dewAgent]
    let read = ButtonLayout(storage: older)!
    XCTAssertFalse(read.sidebar.contains(.builtIn(.dewAgent)), "kept in the newer build's list")
    XCTAssertEqual(read.storage["laterRow"], ["allWorkspaces", dewAgent])
    XCTAssertTrue(read.hides(.addFavorites))
  }

  /// A page row: Dew's ⋯, pin and ✓, and 2 of the person's own, only commands that act on one page. ⋯ doesn't move but
  /// the others go either side of it; written only when it isn't Dew's own, so a layout from before it goes up as it came.
  func testAPageRowTakesTwoPageCommandsAroundItsOptions() {
    var layout = ButtonLayout.standard
    XCTAssertNil(layout.storage["pageRow"], "Dew's own isn't written")
    XCTAssertEqual(layout.place(.command(.newPage), in: .pageRow), .notOnePage(.newPage))
    XCTAssertFalse(layout.add(.focusMode, to: .pageRow))
    XCTAssertTrue(layout.add(copyLink, to: .pageRow))
    XCTAssertTrue(layout.add(.renameMainPage, to: .pageRow))
    XCTAssertFalse(layout.add(.duplicateMainPage, to: .pageRow), "2 of the person's own")
    // On page rows and a bar, but on one bar only.
    var both = layout
    XCTAssertTrue(both.add(copyLink, to: .topBar), "on page rows and on a bar")
    XCTAssertFalse(both.add(copyLink, to: .titleBar), "one bar only")
    XCTAssertTrue(both.pageRow.contains(.command(copyLink)) && both.topBar.contains(.command(copyLink)))
    XCTAssertEqual(layout.place(.space(0), in: .pageRow, before: .builtIn(.pagePin)), .noSpace(.pageRow))
    XCTAssertEqual(layout.place(.builtIn(.pageMenu), in: .pageRow, before: .builtIn(.pageDone)), .fixed(.pageMenu))
    XCTAssertEqual(layout.place(.builtIn(.pagePin), in: .topBar), .home(.pagePin))
    XCTAssertEqual(layout.place(.builtIn(.pageDone), in: .titleBar), .home(.pageDone))
    // The pin and one of theirs go before ⋯, which stays where it is (not pushed to the row's start).
    XCTAssertNil(layout.place(.builtIn(.pagePin), in: .pageRow, before: .builtIn(.pageMenu)))
    XCTAssertNil(layout.place(.command(copyLink), in: .pageRow, before: .builtIn(.pagePin)))
    XCTAssertEqual(layout.pageRow, [.command(copyLink), .builtIn(.pagePin), .builtIn(.pageMenu), .builtIn(.pageDone),
                                    .command(.renameMainPage)])
    layout.remove(.builtIn(.pageDone), from: .pageRow)
    layout.set(.renameHint, hidden: true)
    let stored = layout.storage
    XCTAssertEqual(stored["pageRow"], ["command:copyLinkMainPage", "pagePin", "pageMenu", "command:renameMainPage"])
    XCTAssertEqual(ButtonLayout(storage: stored), layout)
    // A layout from before page rows: theirs is Dew's own. An older build keeps this one's list and names as a newer build's.
    var before = stored
    before["pageRow"] = nil
    before["removed"] = []
    XCTAssertEqual(ButtonLayout(storage: before)?.pageRow, ButtonLayout.standard.pageRow)
    let read = ButtonLayout(storage: stored)!
    XCTAssertTrue(read.hides(.renameHint))
    XCTAssertEqual(read.storage["removed"]?.sorted(), ["pageDone", "renameHint"])
  }

  /// Split screen: the side page's title pill shows the person's own title-bar commands that act on one page, in order;
  /// the window's commands, the built-ins moved there and spaces stay on the main pill; the top bar is one set.
  func testTheSidePagesPillShowsThePersonsPageCommandsOnly() {
    var layout = ButtonLayout.standard
    XCTAssertEqual(layout.sidePillCommands(), [], "Dew's own: nothing more on the side")
    XCTAssertTrue(layout.add(.renameMainPage, to: .titleBar))
    XCTAssertTrue(layout.add(.newPage, to: .titleBar))
    XCTAssertTrue(layout.add(.duplicateMainPage, to: .titleBar))
    XCTAssertNil(layout.place(.builtIn(.downloads), in: .titleBar))
    XCTAssertNil(layout.place(.space(0), in: .titleBar, before: .command(.newPage)))
    XCTAssertEqual(layout.sidePillCommands(), [.renameMainPage, .duplicateMainPage])
    XCTAssertEqual(layout.sidePillCommands { PageCommands.acts($0) && $0 != .duplicateMainPage }, [.renameMainPage], "only those that run here")
  }

  /// A layout from before the recent workspace's button had External links' button: the recent workspace takes its slot,
  /// and a hidden External links doesn't hide it; "Add pinned pages" is "Add favorites".
  func testExternalLinksSlotGoesToTheRecentWorkspace() {
    let old = ButtonLayout(storage: ["topBar": [], "titleBar": [],
                                     "sidebarBottom": ["allWorkspaces", "junkDrawer", "externalLinks", "agentHub", "create"],
                                     "removed": ["externalLinks", "addPinnedPages"]])!
    XCTAssertEqual(old.sidebarBottom, [.builtIn(.allWorkspaces), .builtIn(.junkDrawer), .builtIn(.recentWorkspace),
                                       .builtIn(.agentHub), .builtIn(.create)], "in External links' slot")
    XCTAssertTrue(old.contains(.recentWorkspace), "not hidden")
    XCTAssertTrue(old.hides(.addFavorites))
    XCTAssertEqual(old.storage["removed"], ["addFavorites"], "written back with today's names")
  }

  func testTheBottomRowsCornersStayPut() {
    var layout = ButtonLayout.standard
    XCTAssertEqual(layout.place(.builtIn(.allWorkspaces), in: .topBar), .fixed(.allWorkspaces))
    XCTAssertEqual(layout.place(.builtIn(.clear), in: .sidebarBottom), .home(.clear))
    // A layout another build or a tweak wrote with New first: New goes back to the row's end, All workspaces its start.
    let odd = ButtonLayout(topBar: [], titleBar: [], sidebarBottom: [.builtIn(.create), .command(lock), .builtIn(.allWorkspaces)])
    XCTAssertEqual(odd.sidebarBottom.first, .builtIn(.allWorkspaces))
    XCTAssertEqual(odd.sidebarBottom.last, .builtIn(.create))
    // One of the rows' own found in another place (a hand-edited record) goes home.
    let stray = ButtonLayout(topBar: [.builtIn(.clear)], titleBar: [])
    XCTAssertFalse(stray.topBar.contains(.builtIn(.clear)))
    XCTAssertEqual(stray.sidebarActions, [.builtIn(.tidy), .builtIn(.clear)])
  }

  func testANewerBuildsTokensAreKeptButNotCounted() {
    let layout = ButtonLayout(storage: ["topBar": ["focusMode", "userCommand:42", dewAgent, "downloads", "splitScreen"],
                                        "titleBar": ["backForward", "reload", "copyLink"], "removed": ["sparkles"]])!
    XCTAssertEqual(layout.topBar[1], .unknown("userCommand:42"))
    XCTAssertEqual(layout.storage["topBar"]?[1], "userCommand:42", "written back as it came")
    XCTAssertEqual(layout.storage["removed"], ["sparkles"], "a newer build's removed built-in is kept")
  }

  // MARK: Changes

  func testAddRemoveReorderAndReset() {
    let prefs = Preferences(defaults: defaults)
    XCTAssertTrue(prefs.buttonLayout.add(copyLink, to: .topBar))
    XCTAssertFalse(prefs.buttonLayout.add(copyLink, to: .topBar), "once per place")
    XCTAssertFalse(prefs.buttonLayout.add(copyLink, to: .titleBar), "nor in another: one button per command")
    prefs.buttonLayout.remove(.builtIn(.focusMode), from: .topBar)
    XCTAssertNil(prefs.buttonLayout.place(.command(copyLink), in: .topBar, before: .builtIn(.downloads)))
    XCTAssertEqual(prefs.buttonLayout.topBar, [.command(copyLink), .builtIn(.downloads), .builtIn(.splitScreen)])
    XCTAssertEqual(prefs.buttonLayout.hiddenBuiltIns, [.focusMode])

    let again = Preferences(defaults: defaults)
    XCTAssertEqual(again.buttonLayout, prefs.buttonLayout, "stored")

    again.buttonLayout.restore(.focusMode)
    XCTAssertEqual(again.buttonLayout.topBar.first, .builtIn(.focusMode), "back in its default place: first")
    again.buttonLayout = .standard
    XCTAssertNil(defaults.object(forKey: Preferences.Keys.buttonLayout), "reset stores nothing, so later defaults apply")
  }

  func testRemovingACommandOnlyTakesItsButtonAway() {
    var layout = ButtonLayout.standard
    layout.add(lock, to: .topBar)
    layout.remove(.command(lock), from: .topBar)
    XCTAssertEqual(layout, .standard, "nothing about the command is in the layout's removed list")
    XCTAssertNotNil(CommandRegistry.standard[lock], "the command stays")
  }

  func testUpToFourOwnButtonsInEachPlace() {
    var layout = ButtonLayout.standard
    let ids: [CommandID] = [.pinMainPage, .unpinMainPage, .renameMainPage, .copyLinkMainPage, .reloadPage]
    for id in ids.prefix(4) { XCTAssertTrue(layout.add(id, to: .topBar)) }
    XCTAssertFalse(layout.canAdd(to: .topBar))
    XCTAssertFalse(layout.add(ids[4], to: .topBar))
    XCTAssertTrue(layout.canAdd(to: .titleBar), "each place has its own four")
    // A stored layout with more (another build, a tweak) is kept whole: the limit holds when one is added or moved.
    var stored = ButtonLayout(storage: ["topBar": ids.map { "command:\($0.rawValue)" }, "titleBar": []])!
    XCTAssertEqual(stored.topBar.filter(\.isOwn), ids.map(ButtonLayout.Item.command))
    XCTAssertFalse(stored.add(.copyLinkMainPage, to: .topBar))
    XCTAssertNil(stored.place(.command(.reloadPage), in: .topBar, before: .command(.pinMainPage), from: .topBar), "moving within it")
  }

  func testANewerBuildsTokensSurviveAndDontCount() {
    // A newer build's top bar: four built-ins, four of its own kind, then Lock page.
    let newer = ["focusMode", dewAgent, "downloads", "splitScreen", "widget:a", "widget:b", "widget:c", "widget:d", "command:pinMainPage"]
    let storage: [String: [String]] = ["topBar": newer,
                                       "titleBar": ["backForward", "reload", "copyLink", "widget:e", "widget:f", "widget:g", "widget:h"],
                                       "sidebar": ["sidebarToggle"], "removed": []]
    var layout = ButtonLayout(storage: storage)!
    XCTAssertEqual(layout.storage, storage, "written back exactly as it came")
    XCTAssertEqual(layout.ownCount(.topBar), 1, "only Lock page counts")
    XCTAssertTrue(layout.add(.renameMainPage, to: .titleBar), "a newer build's tokens don't fill the title bar")
    layout.remove(.command(.renameMainPage), from: .titleBar)
    XCTAssertEqual(layout.storage, storage)
  }

  func testABuiltInANewerBuildKeepsInAListOfItsOwnStaysThere() {
    // A newer build put Dew Agent in a "dock": not also back in the top bar here.
    let layout = ButtonLayout(storage: ["topBar": ["focusMode", "downloads", "splitScreen"],
                                        "titleBar": ["backForward", "reload", "copyLink"], "dock": [dewAgent]])!
    XCTAssertFalse(layout.contains(.dewAgent))
    XCTAssertEqual(layout.storage["dock"], [dewAgent])
    XCTAssertTrue(layout.hiddenBuiltIns.isEmpty, "not hidden either")
  }

  // MARK: The sidebar's row

  func testAResetLayoutsSidebarRowIsMainsRow() {
    // Main's row: the sidebar button, then Ask Dew. No clean-up, no Command Line, no Lazy Search.
    let row: [ButtonLayout.Item] = [.builtIn(.sidebarToggle), .builtIn(.dewAgent)]
    XCTAssertEqual(ButtonLayout.standard.sidebar, row)
    var layout = ButtonLayout.standard
    layout.add(lock, to: .sidebar)
    XCTAssertNil(layout.place(.builtIn(.dewAgent), in: .topBar, from: .sidebar))
    layout = .standard
    XCTAssertEqual(layout.sidebar, row, "Reset to default gives main's row")
    XCTAssertEqual(ButtonLayout(storage: ["topBar": [], "titleBar": []])?.sidebar, row,
                   "a layout stored before the row was a place gets main's row")
    XCTAssertEqual(ButtonLayout(storage: ["topBar": ["focusMode", dewAgent, "downloads", "splitScreen"], "titleBar": []])?.sidebar,
                   [.builtIn(.sidebarToggle)], "one that has Dew Agent in the top bar keeps it there")
  }

  func testTheCleanUpAndCommandLineNeverComeBack() {
    // A dev build kept them in the row: dropped as read, wherever they are, and never put back. So are the
    // person's own buttons for Reminders, which Dew doesn't have, and Lazy Search's button (gone 2026-12-05: New Page
    // opens it), in the row or hidden.
    let stored = ButtonLayout(storage: ["topBar": ["focusMode", "commandLine", "command:toggleTodos"],
                                        "titleBar": ["backForward", "reload", "copyLink", "command:createTodoMain", "command:createTodoSide"],
                                        "sidebar": ["sidebarToggle", "cleanUp", "commandLine", "lazySearch"],
                                        "removed": ["cleanUp", "lazySearch", dewAgent]])!
    XCTAssertEqual(stored.sidebar, [.builtIn(.sidebarToggle)])
    XCTAssertFalse(stored.storage.values.joined().contains("lazySearch"), "Lazy Search's button: out of the row and of removed")
    XCTAssertFalse(ButtonLayout.Place.allCases.contains { stored.items($0).contains(.unknown("lazySearch")) },
                   "not kept as a newer build's token")
    XCTAssertEqual(stored.topBar.first, .builtIn(.focusMode))
    XCTAssertFalse(stored.storage.values.joined().contains("cleanUp"))
    XCTAssertFalse(stored.storage.values.joined().contains("commandLine"))
    XCTAssertFalse(stored.storage.values.joined().contains { $0.contains("Todo") }, "no Reminders button")
    XCTAssertEqual(stored.titleBar.filter(\.isOwn), [])
    XCTAssertEqual(stored.hiddenBuiltIns, [.dewAgent])
  }

  func testTheSidebarButtonStaysFirstAndCantBeHidden() {
    var layout = ButtonLayout.standard
    XCTAssertEqual(layout.place(.builtIn(.sidebarToggle), in: .topBar, from: .sidebar), .fixed(.sidebarToggle))
    layout.remove(.builtIn(.sidebarToggle), from: .sidebar)
    XCTAssertEqual(layout, .standard)
    XCTAssertNil(layout.place(.builtIn(.splitScreen), in: .sidebar, before: .builtIn(.sidebarToggle), from: .topBar))
    XCTAssertEqual(layout.sidebar.first, .builtIn(.sidebarToggle), "nothing goes before it")
  }

  func testTheSidebarTakesThreeOfYourOwn() {
    var layout = ButtonLayout.standard
    let ids: [CommandID] = [.pinMainPage, .renameMainPage, .copyLinkMainPage, .moveMainPage]
    for id in ids.prefix(3) { XCTAssertTrue(layout.add(id, to: .sidebar)) }
    XCTAssertFalse(layout.add(ids[3], to: .sidebar))
    XCTAssertEqual(layout.place(.command(.moveMainPage), in: .sidebar, from: .topBar), .full(.sidebar))
    XCTAssertTrue(layout.add(ids[3], to: .sidebar, counting: { $0 != .pinMainPage }), "one that can't run takes no place")
  }

  // MARK: Commands that can't run here

  func testACommandThatCantRunHereDoesntTakeAPlace() {
    var layout = ButtonLayout.standard
    let ids: [CommandID] = [.pinMainPage, .renameMainPage, .copyLinkMainPage, .moveMainPage]
    for id in ids { XCTAssertTrue(layout.add(id, to: .topBar)) }
    let off = CommandID("tweak.off")
    XCTAssertFalse(layout.add(off, to: .topBar), "four that run: full")
    // Two of them can't run here (one of the person's own that's off, one for another workspace): they don't count.
    let runs: ButtonLayout.Counting = { $0 != .pinMainPage && $0 != .renameMainPage }
    XCTAssertEqual(layout.ownCount(.topBar, counting: runs), 2)
    XCTAssertTrue(layout.add(off, to: .topBar, counting: runs), "room for one more")
    XCTAssertNil(layout.place(.command(.reloadPage), in: .topBar, before: .builtIn(.focusMode), counting: runs))
    // Counted now: Copy link, Move and Reload (the off one and the two that can't run aren't): one more fills the bar.
    let runsHere: ButtonLayout.Counting = { $0 != .pinMainPage && $0 != .renameMainPage && $0 != off }
    XCTAssertEqual(layout.ownCount(.topBar, counting: runsHere), 3)
    XCTAssertNil(layout.place(.command(.zoomIn), in: .topBar, counting: runsHere))
    XCTAssertEqual(layout.place(.command(.zoomOut), in: .topBar, counting: runsHere), .full(.topBar))
    // One that can't run moves into a full bar: it takes no place there.
    var full = ButtonLayout.standard
    for id in ids { XCTAssertTrue(full.add(id, to: .titleBar)) }
    XCTAssertNil(full.place(.command(off), in: .titleBar, counting: { $0 != off }))
  }

  func testACommandIsInOnePlaceAtMost() {
    var layout = ButtonLayout.standard
    XCTAssertTrue(layout.add(lock, to: .topBar))
    XCTAssertFalse(layout.add(lock, to: .titleBar), "no second copy")
    XCTAssertEqual(layout.place(.command(lock), in: .titleBar), .already(.topBar), "added from the panel: says where it is")
    XCTAssertNil(layout.place(.command(lock), in: .titleBar, before: .builtIn(.copyLink), from: .topBar), "moved: it leaves the top bar")
    XCTAssertFalse(layout.topBar.contains(.command(lock)))
    XCTAssertEqual(layout.titleBar.filter { $0 == .command(lock) }.count, 1)
    // A stored layout with it twice (a tweak, another build): the first copy stays.
    let stored = ButtonLayout(storage: ["topBar": ["focusMode", "command:pinMainPage"], "titleBar": ["command:pinMainPage", "copyLink"]])!
    XCTAssertEqual(stored.topBar.filter(\.isOwn), [.command(lock)])
    XCTAssertFalse(stored.titleBar.contains(.command(lock)))
  }

  func testADeletedCommandsButtonsGo() {
    var layout = ButtonLayout.standard
    let id = CommandID("tweak.\(UUID().uuidString)")
    layout.add(id, to: .topBar)
    layout.setIcon(.emoji("🌅"), for: id)
    XCTAssertNil(layout.place(.newSpace, in: .topBar, before: .command(id)))
    layout.removeCommand(id)
    XCTAssertFalse(layout.topBar.contains(.command(id)))
    XCTAssertNil(layout.icons[id], "its icon goes with it")
    XCTAssertFalse(layout.topBar.last?.isSpace ?? false, "no space left at the end")
    XCTAssertTrue(layout.removed.isEmpty, "not listed as hidden: a command isn't a built-in")
  }

  func testBuiltInsGoInEitherBarOnceAndBackForwardStaysFirst() {
    let layout = ButtonLayout(topBar: [.builtIn(.copyLink), .builtIn(.dewAgent), .builtIn(.dewAgent), .builtIn(.backForward)],
                              titleBar: [.builtIn(.copyLink), .builtIn(.focusMode), .builtIn(.backForward)])
    XCTAssertEqual(layout.topBar, [.builtIn(.downloads), .builtIn(.splitScreen), .builtIn(.copyLink), .builtIn(.dewAgent)],
                   "copy link may be in the top bar; Dew Agent once; back and forward never there")
    XCTAssertEqual(layout.titleBar, [.builtIn(.backForward), .builtIn(.focusMode), .builtIn(.reload)],
                   "the top bar's copy link wins; focus mode may be here; back and forward first")
    XCTAssertEqual(layout.place(of: .copyLink), .topBar)
    var moved = ButtonLayout.standard
    XCTAssertEqual(moved.place(.builtIn(.backForward), in: .topBar), .fixed(.backForward))
    XCTAssertEqual(moved.step(.builtIn(.reload), in: .titleBar, by: -1), false, "nothing to step over: back and forward stay")
    XCTAssertEqual(moved, .standard)
  }

  // MARK: Moving in the bars (Customize Buttons, ⌘-drag)

  func testABuiltInMovesBetweenBars() {
    var layout = ButtonLayout.standard
    XCTAssertNil(layout.place(.builtIn(.focusMode), in: .titleBar, before: .builtIn(.copyLink), from: .topBar))
    XCTAssertEqual(layout.topBar, [.builtIn(.downloads), .builtIn(.splitScreen)])
    // Dropped before copy link, it lands after it: copy link starts the title bar's right-hand side, inside the title's
    // plate, and the rest come after it.
    let titleBar: [ButtonLayout.Item] = [.builtIn(.backForward), .builtIn(.reload), .builtIn(.copyLink), .builtIn(.focusMode)]
    XCTAssertEqual(layout.titleBar, titleBar)
    // Copy link dropped after it stays first.
    var last = layout
    XCTAssertNil(last.place(.builtIn(.copyLink), in: .titleBar))
    XCTAssertEqual(last.titleBar, titleBar)
    // A layout stored with buttons before copy link reads back with them after it, in their order; reload stays on
    // whichever side of copy link it was.
    let stored = ButtonLayout(storage: ["topBar": ["downloads", "splitScreen"],
                                        "titleBar": ["backForward", "reload", "command:pinMainPage", "focusMode", "copyLink"]])
    XCTAssertEqual(stored?.titleBar, [.builtIn(.backForward), .builtIn(.reload), .builtIn(.copyLink), .command(.pinMainPage),
                                      .builtIn(.focusMode)])
    let reloadAfter = ButtonLayout(storage: ["topBar": ["focusMode", "downloads", "splitScreen"], "titleBar": ["backForward", "copyLink", "reload"]])
    XCTAssertEqual(reloadAfter?.titleBar, [.builtIn(.backForward), .builtIn(.copyLink), .builtIn(.reload)])
    // Stored and read back where it was put, not in its default place.
    XCTAssertEqual(ButtonLayout(storage: layout.storage), layout)
    // Hidden there, then put back: in its default place.
    layout.remove(.builtIn(.focusMode), from: .titleBar)
    layout.restore(.focusMode)
    XCTAssertEqual(layout.place(of: .focusMode), .topBar)
  }

  func testDroppingARemovedBuiltInPutsItBackWhereItWasDropped() {
    var layout = ButtonLayout.standard
    layout.remove(.builtIn(.splitScreen), from: .topBar)
    XCTAssertNil(layout.place(.builtIn(.splitScreen), in: .titleBar))
    XCTAssertEqual(layout.titleBar.last, .builtIn(.splitScreen))
    XCTAssertTrue(layout.hiddenBuiltIns.isEmpty)
  }

  func testACommandMovesAlongAndBetweenBarsWithinTheirFour() {
    var layout = ButtonLayout.standard
    let ids: [CommandID] = [.pinMainPage, .unpinMainPage, .renameMainPage, .copyLinkMainPage]
    for id in ids { layout.add(id, to: .titleBar) }
    layout.add(.moveMainPage, to: .topBar)
    // The title bar has four of its own: a fifth is refused, and nothing changes.
    let before = layout
    XCTAssertEqual(layout.place(.command(.moveMainPage), in: .titleBar, from: .topBar), .full(.titleBar))
    XCTAssertEqual(layout, before)
    // Along its own bar, and into the other, which has room.
    XCTAssertNil(layout.place(.command(.renameMainPage), in: .titleBar, before: .command(.pinMainPage), from: .titleBar))
    XCTAssertEqual(layout.titleBar.filter(\.isOwn), [.command(.renameMainPage), .command(.pinMainPage), .command(.unpinMainPage),
                                                     .command(.copyLinkMainPage)])
    XCTAssertNil(layout.place(.command(.pinMainPage), in: .topBar, before: .builtIn(.focusMode), from: .titleBar))
    XCTAssertEqual(layout.topBar.first, .command(.pinMainPage))
    XCTAssertFalse(layout.titleBar.contains(.command(.pinMainPage)), "it left the bar it came from")
  }

  func testVoiceOverStepsAlongABar() {
    var layout = ButtonLayout.standard
    XCTAssertTrue(layout.step(.builtIn(.downloads), in: .topBar, by: -1))
    XCTAssertEqual(layout.topBar.prefix(2), [.builtIn(.downloads), .builtIn(.focusMode)])
    XCTAssertTrue(layout.step(.builtIn(.downloads), in: .topBar, by: 1))
    XCTAssertEqual(layout, .standard)
    XCTAssertFalse(layout.step(.builtIn(.splitScreen), in: .topBar, by: 1), "the bar's end")
  }

  // MARK: Spaces

  func testASpaceGoesBetweenTwoButtonsAsOftenAsWanted() {
    var layout = ButtonLayout.standard
    XCTAssertNil(layout.place(.newSpace, in: .topBar, before: .builtIn(.splitScreen)))
    XCTAssertNil(layout.place(.newSpace, in: .topBar, before: .builtIn(.downloads)))
    // Not before copy link: it starts the title bar's right-hand side, at the end of the title's plate.
    XCTAssertEqual(layout.place(.newSpace, in: .titleBar, before: .builtIn(.copyLink)), .edge)
    XCTAssertTrue(layout.add(.newPage, to: .titleBar))
    XCTAssertNil(layout.place(.newSpace, in: .titleBar, before: .command(.newPage)))
    XCTAssertEqual(layout.topBar, [.builtIn(.focusMode), .space(0), .builtIn(.downloads), .space(1), .builtIn(.splitScreen)],
                   "each its own, numbered in order")
    XCTAssertEqual(layout.titleBar, [.builtIn(.backForward), .builtIn(.reload), .builtIn(.copyLink), .space(2), .command(.newPage)])
    XCTAssertEqual(layout.ownCount(.topBar), 0, "spaces aren't your own buttons")
    XCTAssertEqual(layout.storage["topBar"], ["focusMode", "space", "downloads", "space", "splitScreen"])
    XCTAssertEqual(ButtonLayout(storage: layout.storage), layout)
    XCTAssertFalse(layout.isStandard)

    // Moved along, into another place, removed.
    layout.remove(.space(2), from: .titleBar)
    XCTAssertNil(layout.place(.space(1), in: .titleBar, before: .command(.newPage), from: .topBar))
    XCTAssertEqual(layout.titleBar, [.builtIn(.backForward), .builtIn(.reload), .builtIn(.copyLink), .space(1), .command(.newPage)])
    // Renumbered as they go: the next one is the first.
    layout.remove(.space(0), from: .topBar)
    layout.remove(.space(0), from: .titleBar)
    layout.removeCommand(.newPage)
    XCTAssertEqual(layout, .standard)
    XCTAssertTrue(layout.removed.isEmpty, "a space removed isn't listed")
  }

  func testASpaceNeverEndsUpFirstLastOrNextToAnother() {
    var layout = ButtonLayout.standard
    XCTAssertEqual(layout.place(.newSpace, in: .topBar, before: .builtIn(.focusMode)), .edge)
    XCTAssertEqual(layout.place(.newSpace, in: .topBar), .edge, "at the end")
    XCTAssertEqual(layout.place(.newSpace, in: .titleBar, before: .builtIn(.reload)), .edge, "right after back and forward")
    XCTAssertNil(layout.place(.newSpace, in: .topBar, before: .builtIn(.downloads)))
    XCTAssertEqual(layout.place(.newSpace, in: .topBar, before: .builtIn(.downloads)), .edge, "next to the one there")
    XCTAssertEqual(layout.place(.newSpace, in: .topBar, before: .space(0)), .edge)
    XCTAssertEqual(layout.place(.space(0), in: .topBar, before: .builtIn(.focusMode), from: .topBar), .edge, "moved to the front")
    // The button after it leaves: the space doesn't stay last on its own.
    layout.remove(.builtIn(.downloads), from: .topBar)
    layout.remove(.builtIn(.splitScreen), from: .topBar)
    XCTAssertEqual(layout.topBar, [.builtIn(.focusMode)])
    // Stored ones (a tweak, another build) are tidied the same way.
    let stored = ButtonLayout(storage: ["topBar": ["space", "focusMode", "space", "space", dewAgent, "downloads", "splitScreen", "space"],
                                        "titleBar": ["backForward", "space", "reload", "copyLink"]])!
    XCTAssertEqual(stored.topBar.prefix(3), [.builtIn(.focusMode), .space(0), .builtIn(.dewAgent)])
    XCTAssertEqual(stored.topBar.filter(\.isSpace).count, 1)
    XCTAssertEqual(stored.titleBar, [.builtIn(.backForward), .builtIn(.reload), .builtIn(.copyLink)])
  }

  func testWhatABarDrawsHasSpacesOnlyBetweenButtons() {
    // Downloads hidden by its rule: the space before it would end the bar.
    let items: [ButtonLayout.Item] = [.builtIn(.focusMode), .space(0), .builtIn(.dewAgent), .space(1), .space(2), .builtIn(.splitScreen), .space(3)]
    XCTAssertEqual(ButtonLayout.spacedOut(items), [.builtIn(.focusMode), .space(0), .builtIn(.dewAgent), .space(1), .builtIn(.splitScreen)])
    XCTAssertEqual(ButtonLayout.spacedOut([.space(0), .builtIn(.dewAgent)]), [.builtIn(.dewAgent)])
  }

  func testASpaceFoldsWithItsNeighbors() {
    let items: [ButtonLayout.Item] = [.builtIn(.focusMode), .space(0), .builtIn(.dewAgent), .command(.pinMainPage)]
    var fold = ButtonLayout.fold(items, keep: 2)
    XCTAssertEqual(fold.shown, [.builtIn(.focusMode)], "a space doesn't end the bar on its own")
    XCTAssertEqual(fold.folded, [.builtIn(.dewAgent), .command(.pinMainPage)], "the \"…\" lists no space")
    fold = ButtonLayout.fold(items, keep: 3)
    XCTAssertEqual(fold.shown, [.builtIn(.focusMode), .space(0), .builtIn(.dewAgent)])
    XCTAssertEqual(ButtonLayout.fold(items, keep: 9).folded, [])
    XCTAssertEqual(ButtonLayout.fold(items, keep: 0).shown, [])
  }

  func testANewerBuildsListsAreKept() {
    let layout = ButtonLayout(storage: ["topBar": ["focusMode"], "titleBar": ["copyLink"], "dock": ["command:pinMainPage"]])!
    XCTAssertEqual(layout.storage["dock"], ["command:pinMainPage"], "written back as it came")
    XCTAssertEqual(ButtonLayout(storage: layout.storage), layout)
  }

  // MARK: Sync

  func testTheSyncedRecordCarriesTheLayout() {
    let prefs = Preferences(defaults: defaults)
    prefs.buttonLayout.add(lock, to: .titleBar)
    prefs.buttonLayout.remove(.builtIn(.splitScreen), from: .topBar)
    prefs.buttonLayout.add(.renameMainPage, to: .topBar)
    XCTAssertNil(prefs.buttonLayout.place(.newSpace, in: .topBar, before: .builtIn(.downloads)))
    let record = LiveSyncRecords.preferencesRecord(prefs)
    XCTAssertEqual(LiveSyncRecords.buttonLayout(record["buttons"]), prefs.buttonLayout)
    XCTAssertNil(LiveSyncRecords.buttonLayout(nil), "an older Mac's record has none: left as it is")
    XCTAssertNil(LiveSyncRecords.buttonLayout(.string("x")))
  }

  /// A right sidebar hidden in split screen: the right-hand buttons and the sidebar's row fold as one row into one "…"
  /// at its end, in one order (the person's own and moved built-ins, then the side page's button, focus mode,
  /// Ask Dew, the last to go), and only as much as the side page's pill needs. Swept a point at a time over a side
  /// card's room: a wider room never folds more, what shows at one room still shows at every wider one, and short of the
  /// room even folded it all folds (never back to whole). Widths as the bar lays them out: a button 35 pt, 5 pt apart
  /// (the right-hand groups 8), 10 pt between the groups and before the toggle; the pill's parts 52 pt (back and the
  /// favicon), its least 120.
  func testTheSidebarsRowAndTheRightHandButtonsFoldAsOneRowInOneOrder() throws {
    let own = ButtonLayout.Item.command(.reloadPage)
    let cluster: [ButtonLayout.Item] = [.builtIn(.focusMode), .builtIn(.downloads), .space(0), own, .builtIn(.splitScreen)]
    let row: [ButtonLayout.Item] = [.builtIn(.dewAgent)]
    XCTAssertEqual(SidebarRowFold.foldOrder([cluster, row]),
                   [own, .builtIn(.downloads), .builtIn(.splitScreen), .builtIn(.focusMode), .builtIn(.dewAgent)],
                   "own and moved first, the last-placed first; then side page, focus mode, Dew Agent")
    func measure(_ shown: [[ButtonLayout.Item]], _ overflow: Bool) -> CGFloat {
      let c = shown[0].reduce(CGFloat(0)) { $0 + ($1.isSpace ? 24 : 35) } + CGFloat(max(0, shown[0].count - 1)) * 8
      let buttons = shown[1].count + (overflow ? 1 : 0)
      let r = CGFloat(buttons) * 35 + CGFloat(max(0, buttons - 1)) * 5
      return (c > 0 ? c + 10 : 0) + (r > 0 ? r + 10 : 0)
    }
    let widths = SidebarRowFold.widths([cluster, row], measure: measure)
    XCTAssertEqual(widths.count, 6)
    for title in [CGFloat(126), 37, 0] {  // "Morning - Wikipedia", "Home", none
      let need = SidebarRowFold.pillNeed(parts: 52, titleNeed: SidebarRowFold.need(titleWidth: title), reserve: 120)
      var last: (count: Int, shown: Set<ButtonLayout.Item>)?
      for room in stride(from: CGFloat(100), through: 600, by: 1) {
        let count = SidebarRowFold.folded(room: room, need: need, widths: widths)
        let split = SidebarRowFold.split([cluster, row], folding: count)
        let shown = Set(split.shown.joined())
        if count < widths.count - 1 { XCTAssertGreaterThanOrEqual(room - widths[count], need, "folds no fewer than fit") }
        for fewer in 0..<count { XCTAssertLessThan(room - widths[fewer], need, "folds no more than it must (room \(room))") }
        if let last {
          XCTAssertLessThanOrEqual(count, last.count, "a wider room never folds more (title \(title), room \(room))")
          XCTAssertTrue(last.shown.isSubset(of: shown), "what showed still shows (title \(title), room \(room))")
        }
        last = (count, shown)
      }
      XCTAssertEqual(last?.count, 0, "with room for everything nothing folds")
      XCTAssertEqual(SidebarRowFold.folded(room: 100, need: need, widths: widths), 5, "short of room even folded: all of it")
    }
    // The "…" lists them in bar order, without spaces; a space stays only between two buttons that show.
    let two = SidebarRowFold.split([cluster, row], folding: 2)
    XCTAssertEqual(two.shown, [[.builtIn(.focusMode), .space(0), .builtIn(.splitScreen)], row])
    XCTAssertEqual(two.folded, [.builtIn(.downloads), own])
    XCTAssertEqual(SidebarRowFold.split([cluster, row], folding: 3).shown[0], [.builtIn(.focusMode)], "no space left at an end")
    // One button: its "…" frees nothing, so it never folds.
    XCTAssertEqual(SidebarRowFold.folded(room: 0, need: 120, widths: [45, 45]), 0)
    // A local page's project button in the side page's pill: to its icon, then into the "…", before any button folds;
    // swept the same way (its whole width 120 pt, as "storefront · main"; its icon 34).
    let rowWithOverflow = measure([cluster, row], true)
    let projectSteps = SidebarRowFold.steps(rowWidths: widths, rowWithOverflow: rowWithOverflow, project: (120, 34))
    XCTAssertEqual(projectSteps.count, widths.count + 2)
    let need = SidebarRowFold.pillNeed(parts: 52, titleNeed: 80, reserve: 120)
    var lastStep: (count: Int, project: ProjectFold, shown: Set<ButtonLayout.Item>)?
    for room in stride(from: CGFloat(100), through: 800, by: 1) {
      let count = SidebarRowFold.folded(room: room, need: need, widths: projectSteps)
      let split = SidebarRowFold.split([cluster, row], folding: count, project: true)
      let project = try XCTUnwrap(split.project)
      let shown = Set(split.shown.joined())
      if project < .folded { XCTAssertTrue(split.folded.isEmpty, "the project goes first (room \(room))") }
      if let lastStep {
        XCTAssertLessThanOrEqual(count, lastStep.count, "a wider room never folds more (room \(room))")
        XCTAssertLessThanOrEqual(project, lastStep.project, "the project never folds further in a wider room (room \(room))")
        XCTAssertTrue(lastStep.shown.isSubset(of: shown))
      }
      lastStep = (count, project, shown)
    }
    XCTAssertEqual(lastStep?.project, .whole)
    XCTAssertEqual(SidebarRowFold.split([cluster, row], folding: 1, project: true).project, .icon)
    XCTAssertEqual(SidebarRowFold.split([cluster, row], folding: 2, project: true).folded, [], "the project alone in the …")
    XCTAssertEqual(SidebarRowFold.split([cluster, row], folding: 3, project: true).folded, [own])
    // Ask Dew's words on its key (the sidebar's row): the first to go, before the project button and any fold.
    let wordSteps = SidebarRowFold.steps(rowWidths: widths, rowWithOverflow: rowWithOverflow, project: (120, 34), dewAgentWords: 40)
    XCTAssertEqual(wordSteps.count, projectSteps.count + 1)
    XCTAssertEqual(wordSteps[0], projectSteps[0] + 40)
    let words = SidebarRowFold.split([cluster, row], folding: 0, project: true, dewAgentWords: true)
    XCTAssertFalse(words.compactDewAgent)
    XCTAssertEqual(words.project, .whole)
    let glyph = SidebarRowFold.split([cluster, row], folding: 1, project: true, dewAgentWords: true)
    XCTAssertTrue(glyph.compactDewAgent)
    XCTAssertEqual(glyph.project, .whole, "its words go before the project button does anything")
    XCTAssertEqual(SidebarRowFold.split([cluster, row], folding: 2, project: true, dewAgentWords: true).project, .icon)
    // The main pill: the project to its icon, then into the "…", then its own buttons fold as before.
    XCTAssertEqual(ProjectFold.pillSteps(variants: 3, project: true).map(\.variant), [0, 0, 0, 1, 2])
    XCTAssertEqual(ProjectFold.pillSteps(variants: 3, project: true).map(\.project), [.whole, .icon, .folded, .folded, .folded])
    XCTAssertEqual(ProjectFold.pillSteps(variants: 3, project: false).map(\.variant), [0, 1, 2])
    // The page's row walks one order (design rule M14): the project button to its icon, then the pinned extensions into
    // the puzzle one at a time, then the project button into the … and the pill's own buttons (the steps above); a
    // narrower row never shows more.
    XCTAssertEqual(ProjectFold.pinsFoldAt([.whole, .icon, .folded, .folded]), 1)
    XCTAssertEqual(ProjectFold.pinsFoldAt([.icon, .icon, .folded]), 0, "a project button already at its icon: pins first")
    XCTAssertEqual(ProjectFold.pinsFoldAt([.whole]), 0)
    func rowNeed(_ pins: Int, _ step: Int) -> CGFloat { [300, 270, 250, 230, 210][step] + CGFloat(pins) * 30 }
    func walked(_ width: CGFloat) -> [Int] {
      let walk = ProjectFold.walk(pins: 3, steps: 5, pinsFoldAt: 1) { rowNeed($0, $1) <= width }
      return [walk.pins, walk.step]
    }
    XCTAssertEqual(walked(400), [3, 0])
    XCTAssertEqual(walked(380), [3, 1], "the project button goes to its icon before a pin folds")
    XCTAssertEqual(walked(345), [2, 1], "then a pin folds, the project button at its icon")
    XCTAssertEqual(walked(280), [0, 1], "the pins all fold before the project button goes into the …")
    XCTAssertEqual(walked(260), [0, 2], "then the project button goes into the …")
    XCTAssertEqual(walked(100), [0, 4], "too narrow for any: all of them fold")
    XCTAssertEqual(ProjectFold.walk(pins: 0, steps: 5) { rowNeed($0, $1) <= 400 }.step, 0)
    // The title's floor through the walk: its own width (64 to 110 pt) while the pins and the project button fold, 110
    // while the pill's own buttons do, and the breadcrumb's 40 with either.
    XCTAssertEqual(ButtonFit.walkFloor(ownButtons: false, titleWidth: 55, breadcrumb: false), 64)
    XCTAssertEqual(ButtonFit.walkFloor(ownButtons: false, titleWidth: 90, breadcrumb: true), 90 + ButtonFit.breadcrumbMinimum)
    XCTAssertEqual(ButtonFit.walkFloor(ownButtons: false, titleWidth: 300, breadcrumb: true),
                   ButtonFit.walkFloor(ownButtons: true, titleWidth: 300, breadcrumb: true),
                   "a long title keeps as much with the breadcrumb before a pin folds as before an own button does")
    XCTAssertEqual(ButtonFit.walkFloor(ownButtons: false, titleWidth: 300, breadcrumb: false), ButtonFit.titleMinimum)
    XCTAssertEqual(ButtonFit.walkFloor(ownButtons: true, titleWidth: 55, breadcrumb: false), ButtonFit.titleMinimum)
    XCTAssertEqual(ButtonFit.walkFloor(ownButtons: true, titleWidth: 55, breadcrumb: true), ButtonFit.titleMinimum + ButtonFit.breadcrumbMinimum)
    // Which steps are judged at the own buttons' floor: those before an own button's fold with no pin inline, but not
    // the project button's step into the "…", which keeps the title's own (as its icon did).
    let projects: [ProjectFold] = [.whole, .icon, .folded, .folded, .folded], folds = [false, false, false, true, true]
    XCTAssertEqual((0..<5).map { ProjectFold.floorsOwnButtons(projects: projects, own: folds, index: $0, pins: 0) },
                   [false, false, false, true, true])
    XCTAssertFalse(ProjectFold.floorsOwnButtons(projects: projects, own: folds, index: 3, pins: 1))
    XCTAssertTrue(ProjectFold.floorsOwnButtons(projects: [.whole, .whole], own: [false, true], index: 0, pins: 0),
                  "no project button: the own buttons' floor before the first folds")
    XCTAssertTrue(ProjectFold.floorsOwnButtons(projects: [.folded, .folded], own: [false, true], index: 0, pins: 0),
                  "a project button another row put in the …: the own buttons' floor")
    // Split screen's side row at 1200 pt with a short title (about 55 pt), no pins: 260 pt for the title and the pill's
    // buttons. The project button whole needs 200, its icon 160, in the "…" 132, then its own buttons fold (104, 76).
    // Each step is judged at the floor of the next one's fold: the title's own before the project button's, 110 before
    // an own button's. Its icon stays; judged at 110 throughout, it would hide with room for it.
    let side: [CGFloat] = [200, 160, 132, 104, 76]
    func sideWalk(_ room: CGFloat) -> Int {
      ProjectFold.walk(pins: 0, steps: side.count) { pins, step in
        side[step] + ButtonFit.walkFloor(ownButtons: ProjectFold.floorsOwnButtons(projects: projects, own: folds, index: step, pins: pins),
                                         titleWidth: 55, breadcrumb: false) <= room
      }.step
    }
    XCTAssertEqual(sideWalk(260), 1, "a short title keeps the project button's icon while there's room for it")
    XCTAssertEqual(sideWalk(220), 2, "then the project button goes into the … alone, before an own button folds")
    XCTAssertEqual(ProjectFold.walk(pins: 0, steps: side.count) { _, step in side[step] + ButtonFit.titleMinimum <= 260 }.step, 2)
    var sideFolded = 0
    for room in stride(from: CGFloat(320), through: 120, by: -2) {
      XCTAssertGreaterThanOrEqual(sideWalk(room), sideFolded, "\(room) pt shows more than a wider row")
      sideFolded = sideWalk(room)
    }
    var folded = 0
    for width in stride(from: CGFloat(420), through: 180, by: -5) {
      let w = walked(width), now = w[1] == 0 ? 0 : w[1] == 1 ? 4 - w[0] : 3 + w[1]
      XCTAssertGreaterThanOrEqual(now, folded, "\(width) pt shows more than a wider row")
      folded = now
    }
    // The title is read only where it can change the answer.
    XCTAssertFalse(SidebarRowFold.dependsOnTitle(room: 600, parts: 52, reserve: 120, widths: widths))
    XCTAssertFalse(SidebarRowFold.dependsOnTitle(room: 100, parts: 52, reserve: 120, widths: widths))
    XCTAssertTrue(SidebarRowFold.dependsOnTitle(room: widths[0] + 125, parts: 52, reserve: 120, widths: widths))
  }

  /// Side Page and Send page to side use the split icon (`rectangle.split.2x1`) by default in the button layout,
  /// command registry, and symbol preview neighbors, while a command's own icon override still wins (2026-12-07).
  func testSidePageUsesSplitIconEverywhere() {
    XCTAssertEqual(ButtonLayout.BuiltIn.splitScreen.icon, .symbol("rectangle.split.2x1"),
                   "built-in Side Page button uses the split icon")
    let env = CommandEnvironment(context: PreviewCommandContext.sample(), settingsPersistence: InMemorySettingsPersistence())
    XCTAssertEqual(env.row(.toggleRightPanel)?.icon, .symbol("rectangle.split.2x1"),
                   "Side Page command row uses the split icon")
    XCTAssertEqual(env.row(.sendToSideView)?.icon, .symbol("rectangle.split.2x1"),
                   "Send page to side command row uses the split icon")
    XCTAssertEqual(env.row(.openLinkInSplitScreen)?.icon, .symbol("rectangle.split.2x1"),
                   "Open link as side page shortcut listing uses the split icon")
    var layout = ButtonLayout.standard
    XCTAssertTrue(layout.setIcon(.emoji("🚀"), for: .sendToSideView))
    env.chosenIcon = { CommandIcons.icon(for: $0, in: layout) }
    XCTAssertEqual(env.row(.sendToSideView)?.icon, CommandIcons.spec(.emoji("🚀")),
                   "command icon override wins on Send page to side")
    XCTAssertEqual(env.row(.sendToSideView)?.iconChosen, true)
    XCTAssertEqual(env.row(.toggleRightPanel)?.icon, .symbol("rectangle.split.2x1"),
                   "overriding Send page to side leaves Open side page at the split icon")
    XCTAssertTrue(DrawnSymbolPreview.defaultNeighbors.contains("rectangle.split.2x1"),
                  "symbol preview neighbors include the split icon")
    XCTAssertFalse(DrawnSymbolPreview.defaultNeighbors.contains("sidebar.right"),
                   "symbol preview neighbors no longer show sidebar.right for Side Page")
  }
}
