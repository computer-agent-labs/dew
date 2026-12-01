import XCTest
@testable import DewCore

/// `RightPanelState` tests (the window frame is an
/// injected window-width closure) plus two-step open/close, persistence and extension-popup tests.
@MainActor
final class RightPanelTests: ShellTestCase {
  // MARK: - Helpers

  private var windowWidth: CGFloat?

  /// Pre-sets `sideViewType` via UserDefaults before constructing the panel.
  private func makePanel(windowWidth: CGFloat?, sideViewType: SideViewType = .home) -> RightPanelState {
    self.windowWidth = windowWidth
    testDefaults.set(sideViewType.rawValue, forKey: "sideViewType")
    return RightPanelState(defaults: testDefaults, scheduler: scheduler, windowWidth: { [unowned self] in self.windowWidth })
  }

  // MARK: - Width clamping (window constraint)

  func testWidthAboveWindowMaxIsClamped() {
    let panel = makePanel(windowWidth: 1000, sideViewType: .home) // max = 1000 * 0.4 = 400
    panel.width = 800
    XCTAssertEqual(panel.width, 400)
  }

  func testWidthAtWindowMaxIsAccepted() {
    let panel = makePanel(windowWidth: 1000, sideViewType: .home)
    panel.width = 400
    XCTAssertEqual(panel.width, 400)
  }

  // MARK: - Width clamping (minimum constraint)

  func testWidthBelowMinSnapsToZero() {
    let panel = makePanel(windowWidth: nil)
    panel.width = RightPanelState.minWidth - 1
    XCTAssertEqual(panel.width, 0)
  }

  func testWidthAtMinIsAccepted() {
    let panel = makePanel(windowWidth: nil)
    panel.width = RightPanelState.minWidth
    XCTAssertEqual(panel.width, RightPanelState.minWidth)
  }

  func testWidthNilWindowFrame_onlyMinConstraintApplies() {
    let panel = makePanel(windowWidth: nil)
    panel.width = 500
    XCTAssertEqual(panel.width, 500)
  }

  // MARK: - showing derived property

  func testShowing_trueAtMinWidth() {
    let panel = makePanel(windowWidth: nil)
    panel.width = RightPanelState.minWidth
    XCTAssertTrue(panel.showing)
  }

  func testShowing_falseWhenZero() {
    let panel = makePanel(windowWidth: nil)
    panel.width = 0
    XCTAssertFalse(panel.showing)
  }

  // MARK: - New: two-step open / close

  func testOpenSetsContentWidthFirstThenWidthAfter10ms() {
    let panel = makePanel(windowWidth: 1440)
    XCTAssertFalse(panel.showing)
    XCTAssertEqual(panel.contentWidth, 0)

    panel.showing = true
    XCTAssertEqual(panel.contentWidth, RightPanelState.initialWidth, "content leads")
    XCTAssertEqual(panel.width, 0)
    XCTAssertFalse(panel.showing)

    scheduler.advance(by: .milliseconds(9))
    XCTAssertEqual(panel.width, 0)

    scheduler.advance(by: .milliseconds(1))
    XCTAssertEqual(panel.width, RightPanelState.initialWidth)
    XCTAssertEqual(panel.contentWidth, RightPanelState.initialWidth)
    XCTAssertTrue(panel.showing)
  }

  /// Setup's hand-off: open in one step, at the width the window is growing to, with nothing left for a later step; the
  /// open is saved, and a step of an open already pending doesn't run after it.
  func testOpenAtOnceOpensAtTheWidthTheWindowGrowsTo() {
    let panel = makePanel(windowWidth: 940, sideViewType: .assistant)  // the card's frame: its share is 376
    var steps = 0
    var opens: [Bool] = []
    panel.didOpenStep = { steps += 1 }
    panel.onPanelStateChange = { [unowned panel] in opens.append(panel.isShowingOrOpening) }
    panel.openAtOnce(windowWidth: 1440)
    XCTAssertTrue(panel.showing)
    XCTAssertEqual(opens, [true], "the open is told once, as a two-step open's is")
    XCTAssertEqual(panel.width, RightPanelState.initialWidth, "the grown window's share, not the card's")
    XCTAssertEqual(panel.contentWidth, RightPanelState.initialWidth)
    XCTAssertEqual(steps, 1)
    XCTAssertEqual(makePanel(windowWidth: 1440).showing, true, "saved open")

    let narrow = makePanel(windowWidth: 940, sideViewType: .assistant)
    narrow.showing = false
    narrow.showing = true  // a two-step open pending
    narrow.openAtOnce(windowWidth: 800)  // share 320
    XCTAssertEqual(narrow.width, 320)
    scheduler.advance(by: .milliseconds(20))
    XCTAssertEqual(narrow.width, 320, "the pending step was called off")
  }

  /// `didOpenStep` runs once per open, right after the width step (the panel already showing), and never for a close,
  /// a cancelled open or a width set directly (a drag).
  func testDidOpenStepRunsOnceAfterTheWidthStepOnly() {
    let panel = makePanel(windowWidth: 1440)
    var steps: [Bool] = []
    panel.didOpenStep = { [unowned panel] in steps.append(panel.showing) }

    panel.showing = true
    XCTAssertEqual(steps, [], "not before the step")
    scheduler.advance(by: .milliseconds(10))
    XCTAssertEqual(steps, [true], "once, with the width set")

    panel.showing = false
    scheduler.advance(by: .milliseconds(100))
    panel.width = 300
    XCTAssertEqual(steps, [true], "not for a close or a width set directly")

    panel.width = 0
    panel.showing = true
    panel.showing = false
    scheduler.advance(by: .milliseconds(100))
    XCTAssertEqual(steps, [true], "not for an open called off within its step")
  }

  /// The app's runner (`ScheduledWork.afterCommit`) stands in for the 10 ms delay: the same two steps, the second when
  /// the runner says, none from the scheduler.
  func testOpenStepRunnerRunsTheSecondStepInsteadOfTheDelay() {
    let panel = makePanel(windowWidth: 1440)
    var steps: [(work: ScheduledWork, action: @MainActor () -> Void)] = []
    panel.openStepRunner = { action in
      let work = ScheduledWork()
      steps.append((work, action))
      return work
    }
    panel.showing = true
    XCTAssertEqual(panel.contentWidth, RightPanelState.initialWidth, "content leads")
    XCTAssertEqual(panel.width, 0)
    XCTAssertTrue(panel.isShowingOrOpening)
    XCTAssertEqual(scheduler.pendingCount, 0, "no delay scheduled")
    XCTAssertEqual(steps.count, 1)

    var opened = 0
    panel.didOpenStep = { opened += 1 }
    steps[0].action()
    XCTAssertEqual(panel.width, RightPanelState.initialWidth)
    XCTAssertTrue(panel.showing)
    XCTAssertNotNil(panel.openStepRanAt)
    XCTAssertEqual(opened, 1, "the open step's hook runs on the runner's step too")
  }

