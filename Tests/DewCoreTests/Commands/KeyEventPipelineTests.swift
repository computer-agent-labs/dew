import AppKit
import XCTest
@testable import DewCore

/// Translator fake: US table with per-key overrides of the label (what the layout prints on the key). Real layouts:
/// `KeyboardLayoutTests`.
@MainActor
final class FakeKeyTranslator: KeyTranslating {
  var overrides: [UInt16: Character] = [:]
  var layoutID: String? = "com.apple.keylayout.US"
  func shortcutCharacters(forKeyCode keyCode: UInt16, command: Bool) -> ShortcutKeyCharacters {
    ShortcutKeyCharacters(label: overrides[keyCode] ?? USKeyLayout.characters[keyCode],
                          numberRowDigit: KeyboardLayoutCharacters.numberRowDigit(keyCode, layoutID: layoutID))
  }
  func types(_ character: Character) -> Bool {
    overrides.values.contains(character) || (USKeyLayout.typed.contains(character) && !overrides.keys.contains { USKeyLayout.characters[$0] == character })
  }
  var currentLayoutID: String? { layoutID }
}

@MainActor
final class KeyEventPipelineTests: XCTestCase {
  private var context: PreviewCommandContext!
  private var env: CommandEnvironment!
  private var pipeline: KeyEventPipeline!
  private var translator: FakeKeyTranslator!
  private var time: TimeInterval = 1000
  private var terminated = 0

  override func setUp() async throws {
    context = PreviewCommandContext.sample()
    context.focusedArea = .primary
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    env.timing.quitHold = 0.05
    env.timing.modifierLongPress = 0.05
    env.timing.escapeUnfocusDelay = 0.01
    env.terminate = { [unowned self] in self.terminated += 1 }
    translator = FakeKeyTranslator()
    pipeline = KeyEventPipeline(env: env, translator: translator)
    terminated = 0
  }

