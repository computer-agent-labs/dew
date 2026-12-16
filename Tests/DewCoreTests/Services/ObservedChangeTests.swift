import Observation
import XCTest
@testable import DewCore

/// The wait a follow loop makes instead of a timer (`ObservedChange`): it returns on a change to what it read, on a
/// notification it was given, or when its task is canceled, and not before.
@MainActor
final class ObservedChangeTests: XCTestCase {
  @Observable @MainActor final class Shown {
    var open = false
    var other = 0
  }

  @MainActor final class Waited {
    var returned = 0
  }

  private static let moved = Notification.Name("ObservedChangeTests.moved")

  /// Lets every task that's ready run, so a test can say nothing more happened.
  private func drain() async {
    for _ in 0..<200 { await Task.yield() }
  }

  private func wait(_ shown: Shown, _ waited: Waited, center: NotificationCenter) -> Task<Void, Never> {
    Task { @MainActor in
      await ObservedChange.next(of: { _ = shown.open }, notes: [.init(Self.moved, in: center)])
      waited.returned += 1
    }
  }

  func testItReturnsOnAChangeToWhatItReadAndNotBefore() async {
    let shown = Shown()
    let waited = Waited()
    let center = NotificationCenter()
    let wait = wait(shown, waited, center: center)
    await drain()
    shown.other += 1
    await drain()
    XCTAssertEqual(waited.returned, 0, "nothing it read changed")
    shown.open = true
    await wait.value
    XCTAssertEqual(waited.returned, 1)
  }

  func testItReturnsOnANotificationItWasGiven() async {
    let waited = Waited()
    let center = NotificationCenter()
    let wait = wait(Shown(), waited, center: center)
    await drain()
    center.post(name: Notification.Name("ObservedChangeTests.other"), object: nil)
    await drain()
    XCTAssertEqual(waited.returned, 0, "another notification")
    center.post(name: Self.moved, object: nil)
    await wait.value
    XCTAssertEqual(waited.returned, 1)
    // The wait is over: its observer is gone with it.
    center.post(name: Self.moved, object: nil)
    await drain()
    XCTAssertEqual(waited.returned, 1)
  }

  func testCancelingItsTaskEndsTheWait() async {
    let waited = Waited()
    let wait = wait(Shown(), waited, center: NotificationCenter())
    await drain()
    wait.cancel()
    await wait.value
    XCTAssertEqual(waited.returned, 1)
    let early = Task { @MainActor in
      withUnsafeCurrentTask { $0?.cancel() }
      await ObservedChange.next(of: {})
    }
    await early.value
  }
}
