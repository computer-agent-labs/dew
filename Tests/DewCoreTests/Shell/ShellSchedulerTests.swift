import XCTest
@testable import DewCore

/// `ManualScheduler` (test double) and `ClockScheduler` (production) semantics, including the cancellation guarantee
/// a `try? await Task.sleep` delay doesn't give.
@MainActor
final class ShellSchedulerTests: XCTestCase {
  // MARK: - ManualScheduler

  func testManualSchedulerRunsInDueOrderThenScheduleOrder() {
    let scheduler = ManualScheduler()
    let log = ShellCallLog()
    scheduler.schedule(after: .milliseconds(20)) { log.record("b") }
    scheduler.schedule(after: .milliseconds(10)) { log.record("a") }
    scheduler.schedule(after: .milliseconds(20)) { log.record("c") }

    scheduler.advance(by: .milliseconds(15))
    XCTAssertEqual(log.entries, ["a"])
    XCTAssertEqual(scheduler.now, .milliseconds(15))

    scheduler.advance(by: .milliseconds(5))
    XCTAssertEqual(log.entries, ["a", "b", "c"])
    XCTAssertEqual(scheduler.pendingCount, 0)
  }

  func testManualSchedulerCancelSuppresses() {
    let scheduler = ManualScheduler()
    let log = ShellCallLog()
    let work = scheduler.schedule(after: .milliseconds(10)) { log.record() }
    work.cancel()
    work.cancel()

    scheduler.advance(by: .seconds(1))
    XCTAssertEqual(log.count, 0)
    XCTAssertTrue(work.isCancelled)
    XCTAssertEqual(scheduler.pendingCount, 0)
  }

  func testManualSchedulerRunsNestedWorkDueWithinTheWindow() {
    let scheduler = ManualScheduler()
    let log = ShellCallLog()
    scheduler.schedule(after: .milliseconds(10)) {
      log.record("outer")
      scheduler.schedule(after: .milliseconds(10)) { log.record("inner") }
    }

    scheduler.advance(by: .milliseconds(15))
    XCTAssertEqual(log.entries, ["outer"])
    scheduler.advance(by: .milliseconds(5))
    XCTAssertEqual(log.entries, ["outer", "inner"])
  }

  func testManualSchedulerRunAll() {
    let scheduler = ManualScheduler()
    let log = ShellCallLog()
    scheduler.schedule(after: .seconds(5)) { log.record("late") }
    scheduler.schedule(after: .seconds(1)) { log.record("early") }
    scheduler.runAll()
    XCTAssertEqual(log.entries, ["early", "late"])
    XCTAssertEqual(scheduler.now, .seconds(5))
  }

  // MARK: - ClockScheduler (real clock, short delays)

  func testClockSchedulerRunsAfterDelay() async throws {
    let scheduler = ClockScheduler()
    let log = ShellCallLog()
    scheduler.schedule(after: .milliseconds(1)) { log.record() }

    for _ in 0..<200 where log.count == 0 {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(log.count, 1)
  }

  func testClockSchedulerCancelledWorkNeverRuns() async throws {
    let scheduler = ClockScheduler()
    let log = ShellCallLog()
    let work = scheduler.schedule(after: .milliseconds(20)) { log.record() }
    work.cancel()

    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(log.count, 0, "a cancelled delay must be suppressed, not run early")
  }

  func testClockSchedulerUsesInjectedClock() async throws {
    let scheduler = ClockScheduler(clock: SuspendingClock())
    let log = ShellCallLog()
    scheduler.schedule(after: .zero) { log.record() }
    for _ in 0..<200 where log.count == 0 {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(log.count, 1)
  }
}
