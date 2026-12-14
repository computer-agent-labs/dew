import XCTest
@testable import DewCore

@MainActor
final class ModalCenterTests: XCTestCase {
  private var context: PreviewCommandContext!
  private var env: CommandEnvironment!

  override func setUp() async throws {
    context = PreviewCommandContext.sample()
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
  }

  func testEveryPresentationGetsAFreshID() {
    env.modals.present(.help)
    let first = env.modals.modalID
    env.modals.present(.help)
    XCTAssertNotEqual(first, env.modals.modalID)
    XCTAssertTrue(env.modals.isPresented)
    env.modals.dismiss()
    XCTAssertFalse(env.modals.isPresented)
  }

  func testSensitiveOperationButtonsAreWrappedLikeBefore() {
    var ran: [String] = []
    let operation = SensitiveOperation(title: nil, message: "m", icon: nil,
                                       buttons: [ModalButton(title: "", style: .mainAction) { ran.append("main") }])
    let buttons = operation.presentedButtons { ran.append("dismiss") }
    XCTAssertEqual(buttons.map(\.title), ["Yes, continue", "Cancel"])
    XCTAssertEqual(buttons.last?.style, .cancelAction)
    buttons[0].action()
    XCTAssertEqual(ran, ["main", "dismiss"], "every button dismisses after acting")
    XCTAssertEqual(operation.presentedTitle, "Are you sure?")
    XCTAssertEqual(operation.presentedIcon, .symbol("key.fill"))
  }

  /// A button that opens the next modal ("Change ad blocker?" → the ad blocker chooser): the dismiss every button runs
  /// after acting closes the question, and the chooser shows. Another modal presented meanwhile drops it.
  func testEnqueuedModalShowsOnceTheCurrentOneCloses() {
    env.modals.present(.sensitiveOperation(SensitiveOperation(title: "Change ad blocker?", message: "m", icon: nil, buttons: [
      ModalButton(title: "", style: .mainAction) { [env] in env?.modals.enqueue(.chooseDefaultAdBlocker(source: .app)) },
    ])))
    guard case .sensitiveOperation(let operation) = env.modals.modal else { return XCTFail("expected the question") }
    operation.presentedButtons { [env] in env?.modals.dismiss() }[0].action()
    XCTAssertEqual(env.modals.modal, .chooseDefaultAdBlocker(source: .app))
    env.modals.dismiss()
    XCTAssertFalse(env.modals.isPresented, "shown once")

    env.modals.present(.help)
    env.modals.enqueue(.chooseDefaultPasswordManager(source: .app))
    env.modals.present(.changeSearchEngine)
    env.modals.dismiss()
    XCTAssertFalse(env.modals.isPresented, "replaced before it closed: dropped")

    env.modals.enqueue(.chooseDefaultAdBlocker(source: .app))
    XCTAssertEqual(env.modals.modal, .chooseDefaultAdBlocker(source: .app), "nothing up: shown at once")
  }

  func testClickOutRules() {
    // Sensitive operations: clicks do nothing, Esc runs the last enabled cancel action.
    var cancelled = false
    env.modals.present(.sensitiveOperation(SensitiveOperation(title: "t", message: "m", icon: nil, buttons: [
      ModalButton(title: "Go", style: .mainAction) {},
      ModalButton(title: "Nope", style: .cancelAction) { cancelled = true },
    ])))
    env.modals.clickOut(keyboardShortcut: false)
    XCTAssertTrue(env.modals.isPresented)
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertTrue(cancelled)

    // Alerts: a click dismisses.
    env.modals.present(.modalAlert(ModalContent(title: "a", text: nil), large: false))
    env.modals.clickOut(keyboardShortcut: false)
    XCTAssertFalse(env.modals.isPresented)

    // Popups: click-out asks first.
    let popup = UUID()
    env.modals.present(.popup(tabID: popup))
    env.modals.clickOut(keyboardShortcut: false)
    guard case .sensitiveOperation(let confirm) = env.modals.modal else { return XCTFail("expected confirmation") }
    XCTAssertEqual(confirm.title, "Close pop-up?", "`.closePopup` matches this title")
    XCTAssertEqual(confirm.buttons.map(\.title), ["Yes, close pop-up", "Cancel"])
    confirm.buttons[1].action()
    XCTAssertEqual(env.modals.modal, .popup(tabID: popup), "Cancel returns to the popup")
  }