  func testOpenStepRunnerCancelledByAClose() {
    let panel = makePanel(windowWidth: 1440)
    var works: [ScheduledWork] = []
    panel.openStepRunner = { _ in
      let work = ScheduledWork()
      works.append(work)
      return work
    }
    panel.toggleSideView(.cheatSheet)
    panel.toggleSideView(.cheatSheet)
    XCTAssertEqual(works.count, 1)
    XCTAssertTrue(works[0].isCancelled, "the close calls the open's step off")
    XCTAssertFalse(panel.isShowingOrOpening)
    XCTAssertEqual(panel.width, 0)
  }

  /// A runner that declines (`DEW_RIGHT_PANEL_OPEN_OLD=1`) leaves the open on the scheduler's 10 ms step.
  func testOpenStepRunnerReturningNilUsesTheDelay() {
    let panel = makePanel(windowWidth: 1440)
    panel.openStepRunner = { _ in nil }
    panel.showing = true
    XCTAssertEqual(panel.width, 0)
    scheduler.advance(by: RightPanelState.openStepDelay)
    XCTAssertEqual(panel.width, RightPanelState.initialWidth)
  }

  func testCloseZeroesWidthAndCollapsesContentAfterAnimation() {
    let panel = makePanel(windowWidth: 1440)
    panel.width = 420

    panel.showing = false
    XCTAssertEqual(panel.width, 0)
    XCTAssertFalse(panel.showing)
    XCTAssertEqual(panel.contentWidth, 420, "content trails until the close animation completes")

    panel.closeAnimationDidComplete()
    XCTAssertEqual(panel.contentWidth, 0)

    panel.showing = true
    scheduler.advance(by: RightPanelState.openStepDelay)
    XCTAssertEqual(panel.width, 420, "reopens at the saved width")
  }

  /// A side view's ✕: the panel closes still showing the view (nothing swaps while it slides out), the side home is
  /// saved at once, and the next open, by any way, or a relaunch shows the home. A plain close keeps the view.
  func testCloseToHomeOpensNextOnTheSideHome() {
    for reopen in ["toggle", "showing", "split handle", "relaunch"] {
      let panel = makePanel(windowWidth: 1440, sideViewType: .downloadManager)
      panel.width = 420
      panel.closeToHome()
      XCTAssertFalse(panel.isShowingOrOpening, reopen)
      XCTAssertEqual(panel.sideViewType, .downloadManager, "\(reopen): still shown as it slides out")
      XCTAssertEqual(testDefaults.string(forKey: "sideViewType"), SideViewType.home.rawValue, "\(reopen): saved at once")
      panel.closeAnimationDidComplete()
      let opened: RightPanelState
      switch reopen {
      case "toggle": panel.toggleShowing(); opened = panel
      case "showing": panel.showing = true; opened = panel
      case "split handle": panel.dragDivider(to: 420); panel.endDividerDrag(); opened = panel
      default: opened = RightPanelState(defaults: testDefaults, scheduler: scheduler, windowWidth: { 1440 })
      }
      XCTAssertEqual(opened.sideViewType, .home, reopen)
    }
    let plain = makePanel(windowWidth: 1440, sideViewType: .downloadManager)
    plain.width = 420
    plain.showing = false
    plain.showing = true
    XCTAssertEqual(plain.sideViewType, .downloadManager, "another close keeps the view")
  }

  /// After a ✕, a view chosen while shut (a toolbar button, a command) is what opens, and is saved; a reopen mid-slide
  /// opens on the home; a ✕ on a shut panel opens next on the home too, with nothing swapped meanwhile. What's kept to give back while it's shut (an extension's
  /// side panel's return, a move's undo through `viewOnNextOpen`) is the home, not the view it slid out with.
  func testCloseToHomeGivesWayToAChosenView() {
    let panel = makePanel(windowWidth: 1440, sideViewType: .extensions)
    panel.width = 420
    panel.closeToHome()
    XCTAssertEqual(panel.viewOnNextOpen, .home, "what a move's undo keeps and puts back")
    panel.showExtensionSidePanel("ext")
    scheduler.advance(by: RightPanelState.openStepDelay)
    XCTAssertEqual(panel.extensionSidePanelReturn?.sideViewType, .home, "an extension's side panel gives back the home")
    XCTAssertEqual(testDefaults.string(forKey: "sideViewType"), SideViewType.home.rawValue, "saved while it shows")
    panel.hideExtensionSidePanel()
    XCTAssertFalse(panel.isShowingOrOpening)
    panel.showing = true
    XCTAssertEqual(panel.sideViewType, .home, "the extension's panel gone, the next open")

    panel.sideViewType = .extensions
    scheduler.advance(by: RightPanelState.openStepDelay)
    panel.closeToHome()
    panel.toggleSideView(.downloadManager)
    scheduler.advance(by: RightPanelState.openStepDelay)
    XCTAssertTrue(panel.showing)
    XCTAssertEqual(panel.sideViewType, .downloadManager)
    XCTAssertEqual(testDefaults.string(forKey: "sideViewType"), SideViewType.downloadManager.rawValue)

    panel.closeToHome()
    panel.toggleSideView(.downloadManager)
    XCTAssertEqual(panel.sideViewType, .downloadManager, "the same view chosen again opens on it")

    panel.closeToHome()
    panel.showing = true
    XCTAssertEqual(panel.sideViewType, .home, "reopened before the close's slide ended")

    panel.showing = false
    panel.sideViewType = .extensions
    panel.closeToHome()
    XCTAssertEqual(panel.sideViewType, .extensions, "already shut (a second click as it slides out): nothing swaps")
    XCTAssertEqual(panel.viewOnNextOpen, .home, "already shut: it opens next on the home")
  }

  func testClosingNotesWhenItClosed() {
    let panel = makePanel(windowWidth: 1440)
    panel.width = 420
    XCTAssertNil(panel.closedAt, "never closed")
    panel.showing = false
    let closed = try? XCTUnwrap(panel.closedAt)
    XCTAssertLessThan(abs(closed?.timeIntervalSinceNow ?? 99), 1, "noted as it closes")
    panel.showing = true
    panel.showing = false
    XCTAssertGreaterThanOrEqual(panel.closedAt ?? .distantPast, closed ?? .distantFuture, "an open called off counts as a close")
  }

  /// A close or a switch is stamped again once the main thread is free: after a stall, the hold counts from when it
  /// starts drawing, not from before the stall.
  func testAHoldCountsFromWhenTheMainThreadIsFreeAgain() async throws {
    let panel = makePanel(windowWidth: 1440, sideViewType: .assistant)
    panel.width = 420
    panel.showing = false
    panel.sideViewType = .downloadManager
    let closed = try XCTUnwrap(panel.closedAt)
    let left = try XCTUnwrap(panel.leftSideView?.at)
    stallMainThread(0.3)  // a stall
    try await Task.sleep(nanoseconds: 20_000_000)
    XCTAssertGreaterThan(try XCTUnwrap(panel.closedAt).timeIntervalSince(closed), 0.25)
    XCTAssertGreaterThan(try XCTUnwrap(panel.leftSideView?.at).timeIntervalSince(left), 0.25)
  }

  func testSwitchingNotesWhatItLeft() {
    let panel = makePanel(windowWidth: 1440, sideViewType: .assistant)
    XCTAssertNil(panel.leftSideView, "never switched")
    panel.sideViewType = .assistant
    XCTAssertNil(panel.leftSideView, "the same view isn't a switch")
    panel.sideViewType = .downloadManager
    XCTAssertEqual(panel.leftSideView?.type, .assistant)
    XCTAssertLessThan(abs(panel.leftSideView?.at.timeIntervalSinceNow ?? 99), 1, "noted as it switches")
  }

