import Observation
import XCTest
@testable import DewCore

/// `LayoutState` tests, plus toggle / rubber band /
/// keep-open / persistence / top-bar shift tests.
@MainActor
final class LayoutStateTests: ShellTestCase {
  private func makeLayout(autoHideTopBar: Bool = false) -> LayoutState {
    LayoutState(defaults: testDefaults, autoHideTopBar: autoHideTopBar)
  }

  // MARK: - Width clamping

  func testWidthAboveMaxIsClamped() {
    let state = makeLayout()
    state.leftPanelWidth = LayoutState.maxLeftPanelWidth + 100
    XCTAssertEqual(state.leftPanelWidth, LayoutState.maxLeftPanelWidth)
  }

  func testWidthAtMaxIsAccepted() {
    let state = makeLayout()
    state.leftPanelWidth = LayoutState.maxLeftPanelWidth
    XCTAssertEqual(state.leftPanelWidth, LayoutState.maxLeftPanelWidth)
  }

  func testWidthAtMinIsAccepted() {
    let state = makeLayout()
    state.leftPanelWidth = LayoutState.minLeftPanelWidth
    XCTAssertEqual(state.leftPanelWidth, LayoutState.minLeftPanelWidth)
    // Letting go of a resize drag at 180 pt keeps the sidebar open there; 179 pt hides it.
    state.leftPanelWidth = 180
    XCTAssertEqual(state.leftPanelWidth, 180)
    state.leftPanelWidth = 179
    XCTAssertEqual(state.leftPanelWidth, 0)
  }

  /// The walkthrough is always complete in Dew.
  func testWidthBelowMinWithCompletedWalkthroughBecomesZero() {
    let state = makeLayout()
    state.leftPanelWidth = LayoutState.minLeftPanelWidth - 1
    XCTAssertEqual(state.leftPanelWidth, 0)
  }

  func testWidthBelowMinSetsFloatingEnabled() {
    let state = makeLayout()
    state.leftPanelFloatingEnabled = false
    state.leftPanelWidth = LayoutState.minLeftPanelWidth - 1
    XCTAssertTrue(state.leftPanelFloatingEnabled)
  }

  // MARK: - showLeftPanel derived property

  func testShowLeftPanelTrueAtMinWidth() {
    let state = makeLayout()
    state.leftPanelWidth = LayoutState.minLeftPanelWidth
    XCTAssertTrue(state.showLeftPanel)
  }

  func testShowLeftPanelFalseWhenWidthZero() {
    let state = makeLayout()
    state.leftPanelWidth = 0
    XCTAssertFalse(state.showLeftPanel)
  }

  func testShowLeftPanelFalseJustBelowMin() {
    let state = makeLayout()
    state.leftPanelWidth = LayoutState.minLeftPanelWidth - 1
    XCTAssertFalse(state.showLeftPanel)
  }

  // MARK: - isSmallWindow panel state caching

  func testIsSmallWindowHidesPanelAndEnablesFloating() {
    let state = makeLayout()
    state.leftPanelFloatingEnabled = false
    state.leftPanelWidth = LayoutState.minLeftPanelWidth

    state.isSmallWindow = true

    XCTAssertFalse(state.showLeftPanel, "panel should hide in small window mode")
    XCTAssertTrue(state.leftPanelFloatingEnabled, "floating should be enabled in small window mode")
  }

  func testIsSmallWindowRestoresPanelState() {
    let state = makeLayout()
    state.leftPanelFloatingEnabled = false
    state.leftPanelWidth = LayoutState.minLeftPanelWidth

    state.isSmallWindow = true
    state.isSmallWindow = false

    XCTAssertTrue(state.showLeftPanel, "panel should be restored after leaving small window mode")
    XCTAssertFalse(state.leftPanelFloatingEnabled, "floating should be disabled after restore")
  }

  func testIsSmallWindowDoesNotRestorePanel_ifPanelWasAlreadyHidden() {
    let state = makeLayout()
    state.leftPanelWidth = 0

    state.isSmallWindow = true
    state.isSmallWindow = false

    XCTAssertFalse(state.showLeftPanel)
  }

  func testIsSmallWindowIdempotent() {
    let state = makeLayout()
    state.leftPanelFloatingEnabled = false
    state.leftPanelWidth = LayoutState.minLeftPanelWidth

    state.isSmallWindow = true
    state.isSmallWindow = true

    XCTAssertFalse(state.showLeftPanel)
    XCTAssertTrue(state.leftPanelFloatingEnabled)
  }

