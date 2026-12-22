import CoreGraphics
import XCTest
@testable import DewCore

/// The page list scrolling under a dragged page held on its edge,
/// and the list moving up when a page is picked up low in it.
final class DragEdgeScrollTests: XCTestCase {
  /// Main's part from 200 to 800 pt in the window (its label 26 pt, under the workspace title), the Side section's under
  /// it (its label 34 pt); both scroll.
  private let main = DragEdgeScroll.Part(id: 0, top: 200, bottom: 800, labelHeight: 26)
  private let side = DragEdgeScroll.Part(id: 1, top: 800, bottom: 1000, labelHeight: 34)
  private var parts: [DragEdgeScroll.Part] { [main, side] }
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

  private func zone(_ part: Int, _ edge: DragEdgeScroll.Edge, _ top: CGFloat, _ bottom: CGFloat, _ canScroll: Bool = true)
    -> DragEdgeScroll.Zone {
    .init(part: part, edge: edge, top: top, bottom: bottom, canScroll: canScroll)
  }

  /// Where they are drawn: on Main's label and 8 pt above it, on the Side section's label (Main's bottom
  /// zone and the Side section's top one), and on the list's bottom edge, 23 pt in and 9 pt past it. None on Main's
  /// last pages.
  func testTheZonesAreOnTheLabelsAndTheListsBottomEdge() {
    XCTAssertEqual(DragEdgeScroll.zones(parts), [
      zone(0, .top, 192, 230), zone(0, .bottom, 800, 838),
      zone(1, .top, 800, 838), zone(1, .bottom, 977, 1009),
    ])
    XCTAssertEqual(DragEdgeScroll.zones([main]), [zone(0, .top, 192, 230), zone(0, .bottom, 777, 809)], "Main alone")
  }

  /// The Pinned pages scroll down over their own last rows, not over Main's hairline and New Page stuck under them, which
  /// take the page; and the list's bottom zone reaches over the points left empty under its last whole row.
  func testThePinnedPagesHaveTheirOwnBottomZoneAndTheListsReachesItsEdge() {
    let pinned = DragEdgeScroll.Part(id: 2, top: 100, bottom: 400, ownBottomZone: true)
    let under = DragEdgeScroll.Part(id: 0, top: 400, bottom: 800, labelHeight: 58, roomBelow: 20)
    let bottoms = DragEdgeScroll.zones([pinned, under]).filter { $0.edge == .bottom }
    XCTAssertEqual(bottoms.map(\.top), [400 - 23, 800 - 23])
    XCTAssertEqual(bottoms.map(\.bottom), [400, 800 + 20 + 9])
  }

  /// An empty Side section (the split screen's drop area under its label) doesn't scroll: its label is Main's bottom zone
  /// all the same.
  func testAnEmptySideSectionsLabelIsMainsBottomZone() {
    let area = DragEdgeScroll.Part(id: 1, top: 800, bottom: 946, labelHeight: 34, canScrollUp: false, canScrollDown: false)
    XCTAssertEqual(DragEdgeScroll.zones([main, area]), [zone(0, .top, 192, 230), zone(0, .bottom, 800, 838)])
    let down = run([(900, 0), (820, 0.1), (820, 0.1 + wait)], parts: [main, area])
    XCTAssertEqual(down?.part, 0, "even coming up from the drop area: the only part to scroll")
    XCTAssertGreaterThan(down?.velocity ?? 0, 0)
  }

  /// A part with all its rows in view has none; one at its top or end has no zone that way.
  func testAPartAtItsEndHasNoZoneThatWay() {
    let fits = DragEdgeScroll.Part(id: 1, top: 800, bottom: 1000, labelHeight: 34, canScrollUp: false, canScrollDown: false)
    XCTAssertEqual(DragEdgeScroll.zones([main, fits]), [zone(0, .top, 192, 230), zone(0, .bottom, 800, 838)])
    let atTop = DragEdgeScroll.Part(id: 0, top: 200, bottom: 800, labelHeight: 26, canScrollUp: false)
    XCTAssertNil(run([(500, 0), (210, 0.1), (210, 1)], parts: [atTop, side]), "Main at its top")
    var tracker = DragEdgeScroll.Tracker()
    _ = run([(500, 0), (210, 0.1), (210, 1)], parts: [atTop, side], tracker: &tracker)
    XCTAssertFalse(tracker.isInZone)
  }

  /// Scrolled to its end, the Side section showed 0.3 pt more than its rows, and the point the bottom zone puts half a
  /// point inside its edge fell on no row: the slot went, and a release canceled the drop.
  func testAPointJustUnderTheLastRowIsOnIt() {
    XCTAssertEqual(DragEdgeScroll.rowY(592.8, rowsEnd: 592.5), 592, "0.3 pt under the rows: the last row")
    XCTAssertEqual(DragEdgeScroll.rowY(592.5, rowsEnd: 592.5), 592, "on the rows' end: the last row")
    XCTAssertEqual(DragEdgeScroll.rowY(593.6, rowsEnd: 592.5), 593.6, "room under a short list's rows stays room")
    XCTAssertEqual(DragEdgeScroll.rowY(300, rowsEnd: 592.5), 300, "over the rows: where it is")
  }

