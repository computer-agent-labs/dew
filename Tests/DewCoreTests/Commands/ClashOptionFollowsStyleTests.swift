import XCTest
@testable import DewCore

/// "When shortcuts clash" follows the shortcut style, also after it was picked by hand: Modern → Dew (not in Focus),
/// Classic → Always the website. A pick stays until the next style switch.
@MainActor
final class ClashOptionFollowsStyleTests: XCTestCase {
  private func environment(_ settings: CommandSettings = CommandSettings()) -> CommandEnvironment {
    CommandEnvironment(context: PreviewCommandContext(), settingsPersistence: InMemorySettingsPersistence(settings))
  }

  func testSwitchingStyleMovesTheClashOptionBothWays() {
    let env = environment()
    env.setMappingMode(.classic)
    XCTAssertEqual(env.settings.settings.shortcutPreference, .preferWebsite)
    XCTAssertFalse(env.settings.settings.enableSingleKeyShortcuts, "switching to Classic turns single keys off by default")
    env.setMappingMode(.modern)
    XCTAssertEqual(env.settings.settings.shortcutPreference, .preferWebsiteInFocusMode)
    XCTAssertTrue(env.settings.settings.enableSingleKeyShortcuts)
  }

  func testPickingTheSameStyleAgainLeavesTheClashOption() {
    var settings = CommandSettings()
    settings.shortcutPreference = .preferDew
    let env = environment(settings)
    env.setMappingMode(.modern)
    XCTAssertEqual(env.settings.settings.shortcutPreference, .preferDew)
  }

  func testAClashOptionPickedByHandStaysUntilTheNextStyleSwitch() throws {
    let env = environment()
    env.setShortcutPreference(.preferDew)
    env.setMappingMode(.modern)
    XCTAssertEqual(env.settings.settings.shortcutPreference, .preferDew, "the same style: the pick stays")
    env.setMappingMode(.classic)
    XCTAssertEqual(env.settings.settings.shortcutPreference, .preferWebsite, "switching replaces the pick with Classic's")
    env.setShortcutPreference(.preferDew)
    XCTAssertEqual(env.settings.settings.shortcutPreference, .preferDew, "picked back by hand")
    env.setMappingMode(.modern)
    XCTAssertEqual(env.settings.settings.shortcutPreference, .preferWebsiteInFocusMode, "and replaced with Modern's")
    // `dew settings` picks the same way.
    let other = environment()
    XCTAssertEqual(try DewSettings.set("shortcut-conflicts", to: "website", env: other), "website")
    other.setMappingMode(.classic)
    other.setMappingMode(.modern)
    XCTAssertEqual(other.settings.settings.shortcutPreference, .preferWebsiteInFocusMode)
  }

  /// A file saved while Dew kept a hand-picked mark (`shortcutPreferenceSetByHand`) reads as before, and the mark no
  /// longer keeps the choice across a switch.
  func testAFileWithTheOldHandPickedMarkStillReadsAndFollowsTheStyle() throws {
    let json = #"{"shortcutMappingMode": "traditional", "shortcutPreference": 1, "shortcutPreferenceSetByHand": true}"#
    let decoded = try JSONDecoder().decode(CommandSettings.self, from: Data(json.utf8))
    XCTAssertEqual(decoded.shortcutMappingMode, .classic)
    XCTAssertEqual(decoded.shortcutPreference, .preferDew)
    let env = environment(decoded)
    env.setMappingMode(.modern)
    XCTAssertEqual(env.settings.settings.shortcutPreference, .preferWebsiteInFocusMode)
  }
}
