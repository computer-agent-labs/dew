import SwiftUI
import XCTest
@testable import DewCore

/// Dew's list (`DewMenuList`): the rows it draws from its items, and how ↑ ↓ and Return go through them.
@MainActor
final class DewMenuListRowsTests: XCTestCase {
  private func names(_ rows: [DewMenuListRows.Row]) -> [String] {
    rows.map { row in
      switch row {
      case .action(let item, let enabled): enabled ? item.title : "(\(item.title))"
      case .header(let title): "# \(title)"
      case .divider: "--"
      }
    }
  }

  private static let nothing: @MainActor () -> Void = {}

  func testSectionsAndSubmenusAreDrawnUnderTheirTitlesAndAnOffSubmenuTurnsItsItemsOff() {
    let rows = DewMenuListRows.rows([
      .button("Allow once", action: Self.nothing),
      .divider,
      .section("Recent", [.button("One", action: Self.nothing), .button("Two", enabled: false, action: Self.nothing)]),
      .section("", [.button("Untitled", action: Self.nothing)]),
      .menu("More", enabled: false, [.button("Hidden", action: Self.nothing)]),
      .menu("Open in", [.button("Split", action: Self.nothing)]),
    ])
    XCTAssertEqual(names(rows), ["Allow once", "--", "# Recent", "One", "(Two)", "Untitled", "# More", "(Hidden)",
                                 "# Open in", "Split"])
  }

  func testArrowsSkipDisabledRowsHeadersAndDividersAndStopAtTheEnds() {
    let rows = DewMenuListRows.rows([
      .section("Group", [.button("A", action: Self.nothing)]),
      .divider,
      .button("Off", enabled: false, action: Self.nothing),
      .button("B", action: Self.nothing),
    ])
    // Rows: # Group, A (1), --, (Off), B (4).
    let cases: [(selected: Int?, step: Int, expected: Int?, label: String)] = [
      (nil, 1, 1, "↓ from none: the first that runs"),
      (nil, -1, 4, "↑ from none: the last that runs"),
      (1, 1, 4, "↓ skips the divider and the off row"),
      (4, -1, 1, "↑ skips them back"),
      (4, 1, 4, "↓ stays at the end"),
      (1, -1, 1, "↑ stays at the top: the header isn't a row to pick"),
      (3, 1, 1, "from a row that doesn't run (the pointer left it): as from none"),
    ]
    for c in cases {
      XCTAssertEqual(DewMenuListRows.move(c.selected, by: c.step, in: rows), c.expected, c.label)
    }
    XCTAssertNil(DewMenuListRows.move(nil, by: 1, in: DewMenuListRows.rows([.divider])), "nothing to pick")
  }

  func testReturnRunsOnlyAPickedRowThatRuns() {
    let rows = DewMenuListRows.rows([
      .button("A", action: Self.nothing), .button("Off", enabled: false, action: Self.nothing), .divider,
    ])
    XCTAssertNil(DewMenuListRows.pick(nil, in: rows), "Return with nothing picked does nothing")
    XCTAssertEqual(DewMenuListRows.pick(0, in: rows), 0)
    XCTAssertNil(DewMenuListRows.pick(1, in: rows), "an off row")
    XCTAssertNil(DewMenuListRows.pick(2, in: rows), "a divider")
    XCTAssertNil(DewMenuListRows.pick(9, in: rows), "no such row")
  }

  /// The list's size: a long title doesn't widen it past its cap, and many rows don't make it taller than its cap.
  func testTheListIsCappedInWidthAndHeight() {
    func size(_ items: [DewMenuItem]) -> CGSize {
      NSHostingView(rootView: DewMenuList(items: items, id: "list", label: "List") {}).fittingSize
    }
    let one = size([.button("Allow once", action: Self.nothing)])
    XCTAssertEqual(one.width, DewMenuList.minWidth, accuracy: 0.5, "a short list is its least width")
    XCTAssertEqual(one.height, DewMenuList.rowHeight + 12, accuracy: 0.5, "one row and its inset")
    let long = size([.button(String(repeating: "A very long title ", count: 10), action: Self.nothing)])
    XCTAssertEqual(long.width, DewMenuList.maxWidth, accuracy: 0.5, "a long title is cut short")
    XCTAssertEqual(long.height, one.height, accuracy: 0.5, "on one line")
    let many = size((0..<40).map { DewMenuItem.button("Row \($0)", action: Self.nothing) })
    XCTAssertEqual(many.height, DewMenuList.maxHeight, accuracy: 0.5, "the rest scroll")
  }
}
