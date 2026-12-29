import XCTest
@testable import DewCore

/// Dew's store of agents' chats (`AgentHub`): what's a chat and what's Activity, their names, and the empty chats earlier
/// builds left there.
@MainActor
final class AgentHubTests: XCTestCase {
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

  @discardableResult
  private func keep(_ thread: AgentThread) -> AgentThread {
    actions.openAgentThread(thread)
    return library.agentThread(thread.id)!
  }

  /// A Dew Agent chat nothing was asked in.
  private func newChat() -> AgentThread {
    keep(AgentThread(sourceWorkspaceID: nil, sourceProfileID: BrowserProfile.personalID, surface: .hub, sourceIsPrivate: false))
  }

  /// An empty chat is used again for a new one, not one with a question going or a name the person gave it.
  func testWhichChatIsEmptyToUseAgain() {
    let fresh = newChat()
    XCTAssertTrue(AgentHub.isNewChat(fresh, in: hub))
    library.agentThreadIsLive = { $0 == fresh.id }
    XCTAssertFalse(AgentHub.isNewChat(fresh, in: hub), "a question on its way in it")
    library.agentThreadIsLive = nil
    library.updateAgentThread(fresh.id) {
      $0.title = "Mine"
      $0.titleSource = .person
    }
    XCTAssertFalse(AgentHub.isNewChat(library.agentThread(fresh.id)!, in: hub), "named")
  }

  /// At launch earlier builds' empty New chats go for good, one that lost its tab too; a named one and one with something
  /// in it stay.
  func testEmptyHubChatsGoAtLaunch() {
    let first = newChat(), second = newChat(), named = newChat()
    library.updateAgentThread(named.id) {
      $0.title = "Mine"
      $0.titleSource = .person
    }
    let asked = keep(AgentThread(title: "Asked", sourceWorkspaceID: home.id, sourceProfileID: BrowserProfile.personalID, surface: .panel))
    library.updateAgentThread(asked.id) { $0.lastMessageAt = self.t0 }
    let tabless = AgentThread(sourceWorkspaceID: nil, sourceProfileID: BrowserProfile.personalID, surface: .hub, sourceIsPrivate: false)
    library.addAgentThread(tabless)
    XCTAssertEqual(Set(actions.removeEmptyHubChats()), [first.id, second.id, tabless.id])
    for gone in [first, second, tabless] { XCTAssertNil(library.agentThread(gone.id)) }
    for kept in [named, asked] { XCTAssertNotNil(library.agentThread(kept.id)) }
    XCTAssertTrue(actions.removeEmptyHubChats().isEmpty, "once")
  }

  /// An outside agent's run Dew found no conversation for is Activity, named by its agent's first note, else the line Dew
  /// wrote, else its pages' titles. Found, or named, it keeps its own name.
  func testActivityIsNamedByWhatItsAgentDid() throws {
    let run = keep(AgentThread(kind: .outside, agentName: "Codex", sourceWorkspaceID: nil, sourceProfileID: BrowserProfile.personalID,
                               surface: .outside, createdAt: t0))
    let page = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://docs.example")!, thread: run.id))
    page.title = "Docs"
    func name() -> String? { library.agentThread(run.id).flatMap { AgentHub.activityName($0, library: library) } }
    library.agentThreadIsActivity = { _ in false }
    XCTAssertNil(name(), "its conversation found: a chat")
    library.agentThreadIsActivity = { _ in true }
    XCTAssertEqual(name(), "Docs", "its pages' titles")
    actions.setAgentThreadTitle(run.id, "Reading the API docs", source: .dewAgent)
    XCTAssertEqual(name(), "Reading the API docs", "Dew's line")
    library.addAgentThreadEvent(run.id, kind: .say, author: .agent, text: "Fixing the docs build", now: t0.addingTimeInterval(60))
    library.addAgentThreadEvent(run.id, kind: .say, author: .agent, text: "Found it", now: t0.addingTimeInterval(120))
    XCTAssertEqual(name(), "Fixing the docs build", "its agent's first note wins")
    actions.setAgentThreadTitle(run.id, "Docs fixes", source: .person)
    XCTAssertNil(name(), "named")
  }

  /// A chat's row's name has no "<Agent> · " for any agent, Dew Agent too; untitled keeps the agent's name, a Dew Agent
  /// chat not asked anything is "New chat".
  func testChatRowsDropTheAgentsName() {
    XCTAssertEqual(AgentHub.rowTitle("Claude Code · Fix login", agentName: "Claude Code"), "Fix login")
    XCTAssertEqual(AgentHub.rowTitle("Dew Agent · Trip", agentName: "Dew Agent"), "Trip")
    XCTAssertEqual(AgentHub.rowTitle("Claude Code", agentName: "Claude Code"), "Claude Code", "untitled")
    XCTAssertEqual(AgentHub.rowTitle("Dew Agent", agentName: "Dew Agent"), "New chat")
  }
}
