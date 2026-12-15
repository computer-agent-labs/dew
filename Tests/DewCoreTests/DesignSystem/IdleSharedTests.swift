import CoreImage
@testable import DewCore
import XCTest

/// `IdleShared`: Core Image's contexts made on first use and let go once idle (the pictures' contexts and
/// `KeyColorExtraction`'s pair).
final class IdleSharedTests: XCTestCase {
  /// The releases the contexts asked for, run when the test says (any thread may ask).
  private final class Releases: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [(delay: TimeInterval, release: @Sendable () -> Void)] = []
    var delays: [TimeInterval] { lock.withLock { waiting.map(\.delay) } }
    func add(_ delay: TimeInterval, _ release: @escaping @Sendable () -> Void) { lock.withLock { waiting.append((delay, release)) } }
    /// Runs the oldest release asked for (its idle time is up).
    func runNext() { lock.withLock { waiting.removeFirst() }.release() }
    func runAll() { while !delays.isEmpty { runNext() } }
  }

  /// A pair of contexts (as `KeyColorExtraction.shared` holds) let go `after` seconds without a use.
  private func counting(after: TimeInterval?, _ releases: Releases) -> IdleShared<(CIContext, CIContext?)> {
    IdleShared(releaseAfter: after, releaseLater: { releases.add($0, $1) }) {
      (CIContext(options: [.useSoftwareRenderer: true]), CIContext(options: [.useSoftwareRenderer: true]))
    }
  }

  func testTheContextsAreMadeOnceForABurstAndLetGoWhenIdle() {
    let releases = Releases()
    let contexts = counting(after: 0.2, releases)
    XCTAssertFalse(contexts.isHeld)
    for _ in 0..<5 { contexts.use { _ in () } }
    XCTAssertEqual(contexts.made, 1, "a burst shares one pair")
    XCTAssertTrue(contexts.isHeld)
    XCTAssertEqual(releases.delays, Array(repeating: 0.2, count: 5), "each call's end asks for a release after the idle time")
    releases.runAll()
    XCTAssertFalse(contexts.isHeld, "let go once idle")
    contexts.use { _ in () }
    XCTAssertEqual(contexts.made, 2, "made again on the next call")
  }

  func testACallInsideTheIdleTimeKeepsThem() {
    let releases = Releases()
    let contexts = counting(after: 1, releases)
    contexts.use { _ in () }   // its release comes 1 s on
    contexts.use { _ in () }   // within that second: this one's release comes 1 s after it
    releases.runNext()
    XCTAssertTrue(contexts.isHeld, "the first call's release passed and must not have taken them")
    XCTAssertEqual(contexts.made, 1)
    releases.runNext()
    XCTAssertFalse(contexts.isHeld, "the last call's release takes them")
  }

  func testAContextInUseIsNeverLetGo() {
    let releases = Releases()
    let contexts = counting(after: 0.05, releases)
    contexts.use { _ in
      contexts.letGoIfIdle()          // a release while the call runs
      XCTAssertTrue(contexts.isHeld, "held while a call runs")
    }
    releases.runAll()
    XCTAssertFalse(contexts.isHeld, "let go once that call ended")
    XCTAssertEqual(contexts.made, 1)
  }

  func testCallsFromManyThreadsShareThePair() {
    let releases = Releases()
    let contexts = counting(after: 5, releases)
    DispatchQueue.concurrentPerform(iterations: 64) { _ in contexts.use { _ in Thread.sleep(forTimeInterval: 0.001) } }
    XCTAssertEqual(contexts.made, 1)
    XCTAssertTrue(contexts.isHeld)
  }

  /// The kill switch's arm (`DEW_KEYCOLOR_CONTEXTS_ALWAYS=1`): no release time, the pair stays.
  func testWithoutAReleaseTimeThePairStays() {
    let releases = Releases()
    let contexts = counting(after: nil, releases)
    contexts.use { _ in () }
    XCTAssertEqual(releases.delays, [], "no release asked for")
    XCTAssertTrue(contexts.isHeld)
    XCTAssertEqual(contexts.made, 1)
  }
}
