import GRDB
import XCTest
@testable import DewCore

/// Applets: pinning moves a page out of its workspace, unpinning puts it at the bottom of
/// the current one, one live page for every shared-profile workspace, shown in the main pane until the user goes to a
/// page or another workspace.
@MainActor
final class AppletActionsTests: XCTestCase {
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
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "applets-\(UUID())")!), effects: effects)
  }

  @discardableResult
  private func tab(_ n: String, in workspace: Workspace? = nil, parent: BrowserTab? = nil) -> BrowserTab {
    Fixture.tab("https://\(n).com", title: n, in: workspace ?? ws, parent: parent)
  }

  func testPinningTheShownPageMovesItOutAndKeepsItOnScreenAsTheOpenApplet() {
    let a = tab("a"), b = tab("b"), c = tab("c")
    actions.goToTab(b)
    XCTAssertTrue(actions.pinAsApplet(b))
    XCTAssertEqual(ws.tabs.map(\.title), ["a", "c"], "the page left its workspace")
    XCTAssertNil(b.workspace)
    XCTAssertTrue(b.isApplet)
    XCTAssertEqual(library.applets(in: .shared), [b])
    XCTAssertEqual(b.appletOrigin, AppletOrigin(workspaceID: ws.id, previousTabID: a.id), "where it was")
    XCTAssertTrue(library.activeApplet === b, "the page on screen stays on screen, now as the applet")
    XCTAssertTrue(ws.primaryTab === c, "the workspace's page underneath is the next one")
    XCTAssertFalse(c.isActiveInTabList, "pseudo-active while the applet is shown")
    XCTAssertTrue(c.isPrimary)
  }

  func testPinningAPageInTheBackgroundDoesNotOpenIt() {
    let a = tab("a"), b = tab("b")
    actions.goToTab(a)
    XCTAssertTrue(actions.pinAsApplet(b))
    XCTAssertNil(library.activeApplet)
    XCTAssertTrue(ws.primaryTab === a)
    XCTAssertTrue(a.isActiveInTabList)
  }

  func testPinningAParentOutdentsItsSubpagesInPlace() {
    let a = tab("a"), a1 = tab("a1", parent: a), a2 = tab("a2", parent: a), b = tab("b")
    XCTAssertTrue(actions.pinAsApplet(a))
    XCTAssertEqual(ws.tabs.map(\.title), ["a1", "a2", "b"])
    XCTAssertNil(a1.parent)
    XCTAssertNil(a2.parent)
    XCTAssertTrue(a.children.isEmpty)
    _ = b
  }

  func testOnlyRealPagesCanBePinnedUpToSixPerSetAndNoneInPrivateWorkspaces() {
    let incognito = Fixture.workspace("Private", in: library)
    incognito.isPrivate = true
    XCTAssertFalse(actions.canPinAsApplet(tab("p", in: incognito)), "private")
    XCTAssertFalse(actions.showsApplets(in: incognito))
    XCTAssertTrue(actions.showsApplets(in: ws))
    let newPage = actions.createTab(in: ws, url: BrowserTab.newPageURL)!
    XCTAssertFalse(actions.canPinAsApplet(newPage), "New Page")
    for i in 0..<6 { XCTAssertTrue(actions.pinAsApplet(tab("p\(i)"))) }
    XCTAssertEqual(actions.appletPlacesLeft, 0)
    let seventh = tab("seventh")
    XCTAssertFalse(actions.canPinAsApplet(seventh), "full")
    XCTAssertFalse(actions.pinAsApplet(seventh))
    XCTAssertNil(actions.addApplet(url: URL(string: "https://x.com")!))
    XCTAssertEqual(library.applets(in: .shared).count, 6)
    let separate = Fixture.workspace("Separate", in: library)
    separate.profileID = separate.id
    XCTAssertTrue(actions.canPinAsApplet(tab("s", in: separate)), "a workspace with its own profile has its own six places")
    XCTAssertEqual(actions.appletPlacesLeft(in: separate), 6)
  }

  func testAWorkspaceWithItsOwnProfileHasItsOwnSet() {
    let shared = actions.addApplet(url: URL(string: "https://linear.app")!, open: false)!
    let separate = Fixture.workspace("Separate", in: library)
    separate.profileID = separate.id
    let mine = tab("mine", in: separate)
    XCTAssertTrue(actions.pinAsApplet(mine))
    XCTAssertEqual(mine.appletScope, .profile(separate.id))
    XCTAssertEqual(library.applets(for: separate), [mine])
    XCTAssertEqual(library.applets(for: ws), [shared], "the shared set doesn't have it")
    XCTAssertEqual(library.applets(for: other), [shared], "every shared-profile workspace has the shared set")
    // Opened from a workspace that doesn't show its set (a notification click): it goes to one that does.
    actions.goToApplet(mine)
    XCTAssertTrue(library.currentWorkspace === separate)
    XCTAssertTrue(library.activeApplet === mine)
    actions.goToApplet(shared)
    XCTAssertEqual(library.currentWorkspace?.appletScope, .shared)
    XCTAssertTrue(library.activeApplet === shared)
    // Separate Profiles off: the shared set; the own set is kept for when it's on again.
    actions.goToWorkspace(separate)
    actions.goToApplet(mine)
    actions.editWorkspace(separate, ownProfile: false)
    XCTAssertNil(library.activeApplet, "its own applet closes")
    XCTAssertEqual(library.applets(for: separate), [shared])
    XCTAssertEqual(library.applets(in: .profile(separate.id)), [mine])
    actions.editWorkspace(separate, ownProfile: true)
    XCTAssertEqual(library.applets(for: separate), [mine])
  }

  func testPickingAnAppThatIsOpenPinsThatPageOutOfTheList() {
    let gh1 = Fixture.tab("https://github.com/dewbrowser/old", title: "old", in: ws)
    let gh2 = Fixture.tab("https://github.com/dewbrowser", title: "recent", in: ws)
    let other = tab("other")
    gh1.lastAccessed = Date().addingTimeInterval(-600)
    gh2.lastAccessed = Date().addingTimeInterval(-60)
    actions.goToTab(other)
    let github = AppletPicker.sections(query: "github", history: [], pinnedURLs: []).first!.choices.first { $0.name == "GitHub" }!
    let applet = actions.addApplet(github)
    XCTAssertTrue(applet === gh2, "the most recently used GitHub page")
    XCTAssertTrue(gh2.isApplet)
    XCTAssertEqual(ws.tabs.map(\.title), ["old", "other"], "out of the list: no duplicate")
    XCTAssertTrue(library.activeApplet === gh2, "and opened")
    // Nothing open for it: a new applet.
    let figma = AppletPicker.sections(query: "figma", history: [], pinnedURLs: []).first!.choices.first { $0.name == "Figma" }!
    let new = actions.addApplet(figma)!
    XCTAssertEqual(new.url?.host(), "www.figma.com")
    XCTAssertNil(new.appletOrigin)
    XCTAssertEqual(ws.tabs.count, 2)
  }

  func testUnpinningSlackClearsItsRecordAndPickingItAgainReusesTheWorkspacePage() {
    let slack = Fixture.tab("https://example-team.slack.com/messages/general", title: "Slack", in: ws)
    XCTAssertTrue(actions.pinAsApplet(slack))
    actions.unpinApplet(slack)
    XCTAssertTrue(library.allApplets.isEmpty)
    XCTAssertNil(slack.appletScope)
    XCTAssertTrue(slack.workspace === ws)
    let choice = AppletPicker.sections(query: "slack", history: [],
                                      pinnedURLs: library.applets(for: ws).compactMap(\.url)).last!.choices.first!
    XCTAssertFalse(choice.isPinned)
    XCTAssertTrue(actions.addApplet(choice) === slack)
    XCTAssertEqual(library.allApplets, [slack])
    XCTAssertFalse(ws.tabs.contains(slack), "the existing Slack page moved, rather than opening a duplicate")
  }

  func testUnpinningPutsAPinnedPageBackWhereItWas() {
    let a = tab("a"), b = tab("b"), c = tab("c")
    let c1 = tab("c1", parent: c)
    let d = tab("d")
    func order() -> [String] { ws.tabs.map { ($0.parent == nil ? "" : "↳") + ($0.title ?? "") } }

    XCTAssertTrue(actions.pinAsApplet(b))
    actions.unpinApplet(b)
    XCTAssertEqual(order(), ["a", "b", "c", "↳c1", "d"], "after the page it followed")

    XCTAssertTrue(actions.pinAsApplet(c))
    XCTAssertEqual(order(), ["a", "b", "c1", "d"], "its subpage stays, outdented")
    actions.unpinApplet(c)
    XCTAssertEqual(order(), ["a", "b", "c", "c1", "d"])

    XCTAssertTrue(actions.pinAsApplet(a))
    actions.unpinApplet(a)
    XCTAssertEqual(order(), ["a", "b", "c", "c1", "d"], "it was first")

    XCTAssertTrue(actions.pinAsApplet(d))       // follows c1
    ws.removeFromTabs(c1)
    actions.unpinApplet(d)
    XCTAssertEqual(order(), ["a", "b", "c", "d"], "the page it followed is gone: the bottom")

    XCTAssertTrue(actions.pinAsApplet(b))       // follows a
    actions.goToWorkspace(other)
    actions.unpinApplet(b)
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

    XCTAssertTrue(actions.pinAsApplet(b2))
    XCTAssertEqual(b2.appletOrigin, AppletOrigin(workspaceID: ws.id, previousTabID: a.id, parentTabID: b.id, previousSiblingID: b1.id))
    XCTAssertEqual(order(), ["a", "b", "↳b1", "↳b3", "c"])
    actions.unpinApplet(b2)
    XCTAssertEqual(order(), ["a", "b", "↳b1", "↳b2", "↳b3", "c"], "a subpage again, after the subpage it followed")
    XCTAssertTrue(b2.parent === b)

    XCTAssertTrue(actions.pinAsApplet(b1))
    actions.unpinApplet(b1)
    XCTAssertEqual(order(), ["a", "b", "↳b1", "↳b2", "↳b3", "c"], "it was the first")

    XCTAssertTrue(actions.pinAsApplet(b3))
    actions.unpinApplet(b3)
    XCTAssertEqual(order(), ["a", "b", "↳b1", "↳b2", "↳b3", "c"], "it was the last")

    XCTAssertTrue(actions.pinAsApplet(b2))
    actions.moveTab(b, relativeTo: c, isAbove: false)
    XCTAssertEqual(order(), ["a", "c", "b", "↳b1", "↳b3"])
    actions.unpinApplet(b2)
    XCTAssertEqual(order(), ["a", "c", "b", "↳b1", "↳b2", "↳b3"], "its parent moved: it follows it")

    XCTAssertTrue(actions.pinAsApplet(b2))
    actions.removeTab(b1)
    actions.unpinApplet(b2)
    XCTAssertEqual(order(), ["a", "c", "b", "↳b3", "↳b2"], "the subpage it followed is gone: the last")
  }

  func testUnpinningTheOpenSubpageShowsItUnderItsParent() {
    let a = tab("a")
    let a1 = tab("a1", parent: a)
    tab("a2", parent: a)
    tab("b")
    actions.goToTab(a1)
    XCTAssertTrue(actions.pinAsApplet(a1))
    XCTAssertTrue(library.activeApplet === a1)
    actions.toggleCollapse(a)
    XCTAssertTrue(a.collapseChildren)
    actions.unpinApplet(a1)
    XCTAssertEqual(order(), ["a", "↳a1", "↳a2", "b"])
    XCTAssertNil(library.activeApplet)
    XCTAssertTrue(ws.primaryTab === a1, "still on screen, now as the main page")
    XCTAssertTrue(a1.isActiveInTabList)
    XCTAssertFalse(a.collapseChildren, "its collapsed parent opens to show it")
  }

  func testUnpinningASubpageWhoseParentBecameASubpageGoesUnderTheNewParent() {
    let a = tab("a"), b = tab("b")
    let b1 = tab("b1", parent: b), b2 = tab("b2", parent: b)
    tab("c")
    XCTAssertTrue(actions.pinAsApplet(b1))
    actions.makeSubtab(b)   // b and its subpages go under a (one level of subpages)
    XCTAssertEqual(order(), ["a", "↳b", "↳b2", "c"])
    actions.unpinApplet(b1)
    XCTAssertEqual(order(), ["a", "↳b", "↳b1", "↳b2", "c"], "right after its old parent, where it was")
    XCTAssertTrue(b1.parent === a)

    XCTAssertTrue(actions.pinAsApplet(b2))
    actions.unpinApplet(b2)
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
    XCTAssertTrue(actions.pinAsApplet(b2))   // follows b1
    actions.removeTab(b1)
    actions.makeSubtab(b)                   // b and b3 go under a
    XCTAssertEqual(order(), ["a", "↳a1", "↳b", "↳b3", "c"])
    actions.unpinApplet(b2)
    XCTAssertEqual(order(), ["a", "↳a1", "↳b", "↳b2", "↳b3", "c"], "with its old family, not after all of a's subpages")
  }

  func testUnpinningASubpageOfASidePageGoesBackToTheSideList() {
    let a = tab("a"), s = tab("s")
    let s1 = tab("s1", parent: s)
    actions.goToTab(a)
    actions.toggleTabInSideView(s)
    XCTAssertTrue(s1.displayInSideView, "the subpage went with it")
    XCTAssertTrue(actions.pinAsApplet(s1))
    XCTAssertFalse(s1.displayInSideView)
    actions.unpinApplet(s1)
    XCTAssertTrue(s1.parent === s)
    XCTAssertTrue(s1.displayInSideView, "in its parent's list")
    XCTAssertEqual(ws.secondaryTabs, [s, s1])
    XCTAssertTrue(ws.primaryTab === a, "a side page never becomes the main page")

    // Open when unpinned: it shows in the right panel.
    actions.goToTab(a)
    XCTAssertTrue(actions.pinAsApplet(s1))
    actions.goToApplet(s1)
    actions.unpinApplet(s1)
    XCTAssertNil(library.activeApplet)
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
    XCTAssertTrue(actions.pinAsApplet(b1))
    actions.moveTab(b, to: other)
    actions.unpinApplet(b1)
    XCTAssertTrue(b1.workspace === other)
    XCTAssertEqual(order(other), ["o", "b", "↳b1", "↳b2"])
    XCTAssertEqual(effects.toasts.last?.title, "Back in O")
  }

  func testUnpinningASubpageWhoseParentIsGoneLeavesItWhereItWasAsAPage() {
    tab("a")
    let b = tab("b")
    let b1 = tab("b1", parent: b), b2 = tab("b2", parent: b)
    tab("c")

    // Its parent was pinned too (its other subpages outdented in place): after the subpage it followed.
    XCTAssertTrue(actions.pinAsApplet(b2))
    XCTAssertTrue(actions.pinAsApplet(b))
    XCTAssertEqual(order(), ["a", "b1", "c"])
    actions.unpinApplet(b2)
    XCTAssertEqual(order(), ["a", "b1", "b2", "c"])
    XCTAssertNil(b2.parent)
    actions.unpinApplet(b)
    actions.makeSubtab(b1)
    actions.makeSubtab(b2)
    XCTAssertEqual(order(), ["a", "b", "↳b1", "↳b2", "c"])

    // Its parent was closed (with its other subpages): where the family was.
    XCTAssertTrue(actions.pinAsApplet(b2))
    actions.removeTab(b)
    XCTAssertEqual(order(), ["a", "c"])
    actions.unpinApplet(b2)
    XCTAssertEqual(order(), ["a", "b2", "c"])
    XCTAssertNil(b2.parent)

    // The family was first.
    let d = tab("d")
    let d1 = tab("d1", parent: d)
    actions.moveTab(d, to: 0)
    actions.moveTab(d1, to: 1)
    XCTAssertEqual(order(), ["d", "↳d1", "a", "b2", "c"])
    XCTAssertTrue(actions.pinAsApplet(d1))
    actions.removeTab(d)
    actions.unpinApplet(d1)
    XCTAssertEqual(order(), ["d1", "a", "b2", "c"])
  }

  func testUnpinningAPinnedPageFromItsWorkspaceRestoresItsPlace() {
    let a = tab("a"), b = tab("b")
    tab("c")
    XCTAssertTrue(actions.pinAsApplet(a))
    actions.goToTab(b)
    actions.unpinApplet(a)
    XCTAssertFalse(a.isApplet)
    XCTAssertTrue(a.workspace === ws)
    XCTAssertEqual(ws.tabs.map(\.title), ["a", "b", "c"], "back where it was (first)")
    XCTAssertTrue(ws.primaryTab === b, "a background applet doesn't take the main pane")
    XCTAssertTrue(library.allApplets.isEmpty)
  }

  func testUnpinningTheOpenAppletKeepsItOnScreenAsTheMainPage() {
    tab("a")
    let slack = actions.addApplet(url: URL(string: "https://app.slack.com/client")!, title: "Slack")!
    XCTAssertTrue(library.activeApplet === slack, "a picked app opens at once")
    actions.unpinApplet(slack)
    XCTAssertNil(library.activeApplet)
    XCTAssertTrue(ws.primaryTab === slack)
    XCTAssertTrue(slack.isActiveInTabList)
    XCTAssertEqual(ws.tabs.last, slack)
  }

  func testGoingToAPageOrAnotherWorkspaceClosesTheOpenApplet() {
    let a = tab("a"), b = tab("b")
    tab("o", in: other)
    actions.goToTab(a)
    let applet = actions.addApplet(url: URL(string: "https://linear.app")!)!

    XCTAssertTrue(library.activeApplet === applet)
    actions.goToTab(a)
    XCTAssertNil(library.activeApplet, "clicking the (pseudo-active) page underneath")
    XCTAssertTrue(a.isActiveInTabList)

    actions.goToApplet(applet)
    actions.goToTab(b)
    XCTAssertNil(library.activeApplet, "another page")
    XCTAssertTrue(ws.primaryTab === b)

    actions.goToApplet(applet)
    actions.goToNextTab()
    XCTAssertNil(library.activeApplet, "↓")

    actions.goToApplet(applet)
    actions.newPage(openCommandBar: false)
    XCTAssertNil(library.activeApplet, "⌘T")

    actions.goToApplet(applet)
    actions.createTab(in: ws, url: URL(string: "https://new.com")!, switchToTab: true)
    XCTAssertNil(library.activeApplet, "a new page switched to")

    actions.goToApplet(applet)
    actions.goToWorkspace(other)
    XCTAssertNil(library.activeApplet, "another workspace")
    XCTAssertTrue(applet.isApplet, "still pinned")
  }

  /// ⌘T from an applet, then Esc: the applet is open again over the page it was over, not a page of the list.
  func testAnUnusedNewPageGoesBackToTheAppletItWasOpenedFrom() {
    tab("a"); let b = tab("b")
    let applet = actions.addApplet(url: URL(string: "https://linear.app")!, open: false)!
    actions.goToTab(b)
    actions.goToApplet(applet)
    let fresh = actions.newPage(openCommandBar: false)!
    XCTAssertNil(library.activeApplet)
    actions.removeTab(fresh, userInitiated: false, canUndo: false)
    XCTAssertTrue(library.activeApplet === applet)
    XCTAssertTrue(ws.primaryTab === b, "the page under it is the one that was there")

    // Unpinned meanwhile: the page that was under it.
    let again = actions.newPage(openCommandBar: false)!
    XCTAssertNil(library.activeApplet)
    actions.unpinApplet(applet)
    actions.removeTab(again, userInitiated: false, canUndo: false)
    XCTAssertNil(library.activeApplet)
    XCTAssertTrue(ws.primaryTab === b)
  }

  /// A workspace with no pages: the applet alone is where ⌘T came from.
  func testAnUnusedNewPageGoesBackToTheAppletOfAWorkspaceWithoutPages() {
    let applet = actions.addApplet(url: URL(string: "https://linear.app")!, open: true)!
    XCTAssertTrue(library.activeApplet === applet)
    let fresh = actions.newPage(openCommandBar: false)!
    XCTAssertNil(library.activeApplet)
    actions.discardNewPage(fresh)
    XCTAssertTrue(library.activeApplet === applet)
    XCTAssertNil(ws.primaryTab)
    XCTAssertTrue(ws.tabs.isEmpty)
  }

  /// From a page, the applet seen earlier doesn't come back.
  func testAnUnusedNewPageOpenedFromAPageDoesNotOpenAnApplet() {
    let a = tab("a")
    let applet = actions.addApplet(url: URL(string: "https://linear.app")!, open: false)!
    actions.goToApplet(applet)
    actions.goToTab(a)
    let fresh = actions.newPage(openCommandBar: false)!
    actions.removeTab(fresh, userInitiated: false, canUndo: false)
    XCTAssertNil(library.activeApplet)
    XCTAssertTrue(ws.primaryTab === a)
  }

  func testGoingToAnAppletThroughGoToTabOpensIt() {
    tab("a")
    let applet = actions.addApplet(url: URL(string: "https://linear.app")!, open: false)!
    XCTAssertNil(library.activeApplet)
    actions.goToTab(applet)
    XCTAssertTrue(library.activeApplet === applet)
    XCTAssertTrue(effects.activated.last === applet)
  }

  func testAPrivateWorkspaceShowsTheSharedSetOnlyToOpen() {
    let incognito = Fixture.workspace("Private", in: library)
    incognito.isPrivate = true
    XCTAssertFalse(actions.showsApplets(in: incognito), "no applet: its place stays empty (nothing is added there)")
    let applet = actions.addApplet(url: URL(string: "https://linear.app")!)!
    XCTAssertTrue(library.activeApplet === applet)
    actions.editWorkspace(ws, isPrivate: true)
    XCTAssertTrue(library.activeApplet === applet, "turning Incognito on keeps the shared applet open")
    XCTAssertEqual(library.applets(for: ws), [applet])
    XCTAssertTrue(actions.showsApplets(in: ws))
    XCTAssertFalse(actions.editsApplets(in: ws))
    XCTAssertEqual(actions.appletPlacesLeft, 0)
    XCTAssertNil(actions.addApplet(url: URL(string: "https://x.com")!))
    XCTAssertFalse(actions.canPinAsApplet(tab("a")))
    XCTAssertFalse(actions.canUnpinApplet(applet, into: ws))
    actions.unpinApplet(applet)
    XCTAssertTrue(applet.isApplet, "never unpinned into a private workspace")
    actions.leaveApplet()
    actions.goToApplet(applet)
    XCTAssertTrue(library.currentWorkspace === ws, "opened in the private workspace")
    XCTAssertTrue(library.activeApplet === applet)
  }

  func testASharedAppletOpenedFromAnotherSetsWorkspaceSkipsPrivateOnes() {
    let applet = actions.addApplet(url: URL(string: "https://linear.app")!, open: false)!
    let incognito = Fixture.workspace("Private", in: library)
    incognito.isPrivate = true
    let separate = Fixture.workspace("Separate", in: library)
    separate.profileID = separate.id
    ws.liveState.lastAccessed = Date().addingTimeInterval(-600)
    other.liveState.lastAccessed = Date().addingTimeInterval(-1200)
    incognito.liveState.lastAccessed = Date()
    actions.goToWorkspace(separate)
    actions.goToApplet(applet)
    XCTAssertTrue(library.currentWorkspace === ws, "a notification click goes to a workspace that isn't private")
    XCTAssertTrue(library.activeApplet === applet)
  }

  func testAnAppletPinnedElsewhereUnpinsBackThereFromAPrivateWorkspace() {
    let a = tab("a", in: other)
    XCTAssertTrue(actions.pinAsApplet(a))
    actions.editWorkspace(ws, isPrivate: true)
    actions.unpinApplet(a, otherwise: ws)
    XCTAssertTrue(a.workspace === other, "back where it was, not into the private workspace")
  }

  func testLibraryFindsAppletsById() {
    let a = tab("a")
    XCTAssertTrue(actions.pinAsApplet(a))
    XCTAssertTrue(library.tab(withID: a.id) === a)
    XCTAssertFalse(library.allTabs.contains(a), "applets aren't workspace pages")
  }

  func testAppletTitleChangesAreRecordedAsAppletChangesNotAsLibraryChanges() {
    let a = tab("a")
    XCTAssertTrue(actions.pinAsApplet(a))
    _ = library.changeLog.drain()
    a.title = "Renamed"
    let drained = library.changeLog.drain()
    XCTAssertFalse(drained.applets.isEmpty)
    XCTAssertFalse(drained.library)
    XCTAssertTrue(drained.tabs.isEmpty)
  }

  // MARK: Reordering

  private func fourApplets() -> [BrowserTab] {
    ["a", "b", "c", "d"].map { name in
      let tile = actions.addApplet(url: URL(string: "https://\(name).com")!, title: name, open: false)
      XCTAssertNotNil(tile, name)
      return tile!
    }
  }

  func testDraggingAnAppletProjectsItAtThePlaceUnderThePointerAndDropsItThere() throws {
    let tiles = fourApplets()
    let session = try XCTUnwrap(AppletDragSession(draggingApplet: tiles[0]))
    XCTAssertEqual(session.targetIndex, 0)
    XCTAssertFalse(session.update(overPlace: 0), "over its own place: nothing moves")
    XCTAssertTrue(session.update(overPlace: 2), "over the third tile: it takes that place")
    XCTAssertEqual(session.projected(library.applets(in: .shared)).map(\.title), ["b", "c", "a", "d"])
    XCTAssertFalse(session.update(overPlace: 2), "resting there (now its own place): no change")
    XCTAssertEqual(library.applets(in: .shared).map(\.title), ["a", "b", "c", "d"], "nothing moves before the drop")
    _ = library.changeLog.drain()
    session.drop(in: library)
    XCTAssertEqual(library.applets(in: .shared).map(\.title), ["b", "c", "a", "d"])
    XCTAssertFalse(library.changeLog.drain().applets.isEmpty, "stored")
  }

  func testDraggingAnAppletBackwardsAndToTheLastPlace() throws {
    let tiles = fourApplets()
    let back = try XCTUnwrap(AppletDragSession(draggingApplet: tiles[3]))
    back.update(overPlace: 1)
    XCTAssertEqual(back.projected(library.applets(in: .shared)).map(\.title), ["a", "d", "b", "c"])
    back.drop(in: library)
    XCTAssertEqual(library.applets(in: .shared).map(\.title), ["a", "d", "b", "c"])
    let last = try XCTUnwrap(AppletDragSession(draggingApplet: tiles[0]))
    last.update(overPlace: 3)
    last.drop(in: library)
    XCTAssertEqual(library.applets(in: .shared).map(\.title), ["d", "b", "c", "a"])
  }

  func testTheDraggedAppletsProjectionLeavesOtherSetsAlone() throws {
    let tiles = fourApplets()
    let session = try XCTUnwrap(AppletDragSession(draggingApplet: tiles[1]))
    session.update(overPlace: 3)
    let otherSet = [Fixture.tab("https://x.com", title: "x", in: other)]
    XCTAssertEqual(session.projected(otherSet).map(\.title), ["x"])
    XCTAssertNil(AppletDragSession(draggingApplet: tab("page")), "a page isn't an applet")
  }

  // MARK: Unpinning by drag (the page goes where it's dropped)

  /// The applet as a page drag over the list, with its slot (what `DragController` builds off the tiles).
  private func listDrag(_ applet: BrowserTab, slot: DropSlot?, sub: Bool = false, target: SidebarDropTarget? = nil) -> TabDragSession {
    let session = TabDragSession(draggingTab: applet)
    session.draggedPosition = slot
    session.draggedIsSubTab = sub
    session.hoveredTarget = target
    return session
  }

  func testDraggedOffTheTilesAnAppletIsUnpinnedWhereItIsDroppedNotWhereItCameFrom() {
    let a = tab("a")
    tab("b")
    let c = tab("c")
    XCTAssertTrue(actions.pinAsApplet(a))
    XCTAssertEqual(ws.tabs.map(\.title), ["b", "c"])
    let outcome = TabDropResolver.dropAppletOnList(listDrag(a, slot: DropSlot(tab: c, above: false)), in: ws, actions: actions)
    XCTAssertEqual(outcome, .unpinnedApplet)
    XCTAssertFalse(a.isApplet)
    XCTAssertTrue(library.applets(in: .shared).isEmpty)
    XCTAssertEqual(ws.tabs.map(\.title), ["b", "c", "a"], "below c, where it was dropped (Unpin would put it first)")
    XCTAssertNil(a.appletOrigin)
  }

  func testDroppedIndentedItBecomesASubpageAndAmongSidePagesASidePage() {
    let a = tab("a"), b = tab("b"), s = tab("s")
    actions.toggleTabInSideView(s)
    XCTAssertTrue(s.displayInSideView)
    let x = actions.addApplet(url: URL(string: "https://x.com")!, title: "x", open: false)!
    TabDropResolver.dropAppletOnList(listDrag(x, slot: DropSlot(tab: a, above: false), sub: true), in: ws, actions: actions)
    XCTAssertTrue(x.parent === a, "indented below a: its subpage")
    XCTAssertEqual(ws.primaryTabs.map(\.title), ["a", "x", "b"])
    let y = actions.addApplet(url: URL(string: "https://y.com")!, title: "y", open: false)!
    TabDropResolver.dropAppletOnList(listDrag(y, slot: DropSlot(tab: s, above: true)), in: ws, actions: actions)
    XCTAssertTrue(y.displayInSideView, "among the side pages: a side page")
    XCTAssertEqual(ws.secondaryTabs.map(\.title), ["y", "s"])
  }

  func testDroppedOnAnEmptySideSectionItBecomesASidePage() {
    tab("a")
    let x = actions.addApplet(url: URL(string: "https://x.com")!, title: "x", open: false)!
    TabDropResolver.dropAppletOnList(listDrag(x, slot: nil, target: .emptyArea(.side)), in: ws, actions: actions)
    XCTAssertFalse(x.isApplet)
    XCTAssertTrue(x.displayInSideView)
  }

  func testNoPlaceOrAnotherSetLeavesItPinned() {
    let x = actions.addApplet(url: URL(string: "https://x.com")!, title: "x", open: false)!
    XCTAssertEqual(TabDropResolver.dropAppletOnList(listDrag(x, slot: nil), in: ws, actions: actions), .cancelled)
    other.profileID = other.id
    let o = tab("o", in: other)
    XCTAssertEqual(TabDropResolver.dropAppletOnList(listDrag(x, slot: DropSlot(tab: o, above: true)), in: other, actions: actions), .cancelled,
                   "a workspace with its own set")
    XCTAssertTrue(x.isApplet)
    XCTAssertEqual(library.applets(in: .shared), [x])
  }

  func testAnArchivedWorkspaceLeavesItPinnedWithItsOrigin() throws {
    let a = tab("a")
    _ = tab("b")
    XCTAssertTrue(actions.pinAsApplet(a))
    let origin = try XCTUnwrap(a.appletOrigin)
    ws.archivedTimestamp = Date()
    actions.unpinApplet(a, into: ws)
    XCTAssertTrue(a.isApplet, "an archived workspace can't take it")
    XCTAssertEqual(a.appletOrigin, origin, "and it still goes back where it was with Unpin")
  }

  func testTheOpenAppletDroppedInTheListStaysOnScreenAsThePage() {
    let a = tab("a"), b = tab("b")
    actions.goToTab(a)
    let x = actions.addApplet(url: URL(string: "https://x.com")!, title: "x")!
    XCTAssertTrue(library.activeApplet === x)
    TabDropResolver.dropAppletOnList(listDrag(x, slot: DropSlot(tab: b, above: true)), in: ws, actions: actions)
    XCTAssertNil(library.activeApplet)
    XCTAssertTrue(ws.primaryTab === x, "still on screen, now as the main page")
    XCTAssertEqual(ws.tabs.map(\.title), ["a", "x", "b"])
  }

  func testMoveAppletClampsAndRecordsOnlyARealMove() {
    let tiles = fourApplets()
    _ = library.changeLog.drain()
    library.moveApplet(tiles[2], to: 2)
    XCTAssertTrue(library.changeLog.drain().applets.isEmpty, "same place: nothing to store")
    library.moveApplet(tiles[0], to: 99)
    XCTAssertEqual(library.applets(in: .shared).map(\.title), ["b", "c", "d", "a"])
    library.moveApplet(tiles[0], to: -3)
    XCTAssertEqual(library.applets(in: .shared).map(\.title), ["a", "b", "c", "d"])
  }
}

