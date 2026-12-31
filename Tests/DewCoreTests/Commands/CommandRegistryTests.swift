import XCTest
@testable import DewCore

@MainActor
final class CommandRegistryTests: XCTestCase {
  private var context: PreviewCommandContext!
  private var env: CommandEnvironment!

  override func setUp() async throws {
    context = PreviewCommandContext.sample()
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
  }

  /// "Pin" and "pinned" find pinning, never a Favorites command; "favorite" finds Favorites (the names moved: pinned
  /// pages became pinned pages, and pinned pages Favorites). Search matches a word's start, so neither word may sit in
  /// Favorites' keywords.
  func testPinFindsPinningAndFavoriteFindsFavorites() {
    let commands = env.paletteCommands()
    func found(_ term: String) -> Set<CommandID> {
      Set(commands.filter { SearchTokens($0.row.searchText).matches([Substring(term)]) }.map(\.id))
    }
    let favorites: Set<CommandID> = [.addPageToFavorites, .unfavorite, .addFavorite]
    for term in ["pin", "pinned", "lock"] {
      XCTAssertTrue(found(term).contains(.pinMainPage), "\(term) finds Pin page")
      XCTAssertTrue(found(term).isDisjoint(with: favorites), "\(term): \(found(term).intersection(favorites))")
    }
    XCTAssertFalse(found("favorite").intersection(favorites).isEmpty, "favorite finds Favorites")
    XCTAssertFalse(found("favorite").contains(.pinMainPage))
  }

  // MARK: Registry shape

  func testRegistryCoversTheCatalog() {
    let registry = CommandRegistry.standard
    let rows = env.paletteCommands()
    XCTAssertGreaterThanOrEqual(registry.definitions.count, 170, "every command")
    XCTAssertGreaterThanOrEqual(rows.count, 150)
    XCTAssertEqual(Set(registry.ids).count, registry.ids.count, "ids are unique")
    XCTAssertTrue(rows.allSatisfy { !$0.row.title.isEmpty })
  }

  /// "Extensions from folders" opens `dew://unpacked-extensions`, listed only once an import found some, with how many
  /// aren't in Dew yet.
  func testExtensionsFromFoldersListedOnlyWhenAnImportFoundSome() {
    final class FakeExtensions: ExtensionCommandHandling {
      var found = 0, toAdd = 0, opened = 0
      var activeExtensionSummaries: [ExtensionSummary] { [] }
      func toggleExtensionPopup(_ extensionID: String) {}
      func importUnpackedExtension() {}
      func modalDidChange(from oldValue: Modal?, to newValue: Modal?) {}
      var defaultPasswordManagerExtensionID: String? { nil }
      var unpackedExtensionsFound: Int { found }
      var unpackedExtensionsToAdd: Int { toAdd }
      func openUnpackedExtensionsPage() { opened += 1 }
    }
    func row() -> CommandRow? { env.paletteCommands().first { $0.id == .openUnpackedExtensions }?.row }
    XCTAssertNil(row(), "no extensions system: not listed")
    let fake = FakeExtensions()
    env.extensions = fake
    XCTAssertNil(row(), "none found: not listed")
    fake.found = 2
    fake.toAdd = 1
    XCTAssertEqual(row()?.title, "Extensions from folders")
    XCTAssertEqual(row()?.subtitle, "1 to add")
    fake.toAdd = 0
    XCTAssertNil(row()?.subtitle, "all added: no count")
    env.run(.openUnpackedExtensions, keyboardShortcut: false)
    XCTAssertEqual(fake.opened, 1, "opens their page")
  }

  /// "View Dew Keychain passwords" isn't offered (command bar, Dew Agent) while another password manager's extension is
  /// the default, as Settings leaves Dew Keychain's list out then; with Dew Keychain or no password manager it is.
  func testViewDewKeychainPasswordsNotOfferedWhileAnExtensionFillsLogins() {
    final class FakeExtensions: ExtensionCommandHandling, ExtensionDefaultsProviding {
      var currentPasswordManager = ExtensionDefaults.builtIn
      var activeExtensionSummaries: [ExtensionSummary] { [] }
      func toggleExtensionPopup(_ extensionID: String) {}
      func importUnpackedExtension() {}
      func modalDidChange(from oldValue: Modal?, to newValue: Modal?) {}
      var defaultPasswordManagerExtensionID: String? { nil }
      var passwordManagerChoices: [ExtensionDefaultChoice] { [] }
      var adBlockerChoices: [ExtensionDefaultChoice] { [] }
      var currentAdBlocker: String { ExtensionDefaults.builtIn }
      func setDefaultPasswordManager(_ id: String) {}
      func setDefaultAdBlocker(_ id: String) {}
      func setDefaultInSetup(_ id: String, kind: ExtensionDefaultKind) {}
      func shownDefault(_ kind: ExtensionDefaultKind) -> String { currentPasswordManager }
      func defaultInstall(_ kind: ExtensionDefaultKind) -> DefaultExtensionInstall? { nil }
      func retryDefaultInstall(_ kind: ExtensionDefaultKind) {}
    }
    let fake = FakeExtensions()
    env.extensions = fake
    let onePassword = ExtensionDefaults.passwordManagers.first { $0.name == "1Password" }!.id
    for (manager, offered) in [(ExtensionDefaults.builtIn, true), (ExtensionDefaults.off, true), (onePassword, false)] {
      fake.currentPasswordManager = manager
      XCTAssertEqual(env.row(.viewDewPasswords) != nil, offered, manager)
      XCTAssertEqual(env.paletteCommands().contains { $0.id == .viewDewPasswords }, offered, manager)
    }
  }

  /// Commands that are gone, by what they were, with the keys they had that now bind nothing. A saved remap, shortcut or
  /// menu item naming one finds nothing and does nothing (here, and `ShortcutStoreTests` for remaps).
  static let droppedCommands: [(feature: String, ids: [String], freedKeys: [Shortcut])] = [
    ("the workspace template gallery", ["openWorkspaceTemplateGallery", "shareToWorkspaceTemplateGallery"], []),
    ("Insert mode", ["enterInsertMode", "enterInsertModeInSideView", "exitInsertMode"], []),
    ("Bookface", ["openBookfacePage"], [Shortcut("y")]),
    ("tags, which Shelves replace", ["assignTag", "assignTagSide", "toggleTagsManager", "chooseEditTag", "removeAllTags"],
     [Shortcut("t"), Shortcut("t", .shift), Shortcut("t", .option)]),
  ]

  func testDroppedCommandsDoNothing() {
    for (feature, ids, freedKeys) in Self.droppedCommands {
      for raw in ids {
        let id = CommandID(raw)
        XCTAssertNil(env.registry[id], "\(feature): \(raw)")
        XCTAssertNil(env.row(id), "\(feature): \(raw)")
        XCTAssertFalse(env.paletteCommands().contains { $0.id == id }, "\(feature): \(raw)")
        let before = context.log
        env.run(id, keyboardShortcut: true)
        env.performMenuCommand(id, keyEvent: nil)
        XCTAssertEqual(context.log, before, "\(feature): \(raw) opened nothing")
        XCTAssertNil(env.modals.modal, "\(feature): \(raw)")
      }
      for mapping in [DefaultShortcuts.modern, DefaultShortcuts.classicStyle] {
        for key in freedKeys {
          XCTAssertFalse(mapping.entries.contains { $0.shortcuts.contains(key) }, "\(feature): \(key) is free")
        }
      }
    }
  }

  /// New Folder with selected pages, when none of them can go in a folder (Side pages only), is disabled in
  /// the command bar as in the "+" menu.
  func testNewFolderIsDisabledWhenItCantMakeOne() {
    XCTAssertEqual(env.paletteCommands().first { $0.id == .newFolder }?.row.disabled, false)
    context.canMakeNewFolder = false
    XCTAssertEqual(env.paletteCommands().first { $0.id == .newFolder }?.row.disabled, true)
  }

  /// On a page that can't be pinned (a New Page, `PinnedSection.canPin`), Pin page is grayed out, with nothing said, and
  /// Pin or unpin page's key does nothing.
  func testPinPageIsGrayedOutAndItsKeyDoesNothingOnAPageThatCantBePinned() {
    func row(_ id: CommandID) -> CommandRow? { env.paletteCommands().first { $0.id == id }?.row }
    context.primaryTabID = context.tabs[0].id
    context.tabs[0].isPinned = false
    XCTAssertEqual(row(.pinMainPage)?.disabled, false)
    let subtitle = row(.pinMainPage)?.subtitle
    context.tabs[0].canPin = false
    XCTAssertEqual(row(.pinMainPage)?.disabled, true)
    XCTAssertEqual(row(.pinMainPage)?.subtitle, subtitle, "nothing said")
    env.run(.togglePinPage, keyboardShortcut: true)
    XCTAssertFalse(context.tabs[0].isPinned)
  }

  /// Unlock side page needs a pinned side page: it isn't available with no split screen open.
  func testUnpinSidePageNeedsAPinnedSidePage() {
    func disabled(_ id: CommandID) -> Bool? { env.paletteCommands().first { $0.id == id }?.row.disabled }
    context.secondaryTabID = nil
    XCTAssertEqual(disabled(.unpinSidePage), true, "no side page")
    XCTAssertEqual(disabled(.pinSidePage), true, "no side page")
    context.secondaryTabID = context.tabs[1].id
    context.setTabPinned([context.tabs[1].id], pinned: false)
    XCTAssertEqual(disabled(.unpinSidePage), true, "not locked")
    XCTAssertEqual(disabled(.pinSidePage), false)
    context.setTabPinned([context.tabs[1].id], pinned: true)
    XCTAssertEqual(disabled(.unpinSidePage), false)
    XCTAssertEqual(disabled(.pinSidePage), true)
    // A page in the Side section (not paired with the main page): Pin side page is off, and says why.
    context.setTabPinned([context.tabs[1].id], pinned: false)
    context.tabs[1].canPin = false
    XCTAssertEqual(disabled(.pinSidePage), true)
    XCTAssertEqual(env.row(.pinSidePage)?.subtitle, BrowserActions.sidePagesCantBePinned)
  }

  func testPersistedIDsKeepOldTypos() {
    XCTAssertEqual(CommandID.reloadPage.rawValue, "reloadMainPage")
    XCTAssertEqual(CommandID.doneMainSubPages.rawValue, "doneSubPages")
    XCTAssertEqual(CommandID.goToLastPage.rawValue, "goToLasttPage")
    XCTAssertEqual(CommandID.clearWorkspace.rawValue, "clearWorkpace")
    for id: CommandID in [.reloadPage, .doneMainSubPages, .goToLastPage, .clearWorkspace] {
      XCTAssertNotNil(CommandRegistry.standard[id], "\(id) registered")
    }
  }

  func testRemappableOrderIncludesAllEditableCommands() {
    let remappable = Set(CommandRegistry.standard.remappableOrder)
    for id: CommandID in [
      .doneMainPage, .renameMainPage, .newPage, .newPageInSide, .newFolder, .newPrivateWindow, .togglePinPage,
      .doneActivePage, .editActivePageLink, .goBackInActive, .goForwardInActive, .nextPageInActive, .previousPageInActive,
      .toggleFocus, .goToWorkspace(0), .goToPage(0), .goToPage(8), .goToFavorite(0),
      .moveWorkspaceUp, .moveWorkspaceDown, .windowFullscreen, .zoomTextIn, .zoomTextOut,
      .closePeek, .keepPopupAsPage,
    ] {
      XCTAssertTrue(remappable.contains(id), "\(id.rawValue) is remappable")
    }
    XCTAssertFalse(remappable.contains(.resetAccount), "old id nil")
    XCTAssertFalse(remappable.contains(.smoothScrollDown), "documentation row")
  }

  func testShortcutSettingsCommandsIncludeShortcutOnlyWithoutClutteringPalette() {
    let paletteIDs = Set(env.paletteCommands().map(\.id))
    let settingsIDs = Set(env.shortcutSettingsCommands().map(\.id))
    for id: CommandID in [
      .goToWorkspace(0), .goToPage(0), .goToFavorite(0), .windowFullscreen, .zoomTextIn, .closePeek, .keepPopupAsPage,
      .newPageInSide, .togglePinPage, .doneActivePage, .editActivePageLink, .goBackInActive, .goForwardInActive,
      .nextPageInActive, .previousPageInActive,
    ] {
      XCTAssertFalse(paletteIDs.contains(id), "\(id.rawValue) stays out of ⌘K palette")
      XCTAssertTrue(settingsIDs.contains(id), "\(id.rawValue) appears in Settings › Shortcuts")
      XCTAssertNotNil(env.commandTitle(for: id), "\(id.rawValue) has a readable title")
    }
    XCTAssertTrue(paletteIDs.contains(.newPrivateWindow))
  }

