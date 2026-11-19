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
  /// script, where the look doesn't show, with animations off or Reduce Motion on, for a field refocused right after it
  /// lost the focus, or while a pulse is still running.
  func testTheHaloPulsesOnceWhenThePersonStartsTyping() {
    let rows: [(name: String, rose: Bool, shows: Bool, acted: Bool, animations: Bool, reduce: Bool, lost: TimeInterval,
                running: Bool, pulses: Bool)] = [
      ("person starts typing", true, true, true, true, false, .infinity, false, true),
      ("typing goes on, or stops", false, true, true, true, false, .infinity, false, false),
      ("page's script focuses a field", true, true, false, true, false, .infinity, false, false),
      ("another pane focused, or the look off", true, false, true, true, false, .infinity, false, false),
      ("animations off", true, true, true, false, false, .infinity, false, false),
      ("Reduce Motion", true, true, true, true, true, .infinity, false, false),
      ("page refocuses its field 0.2 s after a blur", true, true, true, true, false, 0.2, false, false),
      ("back in 0.6 s after leaving the field", true, true, true, true, false, 0.6, false, true),
      ("a pulse still running", true, true, true, true, false, .infinity, true, false),
    ]
    for row in rows {
      XCTAssertEqual(TypingHalo.pulses(focusRose: row.rose, shows: row.shows, personJustActed: row.acted,
                                       animationsAllowed: row.animations, reduceMotion: row.reduce,
                                       sinceFocusLost: row.lost, pulseRunning: row.running), row.pulses, row.name)
    }
  }

  /// The strong glow on a light theme, the soft one on a dark theme.
  func testTheHaloIsStrongOnALightThemeAndSoftOnADarkOne() {
    XCTAssertEqual(TypingHaloLook.look(for: .light), TypingHaloLook(peakOpacity: 1, blur: 18, spread: 3), "light: strong")
    XCTAssertEqual(TypingHaloLook.look(for: .dark), TypingHaloLook(peakOpacity: 0.55, blur: 14, spread: 0), "dark: soft")
  }
}
