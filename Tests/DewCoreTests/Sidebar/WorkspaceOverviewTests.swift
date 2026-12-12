import XCTest
@testable import DewCore

/// The Workspaces sheet (`WorkspaceOverview`): which workspaces get a card, what a card lists, what a search leaves, where
/// a dragged page may go, and the move made from it (`BrowserActions.moveTab(…inPlace:)`).
@MainActor
final class WorkspaceOverviewTests: XCTestCase {
  private var library: BrowserLibrary!
  private var home: Workspace!
  private var work: Workspace!
  private var actions: BrowserActions!
  private var effects: RecordingEffects!
  private var preferences: Preferences!

  override func setUp() async throws {
    library = Fixture.library()
    home = Fixture.workspace("Home", in: library)
    work = Fixture.workspace("Work", in: library)
    library.currentWorkspace = home
    effects = RecordingEffects()
    preferences = Preferences(defaults: UserDefaults(suiteName: "overview-\(UUID())")!)
    actions = BrowserActions(library: library, preferences: preferences, effects: effects)
  }

  @discardableResult
  private func tab(_ name: String, in workspace: Workspace? = nil, parent: BrowserTab? = nil) -> BrowserTab {
    // Its address: the name's plain letters ("Café menu" → cafmenu.example).
    let host = name.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    return Fixture.tab("https://\(host).example", title: name, in: workspace ?? home, parent: parent)
  }

  private func card(_ workspace: Workspace, query: String = "") -> WorkspaceOverview.Card? {
    WorkspaceOverview.card(for: workspace, current: library.currentWorkspace, query: query)
  }

  /// A card's rows: "a" a page, "·a" a subpage, ">a" in a folder; "[F 2]" a folder and its pages, "-D" a divider,
  /// "#side" a label.
  private func shown(_ card: WorkspaceOverview.Card?) -> [String] {
    (card?.rows ?? []).map { row in
      switch row.kind {
      case .page(let tab):
        return (row.folderID != nil ? ">" : "") + (row.isSubpage ? "·" : "") + (tab.title ?? "")
      case .folder(let folder, let pages): return "[\(folder.name) \(pages)]"
      case .divider(let divider): return "-\(divider.name)"
      case .label(let section): return "#\(section.rawValue)"
      }
    }
  }

  // MARK: Which workspaces

  /// An empty Junk drawer has a card. Archived workspaces stay out.
  func testOverviewShowsAnEmptyJunkDrawerAndOmitsArchivedWorkspaces() {
    let quick = library.ensureQuick()
    let archived = Workspace(title: "Old")
    library.addToArchivedWorkspaces(archived)

    XCTAssertEqual(WorkspaceOverview.workspaces(in: library).map(\.displayTitle), ["Home", "Work", Workspace.quickTitle])
    XCTAssertTrue(WorkspaceOverview.workspaces(in: library).last === quick)
    XCTAssertEqual(WorkspaceOverview.cards(in: library, current: home).map(\.isCurrent), [true, false, false])
  }

  // MARK: What a card lists

  func testACardListsItsWorkspaceAsTheSidebarDoesWithEverythingOpen() {
    let a = tab("a"); let a1 = tab("a1", parent: a)
    let b = tab("b"); let c = tab("c"); let d = tab("d")
    let side = tab("s"); side.displayInSideView = true
    let folder = PageFolder(name: "F")
    home.insertFolder(folder)
    folder.insertDivider(PageDivider(name: "D"), at: 0)
    b.setMembership(FolderMembership(folderID: folder.id, dividerID: nil))
    c.setMembership(FolderMembership(folderID: folder.id, dividerID: folder.dividers[0].id))
    // Closed in the sidebar: the sheet shows them all the same, and leaves the sidebar as it is.
    folder.isCollapsed = true
    a.collapseChildren = true

    XCTAssertEqual(shown(card(home)), ["a", "·a1", "[F 2]", ">b", "-D", ">c", "d", "#side", "s"])
    XCTAssertEqual(card(home)?.pageCount, 6)
    XCTAssertEqual(card(home)?.pages, [a, a1, b, c, d, side], "the pages the keys walk, top to bottom")
    XCTAssertTrue(folder.isCollapsed)
    XCTAssertTrue(a.collapseChildren)
    XCTAssertEqual(shown(card(work)), [], "an empty workspace has a card with no rows")
    XCTAssertEqual(card(work)?.pageCount, 0)
  }

  func testArchivedChatsAndTheirPagesStayOutOfOverviewAndFolderChoicesUntilRestored() throws {
    let old = AgentThread(title: "Old", sourceWorkspaceID: home.id, sourceProfileID: nil, surface: .hub)
    let chat = try XCTUnwrap(actions.openAgentThread(old))
    let hub = try XCTUnwrap(chat.workspace)
    let folder = try XCTUnwrap(actions.promoteAgentThread(old.id))
    let page = tab("Receipt", in: hub)
    page.setMembership(FolderMembership(folderID: folder.id))
    let child = tab("Invoice", in: hub, parent: page)
    let side = tab("Ticket", in: hub)
    side.displayInSideView = true
    side.setMembership(FolderMembership(folderID: folder.id))
    let solo = AgentThread(title: "Solo", sourceWorkspaceID: home.id, sourceProfileID: nil, surface: .hub)
    let soloChat = try XCTUnwrap(actions.openAgentThread(solo))
    let reply = tab("Reply", in: hub, parent: soloChat)
    let active = AgentThread(title: "Active", sourceWorkspaceID: home.id, sourceProfileID: nil, surface: .hub)
    let current = try XCTUnwrap(actions.openAgentThread(active))
    let target = try XCTUnwrap(actions.promoteAgentThread(active.id))

    actions.archiveAgentThreads([old.id, solo.id])
    hub.liveState.archivedThreadsOpen = true
    // A page can be shown beside its archived chat without bringing the chat back.
    side.displayInSideView = true
    XCTAssertEqual(WorkspaceOverview.header(for: hub, current: home).pageCount, 1)
    XCTAssertEqual(card(hub)?.pages, [current])
    XCTAssertFalse(try XCTUnwrap(card(hub)).rows.contains { $0.folderID == folder.id })
    XCTAssertNil(card(hub, query: "Invoice"))
    XCTAssertFalse(WorkspaceOverview.lists(side))
    XCTAssertEqual(WorkspaceOverview.verdict(moving: page, to: home, in: library), .unavailable)
    XCTAssertEqual(FolderLayout.shownFolders(of: hub), [target])

    actions.unarchiveAgentThreads([old.id, solo.id])
    XCTAssertEqual(Set(try XCTUnwrap(card(hub)).pages.map(\.id)), Set([chat, page, child, side, soloChat, reply, current].map(\.id)))
    XCTAssertTrue(FolderLayout.shownFolders(of: hub).contains(folder))
  }

