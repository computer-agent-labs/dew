import XCTest
@testable import DewCore

/// Which workspaces a window's sidebar draws (`SidebarWorkspaces`): the visible ones, the same in every window, the
/// person's first, then Dew's own (Junk drawer, then Agent hub). No workspace stands for "+": Quick is one inbox, not a
/// throwaway workspace drawn as the "+" tile.
@MainActor
final class SidebarWorkspacesTests: XCTestCase {
  private var library: BrowserLibrary!
  /// The first window's workspace.
  private var a: Workspace!
  private var b: Workspace!
  private var quick: Workspace!

  override func setUp() async throws {
    library = Fixture.library()
    a = Fixture.workspace("A", in: library)
    Fixture.tab("https://a.example", in: a)
    b = Fixture.workspace("B", in: library)
    Fixture.tab("https://b.example", in: b)
    quick = library.ensureQuick()
  }

  private func shown(_ own: Workspace?) -> [Workspace] { SidebarWorkspaces.shown(in: library, window: own) }

  /// Quick is drawn empty or not, after the person's, between Show all workspaces and the "+" button.
  func testAnEmptyQuickIsDrawnInEveryWindow() {
    library.currentWorkspace = a
    XCTAssertEqual(shown(a).map(\.title), ["A", "B", Workspace.quickTitle])
    library.otherWindowsWorkspaces = [quick]
    XCTAssertEqual(shown(a).map(\.title), ["A", "B", Workspace.quickTitle], "another window showing it doesn't hide it")
    XCTAssertEqual(shown(quick).map(\.title), ["A", "B", Workspace.quickTitle])
  }

  /// Ensuring Dew's built-in workspaces migrates legacy persisted titles ("Quick", "Agents")
  /// to their current titles ("Junk drawer", "Agent hub").
  func testEnsureBuiltInWorkspacesNormalizesLegacyTitles() {
    let legacyAgents = Fixture.workspace("Agents", in: library, id: Workspace.agentsWorkspaceId)
    quick.title = "Quick"
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "sidebar-\(UUID())")!),
                                 effects: RecordingEffects())
    XCTAssertEqual(actions.ensureQuick().title, "Junk drawer")
    XCTAssertTrue(actions.ensureAgents() === legacyAgents)
    XCTAssertEqual(legacyAgents.title, "Agent hub")
  }

  /// ⌘1…⌘9: Dew's own come after the person's, so no number of the person's workspaces moves.
  func testNumbersOfThePersonsWorkspacesDontMove() {
    library.currentWorkspace = a
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "sidebar-\(UUID())")!),
                                 effects: RecordingEffects())
    actions.goToWorkspace(number: 2)
    XCTAssertTrue(library.currentWorkspace === b)
    actions.goToWorkspace(number: 1)
    XCTAssertTrue(library.currentWorkspace === a)
    actions.goToWorkspace(number: 3)
    XCTAssertTrue(library.currentWorkspace === quick, "Quick takes the number after them")
  }

  /// ⌥⌘↓ on the person's last workspace doesn't pass Quick, and Quick itself doesn't move.
  func testMovingAWorkspaceDownStopsBeforeQuick() {
    library.currentWorkspace = b
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "sidebar-\(UUID())")!),
                                 effects: RecordingEffects())
    actions.moveWorkspaceDown(b)
    XCTAssertEqual(library.workspaces.map(\.title), ["A", "B", Workspace.quickTitle], "nothing after B but Quick")
    actions.moveWorkspaceUp(b)
    XCTAssertEqual(library.workspaces.map(\.title), ["B", "A", Workspace.quickTitle])
    actions.moveWorkspace(quick, to: 0)
    XCTAssertEqual(library.workspaces.map(\.title), ["B", "A", Workspace.quickTitle], "Quick keeps its place")
  }

  /// A drag of the last workspace starts at its own place: Quick isn't a place to drop beside.
  func testADragOfTheLastWorkspaceStartsAboveItsOwnPlace() {
    library.currentWorkspace = a
    let drawn = shown(a)
    let session = WorkspaceDragSession(draggingWorkspace: b, in: library, drawn: drawn)
    XCTAssertTrue(session.draggedPosition?.workspace === a)
    XCTAssertEqual(session.draggedPosition?.above, false)
    XCTAssertFalse(session.updateVertical(over: quick, fractionY: 0.2), "Quick takes no drop")
  }
}
