import Observation
import XCTest
@testable import DewCore

/// The one shortcut every hint shows for a command (`ShortcutStore.displayShortcut` / `keycaps(for:)`): the active
/// mapping, the user's remaps, the single-key preference.
/// Set from an observation's `onChange` (called synchronously, on the mutating thread).
private final class ChangeFlag: @unchecked Sendable { var value = false }

@MainActor
final class ShortcutHintTests: XCTestCase {
  private func makeStore(_ mode: ShortcutMappingMode, singleKeys: Bool = true) -> ShortcutStore {
    var settings = CommandSettings()
    settings.shortcutMappingMode = mode
    settings.enableSingleKeyShortcuts = singleKeys
    return ShortcutStore(settings: CommandSettingsStore(persistence: InMemorySettingsPersistence(settings)),
                         remappableOrder: CommandRegistry.standard.remappableOrder)
  }

  func testModernShowsDewsOwnKeys() {
    let store = makeStore(.modern)
    XCTAssertEqual(store.keycaps(for: .goBack), ["["])
    XCTAssertEqual(store.keycaps(for: .goForward), ["]"])
    XCTAssertEqual(store.keycaps(for: .goBackInSideView), ["shift", "["])
    XCTAssertEqual(store.keycaps(for: .doneMainPage), ["d"])
    XCTAssertEqual(store.keycaps(for: .editMainPageLink), ["option", "space"])
    XCTAssertEqual(store.keycaps(for: .createWorkspace), ["w"], "Dew's own key before the ⌘N alias")
    XCTAssertEqual(store.keycaps(for: .undoLastAction), ["z"])
    XCTAssertEqual(store.keycaps(for: .reopenClosedPage), ["shift", "command", "t"], "⇧⌘T reopens a page, as in Classic")
    XCTAssertEqual(store.keycaps(for: .nextPageInActive), ["shift", "command", "]"])
    XCTAssertEqual(store.keycaps(for: .previousPageInActive), ["shift", "command", "["])
    XCTAssertEqual(store.keycaps(for: .lazySearch), ["space"])
    XCTAssertEqual(store.keycaps(for: .newPage), ["command", "t"])
    XCTAssertEqual(store.keycaps(for: .reloadPage), ["command", "r"])
    XCTAssertEqual(store.keycaps(for: .toggleLeftPanel), ["command", "arrow.left"])
    XCTAssertEqual(store.keycaps(for: .goToWorkspace(2)), ["command", "3"])
  }

  func testClassicShowsTheBrowsersKeys() {
    let store = makeStore(.classic)
    // On the active-page twin: Chrome's back / forward, close tab, address bar.
    XCTAssertEqual(store.keycaps(for: .goBack), ["command", "["])
    XCTAssertEqual(store.keycaps(for: .goForward), ["command", "]"])
    XCTAssertEqual(store.keycaps(for: .doneMainPage), ["command", "w"])
    XCTAssertEqual(store.keycaps(for: .editMainPageLink), ["command", "l"])
    // ⌃Tab is the recent pages switcher's: Chrome's other next-tab key.
    XCTAssertEqual(store.keycaps(for: .nextPage), ["control", "pageDown"], "the fewest modifiers of Chrome's next-tab keys left")
    // Classic v1 defaults.
    XCTAssertEqual(store.keycaps(for: .newWindow), ["command", "n"])
    XCTAssertEqual(store.keycaps(for: .newPrivateWindow), ["shift", "command", "n"])
    XCTAssertEqual(store.keycaps(for: .createWorkspace), ["command", "control", "n"])
    XCTAssertEqual(store.keycaps(for: .createPrivateWorkspace), ["shift", "command", "control", "n"])
    XCTAssertEqual(store.keycaps(for: .undoLastAction), ["command", "z"], "⌘Z (⇧⌘T reopens a page)")
    XCTAssertEqual(store.keycaps(for: .lazySearch), ["command", "j"], "Classic's quick search is ⌘J")
    XCTAssertEqual(store.keycaps(for: .reopenClosedPage), ["shift", "command", "t"], "⇧⌘T reopens a page, as in Chrome")
    XCTAssertEqual(store.keycaps(for: .lazySearchHistory), ["command", "y"])
    XCTAssertEqual(store.keycaps(for: .newPage), ["command", "t"])
    XCTAssertEqual(store.keycaps(for: .newPageInSide), ["command", "option", "t"])
    XCTAssertEqual(store.keycaps(for: .toggleLeftPanel), ["command", "s"])
    XCTAssertEqual(store.keycaps(for: .toggleRightPanel), ["command", "\\"])
    XCTAssertEqual(store.keycaps(for: .savePage), ["command", "d"])
    XCTAssertEqual(store.keycaps(for: .focusMode), ["shift", "command", "f"])
    XCTAssertEqual(store.keycaps(for: .copyLinkMainPage), ["shift", "command", "c"])
    XCTAssertEqual(store.keycaps(for: .goToQuick), ["control", "q"])
    // Commands without a modified key keep Dew's single key while single keys are on.
    XCTAssertEqual(store.keycaps(for: .selectMainPage), ["x"])
    XCTAssertEqual(store.keycaps(for: .goBackInSideView), ["shift", "["])
    XCTAssertEqual(store.keycaps(for: .toggleMainPagePopOut), ["option", "o"])
    XCTAssertEqual(store.glyphs(for: .goBack), "⌘[")
  }