  func testFreshNewPagesAndPagesBeingClosedAreLeftOut() {
    let a = tab("a")
    home.addToTabs(BrowserTab(url: URL(string: BrowserTab.newPageURLPrefix)!))
    let closing = tab("closing")
    closing.liveState.pendingDeletion = true
    XCTAssertEqual(card(home)?.pages, [a])
    XCTAssertEqual(card(home)?.pageCount, 1)
  }

  func testAnIncognitoCardKeepsItsPagesBackUnlessAnIncognitoWorkspaceIsShown() {
    let incognito = Fixture.workspace("Hat", in: library)
    incognito.isPrivate = true
    tab("secret", in: incognito)
    tab("a")

    let hidden = card(incognito)
    XCTAssertEqual(hidden?.hidesPages, true)
    XCTAssertEqual(hidden?.pageCount, 1, "how many, nothing of them")
    XCTAssertEqual(shown(hidden), [])
    XCTAssertNil(card(incognito, query: "secret"), "a search finds nothing of an incognito page")
    XCTAssertNotNil(card(incognito, query: "hat"), "its name is on its tile anyway")
    XCTAssertEqual(WorkspaceOverview.cards(in: library, current: home, query: "secret").count, 0)

    library.currentWorkspace = incognito
    XCTAssertEqual(card(incognito)?.hidesPages, false)
    XCTAssertEqual(shown(card(incognito)), ["secret"])
    XCTAssertEqual(shown(card(incognito, query: "SECRET")), ["secret"])
    XCTAssertEqual(shown(card(home)), ["a"], "normal workspaces show there too")
  }

  // MARK: Search

  func testASearchLeavesTheMatchesInTheirPlaces() {
    let a = tab("Alpha"); let menu = tab("Café menu", parent: a); tab("other", parent: a)
    let b = tab("Beta")
    let c = tab("Gamma")
    let folder = PageFolder(name: "F")
    home.insertFolder(folder)
    folder.insertDivider(PageDivider(name: "D"), at: 0)
    b.setMembership(FolderMembership(folderID: folder.id, dividerID: nil))
    c.setMembership(FolderMembership(folderID: folder.id, dividerID: folder.dividers[0].id))
    tab("Roadmap", in: work)

    XCTAssertEqual(shown(card(home, query: "cafe")), ["Café menu"],
                   "accents and case don't count; its page, no match, isn't shown, and it stands on its own at the top level")
    XCTAssertEqual(card(home, query: "cafe")?.matchingPages, [menu])
    XCTAssertEqual(shown(card(home, query: "alpha")), ["Alpha"], "a page without its subpages that don't match")
    XCTAssertEqual(shown(card(home, query: "gamma")), ["[F 2]", "-D", ">Gamma"], "under its folder and divider")
    XCTAssertEqual(shown(card(home, query: "beta")), ["[F 2]", ">Beta"])
    XCTAssertEqual(shown(card(home, query: "gamma.example")), ["[F 2]", "-D", ">Gamma"], "by address")
    XCTAssertNil(card(home, query: "roadmap"), "no match, no card")
    XCTAssertEqual(WorkspaceOverview.cards(in: library, current: home, query: "roadmap").map(\.workspace), [work])
    XCTAssertEqual(shown(card(work, query: " work ")), ["Roadmap"], "a workspace found by its name shows all its pages")
    XCTAssertEqual(card(work, query: "work")?.matchingPages, [], "the workspace name alone does not make its pages matches")
    let notes = tab("Work notes", in: work)
    XCTAssertEqual(card(work, query: "work")?.matchingPages, [notes], "an actual page match still opens within a workspace-name match")
    XCTAssertEqual(WorkspaceOverview.cards(in: library, current: home, query: "nothing here").count, 0)
    XCTAssertEqual(WorkspaceOverview.cards(in: library, current: home, query: "   ").count, 2, "blank is no search")

    // Subpages nest one level: a matching subpage stays under its page when that matches too, and stands on its own
    // otherwise, every one of them, looking like a top-level page.
    let board = tab("Menu board", in: work); tab("Menu card", in: work, parent: board)
    let plans = tab("Plans", in: work); tab("Menu Lisbon", in: work, parent: plans); tab("Menu Porto", in: work, parent: plans)
    XCTAssertEqual(shown(card(work, query: "menu")), ["Menu board", "·Menu card", "Menu Lisbon", "Menu Porto"],
                   "a matching page keeps its matching subpage under it; a page that doesn't match isn't shown")
    XCTAssertEqual(shown(card(work, query: "plans")), ["Plans"], "a page that matches, without its subpages that don't")
    XCTAssertEqual(shown(card(work)), ["Roadmap", "Work notes", "Menu board", "·Menu card", "Plans", "·Menu Lisbon", "·Menu Porto"],
                   "with nothing typed, every page as the sidebar lists it")
  }

  // MARK: Where a page may go

