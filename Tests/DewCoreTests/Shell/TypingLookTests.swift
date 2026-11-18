import XCTest
@testable import DewCore

final class TypingLookTests: XCTestCase {
  func testTheHaloIsTheDefaultAndTheEnvironmentPicksTheRingOrNone() {
    let rows: [(String?, TypingLook)] = [(nil, .halo), ("", .halo), ("bogus", .halo), ("halo", .halo),
                                         ("ring", .ring), ("RING", .ring), ("none", .none)]
    for (value, look) in rows {
      XCTAssertEqual(TypingLook(environmentValue: value), look, "DEW_TYPING_LOOK=\(value ?? "unset")")
    }
  }

  /// One pulse as the person starts typing; none while typing goes on, as it stops, for a field the page focused by
  /// script, or with animations off or Reduce Motion on.
  func testTheHaloPulsesOnceWhenThePersonStartsTyping() {
    let rows: [(name: String, was: Bool, now: Bool, acted: Bool, animations: Bool, reduce: Bool, pulses: Bool)] = [
      ("person starts typing", false, true, true, true, false, true),
      ("typing goes on", true, true, true, true, false, false),
      ("typing stops", true, false, true, true, false, false),
      ("page's script focuses a field", false, true, false, true, false, false),
      ("animations off", false, true, true, false, false, false),
      ("Reduce Motion", false, true, true, true, true, false),
    ]
    for row in rows {
      XCTAssertEqual(TypingHalo.pulses(wasTyping: row.was, isTyping: row.now, personJustActed: row.acted,
                                       animationsAllowed: row.animations, reduceMotion: row.reduce), row.pulses, row.name)
    }
  }
}
