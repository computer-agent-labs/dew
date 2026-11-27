import XCTest
@testable import DewCore

/// `ToastCenter` (its 3 s / 4 s waits
/// become `ManualScheduler.advance`) plus delay, hover, "Clear all", update and regression tests.
@MainActor
final class ToastCenterTests: ShellTestCase {
  // MARK: - Helpers

  /// No dismiss handler, no main action: no dismiss button,
  /// so the 1.5 s delay applies.
  private func makeToast(id: String = UUID().uuidString, sticky: Bool = false) -> Toast {
    Toast(id: id, title: "Test notification", icon: "bell", sticky: sticky, showsDismissButton: sticky)
  }

  private func makeCenter() -> ToastCenter {
    ToastCenter(scheduler: scheduler)
  }

  private func ids(_ center: ToastCenter) -> [String] {
    center.toasts.map(\.id)
  }

  // MARK: - clearNonSticky

  func testClearNonStickyKeepsSticky() {
    let center = makeCenter()
    let sticky = makeToast(sticky: true)
    let transient = makeToast(sticky: false)
    center.post(sticky)
    center.post(transient)

    center.clearNonSticky()

    XCTAssertEqual(ids(center), [sticky.id])
  }

  func testClearNonStickyRemovesAll_whenNoneAreSticky() {
    let center = makeCenter()
    center.post(makeToast())
    center.post(makeToast())

    center.clearNonSticky()

    XCTAssertTrue(center.toasts.isEmpty)
  }

  func testClearNonStickyIsNoOp_whenEmpty() {
    let center = makeCenter()
    center.clearNonSticky()
    XCTAssertTrue(center.toasts.isEmpty)
  }

  func testClearNonStickyPreservesMultipleSticky() {
    let center = makeCenter()
    let a = makeToast(sticky: true)
    let b = makeToast(sticky: true)
    let c = makeToast(sticky: false)
    center.post(a)
    center.post(b)
    center.post(c)

    center.clearNonSticky()

    XCTAssertEqual(ids(center), [a.id, b.id])
  }

  // MARK: - scheduleDismissal / canDismiss

  /// Old: `canDismissNotifications = false`. Hover is what blocks dismissal.
  func testDismissalDoesNotFireWhenBlocked() {
    let center = makeCenter()
    center.isHovered = true
    XCTAssertFalse(center.canDismiss)
    center.post(makeToast())

    scheduler.advance(by: .seconds(3))

    XCTAssertFalse(center.toasts.isEmpty, "blocked dismissal must not clear toasts")
  }

  func testStickyNotificationsAreNotAutoDismissed() {
    let center = makeCenter()
    center.post(makeToast(sticky: true))

    scheduler.advance(by: .seconds(4))

    XCTAssertFalse(center.toasts.isEmpty, "sticky toasts must survive auto-dismissal")
  }

  func testScheduleDismissalCancelsWorkItemWhenNotificationsCleared() {
    let center = makeCenter()
    let toast = makeToast()
    center.post(toast)
    XCTAssertTrue(center.isDismissalScheduled, "dismissal should be scheduled")

    center.dismiss(id: toast.id)
    XCTAssertFalse(center.isDismissalScheduled, "dismissal should be cancelled when toasts are empty")
    XCTAssertEqual(scheduler.pendingCount, 0)
  }

  func testScheduleDismissalDoesNotSchedule_whenNotificationsEmptyFromStart() {
    let center = makeCenter()
    center.scheduleDismissal()
    XCTAssertFalse(center.isDismissalScheduled)
  }

  // MARK: - New: delays

  func testDelayIs1_5sWithoutDismissButton() {
    let center = makeCenter()
    center.post(makeToast())

    scheduler.advance(by: .milliseconds(1499))
    XCTAssertEqual(center.toasts.count, 1)

    scheduler.advance(by: .milliseconds(1))
    XCTAssertTrue(center.toasts.isEmpty)
  }

  func testDelayIs2_5sWhenAnyToastHasDismissButton() {
    let center = makeCenter()
    center.post(makeToast())
    center.post(Toast(title: "With dismiss", showsDismissButton: true))

    scheduler.advance(by: .milliseconds(2499))
    XCTAssertEqual(center.toasts.count, 2)

    scheduler.advance(by: .milliseconds(1))
    XCTAssertTrue(center.toasts.isEmpty)
  }

  func testDismissalIsScheduledFromTheLastChange() {
    let center = makeCenter()
    center.post(makeToast())
    scheduler.advance(by: .seconds(1))
    center.post(makeToast())

    scheduler.advance(by: .seconds(1))
    XCTAssertEqual(center.toasts.count, 2, "second post restarted the timer")

    scheduler.advance(by: .milliseconds(500))
    XCTAssertTrue(center.toasts.isEmpty)
  }

