import AppKit
import XCTest
@testable import DewCore

final class ShortcutModelTests: XCTestCase {
  func testLegacyCodableRoundTrip() throws {
    // Stored remap JSON: key = String(KeyEquivalent.character), modifier = NSEvent flags raw value.
    let json = #"[{"key":"d","modifier":0},{"key":"","modifier":1048576},{"key":"k","modifier":1179648}]"#
    let shortcuts = try JSONDecoder().decode([Shortcut].self, from: Data(json.utf8))
    XCTAssertEqual(shortcuts, [Shortcut("d"), Shortcut(.upArrow, .command), Shortcut("k", [.command, .shift])])
    let encoded = try JSONEncoder().encode(shortcuts)
    XCTAssertEqual(try JSONDecoder().decode([Shortcut].self, from: encoded), shortcuts)
  }

  func testModifierRawValuesMatchNSEvent() {
    XCTAssertEqual(ShortcutModifiers.command.rawValue, NSEvent.ModifierFlags.command.rawValue)
    XCTAssertEqual(ShortcutModifiers.shift.rawValue, NSEvent.ModifierFlags.shift.rawValue)
    XCTAssertEqual(ShortcutModifiers.option.rawValue, NSEvent.ModifierFlags.option.rawValue)
    XCTAssertEqual(ShortcutModifiers.control.rawValue, NSEvent.ModifierFlags.control.rawValue)
    XCTAssertEqual(ShortcutModifiers.function.rawValue, NSEvent.ModifierFlags.function.rawValue)
  }

  func testKeyCapsDrawModifiersInMenuOrder() {
    XCTAssertEqual(ShortcutModifiers.menuOrdered(["command", "option", "arrow.left"]), ["option", "command", "arrow.left"])
    XCTAssertEqual(ShortcutModifiers.menuOrdered(["shift", "command", "k"]), ["shift", "command", "k"])
    XCTAssertEqual(ShortcutModifiers.menuOrdered(["shift", "command", "control", "option", "function", "x"]),
                   ["function", "control", "option", "shift", "command", "x"])
    XCTAssertEqual(ShortcutModifiers.menuOrdered(["shift", "space"]), ["shift", "space"])
    XCTAssertEqual(ShortcutModifiers.menuOrdered(["z"]), ["z"])
    XCTAssertEqual(ShortcutModifiers.menuOrdered([]), [])
  }

  func testStringsTokensUseOldOrder() {
    XCTAssertEqual(Shortcut("t", [.command, .shift]).strings, ["shift", "command", "t"])
    XCTAssertEqual(Shortcut(.space, .option).strings, ["option", "space"])
    XCTAssertEqual(Shortcut(.rightArrow, [.shift, .option]).strings, ["shift", "option", "arrow.right"])
    XCTAssertEqual(Shortcut(fake: "click", .command).strings, ["command", "click"])
    XCTAssertEqual(Shortcut(strings: ["shift", "command", "t"]), Shortcut("t", [.command, .shift]))
    XCTAssertEqual(Shortcut(strings: ["arrow.up"]), Shortcut(.upArrow))
    XCTAssertNil(Shortcut(strings: ["hyper", "k"]))
  }

  func testEqualityIgnoresLayerBehind() {
    XCTAssertEqual(Shortcut("t", .command, layerBehind: true), Shortcut("t", .command))
    XCTAssertEqual(Set([Shortcut("t", .command, layerBehind: true), Shortcut("t", .command)]).count, 1)
  }

  func testSingleKeyRule() {
    XCTAssertTrue(Shortcut("d").isSingleKey)
    XCTAssertTrue(Shortcut("d", .shift).isSingleKey)
    XCTAssertFalse(Shortcut("d", .command).isSingleKey)
    XCTAssertFalse(Shortcut("d", .option).isSingleKey)
  }

  func testArrowShortcutsImplicitlyIncludeFunctionUnlessOverrideIsFn() {
    XCTAssertEqual(Shortcut(.leftArrow, .command).matchingModifiers(overrideFlag: .control), [.command, .function])
    XCTAssertEqual(Shortcut(.leftArrow, .command).matchingModifiers(overrideFlag: .function), [.command])
    XCTAssertEqual(Shortcut("d").matchingModifiers(overrideFlag: .control), [])
  }

