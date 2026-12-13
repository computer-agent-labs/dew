import XCTest
@testable import DewCore

/// `AppFocusState` (its delays run on `ManualScheduler.advance`) plus focus-mode and real-clock cancellation tests.
@MainActor
final class AppFocusStateTests: ShellTestCase {
  private var shortcutMode: ShortcutMode = .preferWebsite

  // MARK: - Helpers

  private func makeIsolatedFocus() -> (focus: AppFocusState, layout: LayoutState) {
    let layout = LayoutState(defaults: testDefaults)
    let focus = AppFocusState(layout: layout, scheduler: scheduler, shortcutModeProvider: { [unowned self] in shortcutMode })
    return (focus, layout)
  }

  private func advancePastRevealDelay() {
    scheduler.advance(by: AppFocusState.defaultOverrideRevealDelay)
  }

  // MARK: - overrideMode = true

  func testOverrideMode_whenPreferDew_showsLeftPanel() {
    let (focus, layout) = makeIsolatedFocus()
    shortcutMode = .preferDew
    layout.leftPanelWidth = 0

    focus.overrideMode = true
    advancePastRevealDelay()

    XCTAssertTrue(layout.showLeftPanel)
  }

  func testOverrideMode_whenPreferWebsite_doesNotShowPanel() {
    let (focus, layout) = makeIsolatedFocus()
    shortcutMode = .preferWebsite
    layout.leftPanelWidth = 0

    focus.overrideMode = true
    advancePastRevealDelay()

    XCTAssertFalse(layout.showLeftPanel)
    XCTAssertFalse(focus.isOverrideRevealPending)
  }

  func testOverrideMode_nilProvider_doesNotShowPanel() {
    let (focus, layout) = makeIsolatedFocus()
    focus.shortcutModeProvider = nil
    layout.leftPanelWidth = 0

    focus.overrideMode = true
    advancePastRevealDelay()

    XCTAssertFalse(layout.showLeftPanel)
  }

  func testOverrideMode_cachesSavedBeforeShow() {
    let (focus, layout) = makeIsolatedFocus()
    shortcutMode = .preferDew
    layout.leftPanelWidth = 0

    focus.overrideMode = true
    advancePastRevealDelay()

    XCTAssertEqual(focus.overrideModeCache, false)
  }

  // MARK: - overrideMode = false (restore)

  func testOverrideModeOff_restoresCachedTrue() {
    let (focus, layout) = makeIsolatedFocus()
    shortcutMode = .preferDew
    layout.leftPanelWidth = LayoutState.minLeftPanelWidth

    focus.overrideMode = true
    advancePastRevealDelay()

    focus.overrideMode = false

    XCTAssertTrue(layout.showLeftPanel)
    XCTAssertNil(focus.overrideModeCache)
  }

  func testOverrideModeOff_restoresCachedFalse() {
    let (focus, layout) = makeIsolatedFocus()
    shortcutMode = .preferDew
    layout.leftPanelWidth = 0

    focus.overrideMode = true
    advancePastRevealDelay()
    XCTAssertTrue(layout.showLeftPanel)

    focus.overrideMode = false

    XCTAssertFalse(layout.showLeftPanel)
    XCTAssertNil(focus.overrideModeCache)
  }

  func testOverrideModeOff_whenNoCache_doesNothing() {
    let (focus, layout) = makeIsolatedFocus()
    XCTAssertNil(focus.overrideModeCache)

    focus.overrideMode = false

    XCTAssertTrue(layout.showLeftPanel)
    XCTAssertNil(focus.overrideModeCache)
  }

  func testOverrideModeCancel_beforeWorkItemFires() {
    let (focus, layout) = makeIsolatedFocus()
    shortcutMode = .preferDew
    layout.leftPanelWidth = 0

    focus.overrideMode = true
    focus.overrideMode = false

    XCTAssertFalse(layout.showLeftPanel)
    XCTAssertNil(focus.overrideModeCache)

    // Once the delay has passed the cancelled reveal still must not run.
    advancePastRevealDelay()
    XCTAssertFalse(layout.showLeftPanel)
    XCTAssertNil(focus.overrideModeCache)
    XCTAssertEqual(scheduler.pendingCount, 0)
  }

  /// A tap of the override key (the Globe key switching the input source: down for about 0.2 s) never peeks the sidebar
  /// or dims; held past the delay it does both, until it's let go.
  func testOverrideMode_aTapNeverShowsAHoldShowsPastTheDelay() {
    let (focus, layout) = makeIsolatedFocus()
    shortcutMode = .preferDew
    layout.showLeftPanel = false

    focus.overrideMode = true
    scheduler.advance(by: .milliseconds(200))
    XCTAssertFalse(layout.showLeftPanel, "tapped: no peek yet")
    XCTAssertFalse(focus.overrideShowing, "tapped: no dim yet")
    focus.overrideMode = false
    scheduler.advance(by: .seconds(1))
    XCTAssertFalse(layout.showLeftPanel, "a tap never peeks")
    XCTAssertFalse(focus.overrideShowing, "a tap never dims")

    focus.overrideMode = true
    scheduler.advance(by: .milliseconds(250))
    XCTAssertFalse(layout.showLeftPanel, "held 0.25 s: not yet")
    scheduler.advance(by: .milliseconds(100))
    XCTAssertTrue(layout.showLeftPanel, "held past the delay: it peeks")
    XCTAssertTrue(focus.overrideShowing, "held past the delay: the page dims")
    focus.overrideMode = false
    XCTAssertFalse(layout.showLeftPanel, "let go: hidden again")
    XCTAssertFalse(focus.overrideShowing, "let go: no dim")
  }

