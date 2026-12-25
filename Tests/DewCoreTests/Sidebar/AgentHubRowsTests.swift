import XCTest
@testable import DewCore

/// The Agents workspace's sidebar: New chat, Chats newest first, Working in
/// the lower part, Archived folded with its count; ↑ / ↓ through what shows; drops only among a thread's own pages.
@MainActor
final class AgentHubRowsTests: XCTestCase {
  private var library: BrowserLibrary!
  private var home: Workspace!
  private var actions: BrowserActions!
  private var effects: RecordingEffects!

  override func setUp() async throws {
    library = Fixture.library()
    home = Fixture.workspace("Home", in: library)
    library.currentWorkspace = home
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("agent-hub-"))!),
                             effects: effects)
  }

  private var hub: Workspace { actions.ensureAgents() }
  private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

  /// A kept thread named `title`, last active `minutes` after t0.
  @discardableResult
  private func thread(_ title: String, _ state: AgentThread.State = .idle, minutes: Double, created: Double = 0) -> AgentThread {
    let made = AgentThread(title: title, sourceWorkspaceID: home.id, sourceProfileID: BrowserProfile.personalID, surface: .panel,
                           createdAt: t0.addingTimeInterval(created * 60))
    actions.openAgentThread(made)
    library.updateAgentThread(made.id) {
      $0.state = state
      $0.lastActivityAt = self.t0.addingTimeInterval(minutes * 60)
    }
    return library.agentThread(made.id)!
  }

  /// The rows as they show: "@work" (Agents at work, the live wall), "+chat", "#chats" (a section's label, "#archived(2)"
  /// with its count), "Dew Agent · x" a chat's row, "  page" a row on its card ("  ~page" peeking out of a folded one), "[x]"
  /// a folder's row (none in the hub).
  private func shown() -> [String] {
    SidebarRowsBuilder.rows(for: hub, drag: nil).map { row in
      switch row.kind {
      case .newChat: return "+chat"
      case .liveWall: return "@work"
      case .hubHeader(let s, let n): return s == .archived ? "#\(s.rawValue)(\(n))" : "#\(s.rawValue)"
      case .folder(let f): return "[\(f.name)]"
      case .tab(let t, _): return (row.card != nil ? (row.card?.tinted == false ? "  ~" : "  ") : "") + (t.userFacingTitle ?? "")
      default: return "?"
      }
    }
  }

  /// New chat and Agents at work; the wall's page, once open, is that row's, never under Chats.
  func testAnEmptyHubHasAgentsAtWorkAndNewChatOnly() throws {
    XCTAssertEqual(shown(), ["@work", "+chat"], "no New Page in the hub")
    let wall = try XCTUnwrap(actions.openLiveWall())
    XCTAssertTrue(wall.workspace === hub && hub.primaryTab === wall, "the wall in the hub's middle")
    XCTAssertEqual(shown(), ["@work", "+chat"], "its page isn't listed under Chats")
    thread("Busy", .working, minutes: 1)
    XCTAssertEqual(shown(), ["@work", "+chat", "#working", "Dew Agent · Busy"])
  }

  /// The hub's New chat as `newHubChat` keeps it: a Dew Agent hub chat nothing was asked in.
  @discardableResult
  private func newChat() -> AgentThread {
    let made = AgentThread(sourceWorkspaceID: nil, sourceProfileID: BrowserProfile.personalID, surface: .hub, sourceIsPrivate: false)
    actions.openAgentThread(made)
    return library.agentThread(made.id)!
  }

  /// New chat's chat has no row (nor a loose page's) until its first question, and isn't in ↑ / ↓; New chat's row is lit
  /// for it instead. Asked, its row shows and New chat's is no longer lit.
  func testNewChatsChatHasNoRowUntilItsFirstQuestion() throws {
    thread("Old", minutes: 1)
    let fresh = newChat()
    XCTAssertTrue(actions.openAgentThreadChat(fresh.id))
    XCTAssertEqual(shown(), ["@work", "+chat", "#chats", "Dew Agent · Old"])
    XCTAssertTrue(AgentHub.showsNewChat(in: hub))
    let tab = try XCTUnwrap(fresh.tabID.flatMap(library.tab(withID:)))
    XCTAssertFalse(AgentHub.navigationItems(in: hub).contains { $0 === tab })
    // A question going or a setup run in its chat (live in memory, not saved yet): its row shows.
    library.agentThreadIsLive = { $0 == fresh.id }
    XCTAssertEqual(shown().count, 5, "its row while its chat is live")
    XCTAssertFalse(AgentHub.showsNewChat(in: hub))
    library.agentThreadIsLive = nil
    library.updateAgentThread(fresh.id) {
      $0.state = .working
      $0.lastActivityAt = self.t0.addingTimeInterval(2 * 60)
    }
    XCTAssertEqual(shown().count, 6, "its row under Working")
    XCTAssertEqual(Array(shown().suffix(2)).first, "#working")
    XCTAssertFalse(AgentHub.showsNewChat(in: hub))
    // One the person named keeps its row, asked or not.
    let named = newChat()
    library.updateAgentThread(named.id) {
      $0.title = "Mine"
      $0.titleSource = .person
    }
    XCTAssertFalse(AgentHub.isNewChat(library.agentThread(named.id)!, in: hub))
  }

  /// Into the hub by the person's own switch: New chat after half a day away, or the first time since launch; back
  /// sooner, what it showed. A switch that follows a chat opened from elsewhere never asks.
  func testTheHubSelectsNewChatAfterHalfADayAway() {
    var now = t0
    actions.clock = { now }
    let hub = self.hub
    actions.goToWorkspace(hub)
    XCTAssertEqual(effects.hubNewChats.count, 1, "the first time since launch")
    actions.goToWorkspace(home)
    now += AgentHub.awayAge - 60
    actions.goToWorkspace(hub)
    XCTAssertEqual(effects.hubNewChats.count, 1, "back within half a day: the chat it showed")
    actions.goToWorkspace(home)
    now += AgentHub.awayAge
    actions.goToWorkspace(hub, userInitiated: false)
    XCTAssertEqual(effects.hubNewChats.count, 1, "following a chat opened elsewhere: that chat")
    actions.goToWorkspace(home)
    now += AgentHub.awayAge
    actions.goToWorkspace(hub)
    XCTAssertEqual(effects.hubNewChats.count, 2, "back after half a day")
    XCTAssertTrue(effects.hubNewChats.allSatisfy { $0 === hub })
  }

  /// At launch older builds' empty New chats go for good; the one in the hub's middle (New chat's now), a named one and
  /// one with something in it stay.
  func testEmptyHubChatsGoAtLaunch() {
    let first = newChat(), second = newChat(), middle = newChat()
    let named = newChat()
    library.updateAgentThread(named.id) {
      $0.title = "Mine"
      $0.titleSource = .person
    }
    let asked = thread("Asked", minutes: 1)
    actions.openAgentThreadChat(middle.id)
    XCTAssertEqual(Set(actions.removeEmptyHubChats()), [first.id, second.id])
    XCTAssertNil(library.agentThread(first.id))
    XCTAssertNil(library.agentThread(second.id))
    for kept in [middle, named, asked] { XCTAssertNotNil(library.agentThread(kept.id)) }
    XCTAssertEqual(hub.primaryTab?.id, middle.tabID, "the hub stays on it")
    XCTAssertTrue(actions.removeEmptyHubChats().isEmpty, "once")
    // No window on the hub: the one in its middle goes too, and one that lost its tab.
    let tabless = AgentThread(sourceWorkspaceID: nil, sourceProfileID: BrowserProfile.personalID, surface: .hub, sourceIsPrivate: false)
    library.addAgentThread(tabless)
    actions.goToWorkspace(home)
    XCTAssertEqual(Set(actions.removeEmptyHubChats()), [middle.id, tabless.id])
  }

  /// `dew://agents/live` typed anywhere goes to the hub's one wall page: the typed page closes, no second wall is made,
  /// and the hub comes forward with the wall in its middle.
  func testTheLiveWallIsTheHubsOnePage() throws {
    let wall = try XCTUnwrap(actions.openLiveWall())
    let typedElsewhere = try XCTUnwrap(actions.createTab(in: home, url: NativePages.liveURL, switchToTab: true))
    library.currentWorkspace = home
    XCTAssertTrue(actions.openLiveWall(replacing: typedElsewhere) === wall)
    XCTAssertFalse(home.tabs.contains { $0 === typedElsewhere && !$0.liveState.pendingDeletion }, "the typed page closed")
    XCTAssertTrue(library.currentWorkspace === hub && hub.primaryTab === wall)
    let typedInHub = try XCTUnwrap(actions.createTab(in: hub, url: NativePages.liveURL, switchToTab: true))
    XCTAssertTrue(actions.openLiveWall(replacing: typedInHub) === wall, "still one")
    XCTAssertEqual(hub.tabs.filter { NativePages.isLive($0.url) && !$0.liveState.pendingDeletion }.count, 1)
    XCTAssertTrue(AgentHub.loosePages(in: hub, threads: AgentHub.threads(in: hub)).isEmpty, "never under Chats")
  }

  /// Chats newest first by their threads' times, whatever order their tabs are in; Working under them; needs-you threads
  /// in Chats.
  func testSectionsAndOrder() {
    let old = thread("Old", minutes: 1)
    thread("Busy", .working, minutes: 2)
    thread("Waits", .needsYou, minutes: 3)
    thread("New", minutes: 4)
    XCTAssertEqual(shown(), ["@work", "+chat", "#chats", "Dew Agent · New", "Dew Agent · Waits", "Dew Agent · Old", "#working", "Dew Agent · Busy"])
    // Something happens in the old one: it comes first, its tab where it was.
    library.updateAgentThread(old.id) { $0.lastMessageAt = self.t0.addingTimeInterval(10 * 60) }
    XCTAssertEqual(Array(shown().prefix(4)), ["@work", "+chat", "#chats", "Dew Agent · Old"])
  }

  /// Working is the list's lower part (placed as the Side section is); Archived after it, at the very bottom.
  func testWorkingAndArchivedAreTheLowerPart() {
    thread("Done", minutes: 1)
    thread("Busy", .working, minutes: 2)
    let rows = SidebarRowsBuilder.rows(for: hub, drag: nil)
    let start = SidebarRowsBuilder.sideSectionStart(in: rows)
    XCTAssertEqual(start.map { rows[$0].debugID }, "hubHeader.working")
  }

  /// An outside agent's run Dew found no conversation for is under Activity, after Working and in the lower part, newest
  /// first, named by its agent's first note, else its pages' titles. Found, it's a chat; archived, it's in Archived.
  func testUnmatchedOutsideRunsAreListedUnderActivity() throws {
    thread("Done", minutes: 1)
    func outside(_ agent: String, minutes: Double) -> AgentThread {
      let made = AgentThread(kind: .outside, agentName: agent, sourceWorkspaceID: nil, sourceProfileID: BrowserProfile.personalID,
                             surface: .outside, createdAt: t0)
      actions.openAgentThread(made)
      library.updateAgentThread(made.id) { $0.lastActivityAt = self.t0.addingTimeInterval(minutes * 60) }
      return library.agentThread(made.id)!
    }
    let noted = outside("Claude Code", minutes: 2)
    let paged = outside("Codex", minutes: 3)
    let found = outside("T3 Code", minutes: 4)
    library.addAgentThreadEvent(noted.id, kind: .say, author: .agent, text: "Checking the login page", now: t0.addingTimeInterval(5 * 60))
    library.addAgentThreadEvent(noted.id, kind: .say, author: .agent, text: "Found it", now: t0.addingTimeInterval(6 * 60))
    let page = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://docs.example")!, thread: paged.id))
    page.title = "Docs"
    actions.toggleHubChatPages(try XCTUnwrap(library.agentThread(paged.id)))
    library.agentThreadIsActivity = { $0.id != found.id }
    XCTAssertEqual(shown(), ["@work", "+chat", "#chats", "T3 Code", "Dew Agent · Done", "#activity", "Claude Code", "Codex"])
    let rows = SidebarRowsBuilder.rows(for: hub, drag: nil)
    XCTAssertEqual(SidebarRowsBuilder.sideSectionStart(in: rows).map { rows[$0].debugID }, "hubHeader.activity", "the lower part")
    func name(_ thread: AgentThread) throws -> String? {
      try XCTUnwrap(AgentHub.chatRow(XCTUnwrap(library.agentThread(thread.id)?.tabID.flatMap(library.tab(withID:))))).name
    }
    XCTAssertEqual(try name(noted), "Checking the login page", "its agent's first note")
    XCTAssertEqual(try name(paged), "Docs", "its pages' titles, its card folded or not")
    XCTAssertNil(try name(found), "a chat keeps its name")
    // Its conversation found: a chat.
    library.agentThreadIsActivity = { $0.id == paged.id }
    XCTAssertEqual(shown(), ["@work", "+chat", "#chats", "Claude Code", "T3 Code", "Dew Agent · Done", "#activity", "Codex"])
    XCTAssertNil(try name(noted))
    // The line Dew wrote from its pages (its words, Dew's): its name over its pages' titles, until its agent's first note.
    actions.setAgentThreadTitle(paged.id, "Reading the API docs", source: .dewAgent)
    XCTAssertEqual(try name(paged), "Reading the API docs", "Dew's line")
    library.addAgentThreadEvent(paged.id, kind: .say, author: .agent, text: "Fixing the docs build", now: t0.addingTimeInterval(7 * 60))
    XCTAssertEqual(try name(paged), "Fixing the docs build", "its agent's note wins over Dew's line")
    // A name the person or its agent gave it is its name.
    actions.setAgentThreadTitle(paged.id, "Docs fixes", source: .person)
    XCTAssertNil(try name(paged), "named")
    library.updateAgentThread(paged.id) { $0.archivedAt = Date() }
    XCTAssertEqual(Array(shown().suffix(1)), ["#archived(1)"], "archived, it's in Archived")
  }

  /// Archived folded at the bottom with its count, its threads shown once it's opened; shown only while one is archived.
  func testArchivedIsFoldedWithACount() {
    let a = thread("A", minutes: 1)
    let b = thread("B", minutes: 2)
    thread("C", minutes: 3)
    library.updateAgentThread(a.id) { $0.archivedAt = Date() }
    library.updateAgentThread(b.id) { $0.archivedAt = Date() }
    XCTAssertEqual(shown(), ["@work", "+chat", "#chats", "Dew Agent · C", "#archived(2)"])
    actions.toggleArchivedThreads(in: hub)
    XCTAssertEqual(shown(), ["@work", "+chat", "#chats", "Dew Agent · C", "#archived(2)", "Dew Agent · B", "Dew Agent · A"])
  }

  /// A thread with pages is one row, its chat's, with its pages on the card under it: no folder row and no "Chat" row
  /// Folded, only a page shown in a pane peeks out; the card's count is what the open card holds.
  func testAThreadIsItsChatsRowWithItsPagesUnderIt() throws {
    let t = thread("Trip", minutes: 1)
    let page = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://hotels.example")!, thread: t.id))
    page.title = "Hotels"
    let flights = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://flights.example")!, thread: t.id))
    flights.title = "Flights"
    XCTAssertEqual(shown(), ["@work", "+chat", "#chats", "Dew Agent · Trip", "  Hotels", "  Flights"])
    XCTAssertFalse(SidebarRowsBuilder.rows(for: hub, drag: nil).contains { if case .folder = $0.kind { return true }; return false })
    let chat = try XCTUnwrap(library.agentThread(t.id)?.tabID.flatMap(library.tab(withID:)))
    XCTAssertEqual(AgentHub.chatRow(chat)?.pages, 2)
    XCTAssertEqual(AgentHub.chatRow(chat)?.folded, false)

    actions.toggleHubChatPages(try XCTUnwrap(library.agentThread(t.id)))
    XCTAssertEqual(shown(), ["@work", "+chat", "#chats", "Dew Agent · Trip"], "folded")
    XCTAssertEqual(AgentHub.chatRow(chat).map { [$0.pages] + [$0.folded ? 1 : 0] }, [2, 1], "its count stays the open card's")
    XCTAssertTrue(try XCTUnwrap(library.agentThread(t.id)?.folderID.flatMap(hub.folder(withID:))).isCollapsed, "the folder's fold")
    // A page shown beside the chat peeks out of the folded card.
    actions.openInHub(chat)
    XCTAssertTrue(actions.showBesideThread(flights))
    XCTAssertEqual(Array(shown().suffix(2)), ["Dew Agent · Trip", "  ~Flights"])
    XCTAssertFalse(AgentHub.navigationItems(in: hub).contains { $0 === flights }, "a peeking page isn't in ↑ / ↓")
  }

  /// The chat's own sub-pages come first on the card, then its folder's; an empty folder means no card and nothing to
  /// fold.
  func testTheChatsSubpagesComeFirstAndAnEmptyFolderHasNoCard() throws {
    let t = thread("Docs", minutes: 1)
    XCTAssertNotNil(actions.promoteAgentThread(t.id), "its folder, with only its chat in it")
    let chat = try XCTUnwrap(library.agentThread(t.id)?.tabID.flatMap(library.tab(withID:)))
    XCTAssertEqual(shown(), ["@work", "+chat", "#chats", "Dew Agent · Docs"], "no card")
    XCTAssertEqual(AgentHub.chatRow(chat)?.pages, 0, "nothing to fold: no caret")
    let page = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://a.example")!, thread: t.id))
    page.title = "A"
    let sub = try XCTUnwrap(actions.createTab(in: hub, url: URL(string: "https://sub.example")!, parent: chat))
    sub.title = "Sub"
    XCTAssertEqual(shown(), ["@work", "+chat", "#chats", "Dew Agent · Docs", "  Sub", "  A"])
    // The chat's own sub-page is drawn at its card's one depth, so its hover pill starts where the card's other page's
    // does; with no card, or outside the hub, a sub-page keeps its sub-page depth.
    let rows = SidebarRowsBuilder.rows(for: hub, drag: nil)
    func card(_ tab: BrowserTab) -> SidebarRow.CardEdges? {
      rows.first { if case .tab(let t, _) = $0.kind { return t === tab }; return false }?.card
    }
    let subCard = try XCTUnwrap(card(sub), "the sub-page is on the chat's card")
    XCTAssertFalse(AgentHub.drawsAsSubTab(sub, card: subCard), "on its card: the card's depth")
    XCTAssertTrue(AgentHub.drawsAsSubTab(sub, card: nil), "without a card: a sub-page")
    let parent = try XCTUnwrap(actions.createTab(in: home, url: URL(string: "https://p.example")!))
    let homeSub = try XCTUnwrap(actions.createTab(in: home, url: URL(string: "https://s.example")!, parent: parent))
    XCTAssertTrue(AgentHub.drawsAsSubTab(homeSub, card: SidebarRow.CardEdges(top: false, bottom: false)), "outside the hub: a sub-page")
    let row = CGRect(x: 0, y: 0, width: 250, height: 40), indent = Metrics.subTabIndent + subCard.shift   // FolderMetrics.indent + the card's shift
    let pill = { (tab: BrowserTab) in
      SidebarHoverGeometry.pillRect(inRow: row, isSubTab: AgentHub.drawsAsSubTab(tab, card: card(tab)), folderIndent: indent).minX
    }
    XCTAssertEqual(pill(sub), pill(page), "the chat's sub-page's pill starts with its card's other page's")
    XCTAssertEqual(pill(sub), indent, "at the card's indent, shift included")
    // A folder-backed chat with the chat's own sub-page fold set (from before) still lists them: the folder's fold rules.
    chat.collapseChildren = true
    XCTAssertEqual(shown(), ["@work", "+chat", "#chats", "Dew Agent · Docs", "  Sub", "  A"])
    XCTAssertEqual(AgentHub.chatRow(chat)?.folded, false)
  }

  /// A chat with sub-pages and no folder folds by its own sub-page fold; opened again, its pages are back.
  func testAFolderlessChatFoldsItsSubpages() throws {
    let t = thread("Plain", minutes: 1)
    let chat = try XCTUnwrap(library.agentThread(t.id)?.tabID.flatMap(library.tab(withID:)))
    let sub = try XCTUnwrap(actions.createTab(in: hub, url: URL(string: "https://sub.example")!, parent: chat))
    sub.title = "Sub"
    XCTAssertNil(library.agentThread(t.id)?.folderID)
    XCTAssertEqual(shown(), ["@work", "+chat", "#chats", "Dew Agent · Plain", "  Sub"])
    let folded = try XCTUnwrap(library.agentThread(t.id))
    actions.toggleHubChatPages(folded)
    XCTAssertTrue(chat.collapseChildren)
    XCTAssertEqual(shown(), ["@work", "+chat", "#chats", "Dew Agent · Plain"])
    XCTAssertEqual(AgentHub.chatRow(chat).map(\.pages), 1)
    actions.toggleHubChatPages(folded)
    XCTAssertEqual(shown(), ["@work", "+chat", "#chats", "Dew Agent · Plain", "  Sub"], "reopened")
    XCTAssertEqual(AgentHub.navigationItems(in: hub).map(\.id), [chat.id, sub.id], "↓ goes chat, then its card")
  }

  /// A hub row's name has no "<Agent> · " for any agent, Dew Agent too; untitled keeps the agent's name, a Dew Agent chat not
  /// asked anything is "New chat"; the label names the agent.
  func testHubRowsDropTheAgentsName() {
    XCTAssertEqual(AgentHub.rowTitle("Claude Code · Fix login", agentName: "Claude Code"), "Fix login")
    XCTAssertEqual(AgentHub.rowTitle("Dew Agent · Trip", agentName: "Dew Agent"), "Trip")
    XCTAssertEqual(AgentHub.rowTitle("Claude Code", agentName: "Claude Code"), "Claude Code", "untitled")
    XCTAssertEqual(AgentHub.rowTitle("Dew Agent", agentName: "Dew Agent"), "New chat")
    XCTAssertEqual(AgentHub.rowLabel("Claude Code · Fix login", agentName: "Claude Code"), "Claude Code, Fix login")
    XCTAssertEqual(AgentHub.rowLabel("Claude Code", agentName: "Claude Code"), "Claude Code")
  }

  // MARK: Keys

  /// ↑ / ↓ go through what shows: chats and pages, a closed folder as its chat, a folded Archived not at all; a page
  /// opens beside its chat, as a click does.
  func testKeysGoThroughWhatShows() throws {
    let older = thread("Older", minutes: 1)
    let newer = thread("Newer", minutes: 2)
    let page = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://a.example")!, thread: newer.id))
    let archived = thread("Gone", minutes: 3)
    library.updateAgentThread(archived.id) { $0.archivedAt = Date() }
    let chat = { (t: AgentThread) in self.library.tab(withID: t.tabID!)! }
    XCTAssertEqual(AgentHub.navigationItems(in: hub).map(\.id), [chat(newer), page, chat(older)].map(\.id))

    actions.openInHub(chat(newer))
    actions.goToNextTab(in: hub)
    XCTAssertTrue(hub.secondaryTab === page, "a page: beside its chat")
    XCTAssertTrue(hub.primaryTab === chat(newer))
    actions.goToNextTab(in: hub)
    XCTAssertTrue(hub.primaryTab === chat(older), "the next chat, in the middle")
    actions.goToNextTab(in: hub)
    XCTAssertTrue(hub.primaryTab === chat(newer), "wraps")
    actions.goToPreviousTab(in: hub)
    XCTAssertTrue(hub.primaryTab === chat(older))

    let folder = try XCTUnwrap(library.agentThread(newer.id)?.folderID.flatMap(hub.folder(withID:)))
    folder.isCollapsed = true
    XCTAssertEqual(AgentHub.navigationItems(in: hub).map(\.id), [chat(newer), chat(older)].map(\.id), "a folded card hides its pages")
  }

  // MARK: Drops

  /// A page held just under its chat's row lands first on the chat's card: the projection keeps the chat in the list.
  func testAPageHeldUnderItsChatLandsFirst() throws {
    let a = thread("A", minutes: 1)
    let a1 = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://a1.example")!, thread: a.id))
    a1.title = "A1"
    let a2 = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://a2.example")!, thread: a.id))
    a2.title = "A2"
    let chatA = library.tab(withID: a.tabID!)!
    let session = TabDragSession(draggingTab: a2)
    session.draggedPosition = DropSlot(tab: chatA, above: false)
    let rows = SidebarRowsBuilder.rows(for: hub, drag: session).compactMap { row -> String? in
      if case .tab(let t, _) = row.kind { return (row.card != nil ? "  " : "") + (t.userFacingTitle ?? "") }
      return nil
    }
    XCTAssertEqual(rows, ["Dew Agent · A", "  A2", "  A1"])
    XCTAssertEqual(TabDropResolver.dropOnList(session, actions: actions), .reordered)
    XCTAssertEqual(AgentHub.card(of: library.agentThread(a.id)!, chat: chatA, in: hub).map(\.id), [a2.id, a1.id])
  }

  /// A page lands only among its own thread's pages, never above its chat; another thread's, a chat and a side page
  /// take nothing.
  func testDropsStayInTheirThread() throws {
    let a = thread("A", minutes: 1)
    let b = thread("B", minutes: 2)
    let a1 = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://a1.example")!, thread: a.id))
    let a2 = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://a2.example")!, thread: a.id))
    let b1 = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://b1.example")!, thread: b.id))
    let chatA = library.tab(withID: a.tabID!)!
    XCTAssertTrue(AgentHub.accepts(a2, over: a1, above: true, library: library))
    XCTAssertTrue(AgentHub.accepts(a2, over: chatA, above: false, library: library), "right under its chat")
    XCTAssertFalse(AgentHub.accepts(a2, over: chatA, above: true, library: library), "never above it")
    XCTAssertFalse(AgentHub.accepts(a1, over: b1, above: true, library: library), "no drop merges threads")
    XCTAssertFalse(AgentHub.accepts(chatA, over: a1, above: false, library: library), "a chat isn't moved")
  }

  /// The whole selection is checked, at the hover and at the drop: a page of another thread (or a chat) selected with
  /// the dragged one cancels the drop, and nothing changes thread.
  func testAMixedSelectionDropsNothing() throws {
    let a = thread("A", minutes: 1)
    let b = thread("B", minutes: 2)
    let a1 = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://a1.example")!, thread: a.id))
    let a2 = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://a2.example")!, thread: a.id))
    let b1 = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://b1.example")!, thread: b.id))
    hub.liveState.selection = [a2, b1]
    let session = TabDragSession(draggingTab: a2)
    session.draggedPosition = DropSlot(tab: a1, above: true)
    XCTAssertFalse(AgentHub.accepts(session, over: a1, above: true, library: library))
    XCTAssertEqual(TabDropResolver.dropOnList(session, actions: actions), .cancelled)
    XCTAssertEqual(library.agentThread(owning: b1)?.id, b.id, "B's page stays B's")

    let chatB = library.tab(withID: b.tabID!)!
    hub.liveState.selection = [a2, chatB]
    let withChat = TabDragSession(draggingTab: a2)
    withChat.draggedPosition = DropSlot(tab: a1, above: true)
    XCTAssertEqual(TabDropResolver.dropOnList(withChat, actions: actions), .cancelled, "a selected chat isn't moved")
    XCTAssertEqual(library.agentThread(owning: chatB)?.id, b.id)

    hub.liveState.selection = []
    let alone = TabDragSession(draggingTab: a2)
    alone.draggedPosition = DropSlot(tab: a1, above: true)
    XCTAssertEqual(TabDropResolver.dropOnList(alone, actions: actions), .reordered, "its own pages still reorder")
    XCTAssertEqual(library.agentThread(owning: a2)?.id, a.id)
  }

  /// Looking at a thread's pages one after the other keeps their order, and ↓ goes on to the next thread: the page
  /// shown before doesn't go to its folder's end, and ↓ doesn't go round two pages for good.
  func testStepsThroughSeveralPagesKeepTheirOrder() throws {
    let older = thread("Older", minutes: 1)
    let newer = thread("Newer", minutes: 2)
    let p1 = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://p1.example")!, thread: newer.id))
    let p2 = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://p2.example")!, thread: newer.id))
    let p3 = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://p3.example")!, thread: newer.id))
    let chat = { (t: AgentThread) in self.library.tab(withID: t.tabID!)! }
    let order = [chat(newer), p1, p2, p3, chat(older)].map(\.id)
    XCTAssertEqual(AgentHub.navigationItems(in: hub).map(\.id), order)
    actions.openInHub(chat(newer))
    for expected in [p1, p2, p3] {
      actions.goToNextTab(in: hub)
      XCTAssertTrue(hub.secondaryTab === expected, "beside its chat, in order")
      XCTAssertEqual(AgentHub.navigationItems(in: hub).map(\.id), order, "nothing reordered by looking")
    }
    actions.goToNextTab(in: hub)
    XCTAssertTrue(hub.primaryTab === chat(older), "on to the next thread")
    XCTAssertEqual(AgentHub.navigationItems(in: hub).map(\.id), order)
    XCTAssertTrue([p1, p2, p3].allSatisfy { !$0.displayInSideView }, "all back in their folder")
  }
}