  func testDropVerdicts() {
    let a = tab("a")
    let incognito = Fixture.workspace("Hat", in: library)
    incognito.isPrivate = true
    let secret = tab("secret", in: incognito)
    let archived = Workspace(title: "Old")
    library.addToArchivedWorkspaces(archived)
    let quick = library.ensureQuick()
    let loose = tab("loose", in: quick)

    func verdict(_ tab: BrowserTab, _ target: Workspace) -> WorkspaceOverview.DropVerdict {
      WorkspaceOverview.verdict(moving: tab, to: target, in: library)
    }
    XCTAssertEqual(verdict(a, work), .allowed)
    XCTAssertEqual(verdict(a, home), .sameWorkspace)
    XCTAssertEqual(verdict(a, incognito), .incognitoBoundary)
    XCTAssertEqual(verdict(secret, work), .incognitoBoundary)
    XCTAssertEqual(verdict(loose, work), .allowed, "pages can leave Junk drawer")
    XCTAssertEqual(verdict(a, quick), .allowed, "Quick takes pages")
    XCTAssertEqual(verdict(secret, quick), .incognitoBoundary, "never an incognito one")
    XCTAssertEqual(verdict(a, archived), .unavailable)
    a.liveState.pendingDeletion = true
    XCTAssertEqual(verdict(a, work), .unavailable, "closed since the drag began")

    let agents = library.ensureAgents()
    XCTAssertEqual(verdict(tab("y"), agents), .notATarget, "Agents' card takes no page")
    XCTAssertEqual(WorkspaceOverview.moveTargets(in: library, incognito: false), [home, work, quick],
                   "a page's Move to: regular workspaces with a card, plus Junk drawer, not Agents")
    XCTAssertEqual(WorkspaceOverview.moveTargets(in: library, incognito: true), [incognito])
    for target in WorkspaceOverview.moveTargets(in: library, incognito: false) where target !== home {
      XCTAssertEqual(verdict(tab("x"), target), .allowed, "what the menu offers, a drop allows")
    }
  }

  func testAMoveTakesThePageAndItsSubpagesInTheSamePart() {
    let a = tab("a"); let a2 = tab("a2", parent: a); let a1 = tab("a1", parent: a)
    home.insertIntoTabs(a1, at: 1)
    let aside = tab("aside", parent: a); aside.displayInSideView = true
    let closing = tab("closing", parent: a); closing.liveState.pendingDeletion = true
    XCTAssertEqual(WorkspaceOverview.movingPages(a), [a, a1, a2], "in the list's order; not its split-screen or closing subpage")
    XCTAssertEqual(WorkspaceOverview.movingPages(a1), [a1])
  }

  // MARK: The drag's geometry

  func testTheCardUnderThePointerAndTheStripsEdgeScroll() {
    let one = UUID(), two = UUID(), three = UUID()
    let frames = [one: CGRect(x: -200, y: 0, width: 280, height: 400), two: CGRect(x: 94, y: 0, width: 280, height: 400),
                  three: CGRect(x: 388, y: 0, width: 280, height: 400)]
    XCTAssertEqual(WorkspaceOverview.card(at: CGPoint(x: 100, y: 10), frames: frames), two)
    XCTAssertNil(WorkspaceOverview.card(at: CGPoint(x: 85, y: 10), frames: frames), "between two cards")
    XCTAssertNil(WorkspaceOverview.card(at: CGPoint(x: 100, y: 500), frames: frames))

    XCTAssertEqual(WorkspaceOverview.edgeScrollDirection(at: 10, minX: 0, maxX: 600), -1)
    XCTAssertEqual(WorkspaceOverview.edgeScrollDirection(at: 300, minX: 0, maxX: 600), 0)
    XCTAssertEqual(WorkspaceOverview.edgeScrollDirection(at: 590, minX: 0, maxX: 600), 1)
    XCTAssertEqual(WorkspaceOverview.edgeScrollDirection(at: 57, minX: 0, maxX: 600), 0, "past the band")
    XCTAssertEqual(WorkspaceOverview.edgeScrollDirection(at: 50, minX: 0, maxX: 90), 0, "a strip too narrow keeps a middle")

    let order = [one, two, three]
    XCTAssertEqual(WorkspaceOverview.edgeScrollTarget(direction: 1, order: order, frames: frames, minX: 0, maxX: 600), three,
                   "the first card cut off at the end")
    XCTAssertEqual(WorkspaceOverview.edgeScrollTarget(direction: -1, order: order, frames: frames, minX: 0, maxX: 600), one)
    XCTAssertNil(WorkspaceOverview.edgeScrollTarget(direction: 1, order: order, frames: frames, minX: 0, maxX: 700), "at its end")
    XCTAssertNil(WorkspaceOverview.edgeScrollTarget(direction: 0, order: order, frames: frames, minX: 0, maxX: 600))
  }

  // MARK: The move made from the sheet

  func testAMoveInPlaceIsUndoneWithoutGoingToThePage() {
    let a = tab("a"); let a1 = tab("a1", parent: a); let b = tab("b")
    tab("w", in: work)
    actions.goToTab(b)
    effects.reopensPages = false

    actions.moveTab(a, to: work, inPlace: true)
    XCTAssertEqual(work.tabs.map { $0.title ?? "" }, ["w", "a", "a1"], "at the end, with its subpage")
    XCTAssertTrue(library.currentWorkspace === home)
    XCTAssertEqual(effects.reopenRequests.map { $0.map { $0.title ?? "" } }, [["a", "a1"]], "asked to open again where cookies differ")
    XCTAssertEqual(effects.toasts.last?.title, "Page moved to \(work.titleWithIcon())")
    XCTAssertNil(effects.toasts.last?.subtitle)
    XCTAssertEqual(effects.toasts.last?.showsUndo, true)

    effects.performUndo()
    XCTAssertEqual(home.tabs.map { $0.title ?? "" }, ["a", "a1", "b"], "back in its place")
    XCTAssertTrue(a1.parent === a)
    XCTAssertTrue(library.currentWorkspace === home)
    XCTAssertTrue(home.primaryTab === b, "the page shown stays the page shown")
    XCTAssertEqual(effects.reopenRequests.count, 2, "and opens again in the profile it came from")
  }