  func testUnhoverRestartsTheFullDelay() {
    let center = makeCenter()
    center.post(makeToast())
    scheduler.advance(by: .seconds(1))

    center.isHovered = true
    scheduler.advance(by: .seconds(10))
    XCTAssertEqual(center.toasts.count, 1)

    center.isHovered = false
    scheduler.advance(by: .milliseconds(1499))
    XCTAssertEqual(center.toasts.count, 1)
    scheduler.advance(by: .milliseconds(1))
    XCTAssertTrue(center.toasts.isEmpty)
  }

  /// A regression: after an auto-dismiss with a sticky toast present, the old handle was orphaned and a
  /// later hover could not stop it clearing a newer toast.
  func testAutoDismissHandleIsNotOrphaned_hoverStillPauses() {
    let center = makeCenter()
    center.post(makeToast(sticky: true))
    center.post(makeToast())
    scheduler.advance(by: ToastCenter.dismissDelayWithDismissButton)
    XCTAssertEqual(center.toasts.count, 1, "non-sticky cleared, sticky kept")

    let newer = makeToast()
    center.post(newer)
    center.isHovered = true
    scheduler.advance(by: .seconds(30))

    XCTAssertTrue(center.toasts.contains { $0.id == newer.id }, "hovered toast must not be auto-dismissed")
    XCTAssertFalse(center.isDismissalScheduled)
    XCTAssertEqual(scheduler.pendingCount, 0, "no orphaned dismissal left running")
  }

  // MARK: - New: stack contents

  func testVisibleToastsAreTheLastFive() {
    let center = makeCenter()
    let posted = (0..<7).map { makeToast(id: "t\($0)") }
    posted.forEach { center.post($0) }

    XCTAssertEqual(center.toasts.count, 7)
    XCTAssertEqual(center.visibleToasts.map(\.id), ["t2", "t3", "t4", "t5", "t6"])
  }

  func testDuplicateIdIsIgnored() {
    let center = makeCenter()
    XCTAssertTrue(center.post(Toast(id: "same", title: "First")))
    XCTAssertFalse(center.post(Toast(id: "same", title: "Second")))
    XCTAssertEqual(center.toasts.map(\.title), ["First"])
  }

  func testDefaultDismissButtonRule() {
    XCTAssertTrue(Toast(title: "plain").showsDismissButton)
    XCTAssertTrue(Toast(title: "sticky", sticky: true, action: .init(title: "Open") {}).showsDismissButton)
    XCTAssertFalse(Toast(title: "action", action: .init(title: "Undo") {}).showsDismissButton)
    XCTAssertEqual(Toast(title: "icon").icon, "bell.circle.fill")
  }

  // MARK: - New: update / actions / dismiss

  func testUpdateProgressDoesNotRestartTimer() {
    let center = makeCenter()
    center.post(Toast(id: "dl", title: "Downloading", showsDismissButton: false, progress: 0))
    scheduler.advance(by: .seconds(1))

    XCTAssertTrue(center.update(id: "dl") { $0.progress = 0.5 })
    XCTAssertEqual(center.toasts.first?.progress, 0.5)

    scheduler.advance(by: .milliseconds(500))
    XCTAssertTrue(center.toasts.isEmpty)
  }

  func testUpdateStickyFlagReschedules() {
    let center = makeCenter()
    center.post(Toast(id: "dl", title: "Downloading", sticky: true, progress: 0))
    XCTAssertFalse(center.isDismissalScheduled)

    center.update(id: "dl") {
      $0.progress = 1
      $0.title = "Downloaded"
      $0.sticky = false
    }
    XCTAssertTrue(center.isDismissalScheduled)
    scheduler.advance(by: ToastCenter.dismissDelayWithDismissButton)
    XCTAssertTrue(center.toasts.isEmpty)
  }

  func testUpdateUnknownIdReturnsFalse() {
    let center = makeCenter()
    XCTAssertFalse(center.update(id: "missing") { $0.title = "x" })
  }

  func testPerformActionRunsActionAndDismisses() {
    let center = makeCenter()
    let log = ShellCallLog()
    center.post(Toast(id: "undo", title: "Marked as done", action: .init(title: "Undo", shortcutHint: ["command", "Z"]) {
      log.record("undo")
    }))

    center.performAction(id: "undo")

    XCTAssertEqual(log.entries, ["undo"])
    XCTAssertTrue(center.toasts.isEmpty)
  }

