import XCTest
@testable import DewCore

/// The `nextFocus` truth table (`AppFocusState.FocusTarget`).
@MainActor
final class FocusWindowTests: XCTestCase {
  func testNextFocusTable() {
    typealias T = AppFocusState.FocusTarget
    let rows: [(String, T, Bool, Bool, T)] = [
      ("primary, both included", .primary, true, true, .secondary),
      ("primary, no secondary", .primary, true, false, .primary),
      ("secondary, primary included", .secondary, true, false, .primary),
      ("secondary, neither included", .secondary, false, false, .secondary),
      ("app, primary included", .app, true, false, .primary),
      ("app, neither included", .app, false, false, .secondary),
    ]
    for (label, from, includePrimary, includeSecondary, expected) in rows {
      XCTAssertEqual(from.nextFocus(includePrimary: includePrimary, includeSecondary: includeSecondary), expected, label)
    }
  }
}
