import CoreGraphics
import XCTest
@testable import DewCore

/// `dew ui`'s pointer for Dew's own hover with Dew in the background: when it counts and what ends it.
final class AgentPointerStateTests: XCTestCase {
  private let agent = CGPoint(x: 200, y: 600)
  private let real = CGPoint(x: 1500, y: 300)

  private func moved(appActive: Bool = false) -> AgentPointerState {
    var state = AgentPointerState()
    state.moved(to: agent, real: real, appActive: appActive)
    return state
  }

  func testCountsOnlyWhenMovedWithDewInTheBackground() {
    XCTAssertEqual(moved().point, agent)
    XCTAssertFalse(moved(appActive: true).counts, "with Dew active the person's pointer is the pointer")
    var state = moved()
    state.moved(to: CGPoint(x: 5, y: 5), real: real, appActive: true)
    XCTAssertFalse(state.counts, "a later move with Dew active ends it")
  }

  func testThePersonsPointerElsewhereKeepsIt() {
    var state = moved()
    XCTAssertFalse(state.check(real: CGPoint(x: 900, y: 40), realOverDew: false, appActive: false), "moving in another app")
    XCTAssertEqual(state.point, agent)
    XCTAssertFalse(state.check(real: real, realOverDew: true, appActive: false),
                   "a pointer resting over Dew's window (behind the app in front) since the move hasn't come over it")
    XCTAssertEqual(state.point, agent)
  }

  func testThePersonsPointerComingOverDewEndsIt() {
    var state = moved()
    XCTAssertTrue(state.check(real: CGPoint(x: 210, y: 590), realOverDew: true, appActive: false))
    XCTAssertFalse(state.counts)
    XCTAssertFalse(state.check(real: real, realOverDew: false, appActive: false), "once ended, nothing more to end")
  }

  func testDewBecomingActiveEndsIt() {
    var state = moved()
    XCTAssertTrue(state.check(real: real, realOverDew: false, appActive: true))
    XCTAssertFalse(state.counts)
  }
}