  func testReopenBeforeCloseAnimationCompletesKeepsContent() {
    let panel = makePanel(windowWidth: 1440)
    panel.width = 420
    panel.showing = false
    panel.showing = true
    scheduler.advance(by: RightPanelState.openStepDelay)

    panel.closeAnimationDidComplete()

    XCTAssertEqual(panel.contentWidth, 420)
    XCTAssertTrue(panel.showing)
  }

  func testCloseWithinOpenStepCancelsTheOpen() {
    let panel = makePanel(windowWidth: 1440)
    panel.showing = true
    panel.showing = false
    scheduler.advance(by: .milliseconds(100))

    XCTAssertFalse(panel.showing)
    XCTAssertEqual(panel.width, 0)
    XCTAssertEqual(panel.contentWidth, 0)
  }

  func testTwoTogglesWithinOpenStepCancel() {
    let panel = makePanel(windowWidth: 1440)
    panel.toggleShowing()
    panel.toggleShowing()
    scheduler.advance(by: .milliseconds(100))
    XCTAssertFalse(panel.showing)
    XCTAssertEqual(panel.width, 0)
    XCTAssertEqual(panel.contentWidth, 0)
  }

  func testThreeTogglesWithinOpenStepFinishOpen() {
    let panel = makePanel(windowWidth: 1440)
    panel.toggleShowing()
    panel.toggleShowing()
    panel.toggleShowing()
    scheduler.advance(by: .milliseconds(100))
    XCTAssertTrue(panel.showing)
    XCTAssertEqual(panel.width, RightPanelState.initialWidth)
  }

  func testOpeningCountsAsShowingOrOpening() {
    let panel = makePanel(windowWidth: 1440)
    XCTAssertFalse(panel.isShowingOrOpening)
    panel.showing = true
    XCTAssertFalse(panel.showing, "the width trails the open")
    XCTAssertTrue(panel.isShowingOrOpening)
    scheduler.advance(by: RightPanelState.openStepDelay)
    XCTAssertTrue(panel.isShowingOrOpening)
    panel.showing = false
    XCTAssertFalse(panel.isShowingOrOpening)
  }

  func testSideViewToggledTwiceWithinOpenStepCancels() {
    let panel = makePanel(windowWidth: 1440)
    panel.toggleSideView(.cheatSheet)
    panel.toggleSideView(.cheatSheet)
    scheduler.advance(by: .milliseconds(100))
    XCTAssertFalse(panel.showing)
    XCTAssertEqual(panel.width, 0)
    XCTAssertEqual(panel.contentWidth, 0)
  }

  func testSideViewToggledSixTimesWithinOpenStepEndsClosed() {
    let panel = makePanel(windowWidth: 1440)
    for _ in 0..<6 { panel.toggleSideView(.cheatSheet) }
    scheduler.advance(by: .milliseconds(100))
    XCTAssertFalse(panel.showing)
    XCTAssertEqual(panel.width, 0)
  }

  func testSideViewToggledThreeTimesWithinOpenStepFinishesOpen() {
    let panel = makePanel(windowWidth: 1440)
    for _ in 0..<3 { panel.toggleSideView(.downloadManager) }
    scheduler.advance(by: .milliseconds(100))
    XCTAssertTrue(panel.showing)
    XCTAssertEqual(panel.sideViewType, .downloadManager)
  }

  func testAnotherSideViewWhileOpeningSwitchesAndKeepsOpening() {
    let panel = makePanel(windowWidth: 1440)
    panel.toggleSideView(.cheatSheet)
    panel.toggleSideView(.extensions)
    XCTAssertEqual(panel.sideViewType, .extensions)
    scheduler.advance(by: .milliseconds(100))
    XCTAssertTrue(panel.showing, "another side view's toggle shows it, it doesn't close the panel")
    XCTAssertEqual(panel.sideViewType, .extensions)
  }

  func testSideViewToggleOnAnOpenPanel() {
    let panel = makePanel(windowWidth: 1440)
    panel.toggleSideView(.cheatSheet)
    scheduler.advance(by: RightPanelState.openStepDelay)
    panel.toggleSideView(.downloadManager)
    scheduler.advance(by: RightPanelState.openStepDelay)
    XCTAssertTrue(panel.showing)
    XCTAssertEqual(panel.sideViewType, .downloadManager)
    panel.toggleSideView(.downloadManager)
    XCTAssertFalse(panel.showing)
  }

  func testOpenClampsToWindowFraction() {
    let panel = makePanel(windowWidth: 1000, sideViewType: .downloadManager) // max = 220
    panel.showing = true
    XCTAssertEqual(panel.contentWidth, 220)
    scheduler.advance(by: RightPanelState.openStepDelay)
    XCTAssertEqual(panel.width, 220)
  }

  // MARK: - New: persistence

  func testPersistsNativeWidthAndShowing() {
    let panel = makePanel(windowWidth: nil)
    panel.width = 300
    XCTAssertTrue(testDefaults.object(forKey: "rightPanelWidth") is NSNumber)
    XCTAssertEqual(testDefaults.double(forKey: "rightPanelWidth"), 300)
    XCTAssertTrue(testDefaults.bool(forKey: "showRightPanel"))

    panel.width = 0
    XCTAssertFalse(testDefaults.bool(forKey: "showRightPanel"))
    XCTAssertEqual(testDefaults.double(forKey: "rightPanelWidth"), 300, "hidden width keeps the saved width")
  }

  /// Each window saves its own panel (whether it had the right panel open), never the plain keys.
  func testEachWindowSavesItsOwnPanel() {
    let (a, b) = (UUID(), UUID())
    let first = RightPanelState(store: ShellLayoutStore(defaults: testDefaults, windowID: a), scheduler: scheduler)
    let second = RightPanelState(store: ShellLayoutStore(defaults: testDefaults, windowID: b), scheduler: scheduler)
    second.sideViewType = .downloadManager
    second.width = 320
    first.width = 0

    let firstAgain = RightPanelState(store: ShellLayoutStore(defaults: testDefaults, windowID: a), scheduler: scheduler)
    let secondAgain = RightPanelState(store: ShellLayoutStore(defaults: testDefaults, windowID: b), scheduler: scheduler)
    XCTAssertFalse(firstAgain.showing)
    XCTAssertEqual(firstAgain.sideViewType, .home)
    XCTAssertTrue(secondAgain.showing)
    XCTAssertEqual(secondAgain.width, 320)
    XCTAssertEqual(secondAgain.sideViewType, .downloadManager)
    for key in RightPanelState.DefaultsKey.all { XCTAssertNil(testDefaults.object(forKey: key), key) }
  }

