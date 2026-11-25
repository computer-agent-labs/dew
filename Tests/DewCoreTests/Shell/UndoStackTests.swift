import XCTest
@testable import DewCore

/// `UndoStack`: LIFO, max 100, cleanup after the most recent 5,
/// stacked (batch) undo via `stackUndo`, removal.
@MainActor
final class UndoStackTests: XCTestCase {
  private func push(_ stack: UndoStack, _ title: String, stackUndo: Bool = false, log: ShellCallLog, properties: [String: String] = [:]) {
    stack.push(
      title: title,
      properties: properties,
      stackUndo: stackUndo,
      undo: { log.record("undo \(title)") },
      cleanup: { log.record("cleanup \(title)") }
    )
  }

  func testUndoOnEmptyStackReturnsNil() {
    let stack = UndoStack()
    XCTAssertFalse(stack.canUndo)
    XCTAssertNil(stack.undo())
  }

  func testUndoIsLIFOAndReturnsTitle() {
    let stack = UndoStack()
    let log = ShellCallLog()
    push(stack, "a", log: log)
    push(stack, "b", log: log)
    XCTAssertTrue(stack.canUndo)

    XCTAssertEqual(stack.undo(), "b")
    XCTAssertEqual(stack.undo(), "a")
    XCTAssertNil(stack.undo())
    XCTAssertEqual(log.entries, ["undo b", "undo a"])
  }

  /// Reopen closed page (⇧⌘T): the last matching action is undone where it is, with the steps stacked under it; what
  /// was pushed since stays, in its order.
  func testUndoLastMatchingLeavesLaterActions() {
    let stack = UndoStack()
    let log = ShellCallLog()
    push(stack, "Page moved", log: log)
    push(stack, "Marked as done", log: log)
    push(stack, "Marked as done", stackUndo: true, log: log)
    push(stack, "Workspace archived", log: log)
    let before = stack.changeCount
    XCTAssertEqual(stack.undoLast { $0.title == "Marked as done" }, "Marked as done")
    XCTAssertGreaterThan(stack.changeCount, before, "an undo out of order is a change too")
    XCTAssertEqual(log.entries, ["undo Marked as done", "undo Marked as done"], "the batch, and nothing else")
    XCTAssertEqual(stack.actions.map(\.title), ["Page moved", "Workspace archived"])
    XCTAssertNil(stack.undoLast { $0.title == "Marked as done" }, "none left")
    XCTAssertEqual(stack.undo(), "Workspace archived")
    XCTAssertEqual(stack.actions.map(\.title), ["Page moved"])
  }

  func testStackIsCappedAt100() {
    let stack = UndoStack()
    let log = ShellCallLog()
    for index in 0..<110 {
      push(stack, "\(index)", log: log)
    }

    XCTAssertEqual(stack.actions.count, 100)
    XCTAssertEqual(stack.actions.first?.title, "10")
    XCTAssertEqual(stack.actions.last?.title, "109")
    XCTAssertEqual(stack.changeCount, 110, "the count goes on when the oldest fall off (a batch on a full stack still stacks)")
    stack.undo()
    XCTAssertEqual(stack.changeCount, 111, "an undo is a change too, and never takes the count back")
    // A step taken off (a keyboard move that ended where it started) runs nothing and is a change too.
    let calls = log.count
    stack.removeLast()
    XCTAssertEqual(stack.actions.last?.title, "107")
    XCTAssertEqual(log.count, calls, "neither its undo nor its cleanup")
    XCTAssertEqual(stack.changeCount, 112)
    // A step of stacked actions (a selection's ⇧→) comes off whole.
    stack.push(title: "a", undo: {})
    stack.push(title: "b", stackUndo: true, undo: {})
    stack.removeLast()
    XCTAssertEqual(stack.actions.last?.title, "107")
  }