  /// A short part has none: Main's only page dragged to the Side section's label in a two-page workspace, Main a few
  /// points taller than its part as the drag's rows come in, would scroll Main by them.
  func testAShortPartHasNoZones() {
    let short = DragEdgeScroll.Part(id: 0, top: 200, bottom: 200 + DragEdgeScroll.minimumPartHeight - 1, labelHeight: 26)
    let below = DragEdgeScroll.Part(id: 1, top: short.bottom, bottom: short.bottom + 120, labelHeight: 34,
                                    canScrollUp: false, canScrollDown: false)
    XCTAssertEqual(DragEdgeScroll.zones([short, below]), [])
    let enough = DragEdgeScroll.Part(id: 0, top: 200, bottom: 200 + DragEdgeScroll.minimumPartHeight, labelHeight: 26)
    XCTAssertEqual(DragEdgeScroll.zones([enough]).count, 2)
  }

  func testTheSpeedQuickensTowardTheOuterEdge() {
    XCTAssertEqual(DragEdgeScroll.speed(depth: 0, in: 38), DragEdgeScroll.minimumSpeed)
    XCTAssertEqual(DragEdgeScroll.speed(depth: 38, in: 38), DragEdgeScroll.maximumSpeed)
    XCTAssertEqual(DragEdgeScroll.speed(depth: 100, in: 38), DragEdgeScroll.maximumSpeed, "no faster past the edge")
    XCTAssertLessThan(DragEdgeScroll.speed(depth: 6, in: 38), DragEdgeScroll.speed(depth: 12, in: 38))
    XCTAssertLessThan(DragEdgeScroll.speed(depth: 12, in: 38), DragEdgeScroll.speed(depth: 18, in: 38))
  }

  /// Held in a zone for the wait, the list scrolls that way, faster deeper in.
  func testAPageHeldInAZoneScrollsAfterTheWait() {
    XCTAssertNil(run([(900, 0), (990, 0.1)]), "just in")
    XCTAssertNil(run([(900, 0), (990, 0.1), (990, 0.1 + wait - 0.01)]), "not quite")
    let down = run([(900, 0), (990, 0.1), (990, 0.1 + wait)])
    XCTAssertEqual(down?.part, 1)
    XCTAssertEqual(down?.velocity ?? 0, DragEdgeScroll.speed(depth: 13, in: 32), accuracy: 0.001, "down, by depth")
    let past = run([(900, 0), (1005, 0.1), (1005, 0.1 + wait)])
    XCTAssertEqual(past?.velocity ?? 0, DragEdgeScroll.speed(depth: 28, in: 32), accuracy: 0.001, "past the list's edge")
    let up = run([(500, 0), (205, 0.1), (205, 0.1 + wait)])
    XCTAssertEqual(up?.part, 0)
    XCTAssertEqual(up?.velocity ?? 0, -DragEdgeScroll.speed(depth: 25, in: 38), accuracy: 0.001, "up the list, on the label")
    XCTAssertNotNil(run([(500, 0), (195, 0.1), (195, 0.1 + wait)]), "above the label, under the workspace title")
  }

  /// The Side section's label: a page coming down onto it scrolls Main down, one coming up onto it the Side section up,
  /// whichever way it then moves in it; one put there, the part it's nearer.
  func testTheSideLabelScrollsTheWayThePageCameFrom() {
    let down = run([(700, 0), (815, 0.1), (815, 0.1 + wait)])
    XCTAssertEqual(down?.part, 0)
    XCTAssertEqual(down?.velocity ?? 0, DragEdgeScroll.speed(depth: 15, in: 38), accuracy: 0.001, "Main down, deeper lower")
    let up = run([(900, 0), (815, 0.1), (815, 0.1 + wait)])
    XCTAssertEqual(up?.part, 1)
    XCTAssertEqual(up?.velocity ?? 0, -DragEdgeScroll.speed(depth: 23, in: 38), accuracy: 0.001, "Side up, deeper higher")
    XCTAssertEqual(run([(700, 0), (815, 0.1), (830, 0.2), (810, 0.3), (810, 0.3 + wait)])?.part, 0, "back up in it: still Main")
    XCTAssertEqual(run([(810, 0), (810, 0.1), (813, 0.2), (813, 0.2 + wait)])?.part, 0, "put there, nearer Main")
    XCTAssertEqual(run([(830, 0), (830, 0.1), (833, 0.2), (833, 0.2 + wait)])?.part, 1, "put there, nearer the Side section")
    let mainAtEnd = DragEdgeScroll.Part(id: 0, top: 200, bottom: 800, labelHeight: 26, canScrollDown: false)
    XCTAssertEqual(run([(700, 0), (815, 0.1), (815, 0.1 + wait)], parts: [mainAtEnd, side])?.part, 1,
                   "Main at its end: the Side section's")
  }