  func testAMovesUndoLeavesAPageMarkedDoneSinceWithNoUndoOfItsOwn() {
    let a = tab("a"); let b = tab("b"); let x = tab("x")
    actions.goToTab(b)
    _ = actions.removeTab(x)
    actions.moveTab(a, to: work, inPlace: true)
    actions.removeTab(a, userInitiated: false, canUndo: false)
    XCTAssertTrue(a.liveState.pendingDeletion, "a marked done by Dew")
    // The move has nothing left to put back: it's passed over, and the same press takes back the step before.
    XCTAssertEqual(undo(), ["Page moved", "Marked as done"])
    XCTAssertFalse(home.tabs.contains(a), "not back in its old workspace, flagged for deletion")
    XCTAssertEqual(home.tabs.map { $0.title ?? "" }, ["b", "x"], "the page closed before the move is back")
    XCTAssertTrue(home.primaryTab === x, "and shown, as a close's Undo goes to its page")

    // A subpage that moved with its page and was marked done since stays gone; its page comes back without it, and that
    // press ends there.
    let y = tab("y")
    _ = actions.removeTab(y)
    let c = tab("c"); let sub = tab("sub", parent: c)
    actions.moveTab(c, to: work, inPlace: true)
    actions.removeTab(sub, userInitiated: false, canUndo: false)
    XCTAssertTrue(sub.liveState.pendingDeletion, "sub marked done by Dew")
    XCTAssertEqual(undo(), ["Page moved"])
    XCTAssertEqual(home.tabs.map { $0.title ?? "" }, ["b", "x", "c"], "the page back, the subpage marked done since stays gone")
    XCTAssertFalse(home.tabs.contains(sub))
    XCTAssertTrue(y.liveState.pendingDeletion, "the close before the move waits for the next press")

    XCTAssertEqual(undo(), ["Marked as done"])
    XCTAssertFalse(y.liveState.pendingDeletion)

    // A folder moved whose pages Dew closed since: the folder itself goes back, and that press ends there.
    let z = tab("z")
    _ = actions.removeTab(z)
    let f1 = tab("f1")
    guard case .folder(let folder) = actions.group([f1]) else { return XCTFail("a folder made") }
    XCTAssertTrue(actions.moveFolder(folder, to: work))
    actions.removeTab(f1, userInitiated: false, canUndo: false)
    XCTAssertTrue(f1.liveState.pendingDeletion, "f1 marked done by Dew")
    XCTAssertEqual(undo(), ["Folder moved"])
    XCTAssertTrue(folder.workspace === home, "the folder back in its workspace")
    XCTAssertTrue(z.liveState.pendingDeletion, "the close before the move waits for the next press")
    while !actions.undoPassingOver({ effects.performUndo() }).isEmpty {}

    // Only steps with nothing to put back: the press passes over them all and ends with the stack, nothing else changing.
    let d = tab("d")
    actions.moveTab(d, to: work, inPlace: true)
    actions.removeTab(d, userInitiated: false, canUndo: false)
    let before = home.tabs.map { $0.title ?? "" }
    XCTAssertEqual(undo(), ["Page moved"])
    XCTAssertEqual(undo(), [], "nothing left")
    XCTAssertEqual(home.tabs.map { $0.title ?? "" }, before)
    XCTAssertFalse(home.tabs.contains(d))
  }

  private func undo() -> [String] { actions.undoPassingOver { effects.performUndo() } }

  func testTheShownPageMovedInPlaceIsNotFollowedAndItsUndoPutsThePanesRight() {
    let a = tab("a"); let b = tab("b")
    actions.goToTab(a)
    // After a switch that wasn't the person's own, a plain move goes with the page (its successor is the page itself).
    actions.voluntaryChange = false
    actions.moveTab(a, to: work, inPlace: true)
    XCTAssertTrue(library.currentWorkspace === home, "the window stays on its workspace")
    XCTAssertTrue(home.primaryTab === b, "the next page takes its pane")
    XCTAssertTrue(work.primaryTab === a, "an empty workspace shows the page it got")

    effects.performUndo()
    XCTAssertTrue(library.currentWorkspace === home)
    XCTAssertNil(work.primaryTab, "the workspace it left doesn't show it any more")
    XCTAssertTrue(home.primaryTab === a, "its pane still showed the page that took it: it shows the page again")
    XCTAssertEqual(home.tabs.map { $0.title ?? "" }, ["a", "b"])

    // Another page gone to since the move: the undo leaves it shown.
    let c = tab("c")
    actions.moveTab(a, to: work, inPlace: true)
    actions.goToTab(c)
    effects.performUndo()
    XCTAssertTrue(home.primaryTab === c)
    XCTAssertEqual(home.tabs.map { $0.title ?? "" }, ["a", "b", "c"])

    // Into the window's workspace, and gone to there: the undo takes it back, and the pane shows the page it showed
    // before the move, not nothing.
    let w = tab("w", in: work)
    actions.moveTab(w, to: home, inPlace: true)
    actions.goToTab(w)
    effects.performUndo()
    XCTAssertTrue(w.workspace === work)
    XCTAssertTrue(home.primaryTab === c, "not \(String(describing: home.primaryTab?.title))")
  }

