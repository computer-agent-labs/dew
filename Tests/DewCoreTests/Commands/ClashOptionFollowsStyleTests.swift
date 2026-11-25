import XCTest
@testable import DewCore

/// "When shortcuts clash" follows the shortcut style until it's picked by hand (2026-11-09): Modern → Dew (not in
/// Focus), Traditional → Always the website.
@MainActor
final class ClashOptionFollowsStyleTests: XCTestCase {
  private func environment(_ settings: CommandSettings = CommandSettings()) -> CommandEnvironment {
    CommandEnvironment(context: PreviewCommandContext(), settingsPersistence: InMemorySettingsPersistence(settings))
  }

  func testSwitchingStyleMovesTheClashOptionBothWays() {
    let env = environment()
    env.setMappingMode(.traditional)
    XCTAssertEqual(env.settings.settings.shortcutPreference, .preferWebsite)
    XCTAssertFalse(env.settings.settings.enableSingleKeyShortcuts, "switching to Classic turns single keys off by default")
    env.setMappingMode(.modern)
    XCTAssertEqual(env.settings.settings.shortcutPreference, .preferWebsiteInFocusMode)
    XCTAssertTrue(env.settings.settings.enableSingleKeyShortcuts)
    XCTAssertFalse(env.settings.settings.shortcutPreferenceSetByHand)
  }

  func testPickingTheSameStyleAgainLeavesTheClashOption() {
    var settings = CommandSettings()
    settings.shortcutPreference = .preferDew
    let env = environment(settings)
    env.setMappingMode(.modern)
    XCTAssertEqual(env.settings.settings.shortcutPreference, .preferDew)
  }

  func testAClashOptionPickedByHandStaysInBothDirections() throws {
    let env = environment()
    env.setShortcutPreference(.preferDew)
    XCTAssertTrue(env.settings.settings.shortcutPreferenceSetByHand)
    env.setMappingMode(.traditional)
    XCTAssertEqual(env.settings.settings.shortcutPreference, .preferDew)
    env.setMappingMode(.modern)
    XCTAssertEqual(env.settings.settings.shortcutPreference, .preferDew)
    // `dew settings` counts as by hand too, also when it picks a style's default.
    let other = environment()
    XCTAssertEqual(try DewSettings.set("shortcut-conflicts", to: "dew-except-focus", env: other), "dew-except-focus")
    other.setMappingMode(.traditional)
    XCTAssertEqual(other.settings.settings.shortcutPreference, .preferWebsiteInFocusMode)
  }

  func testTheHandPickedMarkIsSavedAndReadBack() throws {
    var settings = CommandSettings()
    settings.shortcutPreference = .preferWebsite
    settings.shortcutPreferenceSetByHand = true
    let decoded = try JSONDecoder().decode(CommandSettings.self, from: JSONEncoder().encode(settings))
    XCTAssertEqual(decoded, settings)
    XCTAssertFalse(try JSONDecoder().decode(CommandSettings.self, from: Data("{}".utf8)).shortcutPreferenceSetByHand)
  }

  /// Saved before the mark existed: the clash option was only saved once something changed, so one other than the
  /// default was picked by hand; the default wasn't.
  func testAFileFromBeforeTheMarkCountsANonDefaultClashOptionAsPickedByHand() throws {
    for (raw, byHand) in [(1, true), (-1, true), (0, false)] {
      let json = #"{"shortcutMappingMode": "modern", "shortcutPreference": \#(raw)}"#
      let decoded = try JSONDecoder().decode(CommandSettings.self, from: Data(json.utf8))
      XCTAssertEqual(decoded.shortcutPreferenceSetByHand, byHand, "raw \(raw)")
    }
    // Traditional with "Always the website" picked earlier: kept when switching to Modern.
    let picked = environment(try JSONDecoder().decode(CommandSettings.self, from: Data(#"{"shortcutMappingMode": "traditional", "shortcutPreference": -1}"#.utf8)))
    picked.setMappingMode(.modern)
    XCTAssertEqual(picked.settings.settings.shortcutPreference, .preferWebsite)
    // Traditional on the old default: switching moves it.
    let onDefault = environment(try JSONDecoder().decode(CommandSettings.self, from: Data(#"{"shortcutMappingMode": "traditional", "shortcutPreference": 0}"#.utf8)))
    onDefault.setMappingMode(.modern)
    onDefault.setMappingMode(.traditional)
    XCTAssertEqual(onDefault.settings.settings.shortcutPreference, .preferWebsite)
  }
}