  func testNewPrivateWindowGoToPageAndTogglePinPage() {
    env.run(.newPrivateWindow, keyboardShortcut: true)
    XCTAssertEqual(context.log.last, "openNewPrivateWindow")

    // Go to page 2 (index 1) and Go to last page (index 8, Chrome's ⌘9).
    let mainTabs = context.tabs.filter { $0.workspaceID == context.currentWorkspaceID && !$0.isInSideView }
    XCTAssertGreaterThanOrEqual(mainTabs.count, 3)
    env.run(.goToPage(1), keyboardShortcut: true)
    XCTAssertEqual(context.primaryTabID, mainTabs[1].id)
    env.run(.goToPage(8), keyboardShortcut: true)
    XCTAssertEqual(context.primaryTabID, mainTabs.last?.id, "index 8 jumps to the last page in the active pane")

    // Toggle lock page locks then unlocks.
    context.primaryTabID = context.tabs[0].id
    context.tabs[0].isPinned = false
    env.run(.togglePinPage, keyboardShortcut: true)
    XCTAssertTrue(context.tabs[0].isPinned)
    env.run(.togglePinPage, keyboardShortcut: true)
    XCTAssertFalse(context.tabs[0].isPinned)
  }

  /// With the address in the sidebar the sidebar toggle enters and leaves Focus on its own curve (fastSnap), so the
  /// sidebar slides as fast as with the address on top; Focus's own command keeps slowSmooth (logged without a curve).
  func testSidebarToggleEntersFocusOnTheSidebarCurve() {
    context.setBoolPreference(.addressBarInSidebar, true)
    env.run(.toggleLeftPanel, keyboardShortcut: true)
    XCTAssertEqual(context.log.last, "setFocusMode(true, fastSnap)", "collapsing the docked sidebar enters Focus")
    env.run(.toggleLeftPanel, keyboardShortcut: true)
    XCTAssertTrue(context.log.contains("setFocusMode(false, fastSnap)"), "the toggle leaves Focus on the same curve")
    env.toggleFocusMode()
    XCTAssertTrue(context.log.contains("setFocusMode(true)"), "Focus itself: slowSmooth")
  }

  func testCategoriesAndSectionTitles() {
    XCTAssertEqual(Array(CommandCategory.allCases.prefix(2)), [.yours, .workspaces], "the person's own commands first")
    XCTAssertEqual(CommandCategory.sections([CommandCategory.pages, .workspaces, .pages], by: { $0 }).map(\.0), [.workspaces, .pages],
                   "case order, and no section for a category with nothing (Your commands here)")
    XCTAssertEqual(CommandCategory.sections([CommandCategory.pages, .yours], by: { $0 }).map(\.0), [.yours, .pages])
    XCTAssertEqual(CommandCategory.passwordsCredentials.sectionTitle, "Password Manager")
    XCTAssertEqual(CommandCategory.webAppActions.sectionTitle, "Quick Actions")
    XCTAssertEqual(env.row(.goBackToMainPinnedUrl)?.category, .webNavigation)
    XCTAssertEqual(env.row(.editPinnedUrl)?.category, .customization)
  }

  func testDynamicRowsReadContext() {
    XCTAssertEqual(env.row(.doneMainPage)?.subtitle, "GitHub", "the main page's title")
    let focusOff = env.row(.focusMode)?.title
    context.chrome.focusMode = true
    XCTAssertNotEqual(env.row(.focusMode)?.title, focusOff, "the row follows Focus Mode")
    // Free page grays out with nothing loaded to free, as the page's menu does; Free side page frees the side page.
    let main = context.tabs[0].id, side = context.tabs[1].id
    XCTAssertEqual(env.row(.freeMainPage)?.disabled, false)
    XCTAssertEqual(env.row(.freeSidePage)?.disabled, true, "no side page")
    env.run(.freeMainPage)
    XCTAssertEqual(context.log.last, "freePages([\(main)])")
    XCTAssertEqual(env.row(.freeMainPage)?.disabled, true, "nothing left to free")
    context.secondaryTabID = side
    XCTAssertEqual(env.row(.freeSidePage)?.disabled, false)
    env.run(.freeSidePage)
    XCTAssertEqual(context.log.last, "freePages([\(side)])")
    context.selectedTabIDs = [context.tabs[0].id, context.tabs[1].id]
    XCTAssertEqual(env.row(.moveMainPage)?.subtitle?.contains("2"), true, "counts the selection")
    XCTAssertEqual(env.row(.freeMainPage)?.disabled, false, "frees the selection, loaded or not")
    // The cookies row says what pressing it does: it changes with the setting (a Block / Allow mix-up shows here).
    context.setBoolPreference(.allowThirdPartyCookies, false)
    let cookiesBlocked = env.row(.toggleThirdPartyCookies)?.title
    context.setBoolPreference(.allowThirdPartyCookies, true)
    XCTAssertEqual(cookiesBlocked?.contains("Allow"), true, "blocked, the row offers to allow them: \(cookiesBlocked ?? "-")")
    XCTAssertNotEqual(env.row(.toggleThirdPartyCookies)?.title, cookiesBlocked, "the cookies row follows the setting")
  }

  /// Command rows put "– " before their subtitle themselves (`LazySearchRow`): one in the subtitle showed "– – …".
  func testNoCommandSubtitleStartsWithADash() {
    context.workspaces.append(WorkspaceSummary(title: "Scratch", icon: ""))
    context.workspaces.append(WorkspaceSummary(id: Workspace.agentsWorkspaceId, title: Workspace.agentsTitle, icon: Workspace.agentsIcon,
                                               isSpecial: true, isAgents: true))
    XCTAssertEqual(env.row(.deleteAllEmptyWorkspaces)?.subtitle?.contains("1"), true, "an empty Agent hub isn't one to delete")
    for id in env.registry.ids {
      guard let subtitle = env.row(id)?.subtitle else { continue }
      XCTAssertFalse(subtitle.hasPrefix("–") || subtitle.hasPrefix("-"), "\(id.rawValue): \(subtitle)")
    }
  }

  /// Agent hub's name, icon and settings are Dew's; any other workspace's are the person's.
  func testInAgentHubWorkspaceEditsAreDisabled() {
    let ids: [CommandID] = [.editWorkspaceTitle, .editWorkspaceIcon, .editWorkspaceSettings]
    XCTAssertEqual(([.pinMainPage] + ids).filter { env.row($0)?.disabled == true }, [], "a page shown in a workspace of the person's")
    let agents = WorkspaceSummary(id: Workspace.agentsWorkspaceId, title: Workspace.agentsTitle, icon: Workspace.agentsIcon,
                                  isSpecial: true, tabCount: 1, isAgents: true)
    context.workspaces.append(agents)
    context.tabs[0].workspaceID = agents.id
    context.currentWorkspaceID = agents.id
    XCTAssertEqual(ids.filter { env.row($0)?.disabled == true }, ids)
  }

  func testRowShortcutsComeFromMappingOrFixedShortcut() {
    XCTAssertEqual(env.rowShortcutStrings(.doneMainPage, row: env.row(.doneMainPage)!), ["d"])
    XCTAssertEqual(env.rowShortcutStrings(.toggleFocus, row: env.row(.toggleFocus)!), ["command", ";"])
    XCTAssertEqual(env.rowShortcutStrings(.renameMainPage, row: env.row(.renameMainPage)!), [])
  }

  // MARK: Execution

  func testDoneMainPageClosesPrimaryTab() {
    let primary = context.primaryTabID!
    env.run(.doneMainPage, keyboardShortcut: true)
    XCTAssertTrue(context.log.contains("closeTab(\(primary))"))
    XCTAssertNil(context.primaryTabID)
  }

  /// ⌘W with no page to mark done, on a workspace with no pages (pages being closed don't count), closes its window
  /// while another browser window is open: never the only window, a held ⌘W's repeat, or the row.
  func testDoneActivePageOnAnEmptyWorkspaceClosesTheWindowWhenAnotherIsOpen() {
    let work = context.currentWorkspaceID!
    let primary = context.primaryTabID!
    context.hasOtherBrowserWindow = true
    env.run(.doneActivePage, keyboardShortcut: true)
    XCTAssertTrue(context.log.contains("closeTab(\(primary))"), "a page: marked done")
    for tab in context.tabs(inWorkspace: work) {
      context.closeTab(tab.id, source: .app, stackUndo: true, userInitiated: true, canUndo: true)
    }
    XCTAssertFalse(context.recentlyClosedTabs.isEmpty, "still undoable")
    XCTAssertFalse(context.log.contains("closeWindow"), "it had a page")
    env.run(.doneActivePage, keyboardShortcut: true, isRepeat: true)
    XCTAssertFalse(context.log.contains("closeWindow"), "a held ⌘W's repeat")
    env.run(.doneActivePage)
    XCTAssertFalse(context.log.contains("closeWindow"), "the command bar's row")
    context.hasOtherBrowserWindow = false
    env.run(.doneActivePage, keyboardShortcut: true)
    XCTAssertFalse(context.log.contains("closeWindow"), "the only window")
    context.hasOtherBrowserWindow = true
    env.run(.doneActivePage, keyboardShortcut: true)
    XCTAssertEqual(context.log.last, "closeWindow")
  }

