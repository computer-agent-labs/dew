import XCTest
@testable import DewCore

/// Agents' archive and lifecycle: the 7-day sweep on an
/// injected clock, never for a thread that works or needs the person; archive by hand stops the work first and keeps the
/// transcript and pages; Unarchive; Delete; a source workspace that goes forgets its panel pointer; each account's
/// threads are its own.
@MainActor
final class AgentThreadArchiveTests: XCTestCase {
  private var library: BrowserLibrary!
  private var home: Workspace!
  private var fx: RecordingEffects!
  private var actions: BrowserActions!
  private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  private let day: TimeInterval = 24 * 60 * 60

  override func setUp() async throws {
    library = Fixture.library()
    home = Fixture.workspace("Trip", in: library)
    library.currentWorkspace = home
    fx = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "agent-archive-\(UUID())")!),
                             effects: fx)
    let start = t0
    actions.agentClock = { start }
  }

  private var hub: Workspace { library.workspaces.first(where: \.isAgents)! }

  /// A thread kept with its chat's tab in the hub, started and last active at `t0`.
  @discardableResult
  private func kept(_ title: String = "Find a hotel", state: AgentThread.State = .idle) throws -> (AgentThread, BrowserTab) {
    let thread = AgentThread(title: title, sourceWorkspaceID: home.id, sourceProfileID: BrowserProfile.personalID, surface: .panel,
                             createdAt: t0)
    let tab = try XCTUnwrap(actions.openAgentThread(thread))
    library.updateAgentThread(thread.id) {
      $0.lastActivityAt = self.t0
      $0.state = state
      if state != .idle { $0.runID = UUID() }
      if state == .needsYou { $0.pendingRequest = AgentThread.PendingRequest(id: UUID(), runID: $0.runID, title: "Allow?") }
    }
    return (try XCTUnwrap(library.agentThread(thread.id)), tab)
  }

  private func at(_ offset: TimeInterval) {
    let now = t0.addingTimeInterval(offset)
    actions.agentClock = { now }
  }

  // MARK: The sweep

  /// 6 days 23 hours untouched: kept. 7 days 1 hour: archived, with a toast and Undo; Undo brings it back, and its time
  /// starts over, so the next sweep leaves it.
  func testSweepArchivesOnlyPastSevenDays() throws {
    let (thread, _) = try kept()
    at(6 * day + 23 * 3600)
    XCTAssertEqual(actions.sweepAgentThreads(announce: true), [], "6d23h: not yet")
    XCTAssertNil(library.agentThread(thread.id)?.archivedAt)
    XCTAssertTrue(fx.toasts.isEmpty, "nothing said")

    at(7 * day + 3600)
    XCTAssertEqual(actions.sweepAgentThreads(announce: true), [thread.id], "7d01h: archived")
    let archived = try XCTUnwrap(library.agentThread(thread.id))
    XCTAssertEqual(archived.archivedAt, t0.addingTimeInterval(7 * day + 3600), "on the sweep's clock")
    XCTAssertEqual(archived.hubSection, .archived)
    XCTAssertEqual(fx.toasts.last?.title, "Chat archived")
    XCTAssertEqual(fx.toasts.last?.subtitle, "Untouched for 7 days")
    XCTAssertEqual(fx.toasts.last?.showsUndo, true, "with Undo")

    fx.performUndo()
    let back = try XCTUnwrap(library.agentThread(thread.id))
    XCTAssertNil(back.archivedAt, "Undo: back in Chats")
    XCTAssertEqual(back.usedAt, t0.addingTimeInterval(7 * day + 3600), "its time starts over")
    XCTAssertEqual(actions.sweepAgentThreads(announce: true), [], "not archived again by the next sweep")
  }

  /// In the background (Dew not in front): archived without a toast.
  func testSweepInTheBackgroundSaysNothing() throws {
    let (thread, _) = try kept()
    at(8 * day)
    XCTAssertEqual(actions.sweepAgentThreads(announce: false), [thread.id])
    XCTAssertTrue(fx.toasts.isEmpty)
    XCTAssertTrue(fx.undoStack.isEmpty)
  }

  /// Working and needs-you threads never archive themselves, however old.
  func testWorkingAndNeedsYouAreExempt() throws {
    let (idle, _) = try kept("Idle")
    let (working, _) = try kept("Working", state: .working)
    let (waiting, _) = try kept("Waiting", state: .needsYou)
    at(30 * day)
    XCTAssertEqual(actions.sweepAgentThreads(announce: false), [idle.id], "only the idle one")
    XCTAssertNil(library.agentThread(working.id)?.archivedAt)
    XCTAssertNil(library.agentThread(waiting.id)?.archivedAt)
    XCTAssertEqual(library.workingAgentThreadCount, 1)
    XCTAssertEqual(library.needsYouAgentThreadCount, 1)
  }

  /// The person's use (opening its chat) or a read counts as much as its transcript's activity.
  func testUseAndReadsCountAsTouches() throws {
    let (used, _) = try kept("Used")
    let (read, _) = try kept("Read")
    let (inPanel, _) = try kept("Used in a panel")
    let (left, _) = try kept("Left")
    at(3 * day)
    actions.openAgentThreadChat(used.id)
    XCTAssertEqual(library.agentThread(used.id)?.usedAt, t0.addingTimeInterval(3 * day), "opening it is a use, on the clock")
    library.updateAgentThread(read.id) { $0.readAt = self.t0.addingTimeInterval(3 * self.day) }
    // Used in a panel (`DewAgentChatController.notePanelUse` records it here): its deadline
    // moves with it.
    XCTAssertEqual(library.agentThread(inPanel.id)?.archiveDeadline, t0.addingTimeInterval(7 * day))
    actions.noteAgentThreadUse(inPanel.id)
    XCTAssertEqual(library.agentThread(inPanel.id)?.archiveDeadline, t0.addingTimeInterval(10 * day), "seven days from its use")
    at(8 * day)
    XCTAssertEqual(actions.sweepAgentThreads(announce: false), [left.id])
  }

  /// The next sweep: a second past the earliest deadline, at most 7 days on (a thread working now has none yet).
  func testNextSweepIsTheEarliestDeadline() throws {
    let (thread, _) = try kept()
    XCTAssertEqual(thread.archiveDeadline, t0.addingTimeInterval(7 * day))
    XCTAssertEqual(actions.nextAgentSweep(after: t0.addingTimeInterval(day)), t0.addingTimeInterval(7 * day + 1))
    library.updateAgentThread(thread.id) { $0.state = .working; $0.runID = UUID() }
    XCTAssertNil(library.agentThread(thread.id)?.archiveDeadline, "working: no deadline")
    XCTAssertEqual(actions.nextAgentSweep(after: t0.addingTimeInterval(day)), t0.addingTimeInterval(8 * day), "7 days on")
  }

  // MARK: By hand

  /// A running thread archived by hand: its work is stopped first (`onAgentThreadsStopping`, before it's archived), then
  /// it's archived idle, its run and card gone; its transcript, folder and pages kept, the pages unloaded; every panel is
  /// told (`onAgentThreadsLeft`); a toast with Undo.
  func testManualArchiveOfARunningThreadStopsItFirst() throws {
    let (thread, chat) = try kept(state: .working)
    library.updateAgentThread(thread.id) { $0.transcript = "{\"saved\":true}" }
    let page = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://hotels.example")!, thread: thread.id))
    let folderID = try XCTUnwrap(library.agentThread(thread.id)?.folderID)
    @MainActor final class Seen { var stopped: [UUID] = []; var archivedAtStop: [Bool] = []; var left: [UUID] = [] }
    let seen = Seen()
    let threads: BrowserLibrary = library
    actions.onAgentThreadsStopping = { ids in
      seen.stopped += ids
      seen.archivedAtStop += ids.map { threads.agentThread($0)?.archivedAt != nil }
    }
    library.onAgentThreadsLeft = { seen.left += $0 }

    at(day)
    actions.archiveAgentThreads([thread.id])
    XCTAssertEqual(seen.stopped, [thread.id], "its work stopped")
    XCTAssertEqual(seen.archivedAtStop, [false], "before it was archived")
    let archived = try XCTUnwrap(library.agentThread(thread.id))
    XCTAssertEqual(archived.archivedAt, t0.addingTimeInterval(day))
    XCTAssertEqual(archived.state, .idle)
    XCTAssertNil(archived.runID)
    XCTAssertNil(archived.pendingRequest)
    XCTAssertFalse(archived.isWorking)
    XCTAssertEqual(library.workingAgentThreadCount, 0, "the hub's tile grays")
    XCTAssertEqual(archived.transcript, "{\"saved\":true}", "its transcript kept")
    XCTAssertTrue(chat.workspace === hub && page.workspace === hub, "its pages kept, not closed")
    XCTAssertNotNil(hub.folder(withID: folderID), "its folder kept")
    XCTAssertTrue(fx.unloaded.contains { $0 === chat } && fx.unloaded.contains { $0 === page }, "its pages unloaded")
    XCTAssertEqual(seen.left, [thread.id], "every panel showing it goes to its list")
    XCTAssertEqual(fx.toasts.last?.title, "Chat archived")
    XCTAssertEqual(fx.toasts.last?.subtitle, "Dew Agent · Find a hotel")

    actions.archiveAgentThreads([thread.id])
    XCTAssertEqual(seen.stopped, [thread.id], "archived once")
  }

  /// Mark as done on a thread's chat (its row's ✓, its menu item, the keys: `removeTab`) or its folder (✓, Mark Folder as
  /// Done…) archives the thread: its run stopped, its chat's tab and pages kept, a toast with
  /// Undo, nothing asked and nothing in Recent Pages. A page of its folder is marked as done as any page.
  func testMarkAsDoneArchivesTheThread() throws {
    let (thread, chat) = try kept(state: .working)
    let page = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://hotels.example")!, thread: thread.id))
    let folder = try XCTUnwrap(library.agentThread(thread.id)?.folderID.flatMap(hub.folder(withID:)))
    @MainActor final class Seen { var stopped: [UUID] = [] }
    let seen = Seen()
    actions.onAgentThreadsStopping = { seen.stopped += $0 }

    actions.removeTab(page)
    XCTAssertFalse(hub.tabs.contains { $0 === page }, "a page of its folder: closed")
    XCTAssertNil(library.agentThread(thread.id)?.archivedAt, "the thread not archived by it")

    at(day)
    actions.removeTab(chat)
    let archived = try XCTUnwrap(library.agentThread(thread.id))
    XCTAssertEqual(archived.archivedAt, t0.addingTimeInterval(day), "archived")
    XCTAssertEqual(archived.hubSection, .archived)
    XCTAssertEqual(seen.stopped, [thread.id], "its run stopped")
    XCTAssertTrue(chat.workspace === hub && !chat.liveState.pendingDeletion, "its chat's tab kept, not closed")
    XCTAssertFalse(actions.recentlyClosed.contains { $0 === chat }, "not in Recent Pages")
    XCTAssertEqual(fx.toasts.last?.title, "Chat archived")
    XCTAssertEqual(fx.toasts.last?.showsUndo, true)
    fx.performUndo()
    XCTAssertNil(library.agentThread(thread.id)?.archivedAt, "Undo: back in Chats")

    actions.requestMarkFolderAsDone(folder)
    XCTAssertTrue(fx.confirmations.isEmpty, "its folder: nothing asked")
    XCTAssertNotNil(library.agentThread(thread.id)?.archivedAt, "its folder's ✓ archives it too")
    XCTAssertNotNil(hub.folder(withID: folder.id), "its folder kept")
    XCTAssertTrue(chat.workspace === hub, "its chat kept")
  }

  /// An empty chat (the hub's New chat, never asked anything) isn't archived: marked as done, archived by hand or reached
  /// by the sweep, it's deleted, with its tab, and no Undo: archive is only for chats something has happened in.
  /// Asked one question, or named by the person, it archives as any chat does.
  func testAnEmptyChatIsDeletedNotArchived() throws {
    func empty(_ title: String? = nil) throws -> (AgentThread, BrowserTab) {
      let thread = AgentThread(title: title, sourceWorkspaceID: nil, sourceProfileID: BrowserProfile.personalID, surface: .hub, createdAt: t0)
      return (thread, try XCTUnwrap(actions.openAgentThread(thread)))
    }

    let (done, doneChat) = try empty()
    actions.removeTab(doneChat)
    XCTAssertNil(library.agentThread(done.id), "marked as done: deleted")
    XCTAssertFalse(hub.tabs.contains { $0 === doneChat }, "its chat's tab gone")
    XCTAssertEqual(fx.toasts.last?.title, "Empty chat removed")
    XCTAssertEqual(fx.toasts.last?.showsUndo, false, "nothing to undo")

    let (byHand, _) = try empty()
    actions.archiveAgentThreads([byHand.id])
    XCTAssertNil(library.agentThread(byHand.id), "archived by hand: deleted")
    // Another Mac's empty thread is archived here, never deleted: a delete would retire it for the whole account.
    var remote = AgentThread(sourceWorkspaceID: nil, sourceProfileID: BrowserProfile.personalID, surface: .hub, createdAt: t0)
    remote.isRemote = true
    XCTAssertNotNil(actions.openAgentThread(remote))
    actions.archiveAgentThreads([remote.id])
    XCTAssertNotNil(library.agentThread(remote.id)?.archivedAt, "another Mac's: archived, not deleted")

    let (swept, _) = try empty()
    let (named, _) = try empty()
    actions.setAgentThreadTitle(named.id, "Ideas for Sam")
    let (asked, _) = try kept()
    // Empty as saved, but a PDF opened under its chat, or its chat live in memory (a question on its way, a setup in it).
    let (withPage, withPageChat) = try empty()
    actions.createTab(in: hub, url: URL(fileURLWithPath: "/tmp/Receipt.pdf"), switchToTab: true, parent: withPageChat)
    let (live, _) = try empty()
    actions.agentThreadIsLive = { $0 == live.id }
    at(8 * day)
    let before = fx.toasts.count
    actions.sweepAgentThreads(announce: true)
    XCTAssertNil(library.agentThread(swept.id), "swept: deleted")
    XCTAssertNotNil(library.agentThread(named.id)?.archivedAt, "named by the person: archived")
    XCTAssertNotNil(library.agentThread(asked.id)?.archivedAt, "asked something: archived")
    XCTAssertNotNil(library.agentThread(withPage.id)?.archivedAt, "a page under its chat: archived, the page kept")
    XCTAssertNotNil(library.agentThread(live.id)?.archivedAt, "live in its chat: archived")
    XCTAssertEqual(fx.toasts.dropFirst(before).map(\.title), ["4 chats archived"], "only the archived ones announced")
  }

  /// The hub showing the archived thread moves off it: its page beside the chat goes back to its folder, the next
  /// thread's chat takes the main pane (not marked read, not stamped as used).
  func testArchivingTheSelectedThreadMovesTheHubOff() throws {
    let (other, otherChat) = try kept("Other")
    let (thread, chat) = try kept("Shown")
    let page = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://hotels.example")!, thread: thread.id))
    XCTAssertTrue(actions.showBesideThread(page))
    XCTAssertTrue(hub.primaryTab === chat && hub.secondaryTab === page)
    let otherUse = library.agentThread(other.id)?.usedAt

    actions.archiveAgentThreads([thread.id])
    XCTAssertTrue(hub.primaryTab === otherChat, "the next thread's chat")
    XCTAssertFalse(page.displayInSideView, "its page back in its folder")
    XCTAssertNil(hub.secondaryTab)
    XCTAssertEqual(library.agentThread(other.id)?.usedAt, otherUse, "not a use of the next one")

    actions.archiveAgentThreads([other.id])
    XCTAssertNil(hub.primaryTab, "nothing left in Chats: nothing shown")
  }

  /// Unarchive (its menu, a click on its row) brings it back to Chats; ↑ / ↓ reaching it in an open Archived don't. The
  /// Archived section lists the latest archived first.
  func testUnarchiveBringsItBackToChats() throws {
    let (a, chatA) = try kept("A")
    let (b, _) = try kept("B")
    at(day)
    actions.archiveAgentThreads([a.id])
    at(2 * day)
    actions.archiveAgentThreads([b.id])
    XCTAssertEqual(SidebarRowsBuilder.hubBase(for: hub).archived.map(\.id), [b.id, a.id], "the latest archived first")

    actions.openInHub(chatA)
    XCTAssertNotNil(library.agentThread(a.id)?.archivedAt, "looked at by its keys: still archived")
    actions.openInHub(chatA, click: true)
    XCTAssertNil(library.agentThread(a.id)?.archivedAt, "clicked: back")
    XCTAssertEqual(library.agentThread(a.id)?.hubSection, .chats)
    XCTAssertEqual(library.agentThread(a.id)?.usedAt, t0.addingTimeInterval(2 * day))

    actions.unarchiveAgentThreads([b.id])
    XCTAssertEqual(library.agentThread(b.id)?.hubSection, .chats, "Unarchive from its menu")
  }

  // MARK: Delete

  /// Asked first; then the thread, its chat's tab, its folder and its pages go, its work stopped first, without Undo and
  /// without a place in Recent Pages; every panel showing it goes to its list.
  func testDeleteRemovesThreadTabFolderAndPages() throws {
    let (other, otherChat) = try kept("Other")
    let (thread, chat) = try kept(state: .working)
    let page = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://hotels.example")!, thread: thread.id))
    let folderID = try XCTUnwrap(library.agentThread(thread.id)?.folderID)
    actions.openAgentThreadChat(thread.id)
    @MainActor final class Seen { var stopped: [UUID] = []; var left: [UUID] = [] }
    let seen = Seen()
    actions.onAgentThreadsStopping = { seen.stopped += $0 }
    library.onAgentThreadsLeft = { seen.left += $0 }

    actions.confirmDeleteAgentThread(thread.id)
    let ask = try XCTUnwrap(fx.confirmations.last, "asked first")
    XCTAssertNotNil(library.agentThread(thread.id), "nothing gone yet")
    let delete = try XCTUnwrap(ask.buttons.first { $0.style == .danger })
    delete.action()

    XCTAssertNil(library.agentThread(thread.id), "the thread")
    XCTAssertFalse(hub.tabs.contains { $0 === chat || $0 === page }, "its chat's tab and its pages")
    XCTAssertNil(hub.folder(withID: folderID), "its folder")
    XCTAssertEqual(seen.stopped, [thread.id], "its work stopped first")
    XCTAssertEqual(seen.left, [thread.id], "panels showing it go to their list")
    XCTAssertFalse(actions.recentlyClosed.contains { $0 === chat || $0 === page }, "not in Recent Pages")
    XCTAssertTrue(hub.primaryTab === otherChat, "the hub moved to the next chat")
    XCTAssertNotNil(library.agentThread(other.id))
  }

  // MARK: Its source workspace

  /// The workspace a thread was started from archived or deleted: its threads stay in the hub with their sign-ins, and
  /// its panel pointer is forgotten (`BrowserLibrary.onWorkspaceLeft`).
  func testSourceWorkspaceArchivedOrDeletedClearsItsPointer() throws {
    let memory = AgentPanelMemory(defaults: UserDefaults(suiteName: "agent-archive-memory-\(UUID())")!, accountID: { "a" })
    library.onWorkspaceLeft = { memory.clear(workspace: $0) }
    let other = Fixture.workspace("Elsewhere", in: library)
    library.currentWorkspace = other
    let (thread, _) = try kept()
    memory.noteUse(of: thread.id, in: home.id, at: t0)

    actions.archiveWorkspace(home)
    XCTAssertNil(memory.pointer(for: home.id), "its pointer cleared")
    let stays = try XCTUnwrap(library.agentThread(thread.id), "the thread stays")
    XCTAssertEqual(stays.sourceWorkspaceID, home.id, "with where it was started")
    XCTAssertEqual(stays.sourceProfileID, BrowserProfile.personalID, "and its sign-ins")
    XCTAssertNil(stays.archivedAt, "not archived with it")
    XCTAssertTrue(hub.tabs.contains { $0.id == stays.tabID }, "its chat still in the hub")

    let gone = Fixture.workspace("Gone", in: library)
    let fromGone = AgentThread(title: "x", sourceWorkspaceID: gone.id, sourceProfileID: BrowserProfile.personalID, surface: .panel,
                               createdAt: t0)
    XCTAssertNotNil(actions.openAgentThread(fromGone))
    memory.noteUse(of: fromGone.id, in: gone.id, at: t0)
    actions.deleteWorkspace(gone, undoable: false)
    XCTAssertNil(memory.pointer(for: gone.id), "deleted: its pointer cleared too")
    XCTAssertNotNil(library.agentThread(fromGone.id), "its thread stays")
  }

  /// Archived by Set Up (the archival use case itself), or by another Mac's record and then restored from one: the
  /// pointer is cleared all the same, the hub thread and its profile kept, and the restored workspace's panel opens on its
  /// list.
  func testSetUpOrSyncedArchiveClearsThePointerToo() throws {
    let memory = AgentPanelMemory(defaults: UserDefaults(suiteName: "agent-archive-sync-\(UUID())")!, accountID: { "a" })
    library.onWorkspaceLeft = { memory.clear(workspace: $0) }
    let other = Fixture.workspace("Elsewhere", in: library)
    library.currentWorkspace = other
    let (thread, _) = try kept()

    // Set Up's archive (`BrowserActions+Setup` calls the use case directly).
    memory.noteUse(of: thread.id, in: home.id, at: t0)
    WorkspaceArchivalUseCase.archive(home, in: library, timestamp: t0)
    XCTAssertNil(memory.pointer(for: home.id), "Set Up's archive clears it")
    WorkspaceArchivalUseCase.unarchive(home, in: library)

    // Another Mac archives it, then restores it.
    memory.noteUse(of: thread.id, in: home.id, at: t0)
    let applier = LiveSyncApplier(sources: LiveSyncSources(library: library))
    let key = LiveRecordKey(LiveSyncRecords.workspace, home.id.uuidString)
    var fields = try XCTUnwrap(LiveSyncRecords.workspaceRecord(home, in: library))
    fields["archived"] = .number(t0.timeIntervalSince1970)
    _ = applier.apply(LiveApplyPlan(upserts: [key: fields]))
    XCTAssertTrue(library.archivedWorkspaces.contains(home), "archived from the other Mac")
    XCTAssertNil(memory.pointer(for: home.id), "a synced archive clears it")
    fields["archived"] = LiveValue.null
    _ = applier.apply(LiveApplyPlan(upserts: [key: fields]))
    XCTAssertTrue(library.workspaces.contains(home), "restored from the other Mac")
    XCTAssertNil(memory.pointer(for: home.id), "nothing resumes")
    XCTAssertEqual(AgentPanelMemory.decide(workspace: home, pointer: memory.pointer(for: home.id), threads: library.agentThreads,
                                           now: t0.addingTimeInterval(60)), .list, "the restored workspace opens on its list")
    let stays = try XCTUnwrap(library.agentThread(thread.id), "the hub thread stays")
    XCTAssertEqual(stays.sourceProfileID, BrowserProfile.personalID, "with its profile")

    // A synced delete too.
    memory.noteUse(of: thread.id, in: home.id, at: t0)
    _ = applier.apply(LiveApplyPlan(deletes: [key]))
    XCTAssertFalse(library.workspaces.contains(home), "deleted from the other Mac")
    XCTAssertNil(memory.pointer(for: home.id), "a synced delete clears it")
    XCTAssertNotNil(library.agentThread(thread.id))
  }

  // MARK: Accounts and relaunch

  /// Threads live in the open account's database: another account's shows none of them, and the panel's memory is kept
  /// under each account's own key. The archive's times are saved (`v20-agent-thread-used-at`).
  func testEachAccountHasItsOwnThreads() async throws {
    let dbA = try AppDatabase.inMemory()
    let dbB = try AppDatabase.inMemory()
    let store = SessionStore(database: dbA, library: library)
    store.startAutosave()
    let (thread, _) = try kept()
    at(day)
    actions.openAgentThreadChat(thread.id)
    actions.archiveAgentThreads([thread.id], announce: false)
    await store.waitForWrites()

    let a = try SessionStore.loadLibrary(from: dbA)
    let back = try XCTUnwrap(a.agentThread(thread.id), "account A's own")
    XCTAssertEqual(back.usedAt, t0.addingTimeInterval(day), "its use saved")
    XCTAssertEqual(back.archivedAt, t0.addingTimeInterval(day), "archived as saved")
    let b = try SessionStore.loadLibrary(from: dbB)
    XCTAssertTrue(b.agentThreads.isEmpty, "account B's database has none of A's threads")

    let defaults = UserDefaults(suiteName: "agent-archive-accounts-\(UUID())")!
    let memoryA = AgentPanelMemory(defaults: defaults, accountID: { "a" })
    let memoryB = AgentPanelMemory(defaults: defaults, accountID: { "b" })
    memoryA.noteUse(of: thread.id, in: home.id, at: t0)
    XCTAssertNotNil(memoryA.pointer(for: home.id))
    XCTAssertNil(memoryB.pointer(for: home.id), "nor its panel's last chat, even on shared defaults")
  }

  /// A relaunch never resumes an interrupted run nor revives its card: a thread saved waiting on the
  /// person loads idle, its run and request gone, and so is never exempt from the sweep for a card nobody can answer.
  func testRelaunchLeavesInterruptedThreadsInert() throws {
    let (thread, _) = try kept(state: .needsYou)
    XCTAssertNotNil(library.agentThread(thread.id)?.pendingRequest)
    library.settleInterruptedAgentThreads(dewAgentRecovers: true)  // as Dew's own build, which recovers Dew Agent's runs
    let settled = try XCTUnwrap(library.agentThread(thread.id))
    XCTAssertEqual(settled.state, .idle)
    XCTAssertNil(settled.runID)
    XCTAssertNil(settled.pendingRequest, "its old Allow answers nothing")
    at(8 * day)
    XCTAssertEqual(actions.sweepAgentThreads(announce: false), [thread.id], "archivable once inert")
  }
}
