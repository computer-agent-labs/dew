@testable import DewCore
import XCTest

/// A list that makes only the rows on or near its visible part (an outside agent's thread in the Agents hub): which rows
/// those are, and where it scrolls once made rows took their own heights, so the place the person reads doesn't move.
final class LazyStackTests: XCTestCase {
  /// Rows of these heights stacked from 0, `gap` apart.
  private func stack(_ heights: [CGFloat], gap: CGFloat = 10) -> [ClosedRange<CGFloat>] {
    var y: CGFloat = 0
    return heights.enumerated().map { index, h in
      if index > 0 { y += gap }
      defer { y += h }
      return y...(y + h)
    }
  }

  func testOnlyRowsOnOrNearTheVisiblePartAreMade() {
    // 100 rows of 40 pt, 10 apart: row i spans 50i…50i+40.
    let rows = stack(Array(repeating: 40, count: 100))
    let cases: [(what: String, visible: ClosedRange<CGFloat>, margin: CGFloat, near: Range<Int>)] = [
      ("its top, no margin", 0...300, 0, 0..<7),
      ("its middle, a screen's margin each side", 2000...2300, 300, 34..<53),
      ("its end", 4650...4990, 300, 87..<100),
      ("a gap between rows is no row", 41...49, 0, 1..<1),
      ("past its end", 6000...6300, 100, 100..<100),
    ]
    for c in cases {
      XCTAssertEqual(LazyStack.near(rows, visible: c.visible, margin: c.margin), c.near, c.what)
    }
    XCTAssertEqual(LazyStack.near([], visible: 0...300, margin: 300), 0..<0, "an empty list")
    // A long list: the near rows only, not every row.
    let long = stack(Array(repeating: 40, count: 2000))
    XCTAssertEqual(LazyStack.near(long, visible: 50_000...50_300, margin: 300), 994..<1013)
  }

  func testUniformStripNearRangeMatchesVisibleAndOverscanBounds() {
    // Matches `LazyStack.near` on uniform 40 pt rows, 10 pt apart.
    let rows = stack(Array(repeating: 40, count: 100))
    let cases: [(what: String, visible: ClosedRange<CGFloat>, margin: CGFloat, near: Range<Int>)] = [
      ("its top, no margin", 0...300, 0, 0..<7),
      ("its middle, a screen's margin each side", 2000...2300, 300, 34..<53),
      ("its end", 4650...4990, 300, 87..<100),
      ("a gap between rows is no row", 41...49, 0, 1..<1),
      ("past its end", 6000...6300, 100, 100..<100),
    ]
    for c in cases {
      let uniform = LazyStack.uniformNear(count: 100, extent: 40, spacing: 10, visible: c.visible, margin: c.margin)
      XCTAssertEqual(uniform, c.near, c.what)
      XCTAssertEqual(uniform, LazyStack.near(rows, visible: c.visible, margin: c.margin), "\(c.what) matches LazyStack.near")
    }

    // Horizontal card strip: 45 pt inset, 300 pt cards, 20 pt gap, 840 pt viewport.
    let stripCases: [(what: String, count: Int, visible: ClosedRange<CGFloat>, margin: CGFloat, near: Range<Int>)] = [
      ("empty strip", 0, 0...840, 320, 0..<0),
      ("initial viewport, visible only", 50, 0...840, 0, 0..<3),
      ("initial viewport, one-card overscan", 50, 0...840, 320, 0..<4),
      ("scrolled to middle, visible only", 50, 3200...4040, 0, 9..<13),
      ("scrolled to middle, one-card overscan", 50, 3200...4040, 320, 8..<14),
      ("scrolled to end, one-card overscan", 50, 15_230...16_070, 320, 46..<50),
      ("elastic rubber-band left still keeps first card", 10, -200...640, 320, 0..<3),
      ("elastic rubber-band past right end still keeps last card with overscan", 3, 1000...1840, 320, 2..<3),
      ("viewport entirely before leading inset", 10, 0...44, 0, 0..<0),
      ("viewport in gap between card 0 and card 1", 10, 346...364, 0, 1..<1),
      ("single card in view", 1, 0...840, 0, 0..<1),
      ("single card past end", 1, 346...840, 0, 1..<1),
    ]
    for c in stripCases {
      let uniform = LazyStack.uniformNear(count: c.count, leading: 45, extent: 300, spacing: 20,
                                          visible: c.visible, margin: c.margin)
      XCTAssertEqual(uniform, c.near, c.what)
      let shifted = (0..<c.count).map { index -> ClosedRange<CGFloat> in
        let start = 45 + CGFloat(index) * 320
        return start...(start + 300)
      }
      XCTAssertEqual(uniform, LazyStack.near(shifted, visible: c.visible, margin: c.margin), "\(c.what) matches LazyStack.near")
    }
    XCTAssertEqual(LazyStack.uniformNear(count: 10, leading: 45, extent: 0, spacing: 20, visible: 0...840, margin: 0),
                   0..<0, "zero extent")
    XCTAssertEqual(LazyStack.uniformNear(count: 10, leading: 45, extent: 300, spacing: -300, visible: 0...840, margin: 0),
                   0..<0, "non-positive stride")
  }

