import AppKit
import XCTest
@testable import DewCore

/// The shortcut checks' fast paths (`KeyEventPipeline.usesKeyFastPaths`: a key typed into a page's field skips the "page
/// passed on it" walk; a key no reserved shortcut has skips the reserved walk) give exactly the walks' answers, for every
/// key below in every setting that changes them. Each sweep compares both checks, with and without the fast paths, for
/// every combination of: mapping mode, preference, single keys (Traditional), override modifier (Modern), focus mode
/// (for "website in Focus mode"), override key up or held, 8 focuses, each key and 9 modifier sets.
///
/// Its own class, apart from `KeyEventPipelineTests`: the two sweeps call the lookups about 640,000 times and take most
/// of a minute or more, almost all of it in the lookups themselves (a profile: 93.6 of 94.8 s), so a run can pick this
/// class apart from the pipeline's other 121 tests.
@MainActor
final class KeyEventFastPathSweepTests: XCTestCase {
  private var context: PreviewCommandContext!
  private var env: CommandEnvironment!
  private var pipeline: KeyEventPipeline!
  private var translator: FakeKeyTranslator!

  override func setUp() async throws {
    context = PreviewCommandContext.sample()
    context.focusedArea = .primary
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    translator = FakeKeyTranslator()
    pipeline = KeyEventPipeline(env: env, translator: translator)
  }

  /// The keys of the main block and the navigation keys with the usual modifier sets.
  func testFastPathsGiveTheSameShortcutsAsTheFullWalks() {
    let keyCodes = KeyboardLayoutCharacters.mainBlockKeyCodes + [36, 48, 49, 51, 53, 116, 121, 123, 125]
    let sweep = compareFastPathsWithWalks(keyCodes: keyCodes)
    // Every combination was compared: 256 settings × 57 keys × 9 modifier sets.
    XCTAssertEqual(keyCodes.count, 57, "the swept key list changed: update this and the comparison count below")
    XCTAssertEqual(sweep.compared, 131_328, "256 settings × 57 keys × 9 modifier sets; it changes only when the settings or key list do")
    // The comparison isn't vacuous: many keys do name a shortcut.
    XCTAssertGreaterThan(sweep.matched, 1000)
  }

  /// The same on a layout whose keys print other characters than the event types (an AZERTY-like table): the label tier
  /// and the typed-character tier then name different shortcuts.
  func testFastPathsGiveTheSameShortcutsOnAnotherLayoutTable() {
    translator.overrides = [12: "a", 0: "q", 13: "z", 6: "w", 46: ",", 17: "y", 16: "t"]
    translator.layoutID = "com.apple.keylayout.French"
    let sweep = compareFastPathsWithWalks(keyCodes: [0, 6, 12, 13, 16, 17, 18, 29, 37, 45, 46, 47])
    // 256 settings × 12 keys × 9 modifier sets.
    XCTAssertEqual(sweep.compared, 27_648, "256 settings × 12 keys × 9 modifier sets; it changes only when the settings or key list do")
    XCTAssertGreaterThan(sweep.matched, 50)
  }

