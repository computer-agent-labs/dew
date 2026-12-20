import AppKit
import XCTest
@testable import DewCore

/// The shortcut checks' fast paths (`KeyEventPipeline.usesKeyFastPaths`: a key typed into a page's field skips the "page
/// passed on it" walk; a key no reserved shortcut has skips the reserved walk) give exactly the walks' answers, for every
/// key below in every setting that changes them. Each sweep compares both checks, with and without the fast paths, for
/// every combination of: mapping mode, preference, single keys (Classic), override modifier (Modern), focus mode
/// (for "website in Focus mode"), override key up or held, 8 focuses, each key and 9 modifier sets.
///
/// Apart from `KeyEventPipelineTests`: the sweeps call the lookups about 640,000 times, almost all of the time in the
/// lookups themselves (a profile: 93.6 of 94.8 s). One sweep, cut into a class per mapping mode and preference
/// (`KeyEventFastPathSweep*Tests` below), so a parallel test run spreads it over its test processes: those hand out
/// whole classes. `KeyEventFastPathSweepCoverageTests` checks the slices together cover every mode and preference.
@MainActor
struct KeyEventFastPathSweep {
  /// One class's part of the sweep: every setting under one mapping mode and one preference.
  struct Slice: Hashable {
    var mode: ShortcutMappingMode
    var preference: ShortcutModePreference

    /// The settings the sweep goes through in this slice: 8 focuses × override up or held × focus mode off and on
    /// (only for "website in Focus mode") × single keys on and off (Classic) or the 2 override modifiers (Modern).
    var settings: Int { preference == .preferWebsiteInFocusMode ? 64 : 32 }
  }

  static let mainKeyCodes = KeyboardLayoutCharacters.mainBlockKeyCodes + [36, 48, 49, 51, 53, 116, 121, 123, 125]
  static let otherLayoutKeyCodes: [UInt16] = [0, 6, 12, 13, 16, 17, 18, 29, 37, 45, 46, 47]
  static let flagSets: [NSEvent.ModifierFlags] = [[], .shift, .option, .control, .command, [.command, .shift],
                                                  [.command, .option], [.command, .control], .function]

  private let context: PreviewCommandContext
  private let env: CommandEnvironment
  private let pipeline: KeyEventPipeline
  private let translator: FakeKeyTranslator

  init() {
    context = PreviewCommandContext.sample()
    context.focusedArea = .primary
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    translator = FakeKeyTranslator()
    pipeline = KeyEventPipeline(env: env, translator: translator)
  }

  /// The keys of the main block and the navigation keys with the usual modifier sets.
  static func checkMainKeys(_ slice: Slice, file: StaticString = #filePath, line: UInt = #line) {
    let sweep = KeyEventFastPathSweep().compareFastPathsWithWalks(keyCodes: mainKeyCodes, slice: slice, file: file, line: line)
    XCTAssertEqual(mainKeyCodes.count, 57, "the swept key list changed: update the comparison count below", file: file, line: line)
    XCTAssertEqual(sweep.compared, slice.settings * 57 * flagSets.count,
                   "settings × 57 keys × 9 modifier sets; it changes only when the settings or key list do", file: file, line: line)
    // The comparison isn't vacuous: many keys do name a shortcut (at least 1,000 over the whole sweep's 256 settings).
    XCTAssertGreaterThan(sweep.matched, 1000 * slice.settings / 256, file: file, line: line)
  }

  /// The same on a layout whose keys print other characters than the event types (an AZERTY-like table): the label tier
  /// and the typed-character tier then name different shortcuts.
  static func checkAnotherLayout(_ slice: Slice, file: StaticString = #filePath, line: UInt = #line) {
    let sweep = KeyEventFastPathSweep()
    sweep.translator.overrides = [12: "a", 0: "q", 13: "z", 6: "w", 46: ",", 17: "y", 16: "t"]
    sweep.translator.layoutID = "com.apple.keylayout.French"
    let result = sweep.compareFastPathsWithWalks(keyCodes: otherLayoutKeyCodes, slice: slice, file: file, line: line)
    XCTAssertEqual(result.compared, slice.settings * otherLayoutKeyCodes.count * flagSets.count,
                   "settings × 12 keys × 9 modifier sets; it changes only when the settings or key list do", file: file, line: line)
    // At least 50 over the whole sweep's 256 settings.
    XCTAssertGreaterThan(result.matched, 50 * slice.settings / 256, file: file, line: line)
  }

