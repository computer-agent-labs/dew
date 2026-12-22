import XCTest
@testable import DewCore

final class DefaultBrowserNudgeRhythmTests: XCTestCase {
  /// `hours` into the first round.
  private func at(_ hours: Double) -> Date { Date(timeIntervalSinceReferenceDate: 800_000_000 + hours * 3600) }

  /// Declined at each hour in turn, it's hidden right up to the last one's end and shows from then on.
  func testEachDeclineHidesItUntilItsTime() {
    let cases: [(name: String, declines: [Double], back: Double)] = [
      ("first: two hours", [0], 2),
      ("second: four hours", [0, 2], 6),
      ("third: the next day, 24 hours from the first", [0, 2, 6], 24),
      ("the next day starts again: two hours", [0, 2, 6, 24], 26),
      ("then four", [0, 2, 6, 24, 26], 30),
      ("then the day after", [0, 2, 6, 24, 26, 30], 48),
      ("a day with one no counts from there", [0, 30], 32),
      ("a second no late in the round: its four hours", [0, 23], 27),
      ("a third late in the round: four hours, not one", [0, 2, 23], 27),
    ]
    for (name, declines, back) in cases {
      var rhythm = DefaultBrowserNudgeRhythm()
      for hour in declines {
        XCTAssertTrue(rhythm.allows(at: at(hour)), "\(name): it shows when it's declined at \(hour) h")
        rhythm.decline(at: at(hour))
        XCTAssertFalse(rhythm.allows(at: at(hour + 0.001)), "\(name): not on the next New Page")
      }
      XCTAssertFalse(rhythm.allows(at: at(back - 0.001)), "\(name): still hidden")
      XCTAssertTrue(rhythm.allows(at: at(back)), "\(name): back")
    }
  }

  func testAClockSetBackDoesNotHideItForGood() {
    var rhythm = DefaultBrowserNudgeRhythm()
    for hour in [0, 2, 6] { rhythm.decline(at: at(Double(hour))) }
    XCTAssertTrue(rhythm.allows(at: at(-200)))
    rhythm.decline(at: at(-200))
    XCTAssertFalse(rhythm.allows(at: at(-199)))
    XCTAssertTrue(rhythm.allows(at: at(-198)), "a round of its own")
  }

  func testItKeepsItsPlaceAcrossALaunch() throws {
    var rhythm = DefaultBrowserNudgeRhythm()
    rhythm.decline(at: at(0))
    var read = try JSONDecoder().decode(DefaultBrowserNudgeRhythm.self, from: JSONEncoder().encode(rhythm))
    XCTAssertFalse(read.allows(at: at(1)))
    read.decline(at: at(2))
    XCTAssertFalse(read.allows(at: at(5)), "the round's second no")
    XCTAssertTrue(read.allows(at: at(6)))
  }
}