  /// Edit ▸ Undo names the step `undo()` takes back: its menu name, plain "Undo" without one, nothing when empty.
  func testMenuTitleNamesTheStepOnTop() {
    let stack = UndoStack()
    XCTAssertNil(stack.menuTitle)
    stack.push(title: "Page moved", undo: {})
    XCTAssertEqual(stack.menuTitle, "Undo")
    stack.push(title: "Marked as done", menuName: "Mark as Done", undo: {})
    XCTAssertEqual(stack.menuTitle, "Undo Mark as Done")
    stack.undo()
    XCTAssertEqual(stack.menuTitle, "Undo")
  }

  func testCleanupRunsWhenActionLeavesTheMostRecentFive() {
    let stack = UndoStack()
    let log = ShellCallLog()
    for index in 0..<5 {
      push(stack, "\(index)", log: log)
    }
    XCTAssertEqual(log.entries, [], "the 5 most recent actions keep their state")

    push(stack, "5", log: log)
    XCTAssertEqual(log.entries, ["cleanup 0"])

    push(stack, "6", log: log)
    XCTAssertEqual(log.entries, ["cleanup 0", "cleanup 1"])
  }

  func testEveryActionIsCleanedUpExactlyOnce() {
    let stack = UndoStack()
    let log = ShellCallLog()
    for index in 0..<60 {
      push(stack, "\(index)", log: log)
    }
    XCTAssertEqual(log.entries, (0..<55).map { "cleanup \($0)" })
  }

  func testCleanedUpActionIsStillUndoable() {
    let stack = UndoStack()
    let log = ShellCallLog()
    for index in 0..<6 {
      push(stack, "\(index)", log: log)
    }
    for _ in 0..<6 {
      stack.undo()
    }
    XCTAssertEqual(log.entries.last, "undo 0")
    XCTAssertEqual(log.entries.filter { $0.hasPrefix("cleanup") }, ["cleanup 0"])
  }

  func testUndoneActionsAreNotCleanedUp() {
    let stack = UndoStack()
    let log = ShellCallLog()
    for index in 0..<3 {
      push(stack, "\(index)", log: log)
    }
    stack.undo()
    for index in 3..<6 {
      push(stack, "\(index)", log: log)
    }
    // Live: 0 1 3 4 5 — nothing left the window.
    XCTAssertTrue(log.entries.filter { $0.hasPrefix("cleanup") }.isEmpty)
  }

  func testStackedUndoRestoresTheWholeBatch() {
    let stack = UndoStack()
    let log = ShellCallLog()
    push(stack, "earlier", log: log)
    push(stack, "tab 0", stackUndo: false, log: log)
    push(stack, "tab 1", stackUndo: true, log: log)
    push(stack, "tab 2", stackUndo: true, log: log)

    XCTAssertEqual(stack.undo(), "tab 2")

    XCTAssertEqual(log.entries, ["undo tab 2", "undo tab 1", "undo tab 0"])
    XCTAssertEqual(stack.actions.map(\.title), ["earlier"], "the chain stops at the first non-stacked action")
  }

  func testStackedActionAtBottomOfStackStopsCleanly() {
    let stack = UndoStack()
    let log = ShellCallLog()
    push(stack, "only", stackUndo: true, log: log)
    XCTAssertEqual(stack.undo(), "only")
    XCTAssertEqual(log.entries, ["undo only"])
    XCTAssertFalse(stack.canUndo)
  }

  func testRemoveAllWhereDropsWithoutRunningClosures() {
    let stack = UndoStack()
    let log = ShellCallLog()
    push(stack, "archive", log: log, properties: ["action": "Archive workspace", "workspaceId": "w1"])
    push(stack, "done", log: log, properties: ["action": "Mark tab as done", "tabId": "t1"])

    stack.removeAll { $0.properties["action"] == "Archive workspace" && $0.properties["workspaceId"] == "w1" }

    XCTAssertEqual(stack.actions.map(\.title), ["done"])
    XCTAssertTrue(log.entries.isEmpty)
  }
}