  func testLazySearchClickOutRemovesTheFreshNewPage() {
    let fresh = context.createTab(url: URL(string: "dew://newpage")!, options: TabOpenOptions(createLast: true))!
    env.modals.present(.lazySearch(LazySearchRequest(createLastTab: true)))
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertFalse(env.modals.isPresented)
    XCTAssertNil(context.tabs.first { $0.id == fresh }, "the fresh new page is removed without undo")
  }

  /// An incognito workspace that closes when emptied (the only kind) is left once empty.
  func testCancellingLazySearchLeavesAnEmptyIncognitoWorkspaceThatCloses() {
    for keyboardShortcut in [true, false] {
      context = PreviewCommandContext.sample()
      env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
      context.workspaces[0].isPrivate = true
      context.workspaces[0].closesWhenEmpty = true
      context.tabs.removeAll()
      let fresh = context.createTab(url: BrowserTab.newPageURL, options: TabOpenOptions())!
      env.presentLazySearch()
      env.modals.clickOut(keyboardShortcut: keyboardShortcut)
      XCTAssertFalse(context.tabs.contains { $0.id == fresh })
      XCTAssertTrue(context.log.contains("goToLastAccessedWorkspace"), "Esc and click-out both leave the empty incognito workspace")
      XCTAssertNil(env.modals.modal)
    }
  }

  /// ⌥⌘N's bar floats over another app: Esc / its × leave the main window's fresh page and workspace alone.
  func testCancellingQuickSearchLeavesTheMainWindowAlone() {
    context.workspaces[0].isPrivate = true
    context.workspaces[0].closesWhenEmpty = true
    context.tabs.removeAll()
    let fresh = context.createTab(url: BrowserTab.newPageURL, options: TabOpenOptions())!
    env.presentQuickSearch()
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(env.modals.modal)
    XCTAssertTrue(context.tabs.contains { $0.id == fresh }, "the main window's fresh page stays")
    XCTAssertFalse(context.log.contains("goToLastAccessedWorkspace"))
  }

  /// Esc on a mini-window's address bar is the mini-window's: the main window's fresh page and workspace stay.
  func testCancellingAMiniWindowsAddressBarLeavesTheMainWindowAlone() {
    context.workspaces[0].isPrivate = true
    context.workspaces[0].closesWhenEmpty = true
    context.tabs.removeAll()
    let fresh = context.createTab(url: BrowserTab.newPageURL, options: TabOpenOptions())!
    let mini = UUID()
    context.miniWindowTabID = mini
    env.modals.present(.lazySearch(LazySearchRequest(text: "x", modifiers: .here, tabID: mini)))
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(env.modals.modal)
    XCTAssertTrue(context.tabs.contains { $0.id == fresh })
    XCTAssertFalse(context.log.contains("goToLastAccessedWorkspace"))
  }

  func testCancellingLazySearchKeepsPermanentOrNonemptyIncognitoWorkspaces() {
    for closesWhenEmpty in [false, true] {
      context = PreviewCommandContext.sample()
      env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
      context.workspaces[0].isPrivate = closesWhenEmpty
      context.workspaces[0].closesWhenEmpty = closesWhenEmpty
      if !closesWhenEmpty { context.tabs.removeAll() }
      _ = context.createTab(url: BrowserTab.newPageURL, options: TabOpenOptions())
      env.presentLazySearch()
      env.modals.clickOut(keyboardShortcut: true)
      XCTAssertFalse(context.log.contains("goToLastAccessedWorkspace"), "keep a permanent workspace or an incognito one containing a real page")
    }
  }

  /// Esc on a New Page in an empty Quick: the command layer only discards the page and asks for no workspace switch of
  /// its own; Quick closing back to where the window came from is `BrowserActions`' (`leaveEmptiedQuick`,
  /// QuickWorkspaceTests.testEscOnTheOnlyNewPageInQuickClosesQuick).
  func testCancellingLazySearchInAnEmptyQuickOnlyDiscardsThePage() {
    context.workspaces[0].isSpecial = true
    context.workspaces[0].isQuick = true
    context.tabs.removeAll()
    let fresh = context.createTab(url: BrowserTab.newPageURL, options: TabOpenOptions())!
    env.presentLazySearch()
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertFalse(context.tabs.contains { $0.id == fresh })
    XCTAssertFalse(context.log.contains("goToLastAccessedWorkspace"))
  }

