import XCTest
@testable import DewCore

@MainActor
final class ShortcutStoreTests: XCTestCase {
  private func makeStore(_ settings: CommandSettings = CommandSettings(), layoutID: String? = nil) -> (ShortcutStore, InMemorySettingsPersistence) {
    let persistence = InMemorySettingsPersistence(settings)
    let store = ShortcutStore(settings: CommandSettingsStore(persistence: persistence), remappableOrder: CommandRegistry.standard.remappableOrder,
                              layoutID: layoutID)
    return (store, persistence)
  }

  // MARK: Typing indicator

  /// The typing ring and "Currently typing" icon: Modern always, Traditional only with single-key shortcuts on.
  func testTypingIndicatorHiddenOnlyInTraditionalWithoutSingleKeys() {
    var settings = CommandSettings()
    XCTAssertTrue(settings.showsTypingIndicator, "Modern")
    settings.enableSingleKeyShortcuts = false
    XCTAssertTrue(settings.showsTypingIndicator, "Modern, single keys off (only through `dew settings`)")
    settings.shortcutMappingMode = .traditional
    XCTAssertFalse(settings.showsTypingIndicator, "Traditional, single keys off")
    settings.enableSingleKeyShortcuts = true
    XCTAssertTrue(settings.showsTypingIndicator, "Traditional, single keys on (its default)")
  }

  // MARK: Defaults

  /// The defaults are kept per mapping mode (every Shortcuts row asks for them when it's drawn): the kept mapping is the
  /// mode's own, and switching the mode gives the other mode's, as `isDefault` and `isDefaultMapping` see them.
  func testDefaultMappingFollowsTheModeAndIsDefaultUsesIt() {
    let (store, _) = makeStore()
    XCTAssertEqual(store.defaultStandardMapping, DefaultShortcuts.defaults(for: .modern))
    XCTAssertEqual(store.defaultStandardMapping, DefaultShortcuts.defaults(for: .modern), "asked again: the same mapping")
    XCTAssertTrue(store.isDefault(.reloadPage))
    XCTAssertTrue(store.isDefaultMapping)

    store.setShortcuts([Shortcut("8", [.control, .option, .shift])], for: .reloadPage)
    XCTAssertFalse(store.isDefault(.reloadPage), "changed")
    XCTAssertTrue(store.isDefault(.nextPage), "another command keeps its defaults")
    XCTAssertFalse(store.isDefaultMapping)
    store.resetToDefault(.reloadPage)
    XCTAssertTrue(store.isDefault(.reloadPage), "reverted")

    store.settings.settings.shortcutMappingMode = .traditional
    store.rebuild()
    XCTAssertEqual(store.defaultStandardMapping, DefaultShortcuts.defaults(for: .traditional), "Traditional's defaults once switched")
    XCTAssertNotEqual(DefaultShortcuts.defaults(for: .traditional), DefaultShortcuts.defaults(for: .modern))
    XCTAssertTrue(store.isDefaultMapping, "Traditional's mapping is its defaults")
    for entry in store.standardMapping.entries { XCTAssertTrue(store.isDefault(entry.id), "\(entry.id.rawValue) in Traditional") }

    store.settings.settings.shortcutMappingMode = .modern
    store.rebuild()
    XCTAssertEqual(store.defaultStandardMapping, DefaultShortcuts.defaults(for: .modern), "and Modern's back")
    XCTAssertTrue(store.isDefaultMapping)
  }

  func testModernDefaultsTableSpotChecks() {
    let (store, _) = makeStore()
    XCTAssertEqual(store.shortcuts(for: .lazySearch), [Shortcut(.space), Shortcut("/")])
    XCTAssertEqual(store.shortcuts(for: .doneMainPage), [Shortcut("d"), Shortcut("d", .command)])
    XCTAssertEqual(store.shortcuts(for: .lazySearchCommands), [Shortcut("k", .command)])
    XCTAssertEqual(store.shortcuts(for: .nextPage), [Shortcut(.downArrow), Shortcut("j")])
    XCTAssertEqual(store.shortcuts(for: .goToWorkspace(0)), [Shortcut("1", .command)])
    XCTAssertEqual(store.shortcuts(for: .goToWorkspace(8)), [Shortcut("9", .command)])
    XCTAssertEqual(store.shortcuts(for: .goToApplet(0)), [Shortcut("1", .option)])
    XCTAssertEqual(store.shortcuts(for: .goToApplet(5)), [Shortcut("6", .option)])
    XCTAssertEqual(store.shortcuts(for: .goToApplet(6)), [], "six applets at most")
    XCTAssertEqual(store.shortcuts(for: .reloadPage), [Shortcut("r", .command)])
    XCTAssertEqual(store.shortcuts(for: .toggleLeftPanel), [Shortcut(.leftArrow, .command)])
    XCTAssertEqual(store.shortcuts(for: .windowFullscreen), [Shortcut("f", [.command, .control])])
    // Priority order: first entry is the inspector.
    XCTAssertEqual(store.standardMapping.entries.first?.id, .showInspectorMain)
  }

  /// The removed Bookface command: its Y is unbound, and a saved remap naming it is ignored, not an error: it stays in
  /// the settings untouched, counts as no remap and binds nothing.
  func testASavedRemapForTheRemovedBookfaceCommandIsIgnored() {
    var settings = CommandSettings()
    settings.remappedCommands["openBookfacePage"] = [Shortcut("y"), Shortcut("b", [.command, .option])]
    for mode in [ShortcutMappingMode.modern, .traditional] {
      settings.shortcutMappingMode = mode
      let (store, _) = makeStore(settings)
      XCTAssertTrue(store.shortcuts(for: CommandID(rawValue: "openBookfacePage")).isEmpty, "\(mode)")
      XCTAssertNil(store.appMapping.entries.first { $0.shortcuts.contains(Shortcut("y")) }, "\(mode): Y binds nothing")
      XCTAssertNil(store.appMapping.entries.first { $0.shortcuts.contains(Shortcut("b", [.command, .option])) }, "\(mode)")
      XCTAssertEqual(store.remappedCount, 0, "\(mode)")
      XCTAssertNotNil(store.settings.settings.remappedCommands["openBookfacePage"], "\(mode): left as it was")
    }
  }