@MainActor
final class AppletPersistenceTests: XCTestCase {
  private func makeStore() throws -> (SessionStore, BrowserLibrary, AppDatabase, BrowserActions) {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "applets-db-\(UUID())")!))
    return (store, library, db, actions)
  }

  func testAppletsRoundTripInOrderAndPinnedPagesLeaveTheTabTable() async throws {
    let (store, library, db, actions) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    let a = Fixture.tab("https://a.com", title: "A", in: ws)
    let b = Fixture.tab("https://b.com", title: "B", in: ws)
    Fixture.tab("https://c.com", title: "C", in: ws)
    await store.waitForWrites()
    XCTAssertTrue(actions.pinAsApplet(b))
    XCTAssertTrue(actions.pinAsApplet(a, at: 0))
    let linear = actions.addApplet(url: URL(string: "https://linear.app")!, title: "Linear", open: false)!
    linear.faviconURL = URL(string: "https://linear.app/favicon.ico")
    store.flushSynchronously()
    let rows = try await db.writer.read { db in try String.fetchAll(db, sql: "SELECT title FROM tab ORDER BY sortKey") }
    XCTAssertEqual(rows, ["C"], "pinned pages have no tab row")

    let loaded = try SessionStore.loadLibrary(from: db)
    let applets = loaded.applets(in: .shared)
    XCTAssertEqual(applets.map(\.title), ["A", "B", "Linear"])
    XCTAssertEqual(applets.map(\.id), [a.id, b.id, linear.id])
    XCTAssertEqual(applets[2].faviconURL?.absoluteString, "https://linear.app/favicon.ico")
    XCTAssertTrue(applets.allSatisfy { $0.isApplet && $0.workspace == nil })
    XCTAssertEqual(applets[1].appletOrigin, AppletOrigin(workspaceID: ws.id, previousTabID: a.id))
    XCTAssertNil(applets[2].appletOrigin)
    XCTAssertEqual(loaded.workspaces.first?.tabs.map(\.title), ["C"])
    XCTAssertNil(loaded.activeApplet, "the open applet isn't restored: launch shows the workspace's page")
  }

  func testAReorderedSetIsStoredInItsNewOrder() async throws {
    let (store, library, db, actions) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    let tiles = ["A", "B", "C"].map { actions.addApplet(url: URL(string: "https://\($0.lowercased()).com")!, title: $0, open: false)! }
    store.flushSynchronously()
    let session = try XCTUnwrap(AppletDragSession(draggingApplet: tiles[2]))
    session.update(overPlace: 0)
    session.drop(in: library)
    store.flushSynchronously()
    XCTAssertEqual(try SessionStore.loadLibrary(from: db).applets(in: .shared).map(\.title), ["C", "A", "B"])
  }

  func testUnpinningWritesThePageBackAndEmptiesTheApplets() async throws {
    let (store, library, db, actions) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    let a = Fixture.tab("https://a.com", title: "A", in: ws)
    Fixture.tab("https://b.com", title: "B", in: ws)
    XCTAssertTrue(actions.pinAsApplet(a))
    store.flushSynchronously()
    actions.unpinApplet(a)
    store.flushSynchronously()
    let loaded = try SessionStore.loadLibrary(from: db)
    XCTAssertTrue(loaded.allApplets.isEmpty)
    XCTAssertEqual(loaded.workspaces.first?.tabs.map(\.title), ["A", "B"], "back where it was")
    let stored = try await db.writer.read { db in try AppletRecord.fetchCount(db) }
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
    XCTAssertTrue(actions.pinAsApplet(a2))
    store.flushSynchronously()

    let loaded = try SessionStore.loadLibrary(from: db)
    let applet = try XCTUnwrap(loaded.applets(in: .shared).first)
    XCTAssertEqual(applet.appletOrigin, AppletOrigin(workspaceID: ws.id, previousTabID: nil, parentTabID: a.id, previousSiblingID: a1.id))
    let loadedWorkspace = try XCTUnwrap(loaded.workspaces.first)
    loaded.currentWorkspace = loadedWorkspace
    let relaunched = BrowserActions(library: loaded, preferences: Preferences(defaults: UserDefaults(suiteName: "applets-db-\(UUID())")!))
    relaunched.unpinApplet(applet)
    XCTAssertEqual(loadedWorkspace.tabs.map { ($0.parent == nil ? "" : "↳") + ($0.title ?? "") }, ["A", "↳A1", "↳A2", "B"])
  }

  func testAnAppletAlsoStoredAsAPageStaysAPage() async throws {
    let (store, library, db, _) = try makeStore()
    let ws = Fixture.workspace("W", in: library)
    let a = Fixture.tab("https://a.com", title: "A", in: ws)
    store.flushSynchronously()
    let row = AppletRecord(id: a.id.uuidString, url: a.url?.absoluteString, title: "A", createdAt: Date())
    try await db.writer.write { db in try row.insert(db) }
    let loaded = try SessionStore.loadLibrary(from: db)
    XCTAssertTrue(loaded.allApplets.isEmpty)
    XCTAssertEqual(loaded.workspaces.first?.tabs.count, 1)
  }
}

