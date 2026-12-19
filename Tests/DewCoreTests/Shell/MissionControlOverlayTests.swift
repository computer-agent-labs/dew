import CoreGraphics
import XCTest
@testable import DewCore

/// The Mission Control overlay's logic. The window lists are the ones the probe read on a test Mac (macOS 27.2.1, two
/// 1600×1000 displays) and in its macOS 26.6.2 and 15.7.7 VMs (2026-11-17).
final class MissionControlOverlayTests: XCTestCase {
  private let main = CGRect(x: 0, y: 0, width: 1600, height: 1000)
  private let second = CGRect(x: 1600, y: 0, width: 1600, height: 1000)

  private func w(_ owner: String, _ layer: Int, _ rect: CGRect, on: Bool = true) -> WindowServerWindow {
    WindowServerWindow(owner: owner, layer: layer, bounds: rect, isOnScreen: on)
  }

  private func dewWindows() -> [WindowServerWindow] {
    [w("Dew", 0, CGRect(x: 120, y: 368, width: 520, height: 432)), w("Dew", 0, CGRect(x: 680, y: 368, width: 520, height: 432)),
     w("Finder", 0, CGRect(x: 715, y: 77, width: 866, height: 412))]
  }

  // MARK: macOS 27 (WindowManager)

  private func idle27() -> [WindowServerWindow] {
    dewWindows() + [w("Dock", 20, main), w("WindowManager", -2147483624, main), w("WindowManager", -2147483624, second),
                    w("WindowManager", -2147483622, main), w("Window Server", 2147483630, CGRect(x: 1576, y: 1, width: 28, height: 28))]
  }

  func testMacOS27() {
    let screens = [main, second]
    XCTAssertEqual(MissionControlDetector.state(of: idle27(), screens: screens), .none)
    let shields = [w("WindowManager", 19, main), w("WindowManager", 19, second)]
    let bars = [w("WindowManager", 14, CGRect(x: 0, y: 0, width: 1600, height: 96)),
                w("WindowManager", 14, CGRect(x: 1600, y: 0, width: 1600, height: 96))]
    let labels = [w("WindowManager", 0, CGRect(x: 713, y: 478, width: 173, height: 30))]
    XCTAssertEqual(MissionControlDetector.state(of: idle27() + shields + bars + labels, screens: screens), .missionControl)
    XCTAssertEqual(MissionControlDetector.state(of: idle27() + [shields[1], bars[1]], screens: screens), .missionControl,
                   "on the second display only")
    XCTAssertEqual(MissionControlDetector.state(of: idle27() + shields + labels, screens: screens), .appExpose, "no Spaces bar")
    // The pointer on the Spaces bar: it grows to 202 pt and shows its Spaces' thumbnails (layer 15).
    let expanded = [w("WindowManager", 14, CGRect(x: 0, y: 0, width: 1600, height: 202)), w("WindowManager", 14, CGRect(x: 1600, y: 0, width: 1600, height: 202)),
                    w("WindowManager", 15, CGRect(x: 565, y: 13, width: 174, height: 129))]
    XCTAssertEqual(MissionControlDetector.state(of: idle27() + shields + expanded, screens: screens), .missionControl, "Spaces bar open")
    XCTAssertEqual(MissionControlDetector.state(of: idle27() + shields + [w("WindowManager", 14, CGRect(x: 0, y: 0, width: 1600, height: 600))], screens: screens),
                   .appExpose, "a screen-wide layer-14 window much taller than a bar isn't one")
    XCTAssertEqual(MissionControlDetector.state(of: idle27() + [w("WindowManager", 18, main), w("WindowManager", 18, second)], screens: screens),
                   .showDesktop)
    // Closing: the shields are listed off screen for a moment, then go.
    let closing = idle27() + shields.map { w($0.owner, $0.layer, $0.bounds, on: false) } + bars
    XCTAssertEqual(MissionControlDetector.state(of: closing, screens: screens), .none)
    // Full screen: the Dock's bar goes to layer 27 and the wallpaper slides.
    XCTAssertEqual(MissionControlDetector.state(of: dewWindows() + [w("Dock", 27, main), w("WindowManager", -2147483624, main.offsetBy(dx: 1052, dy: 0))],
                                                screens: screens), .none)
  }

  // MARK: macOS 15 and 26 (Dock)

  private func idle26() -> [WindowServerWindow] { dewWindows() + [w("Dock", -2147483624, main), w("Dock", 20, main)] }