  func testModernKeepsOnlyModernClassicAliasesAsLayerBehind() {
    let (store, _) = makeStore()
    let newPage = store.shortcuts(for: .newPage)
    XCTAssertEqual(newPage, [Shortcut("t", .command)])
    XCTAssertTrue(newPage[0].reserved, "before the page, as in Traditional (2026-10-24)")
    XCTAssertFalse(newPage[0].layerBehind)
    XCTAssertEqual(store.shortcuts(for: .undoLastAction), [Shortcut("z"), Shortcut("z", .command)])
    XCTAssertNil(store.standardMapping[.reopenClosedPage], "⇧⌘T is Traditional's; Modern reopens a page with Undo")
    XCTAssertNil(store.standardMapping[.nextPageInActive], "Sidebar-order browser aliases stay Traditional-only")
    // ⇧W first (the one shown), ⌃W, and ⇧⌘N in Modern too.
    XCTAssertEqual(store.shortcuts(for: .createPrivateWorkspace), [Shortcut("w", .shift), Shortcut("w", .control), Shortcut("n", [.command, .shift])])
    XCTAssertTrue(store.shortcuts(for: .createPrivateWorkspace)[2].layerBehind)
    XCTAssertEqual(store.displayShortcut(for: .createPrivateWorkspace), Shortcut("w", .shift))
    XCTAssertEqual(store.shortcuts(for: .makeSubpage), [Shortcut(.rightArrow, .option), Shortcut(">", .shift)])
  }

  func testTraditionalAddsAllClassicShortcuts() {
    var settings = CommandSettings()
    settings.shortcutMappingMode = .traditional
    let (store, _) = makeStore(settings)
    XCTAssertTrue(store.conflictingShortcuts.isEmpty, "Classic v1 defaults have zero conflicts")
    XCTAssertEqual(store.shortcuts(for: .undoLastAction), [Shortcut("z"), Shortcut("z", .command)])
    XCTAssertEqual(store.shortcuts(for: .reopenClosedPage), [Shortcut("t", [.command, .shift])], "⇧⌘T reopens the closed page, not Undo")
    XCTAssertEqual(store.shortcuts(for: .nextPageInActive), [Shortcut("]", [.command, .shift]),
                                                             Shortcut(.rightArrow, [.command, .option]), Shortcut(.pageDown, .control)])
    XCTAssertEqual(store.shortcuts(for: .previousPageInActive), [Shortcut("[", [.command, .shift]),
                                                                 Shortcut(.leftArrow, [.command, .option]), Shortcut(.pageUp, .control)])
    XCTAssertEqual(store.shortcuts(for: .goBackInActive), [Shortcut("[", .command), Shortcut(.leftArrow, .command)])
    XCTAssertEqual(store.shortcuts(for: .goForwardInActive), [Shortcut("]", .command), Shortcut(.rightArrow, .command)])
    // Windows, Search from anywhere, Workspaces & Quick.
    XCTAssertEqual(store.shortcuts(for: .newWindow), [Shortcut("n", .command)])
    XCTAssertEqual(store.shortcuts(for: .newPrivateWindow), [Shortcut("n", [.command, .shift])])
    XCTAssertEqual(store.shortcuts(for: .searchFromAnyApp), [Shortcut("n", [.command, .option])])
    XCTAssertEqual(store.shortcuts(for: .createWorkspace), [Shortcut("n", [.command, .control]), Shortcut("w")])
    XCTAssertEqual(store.shortcuts(for: .createPrivateWorkspace), [Shortcut("n", [.command, .control, .shift]), Shortcut("w", .shift), Shortcut("w", .control)])
    XCTAssertEqual(store.displayShortcut(for: .createPrivateWorkspace), Shortcut("n", [.command, .control, .shift]))
    XCTAssertEqual(store.shortcuts(for: .goToQuick), [Shortcut("q", .control), Shortcut("q")])
    XCTAssertEqual(store.shortcuts(for: .goToPage(0)), [Shortcut("1", .command)])
    XCTAssertEqual(store.shortcuts(for: .goToPage(8)), [Shortcut("9", .command)])
    XCTAssertEqual(store.shortcuts(for: .goToWorkspace(0)), [Shortcut("1", .control)])
    XCTAssertEqual(store.shortcuts(for: .goToWorkspace(8)), [Shortcut("9", .control)])
    XCTAssertEqual(store.shortcuts(for: .previousWorkspace), [Shortcut(.upArrow, [.command, .control])])
    XCTAssertEqual(store.shortcuts(for: .nextWorkspace), [Shortcut(.downArrow, [.command, .control])])
    XCTAssertEqual(store.shortcuts(for: .moveWorkspaceUp), [Shortcut(.upArrow, [.command, .control, .option])])
    XCTAssertEqual(store.shortcuts(for: .moveWorkspaceDown), [Shortcut(.downArrow, [.command, .control, .option])])
    // Side page & Split view.
    XCTAssertEqual(store.shortcuts(for: .newPageInSide), [Shortcut("t", [.command, .option])])
    XCTAssertEqual(store.shortcuts(for: .toggleLeftPanel), [Shortcut("s", .command)])
    XCTAssertEqual(store.shortcuts(for: .toggleRightPanel), [Shortcut("\\", .command)])
    XCTAssertEqual(store.shortcuts(for: .sendToSideView), [Shortcut(.rightArrow, [.control, .shift]), Shortcut(.rightArrow, .shift)])
    XCTAssertEqual(store.shortcuts(for: .sendToMainView), [Shortcut(.leftArrow, [.control, .shift]), Shortcut(.leftArrow, .shift)])
    XCTAssertEqual(store.shortcuts(for: .toggleFocus), [Shortcut(";", .command)])
    // Dew tools, Shelves, Dew Agent & Chrome parity.
    XCTAssertEqual(store.shortcuts(for: .savePage), [Shortcut("d", .command), Shortcut("b")])
    XCTAssertEqual(store.shortcuts(for: .doneMainPage), [Shortcut("d")], "⌘D no longer closes the page in Classic")
    XCTAssertEqual(store.shortcuts(for: .showShelves), [Shortcut("b", [.command, .shift]), Shortcut("b", .option)])
    XCTAssertEqual(store.shortcuts(for: .copyLinkMainPage), [Shortcut("c", [.command, .shift]), Shortcut("l")])
    XCTAssertEqual(store.shortcuts(for: .toggleAssistant), [Shortcut("a", [.command, .option]), Shortcut("a")])
    XCTAssertEqual(store.shortcuts(for: .summarizeMainPage), [Shortcut("s", [.command, .option]), Shortcut("s")])
    XCTAssertEqual(store.shortcuts(for: .focusMode), [Shortcut("f", [.command, .shift]), Shortcut("f")])
    XCTAssertEqual(store.shortcuts(for: .togglePipInMainPage), [Shortcut("o", [.command, .option]), Shortcut("o")])
    XCTAssertEqual(store.shortcuts(for: .toggleCheatSheet), [Shortcut("/", .command), Shortcut("c")])
    XCTAssertEqual(store.shortcuts(for: .toggleDownloadsManager), [Shortcut("j", [.command, .shift])])
    XCTAssertEqual(store.shortcuts(for: .forceReloadPage), [Shortcut("r", [.command, .shift])])
    XCTAssertEqual(store.shortcuts(for: .newFolder), [Shortcut("g", [.command, .option])])
    XCTAssertEqual(store.shortcuts(for: .moveMainPage), [Shortcut("m", [.command, .shift]), Shortcut("m")])
    XCTAssertEqual(store.shortcuts(for: .duplicateMainPage), [Shortcut("d", [.command, .shift])])
    XCTAssertEqual(store.shortcuts(for: .toggleLockPage), [Shortcut("l", [.command, .option])])
    XCTAssertEqual(store.shortcuts(for: .favoriteExtensionsLauncher), [Shortcut("e", [.command, .option]), Shortcut("e")])
    XCTAssertEqual(store.shortcuts(for: .openPasswordManager), [Shortcut("p", [.command, .option]), Shortcut("p")])
  }