  /// A divider drag saves the panel once, when it ends: each save rewrites every window's layout.
  func testADividerDragSavesThePanelWhenItEnds() {
    let panel = makePanel(windowWidth: nil)
    panel.width = 300
    panel.dividerDragging = true
    panel.width = 340
    panel.width = 360
    XCTAssertEqual(testDefaults.double(forKey: "rightPanelWidth"), 300, "not saved mid-drag")
    panel.dividerDragging = false
    XCTAssertEqual(testDefaults.double(forKey: "rightPanelWidth"), 360, "the width it ended at")
    XCTAssertTrue(testDefaults.bool(forKey: "showRightPanel"))

    panel.dividerDragging = true
    panel.width = 120
    XCTAssertTrue(testDefaults.bool(forKey: "showRightPanel"), "not saved mid-drag")
    panel.dividerDragging = false
    XCTAssertFalse(testDefaults.bool(forKey: "showRightPanel"), "dragged closed")
    XCTAssertEqual(testDefaults.double(forKey: "rightPanelWidth"), 360, "its width kept")

    // The split handle's own calls: crossing the minimum mid-drag, either way, is marked for the
    // divider's spring; the resizes between and the let go aren't, and nothing after the drag inherits the mark.
    panel.width = 300
    panel.dragDivider(to: 250)
    XCTAssertFalse(panel.dividerCrossed, "a resize over the minimum")
    panel.dragDivider(to: 120)
    XCTAssertFalse(panel.showing, "under the minimum: shut, mid-drag")
    XCTAssertTrue(panel.dividerCrossed, "the root springs this close")
    panel.dragDivider(to: 60)
    XCTAssertTrue(panel.dividerCrossed, "on under the minimum, shut: nothing changed, the mark stays for the root")
    panel.dragDivider(to: 280)
    XCTAssertTrue(panel.showing, "back over the minimum: open again")
    XCTAssertEqual(panel.width, 280, "at the pointer's width")
    XCTAssertTrue(panel.dividerCrossed, "the root springs this open")
    panel.dragDivider(to: 310)
    XCTAssertEqual(panel.width, 310)
    XCTAssertFalse(panel.dividerCrossed, "then it resizes with the pointer")
    panel.dragDivider(to: 90)
    XCTAssertTrue(panel.dividerCrossed)
    XCTAssertTrue(testDefaults.bool(forKey: "showRightPanel"), "not saved mid-drag")
    panel.endDividerDrag()
    XCTAssertFalse(panel.showing, "let go: as the drag left it")
    XCTAssertFalse(panel.dividerDragging)
    XCTAssertFalse(testDefaults.bool(forKey: "showRightPanel"), "saved shut")
    XCTAssertEqual(testDefaults.double(forKey: "rightPanelWidth"), 300, "the width before the drag, not the last one it passed")
    XCTAssertEqual(panel.savedWidth, 300)
    panel.toggleShowing()
    scheduler.advance(by: .milliseconds(10))
    XCTAssertEqual(panel.width, 300, "⌘→ opens it at the width before the drag")
    XCTAssertFalse(panel.dividerCrossed, "any other open takes the usual slide")

    // Let go over the minimum: it stays at the width the drag left. ⌘→ mid-drag: an unmarked close, and the drag's next
    // event (shut, under the minimum) changes nothing.
    panel.dragDivider(to: 330)
    panel.endDividerDrag()
    XCTAssertTrue(panel.showing)
    XCTAssertEqual(panel.width, 330)
    XCTAssertFalse(panel.dividerCrossed)
    panel.dragDivider(to: 260)
    panel.toggleShowing()
    XCTAssertFalse(panel.showing)
    XCTAssertFalse(panel.dividerCrossed, "⌘→ mid-drag slides as usual")
    panel.dragDivider(to: 100)
    XCTAssertFalse(panel.dividerCrossed)
    panel.endDividerDrag()
    XCTAssertFalse(panel.showing)

    // A shut panel dragged open: nothing until the drag reaches the minimum, then a marked open at the pointer's width.
    panel.dragDivider(to: 150)
    XCTAssertFalse(panel.showing)
    panel.dragDivider(to: 220)
    XCTAssertTrue(panel.showing)
    XCTAssertEqual(panel.width, 220)
    XCTAssertTrue(panel.dividerCrossed, "springs open")
    panel.endDividerDrag()
    XCTAssertEqual(testDefaults.double(forKey: "rightPanelWidth"), 220)
    panel.toggleShowing()
    XCTAssertFalse(panel.dividerCrossed, "the next close slides as usual")

    // ⌘→ mid-drag, after the drag shut it: it opens at the width from before the drag, not the last one it passed.
    panel.toggleShowing()
    scheduler.advance(by: .milliseconds(10))
    XCTAssertEqual(panel.width, 220)
    panel.dragDivider(to: 205)
    panel.dragDivider(to: 120)
    XCTAssertFalse(panel.showing)
    panel.toggleShowing()
    scheduler.advance(by: .milliseconds(10))
    XCTAssertEqual(panel.width, 220, "the width before the drag")
    panel.endDividerDrag()
    XCTAssertTrue(panel.showing)
  }

  func testRestoresOpenPanelFromDefaults() {
    testDefaults.set(350.0, forKey: "rightPanelWidth")
    testDefaults.set(true, forKey: "showRightPanel")
    let panel = makePanel(windowWidth: nil)
    XCTAssertEqual(panel.width, 350)
    XCTAssertEqual(panel.contentWidth, 350)
    XCTAssertTrue(panel.showing)
  }

  // MARK: - Re-fitting to the window (launch, resize, side view change)

  /// A reported case: a side page opened at 45% of an 1800 pt window, restored into a 1020 pt one.
  func testRestoredPanelIsFittedOnceTheWindowIsKnown() {
    testDefaults.set(810.0, forKey: "rightPanelWidth")
    testDefaults.set(true, forKey: "showRightPanel")
    let panel = makePanel(windowWidth: nil, sideViewType: .sideWebView)
    XCTAssertEqual(panel.width, 810, "restored as saved until the window's width is known")

    windowWidth = 1020
    panel.fitToWindow()
    XCTAssertEqual(panel.width, 459, "1020 × 0.45")
    XCTAssertEqual(panel.contentWidth, 459)
    XCTAssertEqual(testDefaults.double(forKey: "rightPanelWidth"), 810, "the chosen width isn't overwritten")
    XCTAssertTrue(testDefaults.bool(forKey: "showRightPanel"))
  }

  func testWideningTheWindowGivesTheChosenWidthBack() {
    let panel = makePanel(windowWidth: 1800, sideViewType: .sideWebView)
    panel.width = 810
    windowWidth = 1020
    panel.fitToWindow()
    XCTAssertEqual(panel.width, 459)

    windowWidth = 1440
    panel.fitToWindow()
    XCTAssertEqual(panel.width, 648, "1440 × 0.45, still below the chosen 810")
    windowWidth = 2400
    panel.fitToWindow()
    XCTAssertEqual(panel.width, 810, "never wider than the user chose")
  }