  func testClassicWithoutSingleKeysShowsNoneForSingleKeyCommands() {
    let store = makeStore(.classic, singleKeys: false)
    XCTAssertEqual(store.keycaps(for: .selectMainPage), [], "X is off: no hint")
    XCTAssertEqual(store.keycaps(for: .lazySearch), ["command", "j"], "Space and / are off; ⌘J is shown")
    XCTAssertEqual(store.keycaps(for: .goBackInSideView), [], "⇧[ counts as a single key")
    XCTAssertEqual(store.keycaps(for: .focusMode), ["shift", "command", "f"])
    XCTAssertEqual(store.keycaps(for: .copyLinkMainPage), ["shift", "command", "c"])
    XCTAssertEqual(store.keycaps(for: .goBack), ["command", "["])
    XCTAssertEqual(store.keycaps(for: .toggleMainPagePopOut), ["option", "o"])
  }

  /// Reported (a tip said ⇧→ in Classic, whose "Always the website" keeps it for the page): a key that never runs while
  /// a page has the keyboard is off, as single keys while they're off. Hints show none, Settings › Shortcuts says why; a
  /// command with a ⌘ / ⌥ / ⌃ key keeps that one. Only under "Always the website", in either style.
  func testUnderAlwaysTheWebsiteAKeyAPageKeepsIsOff() {
    let env = CommandEnvironment(context: PreviewCommandContext(), settingsPersistence: InMemorySettingsPersistence())
    let store = env.shortcuts
    env.setMappingMode(.classic)
    XCTAssertEqual(env.settings.settings.shortcutPreference, .preferWebsite, "Classic's default")
    // Single keys turned on (Classic starts with them off, and then they're off for that reason first).
    env.settings.settings.enableSingleKeyShortcuts = true
    // Classic gives these a modified key as well: that one is shown, never the single key the page keeps.
    for id: CommandID in [.sendToSideView, .toggleAssistant, .focusMode, .goToQuick, .toggleCheatSheet, .copyLinkMainPage] {
      let shown = store.displayShortcut(for: id)
      XCTAssertFalse(shown?.isSingleKey ?? true, "\(id): \(String(describing: shown))")
    }
    XCTAssertEqual(store.displayShortcut(for: .sendToSideView), Shortcut(.rightArrow, [.control, .shift]))
    XCTAssertEqual(store.offReason(Shortcut(.rightArrow, .shift), for: .sendToSideView),
                   "Off while a page has the keyboard (When shortcuts clash: Always the website).", "fn + → is End: no hold")
    XCTAssertEqual(store.offReason(Shortcut("a"), for: .toggleAssistant),
                   "Off while a page has the keyboard (When shortcuts clash: Always the website).", "macOS keeps fn with letters: no hold")
    XCTAssertEqual(store.offReason(Shortcut(.downArrow, .shift), for: .nextPageInSideView),
                   "Off while a page has the keyboard (When shortcuts clash: Always the website). Hold fn to use it there.",
                   "fn + ↓ is Page Down, which Dew reads as ↓")
    XCTAssertNil(store.offReason(Shortcut(.rightArrow, .option), for: .makeSubpage), "⌥ keys run after the page")
    // A modified key the command has is the one shown.
    XCTAssertEqual(store.keycaps(for: .lazySearch), ["command", "j"], "Space and / are off; ⌘J is shown")
    XCTAssertEqual(store.keycaps(for: .newPage), ["command", "t"])
    XCTAssertEqual(store.keycaps(for: .doneMainPage), ["command", "w"])
    XCTAssertEqual(store.displayShortcut(for: .previousWorkspace), Shortcut(.upArrow, [.command, .control]))
    // A layer-behind command's keys wait for the page and run after it, single ones too (a remap of Reload to R).
    store.setShortcuts([Shortcut("r")], for: .reloadPage)
    XCTAssertEqual(store.keycaps(for: .reloadPage), ["r"])
    XCTAssertNil(store.offReason(Shortcut("r"), for: .reloadPage))
    // With Control as the override key, holding it works for arrows and letters too.
    env.settings.settings.overrideModifier = .control
    XCTAssertEqual(store.offReason(Shortcut(.rightArrow, .shift), for: .sendToSideView),
                   "Off while a page has the keyboard (When shortcuts clash: Always the website). Hold Control to use it there.")
    XCTAssertEqual(store.offReason(Shortcut("a"), for: .toggleAssistant),
                   "Off while a page has the keyboard (When shortcuts clash: Always the website). Hold Control to use it there.")
    // But macOS keeps ⌃Space and ⌃ with a plain arrow (input sources, Mission Control, Spaces): no hold for those.
    for (shortcut, id) in [(Shortcut(.space), CommandID.lazySearch), (Shortcut(.downArrow), .nextPage), (Shortcut(.upArrow), .previousPage)] {
      XCTAssertEqual(store.offReason(shortcut, for: id), "Off while a page has the keyboard (When shortcuts clash: Always the website).",
                     "\(shortcut)")
    }
    // The other clash options give them back; and Modern with "Always the website" picked by hand has them off too.
    for preference in [ShortcutModePreference.preferDew, .preferWebsiteInFocusMode] {
      env.setShortcutPreference(preference)
      XCTAssertFalse(store.isOffOverPages(Shortcut(.rightArrow, .shift), for: .sendToSideView), "\(preference)")
      XCTAssertNil(store.offReason(Shortcut(.rightArrow, .shift), for: .sendToSideView), "\(preference)")
    }
    env.setMappingMode(.modern)
    env.setShortcutPreference(.preferWebsite)
    // Modern has only the single keys for these: none is shown.
    for id: CommandID in [.sendToSideView, .toggleAssistant, .focusMode, .goToQuick] {
      XCTAssertEqual(store.keycaps(for: id), [], "\(id): Modern, Always the website picked by hand")
    }
    // Single keys off says that first.
    env.setMappingMode(.classic)
    env.settings.settings.enableSingleKeyShortcuts = false
    XCTAssertEqual(store.offReason(Shortcut("a"), for: .toggleAssistant), "Single-key shortcuts are off")
  }

