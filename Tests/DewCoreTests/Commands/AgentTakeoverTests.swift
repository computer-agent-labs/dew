@testable import DewCore
import XCTest

final class AgentTakeoverTests: XCTestCase {
  typealias Takeover = AgentTakeover<String>
  let page = UUID()
  let other = UUID()
  let t0 = Date(timeIntervalSince1970: 1_000_000)

  func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

  /// A page an agent clicked on at t0 (its command ended at once).
  func acted() -> Takeover {
    var takeover = Takeover()
    takeover.agentBegan(on: page, key: "claude")
    takeover.agentEnded(on: page, now: t0)
    return takeover
  }

  func testNothingIsWatchedUntilAnAgentActs() {
    var takeover = Takeover()
    XCTAssertTrue(takeover.watched(now: t0).isEmpty)
    XCTAssertNil(takeover.person(.click, on: page, now: t0))
    XCTAssertNil(takeover.pointer(at: CGPoint(x: 1, y: 1), over: page, now: t0))
    XCTAssertNil(takeover.pointer(at: CGPoint(x: 9, y: 9), over: page, now: t0))
    XCTAssertTrue(takeover.pauses.isEmpty)
  }

  func testWatchedWhileRunningAndForAWhileAfter() {
    var takeover = Takeover()
    takeover.agentBegan(on: page, key: "claude")
    XCTAssertTrue(takeover.isWatching(page, now: at(1000)), "a command still running keeps it watched")
    takeover.agentEnded(on: page, now: t0)
    XCTAssertTrue(takeover.isWatching(page, now: at(Takeover.watchFor - 1)))
    XCTAssertFalse(takeover.isWatching(page, now: at(Takeover.watchFor + 1)))
    takeover.expire(now: at(Takeover.watchFor + 1))
    XCTAssertTrue(takeover.watched(now: at(Takeover.watchFor + 1)).isEmpty)
  }

  func testClickScrollOrKeysOnAWatchedPagePauseIt() {
    for input in [Takeover.Input.click, .scroll, .keys] {
      var takeover = acted()
      XCTAssertEqual(takeover.person(input, on: page, now: at(2)), page, "\(input)")
      XCTAssertEqual(takeover.pauses[page]?.input, input)
      XCTAssertEqual(takeover.pauses[page]?.key, "claude")
      XCTAssertNil(takeover.person(input, on: page, now: at(3)), "already paused: not paused again")
    }
  }

  func testInputElsewhereOrAfterTheWatchDoesNothing() {
    var takeover = acted()
    XCTAssertNil(takeover.person(.click, on: other, now: at(1)), "another page")
    XCTAssertNil(takeover.person(.click, on: nil, now: at(1)), "not on a page")
    XCTAssertNil(takeover.person(.click, on: page, now: at(Takeover.watchFor + 1)), "the watch ran out")
    XCTAssertTrue(takeover.pauses.isEmpty)
  }

  func testPointerMovingOverThePagePausesItButARestingOneDoesNot() {
    var takeover = acted()
    // Resting there when the agent came: the first look is no move, nor is staying put.
    XCTAssertNil(takeover.pointer(at: CGPoint(x: 100, y: 100), over: page, now: at(1)))
    XCTAssertNil(takeover.pointer(at: CGPoint(x: 100, y: 100), over: page, now: at(2)))
    XCTAssertEqual(takeover.pointer(at: CGPoint(x: 104, y: 101), over: page, now: at(3)), page)
    XCTAssertEqual(takeover.pauses[page]?.input, .pointer)
  }

  func testAMouseMovedEventIsAMoveTheSampledPointerNeedsTwoLooks() {
    var takeover = acted()
    XCTAssertEqual(takeover.pointer(at: CGPoint(x: 300, y: 300), over: page, now: at(1), from: .event), page, "a moved event over the page")
    takeover = acted()
    // The sampled pointer sitting still while events report another place (a test's posted moves) isn't movement.
    takeover.pointer(at: CGPoint(x: 5, y: 5), over: page, now: at(1), from: .sampled)
    XCTAssertNil(takeover.pointer(at: CGPoint(x: 300, y: 300), over: nil, now: at(1.1), from: .event))
    XCTAssertNil(takeover.pointer(at: CGPoint(x: 5, y: 5), over: page, now: at(1.2), from: .sampled))
  }

  func testPointerMovingElsewhereDoesNothing() {
    var takeover = acted()
    takeover.pointer(at: CGPoint(x: 0, y: 0), over: nil, now: at(1))
    XCTAssertNil(takeover.pointer(at: CGPoint(x: 50, y: 0), over: nil, now: at(2)))
    XCTAssertNil(takeover.pointer(at: CGPoint(x: 90, y: 0), over: other, now: at(3)))
    XCTAssertTrue(takeover.pauses.isEmpty)
  }

