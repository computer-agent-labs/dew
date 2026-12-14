import XCTest
@testable import DewCore

/// A vertical list in a sideways strip: which scrolls it keeps and which it hands to the strip (`ScrollAxisRouter`).
final class ScrollAxisRouterTests: XCTestCase {
  private typealias Kind = ScrollAxisRouter<String>.Kind

  /// One scroll event: its name, what it is to its gesture, its deltas, and when it happened (nil: a frame after the one
  /// before, as a gesture's events come).
  private struct Step {
    var name: String
    var kind: Kind
    var dx: CGFloat = 0
    var dy: CGFloat = 0
    var time: TimeInterval?
  }

  private func began(_ name: String) -> Step { Step(name: name, kind: .start) }
  private func moved(_ name: String, dx: CGFloat = 0, dy: CGFloat = 0) -> Step { Step(name: name, kind: .move, dx: dx, dy: dy) }
  private func ended(_ name: String) -> Step { Step(name: name, kind: .end) }
  private func momentum(_ name: String, _ kind: Kind, dx: CGFloat = 0, dy: CGFloat = 0, at time: TimeInterval? = nil) -> Step {
    Step(name: name, kind: kind, dx: dx, dy: dy, time: time)
  }
  private func tick(_ name: String, dx: CGFloat = 0, dy: CGFloat = 0) -> Step { Step(name: name, kind: .wheel, dx: dx, dy: dy) }

  /// What each step handed on, in order, as "name>strip" or "name>list"; a held step hands on nothing yet.
  private func route(_ steps: [Step], router: inout ScrollAxisRouter<String>) -> [String] {
    var now: TimeInterval = 100
    return steps.flatMap { step in
      now = step.time ?? now + 0.016
      return router.take(step.name, kind: step.kind, dx: step.dx, dy: step.dy, time: now).map { "\($0.event)>\($0.sideways ? "strip" : "list")" }
    }
  }

  private func route(_ steps: [Step]) -> [String] {
    var router = ScrollAxisRouter<String>()
    return route(steps, router: &router)
  }

  func testGesturesGoTheWayTheirFirstPointsLeanMomentumIncluded() {
    let cases: [(String, [Step], [String])] = [
      ("sideways, its momentum too",
       [began("may"), began("began"), moved("a", dx: -12, dy: 1), moved("b", dx: -20, dy: 3), ended("ended"),
        momentum("m1", .momentumStart, dx: -30), momentum("m2", .momentumMove, dx: -10), momentum("m3", .momentumEnd)],
       ["may>strip", "began>strip", "a>strip", "b>strip", "ended>strip", "m1>strip", "m2>strip", "m3>strip"]),
      ("vertical stays the list's, its momentum too",
       [began("began"), moved("a", dx: 1, dy: -8), moved("b", dy: -14), ended("ended"), momentum("m1", .momentumStart, dy: -20)],
       ["began>list", "a>list", "b>list", "ended>list", "m1>list"]),
      ("a diagonal leaning sideways stays sideways when it turns",
       [began("began"), moved("a", dx: 9, dy: 6), moved("b", dx: 2, dy: 15), moved("c", dy: 30)],
       ["began>strip", "a>strip", "b>strip", "c>strip"]),
      ("a diagonal leaning down stays the list's when it turns",
       [began("began"), moved("a", dx: 6, dy: 9), moved("b", dx: 20, dy: 1)],
       ["began>list", "a>list", "b>list"]),
      ("an exact diagonal is the list's",
       [began("began"), moved("a", dx: 5, dy: -5)],
       ["began>list", "a>list"]),
      ("a 1 pt sideways twitch at the start of a slow vertical swipe doesn't decide it",
       [began("began"), moved("a", dx: 1), moved("b", dy: 1), moved("c", dy: 2), moved("d", dy: 2)],
       ["began>list", "a>list", "b>list", "c>list", "d>list"]),
      ("a gesture that ends before the slop goes the way it leaned",
       [began("began"), moved("a", dx: -2), ended("ended")],
       ["began>strip", "a>strip", "ended>strip"]),
      ("a touch that lifts without moving is the list's",
       [began("may"), ended("lifted")],
       ["may>list", "lifted>list"]),
      ("a gesture first seen mid-way decides from its first points",
       [moved("a", dx: 14, dy: 2), moved("b", dy: 9)],
       ["a>strip", "b>strip"]),
    ]
    for (name, steps, expected) in cases {
      XCTAssertEqual(route(steps), expected, name)
    }
  }

  func testEachGestureDecidesAgain() {
    var router = ScrollAxisRouter<String>()
    XCTAssertEqual(route([began("1"), moved("1a", dx: 20), momentum("1m", .momentumStart, dx: 10)], router: &router),
                   ["1>strip", "1a>strip", "1m>strip"])
    XCTAssertEqual(route([began("2"), moved("2a", dy: 20)], router: &router), ["2>list", "2a>list"])
  }

  /// A list sees the middle of a gesture whose start it never saw (the strip moved another card under a still pointer):
  /// that gesture decides for itself, not with the list's last one.
  func testAGestureSeenMidWayDoesntKeepTheLastOnesWay() {
    let cases: [(String, [Step], [String])] = [
      ("after a vertical scroll ended, a sideways move seen mid-way goes to the strip",
       [began("1"), moved("1a", dy: -12), ended("1e"), moved("2a", dx: -15), moved("2b", dx: -15)],
       ["1>list", "1a>list", "1e>list", "2a>strip", "2b>strip"]),
      ("after a vertical scroll's momentum ended, another gesture's momentum going sideways goes to the strip",
       [began("1"), moved("1a", dy: -12), ended("1e"), momentum("1m", .momentumStart, dy: -10), momentum("1z", .momentumEnd),
        momentum("2m", .momentumMove, dx: -20)],
       ["1>list", "1a>list", "1e>list", "1m>list", "1z>list", "2m>strip"]),
      ("a lift with none of its gesture before it goes to the strip, and the momentum after it decides from its own points",
       [ended("e"), momentum("m", .momentumStart, dx: -20), momentum("n", .momentumMove, dx: -10)],
       ["e>strip", "m>strip", "n>strip"]),
      ("a momentum's end with none of it before it goes to the strip",
       [momentum("z", .momentumEnd)],
       ["z>strip"]),
      ("after a slow vertical lift with no momentum, another gesture's momentum seconds later decides from its own points",
       [began("1"), moved("1a", dy: -12), ended("1e"), momentum("2m", .momentumStart, dx: -20, at: 105), momentum("2n", .momentumMove, dx: -10)],
       ["1>list", "1a>list", "1e>list", "2m>strip", "2n>strip"]),
      ("momentum that doesn't follow straight on from a gesture's end belongs to another gesture",
       [began("1"), moved("1a", dx: -12), ended("1e"), moved("2a", dx: -15), momentum("3m", .momentumStart, dy: -20)],
       ["1>strip", "1a>strip", "1e>strip", "2a>strip", "3m>list"]),
    ]
    for (name, steps, expected) in cases {
      XCTAssertEqual(route(steps), expected, name)
    }
  }

  func testWheelTicksGoTheWayEachLeans() {
    XCTAssertEqual(route([tick("down", dy: -3), tick("right", dx: 3), tick("mostly down", dx: 1, dy: 2)]),
                   ["down>list", "right>strip", "mostly down>list"])
    // A tick between a gesture's held start and its move doesn't hand the stale start on with it.
    var router = ScrollAxisRouter<String>()
    XCTAssertEqual(route([began("began"), tick("tick", dx: 4), moved("a", dy: 5)], router: &router), ["tick>strip", "a>list"])
  }
}
