import XCTest
@testable import DewCore

/// Chats and agents' pages in any workspace (`BrowserActions+ChatRows`): rows that point at them, never the things
/// themselves.
@MainActor
final class ChatRowsTests: XCTestCase {
  private var library: BrowserLibrary!
  private var home: Workspace!
  private var other: Workspace!
  private var actions: BrowserActions!
  private var effects: RecordingEffects!

  override func setUp() async throws {
    library = Fixture.library()
    home = Fixture.workspace("Home", in: library)
    other = Fixture.workspace("Other", in: library)
    library.currentWorkspace = home
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("chat-rows-"))!),
                             effects: effects)
  }

  private func chat(_ title: String = "Gift") -> UUID {
    let made = AgentThread(title: title, sourceWorkspaceID: home.id, sourceProfileID: BrowserProfile.personalID, surface: .panel)
    actions.openAgentThread(made)
    return made.id
  }

  private func page(_ path: String, of chat: UUID) throws -> BrowserTab {
    try XCTUnwrap(actions.openInAgentThread(URL(string: "https://example.com/\(path)")!, thread: chat))
  }

  func testAgentsChatsHaveNoWorkspaceToGoTo() {
    let store = actions.ensureAgents()
    XCTAssertFalse(library.visibleWorkspaces.contains(store))
    actions.goToWorkspace(store)
    XCTAssertTrue(library.currentWorkspace === home, "the window stays")
    XCTAssertEqual(effects.allChatsShown, 1, "Ask Dew's list instead")
  }

  func testAChatAskedFromANewPageTakesItsPlace() throws {
    let id = chat()
    let above = Fixture.tab("https://above.com", title: "above", in: home)
    let empty = try XCTUnwrap(actions.newPage(in: home, openCommandBar: false))
    empty.parent = above
    empty.liveState.keptForExtension = true
    XCTAssertTrue(actions.openChatInMain(id))
    XCTAssertFalse(empty.liveState.keptForExtension, "an extension's tab behind it goes")
    XCTAssertTrue(home.primaryTab === empty && home.chatInMain == id, "the New Page is the chat")
    XCTAssertNil(empty.parent, "no page's subpage")
    XCTAssertEqual(home.tabs.filter { DewPage.agentThreadID($0.url) == id }.count, 1)
    XCTAssertTrue(actions.openChatInMain(id))
    XCTAssertEqual(home.tabs.filter { DewPage.agentThreadID($0.url) == id }.count, 1, "one row, however often it's opened")
  }

  func testClosingARowKeepsTheChatAndItsPages() throws {
    let id = chat(), first = try page("a", of: id)
    actions.openChatInMain(id)
    XCTAssertTrue(actions.openAgentPageBeside(first))
    XCTAssertTrue(home.secondaryTab.map(library.shownPage) === first && first.workspace?.isAgents == true, "beside it, still its chat's")
    XCTAssertFalse(actions.canSwapPanes(in: home), "a chat and its page keep their panes")
    actions.removeTab(try XCTUnwrap(home.chatRow(of: id)))
    XCTAssertNil(home.chatRow(of: id))
    XCTAssertFalse(home.tabs.contains { DewPage.agentPageID($0.url) != nil }, "no side page left on its own")
    XCTAssertNil(library.agentThread(id)?.archivedAt)
    XCTAssertFalse(first.liveState.pendingDeletion)
  }

  func testGoingBackIsThroughRowsNeverAnAgentsPageItself() throws {
    let id = chat(), first = try page("a", of: id)
    let mine = Fixture.tab("https://mine.com", title: "mine", in: home), next = Fixture.tab("https://next.com", title: "next", in: home)
    func show(_ tab: BrowserTab, secondsAgo: Double) { actions.goToTab(tab); tab.lastAccessed = Date(timeIntervalSinceNow: -secondsAgo) }
    show(next, secondsAgo: 40)
    show(mine, secondsAgo: 30)
    XCTAssertTrue(actions.openAgentPageInMain(first))
    let row = try XCTUnwrap(home.agentPageRow(of: first.id))
    row.lastAccessed = Date(timeIntervalSinceNow: -20)
    first.lastAccessed = Date(timeIntervalSinceNow: -10)  // Stamped as it's drawn, after its row.
    actions.goToPreviousLastAccessedTab(from: row)
    XCTAssertTrue(home.primaryTab === mine, "back to the page before it")
    actions.goToNextLastAccessedTab(from: mine)
    XCTAssertTrue(home.primaryTab === row, "and forward to its row")

    actions.preferences.pageAfterClosing = .lastVisited
    actions.removeTab(row)
    XCTAssertTrue(home.primaryTab === mine, "closed: the page last visited")
    XCTAssertNil(home.agentPageRow(of: first.id), "it isn't opened again")
    XCTAssertTrue(actions.openAgentPageInMain(first))
    actions.voluntaryChange = false
    first.lastAccessed = Date()
    actions.removeTab(try XCTUnwrap(home.agentPageRow(of: first.id)))
    XCTAssertTrue(home.primaryTab === mine && home.agentPageRow(of: first.id) == nil, "nor after a change the person didn't make")
  }

  func testAClosedChatsRowComesBackOnce() throws {
    let id = chat()
    actions.openChatInMain(id)
    let row = try XCTUnwrap(home.chatRow(of: id))
    actions.removeTab(row)
    XCTAssertTrue(actions.restoreClosedPage(row), "its close is undone")
    XCTAssertTrue(home.chatRow(of: id) === row && home.chatInMain == id)

    actions.removeTab(row)
    actions.openChatInMain(id)
    let newer = try XCTUnwrap(home.chatRow(of: id))
    XCTAssertFalse(actions.restoreClosedPage(row))
    XCTAssertTrue(home.chatRow(of: id) === newer, "opened again since: that row, not two")

    actions.removeTab(newer)
    actions.deleteAgentThread(id)
    XCTAssertFalse(actions.restoreClosedPage(newer))
    XCTAssertNil(home.chatRow(of: id), "no row for a chat that's gone")
  }

  func testAnotherPageBesideTheChatTakesTheFirstOnesPlace() throws {
    let id = chat(), first = try page("a", of: id), second = try page("b", of: id)
    actions.openChatInMain(id)
    actions.openAgentPageBeside(first)
    let earlier = Date(timeIntervalSince1970: 1)
    home.secondaryTab?.lastAccessed = earlier
    actions.openAgentPageBeside(second)
    XCTAssertTrue(home.secondaryTab.map(library.shownPage) === second)
    XCTAssertGreaterThan(try XCTUnwrap(home.secondaryTab?.lastAccessed), earlier, "the row is the newest page again")
    XCTAssertEqual(home.tabs.filter { DewPage.agentPageID($0.url) != nil }.count, 1)

    // Also when going back (⌥[) had stopped on that row.
    let row = try XCTUnwrap(home.secondaryTab), mine = Fixture.tab("https://mine.com", title: "mine", in: home)
    let later = Date(timeIntervalSince1970: 2)
    actions.goToTab(mine)
    row.lastAccessed = earlier
    mine.lastAccessed = later
    actions.goToPreviousLastAccessedTab(from: mine)
    XCTAssertTrue(home.secondaryTab === row)
    actions.openAgentPageBeside(second)
    XCTAssertEqual(row.lastAccessed, earlier, "its own page again: still where the walk stopped")
    actions.openAgentPageBeside(first)
    XCTAssertGreaterThan(try XCTUnwrap(row.lastAccessed), later, "another page: the newest")
    actions.closeAgentPageBeside(in: home)
    XCTAssertNil(home.secondaryTab)
    XCTAssertEqual(home.chatInMain, id, "back to the chat alone")
  }

  func testAPageFromASideChatOpensInMainOnce() throws {
    let id = chat(), first = try page("a", of: id)
    XCTAssertTrue(actions.showBesideThread(first))
    XCTAssertTrue(actions.showBesideThread(first))
    XCTAssertEqual(home.tabs.filter { DewPage.agentPageID($0.url) == first.id }.count, 1)
    XCTAssertTrue(home.primaryTab.map(library.shownPage) === first)
  }

  /// Asked for as any page is (a search result, a link, a command): the page in Main here, the chat on the side.
  func testGoingToAnAgentsPageOrChatOpensItHere() throws {
    let id = chat(), first = try page("a", of: id)
    actions.goToTab(first)
    XCTAssertTrue(library.currentWorkspace === home)
    XCTAssertTrue(home.primaryTab.map(library.shownPage) === first)
    actions.goToTab(try XCTUnwrap(library.agentThread(id)?.tabID.flatMap(library.tab(withID:))))
    XCTAssertEqual(effects.chatsShown, [id])
    XCTAssertEqual(effects.allChatsShown, 0)
  }

  func testTheSameChatHasARowInTwoWorkspaces() throws {
    let id = chat()
    actions.openChatInMain(id)
    actions.goToWorkspace(other)
    actions.openChatInMain(id)
    actions.removeTab(try XCTUnwrap(other.chatRow(of: id)))
    XCTAssertNil(other.chatRow(of: id))
    XCTAssertNotNil(home.chatRow(of: id), "closing one leaves the other")
  }

  func testAChatAskedForByNameOpensOnTheSide() {
    let id = chat(), shown = home.primaryTab
    XCTAssertTrue(actions.openAgentThreadChat(id))
    XCTAssertEqual(effects.chatsShown, [id])
    XCTAssertTrue(home.primaryTab === shown, "the page being read stays")
  }

  func testDeletingTheChatOrClosingThePageTakesItsRows() throws {
    let id = chat(), first = try page("a", of: id), second = try page("b", of: id)
    actions.openChatInMain(id)
    actions.openAgentPageInMain(first)
    actions.openAgentPageInMain(second)
    actions.removingTab(first, userInitiated: false, canUndo: false)
    XCTAssertNil(home.agentPageRow(of: first.id))
    XCTAssertNotNil(home.agentPageRow(of: second.id))
    actions.deleteAgentThread(id)
    XCTAssertFalse(home.tabs.contains { $0.dewPage == .agentThread || $0.dewPage == .agentPage })
  }

  func testArchivingAChatByHandClosesItsRowsAndUndoBringsThemBack() throws {
    let id = chat(), beside = try page("a", of: id)
    actions.openChatInMain(id)
    actions.openAgentPageBeside(beside)
    actions.archiveAgentThreads([id])
    XCTAssertNotNil(library.agentThread(id)?.archivedAt)
    XCTAssertNil(home.chatRow(of: id))
    XCTAssertFalse(home.tabs.contains { DewPage.agentPageID($0.url) != nil }, "nor the page beside it")
    effects.performUndo()
    XCTAssertNil(library.agentThread(id)?.archivedAt)
    XCTAssertEqual(home.chatInMain, id, "back where it was")
  }

  /// An agent ending its session, or another Mac, archives its chat: what the person is looking at stays.
  func testAChatArchivedForThePersonKeepsItsRowAndThePageBesideIt() throws {
    let id = chat(), beside = try page("a", of: id), hidden = try page("b", of: id)
    actions.openChatInMain(id)
    actions.openAgentPageBeside(beside)
    actions.archiveAgentThreads([id], announce: false)
    XCTAssertNotNil(library.agentThread(id)?.archivedAt)
    XCTAssertEqual(home.chatInMain, id)
    XCTAssertTrue(home.secondaryTab.map(library.shownPage) === beside)
    XCTAssertFalse(effects.unloaded.contains { $0 === beside }, "still shown")
    XCTAssertTrue(effects.unloaded.contains { $0 === hidden })
  }

  func testTheDailySweepLeavesAChatWithARow() throws {
    let kept = chat("Kept"), other = chat("Other")
    for id in [kept, other] { library.updateAgentThread(id) { $0.lastMessageAt = Date() } }
    actions.openChatInMain(kept)
    let start = Date()
    actions.agentClock = { start.addingTimeInterval(AgentThread.autoArchiveAge * 2) }
    XCTAssertEqual(actions.sweepAgentThreads(announce: false), [other])
    actions.removeTab(try XCTUnwrap(home.chatRow(of: kept)))
    actions.agentClock = { start.addingTimeInterval(AgentThread.autoArchiveAge * 4) }
    XCTAssertEqual(actions.sweepAgentThreads(announce: false), [kept])
  }

  /// What shows beside a chat goes when its row closes, so a page of the person's is never put there.
  func testThePersonsPagesNeverPairWithAChatOrAnAgentsPage() throws {
    let id = chat(), agents = try page("a", of: id), mine = Fixture.tab("https://mine.com", title: "mine", in: home)
    actions.openChatInMain(id)
    let row = try XCTUnwrap(home.chatRow(of: id))
    XCTAssertFalse(actions.attach(mine, to: row))
    XCTAssertFalse(actions.attach(row, to: mine))
    actions.openAgentPageInMain(agents)
    let pageRow = try XCTUnwrap(home.agentPageRow(of: agents.id))
    XCTAssertFalse(actions.attach(mine, to: pageRow))
    actions.removeTab(row)
    XCTAssertFalse(mine.liveState.pendingDeletion)
  }

  func testAChatsRowHasNoSideAndAnAgentsPageGoesBesideItsChat() throws {
    let id = chat(), agents = try page("a", of: id), side = Fixture.tab("https://side.com", title: "side", in: home)
    side.displayInSideView = true
    actions.openChatInMain(id)
    let row = try XCTUnwrap(home.chatRow(of: id))
    actions.sendPagesAcross([row], toSide: true)
    actions.sendPagesAcross([row, side], toSide: true)
    TabDropResolver.drop(row, slot: DropSlot(tab: side, above: true), sub: true, actions: actions)
    XCTAssertFalse(row.displayInSideView)
    XCTAssertNil(row.parent)
    XCTAssertTrue(home.chatRow(of: id) === row)

    actions.openAgentPageInMain(agents)
    actions.sendPagesAcross([agents], toSide: true)
    XCTAssertTrue(home.chatInMain == id && home.secondaryTab.map(library.shownPage) === agents, "beside its chat")
    actions.sendPagesAcross([agents], toSide: false)
    XCTAssertTrue(home.primaryTab.map(library.shownPage) === agents)
    XCTAssertNil(home.attachedSide(of: row), "never in both panes")
  }

  /// Not a page's subpage, which goes to Side with it; and dragged there with a page of the person's, only that page goes.
  func testAChatsRowStaysInMainWhateverItsMovedWith() throws {
    let id = chat(), mine = Fixture.tab("https://mine.com", title: "mine", in: home)
    actions.openChatInMain(id)
    let row = try XCTUnwrap(home.chatRow(of: id))
    actions.moveTab(row, relativeTo: mine, isAbove: false)
    actions.makeSubtab(row)
    XCTAssertNil(row.parent)
    TabDropResolver.drop(row, slot: DropSlot(tab: mine, above: false), sub: true, actions: actions)
    XCTAssertNil(row.parent)
    XCTAssertNil(actions.duplicateTab(row))
    // Nor is a page of the person's its subpage, which would close with the chat.
    let below = Fixture.tab("https://below.com", title: "below", in: home)
    actions.moveTab(below, relativeTo: row, isAbove: false)
    actions.makeSubtab(below)
    XCTAssertNil(below.parent)
    TabDropResolver.drop(below, slot: DropSlot(tab: row, above: false), sub: true, actions: actions)
    XCTAssertNil(below.parent)

    let side = Fixture.tab("https://side.com", title: "side", in: home)
    side.displayInSideView = true
    home.liveState.selection = [row, mine]
    let session = TabDragSession(draggingTab: row)
    session.updateVertical(over: side, fractionY: 0.9)
    TabDropResolver.dropOnList(session, actions: actions)
    XCTAssertTrue(mine.displayInSideView)
    XCTAssertFalse(row.displayInSideView)

    below.parent = row
    actions.archiveAgentThreads([id])
    XCTAssertNil(home.chatRow(of: id))
    XCTAssertTrue(below.workspace === home && below.parent == nil && !below.liveState.pendingDeletion, "kept as the chat's row goes")
  }

  func testAChatUnderAnOpenFavoriteIsntShown() throws {
    let id = chat(), favorite = Fixture.tab("https://mail.com", title: "mail", in: home)
    XCTAssertTrue(actions.makeFavorite(favorite))
    actions.openChatInMain(id)
    XCTAssertEqual(library.chatInMain, id)
    actions.goToFavorite(favorite)
    XCTAssertNil(library.chatInMain)
    actions.openAgentThreadChat(id)
    XCTAssertEqual(effects.chatsShown, [id], "on the side, the favorite staying")
    actions.openChatInMain(id)
    XCTAssertNil(library.activeFavorite)
    XCTAssertEqual(library.chatInMain, id)
  }

  /// Setup plans the person's pages: with only its own chat open there's nothing to set up.
  func testSetupLeavesChatsAndAgentsPagesOut() throws {
    let id = chat(), agents = try page("a", of: id)
    actions.openChatInMain(id)
    actions.openAgentPageInMain(agents)
    XCTAssertEqual(SetupCounts(library: library).pages, 0)
    XCTAssertTrue(SetupScope(library: library).pages.isEmpty)
  }

  func testRowsStayOnThisMac() throws {
    let id = chat()
    actions.openChatInMain(id)
    XCTAssertNil(LiveSyncRecords.pageRecord(try XCTUnwrap(home.chatRow(of: id)), in: library))
  }
}