  /// A side page's card wider than its pane grows the panel for now (`temporaryWidth`): never saved, within the window's
  /// share, the person's width back when it ends or the panel closes; a drag while grown is theirs and stands.
  func testATemporaryWidthGrowsWithoutSavingAndGivesThePersonsWidthBack() {
    let panel = makePanel(windowWidth: 1600, sideViewType: .sideWebView)  // max = 720
    panel.width = 220
    panel.setTemporaryWidth(340)
    XCTAssertEqual(panel.width, 340, "grown for the card")
    XCTAssertEqual(panel.savedWidth, 220, "the person's width is kept")
    XCTAssertEqual(testDefaults.double(forKey: "rightPanelWidth"), 220, "the grown width is never saved")
    panel.setTemporaryWidth(900)
    XCTAssertEqual(panel.width, 720, "never past the window's share")
    windowWidth = 1200
    panel.fitToWindow()
    XCTAssertEqual(panel.width, 540, "a resize keeps it grown, within the new share")
    panel.setTemporaryWidth(200)
    XCTAssertEqual(panel.width, 220, "a width under the person's grows nothing")
    panel.setTemporaryWidth(nil)
    XCTAssertEqual(panel.width, 220, "back to the person's width")

    // Closed while grown: it opens next at the person's width.
    panel.setTemporaryWidth(340)
    panel.showing = false
    panel.showing = true
    scheduler.advance(by: RightPanelState.openStepDelay)
    XCTAssertEqual(panel.width, 220)
    XCTAssertNil(panel.temporaryWidth)

    // The divider dragged while grown: their width stands and is saved; the grow is dropped.
    var dropped = 0
    panel.temporaryWidthDropped = { dropped += 1 }
    panel.setTemporaryWidth(340)
    panel.width = 300
    XCTAssertEqual(dropped, 1)
    panel.setTemporaryWidth(nil)
    XCTAssertEqual(panel.width, 300, "the drag's width stays when the card closes")
    XCTAssertEqual(testDefaults.double(forKey: "rightPanelWidth"), 300)
  }

  /// A temporary width set as the panel opens (an agent's page in the hub, `AppState.fitAgentPageAtOpen`): the open goes
  /// straight to it, its content laid out at it from the first step, the person's width still the one saved. `.infinity`
  /// is the window's whole share, through a resize.
  func testATemporaryWidthSetWhileOpeningOpensStraightToItWithoutSaving() {
    let panel = makePanel(windowWidth: 1600, sideViewType: .sideWebView)  // max = 720
    panel.width = 400
    panel.showing = false
    panel.showing = true
    panel.setTemporaryWidth(.infinity)
    XCTAssertEqual(panel.contentWidth, 720, "the content laid out at the widest before the card opens")
    scheduler.advance(by: RightPanelState.openStepDelay)
    XCTAssertEqual(panel.width, 720)
    XCTAssertEqual(panel.contentWidth, 720)
    XCTAssertEqual(panel.savedWidth, 400)
    XCTAssertEqual(testDefaults.double(forKey: "rightPanelWidth"), 400, "the widest is never saved")
    windowWidth = 1200
    panel.fitToWindow()
    XCTAssertEqual(panel.width, 540, "the new window's share")
    panel.setTemporaryWidth(nil)
    XCTAssertEqual(panel.width, 400, "the person's width back")

    // Set before the open (the split screen opening on the page): the same.
    panel.showing = false
    panel.setTemporaryWidth(.infinity)
    panel.showing = true
    XCTAssertEqual(panel.contentWidth, 540)
    scheduler.advance(by: RightPanelState.openStepDelay)
    XCTAssertEqual(panel.width, 540)
    panel.showing = false
    panel.showing = true
    scheduler.advance(by: RightPanelState.openStepDelay)
    XCTAssertEqual(panel.width, 400, "a close ends it: the next open is at the person's width")

    // Closed before its open's step ran (opened and closed again at once): the widest goes with it too.
    panel.showing = false
    panel.showing = true
    panel.setTemporaryWidth(.infinity)
    panel.showing = false
    XCTAssertNil(panel.temporaryWidth)
    panel.showing = true
    scheduler.advance(by: RightPanelState.openStepDelay)
    XCTAssertEqual(panel.width, 400, "the next open is at the person's width")
  }

  func testFittingNeverClosesThePanel() {
    let panel = makePanel(windowWidth: 1000, sideViewType: .downloadManager)  // max = 220
    panel.width = 220
    windowWidth = 700
    panel.fitToWindow()
    XCTAssertEqual(panel.width, RightPanelState.minWidth, "700 × 0.22 = 154 floors at the minimum")
    XCTAssertTrue(panel.showing)
  }

  /// Downloads takes 22% of the window: under 909 pt that's below the minimum. It opens at the minimum, as fitting keeps
  /// an open one, instead of not opening (while saving the panel as shown for the next launch).
  func testANarrowSideViewOpensAtTheMinimumInANarrowWindow() {
    let panel = makePanel(windowWidth: 800, sideViewType: .downloadManager)  // 800 × 0.22 = 176
    panel.showing = true
    XCTAssertEqual(panel.contentWidth, RightPanelState.minWidth)
    scheduler.advance(by: RightPanelState.openStepDelay)
    XCTAssertEqual(panel.width, RightPanelState.minWidth)
    XCTAssertTrue(panel.showing)
    XCTAssertTrue(testDefaults.bool(forKey: "showRightPanel"))

    panel.width = 260
    XCTAssertEqual(panel.width, RightPanelState.minWidth, "a drag keeps it at the minimum, open")
    XCTAssertEqual(panel.savedWidth, 260, "the chosen width is kept for a wider window")
  }

  func testFittingLeavesAClosedOrOpeningPanelAlone() {
    let panel = makePanel(windowWidth: 1000)
    panel.fitToWindow()
    XCTAssertEqual(panel.width, 0)

    panel.showing = true
    windowWidth = 800
    panel.fitToWindow()
    XCTAssertEqual(panel.width, 0, "the open's second step sets the width")
    scheduler.advance(by: RightPanelState.openStepDelay)
    XCTAssertEqual(panel.width, 320, "800 × 0.4 at the time of the second step")
  }

  func testChangingTheSideViewTakesItsShareOfTheWindow() {
    let panel = makePanel(windowWidth: 1000, sideViewType: .sideWebView)  // max = 450
    panel.width = 450
    panel.sideViewType = .downloadManager
    XCTAssertEqual(panel.width, 220, "1000 × 0.22")
    panel.sideViewType = .sideWebView
    XCTAssertEqual(panel.width, 450, "back to the chosen width")
  }

  func testNarrowSideViewDoesNotShrinkSavedWidth() {
    let panel = makePanel(windowWidth: 1000, sideViewType: .downloadManager) // max = 220
    panel.width = 400
    XCTAssertEqual(panel.width, 220)
    XCTAssertEqual(panel.savedWidth, 400)

    panel.showing = false
    panel.sideViewType = .home
    panel.showing = true
    scheduler.advance(by: RightPanelState.openStepDelay)
    XCTAssertEqual(panel.width, 400)
  }

  func testSideViewTypePersistence_extensionPopupSavedAsExtensions() {
    let panel = makePanel(windowWidth: nil)
    panel.sideViewType = .downloadManager
    XCTAssertEqual(testDefaults.string(forKey: "sideViewType"), "downloadManager")

    panel.sideViewType = .modal(.extensionPopup(extensionID: "ext"))
    XCTAssertEqual(testDefaults.string(forKey: "sideViewType"), "extensions")

    panel.sideViewType = .modal(.other(screenName: "share"))
    XCTAssertEqual(RightPanelState(defaults: testDefaults, scheduler: scheduler).sideViewType, .home)
  }