  func testTranslatedArrowCharacters() {
    XCTAssertEqual(ShortcutKey.fromTranslated("\u{1C}"), .leftArrow)
    XCTAssertEqual(ShortcutKey.fromTranslated("\u{0B}"), .upArrow)
    XCTAssertEqual(ShortcutKey.fromTranslated("x"), ShortcutKey("x"))
  }

  func testGlyphDescription() {
    XCTAssertEqual(Shortcut("t", [.command, .shift]).glyphDescription, "⇧⌘T")
    XCTAssertEqual(Shortcut(.space, .option).glyphDescription, "⌥Space")
    XCTAssertEqual(Shortcut("x", [.function, .command, .option]).glyphDescription, "fn⌥⌘X", "fn first, as macOS has it")
  }
}

final class ShortcutModeResolutionTests: XCTestCase {
  /// The override key held: Dew has the keys under every preference, in Focus mode or not, in a page's field or not.
  /// It never gives them to the website, even where Dew has them without it.
  func testTheOverrideKeyGivesDewTheKeysEverywhere() {
    for preference in ShortcutModePreference.allCases {
      for focus in [false, true] {
        for editable in [false, true] {
          for state in [ShortcutMappingState.app, .popup, .popout] {
            XCTAssertEqual(mode(preference, override: true, focus: focus, state: state, editable: editable), .preferDew,
                           "\(preference) focus \(focus) editable \(editable) \(state)")
          }
        }
      }
    }
    let inputs = ShortcutModeInputs(preference: .preferWebsite, overrideMode: true)
    XCTAssertEqual(ShortcutModePreference.withoutOverride(inputs), .preferWebsite, "what it is with the key up")
  }

  func testPreferenceRawValues() {
    XCTAssertEqual(ShortcutModePreference.preferDew.rawValue, 1)
    XCTAssertEqual(ShortcutModePreference.preferWebsite.rawValue, -1)
    XCTAssertEqual(ShortcutModePreference.preferWebsiteInFocusMode.rawValue, 0)
    XCTAssertEqual(ShortcutModePreference(mode: .preferDew), .preferDew)
    XCTAssertEqual(ShortcutModePreference(mode: .preferWebsite), .preferWebsite)
    XCTAssertEqual(ShortcutModePreference.preferWebsiteInFocusMode.text, "Dew (not in Focus)")
  }

  private func mode(_ preference: ShortcutModePreference, override: Bool = false, focus: Bool = false, ignoreTextField: Bool = false,
                    panel: Bool = false, state: ShortcutMappingState = .app, web: Bool = true, editable: Bool = false, peeking: Bool = false) -> ShortcutMode {
    ShortcutModePreference.mode(ShortcutModeInputs(preference: preference, overrideMode: override, focusMode: focus, ignoreTextField: ignoreTextField,
                                                   includePanelOverride: panel, mappingState: state, firstResponderIsWebContent: web,
                                                   webContentEditableFocused: editable, chromePeeking: peeking))
  }

  func testNativeResponderAlwaysPrefersDew() {
    XCTAssertEqual(mode(.preferWebsite, override: true, web: false), .preferDew)
  }

  func testEditableFocusPrefersWebsiteAndTheOverrideKeyGivesItToDew() {
    XCTAssertEqual(mode(.preferDew, editable: true), .preferWebsite)
    XCTAssertEqual(mode(.preferDew, override: true, editable: true), .preferDew)
    // Esc asks which shortcuts apply once the field is left.
    XCTAssertEqual(mode(.preferDew, ignoreTextField: true, editable: true), .preferDew)
  }

  func testDefaultPreferenceFollowsFocusMode() {
    XCTAssertEqual(mode(.preferWebsiteInFocusMode), .preferDew)
    XCTAssertEqual(mode(.preferWebsiteInFocusMode, focus: true), .preferWebsite)
    XCTAssertEqual(mode(.preferWebsiteInFocusMode, override: true, focus: true), .preferDew)
    // Peeking at the chrome in focus mode prefers Dew (with panel override).
    XCTAssertEqual(mode(.preferWebsiteInFocusMode, focus: true, panel: true, peeking: true), .preferDew)
    XCTAssertEqual(mode(.preferWebsiteInFocusMode, focus: true, panel: false, peeking: true), .preferWebsite)
    // Popup / pop-out mappings prefer Dew, with the override key held too.
    XCTAssertEqual(mode(.preferWebsiteInFocusMode, focus: true, state: .popout), .preferDew)
    XCTAssertEqual(mode(.preferWebsiteInFocusMode, override: true, state: .popup), .preferDew)
  }
}