@MainActor
final class AppletSetsPersistenceTests: XCTestCase {
  func testEachSetIsStoredAndASetOfAGoneWorkspaceIsDropped() async throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "applets-sets-\(UUID())")!))
    let ws = Fixture.workspace("W", in: library)
    let separate = Fixture.workspace("Separate", in: library)
    separate.profileID = separate.id
    let gone = Fixture.workspace("Gone", in: library)
    gone.profileID = gone.id
    library.currentWorkspace = ws
    XCTAssertNotNil(actions.addApplet(url: URL(string: "https://linear.app")!, open: false))
    XCTAssertTrue(actions.pinAsApplet(Fixture.tab("https://mine.com", title: "Mine", in: separate)))
    XCTAssertTrue(actions.pinAsApplet(Fixture.tab("https://gone.com", title: "Gone", in: gone)))
    store.flushSynchronously()
    library.removeFromWorkspaces(gone)
    store.flushSynchronously()
    XCTAssertEqual(try SessionStore.loadLibrary(from: db).applets(in: .profile(gone.id)).map(\.title), ["Gone"],
                   "a profile outlives its workspace, with its set")
    library.removeProfile(gone.id)
    store.flushSynchronously()
    let loaded = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(loaded.applets(in: .shared).map { $0.url?.host() }, ["linear.app"])
    XCTAssertEqual(loaded.applets(in: .profile(separate.id)).map(\.title), ["Mine"])
    XCTAssertTrue(loaded.applets(in: .profile(gone.id)).isEmpty, "the set of a profile that's gone")
  }
}

