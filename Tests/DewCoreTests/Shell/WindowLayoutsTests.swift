import XCTest
@testable import DewCore

/// Each window's own layout: the upgrade from the one layout every window shared, what a new window
/// starts with, and dropping the layouts of windows that are gone.
@MainActor
final class WindowLayoutsTests: ShellTestCase {
  private func layout(_ id: UUID) -> LayoutState {
    LayoutState(store: ShellLayoutStore(defaults: testDefaults, windowID: id))
  }

  private func panel(_ id: UUID) -> RightPanelState {
    RightPanelState(store: ShellLayoutStore(defaults: testDefaults, windowID: id), scheduler: scheduler)
  }

  /// The ids saved as the windows' list (what `BrowserWindows.prepareSavedWindows` writes), as the next launch reads them.
  private var savedList: [UUID?] = []

  /// A launch: the saved list's ids prepared, and the list saved again when they change. The shared layout's keys are
  /// still there when the new ids are saved.
  private func launch() -> [UUID] {
    WindowLayouts.prepare(savedIDs: savedList, in: testDefaults) { ids in
      XCTAssertNotNil(testDefaults.object(forKey: "showLeftPanel"), "the ids are saved before the shared keys go")
      savedList = ids
    }
  }

  /// A list saved before windows had ids: each window gets one and comes back with the shared layout, as it did before;
  /// a window that had an id keeps its own; the plain keys go.
  func testUpgradeGivesEverySavedWindowTheSharedLayout() {
    testDefaults.set(260.0, forKey: "leftPanelWidth")
    testDefaults.set(true, forKey: "showLeftPanel")
    testDefaults.set(false, forKey: "leftPanelFloatingEnabled")
    testDefaults.set(true, forKey: "showRightPanel")
    testDefaults.set(330.0, forKey: "rightPanelWidth")
    testDefaults.set("downloadManager", forKey: "sideViewType")

    savedList = [nil, nil]
    let ids = launch()

    XCTAssertEqual(ids.count, 2)
    XCTAssertNotEqual(ids[0], ids[1])
    for id in ids {
      XCTAssertEqual(layout(id).leftPanelWidth, 260)
      XCTAssertFalse(layout(id).leftPanelFloatingEnabled)
      XCTAssertTrue(panel(id).showing)
      XCTAssertEqual(panel(id).sideViewType, .downloadManager)
    }
    for key in WindowLayouts.legacyKeys { XCTAssertNil(testDefaults.object(forKey: key), "\(key) removed") }

    let kept = ids[0]
    layout(kept).leftPanelWidth = 0
    savedList = [kept]
    XCTAssertEqual(launch(), [kept], "an id that's saved stays")
    XCTAssertFalse(layout(kept).showLeftPanel, "and keeps its own layout")
  }

  /// No saved windows yet: the first window's id is saved at once with the shared layout, so a launch that ends without
  /// saving its windows (a crash) comes back to the same window and its layout, not the defaults.
  func testUpgradeWithoutSavedWindowsKeepsTheFirstWindowAcrossACrash() {
    testDefaults.set(false, forKey: "showLeftPanel")
    let first = launch()
    XCTAssertEqual(first.count, 1)
    XCTAssertEqual(savedList, [first[0]], "its id is saved")
    XCTAssertFalse(layout(first[0]).showLeftPanel, "with the shared layout")
    layout(first[0]).leftPanelFloatingEnabled = false
    layout(first[0]).leftPanelWidth = 250

    let afterCrash = launch()
    XCTAssertEqual(afterCrash, first, "the same window")
    XCTAssertTrue(layout(afterCrash[0]).showLeftPanel)
    XCTAssertEqual(layout(afterCrash[0]).leftPanelWidth, 250, "with the layout it had")
  }

  /// A new window takes the active window's sidebar and panel width and side view, the panel closed.
  func testANewWindowCopiesTheSidebarWithItsPanelClosed() {
    let (active, new) = (UUID(), UUID())
    let sidebar = layout(active)
    sidebar.leftPanelFloatingEnabled = false
    sidebar.leftPanelWidth = 230
    let side = panel(active)
    side.sideViewType = .downloadManager
    side.width = 310

    WindowLayouts.copyLayout(from: active, to: new, in: testDefaults)

    XCTAssertTrue(layout(new).showLeftPanel)
    XCTAssertFalse(layout(new).leftPanelFloatingEnabled)
    XCTAssertEqual(layout(new).leftPanelWidth, 230)
    XCTAssertFalse(panel(new).showing, "the panel starts closed")
    XCTAssertEqual(panel(new).savedWidth, 310)
    XCTAssertEqual(panel(new).sideViewType, .downloadManager)
    XCTAssertTrue(panel(active).showing, "the active window's stays open")
  }

  /// From a window in focus mode, the sidebar from before focus mode; from a small one, its "was docked", so a new window
  /// opened wide docks it again (per window).
  func testANewWindowTakesTheSidebarFromBeforeFocusModeAndASmallWindowsWasDocked() {
    let (focused, fromFocused) = (UUID(), UUID())
    let sidebar = layout(focused)
    sidebar.leftPanelFloatingEnabled = false
    AppFocusState(layout: sidebar, scheduler: scheduler).toggleFocusMode()
    WindowLayouts.copyLayout(from: focused, to: fromFocused, in: testDefaults)
    XCTAssertTrue(layout(fromFocused).showLeftPanel && !layout(fromFocused).leftPanelFloatingEnabled, "docked, as before focus mode")

    let (small, fromSmall) = (UUID(), UUID())
    let smallSidebar = layout(small)
    smallSidebar.leftPanelFloatingEnabled = false
    smallSidebar.updateWindowWidth(800)
    WindowLayouts.copyLayout(from: small, to: fromSmall, in: testDefaults)
    let opened = layout(fromSmall)
    opened.updateWindowWidth(1400)
    XCTAssertTrue(opened.showLeftPanel && !opened.leftPanelFloatingEnabled, "opened wide: docked again")
  }

  /// Per window: a small window's "was docked" is its own; another window's small mode doesn't touch it.
  func testASmallWindowsWasDockedIsItsOwn() {
    let (docked, floating) = (UUID(), UUID())
    let dockedSidebar = layout(docked)
    dockedSidebar.leftPanelFloatingEnabled = false
    dockedSidebar.updateWindowWidth(800)
    let floatingSidebar = layout(floating)
    floatingSidebar.leftPanelWidth = 0
    floatingSidebar.updateWindowWidth(800)

    let dockedAgain = layout(docked)
    let floatingAgain = layout(floating)
    dockedAgain.updateWindowWidth(1400)
    floatingAgain.updateWindowWidth(1400)
    XCTAssertTrue(dockedAgain.showLeftPanel && !dockedAgain.leftPanelFloatingEnabled, "the docked one docks again")
    XCTAssertTrue(!floatingAgain.showLeftPanel && floatingAgain.leftPanelFloatingEnabled, "the floating one stays floating")
  }

  /// Windows neither saved nor open lose their layouts; the others keep theirs.
  func testPruneKeepsOnlyTheGivenWindows() {
    let (kept, gone) = (UUID(), UUID())
    layout(kept).leftPanelWidth = 0
    layout(gone).leftPanelWidth = 0
    WindowLayouts.prune(keeping: [kept], in: testDefaults)
    XCTAssertEqual(WindowLayouts.savedIDs(in: testDefaults), [kept])
    XCTAssertFalse(layout(kept).showLeftPanel)
  }
}