  func testTheOnlyPageMovedInPlaceIsShownAgainAfterItsUndo() {
    let only = tab("only")
    actions.goToTab(only)
    actions.moveTab(only, to: work, inPlace: true)
    XCTAssertNil(home.primaryTab)
    XCTAssertTrue(library.currentWorkspace === home)
    effects.performUndo()
    XCTAssertTrue(home.primaryTab === only, "nothing took its pane: it shows again")
    XCTAssertNil(work.primaryTab)
    XCTAssertTrue(library.currentWorkspace === home)
  }

  func testAShownPageMovedInPlaceWithItsSubpagesGivesItsPaneToThePageAfterThem() {
    let a = tab("a"); let a1 = tab("a1", parent: a); let b = tab("b")
    actions.goToTab(a)
    actions.moveTab(a, to: work, inPlace: true)
    XCTAssertTrue(home.primaryTab === b, "not its own subpage, which leaves with it")
    effects.performUndo()
    XCTAssertTrue(home.primaryTab === a)

    // Its subpage is the page shown: the same, and the undo shows the subpage again.
    actions.goToTab(a1)
    actions.moveTab(a, to: work, inPlace: true)
    XCTAssertTrue(home.primaryTab === b)
    XCTAssertEqual(work.tabs.map { $0.title ?? "" }, ["a", "a1"])
    effects.performUndo()
    XCTAssertTrue(home.primaryTab === a1)

    // They are all the workspace has: the pane is empty, and the undo shows the subpage it showed.
    actions.moveTab(b, to: work, inPlace: true)
    actions.goToTab(a1)
    actions.moveTab(a, to: work, inPlace: true)
    XCTAssertNil(home.primaryTab)
    effects.performUndo()
    XCTAssertTrue(home.primaryTab === a1)
    XCTAssertTrue(library.currentWorkspace === home)

    // A subpage moved on its own, the last of its family, a page after it: its page takes the pane, as when it's marked
    // as done.
    tab("c")
    actions.moveTab(a1, to: work, inPlace: true)
    XCTAssertTrue(home.primaryTab === a, "not \(String(describing: home.primaryTab?.title))")
  }

  func testAPaneGivenAwayInPlaceSkipsThePagesAClosedFolderHides() {
    let a = tab("a"); let hidden = tab("hidden"); let c = tab("c")
    let folder = PageFolder(name: "F")
    home.insertFolder(folder)
    hidden.setMembership(FolderMembership(folderID: folder.id, dividerID: nil))
    folder.isCollapsed = true
    actions.goToTab(a)
    actions.moveTab(a, to: work, inPlace: true)
    XCTAssertTrue(home.primaryTab === c, "the next page that shows, not the one its closed folder hides")
    // Nothing else in sight is left: the hidden page, or an empty pane (`hiddenPageTakesPane`); marked as done alike.
    actions.moveTab(c, to: work, inPlace: true)
    XCTAssertTrue(home.primaryTab === (BrowserActions.hiddenPageTakesPane ? hidden : nil), "\(String(describing: home.primaryTab?.title))")
    effects.performUndo()
    XCTAssertTrue(home.primaryTab === c)
    actions.removeTab(c)
    XCTAssertTrue(home.primaryTab === (BrowserActions.hiddenPageTakesPane ? hidden : nil), "\(String(describing: home.primaryTab?.title))")

    // A subpage a collapsed page hides, the page before the one moved: the collapsed page, not its hidden subpage.
    let other = Fixture.workspace("Other", in: library)
    let x = tab("x", in: other); tab("x1", in: other, parent: x); let m = tab("m", in: other)
    x.collapseChildren = true
    actions.setPrimary(m, in: other)
    actions.moveTab(m, to: work, inPlace: true)
    XCTAssertTrue(other.primaryTab === x, "not \(String(describing: other.primaryTab?.title))")
  }

  func testASidePageMovedInPlaceLeavesAnotherWorkspacesSplitScreenAlone() {
    // Another workspace's only Side page, the one it shows: the window's split screen (this workspace's) stays as it is.
    let aside = tab("aside", in: work); aside.displayInSideView = true
    work.secondaryTab = aside
    tab("a")
    actions.moveTab(aside, to: home, inPlace: true)
    XCTAssertNil(work.secondaryTab)
    XCTAssertNil(effects.splitScreenOpen, "nothing closed the split screen of the window the sheet is over")
    effects.performUndo()
    XCTAssertTrue(work.secondaryTab === aside, "its pane was left empty: it shows again")

    // This workspace's own: its split screen closes with its last Side page, and the next Side page takes the pane.
    let mine = tab("mine"); mine.displayInSideView = true
    let other = tab("other"); other.displayInSideView = true
    home.secondaryTab = mine
    effects.setSplitScreen(open: true)
    actions.moveTab(mine, to: work, inPlace: true)
    XCTAssertTrue(home.secondaryTab === other)
    XCTAssertEqual(effects.splitScreenOpen, true)
    actions.moveTab(other, to: work, inPlace: true)
    XCTAssertNil(home.secondaryTab)
    XCTAssertEqual(effects.splitScreenOpen, false)
    effects.performUndo()
    XCTAssertTrue(home.secondaryTab === other)
    XCTAssertEqual(effects.splitScreenOpen, true, "the undo opens the split screen the move closed")

    // The split screen was shut already (the Side page kept its pane): the move leaves it, and so does its undo.
    effects.setSplitScreen(open: false)
    actions.moveTab(other, to: work, inPlace: true)
    XCTAssertNil(home.secondaryTab)
    effects.performUndo()
    XCTAssertTrue(home.secondaryTab === other)
    XCTAssertEqual(effects.splitScreenOpen, false, "nothing opens a split screen the move didn't close")

    // Into another workspace's empty Side pane, which it takes: the undo empties it again, and the window's own Side
    // panel isn't put on Side home.
    work.secondaryTab = nil
    actions.moveTab(other, to: work, inPlace: true)
    XCTAssertTrue(work.secondaryTab === other)
    let homes = effects.sideHomeShown
    effects.performUndo()
    XCTAssertNil(work.secondaryTab)
    XCTAssertTrue(home.secondaryTab === other)
    XCTAssertEqual(effects.sideHomeShown, homes, "the window's Side panel stays as it is")
  }

