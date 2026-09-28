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

  func testFloatingSidebarRevealed_headerComesWithIt() {
    let layout = LayoutState(defaults: testDefaults, autoHideTopBar: true)
    layout.toggleLeftPanel(focusMode: false)
    layout.showLeftPanel = true  // left-edge hover reveal
    XCTAssertTrue(layout.leftPanelFloatingEnabled)
    let g = geometry(layout)
    XCTAssertTrue(g.showsTopBarLeftSegment)
    XCTAssertEqual(g.topBarLeftSegmentWidth, layout.savedLeftPanelWidth)
    XCTAssertFalse(g.showsTopBarMainSegment)
    XCTAssertEqual(g.sidebar.minY, 48)
    XCTAssertEqual(g.mainHole.minX, layout.savedLeftPanelWidth)
    XCTAssertEqual(g.mainContent.minX, 8, "the floating sidebar overlays the page")
  }

  func testDragKeepsFloatingSidebarOpen_headerShowsToo() {
    let layout = LayoutState(defaults: testDefaults, autoHideTopBar: true)
    layout.toggleLeftPanel(focusMode: false)
    layout.isDraggingSidebarItem = true
    let g = geometry(layout)
    XCTAssertTrue(g.showsTopBarLeftSegment)
    XCTAssertFalse(g.showsTopBarMainSegment)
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
    XCTAssertTrue(g.showsTopBarLeftSegment, "revealed floating sidebar comes with its stoplights")
    XCTAssertFalse(g.showsTopBarMainSegment)
    XCTAssertEqual(g.sidebar.minY, 48)
  }
}