  // MARK: - New: override delay

  func testOverrideReveal_waitsForTheDelay() {
    let (focus, layout) = makeIsolatedFocus()
    shortcutMode = .preferDew
    layout.leftPanelWidth = 0

    focus.overrideMode = true
    scheduler.advance(by: AppFocusState.defaultOverrideRevealDelay - .milliseconds(1))
    XCTAssertFalse(layout.showLeftPanel)
    XCTAssertTrue(focus.isOverrideRevealPending)

    scheduler.advance(by: .milliseconds(1))
    XCTAssertTrue(layout.showLeftPanel)
    XCTAssertFalse(focus.isOverrideRevealPending)
  }

  func testOverrideReveal_usesInjectedDelay() {
    let (focus, layout) = makeIsolatedFocus()
    focus.overrideRevealDelay = .milliseconds(500)
    shortcutMode = .preferDew
    layout.leftPanelWidth = 0

    focus.overrideMode = true
    scheduler.advance(by: .milliseconds(499))
    XCTAssertFalse(layout.showLeftPanel)
    scheduler.advance(by: .milliseconds(1))
    XCTAssertTrue(layout.showLeftPanel)
  }

  /// A regression: `try? await Task.sleep` ran cancelled delays. With the production `ClockScheduler`,
  /// releasing the key before the delay must suppress the reveal for good.
  func testOverrideCancel_withRealClock_neverReveals() async throws {
    let layout = LayoutState(defaults: testDefaults)
    let focus = AppFocusState(
      layout: layout,
      scheduler: ClockScheduler(),
      shortcutModeProvider: { .preferDew },
      overrideRevealDelay: .milliseconds(20)
    )
    layout.leftPanelWidth = 0

    focus.overrideMode = true
    focus.overrideMode = false
    try await Task.sleep(for: .milliseconds(150))

    XCTAssertFalse(layout.showLeftPanel)
    XCTAssertNil(focus.overrideModeCache)
  }

