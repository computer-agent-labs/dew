import CoreGraphics
import Observation
import XCTest
@testable import DewCore

/// The sidebar's row hover (`SidebarHoverTracker`, `SidebarHoverGeometry`). Found: a page's title stayed struck
/// through, or its ✓ showed, with the pointer elsewhere — rows kept their own hover and missed "exited" when they moved,
/// were handed another page or were hidden under a still pointer, and a parent's ✓ preview stayed on its sub-pages.
@MainActor
final class SidebarHoverTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var other: Workspace!
  private var parent: BrowserTab!
  private var child: BrowserTab!
  private var page: BrowserTab!
  private var tracker: SidebarHoverTracker!

  override func setUp() async throws {
    library = Fixture.library()
    ws = Fixture.workspace("A", in: library)
    other = Fixture.workspace("B", in: library)
    parent = Fixture.tab("https://better-auth.com", in: ws)
    child = Fixture.tab("https://agent-auth.dev", in: ws, parent: parent)
    page = Fixture.tab("https://example.com", in: ws)
    tracker = SidebarHoverTracker()
  }

  override func tearDown() async throws {
    DewSidebarSpacing.apply(.default)
    try await super.tearDown()
  }

  // MARK: Geometry

  func testThePillIsCenteredInTheRowAndASubPageStartsAfterItsIndicator() {
    for spacing in SidebarSpacing.allCases {
      DewSidebarSpacing.apply(spacing)
      let row = CGRect(x: 0, y: 80, width: 250, height: spacing.rowPitch)
      XCTAssertEqual(SidebarHoverGeometry.pillRect(inRow: row, isSubTab: false),
                     CGRect(x: 0, y: 80 + spacing.pillInset, width: 250, height: spacing.pillHeight), "\(spacing)")
      XCTAssertEqual(SidebarHoverGeometry.pillRect(inRow: row, isSubTab: true),
                     CGRect(x: 30, y: 80 + spacing.pillInset, width: 220, height: spacing.pillHeight), "\(spacing)")
    }
  }

  func testZones() {
    for spacing in SidebarSpacing.allCases {
      DewSidebarSpacing.apply(spacing)
      let row = CGRect(x: 0, y: 80, width: 300, height: spacing.rowPitch)
      let midY = row.midY
      func zone(_ x: CGFloat, _ y: CGFloat, sub: Bool = false) -> SidebarRowHover {
        SidebarHoverGeometry.zone(at: CGPoint(x: x, y: y), inRow: row, isSubTab: sub)
      }
      // The 2 pt gaps between pills aren't any row's.
      XCTAssertEqual(zone(150, row.minY + 1), .none, "\(spacing)")
      XCTAssertEqual(zone(150, row.maxY - 1), .none, "\(spacing)")
      XCTAssertEqual(zone(150, row.minY + spacing.pillInset), .row, "\(spacing)")
      // Left third of the pill: the grip.
      XCTAssertEqual(zone(10, midY), .grip, "\(spacing)")
      XCTAssertEqual(zone(99, midY), .grip, "\(spacing)")
      XCTAssertEqual(zone(100, midY), .row, "\(spacing)")
      XCTAssertEqual(zone(299, midY), .row, "\(spacing)")
      // A sub-page: its indicator isn't its pill, and the third is the pill's (270 pt from x 30).
      XCTAssertEqual(zone(20, midY, sub: true), .none, "\(spacing)")
      XCTAssertEqual(zone(31, midY, sub: true), .grip, "\(spacing)")
      XCTAssertEqual(zone(119, midY, sub: true), .grip, "\(spacing)")
      XCTAssertEqual(zone(120, midY, sub: true), .row, "\(spacing)")
      // A pair's row: its right half is the side page's; the grip is the left third of the main page's half.
      func paired(_ x: CGFloat) -> SidebarRowHover {
        SidebarHoverGeometry.zone(at: CGPoint(x: x, y: midY), inRow: row, isSubTab: false, paired: true)
      }
      XCTAssertEqual(paired(10), .grip, "\(spacing)")
      XCTAssertEqual(paired(49), .grip, "\(spacing)")
      XCTAssertEqual(paired(50), .row, "\(spacing)")
      XCTAssertEqual(paired(149), .row, "\(spacing)")
      XCTAssertEqual(paired(150), .pairSide, "\(spacing)")
      XCTAssertEqual(paired(299), .pairSide, "\(spacing)")
    }
    // Scaled Text Size (taller pill + wider sub-page indent): no bottom/top dead band and indent matches.
    let tallRow = CGRect(x: 0, y: 100, width: 300, height: 48)
    XCTAssertEqual(SidebarHoverGeometry.pillRect(inRow: tallRow, isSubTab: false, pillHeight: 44, subPageIndent: 36),
                   CGRect(x: 0, y: 102, width: 300, height: 44))
    XCTAssertEqual(SidebarHoverGeometry.pillRect(inRow: tallRow, isSubTab: true, pillHeight: 44, subPageIndent: 36),
                   CGRect(x: 36, y: 102, width: 264, height: 44))
    XCTAssertEqual(SidebarHoverGeometry.zone(at: CGPoint(x: 150, y: 145), inRow: tallRow, isSubTab: false, pillHeight: 44, subPageIndent: 36), .row)
    XCTAssertEqual(SidebarHoverGeometry.zone(at: CGPoint(x: 35, y: 124), inRow: tallRow, isSubTab: true, pillHeight: 44, subPageIndent: 36), .none)
    XCTAssertEqual(SidebarHoverGeometry.zone(at: CGPoint(x: 37, y: 124), inRow: tallRow, isSubTab: true, pillHeight: 44, subPageIndent: 36), .grip)
  }

  // MARK: Tracker

  func testOnlyTheHoveredPageIsHovered() {
    tracker.set(parent, zone: .row)
    XCTAssertEqual(parent.liveState.sidebarHover, .row)
    XCTAssertTrue(ws.liveState.hoveringTab === parent)
    tracker.set(page, zone: .grip)
    XCTAssertEqual(parent.liveState.sidebarHover, .none)
    XCTAssertEqual(page.liveState.sidebarHover, .grip)
    XCTAssertTrue(ws.liveState.hoveringTab === page)
    tracker.clear()
    XCTAssertEqual(page.liveState.sidebarHover, .none)
    XCTAssertNil(ws.liveState.hoveringTab)
    XCTAssertNil(tracker.tab)
  }

  func testAPointerOffThePillIsNoHover() {
    tracker.set(parent, zone: .row)
    tracker.set(parent, zone: .none)
    XCTAssertEqual(parent.liveState.sidebarHover, .none)
    XCTAssertNil(ws.liveState.hoveringTab)
  }

  /// The screenshot: a parent's ✓ preview outliving its hover kept its sub-page struck through.
  func testTheParentsDonePreviewEndsWithItsHover() {
    tracker.set(parent, zone: .row)
    tracker.setDonePreview(true, for: parent)
    XCTAssertTrue(parent.liveState.sidebarDonePreview, "its sub-pages strike through")
    // Grip ↔ row is the same hover: the preview stays.
    tracker.set(parent, zone: .grip)
    XCTAssertTrue(parent.liveState.sidebarDonePreview)
    // The row under the pointer is another page now (scrolled, handed another page, the list changed).
    tracker.set(page, zone: .row)
    XCTAssertFalse(parent.liveState.sidebarDonePreview, "the sub-page is no longer struck through")
    tracker.setDonePreview(true, for: parent)   // a late callback from the row that had it
    XCTAssertFalse(parent.liveState.sidebarDonePreview, "only the hovered page can preview")
    tracker.set(parent, zone: .row)
    tracker.setDonePreview(true, for: parent)
    tracker.clear()
    XCTAssertFalse(parent.liveState.sidebarDonePreview)
  }

  func testARowHandedAnotherPageDropsThePreviewOfThePageItShowed() {
    tracker.set(parent, zone: .row)
    tracker.setDonePreview(true, for: parent)
    tracker.dropDonePreview(ofTabID: page.id)
    XCTAssertTrue(parent.liveState.sidebarDonePreview, "another page's row: nothing to drop")
    tracker.dropDonePreview(ofTabID: parent.id)
    XCTAssertFalse(parent.liveState.sidebarDonePreview)
    XCTAssertEqual(parent.liveState.sidebarHover, .row, "the hover itself is the list's to move")
  }

  /// Another workspace's list (a workspace switch): the hover is recorded on the page's own
  /// workspace, and the one it leaves is cleared.
  func testTheHoveredPageIsRecordedOnItsOwnWorkspace() {
    let elsewhere = Fixture.tab("https://elsewhere.com", in: other)
    tracker.set(parent, zone: .row)
    tracker.set(elsewhere, zone: .row)
    XCTAssertNil(ws.liveState.hoveringTab, "the previous workspace's hovered page is cleared")
    XCTAssertTrue(other.liveState.hoveringTab === elsewhere)
  }

  func testAHoveredPageMovedToAnotherWorkspaceMovesItsRecord() {
    tracker.set(page, zone: .row)
    ws.removeFromTabs(page)
    other.addToTabs(page)
    tracker.set(page, zone: .row)
    XCTAssertNil(ws.liveState.hoveringTab)
    XCTAssertTrue(other.liveState.hoveringTab === page)
  }

  func testReleasingLeavesAnotherPagesRecordAlone() {
    tracker.set(parent, zone: .row)
    ws.liveState.hoveringTab = page   // set by something else since
    tracker.clear()
    XCTAssertTrue(ws.liveState.hoveringTab === page)
  }

  /// The same sample again (every pointer move inside a row) writes nothing, so no row re-renders.
  func testRepeatingTheSameSampleChangesNothing() {
    tracker.set(child, zone: .row)
    tracker.setDonePreview(true, for: child)
    let changed = ShellChangeFlag()
    withObservationTracking {
      _ = (child.liveState.sidebarHover, child.liveState.sidebarDonePreview, parent.liveState.sidebarHover,
           ws.liveState.hoveringTab)
    } onChange: { changed.fired = true }
    for _ in 0..<3 {
      tracker.set(child, zone: .row)
      tracker.setDonePreview(true, for: child)
    }
    tracker.setDonePreview(false, for: page)
    XCTAssertFalse(changed.fired)
  }
}