  /// Lazy Search canceled over an empty Quick with no New Page of its own (⌘L there): Quick closes as with its last page
  /// (`leaveEmptyQuick`, a no-op once the prune above has left it), not to the workspace used last.
  func testCancellingLazySearchOverAnEmptyQuickClosesQuick() {
    context.workspaces[0].isSpecial = true
    context.workspaces[0].isQuick = true
    context.tabs.removeAll()
    env.presentLazySearch()
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertTrue(context.log.contains("leaveEmptyQuick"))
    XCTAssertFalse(context.log.contains("goToLastAccessedWorkspace"))
  }

  /// Quick's ⌘ number is Q: Quick with a New Page and Lazy Search; another workspace's number only switches.
  func testQuicksNumberOpensLazySearchAsQDoes() throws {
    context.workspaces = Array(context.workspaces.prefix(1))
    context.workspaces.append(WorkspaceSummary(id: Workspace.quickWorkspaceId, title: Workspace.quickTitle, icon: Workspace.quickIcon,
                                               isSpecial: true, isQuick: true))
    let quickIndex = try XCTUnwrap(context.numberedWorkspaceIDs.firstIndex(of: Workspace.quickWorkspaceId))
    env.run(.goToWorkspace(0))
    XCTAssertFalse(env.modals.modal?.isLazySearch == true, "another workspace's number only switches")
    XCTAssertTrue(env.opensCommandBar(.goToWorkspace(quickIndex)), "keys typed after it wait for its bar")
    XCTAssertFalse(env.opensCommandBar(.goToWorkspace(0)))
    env.run(.goToWorkspace(quickIndex))
    XCTAssertTrue(context.log.contains("openQuick"))
    XCTAssertEqual(context.currentWorkspaceID, Workspace.quickWorkspaceId)
    XCTAssertTrue(env.modals.modal?.isLazySearch == true)
    XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal), "the New Page's own search, never a bar over the New Page")
    let shown = env.modals.modalID
    env.run(.goToWorkspace(quickIndex))
    XCTAssertEqual(env.modals.modalID, shown, "pressed again: the same search, with what's typed in it")
  }

  /// With "When switching workspaces" set to New page, workspace-switching commands buffer type-ahead for the bar,
  /// except for the current workspace or Agents hub.
  func testOpensCommandBarFollowsWorkspaceSwitchLanding() {
    let second = WorkspaceSummary(title: "Work")
    let agents = WorkspaceSummary(id: Workspace.agentsWorkspaceId, title: Workspace.agentsTitle, isSpecial: true, isAgents: true)
    context.workspaces = [context.workspaces[0], second, agents]
    context.currentWorkspaceID = context.workspaces[0].id
    XCTAssertFalse(env.opensCommandBar(.nextWorkspace))
    XCTAssertFalse(env.opensCommandBar(.previousWorkspace))
    XCTAssertFalse(env.opensCommandBar(.goToWorkspace(1)))

    context.workspaceSwitchLanding = .newPage
    XCTAssertTrue(env.opensCommandBar(.nextWorkspace))
    XCTAssertTrue(env.opensCommandBar(.previousWorkspace))
    XCTAssertFalse(env.opensCommandBar(.goToWorkspace(0)), "already on workspace 0")
    XCTAssertTrue(env.opensCommandBar(.goToWorkspace(1)), "normal destination opens New Page search")
    XCTAssertFalse(env.opensCommandBar(.goToWorkspace(2)), "Agents hub does not open a New Page")
  }

  /// Q and ⌃Q (and Quick's tile, which runs the same command): Quick's New Page with its own search, as ⌘T's New Page
  /// has, never the floating bar over it; in Classic too. Esc gives the New Page up and goes back where Q was pressed.
  func testQShowsTheNewPagesOwnSearchNotABarOverIt() {
    for mode in [ShortcutMappingMode.modern, .classic] {
      env.setMappingMode(mode)
      env.modals.dismiss()
      env.run(.goToQuick, keyboardShortcut: true)
      let page = context.primaryTabID
      XCTAssertEqual(context.currentWorkspaceID, Workspace.quickWorkspaceId, "\(mode)")
      XCTAssertTrue(page.flatMap { context.tab($0) }?.isFreshNewPage == true, "\(mode): Quick's New Page")
      XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal), "\(mode): its own search")
      XCTAssertFalse(env.floatingLazySearchShown, "\(mode): no Lazy Search over the New Page")
      if case .lazySearch(let request)? = env.modals.modal { XCTAssertEqual(request.newPageID, page, "\(mode)") }
      env.modals.clickOut(keyboardShortcut: true)
      XCTAssertNil(env.modals.modal, "\(mode): Esc closes it")
      XCTAssertTrue(page.map { context.log.contains("closeTab(\($0))") } == true, "\(mode): and gives Quick's New Page up")
    }
  }

  /// Quick picked again while its Lazy Search is up over its New Page: the same search stays, with what's typed in it.
  func testQuickPickedAgainKeepsItsLazySearch() {
    context.workspaces[0].isSpecial = true
    context.workspaces[0].isQuick = true
    _ = context.createTab(url: BrowserTab.newPageURL, options: TabOpenOptions(switchToTab: true))
    env.presentLazySearch(createLastTab: true)
    XCTAssertTrue(env.isEmbeddedNewPageSearch(env.modals.modal))
    let shown = env.modals.modalID
    env.run(.goToQuick)
    XCTAssertEqual(env.modals.modalID, shown, "not presented again")
    XCTAssertFalse(context.log.contains("openQuick"))
    // A Side search is not Quick's: Quick gets its own (its next address opens in Main).
    env.presentLazySearch(inSide: true)
    let side = env.modals.modalID
    env.run(.goToQuick)
    XCTAssertNotEqual(env.modals.modalID, side)
    if case .lazySearch(let request) = env.modals.modal { XCTAssertNil(request.modifiers) } else { XCTFail("Lazy Search") }
    // Nor is ⌥⌘N's floating one.
    env.presentQuickSearch()
    env.run(.goToQuick)
    XCTAssertTrue(context.log.contains("openQuick"))
    XCTAssertTrue(env.modals.modal?.isLazySearch == true && env.modals.modal?.isQuickSearch == false)
  }

  func testModalsPresentedFromAMiniWindowShowThere() {
    let mini = UUID()
    context.miniWindowTabID = mini
    env.modals.present(.savePassword(host: "example.com", username: "u", password: "p", editing: false))
    XCTAssertEqual(env.modals.showingInMiniWindowTabID, mini, "a modal that may show in the key mini-window shows there")
    XCTAssertTrue(env.modals.showingInMiniWindow)
    env.modals.present(.help)
    XCTAssertNil(env.modals.showingInMiniWindowTabID, "the others show in the main window")
    context.miniWindowTabID = nil
    env.modals.present(.savePassword(host: "example.com", username: "u", password: "p", editing: false))
    XCTAssertNil(env.modals.showingInMiniWindowTabID, "the main window is key")
  }

  /// A modal a key mini-window opens in the browser window brings that window forward with the keyboard; a cancel
  /// gives the mini-window the keyboard back, anything that acted leaves it there.
  func testAModalForTheBrowserWindowFromAMiniWindowBringsItForwardAndACancelGoesBack() async {
    let mini = UUID()
    func fromMini(_ modal: Modal) {
      context.miniWindowTabID = mini
      context.clearLog()
      env.modals.present(modal)
    }
    let forward = "bringWindowForward", back = "returnToMiniWindow(\(mini))"

    fromMini(.lazySearch(LazySearchRequest(filter: .command)))
    XCTAssertEqual(context.log.filter { $0 == forward }.count, 1, "⌘K from a mini-window: the browser window comes forward")
    XCTAssertEqual(env.modals.presentedFromMiniWindowTabID, mini)
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertTrue(context.log.contains(back), "Esc: back to the mini-window")
    XCTAssertEqual(context.miniWindowTabID, mini)

    fromMini(.accountPreferences(nil))
    env.modals.present(.help)
    XCTAssertEqual(env.modals.presentedFromMiniWindowTabID, mini, "replaced in the browser window: the way back stays")
    env.modals.clickOut(keyboardShortcut: false)
    XCTAssertTrue(context.log.contains(back), "a click outside: back to the mini-window")

    // Left the browser window (another app or window) and came back: the way back is forgotten, Esc or a click outside
    // only closes it.
    fromMini(.accountPreferences(nil))
    env.modals.forgetMiniWindowReturn()
    XCTAssertNotNil(env.modals.modal, "leaving the window leaves the modal up")
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(env.modals.modal)
    XCTAssertFalse(context.log.contains(back), "Esc after leaving the browser window: it keeps the keyboard")
    fromMini(.accountPreferences(nil))
    env.modals.forgetMiniWindowReturn()
    env.modals.clickOut(keyboardShortcut: false)
    XCTAssertNil(env.modals.modal)
    XCTAssertFalse(context.log.contains(back), "a click outside after leaving the browser window: it keeps the keyboard")

    fromMini(.accountPreferences(nil))
    env.modals.dismissCancelled()
    XCTAssertTrue(context.log.contains(back), "Settings' close button: back to the mini-window")

    // Closed by the key that opened it: nothing ran, a cancel as Esc is.
    for id in [CommandID.lazySearchCommands, .accountPreferences] {
      context.miniWindowTabID = mini
      context.clearLog()
      env.run(id, keyboardShortcut: true)
      env.run(id, keyboardShortcut: true)
      XCTAssertNil(env.modals.modal)
      XCTAssertTrue(context.log.contains(back), "\(id) again: back to the mini-window")
    }
    fromMini(.workspaceOverview)
    env.modals.toggle(.workspaceOverview) { $0 == .workspaceOverview }
    XCTAssertTrue(context.log.contains(back), "the Workspaces sheet's toggle: back to the mini-window")

    // A Cancel button: back once it closes the modal; one that goes back to a parent modal keeps the way back for it.
    fromMini(.help)
    env.modals.cancelling { env.modals.present(.archivedWorkspaces) }
    XCTAssertFalse(context.log.contains(back), "a Cancel back to a parent modal: still up")
    XCTAssertEqual(env.modals.presentedFromMiniWindowTabID, mini)
    env.modals.cancelling { env.modals.dismiss() }
    XCTAssertTrue(context.log.contains(back), "a Cancel that closes it: back to the mini-window")

    // Another agent's command (`dew run`, `dew press`, `dew ui`) leaves the person's mini-window the keyboard.
    context.miniWindowTabID = mini
    context.clearLog()
    await AgentInput.during { env.run(.lazySearchCommands, keyboardShortcut: true) }
    XCTAssertFalse(context.log.contains(forward), "an agent's ⌘K: the mini-window keeps the keyboard")
    XCTAssertNil(env.modals.presentedFromMiniWindowTabID)
    env.modals.dismissCancelled()
    XCTAssertFalse(context.log.contains(back))

    fromMini(.lazySearch(LazySearchRequest()))
    env.modals.dismiss()
    XCTAssertFalse(context.log.contains(back), "a pick: the browser window keeps the keyboard")
    XCTAssertNil(env.modals.presentedFromMiniWindowTabID)
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertFalse(context.log.contains(back), "nothing up: no way back")

    fromMini(.savePassword(host: "example.com", username: "u", password: "p", editing: false))
    XCTAssertFalse(context.log.contains(forward), "shown in the mini-window: nothing comes forward")
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertFalse(context.log.contains(back))
    fromMini(.lazySearch(LazySearchRequest(text: "x", modifiers: .here, tabID: mini)))
    XCTAssertFalse(context.log.contains(forward), "its address edited there")
    context.miniWindowTabID = mini
    context.clearLog()
    env.presentQuickSearch()
    XCTAssertFalse(context.log.contains(forward), "⌥⌘N's bar: its own panel")
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertFalse(context.log.contains(back))

    context.miniWindowTabID = nil
    context.clearLog()
    env.modals.present(.help)
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertEqual(context.log.filter { $0 == forward || $0.hasPrefix("returnToMiniWindow") }, [], "from the browser window: as before")
  }

  /// The mini-window's address is edited in the mini-window; any other bar shows in the main window.
  func testEditingAMiniWindowsAddressShowsTheBarThere() {
    let mini = UUID()
    context.miniWindowTabID = mini
    env.modals.present(.lazySearch(LazySearchRequest(text: "x", modifiers: .here, tabID: mini)))
    XCTAssertEqual(env.modals.showingInMiniWindowTabID, mini, "editing its own page: in the mini-window")
    env.modals.present(.lazySearch(LazySearchRequest(text: "x", modifiers: .here, tabID: UUID())))
    XCTAssertNil(env.modals.showingInMiniWindowTabID, "another page's: in the main window")
    env.modals.present(.lazySearch(LazySearchRequest()))
    XCTAssertNil(env.modals.showingInMiniWindowTabID, "Lazy Search: in the main window")
    env.presentQuickSearch()
    XCTAssertEqual(env.modals.modal?.isQuickSearch, true, "⌥⌘N's bar")
    XCTAssertNil(env.modals.showingInMiniWindowTabID, "in its own panel, not a mini-window")
  }

  func testAMiniWindowClosingTakesItsModalAlongOrHandsItToTheMainWindow() {
    let mini = UUID()
    context.miniWindowTabID = mini
    env.modals.present(.savePassword(host: "example.com", username: "u", password: "p", editing: false))
    env.modals.miniWindowDidClose(tabID: UUID(), pageReturns: false)
    XCTAssertEqual(env.modals.showingInMiniWindowTabID, mini, "another mini-window closing changes nothing")
    env.modals.miniWindowDidClose(tabID: mini, pageReturns: true)
    XCTAssertTrue(env.modals.isPresented, "the page went back to the main window: the modal shows there")
    XCTAssertNil(env.modals.showingInMiniWindowTabID)

    env.modals.present(.savePassword(host: "example.com", username: "u", password: "p", editing: false))
    env.modals.miniWindowDidClose(tabID: mini, pageReturns: false)
    XCTAssertFalse(env.modals.isPresented, "the page closed: so does the modal")
  }

  func testLayout() {
    XCTAssertNil(ModalLayout.dimensions(for: .accountPreferences(nil)).width)
    XCTAssertEqual(ModalLayout.topOffset(for: .lazySearch(LazySearchRequest()), windowHeight: 1000), 260)
    XCTAssertEqual(ModalLayout.topOffset(for: .help, windowHeight: 1000), 300)
    XCTAssertEqual(ModalLayout.topOffset(for: .accountPreferences(nil), windowHeight: 1000), 150)
    XCTAssertEqual(ModalLayout.topOffset(for: .archivedWorkspaces, windowHeight: 1000), 150)
    XCTAssertEqual(ModalLayout.topOffset(for: .sensitiveOperation(SensitiveOperation(title: nil, message: "", icon: nil)), windowHeight: 1000), 285)
    XCTAssertFalse(ModalLayout.addsTopBarHeight(.spinner(.syncing)))
  }

  /// Settings (620 pt) where it always was in a tall window; in a shorter one moved up, then shorter, 20 pt clear of the
  /// top bar and of the window's bottom, down to the smallest window.
  func testSettingsStaysInsideAShortWindow() {
    let rows: [(window: CGFloat, topBar: CGFloat, expected: SettingsModalRoom, why: String)] = [
      (1000, 46, SettingsModalRoom(top: 196, height: 620), "tall: 15 % under the top bar, its own height"),
      (760, 46, SettingsModalRoom(top: 120, height: 620), "moved up to end 20 pt over the window's bottom"),
      (680, 46, SettingsModalRoom(top: 66, height: 594), "20 pt under the top bar and shorter"),
      (380, 46, SettingsModalRoom(top: 66, height: 294), "the smallest window"),
      (680, 0, SettingsModalRoom(top: 40, height: 620), "no top bar: room for its full height"),
    ]
    for row in rows {
      let room = SettingsModalRoom(windowHeight: row.window, topBar: row.topBar, height: 620)
      XCTAssertEqual(room, row.expected, row.why)
      XCTAssertLessThanOrEqual(room.top + room.height, row.window - SettingsModalRoom.margin, row.why)
    }
  }

  /// A sheet over Settings (`SettingsSheet`) takes Esc and the backdrop click first (`childClickOut`); Settings stays.
  /// Without one, both close Settings as before; a new presentation drops the hook.
  func testASheetOverSettingsTakesEscAndTheBackdropClickFirst() {
    env.modals.present(.accountPreferences(.pagesAndLinks))
    var seen: [Bool] = []
    env.modals.childClickOut = { seen.append($0); return true }
    env.modals.clickOut(keyboardShortcut: true)
    env.modals.clickOut(keyboardShortcut: false)
    XCTAssertEqual(seen, [true, false])
    XCTAssertEqual(env.modals.modal, .accountPreferences(.pagesAndLinks), "Settings stays under the sheet")

    env.modals.childClickOut = nil
    env.modals.clickOut(keyboardShortcut: false)
    XCTAssertNil(env.modals.modal, "no sheet: a backdrop click closes Settings")

    env.modals.present(.accountPreferences(nil))
    env.modals.childClickOut = { _ in true }
    env.modals.present(.accountPreferences(nil))
    XCTAssertNil(env.modals.childClickOut)
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(env.modals.modal, "no sheet: Esc closes Settings")
  }
}