  /// Traditional follows Chrome's order: its reserved shortcuts run before the page, its others after it; Dew's own
  /// keep theirs.
  func testTraditionalGivesChromesShortcutsChromesOrder() {
    var settings = CommandSettings()
    settings.shortcutMappingMode = .traditional
    let (store, _) = makeStore(settings)
    func flags(_ id: CommandID, _ shortcut: Shortcut) -> (reserved: Bool, layerBehind: Bool)? {
      store.appMapping[id]?.first { $0 == shortcut }.map { ($0.reserved, $0.layerBehind) }
    }
    for chrome in DefaultShortcuts.chrome {
      let found = flags(chrome.command, chrome.shortcut)
      XCTAssertNotNil(found, "\(chrome.command) \(chrome.shortcut)")
      XCTAssertEqual(found?.reserved, chrome.priority == .reserved, "\(chrome.command) \(chrome.shortcut)")
      XCTAssertEqual(found?.layerBehind, chrome.priority == .pageFirst, "\(chrome.command) \(chrome.shortcut)")
    }
    XCTAssertEqual(flags(.newPage, Shortcut("t", .command))?.reserved, true)
    XCTAssertEqual(flags(.newWindow, Shortcut("n", .command))?.reserved, true)
    XCTAssertEqual(flags(.newPrivateWindow, Shortcut("n", [.command, .shift]))?.reserved, true)
    XCTAssertEqual(flags(.closeWindow, Shortcut("w", [.command, .shift]))?.reserved, true)
    XCTAssertEqual(flags(.zoomIn, Shortcut("=", .command))?.layerBehind, true)
    XCTAssertEqual(flags(.undoLastAction, Shortcut("z", .command))?.layerBehind, true, "⌘Z isn't Chrome's: layer-behind, as before")
    XCTAssertEqual(flags(.undoLastAction, Shortcut("z", .command))?.reserved, false)
    XCTAssertEqual(flags(.savePage, Shortcut("d", .command))?.layerBehind, true, "Chrome's ⌘D bookmark → Save page is page-first")
    XCTAssertEqual(flags(.goToPage(0), Shortcut("1", .command))?.layerBehind, true, "Chrome's ⌘1 tab jump is page-first")
    XCTAssertEqual(flags(.goToWorkspace(0), Shortcut("1", .control))?.layerBehind, false, "Dew's ⌃1 workspace jump")
    XCTAssertEqual(flags(.toggleLeftPanel, Shortcut("s", .command))?.layerBehind, false, "Dew's ⌘S sidebar toggle")
    XCTAssertEqual(store.miniWindowMapping[.doneActivePage]?.first?.reserved, true, "⌘W in a mini-window too")
  }

