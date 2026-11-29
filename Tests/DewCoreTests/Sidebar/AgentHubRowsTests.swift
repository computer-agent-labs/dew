import XCTest
@testable import DewCore

/// The Agents workspace's sidebar: New chat, Chats newest first, Working in
/// the lower part, Archived folded with its count; ↑ / ↓ through what shows; drops only among a thread's own pages.
@MainActor
final class AgentHubRowsTests: XCTestCase {
  private var library: BrowserLibrary!
  private var home: Workspace!
  private var actions: BrowserActions!

  override func setUp() async throws {
    library = Fixture.library()
    home = Fixture.workspace("Home", in: library)
    library.currentWorkspace = home
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "agent-hub-\(UUID())")!),
                             effects: RecordingEffects())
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

  /// The rows as they show: "+chat", "@work" (Agents at work, the live wall), "#chats" (a section's label, "#archived(2)" with its count), "Dew Agent · x" a chat's
  /// row, "[Dew Agent · x]" a thread's folder, "  page" a row on its card.
  private func shown() -> [String] {
    SidebarRowsBuilder.rows(for: hub, drag: nil).map { row in
      switch row.kind {
      case .newChat: return "+chat"
      case .liveWall: return "@work"
      case .hubHeader(let s, let n): return s == .archived ? "#\(s.rawValue)(\(n))" : "#\(s.rawValue)"
      case .folder(let f): return "[\(f.name)]"
      case .tab(let t, _): return (row.card != nil ? "  " : "") + (t.userFacingTitle ?? "")
      default: return "?"
      }
    }
  }

  /// New chat and Agents at work; the wall's page, once open, is that row's, never under Chats.
  func testAnEmptyHubHasNewChatAndAgentsAtWorkOnly() throws {
    XCTAssertEqual(shown(), ["+chat", "@work"], "no New Page in the hub")
    let wall = try XCTUnwrap(actions.openLiveWall())
    XCTAssertTrue(wall.workspace === hub && hub.primaryTab === wall, "the wall in the hub's middle")
    XCTAssertEqual(shown(), ["+chat", "@work"], "its page isn't listed under Chats")
    thread("Busy", .working, minutes: 1)
    XCTAssertEqual(shown(), ["+chat", "@work", "#working", "Dew Agent · Busy"])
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
    XCTAssertEqual(shown(), ["+chat", "@work", "#chats", "Dew Agent · New", "Dew Agent · Waits", "Dew Agent · Old", "#working", "Dew Agent · Busy"])
    // Something happens in the old one: it comes first, its tab where it was.
    library.updateAgentThread(old.id) { $0.lastMessageAt = self.t0.addingTimeInterval(10 * 60) }
    XCTAssertEqual(Array(shown().prefix(4)), ["+chat", "@work", "#chats", "Dew Agent · Old"])
  }

  /// Working is the list's lower part (placed as the Side section is); Archived after it, at the very bottom.
  func testWorkingAndArchivedAreTheLowerPart() {
    thread("Done", minutes: 1)
    thread("Busy", .working, minutes: 2)
    let rows = SidebarRowsBuilder.rows(for: hub, drag: nil)
    let start = SidebarRowsBuilder.sideSectionStart(in: rows)
    XCTAssertEqual(start.map { rows[$0].debugID }, "hubHeader.working")
  }

  /// Archived folded at the bottom with its count, its threads shown once it's opened; shown only while one is archived.
  func testArchivedIsFoldedWithACount() {
    let a = thread("A", minutes: 1)
    let b = thread("B", minutes: 2)
    thread("C", minutes: 3)
    library.updateAgentThread(a.id) { $0.archivedAt = Date() }
    library.updateAgentThread(b.id) { $0.archivedAt = Date() }
    XCTAssertEqual(shown(), ["+chat", "@work", "#chats", "Dew Agent · C", "#archived(2)"])
    actions.toggleArchivedThreads(in: hub)
    XCTAssertEqual(shown(), ["+chat", "@work", "#chats", "Dew Agent · C", "#archived(2)", "Dew Agent · B", "Dew Agent · A"])
  }

  /// A thread with pages is its folder, its chat first on the card; closed, only its shown page peeks out.
  func testAThreadsFolderWithItsChatFirst() throws {
    let t = thread("Trip", minutes: 1)
    let page = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://hotels.example")!, thread: t.id))
    page.title = "Hotels"
    XCTAssertEqual(shown(), ["+chat", "@work", "#chats", "[Dew Agent · Trip]", "  Dew Agent · Trip", "  Hotels"])
    let folder = try XCTUnwrap(t.folderID.flatMap(hub.folder(withID:)) ?? library.agentThread(t.id)?.folderID.flatMap(hub.folder(withID:)))
    folder.isCollapsed = true
    XCTAssertEqual(shown(), ["+chat", "@work", "#chats", "[Dew Agent · Trip]"])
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
    XCTAssertEqual(AgentHub.navigationItems(in: hub).map(\.id), [chat(newer), chat(older)].map(\.id), "a closed folder hides its pages")
  }

  // MARK: Drops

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
