import XCTest
@testable import DewCore

/// Setup's wait for macOS's default-browser answer, with stand-ins on one clock: when macOS's call returns (and what it
/// says), when its prompt is on screen, and from when Dew reads back as the default.
@MainActor
final class DefaultBrowserWaitTests: XCTestCase {
  private struct Mac {
    var answersAt: Double?        // nil: the call never comes back
    var says = false
    var promptUntil: Double = 0
    var defaultFrom: Double?      // when Dew reads back as the default
    var promptAgain: ClosedRange<Double>?   // a second prompt (https), after a gap
    var changingFrom: Double?     // when http is Dew's
  }

  private func wait(_ mac: Mac, stopAt: Double? = nil, afterYes: Duration? = nil, onAnswer: @escaping @MainActor (Double) -> Void = { _ in }) async -> (Bool, Double) {
    let clock = ContinuousClock()
    let start = clock.now
    func now() -> Double {
      let d = clock.now - start
      return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }
    var wait = DefaultBrowserWait(
      ask: {
        guard let at = mac.answersAt else {
          try? await Task.sleep(for: .seconds(30))
          return false
        }
        try? await Task.sleep(for: .seconds(at))
        return mac.says
      },
      isDefault: { mac.defaultFrom.map { now() >= $0 } ?? false },
      promptShowing: { now() < mac.promptUntil || mac.promptAgain.map { $0.contains(now()) } == true },
      changing: { mac.changingFrom.map { now() >= $0 } ?? false },
      stopped: { stopAt.map { now() >= $0 } ?? false },
      onAnswer: { onAnswer(now()) })
    if let afterYes { wait.afterYes = afterYes }
    let result = await wait.run()
    return (result, now())
  }

  func testKeepEndsTheWaitAsMacOSAnswers() async {
    let (isDefault, at) = await wait(Mac(answersAt: 0.3, says: false, promptUntil: 0.5))
    XCTAssertFalse(isDefault)
    XCTAssertEqual(at, 0.3, accuracy: 0.15, "no wait for a change after a no")
  }

  func testThePromptGoingAwayEndsTheWaitWithoutTheCall() async {
    var answered: Double?
    let (isDefault, at) = await wait(Mac(answersAt: 1.2, says: false, promptUntil: 0.3)) { answered = $0 }
    XCTAssertFalse(isDefault)
    XCTAssertEqual(at, 0.3 + 0.25, accuracy: 0.15, "the page reads the default once the prompt has been gone 0.25 s")
    try? await Task.sleep(for: .seconds(1.1))
    XCTAssertEqual(answered ?? 0, 1.2, accuracy: 0.2, "the call's late answer still comes")
  }

  func testUseWaitsForTheChangeToReadBack() async {
    // macOS says yes as its prompt goes, and the change shows 0.5 s later: past the prompt's settle, still a yes.
    let (isDefault, at) = await wait(Mac(answersAt: 0.2, says: true, promptUntil: 0.2, defaultFrom: 0.7))
    XCTAssertTrue(isDefault)
    XCTAssertEqual(at, 0.7, accuracy: 0.15)
  }

  func testUseThatShowsBeforeTheCallReturns() async {
    let (isDefault, at) = await wait(Mac(answersAt: nil, promptUntil: 0.2, defaultFrom: 0.25))
    XCTAssertTrue(isDefault)
    XCTAssertEqual(at, 0.25, accuracy: 0.15)
  }

  func testWhileThePromptIsUpItWaits() async {
    let (isDefault, at) = await wait(Mac(answersAt: nil, promptUntil: 1.0))
    XCTAssertFalse(isDefault)
    XCTAssertGreaterThanOrEqual(at, 1.0, "Not now and Back wait for macOS's prompt")
    XCTAssertLessThan(at, 1.5)
  }

  func testALateYesStillCounts() async {
    var answered: Double?
    let (isDefault, at) = await wait(Mac(answersAt: 0.8, says: true, promptUntil: 0.1, defaultFrom: 0.8)) { answered = $0 }
    XCTAssertFalse(isDefault, "the prompt was gone and nothing had changed yet")
    XCTAssertLessThan(at, 0.6)
    try? await Task.sleep(for: .seconds(0.6))
    XCTAssertEqual(answered ?? 0, 0.8, accuracy: 0.2, "onAnswer runs once the yes is back, for the page to read it again")
  }

  func testNotNowStopsTheWaitWhileThePromptStaysAndItsAnswerStillComes() async {
    var answered: Double?
    let (isDefault, at) = await wait(Mac(answersAt: 1.0, says: true, promptUntil: 1.0, defaultFrom: 1.0), stopAt: 0.3) { answered = $0 }
    XCTAssertFalse(isDefault)
    XCTAssertEqual(at, 0.3, accuracy: 0.15)
    try? await Task.sleep(for: .seconds(1.0))
    XCTAssertEqual(answered ?? 0, 1.0, accuracy: 0.2)
  }

  func testASecondPromptForHTTPSAfterAGapDoesntEndTheWaitAsDeclined() async {
    // Use on the first prompt (http turns to Dew), 0.4 s with nothing on screen, then a second one, answered Use at 1.2.
    var mac = Mac(answersAt: 1.2, says: true, promptUntil: 0.2, defaultFrom: 1.2)
    mac.promptAgain = 0.6...1.2
    mac.changingFrom = 0.2
    let (isDefault, at) = await wait(mac)
    XCTAssertTrue(isDefault, "the gap between the two prompts isn't a no")
    XCTAssertEqual(at, 1.2, accuracy: 0.15)
  }

  func testASecondPromptLeftUpPastTheLimitStillHoldsTheWait() async {
    // http is Dew's at 0.2; the https prompt stays up from 0.4 to 1.5, past a 0.5 s limit: the limit counts only with
    // no prompt on screen, so the wait holds until the answer.
    var mac = Mac(answersAt: 1.5, says: true, promptUntil: 0.2, defaultFrom: 1.5)
    mac.promptAgain = 0.4...1.5
    mac.changingFrom = 0.2
    let (isDefault, at) = await wait(mac, afterYes: .milliseconds(500))
    XCTAssertTrue(isDefault, "not a no while macOS's second prompt is up")
    XCTAssertEqual(at, 1.5, accuracy: 0.15)
  }

  /// macOS's yes for http sets https and HTML too; a second call for https was refused and logged as a failure.
  func testMacOSIsAskedOnceForTheSchemeDewLacks() async throws {
    for (handlesHTTP, expected) in [(false, "http"), (true, "https")] {
      var asked: [String] = []
      try await DefaultBrowserAsk.run(handlesHTTP: handlesHTTP) { asked.append($0) }
      XCTAssertEqual(asked, [expected], "handlesHTTP \(handlesHTTP)")
    }
    struct Keep: Error {}
    var asked = 0
    do {
      try await DefaultBrowserAsk.run(handlesHTTP: false) { _ in asked += 1; throw Keep() }
      XCTFail("Keep is a no")
    } catch is Keep {}
    XCTAssertEqual(asked, 1)
  }
}
