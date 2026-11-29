import XCTest
import CoreGraphics
@testable import DewCore

/// The fluid workspace swipe (`WorkspaceSwipeTracker`), on a test clock: it follows the fingers, a lift lands by place
/// and speed, the spring always finishes, and a settling swipe is caught where it is.
final class WorkspaceSwipeTrackerTests: XCTestCase {
  private typealias T = WorkspaceSwipeTracker

  /// A drag of `total` workspaces in `steps` packets, 8 ms apart, from `start`; returns the clock after it.
  @discardableResult
  private func drag(_ t: inout T, _ total: CGFloat, steps: Int, from start: TimeInterval) -> TimeInterval {
    var now = start
    for _ in 0..<steps {
      now += 0.008
      t.move(by: total / CGFloat(steps), at: now)
    }
    return now
  }

  /// Steps the spring at 120 Hz until it rests (or 3 s pass); returns the time it rested.
  @discardableResult
  private func settle(_ t: inout T, from start: TimeInterval) -> TimeInterval? {
    var now = start
    while now - start < 3 {
      now += 1.0 / 120
      if t.step(to: now) { return now }
    }
    return nil
  }

  func testTheColumnFollowsTheFingersOneColumnPerWorkspace() {
    var t = T(hasPrevious: true, hasNext: true, response: 0.3)
    t.follow(at: 0)
    drag(&t, -0.3, steps: 6, from: 0)
    XCTAssertEqual(t.position, -0.3, accuracy: 0.0001)
    t.move(by: 0.5, at: 0.06)
    XCTAssertEqual(t.position, 0.2, accuracy: 0.0001, "back past where it began, toward the previous workspace")
  }

  func testPastASideWithNoWorkspaceItResists() {
    var t = T(hasPrevious: false, hasNext: true, response: 0.3)
    t.follow(at: 0)
    drag(&t, 0.6, steps: 10, from: 0)
    XCTAssertGreaterThan(t.position, 0, "it gives a little")
    XCTAssertLessThan(t.position, T.bandReach, "but never more than the band's reach")
    var end = T(hasPrevious: true, hasNext: false, response: 0.3)
    end.follow(at: 0)
    drag(&end, -3, steps: 10, from: 0)
    XCTAssertGreaterThan(end.position, -T.bandReach)
    XCTAssertLessThan(end.position, 0)
  }

  /// Lifts, each from a fresh swipe: (drag, packets, then rest before lifting, expected landing).
  func testALiftLandsByPlaceAndSpeed() {
    let rows: [(String, CGFloat, Int, TimeInterval, CGFloat)] = [
      ("a slow short drag goes back", -0.3, 40, 0, 0),
      ("a slow long drag goes over", -0.7, 40, 0, -1),
      ("a short quick flick goes over", -0.12, 3, 0, -1),
      ("a quick flick the other way goes to the previous", 0.12, 3, 0, 1),
      ("fingers that rested before lifting lift with no speed", -0.4, 3, 0.1, 0),
      ("a flick toward a side with no workspace goes back", 0.3, 3, 0, 0),
    ]
    for (name, total, steps, rest, expected) in rows {
      var t = T(hasPrevious: !name.contains("no workspace"), hasNext: true, response: 0.3)
      t.follow(at: 0)
      let end = drag(&t, total, steps: steps, from: 0)
      XCTAssertEqual(t.lift(at: end + rest), expected, name)
      let rested = settle(&t, from: end + rest)
      XCTAssertNotNil(rested, "\(name): the spring finishes on its own")
      XCTAssertEqual(t.position, expected, "\(name): it rests exactly on the workspace")
      XCTAssertEqual(t.phase, .idle)
    }
  }

  /// `slowSmooth` at the app's length (0.4 s × 0.75): a flick is at rest in under half a second.
  func testAFlickSettlesAtTheSpringsLength() {
    var t = T(hasPrevious: true, hasNext: true, response: 0.3)
    t.follow(at: 0)
    let end = drag(&t, -0.15, steps: 3, from: 0)
    t.lift(at: end)
    let rested = try! XCTUnwrap(settle(&t, from: end))
    XCTAssertEqual(rested - end, 0.38, accuracy: 0.12)
  }