  /// Modern keeps its order: the classic aliases it has are layer-behind, zoom runs before the page; ⌘T only is
  /// reserved.
  func testModernKeepsItsOrderButNewPageIsReserved() {
    let (store, _) = makeStore()
    XCTAssertEqual(store.appMapping.pairs.filter { $0.shortcut.reserved }.map(\.id), [.newPage, .recentPageNext, .recentPagePrevious])
    XCTAssertEqual(store.appMapping[.newPage]?.first { $0 == Shortcut("t", .command) }?.layerBehind, false)
    XCTAssertEqual(store.appMapping[.createPrivateWorkspace]?.first { $0 == Shortcut("n", [.command, .shift]) }?.layerBehind, true)
    XCTAssertEqual(store.appMapping[.editActivePageLink]?.first { $0 == Shortcut("l", .command) }?.layerBehind, true)
    XCTAssertEqual(store.appMapping[.doneActivePage]?.first?.layerBehind, true)
    XCTAssertEqual(store.appMapping[.zoomIn]?.first?.layerBehind, false)
    XCTAssertNil(store.standardMapping[.previousPageInActive])
  }

  /// Remaps don't persist the order: a remapped command's Chrome shortcut keeps it, also under a keyboard layout.
  func testTraditionalRemapKeepsChromesOrder() {
    var settings = CommandSettings()
    settings.shortcutMappingMode = .traditional
    let (store, persistence) = makeStore(settings)
    store.update(Shortcut("u", [.control, .option]), replacing: nil, for: .reopenClosedPage)
    XCTAssertEqual(store.appMapping[.reopenClosedPage]?.first { $0 == Shortcut("t", [.command, .shift]) }?.reserved, true)
    let reloaded = ShortcutStore(settings: CommandSettingsStore(persistence: persistence), remappableOrder: CommandRegistry.standard.remappableOrder,
                                 layoutID: "com.apple.keylayout.French")
    XCTAssertEqual(reloaded.appMapping[.reopenClosedPage]?.first { $0 == Shortcut("t", [.command, .shift]) }?.reserved, true)
    XCTAssertEqual(reloaded.appMapping[.nextPageInActive]?.first?.reserved, true)
  }

  /// A remap of Undo saved while ⇧⌘T was Undo's lists ⇧⌘T: in Traditional the key is Reopen closed page's now, so Undo
  /// doesn't hold it or hint it; in Modern (no Reopen closed page key) it stays Undo's, as saved.
  func testASavedUndoRemapGivesShiftCommandTToReopenClosedPage() {
    var settings = CommandSettings()
    settings.shortcutMappingMode = .traditional
    settings.remappedCommands["undoLastAction"] = [Shortcut("u"), Shortcut("t", [.command, .shift]), Shortcut("z", .command)]
    let (store, persistence) = makeStore(settings)
    XCTAssertEqual(store.shortcuts(for: .undoLastAction), [Shortcut("u"), Shortcut("z", .command)])
    XCTAssertEqual(store.shortcuts(for: .reopenClosedPage), [Shortcut("t", [.command, .shift])])
    XCTAssertEqual(store.hintShortcut(for: .undoLastAction), Shortcut("z", .command), "the toast's Undo hint isn't ⇧⌘T")
    XCTAssertEqual(persistence.load()?.remappedCommands["undoLastAction"]?.count ?? 3, 3, "what was saved isn't rewritten")
    store.settings.settings.shortcutMappingMode = .modern
    store.rebuild()
    XCTAssertEqual(store.shortcuts(for: .undoLastAction), [Shortcut("u"), Shortcut("t", [.command, .shift]), Shortcut("z", .command)])
  }

  /// A remap recorded in Traditional doesn't take Chrome's order into Modern: its kept shortcuts get Modern's.
  func testRemapRecordedInTraditionalGetsModernsOrderInModern() {
    var settings = CommandSettings()
    settings.shortcutMappingMode = .traditional
    let (store, _) = makeStore(settings)
    store.update(Shortcut("u", [.control, .option]), replacing: nil, for: .reopenClosedPage)
    store.update(Shortcut("u", .shift), replacing: nil, for: .newWindow)
    XCTAssertTrue(store.shortcuts(for: .newWindow).contains(Shortcut("u", .shift)))
    XCTAssertEqual(store.appMapping[.newWindow]?.first { $0 == Shortcut("n", .command) }?.reserved, true)
    store.settings.settings.shortcutMappingMode = .modern
    store.rebuild()
    XCTAssertEqual(store.appMapping[.reopenClosedPage]?.contains(Shortcut("t", [.command, .shift])), true, "the remap keeps ⇧⌘T")
    XCTAssertEqual(store.appMapping.pairs.filter { $0.shortcut.reserved }.map(\.id), [.newPage, .recentPageNext, .recentPagePrevious], "Modern reserves new page and recent pages")
    XCTAssertEqual(store.appMapping[.createWorkspace]?.first { $0 == Shortcut("n", .command) }?.layerBehind, true, "Modern's ⌘N alias")
  }

  // MARK: Remapping

  func testRemapPersistsAndMovesCommandToEnd() {
    let (store, persistence) = makeStore()
    store.update(Shortcut("u"), replacing: Shortcut("z"), for: .undoLastAction)
    XCTAssertEqual(store.shortcuts(for: .undoLastAction), [Shortcut("u"), Shortcut("z", .command)])
    let ids = store.standardMapping.ids
    XCTAssertEqual(ids.dropLast(DefaultShortcuts.yielding.count).last, .undoLastAction,
                   "remapped commands move to the end of the priority order (before ⌥1–⌥6, which give way to everything)")
    XCTAssertEqual(ids.suffix(DefaultShortcuts.yielding.count), DefaultShortcuts.yielding[...])
    XCTAssertEqual(persistence.load()?.remappedCommands["undoLastAction"], [Shortcut("u"), Shortcut("z", .command)])
    XCTAssertFalse(store.isDefault(.undoLastAction))
    XCTAssertFalse(store.isDefaultMapping)
    XCTAssertEqual(store.remappedCount, 1)

    // A fresh store over the same persistence restores the remap.
    let reloaded = ShortcutStore(settings: CommandSettingsStore(persistence: persistence), remappableOrder: CommandRegistry.standard.remappableOrder)
    XCTAssertEqual(reloaded.shortcuts(for: .undoLastAction), [Shortcut("u"), Shortcut("z", .command)])
  }

