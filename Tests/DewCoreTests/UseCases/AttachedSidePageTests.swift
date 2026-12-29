import Observation
import os
import XCTest
@testable import DewCore

/// Pages paired with a main page (`BrowserActions.attach`): any page can join a main page as
/// its side page; the pair shows together and the attached page beside no other page; the split screen goes back as it
/// was (or closes, Side empty) when a page without one shows; moves, Undo and drags keep it straight.
@MainActor
final class AttachedSidePageTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var preferences: Preferences!
  private var actions: BrowserActions!
  private var effects: RecordingEffects!

  override func setUp() async throws {
    library = Fixture.library()
    ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    effects = RecordingEffects()
    preferences = Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("attach-"))!)
    actions = BrowserActions(library: library, preferences: preferences, effects: effects)
  }

  private func page(_ n: String, side: Bool = false) -> BrowserTab {
    let tab = Fixture.tab("https://\(n).com", title: n, in: ws)
    tab.displayInSideView = side
    return tab
  }

  /// Docs with Notes attached, Mail with none, and Other, a side page shown before. The split screen goes with the pair;
  /// back on Mail it's closed, even when it was open on Other before (a pair's split screen doesn't
  /// become the general one), with Other Side's page again for when it's opened.
  func testThePairShowsTogetherAndTheSplitScreenComesBackAsItWas() {
    let docs = page("docs"), mail = page("mail"), notes = page("notes", side: true), other = page("other", side: true)
    let todo = page("todo"), list = page("list", side: true)
    actions.setPrimary(mail, in: ws)
    actions.setSecondary(other, in: ws)
    effects.panel = RightPanelShown(showing: false, view: .sideWebView)

    XCTAssertTrue(actions.attach(notes, to: docs))
    XCTAssertTrue(ws.secondaryTab === other, "Docs isn't shown: nothing moves yet")
    actions.goToTab(docs)
    XCTAssertTrue(ws.secondaryTab === notes)
    XCTAssertEqual(effects.splitScreenOpen, true, "opened for the pair")
    XCTAssertEqual(ws.liveState.focusedOn, .primary, "the keys stay on the main page")

    actions.goToTab(mail)
    XCTAssertTrue(ws.secondaryTab === other, "back to the side page shown before")
    XCTAssertEqual(effects.splitScreenOpen, false, "closed again, as it was")

    // Open on Other this time, and from one pair to another: back on Mail, closed, Other Side's page.
    actions.attach(list, to: todo)
    effects.setSplitScreen(open: true)
    actions.goToTab(docs)
    actions.goToTab(todo)
    XCTAssertTrue(ws.secondaryTab === list)
    actions.goToPreviousTab()
    XCTAssertTrue(ws.primaryTab === mail, "↑ from Todo")
    XCTAssertTrue(ws.secondaryTab === other)
    XCTAssertEqual(effects.splitScreenOpen, false, "not the general split screen after a pair")
  }

  /// A page attached to a main page is that page's alone. Shown beside Docs, then attached
  /// to it, it isn't beside Mail after, nor in Side's list or its walk: with no loose side page, Side is empty for Mail
  /// and its split screen closed. Attached while it shows beside Mail, it leaves Mail's split screen.
  func testAnAttachedPageShowsBesideNoOtherPage() {
    let docs = page("docs"), mail = page("mail"), notes = page("notes"), memo = page("memo")
    actions.setPrimary(docs, in: ws)
    actions.toggleTabInSideView(notes)
    XCTAssertTrue(ws.secondaryTab === notes && effects.isSplitScreenOpen)
    XCTAssertTrue(actions.attach(notes, to: docs))
    XCTAssertTrue(ws.secondaryTab === notes, "still beside Docs, its page")

    actions.goToTab(mail)
    XCTAssertNil(ws.secondaryTab, "not beside Mail")
    XCTAssertFalse(effects.isSplitScreenOpen, "nothing to show beside Mail: closed")
    XCTAssertFalse(ws.secondaryTabs.contains(notes), "nor in Side's list, which every pick of a side page reads")
    effects.setSplitScreen(open: true)
    XCTAssertNil(ws.secondaryTab, "opened, Side is empty for Mail")

    // Memo, shown beside Mail, attached to Docs: it goes from Mail's split screen.
    actions.toggleTabInSideView(memo)
    XCTAssertTrue(ws.secondaryTab === memo)
    actions.attach(memo, to: docs)
    XCTAssertNil(ws.secondaryTab)
    XCTAssertFalse(effects.isSplitScreenOpen)
    actions.goToTab(docs)
    XCTAssertTrue(ws.secondaryTab === memo, "Docs' side page now (Notes let go of it)")
    XCTAssertTrue(ws.secondaryTabs.contains(notes), "Notes is a loose side page again")
  }

  /// A main page joins another as its side page, without going to Side first: the page shown
  /// dropped on Docs' row goes beside Docs, which comes forward, and leaves Main's list. One Undo puts it back.
  func testAMainPageJoinsAnotherAsItsSidePage() {
    let docs = page("docs"), mail = page("mail")
    actions.setPrimary(mail, in: ws)
    effects.panel = RightPanelShown(showing: false, view: .sideWebView)
    XCTAssertTrue(actions.canAttach(mail, to: docs))
    XCTAssertTrue(actions.attach(mail, to: docs))
    XCTAssertTrue(mail.displayInSideView && ws.attachedMain(of: mail) === docs)
    XCTAssertTrue(ws.primaryTab === docs, "the page it joined comes forward")
    XCTAssertTrue(ws.secondaryTab === mail)
    XCTAssertTrue(effects.isSplitScreenOpen)
    XCTAssertEqual(ws.liveState.focusedOn, .secondary, "the page you were on keeps the keys")
    XCTAssertFalse(ws.secondaryTabs.contains(mail), "not in the Side section")
    XCTAssertEqual(effects.undoStack.last?.title, BrowserActions.pagesAttachedTitle)

    effects.performUndo()
    XCTAssertFalse(mail.displayInSideView)
    XCTAssertNil(mail.attachedToID)
    XCTAssertTrue(ws.primaryTab === mail, "shown as before")
  }

  /// A side page picked by hand while the pair shows stays when the main page changes; clicking an attached side page
  /// brings its main page.
  func testASidePagePickedSinceStaysAndAnAttachedSidePageBringsItsMainPage() {
    let docs = page("docs"), mail = page("mail"), notes = page("notes", side: true), other = page("other", side: true)
    actions.setPrimary(mail, in: ws)
    actions.attach(notes, to: docs)
    actions.goToTab(docs)
    actions.goToTab(other)
    actions.goToTab(mail)
    XCTAssertTrue(ws.secondaryTab === other)

    actions.goToTab(notes)
    XCTAssertTrue(ws.primaryTab === docs)
    XCTAssertTrue(ws.secondaryTab === notes)
    XCTAssertEqual(ws.liveState.focusedOn, .secondary)
  }

  /// One side page per main page, one main page per side page; a page leaving Side (or a main page going there) lets go,
  /// and the move's Undo puts the pair back. Letting go and keeping together have their own Undo.
  func testAPairStaysOneToOneAndMovesAndUndoKeepItStraight() throws {
    let docs = page("docs"), mail = page("mail"), notes = page("notes", side: true), other = page("other", side: true)
    actions.attach(notes, to: docs)
    actions.attach(other, to: docs)
    XCTAssertTrue(ws.attachedSide(of: docs) === other)
    XCTAssertNil(notes.attachedToID, "Docs had Notes: it lets go")
    actions.attach(other, to: mail)
    XCTAssertNil(ws.attachedSide(of: docs))
    XCTAssertTrue(ws.attachedMain(of: other) === mail)

    actions.undoableDrop(in: ws) { actions.toggleTabInSideView(other) }
    XCTAssertNil(other.attachedToID, "in Main: no longer attached")
    effects.performUndo()
    XCTAssertTrue(ws.attachedMain(of: other) === mail, "the move's Undo puts it back")

    actions.undoableDrop(in: ws) { actions.toggleTabInSideView(mail) }
    XCTAssertNil(other.attachedToID, "its main page went to Side")
    effects.performUndo()
    XCTAssertTrue(ws.attachedSide(of: mail) === other)

    XCTAssertTrue(actions.detach(other))
    XCTAssertNil(ws.attachedSide(of: mail))
    XCTAssertTrue(ws.secondaryTabs.contains(other), "let go: a side page of its own, in the Side section")
    effects.performUndo()
    XCTAssertTrue(ws.attachedSide(of: mail) === other)
    actions.attach(other, to: mail)
    XCTAssertFalse(actions.canAttach(mail, to: docs), "a main page with a side page of its own stays as it is")
    let parent = page("parent", side: true)
    let child = Fixture.tab("https://child.com", title: "child", in: ws, parent: parent)
    child.displayInSideView = true
    XCTAssertFalse(actions.canAttach(parent, to: docs), "a page with subpages stays in its list")
    XCTAssertFalse(actions.canAttach(child, to: docs), "so does a subpage")
    let fresh = actions.createTab(in: ws, url: BrowserTab.newPageURL)!
    XCTAssertFalse(actions.canAttach(fresh, to: docs), "nor an unused New Page, which Docs taking its pane would prune")
    XCTAssertFalse(actions.canAttach(page("solo"), to: fresh), "nor joins one, which the next page shown prunes")
  }

  /// A side page dragged out of its pair (its row's right half) lands on its own where the drop puts it, never as a
  /// subpage; one Undo pairs them again.
  func testASidePageDraggedOutOfItsPairLetsGoOfIt() {
    let docs = page("docs"), mail = page("mail"), notes = page("notes", side: true)
    actions.attach(notes, to: docs)
    let s = TabDragSession(draggingTab: notes)
    XCTAssertTrue(s.leavesPair)
    s.draggedPosition = DropSlot(tab: mail, above: false)
    _ = s.updateHorizontal(fractionX: 0.9)
    XCTAssertNotEqual(s.draggedIsSubTab, true, "on its own, not Mail's subpage")
    XCTAssertNotEqual(TabDropResolver.dropOnList(s, actions: actions), .cancelled)
    XCTAssertNil(notes.attachedToID)
    XCTAssertFalse(notes.displayInSideView, "in Main, under Mail")
    XCTAssertNil(notes.parent)
    effects.performUndo()
    XCTAssertTrue(ws.attachedSide(of: docs) === notes, "one Undo pairs them again")
    // Picked out again and dropped on Side Page: a side page still, paired with nothing.
    TabDropResolver.dropOnSplitScreen(session: TabDragSession(draggingTab: notes), actions: actions, toSide: true)
    XCTAssertNil(notes.attachedToID)
    XCTAssertTrue(notes.displayInSideView, "still a side page")
    XCTAssertNil(ws.attachedSide(of: docs))
  }

  /// A pair in a workspace the window doesn't show follows as within one: a page opened there from another workspace
  /// brings its pair, opening the split screen, or Side lets go of another page's; its side page brings its main page.
  func testAPairFollowsAPageOpenedFromAnotherWorkspace() {
    let docs = page("docs"), mail = page("mail"), notes = page("notes", side: true)
    let away = Fixture.tab("https://away.com", title: "away", in: Fixture.workspace("Away", in: library))
    actions.attach(notes, to: docs)
    actions.goToTab(docs)
    actions.goToTab(away)
    XCTAssertFalse(effects.isSplitScreenOpen, "Away has no side page")

    actions.goToTab(mail)
    XCTAssertTrue(library.currentWorkspace === ws && ws.primaryTab === mail)
    XCTAssertNil(ws.secondaryTab, "Notes isn't beside Mail")
    XCTAssertFalse(effects.isSplitScreenOpen)

    actions.goToTab(away)
    actions.goToTab(docs)
    XCTAssertTrue(ws.secondaryTab === notes, "Docs brings Notes")
    XCTAssertTrue(effects.isSplitScreenOpen)

    actions.goToTab(mail)
    actions.goToTab(away)
    actions.goToTab(notes)
    XCTAssertTrue(ws.primaryTab === docs && ws.secondaryTab === notes, "Notes brings Docs")
    XCTAssertTrue(effects.isSplitScreenOpen)
    XCTAssertEqual(ws.liveState.focusedOn, .secondary)

    // To a workspace showing a loose side page: the pair's split screen isn't its general one.
    let aside = Fixture.tab("https://aside.com", title: "aside", in: away.workspace!)
    aside.displayInSideView = true
    away.workspace!.secondaryTab = aside
    actions.goToTab(away)
    XCTAssertTrue(away.workspace!.secondaryTab === aside, "Aside stays Away's side page")
    XCTAssertFalse(effects.isSplitScreenOpen)

    // Aside itself, asked for from the pair: shown, its split screen open.
    actions.goToTab(docs)
    actions.goToTab(aside)
    XCTAssertTrue(library.currentWorkspace === away.workspace && away.workspace!.secondaryTab === aside)
    XCTAssertTrue(effects.isSplitScreenOpen)

    // Asked for where the page shown has a pair: Aside, as it would be from its own workspace, not that pair's page.
    let memo = Fixture.tab("https://memo.com", title: "memo", in: away.workspace!)
    memo.displayInSideView = true
    actions.attach(memo, to: away)
    XCTAssertTrue(away.workspace!.secondaryTab === memo)
    actions.goToTab(docs)
    let memoUsed = memo.lastAccessed
    actions.goToTab(aside)
    XCTAssertTrue(away.workspace!.secondaryTab === aside)
    XCTAssertEqual(away.workspace!.liveState.focusedOn, .secondary)
    XCTAssertTrue(effects.isSplitScreenOpen)
    XCTAssertEqual(memo.lastAccessed, memoUsed, "Memo never showed on the way")

    // An unused New Page in Side there, asked for the same way: shown, not pruned by the pair on the way. (Made once the
    // window has left Away, which prunes the unused New Pages of a workspace it leaves.)
    actions.goToTab(docs)
    let blank = Fixture.tab(BrowserTab.newPageURL.absoluteString, in: away.workspace!)
    blank.displayInSideView = true
    actions.goToTab(blank)
    XCTAssertTrue(away.workspace!.secondaryTab === blank && away.workspace!.tabs.contains(blank))

    // Away's main page unpaired since, a panel noted for a pair there: asked for the same way, it's forgotten.
    actions.detach(memo)
    away.workspace!.liveState.beforePair = .init(panel: RightPanelShown(showing: true, view: .assistant))
    actions.goToTab(docs)
    actions.goToTab(aside)
    XCTAssertTrue(away.workspace!.secondaryTab === aside)
    XCTAssertNil(away.workspace!.liveState.beforePair)
  }

  /// The pair's side page closed, or moved from the Workspaces sheet, while it shows: its split screen closes with it,
  /// and no loose side page goes beside the main page, which has no pair now. The same when the pair's main page moves.
  func testClosingAShownPairsSidePageClosesItsSplitScreen() {
    let docs = page("docs"), notes = page("notes", side: true)
    _ = page("other", side: true)
    actions.attach(notes, to: docs)
    actions.goToTab(docs)
    XCTAssertTrue(ws.secondaryTab === notes && effects.isSplitScreenOpen)
    XCTAssertTrue(actions.removeTab(notes))
    XCTAssertTrue(ws.primaryTab === docs)
    XCTAssertNil(ws.secondaryTab, "Other isn't put beside Docs")
    XCTAssertFalse(effects.isSplitScreenOpen)
    XCTAssertEqual(ws.liveState.focusedOn, .primary)

    // The pair opened from another workspace (not the person's own pick in this one): the same, never a jump back there.
    let memo = page("memo", side: true)
    actions.attach(memo, to: docs)
    let away = Fixture.tab("https://away.com", title: "away", in: Fixture.workspace("Away", in: library))
    actions.goToTab(away)
    actions.goToTab(docs)
    XCTAssertTrue(ws.secondaryTab === memo)
    XCTAssertTrue(actions.removeTab(memo))
    XCTAssertTrue(library.currentWorkspace === ws && ws.primaryTab === docs)
    XCTAssertNil(ws.secondaryTab)
    XCTAssertFalse(effects.isSplitScreenOpen)

    // Moved to another workspace from the Workspaces sheet: the same.
    let card = page("card", side: true)
    actions.attach(card, to: docs)
    actions.goToTab(docs)
    XCTAssertTrue(ws.secondaryTab === card && effects.isSplitScreenOpen)
    actions.moveTab(card, to: Fixture.workspace("Elsewhere", in: library), inPlace: true)
    XCTAssertTrue(ws.primaryTab === docs)
    XCTAssertNil(ws.secondaryTab, "Other isn't put beside Docs")
    XCTAssertFalse(effects.isSplitScreenOpen)

    // The pair's main page moved from the Workspaces sheet: Side lets go of its page, which stays here, and the split
    // screen closes, as when the main page is closed.
    let brief = page("brief"), clip = page("clip", side: true)
    actions.attach(clip, to: docs)
    actions.goToTab(docs)
    XCTAssertTrue(ws.secondaryTab === clip && effects.isSplitScreenOpen)
    actions.moveTab(docs, to: Fixture.workspace("Further", in: library), inPlace: true)
    XCTAssertTrue(clip.workspace === ws && ws.primaryTab === brief)
    XCTAssertFalse(ws.secondaryTab === clip, "Side lets go of Clip, not \(ws.secondaryTab?.title ?? "none")")
    XCTAssertFalse(effects.isSplitScreenOpen)
  }

  /// "When closing a page: Last visited page" in the split screen: each pane goes back in its own pages, a pair's side
  /// page still leaves Side empty, and Main going back to a page with a pair shows that pair.
  func testClosingGoesBackToTheLastVisitedPageOfItsPane() {
    preferences.pageAfterClosing = .lastVisited
    let a = page("a"), b = page("b"), c = page("c")
    let s1 = page("s1", side: true), s2 = page("s2", side: true), s3 = page("s3", side: true)
    func visit(_ pages: [BrowserTab]) {
      for tab in ws.tabs { tab.lastAccessed = nil }
      for (i, tab) in pages.enumerated() {
        actions.goToTab(tab)
        tab.lastAccessed = Date().addingTimeInterval(Double(i - 1_000))
      }
    }
    // Main's c was on screen after s3: Side doesn't take it, nor Main a side page.
    visit([a, s3, c, s1])
    effects.setSplitScreen(open: true)
    XCTAssertTrue(actions.pageAfterClosing(s1) === s3)
    actions.removeTab(s1)
    XCTAssertTrue(ws.secondaryTab === s3, "Side: the side page shown before, not the next (s2)")
    XCTAssertTrue(ws.primaryTab === c, "Main keeps its page")
    XCTAssertTrue(effects.isSplitScreenOpen)
    XCTAssertTrue(actions.pageAfterClosing(c) === a)
    actions.removeTab(c)
    XCTAssertTrue(ws.primaryTab === a, "Main: its own page shown before, not the one before in the list (b)")
    XCTAssertTrue(ws.secondaryTab === s3, "Side keeps its page")
    actions.removeTab(s3)
    XCTAssertTrue(ws.secondaryTab === s2, "none visited is left in Side: the nearest")
    actions.removeTab(s2)
    XCTAssertNil(ws.secondaryTab)
    XCTAssertFalse(effects.isSplitScreenOpen, "its last page closed: the split screen closes")

    let notes = page("notes", side: true), loose = page("loose", side: true)
    XCTAssertTrue(actions.attach(notes, to: a))
    visit([loose, a, b])
    XCTAssertFalse(ws.secondaryTab === notes, "b has no pair")
    actions.removeTab(b)
    XCTAssertTrue(ws.primaryTab === a && ws.secondaryTab === notes, "back on a page with a pair: the pair")
    XCTAssertNil(actions.pageAfterClosing(notes))
    actions.removeTab(notes)
    XCTAssertTrue(ws.primaryTab === a)
    XCTAssertNil(ws.secondaryTab, "the loose side page visited before isn't put beside it")
    XCTAssertFalse(effects.isSplitScreenOpen)
  }

  /// A page gone to from another workspace, then closed, with "When closing a page: Last visited page": a main page goes
  /// back to the page the person came from, and a side page goes back in Side, its split screen left open.
  func testClosingAPageGoneToFromAnotherWorkspaceGoesBackToTheLastVisited() {
    preferences.pageAfterClosing = .lastVisited
    let home = ws!
    let a = page("a"), b = page("b"), s1 = page("s1", side: true), s2 = page("s2", side: true), s3 = page("s3", side: true)
    let away = Fixture.workspace("away", in: library)
    let from = Fixture.tab("https://from.com", title: "from", in: away)
    for (i, tab) in [s3, s1, a, from].enumerated() {
      actions.goToTab(tab)
      tab.lastAccessed = Date().addingTimeInterval(Double(i - 1_000))
    }
    XCTAssertTrue(library.currentWorkspace === away)
    actions.goToTab(s2)
    XCTAssertTrue(library.currentWorkspace === home && home.secondaryTab === s2)
    XCTAssertTrue(actions.pageAfterClosing(s2) === s1)
    actions.removeTab(s2)
    XCTAssertTrue(home.secondaryTab === s1, "Side: its page shown before, not Main's")
    XCTAssertTrue(library.currentWorkspace === home && home.primaryTab === a)
    XCTAssertTrue(effects.isSplitScreenOpen)

    actions.goToTab(from)
    actions.goToTab(b)
    XCTAssertTrue(actions.pageAfterClosing(b) === from)
    actions.removeTab(b)
    XCTAssertTrue(library.currentWorkspace === away && away.primaryTab === from, "Main: the page they came from")

    // One with a side page of its own, stamped as it comes with it: not that one, which would leave Main empty.
    let docs = page("docs"), notes = page("notes", side: true)
    XCTAssertTrue(actions.attach(notes, to: docs))
    actions.goToTab(docs)
    XCTAssertTrue(home.primaryTab === docs && home.secondaryTab === notes)
    XCTAssertTrue(actions.pageAfterClosing(docs) === from)
    actions.removeTab(docs)
    XCTAssertTrue(library.currentWorkspace === away && away.primaryTab === from, "a pair's main page: the same")
  }

  /// A main page that isn't shown paired with another that isn't either (a drag from Main): Side keeps the page it
  /// showed and the split screen stays open.
  func testPairingPagesNotShownLeavesTheSplitScreenAsItWas() {
    let docs = page("docs"), mail = page("mail"), memo = page("memo"), other = page("other", side: true)
    actions.setPrimary(mail, in: ws)
    actions.goToTab(other)
    XCTAssertTrue(ws.secondaryTab === other && effects.isSplitScreenOpen)
    XCTAssertTrue(actions.attach(memo, to: docs))
    XCTAssertTrue(ws.primaryTab === mail)
    XCTAssertTrue(ws.secondaryTab === other, "Other stays beside Mail")
    XCTAssertTrue(effects.isSplitScreenOpen)
    XCTAssertNil(memo.lastAccessed, "never shown: not the page used last")
    actions.goToTab(docs)
    XCTAssertTrue(ws.secondaryTab === memo)

    // Side showing an unused New Page: it stays, not pruned on the way.
    let fresh = Fixture.tab(BrowserTab.newPageURL.absoluteString, in: ws)
    fresh.displayInSideView = true
    actions.goToTab(mail)
    actions.setSecondary(fresh, in: ws)
    XCTAssertTrue(actions.attach(page("todo"), to: page("list")))
    XCTAssertTrue(ws.secondaryTab === fresh && ws.tabs.contains(fresh))
  }

  /// Undo of letting go after another page was opened puts the pair back, not its side page beside that page.
  func testUndoingALetGoNeverPutsTheSidePageBesideAnotherPage() {
    let docs = page("docs"), mail = page("mail"), notes = page("notes", side: true)
    actions.attach(notes, to: docs)
    actions.goToTab(docs)
    XCTAssertTrue(actions.detach(notes))
    actions.goToTab(mail)
    effects.performUndo()
    XCTAssertTrue(ws.attachedSide(of: docs) === notes, "paired again")
    XCTAssertTrue(ws.primaryTab === mail)
    XCTAssertFalse(ws.secondaryTab === notes, "not beside Mail")
    XCTAssertFalse(effects.isSplitScreenOpen)

    // Let go while not shown, Docs opened since: Undo pairs them, and Notes comes beside Docs.
    XCTAssertTrue(actions.detach(notes))
    actions.goToTab(docs)
    XCTAssertNil(ws.secondaryTab)
    effects.performUndo()
    XCTAssertTrue(ws.secondaryTab === notes)
    XCTAssertTrue(effects.isSplitScreenOpen)

    // The pair's split screen closed by hand, Memo paired with Docs instead (it opens), Undo: Notes back, still closed.
    effects.setSplitScreen(open: false)
    let memo = page("memo", side: true)
    XCTAssertTrue(actions.attach(memo, to: docs))
    XCTAssertTrue(effects.isSplitScreenOpen)
    effects.performUndo()
    XCTAssertTrue(ws.attachedSide(of: docs) === notes)
    XCTAssertTrue(ws.secondaryTab === notes)
    XCTAssertFalse(effects.isSplitScreenOpen)

    // Let go while not shown, Docs opened and Side opened empty by hand since: Undo puts Notes back in Side.
    actions.goToTab(mail)
    XCTAssertTrue(actions.detach(notes))
    actions.goToTab(docs)
    effects.setSplitScreen(open: true)
    XCTAssertNil(ws.secondaryTab)
    effects.performUndo()
    XCTAssertTrue(ws.secondaryTab === notes)
    XCTAssertTrue(effects.isSplitScreenOpen)

    // Paired with the split screen open, closed by hand after, Undo: Notes back in Side, the split screen still closed.
    effects.setSplitScreen(open: true)
    XCTAssertTrue(actions.attach(memo, to: docs))
    effects.setSplitScreen(open: false)
    effects.performUndo()
    XCTAssertTrue(ws.secondaryTab === notes)
    XCTAssertFalse(effects.isSplitScreenOpen)
  }

  /// A pair that took Dew Agent's panel, undone: the panel comes back and the pair keeps no panel to give back later.
  func testUndoingAPairForgetsThePanelItTook() {
    let docs = page("docs"), notes = page("notes", side: true)
    actions.setPrimary(docs, in: ws)
    effects.panel = RightPanelShown(showing: true, view: .assistant)
    XCTAssertTrue(actions.attach(notes, to: docs))
    XCTAssertTrue(effects.isSplitScreenOpen)
    effects.performUndo()
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .assistant))
    XCTAssertNil(ws.liveState.beforePair)
  }

  /// Letting go of the pair on screen changes nothing there: both pages stay, the split screen stays open, and the side
  /// page is a loose one, which stays beside the next page opened. One Undo keeps them together again.
  func testLettingGoOfAShownPairLeavesBothPagesOnScreen() {
    let docs = page("docs"), mail = page("mail"), notes = page("notes", side: true)
    actions.attach(notes, to: docs)
    actions.goToTab(docs)
    actions.goToTab(notes)
    XCTAssertTrue(actions.detach(notes))
    XCTAssertTrue(ws.primaryTab === docs && ws.secondaryTab === notes, "both stay where they are")
    XCTAssertTrue(effects.isSplitScreenOpen)
    XCTAssertEqual(ws.liveState.focusedOn, .secondary, "the keys stay on the page that had them")
    XCTAssertEqual(ws.secondaryTabs, [notes], "a row of its own in the Side section")
    XCTAssertEqual(effects.undoStack.last?.title, BrowserActions.pagesDetachedTitle)

    effects.performUndo()
    XCTAssertTrue(ws.attachedSide(of: docs) === notes && ws.secondaryTab === notes)
    XCTAssertTrue(effects.isSplitScreenOpen)

    XCTAssertTrue(actions.detach(notes))
    actions.goToTab(mail)
    XCTAssertTrue(ws.primaryTab === mail && ws.secondaryTab === notes, "loose: it stays beside the next page")
    XCTAssertTrue(effects.isSplitScreenOpen)
  }

  /// Two Macs attached two pages to one main page at once: the first is its pair, the other stays a loose side page in
  /// Side, never hidden from both.
  func testTwoPagesNamingOneMainPageLeaveOneLoose() {
    let docs = page("docs"), notes = page("notes", side: true), memo = page("memo", side: true)
    notes.attachedToID = docs.id
    memo.attachedToID = docs.id
    XCTAssertTrue(ws.attachedSide(of: docs) === notes)
    XCTAssertTrue(ws.attachedMain(of: notes) === docs)
    XCTAssertNil(ws.attachedMain(of: memo), "Memo isn't Docs' pair")
    XCTAssertEqual(ws.secondaryTabs, [memo], "Memo stays in Side")
    XCTAssertFalse(TabDragSession(draggingTab: memo).leavesPair, "dragged as a loose side page")
    XCTAssertTrue(actions.attach(memo, to: docs), "and paired with Docs by hand")
    XCTAssertTrue(ws.attachedSide(of: docs) === memo)
    XCTAssertEqual(ws.secondaryTabs, [notes])
  }

  /// An attached side page shows in its main page's row, not in the Side section; separated, it's a main page under
  /// its partner.
  func testAnAttachedSidePageLeavesTheSideSection() {
    let docs = page("docs"), notes = page("notes", side: true), other = page("other", side: true)
    func sideRows() -> [String] {
      SidebarRowsBuilder.rows(for: ws, drag: nil).compactMap {
        if case .tab(let tab, .side) = $0.kind { return tab.title } else { return nil }
      }
    }
    XCTAssertEqual(sideRows(), ["notes", "other"])
    actions.attach(notes, to: docs)
    XCTAssertEqual(sideRows(), ["other"])
    actions.detach(notes)
    XCTAssertEqual(sideRows(), ["notes", "other"])
    let mainRows = SidebarRowsBuilder.rows(for: ws, drag: nil).compactMap {
      if case .tab(let tab, .main) = $0.kind { return tab.title } else { return nil }
    }
    XCTAssertEqual(mainRows, ["docs"])
  }

  /// ⌘T's bar closing redraws only the rows whose page changed (`CommandBarCloseSuites`). Each main page's row asks
  /// `attachedSide(of:)` for its pair: for a page with none attached that depends on the workspace's attached ids, not on
  /// its list of pages, so ⌘T's New Page coming and going leaves the row alone. A pair is still found when it's made,
  /// when its side page names the main page before it's in the list (a load, a sync), and when it's named again.
  func testAPageWithNoneAttachedDoesNotWatchTheWorkspacesPages() {
    let docs = page("docs"), mail = page("mail"), notes = page("notes", side: true)
    XCTAssertTrue(actions.attach(notes, to: docs))
    let changed = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking { XCTAssertNil(ws.attachedSide(of: mail)) } onChange: { changed.withLock { $0 = true } }
    let fresh = page("new")
    ws.removeFromTabs(fresh)
    XCTAssertFalse(changed.withLock { $0 }, "a page added and removed: Mail's row isn't drawn again")
    XCTAssertTrue(ws.attachedSide(of: docs) === notes)

    let memo = page("memo", side: true), news = page("news")
    let otherChanged = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking { _ = ws.attachedSide(of: mail) } onChange: { changed.withLock { $0 = true } }
    withObservationTracking { _ = ws.attachedSide(of: news) } onChange: { otherChanged.withLock { $0 = true } }
    XCTAssertTrue(actions.attach(memo, to: mail))
    XCTAssertTrue(changed.withLock { $0 }, "attached: Mail's row hears of it")
    XCTAssertFalse(otherChanged.withLock { $0 }, "and only Mail's: News's row isn't drawn again")
    XCTAssertTrue(ws.attachedSide(of: mail) === memo)

    let todo = page("todo")
    let list = BrowserTab(url: URL(string: "https://list.com")!, title: "list")
    list.displayInSideView = true
    list.attachedToID = todo.id
    ws.addToTabs(list)
    XCTAssertTrue(ws.attachedSide(of: todo) === list, "named before it was in the list")
    list.attachedToID = nil
    XCTAssertNil(ws.attachedSide(of: todo))
    list.attachedToID = todo.id
    XCTAssertTrue(ws.attachedSide(of: todo) === list, "named again")

    // ⌘T's New Pages coming and going, their rows asking for a pair each time: the flags of pages gone don't pile up.
    for n in 0..<500 {
      let passing = page("new\(n)")
      XCTAssertNil(ws.attachedSide(of: passing))
      ws.removeFromTabs(passing)
    }
    XCTAssertLessThanOrEqual(ws.namedFlagCount, 2 * max(ws.tabs.count, 32), "flags of pages gone are let go")
    XCTAssertTrue(ws.attachedSide(of: docs) === notes, "and pairs are still found")

    // A page moved in the list keeps its flag, past the flags' limit too: its row, kept, still hears of a pair.
    let gone = (0..<80).map { page("gone\($0)") }
    for passing in gone { XCTAssertNil(ws.attachedSide(of: passing)) }
    for passing in gone { ws.removeFromTabs(passing) }
    XCTAssertGreaterThan(ws.namedFlagCount, 2 * max(ws.tabs.count, 32), "past the limit")
    let moved = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking { _ = ws.attachedSide(of: news) } onChange: { moved.withLock { $0 = true } }
    actions.moveTab(news, to: 0)
    XCTAssertFalse(moved.withLock { $0 }, "moved: News's row isn't drawn again for it")
    XCTAssertTrue(actions.attach(page("clip", side: true), to: news))
    XCTAssertTrue(moved.withLock { $0 }, "paired after the move: News's row hears of it")
  }

  /// With Auto-collapse Ask Dew on, moving from a page with Ask Dew open to a paired page and then away doesn't reopen
  /// Ask Dew; non-assistant panels still come back, and attaching on the current page still restores Ask Dew if that
  /// side page closes on the same page.
  func testAutoCollapseAskDewDoesNotRestoreAssistantAfterLeavingPair() {
    preferences.autoCollapseAskDew = true
    let a = page("a"), docs = page("docs"), notes = page("notes", side: true), c = page("c")
    actions.setPrimary(docs, in: ws)
    XCTAssertTrue(actions.attach(notes, to: docs))

    // Ask Dew open on A -> switch to paired Docs -> switch to C: Ask Dew stays closed.
    actions.goToTab(a)
    effects.panel = RightPanelShown(showing: true, view: .assistant)
    actions.goToTab(docs)
    XCTAssertEqual(ws.liveState.beforePair?.panel, RightPanelShown(showing: false, view: .assistant))
    actions.goToTab(c)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: false, view: .sideWebView))

    // Closing a pair's side page after switching from A into Docs also keeps Ask Dew closed.
    actions.goToTab(a)
    effects.panel = RightPanelShown(showing: true, view: .assistant)
    actions.goToTab(docs)
    actions.removeTab(notes, userInitiated: true)
    XCTAssertEqual(effects.panel?.showing, false)

    // Downloads still comes back across a pair even with Auto-collapse Ask Dew on.
    let memo = page("memo", side: true)
    actions.goToTab(docs)
    XCTAssertTrue(actions.attach(memo, to: docs))
    actions.goToTab(a)
    effects.panel = RightPanelShown(showing: true, view: .downloadManager)
    actions.goToTab(docs)
    actions.goToTab(c)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .downloadManager))

    // Attaching a side page while Ask Dew is open on the same page keeps Ask Dew if its side page closes on that page,
    // but doesn't reopen Ask Dew if the user switches away to another page.
    actions.goToTab(a)
    effects.panel = RightPanelShown(showing: true, view: .assistant)
    let clip = page("clip", side: true)
    XCTAssertTrue(actions.attach(clip, to: a))
    XCTAssertEqual(ws.liveState.beforePair?.panel, RightPanelShown(showing: true, view: .assistant))
    actions.removeTab(clip, userInitiated: true)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .assistant))

    let clip2 = page("clip2", side: true)
    XCTAssertTrue(actions.attach(clip2, to: a))
    actions.goToTab(c)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: false, view: .sideWebView))
  }

  /// Ask Dew saved by A's pair doesn't come back when another pair's side page closes on Docs.
  func testAutoCollapseAskDewDoesNotBringBackAssistantSavedByAnotherPair() {
    preferences.autoCollapseAskDew = true
    let a = page("a"), docs = page("docs"), notes = page("notes", side: true), clip = page("clip", side: true)
    actions.setPrimary(docs, in: ws)
    XCTAssertTrue(actions.attach(notes, to: docs))
    actions.goToTab(a)
    effects.panel = RightPanelShown(showing: true, view: .assistant)
    XCTAssertTrue(actions.attach(clip, to: a))
    XCTAssertEqual(ws.liveState.beforePair?.panel, RightPanelShown(showing: true, view: .assistant))
    actions.goToTab(docs)
    actions.removeTab(notes, userInitiated: true)
    XCTAssertNotEqual(effects.panel, RightPanelShown(showing: true, view: .assistant))
  }

  // MARK: Swapping the pages shown (`BrowserActions.swapPanes`)

  /// Everything a swap may touch, as text: each page's section, parent, folder, pin and partner, the list's order, the
  /// panes and the keys.
  private func arrangement() -> [String] {
    let name = { (id: UUID?) in id.flatMap { id in self.ws.tabs.first { $0.id == id }?.title } ?? "-" }
    return ws.tabs.map { page in
      "\(page.title ?? "?") \(page.displayInSideView ? "side" : "main") under \(page.parent?.title ?? "-")"
        + " folder \(page.membership?.folderID.uuidString ?? "-") pin \(page.pinned) \(page.pinnedURL?.absoluteString ?? "-")"
        + " with \(name(page.attachedToID)) closed \(page.collapseChildren)"
    } + ["shown \(ws.primaryTab?.title ?? "-") | \(ws.secondaryTab?.title ?? "-") keys \(ws.liveState.focusedOn)"]
  }

  /// The two pages shown trade places in one step, whatever they are; swapped back, or on one ⌘Z, everything is as it
  /// was: pins, folders, parents, pairs, the order. The divider's panel is never touched, and no page is closed.
  func testSwappingThePagesShownTwiceOrUndoingItPutsEverythingBack() {
    typealias Setup = (_ main: BrowserTab, _ side: BrowserTab) -> Void
    let folder = { (page: BrowserTab) in
      let folder = PageFolder(name: "Work", icon: "📁")
      self.ws.insertFolder(folder)
      page.setMembership(FolderMembership(folderID: folder.id, dividerID: nil))
      FolderLayout.normalize(self.ws)
    }
    let pin = { (page: BrowserTab) in
      (page.pinned, page.pinnedURL) = (true, page.url)
      self.ws.place(page, after: self.ws.tabs[0], above: true)
    }
    let subpage = { (page: BrowserTab, parent: BrowserTab) in self.ws.attach(page, to: parent) }
    let withSubpage = { (page: BrowserTab) in self.ws.place(Fixture.tab("https://sub.com", title: "sub", in: self.ws, parent: page), after: page) }
    let cases: [(String, Setup)] = [
      ("plain pages", { _, _ in }),
      ("a pinned main page", { main, _ in pin(main) }),
      ("a main page in a folder", { main, _ in folder(main) }),
      ("a subpage in Main", { main, _ in subpage(main, self.ws.tabs[0]) }),
      ("a subpage in Side", { _, side in subpage(side, self.ws.tabs.first { $0.title == "side0" }!) }),
      ("a main page with a subpage", { main, _ in withSubpage(main) }),
      ("a pair", { main, side in side.attachedToID = main.id }),
      ("a pinned pair", { main, side in pin(main); side.attachedToID = main.id }),
      ("a pair in a folder", { main, side in folder(main); side.attachedToID = main.id }),
      ("a pair that can't turn round", { main, side in withSubpage(main); side.attachedToID = main.id }),
    ]
    for (name, setup) in cases {
      for undoes in [false, true] {
        library = Fixture.library()
        ws = Fixture.workspace("W", in: library)
        library.currentWorkspace = ws
        effects = RecordingEffects()
        actions = BrowserActions(library: library, preferences: preferences, effects: effects)
        _ = page("first")
        let main = page("main")
        _ = (page("last"), page("side0", side: true))
        let side = page("side", side: true)
        _ = page("side2", side: true)
        setup(main, side)
        ws.primaryTab = main
        ws.secondaryTab = side
        effects.panel = RightPanelShown(showing: true, view: .sideWebView)
        ws.liveState.focusedOn = .primary
        let before = arrangement(), what = "\(name), \(undoes ? "undone" : "swapped back")"

        XCTAssertTrue(actions.swapPanes(in: ws, focus: main), what)
        XCTAssertTrue(ws.primaryTab === side && ws.secondaryTab === main, what)
        XCTAssertTrue(main.displayInSideView && !side.displayInSideView && !main.pinned, what)
        XCTAssertEqual(ws.liveState.focusedOn, .secondary, "the keys go with the page grabbed: \(what)")
        XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .sideWebView), what)
        XCTAssertEqual(effects.undoStack.map(\.title), ["Pages swapped"], what)
        assertRuns(ws, what)
        if undoes { effects.performUndo() } else { XCTAssertTrue(actions.swapPanes(in: ws, focus: main), what) }
        XCTAssertEqual(arrangement(), before, what)
        assertRuns(ws, what)
      }
    }
  }

  /// A pair swapped is still a pair, the other way round, and its row stays where it was: the page now in Main takes
  /// the row's place, folder and pin. One that can't turn round is set aside.
  func testASwappedPairTurnsRoundInItsRow() {
    _ = page("first")
    let docs = page("docs"), notes = page("notes", side: true)
    _ = page("last")
    docs.pinned = true
    XCTAssertTrue(actions.attach(notes, to: docs))
    actions.goToTab(docs)
    let row = { SidebarRowsBuilder.rows(for: self.ws, drag: nil).compactMap { row -> String? in
      if case .tab(let tab, .main) = row.kind { return tab.title } else { return nil }
    } }
    let before = row()
    XCTAssertTrue(actions.swapPanes(in: ws))
    XCTAssertTrue(ws.attachedSide(of: notes) === docs)
    XCTAssertTrue(notes.pinned && !docs.pinned)
    XCTAssertEqual(row(), before.map { $0 == "docs" ? "notes" : $0 })
    XCTAssertEqual(ws.liveState.focusedOn, .secondary, "the keys stay with Docs")
    XCTAssertTrue(actions.detach(docs))
    actions.swapPanes(in: ws)
    XCTAssertNil(notes.attachedToID, "detached after the swap, they stay so when swapped back")
    XCTAssertNil(docs.attachedToID)

    XCTAssertTrue(actions.attach(notes, to: docs))
    _ = Fixture.tab("https://sub.com", title: "sub", in: ws, parent: docs)
    XCTAssertTrue(actions.swapPanes(in: ws))
    XCTAssertNil(docs.attachedToID)
    XCTAssertNil(notes.attachedToID, "Docs has a subpage, so it can't be a pair's side page")
    XCTAssertTrue(ws.secondaryTab === docs, "both pages still show")
  }

  /// An unused New Page is swapped, not pruned as a page left behind; a favorite and an empty pane swap nothing.
  func testAnUnusedNewPageSwapsAndAFavoriteDoesNot() throws {
    let docs = page("docs"), notes = page("notes", side: true)
    actions.setPrimary(docs, in: ws)
    actions.setSecondary(notes, in: ws)
    actions.newPage()
    let new = try XCTUnwrap(ws.primaryTab)
    XCTAssertFalse(new === docs)
    XCTAssertTrue(actions.swapPanes(in: ws))
    XCTAssertTrue(ws.secondaryTab === new && ws.tabs.contains { $0 === new })
    ws.secondaryTab = nil
    XCTAssertFalse(actions.canSwapPanes(in: ws))
    XCTAssertFalse(actions.swapPanes(in: ws))
  }
}