  /// The slow page's toast: "Stop" is a second action that leaves the toast to it; once updated to
  /// "Stopped loading" (not sticky) it leaves on its own.
  func testSecondaryActionKeepsTheToastUntilItLeavesOnItsOwn() {
    let center = makeCenter()
    let log = ShellCallLog()
    center.post(Toast(id: "slow", title: "Still waiting for github.com…", icon: "hourglass", sticky: true, showsDismissButton: false,
                      action: .init(title: "Try Again", plain: true) { log.record("try") },
                      secondaryAction: .init(title: "Stop", plain: true) {
                        log.record("stop")
                        center.update(id: "slow") { $0.title = "Stopped loading github.com"; $0.secondaryAction = nil; $0.sticky = false }
                      }))
    scheduler.advance(by: .seconds(60))
    XCTAssertEqual(ids(center), ["slow"], "sticky while it waits")

    center.performSecondaryAction(id: "slow")

    XCTAssertEqual(log.entries, ["stop"])
    XCTAssertEqual(center.toasts.first?.title, "Stopped loading github.com", "updated in place, not dismissed")
    XCTAssertNil(center.toasts.first?.secondaryAction)
    XCTAssertTrue(center.toasts.first?.action?.plain == true)
    scheduler.advance(by: ToastCenter.dismissDelay)
    XCTAssertTrue(center.toasts.isEmpty, "then it leaves like any toast")
  }

  func testDismissRemovesOnlyThatToast() {
    let center = makeCenter()
    center.post(makeToast(id: "a"))
    center.post(makeToast(id: "b"))
    center.dismiss(id: "a")
    XCTAssertEqual(ids(center), ["b"])
  }

  // MARK: - New: Clear all

  func testClearAllAppearsAfterHovering400ms() {
    let center = makeCenter()
    center.post(makeToast())
    center.isHovered = true

    scheduler.advance(by: .milliseconds(399))
    XCTAssertFalse(center.showsClearAll)
    scheduler.advance(by: .milliseconds(1))
    XCTAssertTrue(center.showsClearAll)

    center.isHovered = false
    XCTAssertFalse(center.showsClearAll)
  }

  /// A regression: un-hovering within 0.4 s left the capsule visible.
  func testUnhoverBeforeRevealNeverShowsClearAll() {
    let center = makeCenter()
    center.post(makeToast())
    center.isHovered = true
    scheduler.advance(by: .milliseconds(200))
    center.isHovered = false

    scheduler.advance(by: .seconds(1))
    XCTAssertFalse(center.showsClearAll)
  }

  func testClearAllRemovesStickyTooAndResetsHover() {
    let center = makeCenter()
    center.post(makeToast(sticky: true))
    center.post(makeToast())
    center.isHovered = true
    scheduler.advance(by: ToastCenter.clearAllRevealDelay)

    center.clearAll()

    XCTAssertTrue(center.toasts.isEmpty)
    XCTAssertFalse(center.showsClearAll)
    XCTAssertFalse(center.isHovered)
    XCTAssertFalse(center.isDismissalScheduled)
  }

  func testHoverSurvivesDismissUntilUnmountAndRevealsClearAllOnRepost() {
    let center = makeCenter()
    center.post(makeToast(id: "first"))
    center.isHovered = true
    scheduler.advance(by: ToastCenter.clearAllRevealDelay)
    XCTAssertTrue(center.showsClearAll)

    center.dismiss(id: "first")
    XCTAssertTrue(center.toasts.isEmpty)
    XCTAssertFalse(center.showsClearAll)
    XCTAssertTrue(center.isHovered, "hover stays synced to mounted slide-out view until resetHoverIfEmpty()")

    // Reposting while still hovered inside the mounted stack reschedules Clear all.
    center.post(makeToast(id: "second"))
    scheduler.advance(by: ToastCenter.clearAllRevealDelay)
    XCTAssertTrue(center.showsClearAll)

    // Unmounting after the stack actually empties resets hover.
    center.dismiss(id: "second")
    center.resetHoverIfEmpty()
    XCTAssertFalse(center.isHovered)
    XCTAssertFalse(center.showsClearAll)
  }

  func testHoverWhileEmptyAndClearAllBeforeRevealNeverShowClearAll() {
    let center = makeCenter()
    center.isHovered = true
    scheduler.advance(by: ToastCenter.clearAllRevealDelay)
    XCTAssertFalse(center.showsClearAll)

    center.isHovered = false
    center.post(makeToast(id: "a"))
    center.isHovered = true
    scheduler.advance(by: .milliseconds(200))
    center.clearAll()
    scheduler.advance(by: ToastCenter.clearAllRevealDelay)
    XCTAssertFalse(center.showsClearAll)
    XCTAssertFalse(center.isHovered)
  }
}
