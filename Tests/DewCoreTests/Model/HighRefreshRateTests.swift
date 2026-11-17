import XCTest
@testable import DewCore

/// Settings › Advanced "High refresh rate": Off / Always / When plugged in, how it is stored beside the old switch, the
/// rate it gives for each power source, and the launch features it makes (`HighRefreshRate`, `Preferences`,
/// `EnginePreferences.launchFeatures`, `PowerSourceOverride`).
@MainActor
final class HighRefreshRateTests: XCTestCase {
  private var suite: String!
  private var defaults: UserDefaults!

  override func setUp() async throws {
    suite = "high-refresh-rate-\(UUID())"
    defaults = UserDefaults(suiteName: suite)!
  }

  override func tearDown() async throws {
    defaults.removePersistentDomain(forName: suite)
  }

  // MARK: The rule

  func testPagesAtFullRateFollowTheChoiceAndThePowerSource() {
    for onBattery: Bool? in [true, false, nil] {
      XCTAssertFalse(HighRefreshRate.off.pagesAtFullRate(onBattery: onBattery), "Off: 60 whatever the power source")
      XCTAssertTrue(HighRefreshRate.on.pagesAtFullRate(onBattery: onBattery), "Always: the display's rate")
    }
    XCTAssertTrue(HighRefreshRate.pluggedIn.pagesAtFullRate(onBattery: false), "plugged in: the display's rate")
    XCTAssertFalse(HighRefreshRate.pluggedIn.pagesAtFullRate(onBattery: true), "on battery: 60")
    XCTAssertTrue(HighRefreshRate.pluggedIn.pagesAtFullRate(onBattery: nil), "a Mac without a battery is always plugged in")
  }

  // MARK: Stored

  func testNeverChosenIsWhenPluggedIn() {
    let prefs = Preferences(defaults: defaults)
    XCTAssertEqual(prefs.highRefreshRate, .pluggedIn, "a new Mac, or the switch never touched in an earlier build")
    XCTAssertTrue(prefs.prefer60FPS, "the switch (Always) is off")
    XCTAssertNil(defaults.object(forKey: Preferences.Keys.highRefreshRateMode), "nothing written until it's changed")
    XCTAssertNil(defaults.object(forKey: Preferences.Keys.highRefreshRate))
  }

  func testTheOldSwitchKeepsItsChoice() {
    defaults.set(true, forKey: Preferences.Keys.highRefreshRate)
    XCTAssertEqual(Preferences(defaults: defaults).highRefreshRate, .on, "turned on in an earlier build: Always")
    defaults.set(false, forKey: Preferences.Keys.highRefreshRate)
    XCTAssertEqual(Preferences(defaults: defaults).highRefreshRate, .off, "turned off in an earlier build: Off stays")
  }

  func testAnEarlierStoredChoiceIsKept() {
    defaults.set(true, forKey: "prefer60FPS")  // an earlier stored choice: 60 FPS
    Preferences.moveLegacyKeys(in: defaults)
    XCTAssertEqual(Preferences(defaults: defaults).highRefreshRate, .off)
  }

  func testTheSwitchTurnedOffOnTheDefaultIsOff() {
    let prefs = Preferences(defaults: defaults)
    prefs.setBool(.prefer60FPS, true)  // `dew settings high-refresh-rate false`: 60 FPS, plugged in too
    XCTAssertEqual(prefs.highRefreshRate, .off)
    XCTAssertEqual(Preferences(defaults: defaults).highRefreshRate, .off, "read back at the next launch")
  }

  func testMirroringTheSwitchKeepsWhenPluggedIn() {
    let prefs = Preferences(defaults: defaults)
    prefs.prefer60FPS = true  // what `highRefreshRate`'s didSet writes back: not a choice
    XCTAssertEqual(prefs.highRefreshRate, .pluggedIn)
    XCTAssertEqual(Preferences(defaults: defaults).highRefreshRate, .pluggedIn, "not read back as Off at the next launch")
  }

  func testWhenPluggedInIsKeptAndTheSwitchSaysOffForOlderBuilds() {
    let prefs = Preferences(defaults: defaults)
    prefs.highRefreshRate = .pluggedIn
    XCTAssertEqual(defaults.string(forKey: Preferences.Keys.highRefreshRateMode), "pluggedIn")
    XCTAssertEqual(defaults.object(forKey: Preferences.Keys.highRefreshRate) as? Bool, false, "a build without the choice: 60")
    XCTAssertTrue(prefs.prefer60FPS)
    XCTAssertEqual(Preferences(defaults: defaults).highRefreshRate, .pluggedIn, "read back at the next launch")
  }