  func testMacOS15And26() {
    XCTAssertEqual(MissionControlDetector.state(of: idle26(), screens: [main]), .none)
    XCTAssertEqual(MissionControlDetector.state(of: idle26() + [w("Dock", 18, main), w("Dock", 20, main)], screens: [main]), .missionControl)
    XCTAssertEqual(MissionControlDetector.state(of: idle26() + [w("Dock", 20, main, on: false)], screens: [main]), .none,
                   "its windows come off screen first, then the shield")
    XCTAssertEqual(MissionControlDetector.state(of: idle26() + [w("Dock", 18, main), w("Dock", 20, main, on: false)], screens: [main]), .appExpose)
    XCTAssertEqual(MissionControlDetector.state(of: idle26() + [w("Dock", 18, main)], screens: [main]), .showDesktop)
    // Once the pointer has been on the Spaces bar, Mission Control's own window is at layer 0 (15.7.7 and 26.6.2).
    XCTAssertEqual(MissionControlDetector.state(of: idle26() + [w("Dock", 18, main), w("Dock", 0, main), w("Dock", 20, CGRect(x: 1109, y: 653, width: 93, height: 30))],
                                                screens: [main]), .missionControl)
    // After a Mission Control the pointer opened the Spaces bar in, its layer-0 window goes with it (15.7.7, 26.6.2): the
    // App Exposé and Show Desktop that follow read as the shield and the Dock's bar, not Mission Control.
    XCTAssertEqual(MissionControlDetector.state(of: idle26(), screens: [main]), .none, "right after it closed: the bar alone")
    XCTAssertNotEqual(MissionControlDetector.state(of: idle26() + [w("Dock", 18, main)], screens: [main]), .missionControl)
    // Launchpad (15): the Dock's windows at layers 27 and 29.
    XCTAssertEqual(MissionControlDetector.state(of: dewWindows() + [w("Dock", 27, main), w("Dock", 29, main)], screens: [main]), .none)
  }

  func testAnotherAppsWindowCoveringTheScreenIsntMissionControl() {
    let state = MissionControlDetector.state(of: idle26() + [w("Keynote", 18, main), w("Keynote", 20, main), w("Finder", 19, main)], screens: [main])
    XCTAssertEqual(state, .none)
  }

  func testScreenFrames() {
    // AppKit: the main display at the origin, a second one to its right and lower (y up).
    let frames = MissionControlDetector.screenFrames([CGRect(x: 0, y: 0, width: 1600, height: 1000), CGRect(x: 1600, y: -200, width: 1920, height: 1080)])
    XCTAssertEqual(frames, [CGRect(x: 0, y: 0, width: 1600, height: 1000), CGRect(x: 1600, y: 120, width: 1920, height: 1080)])
    XCTAssertEqual(MissionControlDetector.screenFrames([]), [])
  }