  /// Settings › Shortcuts: pressing a key box's own key again, or a key the command already has, changes nothing: no
  /// remap is saved (no "1 changed", no Reset, its place in the order and its hint stay), and no key is listed twice.
  /// Taking an added key away again leaves the command as it started.
  func testRecordingAKeyTheCommandHasChangesNothing() {
    for mode in [ShortcutMappingMode.modern, .traditional] {
      var settings = CommandSettings()
      settings.shortcutMappingMode = mode
      let (store, persistence) = makeStore(settings)
      // A command with more than one key of its own (Done in Traditional: D and ⌘D).
      let remappable = Set(CommandRegistry.standard.remappableOrder)
      guard let id = store.standardMapping.entries.first(where: { remappable.contains($0.id) && $0.shortcuts.count > 1 })?.id else {
        return XCTFail("\(mode): a command with two keys")
      }
      let defaults = store.shortcuts(for: id)
      let order = store.standardMapping.ids
      let hint = store.hintShortcut(for: id)

      store.update(defaults[0], replacing: defaults[0], for: id)
      XCTAssertFalse(store.isRemapped(id), "\(mode): the same key again isn't a remap")
      XCTAssertEqual(store.remappedCount, 0, "\(mode)")
      XCTAssertTrue(store.isDefaultMapping, "\(mode)")
      XCTAssertEqual(store.standardMapping.ids, order, "\(mode): its place in the order stays")
      XCTAssertEqual(store.hintShortcut(for: id), hint, "\(mode): its hint stays")
      XCTAssertNil(persistence.load()?.remappedCommands[id.rawValue], "\(mode): nothing saved")

      store.update(defaults[1], replacing: defaults[0], for: id)
      XCTAssertEqual(store.shortcuts(for: id).filter { $0 == defaults[1] }.count, 1, "\(mode): a key it has isn't listed twice")
      XCTAssertTrue(store.conflictingShortcuts.isEmpty, "\(mode): no clash with itself")
      store.resetToDefault(id)

      store.update(Shortcut("8", [.control, .option]), replacing: nil, for: id)
      XCTAssertTrue(store.isRemapped(id), "\(mode): a new key is a remap")
      store.clear(Shortcut("8", [.control, .option]), for: id)
      XCTAssertFalse(store.isRemapped(id), "\(mode): taken away again, it's back to its defaults")
      XCTAssertEqual(store.shortcuts(for: id), defaults, "\(mode)")

      // Save page's `b` given to another command (Save page gives way): its ⌘S again is still no change.
      store.update(Shortcut("b"), replacing: nil, for: .tidyWorkspace)
      let save = store.shortcuts(for: .savePage)
      XCTAssertFalse(save.contains(Shortcut("b")), "\(mode): b gave way")
      guard let kept = save.first else { XCTFail("\(mode): Save page keeps a key"); continue }
      store.update(kept, replacing: kept, for: .savePage)
      XCTAssertFalse(store.isRemapped(.savePage), "\(mode): Save page's own key again isn't a remap")
      XCTAssertEqual(store.shortcuts(for: .savePage), save, "\(mode)")
    }
  }

  /// "Reset to default" counts the keys of the person's own commands too (it resets them): never "Reset 0 shortcuts".
  func testRemappedCountCountsYourOwnCommands() {
    let (store, _) = makeStore()
    let own = UserCommands.id(UUID())
    store.extraRemappableOrder = [own]
    store.setShortcuts([Shortcut("8", [.control, .option])], for: own)
    XCTAssertFalse(store.isDefaultMapping)
    XCTAssertEqual(store.remappedCount, 1)
  }

  func testMultipleShortcutsAddClearAndReset() {
    let (store, _) = makeStore()
    store.update(Shortcut("n", [.command, .option]), replacing: nil, for: .renameMainPage)
    store.update(Shortcut("e", [.command, .option]), replacing: nil, for: .renameMainPage)
    XCTAssertEqual(store.shortcuts(for: .renameMainPage), [Shortcut("n", [.command, .option]), Shortcut("e", [.command, .option])])
    XCTAssertEqual(store.displayShortcut(for: .renameMainPage), Shortcut("n", [.command, .option]))
    store.clear(Shortcut("n", [.command, .option]), for: .renameMainPage)
    XCTAssertEqual(store.shortcuts(for: .renameMainPage), [Shortcut("e", [.command, .option])])
    store.resetToDefault(.renameMainPage)
    XCTAssertEqual(store.shortcuts(for: .renameMainPage), [])
    XCTAssertTrue(store.isDefaultMapping)
  }

  func testResetAll() {
    let (store, persistence) = makeStore()
    store.setShortcuts([Shortcut("q", .control)], for: .doneMainPage)
    store.setShortcuts([], for: .lazySearch)
    XCTAssertEqual(store.remappedCount, 2)
    store.resetAll()
    XCTAssertTrue(store.isDefaultMapping)
    XCTAssertEqual(persistence.load()?.remappedCommands, [:])
  }

  func testNonRemappableCommandsIgnored() {
    let (store, _) = makeStore()
    store.setShortcuts([Shortcut("x", .command)], for: .resetAccount)
    store.setShortcuts([Shortcut("x", .command)], for: .smoothScrollDown)
    XCTAssertEqual(store.shortcuts(for: .resetAccount), [])
    XCTAssertEqual(store.shortcuts(for: .smoothScrollDown), [])
    XCTAssertEqual(store.remappedCount, 0)
  }