  /// Compares the two checks with and without the fast paths for `keyCodes` under every setting that changes them.
  /// Returns how many combinations were compared and how many named a shortcut; any difference fails the test once,
  /// listing the first ones.
  private func compareFastPathsWithWalks(keyCodes: [UInt16]) -> (compared: Int, matched: Int) {
    let flagSets: [NSEvent.ModifierFlags] = [[], .shift, .option, .control, .command, [.command, .shift], [.command, .option],
                                             [.command, .control], .function]
    let snapshots: [(String, KeyboardFocusSnapshot)] = [
      ("page", KeyboardFocusSnapshot(window: .main, responder: .webContent(.primary), editableFocused: false)),
      ("typing in page", KeyboardFocusSnapshot(window: .main, responder: .webContent(.primary), editableFocused: true)),
      ("app chrome", KeyboardFocusSnapshot(window: .main, responder: .window)),
      ("popup field", KeyboardFocusSnapshot(window: .main, responder: .extensionPopup, editableFocused: true)),
      ("popup", KeyboardFocusSnapshot(window: .main, responder: .extensionPopup, editableFocused: false)),
      ("Lazy Search field", KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: true, isEmpty: false))),
      ("mini-window page", KeyboardFocusSnapshot(window: .miniWindow(tabID: UUID()), responder: .webContent(.primary), editableFocused: false)),
      ("mini-window field", KeyboardFocusSnapshot(window: .miniWindow(tabID: UUID()), responder: .webContent(.primary), editableFocused: true)),
    ]
    // The key presses, built once: neither check reads an event's timestamp (or anything the settings below change), so
    // one real NSEvent per key and modifier set, and its key characters, serve every setting.
    let us = KeyboardLayoutCharacters(sourceID: "com.apple.keylayout.US")
    typealias Press = (keyCode: UInt16, flags: NSEvent.ModifierFlags, event: KeyEvent, keys: ShortcutKeyCharacters)
    let presses: [Press] = keyCodes.flatMap { keyCode in
      flagSets.map { flags -> Press in
        let characters = us?.eventCharacters(forKeyCode: keyCode, flags: ShortcutModifiers(rawValue: flags.rawValue))
          ?? USKeyLayout.eventCharacters(forKeyCode: keyCode) ?? ""
        let ns = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1000, windowNumber: 0, context: nil,
                                  characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
        let event = KeyEvent(ns)
        return (keyCode, flags, event, translator.shortcutCharacters(forKeyCode: keyCode, command: event.modifiers.contains(.command)))
      }
    }
    var compared = 0
    var matched = 0
    var mismatches: [String] = []
    for mode in [ShortcutMappingMode.modern, .traditional] {
      for preference in [ShortcutModePreference.preferDew, .preferWebsite, .preferWebsiteInFocusMode] {
        for singleKeys in [true, false] where mode == .traditional || singleKeys {
          for overrideModifier in mode == .modern ? [OverrideModifier.function, .control] : [.function] {
            env.setMappingMode(mode)
            env.settings.settings.enableSingleKeyShortcuts = singleKeys
            env.settings.settings.shortcutPreference = preference
            env.settings.settings.overrideModifier = overrideModifier
            env.shortcuts.rebuild()
            for focusMode in preference == .preferWebsiteInFocusMode ? [false, true] : [false] {
              context.chrome.focusMode = focusMode
              for override in [false, true] {
                env.keyboard.overrideMode = override
                for (name, snapshot) in snapshots {
                  for press in presses {
                    pipeline.usesKeyFastPaths = true
                    let fast = (pipeline.secondPassCommand(press.event, snapshot: snapshot),
                                pipeline.reservedCommand(press.event, keys: press.keys, snapshot: snapshot))
                    pipeline.usesKeyFastPaths = false
                    let walked = (pipeline.secondPassCommand(press.event, snapshot: snapshot),
                                  pipeline.reservedCommand(press.event, keys: press.keys, snapshot: snapshot))
                    compared += 1
                    if fast.0 != nil || fast.1 != nil { matched += 1 }
                    if fast != walked {
                      let setting = "\(mode) \(preference) single keys \(singleKeys) \(overrideModifier) focus mode \(focusMode) override \(override) \(name) key \(press.keyCode) flags \(press.flags.rawValue)"
                      if fast.0 != walked.0 { mismatches.append("second pass \(String(describing: fast.0)) ≠ walk \(String(describing: walked.0)): " + setting) }
                      if fast.1 != walked.1 { mismatches.append("reserved \(String(describing: fast.1)) ≠ walk \(String(describing: walked.1)): " + setting) }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
    XCTAssertEqual(mismatches.count, 0, "the fast paths differ from the walks \(mismatches.count) times; the first ones:\n"
                     + mismatches.prefix(20).joined(separator: "\n"))
    env.keyboard.overrideMode = false
    pipeline.usesKeyFastPaths = true
    return (compared, matched)
  }
}
