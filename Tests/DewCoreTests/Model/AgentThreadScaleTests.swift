import XCTest
@testable import DewCore

/// Agents with a long history: 2,000 chats in the hub, half of them with a folder holding a page, all but 20 archived
/// (archived chats keep their tab and folder in the hub). What runs on the main thread for every `dew` command a chat's
/// run sends (its pages in the hub), for every icon a command view loads (whether a page is private), and for archiving a
/// handful of chats stays well under a frame's worth of work per call, rather than growing with chats times pages.
@MainActor
final class AgentThreadScaleTests: XCTestCase {
  private var library: BrowserLibrary!
  private var actions: BrowserActions!
  private var home: Workspace!
  private var threads: [UUID] = []
  private let chats = 2_000

  override func setUp() async throws {
    library = Fixture.library()
    home = Fixture.workspace("Trip", in: library)
    library.currentWorkspace = home
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("agent-scale-"))!),
                             effects: RecordingEffects())
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    actions.agentClock = { t0 }
    // Loaded as a saved library is, in one go: opening, foldering and archiving them one at a time took minutes per
    // test in a Debug run.
    let hub = library.ensureAgents()
    var list: [AgentThread] = [], tabs: [BrowserTab] = [], folders: [PageFolder] = []
    threads = []
    for n in 0..<chats {
      var thread = AgentThread(title: "Chat \(n)", sourceWorkspaceID: home.id, sourceProfileID: BrowserProfile.personalID, surface: .panel,
                               createdAt: t0)
      let chat = BrowserTab(url: thread.url, title: thread.displayTitle)
      tabs.append(chat)
      thread.tabID = chat.id
      if n.isMultiple(of: 2) {
        // A folder holding its chat and a page.
        let folder = PageFolder(name: thread.displayTitle)
        let page = BrowserTab(url: URL(string: "https://example.com/\(thread.id.uuidString)")!, title: "example.com")
        for tab in [chat, page] { tab.setMembership(FolderMembership(folderID: folder.id)) }
        tabs.append(page)
        folders.append(folder)
        thread.folderID = folder.id
      }
      // Asked in (not empty, so archiving keeps them rather than deleting them); all but the last 20 archived.
      thread.lastActivityAt = t0
      if n < chats - 20 { thread.archivedAt = t0 }
      list.append(thread)
      threads.append(thread.id)
    }
    hub.restoreFolders(folders)
    hub.restoreTabs(tabs)
    library.restoreAgentThreads(list)
  }

  private var hub: Workspace { library.workspaces.first(where: \.isAgents)! }

  private func time(_ label: String, _ body: () -> Void) -> Duration {
    let start = ContinuousClock.now
    body()
    let took = ContinuousClock.now - start
    print("agent-thread-scale \(label): \(took)")
    return took
  }

  /// A chat's own pages, as each `dew` command its run sends asks for them (a few times a command): 30 asks.
  func testThreadPagesStayCheapWithManyChats() throws {
    let live = try XCTUnwrap(threads.last)
    let folderThread = threads[threads.count - 2]
    var pages: [BrowserTab] = []
    let took = time("thread pages x30") {
      for _ in 0..<15 {
        pages = actions.agentThreadPages(live, in: hub)
        pages += actions.agentThreadPages(folderThread, in: hub)
      }
    }
    XCTAssertEqual(pages.count, 1 + 2, "the last chat's tab; the one before it, with a folder: its tab and its page")
    XCTAssertLessThan(took, .milliseconds(500))
  }

  /// Whether each of the library's pages is private, as a command view asks for every icon it loads: 5 icons.
  func testPrivatePageCheckStaysCheapWithManyChats() {
    let tabs = library.allTabsIncludingArchived
    var count = 0
    let took = time("source is private x\(tabs.count) x5") {
      for _ in 0..<5 { count = tabs.filter(library.agentThreadSourceIsPrivate).count }
    }
    XCTAssertEqual(count, 0)
    XCTAssertLessThan(took, .milliseconds(500))
  }

  /// A new chat in the hub: its pages are walked once for it (the hairline's place, and the order after the chat goes
  /// in), not once for each, and it lands where a full pass puts it: first under the hairline (after a pinned page), the
  /// rest where they were and each folder's anchors as a fresh `normalize` notes them. With a folder without pages, the
  /// chat still shows above it.
  func testOpeningAChatWalksTheHubOnce() throws {
    func open(_ title: String) throws -> BrowserTab {
      try XCTUnwrap(actions.openAgentThread(AgentThread(title: title, sourceWorkspaceID: home.id,
                                                        sourceProfileID: BrowserProfile.personalID, surface: .panel)))
    }
    func assertSettled(_ label: String) {
      let order = hub.tabs, anchors = hub.folders.map(\.anchor)
      FolderLayout.normalize(hub)
      XCTAssertEqual(hub.tabs, order, "\(label): nothing left to move")
      XCTAssertEqual(hub.folders.map(\.anchor), anchors, "\(label): anchors as a full pass notes them")
    }
    FolderLayout.normalize(hub)
    var walks = FolderLayout.walks
    let first = try open("First")
    XCTAssertEqual(FolderLayout.walks - walks, 1)
    XCTAssertTrue(FolderLayout.entries(of: hub).first?.families.first?.root === first, "first under the hairline")
    assertSettled("first")

    let pinned = try XCTUnwrap(hub.tabs.last { $0.membership == nil })
    pinned.pinned = true
    FolderLayout.normalize(hub)
    walks = FolderLayout.walks
    let second = try open("Second")
    XCTAssertEqual(FolderLayout.walks - walks, 1)
    let roots = FolderLayout.entries(of: hub).prefix(2).map { $0.families.first?.root }
    XCTAssertTrue(roots[0] === pinned && roots[1] === second, "right under the pinned page")
    assertSettled("after a pinned page")

    let empty = PageFolder(name: "Empty")
    hub.insertFolder(empty)
    empty.setAnchor(FolderAnchor(after: pinned.id))
    let third = try open("Third")
    let entries = FolderLayout.entries(of: hub)
    XCTAssertTrue(entries[1].families.first?.root === third)
    XCTAssertTrue(entries[2].folder === empty, "the folder without pages after it")
    assertSettled("with a folder without pages")

    // A subpage first in the list, its page a side page, with a folder after it: the chat put above it takes it as its
    // own subpage, and the folder notes the chat as the page before it.
    pinned.pinned = false
    hub.removeFolder(empty)
    let side = BrowserTab(url: URL(string: "https://example.com/side")!, title: "side")
    side.displayInSideView = true
    let sub = BrowserTab(url: URL(string: "https://example.com/sub")!, title: "sub")
    sub.parent = side
    let folder = try XCTUnwrap(hub.folders.first)
    hub.insertIntoTabs([side, sub] + hub.tabs.filter { $0.membership?.folderID == folder.id }, at: 0)
    FolderLayout.normalize(hub)
    XCTAssertTrue(FolderLayout.entries(of: hub).first?.families.first?.root === sub)
    let fourth = try open("Fourth")
    let family = try XCTUnwrap(FolderLayout.entries(of: hub).first?.families.first)
    XCTAssertTrue(family.root === fourth && family.tabs.contains { $0 === sub }, "the subpage under the chat")
    XCTAssertEqual(folder.anchor.after, fourth.id)
    assertSettled("above a subpage first in the list")
  }

  /// Archiving the 20 chats still in Chats, at once.
  func testArchivingStaysCheapWithManyChats() {
    let live = Array(threads.suffix(20))
    let took = time("archive 20") { actions.archiveAgentThreads(live) }
    XCTAssertTrue(live.allSatisfy { library.agentThread($0)?.archivedAt != nil })
    XCTAssertLessThan(took, .seconds(1))
  }
}