  /// All 9 previously locked shortcut groups are now editable and resettable in Settings › Shortcuts.
  func testPreviouslyLockedShortcutsAreNowRemappable() {
    var settings = CommandSettings()
    settings.shortcutMappingMode = .traditional
    let (store, persistence) = makeStore(settings)
    let unlocked: [CommandID] = [
      .newPage, .newPageInSide, .goToWorkspace(0), .goToPage(0), .moveWorkspaceUp, .moveWorkspaceDown,
      .zoomTextIn, .zoomTextOut, .windowFullscreen, .toggleFocus, .goToApplet(0), .closePeek, .keepPopupAsPage, .newFolder,
    ]
    for id in unlocked {
      XCTAssertTrue(store.remappableIDs.contains(id), "\(id.rawValue) should be remappable")
    }
    let custom = Shortcut("9", [.control, .option, .shift])
    store.setShortcuts([custom], for: .newPage)
    store.setShortcuts([Shortcut("8", [.control, .option, .shift])], for: .toggleFocus)
    store.setShortcuts([Shortcut("7", [.control, .option, .shift])], for: .closePeek)
    store.setShortcuts([Shortcut("6", [.control, .option, .shift])], for: .goToApplet(0))
    XCTAssertEqual(store.shortcuts(for: .newPage), [custom])
    XCTAssertEqual(store.appMapping[.toggleFocus], [Shortcut("8", [.control, .option, .shift])])
    XCTAssertEqual(store.popupMapping[.closePeek], [Shortcut("7", [.control, .option, .shift])])
    XCTAssertEqual(store.shortcuts(for: .goToApplet(0)), [Shortcut("6", [.control, .option, .shift])])
    XCTAssertEqual(store.remappedCount, 4)

    let reloaded = ShortcutStore(settings: CommandSettingsStore(persistence: persistence), remappableOrder: CommandRegistry.standard.remappableOrder)
    XCTAssertEqual(reloaded.shortcuts(for: .newPage), [custom])
    XCTAssertEqual(reloaded.popupMapping[.closePeek], [Shortcut("7", [.control, .option, .shift])])
    reloaded.resetAll()
    XCTAssertTrue(reloaded.isDefaultMapping)
  }

  func testConflictDetection() {
    let (store, _) = makeStore()
    XCTAssertTrue(store.conflictingShortcuts.isEmpty, "defaults have no conflicts")
    store.update(Shortcut("d"), replacing: Shortcut("w"), for: .createWorkspace)
    XCTAssertEqual(store.conflictingShortcuts, [Shortcut("d"), Shortcut("d")])
    XCTAssertEqual(store.conflictingCommandIDs, [.doneMainPage, .createWorkspace])
    XCTAssertEqual(store.commands(sharing: Shortcut("d"), with: .createWorkspace), [.doneMainPage], "names the other side")
    XCTAssertEqual(store.commands(sharing: Shortcut("d"), with: .doneMainPage), [.createWorkspace])
    store.resetToDefault(.createWorkspace)
    XCTAssertTrue(store.conflictingShortcuts.isEmpty)
    XCTAssertEqual(store.commands(sharing: Shortcut("d"), with: .doneMainPage), [])
  }

  /// Preferences › Shortcuts names every other command on a clashing key; a system-wide one shares keys with none.
  func testCommandsSharingAShortcut() {
    let (store, _) = makeStore()
    let closeWindow = Shortcut("w", [.command, .shift])
    store.setShortcuts([closeWindow], for: .deleteWorkspace)
    store.setShortcuts([closeWindow], for: .createWorkspace)
    XCTAssertEqual(Set(store.commands(sharing: closeWindow, with: .deleteWorkspace)), [.closeWindow, .createWorkspace])
    let anyApp = Shortcut("n", [.command, .option])
    XCTAssertEqual(store.commands(sharing: anyApp, with: .newWindow), [], "Search from any app works outside Dew only")
    XCTAssertEqual(store.commands(sharing: anyApp, with: .searchFromAnyApp), [])
  }

  /// The clash line names the other side whether it has a row or not: every command with one of Dew's default keys has
  /// a name (⌘1–⌘9, full screen and the page-you're-on twins have no row).
  func testEveryCommandWithDefaultKeysHasAClashName() {
    for mode in [ShortcutMappingMode.modern, .traditional] {
      var settings = CommandSettings()
      settings.shortcutMappingMode = mode
      let env = CommandEnvironment(context: PreviewCommandContext.sample(), settingsPersistence: InMemorySettingsPersistence(settings))
      let names = env.shortcutNames(env.paletteCommands())
      let unnamed = env.shortcuts.standardMapping.entries
        .filter { !$0.shortcuts.isEmpty && !DefaultShortcuts.systemWide.contains($0.id) && names[$0.id] == nil }.map(\.id.rawValue)
      XCTAssertEqual(unnamed, [], "\(mode)")

      let commandOne = Shortcut("1", .command)
      env.shortcuts.setShortcuts([commandOne], for: .deleteWorkspace)
      XCTAssertEqual(env.shortcuts.commands(sharing: commandOne, with: .deleteWorkspace).map { names[$0] },
                     [mode == .modern ? "Go to workspace 1" : "Go to page 1"], "\(mode)")
    }
  }

