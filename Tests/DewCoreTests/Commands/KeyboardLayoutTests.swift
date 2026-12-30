import AppKit
import Carbon.HIToolbox
import XCTest
@testable import DewCore

/// Shortcuts on real keyboard layouts, without selecting them: each layout's `uchr` data is loaded by input source id
/// (`TISCreateInputSourceList`, never `TISSelectInputSource`) and `UCKeyTranslate` builds the key events a press on
/// that layout delivers. The pipeline then matches them with `SystemKeyTranslator(layoutID:)`, as the app does with the
/// active layout.
///
/// The convention (Chrome on Mac): a shortcut follows the character the layout prints on the key, not
/// the key's US position. ⌘T on Dvorak is the key labeled T; ⌘Q on AZERTY is the key labeled Q. ⌘ alone + a number-row
/// key is its digit by key code (but on Dvorak – Left / Right Hand). Dvorak – QWERTY ⌘ types Dvorak but has QWERTY under
/// ⌘. Non-Latin layouts (Russian, Greek, Hebrew, Korean…) use their Latin ⌘ table.
@MainActor
final class KeyboardLayoutTests: XCTestCase {
  private var time: TimeInterval = 1000

  private struct Rig {
    let context: PreviewCommandContext
    let env: CommandEnvironment
    let pipeline: KeyEventPipeline
    let layout: KeyboardLayoutCharacters
  }

  private struct Outcome: Equatable, CustomStringConvertible {
    var before: KeyDispatch
    /// The page passed on the key (second pass): did Dew take it then.
    var afterPage: Bool?
    var command: CommandID?
    var modal: String?
    var description: String {
      "\(before)\(afterPage.map { " / after page \($0)" } ?? "") → \(command.map { "\($0)" } ?? "nothing")\(modal.map { " modal \($0)" } ?? "")"
    }
  }

  private static var cachedLayouts: [String: KeyboardLayoutCharacters] = [:]

  private func layout(_ id: String, keyboardType: UInt32? = nil) throws -> KeyboardLayoutCharacters {
    if keyboardType == nil, let cached = Self.cachedLayouts[id] { return cached }
    guard let layout = KeyboardLayoutCharacters(sourceID: id) else { throw XCTSkip("\(id) isn't installed on this Mac") }
    layout.keyboardType = keyboardType
    if keyboardType == nil { Self.cachedLayouts[id] = layout }
    return layout
  }

  private func initialSettings(for mode: ShortcutMappingMode) -> CommandSettings {
    var settings = CommandSettings()
    if mode != settings.shortcutMappingMode {
      settings.switchMappingMode(to: mode)
      // Written for Dew (not in Focus) in both styles: keep it where switching style would move it.
      settings.shortcutPreference = .preferWebsiteInFocusMode
    }
    return settings
  }

