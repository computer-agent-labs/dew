import GRDB
import XCTest
@testable import DewCore

/// Agents' threads saved and loaded: one `agentThread` row each, written in the same
/// batch as its tab in the hub; back at launch with their tab, as interrupted when they were working; the hub one, Dew's.
@MainActor
final class AgentThreadPersistenceTests: XCTestCase {
  var db: AppDatabase!
  var library: BrowserLibrary!
  var store: SessionStore!
  var home: Workspace!
  var actions: BrowserActions!

  override func setUp() async throws {
    db = try AppDatabase.inMemory()
    library = BrowserLibrary()
    store = SessionStore(database: db, library: library)
    store.startAutosave()
    home = Fixture.workspace("Home", in: library)
    library.currentWorkspace = home
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("agent-threads-"))!),
                             effects: RecordingEffects())
  }

  func newThread() -> AgentThread {
    AgentThread(title: "Compare the plans", sourceWorkspaceID: home.id, sourceProfileID: BrowserProfile.personalID, surface: .panel,
                executionMacID: "mac-a")
  }

  func testAThreadAndItsTabGoInOneBatch() async throws {
    let thread = newThread()
    let tab = try XCTUnwrap(actions.openAgentThread(thread))
    let batch = store.makeBatch()
    XCTAssertEqual(batch.upsertAgentThreads.map(\.id), [thread.id.uuidString])
    XCTAssertTrue(batch.upsertTabs.contains { $0.id == tab.id.uuidString }, "its tab, in the same batch")
    XCTAssertTrue(batch.upsertWorkspaces.contains { $0.id == Workspace.agentsWorkspaceId.uuidString }, "the hub, made for it")
    try await db.writer.write { try batch.apply($0) }
    let row = try await db.writer.read { try AgentThreadRecord.fetchOne($0, key: thread.id.uuidString) }
    XCTAssertEqual(row?.tabId, tab.id.uuidString)
    XCTAssertEqual(row?.sourceWorkspaceId, home.id.uuidString)
    XCTAssertEqual(row?.surface, "panel")

    library.removeAgentThread(thread.id)
    let gone = store.makeBatch()
    XCTAssertEqual(gone.deleteAgentThreadIds, [thread.id.uuidString])
  }

  /// Saved and loaded: every field back, the tab's address naming it; a thread saved working (or waiting on the person)
  /// comes back idle, its run and request gone, so no old reply answers them.
  func testRoundTripRestoresThreadsAndSettlesInterruptedRuns() async throws {
    let thread = newThread()
    let lead = UUID()
    let tab = try XCTUnwrap(actions.openAgentThread(thread))
    // The chat's transcript is kept as its owner wrote it, whatever it holds.
    let transcript = #"{"history":[{"user":"Hello"}],"holdsReading":true}"#
    let request = AgentThread.PendingRequest(id: UUID(), runID: UUID(), title: "Let Dew Agent click “Place order”?")
    let seen = Date(timeIntervalSince1970: 1_800_000_000)
    library.updateAgentThread(thread.id) {
      $0.state = .needsYou
      $0.runID = request.runID
      $0.pendingRequest = request
      $0.transcript = transcript
      $0.lastActivityAt = seen
      $0.readAt = seen
      // A job's worker's link to its lead (saved on this Mac).
      $0.leadID = lead
    }
    await store.waitForWrites()
    let saved = try await db.writer.read { try AgentThreadRecord.fetchOne($0, key: thread.id.uuidString) }
    XCTAssertEqual(saved?.state, "needsYou")
    XCTAssertNotNil(saved?.pendingRequest)

    let restored = try SessionStore.loadLibrary(from: db)
    let back = try XCTUnwrap(restored.agentThread(thread.id))
    XCTAssertEqual(back.title, "Compare the plans")
    XCTAssertEqual(back.kind, .dewAgent)
    XCTAssertEqual(back.agentName, "Dew Agent")
    XCTAssertEqual(back.sourceWorkspaceID, home.id)
    XCTAssertEqual(back.sourceProfileID, BrowserProfile.personalID)
    XCTAssertEqual(back.surface, .panel)
    XCTAssertEqual(back.executionMacID, "mac-a")
    XCTAssertEqual(back.tabID, tab.id)
    XCTAssertEqual(back.transcript, transcript)
    XCTAssertEqual(back.lastActivityAt, seen)
    XCTAssertEqual(back.readAt, seen)
    XCTAssertEqual(back.leadID, lead, "its lead, for a job's worker")
    if DewExtras.hasPrivateFeatures {
      XCTAssertEqual(back.state, .idle, "no run outlives its process")
      XCTAssertEqual(restored.interruptedAtLoad.map(\.id), [thread.id], "kept as it was saved, for analytics")
      XCTAssertEqual(restored.interruptedAtLoad.first?.state, .needsYou)
      XCTAssertNil(back.runID)
      XCTAssertNil(back.pendingRequest)
      XCTAssertEqual(restored.workingAgentThreadCount + restored.needsYouAgentThreadCount, 0)
      XCTAssertTrue(restored.changeLog.pending.agentThreads.contains(thread.id), "settled and recorded: its row says so next")
    } else {
      // A build without Dew Agent leaves its cut run as saved, for Dew's own build's recovery.
      XCTAssertEqual(back.state, .needsYou)
      XCTAssertEqual(back.runID, request.runID)
      XCTAssertEqual(back.pendingRequest?.id, request.id)
      XCTAssertTrue(restored.interruptedAtLoad.isEmpty)
    }
    let hub = try XCTUnwrap(restored.workspace(withID: Workspace.agentsWorkspaceId))
    let restoredTab = try XCTUnwrap(hub.tabs.first { $0.id == tab.id })
    XCTAssertEqual(DewPage.agentThreadID(restoredTab.url), thread.id, "its address finds it again")
  }

  /// A build without Dew Agent settles only outside agents' threads: Dew Agent's keep their cut run, request and state as
  /// saved, so Dew's own build recovers the run from its journal at its next launch.
  func testABuildWithoutDewAgentLeavesItsCutRunsForDewsOwnBuild() {
    let dewAgent = newThread()
    let outside = AgentThread(kind: .outside, agentName: "Claude Code", title: "Fix the build", sourceWorkspaceID: home.id,
                              sourceProfileID: BrowserProfile.personalID, surface: .outside)
    library.addAgentThread(dewAgent)
    library.addAgentThread(outside)
    let run = UUID()
    for id in [dewAgent.id, outside.id] {
      library.updateAgentThread(id) {
        $0.state = .working
        $0.runID = run
      }
    }
    library.settleInterruptedAgentThreads(dewAgentRecovers: false)
    XCTAssertEqual(library.agentThread(dewAgent.id)?.state, .working)
    XCTAssertEqual(library.agentThread(dewAgent.id)?.runID, run, "its journal's run")
    XCTAssertEqual(library.agentThread(outside.id)?.state, .idle, "an outside agent's run is that process's")
    XCTAssertNil(library.agentThread(outside.id)?.runID)
    XCTAssertEqual(library.interruptedAtLoad.map(\.id), [outside.id])
  }

  /// A name the person gave a thread is saved as theirs: after a relaunch Dew Agent doesn't name it again; one still the
  /// question's words still wants Dew Agent's.
  func testAPersonsNameIsKeptAsTheirs() async throws {
    let named = newThread()
    _ = try XCTUnwrap(actions.openAgentThread(named))
    var asked = newThread()
    asked.titleSource = .provisional
    _ = try XCTUnwrap(actions.openAgentThread(asked))
    let tab = try XCTUnwrap(library.agentThread(named.id)?.tabID.flatMap(library.tab(withID:)))
    actions.renameTab(tab, as: "Our trip")
    XCTAssertEqual(library.agentThread(named.id)?.titleSource, .person)
    await store.waitForWrites()

    let restored = try SessionStore.loadLibrary(from: db)
    let back = try XCTUnwrap(restored.agentThread(named.id))
    XCTAssertEqual(back.title, "Our trip")
    XCTAssertEqual(back.titleSource, .person)
    XCTAssertFalse(back.wantsDewAgentName, "a restored thread the person named isn't named again")
    XCTAssertEqual(back.renameRevision, 0, "revisions aren't saved: no request outlives its process")
    XCTAssertEqual(restored.agentThread(asked.id)?.titleSource, .provisional)
    XCTAssertTrue(restored.agentThread(asked.id)?.wantsDewAgentName == true)
  }

  /// Loaded (or imported) with a hub that isn't as Dew has it, or with none: `ensureAgents` makes or puts back the one
  /// hub, and never a second.
  func testRestoreLeavesOneHubAsDewHasIt() async throws {
    let hub = actions.ensureAgents()
    hub.title = "Bots"
    hub.icon = "🤖"
    await store.waitForWrites()

    let restored = try SessionStore.loadLibrary(from: db)
    let back = restored.ensureAgents()
    XCTAssertEqual(back.id, Workspace.agentsWorkspaceId)
    XCTAssertEqual(back.title, Workspace.agentsTitle)
    XCTAssertEqual(back.icon, Workspace.agentsIcon)
    XCTAssertTrue(restored.ensureAgents() === back)
    XCTAssertEqual(restored.workspaces.filter(\.isAgents).count, 1)

    let fresh = try SessionStore.loadLibrary(from: try AppDatabase.inMemory())
    XCTAssertNil(fresh.workspace(withID: Workspace.agentsWorkspaceId))
    let made = fresh.ensureAgents()
    XCTAssertEqual(fresh.workspaces.filter(\.isAgents).map(\.id), [made.id], "made once on a first launch")
  }
}