  // MARK: - showLeftPanelCached

  func testShowLeftPanelCachedIsNilInitially() {
    let state = makeLayout()
    XCTAssertNil(state.showLeftPanelCached)
  }

  func testShowLeftPanelCachedIsNilAfterRestoringFromSmallWindow() {
    let state = makeLayout()
    state.leftPanelFloatingEnabled = false
    state.leftPanelWidth = LayoutState.minLeftPanelWidth

    state.isSmallWindow = true
    state.isSmallWindow = false

    XCTAssertNil(state.showLeftPanelCached, "cache should be cleared after restore")
  }

  // MARK: - showLeftPanel setter

  func testSetShowLeftPanelFalseZeroesWidth() {
    let state = makeLayout()
    state.leftPanelWidth = LayoutState.minLeftPanelWidth
    XCTAssertTrue(state.showLeftPanel)

    state.showLeftPanel = false

    XCTAssertEqual(state.leftPanelWidth, 0)
    XCTAssertFalse(state.showLeftPanel)
  }

  func testSetShowLeftPanelTrueRestoresWidth() {
    let state = makeLayout()
    state.leftPanelWidth = 0

    state.showLeftPanel = true

    XCTAssertTrue(state.showLeftPanel)
    XCTAssertGreaterThanOrEqual(state.leftPanelWidth, LayoutState.minLeftPanelWidth)
  }

  func testSetShowLeftPanelSameValueIsNoOp() {
    let state = makeLayout()
    state.leftPanelWidth = LayoutState.minLeftPanelWidth
    let widthBefore = state.leftPanelWidth

    state.showLeftPanel = true

    XCTAssertEqual(state.leftPanelWidth, widthBefore)
  }

  // MARK: - leftPanelFloatingEnabled persistence

  func testLeftPanelFloatingEnabledPersistsToUserDefaults() {
    let state = makeLayout()
    state.leftPanelFloatingEnabled = true
    XCTAssertTrue(testDefaults.bool(forKey: "leftPanelFloatingEnabled"))

    state.leftPanelFloatingEnabled = false
    XCTAssertFalse(testDefaults.bool(forKey: "leftPanelFloatingEnabled"))
  }

  // MARK: - recalculateCurrentShowTopBar

  /// A layout linked to a fresh AppFocusState (old: LayoutState + AppFocusState + SideViewState).
  private func makeIsolatedLayout() -> (layout: LayoutState, focus: AppFocusState) {
    let layout = makeLayout()
    let focus = AppFocusState(layout: layout, scheduler: scheduler)
    return (layout, focus)
  }

  func testCurrentShowTopBarAlwaysTrueWhenTopBarNotFloating() {
    let (layout, _) = makeIsolatedLayout()

    layout.showTopBar = false
    XCTAssertTrue(layout.currentShowTopBar, "should be true regardless of showTopBar when not floating")

    layout.showTopBar = true
    XCTAssertTrue(layout.currentShowTopBar)
  }

  func testCurrentShowTopBarFalseWhenFloatingAndShowTopBarOff() {
    let (layout, focus) = makeIsolatedLayout()
    focus.setFocusMode(true)
    XCTAssertFalse(layout.currentShowTopBar)
  }

  func testCurrentShowTopBarTrueWhenFloatingAndShowTopBarOn() {
    let (layout, focus) = makeIsolatedLayout()
    focus.setFocusMode(true)
    layout.showTopBar = true
    XCTAssertTrue(layout.currentShowTopBar)
  }

  func testCurrentShowTopBarTrueWhenTranslatorPopoverVisible() {
    let (layout, focus) = makeIsolatedLayout()
    focus.setFocusMode(true)
    layout.showingTranslatorPopover = true
    XCTAssertTrue(layout.currentShowTopBar)
  }

  /// "Customize Buttons": a floating top bar (focus mode) stays shown while the bars are customized.
  func testCurrentShowTopBarTrueWhileCustomizingButtons() {
    let (layout, focus) = makeIsolatedLayout()
    focus.setFocusMode(true)
    XCTAssertFalse(layout.currentShowTopBar)
    layout.customizingButtons = true
    XCTAssertTrue(layout.currentShowTopBar)
    layout.customizingButtons = false
    XCTAssertFalse(layout.currentShowTopBar)
  }