  /// `keyboardType`: the physical keyboard the layout is read for (this Mac's by default; `jisKeyboard`).
  private func rig(_ layoutID: String, mode: ShortcutMappingMode = .modern, keyboardType: UInt32? = nil) throws -> Rig {
    let layout = try layout(layoutID, keyboardType: keyboardType)
    let context = PreviewCommandContext.sample()
    context.focusedArea = .primary
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence(initialSettings(for: mode)),
                                 keyboardLayoutID: layoutID)
    env.terminate = {}
    let translator = RecordedAppKitTranslator(layoutID: layoutID, layout: layout, answers: Self.appKitAnswers[layoutID] ?? [:])
    env.shortcuts.translator = translator
    return Rig(context: context, env: env, pipeline: KeyEventPipeline(env: env, translator: translator), layout: layout)
  }

  /// Reuses a layout's `CommandEnvironment` and `ShortcutStore` across presses with fresh context, modal and pipeline
  /// state, falling back to a full rig if a command mutated settings.
  private func freshPressRig(reusing base: inout Rig, layoutID: String, mode: ShortcutMappingMode) throws -> Rig {
    if base.env.settings.settings != initialSettings(for: mode)
      || base.env.keyboard.overrideMode || base.env.recentPages.isOpen {
      base = try rig(layoutID, mode: mode)
      return base
    }
    let context = PreviewCommandContext.sample()
    context.focusedArea = .primary
    base.env.retarget(to: context)
    if base.env.modals.modal != nil { base.env.modals.dismiss() }
    base.env.lastExecutedCommandID = nil
    base.env.openedAfterNaming = nil
    return Rig(context: context, env: base.env, pipeline: KeyEventPipeline(env: base.env, translator: base.pipeline.translator),
               layout: base.layout)
  }

  private var page: KeyboardFocusSnapshot { KeyboardFocusSnapshot(window: .main, responder: .webContent(.primary), editableFocused: false) }

  /// The key-down a press of `keyCode` with `flags` delivers on the rig's layout.
  private func event(_ rig: Rig, keyCode: UInt16, _ flags: ShortcutModifiers, type: NSEvent.EventType = .keyDown) -> KeyEvent {
    time += 0.05
    let characters = rig.layout.eventCharacters(forKeyCode: keyCode, flags: flags) ?? ""
    let ignoring = rig.layout.eventCharacters(forKeyCode: keyCode, flags: flags.intersection(.shift)) ?? ""
    let ns = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: flags.rawValue), timestamp: time,
                              windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: ignoring,
                              isARepeat: false, keyCode: keyCode)!
    return KeyEvent(ns)
  }

  /// The key a person presses for `character` with `flags`: under ⌘ alone a digit is its number-row key; otherwise the
  /// key printing it (with ⌘'s table when `flags` has ⌘), or the digit-row key whose shifted digit it is.
  private func key(_ rig: Rig, _ character: Character, _ flags: ShortcutModifiers, labelOnly: Bool = false) -> UInt16? {
    let command = flags.contains(.command)
    let characters = { (keyCode: UInt16) in rig.layout.shortcutCharacters(forKeyCode: keyCode, command: command) }
    if flags == .command, character.isNumber, let keyCode = KeyboardLayoutCharacters.digitRowKeyCodes.first(where: { characters($0).numberRowDigit == character }) {
      return keyCode
    }
    if let keyCode = rig.layout.keyCode(typing: character, command: command) {
      // Under ⌘ alone a number-row key is its digit, whatever it prints (Czech's "+" key is ⌘1).
      if flags == .command, characters(keyCode).numberRowDigit != nil { return nil }
      return keyCode
    }
    if labelOnly { return nil }
    return KeyboardLayoutCharacters.digitRowKeyCodes.first { characters($0).digit == character && !(flags == .command && characters($0).numberRowDigit != nil) }
  }

  @discardableResult
  private func press(_ rig: Rig, keyCode: UInt16, _ flags: ShortcutModifiers, snapshot: KeyboardFocusSnapshot? = nil) -> Outcome {
    let snapshot = snapshot ?? page
    let down = event(rig, keyCode: keyCode, flags)
    let before = rig.pipeline.handleKeyDown(down, snapshot: snapshot)
    var afterPage: Bool?
    if before == .passThrough { afterPage = rig.pipeline.handleUnconsumedKeyDown(down, snapshot: snapshot) }
    _ = rig.pipeline.handleKeyUp(event(rig, keyCode: keyCode, flags, type: .keyUp), snapshot: snapshot)
    // The modal's kind only: its values hold fresh ids.
    let modal = rig.env.modals.modal.map { String("\($0)".prefix { $0 != "(" }) }
    return Outcome(before: before, afterPage: afterPage, command: rig.env.lastExecutedCommandID, modal: modal)
  }

  @discardableResult
  private func press(_ rig: Rig, _ character: Character, _ flags: ShortcutModifiers, snapshot: KeyboardFocusSnapshot? = nil,
                     file: StaticString = #filePath, line: UInt = #line) -> Outcome? {
    guard let keyCode = key(rig, character, flags) else {
      XCTFail("no key types \(character) on \(rig.layout.sourceID ?? "?")", file: file, line: line)
      return nil
    }
    return press(rig, keyCode: keyCode, flags, snapshot: snapshot)
  }

  // MARK: The key the layout prints the character on does what that shortcut does on a US keyboard

  private static let layouts = [
    "com.apple.keylayout.ABC", "com.apple.keylayout.Dvorak", "com.apple.keylayout.DVORAK-QWERTYCMD", "com.apple.keylayout.Dvorak-Left",
    "com.apple.keylayout.Colemak", "com.apple.keylayout.French", "com.apple.keylayout.French-PC", "com.apple.keylayout.Belgian",
    "com.apple.keylayout.German", "com.apple.keylayout.Swedish-Pro", "com.apple.keylayout.Spanish-ISO", "com.apple.keylayout.Czech",
    "com.apple.keylayout.Turkish", "com.apple.keylayout.Russian", "com.apple.keylayout.Hebrew", "com.apple.keylayout.Greek",
    "com.apple.keylayout.Arabic", "com.apple.keylayout.2SetHangul", "com.apple.keylayout.Thai",
    // More layouts whose ⌘ shortcuts' characters need ⇧ or ⌥.
    "com.apple.keylayout.Italian-Pro", "com.apple.keylayout.Norwegian", "com.apple.keylayout.Portuguese", "com.apple.keylayout.SwissGerman",
    "com.apple.keylayout.Hungarian", "com.apple.keylayout.Polish", "com.apple.keylayout.Slovak", "com.apple.keylayout.Icelandic",
  ]
  /// The keys macOS gave ⌘ shortcuts whose character no key prints, measured on a test Mac with each layout
  /// selected (an app's menus through Accessibility, and a menu item in Dew's process fed the system's
  /// events). The app asks AppKit itself (`SystemKeyTranslator.commandKeyCode`), which only answers for the active
  /// layout; the E2E `cmd/keyboard layout*` checks that live.
  /// Keyed by the shortcut as glyphs ("⌘[", "⇧⌘["): macOS is asked per modifier set; a set not measured has no key
  /// here (⌥⌘[ and the like are left out of the every-shortcut check on these layouts).
  static let appKitAnswers: [String: [String: UInt16]] = [
    "com.apple.keylayout.French": ["⌘[": 33, "⌘]": 30, "⇧⌘[": 33, "⇧⌘]": 30, "⌘/": 47],
    "com.apple.keylayout.French-PC": ["⌘[": 33, "⌘]": 30, "⇧⌘[": 33, "⇧⌘]": 30, "⌘-": 27, "⌥⌘-": 27, "⌘/": 47],
    "com.apple.keylayout.German": ["⌘[": 41, "⌘]": 39, "⇧⌘[": 41, "⇧⌘]": 39, "⌘;": 33],
    "com.apple.keylayout.Swedish-Pro": ["⌘[": 41, "⌘]": 39, "⌘;": 33],
    "com.apple.keylayout.SwissGerman": ["⌘[": 41, "⌘]": 39, "⌘;": 33, "⌘/": 27],
    "com.apple.keylayout.Portuguese": ["⌘[": 41, "⌘;": 33, "⌘/": 27],
    "com.apple.keylayout.Spanish-ISO": ["⌘[": 41, "⌘]": 39, "⇧⌘[": 41, "⇧⌘]": 39, "⌘;": 24, "⌘/": 27],
    "com.apple.keylayout.Italian-Pro": ["⌘[": 41, "⌘]": 39, "⇧⌘[": 41, "⇧⌘]": 39, "⌘;": 33, "⌘/": 27],
    "com.apple.keylayout.Czech": ["⌘[": 33, "⌘]": 30, "⌘;": 41],
  ]
  private static let shortcutCharacters = Array("abcdefghijklmnopqrstuvwxyz1234567890,./;'[]-=`\\")
  private static let flagSets: [ShortcutModifiers] = [[.command], [.command, .shift], [.command, .option], [.command, .control], [], [.shift], [.option], [.control]]

  func testEveryShortcutIsOnTheKeyThatPrintsItsCharacterModern() throws {
    try checkEveryShortcutFollowsTheLabel(mode: .modern)
  }

  func testEveryShortcutIsOnTheKeyThatPrintsItsCharacterClassic() throws {
    try checkEveryShortcutFollowsTheLabel(mode: .classic)
  }

  private func checkEveryShortcutFollowsTheLabel(mode: ShortcutMappingMode) throws {
    var expected: [String: Outcome] = [:]
    var usBase = try rig("com.apple.keylayout.US", mode: mode)
    for flags in Self.flagSets {
      for character in Self.shortcutCharacters {
        let us = try freshPressRig(reusing: &usBase, layoutID: "com.apple.keylayout.US", mode: mode)
        expected["\(flags.glyphs)\(character)"] = press(us, character, flags)
      }
    }
    var mismatches: [String] = []
    var movedChecks: [String] = []
    var checked = 0
    for id in Self.layouts {
      guard (try? layout(id)) != nil else { continue }
      var layoutBase = try rig(id, mode: mode)
      let table = KeyboardLayouts.table(forLayoutID: id)
      // A table moves single-key and ⌥ shortcuts onto other keys on purpose (German ⌥[ is ⌥5): checked by name below.
      let moved = Set(table?.map.flatMap { [$0.from, $0.to] } ?? [])
      for flags in Self.flagSets {
        for character in Self.shortcutCharacters where flags.contains(.command) || !moved.contains(character) {
          // ⇧ + punctuation: shortcuts on the character it types (⇧> / ⇧<), which differs by layout.
          if flags.subtracting(.shift).isEmpty, flags.contains(.shift), !character.isLetter { continue }
          // What the US key does (a shortcut there); keys that do nothing on US may type another shortcut's character
          // on a layout (Spanish ⌥ + ` types [): that's the typed-character rule, checked by name.
          guard let usOutcome = expected["\(flags.glyphs)\(character)"], usOutcome.command != nil || usOutcome.modal != nil else { continue }
          // The key printing it. Digit keys under ⌥ / ⇧ / ⌃: `testCommandNumberRowKeysAreTheirDigits`.
          var keyCode = key(layoutBase, character, flags, labelOnly: true)
          if keyCode == nil, flags.contains(.command), let moved = Self.appKitAnswers[id]?["\(flags.glyphs)\(character)"] {
            // A ⌘ shortcut whose character no key prints: the key macOS gives it (French ⌘[ is ⌘^).
            keyCode = moved
            movedChecks.append("\(id) \(flags.glyphs)\(character)")
          }
          guard let keyCode else { continue }  // no key for it
          let probe = try freshPressRig(reusing: &layoutBase, layoutID: id, mode: mode)
          let outcome = press(probe, keyCode: keyCode, flags)
          checked += 1
          if outcome != usOutcome {
            mismatches.append("\(id) \(flags.glyphs)\(character) (key \(keyCode)): \(outcome), US: \(expected["\(flags.glyphs)\(character)"]!)")
          }
        }
      }
    }
    XCTAssertGreaterThan(checked, 500)
    XCTAssertGreaterThan(movedChecks.count, 20, "shortcuts on the keys macOS gives them")
    XCTAssertTrue(mismatches.isEmpty, "\(mismatches.count) of \(checked):\n" + mismatches.joined(separator: "\n"))
  }

  // MARK: Named cases

  func testDvorakCommandTIsTheKeyLabeledT() throws {
    for mode in [ShortcutMappingMode.modern, .classic] {
      let dvorak = try rig("com.apple.keylayout.Dvorak", mode: mode)
      let t = try XCTUnwrap(key(dvorak, "t", .command))
      XCTAssertEqual(t, USKeyLayout.keyCode(for: "k"), "Dvorak prints T on the US K key")
      XCTAssertEqual(press(dvorak, keyCode: t, .command).command, .newPage, "\(mode): not ⌘K")
      XCTAssertEqual(press(try rig("com.apple.keylayout.Dvorak", mode: mode), "k", .command)?.command, .lazySearchCommands, "\(mode)")
    }
  }

  /// Classic: ⌘ + the key labeled W is Done (reserved), ⌘ + the key labeled , is Preferences once the page passes.
  func testDvorakCommandWAndCommaInClassic() throws {
    let dvorak = try rig("com.apple.keylayout.Dvorak", mode: .classic)
    XCTAssertEqual(press(dvorak, "w", .command)?.before, .consume)
    XCTAssertEqual(dvorak.env.lastExecutedCommandID, .doneActivePage)
    let comma = try XCTUnwrap(press(try rig("com.apple.keylayout.Dvorak", mode: .classic), ",", .command))
    XCTAssertEqual(comma.before, .passThrough, "page first")
    XCTAssertEqual(comma.afterPage, true)
    XCTAssertEqual(comma.command, .accountPreferences)
  }

  /// Dvorak – QWERTY ⌘: ⌘ shortcuts on QWERTY keys, single keys on the Dvorak ones (as typing).
  func testDvorakQwertyCommandUsesQwertyForCommandOnly() throws {
    let rig = try rig("com.apple.keylayout.DVORAK-QWERTYCMD")
    let usT = try XCTUnwrap(USKeyLayout.keyCode(for: "t"))
    XCTAssertEqual(rig.layout.eventCharacters(forKeyCode: usT, flags: []), "y", "types Dvorak")
    XCTAssertEqual(press(rig, keyCode: usT, .command).command, .newPage, "⌘ + the QWERTY T key")
    // Single keys follow typing: D (Done) is the key typing "d" (US H), the US D key types "e".
    let typingD = try XCTUnwrap(rig.layout.keyCode(typing: "d"))
    XCTAssertEqual(typingD, USKeyLayout.keyCode(for: "h"))
    XCTAssertEqual(press(try self.rig("com.apple.keylayout.DVORAK-QWERTYCMD"), keyCode: typingD, []).command, .doneMainPage)
    let fresh = try self.rig("com.apple.keylayout.DVORAK-QWERTYCMD")
    XCTAssertNotEqual(press(fresh, keyCode: USKeyLayout.keyCode(for: "d")!, []).command, .doneMainPage)
  }

  /// ⌘Q holds to quit on the key labeled Q; letting go of that key (⌘ already up, it types another letter then) ends
  /// the hold.
  func testCommandQOnAZERTYAndItsRelease() async throws {
    let french = try rig("com.apple.keylayout.French")
    french.env.timing.quitHold = 0.05
    var terminated = 0
    french.env.terminate = { terminated += 1 }
    let q = try XCTUnwrap(key(french, "q", .command))
    XCTAssertEqual(q, USKeyLayout.keyCode(for: "a"), "AZERTY prints Q on the US A key")
    XCTAssertEqual(french.pipeline.handleKeyDown(event(french, keyCode: q, .command), snapshot: page), .consume)
    XCTAssertEqual(french.env.modals.modal, .quitting)
    _ = french.pipeline.handleKeyUp(event(french, keyCode: q, []), snapshot: page)
    // Once the hold timer has run (not after a fixed time: a loaded Mac runs it late, after a check).
    await french.pipeline.quitTimerSettled()
    XCTAssertEqual(terminated, 0, "a tap, not a hold")
    // Dvorak – QWERTY ⌘: ⌘ + the QWERTY Q key, released after ⌘ (it types "'" without ⌘).
    let dq = try rig("com.apple.keylayout.DVORAK-QWERTYCMD")
    dq.env.timing.quitHold = 0.05
    var dqTerminated = 0
    dq.env.terminate = { dqTerminated += 1 }
    let usQ = try XCTUnwrap(USKeyLayout.keyCode(for: "q"))
    XCTAssertEqual(dq.pipeline.handleKeyDown(event(dq, keyCode: usQ, .command), snapshot: page), .consume)
    _ = dq.pipeline.handleKeyUp(event(dq, keyCode: usQ, []), snapshot: page)
    await dq.pipeline.quitTimerSettled()
    XCTAssertEqual(dqTerminated, 0, "the release ended the hold")
  }

  /// ⌘ alone + a number-row key is its digit by key code (Chrome): AZERTY's & é " ' ( keys, French PC's 6 key (it types
  /// "-": ⌘6, not Zoom out), Czech's "+" key (⌘1). ⌥ + those keys is ⌥ + the digit too (favorites).
  func testCommandNumberRowKeysAreTheirDigits() throws {
    for id in ["com.apple.keylayout.French", "com.apple.keylayout.French-PC", "com.apple.keylayout.Belgian", "com.apple.keylayout.Czech"] {
      for digit in 1...9 {
        let rig = try rig(id)
        rig.context.currentWorkspaceID = rig.context.workspaces.last?.id
        let keyCode = KeyboardLayoutCharacters.digitRowKeyCodes[digit - 1]
        XCTAssertFalse(rig.layout.shortcutCharacters(forKeyCode: keyCode, command: true).label?.isNumber ?? true, "\(id): the digit needs ⇧")
        XCTAssertEqual(press(rig, keyCode: keyCode, .command).command, .goToWorkspace(digit - 1), "\(id) ⌘\(digit)")
      }
    }
    let pc = try rig("com.apple.keylayout.French-PC")
    XCTAssertEqual(pc.layout.eventCharacters(forKeyCode: 22, flags: []), "-")
    XCTAssertEqual(press(pc, keyCode: 22, .command).command, .goToWorkspace(5), "⌘6, not Zoom out")
    XCTAssertEqual(press(try rig("com.apple.keylayout.French-PC"), keyCode: 78, .command).command, .zoomOut, "the keypad −")
    let french = try rig("com.apple.keylayout.French")
    french.context.favoriteIDs = (0..<3).map { _ in UUID() }
    XCTAssertEqual(press(french, keyCode: 19, .option).before, .consume)
    XCTAssertEqual(french.context.activeFavoriteID, french.context.favoriteIDs[1], "⌥ + the é key is ⌥2")
  }

  /// Dvorak – Left / Right Hand rearrange the number row: there ⌘ + those keys follow their labels (Chrome's exception).
  func testDvorakOneHandedNumberRowsFollowTheirLabels() throws {
    let left = try rig("com.apple.keylayout.Dvorak-Left", mode: .classic)
    XCTAssertNil(left.layout.shortcutCharacters(forKeyCode: 18, command: true).numberRowDigit)
    XCTAssertEqual(left.layout.eventCharacters(forKeyCode: 18, flags: []), "[", "the US 1 key types [")
    let back = press(left, keyCode: 18, .command)
    XCTAssertEqual(back.command, .goBackInActive, "⌘[")
  }

  /// QWERTZ: ⌘Z and ⌘Y are the keys labeled Z and Y (swapped from US).
  func testGermanZAndYFollowTheLabels() throws {
    let german = try rig("com.apple.keylayout.German")
    let y = try XCTUnwrap(key(german, "y", .command))
    XCTAssertEqual(y, USKeyLayout.keyCode(for: "z"))
    XCTAssertEqual(press(german, keyCode: y, .command).command, .lazySearchHistory, "⌘Y")
  }

  /// German / Nordic: "=" needs ⇧ (⇧0), "+" has its own key. ⌘ + "+" zooms in, as in Chrome (and its label is ⌘+);
  /// ⌘ + "-" zooms out. The key at the US "=" position (´) is nothing.
  func testGermanAndSwedishZoomInIsCommandPlus() throws {
    for id in ["com.apple.keylayout.German", "com.apple.keylayout.Swedish-Pro"] {
      XCTAssertEqual(press(try rig(id), "+", .command)?.command, .zoomIn, "\(id) ⌘+")
      XCTAssertEqual(press(try rig(id), "-", .command)?.command, .zoomOut, "\(id) ⌘-")
      XCTAssertNotEqual(press(try rig(id), keyCode: USKeyLayout.keyCode(for: "=")!, .command).command, .zoomIn, "\(id): the US = key")
      let labels = try rig(id)
      XCTAssertEqual(labels.env.shortcuts.displayShortcut(for: .zoomIn), Shortcut("+", .command), "\(id) label")
    }
    let us = try rig("com.apple.keylayout.US")
    XCTAssertEqual(us.env.shortcuts.displayShortcut(for: .zoomIn), Shortcut("=", .command))
  }

  /// A ⌘ shortcut whose character no key prints is on the key macOS gives it, and its label shows that key: French
  /// ⌘[ / ⌘] are ⌘^ / ⌘$, German ⌘Ö / ⌘Ä, French PC's Zoom Out ⌘), German ⌘; (focus main ↔ split) ⌘Ü. The key typing
  /// the character with ⌥ / ⌥⇧ is nothing.
  func testACommandShortcutNoKeyPrintsIsOnTheKeyMacOSGivesIt() throws {
    let french = try rig("com.apple.keylayout.French", mode: .classic)
    XCTAssertEqual(press(french, keyCode: 33, .command).command, .goBackInActive, "⌘^")
    XCTAssertEqual(press(try rig("com.apple.keylayout.French", mode: .classic), keyCode: 30, .command).command, .goForwardInActive, "⌘$")
    XCTAssertEqual(press(try rig("com.apple.keylayout.French", mode: .classic), keyCode: 33, [.command, .shift]).command,
                   .previousPageInActive, "⇧⌘^ is ⇧⌘[")
    XCTAssertNil(press(try rig("com.apple.keylayout.French", mode: .classic), keyCode: 23, [.command, .shift, .option]).command,
                 "⌥⇧⌘( (it types [) is nothing")
    XCTAssertEqual(french.env.shortcuts.displayShortcut(for: .goBackInActive), Shortcut("^", .command))
    XCTAssertEqual(french.env.shortcuts.displayShortcut(for: .goForwardInActive), Shortcut("$", .command))

    let german = try rig("com.apple.keylayout.German", mode: .classic)
    XCTAssertEqual(press(german, keyCode: 41, .command).command, .goBackInActive, "⌘Ö")
    XCTAssertEqual(press(try rig("com.apple.keylayout.German", mode: .classic), keyCode: 39, .command).command, .goForwardInActive, "⌘Ä")
    XCTAssertNil(press(try rig("com.apple.keylayout.German", mode: .classic), keyCode: 23, [.command, .option]).command, "⌘⌥5 is nothing")
    XCTAssertEqual(press(try rig("com.apple.keylayout.German"), keyCode: 33, .command).command, .toggleFocus, "⌘Ü is ⌘;")
    XCTAssertEqual(german.env.shortcuts.displayShortcut(for: .goBackInActive)?.glyphDescription, "⌘Ö")
    XCTAssertEqual(press(try rig("com.apple.keylayout.German"), keyCode: 23, .option).command, .previousLastAccessedPage, "⌥5 alone, the table's")

    let pc = try rig("com.apple.keylayout.French-PC")
    XCTAssertEqual(press(pc, keyCode: 27, .command).command, .zoomOut, "French PC ⌘) zooms out")
    XCTAssertEqual(press(try rig("com.apple.keylayout.French-PC"), keyCode: 27, [.command, .option]).command, .zoomTextOut, "⌥⌘)")
    XCTAssertEqual(press(try rig("com.apple.keylayout.French-PC"), keyCode: 22, .command).command, .goToWorkspace(5), "⌘ + the 6 key is ⌘6")
    XCTAssertEqual(pc.env.shortcuts.displayShortcut(for: .zoomOut)?.glyphDescription, "⌘)")

    // A layout printing the character keeps its key: Dvorak's ⌘[ is the key labeled [.
    XCTAssertEqual(press(try rig("com.apple.keylayout.Dvorak", mode: .classic), "[", .command)?.command, .goBackInActive)
    XCTAssertEqual(try rig("com.apple.keylayout.US").env.shortcuts.displayShortcut(for: .goBackInActive)?.glyphDescription, "⌘[")
  }

  /// macOS is asked only for ⌘ shortcuts no key has: never for a digit the number row is, never on a layout printing
  /// every shortcut's character. With the live translator on this Mac's layout (US / ABC): Dew's whole mapping asks
  /// AppKit nothing, and nothing is on a moved key.
  func testMacOSIsAskedOnlyForShortcutsNoKeyHas() throws {
    let all = { (id: String) throws -> [Shortcut] in
      let shortcuts = try self.rig(id, mode: .classic).env.shortcuts
      return shortcuts.appMapping.entries.flatMap(\.shortcuts) + shortcuts.popupMapping.entries.flatMap(\.shortcuts)
    }
    for id in ["com.apple.keylayout.US", "com.apple.keylayout.Dvorak", "com.apple.keylayout.Russian"] {
      XCTAssertEqual(try layout(id).commandShortcutsNoKeyPrints(all(id)).map(\.glyphDescription), [], "\(id) prints every one")
    }
    let french = try layout("com.apple.keylayout.French").commandShortcutsNoKeyPrints(all("com.apple.keylayout.French"))
    XCTAssertEqual(Set(french.map(\.key.character)), ["[", "]", "/", "\\"], "French: no digit (the & é \" … keys are ⌘1–⌘9)")
    let frenchPC = try layout("com.apple.keylayout.French-PC").commandShortcutsNoKeyPrints(all("com.apple.keylayout.French-PC"))
    XCTAssertTrue(frenchPC.contains { $0.key.character == "-" }, "French PC's - is only on the 6 key, ⌘6 there")
  }

  /// ⌘1–⌘9's labels on AZERTY are the number-row key's label, as macOS's menus show them (⌘&); what's pressed is the
  /// digit by key code either way.
  func testCommandDigitLabelsOnAZERTY() throws {
    let french = try rig("com.apple.keylayout.French")
    XCTAssertEqual(french.env.shortcuts.displayShortcut(for: .goToWorkspace(0))?.glyphDescription, "⌘&")
    XCTAssertEqual(french.env.shortcuts.displayShortcut(for: .goToWorkspace(1))?.glyphDescription, "⌘É")
    XCTAssertEqual(press(french, keyCode: 18, .command).command, .goToWorkspace(0))
    XCTAssertEqual(try rig("com.apple.keylayout.US").env.shortcuts.displayShortcut(for: .goToWorkspace(0))?.glyphDescription, "⌘1")
  }

  /// Hints go through the layout's labels (`ShortcutStore.displayShortcut` / `keycaps(for:)`): Classic's Back tooltip
  /// is Go back's active-page twin, ⌘[, which French gives the ^ key; the Workspace 1 tile is ⌘& on AZERTY; a remap
  /// reads the same way; a fixed key (⌘⎋) too.
  func testHintsReadAsTheLayoutsKeys() throws {
    let french = try rig("com.apple.keylayout.French", mode: .classic)
    XCTAssertEqual(french.env.shortcuts.keycaps(for: .goBack), ["command", "^"], "Back in Classic on French")
    XCTAssertEqual(french.env.shortcuts.glyphs(for: .goForward), "⌘$")
    XCTAssertEqual(french.env.shortcuts.keycaps(for: .goToPage(0)), ["command", "&"], "Page 1 on AZERTY in Classic")
    XCTAssertEqual(french.env.shortcuts.keycaps(for: .goToWorkspace(0)), ["control", "1"], "Workspace 1 in Classic")
    french.env.shortcuts.setShortcuts([Shortcut("[", .command)], for: .goBack)
    XCTAssertEqual(french.env.shortcuts.glyphs(for: .goBack), "⌘^", "a remap to ⌘[ reads as its key")

    let modern = try rig("com.apple.keylayout.French")
    XCTAssertEqual(modern.env.shortcuts.keycaps(for: .goToWorkspace(0)), ["command", "&"])
    XCTAssertEqual(modern.env.shortcuts.keycaps(for: Shortcut(.escape, .command)), Shortcut(.escape, .command).strings)

    let us = try rig("com.apple.keylayout.US", mode: .classic)
    XCTAssertEqual(us.env.shortcuts.keycaps(for: .goBack), ["command", "["])
    XCTAssertEqual(us.env.shortcuts.keycaps(for: .goToPage(0)), ["command", "1"])
    XCTAssertEqual(us.env.shortcuts.keycaps(for: .goToWorkspace(0)), ["control", "1"])
  }

  /// "Next time, try the Dew way!" compares the command's hint as the mapping has it with the key pressed: French ⌘[
  /// (the ^ key) is Go back's own ⌘[, so no chance to teach ⌘^, the key just pressed; ⇧⌘N, before the page, is still
  /// one for ⇧W's command.
  /// Tips count the chances and show the hint with the key as it reads (`HintEvent.shortcutChance`).
  func testTheDewWayNudgeComparesTheShortcutNotItsLabel() throws {
    let french = try rig("com.apple.keylayout.French")
    var events: [HintEvent] = []
    french.env.hints.sink = { events.append($0) }
    XCTAssertEqual(press(french, keyCode: 33, .command).command, .goBackInActive, "⌘^ is ⌘[")
    XCTAssertFalse(events.contains { if case .shortcutChance = $0 { true } else { false } }, "\(events)")
    XCTAssertTrue(french.context.toasts.isEmpty, "and no toast of its own")
    let n = try rig("com.apple.keylayout.French")
    var chances: [HintEvent] = []
    n.env.hints.sink = { chances.append($0) }
    _ = press(n, "n", [.command, .shift])
    let command = try XCTUnwrap(n.env.lastExecutedCommandID)
    XCTAssertTrue(chances.contains(.shortcutChance(command, classic: true)), "\(chances)")
    XCTAssertTrue(chances.contains(.command(command, via: .classicKey)), "the classic key isn't the Dew way: \(chances)")
    XCTAssertEqual(n.env.shortcuts.displayShortcut(for: command), Shortcut("w", .shift), "what the hint will name")
  }

  /// Without ⌘ macOS moves nothing: a single key or ⇧ shortcut on a character the layout types with ⇧ is typing that
  /// character, the ⇧ it takes part of it. Spanish ⇧7 types "/": Lazy Search, not ⇧/ (Lazy Search in the side view).
  /// ⇧> / ⇧< stay what they are.
  func testTheShiftACharacterNeedsIsPartOfIt() throws {
    for id in ["com.apple.keylayout.Spanish-ISO", "com.apple.keylayout.Italian-Pro"] {
      let rig = try rig(id)
      XCTAssertEqual(rig.layout.eventCharacters(forKeyCode: 26, flags: .shift), "/", id)
      XCTAssertEqual(press(rig, keyCode: 26, .shift).command, .lazySearch, "\(id) ⇧7 types /")
    }
    XCTAssertEqual(press(try rig("com.apple.keylayout.US"), "/", .shift)?.command, .lazySearchInSide, "US ⇧/ is still the side view")
    XCTAssertEqual(press(try rig("com.apple.keylayout.US"), keyCode: 47, .shift).command, .makeSubpage, "⇧>")
  }

  /// The layout tables still move single keys and ⌥ shortcuts (German ⌥[ / ⌥] stay on ⌥5 / ⌥6), and labels
  /// show the moved key.
  func testTablesMoveSingleKeysAndOptionShortcutsOnly() throws {
    let german = try rig("com.apple.keylayout.German")
    XCTAssertEqual(german.env.shortcuts.appMapping[.previousLastAccessedPage], [Shortcut("5", .option)])
    XCTAssertEqual(german.env.shortcuts.displayShortcut(for: .previousLastAccessedPage), Shortcut("5", .option))
    XCTAssertEqual(german.env.shortcuts.displayShortcut(for: .goToWorkspace(4)), Shortcut("5", .command))
    XCTAssertEqual(press(german, keyCode: 23, .option).command, .previousLastAccessedPage)
    let french = try rig("com.apple.keylayout.French")
    XCTAssertEqual(french.env.shortcuts.displayShortcut(for: .goToWorkspace(0)), Shortcut("&", .command), "⌘1 is the & key, as macOS shows it")
    XCTAssertEqual(french.env.shortcuts.displayShortcut(for: .goBack), Shortcut("("))
  }

  /// Non-Latin layouts: ⌘ shortcuts, single keys and ⌥ / ⌃ ones on the Latin ⌘ table (macOS's fallback).
  func testNonLatinLayoutsUseTheLatinCommandTable() throws {
    for id in ["com.apple.keylayout.Russian", "com.apple.keylayout.Greek", "com.apple.keylayout.Hebrew", "com.apple.keylayout.2SetHangul"] {
      let rig = try rig(id)
      let usT = try XCTUnwrap(USKeyLayout.keyCode(for: "t"))
      XCTAssertNotEqual(rig.layout.eventCharacters(forKeyCode: usT, flags: []), "t", "\(id) types its own script")
      XCTAssertEqual(press(rig, keyCode: usT, .command).command, .newPage, "\(id) ⌘T")
      XCTAssertEqual(press(try self.rig(id), keyCode: USKeyLayout.keyCode(for: "d")!, []).command, .doneMainPage, "\(id) D")
      XCTAssertEqual(press(try self.rig(id), keyCode: USKeyLayout.keyCode(for: "e")!, .option).command, .toggleExtensionsManager, "\(id) ⌥E")
    }
  }

  /// ⌃ + a letter types a control character (⌃I is a tab): it isn't ⌃Tab (next page).
  func testControlLetterIsNotTheControlCharacterItTypes() throws {
    let us = try rig("com.apple.keylayout.US", mode: .classic)
    XCTAssertEqual(us.layout.eventCharacters(forKeyCode: USKeyLayout.keyCode(for: "i")!, flags: .control), "\t")
    XCTAssertNil(press(us, "i", .control)?.command)
    XCTAssertEqual(press(try rig("com.apple.keylayout.US", mode: .classic), keyCode: 48, .control).command, .recentPageNext, "⌃Tab")
  }

  /// Inside a page's field the page hands an unused ⌘ key back and Dew offers it to the main menu before the second
  /// pass (Edit ▸ Copy…). There, too, ⌘ + a number-row key is its digit: French PC's ⌘ + the 6 key (it types "-") must
  /// not be a ⌘- menu item (View ▸ Zoom Out). Checked with a real `NSMenu`.
  func testTheMenuSeesCommandNumberRowKeysAsTheirDigits() throws {
    let pc = try rig("com.apple.keylayout.French-PC")
    let six = event(pc, keyCode: 22, .command)
    XCTAssertEqual(six.characters, "-")
    let digitEvent = try XCTUnwrap(pc.pipeline.menuEvent(six))
    XCTAssertEqual(digitEvent.characters, "6")
    XCTAssertEqual(digitEvent.keyCode, 22)
    let target = MenuTarget()
    func menu(_ key: String) -> NSMenu {
      let menu = NSMenu()
      let item = NSMenuItem(title: key, action: #selector(MenuTarget.fire(_:)), keyEquivalent: key)
      item.keyEquivalentModifierMask = .command
      item.target = target
      menu.addItem(item)
      return menu
    }
    let real = try XCTUnwrap(six.nsEvent(type: .keyDown, windowNumber: 0))
    let digit = try XCTUnwrap(digitEvent.nsEvent(type: .keyDown, windowNumber: 0))
    // `performKeyEquivalent` answers whether an item matched.
    XCTAssertTrue(menu("-").performKeyEquivalent(with: real), "AppKit alone takes ⌘ + the 6 key as ⌘-")
    XCTAssertFalse(menu("-").performKeyEquivalent(with: digit), "not Zoom Out")
    XCTAssertTrue(menu("6").performKeyEquivalent(with: digit), "a ⌘6 item")
    // Already the digit, not ⌘ alone, or no digit: the event as it is.
    let us = try rig("com.apple.keylayout.US")
    XCTAssertNil(us.pipeline.menuEvent(event(us, keyCode: 22, .command)))
    XCTAssertNil(pc.pipeline.menuEvent(event(pc, keyCode: 22, [.command, .shift])))
    XCTAssertNil(pc.pipeline.menuEvent(event(pc, keyCode: USKeyLayout.keyCode(for: "t")!, .command)))
    let left = try rig("com.apple.keylayout.Dvorak-Left")
    XCTAssertNil(left.pipeline.menuEvent(event(left, keyCode: 18, .command)))
    let czech = try rig("com.apple.keylayout.Czech")
    XCTAssertEqual(czech.pipeline.menuEvent(event(czech, keyCode: 18, .command))?.characters, "1", "Czech's + key")
  }

  /// View ▸ Actual Size / Zoom In / Zoom Out on French and French PC: the items show the key you press, and each zoom
  /// key runs once, from a page and from inside its text field, where the menu is offered the key
  /// before the second pass (⌘ + a number-row key as its digit). Actual Size is ⌘ + the à key: the menu sees ⌘0, which
  /// its ⌘À item doesn't match, so the second pass runs it. French PC's 6 key stays Workspace 6 (the menu sees ⌘6), and
  /// its Zoom Out is ⌘).
  func testViewMenuZoomItemsOnFrenchLayouts() throws {
    let zoom: [CommandID] = [.zoomReset, .zoomIn, .zoomOut]
    let textField = KeyboardFocusSnapshot(window: .main, responder: .webContent(.primary), editableFocused: true)
    let menuTarget = MenuTarget()
    /// The View menu's zoom item, as `MenuBarBuilder` makes it, alone in a menu (`performKeyEquivalent` says whether it
    /// matched; the unit test has no app to send the action).
    func menu(_ rig: Rig, _ command: CommandID) throws -> NSMenu {
      let shortcut = try XCTUnwrap(rig.env.shortcuts.displayShortcut(for: command))
      let menu = NSMenu()
      let item = NSMenuItem(title: command.rawValue, action: #selector(MenuTarget.fire(_:)), keyEquivalent: String(shortcut.key.character).lowercased())
      item.keyEquivalentModifierMask = .command
      item.allowsAutomaticKeyEquivalentLocalization = false
      item.target = menuTarget
      menu.addItem(item)
      return menu
    }
    /// What ⌘ + the key runs and which way, routed as `KeyboardMonitor` does: the pipeline's first pass; else (the page
    /// passed it on) inside a text field the menu, then the second pass; on a page the second pass, then the menu.
    func run(_ id: String, _ mode: ShortcutMappingMode, keyCode: UInt16, inTextField: Bool) throws -> String {
      let rig = try rig(id, mode: mode)
      let snapshot = inTextField ? textField : page
      let down = event(rig, keyCode: keyCode, .command)
      let offered = try XCTUnwrap((rig.pipeline.menuEvent(down) ?? down).nsEvent(type: .keyDown, windowNumber: 0))
      func ran() -> String { rig.env.lastExecutedCommandID?.rawValue ?? "nothing" }
      if rig.pipeline.handleKeyDown(down, snapshot: snapshot) == .consume { return "first pass \(ran())" }
      func menuRuns() throws -> String? {
        let matched = try zoom.filter { try menu(rig, $0).performKeyEquivalent(with: offered) }
        return matched.isEmpty ? nil : "menu \(matched.map(\.rawValue).joined(separator: " "))"
      }
      func secondPass() -> String? { rig.pipeline.handleUnconsumedKeyDown(down, snapshot: snapshot) ? "second pass \(ran())" : nil }
      return try (inTextField ? menuRuns() ?? secondPass() : secondPass() ?? menuRuns()) ?? "nothing"
    }
    for (id, zoomOut) in [("com.apple.keylayout.French", "-"), ("com.apple.keylayout.French-PC", ")")] {
      for mode in [ShortcutMappingMode.modern, .classic] {
        let rig = try rig(id, mode: mode)
        let name = "\(id) \(mode)"
        XCTAssertEqual(rig.layout.eventCharacters(forKeyCode: 29, flags: []), "à")
        XCTAssertEqual(zoom.map { rig.env.shortcuts.displayShortcut(for: $0)?.glyphDescription }, ["⌘À", "⌘=", "⌘\(zoomOut)"], name)
        // Modern takes ⌘= / ⌘- / ⌘0 before a page, Classic after (Chrome's page-first keys); in a text field the
        // page has them first either way.
        let onPage = mode == .modern ? "first pass" : "second pass"
        let sixCommand = mode == .modern ? CommandID.goToWorkspace(5).rawValue : CommandID.goToPage(5).rawValue
        let keys: [(String, UInt16?, page: String, textField: String)] = [
          ("the à key", 29, "\(onPage) zoomReset", "second pass zoomReset"),
          ("=", key(rig, "=", .command), "\(onPage) zoomIn", "menu zoomIn"),
          (zoomOut, key(rig, Character(zoomOut), .command, labelOnly: true), "\(onPage) zoomOut", "menu zoomOut"),
          ("the 6 key", 22, "\(onPage) \(sixCommand)", "second pass \(sixCommand)"),
        ]
        for (key, keyCode, page, field) in keys {
          let keyCode = try XCTUnwrap(keyCode, "\(name): no key for \(key)")
          XCTAssertEqual(try run(id, mode, keyCode: keyCode, inTextField: false), page, "\(name) ⌘ + \(key) on a page")
          XCTAssertEqual(try run(id, mode, keyCode: keyCode, inTextField: true), field, "\(name) ⌘ + \(key) in a text field")
        }
      }
    }
  }

  /// "Search from anywhere" is a system hot key, registered by key code: the key printing its character on the active
  /// layout, as inside Dew (⌥⌘N is the key labeled N on Dvorak).
  func testSystemHotKeysAreOnTheKeyPrintingTheirCharacter() throws {
    let optionCommandN = Shortcut("n", [.command, .option])
    func code(_ id: String, _ shortcut: Shortcut) throws -> UInt16? { try layout(id).keyCode(for: shortcut) }
    XCTAssertEqual(try code("com.apple.keylayout.US", optionCommandN), USKeyLayout.keyCode(for: "n"))
    XCTAssertEqual(try code("com.apple.keylayout.Dvorak", optionCommandN), USKeyLayout.keyCode(for: "l"), "Dvorak N")
    XCTAssertEqual(try code("com.apple.keylayout.Colemak", optionCommandN), USKeyLayout.keyCode(for: "j"), "Colemak N")
    XCTAssertEqual(try code("com.apple.keylayout.DVORAK-QWERTYCMD", optionCommandN), USKeyLayout.keyCode(for: "n"), "QWERTY under ⌘")
    XCTAssertEqual(try code("com.apple.keylayout.Russian", optionCommandN), USKeyLayout.keyCode(for: "n"), "the Latin ⌘ table")
    XCTAssertEqual(try code("com.apple.keylayout.French", Shortcut("a", [.command, .option])), USKeyLayout.keyCode(for: "q"), "AZERTY A")
    XCTAssertEqual(try code("com.apple.keylayout.French", Shortcut("1", [.command, .option])), 18, "a digit is its number-row key")
    XCTAssertEqual(try code("com.apple.keylayout.German", Shortcut("z", [.command, .control])), USKeyLayout.keyCode(for: "y"), "QWERTZ Z")
    XCTAssertNil(try code("com.apple.keylayout.German", Shortcut("[", [.command, .option])), "no key types [ without ⌥ there")
    // The app's translator follows the active layout (this Mac's), the US table without one.
    let uncached = SystemKeyTranslator()
    let cached = SystemKeyTranslator(cachesCurrentLayout: true)
    XCTAssertNotNil(uncached.keyCode(for: optionCommandN))
    XCTAssertEqual(cached.currentLayoutID, uncached.currentLayoutID)
    XCTAssertEqual(cached.liveCurrentLayoutID(), uncached.currentLayoutID)
    XCTAssertEqual(cached.keyCode(for: optionCommandN), uncached.keyCode(for: optionCommandN))
    cached.invalidate()
    XCTAssertEqual(cached.currentLayoutID, uncached.currentLayoutID)
  }

  // MARK: Input-source keys

  /// A JIS keyboard type (`KBGetLayoutType`), whatever keyboard this Mac has.
  private static let jisKeyboard = UInt32((0..<256).first { KBGetLayoutType(Int16($0)) == UInt32(kKeyboardJIS) }!)

  /// A JIS keyboard's 英数 (Eisu) and かな (Kana) switch the input source. macOS gives their key-downs a space, as the
  /// layout's table does on a JIS keyboard (ABC, US, 2-Set Korean), but they aren't Space: in Lazy Search's empty field
  /// they go on to the field's input method and the bar stays, in both styles; on a page they run nothing, before or
  /// after it, with or without the modifiers Space's shortcuts have. Modern's Space still closes the bar and opens it on a
  /// page, and ¥ and _, JIS keys that type their character, stay theirs.
  func testJISEisuAndKanaAreNotSpace() throws {
    let emptyField = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: true, isEmpty: true))
    let nothing = Outcome(before: .passThrough, afterPage: false, command: nil, modal: nil)
    for layoutID in ["com.apple.keylayout.ABC", "com.apple.keylayout.US", "com.apple.keylayout.2SetHangul"] {
      for mode in [ShortcutMappingMode.modern, .classic] {
        let rig = try rig(layoutID, mode: mode, keyboardType: Self.jisKeyboard)
        let what = "\(layoutID), \(mode)"
        XCTAssertEqual(rig.layout.shortcutCharacters(forKeyCode: 49, command: false).label, " ", what)
        XCTAssertEqual(rig.layout.shortcutCharacters(forKeyCode: 93, command: false).label, "¥", what)
        XCTAssertEqual(rig.layout.shortcutCharacters(forKeyCode: 94, command: false).label, "_", what)
        for keyCode in KeyCode.inputSourceKeys.sorted() {
          let key = event(rig, keyCode: keyCode, [])
          XCTAssertEqual(key.characters, " ", "\(what): the event as macOS delivers it")
          XCTAssertNil(rig.layout.shortcutCharacters(forKeyCode: keyCode, command: false).label, "\(what), key \(keyCode)")
          XCTAssertFalse(key.nsEvent(type: .keyDown, windowNumber: 0)!.isSpaceKey, "\(what), key \(keyCode): no button press")
          rig.env.modals.present(.lazySearch(LazySearchRequest()))
          let outcome = press(rig, keyCode: keyCode, [], snapshot: emptyField)
          XCTAssertEqual(outcome.before, .passThrough, "\(what), key \(keyCode): to the field's input method")
          XCTAssertEqual(outcome.modal, "lazySearch", "\(what), key \(keyCode): the bar stays")
          rig.env.modals.dismiss()
          for flags: ShortcutModifiers in [[], [.shift], [.option], [.option, .shift]] {
            XCTAssertEqual(press(rig, keyCode: keyCode, flags), nothing, "\(what), key \(keyCode) \(flags) on a page")
          }
        }
        // Modern's Space: closes the empty bar, opens it on a page.
        guard mode == .modern else { continue }
        rig.env.modals.present(.lazySearch(LazySearchRequest()))
        XCTAssertEqual(press(rig, keyCode: 49, [], snapshot: emptyField).modal, nil, "\(what): Space closes the bar")
        XCTAssertEqual(press(rig, keyCode: 49, []).command, .lazySearch, "\(what): Space on a page")
      }
    }
  }

  /// Recording a shortcut records the key's label: on Dvorak the key labeled U, on AZERTY's "&" key ⌘1.
  func testRecordingRecordsTheLabel() throws {
    let dvorak = try rig("com.apple.keylayout.Dvorak")
    dvorak.env.keyboard.recording = (.renameMainPage, nil)
    press(dvorak, "u", [.command, .option])
    XCTAssertEqual(dvorak.env.shortcuts.shortcuts(for: .renameMainPage), [Shortcut("u", [.command, .option])])
    let french = try rig("com.apple.keylayout.French")
    french.env.keyboard.recording = (.renameMainPage, nil)
    press(french, keyCode: 18, [.command, .option])
    XCTAssertEqual(french.env.shortcuts.shortcuts(for: .renameMainPage), [Shortcut("1", [.command, .option])])
    let czech = try rig("com.apple.keylayout.Czech")
    czech.env.keyboard.recording = (.renameMainPage, nil)
    press(czech, keyCode: 18, .command)
    XCTAssertEqual(czech.env.shortcuts.shortcuts(for: .renameMainPage), [Shortcut("1", .command)], "the + key under ⌘ is ⌘1")
  }

  /// Switching layout while Dew runs: the table follows the layout id (`KeyboardMonitor` checks it on every key), and
  /// the translator's characters are the new layout's.
  func testLayoutSwitchRebuildsTheTable() throws {
    let rig = try rig("com.apple.keylayout.French")
    XCTAssertNotNil(rig.env.shortcuts.layoutTable)
    XCTAssertEqual(rig.env.shortcuts.appMapping[.goBack], [Shortcut("(")])
    let revision = rig.env.shortcuts.revision
    rig.env.shortcuts.setKeyboardLayout("com.apple.keylayout.Dvorak")
    XCTAssertNil(rig.env.shortcuts.layoutTable)
    XCTAssertEqual(rig.env.shortcuts.appMapping[.goBack], [Shortcut("[")])
    XCTAssertGreaterThan(rig.env.shortcuts.revision, revision, "menus rebuild their key equivalents")
  }
}

