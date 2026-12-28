import AppKit
import GRDB
import XCTest
@testable import DewCore

/// Favorites: making one moves a page out of its workspace, unfavoriting puts it at the bottom of
/// the current one, one live page for every shared-profile workspace, shown in the main pane until the user goes to a
/// page or another workspace.
@MainActor
final class FavoriteActionsTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var other: Workspace!
  private var actions: BrowserActions!
  private var effects: RecordingEffects!

  override func setUp() async throws {
    library = Fixture.library()
    ws = Fixture.workspace("W", in: library)
    other = Fixture.workspace("O", in: library)
    library.currentWorkspace = ws
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("applets-"))!), effects: effects)
  }

  @discardableResult
  private func tab(_ n: String, in workspace: Workspace? = nil, parent: BrowserTab? = nil) -> BrowserTab {
    Fixture.tab("https://\(n).com", title: n, in: workspace ?? ws, parent: parent)
  }

  func testFavoritingTheShownPageMovesItOutAndKeepsItOnScreenAsTheOpenFavorite() {
    let a = tab("a"), b = tab("b"), c = tab("c")
    actions.goToTab(b)
    XCTAssertTrue(actions.makeFavorite(b))
    XCTAssertEqual(ws.tabs.map(\.title), ["a", "c"], "the page left its workspace")
    XCTAssertNil(b.workspace)
    XCTAssertTrue(b.isFavorite)
    XCTAssertEqual(library.favorites(in: .shared), [b])
    XCTAssertEqual(b.favoriteOrigin, FavoriteOrigin(workspaceID: ws.id, previousTabID: a.id), "where it was")
    XCTAssertTrue(library.activeFavorite === b, "the page on screen stays on screen, now as the applet")
    XCTAssertTrue(ws.primaryTab === c, "the workspace's page underneath is the next one")
    XCTAssertFalse(c.isActiveInTabList, "pseudo-active while the applet is shown")
    XCTAssertTrue(c.isPrimary)
  }

  func testFavoritingAPageInTheBackgroundDoesNotOpenIt() {
    let a = tab("a"), b = tab("b")
    actions.goToTab(a)
    XCTAssertTrue(actions.makeFavorite(b))
    XCTAssertNil(library.activeFavorite)
    XCTAssertTrue(ws.primaryTab === a)
    XCTAssertTrue(a.isActiveInTabList)
  }

  /// A favorite keeps the address it was made at (its home): its page going elsewhere (a link, a sign-in, an app its
  /// portal opened) doesn't move it, and "Back to pinned URL" takes it back. A pinned page keeps its own; one taken
  /// out of Favorites lets go of the favorite's.
  func testAFavoriteKeepsTheAddressItWasMadeAtAndGoesBackThere() {
    let b = tab("b")
    XCTAssertTrue(actions.makeFavorite(b))
    XCTAssertEqual(b.pinnedURL?.absoluteString, "https://b.com", "its home: where it was made a favorite")
    XCTAssertFalse(b.canGoBackToPinnedURL, "at home")
    b.url = URL(string: "https://b.com#inbox")
    XCTAssertFalse(b.canGoBackToPinnedURL, "a place on the same page is still home")
    b.url = URL(string: "https://crm.example/home")
    XCTAssertTrue(b.canGoBackToPinnedURL)
    XCTAssertEqual(b.pinnedURL?.absoluteString, "https://b.com", "its page leaving doesn't move its home")
    XCTAssertEqual(actions.resetToPinnedURL(b)?.absoluteString, "https://b.com")
    XCTAssertEqual(b.url?.absoluteString, "https://b.com")

    let added = actions.addFavorite(url: URL(string: "https://sso.example/apps")!, open: false)
    XCTAssertEqual(added?.pinnedURL?.absoluteString, "https://sso.example/apps", "a new favorite: its address")

    let p = tab("p")
    p.pinned = true
    p.pinnedURL = URL(string: "https://p.com/home")
    p.url = URL(string: "https://p.com/elsewhere")
    XCTAssertTrue(actions.makeFavorite(p))
    XCTAssertEqual(p.pinnedURL?.absoluteString, "https://p.com/home", "a pinned page keeps its own")

    b.url = URL(string: "https://crm.example/home")
    // Its lock (the pin commands reach the open favorite) doesn't move its home, either way.
    actions.togglePin(b)
    XCTAssertTrue(b.pinned)
    XCTAssertEqual(b.pinnedURL?.absoluteString, "https://b.com", "pinned away from home: its home stays")
    actions.togglePin(b)
    XCTAssertFalse(b.pinned)
    XCTAssertEqual(b.pinnedURL?.absoluteString, "https://b.com", "unpinned: its home stays")
    XCTAssertTrue(b.canGoBackToPinnedURL)
    actions.unfavorite(b)
    XCTAssertNil(b.pinnedURL, "a page again, not pinned: no home")
    XCTAssertFalse(b.canGoBackToPinnedURL)
    actions.unfavorite(p)
    XCTAssertEqual(p.pinnedURL?.absoluteString, "https://p.com/home", "a pinned page keeps its pin's")
    // Out of Favorites another way (an Undo puts it back in a list): no home either.
    XCTAssertTrue(actions.makeFavorite(b))
    ws.insertIntoTabs(b, at: 0)
    XCTAssertFalse(b.isFavorite)
    XCTAssertNil(b.pinnedURL)
  }

  /// A click on the open favorite's tile after its page left home takes it home; from another page it only shows it,
  /// where its page is.
  func testClickingTheOpenFavoriteAwayFromHomeTakesItHomeAndFromElsewhereShowsItWhereItIs() {
    let a = tab("a"), b = tab("b")
    actions.goToTab(b)
    XCTAssertTrue(actions.makeFavorite(b))
    b.liveState.hasBrowser = true
    XCTAssertTrue(library.activeFavorite === b)
    XCTAssertNil(actions.clickFavorite(b, goesHome: actions.clickGoesHome(b)), "at home: nothing to do")
    b.url = URL(string: "https://crm.example/home")
    actions.goToTab(a)
    XCTAssertNil(library.activeFavorite)
    XCTAssertFalse(actions.clickGoesHome(b), "from another page: not on it")
    XCTAssertNil(actions.clickFavorite(b, goesHome: actions.clickGoesHome(b)), "from another page: it shows")
    XCTAssertTrue(library.activeFavorite === b)
    XCTAssertEqual(b.url?.absoluteString, "https://crm.example/home", "where its page is")
    // Read at the press: a double-click's second click, or a click with a key held, on it only shows it.
    XCTAssertFalse(actions.clickGoesHome(b, clickCount: 2))
    XCTAssertFalse(actions.clickGoesHome(b, plain: false))
    XCTAssertNil(actions.clickFavorite(b, goesHome: false))
    XCTAssertEqual(b.url?.absoluteString, "https://crm.example/home")
    XCTAssertTrue(actions.clickGoesHome(b))
    XCTAssertEqual(actions.clickFavorite(b, goesHome: actions.clickGoesHome(b))?.absoluteString, "https://b.com", "on it: home")
    XCTAssertEqual(b.url?.absoluteString, "https://b.com")
    XCTAssertTrue(library.activeFavorite === b)
  }

  /// Free on a favorite whose page left home: it's at its home again, without the other page's name and icon; one at home
  /// keeps its own.
  func testFreeingAFavoriteSendsItHomeWithoutTheOtherPagesNameAndIcon() {
    let b = tab("b"), c = tab("c")
    XCTAssertTrue(actions.makeFavorite(b))
    XCTAssertTrue(actions.makeFavorite(c))
    b.url = URL(string: "https://crm.example/home")
    b.title = "CRM"
    b.faviconURL = URL(string: "https://crm.example/favicon.ico")
    b.liveState.faviconImage = NSImage(size: NSSize(width: 16, height: 16))
    c.faviconURL = URL(string: "https://c.com/favicon.ico")
    actions.unloadByHand([b, c])
    XCTAssertEqual(effects.unloaded.map(\.id), [b.id, c.id])
    XCTAssertEqual(b.url?.absoluteString, "https://b.com", "it opens at home next time")
    XCTAssertNil(b.title)
    XCTAssertNil(b.faviconURL)
    XCTAssertNil(b.liveState.faviconImage)
    XCTAssertEqual(c.title, "c", "at home: its own name stays")
    XCTAssertEqual(c.faviconURL?.absoluteString, "https://c.com/favicon.ico")
  }

  func testFavoritingAParentOutdentsItsSubpagesInPlace() {
    let a = tab("a"), a1 = tab("a1", parent: a), a2 = tab("a2", parent: a), b = tab("b")
    XCTAssertTrue(actions.makeFavorite(a))
    XCTAssertEqual(ws.tabs.map(\.title), ["a1", "a2", "b"])
    XCTAssertNil(a1.parent)
    XCTAssertNil(a2.parent)
    XCTAssertTrue(a.children.isEmpty)
    _ = b
  }

  func testOnlyRealPagesCanBeFavoritesUpToSixPerSetAndNoneInPrivateWorkspaces() {
    let incognito = Fixture.workspace("Private", in: library)
    incognito.isPrivate = true
    XCTAssertFalse(actions.canMakeFavorite(tab("p", in: incognito)), "private")
    XCTAssertFalse(actions.showsFavorites(in: incognito))
    XCTAssertTrue(actions.showsFavorites(in: ws))
    let newPage = actions.createTab(in: ws, url: BrowserTab.newPageURL)!
    XCTAssertFalse(actions.canMakeFavorite(newPage), "New Page")
    for i in 0..<6 { XCTAssertTrue(actions.makeFavorite(tab("p\(i)"))) }
    XCTAssertEqual(actions.favoritePlacesLeft, 0)
    let seventh = tab("seventh")
    XCTAssertFalse(actions.canMakeFavorite(seventh), "full")
    XCTAssertFalse(actions.makeFavorite(seventh))
    XCTAssertNil(actions.addFavorite(url: URL(string: "https://x.com")!))
    XCTAssertEqual(library.favorites(in: .shared).count, 6)
    let separate = Fixture.workspace("Separate", in: library)
    separate.profileID = separate.id
    XCTAssertTrue(actions.canMakeFavorite(tab("s", in: separate)), "a workspace with its own profile has its own six places")
    XCTAssertEqual(actions.favoritePlacesLeft(in: separate), 6)
    // More "Favorite rows": room for three more in every set, and Go to favorite's keys follow (⌥7–⌥9).
    let shortcuts = ShortcutStore(settings: CommandSettingsStore(persistence: InMemorySettingsPersistence()),
                                  remappableOrder: CommandRegistry.standard.remappableOrder)
    actions.shortcuts = shortcuts
    XCTAssertEqual(shortcuts.favoritePlaces, 6)
    actions.preferences.favoriteRows = 3
    XCTAssertEqual(actions.favoritePlacesLeft, 3)
    XCTAssertEqual(shortcuts.shortcuts(for: .goToFavorite(8)), [Shortcut("9", .option)])
    XCTAssertTrue(actions.makeFavorite(seventh))
    XCTAssertNotNil(actions.addFavorite(url: URL(string: "https://x.com")!, open: false))
    XCTAssertEqual(actions.favoritePlacesLeft(in: separate), 9)
    // Fewer again: the eight stay, and nothing more fits until there are fewer than six.
    actions.preferences.favoriteRows = 2
    XCTAssertEqual(library.favorites(in: .shared).count, 8)
    XCTAssertEqual(actions.favoritePlacesLeft, 0)
    XCTAssertFalse(actions.canMakeFavorite(tab("ninth")))
    XCTAssertNil(actions.addFavorite(url: URL(string: "https://y.com")!))
  }

  func testAWorkspaceWithItsOwnProfileHasItsOwnSet() {
    let shared = actions.addFavorite(url: URL(string: "https://linear.app")!, open: false)!
    let separate = Fixture.workspace("Separate", in: library)
    separate.profileID = separate.id
    let mine = tab("mine", in: separate)
    XCTAssertTrue(actions.makeFavorite(mine))
    XCTAssertEqual(mine.favoriteScope, .profile(separate.id))
    XCTAssertEqual(library.favorites(for: separate), [mine])
    XCTAssertEqual(library.favorites(for: ws), [shared], "the shared set doesn't have it")
    XCTAssertEqual(library.favorites(for: other), [shared], "every shared-profile workspace has the shared set")
    // Opened from a workspace that doesn't show its set (a notification click): it goes to one that does.
    actions.goToFavorite(mine)
    XCTAssertTrue(library.currentWorkspace === separate)
    XCTAssertTrue(library.activeFavorite === mine)
    actions.goToFavorite(shared)
    XCTAssertEqual(library.currentWorkspace?.favoriteScope, .shared)
    XCTAssertTrue(library.activeFavorite === shared)
    // Its own profile off: the shared set; the own set is kept for when it's on again.
    actions.goToWorkspace(separate)
    actions.goToFavorite(mine)
    actions.editWorkspace(separate, ownProfile: false)
    XCTAssertNil(library.activeFavorite, "its own applet closes")
    XCTAssertEqual(library.favorites(for: separate), [shared])
    XCTAssertEqual(library.favorites(in: .profile(separate.id)), [mine])
    actions.editWorkspace(separate, ownProfile: true)
    XCTAssertEqual(library.favorites(for: separate), [mine])
  }

  func testPickingAnAppThatIsOpenPinsThatPageOutOfTheList() {
    let gh1 = Fixture.tab("https://github.com/dewbrowser/old", title: "old", in: ws)
    let gh2 = Fixture.tab("https://github.com/dewbrowser", title: "recent", in: ws)
    let other = tab("other")
    gh1.lastAccessed = Date().addingTimeInterval(-600)
    gh2.lastAccessed = Date().addingTimeInterval(-60)
    actions.goToTab(other)
    let github = FavoritePicker.sections(query: "github", history: [], favoriteURLs: []).first!.choices.first { $0.name == "GitHub" }!
    let favorite = actions.addFavorite(github)
    XCTAssertTrue(favorite === gh2, "the most recently used GitHub page")
    XCTAssertTrue(gh2.isFavorite)
    XCTAssertEqual(ws.tabs.map(\.title), ["old", "other"], "out of the list: no duplicate")
    XCTAssertTrue(library.activeFavorite === gh2, "and opened")
    // Nothing open for it: a new favorite.
    let figma = FavoritePicker.sections(query: "figma", history: [], favoriteURLs: []).first!.choices.first { $0.name == "Figma" }!
    let new = actions.addFavorite(figma)!
    XCTAssertEqual(new.url?.host(), "www.figma.com")
    XCTAssertNil(new.favoriteOrigin)
    XCTAssertEqual(ws.tabs.count, 2)
  }

  func testUnpinningSlackClearsItsRecordAndPickingItAgainReusesTheWorkspacePage() {
    let slack = Fixture.tab("https://example-team.slack.com/messages/general", title: "Slack", in: ws)
    XCTAssertTrue(actions.makeFavorite(slack))
    actions.unfavorite(slack)
    XCTAssertTrue(library.allFavorites.isEmpty)
    XCTAssertNil(slack.favoriteScope)
    XCTAssertTrue(slack.workspace === ws)
    let choice = FavoritePicker.sections(query: "slack", history: [],
                                      favoriteURLs: library.favorites(for: ws).compactMap(\.url)).last!.choices.first!
    XCTAssertFalse(choice.isFavorite)
    XCTAssertTrue(actions.addFavorite(choice) === slack)
    XCTAssertEqual(library.allFavorites, [slack])
    XCTAssertFalse(ws.tabs.contains(slack), "the existing Slack page moved, rather than opening a duplicate")
  }

  func testUnpinningPutsAPinnedPageBackWhereItWas() {
    let a = tab("a"), b = tab("b"), c = tab("c")
    let c1 = tab("c1", parent: c)
    let d = tab("d")
    func order() -> [String] { ws.tabs.map { ($0.parent == nil ? "" : "↳") + ($0.title ?? "") } }

    XCTAssertTrue(actions.makeFavorite(b))
    actions.unfavorite(b)
    XCTAssertEqual(order(), ["a", "b", "c", "↳c1", "d"], "after the page it followed")

    XCTAssertTrue(actions.makeFavorite(c))
    XCTAssertEqual(order(), ["a", "b", "c1", "d"], "its subpage stays, outdented")
    actions.unfavorite(c)
    XCTAssertEqual(order(), ["a", "b", "c", "c1", "d"])

    XCTAssertTrue(actions.makeFavorite(a))
    actions.unfavorite(a)
    XCTAssertEqual(order(), ["a", "b", "c", "c1", "d"], "it was first")

    XCTAssertTrue(actions.makeFavorite(d))       // follows c1
    ws.removeFromTabs(c1)
    actions.unfavorite(d)
    XCTAssertEqual(order(), ["a", "b", "c", "d"], "the page it followed is gone: the bottom")

    XCTAssertTrue(actions.makeFavorite(b))       // follows a
    actions.goToWorkspace(other)
    actions.unfavorite(b)
    XCTAssertTrue(b.workspace === ws, "back to its own workspace, even when unpinned from another")
    XCTAssertEqual(order(), ["a", "b", "c", "d"])
    XCTAssertEqual(effects.toasts.last?.title, "Back in W")
  }

  private func order(_ workspace: Workspace? = nil) -> [String] {
    (workspace ?? ws).tabs.map { ($0.parent == nil ? "" : "↳") + ($0.title ?? "") }
  }

  func testUnpinningASubpagePutsItBackUnderItsParent() {
    let a = tab("a"), b = tab("b")
    let b1 = tab("b1", parent: b), b2 = tab("b2", parent: b), b3 = tab("b3", parent: b)
    let c = tab("c")

    XCTAssertTrue(actions.makeFavorite(b2))
    XCTAssertEqual(b2.favoriteOrigin, FavoriteOrigin(workspaceID: ws.id, previousTabID: a.id, parentTabID: b.id, previousSiblingID: b1.id))
    XCTAssertEqual(order(), ["a", "b", "↳b1", "↳b3", "c"])
    actions.unfavorite(b2)
    XCTAssertEqual(order(), ["a", "b", "↳b1", "↳b2", "↳b3", "c"], "a subpage again, after the subpage it followed")
    XCTAssertTrue(b2.parent === b)

    XCTAssertTrue(actions.makeFavorite(b1))
    actions.unfavorite(b1)
    XCTAssertEqual(order(), ["a", "b", "↳b1", "↳b2", "↳b3", "c"], "it was the first")

    XCTAssertTrue(actions.makeFavorite(b3))
    actions.unfavorite(b3)
    XCTAssertEqual(order(), ["a", "b", "↳b1", "↳b2", "↳b3", "c"], "it was the last")

    XCTAssertTrue(actions.makeFavorite(b2))
    actions.moveTab(b, relativeTo: c, isAbove: false)
    XCTAssertEqual(order(), ["a", "c", "b", "↳b1", "↳b3"])
    actions.unfavorite(b2)
    XCTAssertEqual(order(), ["a", "c", "b", "↳b1", "↳b2", "↳b3"], "its parent moved: it follows it")

    XCTAssertTrue(actions.makeFavorite(b2))
    actions.removeTab(b1)
    actions.unfavorite(b2)
    XCTAssertEqual(order(), ["a", "c", "b", "↳b3", "↳b2"], "the subpage it followed is gone: the last")
  }

  func testUnpinningTheOpenSubpageShowsItUnderItsParent() {
    let a = tab("a")
    let a1 = tab("a1", parent: a)
    tab("a2", parent: a)
    tab("b")
    actions.goToTab(a1)
    XCTAssertTrue(actions.makeFavorite(a1))
    XCTAssertTrue(library.activeFavorite === a1)
    actions.toggleCollapse(a)
    XCTAssertTrue(a.collapseChildren)
    actions.unfavorite(a1)
    XCTAssertEqual(order(), ["a", "↳a1", "↳a2", "b"])
    XCTAssertNil(library.activeFavorite)
    XCTAssertTrue(ws.primaryTab === a1, "still on screen, now as the main page")
    XCTAssertTrue(a1.isActiveInTabList)
    XCTAssertFalse(a.collapseChildren, "its collapsed parent opens to show it")
  }

  func testUnpinningASubpageWhoseParentBecameASubpageGoesUnderTheNewParent() {
    let a = tab("a"), b = tab("b")
    let b1 = tab("b1", parent: b), b2 = tab("b2", parent: b)
    tab("c")
    XCTAssertTrue(actions.makeFavorite(b1))
    actions.makeSubtab(b)   // b and its subpages go under a (one level of subpages)
    XCTAssertEqual(order(), ["a", "↳b", "↳b2", "c"])
    actions.unfavorite(b1)
    XCTAssertEqual(order(), ["a", "↳b", "↳b1", "↳b2", "c"], "right after its old parent, where it was")
    XCTAssertTrue(b1.parent === a)

    XCTAssertTrue(actions.makeFavorite(b2))
    actions.unfavorite(b2)
    XCTAssertEqual(order(), ["a", "↳b", "↳b1", "↳b2", "c"])
    XCTAssertTrue(b2.parent === a)
  }

  func testUnpinningASubpageWhoseParentBecameASubpageAndWhosePreviousSubpageIsGoneGoesAfterItsOldParent() {
    let a = tab("a")
    tab("a1", parent: a)
    let b = tab("b")
    let b1 = tab("b1", parent: b), b2 = tab("b2", parent: b)
    tab("b3", parent: b)
    tab("c")
    XCTAssertTrue(actions.makeFavorite(b2))   // follows b1
    actions.removeTab(b1)
    actions.makeSubtab(b)                   // b and b3 go under a
    XCTAssertEqual(order(), ["a", "↳a1", "↳b", "↳b3", "c"])
    actions.unfavorite(b2)
    XCTAssertEqual(order(), ["a", "↳a1", "↳b", "↳b2", "↳b3", "c"], "with its old family, not after all of a's subpages")
  }

  func testUnpinningASubpageOfASidePageGoesBackToTheSideList() {
    let a = tab("a"), s = tab("s")
    let s1 = tab("s1", parent: s)
    actions.goToTab(a)
    actions.toggleTabInSideView(s)
    XCTAssertTrue(s1.displayInSideView, "the subpage went with it")
    XCTAssertTrue(actions.makeFavorite(s1))
    XCTAssertFalse(s1.displayInSideView)
    actions.unfavorite(s1)
    XCTAssertTrue(s1.parent === s)
    XCTAssertTrue(s1.displayInSideView, "in its parent's list")
    XCTAssertEqual(ws.secondaryTabs, [s, s1])
    XCTAssertTrue(ws.primaryTab === a, "a side page never becomes the main page")

    // Open when notFavorites: it shows in the right panel.
    actions.goToTab(a)
    XCTAssertTrue(actions.makeFavorite(s1))
    actions.goToFavorite(s1)
    actions.unfavorite(s1)
    XCTAssertNil(library.activeFavorite)
    XCTAssertTrue(ws.secondaryTab === s1)
    XCTAssertTrue(ws.primaryTab === a)
    XCTAssertEqual(ws.liveState.focusedOn, .secondary)
    XCTAssertEqual(effects.splitScreenOpen, true)
  }

  func testUnpinningASubpageWhoseParentMovedToAnotherWorkspaceGoesThere() {
    tab("a")
    let b = tab("b")
    let b1 = tab("b1", parent: b)
    tab("b2", parent: b)
    tab("o", in: other)
    XCTAssertTrue(actions.makeFavorite(b1))
    actions.moveTab(b, to: other)
    actions.unfavorite(b1)
    XCTAssertTrue(b1.workspace === other)
    XCTAssertEqual(order(other), ["o", "b", "↳b1", "↳b2"])
    XCTAssertEqual(effects.toasts.last?.title, "Back in O")
  }

  func testUnpinningASubpageWhoseParentIsGoneLeavesItWhereItWasAsAPage() {
    tab("a")
    let b = tab("b")
    let b1 = tab("b1", parent: b), b2 = tab("b2", parent: b)
    tab("c")

    // Its parent was made a favorite too (its other subpages outdented in place): after the subpage it followed.
    XCTAssertTrue(actions.makeFavorite(b2))
    XCTAssertTrue(actions.makeFavorite(b))
    XCTAssertEqual(order(), ["a", "b1", "c"])
    actions.unfavorite(b2)
    XCTAssertEqual(order(), ["a", "b1", "b2", "c"])
    XCTAssertNil(b2.parent)
    actions.unfavorite(b)
    actions.makeSubtab(b1)
    actions.makeSubtab(b2)
    XCTAssertEqual(order(), ["a", "b", "↳b1", "↳b2", "c"])

    // Its parent was closed (with its other subpages): where the family was.
    XCTAssertTrue(actions.makeFavorite(b2))
    actions.removeTab(b)
    XCTAssertEqual(order(), ["a", "c"])
    actions.unfavorite(b2)
    XCTAssertEqual(order(), ["a", "b2", "c"])
    XCTAssertNil(b2.parent)

    // The family was first.
    let d = tab("d")
    let d1 = tab("d1", parent: d)
    actions.moveTab(d, to: 0)
    actions.moveTab(d1, to: 1)
    XCTAssertEqual(order(), ["d", "↳d1", "a", "b2", "c"])
    XCTAssertTrue(actions.makeFavorite(d1))
    actions.removeTab(d)
    actions.unfavorite(d1)
    XCTAssertEqual(order(), ["d1", "a", "b2", "c"])
  }

  func testUnpinningAPinnedPageFromItsWorkspaceRestoresItsPlace() {
    let a = tab("a"), b = tab("b")
    tab("c")
    XCTAssertTrue(actions.makeFavorite(a))
    actions.goToTab(b)
    actions.unfavorite(a)
    XCTAssertFalse(a.isFavorite)
    XCTAssertTrue(a.workspace === ws)
    XCTAssertEqual(ws.tabs.map(\.title), ["a", "b", "c"], "back where it was (first)")
    XCTAssertTrue(ws.primaryTab === b, "a background applet doesn't take the main pane")
    XCTAssertTrue(library.allFavorites.isEmpty)
  }

  func testUnfavoritingTheOpenFavoriteKeepsItOnScreenAsTheMainPage() {
    tab("a")
    let slack = actions.addFavorite(url: URL(string: "https://app.slack.com/client")!, title: "Slack")!
    XCTAssertTrue(library.activeFavorite === slack, "a picked app opens at once")
    actions.unfavorite(slack)
    XCTAssertNil(library.activeFavorite)
    XCTAssertTrue(ws.primaryTab === slack)
    XCTAssertTrue(slack.isActiveInTabList)
    XCTAssertEqual(ws.tabs.last, slack)
  }

  func testGoingToAPageOrAnotherWorkspaceClosesTheOpenFavorite() {
    let a = tab("a"), b = tab("b")
    tab("o", in: other)
    actions.goToTab(a)
    let favorite = actions.addFavorite(url: URL(string: "https://linear.app")!)!

    XCTAssertTrue(library.activeFavorite === favorite)
    actions.goToTab(a)
    XCTAssertNil(library.activeFavorite, "clicking the (pseudo-active) page underneath")
    XCTAssertTrue(a.isActiveInTabList)

    actions.goToFavorite(favorite)
    actions.goToTab(b)
    XCTAssertNil(library.activeFavorite, "another page")
    XCTAssertTrue(ws.primaryTab === b)

    actions.goToFavorite(favorite)
    actions.goToNextTab()
    XCTAssertNil(library.activeFavorite, "↓")

    actions.goToFavorite(favorite)
    actions.newPage(openCommandBar: false)
    XCTAssertNil(library.activeFavorite, "⌘T")

    actions.goToFavorite(favorite)
    actions.createTab(in: ws, url: URL(string: "https://new.com")!, switchToTab: true)
    XCTAssertNil(library.activeFavorite, "a new page switched to")

    actions.goToFavorite(favorite)
    actions.goToWorkspace(other)
    XCTAssertNil(library.activeFavorite, "another workspace")
    XCTAssertTrue(favorite.isFavorite, "still pinned")
  }

  /// ⌘T from a favorite, then Esc: the favorite is open again over the page it was over, not a page of the list.
  func testAnUnusedNewPageGoesBackToTheFavoriteItWasOpenedFrom() {
    tab("a"); let b = tab("b")
    let favorite = actions.addFavorite(url: URL(string: "https://linear.app")!, open: false)!
    actions.goToTab(b)
    actions.goToFavorite(favorite)
    let fresh = actions.newPage(openCommandBar: false)!
    XCTAssertNil(library.activeFavorite)
    actions.removeTab(fresh, userInitiated: false, canUndo: false)
    XCTAssertTrue(library.activeFavorite === favorite)
    XCTAssertTrue(ws.primaryTab === b, "the page under it is the one that was there")

    // Unpinned meanwhile: the page that was under it.
    let again = actions.newPage(openCommandBar: false)!
    XCTAssertNil(library.activeFavorite)
    actions.unfavorite(favorite)
    actions.removeTab(again, userInitiated: false, canUndo: false)
    XCTAssertNil(library.activeFavorite)
    XCTAssertTrue(ws.primaryTab === b)
  }

  /// A workspace with no pages: the favorite alone is where ⌘T came from.
  func testAnUnusedNewPageGoesBackToTheFavoriteOfAWorkspaceWithoutPages() {
    let favorite = actions.addFavorite(url: URL(string: "https://linear.app")!, open: true)!
    XCTAssertTrue(library.activeFavorite === favorite)
    let fresh = actions.newPage(openCommandBar: false)!
    XCTAssertNil(library.activeFavorite)
    actions.discardNewPage(fresh)
    XCTAssertTrue(library.activeFavorite === favorite)
    XCTAssertNil(ws.primaryTab)
    XCTAssertTrue(ws.tabs.isEmpty)
  }

  /// From a page, the favorite seen earlier doesn't come back.
  func testAnUnusedNewPageOpenedFromAPageDoesNotOpenAFavorite() {
    let a = tab("a")
    let favorite = actions.addFavorite(url: URL(string: "https://linear.app")!, open: false)!
    actions.goToFavorite(favorite)
    actions.goToTab(a)
    let fresh = actions.newPage(openCommandBar: false)!
    actions.removeTab(fresh, userInitiated: false, canUndo: false)
    XCTAssertNil(library.activeFavorite)
    XCTAssertTrue(ws.primaryTab === a)
  }

  func testGoingToAFavoriteThroughGoToTabOpensIt() {
    tab("a")
    let favorite = actions.addFavorite(url: URL(string: "https://linear.app")!, open: false)!
    XCTAssertNil(library.activeFavorite)
    actions.goToTab(favorite)
    XCTAssertTrue(library.activeFavorite === favorite)
    XCTAssertTrue(effects.activated.last === favorite)
  }

  /// "When closing a page: Last visited page" counts the favorites shown in the main pane: closing a page goes back to
  /// the favorite that was on screen before it, over the workspace's own page, and not to one shown longer ago.
  func testClosingAPageGoesBackToTheFavoriteShownBeforeItWithLastVisited() {
    let first = tab("first"), a = tab("a")
    let favorite = actions.addFavorite(url: URL(string: "https://f.com")!, open: false)!
    let second = actions.addFavorite(url: URL(string: "https://g.com")!, open: false)!
    func visit(_ page: BrowserTab) { actions.goToTab(page) }
    /// A new page of its own, shown.
    func open(_ name: String) -> BrowserTab {
      let page = tab(name)
      visit(page)
      return page
    }
    func close(_ page: BrowserTab, shows favorite: BrowserTab?, over under: BrowserTab?, _ why: String, line: UInt = #line) {
      XCTAssertEqual(actions.pageAfterClosing(page)?.title, (favorite ?? under)?.title, "\(why): loaded ahead", line: line)
      actions.removeTab(page)
      XCTAssertEqual(library.activeFavorite?.url, favorite?.url, why, line: line)
      XCTAssertEqual(ws.primaryTab?.title, under?.title, "\(why): the workspace's page", line: line)
    }

    visit(first); visit(a); visit(favorite)
    close(open("next"), shows: nil, over: a, "by default the list decides")

    actions.preferences.pageAfterClosing = .lastVisited
    visit(first); visit(a); visit(favorite)
    let kept = open("kept")
    close(kept, shows: favorite, over: a, "the favorite it was opened from")
    effects.performUndo()
    XCTAssertNil(library.activeFavorite, "Undo: the page is on screen again")
    XCTAssertTrue(ws.primaryTab === kept)
    close(kept, shows: favorite, over: a, "and closing it again goes back again")

    visit(second); visit(favorite)
    close(open("two-favorites"), shows: favorite, over: a, "the last of two favorites")
    visit(a)
    close(open("after-page"), shows: nil, over: a, "the page under the favorite, gone back to since, is the last visited")
    visit(favorite)
    actions.leaveFavorite()
    close(open("after-leaving"), shows: nil, over: a, "the same when the favorite was closed onto it")

    visit(favorite)
    let behind = open("behind")
    visit(second)
    actions.removeTab(behind)
    XCTAssertTrue(library.activeFavorite === second, "a page closed under an open favorite leaves the favorite open")
    close(open("over-it"), shows: second, over: a, "which is still the last visited, not the page put under it")

    visit(favorite)
    let otherWindow = open("other-window")
    effects.otherWindowsFavorites = [(favorite, other)]
    actions.removeTab(otherWindow)
    XCTAssertFalse(library.activeFavorite === favorite, "never taken from another window that shows it now")
    effects.otherWindowsFavorites = []

    // One set in every workspace on the profile: seen in one, it isn't what another was on before.
    visit(favorite)
    let elsewhere = tab("elsewhere", in: other)
    other.primaryTab = elsewhere
    actions.goToWorkspace(other)
    let there = tab("there", in: other)
    visit(there)
    actions.removeTab(there)
    XCTAssertNil(library.activeFavorite, "the workspace's own page was on screen since")
    XCTAssertTrue(other.primaryTab === elsewhere)
    // A page of a workspace the window doesn't show changes nothing on screen.
    visit(favorite)
    let hidden = tab("hidden")
    ws.primaryTab = hidden
    actions.goToTab(elsewhere)
    actions.removeTab(hidden)
    XCTAssertNil(library.activeFavorite)
    XCTAssertTrue(library.currentWorkspace === other)
  }

  /// A profile's workspaces show one set of favorites: closing a page goes back to the favorite shown in its own
  /// workspace, never to one only seen in another since. A page gone to from another workspace, closed, goes back there.
  func testClosingAPageGoesBackOnlyToAFavoriteShownInThatWorkspace() {
    actions.preferences.pageAfterClosing = .lastVisited
    let a = tab("a"), older = tab("older", in: other), shown = tab("shown", in: other)
    let favorite = actions.addFavorite(url: URL(string: "https://f.com")!, open: false)!
    actions.goToTab(older)
    actions.goToTab(shown)
    actions.goToTab(a)
    actions.goToFavorite(favorite)
    actions.goToWorkspace(other)
    XCTAssertTrue(actions.pageAfterClosing(shown) === older, "loaded ahead")
    actions.removeTab(shown)
    XCTAssertNil(library.activeFavorite, "never on screen in this workspace")
    XCTAssertTrue(other.primaryTab === older)

    // Seen here, then a page, then seen again only over there: the page is the last visited here.
    actions.goToWorkspace(ws)
    let b = tab("b"), c = tab("c")
    actions.goToFavorite(favorite)
    actions.goToTab(b)
    actions.goToTab(c)
    actions.goToWorkspace(other)
    actions.goToFavorite(favorite)
    actions.goToWorkspace(ws)
    actions.removeTab(c)
    XCTAssertNil(library.activeFavorite, "a page was visited here since")
    XCTAssertTrue(ws.primaryTab === b)

    // From the favorite to a page of the other workspace (a link rule, Lazy Search), closed: back where they were.
    actions.goToFavorite(favorite)
    let ruled = tab("ruled", in: other)
    actions.goToTab(ruled)
    XCTAssertTrue(library.currentWorkspace === other)
    XCTAssertTrue(actions.pageAfterClosing(ruled) === favorite, "loaded ahead")
    actions.removeTab(ruled)
    XCTAssertTrue(library.currentWorkspace === ws, "the workspace the favorite was shown in")
    XCTAssertTrue(library.activeFavorite === favorite)
    XCTAssertTrue(ws.primaryTab === b, "under it")

    // The favorite is gone meanwhile: the workspace's pages decide.
    let d = tab("d")
    actions.goToTab(d)
    library.removeFavorite(favorite)
    actions.removeTab(d)
    XCTAssertNil(library.activeFavorite)
    XCTAssertTrue(ws.primaryTab === b)
  }

  /// A page under an open favorite that goes by itself (its `window.close()`, a page left over once an app opened):
  /// the favorite stays, over the workspace's last visited page, not over nothing.
  func testAPageClosingItselfUnderAnOpenFavoriteLeavesAPageUnderIt() {
    actions.preferences.pageAfterClosing = .lastVisited
    let a = tab("a"), b = tab("b")
    let favorite = actions.addFavorite(url: URL(string: "https://f.com")!, open: false)!
    actions.goToTab(a)
    actions.goToTab(b)
    actions.goToFavorite(favorite)
    actions.voluntaryChange = false
    XCTAssertTrue(actions.pageAfterClosing(b) === a, "loaded ahead")
    actions.removeTab(b, userInitiated: false)
    XCTAssertTrue(library.activeFavorite === favorite)
    XCTAssertTrue(ws.primaryTab === a)
    actions.leaveFavorite()
    XCTAssertTrue(ws.primaryTab === a, "and it's there once the favorite closes")
  }

  func testAPrivateWorkspaceShowsTheSharedSetOnlyToOpen() {
    let incognito = Fixture.workspace("Private", in: library)
    incognito.isPrivate = true
    XCTAssertFalse(actions.showsFavorites(in: incognito), "no applet: its place stays empty (nothing is added there)")
    let favorite = actions.addFavorite(url: URL(string: "https://linear.app")!)!
    XCTAssertTrue(library.activeFavorite === favorite)
    actions.editWorkspace(ws, isPrivate: true)
    XCTAssertTrue(library.activeFavorite === favorite, "turning Incognito on keeps the shared applet open")
    XCTAssertEqual(library.favorites(for: ws), [favorite])
    XCTAssertTrue(actions.showsFavorites(in: ws))
    XCTAssertFalse(actions.editsFavorites(in: ws))
    XCTAssertEqual(actions.favoritePlacesLeft, 0)
    XCTAssertNil(actions.addFavorite(url: URL(string: "https://x.com")!))
    XCTAssertFalse(actions.canMakeFavorite(tab("a")))
    XCTAssertFalse(actions.canUnfavorite(favorite, into: ws))
    actions.unfavorite(favorite)
    XCTAssertTrue(favorite.isFavorite, "never unpinned into a private workspace")
    actions.leaveFavorite()
    actions.goToFavorite(favorite)
    XCTAssertTrue(library.currentWorkspace === ws, "opened in the private workspace")
    XCTAssertTrue(library.activeFavorite === favorite)
  }

  func testASharedFavoriteOpenedFromAnotherSetsWorkspaceSkipsPrivateOnes() {
    let favorite = actions.addFavorite(url: URL(string: "https://linear.app")!, open: false)!
    let incognito = Fixture.workspace("Private", in: library)
    incognito.isPrivate = true
    let separate = Fixture.workspace("Separate", in: library)
    separate.profileID = separate.id
    ws.liveState.lastAccessed = Date().addingTimeInterval(-600)
    other.liveState.lastAccessed = Date().addingTimeInterval(-1200)
    incognito.liveState.lastAccessed = Date()
    actions.goToWorkspace(separate)
    actions.goToFavorite(favorite)
    XCTAssertTrue(library.currentWorkspace === ws, "a notification click goes to a workspace that isn't private")
    XCTAssertTrue(library.activeFavorite === favorite)
  }

  func testAFavoriteFromElsewhereUnfavoritesBackThereFromAPrivateWorkspace() {
    let a = tab("a", in: other)
    XCTAssertTrue(actions.makeFavorite(a))
    actions.editWorkspace(ws, isPrivate: true)
    actions.unfavorite(a, otherwise: ws)
    XCTAssertTrue(a.workspace === other, "back where it was, not into the private workspace")
  }

  func testLibraryFindsFavoritesById() {
    let a = tab("a")
    XCTAssertTrue(actions.makeFavorite(a))
    XCTAssertTrue(library.tab(withID: a.id) === a)
    XCTAssertFalse(library.allTabs.contains(a), "applets aren't workspace pages")
  }

  func testFavoriteTitleChangesAreRecordedAsFavoriteChangesNotAsLibraryChanges() {
    let a = tab("a")
    XCTAssertTrue(actions.makeFavorite(a))
    _ = library.changeLog.drain()
    a.title = "Renamed"
    let drained = library.changeLog.drain()
    XCTAssertFalse(drained.favorites.isEmpty)
    XCTAssertFalse(drained.library)
    XCTAssertTrue(drained.tabs.isEmpty)
  }

  // MARK: Reordering

  private func fourFavorites() -> [BrowserTab] {
    ["a", "b", "c", "d"].map { name in
      let tile = actions.addFavorite(url: URL(string: "https://\(name).com")!, title: name, open: false)
      XCTAssertNotNil(tile, name)
      return tile!
    }
  }

  func testDraggingAFavoriteProjectsItAtThePlaceUnderThePointerAndDropsItThere() throws {
    let tiles = fourFavorites()
    let session = try XCTUnwrap(FavoriteDragSession(draggingFavorite: tiles[0]))
    XCTAssertEqual(session.targetIndex, 0)
    XCTAssertFalse(session.update(overPlace: 0), "over its own place: nothing moves")
    XCTAssertTrue(session.update(overPlace: 2), "over the third tile: it takes that place")
    XCTAssertEqual(session.projected(library.favorites(in: .shared)).map(\.title), ["b", "c", "a", "d"])
    XCTAssertFalse(session.update(overPlace: 2), "resting there (now its own place): no change")
    XCTAssertEqual(library.favorites(in: .shared).map(\.title), ["a", "b", "c", "d"], "nothing moves before the drop")
    _ = library.changeLog.drain()
    session.drop(in: library)
    XCTAssertEqual(library.favorites(in: .shared).map(\.title), ["b", "c", "a", "d"])
    XCTAssertFalse(library.changeLog.drain().favorites.isEmpty, "stored")
  }

  func testDraggingAFavoriteBackwardsAndToTheLastPlace() throws {
    let tiles = fourFavorites()
    let back = try XCTUnwrap(FavoriteDragSession(draggingFavorite: tiles[3]))
    back.update(overPlace: 1)
    XCTAssertEqual(back.projected(library.favorites(in: .shared)).map(\.title), ["a", "d", "b", "c"])
    back.drop(in: library)
    XCTAssertEqual(library.favorites(in: .shared).map(\.title), ["a", "d", "b", "c"])
    let last = try XCTUnwrap(FavoriteDragSession(draggingFavorite: tiles[0]))
    last.update(overPlace: 3)
    last.drop(in: library)
    XCTAssertEqual(library.favorites(in: .shared).map(\.title), ["d", "b", "c", "a"])
  }

  func testTheDraggedFavoritesProjectionLeavesOtherSetsAlone() throws {
    let tiles = fourFavorites()
    let session = try XCTUnwrap(FavoriteDragSession(draggingFavorite: tiles[1]))
    session.update(overPlace: 3)
    let otherSet = [Fixture.tab("https://x.com", title: "x", in: other)]
    XCTAssertEqual(session.projected(otherSet).map(\.title), ["x"])
    XCTAssertNil(FavoriteDragSession(draggingFavorite: tab("page")), "a page isn't an applet")
  }

  // MARK: Unpinning by drag (the page goes where it's dropped)

  /// The favorite as a page drag over the list, with its slot (what `DragController` builds off the tiles).
  private func listDrag(_ favorite: BrowserTab, slot: DropSlot?, sub: Bool = false, target: SidebarDropTarget? = nil) -> TabDragSession {
    let session = TabDragSession(draggingTab: favorite)
    session.draggedPosition = slot
    session.draggedIsSubTab = sub
    session.hoveredTarget = target
    return session
  }

  func testDraggedOffTheTilesAFavoriteIsUnfavoritedWhereItIsDroppedNotWhereItCameFrom() {
    let a = tab("a")
    tab("b")
    let c = tab("c")
    XCTAssertTrue(actions.makeFavorite(a))
    XCTAssertEqual(ws.tabs.map(\.title), ["b", "c"])
    let outcome = TabDropResolver.dropFavoriteOnList(listDrag(a, slot: DropSlot(tab: c, above: false)), in: ws, actions: actions)
    XCTAssertEqual(outcome, .unfavorited)
    XCTAssertFalse(a.isFavorite)
    XCTAssertTrue(library.favorites(in: .shared).isEmpty)
    XCTAssertEqual(ws.tabs.map(\.title), ["b", "c", "a"], "below c, where it was dropped (Unpin would put it first)")
    XCTAssertNil(a.favoriteOrigin)
  }

  func testDroppedIndentedItBecomesASubpageAndAmongSidePagesASidePage() {
    let a = tab("a"), b = tab("b"), s = tab("s")
    actions.toggleTabInSideView(s)
    XCTAssertTrue(s.displayInSideView)
    let x = actions.addFavorite(url: URL(string: "https://x.com")!, title: "x", open: false)!
    TabDropResolver.dropFavoriteOnList(listDrag(x, slot: DropSlot(tab: a, above: false), sub: true), in: ws, actions: actions)
    XCTAssertTrue(x.parent === a, "indented below a: its subpage")
    XCTAssertEqual(ws.primaryTabs.map(\.title), ["a", "x", "b"])
    let y = actions.addFavorite(url: URL(string: "https://y.com")!, title: "y", open: false)!
    TabDropResolver.dropFavoriteOnList(listDrag(y, slot: DropSlot(tab: s, above: true)), in: ws, actions: actions)
    XCTAssertTrue(y.displayInSideView, "among the side pages: a side page")
    XCTAssertEqual(ws.secondaryTabs.map(\.title), ["y", "s"])
  }

  func testDroppedOnAnEmptySideSectionItBecomesASidePage() {
    tab("a")
    let x = actions.addFavorite(url: URL(string: "https://x.com")!, title: "x", open: false)!
    TabDropResolver.dropFavoriteOnList(listDrag(x, slot: nil, target: .emptyArea(.side)), in: ws, actions: actions)
    XCTAssertFalse(x.isFavorite)
    XCTAssertTrue(x.displayInSideView)
  }

  func testDropOnFavoritesClearsMultiRootSelectionAndOnlyConvertsLiftedPage() {
    let a = tab("a"), b = tab("b"), c = tab("c")
    ws.liveState.selection = [a, b]
    let session = TabDragSession(draggingTab: a)
    XCTAssertEqual(session.roots.count, 2)
    XCTAssertEqual(TabDropResolver.dropOnFavorites(session: session, actions: actions), .madeFavorite)
    XCTAssertTrue(a.isFavorite)
    XCTAssertFalse(b.isFavorite)
    XCTAssertFalse(c.isFavorite)
    XCTAssertTrue(ws.liveState.selection.isEmpty, "dropping on favorites clears the entire source selection")
  }

  func testFavoriteDroppedOnEmptyMainAndPinnedSectionAppliesSectionAndLock() {
    let a = tab("a")
    actions.togglePin(a, notify: false)
    let x = actions.addFavorite(url: URL(string: "https://x.com")!, title: "x", open: false)!
    XCTAssertEqual(TabDropResolver.dropFavoriteOnList(listDrag(x, slot: nil, target: .emptyArea(.main)), in: ws, actions: actions), .unfavorited)
    XCTAssertFalse(x.isFavorite)
    XCTAssertFalse(x.displayInSideView)
    XCTAssertFalse(x.pinned, "empty Main clears pin")
    let y = actions.addFavorite(url: URL(string: "https://y.com")!, title: "y", open: false)!
    XCTAssertEqual(TabDropResolver.dropFavoriteOnList(listDrag(y, slot: nil, target: .pinnedSection), in: ws, actions: actions), .unfavorited)
    XCTAssertFalse(y.isFavorite)
    XCTAssertTrue(y.pinned, "pinned section locks the unfavorited page")
  }

  func testNoPlaceOrAnotherSetLeavesItPinned() {
    let x = actions.addFavorite(url: URL(string: "https://x.com")!, title: "x", open: false)!
    XCTAssertEqual(TabDropResolver.dropFavoriteOnList(listDrag(x, slot: nil), in: ws, actions: actions), .cancelled)
    other.profileID = other.id
    let o = tab("o", in: other)
    XCTAssertEqual(TabDropResolver.dropFavoriteOnList(listDrag(x, slot: DropSlot(tab: o, above: true)), in: other, actions: actions), .cancelled,
                   "a workspace with its own set")
    XCTAssertTrue(x.isFavorite)
    XCTAssertEqual(library.favorites(in: .shared), [x])
  }

  func testAnArchivedWorkspaceLeavesItPinnedWithItsOrigin() throws {
    let a = tab("a")
    _ = tab("b")
    XCTAssertTrue(actions.makeFavorite(a))
    let origin = try XCTUnwrap(a.favoriteOrigin)
    ws.archivedTimestamp = Date()
    actions.unfavorite(a, into: ws)
    XCTAssertTrue(a.isFavorite, "an archived workspace can't take it")
    XCTAssertEqual(a.favoriteOrigin, origin, "and it still goes back where it was with Unpin")
  }

  func testTheOpenFavoriteDroppedInTheListStaysOnScreenAsThePage() {
    let a = tab("a"), b = tab("b")
    actions.goToTab(a)
    let x = actions.addFavorite(url: URL(string: "https://x.com")!, title: "x")!
    XCTAssertTrue(library.activeFavorite === x)
    TabDropResolver.dropFavoriteOnList(listDrag(x, slot: DropSlot(tab: b, above: true)), in: ws, actions: actions)
    XCTAssertNil(library.activeFavorite)
    XCTAssertTrue(ws.primaryTab === x, "still on screen, now as the main page")
    XCTAssertEqual(ws.tabs.map(\.title), ["a", "x", "b"])
  }

  func testMoveFavoriteClampsAndRecordsOnlyARealMove() {
    let tiles = fourFavorites()
    _ = library.changeLog.drain()
    library.moveFavorite(tiles[2], to: 2)
    XCTAssertTrue(library.changeLog.drain().favorites.isEmpty, "same place: nothing to store")
    library.moveFavorite(tiles[0], to: 99)
    XCTAssertEqual(library.favorites(in: .shared).map(\.title), ["b", "c", "d", "a"])
    library.moveFavorite(tiles[0], to: -3)
    XCTAssertEqual(library.favorites(in: .shared).map(\.title), ["a", "b", "c", "d"])
  }
}

