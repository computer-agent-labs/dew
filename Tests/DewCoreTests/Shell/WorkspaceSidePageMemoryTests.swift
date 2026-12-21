import XCTest
@testable import DewCore

@MainActor
final class WorkspaceSidePageMemoryTests: ShellTestCase {
  private var library: BrowserLibrary!
  private var effects: RecordingEffects!
  private var preferences: Preferences!
  private var memory: WorkspaceSidePageMemory!
  private var actions: BrowserActions!

  override func setUp() async throws {
    try await super.setUp()
    library = Fixture.library()
    effects = RecordingEffects()
    preferences = Preferences(defaults: testDefaults)
    memory = WorkspaceSidePageMemory(defaults: testDefaults)
    actions = BrowserActions(library: library, preferences: preferences, effects: effects, sidePageMemory: memory)
  }

  private func page(_ name: String, in ws: Workspace, side: Bool = false) -> BrowserTab {
    let tab = Fixture.tab("https://\(name).example", title: name, in: ws)
    tab.displayInSideView = side
    return tab
  }

  // MARK: - Store & persistence

  func testPersistsNonPrivateWorkspacesOnlyAndPrunes() {
    let a = Fixture.workspace("A", in: library)
    let priv = Fixture.workspace("Private", in: library)
    priv.isPrivate = true
    let stale = Fixture.workspace("Stale", in: library)

    memory.setOpen(true, for: a)
    memory.setOpen(true, for: priv)
    memory.setOpen(true, for: stale)
    XCTAssertTrue(memory.isOpen(a))
    XCTAssertTrue(memory.isOpen(priv))

    let reloaded = WorkspaceSidePageMemory(defaults: testDefaults)
    XCTAssertTrue(reloaded.isOpen(a), "non-private workspace persists across relaunch")
    XCTAssertFalse(reloaded.isOpen(priv), "private workspace is never persisted to defaults")
    XCTAssertTrue(reloaded.isOpen(stale))

    // Turning a workspace private removes it from defaults while keeping in-memory state for this session.
    memory.workspaceTurnedPrivate(a.id)
    XCTAssertTrue(memory.isOpen(a))
    XCTAssertFalse(WorkspaceSidePageMemory(defaults: testDefaults).isOpen(a))

    // Pruning drops stale workspaces from both memory and defaults.
    memory.prune(keeping: [a.id])
    XCTAssertFalse(memory.isOpen(stale))
    XCTAssertFalse(memory.isOpen(priv))
    XCTAssertNil(testDefaults.stringArray(forKey: WorkspaceSidePageMemory.defaultsKey))
  }

  // MARK: - Workspace switching

  func testReopensSidePageAfterVisitingWorkspaceWithoutSidePage() {
    let a = Fixture.workspace("A", in: library)
    let b = Fixture.workspace("B", in: library)
    let aMain = page("a-main", in: a)
    let aSide = page("a-side", in: a, side: true)
    let bMain = page("b-main", in: b)
    actions.setPrimary(aMain, in: a)
    actions.setSecondary(aSide, in: a)
    actions.setPrimary(bMain, in: b)
    library.currentWorkspace = a

    effects.setSplitScreen(open: true)
    actions.goToWorkspace(b)
    XCTAssertFalse(effects.isSplitScreenOpen, "B has no side page: split screen closes")
    XCTAssertTrue(memory.isOpen(a), "A remembered its open side page")

    actions.goToWorkspace(a)
    XCTAssertTrue(effects.isSplitScreenOpen, "returning to A reopens its side page")
    XCTAssertTrue(a.secondaryTab === aSide)
  }

