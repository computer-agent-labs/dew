import XCTest
@testable import DewCore

/// A touch display's finger on Dew's own views: which mouse events are a finger's, finger mode, the hold, the edge
/// swipe and the small targets' reach.
final class FingerInputTests: XCTestCase {
  func testMouseEventsAreAFingersWhileItIsDownAndJustAfterItLifts() {
    var s = FingerSequence()
    let p = CGPoint(x: 100, y: 100)
    XCTAssertFalse(s.isFinger(at: p, time: 0), "no finger yet")
    XCTAssertTrue(s.began(at: p, time: 1))
    XCTAssertTrue(s.fingerMode)
    XCTAssertTrue(s.isFinger(at: CGPoint(x: 400, y: 10), time: 1.2), "anywhere while down")
    s.ended(at: p, time: 2)
    let rows: [(CGPoint, TimeInterval, Bool, String)] = [
      (p, 2.0, true, "the emulated release at the lift"),
      (CGPoint(x: 103, y: 97), 2.25, true, "a move just after, within reach"),
      (CGPoint(x: 105, y: 100), 2.1, false, "past the reach"),
      (p, 2.31, false, "past the window"),
      (p, 1.9, false, "before the lift, with no finger down"),
    ]
    for (point, time, finger, why) in rows {
      XCTAssertEqual(s.isFinger(at: point, time: time), finger, why)
    }
  }

  func testFingerModeEndsWithTheFirstRealMouseEventOnly() {
    var s = FingerSequence()
    s.began(at: .zero, time: 0)
    s.ended(at: .zero, time: 0.1)
    let emulated = s.mouse(at: CGPoint(x: 1, y: 1), time: 0.15)
    XCTAssertTrue(emulated.finger)
    XCTAssertFalse(emulated.modeChanged)
    XCTAssertTrue(s.fingerMode, "the finger's own move keeps it")
    let real = s.mouse(at: CGPoint(x: 50, y: 50), time: 0.2)
    XCTAssertFalse(real.finger)
    XCTAssertTrue(real.modeChanged)
    XCTAssertFalse(s.fingerMode)
    XCTAssertFalse(s.mouse(at: CGPoint(x: 51, y: 50), time: 0.3).modeChanged, "only once")
  }

  func testTwoFingersCountAsDownUntilBothLift() {
    var s = FingerSequence()
    s.began(at: .zero, time: 0)
    s.began(at: CGPoint(x: 50, y: 0), time: 0.05)
    s.ended(at: .zero, time: 0.2)
    XCTAssertTrue(s.isFinger(at: CGPoint(x: 300, y: 300), time: 0.25), "one still down")
    s.ended(at: CGPoint(x: 50, y: 0), time: 0.3)
    XCTAssertFalse(s.isFinger(at: CGPoint(x: 300, y: 300), time: 0.35))
    s.reset()
    XCTAssertFalse(s.isFinger(at: CGPoint(x: 50, y: 0), time: 0.31), "a reset forgets the lift")
  }

  /// A lift that never came (its window went, a menu's loop took it) mustn't leave every mouse event a finger's: a plain
  /// move the emulation wouldn't send forgets the fingers.
  func testAPlainMoveAFingerCouldNotHaveSentEndsAMissedLift() {
    let rows: [(String, pressed: Bool, moved: TimeInterval?, moveAt: TimeInterval, missed: Bool)] = [
      ("while the emulation's press is down: a missed lift", true, nil, 0.4, true),
      ("before any press, just after the touch: the emulation's own first move", false, nil, 0.02, false),
      ("no press, a still finger 4 s on", false, nil, 4, false),
      ("no press, no touch event for over 5 s: a missed lift", false, nil, 5.5, true),
      ("no press, a finger that moved 1 s ago", false, 4.8, 5.8, false),
    ]
    for row in rows {
      var s = FingerSequence()
      s.began(at: .zero, time: 0)
      if row.pressed { s.pressSeen() }
      if let t = row.moved { s.moved(time: t) }
      XCTAssertEqual(s.missedLift(moveAt: row.moveAt), row.missed, row.0)
      XCTAssertEqual(s.down, row.missed ? 0 : 1, row.0)
      XCTAssertEqual(s.isFinger(at: CGPoint(x: 200, y: 200), time: row.moveAt), !row.missed, "\(row.0): the move is the mouse's")
    }
    var letGo = FingerSequence()
    letGo.began(at: .zero, time: 0)
    letGo.pressSeen()
    letGo.pressReleased()
    XCTAssertFalse(letGo.missedLift(moveAt: 0.4), "the emulation let go of its press with the finger down: its moves may follow")
    var lifted = FingerSequence()
    XCTAssertFalse(lifted.missedLift(moveAt: 1), "no finger down: nothing missed")
    lifted.began(at: .zero, time: 0)
    lifted.pressSeen()
    lifted.ended(at: nil, time: 0.2)
    XCTAssertFalse(lifted.pressed, "a lift ends the press")
    XCTAssertFalse(lifted.isFinger(at: .zero, time: 0.25), "a lift with no window to place it leaves no lift window")
  }