  /// "Search from any app" is ⌥⌘N, remappable, and can be turned off. In Modern it works outside Dew (⌥⌘N is New Window
  /// inside Dew); in Traditional New Window is ⌘N so ⌥⌘N is Search from any app everywhere with zero clash.
  func testSearchFromAnyAppIsASystemWideRemappableShortcut() {
    for mode in [ShortcutMappingMode.modern, .traditional] {
      var settings = CommandSettings()
      settings.shortcutMappingMode = mode
      let (store, _) = makeStore(settings)
      let keys = Shortcut("n", [.command, .option])
      XCTAssertEqual(store.shortcuts(for: .searchFromAnyApp), [keys], "\(mode)")
      XCTAssertEqual(store.searchFromAnyAppShortcut, keys)
      if mode == .modern {
        XCTAssertNil(store.appMapping[.searchFromAnyApp], "not dispatched inside Dew (modern)")
        XCTAssertEqual(store.appMapping[.newWindow]?.first, keys, "⌥⌘N is New Window inside Dew (modern)")
        XCTAssertEqual(store.searchFromAnyAppPress(dewInFront: true, dewActive: false), .inApp(.newWindow), "modern")
        XCTAssertEqual(store.searchFromAnyAppPress(dewInFront: true, dewActive: true), .inApp(.newWindow), "modern")
      } else {
        XCTAssertEqual(store.appMapping[.searchFromAnyApp], [keys], "Traditional: ⌥⌘N works inside Dew too")
        XCTAssertEqual(store.appMapping[.newWindow], [Shortcut("n", .command)], "Traditional: New Window is ⌘N")
        XCTAssertEqual(store.searchFromAnyAppPress(dewInFront: true, dewActive: false), .inApp(.searchFromAnyApp), "traditional")
        XCTAssertEqual(store.searchFromAnyAppPress(dewInFront: true, dewActive: true), .inApp(.searchFromAnyApp), "traditional")
      }
      XCTAssertTrue(store.conflictingShortcuts.isEmpty, "no conflict with New Window (\(mode))")
      XCTAssertTrue(store.remappableIDs.contains(.searchFromAnyApp))
      XCTAssertEqual(store.searchFromAnyAppPress(dewInFront: false, dewActive: false), .search, "another app in front (\(mode))")
      XCTAssertEqual(store.searchFromAnyAppPress(dewInFront: false, dewActive: true), .nothing, "the bar is up (\(mode))")

      store.update(Shortcut("s", [.command, .control]), replacing: keys, for: .searchFromAnyApp)
      XCTAssertEqual(store.searchFromAnyAppShortcut, Shortcut("s", [.command, .control]), "remapped")
      XCTAssertEqual(store.searchFromAnyAppPress(dewInFront: true, dewActive: false),
                     mode == .traditional ? .inApp(.searchFromAnyApp) : .nothing, "\(mode)")
      XCTAssertEqual(store.searchFromAnyAppPress(dewInFront: false, dewActive: false), .search, "\(mode)")
      if mode == .traditional {
        // Adding a conflicting key alongside a free key keeps the free key active inside Dew.
        store.setShortcuts([Shortcut("w", .command), keys], for: .searchFromAnyApp)
        XCTAssertEqual(store.appMapping[.searchFromAnyApp], [keys], "free ⌥⌘N stays in appMapping even when ⌘W clashes")
      }
      store.settings.settings.searchFromAnyApp = false
      XCTAssertNil(store.searchFromAnyAppShortcut, "turned off")
      XCTAssertNil(store.appMapping[.searchFromAnyApp], "turned off: automatically removed from appMapping without manual rebuild")
      XCTAssertEqual(store.searchFromAnyAppPress(dewInFront: false, dewActive: false), .nothing, "turned off (\(mode))")
    }
  }

  func testSingleKeyShortcutsDisabledSkipsThemForDisplay() {
    var settings = CommandSettings()
    settings.shortcutMappingMode = .traditional
    settings.enableSingleKeyShortcuts = false
    let (store, _) = makeStore(settings)
    XCTAssertTrue(store.isDisabled(Shortcut("d")))
    XCTAssertTrue(store.isDisabled(Shortcut("d", .shift)))
    XCTAssertFalse(store.isDisabled(Shortcut("d", .command)))
    XCTAssertEqual(store.displayShortcut(for: .doneMainPage), Shortcut("w", .command), "the browser's ⌘W, on Done's active-page twin")
  }

  // MARK: Derived mappings

  func testPopupMappingBorrowsShortcuts() {
    let (store, _) = makeStore()
    XCTAssertEqual(store.popupMapping[.closePopup], [Shortcut("d"), Shortcut("d", .command)])
    XCTAssertEqual(store.popupMapping[.sendPopupToSideView], [Shortcut(.rightArrow, .shift)])
    XCTAssertEqual(store.popupMapping[.sendPopupToMiniWindow], [Shortcut("o", .option)])
    XCTAssertEqual(store.popupMapping[.keepPopupAsPage], store.standardMapping[.makeSubpage], "a Peek is kept as Make subpage is")
    XCTAssertEqual(store.popupMapping[.keepPopupAsPage]?.first, Shortcut(.rightArrow, .option))
    XCTAssertFalse(store.popupMapping[.keepPopupAsPage]?.contains(Shortcut("o", .command)) ?? true, "⌘O is Traditional's")
    XCTAssertEqual(store.popupMapping[.closePeek], [Shortcut("w", .command)], "⌘W closes a Peek")
    XCTAssertEqual(store.popupMapping[.findInPeek], store.standardMapping[.findText], "⌘F finds in a Peek, as in a page")
    XCTAssertEqual(store.popupMapping[.zoomResetInPeek], store.standardMapping[.zoomReset], "Actual Size works in Peek")
  }

