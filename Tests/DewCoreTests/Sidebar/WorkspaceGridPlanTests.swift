import XCTest
@testable import DewCore

/// The workspace row's adaptive grid (`WorkspaceGridPlan`): one line while everything fits, then a column of anchored
/// tiles beside balanced rows of workspaces; the block is never bent and never a line on a lower row.
final class WorkspaceGridPlanTests: XCTestCase {
  private let agent = UUID(), shared = UUID()
  private func ids(_ count: Int) -> [UUID] { (0..<count).map { _ in UUID() } }

  private func plan(_ count: Int, agent: Bool = false, shared: Bool = true, across: Int = 6) -> WorkspaceGridPlan {
    WorkspaceGridPlan(regular: ids(count), special: (agent ? [self.agent] : []) + (shared ? [self.shared] : []), create: true, across: across)
  }

  /// "rows x columns", then where the block's tiles are.
  private func shape(_ p: WorkspaceGridPlan) -> String {
    let block = p.block.map { "\($0.column),\($0.row)" }.joined(separator: " ")
    return "\(p.isLine ? "line" : "grid") \(p.rows)x\(p.columns) [\(block)]"
  }

  func testEverythingThatFitsAcrossIsOneLineWithTheBlockAtItsEnd() {
    XCTAssertEqual(shape(plan(4)), "line 1x6 [4,0 5,0]")
    XCTAssertEqual(shape(plan(3, agent: true)), "line 1x6 [3,0 4,0 5,0]")
    XCTAssertEqual(shape(plan(5, shared: false)), "line 1x6 [5,0]")
    XCTAssertEqual(plan(1).height, 36, "one line is a page row's pill")
  }

  func testFiveWorkspacesAndSharedBalanceOverTwoRows() {
    // An example: not a second line with only Shared and "+", two workspaces move down.
    let p = plan(5)
    XCTAssertEqual(shape(p), "grid 2x4 [3,0 3,1]")
    XCTAssertEqual(p.flow.map { "\($0.column),\($0.row)" }, ["0,0", "1,0", "2,0", "0,1", "1,1"])
    XCTAssertEqual(p.block.map(\.item), [.workspace(shared), .create], "Shared with me above \"+\"")
  }

  func testTheRowsWidenBeforeAThirdRowComes() {
    XCTAssertEqual(shape(plan(6)), "grid 2x4 [3,0 3,1]")
    XCTAssertEqual(shape(plan(7)), "grid 2x5 [4,0 4,1]")
    XCTAssertEqual(shape(plan(10)), "grid 2x6 [5,0 5,1]")
    XCTAssertEqual(shape(plan(11)), "grid 3x5 [4,0 4,1]")
    XCTAssertEqual(shape(plan(15)), "grid 3x6 [5,0 5,1]")
  }

  func testTheAgentWaitsAsTheLastWorkspaceUntilThreeRowsStandItInTheBlock() {
    // Two rows can't stand three tiles in a column, and the block is never a line on the second row or bent 2 + 1.
    for count in 4...9 {
      let p = plan(count, agent: true)
      XCTAssertEqual(p.rows, 2, "\(count)")
      XCTAssertEqual(p.block.map(\.item), [.workspace(shared), .create], "\(count)")
      XCTAssertEqual(p.flow.last?.item, .workspace(agent), "\(count): the agent is the last workspace")
    }
    XCTAssertEqual(shape(plan(5, agent: true)), "grid 2x4 [3,0 3,1]")
    let three = plan(10, agent: true)
    XCTAssertEqual(shape(three), "grid 3x5 [4,0 4,1 4,2]")
    XCTAssertEqual(three.block.map(\.item), [.workspace(agent), .workspace(shared), .create])
    XCTAssertFalse(three.flow.contains { $0.item == .workspace(agent) })
    // With "+" alone beside it the two always stand as a column.
    XCTAssertEqual(plan(6, agent: true, shared: false).block.map(\.item), [.workspace(agent), .create])
  }

  func testTheBlockIsAlwaysOneStraightLineAndNothingOverlaps() {
    for across in 3...8 {
      for count in 0...24 {
        for (agent, shared) in [(false, false), (false, true), (true, false), (true, true)] {
          let p = plan(count, agent: agent, shared: shared, across: across)
          let label = "\(count) workspaces, agent \(agent), shared \(shared), \(across) across"
          XCTAssertTrue(Set(p.block.map(\.column)).count <= 1 || Set(p.block.map(\.row)).count <= 1, "bent: \(label)")
          if !p.isLine { XCTAssertEqual(Set(p.block.map(\.column)).count, 1, "a line on a lower row: \(label)") }
          XCTAssertEqual(p.order.count, count + (agent ? 1 : 0) + (shared ? 1 : 0) + 1, "a tile is missing: \(label)")
          XCTAssertEqual(Set(p.order).count, p.order.count, "a tile twice: \(label)")
          XCTAssertLessThanOrEqual(p.columns, across, label)
          XCTAssertLessThanOrEqual(p.rows, WorkspaceGridPlan.maximumRows, label)
          XCTAssertTrue(p.block.allSatisfy { $0.row < p.rows && $0.column < p.columns }, "the block leaves the panel: \(label)")
          XCTAssertTrue(p.flow.allSatisfy { $0.column < (p.isLine ? p.columns - p.block.count : p.flowColumns) }, "a workspace under the block: \(label)")
          XCTAssertEqual(Set(p.flow.map { "\($0.column),\($0.row)" }).count, p.flow.count, "two workspaces in a slot: \(label)")
        }
      }
    }
  }

  func testPastThreeRowsTheWorkspacesScrollAndTheBlockStays() {
    let p = plan(20, agent: true)
    XCTAssertEqual(shape(p), "grid 3x6 [5,0 5,1 5,2]")
    XCTAssertTrue(p.scrolls)
    XCTAssertEqual(p.flowRows, 4)
    XCTAssertEqual(p.height, 2 * 40 + 36 + 18, "three rows and a peek of the fourth")
    XCTAssertFalse(plan(15, agent: true).scrolls)
  }

  func testSlotsSpreadOverThePanelsWidth() {
    let p = plan(5)
    XCTAssertEqual(p.pitch(width: 288), 72, "four across a 288 pt panel")
    XCTAssertEqual(p.flowSlot(p.flow[4], width: 288), CGRect(x: 72, y: 40, width: 72, height: 36))
    XCTAssertEqual(p.blockFrame(width: 288), CGRect(x: 216, y: 0, width: 72, height: 76))
    XCTAssertEqual(p.blockSlot(p.block[1], width: 288), CGRect(x: 0, y: 40, width: 72, height: 36))
    let line = plan(2)
    XCTAssertEqual(line.blockFrame(width: 288), CGRect(x: 192, y: 0, width: 96, height: 36))
    XCTAssertEqual(line.flowWidth(width: 288), 192)
    XCTAssertEqual(WorkspaceGridPlan.across(width: 288), 6)
    XCTAssertEqual(WorkspaceGridPlan.across(width: 100), 3)
  }
}