  func testARebindIsShownInBothMappings() {
    for mode in [ShortcutMappingMode.modern, .classic] {
      let store = makeStore(mode)
      store.setShortcuts([Shortcut("b", [.command, .option])], for: .goBack)
      XCTAssertEqual(store.keycaps(for: .goBack), ["command", "option", "b"], "\(mode): the user's key, not ⌘[ / [")
      store.setShortcuts([Shortcut("e", .command)], for: .doneMainPage)
      XCTAssertEqual(store.keycaps(for: .doneMainPage), ["command", "e"], "\(mode)")
      store.resetToDefault(.goBack)
      XCTAssertEqual(store.keycaps(for: .goBack), mode == .modern ? ["["] : ["command", "["], "\(mode): back to the default")
    }
  }

  func testARebindKeepsTheUsersOrderButClassicPrefersAModifiedKey() {
    let modern = makeStore(.modern)
    modern.update(Shortcut("b", .option), replacing: nil, for: .selectMainPage)
    XCTAssertEqual(modern.keycaps(for: .selectMainPage), ["x"], "the user kept X first")
    let classic = makeStore(.classic)
    classic.update(Shortcut("b", .option), replacing: nil, for: .selectMainPage)
    XCTAssertEqual(classic.keycaps(for: .selectMainPage), ["option", "b"])
  }

