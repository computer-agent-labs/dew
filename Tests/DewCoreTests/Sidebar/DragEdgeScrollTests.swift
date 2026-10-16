import CoreGraphics
import XCTest
@testable import DewCore

/// The page list scrolling under a dragged page held on its edge, and the list moving up when a page is picked up low
/// in it.
final class DragEdgeScrollTests: XCTestCase {
  /// Main's part from 200 to 800 pt in the window, the Side section's under it.
  private let main = DragEdgeScroll.Part(id: 0, top: 200, bottom: 800)
  private let side = DragEdgeScroll.Part(id: 1, top: 800, bottom: 1000)
  private var parts: [DragEdgeScroll.Part] { [main, side] }

  /// Feeds `ys` to a tracker one after the other; the last answer.
  private func run(_ ys: [CGFloat], parts: [DragEdgeScroll.Part]? = nil, tracker: inout DragEdgeScroll.Tracker)
    -> (part: Int, velocity: CGFloat)? {
    var last: (part: Int, velocity: CGFloat)?
    for y in ys { last = tracker.update(pointerY: y, parts: parts ?? self.parts) }
    return last
  }

  private func run(_ ys: [CGFloat], parts: [DragEdgeScroll.Part]? = nil) -> (part: Int, velocity: CGFloat)? {
    var tracker = DragEdgeScroll.Tracker()
    return run(ys, parts: parts, tracker: &tracker)
  }

  func testTheSpeedQuickensTowardTheEdge() {
    XCTAssertEqual(DragEdgeScroll.speed(depth: 0), DragEdgeScroll.minimumSpeed)
    XCTAssertEqual(DragEdgeScroll.speed(depth: DragEdgeScroll.zoneHeight), DragEdgeScroll.maximumSpeed)
    XCTAssertEqual(DragEdgeScroll.speed(depth: 100), DragEdgeScroll.maximumSpeed, "no faster past the edge")
    XCTAssertLessThan(DragEdgeScroll.speed(depth: 6), DragEdgeScroll.speed(depth: 12))
    XCTAssertLessThan(DragEdgeScroll.speed(depth: 12), DragEdgeScroll.speed(depth: 18))
  }

  func testComingFromTheRowsScrollsTowardThatEdge() {
    let down = run([500, 790])
    XCTAssertEqual(down?.part, 0)
    XCTAssertEqual(down?.velocity ?? 0, DragEdgeScroll.speed(depth: 790 - (800 - 24)), accuracy: 0.001, "down, by depth")
    let up = run([500, 205])
    XCTAssertEqual(up?.part, 0)
    XCTAssertEqual(up?.velocity ?? 0, -DragEdgeScroll.speed(depth: 224 - 205), accuracy: 0.001, "up the list")
  }

  func testTheRowsOutsideTheZonesDontScroll() {
    XCTAssertNil(run([500]))
    XCTAssertNil(run([500, 760]), "just above the bottom zone")
    XCTAssertNil(run([500, 790, 500]), "leaving the zone stops it")
    var tracker = DragEdgeScroll.Tracker()
    XCTAssertNotNil(run([500, 790], tracker: &tracker))
    XCTAssertNil(tracker.update(pointerY: 790, parts: nil), "off the list's column")
    XCTAssertFalse(tracker.isScrolling)
  }

  /// Held still, it keeps scrolling at the same speed (the list moves under the pointer, frame after frame).
  func testAStillPointerKeepsScrolling() {
    var tracker = DragEdgeScroll.Tracker()
    let first = run([500, 790], tracker: &tracker)
    for _ in 0..<10 { XCTAssertEqual(tracker.update(pointerY: 790, parts: parts)?.velocity, first?.velocity) }
  }

  /// Moving back toward the rows in the zone slows it down; it stops only out of the zone.
  func testEasingOffInTheZoneSlowsIt() {
    var tracker = DragEdgeScroll.Tracker()
    let fast = run([500, 798], tracker: &tracker)?.velocity ?? 0
    let slow = tracker.update(pointerY: 780, parts: parts)?.velocity ?? 0
    XCTAssertGreaterThan(fast, slow)
    XCTAssertGreaterThan(slow, 0)
  }