@MainActor
final class FavoritePersistenceTests: XCTestCase {
  private func makeStore() throws -> (SessionStore, BrowserLibrary, AppDatabase, BrowserActions) {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("applets-db-"))!))
    return (store, library, db, actions)
  }

  func testFavoritesRoundTripInOrderAndFavoritedPagesLeaveTheTabTable() async throws {
    let (store, library, db, actions) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    let a = Fixture.tab("https://a.com", title: "A", in: ws)
    let b = Fixture.tab("https://b.com", title: "B", in: ws)
    Fixture.tab("https://c.com", title: "C", in: ws)
    await store.waitForWrites()
    XCTAssertTrue(actions.makeFavorite(b))
    XCTAssertTrue(actions.makeFavorite(a, at: 0))
    let linear = actions.addFavorite(url: URL(string: "https://linear.app")!, title: "Linear", open: false)!
    linear.faviconURL = URL(string: "https://linear.app/favicon.ico")
    store.flushSynchronously()
    let rows = try await db.writer.read { db in try String.fetchAll(db, sql: "SELECT title FROM tab ORDER BY sortKey") }
    XCTAssertEqual(rows, ["C"], "pinned pages have no tab row")

    let loaded = try SessionStore.loadLibrary(from: db)
    let favorites = loaded.favorites(in: .shared)
    XCTAssertEqual(favorites.map(\.title), ["A", "B", "Linear"])
    XCTAssertEqual(favorites.map(\.id), [a.id, b.id, linear.id])
    XCTAssertEqual(favorites[2].faviconURL?.absoluteString, "https://linear.app/favicon.ico")
    XCTAssertTrue(favorites.allSatisfy { $0.isFavorite && $0.workspace == nil })
    XCTAssertEqual(favorites[1].favoriteOrigin, FavoriteOrigin(workspaceID: ws.id, previousTabID: a.id))
    XCTAssertNil(favorites[2].favoriteOrigin)
    XCTAssertEqual(loaded.workspaces.first?.tabs.map(\.title), ["C"])
    XCTAssertNil(loaded.activeFavorite, "the open applet isn't restored: launch shows the workspace's page")

    // A set kept with more rows comes back whole, whatever the rows are when it loads (past six, up to the ceiling).
    actions.preferences.favoriteRows = BrowserLibrary.favoriteRowChoices.upperBound
    for i in 0..<(BrowserLibrary.favoriteCeiling - 3) { actions.addFavorite(url: URL(string: "https://app\(i).com")!, open: false) }
    XCTAssertEqual(library.favorites(in: .shared).count, BrowserLibrary.favoriteCeiling)
    store.flushSynchronously()
    XCTAssertEqual(try SessionStore.loadLibrary(from: db).favorites(in: .shared).count, BrowserLibrary.favoriteCeiling)
  }

  /// After a relaunch a favorite opens at its home, without the name and icon of the page it had gone to. One saved
  /// before favorites had a home takes the address it was saved at.
  func testAFavoriteOpensAtItsHomeAfterARelaunch() async throws {
    let (store, library, db, actions) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    let portal = try XCTUnwrap(actions.addFavorite(url: URL(string: "https://sso.example/apps")!, title: "Apps", open: false))
    portal.url = URL(string: "https://crm.example/home")
    portal.title = "CRM"
    portal.faviconURL = URL(string: "https://crm.example/favicon.ico")
    let older = try XCTUnwrap(actions.addFavorite(url: URL(string: "https://mail.example/inbox")!, title: "Mail", open: false))
    older.pinnedURL = nil
    store.flushSynchronously()

    let loaded = try SessionStore.loadLibrary(from: db).favorites(in: .shared)
    XCTAssertEqual(loaded.map(\.url?.absoluteString), ["https://sso.example/apps", "https://mail.example/inbox"])
    XCTAssertEqual(loaded.map(\.pinnedURL?.absoluteString), ["https://sso.example/apps", "https://mail.example/inbox"])
    XCTAssertNil(loaded[0].title, "not the page it had gone to")
    XCTAssertNil(loaded[0].faviconURL)
    XCTAssertEqual(loaded[1].title, "Mail", "at the address it was saved at: its own name")
  }

  func testAReorderedSetIsStoredInItsNewOrder() async throws {
    let (store, library, db, actions) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    let tiles = ["A", "B", "C"].map { actions.addFavorite(url: URL(string: "https://\($0.lowercased()).com")!, title: $0, open: false)! }
    store.flushSynchronously()
    let session = try XCTUnwrap(FavoriteDragSession(draggingFavorite: tiles[2]))
    session.update(overPlace: 0)
    session.drop(in: library)
    store.flushSynchronously()
    XCTAssertEqual(try SessionStore.loadLibrary(from: db).favorites(in: .shared).map(\.title), ["C", "A", "B"])
  }

  func testUnfavoritingWritesThePageBackAndEmptiesTheFavorites() async throws {
    let (store, library, db, actions) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    let a = Fixture.tab("https://a.com", title: "A", in: ws)
    Fixture.tab("https://b.com", title: "B", in: ws)
    XCTAssertTrue(actions.makeFavorite(a))
    store.flushSynchronously()
    actions.unfavorite(a)
    store.flushSynchronously()
    let loaded = try SessionStore.loadLibrary(from: db)
    XCTAssertTrue(loaded.allFavorites.isEmpty)
    XCTAssertEqual(loaded.workspaces.first?.tabs.map(\.title), ["A", "B"], "back where it was")
    let stored = try await db.writer.read { db in try FavoriteRecord.fetchCount(db) }
    XCTAssertEqual(stored, 0)
  }

  func testAPinnedSubpageGoesBackUnderItsParentAfterARelaunch() async throws {
    let (store, library, db, actions) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    let a = Fixture.tab("https://a.com", title: "A", in: ws)
    let a1 = Fixture.tab("https://a1.com", title: "A1", in: ws, parent: a)
    let a2 = Fixture.tab("https://a2.com", title: "A2", in: ws, parent: a)
    Fixture.tab("https://b.com", title: "B", in: ws)
    XCTAssertTrue(actions.makeFavorite(a2))
    store.flushSynchronously()

    let loaded = try SessionStore.loadLibrary(from: db)
    let favorite = try XCTUnwrap(loaded.favorites(in: .shared).first)
    XCTAssertEqual(favorite.favoriteOrigin, FavoriteOrigin(workspaceID: ws.id, previousTabID: nil, parentTabID: a.id, previousSiblingID: a1.id))
    let loadedWorkspace = try XCTUnwrap(loaded.workspaces.first)
    loaded.currentWorkspace = loadedWorkspace
    let relaunched = BrowserActions(library: loaded, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("applets-db-"))!))
    relaunched.unfavorite(favorite)
    XCTAssertEqual(loadedWorkspace.tabs.map { ($0.parent == nil ? "" : "↳") + ($0.title ?? "") }, ["A", "↳A1", "↳A2", "B"])
  }

  func testAFavoriteAlsoStoredAsAPageStaysAPage() async throws {
    let (store, library, db, _) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    let a = Fixture.tab("https://a.com", title: "A", in: ws)
    store.flushSynchronously()
    let row = FavoriteRecord(id: a.id.uuidString, url: a.url?.absoluteString, title: "A", createdAt: Date())
    try await db.writer.write { db in try row.insert(db) }
    let loaded = try SessionStore.loadLibrary(from: db)
    XCTAssertTrue(loaded.allFavorites.isEmpty)
    XCTAssertEqual(loaded.workspaces.first?.tabs.count, 1)
  }
}