  func testAPointerPauseHandsBackOnceThePointerHasBeenOffThePage() {
    // A pointer-only pause: handed back once the pointer has been off the page a while, not while it's over it.
    var takeover = acted()
    takeover.pointer(at: CGPoint(x: 0, y: 0), over: page, now: at(1))
    takeover.pointer(at: CGPoint(x: 5, y: 0), over: page, now: at(2))
    XCTAssertEqual(takeover.pauses[page]?.held, false)
    takeover.pointer(at: CGPoint(x: 5, y: 0), over: page, now: at(2 + Takeover.pointerLeftFor + 1))
    XCTAssertTrue(takeover.expire(now: at(2 + Takeover.pointerLeftFor + 1.5)).isEmpty, "resting over it keeps it the person's")
    takeover.pointer(at: CGPoint(x: 5, y: 0), over: page, now: at(9.9))
    takeover.pointer(at: CGPoint(x: 900, y: 0), over: nil, now: at(10))
    XCTAssertTrue(takeover.expire(now: at(10 + Takeover.pointerLeftFor - 0.5)).isEmpty, "not yet")
    XCTAssertEqual(takeover.expire(now: at(10 + Takeover.pointerLeftFor)), [page], "handed back once it's been off the page a while")
  }

  func testAPointerPauseNeedsResumeOnceThePersonClicksOrTypes() {
    var takeover = acted()
    takeover.pointer(at: CGPoint(x: 0, y: 0), over: page, now: at(1))
    takeover.pointer(at: CGPoint(x: 5, y: 0), over: page, now: at(2))
    takeover.person(.keys, on: page, now: at(3))
    XCTAssertEqual(takeover.pauses[page]?.held, true)
    takeover.pointer(at: CGPoint(x: 900, y: 0), over: nil, now: at(4))
    XCTAssertTrue(takeover.expire(now: at(60)).isEmpty, "the pointer leaving doesn't hand back what the person typed into")
    takeover.resume(page, now: at(61))
    XCTAssertNil(takeover.pauses[page])
  }

  func testAClickPauseNeedsResume() {
    var takeover = acted()
    takeover.person(.click, on: page, now: at(1))
    takeover.pointer(at: CGPoint(x: 900, y: 0), over: nil, now: at(2))
    XCTAssertTrue(takeover.expire(now: at(30)).isEmpty)
  }

  func testAfterResumeThePointerCrossingThePageDoesNothingForAMoment() {
    var takeover = acted()
    takeover.person(.click, on: page, now: at(1))
    // Resume agent is on the card's edge, or on the page: the pointer then crosses the page on its way elsewhere.
    takeover.pointer(at: CGPoint(x: 0, y: 0), over: nil, now: at(2))
    takeover.resume(page, now: at(2))
    XCTAssertNil(takeover.pointer(at: CGPoint(x: 10, y: 50), over: page, now: at(2.5)))
    XCTAssertNil(takeover.pointer(at: CGPoint(x: 20, y: 300), over: page, now: at(2 + Takeover.resumeGrace - 0.1)))
    XCTAssertEqual(takeover.pointer(at: CGPoint(x: 30, y: 310), over: page, now: at(2 + Takeover.resumeGrace)), page, "after that, it does")
  }

  func testAfterResumeAClickPausesAtOnce() {
    var takeover = acted()
    takeover.person(.click, on: page, now: at(1))
    takeover.resume(page, now: at(2))
    XCTAssertEqual(takeover.person(.click, on: page, now: at(2.1)), page)
  }

  func testResumeWatchesThePageAfresh() {
    var takeover = acted()
    takeover.person(.keys, on: page, now: at(15))
    takeover.resume(page, now: at(60))
    XCTAssertTrue(takeover.isWatching(page, now: at(60 + Takeover.watchFor - 1)), "the agent's turn: watched from the hand back")
    XCTAssertEqual(takeover.person(.click, on: page, now: at(61)), page)
  }

  func testAPauseNobodyWaitsOnEndsWhenThePersonLeavesItAlone() {
    var takeover = acted()
    takeover.person(.click, on: page, now: at(1))
    takeover.person(.keys, on: page, now: at(50))
    XCTAssertTrue(takeover.expire(now: at(50 + Takeover.idleEndsAfter - 1)).isEmpty, "used lately")
    XCTAssertEqual(takeover.expire(now: at(50 + Takeover.idleEndsAfter)), [page])
    XCTAssertNil(takeover.pauses[page])
    XCTAssertTrue(takeover.watched(now: at(50 + Takeover.idleEndsAfter)).isEmpty)
  }

