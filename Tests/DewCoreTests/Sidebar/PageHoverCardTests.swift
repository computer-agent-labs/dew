import CoreGraphics
import XCTest
@testable import DewCore

/// A page's preview card beside the sidebar (`PageHoverCardLayout`, `PageHoverCardMetrics`, `PageHoverCardTiming`,
/// `PageHoverCardState`): where it goes, its sizes and corners, when it comes, and the one word it says.
final class PageHoverCardTests: XCTestCase {
  /// A 1440 × 875 screen, a window at (100, 100) 1200 × 760, its sidebar's column 12…252, a row's pill near its top.
  private let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
  private let window = CGRect(x: 100, y: 100, width: 1200, height: 760)
  private let sidebar = CGRect(x: 112, y: 104, width: 240, height: 700)
  private let pill = CGRect(x: 118, y: 700, width: 228, height: 36)
  private let size = CGSize(width: PageHoverCardMetrics.width, height: 240)

  // MARK: Placement

  func testItGoesPastTheSidebarsEdgeHalfwayDownTheRow() throws {
    let layout = try XCTUnwrap(PageHoverCardLayout.place(size: size, pill: pill, sidebar: sidebar, window: window, screen: screen))
    XCTAssertTrue(layout.trailing)
    XCTAssertEqual(layout.card.minX, sidebar.maxX + PageHoverCardMetrics.gap, "6 pt past the sidebar's edge, not the row's")
    XCTAssertEqual(layout.card.midY, pill.midY, "its middle level with the row's")
    XCTAssertEqual(layout.card.size, size)
    XCTAssertEqual(layout.window, layout.card.insetBy(dx: -PageHoverCardMetrics.pad, dy: -PageHoverCardMetrics.pad),
                   "the window is the card and the room for its shadow")
    XCTAssertFalse(layout.card.intersects(pill), "it never covers the row")
  }

  func testEveryRowsCardStartsAtTheSameXSoItOnlyMovesUpAndDown() throws {
    let a = try XCTUnwrap(PageHoverCardLayout.place(size: size, pill: pill, sidebar: sidebar, window: window, screen: screen))
    // A sub-page's pill starts further in, a folder's page ends short of the row's edge: the card doesn't follow them.
    let subPage = CGRect(x: pill.minX + 30, y: pill.minY - 200, width: pill.width - 40, height: pill.height)
    let b = try XCTUnwrap(PageHoverCardLayout.place(size: size, pill: subPage, sidebar: sidebar, window: window, screen: screen))
    XCTAssertEqual(a.card.minX, b.card.minX)
    XCTAssertEqual(b.card.midY, subPage.midY)
  }

  func testWithNoRoomInTheWindowToCenterItItsTopIsLevelWithTheRows() throws {
    // A row near the window's top: centered, the card would stick out above the window.
    let high = CGRect(x: pill.minX, y: window.maxY - 60, width: pill.width, height: pill.height)
    let layout = try XCTUnwrap(PageHoverCardLayout.place(size: size, pill: high, sidebar: sidebar, window: window, screen: screen))
    XCTAssertEqual(layout.card.maxY, high.maxY, "the card's top is level with the pill's")
    // And near its bottom, the card hangs down from the row as long as the screen has room.
    let low = CGRect(x: pill.minX, y: window.minY + 20, width: pill.width, height: pill.height)
    let small = CGSize(width: PageHoverCardMetrics.width, height: 120)
    let down = try XCTUnwrap(PageHoverCardLayout.place(size: small, pill: low, sidebar: sidebar, window: window, screen: screen))
    XCTAssertEqual(down.card.maxY, low.maxY)
    XCTAssertLessThan(down.card.minY, window.minY, "past the window's bottom, still on the screen")
  }

  func testNearTheScreensBottomItSlidesUpToStayOnIt() throws {
    let low = CGRect(x: pill.minX, y: 40, width: pill.width, height: pill.height)
    let layout = try XCTUnwrap(PageHoverCardLayout.place(size: size, pill: low, sidebar: sidebar, window: window, screen: screen))
    XCTAssertEqual(layout.card.minY, screen.minY + PageHoverCardMetrics.screenMargin)
    XCTAssertGreaterThan(layout.card.maxY, low.maxY, "slid up past the row's top")
  }