  func testClosingExtensionPopupFallsBackToExtensions() {
    let panel = makePanel(windowWidth: nil)
    panel.width = 400
    panel.sideViewType = .modal(.extensionPopup(extensionID: "ext"))

    panel.showing = false

    XCTAssertEqual(panel.sideViewType, .extensions)
    XCTAssertFalse(panel.showing)
  }

  // MARK: - Extension side panels

  func testExtensionSidePanelTakesAClosedPanelAndGivesItBack() {
    let panel = makePanel(windowWidth: nil, sideViewType: .downloadManager)
    panel.showExtensionSidePanel("ext")
    scheduler.advance(by: RightPanelState.openStepDelay)
    XCTAssertEqual(panel.sideViewType, .modal(.extensionSidePanel(extensionID: "ext")))
    XCTAssertEqual(panel.extensionSidePanelID, "ext")
    XCTAssertTrue(panel.showing)
    XCTAssertEqual(testDefaults.string(forKey: "sideViewType"), "downloadManager", "saved as what it took the panel from")
    XCTAssertEqual(testDefaults.object(forKey: "showRightPanel") as? Bool, false, "not restored open at launch")

    panel.hideExtensionSidePanel()
    XCTAssertEqual(panel.sideViewType, .downloadManager)
    XCTAssertFalse(panel.showing)
    XCTAssertNil(panel.extensionSidePanelReturn)
  }

  func testExtensionSidePanelReplacesASideViewUntilItGoes() {
    let panel = makePanel(windowWidth: nil)
    panel.width = 400
    panel.sideViewType = .sideWebView
    var left: [String] = []
    panel.extensionSidePanelDidLeave = { left.append($0) }

    panel.showExtensionSidePanel("a")
    panel.showExtensionSidePanel("b")
    XCTAssertEqual(panel.extensionSidePanelID, "b")
    XCTAssertEqual(panel.extensionSidePanelReturn?.sideViewType, .sideWebView, "still what the first took the panel from")

    panel.hideExtensionSidePanel()
    XCTAssertEqual(panel.sideViewType, .sideWebView)
    XCTAssertTrue(panel.showing)
    XCTAssertEqual(left, [], "the panel's own changes aren't the user's")
  }

  func testClosingThePanelOverAnExtensionSidePanelClosesIt() {
    let panel = makePanel(windowWidth: nil)
    panel.width = 400
    panel.sideViewType = .extensions
    var left: [String] = []
    panel.extensionSidePanelDidLeave = { left.append($0) }
    panel.showExtensionSidePanel("ext")

    panel.showing = false

    XCTAssertEqual(left, ["ext"])
    XCTAssertFalse(panel.showing)
    XCTAssertEqual(panel.sideViewType, .extensions, "opens on what it showed before next time")
    XCTAssertNil(panel.extensionSidePanelReturn)
  }

  func testDraggingThePanelClosedOverAnExtensionSidePanelClosesIt() {
    let panel = makePanel(windowWidth: nil)
    panel.width = 400
    var left: [String] = []
    panel.extensionSidePanelDidLeave = { left.append($0) }
    panel.showExtensionSidePanel("ext")

    panel.dragDivider(to: 300)
    panel.dragDivider(to: 100)  // the drag: below the minimum, shut already
    XCTAssertEqual(left, [], "back over the minimum in the same drag, it would show the extension again")
    panel.endDividerDrag()      // its end (SplitHandle's mouse-up)

    XCTAssertEqual(left, ["ext"])
    XCTAssertEqual(panel.sideViewType, .home)
    XCTAssertNil(panel.extensionSidePanelID)
  }

  func testAnotherSideViewOverAnExtensionSidePanelClosesIt() {
    let panel = makePanel(windowWidth: nil)
    panel.width = 400
    var left: [String] = []
    panel.extensionSidePanelDidLeave = { left.append($0) }
    panel.showExtensionSidePanel("ext")

    panel.toggleSideView(.downloadManager)

    XCTAssertEqual(left, ["ext"])
    XCTAssertEqual(panel.sideViewType, .downloadManager)
    XCTAssertTrue(panel.showing)
    XCTAssertNil(panel.extensionSidePanelReturn)
    panel.hideExtensionSidePanel()
    XCTAssertEqual(panel.sideViewType, .downloadManager, "nothing to give back any more")
  }

  func testRubberBandAgainstWindowFraction() {
    let panel = makePanel(windowWidth: 1000) // max 400
    XCTAssertEqual(panel.maxWidth, 400)
    XCTAssertEqual(panel.rubberBandedWidth(350), 350)
    XCTAssertEqual(panel.rubberBandedWidth(500), 410, accuracy: 0.0001)
  }

  // MARK: - Ask Dew's quick access

  /// An entry is the panel opened on Ask Dew, or switched to it while open; not a second open, another side view, or a
  /// close.
  func testAssistantEntries() {
    let panel = makePanel(windowWidth: nil, sideViewType: .assistant)
    XCTAssertEqual(panel.assistantEntry, 0)
    panel.showing = true
    XCTAssertEqual(panel.assistantEntry, 1, "opened on Ask Dew")
    panel.showing = true
    XCTAssertEqual(panel.assistantEntry, 1, "opening while opening isn't another entry")
    scheduler.advance(by: RightPanelState.openStepDelay)
    panel.sideViewType = .downloadManager
    XCTAssertEqual(panel.assistantEntry, 1, "another side view")
    panel.sideViewType = .assistant
    XCTAssertEqual(panel.assistantEntry, 2, "switched back to it while open")
    panel.showing = false
    XCTAssertEqual(panel.assistantEntry, 2, "closing isn't an entry")
    panel.sideViewType = .downloadManager
    panel.sideViewType = .assistant
    XCTAssertEqual(panel.assistantEntry, 2, "picked while closed: not until it opens")
    panel.showing = true
    XCTAssertEqual(panel.assistantEntry, 3)
    panel.noteAssistantEntry()
    XCTAssertEqual(panel.assistantEntry, 4, "a workspace switch with it open")
  }

  /// Dragged open by its width (the split handle) on Ask Dew is one entry; the scheduled
  /// second step of an open and a resize of an open panel aren't; a view chosen while closed is that entry's.
  func testWidthOpeningIsAnEntry() {
    let panel = makePanel(windowWidth: nil, sideViewType: .assistant)
    let thread = UUID()
    panel.agentPanel = AgentPanelShown(workspaceID: nil, view: .thread(thread), entry: nil)
    panel.width = 300
    XCTAssertEqual(panel.assistantEntry, 1, "dragged open")
    XCTAssertEqual(panel.agentPanel?.entry, 1, "the chosen view is this entry's")
    panel.width = 350
    XCTAssertEqual(panel.assistantEntry, 1, "a resize")
    panel.showing = false
    panel.showing = true
    XCTAssertEqual(panel.assistantEntry, 2)
    scheduler.advance(by: RightPanelState.openStepDelay)
    XCTAssertTrue(panel.showing)
    XCTAssertEqual(panel.assistantEntry, 2, "the open's second step isn't another")
    panel.showing = false
    panel.sideViewType = .downloadManager
    panel.width = 300
    XCTAssertEqual(panel.assistantEntry, 2, "another side view dragged open")
  }