  func testWelcomeGateLeavesTypingToAppKitAndBlocksBrowserCommands() {
    env.allowsBrowserCommands = { false }
    let snapshot = KeyboardFocusSnapshot(window: .main, responder: .window)
    for character: Character in [" ", "d", "w", "k"] {
      XCTAssertEqual(pipeline.handleKeyDown(down(character), snapshot: snapshot), .passThrough)
      XCTAssertEqual(pipeline.handleKeyUp(up(character), snapshot: snapshot), .passThrough)
    }
    XCTAssertEqual(pipeline.handleKeyDown(down("v", .command), snapshot: snapshot), .passThrough,
                   "AppKit still receives paste in the welcome fields")
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(down("k", .command), snapshot: snapshot))
    env.run(.newPage)
    env.performMenuCommand(.lazySearchCommands, keyEvent: nil)
    XCTAssertNil(env.lastExecutedCommandID)
    XCTAssertNil(env.modals.modal)
    env.allowsBrowserCommands = { true }
    env.run(.newPage)
    XCTAssertEqual(env.lastExecutedCommandID, .newPage)
  }

  // MARK: Fast paths (key delay): the same shortcuts with and without them
  // The exhaustive sweeps over every key and setting: KeyEventFastPathSweepTests.swift, a class per mode and preference.

  /// A key whose label tier names a shortcut that isn't reserved and whose typed character names a reserved one
  /// (Classic ⌘T): the earlier tier wins, so nothing runs before the page, with or without the fast path; and the other
  /// way round the reserved one runs.
  func testAnEarlierTiersShortcutStillBeatsALaterReservedOne() {
    env.setMappingMode(.classic)
    translator.overrides = [17: "y", 16: "t"]  // the T key prints "y", the Y key prints "t"
    let tKey = event(.keyDown, keyCode: 17, characters: "t", flags: .command)
    let yKey = event(.keyDown, keyCode: 16, characters: "y", flags: .command)
    for snapshot in [page, typingInPage] {
      for key in [tKey, yKey] {
        pipeline.usesKeyFastPaths = false
        let walked = pipeline.reservedCommand(key, keys: keys(key), snapshot: snapshot)
        pipeline.usesKeyFastPaths = true
        XCTAssertEqual(pipeline.reservedCommand(key, keys: keys(key), snapshot: snapshot), walked, "key \(key.keyCode)")
      }
      XCTAssertEqual(pipeline.reservedCommand(yKey, keys: keys(yKey), snapshot: snapshot), .newPage, "⌘ + the key printing t")
    }
  }

  /// A key typed into a page's field names no "page passed on it" shortcut without ⌘ or the override key, still does
  /// with ⌘ (⌘L), and with the override key held the walk runs as before.
  func testTypingIntoAPageFieldSkipsOnlyWhatCantRun() {
    XCTAssertNil(pipeline.secondPassCommand(down("l"), snapshot: typingInPage))
    XCTAssertNil(pipeline.secondPassCommand(event(.keyDown, keyCode: 47, characters: ">", flags: .shift), snapshot: typingInPage))
    XCTAssertEqual(pipeline.secondPassCommand(down("l", .command), snapshot: typingInPage), .editActivePageLink)
    // ⌃ + a digit types nothing (macOS gives ⌃2 a control character): Classic's workspace numbers run from a field, as ⌘
    // keys do, with or without the fast path. Not a ⌃ letter (Modern's ⌃W), a field's own key, nor another command on
    // a ⌃ digit.
    env.setMappingMode(.classic)
    for (character, typed) in [("1", "1"), ("2", "\u{0}"), ("3", "\u{1B}")] as [(Character, String)] {
      time += 0.05
      let ns = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control, timestamp: time, windowNumber: 0, context: nil,
                                characters: typed, charactersIgnoringModifiers: String(character), isARepeat: false,
                                keyCode: USKeyLayout.keyCode(for: character)!)!
      let index = Int(String(character))! - 1
      pipeline.usesKeyFastPaths = false
      XCTAssertEqual(pipeline.secondPassCommand(KeyEvent(ns), snapshot: typingInPage), .goToWorkspace(index), "⌃\(character), walked")
      pipeline.usesKeyFastPaths = true
      XCTAssertEqual(pipeline.secondPassCommand(KeyEvent(ns), snapshot: typingInPage), .goToWorkspace(index), "⌃\(character)")
    }
    // Only the number commands: another command someone put on ⌃ + a digit stays the field's.
    env.shortcuts.update(Shortcut("0", .control), replacing: nil, for: .reloadPage)
    XCTAssertEqual(pipeline.secondPassCommand(down("0", .control), snapshot: page), .reloadPage, "a page passed on ⌃0")
    XCTAssertNil(pipeline.secondPassCommand(down("0", .control), snapshot: typingInPage), "⌃0 Reload stays the field's")
    env.shortcuts.resetAll()
    env.setMappingMode(.modern)
    env.settings.settings.shortcutPreference = .preferWebsite
    XCTAssertEqual(pipeline.secondPassCommand(controlKey("w"), snapshot: page), .createPrivateWorkspace, "a page passed on ⌃W")
    XCTAssertNil(pipeline.secondPassCommand(controlKey("w"), snapshot: typingInPage), "⌃W stays the field's")
    env.keyboard.overrideMode = true
    for character: Character in ["l", "d", "t", "/", " "] {
      let key = down(character)
      pipeline.usesKeyFastPaths = false
      let walked = pipeline.secondPassCommand(key, snapshot: typingInPage)
      pipeline.usesKeyFastPaths = true
      XCTAssertEqual(pipeline.secondPassCommand(key, snapshot: typingInPage), walked, "override held: \(character)")
    }
    env.keyboard.overrideMode = false
  }

  private func keys(_ key: KeyEvent) -> ShortcutKeyCharacters {
    translator.shortcutCharacters(forKeyCode: key.keyCode, command: key.modifiers.contains(.command))
  }

  // MARK: Synthetic events

  /// Real `NSEvent`s (as the local monitor receives them), converted with `KeyEvent(_:)`.
  private func event(_ type: NSEvent.EventType, keyCode: UInt16, characters: String, flags: NSEvent.ModifierFlags = [], repeat isARepeat: Bool = false,
                     timestamp: TimeInterval? = nil) -> KeyEvent {
    if timestamp == nil { time += 0.05 }
    let ns = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: timestamp ?? time, windowNumber: 0, context: nil,
                              characters: characters, charactersIgnoringModifiers: characters, isARepeat: isARepeat, keyCode: keyCode)!
    return KeyEvent(ns)
  }

  private func down(_ character: Character, _ flags: NSEvent.ModifierFlags = [], repeat isARepeat: Bool = false) -> KeyEvent {
    event(.keyDown, keyCode: USKeyLayout.keyCode(for: character)!, characters: String(character), flags: flags, repeat: isARepeat)
  }

  private func up(_ character: Character, _ flags: NSEvent.ModifierFlags = []) -> KeyEvent {
    event(.keyUp, keyCode: USKeyLayout.keyCode(for: character)!, characters: String(character), flags: flags)
  }

  /// A letter with ⌃ held as macOS delivers it: `characters` is the control character (⌃D is U+0004),
  /// `charactersIgnoringModifiers` the letter, with ⇧ when held.
  private func controlKey(_ character: Character, _ flags: NSEvent.ModifierFlags = .control, type: NSEvent.EventType = .keyDown) -> KeyEvent {
    time += 0.05
    let control = String(UnicodeScalar(character.asciiValue! & 0x1F))
    let ignoring = flags.contains(.shift) ? String(character).uppercased() : String(character)
    let ns = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: time, windowNumber: 0, context: nil,
                              characters: control, charactersIgnoringModifiers: ignoring, isARepeat: false,
                              keyCode: USKeyLayout.keyCode(for: character)!)!
    return KeyEvent(ns)
  }

  private func arrowDown(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags = []) -> KeyEvent {
    event(.keyDown, keyCode: keyCode, characters: USKeyLayout.eventCharacters(forKeyCode: keyCode)!, flags: flags.union([.function, .numericPad]))
  }

  private var page: KeyboardFocusSnapshot { KeyboardFocusSnapshot(window: .main, responder: .webContent(.primary), editableFocused: false) }
  private var typingInPage: KeyboardFocusSnapshot { KeyboardFocusSnapshot(window: .main, responder: .webContent(.primary), editableFocused: true) }
  private var appChrome: KeyboardFocusSnapshot { KeyboardFocusSnapshot(window: .main, responder: .window) }

  private func press(_ character: Character, _ flags: NSEvent.ModifierFlags = [], _ snapshot: KeyboardFocusSnapshot) -> (down: KeyDispatch, up: KeyDispatch) {
    let d = pipeline.handleKeyDown(down(character, flags), snapshot: snapshot)
    let u = pipeline.handleKeyUp(up(character, flags), snapshot: snapshot)
    return (d, u)
  }

  private func flags(_ flags: NSEvent.ModifierFlags) {
    time += 0.05
    pipeline.handleFlagsChanged(ShortcutModifiers(rawValue: flags.rawValue), timestamp: time)
  }

  private func closedTabs() -> Int { context.log.filter { $0.hasPrefix("closeTab") }.count }

  // MARK: Single keys and editable focus

  func testSingleKeyShortcutRunsAndSwallowsItsKeyUp() {
    let primary = context.primaryTabID!
    let result = press("d", [], page)
    XCTAssertEqual(result.down, .consume)
    XCTAssertEqual(result.up, .consume, "keyUp of a consumed keyDown is swallowed")
    XCTAssertTrue(context.log.contains("closeTab(\(primary))"))
    XCTAssertEqual(pipeline.handleKeyUp(up("x"), snapshot: page), .passThrough)
  }

  func testSingleKeysAreSuppressedWhileTypingInAPage() {
    let result = press("d", [], typingInPage)
    XCTAssertEqual(result.down, .passThrough)
    XCTAssertEqual(result.up, .passThrough)
    XCTAssertEqual(closedTabs(), 0)
  }

  /// A video or a player the page focused gets every plain key, as a page's field does: Space, ↓ and ↑ (play / pause,
  /// volume, as in Chrome and Safari), and a single key the person put a Dew command on (a player's J). Off it they're
  /// Dew's (Lazy Search, the next and previous page, the person's J), and with the override key held so are these.
  func testAFocusedVideoGetsThePlainKeys() {
    let video = KeyboardFocusSnapshot(window: .main, responder: .webContent(.primary), mediaFocused: true)
    let pageSwitches = { self.context.log.filter { $0.hasPrefix("goToNextTab") || $0.hasPrefix("goToPreviousTab") }.count }
    XCTAssertEqual(press(" ", [], video).down, .passThrough, "Space: play / pause")
    XCTAssertNil(env.modals.modal, "no Lazy Search")
    XCTAssertEqual(pipeline.handleKeyDown(arrowDown(KeyCode.downArrow), snapshot: video), .passThrough, "↓: volume")
    XCTAssertEqual(pipeline.handleKeyDown(arrowDown(KeyCode.upArrow), snapshot: video), .passThrough, "↑: volume")
    XCTAssertEqual(pageSwitches(), 0)

    XCTAssertEqual(pipeline.handleKeyDown(arrowDown(KeyCode.downArrow), snapshot: page), .consume, "off the video ↓ is the next page")
    XCTAssertEqual(pageSwitches(), 1)
    XCTAssertEqual(press("d", [], video).down, .passThrough, "D goes to the player too")
    XCTAssertNotEqual(env.lastExecutedCommandID, .doneMainPage)

    // ⇧ counts as plain (YouTube's < > speed): ⇧W, an incognito workspace on a page
    // (`testShiftWControlWAndShiftCommandNMakeAnIncognitoWorkspace`), is the player's.
    XCTAssertEqual(press("w", .shift, video).down, .passThrough, "⇧W: the player's")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("createWorkspace(") }, "no incognito workspace")

    // A plain J the person moved a Dew command to (off Next page, onto Done) is the player's while it has the keys
    // (YouTube's back 10 s); Dew's again once they're given back.
    env.shortcuts.clear(Shortcut("j"), for: .nextPage)
    env.shortcuts.setShortcuts([Shortcut("j")], for: .doneMainPage)
    XCTAssertEqual(press("j", [], video).down, .passThrough, "J: the player's")
    XCTAssertNotEqual(env.lastExecutedCommandID, .doneMainPage)
    XCTAssertEqual(press("j", [], page).down, .consume, "off the video J is the person's Dew command")
    XCTAssertEqual(env.lastExecutedCommandID, .doneMainPage)

    env.keyboard.overrideMode = true
    XCTAssertEqual(pipeline.handleKeyDown(arrowDown(KeyCode.upArrow), snapshot: video), .consume, "override held: ↑ is Dew's")
    XCTAssertEqual(pageSwitches(), 2)
    env.keyboard.overrideMode = false

    // Esc gives them back to Dew (the shell's `releaseMediaKeys`), and still reaches the page; only a plain Esc to a page
    // whose video has them.
    var released = 0
    pipeline.releaseMediaKeys = { released += 1 }
    let escape = { (flags: NSEvent.ModifierFlags, snapshot: KeyboardFocusSnapshot) in
      self.pipeline.handleKeyDown(self.event(.keyDown, keyCode: KeyCode.escape, characters: "\u{1b}", flags: flags), snapshot: snapshot)
    }
    XCTAssertEqual(escape([], video), .passThrough, "the page gets the Esc")
    XCTAssertEqual(released, 1)
    _ = escape([], page)
    _ = escape(.shift, video)
    XCTAssertEqual(released, 1, "not off the video, nor ⇧Esc")
  }

  // MARK: ⇧⌘A, the Workspaces sheet

  /// ⇧⌘A opens the Workspaces sheet from the window (⌘A's own step doesn't take every ⌘ … A), and closes it again
  /// though the sheet's search field has the keyboard (no mapping applies under a modal).
  func testShiftCommandAOpensTheWorkspacesSheetAndClosesItAgain() {
    let searchField = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: false, isEmpty: true))
    for mode in [ShortcutMappingMode.modern, .classic] {
      env.setMappingMode(mode)
      env.modals.dismiss()
      XCTAssertEqual(press("a", [.command, .shift], appChrome).down, .consume, "\(mode)")
      XCTAssertEqual(env.modals.modal, .workspaceOverview, "⇧⌘A opens it (\(mode))")
      XCTAssertEqual(press("a", [.command, .shift], searchField).down, .consume, "\(mode)")
      XCTAssertNil(env.modals.modal, "⇧⌘A again closes it, from its search field (\(mode))")

      // Held: its repeats open it once, and close it once.
      XCTAssertEqual(press("a", [.command, .shift], appChrome).down, .consume)
      XCTAssertEqual(pipeline.handleKeyDown(down("a", [.command, .shift], repeat: true), snapshot: searchField), .consume)
      XCTAssertEqual(env.modals.modal, .workspaceOverview, "a repeat doesn't close it (\(mode))")
      XCTAssertEqual(press("a", [.command, .shift], searchField).down, .consume)
      XCTAssertEqual(pipeline.handleKeyDown(down("a", [.command, .shift], repeat: true), snapshot: appChrome), .consume)
      XCTAssertNil(env.modals.modal, "a repeat doesn't open it again (\(mode))")

      // Another sheet's field keeps the keys: only the Workspaces sheet answers them.
      env.modals.present(.archivedWorkspaces)
      XCTAssertEqual(press("a", [.command, .shift], searchField).down, .passThrough, "\(mode)")
      XCTAssertEqual(env.modals.modal, .archivedWorkspaces)
      // ⌘A in the sheet's field is the field's (select all).
      env.modals.present(.workspaceOverview)
      XCTAssertEqual(press("a", .command, searchField).down, .passThrough, "\(mode)")
      XCTAssertEqual(env.modals.modal, .workspaceOverview)
    }
  }

  /// The command on a single key (someone's remap): in the sheet's search that key types its letter.
  func testASingleKeyGivenToTheWorkspacesSheetTypesInItsSearch() {
    let searchField = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: false, isEmpty: true))
    env.shortcuts.update(Shortcut("y"), replacing: Shortcut("a", [.command, .shift]), for: .showAllWorkspaces)
    XCTAssertEqual(env.shortcuts.shortcuts(for: .showAllWorkspaces), [Shortcut("y")])
    XCTAssertEqual(press("y", [], appChrome).down, .consume)
    XCTAssertEqual(env.modals.modal, .workspaceOverview, "the single key opens it from the window")
    XCTAssertEqual(press("y", [], searchField).down, .passThrough, "and is typed in its search")
    XCTAssertEqual(env.modals.modal, .workspaceOverview)
  }

  /// Classic's ⌥⌘A runs Ask Dew from its own field (closing the panel), though a native field's keys otherwise go on to the
  /// menus, which have no Ask Dew. Its single key A is typed there, in both styles; another native field keeps ⌥⌘A.
  func testAskDewsCommandKeyRunsFromItsOwnFieldAndItsSingleKeyIsTyped() {
    let chatField = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: false, isEmpty: false), isAskDewField: true)
    let otherField = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: false, isEmpty: false))
    let asked = { self.context.log.filter { $0 == "ai(toggleAssistant)" }.count }
    env.setMappingMode(.classic)
    XCTAssertEqual(press("a", [.command, .option], chatField).down, .consume)
    XCTAssertEqual(asked(), 1, "⌥⌘A from Ask Dew's field")
    XCTAssertEqual(pipeline.handleKeyDown(down("a", [.command, .option], repeat: true), snapshot: chatField), .consume)
    XCTAssertEqual(asked(), 1, "held, it acts once")
    // Its repeats after the panel closed (the field gone, the window has the keyboard) don't open it again.
    _ = pipeline.handleKeyDown(down("a", [.command, .option], repeat: true), snapshot: appChrome)
    _ = pipeline.handleKeyDown(down("a", [], repeat: true), snapshot: appChrome)
    XCTAssertEqual(asked(), 1, "held past the close, it stays closed")
    // …also when a page hands its repeats back (second pass).
    let page = KeyboardFocusSnapshot(window: .main, responder: .webContent(.primary))
    _ = pipeline.handleUnconsumedKeyDown(down("a", [.command, .option], repeat: true), snapshot: page)
    XCTAssertEqual(asked(), 1, "a page's handed-back repeat doesn't reopen it")
    XCTAssertEqual(press("a", [.command, .option], otherField).down, .passThrough, "another field keeps it")
    for mode in [ShortcutMappingMode.modern, .classic] {
      env.setMappingMode(mode)
      XCTAssertEqual(press("a", [], chatField).down, .passThrough, "A is typed in the field (\(mode))")
    }
    XCTAssertEqual(asked(), 1)
  }

  /// Explain is a command of its own: ⌥⌘X explains (in both styles, held once), and Ask Dew's ⌥⌘A only runs Ask Dew,
  /// which opens and closes the panel whatever the page has selected.
  func testExplainHasItsOwnKeyAndAskDewsKeyNeverExplains() {
    let page = appChrome
    let runs = { (action: String) in self.context.log.filter { $0 == "ai(\(action))" }.count }
    for mode in [ShortcutMappingMode.modern, .classic] {
      env.setMappingMode(mode)
      let before = (explained: runs("explainSelection"), asked: runs("toggleAssistant"))
      _ = press("x", [.command, .option], page)
      _ = pipeline.handleKeyDown(down("x", [.command, .option], repeat: true), snapshot: page)
      XCTAssertEqual(runs("explainSelection"), before.explained + 1, "⌥⌘X explains, once while held (\(mode))")
      XCTAssertEqual(runs("toggleAssistant"), before.asked, "and isn't Ask Dew (\(mode))")
    }
    let explained = runs("explainSelection")
    _ = press("a", [.command, .option], page)
    XCTAssertEqual(runs("toggleAssistant"), 1, "Classic's ⌥⌘A is Ask Dew")
    XCTAssertEqual(runs("explainSelection"), explained, "never Explain")
  }

  func testCommandAStillSelectsAllPagesInSelectModeAndShiftCommandAIsNotIt() {
    context.selectedTabIDs = [context.primaryTabID!]
    XCTAssertEqual(press("a", .command, appChrome).down, .consume)
    XCTAssertEqual(env.lastExecutedCommandID, .selectAllPages)
    XCTAssertEqual(press("a", [.command, .shift], appChrome).down, .consume)
    XCTAssertEqual(env.lastExecutedCommandID, .showAllWorkspaces, "⇧⌘A is the Workspaces sheet's, in select mode too")
  }

  // MARK: Extension popups, pop-outs and popup modals (report: shortcuts fired while typing in an extension popup)

  private func popup(editable: Bool) -> KeyboardFocusSnapshot {
    KeyboardFocusSnapshot(window: .main, responder: .extensionPopup, editableFocused: editable)
  }

  func testTypingInAnExtensionPopupFieldIsTyping() {
    let result = press("d", [], popup(editable: true))
    XCTAssertEqual(result.down, .passThrough, "a focused field in the popup gets the key")
    XCTAssertEqual(result.up, .passThrough)
    XCTAssertEqual(closedTabs(), 0)
    XCTAssertNil(env.strictMappingState(popup(editable: true)))
    // Nothing in the page consumed it either: the post-dispatch pass must not run the single key.
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(down("d"), snapshot: popup(editable: true)))
    XCTAssertEqual(closedTabs(), 0)
    // Chrome's reserved keys run before the popup's page, as before a page being typed in; the others go to it first.
    XCTAssertEqual(press("l", .command, popup(editable: true)).down, .passThrough, "⌘L: the popup's page first")
    XCTAssertEqual(press("t", .command, popup(editable: true)).down, .consume, "⌘T: reserved, before the popup's page")
    XCTAssertEqual(env.lastExecutedCommandID, .newPage)
  }

  /// Over a New Page its own search is up under the popup: the popup's page has Esc, and the search stays. Any other bar
  /// or sheet over the page takes it.
  func testEscInAnExtensionPopupOverANewPageIsThePopups() {
    func escape() -> KeyDispatch {
      pipeline.handleKeyDown(event(.keyDown, keyCode: KeyCode.escape, characters: "\u{1b}"), snapshot: popup(editable: false))
    }
    env.run(.newPage)
    XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal))
    XCTAssertEqual(escape(), .passThrough)
    XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal), "the search stays")
    // A card over the page (a site's sign-in) has its Esc too, with the keyboard in it.
    context.isShowingUIModal = true
    let cardField = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: false, isEmpty: true))
    XCTAssertEqual(pipeline.handleKeyDown(event(.keyDown, keyCode: KeyCode.escape, characters: "\u{1b}"), snapshot: cardField), .passThrough)
    XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal), "the search stays under the card")
    context.isShowingUIModal = false
    env.modals.dismiss()
    env.modals.present(.help)
    XCTAssertEqual(escape(), .consume, "Help's, not the popup's")
  }

  func testExtensionPopupWithoutAFocusedFieldKeepsAppShortcuts() {
    XCTAssertEqual(env.strictMappingState(popup(editable: false)), .app, "old rule: Dew shortcuts work over a popup")
    XCTAssertEqual(press("d", [], popup(editable: false)).down, .consume)
    XCTAssertEqual(closedTabs(), 1)
  }

  func testOverrideKeyStillRunsShortcutsWhileTypingInAPopup() {
    flags(.function)
    XCTAssertEqual(pipeline.handleKeyDown(down("d", .function), snapshot: popup(editable: true)), .consume)
    XCTAssertEqual(closedTabs(), 1)
    flags([])
  }

  // MARK: Extensions' "Activate the extension" shortcuts (step 15)

  private final class FakeExtensions: ExtensionCommandHandling {
    var shortcuts: [ExtensionActionShortcut] = []
    var toggled: [String] = []
    var activeExtensionSummaries: [ExtensionSummary] { [] }
    var actionShortcuts: [ExtensionActionShortcut] { shortcuts }
    func toggleExtensionPopup(_ extensionID: String) { toggled.append(extensionID) }
    func importUnpackedExtension() {}
    func modalDidChange(from oldValue: Modal?, to newValue: Modal?) {}
    var defaultPasswordManagerExtensionID: String? { nil }
  }

  /// An extension's key clashes with Dew's when Dew takes it before the page (`commandTakingKeyOverPage`): exactly the keys
  /// a press over a page runs a Dew command for, under each "When shortcuts clash", in and out of Focus mode, in both
  /// styles, with fn or ⌃ as the override key, layer-behind keys (⌘S) among them; and Dew takes it `always` exactly when
  /// a press while typing in a page runs it too. Under "Always the website", and in Focus mode by default (the sidebar
  /// and top bar hidden), ⌥⇧D is the page's, and Chrome's reserved keys still run before the page. With ⌃ as the override
  /// key, a key with ⌃ is the rest of the key held with it: ⌃⌥⇧D is Dew's ⌥⇧D, even while typing, and Dew's own ⌃U
  /// (Free page) never runs.
  func testTheKeysAClashCountsAreTheOnesDewRunsBeforeThePage() {
    let keys: [(Character, NSEvent.ModifierFlags)] = [("d", [.option, .shift]), ("s", .command), ("s", [.command, .shift]),
                                                      ("t", .command), ("k", [.option, .shift]), ("9", [.command, .shift]),
                                                      ("d", [.control, .option, .shift]), ("u", .control), ("n", .command)]
    var taken: [String: Set<String>] = [:]
    var always: [String: Set<String>] = [:]
    for overrideKey in OverrideModifier.allCases {
      env.settings.settings.overrideModifier = overrideKey
      for style in [ShortcutMappingMode.modern, .classic] {
        env.setMappingMode(style)
        for preference in ShortcutModePreference.allCases {
          env.settings.settings.shortcutPreference = preference
          for focus in [false, true] {
            // As the app enters it: the sidebar and top bar hidden (peeking at them gives Dew the keys for the moment).
            context.setFocusMode(focus, curve: .fastSnap)
            if focus { context.chrome.topBarShowing = false }
            let setting = "\(overrideKey) \(style) \(preference) focus \(focus)"
            for (character, flags) in keys {
              let key = Shortcut(ShortcutKey(character), ShortcutModifiers(rawValue: flags.rawValue))
              let what = "\(key.glyphDescription), \(setting)"
              // Each press as the app has it in that mode (a command a key ran can show the sidebar), the override key
              // held first when the key has it.
              func pressed(_ snapshot: KeyboardFocusSnapshot) -> Bool {
                if focus { context.chrome.leftPanelShowing = false; context.chrome.topBarShowing = false }
                let held = ShortcutModifiers(rawValue: flags.rawValue).contains(env.overrideFlag)
                if held { time += 1; self.flags(flags) }
                let down = press(character, flags, snapshot).down
                if held { time += 1; self.flags([]) }
                env.modals.dismiss()  // ⌘T's Lazy Search, which would hold the next key
                return down == .consume
              }
              let dew = env.commandTakingKeyOverPage(key)
              let ran = env.lastExecutedCommandID
              XCTAssertEqual(pressed(page), dew != nil, what)
              if let dew { XCTAssertEqual(env.lastExecutedCommandID, dew.id, what) } else { XCTAssertEqual(env.lastExecutedCommandID, ran, what) }
              XCTAssertEqual(pressed(typingInPage), dew?.always == true, "typing, \(what)")
              if dew != nil { taken[setting, default: []].insert(key.glyphDescription) }
              if dew?.always == true { always[setting, default: []].insert(key.glyphDescription) }
            }
          }
        }
      }
    }
    XCTAssertEqual(taken["function modern preferWebsiteInFocusMode focus false"]?.contains("⌥⇧D"), true, "Dew's own ⌥⇧D, by default")
    XCTAssertFalse(taken["function modern preferWebsiteInFocusMode focus true", default: []].contains("⌥⇧D"), "in Focus mode the page has it first")
    XCTAssertFalse(taken["function modern preferWebsite focus false", default: []].contains("⌥⇧D"), "Always the website")
    XCTAssertEqual(taken["function modern preferDew focus true"]?.contains("⌥⇧D"), true, "Always Dew, in Focus mode too")
    XCTAssertEqual(always["function classic preferWebsite focus false"]?.contains("⌘T"), true, "Chrome's reserved ⌘T, whatever the setting")
    XCTAssertEqual(always["control modern preferWebsite focus true"]?.contains("⌃⌥⇧D"), true, "⌃ held gives Dew the keys")
    XCTAssertEqual(taken["function modern preferDew focus false"]?.contains("⌃U"), true, "Dew's own ⌃U")
    XCTAssertFalse(taken["control modern preferDew focus false", default: []].contains("⌃U"), "not with ⌃ the override key")
  }

  /// Chrome runs an extension's action key from its toolbar, which Dew's pages don't have: Dew runs it where Chrome's
  /// window would have it: the page, its field (Chrome's window keys run before the page), the extension's popup, or the
  /// window itself (an open popup leaves the window focused), toggling the popup once per press. Dew's own fields and
  /// DevTools keep their keys.
  func testAnExtensionsActionShortcutTogglesItsPopupFromAPage() {
    let extensions = FakeExtensions()
    extensions.shortcuts = [ExtensionActionShortcut(extensionID: "ext.pm", shortcut: Shortcut("y", [.command, .shift])),
                            ExtensionActionShortcut(extensionID: "ext.other", shortcut: Shortcut("9", [.option, .shift]))]
    env.extensions = extensions
    for snapshot in [page, typingInPage, popup(editable: false), popup(editable: true), appChrome] {
      extensions.toggled = []
      let result = press("y", [.command, .shift], snapshot)
      XCTAssertEqual(result.down, .consume, "\(snapshot.responder)")
      XCTAssertEqual(result.up, .consume, "its key-up doesn't reach the page either")
      XCTAssertEqual(extensions.toggled, ["ext.pm"], "\(snapshot.responder)")
    }
    extensions.toggled = []
    XCTAssertEqual(pipeline.handleKeyDown(down("y", [.command, .shift]), snapshot: page), .consume)
    XCTAssertEqual(pipeline.handleKeyDown(down("y", [.command, .shift], repeat: true), snapshot: page), .consume)
    XCTAssertEqual(extensions.toggled, ["ext.pm"], "held, it toggles once")
    _ = pipeline.handleKeyUp(up("y", [.command, .shift]), snapshot: page)
    XCTAssertEqual(press("9", [.option, .shift], page).down, .consume)
    XCTAssertEqual(extensions.toggled, ["ext.pm", "ext.other"], "another extension's key opens its own")
    extensions.toggled = []
    _ = press("y", [.command, .option], page)
    XCTAssertEqual(extensions.toggled, [], "⌥⌘Y isn't the extension's ⇧⌘Y")
    let field = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: false, isEmpty: false))
    let devTools = KeyboardFocusSnapshot(window: .main, responder: .devTools)
    for snapshot in [field, devTools] { _ = press("y", [.command, .shift], snapshot) }
    XCTAssertEqual(extensions.toggled, [], "Dew's own fields and DevTools keep the key")
    extensions.shortcuts = []
    XCTAssertEqual(press("y", [.command, .shift], page).down, .passThrough, "a key cleared at dew://extensions/shortcuts is the page's again")
  }

  /// Where Dew's own shortcuts are off, so is an extension's action key (its button can't be clicked there): a modal, a
  /// page's prompt, a Peek or sign-in pop-up over the page, a mini-window asking something. The centered pop-up (a
  /// mini-window's, a modal itself) is the exception: its own key closes it; another extension's doesn't open over it.
  func testAnExtensionsActionShortcutIsOffWhereDewsShortcutsAreOff() {
    let extensions = FakeExtensions()
    extensions.shortcuts = [ExtensionActionShortcut(extensionID: "ext.pm", shortcut: Shortcut("y", [.command, .shift])),
                            ExtensionActionShortcut(extensionID: "ext.other", shortcut: Shortcut("9", [.option, .shift]))]
    env.extensions = extensions
    func blocked(_ what: String, _ snapshots: [KeyboardFocusSnapshot]) {
      for snapshot in snapshots {
        XCTAssertEqual(press("y", [.command, .shift], snapshot).down, .passThrough, "\(what), \(snapshot.responder)")
      }
      XCTAssertEqual(extensions.toggled, [], what)
    }
    for modal: Modal in [.help, .accountPreferences(nil), .archivedWorkspaces] {
      env.modals.present(modal)
      blocked("\(modal)", [page, typingInPage, appChrome])
      env.modals.dismiss()
    }
    context.isShowingUIModal = true
    blocked("a page's prompt", [page, appChrome])
    context.isShowingUIModal = false
    context.popupModalTabID = UUID()
    blocked("a pop-up over the page", [page, appChrome])
    context.popupModalTabID = nil
    let mini = context.tabs[1].id
    context.promptingMiniWindowTabID = mini
    blocked("a mini-window asking something", [KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .webContent(.primary))])
    context.promptingMiniWindowTabID = nil
    // The centered pop-up: its key closes it; another's stays the page's.
    env.modals.present(.extensionPopup(extensionID: "ext.pm"))
    XCTAssertEqual(press("y", [.command, .shift], popup(editable: false)).down, .consume)
    XCTAssertEqual(press("9", [.option, .shift], popup(editable: false)).down, .passThrough)
    XCTAssertEqual(extensions.toggled, ["ext.pm"], "only the centered pop-up's own key")
    env.modals.dismiss()
    // Centered in a mini-window: there only its own key; the main window's keys all work as before.
    context.miniWindowTabID = mini
    env.modals.present(.extensionPopup(extensionID: "ext.pm"))
    context.miniWindowTabID = nil
    XCTAssertEqual(env.modals.showingInMiniWindowTabID, mini)
    let miniPopup = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .extensionPopup)
    XCTAssertEqual(press("9", [.option, .shift], miniPopup).down, .passThrough, "another's key over the mini-window's pop-up")
    XCTAssertEqual(press("9", [.option, .shift], page).down, .consume, "another's key in the main window")
    XCTAssertEqual(extensions.toggled, ["ext.pm", "ext.other"])
    env.modals.dismiss()
    extensions.toggled = []
    XCTAssertEqual(press("y", [.command, .shift], page).down, .consume, "with nothing up, the key works again")
    XCTAssertEqual(extensions.toggled, ["ext.pm"])
  }

  /// A key that is both one of Dew's shortcuts and an extension's action key runs Dew's, as every extension key does
  /// (Dew's shortcuts run before the key reaches Chromium).
  func testDewsShortcutWinsOverAnExtensionsActionShortcutOnTheSameKey() {
    let extensions = FakeExtensions()
    env.extensions = extensions
    extensions.shortcuts = [ExtensionActionShortcut(extensionID: "ext.pm", shortcut: Shortcut("a", [.command, .shift]))]
    XCTAssertEqual(press("a", [.command, .shift], page).down, .consume)
    XCTAssertEqual(env.lastExecutedCommandID, .showAllWorkspaces, "Dew's ⇧⌘A")
    XCTAssertEqual(extensions.toggled, [])
  }

  func testTypingInAPopOutPageIsTyping() {
    let tab = context.tabs[1].id
    let typing = KeyboardFocusSnapshot(window: .miniWindow(tabID: tab), responder: .webContent(.primary), editableFocused: true)
    XCTAssertNil(env.strictMappingState(typing))
    XCTAssertEqual(press("d", [], typing).down, .passThrough)
    let idle = KeyboardFocusSnapshot(window: .miniWindow(tabID: tab), responder: .webContent(.primary), editableFocused: false)
    XCTAssertEqual(env.strictMappingState(idle), .popout)
  }

  /// The PiP key in a mini-window (a favorite popped out) is for its page, never the main pane's behind it.
  func testPictureInPictureKeyInAMiniWindowIsForItsPage() {
    let mini = context.tabs[1].id
    context.primaryTabID = context.tabs[0].id
    context.miniWindowTabID = mini
    let idle = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .webContent(.primary), editableFocused: false)
    XCTAssertEqual(press("o", [], idle).down, .consume)
    XCTAssertEqual(context.log.filter { $0.hasPrefix("togglePictureInPicture") }, ["togglePictureInPicture(\(mini))"])
    context.miniWindowTabID = nil
    XCTAssertEqual(press("o", [], page).down, .consume)
    XCTAssertEqual(context.log.filter { $0.hasPrefix("togglePictureInPicture") }.last, "togglePictureInPicture(\(context.tabs[0].id))",
                   "in the browser window: the main pane's page")
  }

  /// ⇧⌥O twice puts a side page back: in a mini-window it returns that window's page (side or main, as ⌥O does), with or
  /// without a side page in the main window; in the browser window it still pops out the side page.
  func testSidePagePopOutKeyInAMiniWindowBringsItsPageBack() {
    let side = context.tabs[1].id, main = context.tabs[2].id
    context.primaryTabID = context.tabs[0].id
    context.secondaryTabID = side
    XCTAssertEqual(press("o", [.option, .shift], page).down, .consume)
    for (mini, sideInMain) in [(side, side), (main, nil)] {
      context.secondaryTabID = sideInMain
      if let i = context.tabs.firstIndex(where: { $0.id == mini }) { context.tabs[i].isPoppedOut = true }
      context.miniWindowTabID = mini
      let window = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .webContent(.primary))
      XCTAssertEqual(press("o", [.option, .shift], window).down, .consume)
    }
    XCTAssertEqual(context.log.filter { $0.hasPrefix("setPoppedOut") },
                   ["setPoppedOut(\(side),true)", "setPoppedOut(\(side),false)", "setPoppedOut(\(main),false)"])
  }

  /// "Open page in new window" is on only for a workspace's page: off for a favorite (in no workspace), an agent thread's
  /// chat and a tour's practice page, where it would do nothing.
  func testOpenPageInNewWindowRowIsOffWhereItDoesNothing() {
    let main = context.tabs[0].id
    context.primaryTabID = main
    let cases: [(String, UUID?, URL?, Bool)] = [
      ("a workspace's page", UUID(), URL(string: "https://example.com"), false),
      ("a favorite", nil, URL(string: "https://example.com"), true),
      ("an agent thread", UUID(), DewPage.agentThreadURL(UUID()), true),
      ("a practice page", UUID(), PlaygroundPages.url(for: PlaygroundPages.pageOne), true)
    ]
    for (name, workspace, url, off) in cases {
      context.tabs[0].workspaceID = workspace
      context.tabs[0].url = url
      XCTAssertEqual(env.row(.openMainPageInNewWindow)?.disabled, off, name)
    }
  }

  /// An agent thread's chat stays in the hub: ⌥O and ⇧⌥O on it do nothing, their rows are off; a page beside it still
  /// pops out, and one in a mini-window anyway still comes back.
  func testPopOutKeysLeaveAnAgentThreadInTheHub() {
    let thread = context.tabs[0].id, side = context.tabs[1].id
    context.tabs[0].url = DewPage.agentThreadURL(UUID())
    context.primaryTabID = thread
    context.secondaryTabID = side
    XCTAssertEqual(press("o", .option, page).down, .consume, "the key is Dew's, and does nothing")
    XCTAssertEqual(env.row(.toggleMainPagePopOut)?.disabled, true)
    XCTAssertEqual(env.row(.toggleSidePagePopOut)?.disabled, false, "the page beside it pops out")
    XCTAssertEqual(press("o", [.option, .shift], page).down, .consume)
    // The thread beside a page: ⇧⌥O leaves it.
    context.tabs[1].isPoppedOut = false
    context.tabs[1].url = DewPage.agentThreadURL(UUID())
    context.tabs[0].url = URL(string: "https://example.com")
    XCTAssertEqual(env.row(.toggleSidePagePopOut)?.disabled, true)
    XCTAssertEqual(press("o", [.option, .shift], page).down, .consume)
    // A thread in a mini-window anyway (the defensive check): ⌥O there brings it back.
    context.tabs[1].isPoppedOut = true
    context.miniWindowTabID = side
    let mini = KeyboardFocusSnapshot(window: .miniWindow(tabID: side), responder: .window)
    XCTAssertEqual(env.row(.toggleMainPagePopOut)?.disabled, false)
    XCTAssertEqual(press("o", .option, mini).down, .consume)
    XCTAssertEqual(context.log.filter { $0.hasPrefix("setPoppedOut") }, ["setPoppedOut(\(side),true)", "setPoppedOut(\(side),false)"])
  }

  func testOverrideKeyGivesDewTheKeyWhileTyping() {
    flags(.function)
    XCTAssertTrue(env.keyboard.overrideMode)
    XCTAssertEqual(pipeline.handleKeyDown(down("d", .function), snapshot: typingInPage), .consume)
    XCTAssertEqual(closedTabs(), 1)
    flags([])
    XCTAssertFalse(env.keyboard.overrideMode)
  }

  func testControlCanBeTheOverrideModifier() {
    env.settings.settings.overrideModifier = .control
    flags(.control)
    XCTAssertTrue(env.keyboard.overrideMode)
    XCTAssertEqual(pipeline.handleKeyDown(down("d", .control), snapshot: typingInPage), .consume)
  }

  // MARK: Layer-behind (pre vs post dispatch)

  func testLayerBehindShortcutWaitsForThePage() {
    // ⌘L with the page focused: pre-dispatch passes it to the page…
    let cmdL = down("l", .command)
    XCTAssertEqual(pipeline.handleKeyDown(cmdL, snapshot: page), .passThrough)
    XCTAssertNil(env.modals.modal)
    // …the page didn't consume it → the engine's post-dispatch path runs it.
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(cmdL, snapshot: page))
    XCTAssertEqual(env.lastExecutedCommandID, .editActivePageLink)
    XCTAssertEqual(env.modals.modal?.isLazySearch, true)
    XCTAssertEqual(pipeline.handleKeyUp(up("l", .command), snapshot: page), .consume)
  }

  /// Modern's ⌘T runs before the page, also while it's typed in, as in Classic (Chrome's reserved new tab; typing an
  /// address right after it must not wait for the page).
  func testModernNewPageRunsBeforeThePageAlsoWhileTyping() {
    let workspace = context.currentWorkspaceID
    for snapshot in [page, typingInPage] {
      // Back on a page (⌘T on the New Page it made would only show it again).
      context.primaryTabID = context.tabs.first { $0.workspaceID == workspace && !$0.isFreshNewPage }?.id
      let before = context.log.filter { $0 == "newPage(side:false)" || $0.hasPrefix("goToTab(") }.count
      XCTAssertEqual(press("t", .command, snapshot).down, .consume, "typing: \(snapshot.editableFocused)")
      XCTAssertEqual(context.log.filter { $0 == "newPage(side:false)" || $0.hasPrefix("goToTab(") }.count, before + 1)
      XCTAssertEqual(env.modals.modal?.isLazySearch, true)
      env.modals.dismiss()
    }
  }

  /// ⌥⌘N inside Dew is Search from anywhere in both styles, an ordinary command: the window's own Lazy Search, closed by
  /// a second press; ⌘N is New Window.
  func testOptionCommandNIsLazySearchAndCommandNANewWindowInBothStyles() {
    // Before the page or after it passes on the key (the style's own order): run either way.
    func run(_ character: Character, _ flags: NSEvent.ModifierFlags, _ snapshot: KeyboardFocusSnapshot, _ what: String) {
      let key = down(character, flags)
      let dispatch = pipeline.handleKeyDown(key, snapshot: snapshot)
      if dispatch == .passThrough { XCTAssertTrue(pipeline.handleUnconsumedKeyDown(key, snapshot: snapshot), what) }
      else { XCTAssertEqual(dispatch, .consume, what) }
      _ = pipeline.handleKeyUp(up(character, flags), snapshot: snapshot)
    }
    for mode in [ShortcutMappingMode.modern, .classic] {
      env.setMappingMode(mode)
      for snapshot in [appChrome, page] {
        let what = "\(mode), page: \(snapshot == page)"
        run("n", [.option, .command], snapshot, what)
        XCTAssertEqual(env.lastExecutedCommandID, .searchFromAnyApp, what)
        XCTAssertEqual(env.modals.modal?.isLazySearch, true, "the window's Lazy Search (\(what))")
        XCTAssertEqual(env.modals.modal?.isQuickSearch, false, "not the bar over other apps (\(what))")
        // Pressed again with Lazy Search's own field taking the keys (where the keys go on to the menus): it closes.
        run("n", [.option, .command], KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: true, isEmpty: true)), what)
        XCTAssertNil(env.modals.modal, "a second press in its field closes it (\(what))")
        run("n", [.option, .command], snapshot, what)
        XCTAssertEqual(env.modals.modal?.isLazySearch, true, what)
        run("n", [.option, .command], snapshot, what)
        XCTAssertNil(env.modals.modal, "a second press closes it (\(what))")
        let windows = context.log.filter { $0.hasPrefix("openNewWindow") }.count
        run("n", .command, snapshot, what)
        XCTAssertEqual(env.lastExecutedCommandID, .newWindow, what)
        XCTAssertEqual(context.log.filter { $0.hasPrefix("openNewWindow") }.count, windows + 1, what)
      }
    }
    XCTAssertFalse(context.log.contains("showQuickSearch"))
    // In a mini-window (its page popped out), which has no Lazy Search of its own: the floating bar over it.
    let mini = context.tabs[1].id
    context.tabs[1].isPoppedOut = true
    context.miniWindowTabID = mini
    for mode in [ShortcutMappingMode.modern, .classic] {
      env.setMappingMode(mode)
      let shown = context.log.filter { $0 == "showQuickSearch" }.count
      run("n", [.option, .command], KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .webContent(.primary)), "\(mode), mini-window")
      XCTAssertEqual(context.log.filter { $0 == "showQuickSearch" }.count, shown + 1, "the floating bar (\(mode))")
      XCTAssertNotEqual(env.modals.modal?.isLazySearch, true, "not the browser window's Lazy Search (\(mode))")
    }
  }

  /// What a key handed to the page becomes if the page passes on it, without running it: the keyboard monitor holds the
  /// keys typed after ⌘L until then (they're meant for the command bar).
  func testSecondPassCommandNamesTheCommandWithoutRunningIt() {
    let cmdL = down("l", .command)
    XCTAssertEqual(pipeline.handleKeyDown(cmdL, snapshot: page), .passThrough)
    XCTAssertEqual(pipeline.secondPassCommand(cmdL, snapshot: page), .editActivePageLink)
    XCTAssertNil(env.modals.modal)
    XCTAssertNil(pipeline.secondPassCommand(down("h"), snapshot: page), "single keys never run post-dispatch")
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(cmdL, snapshot: page))
    XCTAssertTrue(CommandID.opensCommandBar.contains(env.lastExecutedCommandID ?? "none"))
    XCTAssertEqual(env.modals.modal?.isLazySearch, true)
  }

  func testCommandsListedAsOpeningTheCommandBarOpenIt() {
    for id in CommandID.opensCommandBar.sorted(by: { $0.rawValue < $1.rawValue }) {
      env.modals.dismiss()
      context.secondaryTabID = context.tabs[1].id  // "Search in current side page" needs one (a new workspace has none)
      env.run(id)
      XCTAssertEqual(env.modals.modal?.isLazySearch, true, "\(id)")
    }
  }

  /// ⇧W makes an incognito workspace (its New Page, Lazy Search); ⌃W too, and Modern's ⇧⌘N, before the page as Classic's
  /// ⇧⌘N private window (Chrome's reserved new incognito window).
  func testShiftWControlWAndShiftCommandNMakeAnIncognitoWorkspace() {
    // A random name and emoji (the preview context's is fixed).
    let incognito: (String) -> Bool = { $0.hasPrefix("createWorkspace(") && $0.hasSuffix(",private:true)") }
    XCTAssertEqual(press("w", .shift, page).down, .consume)
    XCTAssertEqual(context.log.filter(incognito).count, 1)
    XCTAssertNotNil(env.modals.modal, "Lazy Search over the new page")
    env.modals.dismiss()
    XCTAssertEqual(press("w", .control, page).down, .consume)
    XCTAssertEqual(context.log.filter(incognito).count, 2)
    env.modals.dismiss()
    XCTAssertEqual(pipeline.handleKeyDown(down("n", [.shift, .command]), snapshot: page), .consume, "Modern: before the page")
    XCTAssertEqual(context.log.filter(incognito).count, 3)
    env.modals.dismiss()
    env.setMappingMode(.classic)
    XCTAssertEqual(pipeline.handleKeyDown(down("n", [.shift, .command]), snapshot: page), .consume, "Classic: ⇧⌘N opens a private window before the page")
    XCTAssertEqual(context.log.last, "openNewPrivateWindow")
    XCTAssertEqual(pipeline.handleKeyDown(down("n", [.control, .shift, .command]), snapshot: page), .passThrough, "Classic: ⌃⇧⌘N waits for the page under Always the website")
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(down("n", [.control, .shift, .command]), snapshot: page))
    XCTAssertEqual(context.log.filter(incognito).count, 4)
    env.modals.dismiss()
  }

  func testLayerBehindFiresImmediatelyWhenNativeChromeHasFocus() {
    context.focusedArea = .app
    XCTAssertEqual(pipeline.handleKeyDown(down("r", .command), snapshot: appChrome), .consume)
    XCTAssertTrue(context.log.contains { $0.hasPrefix("reload(") })
  }

  func testSameTimestampRedispatchRunsSecondPass() {
    let cmdR = down("r", .command)
    XCTAssertEqual(pipeline.handleKeyDown(cmdR, snapshot: page), .passThrough)
    XCTAssertEqual(pipeline.handleKeyDown(cmdR, snapshot: page), .consume, "old WebKit re-dispatch path")
    XCTAssertTrue(context.log.contains { $0.hasPrefix("reload(") })
  }

  func testCommandShortcutsRunAfterThePageIgnoresThemWhileTyping() {
    let cmdK = down("k", .command)
    XCTAssertEqual(pipeline.handleKeyDown(cmdK, snapshot: typingInPage), .passThrough, "mapping is nil while typing")
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(cmdK, snapshot: typingInPage))
    XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest(filter: .command)))
  }

  /// A site opening its own palette on ⌘K without canceling the key (app.useautumn.com: react-hotkeys-hook's default)
  /// passes it on. Under "Always the website" Dew runs nothing after it, in both styles, on the page and in its field:
  /// Command line is ⇧⌘K there, run after the page as ⌘K was. Under the other choices ⌘K stays Command line's.
  func testAlwaysTheWebsiteLeavesCommandKToTheSite() {
    let commandK: NSEvent.ModifierFlags = .command
    for mode in [ShortcutMappingMode.modern, .classic] {
      env.setMappingMode(mode)
      env.setShortcutPreference(.preferWebsite)
      for snapshot in [page, typingInPage] {
        let name = "\(mode), typing: \(snapshot.editableFocused)"
        context.primaryTabID = context.tabs[0].id
        let k = down("k", commandK)
        XCTAssertEqual(pipeline.handleKeyDown(k, snapshot: snapshot), .passThrough, "\(name): the page first")
        XCTAssertFalse(pipeline.handleUnconsumedKeyDown(k, snapshot: snapshot), "\(name): passed on, still the site's")
        _ = pipeline.handleKeyUp(up("k", commandK), snapshot: snapshot)
        XCTAssertNil(env.modals.modal, "\(name): no Command line over the site's palette")
        let shiftK = down("k", commandShift)
        XCTAssertEqual(pipeline.handleKeyDown(shiftK, snapshot: snapshot), .passThrough, "\(name): the page first")
        XCTAssertTrue(pipeline.handleUnconsumedKeyDown(shiftK, snapshot: snapshot), "\(name): ⇧⌘K is Command line")
        _ = pipeline.handleKeyUp(up("k", commandShift), snapshot: snapshot)
        XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest(filter: .command)), name)
        env.modals.dismiss()
      }
      // Off "Always the website", ⌘K the page passed on is Command line again.
      env.setShortcutPreference(.preferWebsiteInFocusMode)
      context.primaryTabID = context.tabs[0].id
      XCTAssertTrue(pipeline.handleUnconsumedKeyDown(down("k", commandK), snapshot: typingInPage), "\(mode)")
      XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest(filter: .command)), "\(mode)")
      env.modals.dismiss()
    }
  }

  func testSecondPassIgnoresSingleKeysAndCommandZWhenWebsitePreferred() {
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(down("d"), snapshot: typingInPage), "single keys never run post-dispatch")
    context.chrome.focusMode = true // default preference → website preferred in focus mode
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(down("z", .command), snapshot: page))
    XCTAssertFalse(context.log.contains("undo"))
    context.chrome.focusMode = false
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(down("z", .command), snapshot: page))
    XCTAssertTrue(context.log.contains("undo"))
  }

  func testTypedCharactersInAFieldNeverRunLayerBehindShortcuts() {
    // Typing ">" into a page's field made the page a subpage. Chromium reports a typed character's key-down as
    // unhandled (WebKit counted it as handled), so it reaches the second pass.
    let greaterThan = { self.event(.keyDown, keyCode: 47, characters: ">", flags: .shift) }
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(greaterThan(), snapshot: typingInPage))
    XCTAssertFalse(context.log.contains { $0.hasPrefix("makeSubtab") })
    XCTAssertNil(env.modals.modal)
    // Not typing: the page ignoring ⇧> still hands it to Dew (old layer-behind behavior).
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(greaterThan(), snapshot: page))
  }

  /// A page marked as done, then ⌘Z: nothing came back. Classic's default is "Always the website", and after
  /// the close the next page has the keyboard: ⌘Z goes to it first (layer-behind), it passes on it, and the second pass
  /// skipped ⌘Z under that preference, so the Edit menu's Undo took the key and sent `undo:` to the page. The toast's
  /// Undo names ⌘Z there.
  func testCommandZAPagePassesOnIsDewUndoInClassic() {
    env.setMappingMode(.classic)
    XCTAssertEqual(env.settings.settings.shortcutPreference, .preferWebsite, "Classic's default")
    XCTAssertEqual(pipeline.handleKeyDown(down("z", .command), snapshot: page), .passThrough, "the page has ⌘Z first")
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(down("z", .command), snapshot: page), "the page passed on it: Dew's undo")
    XCTAssertTrue(context.log.contains("undo"))
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(down("z", .command), snapshot: typingInPage), "a field's ⌘Z stays its own")
    // Focus mode keeps the page's: the sidebar is hidden, so a ⌘Z a web app passes on mustn't undo a step out of sight.
    context.chrome.focusMode = true
    let undos = context.log.filter { $0 == "undo" }.count
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(down("z", .command), snapshot: page), "Focus mode, website preferred")
    XCTAssertEqual(context.log.filter { $0 == "undo" }.count, undos)
  }

  func testCommandZWhileTypingIsTheFieldsUndo() {
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(down("z", .command), snapshot: typingInPage), "⌘Z in a field undoes typing (Edit menu)")
    XCTAssertFalse(context.log.contains("undo"))
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(down("z", .command), snapshot: page), "outside a field: Dew undo, as before")
  }

  func testTypingKeepsCommandShortcutsButNotShiftOnes() {
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(event(.keyDown, keyCode: 43, characters: "<", flags: .shift), snapshot: typingInPage))
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(down("r", .command), snapshot: typingInPage), "⌘R the page ignored still reloads")
  }

  // MARK: Blocked shortcuts

  func testBlockedDoublePressShowsShortcutsDisabledOncePerDay() {
    context.chrome.focusMode = true
    context.chrome.leftPanelShowing = false
    context.chrome.topBarShowing = false
    XCTAssertEqual(press("d", [], page).down, .passThrough)
    XCTAssertTrue(context.toasts.isEmpty)
    XCTAssertEqual(press("d", [], page).down, .passThrough)
    XCTAssertEqual(context.toasts.map(\.title), ["Shortcuts disabled"])
    XCTAssertEqual(context.toasts.first?.subtitle, "Currently, website shortcuts are preferred.")
    XCTAssertEqual(context.toasts.first?.shortcutText, "Hold")
    XCTAssertTrue(context.toasts.first?.decaying == true)
    _ = press("d", [], page)
    _ = press("d", [], page)
    XCTAssertEqual(context.toasts.count, 1, "rate limited to once per day")
    XCTAssertEqual(closedTabs(), 0)
  }

  func testSlowDoublePressDoesNotToast() {
    context.chrome.focusMode = true
    context.chrome.leftPanelShowing = false
    context.chrome.topBarShowing = false
    _ = press("d", [], page)
    time += 1
    _ = press("d", [], page)
    XCTAssertTrue(context.toasts.isEmpty)
  }

  func testGlobalCommandsRunEvenWhenBlocked() {
    context.chrome.focusMode = true
    context.chrome.leftPanelShowing = false
    context.chrome.topBarShowing = false
    XCTAssertEqual(pipeline.handleKeyDown(arrowDown(KeyCode.leftArrow, .command), snapshot: page), .consume)
    XCTAssertTrue(context.chrome.leftPanelShowing)
    // F (focus mode) is global by default ("enter and leave with the same shortcut").
    XCTAssertEqual(pipeline.handleKeyDown(down("f"), snapshot: page), .consume)
    XCTAssertFalse(context.chrome.focusMode)
  }

  // MARK: Esc

  func testEscapeClicksOutOfModals() {
    env.run(.lazySearch)
    XCTAssertEqual(pipeline.handleKeyDown(event(.keyDown, keyCode: KeyCode.escape, characters: "\u{1B}"), snapshot: page), .consume)
    XCTAssertNil(env.modals.modal)
  }

  func testEscapeRunsCancelOfSensitiveOperation() {
    env.run(.clearHistory)
    XCTAssertNotNil(env.modals.modal)
    XCTAssertEqual(pipeline.handleKeyDown(event(.keyDown, keyCode: KeyCode.escape, characters: "\u{1B}"), snapshot: page), .consume)
    XCTAssertNil(env.modals.modal)
    XCTAssertFalse(context.log.contains("clearHistory"))
  }

  func testEscapeGoesToPopupPage() {
    env.modals.present(.popup(tabID: UUID()))
    XCTAssertEqual(pipeline.handleKeyDown(event(.keyDown, keyCode: KeyCode.escape, characters: "\u{1B}"), snapshot: page), .passThrough)
    XCTAssertTrue(env.modals.modal?.isPopup == true)
  }

  func testEscapeLeavesPageTextFieldAfterDelay() async throws {
    let esc = event(.keyDown, keyCode: KeyCode.escape, characters: "\u{1B}")
    XCTAssertEqual(pipeline.handleKeyDown(esc, snapshot: typingInPage), .passThrough, "the page still sees Esc")
    XCTAssertTrue(context.scripts.isEmpty)
    await pipeline.escapeUnfocusSettled()
    XCTAssertEqual(context.scripts.last?.script, PageFocusScripts.leaveField(hold: false))
    XCTAssertEqual(context.scripts.last?.tabID, context.primaryTabID)
  }

  // MARK: Double Esc and empty-chrome clicks (design rule M12)

  private func escape(at timestamp: TimeInterval, repeat isARepeat: Bool = false) -> KeyEvent {
    event(.keyDown, keyCode: KeyCode.escape, characters: "\u{1B}", repeat: isARepeat, timestamp: timestamp)
  }

  /// The scheduled leaves have run (no delay in these tests): the scripts the pages got since `start`.
  private func drained(since start: Int) async -> [String] {
    for _ in 0..<10 { await Task.yield() }
    return context.scripts.dropFirst(start).map(\.script)
  }

  private let plainLeave = PageFocusScripts.leaveField(hold: false)
  private let firmLeave = PageFocusScripts.leaveField(hold: true)

  /// Modern: a second Esc to the same page within the window is the firm leave, in every frame; Dew's while a field has
  /// the focus (the page's own Esc can't put it back), the page's when none has (its dialogs close one per Esc). A held
  /// Esc's repeats, a key between, a pair too far apart and an Esc a modal took are no double Esc.
  func testDoubleEscapeLeavesThePageFieldFirmly() async {
    env.timing.escapeUnfocusDelay = 0
    let cases: [(name: String, presses: [(KeyEvent, KeyboardFocusSnapshot)], second: KeyDispatch, scripts: [String])] = [
      ("two in a field", [(escape(at: 10), typingInPage), (escape(at: 10.4), typingInPage)], .consume, [plainLeave, firmLeave]),
      ("no field reported: the page gets the second", [(escape(at: 10), page), (escape(at: 10.2), page)], .passThrough, [firmLeave]),
      ("too far apart", [(escape(at: 10), typingInPage), (escape(at: 10.6), typingInPage)], .passThrough, [plainLeave, plainLeave]),
      ("a held Esc's repeat", [(escape(at: 10), typingInPage), (escape(at: 10.1, repeat: true), typingInPage)], .passThrough,
       [plainLeave, plainLeave]),
      ("a key between", [(escape(at: 10), typingInPage), (event(.keyDown, keyCode: 0, characters: "a", timestamp: 10.1), typingInPage),
                         (escape(at: 10.2), typingInPage)], .passThrough, [plainLeave, plainLeave]),
    ]
    for c in cases {
      let start = context.scripts.count
      var last: KeyDispatch?
      for (key, snapshot) in c.presses {
        last = pipeline.handleKeyDown(key, snapshot: snapshot)
        _ = await drained(since: start)
      }
      XCTAssertEqual(last, c.second, c.name)
      let scripts = await drained(since: start)
      XCTAssertEqual(scripts, c.scripts, c.name)
      // The next case's first Esc isn't the second of this one's.
      _ = pipeline.handleKeyDown(down("a"), snapshot: typingInPage)
    }
  }

  /// An Esc a Dew surface takes (Lazy Search) isn't the first of a pair: the next Esc in the page's field is a plain leave.
  func testAnEscapeLazySearchTookStartsNoDoubleEscape() async {
    env.timing.escapeUnfocusDelay = 0
    let start = context.scripts.count
    env.run(.lazySearch)
    XCTAssertEqual(pipeline.handleKeyDown(escape(at: 10), snapshot: page), .consume)
    XCTAssertEqual(pipeline.handleKeyDown(escape(at: 10.2), snapshot: typingInPage), .passThrough)
    let scripts = await drained(since: start)
    XCTAssertEqual(scripts, [plainLeave])
  }

  /// Classic, and Modern in Focus mode (the page first): Esc goes to the page alone, two of them too.
  func testNoLeaveUnderClassicOrInFocusMode() async {
    env.timing.escapeUnfocusDelay = 0
    for setUp in [{ self.env.setMappingMode(.classic) }, { self.context.chrome.focusMode = true }] {
      env.setMappingMode(.modern)
      context.chrome.focusMode = false
      setUp()
      let start = context.scripts.count
      XCTAssertEqual(pipeline.handleKeyDown(escape(at: time + 1), snapshot: typingInPage), .passThrough)
      XCTAssertEqual(pipeline.handleKeyDown(escape(at: time + 1.2), snapshot: typingInPage), .passThrough)
      time += 2
      XCTAssertFalse(pipeline.leavePageFieldForChromeClick())
      let scripts = await drained(since: start)
      XCTAssertEqual(scripts, [])
    }
  }

  /// A click on empty chrome under Modern: the firm leave in the page the keyboard is with, at once and in every frame,
  /// even while a Dew field had the keys (the click ends it, and the keyboard goes back to that page).
  func testAChromeClickLeavesThePageFieldUnderModern() {
    let side = context.tabs[1].id
    context.secondaryTabID = side
    context.focusedArea = .secondary
    for responder in [KeyboardFocusSnapshot.Responder.webContent(.secondary), .window] {
      let start = context.scripts.count
      env.focusSnapshotProvider = { KeyboardFocusSnapshot(window: .main, responder: responder, editableFocused: true) }
      XCTAssertTrue(pipeline.leavePageFieldForChromeClick())
      XCTAssertEqual(context.scripts.dropFirst(start).map(\.script), [firmLeave])
      XCTAssertEqual(context.scripts.dropFirst(start).map(\.tabID), [side])
      XCTAssertEqual(context.log.last, "runPageFocusScript(\(side),mainFrameOnly:false)")
    }
    // A click in the held page ends the hold in every frame, once; another page's click ends nothing.
    XCTAssertEqual(pipeline.heldPageTabIDs, [side])
    let start = context.scripts.count
    pipeline.pageWasClicked(context.tabs[0].id)
    XCTAssertEqual(context.scripts.count, start, "a page without a hold")
    pipeline.pageWasClicked(side)
    pipeline.pageWasClicked(side)
    XCTAssertEqual(context.scripts.dropFirst(start).map(\.script), [PageFocusScripts.endHold])
    XCTAssertEqual(context.log.last, "runPageFocusScript(\(side),mainFrameOnly:false)")
    XCTAssertTrue(pipeline.heldPageTabIDs.isEmpty)
    env.run(.lazySearch)
    XCTAssertFalse(pipeline.leavePageFieldForChromeClick(), "not under a modal")
    // A New Page's own search: the click leaves it, what's typed and its mode kept, no page script; Classic keeps it.
    env.modals.dismiss()
    context.focusedArea = .primary
    for mode in [ShortcutMappingMode.modern, .classic] {
      env.setMappingMode(mode)
      env.modals.dismiss()
      env.run(.newPage, keyboardShortcut: true)
      guard case .lazySearch(let request)? = env.modals.modal else { return XCTFail("\(mode): no own search") }
      let model = LazySearchModel(env: env, request: request)
      env.currentLazySearchModel = { model }
      model.searchText = "git"
      model.filter = .history
      let start = context.scripts.count
      XCTAssertEqual(pipeline.emptyChromeClickLeavesField, mode == .modern, "\(mode)")
      XCTAssertEqual(pipeline.leavePageFieldForChromeClick(), mode == .modern, "\(mode)")
      XCTAssertEqual(env.modals.modal == nil, mode == .modern, "\(mode): Modern leaves the New Page's search")
      XCTAssertEqual(model.searchText, "git", "\(mode): what's typed kept")
      XCTAssertEqual(model.filter, .history, "\(mode): its mode kept")
      XCTAssertEqual(context.scripts.count, start, "\(mode): no page to leave a field of")
      env.currentLazySearchModel = { nil }
    }
    env.modals.dismiss()
  }

  func testEscapeClearsMultiSelect() {
    context.selectedTabIDs = [context.tabs[0].id]
    XCTAssertEqual(pipeline.handleKeyDown(event(.keyDown, keyCode: KeyCode.escape, characters: "\u{1B}"), snapshot: page), .consume)
    XCTAssertTrue(context.selectedTabIDs.isEmpty)
  }

  // MARK: No Insert mode

  /// There's no Insert mode: I / ⇧I go to the page, and ⌘⎋ only leaves Focus mode.
  func testIAndCommandEscapeNoLongerToggleInsertMode() {
    for flags: NSEvent.ModifierFlags in [[], .shift] {
      XCTAssertEqual(pipeline.handleKeyDown(down("i", flags), snapshot: page), .passThrough)
      XCTAssertFalse(pipeline.handleUnconsumedKeyDown(down("i", flags), snapshot: page))
    }
    XCTAssertFalse(env.keyboard.overrideMode)
    XCTAssertEqual(pipeline.handleKeyDown(event(.keyDown, keyCode: KeyCode.escape, characters: "\u{1B}", flags: .command), snapshot: page), .passThrough)
    XCTAssertEqual(context.log, [], "nothing ran")
    XCTAssertEqual(pipeline.handleKeyDown(down("d"), snapshot: page), .consume, "single keys still work")
  }

  func testCommandEscapeLeavesFocusMode() {
    context.chrome.focusMode = true
    _ = pipeline.handleKeyDown(event(.keyDown, keyCode: KeyCode.escape, characters: "\u{1B}", flags: .command), snapshot: page)
    XCTAssertFalse(context.chrome.focusMode)
  }

  // MARK: ⌘Q

  func testCommandQTapShowsQuittingAndDoubleTapQuits() async throws {
    XCTAssertEqual(press("q", .command, page).down, .consume)
    XCTAssertEqual(env.modals.modal, .quitting)
    XCTAssertEqual(terminated, 0)
    XCTAssertEqual(pipeline.handleKeyDown(down("q", .command), snapshot: page), .consume)
    XCTAssertEqual(terminated, 1, "second ⌘Q while the modal shows quits")
  }

  func testCommandQSecondPressQuitsWhenTransitionDropsFirstKeyUp() {
    XCTAssertEqual(pipeline.handleKeyDown(down("q", .command), snapshot: page), .consume)
    XCTAssertEqual(terminated, 0)
    XCTAssertEqual(pipeline.handleKeyDown(down("q", .command, repeat: true), snapshot: page), .consume)
    XCTAssertEqual(terminated, 0, "key auto-repeat must not confirm quit")
    // No key-up reaches us during the transition, but the next hardware press is not an auto-repeat.
    XCTAssertEqual(pipeline.handleKeyDown(down("q", .command), snapshot: page), .consume)
    XCTAssertEqual(terminated, 1, "a second deliberate press confirms quit despite the missing key-up")
  }

  func testCommandQTapThenWaitDismisses() async throws {
    _ = press("q", .command, page)
    await pipeline.quitTimerSettled()
    XCTAssertNil(env.modals.modal)
    XCTAssertEqual(terminated, 0)
  }

  func testCommandQHoldQuits() async throws {
    XCTAssertEqual(pipeline.handleKeyDown(down("q", .command), snapshot: page), .consume)
    XCTAssertEqual(pipeline.handleKeyDown(down("q", .command, repeat: true), snapshot: page), .consume, "auto-repeat swallowed")
    await pipeline.quitTimerSettled()
    XCTAssertEqual(terminated, 1)
  }

  func testQuitProtectionOff() {
    env.settings.settings.blockAccidentalQuitProtection = true
    _ = pipeline.handleKeyDown(down("q", .command), snapshot: page)
    XCTAssertEqual(terminated, 1)
  }

  /// Quitting stops the downloads in progress: the first ⌘Q says so on "Quitting Dew?", quit protection on or off (as
  /// Log out asks first only then); a second press or a hold quits.
  func testCommandQWithDownloadsRunningShowsQuittingEvenWithProtectionOff() throws {
    env.settings.settings.blockAccidentalQuitProtection = true
    context.activeDownloadCount = 2
    XCTAssertEqual(press("q", .command, page).down, .consume)
    XCTAssertEqual(env.modals.modal, .quitting)
    XCTAssertEqual(terminated, 0, "not at once: the card says the downloads will stop")
    let stop = try XCTUnwrap(AlertCatalog.downloadsStop(2))
    XCTAssertTrue(AlertCatalog.quittingStops(activeDownloads: 2)?.contains(stop) == true, "the card says the downloads will stop")
    XCTAssertNil(AlertCatalog.quittingStops(activeDownloads: 0), "and only while some run")
    XCTAssertEqual(pipeline.handleKeyDown(down("q", .command), snapshot: page), .consume)
    XCTAssertEqual(terminated, 1, "the second ⌘Q quits")
  }

  /// "Quitting Dew?" and the update card's Restart say what becomes of the agents working: with "Continue agents after
  /// restarts" on, by bucket, empty ones left out; off, that Dew Agent's chats stop, as before.
  func testQuittingSaysWhatBecomesOfTheAgentsWorking() {
    let rows: [(AgentsAtRestart, Bool, String?)] = [
      (.init(carryOn: 2, paused: 1, stop: 1), true, "2 agents can carry on after the restart. 1 will stay paused. 1 will stop."),
      (.init(carryOn: 1), false, "1 agent can carry on when you open Dew again."),
      (.init(paused: 2), true, "2 agents will stay paused."),
      (.init(paused: 1, stop: 3), true, "1 agent will stay paused. 3 will stop."),
      (.init(stop: 1), false, "1 agent will stop."),
      (.init(), true, nil),
    ]
    for (agents, restart, words) in rows { XCTAssertEqual(AlertCatalog.agentsAfter(agents, restart: restart), words) }
    XCTAssertEqual(AlertCatalog.quittingStops(activeDownloads: 0, dewAgentChats: 3, agents: .init(carryOn: 3)),
                   "3 agents can carry on when you open Dew again.", "the setting on: by bucket")
    XCTAssertEqual(AlertCatalog.quittingStops(activeDownloads: 0, dewAgentChats: 3), AlertCatalog.dewAgentStops(3), "off: as before")
    XCTAssertNil(AlertCatalog.quittingStops(activeDownloads: 0, dewAgentChats: 3, agents: .init()), "on, none cut off: nothing to say")
  }

  // MARK: Lazy Search field

  /// Space on an empty field closes whichever Lazy Search bar is up: the plain one, and history's, commands' and the Side
  /// Page's too (the ⌘ key turns those into the plain bar; Space doesn't). A JIS keyboard's 英数 / かな, whose events and
  /// layout table have a space, go on to the field's input method, and the bar stays.
  func testSpaceOnEmptyCommandBarFieldClosesIt() {
    let emptyField = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: true, isEmpty: true))
    for keyCode in KeyCode.inputSourceKeys { translator.overrides[keyCode] = " " }
    for request in [LazySearchRequest(), LazySearchRequest(filter: .history), LazySearchRequest(filter: .command),
                    LazySearchRequest(modifiers: .side)] {
      env.modals.present(.lazySearch(request))
      for keyCode in KeyCode.inputSourceKeys {
        let key = event(.keyDown, keyCode: keyCode, characters: " ")
        XCTAssertEqual(pipeline.handleKeyDown(key, snapshot: emptyField), .passThrough, "\(request), key \(keyCode)")
        XCTAssertFalse(pipeline.handleUnconsumedKeyDown(key, snapshot: emptyField), "\(request), key \(keyCode)")
        XCTAssertNotNil(env.modals.modal, "\(request), key \(keyCode): the bar stays")
      }
      XCTAssertEqual(pipeline.handleKeyDown(down(" "), snapshot: emptyField), .consume, "\(request)")
      XCTAssertNil(env.modals.modal, "\(request): closed")
    }
  }

  func testTypingInCommandBarFieldPassesThrough() {
    env.run(.lazySearch)
    let field = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: true, isEmpty: false))
    XCTAssertEqual(pipeline.handleKeyDown(down(" "), snapshot: field), .passThrough)
    XCTAssertEqual(pipeline.handleKeyDown(down("d"), snapshot: field), .passThrough)
    XCTAssertNotNil(env.modals.modal)
  }

  func testNativeTextFieldGetsKeys() {
    let field = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: false, isEmpty: false))
    XCTAssertEqual(pipeline.handleKeyDown(down("d"), snapshot: field), .passThrough)
    XCTAssertEqual(closedTabs(), 0)
  }

  // MARK: Focus keys

  func testCommandSemicolonTogglesFocus() {
    context.secondaryTabID = context.tabs[1].id
    context.chrome.rightPanelShowing = true
    XCTAssertEqual(pipeline.handleKeyDown(down(";", .command), snapshot: page), .consume)
    XCTAssertEqual(context.focusedArea, .secondary)
  }

  func testControlJMovesFocusThenScrolls() {
    context.focusedArea = .secondary
    let splitPage = KeyboardFocusSnapshot(window: .main, responder: .webContent(.secondary))
    XCTAssertEqual(pipeline.handleKeyDown(down("j", .control), snapshot: splitPage), .passThrough)
    XCTAssertEqual(context.focusedArea, .primary)
  }

  func testArrowShortcutsMatchWithImplicitFunctionFlag() {
    XCTAssertEqual(pipeline.handleKeyDown(arrowDown(KeyCode.downArrow), snapshot: page), .consume)
    XCTAssertTrue(context.log.contains("goToNextTab(primary:true)"))
    XCTAssertEqual(pipeline.handleKeyDown(arrowDown(KeyCode.upArrow, .command), snapshot: page), .consume)
    XCTAssertTrue(context.log.contains("goToPreviousWorkspace"))
    // ⇧ with an arrow is its own shortcut, not the plain arrow's: ⇧↓ / ⇧↑ step through the side pages.
    let splitPage = KeyboardFocusSnapshot(window: .main, responder: .webContent(.secondary))
    for snapshot in [page, splitPage] {
      XCTAssertEqual(pipeline.handleKeyDown(arrowDown(KeyCode.downArrow, .shift), snapshot: snapshot), .consume)
      XCTAssertEqual(env.lastExecutedCommandID, .nextPageInSideView)
      XCTAssertEqual(pipeline.handleKeyDown(arrowDown(KeyCode.upArrow, .shift), snapshot: snapshot), .consume)
      XCTAssertEqual(env.lastExecutedCommandID, .previousPageInSideView)
    }
  }

  // MARK: Remapping, layouts, single keys

  func testRecordingAShortcut() {
    // ⌥⌘U: no command has it (⌥⌘N is New Window).
    env.keyboard.recording = (.renameMainPage, nil)
    XCTAssertEqual(pipeline.handleKeyDown(down("u", [.command, .option]), snapshot: page), .consume)
    XCTAssertEqual(env.shortcuts.shortcuts(for: .renameMainPage), [Shortcut("u", [.command, .option])])
    XCTAssertNil(env.keyboard.recording)
    XCTAssertEqual(pipeline.handleKeyDown(down("u", [.command, .option]), snapshot: page), .consume)
    XCTAssertEqual(env.modals.modal, .renameTab(tabID: context.primaryTabID!))
  }

  /// The "Recording shortcut…" popover's own window has the keyboard (Dew's popover with our glass takes it): no
  /// browser window, and the key is still the new shortcut.
  func testRecordingAShortcutFromAPopoversWindow() {
    env.keyboard.recording = (.renameMainPage, nil)
    let popover = KeyboardFocusSnapshot(window: .other(htmlFullscreenTabID: nil), responder: .window)
    XCTAssertEqual(pipeline.handleKeyDown(down("u", [.command, .option]), snapshot: popover), .consume)
    XCTAssertEqual(env.shortcuts.shortcuts(for: .renameMainPage), [Shortcut("u", [.command, .option])])
    XCTAssertNil(env.keyboard.recording)
  }

  func testEscapeCancelsRecording() {
    env.keyboard.recording = (.renameMainPage, nil)
    XCTAssertEqual(pipeline.handleKeyDown(event(.keyDown, keyCode: KeyCode.escape, characters: "\u{1B}"), snapshot: page), .consume)
    XCTAssertEqual(env.shortcuts.shortcuts(for: .renameMainPage), [])
  }

  /// ⌘Q and ⌥⌘Q quit before any shortcut is matched (step 7), so recording refuses them: the command keeps its keys
  /// (the one being replaced included), the recording goes on and says why, and the next keys record as usual.
  func testRecordingRefusesTheQuitKeys() {
    env.shortcuts.update(Shortcut("u", [.command, .option]), replacing: nil, for: .renameMainPage)
    let before = env.shortcuts.shortcuts(for: .renameMainPage)
    for flags: NSEvent.ModifierFlags in [.command, [.command, .option]] {
      env.keyboard.recording = (.renameMainPage, before.first)
      XCTAssertEqual(pipeline.handleKeyDown(down("q", flags), snapshot: page), .consume)
      XCTAssertEqual(env.shortcuts.shortcuts(for: .renameMainPage), before, "\(flags)")
      XCTAssertEqual(env.keyboard.recording?.id, .renameMainPage, "still recording")
      XCTAssertNotNil(env.keyboard.recordingRefused.flatMap { env.shortcuts.refusal($0, for: .renameMainPage) }, "the popover says why")
      XCTAssertNil(env.modals.modal, "no quit prompt")
    }
    XCTAssertEqual(pipeline.handleKeyDown(down("y", [.command, .option]), snapshot: page), .consume)
    XCTAssertEqual(env.shortcuts.shortcuts(for: .renameMainPage), [Shortcut("y", [.command, .option])])
    XCTAssertNil(env.keyboard.recording)
    XCTAssertNil(env.keyboard.recordingRefused)
  }

  /// Search from anywhere's recording refuses keys other apps couldn't keep (no ⌘, ⌥ or ⌃: a hot key takes its keys from
  /// every app), says why and goes on; the same keys record for any other command.
  func testRecordingSearchFromAnywhereRefusesKeysOtherAppsNeed() {
    let anywhere = Shortcut("n", [.command, .option])
    for (character, flags) in [("j", NSEvent.ModifierFlags()), ("k", .shift)] as [(Character, NSEvent.ModifierFlags)] {
      env.keyboard.recording = (.searchFromAnyApp, anywhere)
      XCTAssertEqual(pipeline.handleKeyDown(down(character, flags), snapshot: appChrome), .consume)
      XCTAssertEqual(env.shortcuts.shortcuts(for: .searchFromAnyApp), [anywhere], "\(character)")
      XCTAssertEqual(env.keyboard.recording?.id, .searchFromAnyApp, "still recording")
      XCTAssertEqual(env.keyboard.recordingRefused.flatMap { env.shortcuts.refusal($0, for: .searchFromAnyApp) },
                     "Add ⌘, ⌥ or ⌃, so other apps keep their keys.", "the popover says why")
    }
    XCTAssertEqual(pipeline.handleKeyDown(down("l", .option), snapshot: appChrome), .consume)
    XCTAssertEqual(env.shortcuts.shortcuts(for: .searchFromAnyApp), [Shortcut("l", .option)], "⌥L records")
    env.keyboard.recording = (.renameMainPage, nil)
    XCTAssertEqual(pipeline.handleKeyDown(down("j"), snapshot: appChrome), .consume)
    XCTAssertEqual(env.shortcuts.shortcuts(for: .renameMainPage), [Shortcut("j")], "J records for another command")
  }

  // Real layouts (Dvorak, AZERTY, QWERTZ, Russian…): `KeyboardLayoutTests`.

  // MARK: Favorites (⌥1–⌥6)

  /// ⌥ + a digit key, with the character it types on a US layout (⌥1 is "¡"): the physical key is what matches.
  private func optionDigit(_ digit: Character) -> KeyEvent {
    let typed: [Character: String] = ["1": "¡", "2": "™", "3": "£", "4": "¢", "5": "∞", "6": "§", "7": "¶", "8": "•", "9": "ª"]
    return event(.keyDown, keyCode: USKeyLayout.keyCode(for: digit)!, characters: typed[digit]!, flags: .option)
  }

  func testOptionNumberOpensTheFavoriteAtThatPlace() {
    let favorites = (0..<3).map { _ in UUID() }
    context.favoriteIDs = favorites
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("2"), snapshot: page), .consume)
    XCTAssertEqual(context.activeFavoriteID, favorites[1])
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("1"), snapshot: appChrome), .consume)
    XCTAssertEqual(context.activeFavoriteID, favorites[0])
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("3"), snapshot: page), .consume)
    XCTAssertEqual(context.activeFavoriteID, favorites[2])
    _ = pipeline.handleKeyDown(optionDigit("4"), snapshot: page)
    XCTAssertEqual(context.activeFavoriteID, favorites[2], "no fourth applet: nothing happens")
  }

  func testOptionNumberTypesWhileTypingInAField() {
    // ⌥5 / ⌥6 type [ and ] on a German layout.
    context.favoriteIDs = (0..<6).map { _ in UUID() }
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("5"), snapshot: typingInPage), .passThrough)
    XCTAssertNil(context.activeFavoriteID)
  }

  func testGermanLayoutKeepsOptionFiveAndSixForLastAccessedPages() {
    // The German table turns ⌥[ / ⌥] (previous / next last accessed page) into ⌥5 / ⌥6; they keep them.
    env.shortcuts.setKeyboardLayout("com.apple.keylayout.German")
    let favorites = (0..<6).map { _ in UUID() }
    context.favoriteIDs = favorites
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("5"), snapshot: page), .consume)
    XCTAssertEqual(env.lastExecutedCommandID, .previousLastAccessedPage)
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("6"), snapshot: page), .consume)
    XCTAssertEqual(env.lastExecutedCommandID, .nextLastAccessedPage)
    XCTAssertNil(context.activeFavoriteID)
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("4"), snapshot: page), .consume)
    XCTAssertEqual(context.activeFavoriteID, favorites[3])
  }

  /// The number badges shown while ⌥ is held: the places ⌥ + their number opens once they show.
  func testFavoriteBadgePlacesAreTheOnesTheirShortcutOpens() {
    XCTAssertEqual(env.favoriteShortcutPlaces(), [], "no applets")
    context.favoriteIDs = (0..<3).map { _ in UUID() }
    XCTAssertEqual(env.favoriteShortcutPlaces(), [0, 1, 2], "the places that hold an applet")
    context.favoriteIDs = (0..<6).map { _ in UUID() }
    XCTAssertEqual(env.favoriteShortcutPlaces(), Set(0..<6))
    context.isEditableFocused = true
    XCTAssertEqual(env.favoriteShortcutPlaces(), Set(0..<6), "a page's text field (a chat applet's): the hold is deliberate")
    context.isEditableFocused = false
    env.focusSnapshotProvider = { KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: false, isEmpty: false)) }
    XCTAssertEqual(env.favoriteShortcutPlaces(), [], "a native field (a rename)")
    env.focusSnapshotProvider = { KeyboardFocusSnapshot(window: .other(htmlFullscreenTabID: nil), responder: .window) }
    XCTAssertEqual(env.favoriteShortcutPlaces(), [], "another window")
    env.focusSnapshotProvider = nil
    env.modals.present(.favoritePicker)
    XCTAssertEqual(env.favoriteShortcutPlaces(), [], "behind a modal")
    env.modals.dismiss()
    context.chrome.focusMode = true
    XCTAssertEqual(env.favoriteShortcutPlaces(), Set(0..<6), "Focus mode with the sidebar peeking: Dew shortcuts win")
    context.chrome.leftPanelShowing = false
    XCTAssertEqual(env.favoriteShortcutPlaces(), [], "the sidebar hidden: no tiles to badge")
    context.chrome.leftPanelShowing = true
    context.chrome.focusMode = false
    env.shortcuts.setKeyboardLayout("com.apple.keylayout.German")
    XCTAssertEqual(env.favoriteShortcutPlaces(), [0, 1, 2, 3], "⌥5 / ⌥6 are the last-accessed pages there")
  }

  /// A chat favorite keeps its text field focused. With the badges on screen, ⌥ + a shown number opens that favorite from
  /// the field; without them, it types.
  func testOptionNumberWithTheBadgesShownOpensTheFavoriteWhileTyping() {
    let favorites = (0..<3).map { _ in UUID() }
    context.favoriteIDs = favorites
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("2"), snapshot: typingInPage), .passThrough, "no badges: it types")
    XCTAssertNil(context.activeFavoriteID)
    env.keyboard.favoriteBadgePlaces = [0, 1, 2]
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("2"), snapshot: typingInPage), .consume)
    XCTAssertEqual(context.activeFavoriteID, favorites[1])
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("1"), snapshot: page), .consume)
    XCTAssertEqual(context.activeFavoriteID, favorites[0])
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("4"), snapshot: typingInPage), .passThrough, "no badge 4: it types")
    XCTAssertEqual(context.activeFavoriteID, favorites[0])
    let field = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: false, isEmpty: false))
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("3"), snapshot: field), .passThrough, "a native field (a rename) types")
    XCTAssertEqual(context.activeFavoriteID, favorites[0])
    _ = pipeline.handleKeyDown(down("2", .shift), snapshot: page)
    XCTAssertEqual(context.activeFavoriteID, favorites[0], "⇧2 isn't ⌥2")
  }

  /// A modal or a mini-window can come up while ⌥ is held: the shown numbers don't open favorites there.
  func testTheBadgesShownDontOpenAFavoriteBehindAModalOrInAMiniWindow() {
    let favorites = (0..<3).map { _ in UUID() }
    context.favoriteIDs = favorites
    env.keyboard.favoriteBadgePlaces = [0, 1, 2]
    env.modals.present(.favoritePicker)
    _ = pipeline.handleKeyDown(optionDigit("2"), snapshot: typingInPage)
    XCTAssertNil(context.activeFavoriteID, "behind a modal")
    env.modals.dismiss()
    let mini = KeyboardFocusSnapshot(window: .miniWindow(tabID: UUID()), responder: .webContent(.primary), editableFocused: true)
    _ = pipeline.handleKeyDown(optionDigit("2"), snapshot: mini)
    XCTAssertNil(context.activeFavoriteID, "in a mini-window")
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("2"), snapshot: typingInPage), .consume)
    XCTAssertEqual(context.activeFavoriteID, favorites[1])
  }

  /// The sidebar can go while ⌥ is held with the badges on screen: their numbers then type again in a page's text field,
  /// and come back with the sidebar.
  func testTheBadgesShownDontOpenAFavoriteOnceTheSidebarIsHidden() {
    let favorites = (0..<3).map { _ in UUID() }
    context.favoriteIDs = favorites
    env.keyboard.favoriteBadgePlaces = [0, 1, 2]
    context.chrome.leftPanelShowing = false
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("2"), snapshot: typingInPage), .passThrough, "it types")
    XCTAssertNil(context.activeFavoriteID)
    context.chrome.leftPanelShowing = true
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("2"), snapshot: typingInPage), .consume)
    XCTAssertEqual(context.activeFavoriteID, favorites[1])
  }

  /// ⌥1–⌥6 (two Favorite rows) give way to a command the user put on those keys (remapped commands move to the end of the mapping).
  func testARemappedCommandOnOptionTwoKeepsItAndItsPlaceGetsNoBadge() {
    context.favoriteIDs = (0..<3).map { _ in UUID() }
    XCTAssertTrue(env.shortcuts.isDefaultMapping, "no remaps: the defaults")
    env.shortcuts.setShortcuts([Shortcut("2", .option)], for: .doneMainPage)
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("2"), snapshot: page), .consume)
    XCTAssertEqual(env.lastExecutedCommandID, .doneMainPage)
    XCTAssertNil(context.activeFavoriteID)
    XCTAssertEqual(env.favoriteShortcutPlaces(), [0, 2])
    XCTAssertEqual(env.shortcuts.standardMapping.ids.suffix(6), DefaultShortcuts.yielding.prefix(6), "after the remapped command")
  }

  /// ⌥7 is the page's while two Favorite rows hold six, as it always was; with three rows it opens the seventh.
  func testOptionSevenIsThePagesUntilTheRowsHoldASeventh() {
    context.favoriteIDs = (0..<7).map { _ in UUID() }
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("7"), snapshot: page), .passThrough)
    XCTAssertNil(context.activeFavoriteID)
    env.shortcuts.favoritePlaces = 9
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("7"), snapshot: page), .consume)
    XCTAssertEqual(context.activeFavoriteID, context.favoriteIDs[6])
  }

  func testGermanBadgesLeaveOptionFiveToTheLastAccessedPages() {
    env.shortcuts.setKeyboardLayout("com.apple.keylayout.German")
    context.favoriteIDs = (0..<6).map { _ in UUID() }
    env.keyboard.favoriteBadgePlaces = env.favoriteShortcutPlaces()
    XCTAssertEqual(env.keyboard.favoriteBadgePlaces, [0, 1, 2, 3])
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("5"), snapshot: page), .consume)
    XCTAssertEqual(env.lastExecutedCommandID, .previousLastAccessedPage)
    XCTAssertEqual(pipeline.handleKeyDown(optionDigit("5"), snapshot: typingInPage), .passThrough, "⌥5 types [ there")
    XCTAssertNil(context.activeFavoriteID)
  }

  func testTheKeysLabelDecidesNotItsUSPosition() {
    // A layout printing "e" on the US D key (Dvorak): that key is E, not D (Done).
    translator.overrides = [2: "e"]
    _ = pipeline.handleKeyDown(event(.keyDown, keyCode: 2, characters: "e"), snapshot: page)
    XCTAssertEqual(closedTabs(), 0, "not the US D key's shortcut")
  }

  func testDisabledSingleKeyShortcuts() {
    env.setMappingMode(.classic)
    XCTAssertFalse(env.settings.settings.enableSingleKeyShortcuts, "switching to Classic turns single keys off")
    env.settings.settings.shortcutPreference = .preferWebsiteInFocusMode
    XCTAssertEqual(pipeline.handleKeyDown(down("d"), snapshot: page), .passThrough)
    XCTAssertEqual(pipeline.handleKeyDown(down("s", .command), snapshot: page), .consume)
    XCTAssertEqual(env.lastExecutedCommandID, .toggleLeftPanel)
  }

  // MARK: Classic shortcuts

  /// ⌘Z where Dew has Z: the command runs, and Tips get a chance to teach the Dew way (the engine shows it after a
  /// few, not every time: `HintID.dewWay`). No toast of the pipeline's own any more.
  func testModernClassicAliasIsAChanceForTheDewWay() {
    context.focusedArea = .app
    var events: [HintEvent] = []
    env.hints.sink = { events.append($0) }
    XCTAssertEqual(pipeline.handleKeyDown(down("z", .command), snapshot: appChrome), .consume)
    XCTAssertTrue(context.log.contains("undo"))
    let command = env.lastExecutedCommandID!
    XCTAssertEqual(events.filter(Self.isCommandOrChance), [.command(command, via: .classicKey), .shortcutChance(command, classic: true)])
    XCTAssertEqual(env.shortcuts.displayShortcut(for: command), Shortcut("z"), "the key the hint names")
    XCTAssertTrue(context.toasts.isEmpty)
  }

  /// A command's own key is a key: counted, no chance.
  func testACommandsOwnKeyIsReportedAsAKey() {
    context.focusedArea = .app
    var events: [HintEvent] = []
    env.hints.sink = { events.append($0) }
    XCTAssertEqual(pipeline.handleKeyDown(down("z"), snapshot: appChrome), .consume)
    XCTAssertEqual(events.filter(Self.isCommandOrChance), [.command(env.lastExecutedCommandID!, via: .key)])
  }

  private static func isCommandOrChance(_ event: HintEvent) -> Bool {
    switch event {
    case .command, .shortcutChance: return true
    default: return false
    }
  }

  /// Nothing is reported for a script, an agent or the `dew` tool (`HintReporter.automated`).
  func testNothingIsReportedWhileSomeoneElseActs() {
    context.focusedArea = .app
    var events: [HintEvent] = []
    env.hints.sink = { events.append($0) }
    env.hints.automated { env.run(.newPage) }
    env.hints.isAutomatedElsewhere = { true }
    env.run(.newPage)
    XCTAssertTrue(events.isEmpty, "\(events)")
    env.hints.isAutomatedElsewhere = nil
    env.run(.newPage)
    XCTAssertEqual(events, [.command(.newPage, via: .other)])
  }

  /// Modern runs Chrome's ⇧⌘T, ⇧⌘] and ⇧⌘[ as Classic does, before the page, also while one of its fields is typed in.
  func testModernRunsChromesTabKeysBeforeThePage() {
    let cases: [(key: Character, ran: String)] = [("]", "goToNextTab(primary:true)"), ("[", "goToPreviousTab(primary:true)"),
                                                  ("t", "reopenClosedPage")]
    for snapshot in [page, typingInPage] {
      for c in cases {
        let name = "\(c.key), typing: \(snapshot.editableFocused)"
        let before = context.log.filter { $0 == c.ran }.count
        XCTAssertEqual(pipeline.handleKeyDown(down(c.key, [.command, .shift]), snapshot: snapshot), .consume, name)
        XCTAssertEqual(context.log.filter { $0 == c.ran }.count, before + 1, name)
        XCTAssertNil(env.modals.modal, "\(name): no alert")
      }
    }
  }

  /// Modern runs ⌘W, ⌘N, ⇧⌘N and ⇧⌘W before the page, which never gets them: also while one of its fields is typed in,
  /// under each "When shortcuts clash", in and out of Focus mode. Held, ⌘N and ⇧⌘N open one. Dew's own fields,
  /// modals and a video's full screen keep them; ⌘L, ⌘[, ⌘] and ⌘Z stay the page's first.
  func testModernRunsChromesTabAndWindowKeysBeforeThePage() {
    let (workspace, tabs) = (context.currentWorkspaceID, context.tabs)
    func reset() {
      env.modals.dismiss()
      context.tabs = tabs
      context.currentWorkspaceID = workspace
      context.primaryTabID = context.tabs.first { $0.workspaceID == workspace && !$0.isFreshNewPage }?.id
    }
    // (key, modifiers, what it did, a held one's repeat does it again)
    let cases: [(key: Character, flags: NSEvent.ModifierFlags, ran: (String) -> Bool, repeats: Bool)] = [
      ("w", .command, { $0.hasPrefix("closeTab(") }, true),
      ("n", .command, { $0 == "openNewWindow" }, false),
      ("n", commandShift, { $0.hasPrefix("createWorkspace(") && $0.hasSuffix(",private:true)") }, false),
      ("w", commandShift, { $0 == "closeWindow" }, true),
    ]
    for preference in ShortcutModePreference.allCases {
      env.settings.settings.shortcutPreference = preference
      for focus in [false, true] {
        for snapshot in [page, typingInPage] {
          for c in cases {
            reset()
            context.setFocusMode(focus, curve: .fastSnap)
            if focus { context.chrome.leftPanelShowing = false; context.chrome.topBarShowing = false }
            let name = "\(Shortcut(c.key, ShortcutModifiers(rawValue: c.flags.rawValue)).glyphDescription), \(preference), focus \(focus), typing \(snapshot.editableFocused)"
            let before = context.log.filter(c.ran).count
            XCTAssertEqual(pipeline.handleKeyDown(down(c.key, c.flags), snapshot: snapshot), .consume, name)
            XCTAssertEqual(context.log.filter(c.ran).count, before + 1, name)
            if !c.repeats {
              reset()
              XCTAssertEqual(pipeline.handleKeyDown(down(c.key, c.flags, repeat: true), snapshot: snapshot), .consume, "\(name): held")
              XCTAssertEqual(context.log.filter(c.ran).count, before + 1, "\(name): held, still one")
            }
            XCTAssertEqual(pipeline.handleKeyUp(up(c.key, c.flags), snapshot: snapshot), .consume, "\(name): its key-up")
          }
        }
      }
    }
    context.setFocusMode(false, curve: .fastSnap)
    reset()
    context.clearLog()
    let field = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: false, isEmpty: false))
    let fullscreen = KeyboardFocusSnapshot(window: .other(htmlFullscreenTabID: context.primaryTabID), responder: .webContent(.primary))
    for c in cases {
      XCTAssertEqual(pipeline.handleKeyDown(down(c.key, c.flags), snapshot: field), .passThrough, "\(c.key): Dew's own field")
      if c.key == "n" { XCTAssertEqual(pipeline.handleKeyDown(down(c.key, c.flags), snapshot: fullscreen), .passThrough, "\(c.key): full screen") }
    }
    env.presentLazySearch()
    for c in cases { XCTAssertEqual(pipeline.handleKeyDown(down(c.key, c.flags), snapshot: typingInPage), .passThrough, "\(c.key): a modal is up") }
    XCTAssertFalse(context.log.contains { log in cases.contains { $0.ran(log) } }, "\(context.log)")
    reset()
    for key: Character in ["l", "[", "]", "z"] {
      XCTAssertEqual(pipeline.handleKeyDown(down(key, .command), snapshot: page), .passThrough, "⌘\(key): the page first")
    }
  }

  // MARK: Classic follows Chrome's order

  private func controlPage(_ keyCode: UInt16, repeat isARepeat: Bool = false) -> KeyEvent {
    event(.keyDown, keyCode: keyCode, characters: USKeyLayout.eventCharacters(forKeyCode: keyCode)!, flags: [.control, .function], repeat: isARepeat)
  }

  /// Chrome's reserved shortcuts run before the page, which never gets them, also while one of its fields is typed in.
  func testClassicReservedShortcutsRunBeforeThePageAlsoWhileTyping() {
    env.setMappingMode(.classic)
    let workspace = context.currentWorkspaceID
    // Back to a page of the first workspace (⌘N / ⇧⌘N switch workspaces, ⌘W closes the page).
    func reset() {
      context.currentWorkspaceID = workspace
      context.primaryTabID = context.tabs.first { $0.workspaceID == workspace && !$0.isFreshNewPage }?.id
    }
    let cases: [(key: Character, flags: NSEvent.ModifierFlags, ran: (String) -> Bool)] = [
      // New Page, or back to the empty one the first ⌘T made (`newPageCommand` reuses it).
      ("t", .command, { $0 == "newPage(side:false)" || $0.hasPrefix("goToTab(") }),
      ("]", [.command, .shift], { $0 == "goToNextTab(primary:true)" }),
      ("[", [.command, .shift], { $0 == "goToPreviousTab(primary:true)" }),
      ("w", .command, { $0.hasPrefix("closeTab(") }),
      ("w", [.command, .shift], { $0 == "closeWindow" }),
      ("n", .command, { $0 == "openNewWindow" }),
      ("n", [.command, .shift], { $0 == "openNewPrivateWindow" }),
      ("t", [.command, .shift], { $0 == "reopenClosedPage" }),
    ]
    for snapshot in [page, typingInPage] {
      for c in cases {
        reset()
        let name = "\(Shortcut(c.key, ShortcutModifiers(rawValue: c.flags.rawValue)).glyphDescription), typing: \(snapshot.editableFocused)"
        let before = context.log.filter(c.ran).count
        XCTAssertEqual(press(c.key, c.flags, snapshot).down, .consume, name)
        XCTAssertEqual(context.log.filter(c.ran).count, before + 1, name)
        env.modals.dismiss()
      }
    }
    // ⌘J: the quick search over the page, ordered as Dew's own keys are, by When shortcuts clash: Dew first under Always
    // Dew and Dew (not in Focus), the page first under Always the website and in a page's field whatever the setting; a
    // page that passes it on gets the floating bar.
    for preference in ShortcutModePreference.allCases {
      env.setShortcutPreference(preference)
      for snapshot in [page, typingInPage] {
        reset()
        let commandJ = down("j", .command)
        let name = "⌘J, \(preference), typing: \(snapshot.editableFocused)"
        if !snapshot.editableFocused && preference != .preferWebsite {
          XCTAssertEqual(pipeline.handleKeyDown(commandJ, snapshot: snapshot), .consume, "\(name): Dew first")
        } else {
          XCTAssertEqual(pipeline.handleKeyDown(commandJ, snapshot: snapshot), .passThrough, "\(name): the page first")
          XCTAssertNil(env.modals.modal, "\(name): nothing yet")
          XCTAssertTrue(pipeline.handleUnconsumedKeyDown(commandJ, snapshot: snapshot), "\(name): passed on")
        }
        XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest()), "\(name): the floating bar over the page")
        env.modals.dismiss()
      }
    }
    env.setShortcutPreference(.preferWebsite)
    reset()
    // ⌃Tab / ⌃⇧Tab open the recent pages switcher, before the page, also while typing.
    XCTAssertEqual(pipeline.handleKeyDown(event(.keyDown, keyCode: 48, characters: "\t", flags: [.control, .shift]), snapshot: typingInPage), .consume, "⌃⇧Tab")
    XCTAssertEqual(pipeline.handleKeyDown(event(.keyDown, keyCode: 48, characters: "\t", flags: .control), snapshot: typingInPage), .consume, "⌃Tab")
    XCTAssertTrue(env.recentPages.isOpen)
    env.recentPages.cancel()
  }

  /// Classic, single keys off, as switching gives it ("Always the website"): Chrome's order. Reserved shortcuts
  /// before the page, also while typing; every other shortcut to the page first, run only when the page passes on it.
  private func classicAlwaysTheWebsite() {
    env.setMappingMode(.classic)
    env.settings.settings.enableSingleKeyShortcuts = false
    env.shortcuts.rebuild()
    XCTAssertEqual(env.settings.settings.shortcutPreference, .preferWebsite, "switching to Classic")
  }

  func testClassicRoutesKeysAsChromeDoes() {
    classicAlwaysTheWebsite()
    XCTAssertEqual(press("w", .command, typingInPage).down, .consume, "⌘W reserved, also while typing")
    XCTAssertEqual(closedTabs(), 1)
    context.primaryTabID = context.tabs[0].id
    // ⌘D (Chrome's bookmark → Save page to Shelves, not reserved): the page first; Dew's when the page passes on it.
    XCTAssertEqual(pipeline.handleKeyDown(down("d", .command), snapshot: page), .passThrough, "⌘D goes to the page first")
    XCTAssertEqual(closedTabs(), 1, "nothing ran before the page")
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(down("d", .command), snapshot: page), "the page passed: Dew runs it")
    XCTAssertEqual(env.lastExecutedCommandID, .savePage)
    XCTAssertEqual(closedTabs(), 1, "⌘D bookmarks and never closes the page")
    // Single keys are off: D is the page's.
    env.run(.newPage)
    XCTAssertEqual(press("d", [], page).down, .passThrough)
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(down("d"), snapshot: page))
    XCTAssertEqual(env.lastExecutedCommandID, .newPage, "D ran nothing")
  }

  /// "Always the website" (Chromium's order): Dew's ⌥ / ⌃ shortcuts go to the page first too and run when it passes on
  /// them, but never a key typed into a field. Single keys (⇧ or none) stay the page's: Chrome has none, and Blink
  /// reports Space or a letter it acts on later as unhandled. Also in Modern, for a profile that picked it.
  func testAlwaysTheWebsiteRunsShortcutsWithoutCommandThePagePassedOn() {
    classicAlwaysTheWebsite()
    XCTAssertEqual(pipeline.handleKeyDown(down("o", .option), snapshot: page), .passThrough, "⌥O goes to the page first")
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(down("o", .option), snapshot: page), "the page passed: Dew runs it")
    XCTAssertEqual(env.lastExecutedCommandID, .toggleMainPagePopOut)
    env.run(.newPage)
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(down("o", .option), snapshot: typingInPage), "typed into a field: the page's")
    // Single keys turned on: the page's, also when it passes on them.
    env.settings.settings.enableSingleKeyShortcuts = true
    env.shortcuts.rebuild()
    XCTAssertEqual(pipeline.handleKeyDown(down("d"), snapshot: page), .passThrough, "D goes to the page")
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(down("d"), snapshot: page), "D the page passed on: still the page's")
    XCTAssertEqual(env.lastExecutedCommandID, .newPage)
    // Modern with "Always the website" picked: the same.
    var modern = CommandSettings()
    modern.shortcutPreference = .preferWebsite
    env.settings.settings = modern
    env.shortcuts.rebuild()
    XCTAssertEqual(pipeline.handleKeyDown(down("d"), snapshot: page), .passThrough, "Modern: D goes to the page")
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(down("d"), snapshot: page), "Modern: D the page passed on")
    XCTAssertEqual(pipeline.handleKeyDown(down(" "), snapshot: page), .passThrough, "Modern: Space goes to the page")
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(down(" "), snapshot: page), "Space scrolls; no Lazy Search over it")
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(down(" ", .shift), snapshot: page), "⇧Space neither")
    XCTAssertEqual(env.lastExecutedCommandID, .newPage)
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(down("o", .option), snapshot: page), "Modern: ⌥O after the page")
    XCTAssertEqual(env.lastExecutedCommandID, .toggleMainPagePopOut)
  }

  /// "Always the website": ⌘; (main ↔ split) goes to the page first, then Dew, like any shortcut Chrome doesn't reserve.
  func testAlwaysTheWebsiteGivesCommandSemicolonToThePageFirst() {
    classicAlwaysTheWebsite()
    context.secondaryTabID = context.tabs[1].id
    context.chrome.rightPanelShowing = true
    XCTAssertEqual(pipeline.handleKeyDown(down(";", .command), snapshot: page), .passThrough)
    XCTAssertEqual(context.focusedArea, .primary, "nothing before the page")
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(down(";", .command), snapshot: page))
    XCTAssertEqual(context.focusedArea, .secondary)
  }

  /// A ⌘ shortcut the page passed on ran: no toast after a quick second press, whether the page answers after or before
  /// the key-up; nor after one without ⌘. One the page kept twice quickly: "<Site> is using ⇧⌘K" (Command line's key
  /// under "Always the website").
  func testAToastOnlyForAKeyThePageKept() {
    classicAlwaysTheWebsite()
    for _ in 0..<2 {
      context.primaryTabID = context.tabs[0].id
      let o = down("o", .option)
      XCTAssertEqual(pipeline.handleKeyDown(o, snapshot: page), .passThrough)
      XCTAssertTrue(pipeline.handleUnconsumedKeyDown(o, snapshot: page))
      _ = pipeline.handleKeyUp(up("o", .option), snapshot: page)
    }
    for _ in 0..<2 {
      // The page's answer after the key-up…
      env.modals.dismiss()
      context.primaryTabID = context.tabs[0].id
      let k = down("k", commandShift)
      XCTAssertEqual(pipeline.handleKeyDown(k, snapshot: page), .passThrough)
      _ = pipeline.handleKeyUp(up("k", commandShift), snapshot: page)
      XCTAssertTrue(pipeline.handleUnconsumedKeyDown(k, snapshot: page))
    }
    for _ in 0..<2 {
      // …and before it.
      env.modals.dismiss()
      context.primaryTabID = context.tabs[0].id
      let k = down("k", commandShift)
      XCTAssertEqual(pipeline.handleKeyDown(k, snapshot: page), .passThrough)
      XCTAssertTrue(pipeline.handleUnconsumedKeyDown(k, snapshot: page))
      _ = pipeline.handleKeyUp(up("k", commandShift), snapshot: page)
    }
    env.modals.dismiss()
    XCTAssertTrue(context.toasts.isEmpty, "\(context.toasts.map(\.title))")
    context.primaryTabID = context.tabs[0].id
    _ = press("k", commandShift, page)
    _ = press("k", commandShift, page)
    XCTAssertEqual(context.toasts.map(\.title), ["\(site(0)) is using ⇧⌘K"])
  }

  // MARK: "<Site> is using ⌘K": a Dew shortcut Dew would run after the page, kept by the page

  private func site(_ index: Int) -> String {
    KeyEventPipeline.siteName(renamed: context.tabs[index].overriddenTitle, url: context.tabs[index].url)
  }

  /// Command line's key under "Always the website" (`DefaultShortcuts.commandLineKeyWebsiteFirst`): ⌘K is the page's.
  private let commandShift: NSEvent.ModifierFlags = [.command, .shift]

  /// Pressed twice quickly, the page keeping it both times (no second pass).
  private func pressKeptTwice(_ character: Character, _ flags: NSEvent.ModifierFlags, _ snapshot: KeyboardFocusSnapshot) {
    _ = press(character, flags, snapshot)
    _ = press(character, flags, snapshot)
  }

  func testAKeptShortcutNamesTheSite() throws {
    classicAlwaysTheWebsite()
    context.tabs[0].overriddenTitle = nil
    pressKeptTwice("k", commandShift, page)
    let toast = try XCTUnwrap(context.toasts.last)
    XCTAssertEqual(toast.title, "\(site(0)) is using ⇧⌘K")
    XCTAssertFalse(site(0).hasPrefix("www."))
    XCTAssertNil(toast.subtitle)
    XCTAssertEqual(toast.shortcutText, "Hold", "the override key's chip")
    XCTAssertFalse(toast.decaying)
  }

  func testAKeptShortcutOnARenamedPageUsesTheSidebarName() {
    classicAlwaysTheWebsite()
    context.tabs[0].overriddenTitle = "Figma"
    pressKeptTwice("k", commandShift, page)
    XCTAssertEqual(context.toasts.last?.title, "Figma is using ⇧⌘K")
    XCTAssertEqual(KeyEventPipeline.siteName(renamed: nil, url: URL(string: "https://www.github.com/x")), "github.com")
  }

  func testAKeptShortcutShowsOnlyOnAQuickSecondPressAndOnceADay() {
    classicAlwaysTheWebsite()
    var day = "2026-11-10"
    pipeline.today = { day }
    _ = press("k", commandShift, page)
    XCTAssertTrue(context.toasts.isEmpty, "one press: nothing")
    _ = press("k", commandShift, page)
    XCTAssertEqual(context.toasts.count, 1)
    pressKeptTwice("k", commandShift, page)
    XCTAssertEqual(context.toasts.count, 1, "the same site and shortcut that day")
    XCTAssertEqual(env.settings.settings.pageKeptShortcutToastDay, day, "remembered across launches")
    XCTAssertFalse(env.settings.settings.pageKeptShortcutToastKeys.contains { $0.contains(".") }, "no address kept")
    day = "2026-11-11"
    pressKeptTwice("k", commandShift, page)
    XCTAssertEqual(context.toasts.count, 2, "the next day")
    XCTAssertEqual(env.settings.settings.pageKeptShortcutToastKeys.count, 1, "only that day's")
  }

  /// ⌘ + an arrow (⇧ too) moves the caret in a field and scrolls a page: the page's default action, not the site using
  /// a Dew shortcut. No toast, neither kind.
  func testCommandArrowsNeverToast() {
    let left: UInt16 = 123, down: UInt16 = 125
    func arrowUp(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags) -> KeyEvent {
      event(.keyUp, keyCode: keyCode, characters: USKeyLayout.eventCharacters(forKeyCode: keyCode)!, flags: flags.union([.function, .numericPad]))
    }
    func pressArrowTwice(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags, _ snapshot: KeyboardFocusSnapshot) {
      for _ in 0..<2 {
        _ = pipeline.handleKeyDown(arrowDown(keyCode, flags), snapshot: snapshot)
        _ = pipeline.handleKeyUp(arrowUp(keyCode, flags), snapshot: snapshot)
      }
    }
    pressArrowTwice(left, .command, typingInPage)
    pressArrowTwice(left, [.command, .shift], typingInPage)
    XCTAssertTrue(context.toasts.isEmpty, "in a field: \(context.toasts.map(\.title))")
    classicAlwaysTheWebsite()
    pressArrowTwice(down, .command, page)
    pressArrowTwice(down, [.command, .shift], page)
    XCTAssertTrue(context.toasts.isEmpty, "outside a field: \(context.toasts.map(\.title))")
  }

  /// A Peek or sign-in popup reports as the main page: the toast names the popup's site.
  func testInAPopupTheToastNamesThePopupsSite() throws {
    classicAlwaysTheWebsite()
    context.popupModalTabID = UUID()
    context.popupModalIsPeek = true
    context.popupModalURL = URL(string: "https://docs.google.com/document/d/1")
    XCTAssertEqual(env.shortcuts.mapping(for: .popup)[.sendPopupToMiniWindow], [Shortcut("o", .option)])
    pressKeptTwice("o", .option, page)
    XCTAssertEqual(context.toasts.last?.title, "docs.google.com is using ⌥O")
  }

  /// Copy page link's key (L) over a Peek copies the Peek's page's link, not the page under it, in the main window and in
  /// a mini-window. Over a sign-in popup nothing is copied.
  func testCopyLinkKeyOverAPeekCopiesThePeeksLink() {
    let link = "https://example.com/peeked"
    let mini = context.tabs[2].id
    context.popupModalTabID = UUID()
    context.popupModalIsPeek = true
    context.peekInFront = (URL(string: link), "Peeked")
    for window in [KeyboardFocusSnapshot.Window.main, .miniWindow(tabID: mini)] {
      context.miniWindowTabID = window == .main ? nil : mini
      context.pasteboard = nil
      XCTAssertEqual(press("l", [], KeyboardFocusSnapshot(window: window, responder: .webContent(.primary))).down, .consume, "\(window)")
      XCTAssertEqual(context.pasteboard, link, "\(window)")
    }
    context.miniWindowTabID = nil
    context.popupModalIsPeek = false
    context.peekInFront = nil
    context.pasteboard = nil
    _ = press("l", [], page)
    XCTAssertNil(context.pasteboard, "a sign-in popup: neither its address nor the page under it")
  }

  // MARK: "Hold fn": only where holding the override key makes Dew run the shortcut before the page

  /// Holding the override key (fn), `character` + `flags` on `snapshot`: whether Dew ran `id` before the page.
  private func holdingOverrideRuns(_ character: Character, _ flags: NSEvent.ModifierFlags, _ snapshot: KeyboardFocusSnapshot,
                                   _ id: CommandID) -> Bool {
    env.run(.copyLinkMainPage)
    self.flags(.function)
    defer { self.flags([]) }
    let dispatch = pipeline.handleKeyDown(down(character, flags.union(.function)), snapshot: snapshot)
    _ = pipeline.handleKeyUp(up(character, flags.union(.function)), snapshot: snapshot)
    return dispatch == .consume && env.lastExecutedCommandID == id
  }

  /// The toast after `character` + `flags` twice, the page keeping it.
  private func toastAfterKeptTwice(_ character: Character, _ flags: NSEvent.ModifierFlags,
                                   _ snapshot: KeyboardFocusSnapshot) -> ToastRequest? {
    let before = context.toasts.count
    pipeline.today = { UUID().uuidString }
    env.settings.settings.shortcutsDisabledToastDay = nil
    pressKeptTwice(character, flags, snapshot)
    return context.toasts.count > before ? context.toasts.last : nil
  }

  /// "Always the website": ⌘, ⌥ and ⌃ shortcuts. Holding fn puts Dew first, so the toast shows "Hold fn".
  func testHoldChipUnderAlwaysTheWebsite() throws {
    classicAlwaysTheWebsite()
    let control = try XCTUnwrap(env.shortcuts.mapping(for: .app).pairs.first {
      $0.shortcut.modifiers == .control && $0.shortcut.key.character.isLetter && !$0.shortcut.reserved
        && !env.isLayerBehind($0.id) && !$0.shortcut.layerBehind
    }, "a ⌃-letter shortcut")
    let cases: [(Character, NSEvent.ModifierFlags, CommandID)] = [
      ("k", commandShift, .lazySearchCommands), ("o", .option, .toggleMainPagePopOut),
      (control.shortcut.key.character, .control, control.id),
    ]
    for (character, flags, id) in cases {
      env.modals.dismiss()
      context.primaryTabID = context.tabs[0].id
      let toast = toastAfterKeptTwice(character, flags, page)
      XCTAssertTrue(toast?.title.hasSuffix(" is using \(Shortcut(character, ShortcutModifiers(rawValue: flags.rawValue)).glyphDescription)") == true,
                    "\(id): \(toast?.title ?? "none")")
      XCTAssertEqual(toast?.shortcutText, "Hold", "\(id)")
      context.primaryTabID = context.tabs[0].id
      XCTAssertTrue(holdingOverrideRuns(character, flags, page, id), "\(id): holding fn runs it")
      env.modals.dismiss()
    }
  }

  /// ⌃ as the override key: held with H / J / K / L it is the override key as with any other key, not step 10's focus
  /// key (⌃H / J / K / L), which took them before Dew's shortcuts. So Dew runs ⇧⌘K (Command line under "Always the
  /// website") and a single J first, and both toasts offer it ("Hold ⌃"). The events are macOS's: ⌃ makes a control
  /// character of the letter.
  func testControlAsTheOverrideKeyRunsHJKLToo() throws {
    classicAlwaysTheWebsite()
    env.settings.settings.overrideModifier = .control
    let commandK = try XCTUnwrap(env.shortcuts.mapping(for: .app).pairs.first { $0.shortcut == Shortcut("k", [.command, .shift]) },
                                 "⇧⌘K is one of Dew's shortcuts")
    let toast = toastAfterKeptTwice("k", commandShift, page)
    XCTAssertEqual(toast?.title, "\(site(0)) is using ⇧⌘K")
    XCTAssertEqual(toast?.shortcutText, "Hold", "\"Hold ⌃\"")
    XCTAssertEqual(toast?.shortcut?.modifiers, .control)
    env.run(.copyLinkMainPage)
    flags(.control)
    XCTAssertEqual(pipeline.handleKeyDown(controlKey("k", [.command, .shift, .control]), snapshot: page), .consume)
    flags([])
    XCTAssertEqual(env.lastExecutedCommandID, commandK.id, "⌃ held: Dew ran ⇧⌘K before the page")
    env.modals.dismiss()
    context.primaryTabID = context.tabs[0].id
    // "Shortcuts disabled" for a single J (next page).
    env.settings.settings.enableSingleKeyShortcuts = true
    env.shortcuts.rebuild()
    let disabled = toastAfterKeptTwice("j", [], page)
    XCTAssertEqual(disabled?.title, "Shortcuts disabled")
    XCTAssertEqual(disabled?.shortcutText, "Hold")
    context.primaryTabID = context.tabs[0].id
    // (H has no single key of Dew's.)
    for character in ["j", "k", "l"] as [Character] {
      // The single key's command, the first the dispatch matches.
      let id = try XCTUnwrap(env.shortcuts.mapping(for: .app).pairs.first { $0.shortcut == Shortcut(ShortcutKey(character)) }?.id, "\(character)")
      env.run(id == .copyLinkMainPage ? .copyLinkSidePage : .copyLinkMainPage)
      flags(.control)
      XCTAssertEqual(pipeline.handleKeyDown(controlKey(character), snapshot: page), .consume, "\(character)")
      XCTAssertEqual(pipeline.handleKeyUp(controlKey(character, type: .keyUp), snapshot: page), .consume, "\(character)")
      flags([])
      XCTAssertEqual(env.lastExecutedCommandID, id, "⌃ + \(character)")
      env.modals.dismiss()
      context.primaryTabID = context.tabs[0].id
    }
    XCTAssertEqual(env.shortcuts.mapping(for: .app).pairs.first { $0.shortcut == Shortcut("j") }?.id, .nextPage)
  }

  /// The same while typing in a page's field under the defaults (Modern, Dew not in Focus): ⌃J and ⌃K are next and
  /// previous page there, as fn + J and fn + K are.
  func testControlAsTheOverrideKeyRunsJAndKWhileTyping() {
    env.settings.settings.overrideModifier = .control
    flags(.control)
    XCTAssertEqual(pipeline.handleKeyDown(controlKey("j"), snapshot: typingInPage), .consume)
    XCTAssertEqual(env.lastExecutedCommandID, .nextPage)
    XCTAssertEqual(pipeline.handleKeyDown(controlKey("k"), snapshot: typingInPage), .consume)
    XCTAssertEqual(env.lastExecutedCommandID, .previousPage)
    XCTAssertEqual(pipeline.handleKeyDown(controlKey("j", [.control, .shift]), snapshot: typingInPage), .consume)
    XCTAssertEqual(env.lastExecutedCommandID, .nextPageInSideView, "⌃⇧J is ⇧J")
    flags([])
    XCTAssertEqual(context.focusedArea, .primary)
  }

  /// ⌃ as the override key, Space: ⌃Space is Space with the override key, Lazy Search (as fn + Space is), in a page's
  /// field and on the page, whichever character macOS gives the event (a NUL, or the space).
  func testControlSpaceIsSpaceWithTheOverrideKey() {
    env.settings.settings.overrideModifier = .control
    func controlSpace(_ characters: String) -> KeyEvent {
      time += 0.05
      return KeyEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control, timestamp: time, windowNumber: 0, context: nil,
                                       characters: characters, charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!)
    }
    for characters in ["\u{00}", " "] {
      env.run(.copyLinkMainPage)
      flags(.control)
      XCTAssertEqual(pipeline.handleKeyDown(controlSpace(characters), snapshot: typingInPage), .consume)
      flags([])
      XCTAssertEqual(env.lastExecutedCommandID, .lazySearch, "⌃Space while typing, characters \(Array(characters.unicodeScalars))")
      env.modals.dismiss()
    }
    // On a page, not typing (Space alone is Lazy Search there): the same with ⌃ held. With Dew in front, the key is
    // Dew's, not the website's.
    for preference in [ShortcutModePreference.preferWebsiteInFocusMode, .preferDew] {
      env.settings.settings.shortcutPreference = preference
      env.run(.copyLinkMainPage)
      flags(.control)
      XCTAssertEqual(pipeline.handleKeyDown(controlSpace("\u{00}"), snapshot: page), .consume, "\(preference)")
      flags([])
      XCTAssertEqual(env.lastExecutedCommandID, .lazySearch, "⌃Space on a page, \(preference)")
      env.modals.dismiss()
    }
  }

  /// A key Dew took comes up Dew's whatever is held by then: ⌃ (the override key) or ⌘ let go before the letter. The
  /// page never gets the key-up of a key it never saw go down.
  func testAKeyDewTookComesUpDewsWhenItsModifierIsLetGoFirst() {
    env.settings.settings.overrideModifier = .control
    flags(.control)
    XCTAssertEqual(pipeline.handleKeyDown(controlKey("l"), snapshot: typingInPage), .consume)
    flags([])
    XCTAssertEqual(pipeline.handleKeyUp(up("l"), snapshot: typingInPage), .consume, "⌃ up, then L up")
    XCTAssertEqual(pipeline.handleKeyUp(up("l"), snapshot: typingInPage), .passThrough, "only that one")
    env.modals.dismiss()
    XCTAssertEqual(pipeline.handleKeyDown(down("t", .command), snapshot: page), .consume)
    XCTAssertEqual(pipeline.handleKeyUp(up("t"), snapshot: page), .consume, "⌘ up, then T up")
    env.modals.dismiss()
    context.primaryTabID = context.tabs[0].id
    // Another key's release isn't it.
    XCTAssertEqual(pipeline.handleKeyDown(down("d"), snapshot: page), .consume)
    XCTAssertEqual(pipeline.handleKeyUp(up("j"), snapshot: page), .passThrough)
    // ⌃ let go with L still held: its repeats type in the page's field, so the page gets its release too (a key-down
    // is never left without one).
    flags(.control)
    XCTAssertEqual(pipeline.handleKeyDown(controlKey("l"), snapshot: typingInPage), .consume)
    flags([])
    XCTAssertEqual(pipeline.handleKeyDown(down("l", repeat: true), snapshot: typingInPage), .passThrough)
    XCTAssertEqual(pipeline.handleKeyUp(up("l"), snapshot: typingInPage), .passThrough, "the page saw L go down")
  }

  /// fn as the override key: ⌃J stays the focus key, also with fn held.
  func testControlJStaysTheFocusKeyWithFnAsTheOverrideKey() {
    context.focusedArea = .secondary
    let splitPage = KeyboardFocusSnapshot(window: .main, responder: .webContent(.secondary))
    env.run(.copyLinkMainPage)
    flags([.control, .function])
    XCTAssertEqual(pipeline.handleKeyDown(controlKey("j", [.control, .function]), snapshot: splitPage), .passThrough)
    flags([])
    XCTAssertEqual(context.focusedArea, .primary)
    XCTAssertEqual(env.lastExecutedCommandID, .copyLinkMainPage, "no next page")
  }

  func testHoldChipInFocusModeUnderDewNotInFocus() {
    context.chrome.focusMode = true
    context.chrome.leftPanelShowing = false
    context.chrome.topBarShowing = false
    XCTAssertEqual(toastAfterKeptTwice("d", .command, page)?.shortcutText, "Hold")
    context.primaryTabID = context.tabs[0].id
    XCTAssertTrue(holdingOverrideRuns("d", .command, page, .doneMainPage))
  }

  func testHoldChipTypingInAPagesField() {
    XCTAssertEqual(toastAfterKeptTwice("d", .command, typingInPage)?.shortcutText, "Hold")
    context.primaryTabID = context.tabs[0].id
    XCTAssertTrue(holdingOverrideRuns("d", .command, typingInPage, .doneMainPage), "fn: Dew's ⌘D before the page, in a field too")
  }

  /// A layer-behind shortcut (⌘R; ⌘F, Classic's Chrome page-first keys) goes to the page first even with fn held:
  /// title only.
  func testNoHoldChipForLayerBehindShortcuts() {
    XCTAssertTrue(env.isLayerBehind(.reloadPage))
    let toast = toastAfterKeptTwice("r", .command, page)
    XCTAssertEqual(toast?.title, "\(site(0)) is using ⌘R")
    XCTAssertNil(toast?.shortcutText)
    XCTAssertNil(toast?.shortcut)
    XCTAssertFalse(holdingOverrideRuns("r", .command, page, .reloadPage), "fn: still the page's first")
  }

  /// A Peek: ⌥O (to a mini-window) is Dew's first with fn held; ⌘F (find, layer-behind) stays the page's first.
  func testHoldChipInAPeekOnlyWhereItWorks() {
    classicAlwaysTheWebsite()
    context.popupModalTabID = UUID()
    context.popupModalIsPeek = true
    context.popupModalURL = URL(string: "https://docs.google.com/document/d/1")
    XCTAssertEqual(toastAfterKeptTwice("o", .option, page)?.shortcutText, "Hold")
    XCTAssertTrue(holdingOverrideRuns("o", .option, page, .sendPopupToMiniWindow))
    let find = toastAfterKeptTwice("f", .command, page)
    XCTAssertEqual(find?.title, "docs.google.com is using ⌘F")
    XCTAssertNil(find?.shortcutText)
    XCTAssertFalse(holdingOverrideRuns("f", .command, page, .findInPeek))
  }

  /// "Shortcuts disabled" keeps "Hold fn": holding it runs each of its shortcuts. ⌘Z and a mini-window asking something
  /// show no toast at all.
  func testShortcutsDisabledHoldChipWorksEverywhereItShows() throws {
    classicAlwaysTheWebsite()
    env.settings.settings.enableSingleKeyShortcuts = true
    env.shortcuts.rebuild()
    XCTAssertEqual(toastAfterKeptTwice("d", [], page)?.title, "Shortcuts disabled")
    XCTAssertEqual(context.toasts.last?.shortcutText, "Hold")
    context.primaryTabID = context.tabs[0].id
    XCTAssertTrue(holdingOverrideRuns("d", [], page, .doneMainPage), "a single key")
    // ⌘Z is a classic (layer-behind) key: the page's first, fn or not, and the second pass leaves it to the page under
    // "Always the website". No toast of either kind.
    let undoPair = try XCTUnwrap(env.shortcuts.mapping(for: .app).pairs.first { $0.shortcut == Shortcut("z", .command) })
    let undo = undoPair.id
    XCTAssertTrue(env.isLayerBehind(undo) || undoPair.shortcut.layerBehind, "\(undo), \(env.isLayerBehind(undo)), \(undoPair.shortcut.layerBehind)")
    XCTAssertNil(toastAfterKeptTwice("z", .command, page), "⌘Z outside a field")
    XCTAssertFalse(holdingOverrideRuns("z", .command, page, undo))

    env.setMappingMode(.modern)
    env.settings.settings.shortcutPreference = .preferWebsiteInFocusMode
    context.chrome.focusMode = true
    context.chrome.leftPanelShowing = false
    context.chrome.topBarShowing = false
    context.primaryTabID = context.tabs[0].id
    XCTAssertEqual(toastAfterKeptTwice("o", .option, page)?.title, "Shortcuts disabled")
    XCTAssertEqual(context.toasts.last?.shortcutText, "Hold")
    context.primaryTabID = context.tabs[0].id
    XCTAssertTrue(holdingOverrideRuns("o", .option, page, .toggleMainPagePopOut), "⌥O in Focus mode")

    context.chrome.focusMode = false
    let mini = context.tabs[1].id
    context.promptingMiniWindowTabID = mini
    let asking = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .webContent(.primary), editableFocused: false)
    XCTAssertNil(toastAfterKeptTwice("d", .command, asking), "a mini-window asking something: no toast")
    XCTAssertFalse(holdingOverrideRuns("d", .command, asking, .doneMainPage))
  }

  /// A slow page: its answer to the first press (passing it on) comes after the second press's key-up. The toast shown
  /// then is taken back when Dew runs the command.
  func testASlowPagePassingTheKeyOnTakesTheToastBack() {
    classicAlwaysTheWebsite()
    pressKeptTwice("k", commandShift, page)
    XCTAssertEqual(context.toasts.count, 1)
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(down("k", commandShift), snapshot: page))
    XCTAssertTrue(context.toasts.isEmpty, "\(context.toasts.map(\.title))")
    XCTAssertEqual(env.lastExecutedCommandID, .lazySearchCommands)
    env.modals.dismiss()
    // It wasn't shown after all: the page really keeping it later that day still gets it.
    context.primaryTabID = context.tabs[0].id
    _ = press("k", commandShift, page)  // its key-up is the one the late second pass swallows
    pressKeptTwice("k", commandShift, page)
    XCTAssertEqual(context.toasts.count, 1)
  }

  /// Focus mode under "Dew (not in Focus)": a ⌘ shortcut Dew runs after the page gets the new toast; ⌥O and single keys
  /// aren't checked after the page there, so their shortcuts really are off: "Shortcuts disabled", as before.
  func testFocusModeNamesTheSiteOnlyForShortcutsDewChecksAfterThePage() {
    context.chrome.focusMode = true
    context.chrome.leftPanelShowing = false
    context.chrome.topBarShowing = false
    pressKeptTwice("d", .command, page)
    XCTAssertEqual(context.toasts.map(\.title), ["\(site(0)) is using ⌘D"])
    pressKeptTwice("o", .option, page)
    XCTAssertEqual(context.toasts.last?.title, "Shortcuts disabled")
  }

  /// "Always the website" with single keys on: D isn't run after the page, so "Shortcuts disabled".
  func testSingleKeysUnderAlwaysTheWebsiteKeepShortcutsDisabled() {
    classicAlwaysTheWebsite()
    env.settings.settings.enableSingleKeyShortcuts = true
    env.shortcuts.rebuild()
    pressKeptTwice("d", [], page)
    XCTAssertEqual(context.toasts.map(\.title), ["Shortcuts disabled"])
  }

  /// Typing in a page's field: Dew runs ⌘ shortcuts after the page, so one it keeps gets the new toast (before, nothing);
  /// ⌥ ones aren't run there, and nothing shows for them, as before.
  func testTypingInAFieldNamesTheSiteForCommandShortcutsOnly() {
    pressKeptTwice("d", .command, typingInPage)
    XCTAssertEqual(context.toasts.map(\.title), ["\(site(0)) is using ⌘D"])
    pressKeptTwice("o", .option, typingInPage)
    XCTAssertEqual(context.toasts.count, 1)
  }

  func testAlwaysDewNamesNothing() {
    env.settings.settings.shortcutPreference = .preferDew
    pressKeptTwice("d", .command, typingInPage)
    XCTAssertTrue(context.toasts.isEmpty)
  }

  /// ⌘Z in a field is the Edit menu's: never named.
  func testEditMenuKeysAreNeverNamed() {
    pressKeptTwice("z", .command, typingInPage)
    XCTAssertTrue(context.toasts.isEmpty)
  }

  /// Neither the "If shortcuts conflict…" preference, Focus mode nor the override key changes a reserved shortcut.
  func testClassicReservedShortcutsIgnoreThePreferenceFocusModeAndOverrideKey() {
    env.setMappingMode(.classic)
    env.settings.settings.shortcutPreference = .preferWebsite
    context.chrome.focusMode = true
    XCTAssertEqual(press("w", .command, page).down, .consume)
    XCTAssertEqual(closedTabs(), 1)
    context.primaryTabID = context.tabs[0].id
    env.settings.settings.overrideModifier = .control
    flags(.control)
    XCTAssertTrue(env.keyboard.overrideMode)
    XCTAssertEqual(pipeline.handleKeyDown(event(.keyDown, keyCode: 48, characters: "\t", flags: .control), snapshot: typingInPage), .consume)
    XCTAssertTrue(env.recentPages.isOpen, "⌃Tab opens the recent pages switcher")
    env.recentPages.cancel()
  }

  /// Dew's own fields and modals keep their keys: no reserved shortcut over them.
  func testClassicReservedShortcutsLeaveDewFieldsAndModalsAlone() {
    env.setMappingMode(.classic)
    let field = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: false, isEmpty: false))
    XCTAssertEqual(press("w", .command, field).down, .passThrough)
    XCTAssertEqual(press("t", .command, KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: true, isEmpty: false))).down, .passThrough)
    env.presentLazySearch()
    XCTAssertEqual(press("w", .command, typingInPage).down, .passThrough, "a modal is up")
    XCTAssertEqual(closedTabs(), 0)
    XCTAssertFalse(context.log.contains("newPage(side:false)"))
  }

  /// A Lazy Search bar's field: the quick search's own ⌘ key (⌘J in both styles) closes the plain bar, and
  /// makes another (history) the plain one; held, it acts once. Space and / type in the field.
  func testTheQuickSearchsKeyClosesItsBarFromItsField() {
    let field = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: true, isEmpty: false))
    for (mode, key) in [(ShortcutMappingMode.classic, (Character("j"), NSEvent.ModifierFlags.command)), (.modern, ("j", .command))] {
      env.setMappingMode(mode)
      env.modals.present(.lazySearch(LazySearchRequest()))
      XCTAssertEqual(press(key.0, key.1, field).down, .consume, "\(mode)")
      XCTAssertNil(env.modals.modal, "\(mode): the plain bar closes")
      env.modals.present(.lazySearch(LazySearchRequest(filter: .history)))
      XCTAssertEqual(press(key.0, key.1, field).down, .consume, "\(mode): over history")
      XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest()), "\(mode): history becomes the plain bar")
      XCTAssertEqual(pipeline.handleKeyDown(down(key.0, key.1, repeat: true), snapshot: field), .consume, "\(mode): held")
      XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest()), "\(mode): a repeat changes nothing")
      XCTAssertEqual(press(" ", [], field).down, .passThrough, "\(mode): Space types in the field")
      XCTAssertEqual(press("/", [], field).down, .passThrough, "\(mode): / types in the field")
      XCTAssertNotNil(env.modals.modal, "\(mode): still open")
      env.modals.dismiss()
    }
  }

  /// The New Page's own field is its page's: ⌘T, ⇧⌘T, ⌘L and ⌘W with the caret in it run Dew's shortcuts, in both
  /// styles, as a page's field passes them on (⌘L: the field is the page's address field, its text selected); the Edit
  /// menu's keys stay the field's (a floating bar's field keeps all, above). The Side Page's New Page's field acts on that
  /// page and pane, never main's page: the native field has the keyboard (`.app`), not a pane.
  func testTheNewPagesOwnFieldRunsCommandShortcutsAsAPageFieldDoes() {
    let field = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: true, isEmpty: false))
    for mode in [ShortcutMappingMode.classic, .modern] {
      env.setMappingMode(mode)
      env.modals.dismiss()
      env.run(.newPage, keyboardShortcut: true)
      guard case .lazySearch(let request)? = env.modals.modal, let page = request.newPageID else { return XCTFail("\(mode): no own search") }
      let model = LazySearchModel(env: env, request: request)
      env.currentLazySearchModel = { model }
      XCTAssertEqual(press("a", .command, field).down, .passThrough, "\(mode): ⌘A selects the field's text")
      if mode == .classic {
        let emptyField = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: true, isEmpty: true))
        XCTAssertEqual(press(" ", [], emptyField).down, .passThrough, "\(mode): Space is typed in its empty field")
        XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal), "\(mode)")
      }
      XCTAssertEqual(press("j", .command, field).down, .consume, "\(mode): the quick search's key")
      if mode == .modern {
        // Modern: its own search's key, never a second bar: it leaves the field, and again brings it back. Space on its
        // empty field leaves it too (typed while there's text), the page kept here where there's a page to go back to.
        XCTAssertNil(env.modals.modal, "\(mode): ⌘J leaves the New Page's own search")
        XCTAssertEqual(context.primaryTabID, page, "\(mode): the New Page stays")
        XCTAssertEqual(press("j", .command, appChrome).down, .consume, "\(mode): ⌘J again")
        XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal), "\(mode): its own search is back")
        XCTAssertEqual(press(" ", [], field).down, .passThrough, "\(mode): Space typed after text")
        XCTAssertNotNil(env.modals.modal)
        let emptyField = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: true, isEmpty: true))
        XCTAssertEqual(press(" ", [], emptyField).down, .consume, "\(mode): Space on the empty field")
        XCTAssertNil(env.modals.modal, "\(mode): Space on the empty field leaves it, as Esc does")
        XCTAssertEqual(context.primaryTabID, page, "\(mode): the New Page stays")
        XCTAssertEqual(press(" ", [], appChrome).down, .consume, "\(mode): Space, left")
        XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal), "\(mode): Space brings it back")
      } else {
        // Classic: its own search's key too, never a bar over it, and it stays in the field: the caret where it was.
        XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal), "\(mode): ⌘J stays in the New Page's own search")
        XCTAssertFalse(env.floatingLazySearchShown, "\(mode): no quick search over the New Page")
        XCTAssertEqual(model.fieldCaretRequests, 1, "\(mode): the caret kept in the field")
      }
      XCTAssertEqual(press("l", .command, field).down, .consume, "\(mode): ⌘L")
      XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal), "\(mode): ⌘L: the New Page's field is its address field")
      XCTAssertEqual(model.fieldFocusRequests, 1, "\(mode): its text selected")
      // ⌃Tab and ⌃⇧Tab step through Recent Pages from its field, empty or not, as from a page's field being typed in.
      let emptyOwnField = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: true, isEmpty: true))
      for snapshot in [field, emptyOwnField] {
        for flags: NSEvent.ModifierFlags in [.control, [.control, .shift]] {
          XCTAssertEqual(pipeline.handleKeyDown(event(.keyDown, keyCode: 48, characters: "\t", flags: flags), snapshot: snapshot),
                         .consume, "\(mode) \(flags)")
          XCTAssertTrue(env.recentPages.isOpen, "\(mode) \(flags): the recent pages switcher")
          env.recentPages.cancel()
          XCTAssertTrue(env.openEmbeddedNewPageSearch(inSide: false), "\(mode): its own search back")
        }
      }
      // ⌘↓ / ⌘↑ (and Classic's ⌃1…⌃9) switch workspaces from an empty New Page field only when workspace-switch New Page is on.
      let stepMods: NSEvent.ModifierFlags = mode == .modern ? .command : [.command, .control]
      let emptyFieldForStep = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: true, isEmpty: true))
      context.clearLog()
      XCTAssertEqual(pipeline.handleKeyDown(arrowDown(KeyCode.downArrow, stepMods), snapshot: emptyFieldForStep), .passThrough,
                     "\(mode): default Last visited keeps arrow with the field")
      XCTAssertFalse(context.log.contains("goToNextWorkspace"), "\(mode)")
      if mode == .classic {
        XCTAssertEqual(press("2", .control, emptyFieldForStep).down, .passThrough,
                       "\(mode): default Last visited keeps ⌃2 with the field")
      }
      context.workspaceSwitchLanding = .newPage
      context.clearLog()
      XCTAssertEqual(pipeline.handleKeyDown(arrowDown(KeyCode.downArrow, stepMods), snapshot: emptyFieldForStep), .consume,
                     "\(mode): next workspace from empty New Page field")
      XCTAssertTrue(context.log.contains("goToNextWorkspace"), "\(mode)")
      XCTAssertEqual(context.lastWorkspaceSwitchOpensNewPage, true, "\(mode): user shortcut opens New Page")
      if mode == .classic {
        let beforeWorkspace = context.currentWorkspaceID
        context.clearLog()
        XCTAssertEqual(press("2", .control, emptyFieldForStep).down, .consume,
                       "\(mode): ⌃2 switches workspaces from empty New Page field")
        XCTAssertEqual(env.lastExecutedCommandID, .goToWorkspace(1), "\(mode)")
        XCTAssertEqual(context.lastWorkspaceSwitchOpensNewPage, true, "\(mode)")
        context.currentWorkspaceID = beforeWorkspace
        context.clearLog()
        XCTAssertEqual(press("2", .control, field).down, .passThrough,
                       "\(mode): ⌃2 stays with field when text is typed")
      }
      context.clearLog()
      XCTAssertEqual(pipeline.handleKeyDown(arrowDown(KeyCode.downArrow, stepMods), snapshot: field), .passThrough,
                     "\(mode): arrow stays with field when text is typed")
      XCTAssertFalse(context.log.contains("goToNextWorkspace"), "\(mode)")
      // Automation (`dew run`, AppleScript) passes `source: .agent` and opts out of landing on a New Page.
      env.run(.nextWorkspace, source: .agent)
      XCTAssertEqual(context.lastWorkspaceSwitchOpensNewPage, false, "\(mode): automated nextWorkspace opts out")
      env.run(.previousWorkspace, source: .agent)
      XCTAssertEqual(context.lastWorkspaceSwitchOpensNewPage, false, "\(mode): automated previousWorkspace opts out")
      let beforeAgentJump = context.currentWorkspaceID
      env.run(.goToWorkspace(1), source: .agent)
      XCTAssertEqual(context.lastWorkspaceSwitchOpensNewPage, false, "\(mode): automated goToWorkspace opts out")
      context.currentWorkspaceID = beforeAgentJump
      // Simulated shortcut input (`dew ui key cmd+2`) runs under `AgentInput.handling(byAgent: true)` and also opts out.
      AgentInput.handling(byAgent: true) {
        let mods: NSEvent.ModifierFlags = mode == .modern ? .command : .control
        XCTAssertEqual(press("2", mods, emptyFieldForStep).down, .consume, "\(mode): simulated workspace jump")
      }
      XCTAssertEqual(context.lastWorkspaceSwitchOpensNewPage, false, "\(mode): AgentInput shortcut opts out")
      context.currentWorkspaceID = beforeAgentJump
      context.workspaceSwitchLanding = .lastVisited
      env.currentLazySearchModel = { nil }
      XCTAssertEqual(press("t", .command, field).down, .consume, "\(mode): ⌘T")
      XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal), "\(mode): empty, ⌘T keeps the New Page and its search")
      XCTAssertFalse(context.log.contains("closeTab(\(page))"), "\(mode)")
      let next = context.primaryTabID!
      context.clearLog()
      XCTAssertEqual(press("w", .command, field).down, .consume, "\(mode): ⌘W")
      XCTAssertTrue(context.log.contains("closeTab(\(next))"), "\(mode): done with the New Page")
      XCTAssertNil(env.modals.modal, "\(mode): its search went with it")
      context.primaryTabID = context.tabs[0].id
      // The Side Page's New Page beside main's loaded page.
      let main = context.primaryTabID!
      env.run(.newPageInSide, keyboardShortcut: true)
      guard case .lazySearch(let sideRequest)? = env.modals.modal, let side = sideRequest.newPageID, side == context.secondaryTabID
      else { return XCTFail("\(mode): no Side own search") }
      let sideModel = LazySearchModel(env: env, request: sideRequest)
      env.currentLazySearchModel = { sideModel }
      context.focusedArea = .app
      XCTAssertEqual(press("l", .command, field).down, .consume, "\(mode): Side ⌘L")
      XCTAssertEqual(env.modals.modal, .lazySearch(sideRequest), "\(mode): Side ⌘L: its own field, not main's address bar")
      XCTAssertEqual(sideModel.fieldFocusRequests, 1, "\(mode): Side ⌘L: its text selected")
      sideModel.searchText = "doc"
      XCTAssertEqual(press("t", .command, field).down, .consume, "\(mode): Side ⌘T")
      XCTAssertEqual(env.modals.modal, .lazySearch(sideRequest), "\(mode): Side ⌘T with words: kept")
      XCTAssertEqual(sideModel.fieldFocusRequests, 2, "\(mode): Side ⌘T with words: its text selected")
      context.clearLog()
      XCTAssertEqual(press("w", .command, field).down, .consume, "\(mode): Side ⌘W")
      XCTAssertTrue(context.log.contains("closeTab(\(side))"), "\(mode): Side ⌘W is done with the Side New Page")
      XCTAssertFalse(context.log.contains("closeTab(\(main))"), "\(mode): never main's page")
      XCTAssertEqual(context.primaryTabID, main, "\(mode)")
      XCTAssertEqual(context.focusedArea, .app, "\(mode): the field's pane only for that run")
      env.currentLazySearchModel = { nil }
      env.modals.dismiss()
      context.focusedArea = .primary
    }
  }

  /// A floating Lazy Search bar (the quick search, incognito's ⌘T) with its field typing: a page's number goes to that
  /// page and the bar goes, as from a page's field (the New Page's own search runs them as its page's, above). A digit
  /// without ⌘ is typed.
  func testAPagesNumberOverAFloatingBarGoesToThePageAndTheBarGoes() {
    env.setMappingMode(.classic)
    let field = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: true, isEmpty: false))
    let pages = context.visiblePageIDs(inWorkspace: context.currentWorkspaceID!, side: false)
    XCTAssertGreaterThan(pages.count, 2)
    env.modals.present(.lazySearch(LazySearchRequest()))
    XCTAssertTrue(env.floatingLazySearchShown)
    XCTAssertEqual(press("3", .command, field).down, .consume)
    XCTAssertNil(env.modals.modal, "the bar goes")
    XCTAssertEqual(context.primaryTabID, pages[2], "⌘3: the third page")
    env.modals.present(.lazySearch(LazySearchRequest()))
    XCTAssertEqual(press("3", [], field).down, .passThrough, "3 is typed")
    XCTAssertNotNil(env.modals.modal)
    // Opened from a mini-window: going to a page is an action, not a cancel, so the keyboard stays in the browser window.
    let mini = UUID()
    env.modals.dismiss()
    context.miniWindowTabID = mini
    env.modals.present(.lazySearch(LazySearchRequest()))
    context.clearLog()
    XCTAssertEqual(press("2", .command, field).down, .consume)
    XCTAssertEqual(context.primaryTabID, pages[1], "⌘2: the second page")
    XCTAssertFalse(context.log.contains("returnToMiniWindow(\(mini))"), "the mini-window doesn't take the keyboard back")
    context.miniWindowTabID = nil
    env.modals.dismiss()
  }

  /// Split screen: the New Page's own search in main, the keyboard in the Side Page's page. Esc and Dew's keys there are
  /// that page's: the search goes (its words kept for the New Page), nothing is cleared or given up.
  func testTheNewPagesOwnSearchLeavesTheOtherPanesKeysToIt() {
    env.setMappingMode(.modern)
    env.run(.newPage, keyboardShortcut: true)
    let newPage = context.primaryTabID!
    guard case .lazySearch(let request)? = env.modals.modal else { return XCTFail("no own search") }
    let model = LazySearchModel(env: env, request: request)
    env.currentLazySearchModel = { model }
    model.searchText = "git"
    let docs = TabSummary(workspaceID: context.currentWorkspaceID, title: "Docs", url: URL(string: "https://docs.dev"), isInSideView: true)
    context.tabs.append(docs)
    context.secondaryTabID = docs.id
    context.focusedArea = .secondary
    let side = KeyboardFocusSnapshot(window: .main, responder: .webContent(.secondary), editableFocused: false)
    _ = pipeline.handleKeyDown(escape(at: time + 1), snapshot: side)
    XCTAssertEqual(model.searchText, "git", "Esc isn't the New Page's")
    XCTAssertNil(env.modals.modal, "its search went: nothing over the page with the keyboard")
    XCTAssertEqual(env.strictMappingState(side), .app, "Dew's keys work there")
    XCTAssertFalse(context.log.contains("closeTab(\(newPage))"))
    XCTAssertEqual(context.primaryTabID, newPage)
  }

  /// The find bar's field is typed in like a page's field, not like Dew's own fields (above): Chrome's reserved keys run
  /// before it and a ⌘ key it leaves alone runs Dew's shortcut, as in Chrome's find bar, under both
  /// mappings (Classic's are Classic v1's). Typing, the keys it moves and deletes with (⌘←, ⌘⌫) and the Edit menu's stay the field's.
  func testTheFindFieldRunsCommandShortcutsAsAPageFieldDoes() {
    let findField = KeyboardFocusSnapshot(window: .main, responder: .findField)
    /// As `KeyboardMonitor` has it: the pipeline first, then (the menus declining) the field's pass.
    func typed(_ key: KeyEvent) -> Bool {
      pipeline.handleKeyDown(key, snapshot: findField) != .passThrough || pipeline.handleFindFieldKeyDown(key, snapshot: findField)
    }
    for mode in [ShortcutMappingMode.modern, .classic] {
      env.setMappingMode(mode)
      let primary = context.primaryTabID
      XCTAssertTrue(typed(down("w", .command)), "⌘W (\(mode))")
      XCTAssertEqual(closedTabs(), 1, "⌘W is done with the page (\(mode))")
      context.primaryTabID = primary
      context.clearLog()
      XCTAssertTrue(typed(down("t", .command)), "⌘T (\(mode))")
      XCTAssertTrue(context.log.contains("newPage(side:false)"), "⌘T opens a page (\(mode))")
      XCTAssertTrue(typed(down("l", .command)), "⌘L (\(mode))")
      XCTAssertEqual(env.lastExecutedCommandID, .editActivePageLink, "\(mode)")
      env.modals.dismiss()

      context.clearLog()
      for key in [down("w"), down("d"), down("w", .shift), down("w", .option)] {
        XCTAssertFalse(typed(key), "\(key.characters ?? "") is typed (\(mode))")
      }
      let commandLeft = arrowDown(KeyCode.leftArrow, .command)
      XCTAssertFalse(typed(commandLeft), "⌘← moves to the field's start (\(mode))")
      XCTAssertFalse(typed(event(.keyDown, keyCode: 51, characters: "\u{7F}", flags: .command)), "⌘⌫ deletes in the field (\(mode))")
      for character: Character in ["z", "a", "c", "v", "x"] {
        XCTAssertFalse(typed(down(character, .command)), "⌘\(character) is the Edit menu's, for the field (\(mode))")
      }
      XCTAssertEqual(env.lastExecutedCommandID, .editActivePageLink, "nothing ran since ⌘L (\(mode))")
      XCTAssertEqual(closedTabs(), 0, "\(mode)")
      // ⇧⌘W closes the window, as from a page's field (Classic v1's Classic runs it before the field, reserved).
      XCTAssertTrue(typed(down("w", [.command, .shift])), "⇧⌘W (\(mode))")
      XCTAssertTrue(context.log.contains("closeWindow"), "⇧⌘W closes the window (\(mode))")
    }
  }

  /// Chrome's other next / previous page keys: ⌘⌥→ / ⌘⌥← and ⌃PgDn / ⌃PgUp, Classic only.
  func testChromesOtherNextAndPreviousPageKeys() {
    let keys: [(event: () -> KeyEvent, next: Bool)] = [
      ({ self.arrowDown(KeyCode.rightArrow, [.command, .option]) }, true), ({ self.arrowDown(KeyCode.leftArrow, [.command, .option]) }, false),
      ({ self.controlPage(121) }, true), ({ self.controlPage(116) }, false),
    ]
    for key in keys {
      XCTAssertEqual(pipeline.handleKeyDown(key.event(), snapshot: page), .passThrough, "Modern: not a shortcut")
      XCTAssertFalse(pipeline.handleUnconsumedKeyDown(key.event(), snapshot: page))
    }
    XCTAssertFalse(context.log.contains { $0.hasPrefix("goToNextTab") || $0.hasPrefix("goToPreviousTab") })
    env.setMappingMode(.classic)
    for key in keys {
      XCTAssertEqual(pipeline.handleKeyDown(key.event(), snapshot: typingInPage), .consume)
      XCTAssertEqual(context.log.last, key.next ? "goToNextTab(primary:true)" : "goToPreviousTab(primary:true)")
    }
    // ⌃ as the override key: Page Up / Down events carry fn, like arrows.
    env.settings.settings.overrideModifier = .control
    for key in keys {
      let logged = context.log.count
      XCTAssertEqual(pipeline.handleKeyDown(key.event(), snapshot: typingInPage), .consume, "⌃ override")
      XCTAssertGreaterThan(context.log.count, logged, "⌃ override")
      XCTAssertEqual(context.log.last, key.next ? "goToNextTab(primary:true)" : "goToPreviousTab(primary:true)", "⌃ override")
    }
  }

  /// With a layout table, Chrome's page-first key counts as the table converts it (a custom table moving ⌘, to the key
  /// typing "d"): it waits for the page instead of running ⌘D Done.
  func testClassicPageFirstKeyUnderALayoutTableWaitsForThePage() {
    env.setMappingMode(.classic)
    env.shortcuts.customLayoutTables = [KeyboardLayoutTable(layoutKeys: "always", map: [(from: ",", to: "x")])]
    env.shortcuts.rebuild()
    let x = event(.keyDown, keyCode: USKeyLayout.keyCode(for: "x")!, characters: "d", flags: .command)
    XCTAssertEqual(pipeline.handleKeyDown(x, snapshot: page), .passThrough)
    XCTAssertNotEqual(env.lastExecutedCommandID, .savePage)
    XCTAssertNotEqual(env.lastExecutedCommandID, .doneMainPage)
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(x, snapshot: page))
    XCTAssertEqual(env.lastExecutedCommandID, .accountPreferences)
  }

  func testRemappedToggleFocusAndClassicV1SplitPageWorkspaceKeys() {
    // Remapping toggleFocus moves it off ⌘; and onto the new key.
    context.secondaryTabID = context.tabs[1].id
    context.chrome.rightPanelShowing = true
    env.shortcuts.setShortcuts([Shortcut(";", [.command, .option])], for: .toggleFocus)
    XCTAssertEqual(pipeline.handleKeyDown(down(";", .command), snapshot: page), .passThrough)
    XCTAssertEqual(context.focusedArea, .primary, "old ⌘; no longer toggles focus")
    XCTAssertEqual(pipeline.handleKeyDown(down(";", [.command, .option]), snapshot: page), .consume)
    XCTAssertEqual(context.focusedArea, .secondary, "remapped key toggles focus")
    env.shortcuts.resetAll()

    // Classic v1 split, page, workspace and Dew tool shortcuts.
    classicAlwaysTheWebsite()
    // Sidebar (⌘S) and split-view (⌘\) are global panel toggles: they run before the page.
    XCTAssertEqual(pipeline.handleKeyDown(down("s", .command), snapshot: page), .consume)
    XCTAssertEqual(env.lastExecutedCommandID, .toggleLeftPanel)
    XCTAssertEqual(pipeline.handleKeyDown(down("\\", .command), snapshot: page), .consume)
    XCTAssertEqual(env.lastExecutedCommandID, .toggleRightPanel)

    let expected: [(KeyEvent, CommandID)] = [
      (down("t", [.command, .option]), .newPageInSide),
      (arrowDown(KeyCode.leftArrow, .command), .goBackInActive),
      (arrowDown(KeyCode.rightArrow, .command), .goForwardInActive),
      (arrowDown(KeyCode.rightArrow, [.control, .shift]), .sendToSideView),
      (arrowDown(KeyCode.leftArrow, [.control, .shift]), .sendToMainView),
      (arrowDown(KeyCode.upArrow, [.command, .control]), .previousWorkspace),
      (arrowDown(KeyCode.downArrow, [.command, .control]), .nextWorkspace),
      (down("1", .command), .goToPage(0)),
      (down("9", .command), .goToPage(8)),
      (down("1", .control), .goToWorkspace(0)),
      (down("l", [.command, .option]), .togglePinPage),
      (down("g", [.command, .option]), .newFolder),
    ]
    for (keyEvent, command) in expected {
      env.modals.dismiss()
      XCTAssertEqual(pipeline.handleKeyDown(keyEvent, snapshot: page), .passThrough, "\(command.rawValue) waits for the page")
      XCTAssertTrue(pipeline.handleUnconsumedKeyDown(keyEvent, snapshot: page), "\(command.rawValue) runs on second pass")
      XCTAssertEqual(env.lastExecutedCommandID, command)
    }

    // Single-key layer-behind shortcuts (⇧>) must stay off in second pass when single keys are disabled.
    let greaterThan = event(.keyDown, keyCode: 47, characters: ">", flags: .shift)
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(greaterThan, snapshot: page), "⇧> blocked when single keys are off")

    // In Classic with single keys off, ⌘W closes ordinary (non-Peek) popups; Modern leaves non-Peek popups unchanged.
    context.clearLog()
    context.popupModalTabID = UUID()
    context.popupModalIsPeek = false
    XCTAssertEqual(pipeline.handleKeyDown(down("w", .command), snapshot: appChrome), .consume)
    XCTAssertTrue(context.log.contains("handlePopup(close)"), "⌘W closes a non-Peek popup in Classic")
    env.setMappingMode(.modern)
    context.clearLog()
    XCTAssertEqual(pipeline.handleKeyDown(down("w", .command), snapshot: appChrome), .consume)
    XCTAssertFalse(context.log.contains("handlePopup(close)"), "Modern leaves ⌘W Peek-only")
    context.popupModalTabID = nil

    // Remapping a favorite away from its ⌥+place digit excludes it from ⌥ badge places and stops ⌥1 from launching it.
    context.favoriteIDs = [UUID(), UUID()]
    env.shortcuts.setShortcuts([Shortcut("1", [.option, .command])], for: .goToFavorite(0))
    XCTAssertFalse(env.favoriteShortcutPlaces().contains(0), "remapped modifier excludes applet from ⌥ badges")
    env.shortcuts.setShortcuts([Shortcut("7", .option)], for: .goToFavorite(0))
    XCTAssertFalse(env.favoriteShortcutPlaces().contains(0), "remapped digit excludes applet from its place badge")
    env.shortcuts.setShortcuts([Shortcut("1", [.option, .command])], for: .goToFavorite(0))
    env.keyboard.favoriteBadgePlaces = [0, 1]
    XCTAssertEqual(pipeline.handleKeyDown(event(.keyDown, keyCode: 18, characters: "1", flags: .option), snapshot: typingInPage), .passThrough)
    XCTAssertNil(context.activeFavoriteID, "⌥1 no longer launches remapped applet 0")
  }

  /// A held ⌘T opens one page (Chrome drops the repeats); a held ⌃Tab keeps going.
  func testHeldNewPageShortcutDoesNotRepeat() {
    env.setMappingMode(.classic)
    XCTAssertEqual(pipeline.handleKeyDown(down("t", .command), snapshot: page), .consume)
    env.modals.dismiss()
    XCTAssertEqual(pipeline.handleKeyDown(down("t", .command, repeat: true), snapshot: page), .consume, "the repeat doesn't reach the page either")
    XCTAssertEqual(context.log.filter { $0 == "newPage(side:false)" }.count, 1)
    XCTAssertEqual(pipeline.handleKeyDown(controlPage(121), snapshot: page), .consume)
    XCTAssertEqual(pipeline.handleKeyDown(controlPage(121, repeat: true), snapshot: page), .consume)
    XCTAssertEqual(context.log.filter { $0 == "goToNextTab(primary:true)" }.count, 2)
  }

  /// A held ⌘W on an empty workspace doesn't close its window (another one open): the key's repeat reaches the command.
  func testHeldDoneShortcutOnAnEmptyWorkspaceClosesTheWindowOnlyOnAFreshPress() {
    context.tabs.removeAll { $0.workspaceID == context.currentWorkspaceID }
    context.primaryTabID = nil
    context.focusedArea = .app  // no page: the window has the keys
    context.hasOtherBrowserWindow = true
    for (mode, closed) in [(ShortcutMappingMode.modern, 1), (.classic, 2)] {
      env.setMappingMode(mode)
      env.modals.dismiss()
      XCTAssertEqual(pipeline.handleKeyDown(down("w", .command, repeat: true), snapshot: appChrome), .consume)
      XCTAssertEqual(context.log.filter { $0 == "closeWindow" }.count, closed - 1, "\(mode): the repeat")
      _ = pipeline.handleKeyUp(up("w", .command), snapshot: appChrome)
      XCTAssertEqual(pipeline.handleKeyDown(down("w", .command), snapshot: appChrome), .consume)
      XCTAssertEqual(context.log.filter { $0 == "closeWindow" }.count, closed, "\(mode): a fresh press")
      _ = pipeline.handleKeyUp(up("w", .command), snapshot: appChrome)
    }
  }

  /// Chrome's other shortcuts go to the page first, then to Dew if the page didn't handle them; Modern still zooms
  /// before the page.
  func testClassicPageFirstShortcutsWaitForThePage() {
    let cmdEquals = down("=", .command)
    XCTAssertEqual(pipeline.handleKeyDown(cmdEquals, snapshot: page), .consume, "Modern: Dew first, as before")
    env.setMappingMode(.classic)
    for (key, ran) in [("=", "zoom(zoomIn)"), ("-", "zoom(zoomOut)"), ("0", "zoom(reset)")] as [(Character, String)] {
      let before = context.log.filter { $0 == ran }.count
      let event = down(key, .command)
      XCTAssertEqual(pipeline.handleKeyDown(event, snapshot: page), .passThrough, "⌘\(key): the page has it first")
      XCTAssertEqual(context.log.filter { $0 == ran }.count, before)
      XCTAssertTrue(pipeline.handleUnconsumedKeyDown(event, snapshot: page), "⌘\(key): the page left it")
      XCTAssertEqual(context.log.filter { $0 == ran }.count, before + 1)
    }
    let cmdY = down("y", .command)
    XCTAssertEqual(pipeline.handleKeyDown(cmdY, snapshot: page), .passThrough)
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(cmdY, snapshot: page))
    XCTAssertNotNil(env.modals.modal, "⌘Y opened the history")
    env.modals.dismiss()
    let cmdL = down("l", .command)
    XCTAssertEqual(pipeline.handleKeyDown(cmdL, snapshot: typingInPage), .passThrough)
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(cmdL, snapshot: typingInPage))
    XCTAssertNotNil(env.modals.modal, "⌘L: edit the page's link")
  }

  /// ⌘W in a mini-window's page is reserved too: it marks that page done while one of its fields is typed in.
  func testClassicCommandWInAMiniWindowPageWhileTyping() {
    env.setMappingMode(.classic)
    let mini = context.tabs[2].id
    context.miniWindowTabID = mini
    let snapshot = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .webContent(.primary), editableFocused: true)
    XCTAssertEqual(pipeline.handleKeyDown(down("w", .command), snapshot: snapshot), .consume)
    XCTAssertEqual(context.log.filter { $0.hasPrefix("closeTab") }, ["closeTab(\(mini))"])
  }

  // MARK: Windows, popups, mini-windows

  func testCommandWClosesNonMainWindows() {
    let devTools = KeyboardFocusSnapshot(window: .other(htmlFullscreenTabID: nil), responder: .devTools)
    XCTAssertEqual(pipeline.handleKeyDown(down("w", .command), snapshot: devTools), .consumeAndCloseKeyWindow)
    XCTAssertEqual(pipeline.handleKeyDown(down("d"), snapshot: devTools), .passThrough)
    // ⌃Tab switches pages only from DevTools docked beside the page: in its own window it stays DevTools'.
    XCTAssertEqual(pipeline.handleKeyDown(event(.keyDown, keyCode: 48, characters: "\t", flags: .control), snapshot: devTools), .passThrough)
    XCTAssertFalse(env.recentPages.isOpen, "no recent pages switcher from DevTools in its own window")
  }

  /// In DevTools docked beside the page, Dew runs its ⌥⌘I and ⌥⌘J (passed on, they'd reach the page's window, where the
  /// engine runs no Chrome command, so ⌥⌘I wouldn't close it), the keys that run before a page's typing (Classic's
  /// Chrome-reserved ones, ⌃PgDn among them; Modern's few) and ⌘Q's hold-to-quit. Every other key is DevTools' first.
  func testDevToolsDockedBesideThePageKeepsItsOwnKeysForDew() throws {
    let docked = KeyboardFocusSnapshot(window: .main, responder: .devTools)
    let page = try XCTUnwrap(context.primaryTabID)
    XCTAssertEqual(pipeline.handleKeyDown(down("i", [.command, .option]), snapshot: docked), .consume)
    XCTAssertEqual(context.log.last, "showDevTools(\(page))")
    XCTAssertEqual(pipeline.handleKeyDown(down("j", [.command, .option]), snapshot: docked), .consume)
    XCTAssertEqual(context.log.last, "showDevToolsConsole(\(page))")
    XCTAssertEqual(pipeline.handleKeyDown(down("d"), snapshot: docked), .passThrough, "typing is DevTools'")
    XCTAssertEqual(pipeline.handleKeyDown(down("l", .command), snapshot: docked), .passThrough, "its other ⌘ keys too")
    // ⌃Tab and ⌃⇧Tab step through Recent Pages from it, as from a page being typed in, in both styles.
    let mode = env.settings.settings.shortcutMappingMode
    for style in [ShortcutMappingMode.modern, .classic] {
      env.setMappingMode(style)
      for flags: NSEvent.ModifierFlags in [.control, [.control, .shift]] {
        XCTAssertEqual(pipeline.handleKeyDown(event(.keyDown, keyCode: 48, characters: "\t", flags: flags), snapshot: docked), .consume,
                       "\(style) \(flags)")
        XCTAssertTrue(env.recentPages.isOpen, "\(style) \(flags): the recent pages switcher")
        env.recentPages.cancel()
      }
      // The other keys a page's typing doesn't keep either: Classic's ⌃PgDn (Chrome's next tab); Modern has none on it.
      let controlPageDown = event(.keyDown, keyCode: 121, characters: "\u{F72D}", flags: [.control, .function])
      if style == .classic {
        XCTAssertEqual(pipeline.handleKeyDown(controlPageDown, snapshot: docked), .consume, "Classic ⌃PgDn")
        XCTAssertEqual(env.lastExecutedCommandID, .nextPageInActive, "Classic ⌃PgDn: the next page")
      } else {
        XCTAssertEqual(pipeline.handleKeyDown(controlPageDown, snapshot: docked), .passThrough, "Modern ⌃PgDn is DevTools'")
      }
      XCTAssertEqual(pipeline.handleKeyDown(down("f", .command), snapshot: docked), .passThrough, "\(style): ⌘F is DevTools' search")
    }
    env.setMappingMode(mode)
    // ⌘Q: the hold-to-quit card, as from a page; a quick press doesn't quit.
    XCTAssertEqual(press("q", .command, docked).down, .consume)
    XCTAssertEqual(env.modals.modal, .quitting)
    XCTAssertEqual(terminated, 0)
    env.modals.dismiss()

    // A mini-window's page: ⌥⌘I and ⌥⌘J work from the page and from DevTools docked in the mini-window, for that
    // page; D typed in its DevTools stays DevTools'.
    let mini = context.tabs[2].id
    context.miniWindowTabID = mini
    let miniPage = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .webContent(.primary))
    let miniDevTools = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .devTools)
    for snapshot in [miniPage, miniDevTools] {
      XCTAssertEqual(pipeline.handleKeyDown(down("i", [.command, .option]), snapshot: snapshot), .consume, "\(snapshot.responder)")
      XCTAssertEqual(context.log.last, "showDevTools(\(mini))", "\(snapshot.responder)")
      XCTAssertEqual(pipeline.handleKeyDown(down("j", [.command, .option]), snapshot: snapshot), .consume, "\(snapshot.responder)")
      XCTAssertEqual(context.log.last, "showDevToolsConsole(\(mini))", "\(snapshot.responder)")
    }
    XCTAssertEqual(pipeline.handleKeyDown(down("d"), snapshot: miniDevTools), .passThrough, "D in its DevTools isn't Done")

    // A Peek over the page, in the main window or a mini-window: ⌥⌘I and ⌥⌘J are for the Peek's page, from that page
    // and from DevTools docked in the Peek, not the page under it.
    let peek = UUID()
    context.popupModalTabID = peek
    context.popupModalIsPeek = true
    for window in [KeyboardFocusSnapshot.Window.main, .miniWindow(tabID: mini)] {
      context.miniWindowTabID = window == .main ? nil : mini
      for responder in [KeyboardFocusSnapshot.Responder.webContent(.primary), .devTools] {
        let snapshot = KeyboardFocusSnapshot(window: window, responder: responder)
        XCTAssertEqual(pipeline.handleKeyDown(down("i", [.command, .option]), snapshot: snapshot), .consume, "\(window) \(responder)")
        XCTAssertEqual(context.log.last, "showDevTools(\(peek))", "\(window) \(responder)")
        XCTAssertEqual(pipeline.handleKeyDown(down("j", [.command, .option]), snapshot: snapshot), .consume, "\(window) \(responder)")
        XCTAssertEqual(context.log.last, "showDevToolsConsole(\(peek))", "\(window) \(responder)")
      }
    }
    // A sign-in popup (not a Peek): never the page under it. Its own page only where the engine keeps its DevTools in a
    // window of its own (the update of patch 0057), from its page or with the keyboard in the docked DevTools of the
    // page under it.
    context.miniWindowTabID = nil
    context.popupModalIsPeek = false
    let signIn = UUID()
    context.popupModalTabID = signIn
    context.clearLog()
    _ = pipeline.handleKeyDown(down("i", [.command, .option]), snapshot: KeyboardFocusSnapshot(window: .main, responder: .devTools))
    XCTAssertFalse(context.log.contains { $0.hasPrefix("showDevTools") }, "without it, not for a sign-in popup, nor the page under it")
    context.inspectsSignInPopups = true
    for responder in [KeyboardFocusSnapshot.Responder.webContent(.primary), .devTools] {
      let snapshot = KeyboardFocusSnapshot(window: .main, responder: responder)
      XCTAssertEqual(pipeline.handleKeyDown(down("i", [.command, .option]), snapshot: snapshot), .consume, "\(responder)")
      XCTAssertEqual(context.log.last, "showDevTools(\(signIn))", "\(responder)")
      XCTAssertEqual(pipeline.handleKeyDown(down("j", [.command, .option]), snapshot: snapshot), .consume, "\(responder)")
      XCTAssertEqual(context.log.last, "showDevToolsConsole(\(signIn))", "\(responder)")
    }
  }

  /// Modern (not in Focus), in DevTools docked beside a page: Esc twice gives the keyboard to that page and leaves its
  /// field plainly (no hold); both Escs reach DevTools. One Esc, a held Esc's repeat, a key between, a pair too far apart,
  /// Classic and Focus mode leave the keyboard in DevTools.
  func testDoubleEscapeInDockedDevToolsGivesThePageTheKeyboard() async throws {
    env.timing.escapeUnfocusDelay = 0
    let docked = KeyboardFocusSnapshot(window: .main, responder: .devTools)
    let page = try XCTUnwrap(context.primaryTabID)
    var handedOver = 0
    env.keyboardFromDevToolsToPage = { handedOver += 1; return page }
    // Each press at its offset (seconds) from the case's start.
    let esc = { (at: TimeInterval) in { (t0: TimeInterval) in self.escape(at: t0 + at) } }
    let held = { (at: TimeInterval) in { (t0: TimeInterval) in self.escape(at: t0 + at, repeat: true) } }
    let a = { (at: TimeInterval) in { (t0: TimeInterval) in self.event(.keyDown, keyCode: 0, characters: "a", timestamp: t0 + at) } }
    let cases: [(name: String, setUp: () -> Void, presses: [(TimeInterval) -> KeyEvent], leaves: Bool)] = [
      ("Esc twice", {}, [esc(0), esc(0.4)], true),
      ("one Esc", {}, [esc(0)], false),
      ("a held Esc's repeat", {}, [esc(0), held(0.1)], false),
      ("a key between", {}, [esc(0), a(0.1), esc(0.2)], false),
      ("too far apart", {}, [esc(0), esc(0.6)], false),
      ("Classic", { self.env.setMappingMode(.classic) }, [esc(0), esc(0.2)], false),
      ("Focus mode", { self.context.chrome.focusMode = true }, [esc(0), esc(0.2)], false),
    ]
    for c in cases {
      env.setMappingMode(.modern)
      context.chrome.focusMode = false
      c.setUp()
      handedOver = 0
      let start = context.scripts.count
      let t0 = time
      for press in c.presses {
        XCTAssertEqual(pipeline.handleKeyDown(press(t0), snapshot: docked), .passThrough, "\(c.name): DevTools gets every key")
      }
      time += 2
      let scripts = await drained(since: start)
      XCTAssertEqual(handedOver, c.leaves ? 1 : 0, c.name)
      XCTAssertEqual(scripts, c.leaves ? [plainLeave] : [], c.name)
      if c.leaves { XCTAssertEqual(context.scripts.last?.tabID, page, c.name) }
    }
    XCTAssertTrue(pipeline.heldPageTabIDs.isEmpty, "no hold on the page")
  }

  func testPiPShortcutInHTMLFullscreenWindow() {
    let tab = context.tabs[3].id
    let fullscreen = KeyboardFocusSnapshot(window: .other(htmlFullscreenTabID: tab), responder: .webContent(.primary))
    XCTAssertEqual(pipeline.handleKeyDown(down("o"), snapshot: fullscreen), .consume)
    XCTAssertTrue(context.log.contains("togglePictureInPicture(\(tab))"))
  }

  /// New page's key over a page in its own full screen (its video window, or its mini-window), in both styles: the page has
  /// it first, typing or not. Passed on, the page leaves full screen, and one New Page opens once it's out, ready to type
  /// in, however long the key was held. A key put on New page works the same; no other key does anything new there.
  func testNewPageKeyInAPagesFullScreenIsThePagesFirstThenLeavesItForANewPage() {
    let page = context.tabs[2].id, tabs = context.tabs, primary = context.primaryTabID
    func actions() -> [String] { context.log.filter { $0.hasPrefix("leaveFullscreen") || $0.hasPrefix("newPage") || $0 == "continueInBrowserWindow" } }
    func pressed(_ key: KeyEvent, _ held: KeyEvent, _ snapshot: KeyboardFocusSnapshot, _ name: String) {
      env.modals.dismiss()
      (context.tabs, context.primaryTabID, context.miniWindowTabID) = (tabs, primary, snapshot.miniWindowTabID)
      context.clearLog()
      XCTAssertEqual(pipeline.handleKeyDown(key, snapshot: snapshot), .passThrough, "\(name): the page's first")
      XCTAssertEqual(pipeline.secondPassCommand(key, snapshot: snapshot), .newPage, "\(name): keys typed meanwhile wait for its answer")
      XCTAssertEqual(actions(), [], "\(name): nothing while the page has it, or when it keeps it")
      XCTAssertTrue(pipeline.handleUnconsumedKeyDown(key, snapshot: snapshot), "\(name): passed on")
      XCTAssertTrue(pipeline.handleUnconsumedKeyDown(held, snapshot: snapshot), "\(name): held")
      XCTAssertEqual(actions(), ["leaveFullscreen(\(page))"], "\(name): the page leaves full screen first")
      context.afterFullscreen?()
      XCTAssertEqual(actions(), ["leaveFullscreen(\(page))", "newPage(side:false)"], "\(name): then one New Page")
      XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal), "\(name): ready to type in")
    }
    func snapshots(editable: Bool) -> [(String, KeyboardFocusSnapshot)] {
      [("its window", KeyboardFocusSnapshot(window: .other(htmlFullscreenTabID: page), responder: .webContent(.primary), editableFocused: editable)),
       ("its mini-window", KeyboardFocusSnapshot(window: .miniWindow(tabID: page), responder: .webContent(.primary), editableFocused: editable,
                                                 miniWindowPageFullscreen: true))]
    }
    for mode in [ShortcutMappingMode.classic, .modern] {
      env.setMappingMode(mode)
      for editable in [false, true] {
        for (name, snapshot) in snapshots(editable: editable) {
          pressed(down("t", .command), down("t", .command, repeat: true), snapshot, "\(mode), \(name), typing: \(editable)")
        }
      }
    }
    // A WebKit page passes on a key by sending it again, held after its first repeat came.
    context.clearLog()
    let again = down("t", .command), webKit = snapshots(editable: false)[0].1
    XCTAssertEqual(pipeline.handleKeyDown(again, snapshot: webKit), .passThrough)
    XCTAssertEqual(pipeline.handleKeyDown(down("t", .command, repeat: true), snapshot: webKit), .passThrough)
    XCTAssertEqual(actions(), [])
    XCTAssertEqual(pipeline.handleKeyDown(again, snapshot: webKit), .consume)
    XCTAssertEqual(actions(), ["leaveFullscreen(\(page))"])
    // No page has the keyboard to pass it on: at once.
    context.clearLog()
    let noPage = KeyboardFocusSnapshot(window: .other(htmlFullscreenTabID: page), responder: .window)
    XCTAssertEqual(pipeline.handleKeyDown(down("t", .command), snapshot: noPage), .consume)
    XCTAssertEqual(actions(), ["leaveFullscreen(\(page))"])

    env.shortcuts.setShortcuts([Shortcut("y", [.control, .option])], for: .newPage)
    for (name, snapshot) in snapshots(editable: false) {
      pressed(down("y", [.control, .option]), down("y", [.control, .option], repeat: true), snapshot, "a key put on New page, \(name)")
    }
    // ⌘T, New page's no more, and the other shortcuts stay as they were in the video window: the page's alone.
    context.clearLog()
    let video = snapshots(editable: false)[0].1
    for key in [down("t", .command), down("l", .command), down("n", .command), down("t", [.command, .shift])] {
      XCTAssertEqual(pipeline.handleKeyDown(key, snapshot: video), .passThrough)
      XCTAssertFalse(pipeline.handleUnconsumedKeyDown(key, snapshot: video))
      XCTAssertNil(pipeline.secondPassCommand(key, snapshot: video))
    }
    // A window that's no page's (Settings' sheet, DevTools).
    let settings = KeyboardFocusSnapshot(window: .other(htmlFullscreenTabID: nil), responder: .webContent(.primary))
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(down("y", [.control, .option]), snapshot: settings))
    XCTAssertEqual(actions(), [])
  }

  /// Esc on the New Page opened from a mini-window's page in full screen goes back to the mini-window, as one ⌘T there
  /// opened does; from a page in the browser window's hands it's as ever. With another app picked while full screen closed,
  /// the way back is forgotten, as Settings' is once the keyboard leaves.
  func testEscOnTheNewPageOpenedFromFullScreenGoesBackToAMiniWindowOnly() {
    let page = context.tabs[2].id, tabs = context.tabs, primary = context.primaryTabID
    let field = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: true, isEmpty: true))
    for (mini, inFront) in [(true, true), (true, false), (false, true)] {
      env.modals.dismiss()
      context.inFrontAfterFullscreen = inFront
      (context.tabs, context.primaryTabID, context.miniWindowTabID) = (tabs, primary, mini ? page : nil)
      context.tabs[2].isPoppedOut = mini
      let snapshot = KeyboardFocusSnapshot(window: mini ? .miniWindow(tabID: page) : .other(htmlFullscreenTabID: page),
                                           responder: .webContent(.primary), miniWindowPageFullscreen: mini)
      XCTAssertTrue(pipeline.handleUnconsumedKeyDown(down("t", .command), snapshot: snapshot))
      context.afterFullscreen?()
      XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal))
      context.clearLog()
      XCTAssertEqual(pipeline.handleKeyDown(event(.keyDown, keyCode: KeyCode.escape, characters: "\u{1B}"), snapshot: field), .consume)
      XCTAssertNil(env.modals.modal)
      XCTAssertEqual(context.log.contains("returnToMiniWindow(\(page))"), mini && inFront,
                     "from a mini-window: \(mini), Dew still in front: \(inFront)")
    }
  }

  /// Out of the full screen, ⌘T does what it does in the browser window: nothing more under a dialog, and a bar left open
  /// there makes way for the New Page. An agent's ⌘T leaves the person's full screen alone.
  func testNewPageKeyInAPagesFullScreenMeetsWhatTheBrowserWindowShows() async {
    let video = KeyboardFocusSnapshot(window: .other(htmlFullscreenTabID: context.tabs[2].id), responder: .webContent(.primary))
    func newPages() -> Int {
      context.clearLog()
      XCTAssertTrue(pipeline.handleUnconsumedKeyDown(down("t", .command), snapshot: video))
      context.afterFullscreen?()
      return context.log.filter { $0.hasPrefix("newPage") }.count
    }
    env.modals.present(.accountPreferences(nil))
    XCTAssertEqual(newPages(), 0, "Settings open there")
    XCTAssertEqual(env.modals.modal, .accountPreferences(nil))
    env.modals.present(.lazySearch(LazySearchRequest()))
    XCTAssertEqual(newPages(), 1, "a bar open there")
    XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal))
    XCTAssertNil(env.leftFullscreen, "only for that press")

    context.clearLog()
    await AgentInput.during { XCTAssertFalse(pipeline.handleUnconsumedKeyDown(down("t", .command), snapshot: video)) }
    XCTAssertFalse(context.log.contains { $0.hasPrefix("leaveFullscreen") }, "an agent's")
  }

  func testMiniWindowUsesPopOutMapping() {
    let mini = context.tabs[2].id
    context.miniWindowTabID = mini
    let snapshot = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .webContent(.primary))
    XCTAssertEqual(pipeline.handleKeyDown(down("d"), snapshot: snapshot), .consume)
    XCTAssertTrue(context.log.contains("closeTab(\(mini))"))
    XCTAssertEqual(pipeline.handleKeyDown(down(" "), snapshot: snapshot), .passThrough, "Lazy Search isn't in the mini-window mapping")
  }

  /// ⌥Space edits the mini-window's own address (the bar shows there) and M opens its workspace list.
  func testMiniWindowEditsItsAddressAndMOpensItsWorkspaceList() {
    let mini = context.tabs[2].id
    context.miniWindowTabID = mini
    let snapshot = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .webContent(.primary))
    XCTAssertEqual(pipeline.handleKeyDown(down(" ", .option), snapshot: snapshot), .consume)
    guard case .lazySearch(let request) = env.modals.modal else { return XCTFail("⌥Space opened the bar") }
    XCTAssertEqual(request.tabID, mini, "the mini-window's page, not the main one")
    XCTAssertEqual(env.modals.showingInMiniWindowTabID, mini)
    env.modals.dismiss()
    XCTAssertEqual(pipeline.handleKeyDown(down("m"), snapshot: snapshot), .consume)
    XCTAssertTrue(context.log.contains("showMiniWindowWorkspaceList(\(mini))"))
    XCTAssertNil(env.modals.modal, "not the main window's Move page")
  }

  /// ⌘W did nothing in a mini-window. It marks the mini-window's page done, not the main page, before that page gets the
  /// key, as in the main window, also while one of its fields is typed in.
  func testCommandWInAMiniWindowPageMarksItsPageDone() {
    let minis = [context.tabs[2].id, context.tabs[3].id]
    for (mini, editable) in zip(minis, [false, true]) {
      context.miniWindowTabID = mini
      let snapshot = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .webContent(.primary), editableFocused: editable)
      XCTAssertEqual(pipeline.handleKeyDown(down("w", .command), snapshot: snapshot), .consume, "editable: \(editable)")
    }
    XCTAssertEqual(context.log.filter { $0.hasPrefix("closeTab") }, minis.map { "closeTab(\($0))" })
  }

  /// ⇧⌘T did nothing while a mini-window had the keyboard (a link from another app, its page in a workspace behind it). It reopens
  /// the page closed last there too, in both styles, before the page as in the browser window, also while one of its
  /// fields is typed in, and with the window itself holding the keyboard.
  func testReopenClosedPageKeyWorksInAMiniWindow() {
    let mini = context.tabs[2].id
    context.miniWindowTabID = mini
    for mode in [ShortcutMappingMode.classic, .modern] {
      env.setMappingMode(mode)
      for (responder, editable) in [(KeyboardFocusSnapshot.Responder.window, false), (.webContent(.primary), false),
                                    (.webContent(.primary), true)] {
        let name = "\(mode), \(responder), typing: \(editable)"
        let snapshot = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: responder, editableFocused: editable)
        let before = context.log.filter { $0 == "reopenClosedPage" }.count
        XCTAssertEqual(pipeline.handleKeyDown(down("t", [.command, .shift]), snapshot: snapshot), .consume, name)
        XCTAssertEqual(context.log.filter { $0 == "reopenClosedPage" }.count, before + 1, name)
      }
    }
  }

  /// ⌘T in a mini-window: the browser window comes forward and a New Page opens there, before the mini-window's page, also
  /// while one of its fields is typed in, once however long it's held, in both styles. A key put on New page does too.
  func testNewPageKeyInAMiniWindowOpensItInTheBrowserWindow() {
    let mini = context.tabs[2].id, tabs = context.tabs, primary = context.primaryTabID
    func pressed(_ key: KeyEvent, _ held: KeyEvent, _ snapshot: KeyboardFocusSnapshot, _ name: String) {
      env.modals.dismiss()
      (context.tabs, context.primaryTabID, context.miniWindowTabID) = (tabs, primary, mini)
      context.clearLog()
      XCTAssertEqual(pipeline.handleKeyDown(key, snapshot: snapshot), .consume, name)
      XCTAssertEqual(pipeline.handleKeyDown(held, snapshot: snapshot), .consume, "\(name), held")
      XCTAssertEqual(context.log.filter { $0 == "continueInBrowserWindow" || $0.hasPrefix("newPage") },
                     ["continueInBrowserWindow", "newPage(side:false)"], "\(name): the window first, then one page")
      XCTAssertEqual(context.primaryTab?.isFreshNewPage, true, name)
      XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal), "\(name): ready to type in")
      XCTAssertEqual(context.tab(mini), tabs[2], "\(name): the mini-window's page is untouched")
    }
    for mode in [ShortcutMappingMode.classic, .modern] {
      env.setMappingMode(mode)
      for (responder, editable) in [(KeyboardFocusSnapshot.Responder.window, false), (.webContent(.primary), false),
                                    (.webContent(.primary), true)] {
        let snapshot = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: responder, editableFocused: editable)
        pressed(down("t", .command), down("t", .command, repeat: true), snapshot, "\(mode), \(responder), typing: \(editable)")
      }
    }
    env.shortcuts.setShortcuts([Shortcut("y", [.command, .option])], for: .newPage)
    pressed(down("y", [.command, .option]), down("y", [.command, .option], repeat: true),
            KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .window), "a key put on New page")
  }

  /// ⌘T in a mini-window does what it does in the browser window: an empty New Page there is kept, and under a dialog
  /// only the window comes forward. A bar left open there makes way for the New Page (it isn't toggled off), and an
  /// agent's ⌘T leaves the person's mini-window the keyboard.
  func testNewPageKeyInAMiniWindowMeetsWhatTheBrowserWindowShows() async {
    let mini = context.tabs[2].id
    let inMini = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .webContent(.primary))
    func commandT() -> [String] {
      context.miniWindowTabID = mini
      context.clearLog()
      XCTAssertEqual(pipeline.handleKeyDown(down("t", .command), snapshot: inMini), .consume)
      return context.log.filter { $0 == "continueInBrowserWindow" || $0.hasPrefix("newPage") }
    }
    env.modals.present(.accountPreferences(nil))
    XCTAssertEqual(commandT(), ["continueInBrowserWindow"], "Settings open there")
    XCTAssertEqual(env.modals.modal, .accountPreferences(nil))

    env.modals.present(.lazySearch(LazySearchRequest()))
    XCTAssertEqual(commandT(), ["continueInBrowserWindow", "newPage(side:false)"], "a bar open there")
    XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal))

    let (newPage, session) = (context.primaryTabID, env.modals.modalID)
    XCTAssertEqual(commandT(), ["continueInBrowserWindow"], "on its New Page already")
    XCTAssertEqual(context.primaryTabID, newPage)
    XCTAssertEqual(env.modals.modalID, session, "its search stays, with what's typed")

    env.modals.dismiss()
    await AgentInput.during { XCTAssertFalse(commandT().contains("continueInBrowserWindow"), "an agent's") }
  }

  /// Esc that leaves the New Page ⌘T opened from a mini-window goes back to the mini-window, as Esc on Settings opened
  /// there does, whatever Esc does with the page: given up, or the workspace's only one and kept (Modern leaves its
  /// search; Classic's stays). Not an Esc that only steps out of a mode or clears the text. Once the keyboard left the
  /// browser window, something was picked or another modal took over, Esc is the browser window's own again.
  func testEscOnTheNewPageOpenedFromAMiniWindowGoesBackThere() async throws {
    let mini = context.tabs[2].id, tabs = context.tabs, primary = context.primaryTabID, work = context.currentWorkspaceID
    let empty = WorkspaceSummary(title: "Empty", icon: "e", tabCount: 0, lastAccessed: Date())
    context.workspaces.append(empty)
    let inMini = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .webContent(.primary))
    let field = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: true, isEmpty: true))
    func commandT(sole: Bool = false, keepingPage: Bool = false) throws -> LazySearchModel {
      if !keepingPage {
        env.modals.dismiss()
        (context.tabs, context.primaryTabID, context.currentWorkspaceID) = (tabs, sole ? nil : primary, sole ? empty.id : work)
      }
      context.miniWindowTabID = mini
      XCTAssertEqual(pipeline.handleKeyDown(down("t", .command), snapshot: inMini), .consume)
      guard case .lazySearch(let request)? = env.modals.modal else { return try XCTUnwrap(nil, "no New Page") }
      let model = LazySearchModel(env: env, request: request)
      env.currentLazySearchModel = { model }
      context.clearLog()
      return model
    }
    /// Esc in the New Page's field: the mini-window has the keyboard after it.
    func escGoesBack() -> Bool {
      XCTAssertEqual(pipeline.handleKeyDown(event(.keyDown, keyCode: KeyCode.escape, characters: "\u{1B}"), snapshot: field), .consume)
      return context.log.contains("returnToMiniWindow(\(mini))")
    }
    for mode in [ShortcutMappingMode.classic, .modern] {
      env.setMappingMode(mode)
      _ = try commandT()
      XCTAssertTrue(escGoesBack(), "\(mode)")
      XCTAssertNotEqual(context.primaryTab?.isFreshNewPage, true, "\(mode): the New Page given up, as in the browser window")

      _ = try commandT()
      _ = try commandT(keepingPage: true)
      XCTAssertTrue(escGoesBack(), "\(mode): ⌘T again from the mini-window, the New Page already there")

      _ = try commandT(sole: true)
      XCTAssertTrue(escGoesBack(), "\(mode): the workspace's only page")
      XCTAssertEqual(context.primaryTab?.isFreshNewPage, true, "\(mode): which stays")
      XCTAssertEqual(env.modals.modal == nil, mode == .modern, "\(mode): its search as Esc leaves it there")

      let model = try commandT()
      model.searchText = "git"
      model.filter = .history
      if mode == .classic {
        XCTAssertFalse(escGoesBack(), "out of the mode")
        XCTAssertFalse(escGoesBack(), "the text cleared")
      }
      XCTAssertTrue(escGoesBack(), "\(mode): the Esc that leaves")

      _ = try commandT()
      env.modals.forgetMiniWindowReturn()
      XCTAssertFalse(escGoesBack(), "\(mode): the keyboard left the browser window meanwhile")
      _ = try commandT(sole: true)
      env.modals.forgetMiniWindowReturn()
      XCTAssertFalse(escGoesBack(), "\(mode): so too on the only page")

      _ = try commandT()
      env.modals.dismiss()
      XCTAssertFalse(context.log.contains("returnToMiniWindow(\(mini))"), "\(mode): something picked")
      context.miniWindowTabID = nil
      env.run(.newPage, keyboardShortcut: true)
      XCTAssertFalse(escGoesBack(), "\(mode): a New Page opened in the browser window after")

      _ = try commandT()
      env.modals.present(.accountPreferences(nil))
      XCTAssertFalse(escGoesBack(), "\(mode): Settings opened from the New Page close back to it")
    }
    context.miniWindowTabID = mini
    env.modals.dismiss()
    await AgentInput.during { _ = pipeline.handleKeyDown(down("t", .command), snapshot: inMini) }
    XCTAssertNil(env.modals.presentedFromMiniWindowTabID, "an agent's")
  }

  /// A just-opened mini-window, or one whose header was clicked, holds the keyboard itself: no page will hand a key
  /// back, so its layer-behind shortcuts (⌘R, ⌘[) run at once, as ⌘W does.
  func testLayerBehindShortcutsRunAtOnceWhenTheMiniWindowHoldsTheKeyboard() {
    let mini = context.tabs[2].id
    context.miniWindowTabID = mini
    let window = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .window)
    XCTAssertEqual(pipeline.handleKeyDown(down("r", .command), snapshot: window), .consume)
    XCTAssertTrue(context.log.contains("reload(\(mini),ignoringCache:false)"))
    XCTAssertEqual(pipeline.handleKeyDown(down("[", .command), snapshot: window), .consume)
    XCTAssertTrue(context.log.contains("goBack(\(mini))"))
    XCTAssertEqual(pipeline.handleKeyDown(down("w", .command), snapshot: window), .consume)
    XCTAssertEqual(context.log.filter { $0.hasPrefix("closeTab") }, ["closeTab(\(mini))"])
  }

  /// D / ⌘W in a mini-window mark its page done even with pages selected in the sidebar, which stay selected.
  func testMiniWindowShortcutsActOnItsPageNotTheSidebarSelection() {
    let selected = [context.tabs[0].id, context.tabs[1].id]
    context.selectedTabIDs = selected
    let minis = [context.tabs[2].id, context.tabs[3].id]
    for (mini, (key, flags)) in zip(minis, [(Character("d"), NSEvent.ModifierFlags()), ("w", .command)]) {
      context.miniWindowTabID = mini
      let window = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .window)
      XCTAssertEqual(pipeline.handleKeyDown(down(key, flags), snapshot: window), .consume)
    }
    XCTAssertEqual(context.log.filter { $0.hasPrefix("closeTab") }, minis.map { "closeTab(\($0))" })
    XCTAssertEqual(context.selectedTabIDs, selected, "the sidebar selection stays")
  }

  /// "Open subpage?" over a mini-window's page: D / ⌘W leave the page and the question alone, in either pass and
  /// whether the window or the page holds the keyboard.
  func testAMiniWindowAskingSomethingKeepsItsShortcutsOff() {
    let mini = context.tabs[2].id
    context.miniWindowTabID = mini
    context.promptingMiniWindowTabID = mini
    for responder in [KeyboardFocusSnapshot.Responder.window, .webContent(.primary)] {
      let snapshot = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: responder)
      XCTAssertNil(env.strictMappingState(snapshot))
      for (key, flags) in [(Character("d"), NSEvent.ModifierFlags()), ("w", .command)] {
        let event = down(key, flags)
        XCTAssertEqual(pipeline.handleKeyDown(event, snapshot: snapshot), .passThrough, "\(key) (\(responder))")
        XCTAssertFalse(pipeline.handleUnconsumedKeyDown(event, snapshot: snapshot), "\(key) (\(responder))")
      }
    }
    XCTAssertEqual(closedTabs(), 0)
  }

  /// "Save password?" shown in mini-window A holds only A's keys: B keeps its shortcuts, and Esc closes it from A only.
  func testAModalInOneMiniWindowLeavesTheOthersKeysAlone() {
    let (a, b) = (context.tabs[2].id, context.tabs[3].id)
    context.miniWindowTabID = a
    env.modals.present(.savePassword(host: "example.com", username: "u", password: "p", editing: false))
    func esc() -> KeyEvent { event(.keyDown, keyCode: KeyCode.escape, characters: "\u{1B}") }
    context.miniWindowTabID = b
    let inB = KeyboardFocusSnapshot(window: .miniWindow(tabID: b), responder: .window)
    XCTAssertEqual(env.strictMappingState(inB), .popout)
    XCTAssertEqual(pipeline.handleKeyDown(esc(), snapshot: inB), .passThrough)
    context.miniWindowTabID = nil
    XCTAssertEqual(pipeline.handleKeyDown(esc(), snapshot: page), .passThrough)
    XCTAssertTrue(env.modals.isPresented, "Esc elsewhere leaves A's modal")
    context.miniWindowTabID = a
    let inA = KeyboardFocusSnapshot(window: .miniWindow(tabID: a), responder: .window)
    XCTAssertNil(env.strictMappingState(inA))
    XCTAssertEqual(pipeline.handleKeyDown(esc(), snapshot: inA), .consume)
    XCTAssertFalse(env.modals.isPresented)

    context.miniWindowTabID = nil
    env.modals.present(.help)
    context.miniWindowTabID = b
    XCTAssertEqual(pipeline.handleKeyDown(esc(), snapshot: inB), .passThrough)
    XCTAssertTrue(env.modals.isPresented, "Esc in a mini-window leaves the main window's Help")
    context.miniWindowTabID = nil
    XCTAssertEqual(pipeline.handleKeyDown(esc(), snapshot: page), .consume)
    XCTAssertFalse(env.modals.isPresented)
  }

  /// Esc in a popup's field leaves that field, not one of the page under the popup.
  func testEscapeInAPopupFieldLeavesThePopupsField() async throws {
    let popup = UUID()
    context.popupModalTabID = popup
    XCTAssertEqual(pipeline.handleKeyDown(event(.keyDown, keyCode: KeyCode.escape, characters: "\u{1B}"), snapshot: typingInPage), .passThrough)
    await pipeline.escapeUnfocusSettled()
    XCTAssertEqual(context.scripts.last?.script, PageFocusScripts.leaveField(hold: false))
    XCTAssertEqual(context.scripts.last?.tabID, popup)
  }

  /// A sign-in popup over a mini-window's page takes the popup commands there, like in the main window.
  func testAPopupInAMiniWindowUsesThePopupMapping() {
    let mini = context.tabs[2].id
    context.miniWindowTabID = mini
    context.promptingMiniWindowTabID = mini
    context.popupModalTabID = UUID()
    let snapshot = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .window)
    XCTAssertEqual(env.strictMappingState(snapshot), .popup)
    XCTAssertEqual(env.guaranteedMappingState(snapshot), .popup)
    XCTAssertEqual(pipeline.handleKeyDown(down("d"), snapshot: snapshot), .consume)
    XCTAssertTrue(context.log.contains("handlePopup(close)"))
    XCTAssertEqual(closedTabs(), 0, "the page stays")
  }

  /// ⌘F over a Peek opens its find bar once its page has passed on the key (as Find in page); not over another popup.
  func testCommandFOverAPeekOpensItsFindBar() {
    context.popupModalTabID = UUID()
    context.popupModalIsPeek = true
    let cmdF = down("f", .command)
    XCTAssertEqual(pipeline.handleKeyDown(cmdF, snapshot: page), .passThrough, "the Peek's page has ⌘F first")
    XCTAssertTrue(pipeline.handleUnconsumedKeyDown(cmdF, snapshot: page))
    XCTAssertTrue(context.log.contains("startFindInPeek"))
    XCTAssertFalse(context.log.contains { $0.hasPrefix("startFind(") }, "not the page under the Peek")

    context.clearLog()
    context.peekIsFinding = false
    context.popupModalIsPeek = false
    let again = down("f", .command)
    _ = pipeline.handleKeyDown(again, snapshot: page)
    _ = pipeline.handleUnconsumedKeyDown(again, snapshot: page)
    XCTAssertFalse(context.log.contains("startFindInPeek"), "a sign-in popup has no find bar")
  }

  /// ⌘W closes a Peek before its page has the key, in both styles, whatever "When shortcuts clash" says, also while one of
  /// its fields is typed in, in the main window and a mini-window; never the page under it. A key put on Close Peek works
  /// beside it. A sign-in pop-up's page keeps ⌘W's order: typed in or first by preference, it has the key first, and only
  /// Classic then closes the pop-up.
  func testCommandWClosesAPeekBeforeItsPage() {
    let mini = context.tabs[2].id
    let preference = env.settings.settings.shortcutPreference
    context.popupModalTabID = UUID()
    for style in [ShortcutMappingMode.modern, .classic] {
      env.setMappingMode(style)
      for keys in [nil, [Shortcut("w", .command), Shortcut("u", [.command, .option])]] as [[Shortcut]?] {
        if let keys { env.shortcuts.setShortcuts(keys, for: .closePeek) }
        for choice in ShortcutModePreference.allCases {
          env.settings.settings.shortcutPreference = choice
          for window in [KeyboardFocusSnapshot.Window.main, .miniWindow(tabID: mini)] {
            context.miniWindowTabID = window == .main ? nil : mini
            for typing in [false, true] {
              let snapshot = KeyboardFocusSnapshot(window: window, responder: .webContent(.primary), editableFocused: typing)
              let name = "\(style), \(choice), \(window), typing \(typing), remapped \(keys != nil)"
              context.popupModalIsPeek = true
              context.clearLog()
              XCTAssertEqual(pipeline.handleKeyDown(down("w", .command), snapshot: snapshot), .consume, name)
              XCTAssertEqual(context.log.filter { $0 == "handlePopup(close)" }.count, 1, name)
              XCTAssertEqual(closedTabs(), 0, name)
              if keys != nil {
                let own = down("u", [.command, .option])
                context.clearLog()
                if pipeline.handleKeyDown(own, snapshot: snapshot) == .passThrough {
                  XCTAssertTrue(pipeline.handleUnconsumedKeyDown(own, snapshot: snapshot), "\(name): their key")
                }
                XCTAssertTrue(context.log.contains("handlePopup(close)"), "\(name): their key")
              }

              context.popupModalIsPeek = false
              context.clearLog()
              let signIn = down("w", .command)
              let pageFirst = typing || env.shortcutMode(includePanelOverride: true, snapshot: snapshot) == .preferWebsite
              XCTAssertEqual(pipeline.handleKeyDown(signIn, snapshot: snapshot), pageFirst ? .passThrough : .consume, "\(name): sign-in")
              if pageFirst {
                XCTAssertFalse(context.log.contains("handlePopup(close)"), "\(name): sign-in, its page first")
                _ = pipeline.handleUnconsumedKeyDown(signIn, snapshot: snapshot)
              }
              XCTAssertEqual(context.log.contains("handlePopup(close)"), style == .classic, "\(name): sign-in")
              XCTAssertEqual(closedTabs(), 0, "\(name): sign-in")
            }
          }
        }
        env.shortcuts.resetToDefault(.closePeek)
      }
    }
    env.settings.settings.shortcutPreference = preference
    context.miniWindowTabID = nil
    context.popupModalTabID = nil
  }

  /// Esc in a Peek's find field closes the bar (the field's own Esc); with the bar closed, Esc closes the Peek.
  func testEscapeInAPeeksFindFieldLeavesThePeek() {
    context.popupModalTabID = UUID()
    context.popupModalIsPeek = true
    context.peekIsFinding = true
    let findField = KeyboardFocusSnapshot(window: .main, responder: .findField)
    func esc() -> KeyEvent { event(.keyDown, keyCode: KeyCode.escape, characters: "\u{1B}") }
    XCTAssertEqual(pipeline.handleKeyDown(esc(), snapshot: findField), .passThrough)
    XCTAssertFalse(context.log.contains("handlePopup(close)"))
    context.peekIsFinding = false
    XCTAssertEqual(pipeline.handleKeyDown(esc(), snapshot: appChrome), .consume)
    XCTAssertTrue(context.log.contains("handlePopup(close)"))
  }

  /// Over a Peek, the app's keys that leave the page or open something run (a bug: ⌃Tab and ⌘T did
  /// nothing): ⌘T, ⌃Tab and ⌃⇧Tab before its page, also while one of its fields is typed in, in both styles. So does ⌘W,
  /// which closes the Peek. ⌘R (it would reload the page under it) and single keys stay its page's; D still closes it. A
  /// sign-in pop-up keeps its own keys; a Peek in a mini-window gets the mini-window's (⌘N, never ⌘T); Close Peek put on
  /// ⌘T wins there.
  func testAppKeysThatLeaveThePageRunOverAPeek() {
    context.popupModalTabID = UUID()
    context.popupModalIsPeek = true
    func controlTab(_ flags: NSEvent.ModifierFlags) -> KeyEvent { event(.keyDown, keyCode: 48, characters: "\t", flags: flags) }
    // Back on a page of the first workspace (⌘T on the New Page it made would only go back to its search).
    let workspace = context.currentWorkspaceID
    func reset() { context.primaryTabID = context.tabs.first { $0.workspaceID == workspace && !$0.isFreshNewPage }?.id }
    for style in [ShortcutMappingMode.modern, .classic] {
      env.setMappingMode(style)
      XCTAssertEqual(env.guaranteedMappingState(page), .peek, "\(style)")
      for snapshot in [page, typingInPage] {
        let name = "\(style), typing: \(snapshot.editableFocused)"
        reset()
        context.clearLog()
        XCTAssertEqual(pipeline.handleKeyDown(down("t", .command), snapshot: snapshot), .consume, "\(name): ⌘T")
        XCTAssertTrue(context.log.contains { $0 == "newPage(side:false)" || $0.hasPrefix("goToTab(") }, "\(name): a New Page")
        if env.modals.modal != nil { env.modals.dismiss() }
        for flags: NSEvent.ModifierFlags in [.control, [.control, .shift]] {
          XCTAssertEqual(pipeline.handleKeyDown(controlTab(flags), snapshot: snapshot), .consume, "\(name) \(flags)")
          XCTAssertTrue(env.recentPages.isOpen, "\(name) \(flags): the recent pages switcher")
          env.recentPages.cancel()
        }
      }
      context.clearLog()
      let reload = down("r", .command)
      XCTAssertEqual(pipeline.handleKeyDown(reload, snapshot: page), .passThrough, "\(style): ⌘R")
      XCTAssertFalse(pipeline.handleUnconsumedKeyDown(reload, snapshot: page), "\(style): ⌘R isn't Dew's over a Peek")
      let j = down("j")
      XCTAssertEqual(pipeline.handleKeyDown(j, snapshot: page), .passThrough, "\(style): J is the Peek page's")
      XCTAssertFalse(pipeline.handleUnconsumedKeyDown(j, snapshot: page), "\(style): J")
      XCTAssertFalse(context.log.contains { $0.hasPrefix("reload") || $0.hasPrefix("goToNextTab") }, "\(style): \(context.log)")
    }
    env.setMappingMode(.modern)
    XCTAssertEqual(pipeline.handleKeyDown(down("d"), snapshot: page), .consume)
    XCTAssertTrue(context.log.contains("handlePopup(close)"), "D closes the Peek")

    // A sign-in pop-up: ⌘T is its page's (going to another page would close the Peek under one, and the sign-in with it).
    context.popupModalIsPeek = false
    XCTAssertEqual(env.guaranteedMappingState(page), .popup)
    context.clearLog()
    let t = down("t", .command)
    XCTAssertEqual(pipeline.handleKeyDown(t, snapshot: page), .passThrough)
    XCTAssertFalse(pipeline.handleUnconsumedKeyDown(t, snapshot: page))
    XCTAssertFalse(context.log.contains("newPage(side:false)"))

    // A Peek in a mini-window: the mini-window's keys that leave it.
    context.popupModalIsPeek = true
    let mini = context.tabs[2].id
    context.miniWindowTabID = mini
    let inMini = KeyboardFocusSnapshot(window: .miniWindow(tabID: mini), responder: .webContent(.primary))
    XCTAssertEqual(env.guaranteedMappingState(inMini), .miniWindowPeek)
    context.clearLog()
    XCTAssertEqual(pipeline.handleKeyDown(down("n", .command), snapshot: inMini), .consume, "⌘N")
    XCTAssertTrue(context.log.contains("openNewWindow"))
    reset()
    let miniT = down("t", .command)
    XCTAssertEqual(pipeline.handleKeyDown(miniT, snapshot: inMini), .consume, "⌘T")
    XCTAssertTrue(context.log.contains("continueInBrowserWindow"), "in the browser window")
    XCTAssertTrue(context.log.contains { $0.hasPrefix("goToTab(") }, "on the New Page it has from above")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("handlePopup") }, "the Peek stays in the mini-window")
    env.modals.dismiss()
    context.miniWindowTabID = nil

    // Close Peek put on ⌘T: the Peek's ⌘T.
    env.shortcuts.setShortcuts([Shortcut("t", .command)], for: .closePeek)
    context.clearLog()
    XCTAssertEqual(pipeline.handleKeyDown(down("t", .command), snapshot: page), .consume)
    XCTAssertTrue(context.log.contains("handlePopup(close)"))
    XCTAssertFalse(context.log.contains("newPage(side:false)"))
  }

  func testPopupModalUsesPopupMapping() {
    let popup = UUID()
    env.modals.present(.popup(tabID: popup))
    XCTAssertEqual(pipeline.handleKeyDown(down("d"), snapshot: page), .consume)
    XCTAssertTrue(context.log.contains("handlePopup(close)"))
    XCTAssertNil(env.modals.modal)
  }

  func testModalBlocksAppShortcutsButNotCommandBarGuaranteedOnes() {
    env.modals.present(.help)
    XCTAssertEqual(pipeline.handleKeyDown(down("d"), snapshot: appChrome), .passThrough)
    XCTAssertEqual(closedTabs(), 0)
  }

  // MARK: The override key where Dew has the keys anyway

  /// Held where Dew already has the keys (a page not being typed in, under "Always Dew" or the default outside Focus
  /// mode), the override key changes nothing: Dew runs the shortcut, never handing the key to the page there.
  func testTheOverrideKeyNeverGivesThePageAKey() {
    for preference in [ShortcutModePreference.preferDew, .preferWebsiteInFocusMode] {
      for overrideModifier in [OverrideModifier.function, .control] {
        env.settings.settings.shortcutPreference = preference
        env.settings.settings.overrideModifier = overrideModifier
        let held: NSEvent.ModifierFlags = overrideModifier == .function ? .function : .control
        let name = "\(preference) \(overrideModifier)"
        env.run(.copyLinkSidePage)
        flags(held)
        XCTAssertFalse(env.overrideGivesDewTheKeys, "\(name): Dew has them without it")
        XCTAssertEqual(pipeline.handleKeyDown(down("l", held), snapshot: page), .consume, name)
        XCTAssertEqual(env.lastExecutedCommandID, .copyLinkMainPage, "\(name): L, copy link")
        XCTAssertEqual(pipeline.handleKeyUp(up("l", held), snapshot: page), .consume, name)
        flags([])
      }
    }
    // fn + ↓ arrives as Page Down: the override key + ↓, next page.
    env.settings.settings.overrideModifier = .function
    context.primaryTabID = context.tabs[0].id
    let next = context.log.filter { $0 == "goToNextTab(primary:true)" }.count
    flags(.function)
    XCTAssertEqual(pipeline.handleKeyDown(event(.keyDown, keyCode: 121, characters: "\u{F72D}", flags: .function), snapshot: page), .consume)
    flags([])
    XCTAssertEqual(context.log.filter { $0 == "goToNextTab(primary:true)" }.count, next + 1)
  }

  /// Where the website has the keys without it (a page's field, Focus mode), holding it is what gives them to Dew: the
  /// app peeks the sidebar and dims the page only then.
  func testTheOverrideKeyShowsOnlyWhereItGivesDewTheKeys() {
    flags(.function)
    XCTAssertFalse(env.overrideGivesDewTheKeys, "a page, not typing, outside Focus mode")
    context.isEditableFocused = true
    XCTAssertTrue(env.overrideGivesDewTheKeys, "typing in a page's field")
    context.isEditableFocused = false
    context.chrome.focusMode = true
    XCTAssertTrue(env.overrideGivesDewTheKeys, "Focus mode")
    flags([])
    XCTAssertFalse(env.overrideGivesDewTheKeys, "let go")
    context.chrome.focusMode = false
  }

  // MARK: Modifier gestures

  func testDoubleTapModifierIsALockGesture() {
    let before = env.keyboard.modifierLockGestureCount
    flags(.option)
    flags([])
    flags(.option)
    XCTAssertTrue(env.keyboard.modifiersDoubleTapped)
    XCTAssertEqual(env.keyboard.modifierLockGestureCount, before + 1)
    XCTAssertEqual(env.keyboard.lastLockGestureModifiers, .option)
    flags([])
    time += 1
    flags(.option)
    XCTAssertFalse(env.keyboard.modifiersDoubleTapped, "too slow")
    XCTAssertEqual(env.keyboard.modifierLockGestureCount, before + 1)
  }

  /// Two quick ⌥⌫ (or ⌘⌫) in Lazy Search: the second press isn't a double-tap of the modifier, which would lock ⌥
  /// Replace.
  func testAModifierPressedWithAKeyIsNotATap() {
    let field = KeyboardFocusSnapshot(window: .main, responder: .textField(isCommandBar: true, isEmpty: false))
    let before = env.keyboard.modifierLockGestureCount
    flags(.command)
    _ = pipeline.handleKeyDown(event(.keyDown, keyCode: 51, characters: "\u{7F}", flags: .command), snapshot: field)
    flags([])
    flags(.command)
    XCTAssertFalse(env.keyboard.modifiersDoubleTapped, "⌘⌫ then ⌘ again")
    _ = pipeline.handleKeyDown(event(.keyDown, keyCode: 51, characters: "\u{7F}", flags: .command), snapshot: field)
    flags([])
    XCTAssertEqual(env.keyboard.modifierLockGestureCount, before, "nothing locks")
    // ⌥ tap, a letter, ⌥ again: not a double-tap either.
    flags(.option)
    flags([])
    _ = pipeline.handleKeyDown(down("a"), snapshot: field)
    flags(.option)
    XCTAssertFalse(env.keyboard.modifiersDoubleTapped)
    flags([])
    // A clean double-tap still locks, also after ↓ (its event carries fn) to reach a row.
    _ = pipeline.handleKeyDown(arrowDown(KeyCode.downArrow), snapshot: field)
    flags(.command)
    flags([])
    flags(.command)
    XCTAssertTrue(env.keyboard.modifiersDoubleTapped)
    XCTAssertEqual(env.keyboard.modifierLockGestureCount, before + 1)
    flags([])
    // A shortcut Dew takes (⌘← hides the sidebar) marks ⌘ as used, for the app's ⌘-hold too (its own key monitor may
    // never see the key); letting go clears it, and a fresh ⌘ alone is unmarked.
    flags(.command)
    XCTAssertFalse(env.keyboard.modifiersMadeAChord, "⌘ alone")
    XCTAssertEqual(pipeline.handleKeyDown(arrowDown(KeyCode.leftArrow, .command), snapshot: appChrome), .consume)
    XCTAssertTrue(env.keyboard.modifiersMadeAChord, "⌘← taken, ⌘ still down")
    flags([])
    XCTAssertFalse(env.keyboard.modifiersMadeAChord, "let go")
    flags(.command)
    XCTAssertFalse(env.keyboard.modifiersMadeAChord, "held again")
    flags([])
  }

  func testLongPressModifierIsALockGesture() async throws {
    let before = env.keyboard.modifierLockGestureCount
    flags(.shift)
    await pipeline.longPressTimerSettled()
    XCTAssertTrue(env.keyboard.modifiersLongPressed)
    XCTAssertEqual(env.keyboard.modifierLockGestureCount, before + 1)
    flags([])
    XCTAssertFalse(env.keyboard.modifiersLongPressed)
  }

  func testCancelledDelaysDropTheirAction() async throws {
    // Guards a regression: a canceled delay must not run its action.
    var ran = false
    let delay = DelayedAction()
    delay.schedule(after: 0.05) { ran = true }
    delay.cancel()
    // Drained, not waited out: a delay due after it has run, so the canceled one had its turn first.
    let later = DelayedAction()
    later.schedule(after: 0.06) {}
    await later.settled()
    XCTAssertFalse(ran)
  }

  func testOverrideModeIsMirroredToTheApp() {
    flags(.function)
    flags([])
    XCTAssertEqual(context.log.filter { $0.hasPrefix("overrideMode") }, ["overrideMode(true)", "overrideMode(false)"])
  }

  func testUITrackModalsBlockShortcutsAndPopupMappingApplies() {
    context.isShowingUIModal = true
    XCTAssertEqual(pipeline.handleKeyDown(down("d"), snapshot: page), .passThrough)
    context.isShowingUIModal = false
    context.popupModalTabID = UUID()
    XCTAssertEqual(pipeline.handleKeyDown(down("d"), snapshot: page), .consume)
    XCTAssertTrue(context.log.contains("handlePopup(close)"))
  }
}