  func testWindowFromInfo() {
    let info: [String: Any] = [kCGWindowOwnerName as String: "WindowManager", kCGWindowLayer as String: NSNumber(value: 19),
                               kCGWindowNumber as String: NSNumber(value: 21300), kCGWindowIsOnscreen as String: NSNumber(value: true),
                               kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 1600, height: 1000).dictionaryRepresentation]
    XCTAssertEqual(WindowServerWindow(info: info), WindowServerWindow(number: 21300, owner: "WindowManager", layer: 19, bounds: main, isOnScreen: true))
    XCTAssertNil(WindowServerWindow(info: [kCGWindowLayer as String: NSNumber(value: 0)]))
  }

  // MARK: The setting

  func testGroupingSetting() {
    XCTAssertFalse(MissionControlGrouping.isOn(nil), "missing: off, the Dock's default")
    XCTAssertTrue(MissionControlGrouping.isOn(NSNumber(value: true)))
    XCTAssertTrue(MissionControlGrouping.isOn(NSNumber(value: 1)))
    XCTAssertFalse(MissionControlGrouping.isOn(NSNumber(value: 0)))
    XCTAssertTrue(MissionControlGrouping.isOn("YES"))
    XCTAssertFalse(MissionControlGrouping.isOn("no"))
    XCTAssertFalse(MissionControlGrouping.isOn(["a"]))
    XCTAssertEqual(MissionControlGrouping.domain, "com.apple.dock")
    XCTAssertEqual(MissionControlGrouping.key, "expose-group-apps")
  }

  /// "Switch to a Space with open windows": off when either key is, as macOS reads them. System Settings writes only the
  /// global one, so a Mac with the switch turned off there has the Dock's key missing.
  func testSpaceSwitchingSetting() {
    let rows: [(global: Any?, dock: Any?, on: Bool, label: String)] = [
      (nil, nil, true, "neither stored: on, macOS's default"),
      (false, nil, false, "turned off in System Settings: the global key alone"),
      (nil, false, false, "the Dock's own key off"),
      (true, false, false, "global on, the Dock's key off"),
      (false, true, false, "global off, the Dock's key on"),
      (true, true, true, "both on"),
      (NSNumber(value: 0), nil, false, "a number"),
      ("NO", nil, false, "a string"),
    ]
    for row in rows {
      XCTAssertEqual(SpaceSwitching.isOn(global: row.global, dock: row.dock), row.on, row.label)
    }
  }

  // MARK: Lines and sizes

  func testLines() {
    XCTAssertEqual(MissionControlOverlayLines.title, "Dew is here")
    XCTAssertNil(MissionControlOverlayLines.lines(windowCount: 1, workspaceTitle: "Research").workspaceTitle, "one window: no second line")
    XCTAssertEqual(MissionControlOverlayLines.lines(windowCount: 2, workspaceTitle: "Research").workspaceTitle, "Research")
    XCTAssertNil(MissionControlOverlayLines.lines(windowCount: 3, workspaceTitle: nil).workspaceTitle, "a mini-window's page with no workspace")
  }

  func testMetrics() {
    let big = MissionControlOverlayMetrics(windowSize: CGSize(width: 1440, height: 900))
    XCTAssertEqual(big.iconSide, 198)
    XCTAssertEqual(big.titleSize, 71)
    XCTAssertEqual(big.workspaceSize, 50)
    XCTAssertEqual(big.cardPaddingH, 63)
    XCTAssertEqual(big.cardPaddingV, 44)
    XCTAssertEqual(big.cardRadius, 59)
    XCTAssertLessThan(MissionControlOverlayMetrics.washOpacity, 0.2, "the page stays visible around the card")
    XCTAssertLessThan(MissionControlOverlayMetrics.cardOpacity, 0.9, "the card is see-through too")
    XCTAssertLessThanOrEqual(MissionControlOverlayMetrics.blurStrength, 0.75, "a light blur: the page stays recognizable")
    XCTAssertEqual(MissionControlOverlayMetrics(windowSize: CGSize(width: 3000, height: 2000)).iconSide, 220, "capped")
    XCTAssertEqual(MissionControlOverlayMetrics(windowSize: CGSize(width: 400, height: 400)).iconSide, 96, "a small mini-window: the floor")
  }

  // MARK: Show and hide

  func testShowsOnlyInMissionControlWithGroupingOff() {
    var m = MissionControlOverlayMachine()
    XCTAssertEqual(m.observed(.none, groupingOn: false), .none)
    XCTAssertEqual(m.observed(.appExpose, groupingOn: false), .none)
    XCTAssertEqual(m.observed(.showDesktop, groupingOn: false), .none)
    XCTAssertEqual(m.observed(.missionControl, groupingOn: true), .none, "grouping on: Mission Control groups apps itself")
    XCTAssertFalse(m.wantsOpenChecks)
    XCTAssertEqual(m.observed(.missionControl, groupingOn: false), .show)
    XCTAssertTrue(m.isShown)
    XCTAssertTrue(m.wantsOpenChecks)
    XCTAssertEqual(m.observed(.missionControl, groupingOn: false), .none, "already shown")
    XCTAssertEqual(m.observed(.none, groupingOn: false), .hide)
    XCTAssertFalse(m.wantsOpenChecks)
  }

  func testGroupingTurnedOnWhileShownHides() {
    var m = MissionControlOverlayMachine()
    _ = m.observed(.missionControl, groupingOn: false)
    XCTAssertEqual(m.observed(.missionControl, groupingOn: true), .hide)
  }

  func testClosingHidesAndStaysHiddenUntilMissionControlIsGone() {
    var m = MissionControlOverlayMachine()
    _ = m.observed(.missionControl, groupingOn: false)
    XCTAssertEqual(m.ended(), .hide)
    XCTAssertTrue(m.isClosing)
    XCTAssertTrue(m.wantsOpenChecks, "keeps checking until it's gone")
    XCTAssertEqual(m.observed(.missionControl, groupingOn: false), .none, "its windows are still listed while it closes")
    XCTAssertEqual(m.observed(.none, groupingOn: false), .none)
    XCTAssertFalse(m.isClosing)
    XCTAssertFalse(m.wantsOpenChecks)
    XCTAssertEqual(m.observed(.missionControl, groupingOn: false), .show, "the next Mission Control")
  }

  /// Mission Control laid its windows out again (another window opened or closed) and a Dew thumbnail grew: the overlay
  /// goes, and comes back once Mission Control is still open and its thumbnails have settled.
  func testAClosingThatDoesntCloseExpires() {
    var m = MissionControlOverlayMachine()
    _ = m.observed(.missionControl, groupingOn: false, at: 10, settled: true)
    XCTAssertEqual(m.ended(at: 10.0), .hide, "a thumbnail grew")
    XCTAssertEqual(m.observed(.missionControl, groupingOn: false, at: 10.07, settled: false), .none, "still growing")
    XCTAssertEqual(m.observed(.missionControl, groupingOn: false, at: 10.3, settled: true), .none, "settled, but too soon: a real close is still on its way")
    XCTAssertEqual(m.observed(.missionControl, groupingOn: false, at: 10.6, settled: false), .none, "moving again")
    XCTAssertEqual(m.observed(.missionControl, groupingOn: false, at: 10.67, settled: true), .show, "still open and still after 0.5 s: back")
    XCTAssertFalse(m.isClosing)
  }

  /// A real close: Mission Control's windows go before the closing expires, so the overlay doesn't come back.
  func testARealCloseDoesntComeBack() {
    var m = MissionControlOverlayMachine()
    _ = m.observed(.missionControl, groupingOn: false, at: 5, settled: true)
    XCTAssertEqual(m.ended(at: 5.0), .hide)
    XCTAssertEqual(m.observed(.missionControl, groupingOn: false, at: 5.2, settled: false), .none)
    XCTAssertEqual(m.observed(.missionControl, groupingOn: false, at: 5.27, settled: true), .none, "the windows landed, the shield is still listed")
    XCTAssertEqual(m.observed(.none, groupingOn: false, at: 5.33, settled: true), .none)
    XCTAssertFalse(m.wantsOpenChecks)
  }

  func testSettled() {
    let a = CGSize(width: 985, height: 548)
    XCTAssertTrue(MissionControlCloseDetector.isSettled(previous: [1: a, 2: a], current: [1: a, 2: CGSize(width: 985.5, height: 548)]))
    XCTAssertFalse(MissionControlCloseDetector.isSettled(previous: [1: a], current: [1: CGSize(width: 989, height: 549)]))
    XCTAssertFalse(MissionControlCloseDetector.isSettled(previous: [:], current: [1: a]), "nothing to compare with")
    XCTAssertFalse(MissionControlCloseDetector.isSettled(previous: [1: a], current: [:]))
    XCTAssertFalse(MissionControlCloseDetector.isSettled(previous: [1: a], current: [1: a], interval: 0.004),
                   "two checks a few ms apart, mid-animation: not a sign it stopped")
    XCTAssertTrue(MissionControlCloseDetector.isSettled(previous: [1: a], current: [1: a], interval: 0.066))
  }

  func testEndedWhileHiddenDoesNothing() {
    var m = MissionControlOverlayMachine()
    XCTAssertEqual(m.ended(), .none)
    XCTAssertFalse(m.isClosing, "a click outside Mission Control doesn't hold back the next one")
    XCTAssertEqual(m.observed(.missionControl, groupingOn: false), .show)
  }

  func testReset() {
    var m = MissionControlOverlayMachine()
    _ = m.observed(.missionControl, groupingOn: false)
    _ = m.ended()
    XCTAssertEqual(m.reset(), .none)
    XCTAssertFalse(m.wantsOpenChecks)
    _ = m.observed(.missionControl, groupingOn: false)
    XCTAssertEqual(m.reset(), .hide)
  }

  func testCloseDetector() {
    XCTAssertFalse(MissionControlCloseDetector.isGrowing(previous: nil, current: CGSize(width: 500, height: 400)))
    // Opening (macOS 27 probe): the thumbnail shrinks.
    XCTAssertFalse(MissionControlCloseDetector.isGrowing(previous: CGSize(width: 515, height: 428), current: CGSize(width: 510, height: 424)))
    XCTAssertFalse(MissionControlCloseDetector.isGrowing(previous: CGSize(width: 491, height: 408), current: CGSize(width: 491, height: 409)),
                   "a point of settling")
    // Closing: it grows back.
    XCTAssertTrue(MissionControlCloseDetector.isGrowing(previous: CGSize(width: 491, height: 408), current: CGSize(width: 493, height: 409.5)))
  }
}