@MainActor
final class FavoriteSetsPersistenceTests: XCTestCase {
  func testEachSetIsStoredAndASetOfAGoneWorkspaceIsDropped() async throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("applets-sets-"))!))
    let ws = Fixture.workspace("W", in: library)
    let separate = Fixture.workspace("Separate", in: library)
    separate.profileID = separate.id
    let gone = Fixture.workspace("Gone", in: library)
    gone.profileID = gone.id
    library.currentWorkspace = ws
    XCTAssertNotNil(actions.addFavorite(url: URL(string: "https://linear.app")!, open: false))
    XCTAssertTrue(actions.makeFavorite(Fixture.tab("https://mine.com", title: "Mine", in: separate)))
    XCTAssertTrue(actions.makeFavorite(Fixture.tab("https://gone.com", title: "Gone", in: gone)))
    store.flushSynchronously()
    library.removeFromWorkspaces(gone)
    store.flushSynchronously()
    XCTAssertEqual(try SessionStore.loadLibrary(from: db).favorites(in: .profile(gone.id)).map(\.title), ["Gone"],
                   "a profile outlives its workspace, with its set")
    library.removeProfile(gone.id)
    store.flushSynchronously()
    let loaded = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(loaded.favorites(in: .shared).map { $0.url?.host() }, ["linear.app"])
    XCTAssertEqual(loaded.favorites(in: .profile(separate.id)).map(\.title), ["Mine"])
    XCTAssertTrue(loaded.favorites(in: .profile(gone.id)).isEmpty, "the set of a profile that's gone")
  }
}