@MainActor
final class AppletRuntimeTests: XCTestCase {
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
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "applets-rt-\(UUID())")!),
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
    XCTAssertTrue(actions.pinAsApplet(page))
    XCTAssertTrue(runtime.browser(for: page) === handle, "no reload: the same browser")
    XCTAssertEqual(runtime.expectedProfile(for: page), .shared)
    let applet = actions.addApplet(url: URL(string: "https://linear.app")!)!
    runtime.ensureBrowser(for: applet)
    XCTAssertEqual(mock(applet).profile, .shared)
  }

  func testAnOwnProfileWorkspacesAppletLoadsInThatProfile() {
    let separate = Workspace(title: "Separate")
    library.addToWorkspaces(separate)
    separate.profileID = separate.id
    let page = actions.createTab(in: separate, url: URL(string: "https://a.com")!)!
    let handle = runtime.ensureBrowser(for: page)
    XCTAssertTrue(actions.pinAsApplet(page))
    XCTAssertEqual(runtime.expectedProfile(for: page), .isolated(id: separate.id.uuidString))
    XCTAssertTrue(runtime.browser(for: page) === handle, "same profile: same browser")
    actions.editWorkspace(separate, ownProfile: false)
    XCTAssertEqual(runtime.expectedProfile(for: page), .isolated(id: separate.id.uuidString), "an applet keeps its set's profile")
  }

  /// With Peek off for applets (Preferences › External links; on, `testAnAppletsLinkOpensInPeek…`).
  func testAnAppletsLinksOpenAsTopLevelPagesOfTheCurrentWorkspace() async {
    actions.preferences.peekAppletLinks = false
    let applet = actions.addApplet(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: applet)
    mock(applet).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newForegroundTab)
    await Task.yield(); try? await Task.sleep(for: .milliseconds(10))
    XCTAssertEqual(ws.tabs.count, 1)
    let page = ws.tabs[0]
    XCTAssertNil(page.parent, "not a subpage of the applet")
    XCTAssertEqual(page.url?.host(), "b.com")
    XCTAssertTrue(ws.primaryTab === page)
    XCTAssertNil(library.activeApplet, "the new page is shown")
    XCTAssertTrue(applet.children.isEmpty)
  }

  func testDewAgentIsOffOnASharedAppletWhileAPrivateWorkspaceIsCurrent() {
    let applet = actions.addApplet(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: applet)
    XCTAssertFalse(runtime.dewAgentIsOff(on: applet))
    actions.editWorkspace(ws, isPrivate: true)
    XCTAssertTrue(runtime.dewAgentIsOff(on: applet), "shown in a private workspace")
    XCTAssertFalse(runtime.isPrivate(applet), "the applet itself isn't private")
    let page = actions.createTab(in: ws, url: URL(string: "https://p.com")!)!
    XCTAssertTrue(runtime.dewAgentIsOff(on: page))
    actions.editWorkspace(ws, isPrivate: false)
    XCTAssertFalse(runtime.dewAgentIsOff(on: applet))
  }

  /// A shared applet open in a private workspace: its links behave as in any other browser.
  private func appletInAPrivateWorkspace() -> (BrowserTab, Workspace) {
    let applet = actions.addApplet(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: applet)
    let priv = actions.createPrivateWorkspace()
    _ = actions.createTab(in: priv, url: URL(string: "https://private.example")!, switchToTab: true)   // kept when left
    actions.goToApplet(applet)
    XCTAssertTrue(library.currentWorkspace === priv)
    XCTAssertTrue(library.activeApplet === applet)
    return (applet, priv)
  }

  private func settle() async {
    await Task.yield(); try? await Task.sleep(for: .milliseconds(10))
  }

  func testAnAppletsLinksInAPrivateWorkspaceOpenSignedInInANormalWorkspace() async throws {
    actions.preferences.peekAppletLinks = false   // a link's page (Peek kept as a page: `…KeptAsAPage…`)
    let (applet, priv) = appletInAPrivateWorkspace()
    // A link (target=_blank): a page of the normal workspace keeping Chrome's child (the applet's profile, its opener),
    // shown there, as a web app's link brings its browser window forward.
    mock(applet).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newForegroundTab)
    await settle()
    XCTAssertEqual(priv.tabs.count, 1, "not a private page")
    let page = try XCTUnwrap(ws.tabs.first { $0.url?.host() == "b.com" })
    XCTAssertFalse(page.isPrivatePage)
    XCTAssertEqual(runtime.browser(for: page)?.profile, .shared, "signed in, in the applet's profile")
    XCTAssertTrue(page.liveState.opener === applet)
    XCTAssertNil(page.parent)
    XCTAssertTrue(library.currentWorkspace === ws)
    XCTAssertTrue(ws.primaryTab === page)

    // ⌘-click (in the background): there too, said in a toast; the private workspace stays current.
    actions.goToWorkspace(priv)
    actions.goToApplet(applet)
    mock(applet).simulateWindowOpen(url: URL(string: "https://c.com")!, disposition: .newBackgroundTab)
    await settle()
    let background = try XCTUnwrap(ws.tabs.first { $0.url?.host() == "c.com" })
    XCTAssertEqual(runtime.browser(for: background)?.profile, .shared)
    XCTAssertTrue(library.currentWorkspace === priv)
    XCTAssertTrue(effects.toasts.last?.title.hasPrefix("Opened in") == true)
    XCTAssertEqual(priv.tabs.count, 1)

    // A sign-in popup stays the applet's; sent to the side, it goes to the normal workspace's side with its browser.
    mock(applet).simulateWindowOpen(url: URL(string: "https://accounts.example.com")!, disposition: .newPopup)
    await settle()
    XCTAssertEqual(priv.tabs.count, 1)
    let popup = try XCTUnwrap(runtime.popupHandle(for: applet))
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

  func testAnAppletsPageSwitchedToInAnotherWorkspaceGetsNoSecondBrowser() async throws {
    let showing = ShowingEffects()
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "applets-rt-\(UUID())")!),
                                 effects: showing)
    let runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: actions.preferences, history: HistoryStore(database: db))
    runtime.linkClickModifiers = { [] }
    showing.runtime = runtime
    actions.preferences.peekAppletLinks = false
    let applet = actions.addApplet(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: applet)
    let priv = actions.createPrivateWorkspace()
    _ = actions.createTab(in: priv, url: URL(string: "https://private.example")!, switchToTab: true)
    func fromPrivate() -> MockBrowserHandle {
      actions.goToWorkspace(priv)
      actions.goToApplet(applet)
      return runtime.browser(for: applet) as! MockBrowserHandle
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
    let popup = try XCTUnwrap(runtime.popupHandle(for: applet))
    before = Set(engine.browsers.keys)
    let adopted = try XCTUnwrap(runtime.adoptPopup(popup, inSide: true, asChildOf: nil))
    XCTAssertTrue(library.currentWorkspace === ws)
    XCTAssertTrue(made(since: before).isEmpty)
    XCTAssertTrue(runtime.browser(for: adopted) === popup)
  }

  func testAnAppletsLinkFromAPrivateWorkspaceWithNoNormalOneOpensInANewWorkspace() async throws {
    actions.preferences.peekAppletLinks = false
    let applet = actions.addApplet(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: applet)
    actions.editWorkspace(ws, isPrivate: true)
    XCTAssertTrue(library.activeApplet === applet)
    mock(applet).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newForegroundTab)
    await settle()
    XCTAssertTrue(ws.tabs.isEmpty)
    let page = try XCTUnwrap(library.workspaces.flatMap(\.tabs).first { $0.url?.host() == "b.com" })
    let workspace = try XCTUnwrap(page.workspace)
    XCTAssertFalse(workspace.isPrivate)
    XCTAssertEqual(workspace.appletScope, .shared)
    XCTAssertEqual(runtime.browser(for: page)?.profile, .shared)
    XCTAssertTrue(library.currentWorkspace === workspace)
  }

  func testAnAppletsLinkFromItsMiniWindowInAPrivateWorkspaceAsksFirstThenOpensSignedIn() async throws {
    let (applet, priv) = appletInAPrivateWorkspace()
    applet.liveState.miniWindowID = UUID()
    mock(applet).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newBackgroundTab)
    await settle()
    XCTAssertEqual(host.subpageAsks.count, 1, "Open subpage?")
    XCTAssertTrue(ws.tabs.isEmpty && priv.tabs.count == 1, "nothing before the answer")
    applet.liveState.miniWindowID = nil   // the host returns the mini-window before answering yes
    host.subpageAsks[0](true)
    let page = try XCTUnwrap(ws.tabs.first { $0.url?.host() == "b.com" })
    XCTAssertEqual(runtime.browser(for: page)?.profile, .shared, "Chrome's child, signed in")
    XCTAssertTrue(library.currentWorkspace === ws, "switched to")
    XCTAssertEqual(priv.tabs.count, 1)
    // No: nothing opens. (A ⌘-click: a plain new page of a mini-window's applet Peeks there, without asking.)
    actions.goToWorkspace(priv)
    applet.liveState.miniWindowID = UUID()
    mock(applet).simulateWindowOpen(url: URL(string: "https://c.com")!, disposition: .newBackgroundTab)
    await settle()
    XCTAssertEqual(host.subpageAsks.count, 2, "Open subpage?")
    guard host.subpageAsks.count == 2 else { return }
    host.subpageAsks[1](false)
    XCTAssertFalse(library.workspaces.flatMap(\.tabs).contains { $0.url?.host() == "c.com" })
  }

  // MARK: Peek

  func testAnAppletsLinkOpensInPeekAndKeptAsAPageIsATopLevelPage() async throws {
    let applet = actions.addApplet(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: applet)
    mock(applet).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newForegroundTab)
    await settle()
    XCTAssertTrue(ws.tabs.isEmpty, "no page: a Peek")
    let peek = try XCTUnwrap(runtime.popupHandle(for: applet))
    XCTAssertTrue(runtime.isPeek(peek))
    XCTAssertTrue(library.activeApplet === applet, "the applet stays")
    let kept = try XCTUnwrap(runtime.keepPeek(peek))
    XCTAssertTrue(kept.workspace === ws)
    XCTAssertNil(kept.parent, "an applet's: a top-level page, as its links were")
    XCTAssertTrue(runtime.browser(for: kept) === peek, "the Peek's browser")
    XCTAssertTrue(kept.liveState.opener === applet)
    XCTAssertTrue(ws.primaryTab === kept)
    XCTAssertNil(library.activeApplet, "the kept page is shown")
  }

  /// A download from a Peek whose browser's id changed after it was registered (made after its card showed) still
  /// finds the page that opened it.
  func testADownloadFromAPeekWhoseBrowserIDChangedFindsItsSource() async throws {
    let applet = actions.addApplet(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: applet)
    mock(applet).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(runtime.popupHandle(for: applet) as? MockBrowserHandle)
    let registered = peek.id
    peek.simulateIdentifierDetached()
    XCTAssertNotEqual(peek.id, registered)
    XCTAssertTrue(runtime.downloadSource(peek.id)?.tab === applet, "the page that opened the Peek")
    XCTAssertTrue(runtime.downloadSource(registered)?.tab === applet)
  }

  func testAnAppletsLinkInAPrivateWorkspaceKeptAsAPageGoesSignedInToANormalWorkspace() async throws {
    let (applet, priv) = appletInAPrivateWorkspace()
    mock(applet).simulateWindowOpen(url: URL(string: "https://b.com")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(runtime.popupHandle(for: applet))
    XCTAssertTrue(runtime.isPeek(peek))
    XCTAssertEqual(peek.profile, .shared, "the applet's profile")
    let kept = try XCTUnwrap(runtime.keepPeek(peek))
    XCTAssertTrue(kept.workspace === ws, "where its links go")
    XCTAssertTrue(library.currentWorkspace === ws, "switched to")
    XCTAssertEqual(priv.tabs.count, 1)
  }

  func testAPlainClickToAnotherSiteInAnAppletPeeksAndTheAppletStays() async throws {
    let applet = actions.addApplet(url: URL(string: "https://mail.google.com/mail")!)!
    runtime.ensureBrowser(for: applet)
    mock(applet).simulateNavigation(to: URL(string: "https://mail.google.com/mail/u/0/#inbox/1")!, userGesture: true, isRedirect: false)
    XCTAssertNil(runtime.popupHandle(for: applet), "its own site: it navigates")
    mock(applet).simulateNavigation(to: URL(string: "https://news.example.com/story")!, userGesture: true, isRedirect: false)
    let peek = try XCTUnwrap(runtime.popupHandle(for: applet))
    XCTAssertTrue(runtime.isPeek(peek))
    XCTAssertEqual(mock(applet).loadedURLs.last?.host(), "mail.google.com", "the applet stays where it was")
    XCTAssertTrue(ws.tabs.isEmpty)
  }

  /// A login link to another app in an applet never turns the applet into that app.
  func testAnAppletsSignInPeekSignedInOnAnotherSiteBecomesAPageAndTheAppletStays() async throws {
    runtime.signInGrace = 0.05
    let applet = actions.addApplet(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: applet)
    mock(applet).simulateWindowOpen(url: URL(string: "https://grafana.example/login")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(runtime.popupHandle(for: applet))
    XCTAssertTrue(runtime.isPeek(peek))
    (peek as! MockBrowserHandle).simulateAddressChange(to: URL(string: "https://grafana.example/d/home")!)
    try? await Task.sleep(for: .milliseconds(200))
    XCTAssertNil(runtime.popupHandle(for: applet), "the Peek is gone")
    let page = try XCTUnwrap(ws.tabs.first { $0.url?.host() == "grafana.example" }, "the signed-in app: a page of its own")
    XCTAssertTrue(runtime.browser(for: page) === peek, "the Peek's browser, signed in")
    XCTAssertNil(page.parent)
    XCTAssertEqual(mock(applet).loadedURLs.last?.host(), "app.slack.com", "the applet stays on its site")
    XCTAssertTrue(ws.primaryTab === page)
    XCTAssertEqual(effects.toasts.last?.title, "Signed in")
  }

  /// Signed in back on the applet's own site (Slack's sign-in through its identity provider): the applet is the Peek's
  /// page, signed in; one signed in on another site never is (above).
  func testAnAppletsSignInPeekSentBackToItsSiteIsTheApplet() async throws {
    runtime.signInGrace = 0.05
    let applet = actions.addApplet(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: applet)
    let before = mock(applet)
    before.simulateWindowOpen(url: URL(string: "https://login.idp.example/login")!, disposition: .newForegroundTab)
    await settle()
    let peek = try XCTUnwrap(runtime.popupHandle(for: applet))
    XCTAssertTrue(runtime.isPeek(peek))
    (peek as! MockBrowserHandle).simulateNavigation(to: URL(string: "https://app.slack.com/client/T1")!)
    try? await Task.sleep(for: .milliseconds(200))
    XCTAssertNil(runtime.popupHandle(for: applet), "the Peek is gone")
    XCTAssertTrue(runtime.browser(for: applet) === peek, "the applet is the Peek's page, signed in")
    XCTAssertTrue(before.isClosed)
    XCTAssertTrue(ws.tabs.isEmpty, "no page added")
    XCTAssertEqual(effects.toasts.last?.title, "Signed in")
  }

  func testAnAppletsCommandClickStillOpensAPage() async throws {
    let applet = actions.addApplet(url: URL(string: "https://app.slack.com/client")!)!
    runtime.ensureBrowser(for: applet)
    runtime.linkClickModifiers = { .command }
    mock(applet).simulateWindowOpen(url: URL(string: "https://c.com")!, disposition: .newBackgroundTab)
    await settle()
    XCTAssertNil(runtime.popupHandle(for: applet))
    XCTAssertEqual(ws.tabs.first?.url?.host(), "c.com", "⌘-click: a page, on purpose")
    runtime.linkClickModifiers = { [.command, .shift] }
    mock(applet).simulateWindowOpen(url: URL(string: "https://d.com")!, disposition: .newForegroundTab)
    await settle()
    XCTAssertNil(runtime.popupHandle(for: applet), "⌘⇧-click too")
  }

  func testSuspensionKeepsApplets() {
    var applets: [BrowserTab] = []
    for i in 0..<3 {
      let applet = actions.addApplet(url: URL(string: "https://app\(i).com")!, open: false)!
      runtime.ensureBrowser(for: applet)
      applet.lastAccessed = Date().addingTimeInterval(-24 * 3600)
      applets.append(applet)
    }
    let page = actions.createTab(in: ws, url: URL(string: "https://old.com")!)!
    runtime.ensureBrowser(for: page)
    page.lastAccessed = Date().addingTimeInterval(-24 * 3600)
    runtime.setVisibleTabs([])
    actions.preferences.enableAutomaticPageSuspension = true
    runtime.runSuspensionPass()
    XCTAssertTrue(applets.allSatisfy(\.liveState.hasBrowser), "applets run like desktop apps")
    XCTAssertFalse(page.liveState.hasBrowser, "an idle page is still suspended")
  }
}

final class AppletPickerTests: XCTestCase {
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
    let visited = AppletPicker.mostVisited(history: history, pinnedURLs: [URL(string: "https://app.slack.com/client")!])
    XCTAssertEqual(visited.map(\.name), ["GitHub", "Hacker News", "Slack", "Example Blog"],
                   "search pages and local servers don't count; sub-pages count 10 %")
    XCTAssertEqual(visited.map(\.kind), [.app, .app, .app, .site])
    XCTAssertEqual(visited[2].isPinned, true)
    XCTAssertEqual(visited[3].url.absoluteString, "https://blog.example.org/")

    let sections = AppletPicker.sections(query: "", history: history, pinnedURLs: [])
    XCTAssertEqual(sections.first?.title, "Your most visited")
    XCTAssertEqual(sections.dropFirst().map(\.title), AppletCatalog.Category.allCases.map(\.title))
  }

  func testSlackWorkspaceAndClientAreOneAppAndReuseItsPage() {
    let team = URL(string: "https://example-team.slack.com/messages/general")!
    let visited = AppletPicker.mostVisited(history: [
      entry(team.absoluteString, title: "Slack", score: 9000),
      entry("https://app.slack.com/client/T1/C1", title: "Slack", score: 8000),
    ], pinnedURLs: [team])
    XCTAssertEqual(visited.map(\.id), ["app:slack"])
    XCTAssertTrue(visited.allSatisfy(\.isPinned))
    let slack = AppletPicker.sections(query: "slack", history: [], pinnedURLs: [team]).last!.choices.first!
    XCTAssertTrue(slack.isPinned)
    XCTAssertTrue(AppletPicker.page(team, isFor: slack))
    XCTAssertNil(AppletCatalog.app(for: URL(string: "https://example-team.slack.com.example.org")))
    XCTAssertNil(AppletCatalog.app(for: URL(string: "https://notslack.com")))
  }

  func testCachedVisitedChoicesRefreshPinnedStateAfterUnpinning() {
    let slack = URL(string: "https://app.slack.com/client")!
    let site = URL(string: "https://zephyrnotes.example.org/")!
    let history = [entry(slack.absoluteString), entry(site.absoluteString)]
    let cached = AppletPicker.mostVisited(history: history, pinnedURLs: [slack, site])
    XCTAssertTrue(cached.allSatisfy(\.isPinned))
    let unpinned = AppletPicker.sections(query: "", visited: cached, pinnedURLs: []).first!.choices
    XCTAssertTrue(unpinned.allSatisfy { !$0.isPinned })
    let search = AppletPicker.sections(query: "zephyr", visited: cached, pinnedURLs: []).last!.choices
    XCTAssertEqual(search.first?.isPinned, false)
    let repinned = AppletPicker.sections(query: "", visited: unpinned, pinnedURLs: [slack, site]).first!.choices
    XCTAssertTrue(repinned.allSatisfy(\.isPinned))
  }

  func testMostVisitedSitesKeepSavedFaviconsFromSubpages() {
    let wikiIcon = URL(string: "https://zephyrnotes.example.org/assets/favicon.png")!
    let slackIcon = URL(string: "data:image/png;base64,c2xhY2s=")!
    var wiki = entry("https://zephyrnotes.example.org/posts/123", score: 9000)
    wiki.faviconURL = wikiIcon
    var slack = entry("https://example-team.slack.com/messages/general", score: 8000)
    slack.faviconURL = slackIcon
    let visited = AppletPicker.mostVisited(history: [
      entry("https://zephyrnotes.example.org/", score: 10000),
      entry("https://app.slack.com/client/T1", score: 9500), wiki, slack,
    ], pinnedURLs: [])
    XCTAssertEqual(visited.count, 2)
    XCTAssertEqual(visited.first { $0.id == "site:zephyrnotes.example.org" }?.faviconURL, wikiIcon)
    // Apps keep their own icon: a saved one can be another app on the same host, or Slack's unread badge.
    XCTAssertNil(visited.first { $0.id == "app:slack" }?.faviconURL)
    let search = AppletPicker.sections(query: "zephyr", visited: visited, pinnedURLs: [])
    XCTAssertEqual(search.last?.choices.first?.faviconURL, wikiIcon)
  }

  func testNoHistoryNoMostVisited() {
    let sections = AppletPicker.sections(query: "", history: [], pinnedURLs: [])
    XCTAssertEqual(sections.first?.title, "Chat & calls")
  }

  func testSearchRanksNamePrefixesFirstAndKeepsTheUsersSites() {
    let history = [entry("https://figment.example.com/", title: "Figment", score: 500)]
    let results = AppletPicker.sections(query: "fig", history: history, pinnedURLs: [URL(string: "https://www.figma.com/design/abc")!])
    XCTAssertEqual(results.count, 1)
    XCTAssertEqual(results[0].title, "Apps")
    XCTAssertEqual(results[0].choices.first?.name, "Figma")
    XCTAssertEqual(results[0].choices.first?.isPinned, true, "a Figma file pinned counts as Figma")
    XCTAssertTrue(results[0].choices.contains { $0.name == "Figment" })
    let byKeyword = AppletPicker.sections(query: "email", history: [], pinnedURLs: [])
    XCTAssertTrue(byKeyword.first?.choices.contains { $0.name == "Gmail" } == true)
  }

  func testTypedAddressesArePinnableAsTheyAre() {
    let sections = AppletPicker.sections(query: "linear.app/northwind", history: [], pinnedURLs: [])
    XCTAssertEqual(sections.first?.title, "Web address")
    XCTAssertEqual(sections.first?.choices.first?.url.absoluteString, "https://linear.app/northwind")
    XCTAssertEqual(sections.first?.choices.first?.name, "linear.app/northwind")
    XCTAssertEqual(sections.last?.choices.first?.name, "Linear", "the matching app too")
    XCTAssertEqual(AppletPicker.addressURL(for: "localhost:3000")?.absoluteString, "http://localhost:3000")
    XCTAssertEqual(AppletPicker.addressURL(for: "http://intranet.example.com/x")?.absoluteString, "http://intranet.example.com/x")
    XCTAssertNil(AppletPicker.addressURL(for: "hello world"))
    XCTAssertNil(AppletPicker.addressURL(for: "slack"))
    let pinned = AppletPicker.sections(query: "linear.app/northwind/", history: [],
                                       pinnedURLs: [URL(string: "https://linear.app/northwind")!])
    XCTAssertEqual(pinned.first?.choices.first?.isPinned, true)
  }

  func testNothingMatches() {
    XCTAssertTrue(AppletPicker.sections(query: "zzqqxx", history: [], pinnedURLs: []).isEmpty)
  }
}