  /// Main's last pages have no zone; passing through a zone, or coming over its edge and moving on, doesn't scroll.
  func testPassingThroughAZoneDoesntScroll() {
    XCTAssertNil(run([(500, 0), (790, 0.1), (790, 2)]), "on Main's last page")
    XCTAssertNil(run([(950, 0), (820, 0.05), (600, 0.1), (600, 2)]), "up from the Side section through its label")
    XCTAssertNil(run([(150, 0), (210, 0.05), (400, 0.1)]), "down from the workspace's name")
    // Coming over the edge and staying: it scrolls once the wait is over (a short wait, not the way it came).
    XCTAssertNotNil(run([(1050, 0), (1000, 0.05), (1000, 0.05 + wait)]))
  }

  func testOutsideTheZonesNothingScrolls() {
    XCTAssertNil(run([(500, 0), (500, 1)]))
    XCTAssertNil(run([(500, 0), (1012, 0.1), (1012, 1)]), "past the bottom zone")
    XCTAssertNil(run([(500, 0), (189, 0.1), (189, 1)]), "above Main's label's zone")
    var tracker = DragEdgeScroll.Tracker()
    XCTAssertNotNil(run([(900, 0), (990, 0.1), (990, 0.5)], tracker: &tracker))
    XCTAssertNil(tracker.update(pointerY: 900, parts: parts, now: 0.6), "leaving the zone stops it")
    XCTAssertNil(tracker.update(pointerY: 990, parts: parts, now: 0.7), "back in: the wait again")
    XCTAssertNil(tracker.update(pointerY: 990, parts: nil, now: 2), "off the list's column")
    XCTAssertFalse(tracker.isInZone)
  }

  /// Held still, it keeps scrolling at the same speed (the list moves under the pointer, frame after frame).
  func testAStillPointerKeepsScrolling() {
    var tracker = DragEdgeScroll.Tracker()
    let first = run([(900, 0), (990, 0.1), (990, 0.5)], tracker: &tracker)
    XCTAssertNotNil(first)
    for i in 1...10 { XCTAssertEqual(tracker.update(pointerY: 990, parts: parts, now: 0.5 + Double(i) / 120)?.velocity, first?.velocity) }
    XCTAssertEqual(tracker.currentZone?.part, 1)
    XCTAssertEqual(tracker.currentZone?.edge, .bottom)
  }

  /// A drag starting in a zone, or the list moving under a still pointer (the drag's Side section coming in under it):
  /// the list stays, however long, until the pointer moves; then the wait.
  func testAPointerPutInAZoneWaitsForAMoveThenTheWait() {
    XCTAssertNil(run([(990, 0), (990, 2)]), "the drag starts there, held still")
    XCTAssertNil(run([(990, 0), (991, 0.1), (992, 2)]), "jitter under 3 pt")
    XCTAssertNil(run([(990, 0), (993, 1), (993, 1 + wait - 0.01)]), "moved: the wait starts then")
    XCTAssertNotNil(run([(990, 0), (993, 1), (993, 1 + wait)]))
    var tracker = DragEdgeScroll.Tracker()
    let tall = DragEdgeScroll.Part(id: 0, top: 200, bottom: 1000, labelHeight: 26)
    XCTAssertNil(run([(700, 0), (900, 0.1)], parts: [tall], tracker: &tracker), "in the rows")
    let shorter = DragEdgeScroll.Part(id: 0, top: 200, bottom: 920, labelHeight: 26)
    XCTAssertTrue(tracker.update(pointerY: 900, parts: [shorter], now: 0.2) == nil && tracker.isInZone, "the list moved, not the pointer")
    XCTAssertNil(tracker.update(pointerY: 900, parts: [shorter], now: 3), "still")
    XCTAssertNil(tracker.update(pointerY: 905, parts: [shorter], now: 3.1))
    XCTAssertNotNil(tracker.update(pointerY: 905, parts: [shorter], now: 3.1 + wait), "moved, then waited")
  }

  /// Each zone has its own wait.
  func testEachZoneHasItsOwnWait() {
    XCTAssertNil(run([(900, 0), (990, 0.1), (1005, 0.2), (215, 0.3), (215, 0.3 + wait - 0.01)]), "into Main's: its own wait")
  }

  // MARK: The list moving up as a page low in it is picked up

  /// The test window: Main's rows 888 pt tall; the drag's Side section (its header and grown drop area, 146 pt) and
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