  func testNearTheScreensTopItStaysUnderIt() throws {
    let high = CGRect(x: pill.minX, y: screen.maxY - 20, width: pill.width, height: pill.height)
    let layout = try XCTUnwrap(PageHoverCardLayout.place(size: size, pill: high, sidebar: sidebar, window: window, screen: screen))
    XCTAssertEqual(layout.card.maxY, screen.maxY - PageHoverCardMetrics.screenMargin)
  }

  func testWithNoRoomPastTheSidebarItGoesOnTheWindowsOtherSide() throws {
    // The window pushed to the screen's right edge, with room on its left.
    let window = CGRect(x: 1440 - 260 + 2, y: 100, width: 600, height: 760)
    let sidebar = CGRect(x: window.minX + 12, y: 104, width: 240, height: 700)
    let pill = CGRect(x: sidebar.minX + 6, y: 700, width: 228, height: 36)
    let layout = try XCTUnwrap(PageHoverCardLayout.place(size: size, pill: pill, sidebar: sidebar, window: window, screen: screen))
    XCTAssertFalse(layout.trailing)
    XCTAssertEqual(layout.card.maxX, window.minX - PageHoverCardMetrics.gap)
    XCTAssertFalse(layout.card.intersects(pill))
  }

  /// A sidebar on the right (`SidebarPlacement.right`): past its left edge, toward the page; with no room there, past the
  /// window's right edge.
  func testWithTheSidebarOnTheRightItGoesPastItsLeftEdge() throws {
    let sidebar = CGRect(x: window.maxX - 252, y: 104, width: 240, height: 700)
    let pill = CGRect(x: sidebar.minX + 6, y: 700, width: 228, height: 36)
    let layout = try XCTUnwrap(PageHoverCardLayout.place(size: size, pill: pill, sidebar: sidebar, window: window, screen: screen,
                                                         mirrored: true))
    XCTAssertTrue(layout.trailing, "toward the page")
    XCTAssertEqual(layout.card.maxX, sidebar.minX - PageHoverCardMetrics.gap)
    XCTAssertFalse(layout.card.intersects(pill))

    let leftEdge = CGRect(x: 2, y: 100, width: 420, height: 760)
    let narrow = CGRect(x: leftEdge.maxX - 252, y: 104, width: 240, height: 700)
    let other = try XCTUnwrap(PageHoverCardLayout.place(size: size, pill: CGRect(x: narrow.minX + 6, y: 700, width: 228, height: 36),
                                                        sidebar: narrow, window: leftEdge, screen: screen, mirrored: true))
    XCTAssertFalse(other.trailing)
    XCTAssertEqual(other.card.minX, leftEdge.maxX + PageHoverCardMetrics.gap, "past the window's right edge")
  }

  func testWithNoRoomOnEitherSideThereIsNoCard() {
    let screen = CGRect(x: 0, y: 0, width: 400, height: 875)
    let window = CGRect(x: 0, y: 0, width: 400, height: 800)
    let sidebar = CGRect(x: 4, y: 4, width: 240, height: 700)
    XCTAssertNil(PageHoverCardLayout.place(size: size, pill: pill, sidebar: sidebar, window: window, screen: screen))
    XCTAssertNil(PageHoverCardLayout.place(size: CGSize(width: 284, height: 900), pill: self.pill, sidebar: self.sidebar,
                                           window: self.window, screen: self.screen), "taller than the screen")
    XCTAssertNil(PageHoverCardLayout.place(size: .zero, pill: self.pill, sidebar: self.sidebar, window: self.window, screen: self.screen))
  }

  func testItsOnWholePoints() throws {
    let sidebar = CGRect(x: 112.4, y: 104, width: 240.3, height: 700)
    let pill = CGRect(x: 118, y: 700.6, width: 228, height: 36)
    let layout = try XCTUnwrap(PageHoverCardLayout.place(size: size, pill: pill, sidebar: sidebar, window: window, screen: screen))
    XCTAssertEqual(layout.card.minX, layout.card.minX.rounded())
    XCTAssertEqual(layout.card.minY, layout.card.minY.rounded())
  }

