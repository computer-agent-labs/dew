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

  /// "Pin" and "pinned" find pinning, never a Favorites command; "favorite" finds Favorites (the names moved: locked
  /// pages became pinned pages, and pinned pages Favorites). Search matches a word's start, so neither word may sit in
  /// Favorites' keywords.
  func testPinFindsPinningAndFavoriteFindsFavorites() {
    let commands = env.paletteCommands()
    func found(_ term: String) -> Set<CommandID> {
      Set(commands.filter { SearchTokens($0.row.searchText).matches([Substring(term)]) }.map(\.id))
    }
    let favorites: Set<CommandID> = [.pinPageAsApplet, .unpinApplet, .addApplet]
    for term in ["pin", "pinned", "lock"] {
      XCTAssertTrue(found(term).contains(.lockMainPage), "\(term) finds Pin page")
      XCTAssertTrue(found(term).isDisjoint(with: favorites), "\(term): \(found(term).intersection(favorites))")
    }
    XCTAssertFalse(found("favorite").intersection(favorites).isEmpty, "favorite finds Favorites")
    XCTAssertFalse(found("favorite").contains(.lockMainPage))
  }

  // MARK: Registry shape

  func testRegistryCoversTheCatalogue() {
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

  func testDroppedCommandsDoNothing() {
    for raw in ["openWorkspaceTemplateGallery", "shareToWorkspaceTemplateGallery"] {
      let id = CommandID(raw)
      XCTAssertNil(env.registry[id], raw)
      XCTAssertFalse(env.paletteCommands().contains { $0.id == id }, raw)
      let before = context.log
      env.run(id, keyboardShortcut: true)
      env.performMenuCommand(id, keyEvent: nil)
      XCTAssertEqual(context.log, before, "\(raw) opened nothing")
      XCTAssertNil(env.modals.modal, raw)
    }
  }

  /// New Folder with selected pages, when none of them can go in a folder (Side pages only), is disabled in
  /// the command bar as in the "+" menu.
  func testNewFolderIsDisabledWhenItCantMakeOne() {
    XCTAssertEqual(env.paletteCommands().first { $0.id == .newFolder }?.row.disabled, false)
    context.canMakeNewFolder = false
    XCTAssertEqual(env.paletteCommands().first { $0.id == .newFolder }?.row.disabled, true)
  }

  /// Unlock side page needs a locked side page: it isn't available with no split screen open.
  func testUnlockSidePageNeedsALockedSidePage() {
    func disabled(_ id: CommandID) -> Bool? { env.paletteCommands().first { $0.id == id }?.row.disabled }
    context.secondaryTabID = nil
    XCTAssertEqual(disabled(.unlockSidePage), true, "no side page")
    XCTAssertEqual(disabled(.lockSidePage), true, "no side page")
    context.secondaryTabID = context.tabs[1].id
    context.setTabLocked([context.tabs[1].id], locked: false)
    XCTAssertEqual(disabled(.unlockSidePage), true, "not locked")
    XCTAssertEqual(disabled(.lockSidePage), false)
    context.setTabLocked([context.tabs[1].id], locked: true)
    XCTAssertEqual(disabled(.unlockSidePage), false)
    XCTAssertEqual(disabled(.lockSidePage), true)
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
      .doneMainPage, .renameMainPage, .newPage, .newPageInSide, .newFolder, .newPrivateWindow, .toggleLockPage,
      .doneActivePage, .editActivePageLink, .goBackInActive, .goForwardInActive, .nextPageInActive, .previousPageInActive,
      .toggleFocus, .goToWorkspace(0), .goToPage(0), .goToPage(8), .goToApplet(0),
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
      .goToWorkspace(0), .goToPage(0), .goToApplet(0), .windowFullscreen, .zoomTextIn, .closePeek, .keepPopupAsPage,
      .newPageInSide, .toggleLockPage, .doneActivePage, .editActivePageLink, .goBackInActive, .goForwardInActive,
      .nextPageInActive, .previousPageInActive,
    ] {
      XCTAssertFalse(paletteIDs.contains(id), "\(id.rawValue) stays out of ⌘K palette")
      XCTAssertTrue(settingsIDs.contains(id), "\(id.rawValue) appears in Settings › Shortcuts")
      XCTAssertNotNil(env.commandTitle(for: id), "\(id.rawValue) has a readable title")
    }
    XCTAssertTrue(paletteIDs.contains(.newPrivateWindow))
  }

  func testNewPrivateWindowGoToPageAndToggleLockPage() {
    env.run(.newPrivateWindow, keyboardShortcut: true)
    XCTAssertEqual(context.log.last, "openNewPrivateWindow")

    // Go to page 2 (index 1) and Go to last page (index 8, Chrome's ⌘9).
    let mainTabs = context.tabs.filter { $0.workspaceID == context.currentWorkspaceID && !$0.isInSideView }
    XCTAssertGreaterThanOrEqual(mainTabs.count, 3)
    env.run(.goToPage(1), keyboardShortcut: true)
    XCTAssertEqual(context.primaryTabID, mainTabs[1].id)
    env.run(.goToPage(8), keyboardShortcut: true)
    XCTAssertEqual(context.primaryTabID, mainTabs.last?.id, "index 8 jumps to the last page in the active pane")

    // Toggle lock page locks then unlocks; in Quick it is refused.
    context.primaryTabID = context.tabs[0].id
    context.tabs[0].isLocked = false
    env.run(.toggleLockPage, keyboardShortcut: true)
    XCTAssertTrue(context.tabs[0].isLocked)
    env.run(.toggleLockPage, keyboardShortcut: true)
    XCTAssertFalse(context.tabs[0].isLocked)
    let quick = WorkspaceSummary(id: Workspace.quickWorkspaceId, title: Workspace.quickTitle, icon: Workspace.quickIcon,
                                 isSpecial: true, tabCount: 1, isQuick: true)
    context.workspaces.append(quick)
    context.tabs[0].workspaceID = quick.id
    context.currentWorkspaceID = quick.id
    env.run(.toggleLockPage, keyboardShortcut: true)
    XCTAssertFalse(context.tabs[0].isLocked, "Quick pages cannot be locked")
  }

  func testCategoriesAndSectionTitles() {
    XCTAssertEqual(Array(CommandCategory.allCases.prefix(2)), [.yours, .workspaces], "the person's own commands first")
    XCTAssertEqual(CommandCategory.sections([CommandCategory.pages, .workspaces, .pages], by: { $0 }).map(\.0), [.workspaces, .pages],
                   "case order, and no section for a category with nothing (Your commands here)")
    XCTAssertEqual(CommandCategory.sections([CommandCategory.pages, .yours], by: { $0 }).map(\.0), [.yours, .pages])
    XCTAssertEqual(CommandCategory.passwordsCredentials.sectionTitle, "Password Manager")
    XCTAssertEqual(CommandCategory.webAppActions.sectionTitle, "Quick Actions")
    XCTAssertEqual(env.row(.goBackToMainLockedUrl)?.category, .webNavigation)
    XCTAssertEqual(env.row(.editLockedUrl)?.category, .customization)
  }

  func testDynamicRowsReadContext() {
    XCTAssertEqual(env.row(.doneMainPage)?.subtitle, "GitHub", "the main page's title")
    let focusOff = env.row(.focusMode)?.title
    context.chrome.focusMode = true
    XCTAssertNotEqual(env.row(.focusMode)?.title, focusOff, "the row follows Focus Mode")
    context.selectedTabIDs = [context.tabs[0].id, context.tabs[1].id]
    XCTAssertEqual(env.row(.moveMainPage)?.subtitle?.contains("2"), true, "counts the selection")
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
    context.workspaces.append(WorkspaceSummary(id: Workspace.quickWorkspaceId, title: Workspace.quickTitle, icon: Workspace.quickIcon,
                                               isSpecial: true, isQuick: true))
    XCTAssertEqual(env.row(.deleteAllEmptyWorkspaces)?.subtitle?.contains("1"), true, "an empty Quick isn't one to delete")
    for id in env.registry.ids {
      guard let subtitle = env.row(id)?.subtitle else { continue }
      XCTAssertFalse(subtitle.hasPrefix("–") || subtitle.hasPrefix("-"), "\(id.rawValue): \(subtitle)")
    }
  }

  /// In Quick, Lock is off and its name, icon and settings are Dew's.
  func testInQuickLockAndWorkspaceEditsAreDisabled() {
    let ids: [CommandID] = [.lockMainPage, .editWorkspaceTitle, .editWorkspaceIcon, .editWorkspaceSettings]
    XCTAssertEqual(ids.filter { env.row($0)?.disabled == true }, [], "a page shown in a workspace of the person's")
    let quick = WorkspaceSummary(id: Workspace.quickWorkspaceId, title: Workspace.quickTitle, icon: Workspace.quickIcon,
                                 isSpecial: true, tabCount: 1, isQuick: true)
    context.workspaces.append(quick)
    context.tabs[0].workspaceID = quick.id
    context.currentWorkspaceID = quick.id
    XCTAssertEqual(ids.filter { env.row($0)?.disabled == true }, ids)
    XCTAssertEqual(env.row(.lockMainPage)?.subtitle, BrowserActions.moveOutOfQuickFirst)
    XCTAssertEqual(env.row(.tidyWorkspace)?.title, "Organize \(Workspace.quickTitle)")
    XCTAssertEqual(env.row(.goToQuick)?.title, Workspace.quickTitle)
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

  func testDoneOnLockedTabShowsItsLockedAlert() {
    context.tabs[0].isLocked = true
    env.run(.doneMainPage, keyboardShortcut: true)
    guard case .sensitiveOperation(let operation) = env.modals.modal else { return XCTFail("expected alert") }
    XCTAssertFalse(operation.message.isEmpty, "says why Done was refused")
    XCTAssertEqual(operation.buttons.count, 1, "one way on: unlock it")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("closeTab") })
  }

  /// In a mini-window, Done on a locked page or an applet sends it back to the main window: nothing is closed and
  /// "It's locked!" isn't asked. In the main window a locked page still asks.
  func testDoneInAMiniWindowSendsALockedPageOrAnAppletBack() {
    let locked = context.tabs[0].id
    context.tabs[0].isLocked = true
    context.tabs[0].isPoppedOut = true
    env.markDone(.tab(locked), source: .app)
    XCTAssertEqual(context.log.last, "setPoppedOut(\(locked),false)")
    XCTAssertNil(env.modals.modal, "no It's pinned")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("closeTab") })

    let applet = TabSummary(title: "Gmail", url: URL(string: "https://mail.google.com/"), isPoppedOut: true)
    context.applets = [applet]
    env.markDone(.tab(applet.id), source: .app)
    XCTAssertEqual(context.log.last, "setPoppedOut(\(applet.id),false)")
    XCTAssertFalse(context.log.contains { $0.hasPrefix("closeTab") })

    // In a selection, a popped-out locked page is spared where it is, as before.
    context.tabs[0].isPoppedOut = true
    let before = context.log.count
    context.selectedTabIDs = [locked]
    env.markDone(.selection([locked]), source: .app)
    let after = context.log.dropFirst(before)
    XCTAssertFalse(after.contains { $0.hasPrefix("setPoppedOut") || $0.hasPrefix("closeTab") }, "\(after)")

    // A normal page in a mini-window is still marked as done.
    let page = context.tabs[1].id
    context.tabs[1].isLocked = false
    context.tabs[1].isPoppedOut = true
    env.markDone(.tab(page), source: .app)
    XCTAssertTrue(context.log.contains("closeTab(\(page))"), "\(context.log)")
  }

  func testSelectionTargetSemantics() {
    let ids = [context.tabs[0].id, context.tabs[1].id]
    context.selectedTabIDs = ids
    env.run(.moveMainPage)
    XCTAssertEqual(env.modals.modal, .workspaceMoveView(.selection(ids)))
    XCTAssertEqual(context.selectedTabIDs, ids, ".primaryTab variant keeps the selection")
    env.modals.dismiss()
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

  func testNewPageAgainGivesTheNewPageUp() {
    env.run(.newPage, keyboardShortcut: true)
    XCTAssertTrue(context.log.contains("newPage(side:false)"))
    XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest(createLastTab: true)))
    // ⌘T again closes Lazy Search and gives the unused New Page up, as Esc does; a third ⌘T makes a new one.
    let fresh = context.primaryTabID!
    env.run(.newPage)
    XCTAssertNil(env.modals.modal)
    XCTAssertTrue(context.log.contains("closeTab(\(fresh))"))
    XCTAssertFalse(context.tabs.contains { $0.id == fresh })
    context.clearLog()
    env.run(.newPage)
    XCTAssertTrue(context.log.contains("newPage(side:false)"))
    XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest(createLastTab: true)))
  }

  /// Lazy Search opened by itself as a new workspace was named: the ⌘T pressed out of habit right behind it keeps it
  /// open; a later ⌘T closes it as usual.
  func testNewPageRightAfterNamingAWorkspaceKeepsLazySearchOpen() {
    env.newPageAfterNamingWorkspace()
    XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest(createLastTab: true)))
    env.run(.newPage)
    XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest(createLastTab: true)), "the habitual ⌘T keeps it open")
    env.run(.newPage)
    XCTAssertNil(env.modals.modal, "only that first ⌘T")
    env.timing.newPageAfterNamingKeepsOpen = 0
    env.newPageAfterNamingWorkspace()
    env.run(.newPage)
    XCTAssertNil(env.modals.modal, "past the window, ⌘T closes it")
    env.timing.newPageAfterNamingKeepsOpen = 2
    // A ⌘T that opened it before the naming's own opening ran: left open.
    env.run(.newPage)
    env.newPageAfterNamingWorkspace()
    XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest(createLastTab: true)), "already open: left open")
    env.modals.dismiss()
    // Opened by itself, closed, another bar opened: ⌘T closes that one.
    env.newPageAfterNamingWorkspace()
    env.modals.dismiss()
    env.presentLazySearch()
    env.run(.newPage)
    XCTAssertNil(env.modals.modal, "another presentation's ⌘T isn't held")
    // Something else opened meanwhile stays in front.
    env.modals.present(.accountPreferences(.shortcuts))
    env.newPageAfterNamingWorkspace()
    XCTAssertEqual(env.modals.modal, .accountPreferences(.shortcuts), "another modal isn't replaced")
  }

  /// A fresh New Page that is there but not shown (one the person locked) is shown again, not made twice.
  func testNewPageReusesAFreshNewPageThatIsNotShown() {
    let page = context.primaryTabID
    env.run(.newPage)
    env.modals.dismiss()
    context.primaryTabID = page
    context.clearLog()
    env.run(.newPage)
    XCTAssertFalse(context.log.contains("newPage(side:false)"))
    XCTAssertTrue(context.log.contains { $0.hasPrefix("goToTab(") })
    XCTAssertEqual(env.modals.modal, .lazySearch(LazySearchRequest(createLastTab: true)))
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

  /// One Undo for a selection marked as done brings back the pages it closed, and nothing from before: the batch starts
  /// at the first page that closes, not at the first page picked (a locked page picked first is spared).
  func testASelectionsUndoBatchStartsAtTheFirstPageItCloses() {
    let ids = context.tabs.prefix(3).map(\.id)
    context.tabs[0].isLocked = true
    env.markDone(.selection(Array(ids)), source: .app)
    XCTAssertEqual(context.stackFlags, [false, true], "the locked page is spared; the next one starts the batch")
    XCTAssertFalse(context.tabs.contains { $0.id == ids[1] || $0.id == ids[2] })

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

    // "It's locked!" › "Mark 2 subpages as done": one batch too.
    context = PreviewCommandContext.sample()
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let locked = context.tabs[0].id
    context.tabs[0].isLocked = true
    context.tabs[1].parentID = locked; context.tabs[2].parentID = locked
    context.tabs[0].childIDs = [context.tabs[1].id, context.tabs[2].id]
    env.markDone(.tab(locked), source: .app)
    guard case .sensitiveOperation(let question) = env.modals.modal else { return XCTFail("It's pinned asks") }
    question.buttons.first { $0.title == "Mark 2 subpages as done" }?.action()
    XCTAssertEqual(context.stackFlags, [false, true], "the locked page's subpages marked as done are one Undo")
  }

  func testEscapeOnLazySearchRemovesFreshNewPage() {
    env.run(.newPage)
    let fresh = context.primaryTabID!
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(env.modals.modal)
    XCTAssertTrue(context.log.contains("closeTab(\(fresh))"))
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
    XCTAssertTrue(env.isLayerBehind(CommandID("shift command t")))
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

  func testGoToAppletNumberUsesTheCurrentWorkspacesApplets() {
    let applets = [UUID(), UUID()]
    context.appletIDs = applets
    env.run(.goToApplet(1))
    XCTAssertEqual(context.activeAppletID, applets[1])
    env.run(.goToApplet(0))
    XCTAssertEqual(context.activeAppletID, applets[0])
    env.run(.goToApplet(5))
    XCTAssertEqual(context.activeAppletID, applets[0], "out of range is a no-op")
    XCTAssertNil(CommandRegistry.standard[.goToApplet(BrowserLibrary.maxApplets)], "one per place")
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

  func testClassicTrapShowsAboutShortcuts() {
    context.focusedArea = .app
    env.run(CommandID("shift command t"))
    guard case .modalAlert(let content, _) = env.modals.modal else { return XCTFail("expected About Shortcuts") }
    XCTAssertEqual(content.icon, .shortcuts(["shift", "command", "t"], changedTo: ["z"]))
    XCTAssertEqual(content.buttons.count, 2, "stick to Dew's, or allow Classic")
    content.buttons[1].action()
    XCTAssertEqual(env.shortcuts.mappingMode, .classic)
    XCTAssertEqual(env.shortcuts.shortcuts(for: .undoLastAction).count, 2)
    XCTAssertEqual(env.shortcuts.shortcuts(for: .reopenClosedPage), [Shortcut("t", [.command, .shift])])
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
  /// the page tools wait for a Chromium page. Its speeds are a submenu each and rows in the section.
  func testDeveloperMenuAndSectionOnlyWithDeveloperMode() {
    let ids = DeveloperAction.allCases.map(\.commandID)
    XCTAssertNil(env.menuBarModel().menus.first { $0.title == "Developer" })
    XCTAssertTrue(env.paletteCommands().allSatisfy { $0.row.category != .developer })
    env.run(.developerCopyPageReport)
    XCTAssertEqual(context.developerActions, [], "off: nothing runs")

    context.developerMode = true
    let menus = env.menuBarModel().menus.map(\.title)
    XCTAssertEqual(menus.firstIndex(of: "Developer").map { $0 + 1 }, menus.firstIndex(of: "Window"))
    let menu = env.menuBarModel().menus.first { $0.title == "Developer" }!
    XCTAssertEqual(menu.items.compactMap { if case .command(let id) = $0.kind { id } else { nil } }, ids)
    XCTAssertEqual(menu.items.first?.title, "Run this page without Dew")
    let speedIDs = DeveloperSpeed.Control.allCases.flatMap { c in DeveloperSpeed.allCases.map { c.commandID($0) } }
    XCTAssertEqual(Set(env.paletteCommands().filter { $0.row.category == .developer }.map(\.id)), Set(ids + speedIDs))
    let before = env.menuBarModel()
    context.activePageRunsWithoutDew = true
    XCTAssertEqual(env.paletteCommands().first { $0.id == .developerRunWithoutDew }?.row.title, "Run this page with Dew again")
    XCTAssertEqual(env.menuBarModel(), before, "the menu bar isn't built again for the page in front")
    context.activePageIsChromium = false
    XCTAssertFalse(env.isMenuCommandEnabled(.developerCopyPageReport), "a WebKit page or none: the page tools wait")
    XCTAssertTrue(env.isMenuCommandEnabled(.developerExtensions), "the extension report is the engine's")
    context.activePageIsChromium = true
    for id in ids { env.run(id) }
    XCTAssertEqual(context.developerActions, DeveloperAction.allCases)

    // Animation speed and Slow motion: a submenu each, the speed in use checked, and a note at the top only while one
    // isn't Normal; the command bar marks the current one.
    func developerMenu() -> MenuBarModel.Menu { env.menuBarModel().menus.first { $0.title == "Developer" }! }
    func submenu(_ control: DeveloperSpeed.Control) -> [MenuBarModel.Item] {
      guard case .submenu(let items) = developerMenu().items.first(where: { $0.title == control.title })?.kind else { return [] }
      return items
    }
    XCTAssertEqual(submenu(.animationSpeed).map(\.title), ["10× slower", "4× slower", "2× slower", "Normal", "2× faster"])
    XCTAssertEqual(submenu(.slowMotion).filter(\.isChecked).map(\.title), ["Normal"])
    XCTAssertFalse(developerMenu().items.contains { $0.kind == .note }, "Normal: no note")
    env.run(DeveloperSpeed.Control.slowMotion.commandID(.fourTimesSlower))
    env.run(DeveloperSpeed.Control.animationSpeed.commandID(.twiceFaster))
    XCTAssertEqual(context.developerSpeed(.slowMotion), .fourTimesSlower)
    XCTAssertEqual(submenu(.slowMotion).filter(\.isChecked).map(\.title), ["4× slower"])
    XCTAssertEqual(developerMenu().items.first?.title, "Animations 2× faster · Slow motion 4× slower")
    XCTAssertEqual(env.paletteCommands().first { $0.id == DeveloperSpeed.Control.slowMotion.commandID(.fourTimesSlower) }?.row.rightText, "Current")
    context.developerMode = false
    env.run(DeveloperSpeed.Control.slowMotion.commandID(.normal))
    XCTAssertEqual(context.developerSpeed(.slowMotion), .fourTimesSlower, "off: the commands do nothing")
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

  /// View ▸ Actual Size / Zoom In / Zoom Out: the zoom commands, with the active set's shortcuts and rebinds, greyed
  /// out with no page; command-bar rows for the same three.
  func testViewMenuZoomItemsRunTheZoomCommands() {
    let view = { self.env.menuBarModel().menus.first { $0.title == "View" }! }
    XCTAssertEqual(view().items.map(\.title), ["Actual Size", "Zoom In", "Zoom Out", "Fit Page Width", "", "Enter Full Screen"])
    XCTAssertFalse(env.isMenuCommandEnabled(.fitPageWidth))
    context.pageWidthFitAvailable = true
    XCTAssertTrue(env.isMenuCommandEnabled(.fitPageWidth))
    env.performMenuCommand(.fitPageWidth, keyEvent: nil)
    XCTAssertEqual(context.log.last, "fitPageWidth")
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
    XCTAssertEqual(context.log.last, "fitPageWidth")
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
