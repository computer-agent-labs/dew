import XCTest
@testable import DewCore

/// Browse in peace's spam ad: what shows after each event, and late rests and bursts doing nothing (the ad
/// bursts like a bubble when the ad blocker goes on).
final class SetupAdDemoTests: XCTestCase {
  private enum Event { case enter(blocked: Bool), leave, restEnded, staleRest, burstEnded, staleBurst, on, off }

  func testTheAdFollowsTheSwitchAndIgnoresLateEvents() {
    let rows: [(name: String, played: Bool, events: [Event], phase: SetupAdDemo.Phase, playedAfter: Bool)] = [
      ("first visit, blocker on: the ad rests on the page", false, [.enter(blocked: true)], .resting, false),
      ("then the rest ends: it pops", false, [.enter(blocked: true), .restEnded], .bursting, true),
      ("then the burst ends: gone", false, [.enter(blocked: true), .restEnded, .burstEnded], .blocked, true),
      ("blocker off: the ad stays", false, [.enter(blocked: false)], .shown, false),
      ("off, then on: it pops", false, [.enter(blocked: false), .on, .burstEnded], .blocked, true),
      ("on, then off mid-burst: back, and the late burst changes nothing", false,
       [.enter(blocked: true), .restEnded, .off, .staleBurst], .shown, true),
      ("off during the rest: the late rest changes nothing", false, [.enter(blocked: true), .off, .staleRest], .shown, false),
      ("left during the rest: nothing pops after", false, [.enter(blocked: true), .leave, .staleRest], .resting, false),
      ("a visit after it popped, blocker on: clean, no second burst", true, [.enter(blocked: true)], .blocked, true),
      ("on while already gone: stays gone", true, [.enter(blocked: true), .on], .blocked, true),
    ]
    for row in rows {
      var demo = SetupAdDemo(played: row.played)
      var before = demo.generation
      for event in row.events {
        switch event {
        case .enter(let blocked): demo.enter(blocked: blocked)
        case .leave: demo.leave()
        case .restEnded: demo.restEnded(demo.generation)
        case .staleRest: demo.restEnded(before)
        case .burstEnded: demo.burstEnded(demo.generation)
        case .staleBurst: demo.burstEnded(before)
        case .on: demo.switched(on: true)
        case .off: demo.switched(on: false)
        }
        if case .enter = event { before = demo.generation }
        if case .restEnded = event { before = demo.generation }
      }
      XCTAssertEqual(demo.phase, row.phase, row.name)
      XCTAssertEqual(demo.played, row.playedAfter, "\(row.name): played")
      XCTAssertEqual(demo.showsAd, row.phase != .blocked, "\(row.name): in the layout")
    }
  }
}
