import XCTest
@testable import DewCore

/// Free (unload) by hand (`BrowserActions.unloadByHand`): a shown page leaves its pane, so nothing makes it again and
/// no other page loads in its place; nothing selected stays that way across a switch, ⌘T and Esc, while ↓ / ↑ go on from
/// the unloaded page's place.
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
    let preferences = Preferences(defaults: UserDefaults(suiteName: "unload-\(UUID())")!)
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

    actions.unloadByHand([b])
    XCTAssertNil(ws.primaryTab)
    XCTAssertTrue(effects.unloaded.last === b)
    XCTAssertTrue(b.workspace === ws, "it stays in the list")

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