  func testRecalculateIsIdempotentWhenValueUnchanged() {
    let (layout, focus) = makeIsolatedLayout()
    focus.setFocusMode(true)
    XCTAssertFalse(layout.currentShowTopBar)

    let changed = ShellChangeFlag()
    withObservationTracking {
      _ = layout.currentShowTopBar
    } onChange: {
      changed.fired = true
    }
    layout.recalculateCurrentShowTopBar()

    XCTAssertFalse(layout.currentShowTopBar)
    XCTAssertFalse(changed.fired, "recalculating an unchanged value must not notify observers")
  }

  // MARK: - New: top bar inputs

  func testAutoHideTopBarMakesTopBarFloatingAndHidden() {
    let layout = makeLayout(autoHideTopBar: true)
    XCTAssertTrue(layout.topBarFloating)
    XCTAssertFalse(layout.currentShowTopBar)

    layout.showTopBar = true
    XCTAssertTrue(layout.currentShowTopBar)

    layout.showTopBar = false
    layout.autoHideTopBar = false
    XCTAssertFalse(layout.topBarFloating)
    XCTAssertTrue(layout.currentShowTopBar)
  }

  /// With the sidebar at the top the bar goes with it, whatever "Always show top bar"
  /// says: docked, both stay; hidden, both go; a reveal that brought the bar doesn't keep it past the next hide; back on
  /// the left, the setting rules again.
  func testTopStripTakesTheTopBarWithIt() {
    for autoHide in [false, true] {
      let layout = makeLayout(autoHideTopBar: autoHide)
      layout.sidebarPlacement = .top
      layout.leftPanelFloatingEnabled = false
      layout.showLeftPanel = true
      XCTAssertFalse(layout.topBarFloating, "docked, auto-hide \(autoHide)")
      XCTAssertTrue(layout.currentShowTopBar, "docked, auto-hide \(autoHide)")

      layout.toggleLeftPanel(focusMode: false)
      XCTAssertTrue(layout.leftPanelFloatingEnabled)
      XCTAssertTrue(layout.topBarFloating, "hidden, auto-hide \(autoHide)")
      XCTAssertFalse(layout.currentShowTopBar, "hidden, auto-hide \(autoHide)")

      // The top edge's reveal brings both; the toggle docks them; hiding again takes the bar too.
      layout.showLeftPanel = true
      layout.showTopBar = true
      layout.toggleLeftPanel(focusMode: false)
      XCTAssertTrue(layout.currentShowTopBar, "docked from a reveal, auto-hide \(autoHide)")
      layout.toggleLeftPanel(focusMode: false)
      XCTAssertFalse(layout.currentShowTopBar, "hidden after a reveal, auto-hide \(autoHide)")

      // Moved to the left from docked after a reveal: the setting rules, not the reveal's hold.
      layout.showLeftPanel = true
      layout.showTopBar = true
      layout.toggleLeftPanel(focusMode: false)
      layout.sidebarPlacement = .left
      XCTAssertEqual(layout.topBarFloating, autoHide, "left, auto-hide \(autoHide)")
      XCTAssertEqual(layout.currentShowTopBar, !autoHide, "left, auto-hide \(autoHide)")
    }
  }

  func testShiftTopBarAmount() {
    let layout = makeLayout()
    XCTAssertEqual(layout.shiftTopBarAmount(hasNotch: true), 0)
    XCTAssertEqual(layout.shiftTopBarAmount(hasNotch: false), 0)

    layout.shiftTopBar = true
    XCTAssertEqual(layout.shiftTopBarAmount(hasNotch: true), 30)
    XCTAssertEqual(layout.shiftTopBarAmount(hasNotch: false), 52)
  }

  // MARK: - New: toggleLeftPanel

  private func assertDocked(_ layout: LayoutState, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertFalse(layout.leftPanelFloatingEnabled, "expected A (docked)", file: file, line: line)
    XCTAssertTrue(layout.showLeftPanel, "expected A (docked)", file: file, line: line)
  }

  private func assertFloatingHidden(_ layout: LayoutState, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(layout.leftPanelFloatingEnabled, "expected B (floating, hidden)", file: file, line: line)
    XCTAssertEqual(layout.leftPanelWidth, 0, "expected B (floating, hidden)", file: file, line: line)
  }

  private func assertFloatingShown(_ layout: LayoutState, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(layout.leftPanelFloatingEnabled, "expected C (floating, shown)", file: file, line: line)
    XCTAssertEqual(layout.leftPanelWidth, layout.savedLeftPanelWidth, "expected C (floating, shown)", file: file, line: line)
  }