  func testAPauseSomeoneWaitsOnStays() {
    var takeover = acted()
    takeover.person(.click, on: page, now: at(1))
    takeover.beginWaiting(on: page, key: "claude")
    XCTAssertTrue(takeover.expire(now: at(10_000)).isEmpty)
    XCTAssertNotNil(takeover.pauses[page])
    takeover.endWaiting(on: page, key: "claude")
    XCTAssertEqual(takeover.expire(now: at(10_000)), [page])
  }

  func testAPausedPageStaysWatchedPastTheWatch() {
    var takeover = acted()
    takeover.person(.click, on: page, now: at(1))
    takeover.expire(now: at(Takeover.watchFor + 5))
    XCTAssertTrue(takeover.watched(now: at(Takeover.watchFor + 5)).contains(page), "the person's use keeps the pause going")
    takeover.person(.keys, on: page, now: at(Takeover.watchFor + 5))
    XCTAssertEqual(takeover.pauses[page]?.lastInput, at(Takeover.watchFor + 5))
  }

  func testOnlyWhoseTurnItIsIsPublished() {
    var takeover = acted()
    takeover.person(.click, on: page, now: at(1))
    let before = takeover.pausedBy
    takeover.person(.keys, on: page, now: at(2))
    takeover.pointer(at: CGPoint(x: 1, y: 1), over: page, now: at(3), from: .event)
    XCTAssertEqual(takeover.pausedBy, before, "the person's use changes nothing the views read")
    XCTAssertEqual(before, [page: "claude"])
  }

  func testStopEndsThatAgentsPausesOnly() {
    var takeover = acted()
    takeover.agentBegan(on: other, key: "codex")
    takeover.person(.click, on: page, now: at(1))
    takeover.person(.click, on: other, now: at(1))
    XCTAssertEqual(takeover.stopped(["claude"]), [page])
    XCTAssertNil(takeover.pauses[page])
    XCTAssertNotNil(takeover.pauses[other])
  }

  func testStoppingOneAgentKeepsThePagePausedForAnotherThatWaits() {
    var takeover = acted()
    takeover.person(.click, on: page, now: at(1))
    takeover.beginWaiting(on: page, key: "claude")
    takeover.beginWaiting(on: page, key: "codex")
    XCTAssertTrue(takeover.stopped(["claude"]).isEmpty, "codex still waits: the page stays paused")
    XCTAssertEqual(takeover.pausedBy[page], "codex", "now codex's turn")
    takeover.endWaiting(on: page, key: "claude")
    XCTAssertTrue(takeover.isWaited(on: page))
  }

  func testASessionsEndEndsItsPauseWhenNoOtherAgentWaits() {
    var takeover = acted()
    takeover.person(.click, on: page, now: at(1))
    takeover.beginWaiting(on: page, key: "claude")
    XCTAssertEqual(takeover.stopped(["claude"]), [page], "the pause goes with it, rather than handing the page on")
    XCTAssertNil(takeover.pauses[page])
  }

  func testForgetDropsAClosedPage() {
    var takeover = acted()
    takeover.person(.click, on: page, now: at(1))
    takeover.forget(page)
    XCTAssertNil(takeover.pauses[page])
    XCTAssertFalse(takeover.isWatching(page, now: at(2)))
  }

  func testAHeldPauseOutlastsThePageLeavingTheWindowAndComingBack() {
    var takeover = acted()
    takeover.person(.click, on: page, now: at(1))
    takeover.beginWaiting(on: page, key: "claude")
    // Another page in front for a while (the person copying something): nothing over this one, nothing from it.
    for second in stride(from: 2.0, through: 40, by: 0.5) { takeover.pointer(at: CGPoint(x: second, y: 0), over: nil, now: at(second)) }
    XCTAssertTrue(takeover.expire(now: at(40)).isEmpty, "still the person's")
    // Back, and using it again: still paused, the click's pause.
    takeover.person(.keys, on: page, now: at(41))
    XCTAssertEqual(takeover.pauses[page]?.held, true)
    XCTAssertEqual(takeover.pausedBy[page], "claude")
  }
}

final class AgentCursorGeometryTests: XCTestCase {
  typealias G = AgentCursorGeometry

  func testAtNoZoomCSSPixelsArePoints() {
    let facts = G.PageFacts(rect: CGRect(x: 10, y: 20, width: 100, height: 30), point: CGPoint(x: 60, y: 35), innerWidth: 800)
    XCTAssertEqual(G.highlight(facts, viewSize: CGSize(width: 800, height: 600)), CGRect(x: 10, y: 20, width: 100, height: 30))
    XCTAssertEqual(G.viewPoint(facts.point!, facts: facts, viewWidth: 800), CGPoint(x: 60, y: 35))
  }