  // MARK: Sizes and corners

  func testCornersFollowTheFloatingCardsFormulaAndArentRounderInside() {
    // macOS 26's 16 pt window: the page cards' 11 pt (the floating cards' corner formula).
    XCTAssertEqual(PageHoverCardMetrics.cornerRadius(windowCornerRadius: 16), 11)
    XCTAssertEqual(PageHoverCardMetrics.cornerRadius(windowCornerRadius: 16), ShellGeometry.cardCornerRadius(windowCornerRadius: 16))
    // The picture sits 6 pt in at the card's bottom corners: concentric (11 − 6), not the 8 pt floor of `concentricRadius`.
    XCTAssertEqual(PageHoverCardMetrics.pictureCornerRadius(cardCornerRadius: 11), 5)
    XCTAssertEqual(PageHoverCardMetrics.pictureCornerRadius(cardCornerRadius: 7), 2, "never square")
  }

  func testThePictureFitsTheCardsWidthUpTo16By10FromThePagesTop() {
    XCTAssertEqual(PageHoverCardMetrics.pictureWidth, PageHoverCardMetrics.width - 2 * PageHoverCardMetrics.pictureInset)
    XCTAssertEqual(PageHoverCardMetrics.width, 240, "deliberately a little narrower than the 284 pt first tried")
    XCTAssertEqual(PageHoverCardMetrics.pictureWidth, 228)
    // A wide, short page keeps its shape.
    XCTAssertEqual(PageHoverCardMetrics.pictureHeight(for: CGSize(width: 1368, height: 500)), 83)
    // A usual page is taller than 16:10 at that width: cut to the slot (it shows from its top).
    XCTAssertEqual(PageHoverCardMetrics.pictureHeight(for: CGSize(width: 1200, height: 800)), 142)
    XCTAssertEqual(PageHoverCardMetrics.pictureHeight(for: CGSize(width: 400, height: 2000)), 142)
    XCTAssertNil(PageHoverCardMetrics.pictureHeight(for: .zero))
    XCTAssertNil(PageHoverCardMetrics.pictureHeight(for: CGSize(width: 1200, height: 0)))
  }

  // MARK: Timing

  func testItWaitsHalfASecondThenMovesQuicklyBetweenRows() {
    XCTAssertEqual(PageHoverCardTiming.openDelay(reduceHints: false), 0.5, "the folder peek's rest (pick)")
    XCTAssertEqual(PageHoverCardTiming.openDelay(reduceHints: true), 1.5, "the hints' longer wait")
    XCTAssertEqual(PageHoverCardTiming.switchDelay, 0.15)
    XCTAssertLessThan(PageHoverCardTiming.closeDelay, PageHoverCardTiming.switchDelay)
    XCTAssertEqual(PageHoverCardTiming.lifetime, 10, "a text's lifetime")
    XCTAssertLessThan(PageHoverCardTiming.pictureLead, PageHoverCardTiming.openDelay(reduceHints: false))
  }

  // MARK: State

  func testTheStateSaysTheOneThingThatMattersMost() {
    typealias S = PageHoverCardState
    XCTAssertNil(S.of(troubled: false, loadFailed: false, audible: false, muted: false, inMiniWindow: false), "nothing up: no line")
    XCTAssertEqual(S.of(troubled: true, loadFailed: true, audible: true, muted: false, inMiniWindow: true), .stoppedWorking)
    XCTAssertEqual(S.of(troubled: false, loadFailed: true, audible: true, muted: false, inMiniWindow: true), .couldNotLoad)
    XCTAssertEqual(S.of(troubled: false, loadFailed: false, audible: true, muted: false, inMiniWindow: true), .playing)
    XCTAssertEqual(S.of(troubled: false, loadFailed: false, audible: true, muted: true, inMiniWindow: true), .muted)
    XCTAssertEqual(S.of(troubled: false, loadFailed: false, audible: false, muted: true, inMiniWindow: false), .muted)
    XCTAssertEqual(S.of(troubled: false, loadFailed: false, audible: false, muted: false, inMiniWindow: true), .inMiniWindow)
  }
}
