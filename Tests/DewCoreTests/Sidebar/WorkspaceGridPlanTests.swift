import XCTest
@testable import DewCore

/// The workspace row's adaptive grid (`WorkspaceGridPlan`): one line while everything fits, then balanced rows of
/// workspaces, three at most; the tiles as far from the panel's sides as from its top and bottom.
final class WorkspaceGridPlanTests: XCTestCase {
  private func ids(_ count: Int) -> [UUID] { (0..<count).map { _ in UUID() } }
  private func plan(_ count: Int, across: Int = 6) -> WorkspaceGridPlan { WorkspaceGridPlan(ids(count), across: across) }

  /// "rows x columns".
  private func shape(_ p: WorkspaceGridPlan) -> String { "\(p.isLine ? "line" : "grid") \(p.rows)x\(p.columns)" }

  func testEverythingThatFitsAcrossIsOneLine() {
    XCTAssertEqual(shape(plan(1)), "line 1x6")
    XCTAssertEqual(shape(plan(6)), "line 1x6")
    XCTAssertEqual(plan(1).height, 52, "one line: its 28 pt tiles 12 pt in from the top and the bottom")
  }

  func testTheRowsWidenBeforeAThirdRowComes() {
    XCTAssertEqual(shape(plan(7)), "grid 2x4")
    XCTAssertEqual(shape(plan(8)), "grid 2x4")
    XCTAssertEqual(shape(plan(9)), "grid 2x5")
    XCTAssertEqual(shape(plan(12)), "grid 2x6")
    XCTAssertEqual(shape(plan(13)), "grid 3x5")
    XCTAssertEqual(shape(plan(18)), "grid 3x6")
    let p = plan(7)
    XCTAssertEqual(p.cells.map { "\($0.column),\($0.row)" }, ["0,0", "1,0", "2,0", "3,0", "0,1", "1,1", "2,1"])
  }

  func testNothingOverlapsOrLeavesThePanel() {
    for across in 3...8 {
      for count in 0...30 {
        let p = plan(count, across: across)
        let label = "\(count) workspaces, \(across) across"
        XCTAssertEqual(p.order.count, count, "a tile is missing: \(label)")
        XCTAssertLessThanOrEqual(p.columns, across, label)
        XCTAssertLessThanOrEqual(p.rows, WorkspaceGridPlan.maximumRows, label)
        XCTAssertTrue(p.cells.allSatisfy { $0.column < p.columns && $0.row < p.allRows }, "a tile outside the grid: \(label)")
        XCTAssertEqual(Set(p.cells.map { "\($0.column),\($0.row)" }).count, p.cells.count, "two workspaces in a slot: \(label)")
        for width: CGFloat in [180, 250, 288, 400] {
          let slots = p.cells.map { p.slot($0, width: width) }
          XCTAssertTrue(slots.allSatisfy { $0.minX >= 0 && $0.maxX <= width + 0.001 }, "a slot past the side: \(label), \(width) pt")
          for (i, a) in slots.enumerated() {
            for b in slots.dropFirst(i + 1) { XCTAssertFalse(a.insetBy(dx: 0.01, dy: 0.01).intersects(b), "slots overlap: \(label)") }
          }
        }
      }
    }
  }

  func testPastThreeRowsTheWorkspacesScroll() {
    let p = plan(20)
    XCTAssertEqual(shape(p), "grid 3x6")
    XCTAssertTrue(p.scrolls)
    XCTAssertEqual(p.allRows, 4)
    // 12 pt edge, three 28 pt rows 18 pt apart, the gap and 10 pt of the fourth.
    let inView: CGFloat = 12 + 84 + 36 + 18 + 10
    XCTAssertEqual(p.height, inView)
    let all: CGFloat = 24 + 112 + 54
    XCTAssertEqual(p.contentHeight, all, "four rows, 12 pt above and below")
    XCTAssertFalse(plan(18).scrolls)
  }

  /// The sides and the top and bottom match, with more room between the icons.
  func testTheTilesAreAsFarFromTheSidesAsFromTheTopAndBottom() {
    let width: CGFloat = 250
    let p = plan(12, across: WorkspaceGridPlan.across(width: width))
    XCTAssertEqual(shape(p), "grid 3x4")
    let cells = p.cells.map { cell -> CGRect in
      let slot = p.slot(cell, width: width)
      return CGRect(x: slot.midX - 14, y: slot.midY - 14, width: 28, height: 28)
    }
    XCTAssertEqual(cells.map(\.minX).min()!, 12, accuracy: 0.001, "left")
    XCTAssertEqual(width - cells.map(\.maxX).max()!, 12, accuracy: 0.001, "right")
    XCTAssertEqual(cells.map(\.minY).min()!, 12, accuracy: 0.001, "top")
    XCTAssertEqual(p.height - cells.map(\.maxY).max()!, 12, accuracy: 0.001, "bottom")
    XCTAssertEqual(cells[4].minY - cells[0].maxY, 18, accuracy: 0.001, "rows 18 pt apart")
    XCTAssertGreaterThanOrEqual(cells[1].minX - cells[0].maxX, 18, "columns at least as far apart")
  }

  /// The list look: a line each, the chips 6 pt in from every side, six lines in view and then half of the next.
  func testTheListIsALineEachAndScrollsPastSix() {
    let width: CGFloat = 250
    let few = WorkspaceGridPlan(ids(3), across: 5, list: true)
    XCTAssertEqual(few.cells.map(\.row), [0, 1, 2])
    XCTAssertFalse(few.isLine)
    XCTAssertFalse(few.scrolls)
    let chips = few.cells.map { cell -> CGRect in
      let slot = few.slot(cell, width: width)
      return CGRect(x: slot.minX, y: slot.midY - 15, width: slot.width, height: 30)
    }
    XCTAssertEqual(chips[0].minX, 6, accuracy: 0.001, "left")
    XCTAssertEqual(width - chips[0].maxX, 6, accuracy: 0.001, "right")
    XCTAssertEqual(chips[0].minY, 6, accuracy: 0.001, "top")
    XCTAssertEqual(few.height - chips[2].maxY, 6, accuracy: 0.001, "bottom")
    XCTAssertEqual(chips[1].minY - chips[0].maxY, 9, accuracy: 0.001, "lines 9 pt apart, 39 from top to top")
    let many = WorkspaceGridPlan(ids(9), across: 5, list: true)
    XCTAssertTrue(many.scrolls)
    XCTAssertEqual(many.rows, 6)
    XCTAssertEqual(many.height, 1.5 + 6 * 39 + 19.5)
    XCTAssertEqual(many.contentHeight, 3 + 9 * 39)
  }

  func testAcross() {
    XCTAssertEqual(WorkspaceGridPlan.across(width: 250), 5)
    XCTAssertEqual(WorkspaceGridPlan.across(width: 288), 6)
    XCTAssertEqual(WorkspaceGridPlan.across(width: 100), 3)
    for (width, columns) in [(86.0, 1), (98.0, 2), (144.0, 3)] {
      let p = plan(10, across: WorkspaceGridPlan.across(width: width, minimum: 1))
      XCTAssertEqual(p.columns, columns, "\(width) pt")
      XCTAssertEqual(p.rows, WorkspaceGridPlan.maximumRows)
      XCTAssertTrue(p.scrolls)
    }
  }
}
