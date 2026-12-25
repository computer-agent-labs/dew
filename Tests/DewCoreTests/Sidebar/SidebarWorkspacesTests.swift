import XCTest
@testable import DewCore

/// Which workspaces a window's sidebar draws (`SidebarWorkspaces`): the visible ones, the same in every window, the
/// person's first, then Agent hub.
@MainActor
final class SidebarWorkspacesTests: XCTestCase {
  private var library: BrowserLibrary!
  /// The first window's workspace.
  private var a: Workspace!
  private var b: Workspace!
  private var agents: Workspace!

  override func setUp() async throws {
    library = Fixture.library()
    a = Fixture.workspace("A", in: library)
    Fixture.tab("https://a.example", in: a)
    b = Fixture.workspace("B", in: library)
    Fixture.tab("https://b.example", in: b)
    agents = library.ensureAgents()
  }

  private func shown(_ own: Workspace?) -> [Workspace] { SidebarWorkspaces.shown(in: library, window: own) }

  func testAgentHubIsDrawnLastInEveryWindow() {
    library.currentWorkspace = a
    XCTAssertEqual(shown(a).map(\.title), ["A", "B", Workspace.agentsTitle])
    library.otherWindowsWorkspaces = [agents]
    XCTAssertEqual(shown(a).map(\.title), ["A", "B", Workspace.agentsTitle], "another window showing it doesn't hide it")
    XCTAssertEqual(shown(agents).map(\.title), ["A", "B", Workspace.agentsTitle])
  }

  /// A hub saved under its earlier title takes the one it has now.
  func testEnsureAgentsNormalizesItsLegacyTitle() {
    agents.title = "Agents"
    XCTAssertTrue(library.ensureAgents() === agents)
    XCTAssertEqual(agents.title, "Agent hub")
  }

  /// ⌘1…⌘9: Agent hub comes after the person's, so no number of the person's workspaces moves.
  func testNumbersOfThePersonsWorkspacesDontMove() {
    library.currentWorkspace = a
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("sidebar-"))!),
                                 effects: RecordingEffects())
    actions.goToWorkspace(number: 2)
    XCTAssertTrue(library.currentWorkspace === b)
    actions.goToWorkspace(number: 1)
    XCTAssertTrue(library.currentWorkspace === a)
    actions.goToWorkspace(number: 3)
    XCTAssertTrue(library.currentWorkspace === agents, "Agent hub takes the number after them")
  }

  /// ⌥⌘↓ on the person's last workspace doesn't pass Agent hub, and the hub itself doesn't move.
  func testMovingAWorkspaceDownStopsBeforeAgentHub() {
    library.currentWorkspace = b
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("sidebar-"))!),
                                 effects: RecordingEffects())
    actions.moveWorkspaceDown(b)
    XCTAssertEqual(library.workspaces.map(\.title), ["A", "B", Workspace.agentsTitle], "nothing after B but the hub")
    actions.moveWorkspaceUp(b)
    XCTAssertEqual(library.workspaces.map(\.title), ["B", "A", Workspace.agentsTitle])
    actions.moveWorkspace(agents, to: 0)
    XCTAssertEqual(library.workspaces.map(\.title), ["B", "A", Workspace.agentsTitle], "the hub keeps its place")
  }

  /// A drag of the last workspace starts at its own place: Agent hub isn't a place to drop beside.
  func testADragOfTheLastWorkspaceStartsAboveItsOwnPlace() {
    library.currentWorkspace = a
    let drawn = shown(a)
    let session = WorkspaceDragSession(draggingWorkspace: b, in: library, drawn: drawn)
    XCTAssertTrue(session.draggedPosition?.workspace === a)
    XCTAssertEqual(session.draggedPosition?.above, false)
    XCTAssertFalse(session.updateVertical(over: agents, fractionY: 0.2), "the hub takes no drop")
  }
}