  func testDoesNotOpenClosedSidePageInAnotherWorkspace() {
    let a = Fixture.workspace("A", in: library)
    let c = Fixture.workspace("C", in: library)
    let aMain = page("a-main", in: a)
    let aSide = page("a-side", in: a, side: true)
    let cMain = page("c-main", in: c)
    let cSide = page("c-side", in: c, side: true)
    actions.setPrimary(aMain, in: a)
    actions.setSecondary(aSide, in: a)
    actions.setPrimary(cMain, in: c)
    actions.setSecondary(cSide, in: c)
    library.currentWorkspace = a

    // A has its side page open; C has a side page that was never opened (or was closed).
    effects.setSplitScreen(open: true)
    actions.goToWorkspace(c)
    XCTAssertFalse(effects.isSplitScreenOpen, "C's side page stays closed instead of inheriting A's open split")
    XCTAssertTrue(c.secondaryTab === cSide)

    // Returning to A reopens A's side page.
    actions.goToWorkspace(a)
    XCTAssertTrue(effects.isSplitScreenOpen)

    // Closing A's side page and switching away keeps A closed on return.
    effects.setSplitScreen(open: false)
    actions.goToWorkspace(c)
    XCTAssertFalse(effects.isSplitScreenOpen)
    actions.goToWorkspace(a)
    XCTAssertFalse(effects.isSplitScreenOpen, "A stays closed once the user closed its side page")
  }

  func testTracksMultipleWorkspacesIndependently() {
    let a = Fixture.workspace("A", in: library)
    let b = Fixture.workspace("B", in: library)
    let c = Fixture.workspace("C", in: library)
    let aSide = page("a-side", in: a, side: true)
    let bSide = page("b-side", in: b, side: true)
    _ = page("c-main", in: c)
    actions.setSecondary(aSide, in: a)
    actions.setSecondary(bSide, in: b)
    library.currentWorkspace = a

    // Open in A, open in B, visit C (no side page), return to B and A.
    effects.setSplitScreen(open: true)
    actions.goToWorkspace(b)
    XCTAssertFalse(effects.isSplitScreenOpen, "B wasn't open yet")
    effects.setSplitScreen(open: true)

    actions.goToWorkspace(c)
    XCTAssertFalse(effects.isSplitScreenOpen)

    actions.goToWorkspace(b)
    XCTAssertTrue(effects.isSplitScreenOpen, "B reopens")
    actions.goToWorkspace(a)
    XCTAssertTrue(effects.isSplitScreenOpen, "A stays open")

    // Close B only; A remains open.
    actions.goToWorkspace(b)
    effects.setSplitScreen(open: false)
    actions.goToWorkspace(a)
    XCTAssertTrue(effects.isSplitScreenOpen, "A still reopens")
    actions.goToWorkspace(b)
    XCTAssertFalse(effects.isSplitScreenOpen, "B stays closed")
  }

