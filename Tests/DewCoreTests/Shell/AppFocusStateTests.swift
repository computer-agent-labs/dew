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

    // Once the delay has passed the canceled reveal still must not run.
    advancePastRevealDelay()
    XCTAssertFalse(layout.showLeftPanel)
    XCTAssertNil(focus.overrideModeCache)
    XCTAssertEqual(scheduler.pendingCount, 0)
  }

  // MARK: - New: override delay

  func testOverrideReveal_waitsForTheDelay() {
    let (focus, layout) = makeIsolatedFocus()
    shortcutMode = .preferDew
    layout.leftPanelWidth = 0

    focus.overrideMode = true
    scheduler.advance(by: .milliseconds(79))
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

  /// A regression: `try? await Task.sleep` ran canceled delays. With the production `ClockScheduler`,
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

  /// The address moving between the top bar and a side sidebar: a hidden sidebar stays hidden. With the address in the
  /// sidebar hidden is Focus, with it on top the floating sidebar, so each switch maps one to the other, however Focus
  /// started; shown or hidden stays as it was, docked stays docked, and a small window's floating sidebar enters Focus too.
  func testAddressPlacementChange_keepsAHiddenSidebarHidden() throws {
    enum Start {
      case docked, hidden, revealed, focusFromDocked, focusFromHidden, focusRevealed, smallFromDocked, smallFromHidden, hiddenStrip
    }
    // (label, start, the address in the sidebar before → after, Focus after, shown after, floating after)
    let rows: [(String, Start, Bool, Bool, Bool, Bool, Bool)] = [
      ("hidden floating, address into the sidebar: Focus", .hidden, false, true, true, false, true),
      ("revealed floating, address into the sidebar: Focus, still revealed", .revealed, false, true, true, true, true),
      ("docked, address into the sidebar: stays docked", .docked, false, true, false, true, false),
      ("Focus from docked, address on top: hidden floating, not docked", .focusFromDocked, true, false, false, false, true),
      ("Focus from hidden, address on top: hidden floating", .focusFromHidden, true, false, false, false, true),
      ("Focus revealed, address on top: revealed floating", .focusRevealed, true, false, false, true, true),
      ("Focus, address into the sidebar: stays Focus", .focusFromHidden, false, true, true, false, true),
      ("docked, address on top: stays docked", .docked, true, false, false, true, false),
      ("small window narrowed from docked, address into the sidebar: Focus", .smallFromDocked, false, true, true, false, true),
      ("small window narrowed from hidden, address into the sidebar: Focus", .smallFromHidden, false, true, true, false, true),
      ("hidden strip moved to the left with the address in the sidebar: Focus", .hiddenStrip, false, true, true, false, true),
    ]
    for (i, (label, start, before, after, focusAfter, shownAfter, floatingAfter)) in rows.enumerated() {
      // Each row a window of its own: its own saved layout.
      let suite = "DewCoreTests.Shell.addressPlacement.\(i)"
      let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
      defaults.removePersistentDomain(forName: suite)
      defer { defaults.removePersistentDomain(forName: suite) }
      let layout = LayoutState(defaults: defaults)
      let focus = AppFocusState(layout: layout, scheduler: scheduler)
      focus.addressPlacementStarted(inSidebar: before)
      switch start {
      case .docked: break
      case .hidden: layout.showLeftPanel = false
      case .revealed: layout.showLeftPanel = false; layout.showLeftPanel = true
      case .focusFromDocked: focus.setFocusMode(true)
      case .focusFromHidden: layout.showLeftPanel = false; focus.setFocusMode(true)
      case .focusRevealed: focus.setFocusMode(true); layout.showLeftPanel = true
      case .smallFromDocked: layout.updateWindowWidth(LayoutState.smallWindowWidthThreshold - 100)
      case .smallFromHidden: layout.showLeftPanel = false; layout.updateWindowWidth(LayoutState.smallWindowWidthThreshold - 100)
      case .hiddenStrip:
        layout.sidebarPlacement = .top
        layout.showLeftPanel = false
        layout.sidebarPlacement = .left
      }
      layout.showTopBar = true
      focus.addressPlacementChanged(inSidebar: after)
      XCTAssertEqual(focus.focusMode, focusAfter, "\(label): Focus")
      XCTAssertEqual(layout.showLeftPanel, shownAfter, "\(label): shown")
      XCTAssertEqual(layout.leftPanelFloatingEnabled, floatingAfter, "\(label): floating")
      if before && !after && !focusAfter && start != .docked {
        XCTAssertFalse(layout.showTopBar, "\(label): a top-edge hover from Focus doesn't carry over")
        XCTAssertTrue(layout.currentShowTopBar, "\(label): the top bar is back")
        // Leaving Focus later (the key) has no docked state to bring back: it never started.
        XCTAssertNil(focus.focusModeCache, "\(label): no Focus left to end")
      }
      if focusAfter && !before {
        // Its own key later ends it docked, as a Focus the toggle started: never the hidden floating sidebar outside Focus
        // with the address in the sidebar. A small window's sidebar only floats: it docks once wide.
        focus.setFocusMode(false)
        if layout.isSmallWindow {
          XCTAssertFalse(layout.showLeftPanel, "\(label): a small window's sidebar stays floating")
          layout.updateWindowWidth(LayoutState.smallWindowWidthThreshold + 100)
        }
        XCTAssertTrue(layout.showLeftPanel && !layout.leftPanelFloatingEnabled, "\(label): Focus's key docks it")
      }
    }
    // A small window in the switch's Focus: widening docks nothing while Focus lasts; moved back on top, a sidebar docked
    // before the window narrowed docks once wide.
    do {
      let (focus, layout) = makeIsolatedFocus()
      focus.addressPlacementStarted(inSidebar: false)
      layout.updateWindowWidth(LayoutState.smallWindowWidthThreshold - 100)
      focus.addressPlacementChanged(inSidebar: true)
      layout.updateWindowWidth(LayoutState.smallWindowWidthThreshold + 100)
      XCTAssertTrue(focus.focusMode && !layout.showLeftPanel, "widening in the switch's Focus docks nothing")
      layout.updateWindowWidth(LayoutState.smallWindowWidthThreshold - 100)
      focus.addressPlacementChanged(inSidebar: false)
      XCTAssertFalse(focus.focusMode, "small window, address on top: out of Focus")
      XCTAssertTrue(!layout.showLeftPanel && layout.leftPanelFloatingEnabled, "small window, address on top: hidden floating")
      layout.updateWindowWidth(LayoutState.smallWindowWidthThreshold + 100)
      XCTAssertTrue(layout.showLeftPanel && !layout.leftPanelFloatingEnabled, "docked before narrowing: docks once wide")
    }
    // The same place again changes nothing.
    let (focus, layout) = makeIsolatedFocus()
    focus.addressPlacementStarted(inSidebar: false)
    layout.showLeftPanel = false
    focus.addressPlacementChanged(inSidebar: false)
    XCTAssertFalse(focus.focusMode, "the same place again changes nothing")
    XCTAssertFalse(layout.showLeftPanel, "the same place again changes nothing")
  }

  /// A window starting (a relaunch, or a new window, which copies the saved layout) with the address in the sidebar
  /// docks a hidden floating sidebar in its saved layout: Focus isn't saved, so the address's switch into Focus, or the
  /// setting changed while Dew was closed, would otherwise open on the hidden sidebar outside Focus.
  func testAddressPlacementStarted_docksASavedHiddenSidebarWithTheAddressInIt() throws {
    // (label, saved layout, the address in the sidebar at the start, docked after)
    // A small window's sidebar only floats: "docked" there is once wide.
    enum Saved { case docked, hidden, smallDocked, smallHidden }
    let rows: [(String, Saved, Bool, Bool)] = [
      ("saved hidden, address in the sidebar (changed while closed): docked", .hidden, true, true),
      ("saved hidden, address on top: stays hidden", .hidden, false, false),
      ("saved small from docked, address in the sidebar: docked once wide", .smallDocked, true, true),
      ("saved small from hidden, address in the sidebar: docked once wide", .smallHidden, true, true),
      ("saved small from hidden, address on top: stays hidden once wide", .smallHidden, false, false),
      ("saved docked, address in the sidebar: docked", .docked, true, true),
    ]
    for (i, (label, saved, inSidebar, dockedAfter)) in rows.enumerated() {
      let suite = "DewCoreTests.Shell.addressStart.\(i)"
      let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
      defaults.removePersistentDomain(forName: suite)
      defer { defaults.removePersistentDomain(forName: suite) }
      let before = LayoutState(defaults: defaults)
      switch saved {
      case .docked: break
      case .hidden: before.showLeftPanel = false
      case .smallDocked: before.updateWindowWidth(LayoutState.smallWindowWidthThreshold - 100)
      case .smallHidden: before.showLeftPanel = false; before.updateWindowWidth(LayoutState.smallWindowWidthThreshold - 100)
      }
      let layout = LayoutState(defaults: defaults)
      let focus = AppFocusState(layout: layout, scheduler: scheduler)
      focus.addressPlacementStarted(inSidebar: inSidebar)
      XCTAssertFalse(focus.focusMode, "\(label): no Focus at the start")
      if layout.isSmallWindow {
        XCTAssertTrue(!layout.showLeftPanel && layout.leftPanelFloatingEnabled, "\(label): floating while small")
        layout.updateWindowWidth(LayoutState.smallWindowWidthThreshold + 100)
      }
      XCTAssertEqual(layout.showLeftPanel && !layout.leftPanelFloatingEnabled, dockedAfter, "\(label)")
    }

    // The address's switch put the window in Focus from the hidden floating sidebar; relaunched, it comes back docked.
    let suite = "DewCoreTests.Shell.addressStart.relaunch"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = LayoutState(defaults: defaults)
    let firstFocus = AppFocusState(layout: first, scheduler: scheduler)
    firstFocus.addressPlacementStarted(inSidebar: false)
    first.showLeftPanel = false
    firstFocus.addressPlacementChanged(inSidebar: true)
    XCTAssertTrue(firstFocus.focusMode)
    let relaunched = LayoutState(defaults: defaults)
    let relaunchedFocus = AppFocusState(layout: relaunched, scheduler: scheduler)
    relaunchedFocus.addressPlacementStarted(inSidebar: true)
    XCTAssertTrue(relaunched.showLeftPanel && !relaunched.leftPanelFloatingEnabled, "relaunched after the switch's Focus: docked")
    let reopened = LayoutState(defaults: defaults)
    XCTAssertTrue(reopened.showLeftPanel && !reopened.leftPanelFloatingEnabled, "the docked start is saved")
  }
}