  /// Done on a pinned page frees it (its pane goes empty, the page stays pinned), with no question.
  func testDoneOnPinnedTabFreesIt() {
    let pinned = context.tabs[0].id
    context.tabs[0].isPinned = true
    env.run(.doneMainPage, keyboardShortcut: true)
    XCTAssertNil(env.modals.modal, "no question")
    XCTAssertEqual(context.log.last, "closePinned([\(pinned)])")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("closeTab") })
  }

  /// In a mini-window, Done on a pinned page or a favorite closes the window as its close light does, the page kept
  /// where it is (not brought back to the main window): nothing is closed or freed. In the main window a pinned page is
  /// freed.
  func testDoneInAMiniWindowKeepsAPinnedPageOrAFavorite() {
    let pinned = context.tabs[0].id
    context.tabs[0].isPinned = true
    context.tabs[0].isPoppedOut = true
    env.markDone(.tab(pinned), source: .app)
    XCTAssertEqual(context.log.last, "closeMiniWindow(\(pinned))")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("closeTab") || $0.hasPrefix("closePinned") })

    let favorite = TabSummary(title: "Gmail", url: URL(string: "https://mail.google.com/"), isPoppedOut: true)
    context.favorites = [favorite]
    env.markDone(.tab(favorite.id), source: .app)
    XCTAssertEqual(context.log.last, "closeMiniWindow(\(favorite.id))")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("closeTab") })

    // In a selection, a popped-out pinned page is freed where it is, as any pinned page in one.
    context.tabs[0].isPoppedOut = true
    let before = context.log.count
    context.selectedTabIDs = [pinned]
    env.markDone(.selection([pinned]), source: .app)
    let after = context.log.dropFirst(before)
    XCTAssertFalse(after.contains { $0.hasPrefix("closeMiniWindow") || $0.hasPrefix("closeTab") }, "\(after)")
    XCTAssertTrue(after.contains("closePinned([\(pinned)])"), "\(after)")

    // A normal page in a mini-window is still marked as done.
    let page = context.tabs[1].id
    context.tabs[1].isPinned = false
    context.tabs[1].isPoppedOut = true
    env.markDone(.tab(page), source: .app)
    XCTAssertTrue(context.log.contains("closeTab(\(page))"), "\(context.log)")

    // A link's preview of a page already open, with unsaved changes: kept, so nothing asks "Leave site?" (as its close
    // light); a page Done closes still asks.
    let open = context.tabs[0].id
    context.tabs[0].isPinned = false
    context.tabs[0].isPoppedOut = true
    context.alreadyOpenPreviews = [open]
    context.unsavedPages = [open]
    context.clearLog()
    env.markDone(.tab(open), source: .keyboardShortcut)
    XCTAssertEqual(context.log, ["closeMiniWindow(\(open))"])
    context.alreadyOpenPreviews = []
    context.tabs[0].isPoppedOut = true
    env.markDone(.tab(open), source: .keyboardShortcut)
    XCTAssertEqual(context.log.dropFirst().first, "askBeforeClosing([\(open)])", "\(context.log)")
  }

  /// ⌘K's "Mark mini-window as done" is the person's Done, with their source as "Mark page as done" has (a command or
  /// script's `.commandLine` would leave the keyboard in Dew instead of where the close light sends it).
  func testMarkMiniWindowAsDoneFromTheCommandBarIsThePersonsDone() {
    let page = context.tabs[1].id
    context.tabs[1].isPinned = false
    context.tabs[1].isPoppedOut = true
    context.miniWindowTabID = page
    env.run(.markMiniWindowAsDone)
    XCTAssertTrue(context.log.contains("closeTab(\(page))"), "\(context.log)")
    XCTAssertEqual(context.closeSources, [.app])
  }

  func testSelectionTargetSemantics() {
    let ids = [context.tabs[0].id, context.tabs[1].id]
    context.selectedTabIDs = ids
    env.run(.moveMainPage)
    XCTAssertEqual(env.modals.modal, .workspaceMoveView(.selection(ids)))
    XCTAssertEqual(context.selectedTabIDs, ids, ".primaryTab variant keeps the selection")
    env.modals.dismiss()
    env.run(.freeMainPage)
    XCTAssertEqual(context.log.last, "freePages(\(ids))")
    XCTAssertEqual(context.selectedTabIDs, ids, "Free page leaves the selection, as the page's menu does")
    env.run(.doneMainPage)
    XCTAssertEqual(context.selectedTabIDs, [], "selection is cleared after marking done")
    XCTAssertEqual(context.log.filter { $0.hasPrefix("closeTab") }.count, 2)
  }

  func testCopyLinkShowsToast() {
    let before = context.toasts.count
    env.run(.copyLinkMainPage)
    XCTAssertTrue(context.log.contains("copy:https://github.com"))
    XCTAssertEqual(context.toasts.count, before + 1)
    XCTAssertEqual(context.toasts.last?.subtitle, "https://github.com", "the toast shows the link copied")
  }

  func testLazySearchCommandsToggle() {
    env.run(.lazySearch)
    XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest()))
    env.run(.lazySearch)
    XCTAssertNil(env.modals.modal)
    env.run(.lazySearchCommands)
    XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest(filter: .command)))
    env.run(.lazySearchCommands)
    XCTAssertNil(env.modals.modal)
    env.run(.lazySearchInSide)
    XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest(modifiers: .side)))
  }

  /// ⌘T in a private window (New Private Window) on its New Page: stays there, never emptying the workspace into
  /// another one. Esc closes that window when another is open; an incognito workspace in an ordinary window, or the last
  /// window, goes back to the workspace before as it did.
  func testNewPageAndEscInAPrivateWindow() {
    for (ownWindow, otherWindow, closes) in [(true, true, true), (false, true, false), (true, false, false)] {
      context = PreviewCommandContext.sample()
      env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
      context.createWorkspace(title: "Hidden", icon: "x", isPrivate: true, switchTo: true)
      context.isPrivateWindowOnItsWorkspace = ownWindow
      context.hasOtherBrowserWindow = otherWindow
      let (page, _) = openPageSearch()
      let label = "own window \(ownWindow), other window \(otherWindow)"
      env.run(.newPage, keyboardShortcut: true)
      XCTAssertEqual(env.modals.modal, newPageBar(), label)
      XCTAssertFalse(context.log.contains("goToLastAccessedWorkspace"), label)
      XCTAssertFalse(context.log.contains("closeTab(\(page))"), label)
      env.modals.clickOut(keyboardShortcut: true)
      XCTAssertNil(env.modals.modal, label)
      // Closing, the window takes its New Page and workspace with it (the app's `BrowserActions.windowDidLeave`).
      XCTAssertEqual(context.log.contains("closeTab(\(page))"), !closes, label)
      XCTAssertEqual(context.log.contains("closeWindow"), closes, label)
      XCTAssertEqual(context.log.contains("goToLastAccessedWorkspace"), !closes, label)
    }
  }

  /// Lazy Search opened by itself as a new workspace was named: the ⌘T pressed out of habit right behind it keeps it
  /// open, and so does any later one on that New Page.
  func testNewPageRightAfterNamingAWorkspaceKeepsLazySearchOpen() {
    env.newPageAfterNamingWorkspace()
    XCTAssertEqual(env.modals.modal, newPageBar())
    env.run(.newPage)
    XCTAssertEqual(env.modals.modal, newPageBar(), "the habitual ⌘T keeps it open")
    env.run(.newPage)
    XCTAssertEqual(env.modals.modal, newPageBar(), "a New Page's ⌘T keeps it open")
    env.timing.newPageAfterNamingKeepsOpen = 2
    env.modals.dismiss()
    // Opened by itself, closed, another bar opened: ⌘T closes that one.
    env.newPageAfterNamingWorkspace()
    env.modals.dismiss()
    env.presentLazySearch()
    env.run(.newPage)
    XCTAssertNil(env.modals.modal, "another presentation's ⌘T isn't held")
    // A ⌘T that opened it before the naming's own opening ran: left open.
    env.run(.newPage)
    env.newPageAfterNamingWorkspace()
    XCTAssertEqual(env.modals.modal, newPageBar(), "already open: left open")
    env.modals.dismiss()
    // Something else opened meanwhile stays in front.
    env.modals.present(.accountPreferences(.shortcuts))
    env.newPageAfterNamingWorkspace()
    XCTAssertEqual(env.modals.modal, .accountPreferences(.shortcuts), "another modal isn't replaced")
  }

  /// A fresh New Page that is there but not shown (one the person pinned) is shown again, not made twice.
  func testNewPageReusesAFreshNewPageThatIsNotShown() {
    let page = context.primaryTabID
    env.run(.newPage)
    env.modals.dismiss()
    context.primaryTabID = page
    context.clearLog()
    env.run(.newPage)
    XCTAssertFalse(context.log.contains("newPage(side:false)"))
    XCTAssertTrue(context.log.contains { $0.hasPrefix("goToTab(") })
    XCTAssertEqual(env.modals.modal, newPageBar())
  }

  /// ⌘T on another Lazy Search (⌘L on a page) closes it and touches no page.
  func testNewPageShortcutClosesAnotherLazySearchWithoutClosingAPage() {
    env.presentLazySearch()
    context.clearLog()
    env.run(.newPage)
    XCTAssertNil(env.modals.modal)
    XCTAssertFalse(context.log.contains { $0.hasPrefix("closeTab(") })
  }

  /// A selection sent to the split screen (⇧→) is one Undo step: the first page sent starts it.
  func testASelectionSentToSideIsOneUndoStep() {
    context.selectedTabIDs = context.tabs.filter { !$0.isInSideView }.prefix(2).map(\.id)
    env.run(.sendToSideView)
    XCTAssertEqual(context.stackFlags, [false, true])
  }

  /// One Undo for a selection marked as done brings back the pages it closed, and the pinned ones it freed, and nothing
  /// from before: the batch starts at the first page that closes, not at the first page picked (a pinned page picked
  /// first is freed after the closes, joining their step).
  func testASelectionsUndoBatchStartsAtTheFirstPageItCloses() {
    let ids = context.tabs.prefix(3).map(\.id)
    context.tabs[0].isPinned = true
    env.markDone(.selection(Array(ids)), source: .app)
    XCTAssertEqual(context.stackFlags, [false, true, true], "the pages closed start the batch; the pinned page's free joins it")
    XCTAssertFalse(context.tabs.contains { $0.id == ids[1] || $0.id == ids[2] })
    XCTAssertEqual(context.log.last, "closePinned([\(ids[0])],stacked)")
    XCTAssertTrue(context.tabs.contains { $0.id == ids[0] }, "the pinned page stays, freed")
    XCTAssertNil(env.modals.modal)

    // Only pinned pages: the free is a step of its own, one for them all.
    context = PreviewCommandContext.sample()
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    context.tabs[0].isPinned = true; context.tabs[1].isPinned = true
    let both = context.tabs.prefix(2).map(\.id)
    env.markDone(.selection(Array(both)), source: .app)
    XCTAssertEqual(context.stackFlags, [false])
    XCTAssertEqual(context.log.last, "closePinned(\(Array(both)))")

    context = PreviewCommandContext.sample()
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    env.markDone(.selection(context.tabs.prefix(3).map(\.id)), source: .app)
    XCTAssertEqual(context.stackFlags, [false, true, true])
  }

  func testClosingSubpagesIsOneUndoBatch() {
    let parent = context.tabs[0].id
    context.tabs[1].parentID = parent; context.tabs[2].parentID = parent
    context.tabs[0].childIDs = [context.tabs[1].id, context.tabs[2].id]
    env.closeSubpages(of: parent, source: .app)
    XCTAssertEqual(context.stackFlags, [false, true])

    // Done on a pinned page frees it, with no question: its subpages stay (⌥D marks them done, one batch as above).
    context = PreviewCommandContext.sample()
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let pinned = context.tabs[0].id
    context.tabs[0].isPinned = true
    context.tabs[1].parentID = pinned; context.tabs[2].parentID = pinned
    context.tabs[0].childIDs = [context.tabs[1].id, context.tabs[2].id]
    env.run(.doneMainPage, target: .page(pinned))
    XCTAssertNil(env.modals.modal, "no question")
    XCTAssertEqual(context.log.last, "closePinned([\(pinned)])")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("closeTab(") }, "its subpages stay")
  }

  func testEscapeOnLazySearchRemovesFreshNewPage() {
    env.run(.newPage)
    let fresh = context.primaryTabID!
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(env.modals.modal)
    XCTAssertTrue(context.log.contains("closeTab(\(fresh))"))
  }

  // MARK: The New Page's own search (NewPageSearchLook)

  /// A New Page's bar as ⌘T (or New Side Page) shows it: the page's own search, bound to the New Page its pane shows.
  private func newPageBar(inSide: Bool = false) -> Modal {
    .lazySearch(LazySearchRequest(modifiers: inSide ? .side : nil, createLastTab: true,
                                  newPageID: inSide ? context.secondaryTabID : context.primaryTabID))
  }

  /// The New Page's own search, open on a fresh New Page, with its model as the app holds it.
  private func openPageSearch(inSide: Bool = false) -> (page: UUID, model: LazySearchModel) {
    env.run(inSide ? .newPageInSide : .newPage, keyboardShortcut: true)
    guard case .lazySearch(let request)? = env.modals.modal else { fatalError("no bar") }
    let model = LazySearchModel(env: env, request: request)
    env.currentLazySearchModel = { model }
    return ((inSide ? context.secondaryTabID : context.primaryTabID)!, model)
  }

  /// Classic: Esc steps out of a mode, then clears the text, then gives the page up for the one before it. Modern: one
  /// Esc, whatever is in the field. A click on the picture never closes anything.
  func testEscOnTheNewPagesOwnSearchStepsOutThenClearsThenGivesThePageUp() {
    let (page, model) = openPageSearch()
    XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal))
    // No ⌥ Replace or ⇧ Side Page chip in a New Page's field, in Commands either; a bar over the window keeps both.
    XCTAssertEqual(model.modifierChips, [])
    model.filter = .command
    XCTAssertEqual(model.modifierChips, [], "Commands")
    model.filter = nil
    // With no chip to show it, ⇧ held long or tapped twice locks nothing there; held, it still opens in a Side Page.
    for (search, locks) in [(model, LazySearchModifiers()), (LazySearchModel(env: env, request: LazySearchRequest()), .side)] {
      env.keyboard.currentModifiers = [.shift]
      XCTAssertTrue(search.pressedModifiers.contains(.side))
      search.applyLockGesture([.shift])
      XCTAssertEqual(search.lockedModifiers, locks)
      env.keyboard.currentModifiers = []
    }
    XCTAssertEqual(LazySearchModel(env: env, request: LazySearchRequest()).modifierChips, [.here, .side])
    // Nor does its highlighted row say Replace: ⇧, with ⌥ or without, opens in a Side Page; ⌥ alone shows the
    // row's own verb. A bar over the window keeps its texts.
    let floating = LazySearchModel(env: env, request: LazySearchRequest())
    for pinned in [LazySearchModifiers.side, [.here, .side], .here] {
      model.lockedModifiers = pinned
      floating.lockedModifiers = pinned
      let text = model.highlightedActionText, other = floating.highlightedActionText
      XCTAssertFalse(text.contains("Replace"), "\(pinned): \(text)")
      if model.activeModifiers.contains(.side) { XCTAssertEqual(text, "Open in a Side Page", "\(pinned)") }
      XCTAssertEqual(other, floating.activeModifiers.actionDescription(actionVerb: floating.verb(for: floating.selectedOption)),
                     "\(pinned): the floating bar's own text")
      if floating.activeModifiers == [.here, .side] { XCTAssertEqual(other, "Replace current page in a Side Page") }
    }
    model.lockedModifiers = []
    model.searchText = "git"
    model.filter = .history
    env.setMappingMode(.classic)
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(model.filter, "the first Esc leaves the mode")
    XCTAssertEqual(model.searchText, "git", "and keeps the text")
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertEqual(model.searchText, "", "the next clears it")
    XCTAssertNotNil(env.modals.modal)
    env.modals.clickOut(keyboardShortcut: false)
    XCTAssertNotNil(env.modals.modal, "a click on the page closes nothing")
    XCTAssertFalse(context.log.contains("closeTab(\(page))"))
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(env.modals.modal)
    XCTAssertTrue(context.log.contains("closeTab(\(page))"), "Work has other pages to go back to")

    env.setMappingMode(.modern)
    let (next, nextModel) = openPageSearch()
    nextModel.searchText = "git"
    nextModel.filter = .history
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(env.modals.modal, "Modern: one Esc, with text and a mode")
    XCTAssertTrue(context.log.contains("closeTab(\(next))"), "Modern: the page given up at once")
  }

  /// A sole ordinary New Page (a new workspace's), with nowhere to go back to, is kept on Esc. Classic: its search stays
  /// open with the caret. Modern: one Esc leaves the field, as a page's (design rule M12), and clears it: the search
  /// closes so Dew has the keys, and doesn't come back by itself (another bar closing over it) until asked for: ⌘L, a
  /// click on it, ⌘T, Lazy Search's keys.
  func testEscOnASoleNewPageKeepsIt() {
    let empty = WorkspaceSummary(title: "Empty", icon: "e", tabCount: 0, lastAccessed: Date())
    context.workspaces.append(empty)
    context.currentWorkspaceID = empty.id
    context.primaryTabID = nil
    env.setMappingMode(.classic)
    var (page, model) = openPageSearch()
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertEqual(env.modals.modal, newPageBar(), "Classic: its search stays open")
    XCTAssertFalse(context.log.contains("closeTab(\(page))"))
    env.modals.dismiss()

    env.setMappingMode(.modern)
    (page, model) = openPageSearch()
    model.searchText = "git"
    model.filter = .history
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(env.modals.modal, "Modern: one Esc leaves the field, so Dew has the keys")
    XCTAssertEqual(model.searchText, "", "and clears it")
    XCTAssertNil(model.filter, "its mode too")
    XCTAssertEqual(context.primaryTabID, page, "the New Page stays")
    XCTAssertFalse(context.log.contains("closeTab(\(page))"))
    XCTAssertFalse(env.restoreEmbeddedNewPageSearch(), "its search doesn't come back by itself")
    // Reword's bar over it closing: the New Page stays, its search still left.
    env.modals.present(.lazySearch(LazySearchRequest(filter: .ai)))
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(env.modals.modal)
    XCTAssertFalse(context.log.contains("closeTab(\(page))"))
    XCTAssertFalse(env.restoreEmbeddedNewPageSearch())
    // Switched to Classic meanwhile: its search comes back, as Classic never leaves it; back in Modern, Esc leaves it again.
    env.setMappingMode(.classic)
    XCTAssertTrue(env.restoreEmbeddedNewPageSearch(), "Classic: the left search comes back")
    XCTAssertEqual(env.modals.modal, newPageBar())
    env.setMappingMode(.modern)
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(env.modals.modal)
    XCTAssertFalse(env.restoreEmbeddedNewPageSearch(), "Modern again: left again")
    // Asked for: ⌘L, then (left again) ⌘T, bring it back on the same page, where it comes back by itself again.
    env.run(.editActivePageLink, keyboardShortcut: true)
    XCTAssertEqual(env.modals.modal, newPageBar(), "⌘L: its search again")
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(env.modals.modal)
    context.clearLog()
    env.run(.newPage, keyboardShortcut: true)
    XCTAssertFalse(context.log.contains("newPage(side:false)"), "the same New Page")
    XCTAssertEqual(env.modals.modal, newPageBar(), "⌘T: its search again")
    env.modals.dismiss()
    XCTAssertTrue(env.restoreEmbeddedNewPageSearch(), "asked for again: it comes back by itself as before")
    // Not while a mini-window has the keyboard, which it would take; back in the browser window it does.
    env.modals.dismiss()
    context.miniWindowTabID = UUID()
    context.clearLog()
    XCTAssertFalse(env.restoreEmbeddedNewPageSearch(), "a mini-window has the keyboard")
    XCTAssertNil(env.modals.modal)
    XCTAssertFalse(context.log.contains("bringWindowForward"))
    context.miniWindowTabID = nil
    XCTAssertTrue(env.restoreEmbeddedNewPageSearch(), "back in the browser window")
  }

  /// "Allow multiple empty pages" on: ⌘T on a New Page opens another, its search ready, and Esc leaves the page there in
  /// both styles. Back on one left behind: Classic has the caret in its search again; Modern keeps Dew's single keys, so
  /// stepping through the list doesn't stop in a field.
  func testWithMultipleEmptyPagesOnNewPageOpensAnotherAndEscKeepsThem() {
    context.setBoolPreference(.multipleEmptyPages, true)
    for mode in [ShortcutMappingMode.classic, .modern] {
      env.setMappingMode(mode)
      let site = context.tabs.first { !$0.isFreshNewPage && !$0.isInSideView && $0.workspaceID == context.currentWorkspaceID }!.id
      context.primaryTabID = site
      context.clearLog()
      let first = openPageSearch().page
      let second = openPageSearch().page
      XCTAssertNotEqual(first, second, "\(mode): ⌘T on a New Page opens another")
      XCTAssertEqual(env.modals.modal, newPageBar(), "\(mode): on the new one's own search")

      env.modals.clickOut(keyboardShortcut: true)
      XCTAssertEqual(context.primaryTabID, second, "\(mode): Esc keeps the page")
      XCTAssertFalse(context.log.contains { $0.hasPrefix("closeTab(") }, "\(mode): and closes none")
      XCTAssertEqual(env.modals.modal, mode == .classic ? newPageBar() : nil, "\(mode): Modern leaves the field")

      context.primaryTabID = site
      env.dropEmbeddedNewPageSearchIfNotItsPages()
      XCTAssertNil(env.modals.modal)
      context.primaryTabID = first
      XCTAssertEqual(env.restoreEmbeddedNewPageSearch(), mode == .classic, "\(mode): stepping back onto one left behind")
      env.modals.dismiss()
      XCTAssertTrue(env.openEmbeddedNewPageSearch(inSide: false), "\(mode): a click on its field opens it")
      env.modals.dismiss()
    }
  }

  /// ⌘L on a New Page whose search never opened (one restored at launch, shown with its field at rest): its own search,
  /// the page's address field, in both styles, never a Lazy Search over the New Page. Another page's ⌘L keeps its bar.
  func testEditingANewPagesAddressOpensItsOwnSearch() throws {
    for mode in [ShortcutMappingMode.modern, .classic] {
      env.setMappingMode(mode)
      let page = try XCTUnwrap(context.createTab(url: BrowserTab.newPageURL, options: TabOpenOptions(switchToTab: true)))
      XCTAssertNil(env.modals.modal)
      env.run(.editActivePageLink, keyboardShortcut: true)
      XCTAssertEqual(env.modals.modal, newPageBar(), "\(mode): its own search")
      XCTAssertFalse(env.floatingLazySearchShown, "\(mode)")
      env.modals.dismiss()
      context.tabs.removeAll { $0.id == page }
    }
    let site = try XCTUnwrap(context.createTab(url: URL(string: "https://a.example")!, options: TabOpenOptions(switchToTab: true)))
    env.run(.editActivePageLink, keyboardShortcut: true)
    guard case .lazySearch(let request)? = env.modals.modal else { return XCTFail("its address bar") }
    XCTAssertEqual(request.tabID, site, "a page's ⌘L: its address in the bar, as before")
  }

  /// An incognito New Page has the New Page's own search, as any New Page (⇧W's, and ⌘T's in an incognito workspace),
  /// never the floating bar over it, and its model stays private (no history, suggestions or Ask Dew). A click around
  /// its field closes nothing in either style, as on an ordinary New Page: Classic keeps the caret, Modern leaves the
  /// field with what's typed (before, a click out of the floating bar discarded the page and closed a fresh ⇧W
  /// workspace). Esc gives the page up as on any New Page with somewhere to go back to: a fresh ⇧W workspace closes.
  func testAnIncognitoNewPageHasItsOwnSearch() {
    for mode in [ShortcutMappingMode.classic, .modern] {
      env.setMappingMode(mode)
      context.clearLog()
      env.run(.createPrivateWorkspace, keyboardShortcut: true)
      guard let page = context.primaryTabID, case .lazySearch(let request)? = env.modals.modal else {
        return XCTFail("\(mode): ⇧W opened no New Page with a bar")
      }
      XCTAssertEqual(context.currentWorkspace?.isPrivate, true)
      XCTAssertEqual(env.modals.modal, newPageBar(), "\(mode): ⇧W opens its New Page's own search")
      XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal))
      XCTAssertFalse(env.floatingLazySearchShown, "\(mode): no floating bar over it")
      let model = LazySearchModel(env: env, request: request)
      env.currentLazySearchModel = { model }
      XCTAssertTrue(model.isPrivate, "\(mode): still incognito")
      model.searchText = "wiki"
      XCTAssertTrue(model.frostsItsNewPage, "\(mode): typing reaches the page (the hat fades)")

      env.modals.clickOut(keyboardShortcut: false)
      XCTAssertEqual(env.modals.modal, newPageBar(), "\(mode): a click on the page closes nothing")
      if mode == .modern {
        XCTAssertTrue(env.leaveNewPagesOwnSearchOnClickOut())
        XCTAssertNil(env.modals.modal, "Modern: a click out leaves the field")
        XCTAssertEqual(model.searchText, "wiki", "Modern: what's typed stays")
        env.run(.lazySearch, keyboardShortcut: true)
        XCTAssertEqual(env.modals.modal, newPageBar(), "Modern: ⌘J brings it back, never a second bar")
      } else {
        XCTAssertFalse(env.leaveNewPagesOwnSearchOnClickOut(), "Classic: a click out keeps the caret in it")
        XCTAssertEqual(env.modals.modal, newPageBar())
      }
      XCTAssertEqual(context.primaryTabID, page, "\(mode): the New Page stays")
      XCTAssertFalse(context.log.contains("closeTab(\(page))"))
      XCTAssertFalse(context.log.contains("goToLastAccessedWorkspace"), "\(mode): the workspace stays")

      model.searchText = ""
      env.modals.clickOut(keyboardShortcut: true)
      XCTAssertNil(env.modals.modal)
      XCTAssertTrue(context.log.contains("closeTab(\(page))"), "\(mode): Esc gives the page up")
      XCTAssertTrue(context.log.contains("goToLastAccessedWorkspace"), "\(mode): and the fresh ⇧W workspace closes")
    }

    // ⌘T in an incognito workspace with a page open: its New Page's own search too.
    env.setMappingMode(.modern)
    _ = context.createPrivateWorkspace()
    _ = context.createTab(url: URL(string: "https://example.com")!, options: TabOpenOptions(inSide: false, createLast: true))
    env.run(.newPage, keyboardShortcut: true)
    XCTAssertTrue(context.primaryTabID.flatMap { context.tab($0) }?.isFreshNewPage == true)
    XCTAssertEqual(env.modals.modal, newPageBar(), "⌘T in incognito: its own search")
    XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal))
  }

  /// ⌘T on it: the caret goes back to the field with its text selected, and the page stays, empty or not (no toggle
  /// back to the page before: Esc is what gives it up).
  func testNewPageOnTheNewPagesOwnSearchKeepsThePage() {
    let (page, model) = openPageSearch()
    model.searchText = "git"
    env.run(.newPage, keyboardShortcut: true)
    XCTAssertEqual(model.fieldFocusRequests, 1, "the field takes the keyboard with its text selected")
    XCTAssertNotNil(env.modals.modal)
    XCTAssertFalse(context.log.contains("closeTab(\(page))"))
    model.searchText = ""
    context.clearLog()
    env.run(.newPage, keyboardShortcut: true)
    XCTAssertEqual(env.modals.modal, newPageBar(), "empty: the New Page's search stays")
    XCTAssertEqual(model.fieldFocusRequests, 2)
    XCTAssertEqual(model.alreadyHereRequests, 2, "each says you're already here")
    XCTAssertEqual(context.primaryTabID, page)
    XCTAssertFalse(context.log.contains("closeTab(\(page))"))
    XCTAssertFalse(context.log.contains("newPage(side:false)"), "nor is another made")
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(env.modals.modal)
    XCTAssertTrue(context.log.contains("closeTab(\(page))"), "Esc still gives it up")
  }

  /// Lazy Search's keys over a New Page, here one Work has other pages beside. Modern: they are its own search's, never a
  /// second bar (`toggleNewPagesOwnSearch`). The plain one's (Space and ⌘J, the command; ⌥⌘N in the window; the sidebar's
  /// search button): up, they leave it as Esc does, cleared, but the New Page stays; left, they bring it back. A mode's
  /// (⌘K, ⌘Y, ★, quick actions) and ⇧Space: up, they put the field in that mode or its ⇧ chip, and again leave; left,
  /// they bring it back in it. A click out leaves it, keeping what's typed and its mode. Another bar over it (Reword's)
  /// closes on Esc without giving the New Page up. Classic: they stay in the field (never a bar over it, never leaving
  /// it): a mode's key puts the field in its mode and again goes back to the plain search, ⇧'s turns its chip on and off,
  /// ⌘J goes back to the plain search, what's typed kept; a click out keeps the caret.
  func testLazySearchKeysOverANewPage() {
    env.setMappingMode(.modern)
    let (page, model) = openPageSearch()
    func stays(_ name: String) {
      XCTAssertEqual(context.primaryTabID, page, "\(name): the New Page stays")
      XCTAssertFalse(context.log.contains("closeTab(\(page))"), "\(name)")
    }
    // ⇧⌘K (Command line under "Always the website") with its ⇧ still down, the search up: Command line, not Side Page.
    func heldShiftCommandLine(_ style: String) {
      env.keyboard.currentModifiers = [.command]
      env.keyboard.currentModifiers = [.command, .shift]
      env.run(.lazySearchCommands, keyboardShortcut: true)
      XCTAssertEqual(model.filter, .command, "\(style) ⇧⌘K: Command line in the page's own search")
      XCTAssertFalse(model.openInSide, "\(style) ⇧⌘K: the ⇧ held from it isn't Side Page")
      env.keyboard.currentModifiers = []
    }
    let plain: [(String, () -> Void)] = [
      ("Space, ⌘J", { self.env.run(.lazySearch, keyboardShortcut: true) }),
      ("⌥⌘N in the window", { self.env.run(.searchFromAnyApp, keyboardShortcut: true) }),
      ("the search button", { self.env.toggleNewPagesOwnSearch() }),
    ]
    for (name, key) in plain {
      model.searchText = "hi"
      model.filter = .history
      key()
      XCTAssertNil(env.modals.modal, "\(name): leaves the page's own search, no bar")
      XCTAssertEqual(model.searchText, "", "\(name): cleared, as Esc does")
      XCTAssertNil(model.filter, "\(name)")
      stays(name)
      XCTAssertFalse(env.restoreEmbeddedNewPageSearch(), "\(name): left, it doesn't come back by itself")
      key()
      XCTAssertEqual(env.modals.modal, newPageBar(), "\(name): brings it back")
    }

    let modes: [(String, CommandID, LazySearchFilter)] = [
      ("⌘K", .lazySearchCommands, .command), ("⌘Y", .lazySearchHistory, .history),
      ("★", .searchShelves, .bookmarks(scopeID: nil, path: nil)), ("quick actions", .lazySearchNewDocs, .newDocs),
    ]
    for (name, id, filter) in modes {
      env.run(id, keyboardShortcut: true)
      XCTAssertEqual(env.modals.modal, newPageBar(), "\(name): no bar of its own")
      XCTAssertEqual(model.filter, filter, "\(name): its mode in the page's own search")
      env.run(id, keyboardShortcut: true)
      XCTAssertNil(env.modals.modal, "\(name) again: leaves")
      XCTAssertNil(model.filter, "\(name): cleared")
      stays(name)
      env.run(id, keyboardShortcut: true)
      XCTAssertEqual(env.modals.modal, newPageBar(), "\(name), left: brings it back")
      XCTAssertEqual(model.filter, filter, "\(name), left: in its mode")
    }
    heldShiftCommandLine("Modern")

    model.clearForLeaving()
    env.run(.lazySearchInSide, keyboardShortcut: true)
    XCTAssertEqual(env.modals.modal, newPageBar(), "⇧Space: no Side Page bar")
    XCTAssertEqual(model.lockedModifiers, .side, "⇧Space: its ⇧ chip, what's picked opens in a Side Page")
    env.run(.lazySearchInSide, keyboardShortcut: true)
    XCTAssertNil(env.modals.modal, "⇧Space again: leaves")
    XCTAssertEqual(model.lockedModifiers, [], "⇧Space: cleared")
    stays("⇧Space")
    env.run(.lazySearchInSide, keyboardShortcut: true)
    XCTAssertEqual(env.modals.modal, newPageBar(), "⇧Space, left: brings it back")
    XCTAssertEqual(model.lockedModifiers, .side, "⇧Space, left: with its ⇧ chip")
    model.clearForLeaving()

    // A click out (empty chrome, the New Page around its field): left as Esc leaves it, but what's typed and its mode
    // stay, and Lazy Search's keys bring them back.
    model.searchText = "hi"
    model.filter = .history
    XCTAssertTrue(env.leaveNewPagesOwnSearchOnClickOut())
    XCTAssertNil(env.modals.modal, "a click out leaves it")
    XCTAssertEqual(model.searchText, "hi", "what's typed stays")
    XCTAssertEqual(model.filter, .history, "its mode too")
    stays("a click out")
    XCTAssertFalse(env.restoreEmbeddedNewPageSearch(), "left: it doesn't come back by itself")
    XCTAssertFalse(env.leaveNewPagesOwnSearchOnClickOut(), "nothing up to leave")
    env.run(.lazySearch, keyboardShortcut: true)
    XCTAssertEqual(env.modals.modal, newPageBar(), "⌘J brings it back")
    XCTAssertEqual(model.searchText, "hi", "with what was typed")
    model.clearForLeaving()

    // A mini-window with the keys: its own bar, the browser window's New Page left alone.
    context.miniWindowTabID = context.tabs[0].id
    env.modals.dismiss()
    XCTAssertFalse(env.toggleNewPagesOwnSearch(.mode(.command)), "a mini-window's ⌘K: its bar")
    XCTAssertNil(env.modals.modal)
    context.miniWindowTabID = nil
    XCTAssertTrue(env.restoreEmbeddedNewPageSearch())

    env.modals.present(.lazySearch(LazySearchRequest(filter: .ai)))
    XCTAssertTrue(env.floatingLazySearchShown, "Reword's bar over the page's own search")
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(env.modals.modal)
    stays("Reword's bar closed")
    XCTAssertTrue(env.restoreEmbeddedNewPageSearch())
    XCTAssertEqual(env.modals.modal, newPageBar())
    // A key of Lazy Search's, or ⌘L, with another bar or dialog up over the New Page: its own search, never a bar over it.
    for (name, run, filter) in [("⌘K", { self.env.run(.lazySearchCommands, keyboardShortcut: true) }, LazySearchFilter?.some(.command)),
                                ("⌘L", { self.env.run(.editActivePageLink, keyboardShortcut: true) }, nil)] {
      for other in [Modal.lazySearch(LazySearchRequest(filter: .ai)), .archivedWorkspaces] {
        model.clearForLeaving()
        env.modals.present(other)
        run()
        XCTAssertEqual(env.modals.modal, newPageBar(), "\(name) over \(other.screenName): the page's own search")
        XCTAssertFalse(env.floatingLazySearchShown, "\(name) over \(other.screenName): no bar over the New Page")
        XCTAssertEqual(model.filter, filter, "\(name) over \(other.screenName)")
        stays("\(name) over \(other.screenName)")
      }
    }
    model.clearForLeaving()

    env.setMappingMode(.classic)
    XCTAssertFalse(env.leaveNewPagesOwnSearchOnClickOut(), "Classic: a click out keeps the caret in it")
    XCTAssertEqual(env.modals.modal, newPageBar())
    // Classic: the same keys stay in the field, never a bar over it and never leaving it. A mode's key puts the field in
    // its mode and again goes back to the plain search; ⇧'s turns its chip on and off; ⌘J goes back to the plain search
    // from either, what's typed kept, and on the plain search with the caret does nothing. The caret stays where it was.
    func classicStays(_ name: String) {
      XCTAssertEqual(env.modals.modal, newPageBar(), "Classic \(name): still the page's own search")
      XCTAssertFalse(env.floatingLazySearchShown, "Classic \(name): no bar over it")
      stays("Classic \(name)")
    }
    var carets = model.fieldCaretRequests
    func caret(_ name: String) {
      XCTAssertEqual(model.fieldCaretRequests, carets + 1, "Classic \(name): the caret back in the field, where it was")
      carets = model.fieldCaretRequests
    }
    let focusBefore = model.fieldFocusRequests
    model.searchText = "hi"
    env.run(.lazySearch, keyboardShortcut: true)
    classicStays("⌘J")
    caret("⌘J")
    XCTAssertEqual(model.searchText, "hi", "Classic ⌘J: what's typed stays")
    XCTAssertNil(model.filter)
    for (name, id, filter) in modes {
      env.run(id, keyboardShortcut: true)
      classicStays(name)
      caret(name)
      XCTAssertEqual(model.filter, filter, "Classic \(name): its mode in the field")
      env.run(id, keyboardShortcut: true)
      classicStays("\(name) again")
      caret("\(name) again")
      XCTAssertNil(model.filter, "Classic \(name) again: back to the plain search")
      env.run(id, keyboardShortcut: true)
      env.run(.lazySearch, keyboardShortcut: true)
      classicStays("\(name), then ⌘J")
      XCTAssertNil(model.filter, "Classic \(name), then ⌘J: back to the plain search")
      carets = model.fieldCaretRequests
    }
    heldShiftCommandLine("Classic")
    env.run(.lazySearch, keyboardShortcut: true)
    XCTAssertNil(model.filter, "Classic ⇧⌘K, then ⌘J: back to the plain search")
    carets = model.fieldCaretRequests
    env.run(.lazySearchInSide, keyboardShortcut: true)
    classicStays("⇧Space")
    caret("⇧Space")
    XCTAssertEqual(model.lockedModifiers, .side, "Classic ⇧Space: its ⇧ chip")
    env.run(.lazySearchInSide, keyboardShortcut: true)
    classicStays("⇧Space again")
    XCTAssertEqual(model.lockedModifiers, [], "Classic ⇧Space again: the chip off")
    env.run(.lazySearchInSide, keyboardShortcut: true)
    env.run(.lazySearch, keyboardShortcut: true)
    XCTAssertEqual(model.lockedModifiers, [], "Classic ⇧Space, then ⌘J: the chip off")
    XCTAssertEqual(model.fieldFocusRequests, focusBefore, "Classic: nothing selected")
    XCTAssertEqual(model.searchText, "", "a mode's key empties the field as it enters its mode")
    // Not up (a dialog over it just closed): the key brings it up, in its mode.
    env.modals.dismiss()
    env.run(.lazySearchHistory, keyboardShortcut: true)
    classicStays("⌘Y, not up")
    XCTAssertEqual(model.filter, .history, "Classic ⌘Y, not up: brought up in its mode")

    // Classic, the Side Page's New Page: its own search opened with ⇧ (Side Page) locked, so what's picked fills that
    // Side New Page. ⌘J, a mode's key there and back, and ⇧'s key keep it so; the pick goes to the Side Page, not Main.
    env.modals.dismiss()
    let mainPage = context.primaryTabID
    let (sidePage, sideModel) = openPageSearch(inSide: true)
    XCTAssertEqual(sideModel.lockedModifiers, .side, "Classic Side: opened as the Side Page's")
    sideModel.searchText = "https://side.example/"
    for (name, id) in [("⌘J", CommandID.lazySearch), ("⇧Space", .lazySearchInSide), ("⌘K", .lazySearchCommands),
                       ("⌘K again", .lazySearchCommands), ("⌘J", .lazySearch)] {
      env.run(id, keyboardShortcut: true)
      XCTAssertEqual(env.modals.modal, newPageBar(inSide: true), "Classic Side \(name): its own search")
      XCTAssertTrue(sideModel.lockedModifiers.contains(.side), "Classic Side \(name): still the Side Page's")
    }
    sideModel.searchText = "https://side.example/"
    context.clearLog()
    sideModel.choose(at: sideModel.highlightedIndex)
    XCTAssertTrue(context.log.contains { $0.hasPrefix("navigate(\(sidePage),") }, "Classic Side: the pick fills the Side New Page: \(context.log)")
    XCTAssertFalse(context.log.contains { entry in mainPage.map { entry.hasPrefix("navigate(\($0),") } ?? false }, "never Main's page")
    // Modern leaving it (Esc's clearing) keeps it the Side Page's for when it comes back.
    sideModel.clearForLeaving()
    XCTAssertEqual(sideModel.lockedModifiers, .side, "Modern's clearing: still the Side Page's")
  }

  /// The typing frost follows what's in the New Page's own field, not its focus: off while empty, on from the
  /// first key or a mode chip with no text, off once cleared; a bar over a typed page leaves it on (no flicker as Space's
  /// bar opens and closes over it). The field's focus and the window's state aren't inputs to it (the E2E captures check
  /// the field letting go while typed); today's bar never frosts.
  func testTheNewPagesOwnSearchFrostsItsPageWhileSomethingIsTyped() {
    let (page, model) = openPageSearch()
    XCTAssertFalse(model.frostsItsNewPage, "focused and empty: the picture clear")
    model.searchText = "g"
    XCTAssertTrue(model.frostsItsNewPage, "a key: frosted")
    model.searchText = ""
    XCTAssertFalse(model.frostsItsNewPage, "cleared: clear again")
    model.filter = .history
    XCTAssertTrue(model.frostsItsNewPage, "a mode chip with no text: frosted")
    model.filter = nil
    XCTAssertFalse(model.frostsItsNewPage)
    model.searchText = "github"
    env.modals.present(.lazySearch(LazySearchRequest(filter: .ai)))
    XCTAssertTrue(env.floatingLazySearchShown)
    XCTAssertTrue(model.frostsItsNewPage, "another bar over the typed page: still frosted")
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertTrue(model.frostsItsNewPage, "that bar closed: still frosted")
    XCTAssertNotNil(context.tab(page), "a bar over the New Page closing leaves it, with its own search")
    // A bar over the window: never a page frost.
    let floating = LazySearchModel(env: env, request: LazySearchRequest())
    floating.searchText = "github"
    XCTAssertFalse(floating.frostsItsNewPage)
  }

  /// A finish that leaves the New Page shown (an on-Mac answer copied) closes this search; the page's search starts again
  /// as a usable empty field. One that leaves the page (it navigated) brings nothing back.
  func testAFinishThatLeavesTheNewPageStartsItsSearchAgain() {
    let (page, model) = openPageSearch()
    model.searchText = "12*7"
    XCTAssertTrue(model.copyAnswerAboveBar())
    XCTAssertNil(env.modals.modal)
    XCTAssertTrue(env.restoreEmbeddedNewPageSearch(), "still the fresh New Page")
    XCTAssertEqual(env.modals.modal, newPageBar())
    env.modals.dismiss()
    context.navigate(tabID: page, to: URL(string: "https://github.com")!)
    XCTAssertFalse(env.restoreEmbeddedNewPageSearch(), "a page that navigated isn't a New Page any more")
  }

  /// Only the focused pane's New Page gets its search back, and its Esc gives up only that pane's page.
  func testTheNewPagesOwnSearchFollowsItsPane() {
    env.run(.newPage, keyboardShortcut: true)
    let main = context.primaryTabID!
    env.modals.dismiss()
    context.tabs.append(TabSummary(workspaceID: context.currentWorkspaceID, title: "Docs", url: URL(string: "https://docs.dev"),
                                   isInSideView: true))
    env.run(.newPageInSide, keyboardShortcut: true)
    let side = context.secondaryTabID!
    XCTAssertEqual(env.modals.modal, newPageBar(inSide: true), "New Side Page: Side's own")
    env.modals.dismiss()
    context.focusedArea = .secondary
    XCTAssertTrue(env.restoreEmbeddedNewPageSearch())
    XCTAssertEqual(env.modals.modal, newPageBar(inSide: true), "Side's own")
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertTrue(context.log.contains("closeTab(\(side))"))
    XCTAssertFalse(context.log.contains("closeTab(\(main))"), "the main New Page and its search stay")
  }

  /// The New Page's own search is its page's: once the page leaves its pane (a sidebar click, a navigation in place, the
  /// page closed, the split screen closed) the search goes with it, nothing stays up hidden, and ⌘T opens a New Page with
  /// its own search again.
  func testTheNewPagesOwnSearchGoesWithItsPage() {
    let other = context.tabs[0].id
    // A sidebar click: another page in the pane; the New Page isn't discarded by it.
    var (page, model) = openPageSearch()
    model.searchText = "git"
    context.primaryTabID = other
    XCTAssertFalse(env.isEmbeddedNewPageSearch(env.modals.modal), "not its page's any more")
    XCTAssertFalse(env.floatingLazySearchShown, "nor a bar over the page")
    env.run(.newPage, keyboardShortcut: true)
    XCTAssertEqual(context.primaryTabID, page, "⌘T: the New Page again")
    XCTAssertEqual(env.modals.modal, newPageBar(), "with its own search")
    XCTAssertFalse(context.log.contains("closeTab(\(page))"))
    // A navigation in place.
    env.modals.dismiss()
    (page, model) = openPageSearch()
    context.navigate(tabID: page, to: URL(string: "https://github.com/new")!)
    context.clearLog()
    env.run(.newPage, keyboardShortcut: true)
    XCTAssertTrue(context.log.contains("newPage(side:false)"), "a new New Page")
    XCTAssertNotEqual(context.primaryTabID, page)
    XCTAssertEqual(env.modals.modal, newPageBar())
    // The page closed (⌘W from its field, a CLI close).
    page = context.primaryTabID!
    context.closeTab(page, source: .app, stackUndo: false, userInitiated: true, canUndo: false)
    context.clearLog()
    env.run(.newPage, keyboardShortcut: true)
    XCTAssertTrue(context.log.contains("newPage(side:false)"))
    XCTAssertEqual(env.modals.modal, newPageBar())
    // Space over the other page: its floating bar, not the old search toggled away.
    context.primaryTabID = other
    env.run(.lazySearch, keyboardShortcut: true)
    XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest()))
    // The split screen closed (or another side view in its place): the Side New Page's search goes, and doesn't come back
    // on the hidden page; the page itself isn't discarded.
    env.modals.dismiss()
    let (side, sideModel) = openPageSearch(inSide: true)
    sideModel.searchText = "doc"
    context.sidePageShown = false
    XCTAssertFalse(env.isEmbeddedNewPageSearch(env.modals.modal), "the Side Page isn't shown")
    XCTAssertTrue(env.dropEmbeddedNewPageSearchIfNotItsPages(), "its search goes")
    XCTAssertNil(env.modals.modal, "nothing stays up hidden")
    context.focusedArea = .secondary
    XCTAssertFalse(env.restoreEmbeddedNewPageSearch(), "nor comes back on the hidden page")
    XCTAssertFalse(context.log.contains("closeTab(\(side))"))
    context.sidePageShown = true
    XCTAssertTrue(env.restoreEmbeddedNewPageSearch(), "the split open again: back")
    XCTAssertEqual(env.modals.modal, newPageBar(inSide: true))
    // New Side Page with the split closed: that Side New Page comes back into view (the split opens on it) with its own
    // search, not a floating bar over main.
    env.modals.dismiss()
    context.sidePageShown = false
    context.clearLog()
    env.run(.newPageInSide, keyboardShortcut: true)
    XCTAssertTrue(context.log.contains("goToTab(\(side))"), "the split opens on it")
    XCTAssertFalse(context.log.contains("newPage(side:true)"))
    XCTAssertEqual(env.modals.modal, newPageBar(inSide: true))
  }

  /// ⌘T on the New Page's own search with only a mode's or a site's chip in its field keeps the page and its chip.
  func testNewPageOnTheNewPagesOwnSearchKeepsAChip() {
    let (page, model) = openPageSearch()
    model.filter = .history
    env.run(.newPage, keyboardShortcut: true)
    XCTAssertEqual(model.fieldFocusRequests, 1)
    XCTAssertEqual(model.filter, .history)
    XCTAssertNotNil(env.modals.modal)
    XCTAssertFalse(context.log.contains("closeTab(\(page))"))
  }

  /// Esc on the first empty Side New Page beside a loaded main page gives it up (the split closes, the keyboard back to
  /// main), as on the floating bar.
  func testEscOnASideNewPageBesideALoadedPageGivesItUp() {
    let main = context.primaryTabID!
    let (side, _) = openPageSearch(inSide: true)
    XCTAssertEqual(env.modals.modal, newPageBar(inSide: true))
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(env.modals.modal)
    XCTAssertTrue(context.log.contains("closeTab(\(side))"))
    XCTAssertFalse(context.log.contains("closeTab(\(main))"))
  }

  /// The New Page's own search comes back only where it was: on a New Page that showed it (never one a floating bar
  /// left), in the pane it was in when the keyboard is in neither (a bar over a Side New Page closed; each
  /// window its own), and not under the tour's card (`newPageSearchComesBackByItself`).
  func testTheNewPagesOwnSearchComesBackOnlyWhereItWas() {
    // A New Page whose floating bar closed: no search of its own comes on it.
    context.newPage(inSide: false)
    XCTAssertFalse(env.restoreEmbeddedNewPageSearch(), "a New Page no own search showed on")
    XCTAssertNil(env.modals.modal)
    // A Side New Page's search under Reword's bar, which closes with the keyboard in neither pane: back in Side.
    context.tabs.append(TabSummary(workspaceID: context.currentWorkspaceID, title: "Docs", url: URL(string: "https://docs.dev"),
                                   isInSideView: true))
    _ = openPageSearch()
    env.modals.dismiss()
    let (side, _) = openPageSearch(inSide: true)
    env.modals.present(.lazySearch(LazySearchRequest(filter: .ai)))
    XCTAssertTrue(env.floatingLazySearchShown)
    env.modals.dismiss()
    context.focusedArea = .app
    XCTAssertTrue(env.restoreEmbeddedNewPageSearch())
    XCTAssertEqual(env.modals.modal, newPageBar(inSide: true), "the Side Page's, where it was")
    XCTAssertEqual(context.secondaryTabID, side)
    // Another window's own search, in its main pane, meanwhile: this window's still comes back in its Side Page.
    env.modals.dismiss()
    let other = PreviewCommandContext.sample()
    env.retarget(to: other)
    env.run(.newPage, keyboardShortcut: true)
    XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal), "the other window's own search")
    env.modals.dismiss()
    env.retarget(to: context)
    XCTAssertTrue(env.restoreEmbeddedNewPageSearch())
    XCTAssertEqual(env.modals.modal, newPageBar(inSide: true), "this window's: still the Side Page's")
    // During the tour: nothing comes back by itself (its card would step aside for it).
    env.modals.dismiss()
    env.newPageSearchComesBackByItself = { false }
    XCTAssertFalse(env.restoreEmbeddedNewPageSearch())
    XCTAssertNil(env.modals.modal, "no New Page search by itself")
  }

  func testEditTabURLDecodesSearchTermsAndLocksReplace() {
    context.tabs[0].url = URL(string: "https://www.google.com/search?q=swift+concurrency%3F")
    env.run(.editMainPageLink)
    // Naming the page and its workspace: what's entered goes there, wherever the main window is.
    XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest(text: "swift concurrency?", modifiers: .here, tabID: context.tabs[0].id,
                                                                   workspaceID: context.tabs[0].workspaceID)))
    env.run(.editMainPageLink)
    XCTAssertNil(env.modals.modal, "toggles when identical")
  }

  func testFocusModeTogglesPanelsAndToasts() {
    context.chrome.leftPanelShowing = true
    let before = context.toasts.count
    env.run(.focusMode, keyboardShortcut: true)
    XCTAssertTrue(context.chrome.focusMode)
    XCTAssertFalse(context.chrome.leftPanelShowing)
    XCTAssertTrue(context.chrome.leftPanelFloating)
    XCTAssertEqual(context.toasts.count, before + 1, "a toast says so")
    let on = context.toasts.last?.title
    env.run(.focusMode, keyboardShortcut: true)
    XCTAssertFalse(context.chrome.focusMode)
    XCTAssertTrue(context.chrome.leftPanelShowing, "restores the cached panel state")
    XCTAssertEqual(context.toasts.count, before + 2, "and another as it ends")
    XCTAssertNotEqual(context.toasts.last?.title, on)
  }

  /// The toast says which side is now preferred only when Focus mode changes it ("Dew (not in Focus)").
  func testFocusModeToastNamesThePreferredSideOnlyWhenItChanges() {
    env.run(.focusMode, keyboardShortcut: true)
    let on = context.toasts.last?.title
    XCTAssertEqual(context.toasts.last?.subtitle?.contains("Website"), true, "the website's shortcuts are preferred now")
    env.run(.focusMode, keyboardShortcut: true)
    let off = context.toasts.last?.title
    XCTAssertEqual(context.toasts.last?.subtitle?.contains("Dew"), true, "Dew's again")
    for preference in [ShortcutModePreference.preferWebsite, .preferDew] {
      env.settings.settings.shortcutPreference = preference
      env.run(.focusMode, keyboardShortcut: true)
      XCTAssertEqual(context.toasts.last?.title, on)
      XCTAssertNil(context.toasts.last?.subtitle, "\(preference)")
      env.run(.focusMode, keyboardShortcut: true)
      XCTAssertEqual(context.toasts.last?.title, off)
      XCTAssertNil(context.toasts.last?.subtitle, "\(preference)")
    }
  }

  func testFocusModeGlobalFlag() {
    XCTAssertTrue(env.isGlobal(.focusMode))
    env.settings.settings.shortcutPreference = .preferWebsite
    XCTAssertFalse(env.isGlobal(.focusMode))
    env.settings.settings.shortcutPreference = .preferDew
    XCTAssertTrue(env.isGlobal(.focusMode))
    env.settings.settings.mergeEnterAndExitFocusMode = false
    XCTAssertFalse(env.isGlobal(.focusMode))
    XCTAssertTrue(env.isGlobal(.toggleLeftPanel))
    XCTAssertFalse(env.isGlobal(.doneMainPage))
    XCTAssertTrue(env.isLayerBehind(.reloadPage))
  }

  func testToggleLeftPanelRules() {
    context.chrome.leftPanelShowing = false
    context.chrome.leftPanelFloating = true
    env.run(.toggleLeftPanel)
    XCTAssertTrue(context.chrome.leftPanelShowing)
    XCTAssertFalse(context.chrome.leftPanelFloating, "floating sidebar gets pinned")
    env.run(.toggleLeftPanel)
    XCTAssertFalse(context.chrome.leftPanelShowing)
  }

  func testClearWorkspaceAsksNamingTheCountAndTheWorkspace() {
    env.run(.clearWorkspace)
    guard case .sensitiveOperation(let op) = env.modals.modal else { return XCTFail() }
    XCTAssertTrue(op.message.contains("3") && op.message.contains("Work 💼"), op.message)
    XCTAssertEqual(op.buttons.count, 2, "clean up, or cancel")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("clearWorkspace") }, "nothing done before the answer")
    op.buttons[0].action()
    XCTAssertTrue(context.log.contains("clearWorkspace(\(context.currentWorkspaceID!))"))
  }

  func testGoToWorkspaceNumberUsesVisibleWorkspaces() {
    env.run(.goToWorkspace(1))
    XCTAssertEqual(context.currentWorkspaceID, context.workspaces[1].id)
    env.run(.goToWorkspace(8))
    XCTAssertEqual(context.currentWorkspaceID, context.workspaces[1].id, "out of range is a no-op")
  }

  func testGoToFavoriteNumberUsesTheCurrentWorkspacesFavorites() {
    let favorites = [UUID(), UUID()]
    context.favoriteIDs = favorites
    env.run(.goToFavorite(1))
    XCTAssertEqual(context.activeFavoriteID, favorites[1])
    env.run(.goToFavorite(0))
    XCTAssertEqual(context.activeFavoriteID, favorites[0])
    env.run(.goToFavorite(5))
    XCTAssertEqual(context.activeFavoriteID, favorites[0], "out of range is a no-op")
    XCTAssertNil(CommandRegistry.standard[.goToFavorite(BrowserLibrary.favoriteCeiling)], "one per place a set keeps")
  }

  func testMuteAllPagesPlayingAudio() {
    env.run(.mutePages)
    XCTAssertTrue(context.tabs.first { $0.isPlayingAudio }!.isAudioMuted)
  }

  func testQuickActionsRows() {
    let rows = env.paletteCommands().filter { $0.row.category == .webAppActions }
    XCTAssertEqual(rows.first?.id, .newDocsCreateWorkspace)
    XCTAssertEqual(rows.first?.shortcutStrings, ["w"], "New Workspace's own key")
    XCTAssertTrue(rows.contains { $0.id == .quickCreate(.googleDoc, inSide: false) && !$0.row.shiftOption })
    XCTAssertTrue(rows.contains { $0.id == .quickCreate(.googleDoc, inSide: true) && $0.row.shiftOption && $0.row.subtitle != nil },
                  "its side-page twin, with ⇧ and a subtitle saying so")
  }

  /// The quick search over the page you're on (not a trap, not a New Page), the floating bar: ⌘J in both styles.
  /// Classic's ⇧⌘T reopens a closed page as Chrome's does.
  func testTheQuickSearchIsCommandJInBothStyles() {
    for (mode, shortcut) in [(ShortcutMappingMode.modern, Shortcut("j", .command)), (.classic, Shortcut("j", .command))] {
      env.setMappingMode(mode)
      context.focusedArea = .app
      let id = env.shortcuts.appMapping.pairs.first { $0.shortcut == shortcut }?.id
      XCTAssertEqual(id, .lazySearch, "\(mode)")
      env.run(.lazySearch, keyboardShortcut: true)
      XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest()), "\(mode): the floating bar over the page")
      XCTAssertTrue(env.floatingLazySearchShown, "\(mode)")
      env.modals.dismiss()
    }
    XCTAssertEqual(env.shortcuts.appMapping.pairs.first { $0.shortcut == Shortcut("t", [.command, .shift]) }?.id, .reopenClosedPage, "Classic")
  }

  /// Lazy Search's own ⌘ keys over an open bar (`toggleQuickSearch`): the plain one closes; any other (history,
  /// commands, the Side Page's, a page's address) becomes the plain one.
  func testTheQuickSearchsKeysCloseThePlainBarAndSwitchAnyOther() {
    env.toggleQuickSearch()
    XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest()), "nothing open: the plain bar")
    env.toggleQuickSearch()
    XCTAssertNil(env.modals.modal, "the plain bar closes")
    for other in [LazySearchRequest(filter: .history), LazySearchRequest(filter: .command), LazySearchRequest(modifiers: .side),
                  LazySearchRequest(text: "example.com", tabID: UUID())] {
      env.modals.present(.lazySearch(other))
      env.toggleQuickSearch()
      XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest()), "\(other): becomes the plain bar")
      // The command does the same as its key from the field.
      env.modals.present(.lazySearch(other))
      env.run(.lazySearch, keyboardShortcut: true)
      XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest()), "\(other): the command opens the plain bar too")
      env.run(.lazySearch, keyboardShortcut: true)
      XCTAssertNil(env.modals.modal, "\(other): and closes it")
    }
  }

  /// More windows on one session: ⌘N / ⇧⌘W, rows in the command bar.
  func testNewAndCloseWindowRunOnTheContext() {
    env.run(.newWindow, keyboardShortcut: true)
    env.run(.closeWindow)
    XCTAssertEqual(context.log.suffix(2), ["openNewWindow", "closeWindow"])
    let rows = env.paletteCommands()
    XCTAssertEqual(rows.first { $0.id == .newWindow }?.shortcutStrings, ["command", "n"])
    XCTAssertTrue(rows.contains { $0.id == .closeWindow }, "a row in the command bar")
    XCTAssertEqual(env.shortcuts.shortcuts(for: .newWindow), [Shortcut("n", .command)])
    XCTAssertEqual(env.shortcuts.shortcuts(for: .closeWindow), [Shortcut("w", [.command, .shift])])
    XCTAssertEqual(env.shortcuts.shortcuts(for: .createWorkspace).first, Shortcut("w"))
  }

  // MARK: Menus

  func testMenuBarReflectsRemaps() {
    let commandsMenu = { self.env.menuBarModel().menus.first { $0.title == "Commands" }!.items.first! }
    XCTAssertEqual(commandsMenu().shortcut, Shortcut("k", .command))
    // "Always the website": the menu's key moves with Command line, so its key equivalent leaves ⌘K to the page.
    env.setShortcutPreference(.preferWebsite)
    XCTAssertEqual(commandsMenu().shortcut, Shortcut("k", [.command, .shift]))
    env.setShortcutPreference(.preferWebsiteInFocusMode)
    XCTAssertEqual(commandsMenu().shortcut, Shortcut("k", .command))
    env.shortcuts.setShortcuts([Shortcut("j", .command)], for: .lazySearchCommands)
    XCTAssertEqual(commandsMenu().shortcut, Shortcut("j", .command))
    let file = env.menuBarModel().menus.first { $0.title == "File" }!
    XCTAssertEqual(file.items.map(\.title), ["New Window", "New Private Window", "Close Window", "", "Print"], "no Save/Close on ⌘S / ⌘W")
    XCTAssertEqual(file.items.first?.shortcut, Shortcut("n", .command))
    XCTAssertNil(file.items[1].shortcut, "Modern keeps ⇧⌘N for New Private Workspace")
    XCTAssertEqual(file.items[2].shortcut, Shortcut("w", [.command, .shift]))
    env.setMappingMode(.classic)
    let classicFile = env.menuBarModel().menus.first { $0.title == "File" }!
    XCTAssertEqual(classicFile.items[0].shortcut, Shortcut("n", .command))
    XCTAssertEqual(classicFile.items[1].shortcut, Shortcut("n", [.command, .shift]))
    XCTAssertEqual(classicFile.items[2].shortcut, Shortcut("w", [.command, .shift]))
  }

  /// Developer mode's menu and command-bar section come only with it on: off, neither shows and its commands do
  /// nothing; on, the Developer menu (before Window) and the section run the actions, Run this page without Dew's row
  /// saying what it does now (the menu doesn't change with the page in front: its item's title is read as it opens), and
  /// the page tools wait for a Chromium page. Its speeds are a submenu each and rows in the section. Replay intro is
  /// the menu's alone: no row in the section, nor for scripts and Dew Agent, which list the section's rows.
  func testDeveloperMenuAndSectionOnlyWithDeveloperMode() {
    let ids = DeveloperAction.allCases.map(\.commandID)
    XCTAssertNil(env.menuBarModel().menus.first { $0.title == "Developer" })
    XCTAssertTrue(env.paletteCommands().allSatisfy { $0.row.category != .developer })
    env.run(.developerCopyPageReport)
    env.run(.developerReplayIntro)
    XCTAssertEqual(context.developerActions, [], "off: nothing runs")

    context.developerMode = true
    let menus = env.menuBarModel().menus.map(\.title)
    XCTAssertEqual(menus.firstIndex(of: "Developer").map { $0 + 1 }, menus.firstIndex(of: "Window"))
    let menu = env.menuBarModel().menus.first { $0.title == "Developer" }!
    XCTAssertEqual(menu.items.compactMap { if case .command(let id) = $0.kind { id } else { nil } }.filter(ids.contains), ids)
    XCTAssertEqual(menu.items.first?.title, "Run this page without Dew")
    XCTAssertEqual(Set(env.paletteCommands().filter { $0.row.category == .developer }.map(\.id)),
                   Set(ids.filter { $0 != .developerReplayIntro } + DeveloperSpeed.commandIDs))
    XCTAssertFalse(env.paletteCommands().contains { $0.id == .developerReplayIntro }, "Replay intro: no command-bar row")
    XCTAssertEqual(menu.items.first { $0.kind == .command(.developerReplayIntro) }?.title, "Replay intro")
    XCTAssertTrue(env.isMenuCommandEnabled(.developerReplayIntro), "needs no page in front")
    XCTAssertEqual(menu.items.compactMap { if case .command(let id) = $0.kind { id } else { nil } }.filter { !ids.contains($0) },
                   [DeveloperSpeed.wholeClockCommandID], "the checkbox: the only other command in the menu")
    let before = env.menuBarModel()
    context.activePageRunsWithoutDew = true
    XCTAssertEqual(env.paletteCommands().first { $0.id == .developerRunWithoutDew }?.row.title, "Run this page with Dew again")
    XCTAssertEqual(env.menuBarModel(), before, "the menu bar isn't built again for the page in front")
    context.activePageIsChromium = false
    XCTAssertFalse(env.isMenuCommandEnabled(.developerCopyPageReport), "a WebKit page or none: the page report waits")
    XCTAssertTrue(env.isMenuCommandEnabled(.developerRunWithoutDew), "a WebKit page runs without Dew too")
    XCTAssertTrue(env.isMenuCommandEnabled(.developerExtensions), "the extension report is the engine's")
    context.activePageHasPage = false
    XCTAssertFalse(env.isMenuCommandEnabled(.developerRunWithoutDew), "no page: nothing to run without Dew")
    context.activePageHasPage = true
    context.activePageIsChromium = true
    for id in ids { env.run(id) }
    XCTAssertEqual(context.developerActions, DeveloperAction.allCases)

    // Speed: its slider and "Slow the whole clock" (checked while on) at the end, no submenus and no note, so the menu
    // bar's model doesn't change with the speed (the slider shows it, and isn't built again as it's dragged); the
    // command bar marks the current choice and the checkbox's state.
    func developerMenu() -> MenuBarModel.Menu { env.menuBarModel().menus.first { $0.title == "Developer" }! }
    func wholeClock() -> MenuBarModel.Item? { developerMenu().items.first { $0.kind == .command(DeveloperSpeed.wholeClockCommandID) } }
    func row(_ id: CommandID) -> CommandRow? { env.paletteCommands().first { $0.id == id }?.row }
    XCTAssertEqual(developerMenu().items.suffix(2).map(\.title), ["Speed", "Slow the whole clock"])
    XCTAssertEqual(developerMenu().items.suffix(2).first?.kind, .control(MenuBarModel.speedSlider))
    XCTAssertFalse(developerMenu().items.contains { if case .submenu = $0.kind { true } else { false } }, "no speed submenus")
    XCTAssertEqual(wholeClock()?.isChecked, true, "the whole clock by default")
    XCTAssertEqual(row(DeveloperSpeed.normal.commandID)?.rightText, "Current")
    let atNormal = env.menuBarModel()
    env.run(DeveloperSpeed.fourTimesSlower.commandID)
    XCTAssertEqual(context.developerSpeed, .fourTimesSlower)
    XCTAssertEqual(env.menuBarModel(), atNormal, "the menu bar the same at any speed")
    XCTAssertEqual(row(DeveloperSpeed.fourTimesSlower.commandID)?.rightText, "Current")
    env.run(DeveloperSpeed.wholeClockCommandID)
    XCTAssertFalse(context.developerSlowsWholeClock, "its command flips the checkbox")
    XCTAssertEqual(wholeClock()?.isChecked, false)
    XCTAssertEqual(row(DeveloperSpeed.wholeClockCommandID)?.rightText, "Off")
    XCTAssertEqual(context.developerSpeed, .fourTimesSlower, "the factor stays")
    // The slider between two choices: no choice current; 2× faster at its left end.
    context.setDeveloperSpeedFactor(37)
    XCTAssertNil(env.paletteCommands().first { $0.row.category == .developer && $0.row.rightText == "Current" })
    env.run(DeveloperSpeed.twiceFaster.commandID)
    env.run(DeveloperSpeed.wholeClockCommandID)
    XCTAssertEqual(env.menuBarModel(), atNormal, "back to the whole clock: the menu bar as it was")
    env.run(DeveloperSpeed.fourTimesSlower.commandID)
    context.developerMode = false
    env.run(DeveloperSpeed.normal.commandID)
    env.run(DeveloperSpeed.wholeClockCommandID)
    XCTAssertEqual(context.developerSpeed, .fourTimesSlower, "off: the commands do nothing")
    XCTAssertTrue(context.developerSlowsWholeClock, "off: the checkbox's command does nothing")
  }

  /// The standard items' keys follow remaps too: Edit › Find takes Find in page's keys, and Find Next / Previous, Hide
  /// Dew / Hide Others, Undo and the paste items give way to a key the person gave a command. Otherwise ⌘F / ⌘G / ⌘H
  /// would win over the person's command while a page's field is typed in (the menu is asked first there).
  func testStandardMenuKeysFollowRemaps() {
    func item(_ id: String) -> MenuBarModel.Item? { env.menuBarModel().menus.flatMap(\.items).first { $0.id == id } }
    XCTAssertEqual(item("find")?.shortcut, Shortcut("f", .command))
    XCTAssertEqual(item("hide")?.shortcut, Shortcut("h", .command))
    XCTAssertEqual(item("hideOthers")?.shortcut, Shortcut("h", [.command, .option]))
    XCTAssertEqual(item("pasteWithoutFormatting")?.shortcut, Shortcut("v", [.command, .shift]))
    XCTAssertEqual(item("pasteAndMatchStyle")?.shortcut, Shortcut("v", [.command, .option, .shift]))
    XCTAssertEqual(env.menuBarModel().systemKeys, ["undo": Shortcut("z", .command), "findNext": Shortcut("g", .command),
                                                   "findPrevious": Shortcut("g", [.command, .shift])], "Undo's ⌘Z is Dew's undo's too")
    let before = env.menuBarModel()

    env.shortcuts.setShortcuts([Shortcut("f", [.command, .shift])], for: .findText)
    env.shortcuts.setShortcuts([Shortcut("g", .command), Shortcut("h", .command), Shortcut("z", .command),
                                Shortcut("v", [.command, .shift])], for: .printPage)
    XCTAssertEqual(item("find")?.shortcut, Shortcut("f", [.command, .shift]), "Find on Find in page's own keys")
    XCTAssertNil(item("hide")?.shortcut, "⌘H is Print's now")
    XCTAssertNil(item("pasteWithoutFormatting")?.shortcut, "⇧⌘V is Print's now")
    XCTAssertEqual(item("hideOthers")?.shortcut, Shortcut("h", [.command, .option]))
    XCTAssertEqual(env.menuBarModel().systemKeys, ["findPrevious": Shortcut("g", [.command, .shift])], "⌘G and ⌘Z are Print's now")
    XCTAssertFalse(before.canPatch(to: env.menuBarModel()), "the menu is built again with the new keys")

    env.shortcuts.resetAll()
    XCTAssertEqual(item("find")?.shortcut, Shortcut("f", .command))
    XCTAssertEqual(item("hide")?.shortcut, Shortcut("h", .command))
    XCTAssertTrue(before.canPatch(to: env.menuBarModel()))
  }

  /// The command bar opened over a Peek (the popup's own commands stand down: no `popupModalTabID`): Copy page link names
  /// the Peek's page and copies its link, not the page under it.
  func testCopyPageLinkOverAPeekCopiesThePeeksLink() {
    func row() -> CommandRow? { env.paletteCommands().first { $0.id == .copyLinkMainPage }?.row }
    let link = "https://example.com/peeked"
    context.peekInFront = (URL(string: link), "Peeked page")
    XCTAssertEqual(row()?.subtitle, "Peeked page")
    XCTAssertEqual(row()?.disabled, false)
    env.run(.copyLinkMainPage)
    XCTAssertEqual(context.pasteboard, link)
    XCTAssertEqual(context.toasts.last?.subtitle, link)
    context.peekInFront = nil
    env.run(.copyLinkMainPage)
    XCTAssertEqual(context.pasteboard, context.tabs[0].url?.absoluteString, "no Peek: the page")
  }

  /// View ▸ Actual Size / Zoom In / Zoom Out: the zoom commands, with the active set's shortcuts and rebinds, grayed
  /// out with no page; command-bar rows for the same three.
  func testViewMenuZoomItemsRunTheZoomCommands() {
    let view = { self.env.menuBarModel().menus.first { $0.title == "View" }! }
    XCTAssertEqual(view().items.map(\.title), ["Actual Size", "Zoom In", "Zoom Out", "Fit Page Width", "", "Enter Full Screen"])
    XCTAssertFalse(env.isMenuCommandEnabled(.fitPageWidth))
    context.pageWidthFitAvailable = true
    XCTAssertTrue(env.isMenuCommandEnabled(.fitPageWidth))
    env.performMenuCommand(.fitPageWidth, keyEvent: nil)
    XCTAssertEqual(context.log.last, "fitPageWidth(\(context.activeTabID!))")
    let ids: [CommandID] = [.zoomReset, .zoomIn, .zoomOut]
    XCTAssertEqual(view().items.prefix(3).map(\.kind), ids.map { .command($0) })
    XCTAssertEqual(view().items.prefix(3).map(\.shortcut), [Shortcut("0", .command), Shortcut("=", .command), Shortcut("-", .command)])
    for (id, entry) in zip(ids, ["zoom(reset)", "zoom(zoomIn)", "zoom(zoomOut)"]) {
      env.performMenuCommand(id, keyEvent: nil)
      XCTAssertEqual(context.log.last, entry)
      XCTAssertTrue(env.isMenuCommandEnabled(id))
    }
    env.shortcuts.setShortcuts([Shortcut("m", [.command, .option])], for: .zoomOut)
    XCTAssertEqual(view().items[2].shortcut, Shortcut("m", [.command, .option]), "a rebind shows in the menu")

    let rows = env.commandBarCommands()
    XCTAssertEqual(rows.first { $0.id == .fitPageWidth }?.row.disabled, false)
    XCTAssertEqual(ids.map { id in rows.first { $0.id == id }?.row.title }, ["Actual size", "Zoom in", "Zoom out"])
    XCTAssertEqual(rows.first { $0.id == .zoomOut }?.shortcutStrings, ["command", "option", "m"])

    context.popupModalTabID = context.tabs[1].id
    for id in ids { XCTAssertFalse(env.isMenuCommandEnabled(id), "a popup's mapping has no zoom: not the page under it") }
    XCTAssertTrue(env.isMenuCommandEnabled(.printPage))
    XCTAssertFalse(env.isMenuCommandEnabled(.fitPageWidth))
    context.popupModalIsPeek = true
    XCTAssertTrue(env.isMenuCommandEnabled(.fitPageWidth))
    env.performMenuCommand(.fitPageWidth, keyEvent: nil)
    XCTAssertEqual(context.log.last, "fitPageWidth(\(context.tabs[1].id))", "the Peek's page")
    context.popupModalIsPeek = false
    context.popupModalTabID = nil

    context.secondaryTabID = context.tabs[1].id
    context.focusedArea = .secondary
    XCTAssertTrue(env.isMenuCommandEnabled(.fitPageWidth))

    // Print follows the page it prints (the active one): a mini-window's with no page in the main window.
    context.primaryTabID = nil
    context.secondaryTabID = nil
    context.focusedArea = .app
    context.miniWindowTabID = context.tabs[1].id
    XCTAssertTrue(env.isMenuCommandEnabled(.printPage))
    XCTAssertTrue(env.isMenuCommandEnabled(.zoomOut))
    XCTAssertTrue(env.isMenuCommandEnabled(.fitPageWidth))
    context.miniWindowTabID = nil
    XCTAssertFalse(env.isMenuCommandEnabled(.printPage))
    for id in ids {
      XCTAssertFalse(env.isMenuCommandEnabled(id), "no page to zoom")
      XCTAssertEqual(env.paletteCommands().first { $0.id == id }?.row.disabled, true)
    }
    XCTAssertTrue(env.isMenuCommandEnabled(.newWindow))
    XCTAssertTrue(env.isMenuCommandEnabled(.zoomTextIn), "no row: stays enabled")
  }
}
