import XCTest
@testable import DewCore

/// Send's wait for Dew's log: the first of the log, the time running out and the row being unticked ends it, and a log
/// that wasn't ready is said so in its file.
@MainActor
final class ReportLogReadingTests: XCTestCase {
  /// A log read that ends only when the test says.
  @MainActor private final class SlowLog {
    private var waiting: CheckedContinuation<String, Never>?
    private var text: String?
    var started: Bool { waiting != nil || text != nil }

    func read() async -> String {
      if let text { return text }
      return await withCheckedContinuation { waiting = $0 }
    }

    func finish(_ text: String) {
      self.text = text
      waiting?.resume(returning: text)
      waiting = nil
    }
  }

  private func reading(_ slow: SlowLog) async -> ReportLogReading {
    let log = ReportLogReading()
    log.start { await slow.read() }
    while !slow.started { await Task.yield() }
    return log
  }

  func testTheWaitEndsWhenTheLogArrivesAndSendsTheLog() async {
    let slow = SlowLog()
    let log = await reading(slow)
    XCTAssertNil(log.text, "still being read")
    XCTAssertNil(log.file)
    async let wait = log.wait(timeout: .seconds(30))
    while !log.isWaiting { await Task.yield() }
    slow.finish("12:00:00.000 [app] notice: hello")
    let result = await wait
    XCTAssertEqual(result, .arrived)
    XCTAssertEqual(log.file?.name, "dew-log.txt")
    XCTAssertEqual(log.file?.text, "12:00:00.000 [app] notice: hello")
  }

  func testTheWaitEndsAtTheTimeoutAndTheFileSaysTheLogWasntReady() async {
    let slow = SlowLog()
    let log = await reading(slow)
    let started = ContinuousClock.now
    let result = await log.wait(timeout: .milliseconds(200))
    XCTAssertEqual(result, .timedOut)
    XCTAssertLessThan(ContinuousClock.now - started, .seconds(5), "it doesn't wait for the read")
    XCTAssertNil(log.text, "the read goes on")
    XCTAssertEqual(log.file?.name, "dew-log.txt")
    XCTAssertEqual(log.file?.text, "Dew's log wasn't ready: macOS was still reading it 0 s after Send.")
    XCTAssertEqual(ReportLogReading.notReady(after: .seconds(20)), "Dew's log wasn't ready: macOS was still reading it 20 s after Send.")
    slow.finish("late")
    await log.finished()
    XCTAssertEqual(log.text, "late", "a log that comes in later still shows")
  }

  func testUntickingEndsTheWaitWithoutTheNote() async {
    let slow = SlowLog()
    let log = await reading(slow)
    async let wait = log.wait(timeout: .seconds(30))
    while !log.isWaiting { await Task.yield() }
    log.stopWaiting()
    let result = await wait
    XCTAssertEqual(result, .stopped)
    XCTAssertNil(log.file, "no note: the log was left out")
    slow.finish("x")
    await log.finished()
  }

  func testALogAlreadyInOrNoneIsntWaitedFor() async {
    let slow = SlowLog()
    slow.finish("in")
    let log = ReportLogReading()
    log.start { await slow.read() }
    await log.finished()
    let result = await log.wait(timeout: .milliseconds(1))
    XCTAssertEqual(result, .arrived)
    XCTAssertEqual(log.file?.text, "in")

    let none = ReportLogReading()
    none.none()
    let noneResult = await none.wait(timeout: .milliseconds(1))
    XCTAssertEqual(noneResult, .arrived)
    XCTAssertNil(none.file)

    let empty = ReportLogReading()
    empty.start { "" }
    await empty.finished()
    XCTAssertEqual(empty.text, "")
    XCTAssertNil(empty.file, "an empty log isn't a file")
  }
}
