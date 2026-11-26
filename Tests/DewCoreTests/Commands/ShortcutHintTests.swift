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
    XCTAssertEqual(store.keycaps(for: .lazySearch), ["space"])
    XCTAssertEqual(store.keycaps(for: .newPage), ["command", "t"])
    XCTAssertEqual(store.keycaps(for: .reloadPage), ["command", "r"])
    XCTAssertEqual(store.keycaps(for: .toggleLeftPanel), ["command", "arrow.left"])
    XCTAssertEqual(store.keycaps(for: .goToWorkspace(2)), ["command", "3"])
  }

  func testTraditionalShowsTheBrowsersKeys() {
    let store = makeStore(.traditional)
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
    XCTAssertEqual(store.keycaps(for: .undoLastAction), ["command", "z"], "⌘Z (⇧⌘T is Reopen closed page's)")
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

  func testTraditionalWithoutSingleKeysShowsNoneForSingleKeyCommands() {
    let store = makeStore(.traditional, singleKeys: false)
    XCTAssertEqual(store.keycaps(for: .selectMainPage), [], "X is off: no hint")
    XCTAssertEqual(store.keycaps(for: .lazySearch), [])
    XCTAssertEqual(store.keycaps(for: .goBackInSideView), [], "⇧[ counts as a single key")
    XCTAssertEqual(store.keycaps(for: .focusMode), ["shift", "command", "f"])
    XCTAssertEqual(store.keycaps(for: .copyLinkMainPage), ["shift", "command", "c"])
    XCTAssertEqual(store.keycaps(for: .goBack), ["command", "["])
    XCTAssertEqual(store.keycaps(for: .toggleMainPagePopOut), ["option", "o"])
  }

  func testARebindIsShownInBothMappings() {
    for mode in [ShortcutMappingMode.modern, .traditional] {
      let store = makeStore(mode)
      store.setShortcuts([Shortcut("b", [.command, .option])], for: .goBack)
      XCTAssertEqual(store.keycaps(for: .goBack), ["command", "option", "b"], "\(mode): the user's key, not ⌘[ / [")
      store.setShortcuts([Shortcut("e", .command)], for: .doneMainPage)
      XCTAssertEqual(store.keycaps(for: .doneMainPage), ["command", "e"], "\(mode)")
      store.resetToDefault(.goBack)
      XCTAssertEqual(store.keycaps(for: .goBack), mode == .modern ? ["["] : ["command", "["], "\(mode): back to the default")
    }
  }

  func testARebindKeepsTheUsersOrderButTraditionalPrefersAModifiedKey() {
    let modern = makeStore(.modern)
    modern.update(Shortcut("b", .option), replacing: nil, for: .selectMainPage)
    XCTAssertEqual(modern.keycaps(for: .selectMainPage), ["x"], "the user kept X first")
    let traditional = makeStore(.traditional)
    traditional.update(Shortcut("b", .option), replacing: nil, for: .selectMainPage)
    XCTAssertEqual(traditional.keycaps(for: .selectMainPage), ["option", "b"])
  }

  func testAnUnboundCommandShowsNone() {
    for mode in [ShortcutMappingMode.modern, .traditional] {
      let store = makeStore(mode)
      store.setShortcuts([], for: .goBack)
      XCTAssertEqual(store.keycaps(for: .goBack), [], "\(mode): unbound, even though ⌘[ still goes back in Traditional")
      store.clear(Shortcut("r", .command), for: .reloadPage)
      XCTAssertNil(store.displayShortcut(for: .reloadPage), "\(mode)")
    }
  }

  func testHintsFollowAModeSwitchAndARebindLive() {
    let store = makeStore(.modern)
    XCTAssertEqual(store.keycaps(for: .goBack), ["["])

    let changed = ChangeFlag()
    withObservationTracking { _ = store.keycaps(for: .goBack) } onChange: { changed.value = true }
    store.settings.settings.shortcutMappingMode = .traditional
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

  func testEveryTwinHoldsABrowserShortcutInTraditionalOnly() {
    let traditional = makeStore(.traditional), modern = makeStore(.modern)
    for (command, twin) in DefaultShortcuts.activePageTwins {
      XCTAssertTrue(traditional.shortcuts(for: twin).contains { DefaultShortcuts.isBrowserShortcut($0, for: twin) }, "\(twin)")
      XCTAssertNotEqual(modern.displayShortcut(for: command), traditional.displayShortcut(for: command), "\(command)")
    }
  }

  func testCommandBarRowsFollowTheModeSwitch() throws {
    let env = CommandEnvironment(context: PreviewCommandContext.sample(), settingsPersistence: InMemorySettingsPersistence())
    let row = try XCTUnwrap(env.row(.goBack))
    XCTAssertEqual(env.rowShortcutStrings(.goBack, row: row), ["["])
    env.setMappingMode(.traditional)
    XCTAssertEqual(env.rowShortcutStrings(.goBack, row: row), ["command", "["])
  }

  /// A row's fixed shortcut is labelled once: under a custom table swapping W and Z, Traditional's "Mark mini-window as
  /// done" shows ⌘Z, the key that works (Done's ⌘W, moved), not ⌘W (labelled twice).
  func testARowsFixedShortcutIsLabelledOnce() throws {
    let env = CommandEnvironment(context: PreviewCommandContext.sample(), settingsPersistence: InMemorySettingsPersistence())
    env.setMappingMode(.traditional)
    env.shortcuts.customLayoutTables = KeyboardLayouts.parseCustom(Data(#"{"always": {"w": "z", "z": "w"}}"#.utf8))
    env.shortcuts.rebuild()
    XCTAssertEqual(env.shortcuts.keycaps(for: .doneMainPage), ["command", "z"])
    let row = try XCTUnwrap(env.row(.markMiniWindowAsDone))
    XCTAssertEqual(env.rowShortcutStrings(.markMiniWindowAsDone, row: row), ["command", "z"])
    let newDoc = try XCTUnwrap(env.row(.newDocsCreateWorkspace))
    XCTAssertEqual(env.rowShortcutStrings(.newDocsCreateWorkspace, row: newDoc), env.shortcuts.keycaps(for: .createWorkspace))
    XCTAssertEqual(env.shortcuts.keycaps(for: .createWorkspace), ["command", "control", "n"], "N isn't moved")
  }

  /// Traditional prefers a key with ⌘ / ⌥ / ⌃: Make subpage ⌥→ (Traditional's own), not the ⇧> alias.
  func testTraditionalPrefersAModifiedKeyOverASingleKeyAlias() {
    let store = makeStore(.traditional)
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
      (.toggleSidePagePopOut, ["shift", "option", "o"]), (.goBackToMainLockedUrl, ["control", "r"]),
      (.goBackToSideLockedUrl, ["shift", "control", "r"]), (.newPage, ["command", "t"]), (.favoriteExtensionsLauncher, ["e"]),
    ]
    for (command, keys) in old { XCTAssertEqual(store.keycaps(for: command), keys, "\(command)") }
    // The old table's ⌘N is New workspace's browser alias; Modern's own key is W (rows and menus showed W already).
    XCTAssertEqual(store.keycaps(for: .createWorkspace), ["w"])
    // ⇧⌘T reopens a page: New page in the side has no shortcut.
    XCTAssertEqual(store.keycaps(for: .newPageInSide), [])
  }

  /// Every walkthrough step and contextual tip command resolves to the right keycaps in both Modern and Traditional
  /// modes (including the Classic v1 shortcuts and Tidy's Undo key).
  func testWalkthroughAndTipCommandsFollowModernAndTraditionalModes() {
    let modern = makeStore(.modern)
    let traditional = makeStore(.traditional)
    let expected: [(CommandID, modern: [String], traditional: [String])] = [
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
      XCTAssertEqual(traditional.keycaps(for: command), trad, "traditional \(command)")
    }
    // Lazy Search shows Space in Modern and ⌘T (via `.newPage`) in Traditional.
    XCTAssertEqual(modern.keycaps(for: .lazySearch), ["space"])
    XCTAssertEqual(traditional.keycaps(for: .newPage), ["command", "t"])
  }
}