  func testOverrideReveal_withRealClock_reveals() async throws {
    let layout = LayoutState(defaults: testDefaults)
    let focus = AppFocusState(
      layout: layout,
      scheduler: ClockScheduler(),
      shortcutModeProvider: { .preferDew },
      overrideRevealDelay: .milliseconds(1)
    )
    layout.leftPanelWidth = 0

    focus.overrideMode = true
    for _ in 0..<200 where !layout.showLeftPanel {
      try await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertTrue(layout.showLeftPanel)
    XCTAssertEqual(focus.overrideModeCache, false)
  }

  // MARK: - New: focus mode

  func testEnteringFocusMode_fromDocked_hidesSidebarAndFloatsTopBar() throws {
    let (focus, layout) = makeIsolatedFocus()
    shortcutMode = .preferWebsite

    let toast = focus.toggleFocusMode()

    XCTAssertTrue(focus.focusMode)
    XCTAssertTrue(focus.focusModeAnimating)
    XCTAssertEqual(focus.focusModeCache, true)
    XCTAssertFalse(layout.showLeftPanel)
    XCTAssertTrue(layout.leftPanelFloatingEnabled)
    XCTAssertTrue(layout.topBarFloating)
    XCTAssertFalse(layout.currentShowTopBar)

    XCTAssertEqual(toast.text, "Website shortcuts are now preferred.")
    XCTAssertEqual(toast.iconColorRole, .accent)
    XCTAssertFalse(toast.sticky)
  }

  func testLeavingFocusMode_restoresDockedSidebarAndHidesTopBarHover() {
    let (focus, layout) = makeIsolatedFocus()
    focus.toggleFocusMode()
    layout.showTopBar = true
    shortcutMode = .preferDew

    let toast = focus.toggleFocusMode()

    XCTAssertFalse(focus.focusMode)
    XCTAssertNil(focus.focusModeCache)
    XCTAssertTrue(layout.showLeftPanel)
    XCTAssertFalse(layout.leftPanelFloatingEnabled)
    XCTAssertFalse(layout.showTopBar)
    XCTAssertFalse(layout.topBarFloating)
    XCTAssertTrue(layout.currentShowTopBar)

    XCTAssertEqual(toast.title, "Left Focus mode")
    XCTAssertEqual(toast.text, "Dew shortcuts are now preferred.")
    XCTAssertEqual(toast.icon, "circle.slash")
    XCTAssertEqual(toast.iconColorRole, .failure)
  }

  func testFocusMode_fromFloatingHidden_restoresFloatingHidden() {
    let (focus, layout) = makeIsolatedFocus()
    layout.showLeftPanel = false

    focus.setFocusMode(true)
    XCTAssertEqual(focus.focusModeCache, false)

    focus.setFocusMode(false)
    XCTAssertFalse(layout.showLeftPanel)
    XCTAssertTrue(layout.leftPanelFloatingEnabled)
  }

  func testFocusModeAndASmallWindow_neverDockDuringFocusAndDockAgainOnceWideAndOut() throws {
    enum Step { case focusOn, focusOff, narrow, widen }
    // Each starts docked in a wide window and ends wide, out of focus mode: docked again.
    let rows: [(String, [Step])] = [
      ("focus, narrow, out, widen", [.focusOn, .narrow, .focusOff, .widen]),
      ("narrow, focus, out, widen", [.narrow, .focusOn, .focusOff, .widen]),
      ("focus, narrow, out, focus again, widen, out", [.focusOn, .narrow, .focusOff, .focusOn, .widen, .focusOff]),
      ("narrow, focus, widen, out", [.narrow, .focusOn, .widen, .focusOff]),
    ]
    for (label, steps) in rows {
      let suite = "DewCoreTests.Shell.\(name).\(label)"
      let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
      defaults.removePersistentDomain(forName: suite)
      defer { defaults.removePersistentDomain(forName: suite) }
      let layout = LayoutState(defaults: defaults)
      let focus = AppFocusState(layout: layout, scheduler: scheduler, shortcutModeProvider: { .preferWebsite })
      XCTAssertTrue(layout.showLeftPanel && !layout.leftPanelFloatingEnabled, "\(label): starts docked")
      for (n, step) in steps.enumerated() {
        switch step {
        case .focusOn:
          let dockedNow = layout.showLeftPanel && !layout.leftPanelFloatingEnabled
          focus.setFocusMode(true)
          // The top bar reads it as "focus mode floated a docked sidebar" (its workspace crumb): only what it saw.
          XCTAssertEqual(focus.focusModeCache, dockedNow, "\(label), step \(n + 1): focus mode's own docked state")
        case .focusOff: focus.setFocusMode(false)
        case .narrow: layout.updateWindowWidth(LayoutState.smallWindowWidthThreshold - 100)
        case .widen: layout.updateWindowWidth(LayoutState.smallWindowWidthThreshold + 100)
        }
        let at = "\(label), step \(n + 1) (\(step))"
        if focus.focusMode || layout.isSmallWindow {
          XCTAssertTrue(layout.leftPanelFloatingEnabled && !layout.showLeftPanel, "\(at): floating and hidden")
        }
      }
      XCTAssertTrue(layout.showLeftPanel && !layout.leftPanelFloatingEnabled, "\(label): docked again once wide and out of focus mode")
    }
  }

  func testSetFocusMode_sameValueIsNoOp() {
    let (focus, layout) = makeIsolatedFocus()
    XCTAssertNil(focus.setFocusMode(false))
    XCTAssertFalse(focus.focusModeAnimating)
    XCTAssertTrue(layout.showLeftPanel)
  }

  func testFocusModeLeftPanelAnimating_onlyWhenSidebarVisibleWithoutBackground() {
    let (focus, layout) = makeIsolatedFocus()
    focus.setFocusMode(true, paletteShowsBackground: true)
    XCTAssertFalse(focus.focusModeLeftPanelAnimating, "theme with background: no sidebar animation")
    focus.setFocusMode(false, paletteShowsBackground: true)
    XCTAssertFalse(focus.focusModeLeftPanelAnimating)
    XCTAssertTrue(layout.showLeftPanel)

    focus.setFocusMode(true, paletteShowsBackground: false)
    XCTAssertTrue(focus.focusModeLeftPanelAnimating, "visible sidebar animates out")

    focus.focusModeLeftPanelAnimating = false
    focus.setFocusMode(false, paletteShowsBackground: false)
    XCTAssertTrue(focus.focusModeLeftPanelAnimating, "restored docked sidebar animates in")

    focus.focusModeLeftPanelAnimating = false
    layout.showLeftPanel = false
    focus.setFocusMode(true, paletteShowsBackground: false)
    XCTAssertFalse(focus.focusModeLeftPanelAnimating, "hidden sidebar has nothing to animate")
  }

  func testFocusModeToastWithoutProvider_usesDefaultPreference() {
    let (focus, _) = makeIsolatedFocus()
    focus.shortcutModeProvider = nil
    XCTAssertEqual(focus.toggleFocusMode().text, "Website shortcuts are now preferred.")
    XCTAssertEqual(focus.toggleFocusMode().text, "Dew shortcuts are now preferred.")
  }

  func testToggleLeftPanelInFocusMode_revealsWithoutDocking() {
    let (focus, layout) = makeIsolatedFocus()
    focus.setFocusMode(true)

    layout.toggleLeftPanel(focusMode: focus.focusMode)

    XCTAssertTrue(layout.showLeftPanel)
    XCTAssertTrue(layout.leftPanelFloatingEnabled)
  }
}