final class AppletCatalogTests: XCTestCase {
  func testAboutAHundredAppsWithUniqueNamesAndWebAddressesInEveryCategory() {
    let apps = AppletCatalog.all
    XCTAssertGreaterThanOrEqual(apps.count, 100)
    XCTAssertEqual(Set(apps.map(\.id)).count, apps.count, "unique")
    for app in apps {
      XCTAssertEqual(app.url.scheme, "https", app.name)
      XCTAssertNotNil(app.url.host(), app.name)
    }
    for category in AppletCatalog.Category.allCases {
      XCTAssertFalse(apps.filter { $0.category == category }.isEmpty, category.title)
    }
  }

  func testPagesMapToTheirApp() {
    XCTAssertEqual(AppletCatalog.app(for: URL(string: "https://twitter.com/home"))?.name, "X")
    XCTAssertEqual(AppletCatalog.app(for: URL(string: "https://www.notion.so/team/page"))?.name, "Notion")
    XCTAssertEqual(AppletCatalog.app(for: URL(string: "https://docs.google.com/spreadsheets/d/1"))?.name, "Google Sheets")
    XCTAssertEqual(AppletCatalog.app(for: URL(string: "https://docs.google.com/document/d/1"))?.name, "Google Docs")
    XCTAssertNil(AppletCatalog.app(for: URL(string: "https://example.org")))
  }
}

