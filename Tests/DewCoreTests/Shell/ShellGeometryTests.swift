import XCTest
@testable import DewCore

/// Window regions (1440×900 window, sidebar 315).
final class ShellGeometryTests: XCTestCase {
  private let size = CGSize(width: 1440, height: 900)

  func testDockedSidebarDockedTopBar_A() {
    let g = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true))
    XCTAssertEqual(g.mainHole, CGRect(x: 315, y: 48, width: 1440 - 315 - 8, height: 900 - 48 - 8))
    XCTAssertEqual(g.mainContent, g.mainHole)
    XCTAssertEqual(g.sidebar, CGRect(x: 0, y: 48, width: 315, height: 852))
    XCTAssertEqual(g.topBarLeftSegmentWidth, 315)
    XCTAssertEqual(g.handle.minX, 1440 - 8 + 2, "handle lives in the right margin gutter when the split is closed")
    XCTAssertEqual(g.cornerRadius, 11, "16 pt window − 8 pt inset + 3 (choice)")
  }

  func testCardCornersFollowTheWindow() {
    // Apple's rule: inner radius = outer radius − inset. The cards sit 8 pt inside the window.
    func radius(window: CGFloat, edgeToEdge: Bool = false) -> CGFloat {
      ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true, edgeToEdge: edgeToEdge,
                          windowCornerRadius: window)).cornerRadius
    }
    XCTAssertEqual(radius(window: 16), 11, "macOS 26+ window (16 pt): 16 − 8, softened by 3 (choice)")
    XCTAssertEqual(radius(window: 26), 21, "a rounder window: the cards follow")
    XCTAssertEqual(radius(window: 10), 8, "macOS 15 window (10 pt): the old r8 floor, not 5 pt")
    XCTAssertEqual(radius(window: 16, edgeToEdge: true), 0, "full screen + focus mode: no margins, no radii")
    XCTAssertEqual(ShellGeometry.concentricRadius(outer: 20, inset: 8, minimum: 0), 12)
  }

  func testPageCornersSitInsideTheCardOutline() {
    // The page (and the video Picture-in-Picture window, which matches it) is 1 pt inside the card's outline.
    XCTAssertEqual(ShellGeometry.pageCornerRadius(windowCornerRadius: 16), 10)
    XCTAssertEqual(ShellGeometry.pageCornerRadius(windowCornerRadius: 26), 20)
    XCTAssertEqual(ShellGeometry.pageCornerRadius(windowCornerRadius: 10), 7, "the r8 card floor, less the outline")
  }

  func testFloatingHidden_B() {
    let g = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: false, sidebarVisible: false))
    XCTAssertEqual(g.mainHole.minX, 8)
    XCTAssertEqual(g.mainContent.minX, 8)
    XCTAssertNil(g.topBarLeftSegmentWidth)
  }

  func testFloatingRevealed_C_pageNotResized() {
    let g = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: false, sidebarVisible: true))
    XCTAssertEqual(g.mainHole.minX, 315, "hole shrinks behind the overlaying sidebar")
    XCTAssertEqual(g.mainContent.minX, 8, "…but the page keeps its frame")
    XCTAssertEqual(g.mainContent.width, 1440 - 16)
  }

  func testFocusMode_D_floatingTopBar() {
    let hidden = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: false, sidebarVisible: false,
                                     topBarDocked: false, topBarVisible: false))
    XCTAssertEqual(hidden.mainHole, CGRect(x: 8, y: 8, width: 1424, height: 884))
    let revealed = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: false, sidebarVisible: false,
                                       topBarDocked: false, topBarVisible: true))
    XCTAssertEqual(revealed.mainHole.minY, 48)
    XCTAssertEqual(revealed.mainContent.minY, 8, "revealed floating top bar overlays the page")
  }

  /// E. "Always show top bar" off, docked sidebar (report: hiding the top bar also took the stoplights and the
  /// sidebar header with it). Only the URL row fades; the header row stays over the sidebar, which keeps
  /// starting below it; the page starts at the top margin.
  func testAutoHiddenTopBar_E_hidesOnlyTheURLRow() {
    let g = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true,
                                topBarDocked: false, topBarVisible: false))
    XCTAssertTrue(g.showsTopBarLeftSegment, "stoplights, sidebar toggle, clean-up and search stay")
    XCTAssertEqual(g.topBarLeftSegmentWidth, 315)
    XCTAssertEqual(g.topBar, CGRect(x: 0, y: 0, width: 1440, height: 48))
    XCTAssertFalse(g.showsTopBarMainSegment, "URL row hidden")
    XCTAssertFalse(g.topBarOverlaysPage)
    XCTAssertEqual(g.sidebar, CGRect(x: 0, y: 48, width: 315, height: 852), "sidebar still starts below the header row")
    XCTAssertEqual(g.mainHole, CGRect(x: 315, y: 8, width: 1440 - 315 - 8, height: 900 - 16), "page starts at the top margin")
    XCTAssertEqual(g.mainContent, g.mainHole)
  }

  /// Every sidebar state × top bar state: what shows in the top bar strip, where the sidebar and the page start.
  func testTopBarVisibilityMatrix() {
    enum Sidebar: CaseIterable { case docked, floatingHidden, floatingRevealed }
    enum TopBar: CaseIterable { case docked, hidden, revealed }
    for sidebar in Sidebar.allCases {
      for topBar in TopBar.allCases {
        let g = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: sidebar == .docked,
                                    sidebarVisible: sidebar != .floatingHidden, topBarDocked: topBar == .docked,
                                    topBarVisible: topBar != .hidden))
        let label = "\(sidebar) sidebar, \(topBar) top bar"
        let sidebarShown = sidebar != .floatingHidden
        let barShown = topBar != .hidden
        XCTAssertEqual(g.showsTopBarMainSegment, barShown, "URL row — \(label)")
        XCTAssertEqual(g.showsTopBarLeftSegment, barShown || sidebarShown, "left segment — \(label)")
        XCTAssertEqual(g.topBarOverlaysPage, topBar == .revealed, "the band covers the page's top — \(label)")
        XCTAssertEqual(g.topBarLeftSegmentWidth, sidebarShown ? 315 : nil, "left segment width — \(label)")
        XCTAssertEqual(g.topBar, CGRect(x: 0, y: 0, width: 1440, height: 48), "strip always laid out — \(label)")
        XCTAssertEqual(g.sidebar.minY, 48, "sidebar below the strip — \(label)")
        XCTAssertEqual(g.mainHole.minY, barShown ? 48 : 8, "visible page top — \(label)")
        XCTAssertEqual(g.mainContent.minY, topBar == .docked ? 48 : 8, "page frame top (not resized by a floating bar) — \(label)")
        XCTAssertEqual(g.mainHole.minX, sidebarShown ? 315 : 8, "visible page left — \(label)")
        XCTAssertEqual(g.mainContent.minX, sidebar == .docked ? 315 : 8, "page frame left — \(label)")
        XCTAssertEqual(g.toolbarBand, barShown ? 40 : 0, "toolbar band — \(label)")
        XCTAssertEqual(g.mainCard, CGRect(x: g.mainHole.minX, y: 8, width: g.mainHole.width, height: 884),
                       "the card starts at the top margin, the band above the hole — \(label)")
      }
    }
  }

  /// Unified top bar (2026-09-29): the URL row sits on the page's own card. While the top bar shows, each card
  /// is its page hole plus a 40 pt toolbar band from the top margin; hidden, the card is the hole.
  func testCardsCarryTheToolbarBand() {
    let docked = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true))
    XCTAssertEqual(docked.mainCard, CGRect(x: 315, y: 8, width: 1440 - 315 - 8, height: 884))
    XCTAssertEqual(docked.toolbarBand, 40)
    XCTAssertEqual(docked.mainCard.minY + docked.toolbarBand, docked.mainHole.minY, "the band ends where the page begins")
    XCTAssertEqual(docked.mainHole.minY, 48, "the page itself doesn't move")

    let revealed = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: false, sidebarVisible: false,
                                       topBarDocked: false, topBarVisible: true))
    XCTAssertEqual(revealed.mainCard, CGRect(x: 8, y: 8, width: 1424, height: 884))
    XCTAssertEqual(revealed.toolbarBand, 40)
    XCTAssertEqual(revealed.mainContent.minY, 8, "a revealed floating bar's band covers the page's top")

    let hidden = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: false, sidebarVisible: false,
                                     topBarDocked: false, topBarVisible: false))
    XCTAssertEqual(hidden.toolbarBand, 0)
    XCTAssertEqual(hidden.mainCard, hidden.mainHole)

    let split = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true, rightPanelWidth: 400))
    XCTAssertEqual(split.sideCard, CGRect(x: 1040, y: 8, width: 392, height: 884), "the side card gets its own band")
    XCTAssertEqual(split.mainCard.maxX, 1440 - 400 - 8)

    let shifted = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true, topBarShift: 30))
    XCTAssertEqual(shifted.mainCard.minY, 38, "the band moves down with the strip")
    XCTAssertEqual(shifted.toolbarBand, 40)

    let edgeToEdge = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: false, sidebarVisible: false,
                                         topBarDocked: false, topBarVisible: true, edgeToEdge: true))
    XCTAssertEqual(edgeToEdge.mainCard.minY, 0)
    XCTAssertEqual(edgeToEdge.toolbarBand, 48, "no margin: the band is the whole strip")
  }

  func testHiddenTopBarWithMenuBarShift_stripAndSidebarShiftTogether() {
    let g = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true,
                                topBarDocked: false, topBarVisible: false, topBarShift: 52))
    XCTAssertEqual(g.topBar.minY, 52)
    XCTAssertEqual(g.sidebar.minY, 100)
    XCTAssertEqual(g.mainHole.minY, 8)
  }

  func testEdgeToEdge_F() {
    let g = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: false, sidebarVisible: false,
                                topBarDocked: false, topBarVisible: false, edgeToEdge: true))
    XCTAssertEqual(g.mainHole, CGRect(origin: .zero, size: size))
    XCTAssertEqual(g.cornerRadius, 0)
  }

  func testSplitScreen_H() {
    let g = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true, rightPanelWidth: 400))
    XCTAssertEqual(g.mainHole.maxX, 1440 - 400 - 8, "8 pt handle column between the cards")
    XCTAssertEqual(g.sideHole, CGRect(x: 1040, y: 48, width: 392, height: 844))
    XCTAssertEqual(g.handle, CGRect(x: 1034, y: g.mainHole.midY - 20, width: 4, height: 40))
  }

  func testSplitHoverOverlay_mainNotShrunk() {
    let g = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true, rightPanelWidth: 400,
                                rightPanelOverlay: true))
    XCTAssertEqual(g.mainHole.maxX, 1440 - 8)
    XCTAssertNotNil(g.sideHole)
  }

  func testMenuBarShift() {
    let g = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true, topBarShift: 30))
    XCTAssertEqual(g.topBar.minY, 30)
    XCTAssertEqual(g.mainHole.minY, 78)
  }
}