  /// the ask: forward, then a swipe back before it lands, carries it back from where it was.
  func testACaughtSwipeStopsWhereItIsAndGoesBack() {
    var t = T(hasPrevious: true, hasNext: true, response: 0.3)
    t.follow(at: 0)
    let end = drag(&t, -0.15, steps: 3, from: 0)
    t.lift(at: end)
    XCTAssertEqual(t.landing, -1, "heading for the next workspace")
    t.step(to: end + 0.05)
    let there = t.position
    let heading = t.catchIt(at: end + 0.05)
    XCTAssertEqual(t.phase, .following)
    XCTAssertEqual(t.position, there, accuracy: 0.0001, "caught where it is: no jump")
    XCTAssertEqual(heading, -1, "it was going to the next workspace")
    // The app switches to the next workspace now; the column stays put on screen, measured from there.
    t.rebase(onto: -1, hasPrevious: true, hasNext: true, at: end + 0.05)
    XCTAssertEqual(t.position, there + 1, accuracy: 0.0001)
    // A slow drag back, then a flick back: both land on the workspace it began on (+1 from the next one).
    var slow = t
    let back = drag(&slow, 0.3, steps: 30, from: end + 0.05)
    XCTAssertEqual(slow.lift(at: back), 1, "carried back slowly, it lands where it began")
    settle(&slow, from: back)
    XCTAssertEqual(slow.position, 1)
    let flick = drag(&t, 0.1, steps: 3, from: end + 0.05)
    XCTAssertEqual(t.lift(at: flick), 1, "flicked back, it lands where it began")
  }

  /// Quick swipes keep going: caught past halfway, the swipe switches and is measured from the new workspace, so the
  /// next flick goes one further.
  func testAQuickSecondFlickChainsOneFurther() {
    var t = T(hasPrevious: true, hasNext: true, response: 0.3)
    t.follow(at: 0)
    var now = drag(&t, -0.15, steps: 3, from: 0)
    t.lift(at: now)
    now += 0.12
    t.step(to: now)
    XCTAssertEqual(t.catchIt(at: now), -1, "on its way to the next workspace")
    let shown = t.position
    t.rebase(onto: -1, hasPrevious: true, hasNext: true, at: now)
    XCTAssertEqual(t.position, shown + 1, accuracy: 0.0001, "the same place on screen, from the next workspace")
    now = drag(&t, -0.15, steps: 3, from: now)
    XCTAssertEqual(t.lift(at: now), -1, "the second flick goes on to the one after")
  }

  func testACaughtColumnLetGoWithNoSpeedGoesToTheNearest() {
    var t = T(hasPrevious: true, hasNext: true, response: 0.3)
    t.follow(at: 0)
    let end = drag(&t, -0.15, steps: 3, from: 0)
    t.lift(at: end)
    t.step(to: end + 0.03)
    t.catchIt(at: end + 0.03)
    let place = t.position
    t.release(at: end + 0.05)
    XCTAssertEqual(t.landing, Int(place.rounded()), "fingers whose end was lost let it settle to the nearest")
  }

  /// A flick goes to the next boundary in its direction, not past the workspace it began on the other way.
  func testAFlickBackFromALongDragGoesBackNotOnToThePrevious() {
    var t = T(hasPrevious: true, hasNext: true, response: 0.3)
    t.follow(at: 0)
    var now = drag(&t, -0.9, steps: 60, from: 0)
    now = drag(&t, 0.1, steps: 3, from: now)
    XCTAssertEqual(t.lift(at: now), 0, "from 0.8 of the way to the next, a flick back lands where it began")
  }

  func testALiftPacketThatDoesntMoveKeepsTheFlick() {
    var t = T(hasPrevious: true, hasNext: true, response: 0.3)
    t.follow(at: 0)
    let end = drag(&t, -0.12, steps: 3, from: 0)
    t.move(by: 0, at: end + 0.004)
    XCTAssertEqual(t.lift(at: end + 0.004), -1, "the lift's own packet carries no motion, and no rest either")
  }

  /// Caught on the display's clock, followed on the packets': packets queued behind a switch, timed before the frame
  /// the catch stopped it at, still read as the slow drag they are.
  func testACaughtSwipesSpeedIsMeasuredOnThePacketsClock() {
    var t = T(hasPrevious: true, hasNext: true, response: 0.3)
    t.follow(at: 0)
    let end = drag(&t, -0.15, steps: 3, from: 0)
    t.lift(at: end)
    t.step(to: end + 0.1)
    t.catchIt(at: end + 0.1, fingersAt: end + 0.04)
    let place = t.position
    let back = drag(&t, 0.12, steps: 30, from: end + 0.04)
    XCTAssertEqual(t.lift(at: back), (place + 0.12 + 0.5 * T.projection).rounded(), accuracy: 0.0001,
                   "a slow drag (0.5 workspaces/s) lands where it coasts, not as a flick")
  }

  func testMovesAfterTheLiftChangeNothing() {
    var t = T(hasPrevious: true, hasNext: true, response: 0.3)
    t.follow(at: 0)
    let end = drag(&t, -0.15, steps: 3, from: 0)
    t.lift(at: end)
    let before = t
    t.move(by: 0.5, at: end + 0.01)
    XCTAssertEqual(t, before, "momentum packets after the lift don't move the settling column")
  }
}