  /// Whose each entry is: the person's by default, another agent's under its input, Dew's
  /// for a card's automatic opening; a launch's restored panel is no one's.
  func testEntryOrigin() async {
    let panel = makePanel(windowWidth: nil, sideViewType: .assistant)
    XCTAssertEqual(panel.assistantEntryOrigin, .restore)
    panel.showing = true
    XCTAssertEqual(panel.assistantEntryOrigin, .person)
    panel.showing = false
    await AgentInput.during { panel.showing = true }
    XCTAssertEqual(panel.assistantEntryOrigin, .agent)
    panel.showing = false
    panel.openingAutomatically { panel.showing = true }
    XCTAssertEqual(panel.assistantEntryOrigin, .automatic)
    XCTAssertEqual(panel.assistantEntry, 3)
  }

  /// Each window's panel keeps its own view; a view chosen while closed is what its next entry opens on, and nothing is
  /// saved.
  func testQuickAccessViewIsPerWindow() {
    let first = makePanel(windowWidth: nil, sideViewType: .assistant)
    let second = RightPanelState(defaults: testDefaults, scheduler: scheduler)
    let workspace = UUID(), thread = UUID()
    first.agentPanel = AgentPanelShown(workspaceID: workspace, view: .thread(thread), entry: nil)
    XCTAssertNil(second.agentPanel, "the other window's is its own")
    first.showing = true
    XCTAssertEqual(first.agentPanel, AgentPanelShown(workspaceID: workspace, view: .thread(thread), entry: first.assistantEntry),
                   "chosen while closed: this entry's")
    second.agentPanel = AgentPanelShown(workspaceID: workspace, view: .list, entry: second.assistantEntry)
    XCTAssertEqual(first.agentPanel?.view, .thread(thread), "the other window's change doesn't move it")
    XCTAssertFalse(testDefaults.dictionaryRepresentation().keys.contains { $0.lowercased().contains("agentpanel") }, "never saved")
  }

  func testShowHoverDefaultsOff() {
    let panel = makePanel(windowWidth: nil)
    XCTAssertFalse(panel.showHover)
    panel.showHover = true
    XCTAssertTrue(panel.showHover)
    XCTAssertFalse(panel.showing, "hover mode does not open the panel by itself")
  }

  func testOnPanelStateChangeTracksOpenCloseAndViewTransitions() {
    let panel = makePanel(windowWidth: nil, sideViewType: .sideWebView)
    var states: [(Bool, SideViewType, Bool)] = []
    panel.onPanelStateChange = { states.append((panel.isShowingOrOpening, panel.sideViewType, panel.showHover)) }

    panel.showing = true
    XCTAssertEqual(states.count, 1)
    XCTAssertEqual(states.last?.0, true)
    XCTAssertEqual(states.last?.1, .sideWebView)

    // Completing the open step doesn't emit a duplicate open notification.
    scheduler.runAll()
    XCTAssertEqual(states.count, 1)

    // Width-only resize stays silent; dragging below minimum notifies close.
    panel.width = 450
    XCTAssertEqual(states.count, 1)
    panel.dragDivider(to: 100)
    XCTAssertEqual(states.count, 2)
    XCTAssertEqual(states.last?.0, false)
  }

  func testUpdateSplitReturnUpdatesOnlySplitOrClosedReturns() {
    // Direction 1: open split behind extension side panel -> destination wants closed -> persists closed and hides.
    let panel = makePanel(windowWidth: nil, sideViewType: .sideWebView)
    panel.showing = true
    scheduler.runAll()
    panel.showExtensionSidePanel("ext-a")
    panel.updateSplitReturn(wantsSideOpen: false)
    let reloadedClosed = RightPanelState(defaults: testDefaults, scheduler: scheduler)
    XCTAssertFalse(reloadedClosed.showing, "relaunch reflects updated closed return state")
    XCTAssertEqual(reloadedClosed.sideViewType, .sideWebView)
    panel.hideExtensionSidePanel()
    XCTAssertFalse(panel.isShowingOrOpening)
    XCTAssertEqual(panel.sideViewType, .sideWebView)

    // Direction 2: closed home behind extension side panel -> destination wants open -> persists open .sideWebView and restores Side Page.
    panel.sideViewType = .home
    panel.showExtensionSidePanel("ext-a")
    panel.updateSplitReturn(wantsSideOpen: true)
    let reloadedOpen = RightPanelState(defaults: testDefaults, scheduler: scheduler)
    XCTAssertTrue(reloadedOpen.showing, "relaunch reflects updated open return state")
    XCTAssertEqual(reloadedOpen.sideViewType, .sideWebView)
    panel.hideExtensionSidePanel()
    XCTAssertTrue(panel.isShowingOrOpening)
    XCTAssertEqual(panel.sideViewType, .sideWebView)

    // Open non-split panel (Downloads) behind extension side panel stays untouched.
    scheduler.runAll()
    panel.sideViewType = .downloadManager
    panel.showExtensionSidePanel("ext-a")
    panel.updateSplitReturn(wantsSideOpen: false)
    let reloadedDownloads = RightPanelState(defaults: testDefaults, scheduler: scheduler)
    XCTAssertTrue(reloadedDownloads.showing)
    XCTAssertEqual(reloadedDownloads.sideViewType, .downloadManager)
    panel.hideExtensionSidePanel()
    XCTAssertTrue(panel.isShowingOrOpening)
    XCTAssertEqual(panel.sideViewType, .downloadManager)

    // Open Ask Dew collapsed before updateSplitReturn (entering Agents / auto-collapse) persists closed and can restore Side Page.
    panel.sideViewType = .assistant
    panel.showExtensionSidePanel("ext-a")
    panel.collapseAssistantReturn()
    XCTAssertFalse(RightPanelState(defaults: testDefaults, scheduler: scheduler).showing)
    panel.updateSplitReturn(wantsSideOpen: true)
    let reloadedAgentsSide = RightPanelState(defaults: testDefaults, scheduler: scheduler)
    XCTAssertTrue(reloadedAgentsSide.showing)
    XCTAssertEqual(reloadedAgentsSide.sideViewType, .sideWebView)
    panel.hideExtensionSidePanel()
    XCTAssertTrue(panel.isShowingOrOpening)
    XCTAssertEqual(panel.sideViewType, .sideWebView)
  }

