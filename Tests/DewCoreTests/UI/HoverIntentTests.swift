import XCTest
@testable import DewCore

@MainActor
final class HoverIntentTests: XCTestCase {
  /// Deterministic clock for `HoverIntent`: advances simulated time without real waits.
  @MainActor
  private final class FakeClock {
    private struct Entry {
      let id: Int
      let fireAt: TimeInterval
      var cancelled = false
      let work: @MainActor () -> Void
    }

    var now: TimeInterval = 0
    private var nextID = 0
    private var entries: [Entry] = []

    var activePendingCount: Int { entries.filter { !$0.cancelled }.count }

    func schedule(_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> HoverIntent.Cancel {
      nextID += 1
      let id = nextID
      entries.append(Entry(id: id, fireAt: now + delay, work: work))
      return { [weak self] in
        guard let self, let idx = self.entries.firstIndex(where: { $0.id == id }) else { return }
        self.entries[idx].cancelled = true
      }
    }

    func advance(by delta: TimeInterval) {
      let target = now + delta
      while true {
        let ready = entries.enumerated()
          .filter { !$0.element.cancelled && $0.element.fireAt <= target + 1e-12 }
          .min { a, b in
            if a.element.fireAt != b.element.fireAt { return a.element.fireAt < b.element.fireAt }
            return a.element.id < b.element.id
          }
        guard let next = ready else { break }
        let entry = entries.remove(at: next.offset)
        now = max(now, entry.fireAt)
        entry.work()
      }
      now = target
    }
  }

  func testQuickPassNeverActivates() {
    let clock = FakeClock()
    var events: [Bool] = []
    let intent = HoverIntent(delay: HoverIntentTiming.reaction, schedule: clock.schedule) { events.append($0) }

    XCTAssertFalse(intent.setHovering(true))
    XCTAssertTrue(intent.isHovered)
    XCTAssertFalse(intent.isActive)
    XCTAssertTrue(intent.isPending)

    clock.advance(by: HoverIntentTiming.reaction * 0.75)
    XCTAssertFalse(intent.isActive)

    XCTAssertFalse(intent.setHovering(false))
    XCTAssertFalse(intent.isHovered)
    XCTAssertFalse(intent.isActive)
    XCTAssertFalse(intent.isPending)
    XCTAssertEqual(clock.activePendingCount, 0)

    clock.advance(by: 1.0)
    XCTAssertFalse(intent.isActive)
    XCTAssertTrue(events.isEmpty)
  }

  func testSettledHoverActivatesOnceAndExitsImmediately() {
    let clock = FakeClock()
    var events: [Bool] = []
    let intent = HoverIntent(delay: HoverIntentTiming.reaction, schedule: clock.schedule) { events.append($0) }

    intent.setHovering(true)
    // Repeated moves while hovering must not reset or duplicate the timer.
    clock.advance(by: 0.08)
    intent.setHovering(true)
    XCTAssertEqual(clock.activePendingCount, 1)

    clock.advance(by: 0.08)
    XCTAssertTrue(intent.isActive)
    XCTAssertFalse(intent.isPending)
    XCTAssertEqual(events, [true])

    // Leaving clears immediately.
    XCTAssertTrue(intent.setHovering(false))
    XCTAssertFalse(intent.isActive)
    XCTAssertEqual(events, [true, false])

    // Redundant exit is a no-op.
    XCTAssertFalse(intent.setHovering(false))
    XCTAssertEqual(events, [true, false])
  }

  func testReenteringRestartsFullDwellAndIgnoresOldTimer() {
    let clock = FakeClock()
    var events: [Bool] = []
    let intent = HoverIntent(delay: 0.16, schedule: clock.schedule) { events.append($0) }

    intent.setHovering(true)
    clock.advance(by: 0.12)
    intent.setHovering(false)
    intent.setHovering(true)

    // At 0.16 (old deadline) it must still be inactive; only 0.04s elapsed on the new hover.
    clock.advance(by: 0.04)
    XCTAssertFalse(intent.isActive)
    XCTAssertTrue(events.isEmpty)

    // Remaining 0.12s completes the new dwell.
    clock.advance(by: 0.12)
    XCTAssertTrue(intent.isActive)
    XCTAssertEqual(events, [true])
  }

  func testResetSilentlyClearsWithoutFiringCallback() {
    let clock = FakeClock()
    var events: [Bool] = []
    let intent = HoverIntent(delay: 0.16, schedule: clock.schedule) { events.append($0) }

    intent.setHovering(true)
    clock.advance(by: 0.16)
    XCTAssertEqual(events, [true])

    intent.reset()
    XCTAssertFalse(intent.isHovered)
    XCTAssertFalse(intent.isActive)
    XCTAssertFalse(intent.isPending)
    XCTAssertEqual(events, [true], "reset clears silently without firing onChange")

    // Pending timer also cancelled silently.
    intent.setHovering(true)
    intent.reset()
    clock.advance(by: 1.0)
    XCTAssertFalse(intent.isActive)
    XCTAssertEqual(events, [true])
  }

  func testZeroDelayActivatesSynchronously() {
    let clock = FakeClock()
    var events: [Bool] = []
    let intent = HoverIntent(delay: 0, schedule: clock.schedule) { events.append($0) }

    XCTAssertTrue(intent.setHovering(true))
    XCTAssertTrue(intent.isActive)
    XCTAssertEqual(clock.activePendingCount, 0)
    XCTAssertEqual(events, [true])
  }

  func testActivateNowCompletesPendingDwellAndCancelsTimer() {
    let clock = FakeClock()
    var events: [Bool] = []
    let intent = HoverIntent(delay: HoverIntentTiming.reaction, schedule: clock.schedule) { events.append($0) }

    // Unhovered: no-op.
    XCTAssertFalse(intent.activateNow())
    XCTAssertFalse(intent.isActive)
    XCTAssertTrue(events.isEmpty)

    // Hovered and waiting: fast click activates immediately and cancels the pending timer.
    intent.setHovering(true)
    XCTAssertTrue(intent.isPending)
    XCTAssertEqual(clock.activePendingCount, 1)

    XCTAssertTrue(intent.activateNow())
    XCTAssertTrue(intent.isActive)
    XCTAssertFalse(intent.isPending)
    XCTAssertEqual(clock.activePendingCount, 0)
    XCTAssertEqual(events, [true])

    // Already active, and original deadline passing: no duplicate callbacks.
    XCTAssertFalse(intent.activateNow())
    clock.advance(by: 1.0)
    XCTAssertEqual(events, [true])
  }
}
