import XCTest
@testable import DewCore

/// The Mac's clock against Dew's server (`ServerClock`), on controlled clocks: the Mac's (`now`) and the monotonic one
/// that keeps counting through sleep and ignores clock changes.
final class ServerClockTests: XCTestCase {
  private final class Clocks: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var monotonic: UInt64 = 1_000_000_000_000
    func advance(_ seconds: TimeInterval) {
      now = now.addingTimeInterval(seconds)
      monotonic += UInt64(seconds * 1e9)
    }
  }

  private func make(_ clocks: Clocks) -> ServerClock {
    ServerClock(now: { clocks.now }, monotonic: { clocks.monotonic })
  }

  private func response(date: Date?, extra: [String: String] = [:]) -> HTTPURLResponse {
    var fields = extra
    if let date { fields["Date"] = Self.httpDate(date) }
    return HTTPURLResponse(url: URL(string: "https://api.example.test/v1/me")!, statusCode: 200, httpVersion: "HTTP/1.1",
                           headerFields: fields)!
  }

  private static func httpDate(_ date: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "GMT")
    f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
    return f.string(from: date)
  }

  /// An answer that took `roundTrip` seconds, written by a server whose clock is `serverOffset` from the Mac's.
  private func answer(_ clock: ServerClock, _ clocks: Clocks, serverOffset: TimeInterval, roundTrip: TimeInterval = 0.2,
                      extra: [String: String] = [:]) {
    let sent = clock.mark()
    clocks.advance(roundTrip / 2)
    let written = clocks.now.addingTimeInterval(serverOffset)
    clocks.advance(roundTrip / 2)
    clock.record(response(date: written, extra: extra), sent: sent)
  }

  func testNoAnswerYetSaysNothing() {
    XCTAssertNil(make(Clocks()).skew())
  }

  func testTheClockIsOffOnlyPastTheMargin() {
    for (offset, expected) in [(0.0, nil), (4 * 60.0, nil), (-4 * 60.0, nil),
                               (-10 * 60.0, ServerClock.Skew.ahead), (10 * 60.0, .behind),
                               (-3 * 86_400.0, .ahead), (400 * 86_400.0, .behind)] as [(TimeInterval, ServerClock.Skew?)] {
      let clocks = Clocks()
      let clock = make(clocks)
      answer(clock, clocks, serverOffset: offset)
      XCTAssertEqual(clock.skew(), expected, "server \(offset) s from the Mac")
    }
  }

  /// A reading stays good: the Mac's clock set wrong after the answer (or right again) is seen, and a sleep in between
  /// doesn't count as the clock being off.
  func testAReadingFollowsTheMacsClockAfterwards() {
    let clocks = Clocks()
    let clock = make(clocks)
    answer(clock, clocks, serverOffset: 0)
    clocks.advance(8 * 3600)  // asleep overnight: both clocks moved
    XCTAssertNil(clock.skew())
    clocks.now = clocks.now.addingTimeInterval(-2 * 86_400)  // the Mac's clock set two days back
    XCTAssertEqual(clock.skew(), .behind)
  }

  /// An answer a cache kept (CloudFront's hour on the rates, the Mac's own URL cache) has an old `Date`: it doesn't count.
  func testCachedAnswersDontCount() {
    for extra in [["Age": "1800"], ["Cache-Control": "public, max-age=3600"], ["Cache-Control": "max-age=60"]] {
      let clocks = Clocks()
      let clock = make(clocks)
      answer(clock, clocks, serverOffset: -3600, extra: extra)
      XCTAssertNil(clock.skew(), "\(extra)")
    }
    let clocks = Clocks()
    let clock = make(clocks)
    answer(clock, clocks, serverOffset: -3600, extra: ["Cache-Control": "no-store"])
    XCTAssertEqual(clock.skew(), .ahead, "an answer made for this request counts")
  }

  /// A slow answer widens the allowance by the time it took, so it can't make a right clock look wrong.
  func testASlowAnswerAllowsForItsRoundTrip() {
    let clocks = Clocks()
    let clock = make(clocks)
    answer(clock, clocks, serverOffset: -(5 * 60 + 15), roundTrip: 40)
    XCTAssertNil(clock.skew())
  }

  func testNoDateOrAnUnreadableOneSaysNothing() {
    let clocks = Clocks()
    let clock = make(clocks)
    clock.record(response(date: nil), sent: clock.mark())
    clock.record(response(date: nil, extra: ["Date": "yesterday"]), sent: clock.mark())
    XCTAssertNil(clock.skew())
    XCTAssertEqual(ServerClock.parse("Sun, 06 Nov 1994 08:49:37 GMT"), Date(timeIntervalSince1970: 784_111_777))
  }
}