/// The lookups by id, chat tab and folder answer from an index made after the last change: every way the thread list or
/// a workspace's folders can change (a thread's tab or folder moving, an in-place write, a swap, a reorder, a thread
/// added, removed or restored, a folder inserted, removed or restored) is seen by the next lookup, and on a key two
/// threads share the first one wins, as a scan from the start found.
@MainActor
final class AgentThreadLookupTests: XCTestCase {
  private func thread(_ title: String, tab: UUID? = UUID(), folder: UUID? = nil) -> AgentThread {
    var thread = AgentThread(title: title, sourceWorkspaceID: nil, sourceProfileID: nil, surface: .hub)
    thread.tabID = tab
    thread.folderID = folder
    return thread
  }

  func testLookupsFollowEveryChange() throws {
    let library = Fixture.library()
    let a = thread("A", folder: UUID()), b = thread("B"), c = thread("C")
    for t in [a, b, c] { library.addAgentThread(t) }
    XCTAssertEqual(library.agentThread(tab: try XCTUnwrap(b.tabID))?.id, b.id, "indexed")
    XCTAssertEqual(library.agentThread(folder: try XCTUnwrap(a.folderID))?.id, a.id)

    // Through the library's own change.
    let moved = UUID(), folder = UUID()
    library.updateAgentThread(b.id) { $0.tabID = moved; $0.folderID = folder }
    XCTAssertNil(library.agentThread(tab: try XCTUnwrap(b.tabID)), "its old tab finds nothing")
    XCTAssertEqual(library.agentThread(tab: moved)?.id, b.id)
    XCTAssertEqual(library.agentThread(folder: folder)?.id, b.id)

    // An in-place write through the subscript.
    let written = UUID()
    library.agentThreads[2].tabID = written
    XCTAssertEqual(library.agentThread(tab: written)?.id, c.id)
    XCTAssertNil(library.agentThread(tab: try XCTUnwrap(c.tabID)))

    // A swap and a reorder move positions.
    library.agentThreads.swapAt(0, 2)
    XCTAssertEqual(library.agentThread(a.id)?.title, "A")
    XCTAssertEqual(library.agentThread(c.id)?.title, "C")
    XCTAssertEqual(library.agentThread(folder: try XCTUnwrap(a.folderID))?.id, a.id)
    library.agentThreads.reverse()
    XCTAssertEqual(library.agentThread(tab: written)?.id, c.id)
    XCTAssertEqual(library.agentThread(tab: moved)?.id, b.id)

    // Removed, then restored.
    library.removeAgentThread(b.id, retire: false)
    XCTAssertNil(library.agentThread(b.id))
    XCTAssertNil(library.agentThread(tab: moved))
    XCTAssertEqual(library.agentThread(c.id)?.id, c.id, "the others still found at their new places")
    library.restoreAgentThreads([b])
    XCTAssertEqual(library.agentThread(b.id)?.id, b.id)
    XCTAssertNil(library.agentThread(a.id), "restoring replaces the list")
  }

