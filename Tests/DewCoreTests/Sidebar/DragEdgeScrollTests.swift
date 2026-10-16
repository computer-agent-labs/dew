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
  private let zone = DragEdgeScroll.zoneHeight
  private let wait = DragEdgeScroll.startDelay

  /// Feeds the pointer's `(y, time)` samples to a tracker; the last answer.
  private func run(_ samples: [(CGFloat, Double)], parts: [DragEdgeScroll.Part]? = nil, tracker: inout DragEdgeScroll.Tracker)
    -> (part: Int, velocity: CGFloat)? {
    var last: (part: Int, velocity: CGFloat)?
    for (y, t) in samples { last = tracker.update(pointerY: y, parts: parts ?? self.parts, now: t) }
    return last
  }

  private func run(_ samples: [(CGFloat, Double)], parts: [DragEdgeScroll.Part]? = nil) -> (part: Int, velocity: CGFloat)? {
    var tracker = DragEdgeScroll.Tracker()
    return run(samples, parts: parts, tracker: &tracker)
  }

  func testTheStripsAreFivePercentTallerThan24Points() {
    XCTAssertEqual(zone, 25.2, accuracy: 0.001)
  }

  func testTheSpeedQuickensTowardTheEdge() {
    XCTAssertEqual(DragEdgeScroll.speed(depth: 0), DragEdgeScroll.minimumSpeed)
    XCTAssertEqual(DragEdgeScroll.speed(depth: zone), DragEdgeScroll.maximumSpeed)
    XCTAssertEqual(DragEdgeScroll.speed(depth: 100), DragEdgeScroll.maximumSpeed, "no faster past the edge")
    XCTAssertLessThan(DragEdgeScroll.speed(depth: 6), DragEdgeScroll.speed(depth: 12))
    XCTAssertLessThan(DragEdgeScroll.speed(depth: 12), DragEdgeScroll.speed(depth: 18))
  }

  /// Held in a zone for the wait, the list scrolls that way, faster deeper in.
  func testAPageHeldInAZoneScrollsAfterTheWait() {
    let y = 800 - zone + 14
    XCTAssertNil(run([(500, 0), (y, 0.1)]), "just in")
    XCTAssertNil(run([(500, 0), (y, 0.1), (y, 0.1 + wait - 0.01)]), "not quite")
    let down = run([(500, 0), (y, 0.1), (y, 0.1 + wait)])
    XCTAssertEqual(down?.part, 0)
    XCTAssertEqual(down?.velocity ?? 0, DragEdgeScroll.speed(depth: 14), accuracy: 0.001, "down, by depth")
    let up = run([(500, 0), (205, 0.1), (205, 0.1 + wait)])
    XCTAssertEqual(up?.velocity ?? 0, -DragEdgeScroll.speed(depth: 200 + zone - 205), accuracy: 0.001, "up the list")
  }

  /// Passing through a zone, or coming over its edge and moving on, doesn't scroll.
  func testPassingThroughAZoneDoesntScroll() {
    XCTAssertNil(run([(900, 0), (795, 0.05), (785, 0.1), (600, 0.15)]), "up from the drop area through Main's bottom zone")
    XCTAssertNil(run([(150, 0), (210, 0.05), (400, 0.1)]), "down from the workspace's name")
    // Coming over the edge and staying: it scrolls once the wait is over (a short wait, not the way it came).
    XCTAssertNotNil(run([(900, 0), (790, 0.05), (790, 0.05 + wait)]))
  }

  func testOutsideTheZonesNothingScrolls() {
    XCTAssertNil(run([(500, 0), (500, 1)]))
    XCTAssertNil(run([(500, 0), (800 - zone - 5, 0.1), (800 - zone - 5, 1)]), "just above the bottom zone")
    var tracker = DragEdgeScroll.Tracker()
    XCTAssertNotNil(run([(500, 0), (790, 0.1), (790, 0.5)], tracker: &tracker))
    XCTAssertNil(tracker.update(pointerY: 500, parts: parts, now: 0.6), "leaving the zone stops it")
    XCTAssertNil(tracker.update(pointerY: 790, parts: parts, now: 0.7), "back in: the wait again")
    XCTAssertNil(tracker.update(pointerY: 790, parts: nil, now: 2), "off the list's column")
    XCTAssertFalse(tracker.isInZone)
  }

  /// Held still, it keeps scrolling at the same speed (the list moves under the pointer, frame after frame).
  func testAStillPointerKeepsScrolling() {
    var tracker = DragEdgeScroll.Tracker()
    let first = run([(500, 0), (790, 0.1), (790, 0.5)], tracker: &tracker)
    XCTAssertNotNil(first)
    for i in 1...10 { XCTAssertEqual(tracker.update(pointerY: 790, parts: parts, now: 0.5 + Double(i) / 120)?.velocity, first?.velocity) }
  }

  /// A drag starting in a zone, or the list moving under a still pointer (the drag's Side section coming in under it):
  /// the list stays, however long, until the pointer moves; then the wait.
  func testAPointerPutInAZoneWaitsForAMoveThenTheWait() {
    XCTAssertNil(run([(790, 0), (790, 2)]), "the drag starts there, held still")
    XCTAssertNil(run([(790, 0), (791, 0.1), (792, 2)]), "jitter under 3 pt")
    XCTAssertNil(run([(790, 0), (793, 1), (793, 1 + wait - 0.01)]), "moved: the wait starts then")
    XCTAssertNotNil(run([(790, 0), (793, 1), (793, 1 + wait)]))
    var tracker = DragEdgeScroll.Tracker()
    let tall = DragEdgeScroll.Part(id: 0, top: 200, bottom: 1000)
    XCTAssertNil(run([(700, 0), (900, 0.1)], parts: [tall], tracker: &tracker), "in the rows")
    let shorter = DragEdgeScroll.Part(id: 0, top: 200, bottom: 920)
    XCTAssertTrue(tracker.update(pointerY: 900, parts: [shorter], now: 0.2) == nil && tracker.isInZone, "the list moved, not the pointer")
    XCTAssertNil(tracker.update(pointerY: 900, parts: [shorter], now: 3), "still")
    XCTAssertNil(tracker.update(pointerY: 905, parts: [shorter], now: 3.1))
    XCTAssertNotNil(tracker.update(pointerY: 905, parts: [shorter], now: 3.1 + wait), "moved, then waited")
  }

  /// Each part has its own zones, each with its own wait.
  func testEachPartHasItsOwnZones() {
    let sideDown = run([(900, 0), (990, 0.1), (990, 0.1 + wait)])
    XCTAssertEqual(sideDown?.part, 1)
    XCTAssertGreaterThan(sideDown?.velocity ?? 0, 0)
    XCTAssertNil(run([(500, 0), (790, 0.1), (801, 0.2), (801, 0.2 + wait - 0.01)]), "into the Side section's zone: its own wait")
  }

  func testAShortPartHasNoZones() {
    let short = DragEdgeScroll.Part(id: 0, top: 200, bottom: 200 + DragEdgeScroll.minimumPartHeight - 1)
    XCTAssertNil(run([(230, 0), (265, 0.1), (265, 1)], parts: [short]))
    let enough = DragEdgeScroll.Part(id: 0, top: 200, bottom: 200 + DragEdgeScroll.minimumPartHeight)
    XCTAssertNotNil(run([(238, 0), (270, 0.1), (270, 1)], parts: [enough]))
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
