import XCTest
@testable import DewCore

/// Window regions (1440×900 window, sidebar 315).
final class ShellGeometryTests: XCTestCase {
  private let size = CGSize(width: 1440, height: 900)

  /// Peek: a card over the page hole, in from its left, top and bottom, its buttons on its right.
  func testPeekCardIsCentredOverThePageWithItsButtonsOnTheRight() {
    let g = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true))
    let (card, buttons) = g.peek
    let page = ShellGeometry.peekShrunk(g.mainCard)
    XCTAssertEqual(page, g.mainCard.insetBy(dx: 8, dy: 8), "the page card behind shrinks by a gutter: the gutter doubles")
    XCTAssertEqual(card.minY, g.mainCard.minY, "the Peek is flush with the card as it was: a gutter from the window's top")
    XCTAssertEqual(card.maxY, g.mainCard.maxY, "and from its bottom")
    XCTAssertEqual(card.minX - page.minX, page.maxX - card.maxX, accuracy: 0.5, "an equal strip of the page on each side")
    XCTAssertEqual(card.width / page.width, 0.82, accuracy: 0.01, "its ratio to the page card behind it")
    XCTAssertEqual(buttons.minX, card.maxX + 8)
    XCTAssertLessThanOrEqual(buttons.maxX, page.maxX, "the column in the strip on the right")
    XCTAssertEqual(buttons.minY, card.minY + 8)
    XCTAssertEqual(buttons.height, 4 * 36 + 3 * 8)
    XCTAssertEqual(g.peekBlurred, [page], "only the page blurs, shrunk with it, not the sidebar")
    let split = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true, rightPanelWidth: 400))
    let side = try! XCTUnwrap(split.sideCard)
    XCTAssertEqual(split.peekBlurred, [ShellGeometry.peekShrunk(split.mainCard)],
                   "the split screen's side card isn't blurred in the root: its host blurs it, so the blur slides with it")
    let hover = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true, rightPanelWidth: 400,
                                    rightPanelOverlay: true))
    XCTAssertEqual(hover.peekBlurred.count, 2, "the hover-mode drop target, drawn in the root, is")
    let overSide = split.peek(over: side).card
    XCTAssertEqual(overSide.midX, side.midX, accuracy: 0.5, "a link from the split screen's page peeks over that page")
    XCTAssertEqual(overSide.minY, side.minY)
    let narrow = ShellGeometry(.init(windowSize: CGSize(width: 600, height: 500), sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true))
    let narrowPage = ShellGeometry.peekShrunk(narrow.mainCard)
    XCTAssertGreaterThanOrEqual(narrow.peek.card.minX - narrowPage.minX, 36 + 16, "a narrow page: strips still fit the buttons")
    XCTAssertLessThanOrEqual(narrow.peek.buttons.maxX, narrowPage.maxX + 0.01)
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

  /// Revealed from hidden, the floating sidebar comes out as a popover instead of moving
  /// the page.
  func testFloatingRevealed_C_aPanelOverThePage() {
    let hidden = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: false, sidebarVisible: false))
    let g = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: false, sidebarVisible: true))
    XCTAssertEqual(g.mainCard, hidden.mainCard, "the page card doesn't move")
    XCTAssertEqual(g.mainHole, hidden.mainHole, "…and isn't clipped")
    XCTAssertEqual(g.mainContent, hidden.mainContent)
    XCTAssertEqual(g.mainHole.minX, 8)
    XCTAssertEqual(g.sidebarPanel, CGRect(x: 4, y: 4, width: 315, height: 892), "4 pt in from the top, left and bottom edges")
    XCTAssertEqual(g.sidebar, CGRect(x: 4, y: 48, width: 315, height: 848), "the column below the panel's header, as docked")
    XCTAssertEqual(g.sidebarPanelCornerRadius, 15, "16 pt window − 4 pt inset + 3, the cards' rule")
    XCTAssertNil(g.topBarLeftSegmentWidth, "the top bar keeps its hidden-sidebar layout: the panel has its own header")
    XCTAssertEqual(g.showsTopBarLeftSegment, hidden.showsTopBarLeftSegment)
    XCTAssertEqual(g.showsTopBarMainSegment, hidden.showsTopBarMainSegment)
    XCTAssertEqual(hidden.sidebarPanel, g.sidebarPanel, "laid out while hidden too (moved past the window's edge)")
    XCTAssertTrue(g.sidebarPanelShown)
    XCTAssertFalse(hidden.sidebarPanelShown)
  }

  /// Both placements are laid out whichever is current: hidden, the sidebar keeps drawing the one it had on screen
  /// (a docked column slides out as the column), and a lock morphs one into the other.
  func testBothPlacementsAreLaidOut() {
    for docked in [true, false] {
      for visible in [true, false] {
        let g = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: docked, sidebarVisible: visible))
        XCTAssertEqual(g.dockedSidebarColumn, CGRect(x: 0, y: 48, width: 315, height: 852))
        XCTAssertEqual(g.floatingSidebarPanel, CGRect(x: 4, y: 4, width: 315, height: 892))
        XCTAssertEqual(g.floatingSidebarColumn, CGRect(x: 4, y: 48, width: 315, height: 848))
        XCTAssertEqual(g.sidebar, docked ? g.dockedSidebarColumn : g.floatingSidebarColumn)
        XCTAssertEqual(g.sidebarPanelShown, !docked && visible)
      }
    }
    XCTAssertEqual(ShellGeometry.floatingSidebarPanelMaxX(sidebarWidth: 315), 319, "the edge hover's panel test")
  }

  func testFloatingPanel_followsTheWindowAndTheStrip() {
    let docked = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true))
    XCTAssertNil(docked.sidebarPanel, "a docked sidebar has no panel")
    XCTAssertEqual(docked.sidebar, CGRect(x: 0, y: 48, width: 315, height: 852))

    let narrow = ShellGeometry(.init(windowSize: size, sidebarWidth: 240, sidebarDocked: false, sidebarVisible: true,
                                     topBarDocked: false, topBarVisible: false))
    XCTAssertEqual(narrow.sidebarPanel, CGRect(x: 4, y: 4, width: 240, height: 892), "the saved width; focus mode alike")
    XCTAssertEqual(narrow.mainHole, CGRect(x: 8, y: 8, width: 1424, height: 884))

    let edgeToEdge = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: false, sidebarVisible: true,
                                         topBarDocked: false, topBarVisible: false, edgeToEdge: true))
    XCTAssertEqual(edgeToEdge.sidebarPanel, CGRect(x: 4, y: 4, width: 315, height: 892), "full screen + focus mode: it still floats")
    XCTAssertEqual(edgeToEdge.sidebarPanelCornerRadius, 15)
    XCTAssertEqual(edgeToEdge.mainHole, CGRect(origin: .zero, size: size))

    let shifted = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: false, sidebarVisible: true,
                                      topBarDocked: false, topBarVisible: true, topBarShift: 52))
    XCTAssertEqual(shifted.sidebarPanel, CGRect(x: 4, y: 56, width: 315, height: 900 - 52 - 8), "below the menu bar, like the strip")
    XCTAssertEqual(shifted.sidebar.minY, 100)
    XCTAssertEqual(shifted.sidebar.maxY, shifted.sidebarPanel?.maxY)

    let oldWindow = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: false, sidebarVisible: true,
                                        windowCornerRadius: 10))
    XCTAssertEqual(oldWindow.sidebarPanelCornerRadius, 9, "macOS 15 window (10 pt): 10 − 4 + 3")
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
        let barShown = topBar != .hidden
        let docked = sidebar == .docked
        XCTAssertEqual(g.showsTopBarMainSegment, barShown, "URL row — \(label)")
        XCTAssertEqual(g.showsTopBarLeftSegment, barShown || docked, "left segment (the floating panel has its own) — \(label)")
        XCTAssertEqual(g.topBarOverlaysPage, topBar == .revealed, "the band covers the page's top — \(label)")
        XCTAssertEqual(g.topBarLeftSegmentWidth, docked ? 315 : nil, "left segment width — \(label)")
        XCTAssertEqual(g.topBar, CGRect(x: 0, y: 0, width: 1440, height: 48), "strip always laid out — \(label)")
        XCTAssertEqual(g.sidebar.minY, 48, "sidebar below the strip — \(label)")
        XCTAssertEqual(g.sidebarPanel != nil, !docked, "floating panel, shown or hidden — \(label)")
        XCTAssertEqual(g.mainHole.minY, barShown ? 48 : 8, "visible page top — \(label)")
        XCTAssertEqual(g.mainContent.minY, topBar == .docked ? 48 : 8, "page frame top (not resized by a floating bar) — \(label)")
        XCTAssertEqual(g.mainHole.minX, docked ? 315 : 8, "visible page left (a floating panel lies over it) — \(label)")
        XCTAssertEqual(g.mainContent.minX, sidebar == .docked ? 315 : 8, "page frame left — \(label)")
        XCTAssertEqual(g.mainHole.maxX, 1440 - 8, "visible page right, at the margin — \(label)")
        XCTAssertEqual(g.mainHole.maxY, 900 - 8, "visible page bottom, at the margin — \(label)")
        XCTAssertEqual(g.mainContent.maxX, g.mainHole.maxX, "page frame right — \(label)")
        XCTAssertEqual(g.mainContent.maxY, g.mainHole.maxY, "page frame bottom — \(label)")
        XCTAssertEqual(g.handle.minX, 1440 - 8 + 2, "the handle in the right margin's gutter with the split closed — \(label)")
        XCTAssertEqual(g.toolbarBand, barShown ? 40 : 0, "toolbar band — \(label)")
        XCTAssertEqual(g.mainCard, CGRect(x: g.mainHole.minX, y: 8, width: g.mainHole.width, height: 884),
                       "the card starts at the top margin, the band above the hole — \(label)")
      }
    }
  }

  /// Unified top bar: the URL row sits on the page's own card. While the top bar shows, each card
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

  /// A docked top bar under a full-screen menu bar takes the sidebar and the cards down with it, their sizes kept: the page
  /// doesn't resize each time the menu bar shows, and the menu bar never covers the docked bar.
  func testMenuBarShift_dockedBarSlidesEverythingDownUnresized() {
    for sidebarDocked in [true, false] {
      let input = ShellGeometry.Input(windowSize: size, sidebarWidth: 315, sidebarDocked: sidebarDocked, sidebarVisible: true,
                                      rightPanelWidth: 400)
      var shiftedInput = input
      shiftedInput.topBarShift = 30
      let still = ShellGeometry(input), shifted = ShellGeometry(shiftedInput)
      let pairs: [(String, CGRect?, CGRect?)] = [
        ("main card", still.mainCard, shifted.mainCard), ("main content", still.mainContent, shifted.mainContent),
        ("main hole", still.mainHole, shifted.mainHole), ("side card", still.sideCard, shifted.sideCard),
        ("side content", still.sideContent, shifted.sideContent), ("sidebar", still.sidebar, shifted.sidebar),
        ("sidebar panel", still.sidebarPanel, shifted.sidebarPanel), ("handle", still.handle, shifted.handle),
      ]
      for (name, a, b) in pairs {
        XCTAssertEqual(a?.offsetBy(dx: 0, dy: 30), b, "\(name), sidebar docked \(sidebarDocked)")
      }
    }
  }

  func testSideCardNeverCoversTheDockedSidebar() {
    // A width that doesn't fit (an 810 pt panel in a 1020 pt window): the side card stops at the main card's edge.
    let window = CGSize(width: 1020, height: 879)
    let g = ShellGeometry(.init(windowSize: window, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true, rightPanelWidth: 810))
    XCTAssertEqual(g.mainCard.minX, 315)
    XCTAssertEqual(g.mainCard.width, 0)
    XCTAssertEqual(g.sideCard?.minX, 315 + ShellGeometry.handleColumn)
    XCTAssertEqual(g.handle.minX, 315 + 2)
    // That 0-wide card's page, clip and Peek stay where the card is: as `insetBy`'s `CGRect.null` (an infinite origin)
    // they put the page at x = −∞, and its engine window's frame threw (the app ended, window dragged to its smallest).
    let (clip, page) = ShellGeometry.cardClip(card: g.mainCard, content: g.mainContent, inset: ShellGeometry.cardOutlineInset)
    let peek = g.peek
    for (name, rect) in [("clip", clip), ("page", page), ("peek page", ShellGeometry.peekShrunk(g.mainCard)), ("peek", peek.card),
                         ("peek buttons", peek.buttons)] {
      XCTAssertTrue([rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite), "\(name): \(rect)")
      XCTAssertEqual(rect.width, name == "peek buttons" ? ShellGeometry.peekButtonSize.width : 0, "\(name): \(rect)")
    }
    XCTAssertEqual(clip.minX, 315, "on the card's line, not off at infinity")
    XCTAssertEqual(page.minX, ShellGeometry.cardOutlineInset, "the outline's inset in from the clip's left edge, as always")

    let fits = ShellGeometry(.init(windowSize: window, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true, rightPanelWidth: 459))
    XCTAssertEqual(fits.sideCard?.minX, 1020 - 459, "a width that fits is untouched")
  }

  /// A sidebar on the right (`SidebarPlacement.right`) is the left one's mirror image: the column, the floating panel and
  /// the page card, docked, floating and hidden; the strip's left segment is the stoplights alone and the sidebar's
  /// buttons head its docked column.
  func testRightSidebar_mirrorsTheLeft() {
    func mirror(_ r: CGRect) -> CGRect { CGRect(x: size.width - r.maxX, y: r.minY, width: r.width, height: r.height) }
    for (docked, visible) in [(true, true), (true, false), (false, true), (false, false)] {
      let left = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: docked, sidebarVisible: visible))
      let right = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: docked, sidebarVisible: visible,
                                      sidebarOnRight: true))
      let state = "docked \(docked), visible \(visible)"
      XCTAssertEqual(right.dockedSidebarColumn, mirror(left.dockedSidebarColumn), state)
      XCTAssertEqual(right.floatingSidebarPanel, mirror(left.floatingSidebarPanel), state)
      XCTAssertEqual(right.floatingSidebarColumn, mirror(left.floatingSidebarColumn), state)
      XCTAssertEqual(right.mainCard, mirror(left.mainCard), state)
      XCTAssertEqual(right.mainHole, mirror(left.mainHole), state)
      XCTAssertEqual(right.sidebarPanelShown, left.sidebarPanelShown, state)
      XCTAssertNil(right.topBarLeftSegmentWidth, "\(state): the stoplights alone, on the main card's band")
      XCTAssertEqual(right.topBarSidebarSegmentWidth, docked && visible ? 315 : nil, state)
      XCTAssertEqual(right.showsTopBarSidebarSegment, docked && visible, state)
      XCTAssertEqual(right.cardsMaxX, docked && visible ? 1440 - 315 + 8 : 1440, state)
    }
    XCTAssertEqual(ShellGeometry.inFromSidebarEdge(1439, windowWidth: 1440, sidebarOnRight: true), 1, "the right edge's reveal")
    XCTAssertTrue(ShellGeometry.isOverFloatingSidebar(1440 - 319, windowWidth: 1440, sidebarWidth: 315, sidebarOnRight: true))
    XCTAssertFalse(ShellGeometry.isOverFloatingSidebar(1440 - 320, windowWidth: 1440, sidebarWidth: 315, sidebarOnRight: true))
    XCTAssertFalse(ShellGeometry.isOverFloatingSidebar(1439, windowWidth: 1440, sidebarWidth: 315, sidebarOnRight: false))
  }

  /// Split screen with the sidebar on the right: page, handle, side page, then the docked column; the side card never
  /// covers the column, even for a width that doesn't fit; hidden, the side card goes to the window's edge again.
  func testRightSidebar_splitScreenSitsBetweenThePageAndTheSidebar() {
    let g = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true, rightPanelWidth: 400,
                                sidebarOnRight: true))
    XCTAssertEqual(g.mainHole.minX, 8)
    XCTAssertEqual(g.sideCard?.maxX, 1440 - 315, "ends where the column starts")
    XCTAssertEqual(g.sideHole, CGRect(x: 1440 - 315 + 8 - 400, y: 48, width: 392, height: 844))
    XCTAssertEqual(g.mainHole.maxX, (g.sideHole?.minX ?? 0) - ShellGeometry.handleColumn)
    XCTAssertEqual(g.handle.minX, g.mainHole.maxX + 2)

    let tooWide = ShellGeometry(.init(windowSize: CGSize(width: 1020, height: 879), sidebarWidth: 315, sidebarDocked: true,
                                      sidebarVisible: true, rightPanelWidth: 810, sidebarOnRight: true))
    XCTAssertEqual(tooWide.sideCard?.maxX, 1020 - 315)
    XCTAssertEqual(tooWide.mainCard.width, 0)
    XCTAssertEqual(tooWide.sideCard?.minX, 8 + ShellGeometry.handleColumn)

    let hidden = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: false, sidebarVisible: false,
                                     rightPanelWidth: 400, sidebarOnRight: true))
    XCTAssertEqual(hidden.sideHole, CGRect(x: 1040, y: 48, width: 392, height: 844), "as with the sidebar on the left")
  }

  /// The docked column's resize edge: on the left, across the column's edge; on the
  /// right inside the column's gap, over none of the page, and never over the split screen's handle, which waits in that
  /// gap while the panel is closed.
  func testResizeEdgeLeavesThePageAndTheSplitHandleAlone() {
    let left = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true))
    XCTAssertEqual(left.sidebarResizeEdge, CGRect(x: 311, y: 48, width: 8, height: 852))
    XCTAssertEqual(left.sidebarResizeHitAreas, [CGRect(x: 311, y: 48, width: 8, height: 852)], "nothing in its way")

    let right = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true, sidebarOnRight: true))
    let areas = right.sidebarResizeHitAreas
    XCTAssertEqual(areas.count, 2, "split around the closed handle's band")
    for area in areas {
      XCTAssertFalse(area.intersects(right.handle.insetBy(dx: 0, dy: -5)), "\(area) over the handle \(right.handle)")
      XCTAssertGreaterThanOrEqual(area.minX, right.mainCard.maxX, "\(area): none of the page (its scrollbar)")
      XCTAssertGreaterThanOrEqual(area.minX, right.dockedSidebarColumn.minX)
    }

    let split = ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: true, sidebarVisible: true, rightPanelWidth: 400,
                                    sidebarOnRight: true))
    XCTAssertEqual(split.sidebarResizeHitAreas.count, 1, "the handle is between the pages then")
    XCTAssertNil(ShellGeometry(.init(windowSize: size, sidebarWidth: 315, sidebarDocked: false, sidebarVisible: true)).sidebarResizeEdge,
                 "a floating panel has none")
  }
}
