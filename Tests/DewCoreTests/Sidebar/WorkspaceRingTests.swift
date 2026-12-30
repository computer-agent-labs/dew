import XCTest
@testable import DewCore

/// The one list the sidebar's swipes, ⌘↑ / ⌘↓ and its bottom bar step through (`WorkspaceRing`), and what of it fits in the
/// bar (`WorkspaceBarPlan`).
@MainActor
final class WorkspaceRingTests: XCTestCase {
  private var library: BrowserLibrary!

  override func setUp() async throws { library = Fixture.library() }

  private func make(_ titles: String) -> [Workspace] { titles.map { Fixture.workspace(String($0), in: library) } }

  /// The steps from the current workspace as text, one before it on its left, the current one in brackets.
  private func steps(_ current: Workspace) -> String {
    library.currentWorkspace = current
    return WorkspaceRing.around(current, in: library).sorted { $0.key < $1.key }
      .map { $0.key == 0 ? "[\($0.value.title ?? "")]" : $0.value.title ?? "" }.joined()
  }

  /// The bar as text, left to right, `width` wide with `own` of the person's buttons, the current workspace in brackets.
  private func bar(_ current: Workspace, _ width: CGFloat, own: Int = 0) -> String {
    library.currentWorkspace = current
    let bar = WorkspaceRing.bar(current, in: library)
    return WorkspaceBarPlan(offsets: bar.map(\.offset), own: own, width: width, corner: 35).workspaces.map { offset in
      let title = bar.first { $0.offset == offset }?.workspace.title ?? ""
      return offset == 0 ? "[\(title)]" : title
    }.joined()
  }

  /// While they all fit a switch moves no icon. With one that doesn't (too many, too narrow, or the person's own buttons in
  /// the way) the current one is among its neighbors, the last before the first.
  func testTheBarKeepsThePersonsOrderWhileEveryWorkspaceFits() {
    for (titles, width, own, bars) in [("AB", 299, 0, ["[A]B", "A[B]"]), ("ABC", 299, 0, ["[A]BC", "A[B]C", "AB[C]"]),
                                       ("ABCD", 299, 0, ["[A]BCD", "A[B]CD", "AB[C]D", "ABC[D]"]),
                                       ("ABCDE", 287, 0, ["[A]BCDE", "A[B]CDE", "AB[C]DE", "ABC[D]E", "ABCD[E]"]),
                                       ("ABCDE", 286, 0, ["E[A]BC", "A[B]CD", "B[C]DE", "C[D]EA", "D[E]AB"]),
                                       ("ABC", 203, 0, ["[A]BC", "A[B]C", "AB[C]"]), ("ABC", 202, 0, ["[A]B", "[B]C", "[C]A"]),
                                       ("ABCD", 299, 1, ["[A]BCD", "ABC[D]"]), ("ABCD", 299, 2, ["D[A]B", "C[D]A"]),
                                       ("ABCDEF", 334, 0, ["EF[A]BC", "BC[D]EF", "DE[F]AB"])] as [(String, CGFloat, Int, [String])] {
      library = Fixture.library()
      let made = make(titles)
      for expected in bars {
        let current = made.first { expected.contains("[\($0.title ?? "")]") }!
        XCTAssertEqual(bar(current, width, own: own), expected, "\(titles) at \(width) with \(own)")
      }
    }
  }

  func testAStepGoesRoundAndNoWorkspaceIsTwoStepsAtOnce() {
    for (titles, bars) in [("A", ["[A]"]), ("AB", ["[A]B", "A[B]"]), ("ABC", ["C[A]B", "A[B]C", "B[C]A"]),
                           ("ABCD", ["D[A]BC", "A[B]CD", "B[C]DA", "C[D]AB"]), ("ABCDEFG", ["FG[A]BC", "BC[D]EF", "EF[G]AB"])] {
      library = Fixture.library()
      let made = make(titles)
      for expected in bars {
        let current = made.first { expected.contains("[\($0.title ?? "")]") }!
        XCTAssertEqual(steps(current), expected, titles)
      }
    }
  }

  /// Agent hub is no stop on the way. In it, a step goes back to the workspace used last or on to the one after.
  func testAgentHubJoinsOnlyWhileItsInFront() {
    let made = make("ABC")
    let hub = Fixture.workspace("H", in: library, id: Workspace.agentsWorkspaceId)
    XCTAssertEqual(steps(made[2]), "B[C]A")
    made[0].liveState.lastAccessed = Date(timeIntervalSinceNow: -60)
    made[1].liveState.lastAccessed = Date(timeIntervalSinceNow: -5)
    XCTAssertEqual(steps(hub), "B[H]CA")
    XCTAssertEqual(bar(hub, 299), "AB[H]C")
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

  /// Corner to corner in even steps, but two workspaces alone: together in the middle, a step of four's apart, 42 pt under
  /// that, and even again where they'd be closer. A button beside them, or a workspace beside a button, spreads out.
  func testTwoWorkspacesAloneStandTogetherInTheMiddle() {
    func lefts(_ workspaces: Int, _ width: CGFloat, others: Int = 0) -> [Double] {
      WorkspaceBarPlan.lefts(workspaces: workspaces, others: others, width: width, corner: 35).map { (Double($0) * 10).rounded() / 10 }
    }
    for (name, got, expected) in [("one", lefts(1, 299), [132]), ("two", lefts(2, 299), [105.6, 158.4]),
                                  ("three", lefts(3, 299), [66, 132, 198]), ("four", lefts(4, 299), [52.8, 105.6, 158.4, 211.2]),
                                  ("two, wide", lefts(2, 535), [200, 300]), ("two, medium", lefts(2, 236), [79.5, 121.5]),
                                  ("two, narrowest", lefts(2, 164), [43.5, 85.5]), ("two, under", lefts(2, 125), [30, 60]),
                                  ("two and a button", lefts(2, 299, others: 1), [66, 132, 198]),
                                  ("one and a button", lefts(1, 299, others: 1), [88, 176]), ("none", lefts(0, 299), [])] {
      XCTAssertEqual(got, expected, name)
    }
  }
}