  func testAlwaysAndOffMoveTheSwitchToo() {
    let prefs = Preferences(defaults: defaults)
    prefs.highRefreshRate = .on
    XCTAssertFalse(prefs.prefer60FPS)
    XCTAssertEqual(defaults.object(forKey: Preferences.Keys.highRefreshRate) as? Bool, true)
    prefs.highRefreshRate = .off
    XCTAssertTrue(prefs.prefer60FPS)
    XCTAssertEqual(defaults.object(forKey: Preferences.Keys.highRefreshRate) as? Bool, false)
    XCTAssertEqual(Preferences(defaults: defaults).highRefreshRate, .off)
  }

  func testTheSwitchMovesTheChoice() {
    let prefs = Preferences(defaults: defaults)
    prefs.highRefreshRate = .pluggedIn
    prefs.setBool(.prefer60FPS, false)  // `dew settings high-refresh-rate true`
    XCTAssertEqual(prefs.highRefreshRate, .on)
    prefs.setBool(.prefer60FPS, true)
    XCTAssertEqual(prefs.highRefreshRate, .off, "the switch off from Always is Off")
    prefs.highRefreshRate = .pluggedIn
    prefs.setBool(.prefer60FPS, true)  // turned off: Off, not When plugged in
    XCTAssertEqual(prefs.highRefreshRate, .off)
  }

  func testASwitchTurnedOnByAnOlderBuildWinsOverAStaleChoice() {
    defaults.set("pluggedIn", forKey: Preferences.Keys.highRefreshRateMode)
    defaults.set(true, forKey: Preferences.Keys.highRefreshRate)
    XCTAssertEqual(Preferences(defaults: defaults).highRefreshRate, .on)
    defaults.set("on", forKey: Preferences.Keys.highRefreshRateMode)
    defaults.set(false, forKey: Preferences.Keys.highRefreshRate)
    XCTAssertEqual(Preferences(defaults: defaults).highRefreshRate, .off)
    defaults.set("sometimes", forKey: Preferences.Keys.highRefreshRateMode)
    XCTAssertEqual(Preferences(defaults: defaults).highRefreshRate, .off, "an unknown choice: the switch's")
  }

  // MARK: Launch

  func testLaunchFeaturesFollowThePowerSourceForWhenPluggedIn() {
    let prefs = Preferences(defaults: defaults)
    let throttle = [EnginePreferences.throttleTo60HzFeature]
    XCTAssertEqual(EnginePreferences.launchFeatures(prefs, onBattery: true), throttle, "the default on battery: 60")
    XCTAssertEqual(EnginePreferences.launchFeatures(prefs, onBattery: false), [], "the default plugged in: the display's rate")
    prefs.highRefreshRate = .off
    XCTAssertEqual(EnginePreferences.launchFeatures(prefs, onBattery: false), throttle, "Off: 60 plugged in too")
    prefs.highRefreshRate = .pluggedIn
    XCTAssertEqual(EnginePreferences.launchFeatures(prefs, onBattery: true), throttle, "on battery: 60")
    XCTAssertEqual(EnginePreferences.launchFeatures(prefs, onBattery: false), [], "plugged in: the display's rate")
    XCTAssertEqual(EnginePreferences.launchFeatures(prefs, onBattery: nil), [], "no battery")
    prefs.highRefreshRate = .on
    XCTAssertEqual(EnginePreferences.launchFeatures(prefs, onBattery: true), [], "Always: on battery too")
  }

  // MARK: Measurement override

  func testPowerSourceOverride() {
    XCTAssertEqual(PowerSourceOverride.onBattery("battery"), true)
    XCTAssertEqual(PowerSourceOverride.onBattery("AC"), false)
    XCTAssertEqual(PowerSourceOverride.onBattery("plugged-in"), false)
    XCTAssertNil(PowerSourceOverride.onBattery("maybe"))
    XCTAssertNil(PowerSourceOverride.onBattery(nil))
    XCTAssertNil(PowerSourceOverride.onBattery(switchValue: nil, environment: [:]), "normal use: macOS says")
    XCTAssertEqual(PowerSourceOverride.onBattery(switchValue: nil, environment: ["DEW_POWER_SOURCE": "battery"]), true)
    XCTAssertEqual(PowerSourceOverride.onBattery(switchValue: "ac", environment: ["DEW_POWER_SOURCE": "battery"]), false,
                   "the launch switch wins")
  }

  // MARK: Settings

  func testTheSettingsChoiceGoesThroughTheContext() {
    let ctx = PreviewCommandContext()
    XCTAssertTrue(ctx.setHighRefreshRate(.pluggedIn))
    XCTAssertEqual(ctx.highRefreshRate, .pluggedIn)
    ctx.highRefreshRateIsLive = false
    XCTAssertFalse(ctx.setHighRefreshRate(.on), "an engine without patch 0027: after a restart")
    XCTAssertEqual(HighRefreshRate.allCases.map(\.title), ["Off", "Always", "When plugged in"])
  }
}
