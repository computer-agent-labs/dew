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

  /// The typing ring and "Currently typing" icon: Modern always, Classic only with single-key shortcuts on.
  func testTypingIndicatorHiddenOnlyInClassicWithoutSingleKeys() {
    var settings = CommandSettings()
    XCTAssertTrue(settings.showsTypingIndicator, "Modern")
    settings.enableSingleKeyShortcuts = false
    XCTAssertTrue(settings.showsTypingIndicator, "Modern, single keys off (only through `dew settings`)")
    settings.shortcutMappingMode = .classic
    XCTAssertFalse(settings.showsTypingIndicator, "Classic, single keys off")
    settings.enableSingleKeyShortcuts = true
    XCTAssertTrue(settings.showsTypingIndicator, "Classic, single keys on (its default)")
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

    store.settings.settings.shortcutMappingMode = .classic
    store.rebuild()
    XCTAssertEqual(store.defaultStandardMapping, DefaultShortcuts.defaults(for: .classic), "Classic's defaults once switched")
    XCTAssertNotEqual(DefaultShortcuts.defaults(for: .classic), DefaultShortcuts.defaults(for: .modern))
    XCTAssertTrue(store.isDefaultMapping, "Classic's mapping is its defaults")
    for entry in store.standardMapping.entries { XCTAssertTrue(store.isDefault(entry.id), "\(entry.id.rawValue) in Classic") }

    store.settings.settings.shortcutMappingMode = .modern
    store.rebuild()
    XCTAssertEqual(store.defaultStandardMapping, DefaultShortcuts.defaults(for: .modern), "and Modern's back")
    XCTAssertTrue(store.isDefaultMapping)
  }

  func testModernDefaultsTableSpotChecks() {
    let (store, _) = makeStore()
    XCTAssertEqual(store.shortcuts(for: .lazySearch), [Shortcut(.space), Shortcut("/"), Shortcut("t", [.command, .shift])])
    XCTAssertTrue(store.shortcuts(for: .lazySearch)[2].reserved, "⇧⌘T before the page, also while one of its fields is typed in")
    XCTAssertEqual(store.shortcuts(for: .doneMainPage), [Shortcut("d"), Shortcut("d", .command)])
    XCTAssertEqual(store.shortcuts(for: .lazySearchCommands), [Shortcut("k", .command)])
    XCTAssertEqual(store.shortcuts(for: .nextPage), [Shortcut(.downArrow), Shortcut("j")])
    XCTAssertEqual(store.shortcuts(for: .goToWorkspace(0)), [Shortcut("1", .command)])
    XCTAssertEqual(store.shortcuts(for: .goToWorkspace(8)), [Shortcut("9", .command)])
    XCTAssertEqual(store.shortcuts(for: .goToFavorite(0)), [Shortcut("1", .option)])
    XCTAssertEqual(store.shortcuts(for: .goToFavorite(5)), [Shortcut("6", .option)])
    XCTAssertEqual(store.shortcuts(for: .goToFavorite(6)), [], "six applets at most")
    XCTAssertEqual(store.shortcuts(for: .reloadPage), [Shortcut("r", .command)])
    XCTAssertEqual(store.shortcuts(for: .toggleLeftPanel), [Shortcut(.leftArrow, .command)])
    XCTAssertEqual(store.shortcuts(for: .windowFullscreen), [Shortcut("f", [.command, .control])])
    // Priority order: first entry is the inspector.
    XCTAssertEqual(store.standardMapping.entries.first?.id, .showInspectorMain)
  }

  func testModernKeepsOnlyModernClassicAliasesAsLayerBehind() {
    let (store, _) = makeStore()
    let newPage = store.shortcuts(for: .newPage)
    XCTAssertEqual(newPage, [Shortcut("t", .command)])
    XCTAssertTrue(newPage[0].reserved, "before the page, as in Classic")
    XCTAssertFalse(newPage[0].layerBehind)
    XCTAssertEqual(store.shortcuts(for: .undoLastAction), [Shortcut("z"), Shortcut("z", .command)])
    XCTAssertNil(store.standardMapping[.reopenClosedPage], "⇧⌘T is the quick search's; Undo reopens a page")
    XCTAssertNil(store.standardMapping[.nextPageInActive], "Sidebar-order browser aliases stay Classic-only")
    // ⇧W first (the one shown), ⌃W, and ⇧⌘N in Modern too.
    XCTAssertEqual(store.shortcuts(for: .createPrivateWorkspace), [Shortcut("w", .shift), Shortcut("w", .control), Shortcut("n", [.command, .shift])])
    XCTAssertTrue(store.shortcuts(for: .createPrivateWorkspace)[2].layerBehind)
    XCTAssertEqual(store.displayShortcut(for: .createPrivateWorkspace), Shortcut("w", .shift))
    XCTAssertEqual(store.shortcuts(for: .makeSubpage), [Shortcut(.rightArrow, .option), Shortcut(">", .shift)])
  }

  func testClassicAddsAllClassicShortcuts() {
    var settings = CommandSettings()
    settings.shortcutMappingMode = .classic
    let (store, _) = makeStore(settings)
    XCTAssertTrue(store.conflictingShortcuts.isEmpty, "Classic v1 defaults have zero conflicts")
    XCTAssertEqual(store.shortcuts(for: .undoLastAction), [Shortcut("z"), Shortcut("z", .command)])
    XCTAssertNil(store.standardMapping[.reopenClosedPage], "no key: ⇧⌘T is the quick search's, Undo takes a close back")
    XCTAssertEqual(store.shortcuts(for: .lazySearch).last, Shortcut("t", [.command, .shift]))
    XCTAssertTrue(store.shortcuts(for: .lazySearch).last?.reserved == true, "⇧⌘T before the page, as Chrome's is")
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

  /// Classic follows Chrome's order: its reserved shortcuts run before the page, its others after it; Dew's own
  /// keep theirs.
  func testClassicGivesChromesShortcutsChromesOrder() {
    var settings = CommandSettings()
    settings.shortcutMappingMode = .classic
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
    XCTAssertEqual(store.appMapping.pairs.filter { $0.shortcut.reserved }.map(\.id), [.lazySearch, .newPage, .recentPageNext, .recentPagePrevious],
                   "⇧⌘T's quick search, ⌘T and the recent pages run before the page")
    XCTAssertEqual(store.appMapping[.newPage]?.first { $0 == Shortcut("t", .command) }?.layerBehind, false)
    XCTAssertEqual(store.appMapping[.createPrivateWorkspace]?.first { $0 == Shortcut("n", [.command, .shift]) }?.layerBehind, true)
    XCTAssertEqual(store.appMapping[.editActivePageLink]?.first { $0 == Shortcut("l", .command) }?.layerBehind, true)
    XCTAssertEqual(store.appMapping[.doneActivePage]?.first?.layerBehind, true)
    XCTAssertEqual(store.appMapping[.zoomIn]?.first?.layerBehind, false)
    XCTAssertNil(store.standardMapping[.previousPageInActive])
  }

  /// Remaps don't persist the order: a remapped command's Chrome shortcut keeps it, also under a keyboard layout.
  func testClassicRemapKeepsChromesOrder() {
    var settings = CommandSettings()
    settings.shortcutMappingMode = .classic
    let (store, persistence) = makeStore(settings)
    store.update(Shortcut("u", [.control, .option]), replacing: nil, for: .lazySearch)
    XCTAssertEqual(store.appMapping[.lazySearch]?.first { $0 == Shortcut("t", [.command, .shift]) }?.reserved, true)
    let reloaded = ShortcutStore(settings: CommandSettingsStore(persistence: persistence), remappableOrder: CommandRegistry.standard.remappableOrder,
                                 layoutID: "com.apple.keylayout.French")
    XCTAssertEqual(reloaded.appMapping[.lazySearch]?.first { $0 == Shortcut("t", [.command, .shift]) }?.reserved, true)
    XCTAssertEqual(reloaded.appMapping[.nextPageInActive]?.first?.reserved, true)
  }

  /// A remap of Undo saved while ⇧⌘T was Undo's, or of Reopen closed page while it was that one's, lists ⇧⌘T: the key is
  /// the quick search's now in both styles, so neither holds it or hints it, unless the quick search's own keys were
  /// remapped without it.
  /// A remap of Lazy Search saved before ⇧⌘T was its key reads with ⇧⌘T added, unless the person put ⇧⌘T on another
  /// command; once this Dew saves its keys, ⇧⌘T taken away stays away.
  func testASavedUndoOrReopenRemapGivesShiftCommandTToTheQuickSearch() {
    let commandShiftT = Shortcut("t", [.command, .shift])
    // The quick search: its defaults, or a remap saved before (Space and ⌃⌥Q).
    for (mode, savedQuickSearch) in [ShortcutMappingMode.classic, .modern].flatMap({ mode in [false, true].map { (mode, $0) } }) {
      var settings = CommandSettings()
      settings.shortcutMappingMode = mode
      settings.remappedCommands["undoLastAction"] = [Shortcut("u"), commandShiftT, Shortcut("z", .command)]
      settings.remappedCommands["reopenClosedPage"] = [commandShiftT, Shortcut("u", [.control, .option])]
      if savedQuickSearch { settings.remappedCommands["lazySearch"] = [Shortcut(.space), Shortcut("q", [.control, .option])] }
      let (store, persistence) = makeStore(settings)
      let row = "\(mode), saved quick search: \(savedQuickSearch)"
      XCTAssertEqual(store.shortcuts(for: .undoLastAction), [Shortcut("u"), Shortcut("z", .command)], "\(row)")
      XCTAssertEqual(store.shortcuts(for: .reopenClosedPage), [Shortcut("u", [.control, .option])], "\(row)")
      XCTAssertTrue(store.shortcuts(for: .lazySearch).contains(commandShiftT), "\(row)")
      XCTAssertEqual(store.appMapping.pairs.first { $0.shortcut == commandShiftT }?.id, .lazySearch, "\(row): ⇧⌘T reaches it")
      XCTAssertEqual(store.appMapping[.lazySearch]?.first { $0 == commandShiftT }?.reserved, true, "\(row): before the page")
      XCTAssertTrue(store.conflictingShortcuts.isEmpty, "\(row): no clash the person never made")
      XCTAssertEqual(store.hintShortcut(for: .undoLastAction), mode == .classic ? Shortcut("z", .command) : Shortcut("u"),
                     "\(row): the toast's Undo hint isn't ⇧⌘T")
      XCTAssertEqual(persistence.load()?.remappedCommands["undoLastAction"]?.count ?? 3, 3, "what was saved isn't rewritten")
      // The quick search given other keys: ⇧⌘T is the saved remaps' again.
      store.setShortcuts([Shortcut(.space)], for: .lazySearch)
      XCTAssertEqual(store.shortcuts(for: .reopenClosedPage), [commandShiftT, Shortcut("u", [.control, .option])], "\(row)")
      XCTAssertFalse(store.shortcuts(for: .lazySearch).contains(commandShiftT), "\(row): taken away stays away")
    }
    // ⇧⌘T the person put on another command: an old quick search remap doesn't take it.
    var settings = CommandSettings()
    settings.remappedCommands["lazySearch"] = [Shortcut(.space)]
    settings.remappedCommands["reloadMainPage"] = [Shortcut("r", .command), commandShiftT]
    let (store, _) = makeStore(settings)
    XCTAssertEqual(store.shortcuts(for: .lazySearch), [Shortcut(.space)])
    XCTAssertTrue(store.shortcuts(for: .reloadPage).contains(commandShiftT))
    // ⇧⌘T recorded on Reopen closed page or Undo now, the quick search's own keys untouched: theirs, a clash shown.
    for command in [CommandID.reopenClosedPage, .undoLastAction] {
      let (recorded, _) = makeStore()
      recorded.update(commandShiftT, replacing: nil, for: command)
      XCTAssertTrue(recorded.shortcuts(for: command).contains(commandShiftT), "\(command): recorded now, kept")
      XCTAssertTrue(recorded.conflictingShortcuts.contains(commandShiftT), "\(command): a clash with the quick search, shown")
    }
  }

  /// A remap recorded in Classic doesn't take Chrome's order into Modern: its kept shortcuts get Modern's.
  func testRemapRecordedInClassicGetsModernsOrderInModern() {
    var settings = CommandSettings()
    settings.shortcutMappingMode = .classic
    let (store, _) = makeStore(settings)
    store.update(Shortcut("u", [.control, .option]), replacing: nil, for: .lazySearch)
    store.update(Shortcut("u", .shift), replacing: nil, for: .newWindow)
    XCTAssertTrue(store.shortcuts(for: .newWindow).contains(Shortcut("u", .shift)))
    XCTAssertEqual(store.appMapping[.newWindow]?.first { $0 == Shortcut("n", .command) }?.reserved, true)
    store.settings.settings.shortcutMappingMode = .modern
    store.rebuild()
    XCTAssertEqual(store.appMapping[.lazySearch]?.contains(Shortcut("t", [.command, .shift])), true, "the remap keeps ⇧⌘T")
    XCTAssertEqual(Set(store.appMapping.pairs.filter { $0.shortcut.reserved }.map(\.id)), [.newPage, .lazySearch, .recentPageNext, .recentPagePrevious],
                   "Modern reserves new page, the quick search's ⇧⌘T and recent pages")
    XCTAssertEqual(store.appMapping[.createPrivateWorkspace]?.first { $0 == Shortcut("n", [.command, .shift]) }?.layerBehind, true, "Modern's ⇧⌘N alias")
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
    for mode in [ShortcutMappingMode.modern, .classic] {
      var settings = CommandSettings()
      settings.shortcutMappingMode = mode
      let (store, persistence) = makeStore(settings)
      // A command with more than one key of its own (Done in Classic: D and ⌘D).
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
    settings.shortcutMappingMode = .classic
    let (store, persistence) = makeStore(settings)
    let unlocked: [CommandID] = [
      .newPage, .newPageInSide, .goToWorkspace(0), .goToPage(0), .moveWorkspaceUp, .moveWorkspaceDown,
      .zoomTextIn, .zoomTextOut, .windowFullscreen, .toggleFocus, .goToFavorite(0), .closePeek, .keepPopupAsPage, .newFolder,
    ]
    for id in unlocked {
      XCTAssertTrue(store.remappableIDs.contains(id), "\(id.rawValue) should be remappable")
    }
    let custom = Shortcut("9", [.control, .option, .shift])
    store.setShortcuts([custom], for: .newPage)
    store.setShortcuts([Shortcut("8", [.control, .option, .shift])], for: .toggleFocus)
    store.setShortcuts([Shortcut("7", [.control, .option, .shift])], for: .closePeek)
    store.setShortcuts([Shortcut("6", [.control, .option, .shift])], for: .goToFavorite(0))
    XCTAssertEqual(store.shortcuts(for: .newPage), [custom])
    XCTAssertEqual(store.appMapping[.toggleFocus], [Shortcut("8", [.control, .option, .shift])])
    XCTAssertEqual(store.popupMapping[.closePeek], [Shortcut("7", [.control, .option, .shift])])
    XCTAssertEqual(store.shortcuts(for: .goToFavorite(0)), [Shortcut("6", [.control, .option, .shift])])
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

  /// Preferences › Shortcuts names every other command on a clashing key, Search from anywhere's included.
  func testCommandsSharingAShortcut() {
    let (store, _) = makeStore()
    let closeWindow = Shortcut("w", [.command, .shift])
    store.setShortcuts([closeWindow], for: .deleteWorkspace)
    store.setShortcuts([closeWindow], for: .createWorkspace)
    XCTAssertEqual(Set(store.commands(sharing: closeWindow, with: .deleteWorkspace)), [.closeWindow, .createWorkspace])
    let anywhere = Shortcut("n", [.command, .option])
    XCTAssertEqual(store.commands(sharing: anywhere, with: .searchFromAnyApp), [])
    store.setShortcuts([anywhere], for: .newWindow)
    XCTAssertEqual(store.commands(sharing: anywhere, with: .searchFromAnyApp), [.newWindow])
    XCTAssertEqual(store.commands(sharing: anywhere, with: .newWindow), [.searchFromAnyApp])
  }

  /// The clash line names the other side whether it has a row or not: every command with one of Dew's default keys has
  /// a name (⌘1–⌘9, full screen and the page-you're-on twins have no row).
  func testEveryCommandWithDefaultKeysHasAClashName() {
    for mode in [ShortcutMappingMode.modern, .classic] {
      var settings = CommandSettings()
      settings.shortcutMappingMode = mode
      let env = CommandEnvironment(context: PreviewCommandContext.sample(), settingsPersistence: InMemorySettingsPersistence(settings))
      let names = env.shortcutNames(env.paletteCommands())
      let unnamed = env.shortcuts.standardMapping.entries
        .filter { !$0.shortcuts.isEmpty && names[$0.id] == nil }.map(\.id.rawValue)
      XCTAssertEqual(unnamed, [], "\(mode)")

      let commandOne = Shortcut("1", .command)
      env.shortcuts.setShortcuts([commandOne], for: .deleteWorkspace)
      XCTAssertEqual(env.shortcuts.commands(sharing: commandOne, with: .deleteWorkspace).map { names[$0] },
                     [mode == .modern ? "Go to workspace 1" : "Go to page 1"], "\(mode)")
    }
  }

  /// Chrome's ⌥⌘J opens DevTools on its Console for the page you're on, in both styles, next to ⌥⌘I's inspector. The
  /// page's own ⌥⌘J can't: the engine blocks Chrome's commands, so it was a key nothing answered.
  func testCommandOptionJShowsTheConsoleOfThePageYoureOn() throws {
    for mode in [ShortcutMappingMode.modern, .classic] {
      var settings = CommandSettings()
      settings.shortcutMappingMode = mode
      let context = PreviewCommandContext.sample()
      let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence(settings))
      XCTAssertEqual(env.shortcuts.shortcuts(for: .showConsoleMain), [Shortcut("j", [.command, .option])], "\(mode)")
      XCTAssertEqual(env.shortcuts.commands(sharing: Shortcut("j", [.command, .option]), with: .showConsoleMain), [], "\(mode)")
      let page = try XCTUnwrap(context.primaryTabID)
      env.run(.showConsoleMain)
      XCTAssertEqual(context.log.last, "showDevToolsConsole(\(page))", "\(mode)")
    }
  }

  /// Search from anywhere is ⌥⌘N, an ordinary command inside Dew in both styles (its keys, its clashes), and New Window
  /// is ⌘N in both. Its switch only says whether other apps' ⌥⌘N is Dew's.
  func testSearchFromAnywhereIsAnOrdinaryCommandInsideDew() {
    let anywhere = Shortcut("n", [.command, .option]), commandN = Shortcut("n", .command)
    for mode in [ShortcutMappingMode.modern, .classic] {
      var settings = CommandSettings()
      settings.shortcutMappingMode = mode
      let (store, _) = makeStore(settings)
      XCTAssertEqual(store.shortcuts(for: .searchFromAnyApp), [anywhere], "\(mode)")
      XCTAssertEqual(store.appMapping[.searchFromAnyApp], [anywhere], "inside Dew (\(mode))")
      XCTAssertEqual(store.appMapping.entries.filter { $0.shortcuts.contains(commandN) }.map(\.id), [.newWindow], "⌘N (\(mode))")
      XCTAssertNil(store.modernClassicAlias(for: commandN), "no New Workspace alias on ⌘N (\(mode))")
      XCTAssertTrue(store.conflictingShortcuts.isEmpty, "\(mode)")
      XCTAssertEqual(store.searchFromAnyAppShortcut, anywhere)
      XCTAssertEqual(store.searchFromAnyAppPress(dewInFront: true, dewActive: false), .inApp(.searchFromAnyApp), "\(mode)")
      XCTAssertEqual(store.searchFromAnyAppPress(dewInFront: false, dewActive: false), .search, "another app in front (\(mode))")
      XCTAssertEqual(store.searchFromAnyAppPress(dewInFront: false, dewActive: true), .nothing, "the bar is up (\(mode))")

      // A clash both ways: another command on its keys, and it on another command's.
      store.setShortcuts([anywhere], for: .newWindow)
      XCTAssertEqual(store.conflictingCommandIDs, [.newWindow, .searchFromAnyApp], "\(mode)")
      store.resetToDefault(.newWindow)
      let closeWindow = Shortcut("w", [.command, .shift])
      store.update(closeWindow, replacing: anywhere, for: .searchFromAnyApp)
      XCTAssertEqual(store.conflictingCommandIDs, [.closeWindow, .searchFromAnyApp], "\(mode)")
      XCTAssertEqual(store.searchFromAnyAppPress(dewInFront: true, dewActive: false), .inApp(.closeWindow), "the clash's winner inside Dew (\(mode))")
      store.update(Shortcut("s", [.command, .control]), replacing: closeWindow, for: .searchFromAnyApp)
      XCTAssertTrue(store.conflictingShortcuts.isEmpty, "\(mode)")
      XCTAssertEqual(store.searchFromAnyAppShortcut, Shortcut("s", [.command, .control]), "remapped")
      XCTAssertEqual(store.searchFromAnyAppPress(dewInFront: true, dewActive: false), .inApp(.searchFromAnyApp), "\(mode)")

      store.settings.settings.searchFromAnyApp = false
      XCTAssertNil(store.searchFromAnyAppShortcut, "turned off")
      XCTAssertEqual(store.searchFromAnyAppKeys, Shortcut("s", [.command, .control]), "the switch names its keys")
      XCTAssertEqual(store.appMapping[.searchFromAnyApp], [Shortcut("s", [.command, .control])], "still a command inside Dew")
      XCTAssertEqual(store.searchFromAnyAppPress(dewInFront: false, dewActive: false), .nothing, "turned off (\(mode))")
    }
  }

  /// Search from anywhere's recorder takes only keys other apps can give up: a hot key takes its keys from every app
  /// (measured on macOS 26 and 27, 2026-11-27), so it needs ⌘, ⌥ or ⌃, and none of macOS's keys or Dew's quit keys.
  /// Keys saved before still work inside Dew, with a note; the hot key takes the first one other apps can give up.
  func testSearchFromAnywhereTakesOnlyKeysOtherAppsCanGiveUp() throws {
    let (store, _) = makeStore()
    let anywhere = Shortcut("n", [.command, .option])
    let refused: [(Shortcut, String)] = [
      (Shortcut("j"), "Add ⌘, ⌥ or ⌃, so other apps keep their keys."),
      (Shortcut(.space), "Add ⌘, ⌥ or ⌃, so other apps keep their keys."),
      (Shortcut("k", .shift), "Add ⌘, ⌥ or ⌃, so other apps keep their keys."),
      (Shortcut(ShortcutKey("\u{F708}"), .function), "F5 alone"),
      (Shortcut(ShortcutKey("\u{F708}"), [.command, .function]), "⌘F5"),
      (Shortcut(.escape, [.command, .option]), "⌥⌘Esc belongs to macOS"),
      (Shortcut("d", [.command, .option]), "⌥⌘D belongs to macOS"),
      (Shortcut("q", [.command, .option]), "⌥⌘Q quits Dew"),
      (Shortcut("v", .command), "⌘V: pasting everywhere"),
      (Shortcut("z", [.command, .shift]), "⇧⌘Z: redoing everywhere"),
    ]
    for (shortcut, why) in refused {
      XCTAssertNotNil(store.refusal(shortcut, for: .searchFromAnyApp), why)
      XCTAssertNotNil(ShortcutStore.systemWideProblem(shortcut, glyphs: ""), why)
      store.update(shortcut, replacing: anywhere, for: .searchFromAnyApp)
      XCTAssertEqual(store.shortcuts(for: .searchFromAnyApp), [anywhere], "not recorded: \(why)")
    }
    XCTAssertEqual(store.refusal(Shortcut("j"), for: .searchFromAnyApp), "Add ⌘, ⌥ or ⌃, so other apps keep their keys.")
    XCTAssertNil(store.refusal(Shortcut("j"), for: .createWorkspace), "only Search from anywhere's keys")
    for shortcut in [Shortcut("s", [.command, .control]), Shortcut("j", .command), Shortcut("l", .option), Shortcut("u", .control),
                     Shortcut(.space, .option), Shortcut("k", [.command, .option, .shift])] {
      XCTAssertNil(store.refusal(shortcut, for: .searchFromAnyApp), "\(shortcut)")
    }

    // Saved before the recorder refused it (another Mac, an older Dew): works inside Dew, says why not elsewhere.
    store.setShortcuts([Shortcut("j"), anywhere], for: .searchFromAnyApp)
    XCTAssertEqual(store.appMapping[.searchFromAnyApp], [Shortcut("j"), anywhere])
    XCTAssertEqual(store.searchFromAnyAppShortcut, anywhere, "the hot key skips J")
    XCTAssertEqual(store.offReason(Shortcut("j"), for: .searchFromAnyApp), "Inside Dew only. Add ⌘, ⌥ or ⌃, so other apps keep their keys.")
    XCTAssertNil(store.offReason(anywhere, for: .searchFromAnyApp))
    XCTAssertNil(store.offReason(Shortcut("j"), for: .createWorkspace))
  }

  /// Modern's New Window is ⌘N, where it was ⌥⌘N. Nothing saved is rewritten: a remap of New Window saved
  /// before (it lists ⌥⌘N) reads ⌥⌘N as ⌘N while Search from anywhere keeps ⌥⌘N, or drops it when the person put ⌘N on
  /// another command; and in Modern New Window gives ⌘N way to a key the person put on another command.
  func testModernNewWindowSavedBeforeCommandNReadsTheNewWay() {
    let anywhere = Shortcut("n", [.command, .option]), commandN = Shortcut("n", .command), other = Shortcut("x", [.command, .control])
    func store(_ mode: ShortcutMappingMode, _ remaps: [CommandID: [Shortcut]]) -> ShortcutStore {
      var settings = CommandSettings()
      settings.shortcutMappingMode = mode
      settings.remappedCommands = Dictionary(uniqueKeysWithValues: remaps.map { ($0.key.rawValue, $0.value) })
      return makeStore(settings).0
    }
    for mode in [ShortcutMappingMode.modern, .classic] {
      var s = store(mode, [.newWindow: [anywhere, other]])
      XCTAssertEqual(s.standardMapping[.newWindow], [commandN, other], "\(mode)")
      XCTAssertTrue(s.conflictingShortcuts.isEmpty, "\(mode)")

      s = store(mode, [.newWindow: [anywhere, other], .lazySearch: [Shortcut(.space), commandN]])
      XCTAssertEqual(s.standardMapping[.newWindow], [other], "⌘N is the person's elsewhere (\(mode))")

      s = store(mode, [.newWindow: [anywhere], .searchFromAnyApp: [Shortcut("s", [.command, .control])]])
      XCTAssertEqual(s.standardMapping[.newWindow], [anywhere], "Search from anywhere moved off ⌥⌘N: theirs (\(mode))")
      XCTAssertTrue(s.conflictingShortcuts.isEmpty, "\(mode)")

      // Saved by this Dew (the mark): as saved, so ⌥⌘N recorded for New Window now is a clash to resolve.
      s = store(mode, [.newWindow: [anywhere, other]])
      s.setShortcuts([anywhere], for: .newWindow)
      XCTAssertTrue(s.settings.settings.keysSavedSinceAnywhere.contains(CommandID.newWindow.rawValue), "\(mode)")
      XCTAssertEqual(s.standardMapping[.newWindow], [anywhere], "\(mode)")
      XCTAssertEqual(s.conflictingCommandIDs, [.newWindow, .searchFromAnyApp], "\(mode)")
      XCTAssertTrue(s.settings.settings.accountSettings.keysSavedSinceAnywhere.isEmpty, "this Mac's own, never synced")
    }
    // New Workspace remapped in Modern before (its list holds the old ⌘N alias): the alias reads as gone, so ⌘N is
    // New Window's ("⌘N goes to New Window"), also when its saved ⌥⌘N reads as ⌘N.
    var s = store(.modern, [.createWorkspace: [Shortcut("w"), commandN]])
    XCTAssertEqual(s.standardMapping[.createWorkspace], [Shortcut("w")])
    XCTAssertEqual(s.standardMapping[.newWindow], [commandN], "Modern: New Window's")
    XCTAssertTrue(s.conflictingShortcuts.isEmpty)
    let altE = Shortcut("e", [.control, .option])
    s = store(.modern, [.createWorkspace: [altE, commandN], .newWindow: [anywhere]])
    XCTAssertEqual(s.standardMapping[.newWindow], [commandN])
    XCTAssertEqual(s.standardMapping[.createWorkspace], [altE])
    XCTAssertTrue(s.conflictingShortcuts.isEmpty)
    // ⌘N recorded on New Workspace now (this Dew saves its keys): theirs, and New Window gives way.
    s.setShortcuts([altE, commandN], for: .createWorkspace)
    XCTAssertEqual(s.standardMapping[.createWorkspace], [altE, commandN])
    XCTAssertEqual(s.standardMapping[.newWindow], [], "Modern: gives way")
    XCTAssertFalse(s.settings.settings.accountSettings.keysSavedSinceAnywhere.contains(CommandID.createWorkspace.rawValue))
    // Classic's New Window always had ⌘N: the same save there is a clash to resolve, as before.
    s = store(.classic, [.createWorkspace: [Shortcut("w"), commandN]])
    XCTAssertEqual(s.standardMapping[.newWindow]?.first, commandN)
    XCTAssertTrue(s.conflictingCommandIDs.isSuperset(of: [.newWindow, .createWorkspace]))
  }

  func testSingleKeyShortcutsDisabledSkipsThemForDisplay() {
    var settings = CommandSettings()
    settings.shortcutMappingMode = .classic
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
    XCTAssertFalse(store.popupMapping[.keepPopupAsPage]?.contains(Shortcut("o", .command)) ?? true, "⌘O is Classic's")
    XCTAssertEqual(store.popupMapping[.closePeek], [Shortcut("w", .command)], "⌘W closes a Peek")
    XCTAssertEqual(store.popupMapping[.findInPeek], store.standardMapping[.findText], "⌘F finds in a Peek, as in a page")
    XCTAssertEqual(store.popupMapping[.zoomResetInPeek], store.standardMapping[.zoomReset], "Actual Size works in Peek")
  }

  func testClassicPopupMappingKeepsAPeekWithCommandO() {
    var settings = CommandSettings()
    settings.shortcutMappingMode = .classic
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
    XCTAssertEqual(store.appMapping[.lazySearch], [Shortcut(.space), Shortcut(":"), Shortcut("t", [.command, .shift])],
                   "⌘ keys aren't moved")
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