  /// Up from the split screen's drop area into Main's bottom zone: the pointer goes away from the edge, the list stays;
  /// back toward the edge by `activationTravel`, it scrolls.
  func testComingOverTheEdgeDoesntScrollUntilItHeadsBack() {
    var tracker = DragEdgeScroll.Tracker()
    XCTAssertNil(run([900, 805, 795, 785], tracker: &tracker), "up through the zone")
    XCTAssertNil(tracker.update(pointerY: 787, parts: parts), "2 pt back")
    XCTAssertNotNil(tracker.update(pointerY: 789, parts: parts), "4 pt back toward the edge")
    // Down from the workspace's name over the list's top edge.
    XCTAssertNil(run([150, 199, 202, 215]))
  }

  /// A drag starting in a zone (a page picked up on the last row), or the list moving under a still pointer (the drag's
  /// Side section coming in under it), leaves the list where it is until the pointer heads for the edge.
  func testAPointerPutInAZoneWaitsForAMoveTowardTheEdge() {
    XCTAssertNil(run([790]), "the drag starts there")
    XCTAssertNil(run([790, 791, 792, 793]), "3 pt")
    XCTAssertNotNil(run([790, 791, 792, 794]), "4 pt")
    var tracker = DragEdgeScroll.Tracker()
    let tall = DragEdgeScroll.Part(id: 0, top: 200, bottom: 1000)
    XCTAssertNil(run([700, 900], parts: [tall], tracker: &tracker), "in the rows")
    // The Side section comes in under the pointer: Main ends at 920, the pointer at 900 is in its bottom zone.
    let shorter = DragEdgeScroll.Part(id: 0, top: 200, bottom: 920)
    XCTAssertNil(tracker.update(pointerY: 900, parts: [shorter]), "the list moved, not the pointer")
    XCTAssertNotNil(tracker.update(pointerY: 905, parts: [shorter]), "then toward the edge")
  }

  /// The Side section's own zones scroll it when it scrolls on its own; going from Main's bottom zone into the Side
  /// section's top one is over its edge.
  func testEachPartHasItsOwnZones() {
    let sideDown = run([900, 990])
    XCTAssertEqual(sideDown?.part, 1)
    XCTAssertGreaterThan(sideDown?.velocity ?? 0, 0)
    XCTAssertNil(run([500, 790, 801, 810]), "from Main's zone down into the Side section's top one")
  }

  func testAShortPartHasNoZones() {
    let short = DragEdgeScroll.Part(id: 0, top: 200, bottom: 200 + DragEdgeScroll.minimumPartHeight - 1)
    XCTAssertNil(run([230, 265], parts: [short]))
    let enough = DragEdgeScroll.Part(id: 0, top: 200, bottom: 200 + DragEdgeScroll.minimumPartHeight)
    XCTAssertNotNil(run([236, 265], parts: [enough]))
  }

  // MARK: The list moving up as a page low in it is picked up

  /// A real window: Main's rows 888 pt tall; the drag's Side section (its header and grown drop area, 146 pt) and
  /// the Main header (34 pt) coming in above.
  func testAPageInTheBottomQuarterMovesTheListUpByTheDropAreasRoom() {
    XCTAssertEqual(DragStartShift.scroll(rowMidY: 860, partHeight: 888, rowShift: 34, partShrink: 146), 180,
                   "every row 146 pt higher than before the drag")
    XCTAssertEqual(DragStartShift.scroll(rowMidY: 666, partHeight: 888, rowShift: 0, partShrink: 146), 146,
                   "the quarter's top edge, the header already there")
    XCTAssertNil(DragStartShift.scroll(rowMidY: 665, partHeight: 888, rowShift: 34, partShrink: 146), "above the quarter")
    XCTAssertNil(DragStartShift.scroll(rowMidY: 100, partHeight: 888, rowShift: 34, partShrink: 146))
    XCTAssertNil(DragStartShift.scroll(rowMidY: 900, partHeight: 888, rowShift: 34, partShrink: 146), "out of view")
  }

  /// No drop area under Main (a Side section with pages, or Main short enough for it to sit under Main's rows): the rows
  /// stay where they were, the Main header's push undone.
  func testWithoutTheDropAreaTheRowsStay() {
    XCTAssertEqual(DragStartShift.scroll(rowMidY: 860, partHeight: 888, rowShift: 34, partShrink: 0), 34)
    XCTAssertNil(DragStartShift.scroll(rowMidY: 860, partHeight: 888, rowShift: 0, partShrink: 0))
  }
}