  func testPageZoomScalesByTheViewOverTheViewport() {
    // 150 %: an 800 pt view shows 533.33 CSS pixels.
    let facts = G.PageFacts(rect: CGRect(x: 10, y: 20, width: 100, height: 30), point: nil, innerWidth: 800 / 1.5)
    let box = G.highlight(facts, viewSize: CGSize(width: 800, height: 600))!
    XCTAssertEqual(box.minX, 15, accuracy: 0.001)
    XCTAssertEqual(box.minY, 30, accuracy: 0.001)
    XCTAssertEqual(box.width, 150, accuracy: 0.001)
    XCTAssertEqual(box.height, 45, accuracy: 0.001)
  }

  func testPinchZoomTakesTheVisibleOffsetAndScale() {
    let facts = G.PageFacts(rect: CGRect(x: 300, y: 200, width: 40, height: 20), point: CGPoint(x: 320, y: 210), innerWidth: 800,
                            visualScale: 2, visualOffset: CGPoint(x: 250, y: 150))
    XCTAssertEqual(G.highlight(facts, viewSize: CGSize(width: 800, height: 600)), CGRect(x: 100, y: 100, width: 80, height: 40))
    XCTAssertEqual(G.viewPoint(facts.point!, facts: facts, viewWidth: 800), CGPoint(x: 140, y: 120))
  }

  /// DevTools docked beside the page: the page is only part of its view, 500 pt wide from x = 300 (docked left). Its CSS
  /// pixels scale by the page's width, not the view's, and start where the page does (the agent's pointer and pointings
  /// drew too big and too far left before).
  func testAPageBesideDockedDevToolsIsPlacedAtItsOwnFrame() {
    let page = CGRect(x: 300, y: 0, width: 500, height: 600)
    let facts = G.PageFacts(rect: CGRect(x: 10, y: 20, width: 100, height: 30), point: CGPoint(x: 60, y: 35), innerWidth: 500,
                            pageFrame: page)
    XCTAssertEqual(G.highlight(facts, viewSize: CGSize(width: 800, height: 600)), CGRect(x: 310, y: 20, width: 100, height: 30))
    XCTAssertEqual(G.viewPoint(facts.point!, facts: facts, viewWidth: 800), CGPoint(x: 360, y: 35))
    // Page zoom on top: 125 % in the 500 pt page.
    let zoomed = G.PageFacts(rect: CGRect(x: 8, y: 16, width: 80, height: 24), point: nil, innerWidth: 400, pageFrame: page)
    XCTAssertEqual(G.highlight(zoomed, viewSize: CGSize(width: 800, height: 600)), CGRect(x: 310, y: 20, width: 100, height: 30))
  }

  func testNoBoxForNothingOutOfViewOrMostOfThePage() {
    let size = CGSize(width: 800, height: 600)
    XCTAssertNil(G.highlight(G.PageFacts(rect: nil, point: CGPoint(x: 1, y: 1), innerWidth: 800), viewSize: size), "a frame Dew can't see into")
    XCTAssertNil(G.highlight(G.PageFacts(rect: CGRect(x: 5, y: 5, width: 0, height: 10), point: nil, innerWidth: 800), viewSize: size))
    XCTAssertNil(G.highlight(G.PageFacts(rect: CGRect(x: 5, y: 900, width: 50, height: 10), point: nil, innerWidth: 800), viewSize: size))
    XCTAssertNil(G.highlight(G.PageFacts(rect: CGRect(x: 0, y: 0, width: 800, height: 500), point: nil, innerWidth: 800), viewSize: size),
                 "a box round most of the page says nothing")
    XCTAssertNotNil(G.highlight(G.PageFacts(rect: CGRect(x: -20, y: 10, width: 60, height: 20), point: nil, innerWidth: 800), viewSize: size),
                    "partly in view")
  }

  func testFactsFromThePage() {
    let facts = G.PageFacts(json: ["iw": 1280, "vs": 1.5, "vx": 10, "vy": 20, "rect": [1, 2, 3, 4], "point": [5, 6]])
    XCTAssertEqual(facts, G.PageFacts(rect: CGRect(x: 1, y: 2, width: 3, height: 4), point: CGPoint(x: 5, y: 6), innerWidth: 1280,
                                      visualScale: 1.5, visualOffset: CGPoint(x: 10, y: 20)))
    XCTAssertNil(G.PageFacts(json: ["rect": [1, 2, 3, 4]]), "no viewport width")
    XCTAssertEqual(G.PageFacts(json: ["iw": 800])?.rect, nil)
  }
}