  func testToggleLeftPanel_dockedGoesToFloatingHidden() {
    let layout = makeLayout()
    assertDocked(layout)

    layout.toggleLeftPanel(focusMode: false)

    assertFloatingHidden(layout)
  }

  func testToggleLeftPanel_floatingHiddenDocks() {
    let layout = makeLayout()
    layout.showLeftPanel = false
    assertFloatingHidden(layout)

    layout.toggleLeftPanel(focusMode: false)

    assertDocked(layout)
  }

  func testToggleLeftPanel_floatingShownDocks() {
    let layout = makeLayout()
    layout.showLeftPanel = false
    layout.showLeftPanel = true // hover reveal
    assertFloatingShown(layout)

    layout.toggleLeftPanel(focusMode: false)

    assertDocked(layout)
  }

  func testToggleLeftPanel_inFocusModeTogglesFloatingOnly() {
    let layout = makeLayout()
    layout.showLeftPanel = false
    assertFloatingHidden(layout)

    layout.toggleLeftPanel(focusMode: true)
    assertFloatingShown(layout)

    layout.toggleLeftPanel(focusMode: true)
    assertFloatingHidden(layout)
  }

  func testToggleLeftPanel_inSmallWindowTogglesFloatingOnly() {
    let layout = makeLayout()
    layout.isSmallWindow = true
    assertFloatingHidden(layout)

    layout.toggleLeftPanel(focusMode: false)
    assertFloatingShown(layout)

    layout.toggleLeftPanel(focusMode: false)
    assertFloatingHidden(layout)
  }

  /// The tour's end and setup's end with no tour: hidden or over the page, it docks; a small window keeps it floating.
  func testShowDocked_docksHiddenAndFloatingShown_notInSmallWindow() {
    let layout = makeLayout()
    layout.showLeftPanel = false
    layout.showDocked()
    assertDocked(layout)

    layout.showLeftPanel = false
    layout.showLeftPanel = true
    assertFloatingShown(layout)
    layout.showDocked()
    assertDocked(layout)

    layout.isSmallWindow = true
    layout.showDocked()
    assertFloatingHidden(layout)
  }

  func testUpdateWindowWidthDrivesSmallWindow() {
    let layout = makeLayout()
    layout.updateWindowWidth(999)
    XCTAssertTrue(layout.isSmallWindow)
    assertFloatingHidden(layout)

    layout.updateWindowWidth(1000)
    XCTAssertFalse(layout.isSmallWindow)
    assertDocked(layout)
  }

  // MARK: - New: rubber band and effective width

  func testRubberBandedWidth() {
    XCTAssertEqual(LayoutState.rubberBandedWidth(-30), 0, "dragging past the window edge stops the sidebar at zero width")
    XCTAssertEqual(LayoutState.rubberBandedWidth(300), 300)
    XCTAssertEqual(LayoutState.rubberBandedWidth(350), 350)
    XCTAssertEqual(LayoutState.rubberBandedWidth(359), 353, accuracy: 0.0001)
    XCTAssertEqual(LayoutState.rubberBandedWidth(450), 360, accuracy: 0.0001)
    XCTAssertEqual(LayoutState.rubberBandedWidth(500, limit: 400), 410, accuracy: 0.0001)
  }

  func testEffectiveWidthDuringDragRubberBands() {
    let layout = makeLayout()
    layout.leftPanelWidth = 340
    XCTAssertEqual(layout.effectiveLeftPanelWidth(dragOffset: 5), 345)
    XCTAssertEqual(layout.effectiveLeftPanelWidth(dragOffset: 26), 354, accuracy: 0.0001)
    XCTAssertEqual(layout.effectiveLeftPanelWidth(dragOffset: -400), 0)
  }

  func testFloatingSidebarKeptOpenWhileDraggingOrPopover() {
    let layout = makeLayout()
    layout.leftPanelWidth = 300
    layout.showLeftPanel = false
    XCTAssertEqual(layout.effectiveLeftPanelWidth, 0)
    XCTAssertFalse(layout.keepsFloatingSidebarOpen)

    layout.isDraggingSidebarItem = true
    XCTAssertTrue(layout.keepsFloatingSidebarOpen)
    XCTAssertEqual(layout.effectiveLeftPanelWidth, 300)

    layout.isDraggingSidebarItem = false
    layout.showingLeftPanelPopover = true
    XCTAssertEqual(layout.effectiveLeftPanelWidth, 300)

    layout.showingLeftPanelPopover = false
    XCTAssertEqual(layout.effectiveLeftPanelWidth, 0)

    // An icon picker's and the "…" list's holds: each keeps it out on its own; hiding it on purpose takes both back,
    // and the workspace settings' own flag clearing doesn't (one popover closing never lets go of another's hold).
    layout.isSmallWindow = true
    layout.showLeftPanel = true
    layout.sidebarIconPickerHold = UUID()
    layout.sidebarButtonOverflowID = UUID()
    layout.showingLeftPanelPopover = false
    XCTAssertTrue(layout.keepsFloatingSidebarOpen)
    // Hidden through the property itself, as focus mode, the registered command and the tour hide it.
    layout.showLeftPanel = false
    XCTAssertNil(layout.sidebarIconPickerHold)
    XCTAssertNil(layout.sidebarButtonOverflowID)
    XCTAssertFalse(layout.sidebarVisible, "hidden on purpose, the sidebar goes")
  }