  /// A move by hand (the sidebar's Move to, a mini-window's Open in, the command bar, `dew`) opens its pages again in
  /// the new workspace's profile at once, as a move in place does, and its Undo in the old one; it still goes to the page.
  func testAPlainMoveOpensItsPagesAgainInTheNewProfileAndItsUndoGoesToThePage() {
    let profile = BrowserProfile(name: "Client", color: .blue)
    library.addProfile(profile)
    work.profileID = profile.id
    let a = tab("a"); let a1 = tab("a1", parent: a); let b = tab("b")
    actions.goToTab(b)
    effects.reopensPages = true
    actions.moveTab(a, to: work)
    XCTAssertEqual(effects.reopenRequests.map { $0.map { $0.title ?? "" } }, [["a", "a1"]], "asked to open again at once")
    XCTAssertEqual(effects.toasts.last?.subtitle, "Opened again in Client")
    effects.performUndo()
    XCTAssertTrue(home.primaryTab === a)
    XCTAssertEqual(effects.reopenRequests.map { $0.map { $0.title ?? "" } }, [["a", "a1"], ["a", "a1"]],
                   "and opens again in the profile it came from")
    XCTAssertTrue(a1.parent === a)
    // Several at once (a selection's Move to): each page's toast takes the last one's place, and says it when any page
    // of the run opened again (a loaded one, before a suspended one that didn't).
    effects.reopensPage = { $0 === a }
    actions.moveTab(a, to: work)
    actions.moveTab(b, to: work, stackUndo: true)
    XCTAssertEqual(effects.toasts.last?.subtitle, "Opened again in Client")
    effects.performUndo()
    actions.moveTab(b, to: work)
    XCTAssertNil(effects.toasts.last?.subtitle, "a run of its own")
    // Pages with unsaved changes ask before they open again in other cookies (`askBeforeMoving`): the pages that change
    // cookies, subpages too; Stay leaves them where they are. Its Undo asks the same way, back in their old cookies.
    effects.performUndo()
    effects.pagesAskBeforeLeaving = true
    actions.askBeforeMoving([a, b], to: work) { self.actions.moveTab(a, to: self.work) }
    XCTAssertEqual(effects.leaveAsks.last?.pages.map { $0.title ?? "" }, ["a", "a1", "b"])
    XCTAssertEqual(effects.leaveAsks.last?.action, .move(toProfile: "Client"))
    effects.answerLeave(false)
    XCTAssertTrue(a.workspace === home, "Stay: nothing moved")
    actions.askBeforeMoving([a], to: work) { self.actions.moveTab(a, to: self.work) }
    effects.answerLeave(true)
    XCTAssertTrue(a.workspace === work)
    effects.performUndo()
    XCTAssertTrue(a.workspace === work, "its Undo asks first")
    XCTAssertEqual(effects.leaveAsks.last?.action, .move(toProfile: "Personal"))
    effects.answerLeave(true)
    XCTAssertTrue(a.workspace === home)
    work.profileID = nil
    var went = false
    actions.askBeforeMoving([a], to: work) { went = true }
    XCTAssertEqual(effects.leaveAsks.last?.pages.count, 0)
    XCTAssertTrue(went, "the same cookies: nothing opens again, nothing asks")

    // Two incognito workspaces on different profiles keep different private stores: a move between them asks. On the
    // same profile they share one: nothing asks.
    let hat = Fixture.workspace("Hat", in: library), cap = Fixture.workspace("Cap", in: library)
    hat.isPrivate = true
    cap.isPrivate = true
    cap.profileID = profile.id
    let secret = tab("secret", in: hat)
    actions.askBeforeMoving([secret], to: cap) {}
    XCTAssertEqual(effects.leaveAsks.last?.pages.map { $0.title ?? "" }, ["secret"], "another profile's private store")
    effects.answerLeave(false)
    cap.profileID = nil
    went = false
    actions.askBeforeMoving([secret], to: cap) { went = true }
    XCTAssertEqual(effects.leaveAsks.last?.pages.count, 0)
    XCTAssertTrue(went, "the same private store")
  }

  func testAMoveInPlaceSaysWhenThePageOpenedAgainInAnotherProfile() {
    let profile = BrowserProfile(name: "Client", color: .blue)
    library.addProfile(profile)
    work.profileID = profile.id
    let a = tab("a"); tab("b")
    effects.reopensPages = true
    actions.moveTab(a, to: work, inPlace: true)
    XCTAssertEqual(effects.toasts.last?.subtitle, "Opened again in Client")
  }

  /// Pinned pages are always first, above the line (`PinnedSection`; the "Keep pinned pages on top" setting is gone).
  func testAPinnedPageMovedInPlaceJoinsThePinnedPages() {
    let pinned = tab("pinned", in: work); pinned.pinned = true
    tab("loose", in: work)
    let a = tab("a"); a.pinned = true
    tab("b")
    actions.moveTab(a, to: work, inPlace: true)
    XCTAssertEqual(work.tabs.map { $0.title ?? "" }, ["pinned", "a", "loose"])
    effects.performUndo()
    XCTAssertEqual(home.tabs.map { $0.title ?? "" }, ["a", "b"])
    XCTAssertEqual(work.tabs.map { $0.title ?? "" }, ["pinned", "loose"])
  }

  /// Quick isn't deleted when a move empties it; Undo puts the page back.
  func testQuickEmptiedByAMoveStaysAndItsUndoBringsThePageBack() {
    let quick = library.ensureQuick()
    let only = tab("only", in: quick)
    actions.noteNavigation(in: quick)
    actions.moveTab(only, to: work, inPlace: true)
    XCTAssertTrue(library.workspaces.contains(quick))
    XCTAssertTrue(WorkspaceOverview.workspaces(in: library).contains(quick), "its card stays, empty")
    effects.performUndo()
    XCTAssertEqual(quick.tabs, [only])
  }

