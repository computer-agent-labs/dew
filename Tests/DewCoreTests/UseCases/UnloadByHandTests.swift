import XCTest
@testable import DewCore

/// Free (unload) by hand (`BrowserActions.unloadByHand`): a shown page leaves its pane, so nothing makes it again and
/// no other page loads in its place; nothing selected stays that way across a switch, ⌘T and Esc, while ↓ / ↑ go on from
/// the unloaded page's place. One Undo puts the pages that left a pane back in it.
@MainActor
final class UnloadByHandTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var effects: RecordingEffects!

  override func setUp() async throws {
    library = Fixture.library()
    ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    effects = RecordingEffects()
    let preferences = Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("unload-"))!)
    actions = BrowserActions(library: library, preferences: preferences, effects: effects)
  }

  private func page(_ n: String, side: Bool = false) -> BrowserTab {
    let tab = Fixture.tab("https://\(n).com", title: n, in: ws)
    tab.displayInSideView = side
    return tab
  }

  /// The shown page, the workspace's last loaded one: it unloads and nothing is selected, through a switch away and back
  /// too. A page not shown unloads as before, and an unload that isn't the person's (suspension) keeps the selection.
  func testUnloadingTheShownPageLeavesNothingSelectedThroughASwitch() throws {
    let a = page("a"), b = page("b"), c = page("c")
    actions.goToTab(b)
    actions.unloadByHand([c])
    XCTAssertTrue(ws.primaryTab === b, "a page not shown: the selection stays")
    effects.unload(b)
    XCTAssertTrue(ws.primaryTab === b, "an unload that isn't by hand keeps it")

    XCTAssertTrue(effects.undoStack.isEmpty, "no pane changed: no Undo")
    actions.unloadByHand([b])
    XCTAssertNil(ws.primaryTab)
    XCTAssertTrue(effects.unloaded.last === b)
    XCTAssertTrue(b.workspace === ws, "it stays in the list")
    XCTAssertEqual(effects.performUndo(), "Page freed")
    XCTAssertTrue(ws.primaryTab === b, "Undo: back in its pane")
    XCTAssertFalse(actions.unloadByHand([b], undoable: false), "Task Manager's: no Undo")
    XCTAssertTrue(effects.undoStack.isEmpty)

    let other = Fixture.workspace("O", in: library)
    actions.goToWorkspace(other)
    actions.goToWorkspace(ws)
    XCTAssertNil(ws.primaryTab, "back: nothing selected, nothing loads")
    XCTAssertNil(ws.secondaryTab)

    // "When switching workspaces: New page": the switch lands on a New Page, and its Esc goes back to no page.
    actions.preferences.workspaceSwitchLanding = .newPage
    actions.goToWorkspace(other)
    actions.goToWorkspace(ws)
    let landed = try XCTUnwrap(ws.primaryTab)
    XCTAssertTrue(landed.isFreshNewPage)
    actions.discardNewPage(landed)
    XCTAssertNil(ws.primaryTab, "Esc: no page again, not the first of the list")
    _ = a
  }

  /// A loose Side page beside it: the main page goes and Side keeps the keys; Side's page goes and Main has them.
  /// A pair's main page takes its attached Side page with it, and the pair's split screen closes.
  func testSplitScreenKeepsThePaneStillShowingAndAPairGoesTogether() {
    let a = page("a"), s = page("s", side: true)
    actions.setPrimary(a, in: ws)
    actions.setSecondary(s, in: ws)
    effects.setSplitScreen(open: true)
    actions.unloadByHand([a])
    XCTAssertNil(ws.primaryTab)
    XCTAssertTrue(ws.secondaryTab === s)
    XCTAssertEqual(ws.liveState.focusedOn, .secondary, "the keys go to the page still shown")

    actions.setPrimary(a, in: ws)
    ws.liveState.focusedOn = .secondary
    actions.unloadByHand([s])
    XCTAssertNil(ws.secondaryTab)
    XCTAssertTrue(ws.primaryTab === a)
    XCTAssertEqual(ws.liveState.focusedOn, .primary)

    let docs = page("docs"), notes = page("notes", side: true)
    XCTAssertTrue(actions.attach(notes, to: docs))
    actions.goToTab(docs)
    XCTAssertTrue(ws.secondaryTab === notes)
    actions.unloadByHand([docs])
    XCTAssertNil(ws.primaryTab)
    XCTAssertFalse(ws.secondaryTab === notes)
    XCTAssertTrue(effects.unloaded.contains { $0 === notes }, "its attached Side page unloads too")
    XCTAssertEqual(effects.splitScreenOpen, false)
    effects.performUndo()
    XCTAssertTrue(ws.primaryTab === docs, "Undo: the pair comes back together")
    XCTAssertTrue(ws.secondaryTab === notes)
    XCTAssertEqual(effects.splitScreenOpen, true)
  }

  /// Several pages freed at once are one Undo step: each goes back to the pane it left, the keys to the page that had
  /// them. A page closed since stays closed.
  func testUndoPutsASelectionBackInOneStepButNotAClosedPage() {
    let a = page("a"), s = page("s", side: true), c = page("c")
    actions.setPrimary(a, in: ws)
    actions.setSecondary(s, in: ws)
    effects.setSplitScreen(open: true)
    ws.liveState.focusedOn = .secondary
    actions.unloadByHand([a, s, c])
    XCTAssertNil(ws.primaryTab)
    XCTAssertNil(ws.secondaryTab)
    XCTAssertEqual(effects.undoStack.map(\.title), ["Pages freed"])
    effects.performUndo()
    XCTAssertTrue(ws.primaryTab === a)
    XCTAssertTrue(ws.secondaryTab === s)
    XCTAssertEqual(ws.liveState.focusedOn, .secondary, "the keys back on Side")
    XCTAssertTrue(effects.undoStack.isEmpty, "one step for them all")

    actions.unloadByHand([a])
    actions.removingTab(a, canUndo: false)
    effects.performUndo()
    XCTAssertNil(ws.primaryTab, "closed since: not back")
    XCTAssertNil(a.workspace)
  }

  /// A pinned page closed by the person (⌘W, D: `closesPinned`) is back at its pinned address, without the name and icon
  /// of the page it had gone to; Undo brings that page back. A plain Free, and a close that isn't the person's or has no
  /// Undo, leave it where it was.
  func testClosingAPinnedPageSendsItHomeAndUndoBringsItsPageBack() async {
    let home = URL(string: "https://chat.example/")!, away = URL(string: "https://chat.example/t/42")!
    let other = URL(string: "https://elsewhere.example/")!
    let a = page("a")
    a.url = home
    a.pinned = true
    a.pinnedURL = home
    func wander(to url: URL = away) {
      a.url = url
      a.title = "Room 42"
      a.faviconURL = url.appending(path: "favicon.ico")
      actions.goToTab(a)
    }

    wander()
    actions.unloadByHand([a])
    XCTAssertEqual(a.url, away, "Free only lets go of the page")
    wander()
    actions.removeTab(a, userInitiated: false)
    XCTAssertEqual(a.url, away, "the app's close")
    wander()
    actions.removeTab(a, byCommand: true)
    XCTAssertEqual(a.url, away, "a script's, `dew close`'s or an agent's")
    wander()
    await AgentInput.during(outsideAgent: false) { _ = actions.unloadByHand([a], closesPinned: true) }
    XCTAssertEqual(a.url, away, "a Done key an agent pressed")
    wander()
    actions.removeTab(a, canUndo: false)
    XCTAssertEqual(a.url, away, "nothing could bring its page back")

    wander()
    effects.lastTitles[home] = "Chat"
    XCTAssertTrue(actions.removeTab(a))
    XCTAssertEqual(a.url, home)
    XCTAssertEqual(a.titleForTabRow, "Chat", "the name its pinned page last had")
    XCTAssertEqual(a.faviconURL, away.appending(path: "favicon.ico"), "the same site: its icon stays")
    effects.performUndo()
    XCTAssertEqual(a.url, away, "Undo: the page it had gone to")
    XCTAssertEqual(a.titleForTabRow, "Room 42")
    XCTAssertTrue(ws.primaryTab === a)

    // Another site's page: its icon goes too, and with no name known the row shows the address. Not shown in a pane, it
    // still has its Undo.
    effects.lastTitles = [:]
    wander(to: other)
    actions.setPrimary(nil, in: ws)
    XCTAssertTrue(actions.removeTab(a), "an Undo step, as its page went")
    XCTAssertEqual(a.titleForTabRow, "chat.example")
    XCTAssertNil(a.faviconURL)
    effects.performUndo()
    XCTAssertEqual(a.url, other)
    XCTAssertEqual(a.faviconURL, other.appending(path: "favicon.ico"))

    // Opened again before the Undo: the page it's on now stays.
    actions.removeTab(a)
    a.liveState.hasBrowser = true
    effects.performUndo()
    XCTAssertEqual(a.url, home)
    a.liveState.hasBrowser = false

    // Pinned without the address's last slash (an imported pin): it's there already, and keeps its name.
    a.pinnedURL = URL(string: "https://chat.example")!
    a.title = "Chat"
    actions.removeTab(a)
    XCTAssertEqual(a.url, home)
    XCTAssertEqual(a.titleForTabRow, "Chat")
    a.pinnedURL = home

    // The person's own name stays all along; one a visit gave goes with its page and comes back with it.
    wander()
    actions.renameTab(a, as: "Mine")
    actions.removeTab(a)
    XCTAssertEqual(a.titleForTabRow, "Mine")
    effects.performUndo()
    XCTAssertEqual(a.titleForTabRow, "Mine")
    a.takeVisitName("Kept", for: away)
    actions.removeTab(a)
    XCTAssertEqual(a.titleForTabRow, "chat.example")
    effects.performUndo()
    XCTAssertEqual(a.titleForTabRow, "Kept")
    XCTAssertTrue(a.overriddenTitleFromVisit)
  }

  /// The open favorite closes onto nothing: the page under it isn't brought back.
  func testUnloadingTheOpenFavoriteShowsNoPage() throws {
    let a = page("a")
    actions.goToTab(a)
    let favorite = try XCTUnwrap(actions.addFavorite(url: URL(string: "https://fav.com")!))
    XCTAssertTrue(library.activeFavorite === favorite)
    actions.unloadByHand([favorite])
    XCTAssertNil(library.activeFavorite)
    XCTAssertNil(ws.primaryTab)
    XCTAssertTrue(effects.unloaded.contains { $0 === favorite })
    effects.performUndo()
    XCTAssertTrue(library.activeFavorite === favorite, "Undo: open again")
    XCTAssertTrue(ws.primaryTab === a, "over the page it was open over")

    // Open in another window: Undo opens it there again, not in the window in front.
    library.activeFavorite = nil
    let other = Fixture.workspace("O", in: library)
    effects.otherWindowsFavorites = [(favorite, other)]
    actions.unloadByHand([favorite])
    XCTAssertTrue(effects.otherWindowsFavorites.isEmpty)
    effects.performUndo()
    XCTAssertTrue(effects.otherWindowsFavorites.first?.favorite === favorite)
    XCTAssertTrue(effects.otherWindowsFavorites.first?.workspace === other)
    XCTAssertNil(library.activeFavorite)
  }

  /// ⌘T, then Esc, from nothing selected: nothing again, not the page used last. ↓ / ↑ go on from the unloaded page's
  /// place, not from the list's ends.
  func testNewPageAndArrowsFromNothingSelected() throws {
    let a = page("a"), b = page("b"), c = page("c")
    actions.goToTab(a)
    actions.goToTab(b)
    actions.unloadByHand([b])
    let newPage = try XCTUnwrap(actions.newPage(openCommandBar: false))
    actions.discardNewPage(newPage)
    XCTAssertNil(newPage.workspace)
    XCTAssertNil(ws.primaryTab, "back to nothing selected")

    actions.goToNextTab()
    XCTAssertTrue(ws.primaryTab === c, "↓ from b's place")
    actions.unloadByHand([c])
    actions.goToPreviousTab()
    XCTAssertTrue(ws.primaryTab === b, "↑ from c's place")

    // Side too: its page unloaded, a Side New Page given up goes back to Side's home, not to that page.
    let s = page("s", side: true)
    actions.setSecondary(s, in: ws)
    effects.setSplitScreen(open: true)
    actions.unloadByHand([s])
    let sideNew = try XCTUnwrap(actions.newPage(inSide: true, openCommandBar: false))
    actions.discardNewPage(sideNew)
    XCTAssertNil(ws.secondaryTab, "Side shows no page again")
  }
}