  func testAnUnboundCommandShowsNone() {
    for mode in [ShortcutMappingMode.modern, .classic] {
      let store = makeStore(mode)
      store.setShortcuts([], for: .goBack)
      XCTAssertEqual(store.keycaps(for: .goBack), [], "\(mode): unbound, even though ⌘[ still goes back in Classic")
      store.clear(Shortcut("r", .command), for: .reloadPage)
      XCTAssertNil(store.displayShortcut(for: .reloadPage), "\(mode)")
    }
  }

  func testHintsFollowAModeSwitchAndARebindLive() {
    let store = makeStore(.modern)
    XCTAssertEqual(store.keycaps(for: .goBack), ["["])

    let changed = ChangeFlag()
    withObservationTracking { _ = store.keycaps(for: .goBack) } onChange: { changed.value = true }
    store.settings.settings.shortcutMappingMode = .classic
    store.rebuild()
    XCTAssertTrue(changed.value, "a view reading the hint redraws on a mode switch")
    XCTAssertEqual(store.keycaps(for: .goBack), ["command", "["])

    changed.value = false
    withObservationTracking { _ = store.keycaps(for: .goBack) } onChange: { changed.value = true }
    store.setShortcuts([Shortcut("b", .command)], for: .goBack)
    XCTAssertTrue(changed.value, "and on a rebind")
    XCTAssertEqual(store.keycaps(for: .goBack), ["command", "b"])

    changed.value = false
    withObservationTracking { _ = store.keycaps(for: .selectMainPage) } onChange: { changed.value = true }
    store.settings.settings.enableSingleKeyShortcuts = false
    XCTAssertTrue(changed.value, "and when single keys are turned off")
    XCTAssertEqual(store.keycaps(for: .selectMainPage), [])
  }

  func testEveryTwinHoldsABrowserShortcutInClassicOnly() {
    let classic = makeStore(.classic), modern = makeStore(.modern)
    for (command, twin) in DefaultShortcuts.activePageTwins {
      XCTAssertTrue(classic.shortcuts(for: twin).contains { DefaultShortcuts.isBrowserShortcut($0, for: twin) }, "\(twin)")
      XCTAssertNotEqual(modern.displayShortcut(for: command), classic.displayShortcut(for: command), "\(command)")
    }
  }

  func testCommandBarRowsFollowTheModeSwitch() throws {
    let env = CommandEnvironment(context: PreviewCommandContext.sample(), settingsPersistence: InMemorySettingsPersistence())
    let row = try XCTUnwrap(env.row(.goBack))
    XCTAssertEqual(env.rowShortcutStrings(.goBack, row: row), ["["])
    env.setMappingMode(.classic)
    XCTAssertEqual(env.rowShortcutStrings(.goBack, row: row), ["command", "["])
  }