  func testNonSplitPanelStaysOnSwitchAccountsForExtensionSidePanelRoundTrip() {
    let panel = makePanel(windowWidth: nil, sideViewType: .sideWebView)
    panel.showing = true
    scheduler.runAll()
    panel.showExtensionSidePanel("ext-a")

    // Window-wide extension follows destination -> non-split panel stays open.
    XCTAssertTrue(panel.nonSplitPanelStaysOnSwitch(enteringAgents: false, autoCollapseAskDew: false, holdsAskDewOpen: false,
                                                   extensionSidePanelShowsOnDestination: true))
    // Leg 1 (A -> B): page-specific extension hides on B -> saved split return lets B's Side Page memory govern preview.
    XCTAssertFalse(panel.nonSplitPanelStaysOnSwitch(enteringAgents: false, autoCollapseAskDew: false, holdsAskDewOpen: false,
                                                    extensionSidePanelShowsOnDestination: false))

    // Land on B (closed): extension hides and panel closes.
    panel.updateSplitReturn(wantsSideOpen: false)
    panel.hideExtensionSidePanel()
    XCTAssertFalse(panel.isShowingOrOpening)
    XCTAssertNil(panel.extensionSidePanelID)

    // Leg 2 (B closed -> A): A's hidden page-specific extension will re-show on landing -> preview keeps Side covered.
    XCTAssertTrue(panel.nonSplitPanelStaysOnSwitch(enteringAgents: false, autoCollapseAskDew: false, holdsAskDewOpen: false,
                                                   extensionSidePanelShowsOnDestination: true))
    // Same when B has its own loose Side Page open and swipes back to A with a hidden page-specific extension.
    panel.showing = true
    scheduler.runAll()
    XCTAssertTrue(panel.nonSplitPanelStaysOnSwitch(enteringAgents: false, autoCollapseAskDew: false, holdsAskDewOpen: false,
                                                   extensionSidePanelShowsOnDestination: true))
    // Without a destination extension, B's open Side Page does not block a destination workspace's Side Page memory.
    XCTAssertFalse(panel.nonSplitPanelStaysOnSwitch(enteringAgents: false, autoCollapseAskDew: false, holdsAskDewOpen: false,
                                                    extensionSidePanelShowsOnDestination: false))

    // Page-specific extension hiding over open Downloads still restores Downloads.
    panel.sideViewType = .downloadManager
    panel.showExtensionSidePanel("ext-a")
    XCTAssertTrue(panel.nonSplitPanelStaysOnSwitch(enteringAgents: false, autoCollapseAskDew: false, holdsAskDewOpen: false,
                                                   extensionSidePanelShowsOnDestination: false))

    // Page-specific extension hiding over open Ask Dew follows Ask Dew's Agents and auto-collapse rules.
    panel.hideExtensionSidePanel()
    panel.sideViewType = .assistant
    panel.showExtensionSidePanel("ext-a")
    XCTAssertTrue(panel.nonSplitPanelStaysOnSwitch(enteringAgents: false, autoCollapseAskDew: false, holdsAskDewOpen: false,
                                                   extensionSidePanelShowsOnDestination: false))
    XCTAssertFalse(panel.nonSplitPanelStaysOnSwitch(enteringAgents: true, autoCollapseAskDew: false, holdsAskDewOpen: false,
                                                    extensionSidePanelShowsOnDestination: false))
    XCTAssertFalse(panel.nonSplitPanelStaysOnSwitch(enteringAgents: false, autoCollapseAskDew: true, holdsAskDewOpen: false,
                                                    extensionSidePanelShowsOnDestination: false))
    XCTAssertTrue(panel.nonSplitPanelStaysOnSwitch(enteringAgents: false, autoCollapseAskDew: true, holdsAskDewOpen: true,
                                                   extensionSidePanelShowsOnDestination: false))

    // Paired-page round-trip: returning to a paired workspace with a hidden page-specific extension keeps Side covered,
    // while a paired workspace with no returning extension shows its pair even over another open non-split panel.
    XCTAssertFalse(RightPanelState.previewSplitShowsSide(isPaired: true, wantsLooseSideOpen: false, nonSplitPanelStays: false,
                                                         extensionSidePanelShowsOnDestination: true))
    XCTAssertTrue(RightPanelState.previewSplitShowsSide(isPaired: true, wantsLooseSideOpen: false, nonSplitPanelStays: true,
                                                        extensionSidePanelShowsOnDestination: false))
    XCTAssertTrue(RightPanelState.previewSplitShowsSide(isPaired: false, wantsLooseSideOpen: true, nonSplitPanelStays: false,
                                                        extensionSidePanelShowsOnDestination: false))
    XCTAssertFalse(RightPanelState.previewSplitShowsSide(isPaired: false, wantsLooseSideOpen: true, nonSplitPanelStays: false,
                                                         extensionSidePanelShowsOnDestination: true))

    // End-to-end preview resolution: when a paired workspace still has a focused loose Side Page in `secondaryTab`
    // that `followPair` replaces with `attached` on landing, preview resolution carries `attached.id` (never `loose.id`)
    // for row/pair highlighting and extension lookup, and hands focus to primary if a returning extension covers it.
    let library = Fixture.library()
    let ws = Fixture.workspace("Paired", in: library)
    let main = Fixture.tab("https://main.example", title: "Main", in: ws)
    let loose = Fixture.tab("https://loose.example", title: "Loose", in: ws)
    let attached = Fixture.tab("https://attached.example", title: "Attached", in: ws)
    loose.displayInSideView = true
    attached.displayInSideView = true
    attached.attachedToID = main.id
    ws.primaryTab = main
    ws.secondaryTab = loose
    ws.liveState.focusedOn = .secondary

    let landed = RightPanelState.previewLandedSecondary(in: ws, agentsNewChat: false)
    XCTAssertTrue(landed === attached)
    let resolved = RightPanelState.previewFocusedTab(primary: ws.primaryTab, landedSecondary: landed, focusedOn: ws.liveState.focusedOn)
    XCTAssertTrue(resolved === attached, "paired destination resolves the pair's attached side page rather than the replaced loose side page")

    let pairPreview = RightPanelState.previewDestination(in: ws, agentsNewChat: false, looseSideRememberedOpen: false,
                                                         nonSplitPanelStays: false, extensionSidePanelShowsOnDestination: false)
    XCTAssertEqual(pairPreview, .init(splitShowsSide: true, focus: .secondary, secondaryTabID: attached.id))

    let pairCoveredByExt = RightPanelState.previewDestination(in: ws, agentsNewChat: false, looseSideRememberedOpen: false,
                                                              nonSplitPanelStays: false, extensionSidePanelShowsOnDestination: true)
    XCTAssertEqual(pairCoveredByExt, .init(splitShowsSide: false, focus: .primary, secondaryTabID: attached.id))

    // Agents New Chat clears secondaryTab to nil and hands focus to primary.
    let hub = Fixture.workspace("Agents", in: library, id: Workspace.agentsWorkspaceId)
    let hubChat = Fixture.tab("https://chat.example", title: "Chat", in: hub)
    let hubSide = Fixture.tab("https://side.example", title: "Side", in: hub)
    hubSide.displayInSideView = true
    hub.primaryTab = hubChat
    hub.secondaryTab = hubSide
    hub.liveState.focusedOn = .secondary
    let agentsNewChatPreview = RightPanelState.previewDestination(in: hub, agentsNewChat: true, looseSideRememberedOpen: true,
                                                                  nonSplitPanelStays: false, extensionSidePanelShowsOnDestination: false)
    XCTAssertEqual(agentsNewChatPreview, .init(splitShowsSide: false, focus: .primary, secondaryTabID: nil))
    let resolvedNoSide = RightPanelState.previewFocusedTab(primary: hub.primaryTab, landedSecondary: nil, focusedOn: hub.liveState.focusedOn)
    XCTAssertTrue(resolvedNoSide === hubChat, "when landedSecondary is nil (e.g. Agents New Chat), resolves primary")
  }
}

/// Blocks the calling thread (the main thread, in a test standing for a stall); synchronous, so callable from async code.
private func stallMainThread(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }
