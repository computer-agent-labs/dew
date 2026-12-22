import XCTest
@testable import DewCore

/// The one list the sidebar's swipes, ⌘↑ / ⌘↓ and its bottom bar step through (`WorkspaceRing`), and what of it fits in the
/// bar (`WorkspaceBarPlan`).
@MainActor
final class WorkspaceRingTests: XCTestCase {
  private var library: BrowserLibrary!

  override func setUp() async throws { library = Fixture.library() }

  private func make(_ titles: String) -> [Workspace] { titles.map { Fixture.workspace(String($0), in: library) } }

  /// The bar as text, left to right, the current workspace in brackets.
  private func bar(_ current: Workspace) -> String {
    library.currentWorkspace = current
    return WorkspaceRing.around(current, in: library).sorted { $0.key < $1.key }
      .map { $0.key == 0 ? "[\($0.value.title ?? "")]" : $0.value.title ?? "" }.joined()
  }

  func testTheCurrentWorkspaceIsInTheMiddleAndNoneShowsTwice() {
    for (titles, bars) in [("A", ["[A]"]), ("AB", ["[A]B", "A[B]"]), ("ABC", ["C[A]B", "A[B]C", "B[C]A"]),
                           ("ABCD", ["D[A]BC", "A[B]CD", "B[C]DA", "C[D]AB"]), ("ABCDEFG", ["FG[A]BC", "BC[D]EF", "EF[G]AB"])] {
      library = Fixture.library()
      let made = make(titles)
      for expected in bars {
        let current = made.first { expected.contains("[\($0.title ?? "")]") }!
        XCTAssertEqual(bar(current), expected, titles)
      }
    }
  }

  /// Agent hub is no stop on the way. In it, a step goes back to the workspace used last or on to the one after.
  func testAgentHubJoinsOnlyWhileItsInFront() {
    let made = make("ABC")
    let hub = Fixture.workspace("H", in: library, id: Workspace.agentsWorkspaceId)
    XCTAssertEqual(bar(made[2]), "B[C]A")
    made[0].liveState.lastAccessed = Date(timeIntervalSinceNow: -60)
    made[1].liveState.lastAccessed = Date(timeIntervalSinceNow: -5)
    XCTAssertEqual(bar(hub), "B[H]CA")
  }

  /// Each window's bar leaves out what the others show, whichever is active.
  func testAnotherWindowsWorkspaceIsLeftOut() {
    let made = make("ABCD")
    library.currentWorkspace = made[0]
    library.otherWindowsWorkspaces = [made[1]]
    XCTAssertEqual(WorkspaceRing.workspaces(in: library, showing: made[0]).map(\.title), ["A", "C", "D"])
    XCTAssertEqual(WorkspaceRing.workspaces(in: library, showing: made[1]).map(\.title), ["B", "C", "D"], "the window behind")
  }

  func testTheBarNarrowsOneWorkspaceAtATimeThenFoldsThePersonsButtons() {
    func plan(_ width: CGFloat, own: Int = 0, offsets: [Int] = [-2, -1, 0, 1, 2]) -> WorkspaceBarPlan {
      WorkspaceBarPlan(offsets: offsets, own: own, width: width, corner: 35)
    }
    // The bar is 16 pt narrower than the sidebar: 299 at the default width, 164 at the narrowest.
    XCTAssertEqual([334, 299, 287].map { plan($0).workspaces }, Array(repeating: [-2, -1, 0, 1, 2], count: 3))
    XCTAssertEqual([286, 245, 244, 236, 203, 202, 164, 160, 40].map { plan($0).workspaces },
                   [[-1, 0, 1, 2], [-1, 0, 1, 2], [-1, 0, 1], [-1, 0, 1], [-1, 0, 1], [0, 1], [0, 1], [0], [0]])
    XCTAssertFalse(plan(40).folds)
    // With two of the person's own buttons: the workspaces go first, down to the current one; the buttons stay until the
    // icons would touch, then fold.
    let own = [299, 236, 164, 154, 94].map { plan($0, own: 2) }
    XCTAssertEqual(own.map(\.workspaces), [[-1, 0, 1], [0], [0], [0], [0]])
    XCTAssertEqual(own.map(\.own), [2, 2, 2, 0, 0])
    XCTAssertEqual(own.map(\.folds), [false, false, false, true, true])
    // Three of them with two spaces between: at the default width the spaces go for a second workspace, not for the current
    // one alone, where they stay until the buttons would fold.
    func spacesFit(_ width: CGFloat, _ offsets: [Int]) -> Bool {
      WorkspaceBarPlan.spacesFit(offsets: offsets, own: 5, width: width, corner: 35)
    }
    XCTAssertEqual([299, 245, 244].map { spacesFit($0, [0]) }, [true, true, false])
    XCTAssertEqual([371, 370, 299].map { spacesFit($0, [0, 1]) }, [true, false, false])
  }
}