  func testNonSplitPanelsStayOpenAndPreserveWorkspaceSidePageMemory() {
    let a = Fixture.workspace("A", in: library)
    let b = Fixture.workspace("B", in: library)
    let aSide = page("a-side", in: a, side: true)
    _ = page("b-main", in: b)
    actions.setSecondary(aSide, in: a)
    library.currentWorkspace = a

    // Open A's side page, then open Downloads over it.
    effects.setSplitScreen(open: true)
    actions.goToWorkspace(b)
    XCTAssertTrue(memory.isOpen(a))
    actions.goToWorkspace(a)
    XCTAssertTrue(effects.isSplitScreenOpen)

    // Downloads open: switching A -> B keeps Downloads open and doesn't wipe A's memory.
    effects.panel = RightPanelShown(showing: true, view: .downloadManager)
    actions.goToWorkspace(b)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .downloadManager))
    XCTAssertTrue(memory.isOpen(a))

    // Ask Dew open: switching B -> A keeps Ask Dew open.
    effects.panel = RightPanelShown(showing: true, view: .assistant)
    actions.goToWorkspace(a)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .assistant))

    // Modal extension side panel open: switching A -> B leaves it alone and preserves A's memory.
    effects.panel = nil
    effects.isRightPanelModal = true
    actions.goToWorkspace(b)
    XCTAssertTrue(effects.isRightPanelModal)
    XCTAssertTrue(memory.isOpen(a))

    // Once the non-split panel closes in B, returning to A reopens A's side page.
    effects.isRightPanelModal = false
    effects.panel = RightPanelShown(showing: false, view: .sideWebView)
    actions.goToWorkspace(a)
    XCTAssertTrue(effects.isSplitScreenOpen)
  }

  func testGoToSideTabInAnotherWorkspaceDoesNotMarkDepartingWorkspaceOpen() {
    let a = Fixture.workspace("A", in: library)
    let b = Fixture.workspace("B", in: library)
    let aSide = page("a-side", in: a, side: true)
    let bSide = page("b-side", in: b, side: true)
    actions.setSecondary(aSide, in: a)
    actions.setSecondary(bSide, in: b)
    library.currentWorkspace = a
    effects.panel = RightPanelShown(showing: false, view: .sideWebView)

    // Jump straight from A (closed) to B's side page.
    actions.goToTab(bSide)
    XCTAssertTrue(library.currentWorkspace === b)
    XCTAssertTrue(effects.isSplitScreenOpen)
    XCTAssertFalse(memory.isOpen(a), "A was closed when leaving")
    XCTAssertTrue(memory.isOpen(b), "B's side page is now open")

    // Returning to A closes the split screen; returning to B reopens it.
    actions.goToWorkspace(a)
    XCTAssertFalse(effects.isSplitScreenOpen)
    actions.goToWorkspace(b)
    XCTAssertTrue(effects.isSplitScreenOpen)
  }

  func testAttachedPairDoesNotOverwriteLooseSidePageMemory() {
    let a = Fixture.workspace("A", in: library)
    let b = Fixture.workspace("B", in: library)
    let docs = page("docs", in: a)
    let mail = page("mail", in: a)
    let notes = page("notes", in: a, side: true)
    let aLoose = page("a-loose", in: a, side: true)
    let bSide = page("b-side", in: b, side: true)
    actions.setPrimary(mail, in: a)
    actions.setSecondary(aLoose, in: a)
    actions.setSecondary(bSide, in: b)
    library.currentWorkspace = a
    effects.panel = RightPanelShown(showing: false, view: .sideWebView)

    // Open B's loose side page so B remembers open, then come back to A (closed) and open an attached pair on A.
    actions.goToWorkspace(b)
    effects.setSplitScreen(open: true)
    actions.goToWorkspace(a)
    XCTAssertFalse(effects.isSplitScreenOpen)
    XCTAssertTrue(memory.isOpen(b))
    XCTAssertFalse(memory.isOpen(a))

    XCTAssertTrue(actions.attach(notes, to: docs))
    actions.goToTab(docs)
    XCTAssertTrue(effects.isSplitScreenOpen)

    // Leaving A while on a pair doesn't mark A's loose side page as open, and B still restores its open loose side page.
    actions.goToWorkspace(b)
    XCTAssertFalse(memory.isOpen(a))
    XCTAssertTrue(effects.isSplitScreenOpen, "B's remembered loose side page stays open")

    // Switching back to unpaired Mail in A keeps the split screen closed.
    actions.goToTab(mail)
    XCTAssertFalse(effects.isSplitScreenOpen)
  }

  func testFreshNewPagePrunedOnLeaveDoesNotReopenEmptySplitScreen() {
    let a = Fixture.workspace("A", in: library)
    let b = Fixture.workspace("B", in: library)
    _ = page("a-main", in: a)
    _ = page("b-main", in: b)
    library.currentWorkspace = a
    effects.panel = RightPanelShown(showing: false, view: .sideWebView)

    let fresh = actions.newPage(inSide: true, openCommandBar: false)
    XCTAssertNotNil(fresh)
    XCTAssertTrue(effects.isSplitScreenOpen)

    actions.goToWorkspace(b)
    XCTAssertNil(a.secondaryTab, "fresh New Page pruned on leaving A")
    XCTAssertFalse(memory.isOpen(a))

    actions.goToWorkspace(a)
    XCTAssertFalse(effects.isSplitScreenOpen)
  }

  func testArchiveAndDeleteForgetMemoryAndUndoRestoresIt() {
    let a = Fixture.workspace("A", in: library)
    let b = Fixture.workspace("B", in: library)
    let aSide = page("a-side", in: a, side: true)
    _ = page("b-main", in: b)
    actions.setSecondary(aSide, in: a)
    library.currentWorkspace = a

    effects.setSplitScreen(open: true)
    actions.archiveWorkspace(a)
    XCTAssertFalse(memory.isOpen(a), "archiving forgets side-page memory")
    XCTAssertFalse(effects.isSplitScreenOpen)

    _ = effects.performUndo()
    XCTAssertTrue(library.currentWorkspace === a)
    XCTAssertTrue(effects.isSplitScreenOpen, "undoing archive restores A's side page")

    actions.deleteWorkspace(a)
    XCTAssertFalse(memory.isOpen(a), "deleting forgets side-page memory")
    _ = effects.performUndo()
    XCTAssertTrue(library.currentWorkspace === a)
    XCTAssertTrue(effects.isSplitScreenOpen, "undoing delete restores A's side page")
  }

  func testEnteringAgentsWithAskDewOpenRestoresAgentsSidePageOrClosesAskDew() {
    let a = Fixture.workspace("A", in: library)
    let hub = actions.ensureAgents()
    _ = page("a-main", in: a)
    let hubChat = page("hub-chat", in: hub)
    let hubSide = page("hub-side", in: hub, side: true)
    actions.setPrimary(hubChat, in: hub)
    actions.setSecondary(hubSide, in: hub)
    library.currentWorkspace = hub

    // Open Agents' side page, then move to A and open Ask Dew (auto-collapse off).
    effects.setSplitScreen(open: true)
    actions.goToWorkspace(a)
    XCTAssertTrue(memory.isOpen(hub))

    preferences.autoCollapseAskDew = false
    effects.panel = RightPanelShown(showing: true, view: .assistant)
    actions.goToWorkspace(hub)
    XCTAssertTrue(effects.isSplitScreenOpen, "entering Agents collapses Ask Dew and restores Agents' remembered side page")
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .sideWebView))

    // Close Agents' side page, go back to A, open Ask Dew, and re-enter Agents: Ask Dew closes and side stays closed.
    effects.setSplitScreen(open: false)
    actions.goToWorkspace(a)
    XCTAssertFalse(memory.isOpen(hub))

    effects.panel = RightPanelShown(showing: true, view: .assistant)
    actions.goToWorkspace(hub)
    XCTAssertFalse(effects.isSplitScreenOpen)
    XCTAssertEqual(effects.panel?.showing, false, "Ask Dew closes when entering Agents with no open side page")
  }

  func testCrossWorkspaceCreateSideTabDoesNotMarkDepartingOpenAndOpensDestination() {
    let a = Fixture.workspace("A", in: library)
    let b = Fixture.workspace("B", in: library)
    let aSide = page("a-side", in: a, side: true)
    _ = page("b-main", in: b)
    actions.setSecondary(aSide, in: a)
    library.currentWorkspace = a
    effects.panel = RightPanelShown(showing: false, view: .sideWebView)

    let created = actions.createTab(in: b, url: URL(string: "https://side.example")!, switchToTab: true, displayInSideView: true)
    XCTAssertNotNil(created)
    XCTAssertTrue(library.currentWorkspace === b)
    XCTAssertTrue(effects.isSplitScreenOpen, "destination opens its newly created side page")
    XCTAssertFalse(memory.isOpen(a), "departing workspace A was closed and must stay closed")
    XCTAssertTrue(memory.isOpen(b), "destination workspace B remembers its open side page")

    actions.goToWorkspace(a)
    XCTAssertFalse(effects.isSplitScreenOpen)
    actions.goToWorkspace(b)
    XCTAssertTrue(effects.isSplitScreenOpen)
  }

  func testEnteringAgentsAfterAwayDoesNotClearDepartingSidePageMemory() {
    let a = Fixture.workspace("A", in: library)
    let hub = actions.ensureAgents()
    let aSide = page("a-side", in: a, side: true)
    let hubSide = page("hub-side", in: hub, side: true)
    actions.setSecondary(aSide, in: a)
    actions.setSecondary(hubSide, in: hub)
    library.currentWorkspace = a
    effects.setSplitScreen(open: true)

    let homeCallsBefore = effects.sideHomeShown
    effects.onHubEnteredAfterAway = { [weak self] enteredHub in
      // Mirrors `selectHubNewChat` clearing the hub's side page before `switchWorkspace` leaves A.
      self?.actions.setSecondary(nil, in: enteredHub)
    }

    actions.goToWorkspace(hub)
    XCTAssertEqual(effects.sideHomeShown, homeCallsBefore, "clearing a background workspace's secondary tab must not show Side Home on A")
    XCTAssertTrue(memory.isOpen(a), "A's open side-page memory is preserved")
    XCTAssertFalse(effects.isSplitScreenOpen, "hub opened on New chat with no side page")

    actions.goToWorkspace(a)
    XCTAssertTrue(effects.isSplitScreenOpen, "returning to A reopens A's side page")
  }

  func testExtensionSidePanelUpdatesReturnStateForDestinationInBothDirections() {
    let a = Fixture.workspace("A", in: library)
    let b = Fixture.workspace("B", in: library)
    let aSide = page("a-side", in: a, side: true)
    let bSide = page("b-side", in: b, side: true)
    actions.setSecondary(aSide, in: a)
    actions.setSecondary(bSide, in: b)
    library.currentWorkspace = a
    memory.setOpen(true, for: a)
    memory.setOpen(false, for: b)

    // Direction 1: A (open) -> B (closed) while an extension side panel covers the right panel.
    effects.panel = nil
    effects.isRightPanelModal = true
    actions.goToWorkspace(b)
    XCTAssertEqual(effects.extensionSidePanelReturnUpdates, [false])
    XCTAssertTrue(memory.isOpen(a))

    // Direction 2: B (closed) -> A (open) while an extension side panel covers the right panel.
    actions.goToWorkspace(a)
    XCTAssertEqual(effects.extensionSidePanelReturnUpdates, [false, true])
    XCTAssertFalse(memory.isOpen(b))
  }

  func testAttachingVisibleMainPageSuppressesSidePageMemorySyncDuringTransition() {
    let a = Fixture.workspace("A", in: library)
    let visible = page("visible", in: a)
    let target = page("target", in: a)
    let loose = page("loose", in: a, side: true)
    actions.setPrimary(visible, in: a)
    actions.setSecondary(loose, in: a)
    library.currentWorkspace = a
    effects.panel = RightPanelShown(showing: false, view: .sideWebView)
    XCTAssertFalse(memory.isOpen(a))

    // Mirrors `AppState.syncCurrentWorkspaceSidePageMemory()` reacting synchronously to `setSplitScreen`.
    var callbackObservedSuppression = false
    effects.onSetSplitScreen = { [weak self] open in
      guard let self else { return }
      if self.actions.suppressesSidePageMemorySync {
        callbackObservedSuppression = true
        return
      }
      if let ws = self.library.currentWorkspace, !self.actions.isShowingAttachedPair(ws) {
        self.memory.setOpen(open, for: ws)
      }
    }

    XCTAssertTrue(actions.attach(visible, to: target))
    XCTAssertTrue(callbackObservedSuppression, "attach suppresses synchronous memory sync while opening the pair")
    XCTAssertFalse(memory.isOpen(a), "attaching the visible main page must not mark loose side-page memory open")
  }

  func testSettingOffCollapsesLooseSidePageOnWorkspaceSwitch() {
    preferences.rememberSidePagePerWorkspace = false
    let a = Fixture.workspace("A", in: library)
    let b = Fixture.workspace("B", in: library)
    let c = Fixture.workspace("C", in: library)
    let aSide = page("a-side", in: a, side: true)
    let bSide = page("b-side", in: b, side: true)
    actions.setSecondary(aSide, in: a)
    actions.setSecondary(bSide, in: b)
    library.currentWorkspace = a
    effects.setSplitScreen(open: true)

    // A (loose Side Page open) -> B (also has a loose Side Page): collapses instead of staying open.
    actions.goToWorkspace(b)
    XCTAssertFalse(effects.isSplitScreenOpen)
    XCTAssertFalse(memory.isOpen(a))
    XCTAssertFalse(memory.isOpen(b))

    // B -> A: stays collapsed when returning.
    actions.goToWorkspace(a)
    XCTAssertFalse(effects.isSplitScreenOpen)

    // Open in A again -> C (no Side Page) -> back to A: collapses and stays collapsed.
    effects.setSplitScreen(open: true)
    actions.goToWorkspace(c)
    XCTAssertFalse(effects.isSplitScreenOpen)
    actions.goToWorkspace(a)
    XCTAssertFalse(effects.isSplitScreenOpen)

    // Re-enabling the setting later does not unexpectedly reopen A after it already collapsed.
    preferences.rememberSidePagePerWorkspace = true
    actions.goToWorkspace(c)
    actions.goToWorkspace(a)
    XCTAssertFalse(effects.isSplitScreenOpen)
  }

  func testSettingOffKeepsAttachedPairsAndExplicitSideJumpAndUpdatesExtensionReturn() {
    preferences.rememberSidePagePerWorkspace = false
    let a = Fixture.workspace("A", in: library)
    let b = Fixture.workspace("B", in: library)
    let aSide = page("a-side", in: a, side: true)
    let bMain = page("b-main", in: b)
    let bAttached = page("b-attached", in: b, side: true)
    let bLoose = page("b-loose", in: b, side: true)
    actions.setSecondary(aSide, in: a)
    actions.setPrimary(bMain, in: b)
    XCTAssertTrue(actions.attach(bAttached, to: bMain))
    library.currentWorkspace = a
    effects.setSplitScreen(open: true)

    // Attached pair in destination still opens even when per-workspace loose memory is off.
    actions.goToWorkspace(b)
    XCTAssertTrue(effects.isSplitScreenOpen)
    XCTAssertTrue(b.secondaryTab === bAttached)

    // Explicit cross-workspace jump to a loose side page still opens it.
    let c = Fixture.workspace("C", in: library)
    let cSide = page("c-side", in: c, side: true)
    actions.setSecondary(cSide, in: c)
    actions.goToTab(cSide)
    XCTAssertTrue(effects.isSplitScreenOpen)
    XCTAssertTrue(library.currentWorkspace === c)

    // Extension side panel covering the right panel records closed return state when switching while setting is off.
    XCTAssertTrue(actions.detach(bAttached))
    actions.setSecondary(bLoose, in: b)
    memory.setOpen(true, for: b)
    effects.panel = nil
    effects.isRightPanelModal = true
    actions.goToWorkspace(b)
    XCTAssertEqual(effects.extensionSidePanelReturnUpdates, [false])
  }

  func testRememberSidePageSettingWiring() throws {
    XCTAssertTrue(preferences.rememberSidePagePerWorkspace, "on by default")
    let context = PreviewCommandContext.sample()
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())

    XCTAssertEqual(try DewSettings.set("remember-side-page-per-workspace", to: "on", env: env), "true")
    XCTAssertTrue(context.boolPreference(.rememberSidePagePerWorkspace))
    XCTAssertEqual(DewSettings.setting("remember-side-page-per-workspace")?.get(env), "true")
    XCTAssertEqual(try DewSettings.set("remember-side-page-per-workspace", to: "off", env: env), "false")
    XCTAssertFalse(context.boolPreference(.rememberSidePagePerWorkspace))
    XCTAssertEqual(DewSettings.setting("remember-side-page-per-workspace")?.get(env), "false")

    XCTAssertTrue(DewSettings.syncs("remember-side-page-per-workspace"))
    XCTAssertTrue(LiveSyncRecords.syncedSwitches.contains(.rememberSidePagePerWorkspace))
    XCTAssertEqual(DewSettings.helpAccess("remember-side-page-per-workspace"), .card)
    XCTAssertTrue(UIAnchors.isPointable("settings.remember-side-page-per-workspace"))
    XCTAssertEqual(UIAnchors.describe("settings.remember-side-page-per-workspace"),
                   "Remember Side Page per workspace, in Settings › Pages & Links.")

    let entries = SettingsSearch.entries()
    let entry = try XCTUnwrap(entries.first { $0.anchor == "settings.remember-side-page-per-workspace" })
    XCTAssertEqual(entry.label, "Remember Side Page per workspace")
    XCTAssertEqual(entry.tab, .pagesAndLinks)
    XCTAssertEqual(entry.path, "Pages & Links › Pages")
    XCTAssertEqual(entry.subtitle, SettingsSearch.rememberSidePagePerWorkspaceLine)
    XCTAssertEqual(SettingsSearch.search("remember side page", in: entries).first?.anchor,
                   "settings.remember-side-page-per-workspace")

    let lazy = LazySearchSettings.rows(for: "remember side page on", env: env)
    XCTAssertEqual(lazy.first?.key, "remember-side-page-per-workspace")
    XCTAssertEqual(lazy.first?.target, "true")
    XCTAssertEqual(lazy.first?.verb, "Turn on")
  }

  func testCloseSidePageOnNavigationSettingClosesLooseSidePage() throws {
    let ws = Fixture.workspace("W", in: library)
    let first = page("first", in: ws)
    let second = page("second", in: ws)
    let side = page("side", in: ws, side: true)
    actions.setPrimary(first, in: ws)
    actions.setSecondary(side, in: ws)
    library.currentWorkspace = ws
    effects.setSplitScreen(open: true)

    XCTAssertFalse(preferences.closeSidePageOnNavigation, "off by default")
    actions.goToTab(second)
    XCTAssertTrue(effects.isSplitScreenOpen, "the default keeps the Side Page open")

    preferences.closeSidePageOnNavigation = true
    actions.goToTab(first)
    effects.setSplitScreen(open: true)
    actions.goToTab(second)
    XCTAssertFalse(effects.isSplitScreenOpen, "navigation closes the Side Page")
    XCTAssertTrue(ws.secondaryTab === side, "the Side Page stays available in the sidebar")
    XCTAssertFalse(memory.isOpen(ws), "closed navigation clears remembered open state")

    let context = PreviewCommandContext.sample()
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    XCTAssertEqual(try DewSettings.set("close-side-page-on-navigation", to: "on", env: env), "true")
    XCTAssertTrue(context.boolPreference(.closeSidePageOnNavigation))
    XCTAssertTrue(DewSettings.syncs("close-side-page-on-navigation"))
    XCTAssertTrue(LiveSyncRecords.syncedSwitches.contains(.closeSidePageOnNavigation))
    XCTAssertEqual(DewSettings.helpAccess("close-side-page-on-navigation"), .card)
    XCTAssertTrue(UIAnchors.isPointable("settings.close-side-page-on-navigation"))
    XCTAssertEqual(UIAnchors.describe("settings.close-side-page-on-navigation"),
                   "Close Side Page when navigating, in Settings › Pages & Links.")
    XCTAssertEqual(try DewSettings.set("close-side-page-on-navigation", to: "off", env: env), "false")
    let entries = SettingsSearch.entries()
    let entry = try XCTUnwrap(entries.first { $0.anchor == "settings.close-side-page-on-navigation" })
    XCTAssertEqual(entry.label, "Close Side Page when navigating")
    XCTAssertEqual(entry.subtitle, SettingsSearch.closeSidePageOnNavigationLine)
    let lazy = LazySearchSettings.rows(for: "close side page on navigation on", env: env)
    XCTAssertEqual(lazy.first?.key, "close-side-page-on-navigation")
    XCTAssertEqual(lazy.first?.target, "true")
    XCTAssertEqual(lazy.first?.verb, "Turn on")
  }

  func testCloseSidePageOnNavigationSettingClosesLooseSidePageWhenSteppingPages() {
    let ws = Fixture.workspace("W", in: library)
    let first = page("first-step", in: ws)
    let second = page("second-step", in: ws)
    let side = page("side-step", in: ws, side: true)
    actions.setPrimary(first, in: ws)
    actions.setSecondary(side, in: ws)
    library.currentWorkspace = ws
    effects.setSplitScreen(open: true)
    preferences.closeSidePageOnNavigation = true

    actions.goToNextTab()
    XCTAssertFalse(effects.isSplitScreenOpen, "next-page navigation closes the loose Side Page")

    effects.setSplitScreen(open: true)
    actions.goToPreviousTab()
    XCTAssertFalse(effects.isSplitScreenOpen, "previous-page navigation closes the loose Side Page")
  }

  func testCloseSidePageOnNavigationSettingClosesDestinationWorkspaceSidePage() {
    let a = Fixture.workspace("A", in: library)
    let b = Fixture.workspace("B", in: library)
    let aMain = page("a-main-navigation", in: a)
    let aSide = page("a-side-navigation", in: a, side: true)
    let bMain = page("b-main-navigation", in: b)
    let bSide = page("b-side-navigation", in: b, side: true)
    actions.setPrimary(aMain, in: a)
    actions.setSecondary(aSide, in: a)
    actions.setPrimary(bMain, in: b)
    actions.setSecondary(bSide, in: b)
    memory.setOpen(true, for: b)
    library.currentWorkspace = a
    effects.setSplitScreen(open: true)
    preferences.closeSidePageOnNavigation = true

    actions.goToTab(bMain)

    XCTAssertTrue(library.currentWorkspace === b)
    XCTAssertFalse(effects.isSplitScreenOpen, "cross-workspace navigation closes the destination's loose Side Page")
    XCTAssertTrue(b.secondaryTab === bSide, "the destination Side Page stays available in the sidebar")
    XCTAssertFalse(memory.isOpen(b), "cross-workspace navigation clears destination memory")
  }

  func testCloseSidePageOnNavigationSettingKeepsAttachedPair() {
    let ws = Fixture.workspace("W", in: library)
    let first = page("first-pair", in: ws)
    let second = page("second-pair", in: ws)
    let loose = page("loose-pair", in: ws, side: true)
    let attached = page("attached-pair", in: ws, side: true)
    actions.setPrimary(first, in: ws)
    actions.setSecondary(loose, in: ws)
    XCTAssertTrue(actions.attach(attached, to: second))
    library.currentWorkspace = ws
    effects.setSplitScreen(open: true)
    preferences.closeSidePageOnNavigation = true

    actions.goToTab(second)

    XCTAssertTrue(ws.secondaryTab === attached, "the attached Side Page follows its main page")
    XCTAssertTrue(effects.isSplitScreenOpen, "attached pairs remain visible during navigation")
  }

  func testCloseSidePageOnNavigationSettingClosesWhenLeavingAnOpenFavorite() {
    let ws = Fixture.workspace("W", in: library)
    let favorite = page("favorite-navigation", in: ws)
    let underlying = page("underlying-navigation", in: ws)
    let side = page("side-favorite-navigation", in: ws, side: true)
    actions.setPrimary(favorite, in: ws)
    actions.setSecondary(side, in: ws)
    library.currentWorkspace = ws
    effects.setSplitScreen(open: true)
    preferences.closeSidePageOnNavigation = true
    XCTAssertTrue(actions.makeFavorite(favorite))
    XCTAssertTrue(library.activeFavorite === favorite)
    effects.setSplitScreen(open: true)

    actions.goToTab(underlying)

    XCTAssertFalse(effects.isSplitScreenOpen, "returning from an open favorite closes the loose Side Page")
  }

  func testCloseSidePageOnNavigationSettingKeepsSidePageWhenReusingNewPage() {
    let ws = Fixture.workspace("W", in: library)
    let main = page("new-page-navigation", in: ws)
    let side = page("side-new-page-navigation", in: ws, side: true)
    actions.setPrimary(main, in: ws)
    actions.setSecondary(side, in: ws)
    library.currentWorkspace = ws
    effects.setSplitScreen(open: true)
    preferences.closeSidePageOnNavigation = true

    _ = actions.newPage()
    effects.setSplitScreen(open: true)
    _ = actions.newPage()

    XCTAssertTrue(effects.isSplitScreenOpen, "reusing the same New Page does not close the loose Side Page")
  }
}
