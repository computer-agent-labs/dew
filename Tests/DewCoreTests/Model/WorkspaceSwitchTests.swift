import XCTest
@testable import DewCore

/// Going from one workspace to another: what the window lands on ("When switching workspaces"), next and previous, a New
/// Page given up, and what's left when the person's last workspace goes.
@MainActor
final class WorkspaceSwitchTests: XCTestCase {
  private var library: BrowserLibrary!
  private var home: Workspace!
  private var actions: BrowserActions!
  private var effects: RecordingEffects!

  override func setUp() async throws {
    library = Fixture.library()
    home = Fixture.workspace("Home", in: library)
    library.currentWorkspace = home
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("switch-"))!), effects: effects)
  }

  // MARK: The person's last workspace

  /// Archived or deleted, there's a fresh Home in its place, before Agent hub. Undo brings the workspace back with its
  /// pages and takes the Home away, unless something was put in it.
  func testTheLastWorkspaceGoingMakesAHomeThatUndoTakesAwayUntouched() throws {
    let agents = actions.ensureAgents()
    home.title = "Mine"
    let page = Fixture.tab("https://a.example", in: home)
    actions.goToTab(page)
    for archives in [false, true] {
      let why = archives ? "archived" : "deleted"
      if archives { actions.archiveWorkspace(home) } else { actions.deleteWorkspace(home) }
      let fresh = try XCTUnwrap(library.currentWorkspace, why)
      XCTAssertEqual(library.workspaces.map(\.id), [fresh.id, agents.id], why)
      XCTAssertFalse(fresh === home || fresh.isSpecial || fresh.isPrivate, why)
      XCTAssertEqual(fresh.title, "Home", why)
      effects.performUndo()
      XCTAssertEqual(library.workspaces.map(\.id), [home.id, agents.id], "\(why): the untouched Home goes")
      XCTAssertTrue(library.currentWorkspace === home, why)
      XCTAssertTrue(home.primaryTab === page, why)
      XCTAssertFalse(library.archivedWorkspaces.contains(home), why)
    }

    actions.deleteWorkspace(home)
    let used = try XCTUnwrap(library.currentWorkspace)
    let kept = Fixture.tab("https://kept.example", in: used)
    effects.performUndo()
    XCTAssertTrue(library.currentWorkspace === home)
    XCTAssertTrue(library.workspaces.contains(used), "a page was opened in it: it stays")
    XCTAssertEqual(used.tabs, [kept])
  }

  /// The same with Agent hub in front, which stays there; and a window with only the hub to open on gets a Home.
  func testTheLastWorkspaceDeletedFromAgentHubStillLeavesThePersonOne() throws {
    let agents = actions.ensureAgents()
    home.title = "Mine"
    library.currentWorkspace = agents
    actions.deleteWorkspace(home)
    XCTAssertTrue(library.currentWorkspace === agents)
    XCTAssertEqual(library.regularVisibleWorkspaces.map(\.title), ["Home"])
    effects.performUndo()
    XCTAssertEqual(library.workspaces.map(\.id), [home.id, agents.id])
    XCTAssertTrue(library.currentWorkspace === home)

    library.currentWorkspace = nil
    library.removeFromWorkspaces(home)
    let made = actions.ensureWorkspaceExists()
    XCTAssertFalse(made.isSpecial, "never the hub")
    XCTAssertTrue(library.currentWorkspace === made)
  }

  // MARK: A New Page given up

  /// ⌘T, then a page copied into Side from its bar (⌘⇧⏎): the New Page doesn't stay in Main, Main goes back to the page
  /// it showed. With no other page for Main, the New Page stays.
  func testAPagePickedIntoSideFromANewPagesBarDropsTheNewPage() throws {
    let a = Fixture.tab("https://a.example", in: home)
    actions.goToTab(a)
    let homeNewPage = try XCTUnwrap(actions.newPage(openCommandBar: false))
    let homeCopy = try XCTUnwrap(actions.duplicateTab(a, in: home, switchToTab: true, openInSide: true))
    actions.dropNewPageAfterSidePick(homeNewPage, sideBefore: homeCopy.id)
    XCTAssertTrue(home.primaryTab === homeNewPage, "Side shows what it showed as the bar opened: the pick put nothing there")
    actions.dropNewPageAfterSidePick(homeNewPage, sideBefore: nil)
    XCTAssertTrue(home.primaryTab === a && home.secondaryTab === homeCopy)
    XCTAssertFalse(home.tabs.contains(homeNewPage))
    XCTAssertEqual(home.liveState.focusedOn, .secondary, "the keyboard stays on the copy")
    XCTAssertTrue(effects.undoStack.isEmpty)

    // Nothing else for Main: the New Page stays rather than an empty pane.
    let empty = Fixture.workspace("Empty", in: library)
    actions.goToWorkspace(empty)
    let only = try XCTUnwrap(actions.newPage(openCommandBar: false))
    let other = try XCTUnwrap(actions.duplicateTab(a, in: empty, switchToTab: true, openInSide: true))
    actions.dropNewPageAfterSidePick(only, sideBefore: nil)
    XCTAssertTrue(empty.primaryTab === only && empty.secondaryTab === other)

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

  // MARK: A workspace emptied

  /// Come to by a ⌥[ walk, a workspace's last page moved to another: the window follows the page there.
  func testMovingTheLastPageAfterAWalkFollowsThePage() {
    let reading = Fixture.workspace("Reading", in: library)
    let work = Fixture.workspace("Work", in: library)
    let page = Fixture.tab("https://only.example", in: reading)
    let a = Fixture.tab("https://a.example", in: home)
    let b = Fixture.tab("https://b.example", in: work)
    actions.goToTab(page)
    actions.goToTab(a)
    actions.goToTab(b)
    actions.goToPreviousLastAccessedTab(from: b)
    actions.goToPreviousLastAccessedTab(from: a)
    XCTAssertTrue(library.currentWorkspace === reading)
    actions.voluntaryChange = false
    actions.moveTab(page, to: work)
    XCTAssertTrue(page.workspace === work)
    XCTAssertTrue(library.currentWorkspace === work, "the window follows the page")
    XCTAssertTrue(work.primaryTab === page)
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
    let agents = actions.ensureAgents()
    let order = library.workspaces.map(\.displayTitle)
    XCTAssertTrue(library.workspaces.contains(made), "made is open: \(order)")
    XCTAssertLessThan(library.workspaces.firstIndex(of: made) ?? .max, library.workspaces.firstIndex(of: agents) ?? .min, "before Agent hub: \(order)")
    XCTAssertEqual(effects.undoStack.map { $0.stack }, [false, true], "one Undo for both moves")
    effects.performUndo()
    XCTAssertEqual(home.tabs, [a, b])
    XCTAssertTrue(library.workspaces.contains(made), "emptied, it stays")
  }

  // MARK: Next and previous

  /// ⌘↓ / ⌘↑ go round the person's workspaces, never onto Agent hub; from the hub they go back to the one used last or on to
  /// the next.
  func testNextAndPreviousGoRoundThePersonsWorkspacesPastAgentHub() {
    let work = actions.createWorkspace(title: "Work", icon: "💼", goTo: false)
    let play = actions.createWorkspace(title: "Play", icon: "🎲", goTo: false)
    let agents = actions.ensureAgents()
    library.currentWorkspace = home
    var down: [Workspace] = []
    for _ in 0..<3 { actions.goToNextWorkspace(); down.append(library.currentWorkspace!) }
    XCTAssertEqual(down.map(\.id), [work, play, home].map(\.id))
    XCTAssertTrue(work.tabs.isEmpty, "passing through one makes no page")
    var up: [Workspace] = []
    for _ in 0..<3 { actions.goToPreviousWorkspace(); up.append(library.currentWorkspace!) }
    XCTAssertEqual(up.map(\.id), [play, work, home].map(\.id))

    for (back, expected) in [(true, work), (false, play)] {
      for (n, ws) in [home!, play, work].enumerated() { ws.liveState.lastAccessed = Date(timeIntervalSince1970: Double(n)) }
      library.currentWorkspace = agents
      if back { actions.goToPreviousWorkspace() } else { actions.goToNextWorkspace() }
      XCTAssertTrue(library.currentWorkspace === expected, expected.displayTitle)
    }
  }

  // MARK: When switching workspaces = New page

  /// Default (`.lastVisited`) lands on the destination workspace's last visited page without opening a New Page.
  /// With `.newPage`, switching lands on a fresh New Page with its command bar without activating the last visited
  /// page; Esc stays in that workspace and loads that page.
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

  /// With "Allow multiple empty pages" on, a New Page a switch lands on still goes when it's left unused; one the person
  /// asked for stays and is landed on again, and so does one with something typed in its search.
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

    // Something typed in its search: left for another workspace it stays, and the next switch lands on it.
    let env = CommandEnvironment(context: PreviewCommandContext.sample(), settingsPersistence: InMemorySettingsPersistence())
    let search = LazySearchModel(env: env, request: LazySearchRequest(createLastTab: true))
    search.searchText = "later"
    actions.goToWorkspace(work)
    let typed = try XCTUnwrap(work.primaryTab)
    typed.liveState.searchModel = search
    actions.goToWorkspace(home, opensNewPage: false)
    XCTAssertEqual(work.tabs.filter(\.isFreshNewPage), [typed])
    actions.goToWorkspace(work)
    XCTAssertTrue(work.primaryTab === typed)
    XCTAssertEqual(work.tabs.filter(\.isFreshNewPage), [typed])
    actions.discardNewPage(typed)
    XCTAssertEqual(work.tabs, [workPage], "Esc still gives it up")
    actions.goToWorkspace(home, opensNewPage: false)

    // ⌘T on the page landed on: both are the person's now.
    actions.goToWorkspace(work)
    let asked = try XCTUnwrap(actions.newPage(openCommandBar: false))
    actions.goToWorkspace(home, opensNewPage: false)
    XCTAssertEqual(work.tabs.filter(\.isFreshNewPage).count, 2)
    actions.goToWorkspace(work)
    XCTAssertTrue(work.primaryTab === asked, "an empty page shown there already is the one landed on")
    XCTAssertEqual(work.tabs.filter(\.isFreshNewPage).count, 2)
    for page in work.tabs where page.isFreshNewPage { actions.removeTab(page) }
    actions.goToWorkspace(home, opensNewPage: false)

    actions.preferences.multipleEmptyPages = false
    actions.goToWorkspace(work)
    let off = try XCTUnwrap(work.primaryTab)
    off.liveState.searchDraft = search.draft
    XCTAssertNil(off.takeSearchDraft(), "the switch off: no text comes back")
    off.liveState.searchModel = search
    actions.goToWorkspace(home, opensNewPage: false)
    XCTAssertEqual(work.tabs, [workPage], "and the page goes, as ever")
  }

  /// Empty workspace, attached side page, and excluded transitions (`goToTab`, Agents, Playground, other window,
  /// `createWorkspace`, same workspace) all behave cleanly under `.newPage`.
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

    // Agents' chats are no place to go: the window stays, with no New Page made among them.
    let beforeAgents = effects.newPageCommandBarRequests.count
    actions.goToWorkspace(agents)
    XCTAssertTrue(library.currentWorkspace === empty)
    XCTAssertFalse(agents.tabs.contains(where: \.isFreshNewPage))
    XCTAssertEqual(effects.newPageCommandBarRequests.count, beforeAgents)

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