  /// Compares the two checks with and without the fast paths for `keyCodes` under every setting of `slice` that changes
  /// them. Returns how many combinations were compared and how many named a shortcut; any difference fails the test once,
  /// listing the first ones.
  private func compareFastPathsWithWalks(keyCodes: [UInt16], slice: Slice, file: StaticString,
                                         line: UInt) -> (compared: Int, matched: Int) {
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
      Self.flagSets.map { flags -> Press in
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
    let mode = slice.mode
    let preference = slice.preference
    for singleKeys in [true, false] where mode == .classic || singleKeys {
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
    XCTAssertEqual(mismatches.count, 0, "the fast paths differ from the walks \(mismatches.count) times; the first ones:\n"
                     + mismatches.prefix(20).joined(separator: "\n"), file: file, line: line)
    env.keyboard.overrideMode = false
    pipeline.usesKeyFastPaths = true
    return (compared, matched)
  }
}

/// Every mapping mode and preference has its slice of the sweep, once, and the slices add up to the whole sweep's 256
/// settings: a new mode or preference fails here until it has a class of its own below.
final class KeyEventFastPathSweepCoverageTests: XCTestCase {
  @MainActor
  func testTheSlicesCoverEveryModeAndPreference() {
    let slices = [
      KeyEventFastPathSweepModernPreferDewTests.slice, KeyEventFastPathSweepModernPreferWebsiteTests.slice,
      KeyEventFastPathSweepModernFocusModeTests.slice, KeyEventFastPathSweepClassicPreferDewTests.slice,
      KeyEventFastPathSweepClassicPreferWebsiteTests.slice, KeyEventFastPathSweepClassicFocusModeTests.slice,
    ]
    let every = Set(ShortcutMappingMode.allCases.flatMap { mode in
      ShortcutModePreference.allCases.map { KeyEventFastPathSweep.Slice(mode: mode, preference: $0) }
    })
    XCTAssertEqual(slices.count, Set(slices).count, "a mode and preference is swept by two classes")
    XCTAssertEqual(Set(slices), every, "every mapping mode and preference needs its own sweep class")
    XCTAssertEqual(slices.map(\.settings).reduce(0, +), 256, "the slices together are the whole sweep's settings")
  }
}

@MainActor
final class KeyEventFastPathSweepModernPreferDewTests: XCTestCase {
  static let slice = KeyEventFastPathSweep.Slice(mode: .modern, preference: .preferDew)
  func testFastPathsGiveTheSameShortcutsAsTheFullWalks() { KeyEventFastPathSweep.checkMainKeys(Self.slice) }
  func testFastPathsGiveTheSameShortcutsOnAnotherLayoutTable() { KeyEventFastPathSweep.checkAnotherLayout(Self.slice) }
}

@MainActor
final class KeyEventFastPathSweepModernPreferWebsiteTests: XCTestCase {
  static let slice = KeyEventFastPathSweep.Slice(mode: .modern, preference: .preferWebsite)
  func testFastPathsGiveTheSameShortcutsAsTheFullWalks() { KeyEventFastPathSweep.checkMainKeys(Self.slice) }
  func testFastPathsGiveTheSameShortcutsOnAnotherLayoutTable() { KeyEventFastPathSweep.checkAnotherLayout(Self.slice) }
}

@MainActor
final class KeyEventFastPathSweepModernFocusModeTests: XCTestCase {
  static let slice = KeyEventFastPathSweep.Slice(mode: .modern, preference: .preferWebsiteInFocusMode)
  func testFastPathsGiveTheSameShortcutsAsTheFullWalks() { KeyEventFastPathSweep.checkMainKeys(Self.slice) }
  func testFastPathsGiveTheSameShortcutsOnAnotherLayoutTable() { KeyEventFastPathSweep.checkAnotherLayout(Self.slice) }
}

@MainActor
final class KeyEventFastPathSweepClassicPreferDewTests: XCTestCase {
  static let slice = KeyEventFastPathSweep.Slice(mode: .classic, preference: .preferDew)
  func testFastPathsGiveTheSameShortcutsAsTheFullWalks() { KeyEventFastPathSweep.checkMainKeys(Self.slice) }
  func testFastPathsGiveTheSameShortcutsOnAnotherLayoutTable() { KeyEventFastPathSweep.checkAnotherLayout(Self.slice) }
}

@MainActor
final class KeyEventFastPathSweepClassicPreferWebsiteTests: XCTestCase {
  static let slice = KeyEventFastPathSweep.Slice(mode: .classic, preference: .preferWebsite)
  func testFastPathsGiveTheSameShortcutsAsTheFullWalks() { KeyEventFastPathSweep.checkMainKeys(Self.slice) }
  func testFastPathsGiveTheSameShortcutsOnAnotherLayoutTable() { KeyEventFastPathSweep.checkAnotherLayout(Self.slice) }
}

@MainActor
final class KeyEventFastPathSweepClassicFocusModeTests: XCTestCase {
  static let slice = KeyEventFastPathSweep.Slice(mode: .classic, preference: .preferWebsiteInFocusMode)
  func testFastPathsGiveTheSameShortcutsAsTheFullWalks() { KeyEventFastPathSweep.checkMainKeys(Self.slice) }
  func testFastPathsGiveTheSameShortcutsOnAnotherLayoutTable() { KeyEventFastPathSweep.checkAnotherLayout(Self.slice) }
}
