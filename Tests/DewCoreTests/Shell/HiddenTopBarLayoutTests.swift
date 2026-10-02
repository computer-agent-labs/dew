import XCTest
@testable import DewCore

/// "Always show top bar" off (`enableAutoHideTopbar`) and focus mode, from the layout state to the window regions
/// (`ShellGeometry.Input(layout:)`, what `RootView` lays out). Hiding the top bar hides only its URL row; the
/// stoplights / sidebar header stay over a visible sidebar.
@MainActor
final class HiddenTopBarLayoutTests: ShellTestCase {
  private let size = CGSize(width: 1440, height: 900)

  private func geometry(_ layout: LayoutState) -> ShellGeometry {
    ShellGeometry(ShellGeometry.Input(layout: layout, windowSize: size))
  }

  func testAlwaysShowTopBarOn_fullTopBar() {
    let layout = LayoutState(defaults: testDefaults, autoHideTopBar: false)
    let g = geometry(layout)
    XCTAssertTrue(g.showsTopBarLeftSegment)
    XCTAssertTrue(g.showsTopBarMainSegment)
    XCTAssertFalse(g.topBarOverlaysPage)
    XCTAssertEqual(g.mainHole.minY, 48)
  }

  func testAlwaysShowTopBarOff_dockedSidebar_keepsStoplightsAndSidebarHeader() {
    let layout = LayoutState(defaults: testDefaults, autoHideTopBar: true)
    XCTAssertTrue(layout.showLeftPanel)
    XCTAssertFalse(layout.leftPanelFloatingEnabled)
    let g = geometry(layout)
    XCTAssertTrue(g.showsTopBarLeftSegment, "stoplights, sidebar toggle, clean-up, search")
    XCTAssertEqual(g.topBarLeftSegmentWidth, layout.savedLeftPanelWidth)
    XCTAssertFalse(g.showsTopBarMainSegment, "URL row and its right-side buttons hidden")
    XCTAssertEqual(g.sidebar.minY, 48, "the sidebar keeps its header row")
    XCTAssertEqual(g.mainHole.minY, 8, "the page moves up to the top margin")
    XCTAssertEqual(g.mainContent.minY, 8)
  }

  func testTogglingThePreferenceAtRuntime() {
    let layout = LayoutState(defaults: testDefaults, autoHideTopBar: false)
    layout.autoHideTopBar = true  // Preferences › "Always show top bar" off (`setBoolPreference(.enableAutoHideTopbar)`)
    var g = geometry(layout)
    XCTAssertTrue(g.showsTopBarLeftSegment)
    XCTAssertFalse(g.showsTopBarMainSegment)
    XCTAssertEqual(g.sidebar.minY, 48)

    layout.autoHideTopBar = false
    g = geometry(layout)
    XCTAssertTrue(g.showsTopBarMainSegment)
    XCTAssertEqual(g.mainHole.minY, 48)
  }

  func testTopEdgeReveal_URLRowOverlaysThePage_sidebarDoesNotMove() {
    let layout = LayoutState(defaults: testDefaults, autoHideTopBar: true)
    let hidden = geometry(layout)
    layout.showTopBar = true  // EdgeRevealController: pointer at the top edge for 40 ms
    let revealed = geometry(layout)
    XCTAssertTrue(revealed.showsTopBarMainSegment)
    XCTAssertTrue(revealed.topBarOverlaysPage)
    XCTAssertEqual(revealed.mainHole.minY, 48, "the bar covers the page top…")
    XCTAssertEqual(revealed.mainContent, hidden.mainContent, "…without resizing the page")
    XCTAssertEqual(revealed.sidebar, hidden.sidebar, "the sidebar stays put")
    XCTAssertEqual(revealed.topBarLeftSegmentWidth, hidden.topBarLeftSegmentWidth, "the header doesn't move")
  }