  // MARK: The sheet's modal

  func testTheSheetsSizeFollowsTheWindow() {
    XCTAssertEqual(WorkspaceOverviewLayout.size(in: CGSize(width: 1440, height: 900), topBarHeight: 40), CGSize(width: 1180, height: 760))
    XCTAssertEqual(WorkspaceOverviewLayout.size(in: CGSize(width: 900, height: 600), topBarHeight: 40), CGSize(width: 852, height: 512))
    XCTAssertEqual(WorkspaceOverviewLayout.size(in: CGSize(width: 300, height: 300), topBarHeight: 40), CGSize(width: 300, height: 320),
                   "never wider than the window; a list still fits")
    XCTAssertEqual(ModalLayout.topOffset(for: .workspaceOverview, windowHeight: 900), WorkspaceOverviewLayout.margin)
    XCTAssertNil(ModalLayout.dimensions(for: .workspaceOverview).width)
    XCTAssertEqual(Modal.workspaceOverview, Modal.workspaceOverview)
    XCTAssertFalse(Modal.workspaceOverview.canShowInMiniWindow(miniWindowTabID: UUID()))
  }

  func testEscClearsTheSheetsSearchBeforeItClosesAndTheCommandOpensIt() {
    let context = PreviewCommandContext.sample()
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    env.run(.showAllWorkspaces)
    XCTAssertEqual(env.modals.modal, .workspaceOverview)
    var searching = true
    env.modals.escapeOverride = { if searching { searching = false; return true }; return false }
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertEqual(env.modals.modal, .workspaceOverview, "the first Esc clears the search")
    env.modals.clickOut(keyboardShortcut: true)
    XCTAssertNil(env.modals.modal)

    env.run(.showAllWorkspaces)
    searching = true
    env.modals.escapeOverride = { searching }
    env.modals.clickOut(keyboardShortcut: false)
    XCTAssertNil(env.modals.modal, "a click outside closes it, search or not")

    env.run(.showAllWorkspaces)
    env.run(.showAllWorkspaces)
    XCTAssertNil(env.modals.modal, "the command again closes it (its keys, its tile)")
    env.modals.present(.archivedWorkspaces)
    env.run(.showAllWorkspaces)
    XCTAssertEqual(env.modals.modal, .workspaceOverview, "over another sheet it opens")
  }

  func testTheFirstKeyStepsOffThisWorkspacesCardThenACardAtATime() {
    let a = UUID(), b = UUID(), c = UUID()
    let cards = [a, b, c]
    func key(_ at: Int?, _ forward: Bool, current: UUID? = b, cards list: [UUID]? = nil) -> Int? {
      WorkspaceOverview.cardKey(from: at, cards: list ?? cards, current: current, forward: forward)
    }
    // Nothing highlighted: the first key steps off this workspace's card (already raised), else lands on the first.
    XCTAssertEqual(key(nil, true), 2, "the card after this workspace's")
    XCTAssertEqual(key(nil, false), 0, "the card before it")
    XCTAssertEqual(key(nil, true, current: a), 1)
    XCTAssertEqual(key(nil, false, current: a), 0, "stopping at the strip's end")
    XCTAssertEqual(key(nil, true, current: UUID()), 0, "the first card when this workspace has none (a search left it out)")
    XCTAssertEqual(key(nil, true, current: nil), 0)
    XCTAssertEqual(key(7, true), 2, "a place that isn't one starts from this workspace's card")
    // A card at a time, stopping at the strip's ends.
    XCTAssertEqual(key(1, true), 2)
    XCTAssertEqual(key(1, false), 0)
    XCTAssertEqual(key(2, true), 2)
    XCTAssertEqual(key(0, false), 0)
    XCTAssertNil(key(nil, true, cards: []))
  }

  func testShiftCommandAOpensTheSheetInBothMappings() {
    for mode in [ShortcutMappingMode.modern, .classic] {
      var settings = CommandSettings()
      settings.shortcutMappingMode = mode
      let store = ShortcutStore(settings: CommandSettingsStore(persistence: InMemorySettingsPersistence(settings)),
                                remappableOrder: CommandRegistry.standard.remappableOrder, layoutID: nil)
      let keys = Shortcut("a", [.command, .shift])
      XCTAssertEqual(store.shortcuts(for: .showAllWorkspaces), [keys], "\(mode)")
      XCTAssertEqual(store.appMapping.pairs.filter { $0.shortcut == keys }.map(\.id), [.showAllWorkspaces],
                     "nothing else is on those keys (\(mode))")
      XCTAssertTrue(store.conflictingShortcuts.isEmpty, "\(mode)")
      XCTAssertTrue(store.remappableIDs.contains(.showAllWorkspaces), "and it can be changed in Settings")
    }
  }

  // MARK: The strip's opening