  /// A row's fixed shortcut is labelled once: under a custom table swapping W and Z, Classic's "Mark mini-window as
  /// done" shows ⌘Z, the key that works (Done's ⌘W, moved), not ⌘W (labelled twice).
  func testARowsFixedShortcutIsLabelledOnce() throws {
    let env = CommandEnvironment(context: PreviewCommandContext.sample(), settingsPersistence: InMemorySettingsPersistence())
    env.setMappingMode(.classic)
    env.shortcuts.customLayoutTables = KeyboardLayouts.parseCustom(Data(#"{"always": {"w": "z", "z": "w"}}"#.utf8))
    env.shortcuts.rebuild()
    XCTAssertEqual(env.shortcuts.keycaps(for: .doneMainPage), ["command", "z"])
    let row = try XCTUnwrap(env.row(.markMiniWindowAsDone))
    XCTAssertEqual(env.rowShortcutStrings(.markMiniWindowAsDone, row: row), ["command", "z"])
    let newDoc = try XCTUnwrap(env.row(.newDocsCreateWorkspace))
    XCTAssertEqual(env.rowShortcutStrings(.newDocsCreateWorkspace, row: newDoc), env.shortcuts.keycaps(for: .createWorkspace))
    XCTAssertEqual(env.shortcuts.keycaps(for: .createWorkspace), ["command", "control", "n"], "N isn't moved")
  }

  /// Classic prefers a key with ⌘ / ⌥ / ⌃: Make subpage ⌥→ (Classic's own), not the ⇧> alias.
  func testClassicPrefersAModifiedKeyOverASingleKeyAlias() {
    let store = makeStore(.classic)
    XCTAssertEqual(store.glyphs(for: .makeSubpage), "⌥→")
    XCTAssertEqual(store.glyphs(for: .removeSubpage), "⌥←")
    XCTAssertEqual(makeStore(.modern).glyphs(for: .makeSubpage), makeStore(.modern).hintShortcut(for: .makeSubpage)?.glyphDescription)
  }

  /// Modern's tooltips show what the fixed table did (`TopBarShortcut`, removed), but where that table named a key the
  /// command doesn't have.
  func testModernTooltipsMatchTheOldTable() {
    let store = makeStore(.modern)
    let old: [(CommandID, [String])] = [
      (.toggleLeftPanel, ["command", "arrow.left"]), (.toggleRightPanel, ["command", "arrow.right"]), (.lazySearch, ["space"]),
      (.goBack, ["["]), (.goForward, ["]"]), (.goBackInSideView, ["shift", "["]), (.goForwardInSideView, ["shift", "]"]),
      (.focusMode, ["f"]), (.toggleAssistant, ["a"]), (.editMainPageLink, ["option", "space"]),
      (.editSidePageLink, ["shift", "option", "space"]), (.copyLinkMainPage, ["l"]), (.copyLinkSidePage, ["shift", "l"]),
      (.reloadPage, ["command", "r"]), (.summarizeMainPage, ["s"]), (.summarizeSidePage, ["shift", "s"]),
      (.togglePipInMainPage, ["o"]), (.togglePipInSidePage, ["shift", "o"]),
      (.doneMainPage, ["d"]), (.doneSidePage, ["shift", "d"]), (.toggleMainPagePopOut, ["option", "o"]),
      (.toggleSidePagePopOut, ["shift", "option", "o"]), (.goBackToMainPinnedUrl, ["control", "r"]),
      (.goBackToSidePinnedUrl, ["shift", "control", "r"]), (.newPage, ["command", "t"]), (.favoriteExtensionsLauncher, ["e"]),
    ]
    for (command, keys) in old { XCTAssertEqual(store.keycaps(for: command), keys, "\(command)") }
    // The old table's ⌘N is New workspace's browser alias; Modern's own key is W (rows and menus showed W already).
    XCTAssertEqual(store.keycaps(for: .createWorkspace), ["w"])
    // ⇧⌘T is Reopen closed page's: New page in the side has no shortcut.
    XCTAssertEqual(store.keycaps(for: .newPageInSide), [])
  }

  /// Every walkthrough step and contextual tip command resolves to the right keycaps in both Modern and Classic
  /// modes (including the Classic v1 shortcuts and Tidy's Undo key).
  func testWalkthroughAndTipCommandsFollowModernAndClassicModes() {
    let modern = makeStore(.modern)
    let classic = makeStore(.classic)
    let expected: [(CommandID, modern: [String], classic: [String])] = [
      (.doneMainPage, ["d"], ["command", "w"]),
      (.goToQuick, ["q"], ["control", "q"]),
      (.toggleAssistant, ["a"], ["command", "option", "a"]),
      (.sendToSideView, ["shift", "arrow.right"], ["shift", "control", "arrow.right"]),
      (.undoLastAction, ["z"], ["command", "z"]),
      (.focusMode, ["f"], ["shift", "command", "f"]),
      (.showShelves, ["option", "b"], ["shift", "command", "b"]),
      (.toggleCheatSheet, ["c"], ["command", "/"]),
      (.previousWorkspace, ["command", "arrow.up"], ["command", "control", "arrow.up"]),
      (.nextWorkspace, ["command", "arrow.down"], ["command", "control", "arrow.down"]),
      (.showAllWorkspaces, ["shift", "command", "a"], ["shift", "command", "a"]),
      (.toggleMainPagePopOut, ["option", "o"], ["option", "o"]),
    ]
    for (command, mod, trad) in expected {
      XCTAssertEqual(modern.keycaps(for: command), mod, "modern \(command)")
      XCTAssertEqual(classic.keycaps(for: command), trad, "classic \(command)")
    }
    // Lazy Search shows Space in Modern and ⌘T (via `.newPage`) in Classic.
    XCTAssertEqual(modern.keycaps(for: .lazySearch), ["space"])
    XCTAssertEqual(classic.keycaps(for: .newPage), ["command", "t"])
  }
}