  func testHiddenSidebar_nothingAtTheTopUntilRevealed() {
    let layout = LayoutState(defaults: testDefaults, autoHideTopBar: true)
    layout.toggleLeftPanel(focusMode: false)  // docked → hidden (floating)
    XCTAssertFalse(layout.showLeftPanel)
    var g = geometry(layout)
    XCTAssertFalse(g.showsTopBarLeftSegment, "the header lies inside the page hole and is masked out")
    XCTAssertFalse(g.showsTopBarMainSegment)
    XCTAssertEqual(g.mainHole, CGRect(x: 8, y: 8, width: 1424, height: 884))

    layout.showTopBar = true
    g = geometry(layout)
    XCTAssertTrue(g.showsTopBarLeftSegment, "revealed top bar has its stoplights")
    XCTAssertNil(g.topBarLeftSegmentWidth, "intrinsic width with the sidebar hidden")
    XCTAssertTrue(g.showsTopBarMainSegment)
  }

  /// The revealed floating sidebar is a panel over the page with its own header row (2026-10-02): the strip and
  /// the page card stay as they are with the sidebar hidden.
  func testFloatingSidebarRevealed_aPanelWithItsOwnHeader() {
    let layout = LayoutState(defaults: testDefaults, autoHideTopBar: true)
    layout.toggleLeftPanel(focusMode: false)
    let hidden = geometry(layout)
    layout.showLeftPanel = true  // left-edge hover reveal
    XCTAssertTrue(layout.leftPanelFloatingEnabled)
    let g = geometry(layout)
    XCTAssertEqual(g.sidebarPanel, CGRect(x: 4, y: 4, width: layout.savedLeftPanelWidth, height: 892))
    XCTAssertFalse(g.showsTopBarLeftSegment, "the panel's header, not the strip's")
    XCTAssertNil(g.topBarLeftSegmentWidth)
    XCTAssertFalse(g.showsTopBarMainSegment)
    XCTAssertEqual(g.sidebar.minY, 48)
    XCTAssertEqual(g.mainCard, hidden.mainCard, "the page doesn't move")
    XCTAssertEqual(g.mainHole.minX, 8)
    XCTAssertEqual(g.mainContent.minX, 8)
  }

  func testDragKeepsFloatingSidebarOpen_asThePanel() {
    let layout = LayoutState(defaults: testDefaults, autoHideTopBar: true)
    layout.toggleLeftPanel(focusMode: false)
    layout.isDraggingSidebarItem = true
    let g = geometry(layout)
    XCTAssertNotNil(g.sidebarPanel)
    XCTAssertFalse(g.showsTopBarLeftSegment)
    XCTAssertFalse(g.showsTopBarMainSegment)
  }

  /// Sidebar hidden, top bar shown (not focus mode): the panel covers the band's left end; the URL row stays put.
  func testFloatingSidebarRevealedOverAShownTopBar_URLRowDoesNotMove() {
    let layout = LayoutState(defaults: testDefaults)
    layout.toggleLeftPanel(focusMode: false)
    let hidden = geometry(layout)
    layout.showLeftPanel = true
    let g = geometry(layout)
    XCTAssertNotNil(g.sidebarPanel)
    XCTAssertTrue(g.showsTopBarLeftSegment)
    XCTAssertNil(g.topBarLeftSegmentWidth, "the left segment keeps its intrinsic width, so the URL row after it stays")
    XCTAssertTrue(g.sidebarPanelShown, "…and only its width: the panel has the controls (`TopBarView` hides the strip's)")
    XCTAssertEqual(g.mainCard, hidden.mainCard)
    XCTAssertEqual(g.toolbarBand, 40)
  }

  func testFocusMode_sameRules() {
    let layout = LayoutState(defaults: testDefaults)
    let focus = AppFocusState(layout: layout, scheduler: scheduler, shortcutModeProvider: { .preferWebsite })
    focus.toggleFocusMode()
    var g = geometry(layout)
    XCTAssertFalse(g.showsTopBarLeftSegment)
    XCTAssertFalse(g.showsTopBarMainSegment)
    XCTAssertEqual(g.mainHole.minY, 8)

    layout.showLeftPanel = true
    g = geometry(layout)
    XCTAssertNotNil(g.sidebarPanel, "revealed floating sidebar: the panel, with its stoplights")
    XCTAssertFalse(g.showsTopBarLeftSegment)
    XCTAssertFalse(g.showsTopBarMainSegment)
    XCTAssertEqual(g.sidebar.minY, 48)
    XCTAssertEqual(g.mainHole, CGRect(x: 8, y: 8, width: 1424, height: 884), "the page stays where it was")
  }
}