  // MARK: - New: persistence (native plist values) and restore

  func testPersistsNativePlistValues() {
    let layout = makeLayout()
    layout.leftPanelWidth = 280
    layout.isSmallWindow = true

    XCTAssertTrue(testDefaults.object(forKey: "leftPanelWidth") is NSNumber)
    XCTAssertEqual(testDefaults.double(forKey: "leftPanelWidth"), 280)
    XCTAssertTrue(testDefaults.object(forKey: "showLeftPanel") is NSNumber)
    XCTAssertTrue(testDefaults.object(forKey: "leftPanelFloatingEnabled") is NSNumber)
    XCTAssertTrue(testDefaults.object(forKey: "isSmallWindow") is NSNumber)
    XCTAssertTrue(testDefaults.bool(forKey: "isSmallWindow"))
    XCTAssertFalse(testDefaults.object(forKey: "leftPanelWidth") is Data)
  }

  func testFreshDefaultsStartDockedAtDefaultWidth() {
    let layout = makeLayout()
    XCTAssertEqual(layout.leftPanelWidth, LayoutState.defaultLeftPanelWidth)
    XCTAssertEqual(LayoutState.defaultLeftPanelWidth, Metrics.sidebarDefaultWidth)
    XCTAssertFalse(layout.leftPanelFloatingEnabled)
    XCTAssertFalse(layout.isSmallWindow)
    XCTAssertTrue(layout.currentShowTopBar)
  }

  func testRestoresDockedWidthFromDefaults() {
    testDefaults.set(280.0, forKey: "leftPanelWidth")
    testDefaults.set(true, forKey: "showLeftPanel")
    testDefaults.set(false, forKey: "leftPanelFloatingEnabled")

    let layout = makeLayout()

    XCTAssertEqual(layout.leftPanelWidth, 280)
    XCTAssertFalse(layout.leftPanelFloatingEnabled)
  }

  func testRestoresHiddenSidebarAsFloating() {
    testDefaults.set(280.0, forKey: "leftPanelWidth")
    testDefaults.set(false, forKey: "showLeftPanel")

    let layout = makeLayout()

    XCTAssertEqual(layout.leftPanelWidth, 0)
    XCTAssertTrue(layout.leftPanelFloatingEnabled, "floating defaults to !showLeftPanel")
    XCTAssertEqual(layout.savedLeftPanelWidth, 280)
  }

  /// A docked sidebar hidden by a small window comes back when a later launch's window is widened: what it was before
  /// the window became small is saved with the small-window mode, not only kept in memory.
  func testDockedSidebarHiddenByASmallWindowComesBackAfterARelaunch() {
    let before = makeLayout()
    before.leftPanelFloatingEnabled = false
    before.leftPanelWidth = 280
    before.updateWindowWidth(800)
    XCTAssertFalse(before.showLeftPanel)

    let after = makeLayout()
    XCTAssertTrue(after.isSmallWindow)
    XCTAssertFalse(after.showLeftPanel, "still hidden while the window is small")
    after.updateWindowWidth(1400)

    XCTAssertTrue(after.showLeftPanel, "docked again once the window is wide")
    XCTAssertFalse(after.leftPanelFloatingEnabled)
    XCTAssertEqual(after.leftPanelWidth, 280)
  }

  /// A floating sidebar stays floating when a relaunched small window is widened.
  func testFloatingSidebarStaysFloatingAfterARelaunchedSmallWindowIsWidened() {
    let before = makeLayout()
    before.leftPanelWidth = 0
    before.updateWindowWidth(800)

    let after = makeLayout()
    after.updateWindowWidth(1400)

    XCTAssertFalse(after.showLeftPanel)
    XCTAssertTrue(after.leftPanelFloatingEnabled)
  }