  /// 21 cards 280 pt wide, 14 apart, 28 pt in at each end, in a strip 1,124 pt wide: the window's card centered, the
  /// strip clamped at its ends, and the cards in view there.
  func testTheStripOpensCenteredOnThisWorkspacesCardClampedAtItsEnds() {
    func open(_ current: Int, count: Int = 21, width: CGFloat = 1124) -> WorkspaceOverview.StripOpening {
      WorkspaceOverview.stripOpening(count: count, current: current, stripWidth: width, inset: 28, cardWidth: 280, spacing: 14)
    }
    // Content: 28 + 21 × 280 + 20 × 14 + 28 = 6,216; room 5,092.
    let middle = open(10)
    XCTAssertEqual(middle.room, 5092, accuracy: 0.001)
    // Card 10's center is 28 + 10 × 294 + 140 = 3,108; less half the strip, 562: 2,546.
    XCTAssertEqual(middle.offset, 2546, accuracy: 0.001)
    XCTAssertEqual(middle.inView, [8, 9, 10, 11, 12], "the card centered and the ones partly shown each side")
    let first = open(0)
    XCTAssertEqual(first.offset, 0, "the first card can't be centered: the strip starts at its start")
    XCTAssertEqual(first.inView, [0, 1, 2, 3])
    let last = open(20)
    XCTAssertEqual(last.offset, 5092, accuracy: 0.001, "the last card: the strip at its end")
    XCTAssertEqual(last.inView, [17, 18, 19, 20])
    // Everything fits: no room to scroll.
    let few = open(1, count: 3)
    XCTAssertEqual(few.room, 0)
    XCTAssertEqual(few.offset, 0)
    XCTAssertEqual(few.inView, [0, 1, 2])
    XCTAssertEqual(open(0, count: 0).inView, [])
  }

  /// The opening's fan: every other card in view starts right under this window's card and slides to its place, both
  /// ways from the middle, one way from the strip's first or last card; the further a card goes, the later and longer.
  func testTheFanSlidesTheOtherCardsOutFromUnderThisWorkspacesCard() {
    func fan(_ current: Int, count: Int = 21) -> [WorkspaceOverview.FanSlide] {
      let opening = WorkspaceOverview.stripOpening(count: count, current: current, stripWidth: 1124, inset: 28, cardWidth: 280, spacing: 14)
      return WorkspaceOverview.fan(opening: opening, current: current, cardWidth: 280, spacing: 14)
    }
    // The middle: two each side, nearest first, each starting at card 10's place (294 pt a card).
    let middle = fan(10)
    XCTAssertEqual(middle.map(\.index), [9, 11, 8, 12])
    XCTAssertEqual(middle.map(\.dx), [294, -294, 588, -588])
    XCTAssertEqual(middle.map(\.ring), [1, 1, 2, 2])
    XCTAssertEqual(middle[0].delay, 0)
    XCTAssertEqual(middle[0].duration, 0.24, accuracy: 0.0001)
    XCTAssertEqual(middle[2].delay, 0.018, accuracy: 0.0001)
    XCTAssertEqual(middle[2].duration, 0.27, accuracy: 0.0001)
    // The first card: the strip can't center it, so the others all come out to its right.
    let first = fan(0)
    XCTAssertEqual(first.map(\.index), [1, 2, 3])
    XCTAssertTrue(first.allSatisfy { $0.dx < 0 }, "every card starts left of its place: under card 0")
    XCTAssertEqual(first.map(\.dx), [-294, -588, -882])
    XCTAssertEqual(first[2].duration, 0.30, accuracy: 0.0001, "the furthest travels longest")
    // The last: all to its left.
    let last = fan(20)
    XCTAssertEqual(last.map(\.index), [19, 18, 17])
    XCTAssertTrue(last.allSatisfy { $0.dx > 0 })
    // Near an end: the strip clamps, so card 1 isn't centered and the fan is lopsided (one left, two right).
    XCTAssertEqual(fan(1).map(\.index), [0, 2, 3])
    // However far, never past the longest slide.
    XCTAssertEqual(WorkspaceOverview.fan(opening: .init(offset: 0, inView: Array(0..<12), room: 0), current: 0, cardWidth: 280, spacing: 14)
      .map(\.duration).max() ?? 0, 0.32, accuracy: 0.0001)
    XCTAssertEqual(WorkspaceOverview.fanLength(last), 0.036 + 0.30, accuracy: 0.0001)
    // One card alone: nothing to fan.
    XCTAssertEqual(fan(0, count: 1), [])
    XCTAssertEqual(WorkspaceOverview.fanLength([]), 0)
  }

  /// While the strip moves: the cards in view, two ahead in its direction, one behind; clipped at its ends.
  func testTheCardsWantedAreThoseInViewTwoAheadAndOneBehind() {
    func demand(_ offset: CGFloat, towardEnd: Bool) -> WorkspaceOverview.StripDemand {
      WorkspaceOverview.stripDemand(count: 21, offset: offset, stripWidth: 1124, inset: 28, cardWidth: 280, spacing: 14, towardEnd: towardEnd)
    }
    XCTAssertEqual(demand(2546, towardEnd: true), WorkspaceOverview.StripDemand(inView: [8, 9, 10, 11, 12], ahead: [13, 14], behind: [7]))
    XCTAssertEqual(demand(2546, towardEnd: false), WorkspaceOverview.StripDemand(inView: [8, 9, 10, 11, 12], ahead: [7, 6], behind: [13]))
    XCTAssertEqual(demand(0, towardEnd: false), WorkspaceOverview.StripDemand(inView: [0, 1, 2, 3], ahead: [], behind: [4]))
    XCTAssertEqual(demand(5092, towardEnd: true), WorkspaceOverview.StripDemand(inView: [17, 18, 19, 20], ahead: [], behind: [16]))
    XCTAssertEqual(WorkspaceOverview.stripDemand(count: 0, offset: 0, stripWidth: 1124, inset: 28, cardWidth: 280, spacing: 14, towardEnd: true),
                   WorkspaceOverview.StripDemand(inView: [], ahead: [], behind: []))
  }

  /// A card's header alone: its name and count, its pages kept back as the full card keeps them, no rows.
  func testACardsHeaderCountsItsPagesWithoutListingThem() {
    tab("One"); tab("Two")
    let header = WorkspaceOverview.header(for: home, current: home)
    XCTAssertTrue(header.isCurrent)
    XCTAssertEqual(header.pageCount, WorkspaceOverview.card(for: home, current: home)?.pageCount)
    XCTAssertTrue(header.rows.isEmpty)
    XCTAssertFalse(WorkspaceOverview.header(for: work, current: home).isCurrent)
  }
}