/// Edges found in review: code that assumed every page belongs to a workspace.
@MainActor
final class AppletEdgeTests: XCTestCase {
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
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "applets-edge-\(UUID())")!), effects: effects)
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
    XCTAssertTrue(actions.pinAsApplet(p))
    effects.performUndo()   // "Page moved"
    XCTAssertTrue(p.workspace === ws, "back in its first workspace")
    XCTAssertFalse(p.isApplet, "…and no longer an applet")
    XCTAssertTrue(library.allApplets.isEmpty)
  }

  func testAnAppletIsNeverAParent() {
    let applet = actions.addApplet(url: URL(string: "https://app.slack.com/client")!)!
    let page = actions.createTab(in: ws, url: URL(string: "https://b.com")!, parent: applet)!
    XCTAssertNil(page.parent, "a popup it opened, popped out, is a top-level page")
    XCTAssertTrue(applet.children.isEmpty)
  }

  func testOpeningAnAppletFromAWorkspaceThatDoesntShowItsSetGoesToOneThatDoes() {
    let shared = actions.addApplet(url: URL(string: "https://linear.app")!, open: false)!
    let separate = Fixture.workspace("Separate", in: library)
    separate.profileID = separate.id
    let mine = tab("mine", in: separate)
    XCTAssertTrue(actions.pinAsApplet(mine))
    let incognito = actions.createPrivateWorkspace()
    XCTAssertTrue(library.currentWorkspace === incognito)
    actions.goToApplet(shared)   // a notification click from a private workspace
    XCTAssertTrue(library.currentWorkspace?.appletScope == .shared, "a workspace on the shared profile")
    XCTAssertTrue(library.activeApplet === shared)
    actions.goToApplet(mine)
    XCTAssertTrue(library.currentWorkspace === separate, "its own workspace")
    XCTAssertTrue(library.activeApplet === mine)
  }

  func testTheAppletsOfAWorkspaceThatsGoneStopRunning() {
    let separate = Fixture.workspace("Separate", in: library)
    separate.profileID = separate.id
    let mine = tab("mine", in: separate)
    XCTAssertTrue(actions.pinAsApplet(mine))
    mine.liveState.hasBrowser = true
    let shared = actions.addApplet(url: URL(string: "https://linear.app")!, open: false)!
    shared.liveState.hasBrowser = true
    actions.deleteWorkspace(separate)
    XCTAssertTrue(effects.unloaded.contains(mine), "no workspace shows its set any more")
    XCTAssertFalse(effects.unloaded.contains(shared))
  }

  func testAPageInAMiniWindowCantBePinned() {
    let p = tab("p")
    p.liveState.miniWindowID = UUID()
    XCTAssertFalse(actions.canPinAsApplet(p))
  }

  func testUnpinningAfterThePageItFollowedBecameASubpageKeepsFamiliesTogether() {
    let a = tab("a"), b = tab("b"), c = tab("c")
    XCTAssertTrue(actions.pinAsApplet(c))   // follows b
    actions.makeSubtab(b)                   // b is now a's subpage
    XCTAssertTrue(b.parent === a)
    tab("d")
    actions.unpinApplet(c)
    XCTAssertEqual(ws.tabs.map { ($0.parent == nil ? "" : "↳") + ($0.title ?? "") }, ["a", "↳b", "c", "d"])
  }

  func testPinningClearsTheOpener() {
    let opener = tab("opener")
    let p = tab("p")
    p.liveState.opener = opener
    XCTAssertTrue(actions.pinAsApplet(p))
    XCTAssertNil(p.liveState.opener, "Back at its first page goes nowhere")
  }
}

@MainActor
final class AppletEdgePersistenceTests: XCTestCase {
  func testALockedPinnedPageKeepsItsLock() async throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "applets-lock-\(UUID())")!))
    let ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    let p = Fixture.tab("https://a.com/home", title: "A", in: ws)
    p.locked = true
    p.lockedURL = URL(string: "https://a.com/home")
    XCTAssertTrue(actions.pinAsApplet(p))
    store.flushSynchronously()
    let loaded = try SessionStore.loadLibrary(from: db)
    let applet = try XCTUnwrap(loaded.applets(in: .shared).first)
    XCTAssertTrue(applet.locked)
    XCTAssertEqual(applet.lockedURL?.absoluteString, "https://a.com/home")
  }
}