  /// Each window saves its own sidebar, as native values in its own layout, never the plain keys
  /// every window shared.
  func testEachWindowSavesItsOwnSidebar() {
    let (a, b) = (UUID(), UUID())
    let first = LayoutState(store: ShellLayoutStore(defaults: testDefaults, windowID: a))
    let second = LayoutState(store: ShellLayoutStore(defaults: testDefaults, windowID: b))
    first.leftPanelWidth = 0
    second.leftPanelFloatingEnabled = false
    second.leftPanelWidth = 240

    let firstAgain = LayoutState(store: ShellLayoutStore(defaults: testDefaults, windowID: a))
    let secondAgain = LayoutState(store: ShellLayoutStore(defaults: testDefaults, windowID: b))
    XCTAssertFalse(firstAgain.showLeftPanel, "the first window's hidden sidebar")
    XCTAssertTrue(firstAgain.leftPanelFloatingEnabled)
    XCTAssertTrue(secondAgain.showLeftPanel, "the second window's docked one")
    XCTAssertFalse(secondAgain.leftPanelFloatingEnabled)
    XCTAssertEqual(secondAgain.leftPanelWidth, 240)
    XCTAssertTrue(WindowLayouts.all(in: testDefaults)[b.uuidString]?["leftPanelWidth"] is NSNumber)
    for key in LayoutState.DefaultsKey.all { XCTAssertNil(testDefaults.object(forKey: key), key) }
  }

  /// Focus mode isn't restored at launch: a window quit in it comes back with its sidebar as it was
  /// before, docked, not focus mode's hidden floating one; made small in focus mode, it docks again once wide.
  func testAWindowQuitInFocusModeComesBackWithItsSidebarFromBefore() {
    let before = makeLayout()
    before.leftPanelFloatingEnabled = false
    before.leftPanelWidth = 260
    AppFocusState(layout: before, scheduler: scheduler).toggleFocusMode()
    before.toggleLeftPanel(focusMode: true)
    XCTAssertTrue(before.leftPanelFloatingEnabled, "focus mode's sidebar floats")

    let after = makeLayout()
    XCTAssertTrue(after.showLeftPanel)
    XCTAssertFalse(after.leftPanelFloatingEnabled, "docked, as before focus mode")
    XCTAssertEqual(after.leftPanelWidth, 260)

    before.updateWindowWidth(800)
    let small = makeLayout()
    XCTAssertTrue(small.isSmallWindow)
    XCTAssertFalse(small.showLeftPanel, "hidden while the window is small")
    small.updateWindowWidth(1400)
    XCTAssertTrue(small.showLeftPanel && !small.leftPanelFloatingEnabled, "docked again once wide")

    // Docked, made small (hidden, remembers docked), focus mode, widened, quit in focus mode: ending it would dock the
    // sidebar (`AppFocusState`'s hand-over), so the window comes back docked.
    let docked = makeLayout()
    docked.updateWindowWidth(1400)
    docked.leftPanelFloatingEnabled = false
    docked.leftPanelWidth = 260
    docked.updateWindowWidth(800)
    AppFocusState(layout: docked, scheduler: scheduler).toggleFocusMode()
    docked.updateWindowWidth(1400)
    let widened = makeLayout()
    XCTAssertFalse(widened.isSmallWindow)
    XCTAssertTrue(widened.showLeftPanel, "shown, as ending focus mode would have left it")
    XCTAssertFalse(widened.leftPanelFloatingEnabled, "docked, as ending focus mode would have left it")
    XCTAssertEqual(widened.leftPanelWidth, 260)
  }

  func testSavedWidthIsClampedToMaximum() {
    let layout = makeLayout()
    layout.leftPanelWidth = 450
    XCTAssertEqual(layout.savedLeftPanelWidth, LayoutState.maxLeftPanelWidth)
    XCTAssertEqual(testDefaults.double(forKey: "leftPanelWidth"), LayoutState.maxLeftPanelWidth)
  }

  func testHiddenWidthDoesNotOverwriteSavedWidth() {
    let layout = makeLayout()
    layout.leftPanelWidth = 290
    layout.showLeftPanel = false

    XCTAssertEqual(layout.savedLeftPanelWidth, 290)
    XCTAssertFalse(testDefaults.bool(forKey: "showLeftPanel"))

    layout.showLeftPanel = true
    XCTAssertEqual(layout.leftPanelWidth, 290)
  }
}