  func testHoldLiftedOpensTheMenuMovedPicksUpAndCanceledDrops() {
    var lifted = FingerHold(at: CGPoint(x: 10, y: 10))
    XCTAssertEqual(lifted.moved(to: CGPoint(x: 15, y: 14)), FingerHold.Step.none, "under the pickup distance")
    XCTAssertEqual(lifted.ended(), .menu(CGPoint(x: 10, y: 10)))
    XCTAssertEqual(lifted.canceled(), FingerHold.Step.none, "a scroll took it: no menu")

    var moved = FingerHold(at: CGPoint(x: 10, y: 10))
    XCTAssertEqual(moved.moved(to: CGPoint(x: 10, y: 21)), .pickUp(CGPoint(x: 10, y: 21)))
    XCTAssertEqual(moved.moved(to: CGPoint(x: 11, y: 22)), .carry(CGPoint(x: 11, y: 22)), "once picked up, every move carries")
    XCTAssertEqual(moved.ended(), .drop(CGPoint(x: 11, y: 22)))
    XCTAssertEqual(moved.canceled(), .drop(CGPoint(x: 11, y: 22)))
  }

  func testEdgeSwipeRevealsOnlyGoingInFromTheEdge() {
    XCTAssertNil(EdgeSwipe(inward: 17, across: 0), "too far from the edge")
    let rows: [([(CGFloat, CGFloat)], EdgeSwipe.Result, String)] = [
      ([(10, 300), (20, 302), (29, 303)], .reveal, "in 24 pt, nearly straight"),
      ([(10, 300), (20, 302)], .tracking, "not far enough yet"),
      ([(10, 300), (12, 320)], .failed, "along the edge"),
      ([(10, 300), (-5, 300)], .failed, "outward"),
      ([(10, 300), (35, 330)], .failed, "as much along as in"),
    ]
    for (path, result, why) in rows {
      var swipe = EdgeSwipe(inward: 5, across: 300)!
      var last = EdgeSwipe.Result.tracking
      for (inward, across) in path { last = swipe.moved(inward: inward, across: across) }
      XCTAssertEqual(last, result, why)
    }
    var revealed = EdgeSwipe(inward: 0, across: 0)!
    XCTAssertEqual(revealed.moved(inward: 30, across: 0), .reveal)
    XCTAssertEqual(revealed.moved(inward: -50, across: 0), .reveal, "decided once")
  }

  func testAPressGoesToTheTargetItIsOnElseTheNearestWithinReach() {
    let check = CGRect(x: 100, y: 0, width: 25, height: 24)
    let more = CGRect(x: 75, y: 0, width: 25, height: 24)
    let divider = CGRect(x: 300, y: 0, width: 8, height: 400)
    let targets: [(frame: CGRect, reach: CGFloat)] = [(more, FingerReach.reach), (check, FingerReach.reach),
                                                       (divider, FingerReach.edgeReach)]
    let rows: [(CGPoint, Int?, String)] = [
      (CGPoint(x: 110, y: 10), 1, "on ✓"),
      (CGPoint(x: 130, y: 10), 1, "5 pt past ✓"),
      (CGPoint(x: 132, y: 10), nil, "7 pt past ✓"),
      (CGPoint(x: 100, y: 10), 0, "on the line between them: the first"),
      (CGPoint(x: 110, y: 29), 1, "5 pt below ✓"),
      (CGPoint(x: 289, y: 100), 2, "11 pt beside the divider"),
      (CGPoint(x: 287, y: 100), nil, "13 pt beside it"),
    ]
    for (point, index, why) in rows {
      XCTAssertEqual(FingerReach.nearest(to: point, in: targets), index, why)
    }
  }
}