  func testRowsMadeAboveWhatThePersonReadsDontMoveIt() {
    // Rows estimated 40 pt; the person reads from 1000 (row 20's top, 1000…1040).
    let before = stack(Array(repeating: 40, count: 60))
    let keep = LazyStack.keep(before, scrolledTo: 1000, end: 2500)
    XCTAssertEqual(keep, .row(20, offset: 0))
    // Rows 14–19, just above it, made: each 100 pt, not 40. Row 20 is 360 pt lower, and so is the scroll.
    var heights = Array(repeating: CGFloat(40), count: 60)
    for i in 14...19 { heights[i] = 100 }
    let after = stack(heights)
    XCTAssertEqual(LazyStack.scroll(keeping: keep, after, end: 2860), 1360)
    // Rows made under it change nothing above it.
    var below = Array(repeating: CGFloat(40), count: 60)
    for i in 21...30 { below[i] = 120 }
    XCTAssertEqual(LazyStack.scroll(keeping: keep, stack(below), end: 3300), 1000)
    // Read from partway down a row: that row's top stays as far above the visible part's top.
    let partway = LazyStack.keep(before, scrolledTo: 1015, end: 2500)
    XCTAssertEqual(partway, .row(20, offset: -15))
    XCTAssertEqual(LazyStack.scroll(keeping: partway, after, end: 2860), 1375)
    // The visible part (1000…1300) starts in rows 20 and 21 not made yet: the row kept is 22, the first already shown,
    // so 20 and 21 taking 100 pt each move what's above it, not it.
    let shown = LazyStack.keep(before, scrolledTo: 1000, end: 2500, height: 300) { $0 >= 22 }
    XCTAssertEqual(shown, .row(22, offset: 100))
    var made = Array(repeating: CGFloat(40), count: 60)
    made[20] = 100
    made[21] = 100
    XCTAssertEqual(LazyStack.scroll(keeping: shown, stack(made), end: 2620), 1120)
    // None of it shown yet (a jump): its first row.
    XCTAssertEqual(LazyStack.keep(before, scrolledTo: 1000, end: 2500, height: 300) { _ in false }, .row(20, offset: 0))
  }

  func testTheListsEndStaysShownAsItsRowsAreMade() {
    let rows = stack(Array(repeating: 40, count: 60))
    // At its end (the scroll that shows it, give or take a point, or past it): kept as far from the end as it moves.
    XCTAssertEqual(LazyStack.keep(rows, scrolledTo: 2499.5, end: 2500), .end(past: -0.5))
    XCTAssertEqual(LazyStack.scroll(keeping: .end(past: 0), rows, end: 2840), 2840)
    XCTAssertEqual(LazyStack.keep(rows, scrolledTo: 2520, end: 2500), .end(past: 20), "scrolled to its very bottom")
    XCTAssertEqual(LazyStack.scroll(keeping: .end(past: 20), rows, end: 2840), 2860)
    // Short of it: the row read stays, never scrolled past the new end, nor above the top.
    XCTAssertEqual(LazyStack.keep(rows, scrolledTo: 2400, end: 2500), .row(48, offset: 0))
    XCTAssertEqual(LazyStack.scroll(keeping: .row(48, offset: 0), rows, end: 2300), 2300)
    XCTAssertEqual(LazyStack.scroll(keeping: .row(0, offset: 30), rows, end: 2500), 0)
    // A list shorter than its view: its end is 0.
    XCTAssertEqual(LazyStack.scroll(keeping: .end(past: 0), rows, end: -50), 0)
    XCTAssertEqual(LazyStack.keep([], scrolledTo: 0, end: 100), .none)
    XCTAssertNil(LazyStack.scroll(keeping: .none, rows, end: 100))
    XCTAssertNil(LazyStack.scroll(keeping: .row(70, offset: 0), rows, end: 100), "a row no longer there")
  }

  func testWordsAreEstimatedByTheirLinesAndParagraphs() {
    // 10 pt a character across 100 pt: 10 a line.
    XCTAssertEqual(LazyStack.estimatedTextHeight("", width: 100, charWidth: 10, lineHeight: 20), 20, "one line at least")
    XCTAssertEqual(LazyStack.estimatedTextHeight(String(repeating: "a", count: 25), width: 100, charWidth: 10, lineHeight: 20), 60)
    XCTAssertEqual(LazyStack.estimatedTextHeight("one\ntwo\n\nthree", width: 100, charWidth: 10, lineHeight: 20, paragraphGap: 10), 80)
    XCTAssertEqual(LazyStack.estimatedTextHeight(String(repeating: "a", count: 95), width: 100, charWidth: 10, lineHeight: 15, maxLines: 2), 30)
  }
}