/// A menu item's target (enables the item; the unit test has no app to send the action).
@MainActor
private final class MenuTarget: NSObject {
  @objc func fire(_ sender: NSMenuItem) {}
}

/// The real layout's characters, with the keys macOS gave its moved ⌘ shortcuts as measured on a test Mac
/// (`KeyboardLayoutTests.appKitAnswers`): AppKit itself only answers for the active layout.
@MainActor
private final class RecordedAppKitTranslator: KeyTranslating {
  let layoutID: String
  let layout: KeyboardLayoutCharacters
  let answers: [String: UInt16]
  init(layoutID: String, layout: KeyboardLayoutCharacters, answers: [String: UInt16]) {
    self.layoutID = layoutID; self.layout = layout; self.answers = answers
  }
  func shortcutCharacters(forKeyCode keyCode: UInt16, command: Bool) -> ShortcutKeyCharacters {
    layout.shortcutCharacters(forKeyCode: keyCode, command: command)
  }
  func types(_ character: Character) -> Bool { layout.types(character) }
  var currentLayoutID: String? { layoutID }
  func commandKeyCode(for character: Character, modifiers: ShortcutModifiers) -> UInt16? {
    layout.typesUnderCommand(character) ? nil : answers["\(modifiers.intersection(.flagsThatMatter).glyphs)\(character)"]
  }
  func commandCharacter(forKeyCode keyCode: UInt16, modifiers: ShortcutModifiers) -> Character? {
    let glyphs = modifiers.intersection(.flagsThatMatter).glyphs
    return answers.first { $0.value == keyCode && $0.key.dropLast() == glyphs && $0.key.count == glyphs.count + 1 }?.key.last
  }
}
