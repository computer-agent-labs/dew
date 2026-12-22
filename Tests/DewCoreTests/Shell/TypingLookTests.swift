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

  /// Switching tabs on a reused card clears the previous tab's blur cooldown and any in-flight pulse so the new tab
  /// pulses as soon as the person clicks into a field there, while same-tab refocus suppression and switching onto an
  /// already-focused tab still pulse nothing.
  func testSwitchingTabsResetsBlurCooldownAndActivePulse() {
    let tabA = UUID(), tabB = UUID(), tabC = UUID()
    var state = TypingHalo.State()
    let duration = 0.225

    func step(_ tabID: UUID?, focused: Bool, at now: TimeInterval, shows: Bool = true) -> TypingHalo.Action {
      state.update(tabID: tabID, shows: shows, fieldFocused: focused, personJustActed: true,
                   animationsAllowed: true, reduceMotion: false, now: now, pulseDuration: duration)
    }

    // Tab A blurs, then refocusing within refocusQuiet on Tab A stays suppressed.
    XCTAssertEqual(step(tabA, focused: true, at: 10.0), .none, "initial tab entry never pulses")
    XCTAssertEqual(step(tabA, focused: false, at: 10.1), .none, "blurring records focusLostAt")
    XCTAssertEqual(step(tabA, focused: true, at: 10.2), .none, "same-tab refocus within refocusQuiet stays quiet")

    // Blur Tab A again, switch immediately to Tab B, and focus an input in Tab B within refocusQuiet of Tab A's blur.
    XCTAssertEqual(step(tabA, focused: false, at: 11.0), .none)
    XCTAssertEqual(step(tabB, focused: false, at: 11.05), .none, "switching to an unfocused tab clears prior blur cooldown")
    XCTAssertEqual(step(tabB, focused: true, at: 11.2), .startPulse,
                   "focusing a field in Tab B pulses even within refocusQuiet of Tab A's blur")

    // Switch to Tab C mid-pulse: Tab B's pulse clears and doesn't block Tab C from pulsing before Tab B's old end time.
    XCTAssertEqual(step(tabC, focused: false, at: 11.25), .clearPulse, "switching away mid-pulse clears the prior tab's glow")
    XCTAssertEqual(step(tabC, focused: true, at: 11.3), .startPulse,
                   "focusing a field in Tab C pulses even before Tab B's old pulse would have ended")

    // After Tab C's pulse finishes, switching onto an already-focused Tab A clears nothing and starts no pulse.
    XCTAssertEqual(step(tabA, focused: true, at: 12.0), .none, "switching to an already-focused tab never pulses")
  }
}