  func testTraditionalPopupMappingKeepsAPeekWithCommandO() {
    var settings = CommandSettings()
    settings.shortcutMappingMode = .traditional
    let (store, _) = makeStore(settings)
    XCTAssertEqual(store.shortcuts(for: .keepPopupAsPage), [Shortcut(.rightArrow, .option), Shortcut(">", .shift), Shortcut("o", .command)])
    XCTAssertEqual(store.popupMapping[.keepPopupAsPage]?.contains(Shortcut("o", .command)), true)
    XCTAssertEqual(store.popupMapping[.keepPopupAsPage]?.contains(Shortcut(.rightArrow, .option)), true, "⌥→ too")
    XCTAssertEqual(store.popupMapping[.closePeek], [Shortcut("w", .command)], "⌘W closes it")
    // Remapping a Peek key onto a borrowed popup key (⌘F Find in Peek) reports a conflict, without flagging app peers.
    store.setShortcuts([Shortcut("f", .command)], for: .closePeek)
    XCTAssertTrue(store.conflictingCommandIDs.contains(.closePeek))
    XCTAssertFalse(store.conflictingCommandIDs.contains(.findText))
    XCTAssertEqual(store.commands(sharing: Shortcut("f", .command), with: .closePeek), [.findText])
    // Two Peek commands sharing ⌘L clash with each other, never with Edit active page link.
    store.setShortcuts([Shortcut("l", .command)], for: .closePeek)
    store.setShortcuts([Shortcut("l", .command)], for: .keepPopupAsPage)
    XCTAssertTrue(store.conflictingCommandIDs.contains(.closePeek))
    XCTAssertTrue(store.conflictingCommandIDs.contains(.keepPopupAsPage))
    XCTAssertFalse(store.conflictingCommandIDs.contains(.editActivePageLink))
    XCTAssertEqual(store.commands(sharing: Shortcut("l", .command), with: .editActivePageLink), [])
  }

  func testMiniWindowMappingIsSubset() {
    let (store, _) = makeStore()
    let fit = Shortcut("0", [.command, .option])
    store.setShortcuts([fit], for: .fitPageWidth)
    XCTAssertEqual(store.miniWindowMapping[.fitPageWidth], [fit])
    XCTAssertEqual(store.popupMapping[.fitPageWidth], [fit])
    let ids = Set(store.miniWindowMapping.ids)
    XCTAssertTrue(ids.isSubset(of: DefaultShortcuts.miniWindowCommands))
    XCTAssertTrue(ids.contains(.doneMainPage))
    XCTAssertTrue(ids.isSuperset(of: [.doneActivePage, .goBackInActive, .goForwardInActive]), "⌘W, ⌘[ and ⌘] act on the mini-window's page")
    XCTAssertTrue(ids.contains(.newWindow), "⌥⌘N opens a browser window from a mini-window too")
    XCTAssertTrue(ids.contains(.togglePipInMainPage), "a mini-window's page (a popped-out applet) goes to Picture in Picture")
    XCTAssertFalse(ids.contains(.lazySearch))
  }

  // MARK: Keyboard layouts

  func testFrenchLayoutConvertsShortcutCharacters() {
    let (store, _) = makeStore(layoutID: "com.apple.keylayout.French")
    XCTAssertEqual(store.layoutTable?.layoutKeys, "french,belgian,azerty")
    XCTAssertEqual(store.appMapping[.goToWorkspace(0)], [Shortcut("1", .command)], "digits stay: the & key is 1 (ShortcutKeyCharacters.digit)")
    XCTAssertEqual(store.appMapping[.lazySearch], [Shortcut(.space), Shortcut(":")])
    XCTAssertEqual(store.appMapping[.goBack], [Shortcut("(")])
    // The standard (display) mapping is unchanged.
    XCTAssertEqual(store.standardMapping[.goToWorkspace(0)], [Shortcut("1", .command)])
  }

  /// The mini-window mapping is converted through the layout like the main window's: [ is ( on French; ⌘ shortcuts
  /// aren't moved (⌘[ stays ⌘[, as in Chrome).
  func testMiniWindowMappingFollowsTheKeyboardLayout() {
    let (store, _) = makeStore(layoutID: "com.apple.keylayout.French")
    XCTAssertEqual(store.miniWindowMapping[.goBack], [Shortcut("(")])
    XCTAssertEqual(store.miniWindowMapping[.goBackInActive], [Shortcut("[", .command, layerBehind: true)])
    let traps = Set(DefaultShortcuts.classic.map(\.trapID))
    XCTAssertTrue(Set(store.miniWindowMapping.ids).isDisjoint(with: traps), "no classic traps")
  }

  func testNoTableForUSLayoutAndLayoutChangeRebuilds() {
    let (store, _) = makeStore(layoutID: "com.apple.keylayout.US")
    XCTAssertNil(store.layoutTable)
    let revision = store.revision
    store.setKeyboardLayout("com.apple.keylayout.German")
    XCTAssertEqual(store.appMapping[.goBack], [Shortcut("5")])
    XCTAssertGreaterThan(store.revision, revision)
  }

  func testCustomAlwaysTableOverrides() {
    let custom = KeyboardLayouts.parseCustom(Data(#"{"always": {"d": "x"}}"#.utf8))
    XCTAssertEqual(KeyboardLayouts.table(forLayoutID: "com.apple.keylayout.French", custom: custom)?.layoutKeys, "always")
    XCTAssertNil(KeyboardLayouts.table(forLayoutID: "com.apple.keylayout.2SetHangul"), "Korean follows the Latin ⌘ table")
    XCTAssertNil(KeyboardLayouts.table(forLayoutID: "com.apple.keylayout.ABC"))
  }

  func testUSKeyLayoutTable() {
    XCTAssertEqual(USKeyLayout.characters[2], "d")
    XCTAssertEqual(USKeyLayout.keyCode(for: "d"), 2)
    XCTAssertEqual(USKeyLayout.characters[49], " ")
    XCTAssertEqual(USKeyLayout.eventCharacters(forKeyCode: 126), "\u{F700}")
  }
}