@MainActor
final class FavoriteRuntimeTests: XCTestCase {
  private final class Host: TabRuntimeHost {
    var subpageAsks: [@MainActor (Bool) -> Void] = []
    func confirmSubpage(from source: BrowserTab, decide: @escaping @MainActor (Bool) -> Void) -> Bool {
      subpageAsks.append(decide)
      return true
    }
  }

  var engine: MockBrowserEngine!
  var library: BrowserLibrary!
  var ws: Workspace!
  var actions: BrowserActions!
  var runtime: TabRuntime!
  private var host: Host!
  var effects: RecordingEffects!
  var db: AppDatabase!

  override func setUp() async throws {
    engine = MockBrowserEngine(loadDuration: .zero)
    library = BrowserLibrary()
    ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("applets-rt-"))!),
                             effects: effects)
    db = try AppDatabase.inMemory()
    runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: actions.preferences, history: HistoryStore(database: db))
    host = Host()
    runtime.host = host
    // Its default reads the keys held right now on this Mac: a ⌘ pressed anywhere during a run changes where links open.
    runtime.linkClickModifiers = { [] }
  }

  func mock(_ tab: BrowserTab) -> MockBrowserHandle { runtime.browser(for: tab) as! MockBrowserHandle }

  func testAPinnedPageKeepsItsLiveBrowserInTheSharedProfile() {
    let page = actions.createTab(in: ws, url: URL(string: "https://a.com")!, switchToTab: true)!
    let handle = runtime.ensureBrowser(for: page)
    XCTAssertTrue(actions.makeFavorite(page))
    XCTAssertTrue(runtime.browser(for: page) === handle, "no reload: the same browser")
    XCTAssertEqual(runtime.expectedProfile(for: page), .shared)
    let favorite = actions.addFavorite(url: URL(string: "https://linear.app")!)!
    runtime.ensureBrowser(for: favorite)
    XCTAssertEqual(mock(favorite).profile, .shared)
  }

  func testAnOwnProfileWorkspacesFavoriteLoadsInThatProfile() {
    let separate = Workspace(title: "Separate")
    library.addToWorkspaces(separate)
    separate.profileID = separate.id
    let page = actions.createTab(in: separate, url: URL(string: "https://a.com")!)!
    let handle = runtime.ensureBrowser(for: page)
    XCTAssertTrue(actions.makeFavorite(page))
    XCTAssertEqual(runtime.expectedProfile(for: page), .isolated(id: separate.id.uuidString))
    XCTAssertTrue(runtime.browser(for: page) === handle, "same profile: same browser")
    actions.editWorkspace(separate, ownProfile: false)
    XCTAssertEqual(runtime.expectedProfile(for: page), .isolated(id: separate.id.uuidString), "an applet keeps its set's profile")
  }

  /// With Peek off for favorites (Preferences › External links; on, `testAFavoritesLinkOpensInPeek…`).
  func testAFavoritesLinksOpenAsTopLevelPagesOfTheCurrentWorkspace() async {
    actions.preferences.peekFavoriteLinks = false
    let favorite = actions.addFavorite(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: favorite)
    mock(favorite).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newForegroundTab)
    await Task.yield(); try? await Task.sleep(for: .milliseconds(10))
    XCTAssertEqual(ws.tabs.count, 1)
    let page = ws.tabs[0]
    XCTAssertNil(page.parent, "not a subpage of the applet")
    XCTAssertEqual(page.url?.host(), "b.com")
    XCTAssertTrue(ws.primaryTab === page)
    XCTAssertNil(library.activeFavorite, "the new page is shown")
    XCTAssertTrue(favorite.children.isEmpty)
  }

  func testDewAgentIsOffOnASharedFavoriteWhileAPrivateWorkspaceIsCurrent() {
    let favorite = actions.addFavorite(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: favorite)
    XCTAssertFalse(runtime.dewAgentIsOff(on: favorite))
    actions.editWorkspace(ws, isPrivate: true)
    XCTAssertTrue(runtime.dewAgentIsOff(on: favorite), "shown in a private workspace")
    XCTAssertFalse(runtime.isPrivate(favorite), "the applet itself isn't private")
    let page = actions.createTab(in: ws, url: URL(string: "https://p.com")!)!
    XCTAssertTrue(runtime.dewAgentIsOff(on: page))
    actions.editWorkspace(ws, isPrivate: false)
    XCTAssertFalse(runtime.dewAgentIsOff(on: favorite))
  }

  /// A shared favorite open in a private workspace: its links behave as in any other browser.
  private func favoriteInAPrivateWorkspace() -> (BrowserTab, Workspace) {
    let favorite = actions.addFavorite(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: favorite)
    let priv = actions.createPrivateWorkspace()
    _ = actions.createTab(in: priv, url: URL(string: "https://private.example")!, switchToTab: true)   // kept when left
    actions.goToFavorite(favorite)
    XCTAssertTrue(library.currentWorkspace === priv)
    XCTAssertTrue(library.activeFavorite === favorite)
    return (favorite, priv)
  }

  private func settle() async {
    await Task.yield(); try? await Task.sleep(for: .milliseconds(10))
  }

  func testAFavoritesLinksInAPrivateWorkspaceOpenSignedInInANormalWorkspace() async throws {
    actions.preferences.peekFavoriteLinks = false   // a link's page (Peek kept as a page: `…KeptAsAPage…`)
    let (favorite, priv) = favoriteInAPrivateWorkspace()
    // A link (target=_blank): a page of the normal workspace keeping Chrome's child (the favorite's profile, its opener),
    // shown there, as a web app's link brings its browser window forward.
    mock(favorite).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newForegroundTab)
    await settle()
    XCTAssertEqual(priv.tabs.count, 1, "not a private page")
    let page = try XCTUnwrap(ws.tabs.first { $0.url?.host() == "b.com" })
    XCTAssertFalse(page.isPrivatePage)
    XCTAssertEqual(runtime.browser(for: page)?.profile, .shared, "signed in, in the applet's profile")
    XCTAssertTrue(page.liveState.opener === favorite)
    XCTAssertNil(page.parent)
    XCTAssertTrue(library.currentWorkspace === ws)
    XCTAssertTrue(ws.primaryTab === page)

    // ⌘-click (in the background): there too, said in a toast; the private workspace stays current.
    actions.goToWorkspace(priv)
    actions.goToFavorite(favorite)
    mock(favorite).simulateWindowOpen(url: URL(string: "https://c.com")!, disposition: .newBackgroundTab)
    await settle()
    let background = try XCTUnwrap(ws.tabs.first { $0.url?.host() == "c.com" })
    XCTAssertEqual(runtime.browser(for: background)?.profile, .shared)
    XCTAssertTrue(library.currentWorkspace === priv)
    XCTAssertTrue(effects.toasts.last?.title.hasPrefix("Opened in") == true)
    XCTAssertEqual(priv.tabs.count, 1)

    // A sign-in popup stays the favorite's; sent to the side, it goes to the normal workspace's side with its browser.
    mock(favorite).simulateWindowOpen(url: URL(string: "https://accounts.example.com")!, disposition: .newPopup)
    await settle()
    XCTAssertEqual(priv.tabs.count, 1)
    let popup = try XCTUnwrap(runtime.popupHandle(for: favorite))
    XCTAssertEqual(popup.profile, .shared)
    let side = try XCTUnwrap(runtime.adoptPopup(popup, inSide: true, asChildOf: nil))
    XCTAssertTrue(side.workspace === ws)
    XCTAssertTrue(side.displayInSideView)
    XCTAssertTrue(runtime.browser(for: side) === popup, "the popup's own browser: its sign-in kept")
    XCTAssertTrue(library.currentWorkspace === ws)
  }

  /// As the app: a workspace switch shows its pages at once (`AppEffects.didSwitchWorkspace` refreshes the panes now).
  @MainActor private final class ShowingEffects: ActionEffects {
    weak var runtime: TabRuntime?
    func didSwitchWorkspace(from: Workspace?, to: Workspace) {
      for tab in [to.primaryTab, to.secondaryTab].compactMap({ $0 }) { _ = runtime?.ensureBrowser(for: tab) }
    }
  }

  func testAFavoritesPageSwitchedToInAnotherWorkspaceGetsNoSecondBrowser() async throws {
    let showing = ShowingEffects()
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("applets-rt-"))!),
                                 effects: showing)
    let runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: actions.preferences, history: HistoryStore(database: db))
    runtime.linkClickModifiers = { [] }
    showing.runtime = runtime
    actions.preferences.peekFavoriteLinks = false
    let favorite = actions.addFavorite(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: favorite)
    let priv = actions.createPrivateWorkspace()
    _ = actions.createTab(in: priv, url: URL(string: "https://private.example")!, switchToTab: true)
    func fromPrivate() -> MockBrowserHandle {
      actions.goToWorkspace(priv)
      actions.goToFavorite(favorite)
      return runtime.browser(for: favorite) as! MockBrowserHandle
    }
    /// The browsers made since `before` (closed ones are forgotten by the engine).
    func made(since before: Set<BrowserID>) -> Set<BrowserID> { Set(engine.browsers.keys).subtracting(before) }

    var handle = fromPrivate()
    var before = Set(engine.browsers.keys)
    handle.simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newForegroundTab)
    await settle()
    let page = try XCTUnwrap(ws.tabs.first { $0.url?.host() == "b.com" })
    XCTAssertTrue(library.currentWorkspace === ws)
    XCTAssertEqual(made(since: before).count, 1, "Chrome's child only")
    XCTAssertEqual(made(since: before), Set([runtime.browser(for: page)?.id].compactMap { $0 }))

    // ⇧-click: the normal workspace's side.
    handle = fromPrivate()
    before = Set(engine.browsers.keys)
    handle.simulateWindowOpen(url: URL(string: "https://c.com")!, disposition: .newWindow)
    await settle()
    let side = try XCTUnwrap(ws.tabs.first { $0.url?.host() == "c.com" })
    XCTAssertTrue(side.displayInSideView)
    XCTAssertTrue(library.currentWorkspace === ws)
    XCTAssertEqual(made(since: before), Set([runtime.browser(for: side)?.id].compactMap { $0 }), "Chrome's child only")

    // A popup sent to the side: no browser made but the popup's.
    handle = fromPrivate()
    handle.simulateWindowOpen(url: URL(string: "https://d.com")!, disposition: .newPopup)
    await settle()
    let popup = try XCTUnwrap(runtime.popupHandle(for: favorite))
    before = Set(engine.browsers.keys)
    let adopted = try XCTUnwrap(runtime.adoptPopup(popup, inSide: true, asChildOf: nil))
    XCTAssertTrue(library.currentWorkspace === ws)
    XCTAssertTrue(made(since: before).isEmpty)
    XCTAssertTrue(runtime.browser(for: adopted) === popup)
  }

  func testAFavoritesLinkFromAPrivateWorkspaceWithNoNormalOneOpensInANewWorkspace() async throws {
    actions.preferences.peekFavoriteLinks = false
    let favorite = actions.addFavorite(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: favorite)
    actions.editWorkspace(ws, isPrivate: true)
    XCTAssertTrue(library.activeFavorite === favorite)
    mock(favorite).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newForegroundTab)
    await settle()
    XCTAssertTrue(ws.tabs.isEmpty)
    let page = try XCTUnwrap(library.workspaces.flatMap(\.tabs).first { $0.url?.host() == "b.com" })
    let workspace = try XCTUnwrap(page.workspace)
    XCTAssertFalse(workspace.isPrivate)
    XCTAssertEqual(workspace.favoriteScope, .shared)
    XCTAssertEqual(runtime.browser(for: page)?.profile, .shared)
    XCTAssertTrue(library.currentWorkspace === workspace)
  }

  func testAFavoritesLinkFromItsMiniWindowInAPrivateWorkspaceAsksFirstThenOpensSignedIn() async throws {
    let (favorite, priv) = favoriteInAPrivateWorkspace()
    favorite.liveState.miniWindowID = UUID()
    mock(favorite).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newBackgroundTab)
    await settle()
    XCTAssertEqual(host.subpageAsks.count, 1, "Open subpage?")
    XCTAssertTrue(ws.tabs.isEmpty && priv.tabs.count == 1, "nothing before the answer")
    favorite.liveState.miniWindowID = nil   // the host returns the mini-window before answering yes
    host.subpageAsks[0](true)
    let page = try XCTUnwrap(ws.tabs.first { $0.url?.host() == "b.com" })
    XCTAssertEqual(runtime.browser(for: page)?.profile, .shared, "Chrome's child, signed in")
    XCTAssertTrue(library.currentWorkspace === ws, "switched to")
    XCTAssertEqual(priv.tabs.count, 1)
    // No: nothing opens. (A ⌘-click: a plain new page of a mini-window's favorite Peeks there, without asking.)
    actions.goToWorkspace(priv)
    favorite.liveState.miniWindowID = UUID()
    mock(favorite).simulateWindowOpen(url: URL(string: "https://c.com")!, disposition: .newBackgroundTab)
    await settle()
    XCTAssertEqual(host.subpageAsks.count, 2, "Open subpage?")
    guard host.subpageAsks.count == 2 else { return }
    host.subpageAsks[1](false)
    XCTAssertFalse(library.workspaces.flatMap(\.tabs).contains { $0.url?.host() == "c.com" })
  }

  // MARK: Peek

  func testAFavoritesLinkOpensInPeekAndKeptAsAPageIsATopLevelPage() async throws {
    let favorite = actions.addFavorite(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: favorite)
    mock(favorite).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newForegroundTab)
    await settle()
    XCTAssertTrue(ws.tabs.isEmpty, "no page: a Peek")
    let peek = try XCTUnwrap(runtime.popupHandle(for: favorite))
    XCTAssertTrue(runtime.isPeek(peek))
    XCTAssertTrue(library.activeFavorite === favorite, "the applet stays")
    let kept = try XCTUnwrap(runtime.keepPeek(peek))
    XCTAssertTrue(kept.workspace === ws)
    XCTAssertNil(kept.parent, "an applet's: a top-level page, as its links were")
    XCTAssertTrue(runtime.browser(for: kept) === peek, "the Peek's browser")
    XCTAssertTrue(kept.liveState.opener === favorite)
    XCTAssertTrue(ws.primaryTab === kept)
    XCTAssertNil(library.activeFavorite, "the kept page is shown")
  }

  /// A favorite's Peek kept as a page, then closed (Mark as done, or its own `window.close()`), with "Last visited page":
  /// back to the favorite, loaded or not, in the workspace it was in.
  func testClosingAFavoritesKeptPeekGoesBackToTheFavoriteWithLastVisited() async throws {
    actions.preferences.pageAfterClosing = .lastVisited
    let first = actions.createTab(in: ws, url: URL(string: "https://first.com")!, switchToTab: true)!
    let favorite = actions.addFavorite(url: URL(string: "https://app.slack.com/client")!)!
    func keptPeek(from source: BrowserTab, as disposition: OpenDisposition = .newForegroundTab) async throws -> BrowserTab {
      runtime.ensureBrowser(for: source)
      mock(source).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: disposition)
      await settle()
      let kept = try XCTUnwrap(runtime.keepPeek(try XCTUnwrap(runtime.popupHandle(for: source))))
      runtime.setVisibleTabs([kept])
      XCTAssertNil(library.activeFavorite)
      return kept
    }
    actions.removeTab(try await keptPeek(from: favorite))
    XCTAssertTrue(library.activeFavorite === favorite, "marked as done")
    XCTAssertTrue(ws.primaryTab === first, "under it")

    mock(try await keptPeek(from: favorite)).simulateWindowClose()
    XCTAssertTrue(library.activeFavorite === favorite, "closed by itself")

    let kept = try await keptPeek(from: favorite)
    runtime.unload(favorite)
    XCTAssertFalse(favorite.liveState.hasBrowser)
    actions.removeTab(kept)
    XCTAssertTrue(library.activeFavorite === favorite, "unloaded meanwhile")

    // The same from a pinned page and an ordinary one, by ⌘⌥-click, both shown after the favorite.
    let page = actions.createTab(in: ws, url: URL(string: "https://page.com")!, switchToTab: false)!
    let pinned = actions.createTab(in: ws, url: URL(string: "https://pinned.com")!, switchToTab: false)!
    actions.togglePin(pinned)
    runtime.linkClickModifiers = { [.command, .option] }
    for source in [pinned, page] {
      actions.goToTab(source)
      actions.removeTab(try await keptPeek(from: source, as: .newWindow))
      XCTAssertNil(library.activeFavorite)
      XCTAssertTrue(ws.primaryTab === source, "back on \(source.url!)")
    }
    runtime.linkClickModifiers = { [] }

    // Next in the list: the list decides, as ever.
    actions.preferences.pageAfterClosing = .nextInList
    actions.goToFavorite(favorite)
    actions.removeTab(try await keptPeek(from: favorite))
    XCTAssertNil(library.activeFavorite)
    actions.preferences.pageAfterClosing = .lastVisited
    actions.goToTab(first)

    // From a private workspace the page is kept in a normal one: back to the favorite where it was shown.
    let priv = actions.createPrivateWorkspace()
    _ = actions.createTab(in: priv, url: URL(string: "https://private.example")!, switchToTab: true)
    actions.goToFavorite(favorite)
    let moved = try await keptPeek(from: favorite)
    XCTAssertTrue(library.currentWorkspace === ws)
    actions.removeTab(moved)
    XCTAssertTrue(library.activeFavorite === favorite, "from a private workspace")
    XCTAssertTrue(library.currentWorkspace === priv)
    XCTAssertTrue(ws.primaryTab === first)
  }

  func testFavoriteKeptPeekAndPinnedSideLinkFollowNewPagePositionAndKeepClassicPlacement() async throws {
    defer { PinnedSection.isEnabled = true }
    let a = actions.createTab(in: ws, url: URL(string: "https://a.com")!, switchToTab: true)!
    let aSub = actions.createTab(in: ws, url: URL(string: "https://a-sub.com")!, switchToTab: false, parent: a)!
    let b = actions.createTab(in: ws, url: URL(string: "https://b.com")!, switchToTab: false, placement: .end)!
    let p = actions.createTab(in: ws, url: URL(string: "https://p.com")!, switchToTab: false)!
    actions.togglePin(p)
    let s1 = actions.createTab(in: ws, url: URL(string: "https://s1.com")!, switchToTab: true, displayInSideView: true)!
    let s2 = actions.createTab(in: ws, url: URL(string: "https://s2.com")!, switchToTab: false, displayInSideView: true, placement: .end)!
    let favorite = actions.addFavorite(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: favorite)
    actions.preferences.newPagePosition = .bottom

    // Pinned section on + Bottom: keeping a favorite's Peek lands at Main's bottom, and a pinned link into Side at Side's bottom.
    actions.goToTab(a)
    mock(favorite).simulateWindowOpen(url: URL(string: "https://kept-bottom.com")!, disposition: .newForegroundTab)
    await settle()
    let keptBottom = try XCTUnwrap(runtime.keepPeek(try XCTUnwrap(runtime.popupHandle(for: favorite))))
    let mainHosts = ws.tabs.filter { !$0.displayInSideView }.compactMap { $0.url?.host() }
    XCTAssertEqual(mainHosts, ["p.com", "a.com", "a-sub.com", "b.com", "kept-bottom.com"])

    ws.secondaryTab = s1
    runtime.openPage(URL(string: "https://pinned-side.com")!, from: p, as: .splitScreen)
    let sideHosts = ws.tabs.filter(\.displayInSideView).compactMap { $0.url?.host() }
    XCTAssertEqual(sideHosts, ["s1.com", "s2.com", "pinned-side.com"])
    _ = (aSub, b, s2, keptBottom)

    // Classic sidebar: keeping a favorite's Peek preserves its placement after the selected Main page and its subpages.
    PinnedSection.isEnabled = false
    actions.goToTab(a)
    mock(favorite).simulateWindowOpen(url: URL(string: "https://kept-classic.com")!, disposition: .newForegroundTab)
    await settle()
    _ = try XCTUnwrap(runtime.keepPeek(try XCTUnwrap(runtime.popupHandle(for: favorite))))
    let classicMain = ws.tabs.filter { !$0.displayInSideView }.compactMap { $0.url?.host() }
    XCTAssertEqual(classicMain, ["p.com", "a.com", "a-sub.com", "kept-classic.com", "b.com", "kept-bottom.com"])
  }

  /// A download from a Peek whose browser's id changed after it was registered (made after its card showed) still
  /// finds the page that opened it.
  func testADownloadFromAPeekWhoseBrowserIDChangedFindsItsSource() async throws {
    let favorite = actions.addFavorite(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: favorite)
    mock(favorite).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(runtime.popupHandle(for: favorite) as? MockBrowserHandle)
    let registered = peek.id
    peek.simulateIdentifierDetached()
    XCTAssertNotEqual(peek.id, registered)
    XCTAssertTrue(runtime.downloadSource(peek.id)?.tab === favorite, "the page that opened the Peek")
    XCTAssertTrue(runtime.downloadSource(registered)?.tab === favorite)
  }

  func testAFavoritesLinkInAPrivateWorkspaceKeptAsAPageGoesSignedInToANormalWorkspace() async throws {
    let (favorite, priv) = favoriteInAPrivateWorkspace()
    mock(favorite).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(runtime.popupHandle(for: favorite))
    XCTAssertTrue(runtime.isPeek(peek))
    XCTAssertEqual(peek.profile, .shared, "the applet's profile")
    let kept = try XCTUnwrap(runtime.keepPeek(peek))
    XCTAssertTrue(kept.workspace === ws, "where its links go")
    XCTAssertTrue(library.currentWorkspace === ws, "switched to")
    XCTAssertEqual(priv.tabs.count, 1)
  }

  func testAPlainClickToAnotherSiteInAFavoritePeeksAndTheFavoriteStays() async throws {
    let favorite = actions.addFavorite(url: URL(string: "https://mail.google.com/mail")!)!
    runtime.ensureBrowser(for: favorite)
    mock(favorite).simulateNavigation(to: URL(string: "https://mail.google.com/mail/u/0/#inbox/1")!, userGesture: true, isRedirect: false)
    XCTAssertNil(runtime.popupHandle(for: favorite), "its own site: it navigates")
    mock(favorite).simulateNavigation(to: URL(string: "https://news.example.com/story")!, userGesture: true, isRedirect: false)
    let peek = try XCTUnwrap(runtime.popupHandle(for: favorite))
    XCTAssertTrue(runtime.isPeek(peek))
    XCTAssertEqual(mock(favorite).loadedURLs.last?.host(), "mail.google.com", "the applet stays where it was")
    XCTAssertTrue(ws.tabs.isEmpty)
  }

  /// A login link to another app in a favorite never turns the favorite into that app.
  func testAFavoritesSignInPeekSignedInOnAnotherSiteBecomesAPageAndTheFavoriteStays() async throws {
    runtime.signInGrace = 0.05
    // The grace runs on the test's clock: it has run out once the clock moves past it, however late a loaded Mac would
    // wake a real timer.
    let time = VirtualTime()
    defer { time.finish() }
    runtime.signInSleep = { await time.sleep($0) }
    let favorite = actions.addFavorite(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: favorite)
    mock(favorite).simulateWindowOpen(url: URL(string: "https://grafana.example/login")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(runtime.popupHandle(for: favorite))
    XCTAssertTrue(runtime.isPeek(peek))
    (peek as! MockBrowserHandle).simulateAddressChange(to: URL(string: "https://grafana.example/d/home")!)
    await time.advance(by: .milliseconds(50))
    XCTAssertNil(runtime.popupHandle(for: favorite), "the Peek is gone")
    let page = try XCTUnwrap(ws.tabs.first { $0.url?.host() == "grafana.example" }, "the signed-in app: a page of its own")
    XCTAssertTrue(runtime.browser(for: page) === peek, "the Peek's browser, signed in")
    XCTAssertNil(page.parent)
    XCTAssertEqual(mock(favorite).loadedURLs.last?.host(), "app.slack.com", "the applet stays on its site")
    XCTAssertTrue(ws.primaryTab === page)
    XCTAssertEqual(effects.toasts.last?.title, "Signed in")
  }

  /// Signed in back on the favorite's own site (Slack's sign-in through its identity provider): the favorite is the Peek's
  /// page, signed in; one signed in on another site never is (above).
  func testAFavoritesSignInPeekSentBackToItsSiteIsTheFavorite() async throws {
    runtime.signInGrace = 0.05
    // The grace runs on the test's clock: it has run out once the clock moves past it, however late a loaded Mac would
    // wake a real timer.
    let time = VirtualTime()
    defer { time.finish() }
    runtime.signInSleep = { await time.sleep($0) }
    let favorite = actions.addFavorite(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: favorite)
    let before = mock(favorite)
    before.simulateWindowOpen(url: URL(string: "https://login.idp.example/login")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(runtime.popupHandle(for: favorite))
    XCTAssertTrue(runtime.isPeek(peek))
    (peek as! MockBrowserHandle).simulateNavigation(to: URL(string: "https://app.slack.com/client/T1")!)
    await time.advance(by: .milliseconds(50))
    XCTAssertNil(runtime.popupHandle(for: favorite), "the Peek is gone")
    XCTAssertTrue(runtime.browser(for: favorite) === peek, "the applet is the Peek's page, signed in")
    XCTAssertTrue(before.isClosed)
    XCTAssertTrue(ws.tabs.isEmpty, "no page added")
    XCTAssertEqual(effects.toasts.last?.title, "Signed in")
  }

  func testAFavoritesCommandClickStillOpensAPage() async throws {
    let favorite = actions.addFavorite(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: favorite)
    runtime.linkClickModifiers = { .command }
    mock(favorite).simulateWindowOpen(url: URL(string: "https://c.com")!, disposition: .newBackgroundTab)
    await settle()
    XCTAssertNil(runtime.popupHandle(for: favorite))
    XCTAssertEqual(ws.tabs.first?.url?.host(), "c.com", "⌘-click: a page, on purpose")
    runtime.linkClickModifiers = { [.command, .shift] }
    mock(favorite).simulateWindowOpen(url: URL(string: "https://d.com")!, disposition: .newForegroundTab)
    await settle()
    XCTAssertNil(runtime.popupHandle(for: favorite), "⌘⇧-click too")
  }

  func testSuspensionKeepsFavorites() {
    var favorites: [BrowserTab] = []
    for i in 0..<3 {
      let favorite = actions.addFavorite(url: URL(string: "https://app\(i).com")!, open: false)!
      runtime.ensureBrowser(for: favorite)
      favorite.lastAccessed = Date().addingTimeInterval(-24 * 3600)
      favorites.append(favorite)
    }
    let page = actions.createTab(in: ws, url: URL(string: "https://old.com")!)!
    runtime.ensureBrowser(for: page)
    page.lastAccessed = Date().addingTimeInterval(-24 * 3600)
    runtime.setVisibleTabs([])
    actions.preferences.enableAutomaticPageSuspension = true
    runtime.runSuspensionPass()
    XCTAssertTrue(favorites.allSatisfy(\.liveState.hasBrowser), "applets run like desktop apps")
    XCTAssertFalse(page.liveState.hasBrowser, "an idle page is still suspended")
  }
}

final class FavoritePickerTests: XCTestCase {
  private func entry(_ url: String, title: String = "", score: Double = 100, daysAgo: Double = 1) -> HistoryEntry {
    HistoryEntry(url: URL(string: url)!, lastVisitTitle: title, visitScore: score, lastVisit: Date().addingTimeInterval(-daysAgo * 86400))
  }

  func testMostVisitedComeFirstAsCatalogAppsWhereTheyAreOne() {
    let history = [
      entry("https://github.com/", title: "GitHub", score: 900),
      entry("https://news.ycombinator.com/", title: "Hacker News", score: 800),
      entry("https://app.slack.com/client/T1/C1", title: "Slack", score: 5000),
      entry("https://www.google.com/search?q=swift", title: "swift - Google Search", score: 99_999),
      entry("https://blog.example.org/", title: "Example Blog", score: 400),
      entry("http://127.0.0.1:3000/", title: "Dev", score: 99_999),
    ]
    let visited = FavoritePicker.mostVisited(history: history, favoriteURLs: [URL(string: "https://app.slack.com/client")!])
    XCTAssertEqual(visited.map(\.name), ["GitHub", "Hacker News", "Slack", "Example Blog"],
                   "search pages and local servers don't count; sub-pages count 10 %")
    XCTAssertEqual(visited.map(\.kind), [.app, .app, .app, .site])
    XCTAssertEqual(visited[2].isFavorite, true)
    XCTAssertEqual(visited[3].url.absoluteString, "https://blog.example.org/")

    let sections = FavoritePicker.sections(query: "", history: history, favoriteURLs: [])
    XCTAssertEqual(sections.first?.title, "Your most visited")
    XCTAssertEqual(sections.dropFirst().map(\.title), FavoriteCatalog.Category.allCases.map(\.title))
  }

  func testSlackWorkspaceAndClientAreOneAppAndReuseItsPage() {
    let team = URL(string: "https://example-team.slack.com/messages/general")!
    let visited = FavoritePicker.mostVisited(history: [
      entry(team.absoluteString, title: "Slack", score: 9000),
      entry("https://app.slack.com/client/T1/C1", title: "Slack", score: 8000),
    ], favoriteURLs: [team])
    XCTAssertEqual(visited.map(\.id), ["app:slack"])
    XCTAssertTrue(visited.allSatisfy(\.isFavorite))
    let slack = FavoritePicker.sections(query: "slack", history: [], favoriteURLs: [team]).last!.choices.first!
    XCTAssertTrue(slack.isFavorite)
    XCTAssertTrue(FavoritePicker.page(team, isFor: slack))
    XCTAssertNil(FavoriteCatalog.app(for: URL(string: "https://example-team.slack.com.example.org")))
    XCTAssertNil(FavoriteCatalog.app(for: URL(string: "https://notslack.com")))
  }

  func testCachedVisitedChoicesRefreshPinnedStateAfterUnpinning() {
    let slack = URL(string: "https://app.slack.com/client")!
    let site = URL(string: "https://zephyrnotes.example.org/")!
    let history = [entry(slack.absoluteString), entry(site.absoluteString)]
    let cached = FavoritePicker.mostVisited(history: history, favoriteURLs: [slack, site])
    XCTAssertTrue(cached.allSatisfy(\.isFavorite))
    let notFavorites = FavoritePicker.sections(query: "", visited: cached, favoriteURLs: []).first!.choices
    XCTAssertTrue(notFavorites.allSatisfy { !$0.isFavorite })
    let search = FavoritePicker.sections(query: "zephyr", visited: cached, favoriteURLs: []).last!.choices
    XCTAssertEqual(search.first?.isFavorite, false)
    let favoritesAgain = FavoritePicker.sections(query: "", visited: notFavorites, favoriteURLs: [slack, site]).first!.choices
    XCTAssertTrue(favoritesAgain.allSatisfy(\.isFavorite))
  }

  func testMostVisitedSitesKeepSavedFaviconsFromSubpages() {
    let wikiIcon = URL(string: "https://zephyrnotes.example.org/assets/favicon.png")!
    let slackIcon = URL(string: "data:image/png;base64,c2xhY2s=")!
    var wiki = entry("https://zephyrnotes.example.org/posts/123", score: 9000)
    wiki.faviconURL = wikiIcon
    var slack = entry("https://example-team.slack.com/messages/general", score: 8000)
    slack.faviconURL = slackIcon
    let visited = FavoritePicker.mostVisited(history: [
      entry("https://zephyrnotes.example.org/", score: 10000),
      entry("https://app.slack.com/client/T1", score: 9500), wiki, slack,
    ], favoriteURLs: [])
    XCTAssertEqual(visited.count, 2)
    XCTAssertEqual(visited.first { $0.id == "site:zephyrnotes.example.org" }?.faviconURL, wikiIcon)
    // Apps keep their own icon: a saved one can be another app on the same host, or Slack's unread badge.
    XCTAssertNil(visited.first { $0.id == "app:slack" }?.faviconURL)
    let search = FavoritePicker.sections(query: "zephyr", visited: visited, favoriteURLs: [])
    XCTAssertEqual(search.last?.choices.first?.faviconURL, wikiIcon)
  }

  func testNoHistoryNoMostVisited() {
    let sections = FavoritePicker.sections(query: "", history: [], favoriteURLs: [])
    XCTAssertEqual(sections.first?.title, "Chat & calls")
  }

  func testSearchRanksNamePrefixesFirstAndKeepsTheUsersSites() {
    let history = [entry("https://figment.example.com/", title: "Figment", score: 500)]
    let results = FavoritePicker.sections(query: "fig", history: history, favoriteURLs: [URL(string: "https://www.figma.com/design/abc")!])
    XCTAssertEqual(results.count, 1)
    XCTAssertEqual(results[0].title, "Apps")
    XCTAssertEqual(results[0].choices.first?.name, "Figma")
    XCTAssertEqual(results[0].choices.first?.isFavorite, true, "a Figma file pinned counts as Figma")
    XCTAssertTrue(results[0].choices.contains { $0.name == "Figment" })
    let byKeyword = FavoritePicker.sections(query: "email", history: [], favoriteURLs: [])
    XCTAssertTrue(byKeyword.first?.choices.contains { $0.name == "Gmail" } == true)
  }

  func testTypedAddressesArePinnableAsTheyAre() {
    let sections = FavoritePicker.sections(query: "linear.app/northwind", history: [], favoriteURLs: [])
    XCTAssertEqual(sections.first?.title, "Web address")
    XCTAssertEqual(sections.first?.choices.first?.url.absoluteString, "https://linear.app/northwind")
    XCTAssertEqual(sections.first?.choices.first?.name, "linear.app/northwind")
    XCTAssertEqual(sections.last?.choices.first?.name, "Linear", "the matching app too")
    XCTAssertEqual(FavoritePicker.addressURL(for: "localhost:3000")?.absoluteString, "http://localhost:3000")
    XCTAssertEqual(FavoritePicker.addressURL(for: "http://intranet.example.com/x")?.absoluteString, "http://intranet.example.com/x")
    XCTAssertNil(FavoritePicker.addressURL(for: "hello world"))
    XCTAssertNil(FavoritePicker.addressURL(for: "slack"))
    let pinned = FavoritePicker.sections(query: "linear.app/northwind/", history: [],
                                       favoriteURLs: [URL(string: "https://linear.app/northwind")!])
    XCTAssertEqual(pinned.first?.choices.first?.isFavorite, true)
  }

  func testNothingMatches() {
    XCTAssertTrue(FavoritePicker.sections(query: "zzqqxx", history: [], favoriteURLs: []).isEmpty)
  }
}

final class FavoriteCatalogTests: XCTestCase {
  func testAboutAHundredAppsWithUniqueNamesAndWebAddressesInEveryCategory() {
    let apps = FavoriteCatalog.all
    XCTAssertGreaterThanOrEqual(apps.count, 100)
    XCTAssertEqual(Set(apps.map(\.id)).count, apps.count, "unique")
    for app in apps {
      XCTAssertEqual(app.url.scheme, "https", app.name)
      XCTAssertNotNil(app.url.host(), app.name)
    }
    for category in FavoriteCatalog.Category.allCases {
      XCTAssertFalse(apps.filter { $0.category == category }.isEmpty, category.title)
    }
  }

  func testPagesMapToTheirApp() {
    XCTAssertEqual(FavoriteCatalog.app(for: URL(string: "https://twitter.com/home"))?.name, "X")
    XCTAssertEqual(FavoriteCatalog.app(for: URL(string: "https://www.notion.so/team/page"))?.name, "Notion")
    XCTAssertEqual(FavoriteCatalog.app(for: URL(string: "https://docs.google.com/spreadsheets/d/1"))?.name, "Google Sheets")
    XCTAssertEqual(FavoriteCatalog.app(for: URL(string: "https://docs.google.com/document/d/1"))?.name, "Google Docs")
    XCTAssertNil(FavoriteCatalog.app(for: URL(string: "https://example.org")))
  }
}

/// Edges: code that assumed every page belongs to a workspace.
@MainActor
final class FavoriteEdgeTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var other: Workspace!
  private var actions: BrowserActions!
  private var effects: RecordingEffects!

  override func setUp() async throws {
    library = Fixture.library()
    ws = Fixture.workspace("W", in: library)
    other = Fixture.workspace("O", in: library)
    library.currentWorkspace = ws
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("applets-edge-"))!), effects: effects)
  }

  @discardableResult
  private func tab(_ n: String, in workspace: Workspace? = nil, parent: BrowserTab? = nil) -> BrowserTab {
    Fixture.tab("https://\(n).com", title: n, in: workspace ?? ws, parent: parent)
  }

  func testUndoingAMoveAfterThePageWasPinnedUnpinsIt() {
    tab("a")
    let p = tab("p")
    actions.moveTab(p, to: other)
    actions.goToWorkspace(other)
    XCTAssertTrue(actions.makeFavorite(p))
    effects.performUndo()   // "Page moved"
    XCTAssertTrue(p.workspace === ws, "back in its first workspace")
    XCTAssertFalse(p.isFavorite, "…and no longer an applet")
    XCTAssertTrue(library.allFavorites.isEmpty)
  }

  func testAFavoriteIsNeverAParent() {
    let favorite = actions.addFavorite(url: URL(string: "https://app.slack.com/client")!)!
    let page = actions.createTab(in: ws, url: URL(string: "https://b.com")!, parent: favorite)!
    XCTAssertNil(page.parent, "a popup it opened, popped out, is a top-level page")
    XCTAssertTrue(favorite.children.isEmpty)
  }

  func testOpeningAFavoriteFromAWorkspaceThatDoesntShowItsSetGoesToOneThatDoes() {
    let shared = actions.addFavorite(url: URL(string: "https://linear.app")!, open: false)!
    let separate = Fixture.workspace("Separate", in: library)
    separate.profileID = separate.id
    let mine = tab("mine", in: separate)
    XCTAssertTrue(actions.makeFavorite(mine))
    let incognito = actions.createPrivateWorkspace()
    XCTAssertTrue(library.currentWorkspace === incognito)
    actions.goToFavorite(shared)   // a notification click from a private workspace
    XCTAssertTrue(library.currentWorkspace?.favoriteScope == .shared, "a workspace on the shared profile")
    XCTAssertTrue(library.activeFavorite === shared)
    actions.goToFavorite(mine)
    XCTAssertTrue(library.currentWorkspace === separate, "its own workspace")
    XCTAssertTrue(library.activeFavorite === mine)
  }

  func testTheFavoritesOfAWorkspaceThatsGoneStopRunning() {
    let separate = Fixture.workspace("Separate", in: library)
    separate.profileID = separate.id
    let mine = tab("mine", in: separate)
    XCTAssertTrue(actions.makeFavorite(mine))
    mine.liveState.hasBrowser = true
    let shared = actions.addFavorite(url: URL(string: "https://linear.app")!, open: false)!
    shared.liveState.hasBrowser = true
    actions.deleteWorkspace(separate)
    XCTAssertTrue(effects.unloaded.contains(mine), "no workspace shows its set any more")
    XCTAssertFalse(effects.unloaded.contains(shared))
  }

  func testAPageInAMiniWindowCantBePinned() {
    let p = tab("p")
    p.liveState.miniWindowID = UUID()
    XCTAssertFalse(actions.canMakeFavorite(p))
  }

  func testUnpinningAfterThePageItFollowedBecameASubpageKeepsFamiliesTogether() {
    let a = tab("a"), b = tab("b"), c = tab("c")
    XCTAssertTrue(actions.makeFavorite(c))   // follows b
    actions.makeSubtab(b)                   // b is now a's subpage
    XCTAssertTrue(b.parent === a)
    tab("d")
    actions.unfavorite(c)
    XCTAssertEqual(ws.tabs.map { ($0.parent == nil ? "" : "↳") + ($0.title ?? "") }, ["a", "↳b", "c", "d"])
  }

  func testPinningClearsTheOpener() {
    let opener = tab("opener")
    let p = tab("p")
    p.liveState.opener = opener
    XCTAssertTrue(actions.makeFavorite(p))
    XCTAssertNil(p.liveState.opener, "Back at its first page goes nowhere")
  }
}

@MainActor
final class FavoriteEdgePersistenceTests: XCTestCase {
  func testAPinnedFavoriteKeepsItsPin() async throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("applets-lock-"))!))
    let ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    let p = Fixture.tab("https://a.com/home", title: "A", in: ws)
    p.pinned = true
    p.pinnedURL = URL(string: "https://a.com/home")
    XCTAssertTrue(actions.makeFavorite(p))
    store.flushSynchronously()
    let loaded = try SessionStore.loadLibrary(from: db)
    let favorite = try XCTUnwrap(loaded.favorites(in: .shared).first)
    XCTAssertTrue(favorite.pinned)
    XCTAssertEqual(favorite.pinnedURL?.absoluteString, "https://a.com/home")
  }
}