  /// A thread added, or changed without moving its id, chat tab or folder (a run's status, a sync's fields, an archive),
  /// keeps the index as a fresh one would be, rather than dropping it for the next lookup to make again; a change that
  /// moves a key drops it.
  func testIndexKeptOnlyWhileItHolds() throws {
    let library = Fixture.library()
    let a = thread("A", folder: UUID()), b = thread("B")
    library.addAgentThread(a)
    library.addAgentThread(b)
    XCTAssertEqual(library.agentThreadKeys, AgentThreadKeys(library.agentThreads), "an append extends it")

    library.updateAgentThread(a.id) { $0.title = "Renamed"; $0.archivedAt = Date(timeIntervalSince1970: 1_800_000_000) }
    XCTAssertEqual(library.agentThreadKeys, AgentThreadKeys(library.agentThreads), "same keys: kept, and still right")
    XCTAssertEqual(library.agentThread(folder: try XCTUnwrap(a.folderID))?.title, "Renamed")

    let moved = UUID()
    library.updateAgentThread(b.id) { $0.tabID = moved }
    XCTAssertNil(library.agentThreadKeys, "a key moved: dropped")
    XCTAssertEqual(library.agentThread(tab: moved)?.id, b.id)
    XCTAssertNil(library.agentThread(tab: try XCTUnwrap(b.tabID)))
    library.updateAgentThread(a.id) { $0.folderID = nil }
    XCTAssertNil(library.agentThreadKeys)
    XCTAssertNil(library.agentThread(folder: try XCTUnwrap(a.folderID)))
  }

  func testSharedKeyFindsTheFirstThread() throws {
    let library = Fixture.library()
    let tab = UUID(), folder = UUID()
    let first = thread("First", tab: tab, folder: folder), second = thread("Second", tab: tab, folder: folder)
    library.addAgentThread(first)
    library.addAgentThread(second)
    XCTAssertEqual(library.agentThread(tab: tab)?.id, first.id)
    XCTAssertEqual(library.agentThread(folder: folder)?.id, first.id)
    library.agentThreads.swapAt(0, 1)
    XCTAssertEqual(library.agentThread(tab: tab)?.id, second.id, "the first in the list now")
    library.updateAgentThread(second.id) { $0.tabID = nil; $0.folderID = nil }
    XCTAssertEqual(library.agentThread(tab: tab)?.id, first.id, "the next one once it lets go")
    XCTAssertEqual(library.agentThread(folder: folder)?.id, first.id)
  }

  func testFolderLookupFollowsEveryChange() {
    let library = Fixture.library()
    let ws = Fixture.workspace("Trip", in: library)
    let one = PageFolder(name: "One"), two = PageFolder(name: "Two")
    ws.insertFolder(one)
    ws.insertFolder(two)
    XCTAssertTrue(ws.folder(withID: two.id) === two)
    ws.removeFolder(one)
    XCTAssertNil(ws.folder(withID: one.id))
    XCTAssertTrue(ws.folder(withID: two.id) === two, "found at its new place")
    let three = PageFolder(name: "Three")
    ws.restoreFolders([three, one])
    XCTAssertNil(ws.folder(withID: two.id))
    XCTAssertTrue(ws.folder(withID: one.id) === one)
    XCTAssertTrue(ws.folder(withID: three.id) === three)
  }
}
