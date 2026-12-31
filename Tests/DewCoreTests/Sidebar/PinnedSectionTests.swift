import XCTest
@testable import DewCore

/// The Pinned section (`PinnedSection`): pinned pages and pinned folders above the workspace's
/// hairline, the New Page button and the rest under it. Where things show, what locking, unlocking and drops do, what
/// Clear and Tidy leave alone, new pages' places, and existing data.
@MainActor
final class PinnedSectionTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var effects: RecordingEffects!

  override func setUp() async throws {
    library = Fixture.library()
    ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("locked-"))!), effects: effects)
  }

  @discardableResult
  private func tab(_ n: String, parent: BrowserTab? = nil, pinned: Bool = false, side: Bool = false) -> BrowserTab {
    let t = Fixture.tab("https://\(n).com", title: n, in: ws, parent: parent)
    t.displayInSideView = side
    if pinned { t.pinned = true; t.pinnedURL = t.url }
    return t
  }
  private func folder(_ name: String, pinned: Bool = false, dividers: [String] = []) -> PageFolder {
    let f = PageFolder(name: name, isPinned: pinned)
    ws.insertFolder(f)
    for d in dividers { f.insertDivider(PageDivider(name: d), at: f.dividers.count) }
    return f
  }
  private func put(_ tab: BrowserTab, in folder: PageFolder?, _ divider: Int? = nil) {
    tab.setMembership(folder.map { FolderMembership(folderID: $0.id, dividerID: divider.map { folder!.dividers[$0].id }) })
  }
  private var order: [String] { ws.tabs.map { $0.title ?? "" } }
  private func named(_ n: String) -> BrowserTab { ws.tabs.first { $0.title == n }! }

  /// The list as it shows: "[F]" a folder, "🔒[F]" a pinned one, "-D(b c)" a divider with its pages, "a" a page,
  /// "🔒a" a pinned one, "──" the hairline, "+" a New Page button, "+side" the Side section's.
  /// "#main" / "#side" the sections' labels.
  /// (In a drag, without the section labels and the empty Side section's drop area; the in-place Pin target replaces
  /// the hairline row without shifting pages, so it maps to "──" in drag projections. Without a drag, "Drop here to
  /// lock" only shows with `pinArea` while nothing is pinned.)
  private func shown(drag: TabDragSession? = nil, pinArea: Bool = false) -> [String] {
    SidebarRowsBuilder.rows(for: ws, drag: drag, revealPinDropArea: pinArea).filter { row in
      guard drag != nil else { return true }
      switch row.kind {
      case .header, .emptyDropArea(.side): return false
      default: return true
      }
    }.map { row in
      switch row.kind {
      case .actions: return "──"
      case .pinDropArea: return drag != nil ? "──" : "drop.lock"
      case .createPage(let s): return s == .side ? "+side" : "+"
      case .tab(let t, _): return (t.pinned ? "🔒" : "") + (t.title ?? "")
      case .folder(let f): return (f.isPinned ? "🔒" : "") + "[\(f.name)]"
      case .divider(let d, _): return "-\(d.name)"
      case .header(let s): return "#\(s.rawValue)"
      case .emptyDropArea(let s): return "drop.\(s.rawValue)"
      case .folderDropArea(let f): return "drop[\(f.name)]"
      }
    }
  }

  // MARK: Where things show

  func testPinnedPagesAndPinnedFoldersShowAboveTheHairlineInTheirOrder() {
    tab("a"); tab("l1", pinned: true); let b = tab("b"); let l2 = tab("l2", pinned: true); tab("l2a", parent: l2); let c = tab("c")
    let pinned = folder("Pinned", pinned: true), loose = folder("Loose")
    put(c, in: pinned); c.pinned = true
    put(b, in: loose)
    XCTAssertEqual(shown(), ["🔒l1", "🔒l2", "l2a", "🔒[Pinned]", "🔒c", "──", "+", "a", "[Loose]", "b"])
    FolderLayout.normalize(ws)
    XCTAssertEqual(order, ["l1", "l2", "l2a", "c", "a", "b"], "the list keeps the order shown")
    XCTAssertTrue(PinnedSection.isShown(in: ws))
    XCTAssertEqual(PinnedSection.pages(in: ws).map(\.title), ["l1", "l2", "l2a", "c"])
    XCTAssertEqual(PinnedSection.boundaryIndex(in: ws), 4)
  }

  func testWithoutPinnedPagesTheListStartsWithTheHairline() {
    tab("a"); tab("s", side: true)
    XCTAssertEqual(shown(), ["#main", "──", "+", "a", "#side", "+side", "s"])
    XCTAssertFalse(PinnedSection.isShown(in: ws))
    XCTAssertEqual(PinnedSection.boundaryIndex(in: ws), 0)
    // "Drop here to lock" is hidden at rest (zero empty gap) and revealed on hover until a page is pinned.
    XCTAssertFalse(shown().contains("drop.lock"), "at rest: no empty lock drop row")
    XCTAssertEqual(shown(pinArea: true), ["#main", "drop.lock", "──", "+", "a", "#side", "+side", "s"])
    actions.togglePin(named("a"))
    XCTAssertFalse(shown(pinArea: true).contains("drop.lock"), "a page locked: the section shows it instead")
  }

  /// In a drag of an unpinned page, `.pinDropArea` replaces `.actions` in-place (zero shift) whether or not pages are
  /// already pinned; dragging a pinned page keeps `.actions` and shows no `.pinDropArea`.
  func testPinDropAreaReplacesActionsInPlaceForUnpinnedDragOnly() {
    let a = tab("a"); let b = tab("b")
    func rowKinds(_ page: BrowserTab) -> [SidebarRow.Kind] {
      SidebarRowsBuilder.rows(for: ws, drag: TabDragSession(draggingTab: page)).map(\.kind)
    }
    var kinds = rowKinds(a)
    XCTAssertTrue(kinds.contains(.pinDropArea(taken: false)), "nothing pinned: in-place Pin target replaces hairline")
    XCTAssertFalse(kinds.contains(.actions), "replaces actions in-place so nothing shifts")
    actions.togglePin(b)
    kinds = rowKinds(a)
    XCTAssertTrue(kinds.contains(.pinDropArea(taken: false)), "with pinned pages: compact in-place Pin badge replaces hairline")
    XCTAssertFalse(kinds.contains(.actions), "still replaces actions in-place with zero shift")
    let pinnedKinds = rowKinds(b)
    XCTAssertFalse(pinnedKinds.contains(.pinDropArea(taken: false)), "dragging a pinned page shows no Pin target")
    XCTAssertTrue(pinnedKinds.contains(.actions), "dragging a pinned page keeps the hairline")
    let page = BrowserTab(url: BrowserTab.newPageURL)
    ws.addToTabs(page)
    let newPageKinds = rowKinds(page)
    XCTAssertFalse(newPageKinds.contains(.pinDropArea(taken: false)), "dragging a New Page shows no Pin target")
    XCTAssertTrue(newPageKinds.contains(.actions), "dragging a New Page keeps the hairline")
  }

  /// Entering the in-place Pin target keeps the dragged row's slot steady (no snap back) while hiding its outline, and
  /// dropping there still pins the page even though the preserved slot is unpinned. Crossing the upper half of the
  /// hairline with a pinned page (`placeAtPinnedEnd`) parks the slot at the end of Pinned without teleporting back up.
  func testInPlacePinKeepsSlotSteadyAndPlaceAtPinnedEndKeepsPinnedDragAtEnd() {
    let l1 = tab("l1", pinned: true); let l2 = tab("l2", pinned: true); let a = tab("a"); let b = tab("b")
    let s = TabDragSession(draggingTab: b)
    XCTAssertTrue(s.updateVertical(over: a, fractionY: 0.2))
    let slotBeforePin = s.draggedPosition
    XCTAssertEqual(slotBeforePin, DropSlot(tab: a, above: true, membership: nil, pinned: false))
    XCTAssertTrue(s.enterInPlacePin())
    XCTAssertEqual(s.hoveredTarget, .pinnedSection)
    XCTAssertEqual(s.draggedPosition, slotBeforePin, "slot stays put instead of snapping back below a")
    XCTAssertTrue(s.hidesSlotOutline)
    XCTAssertFalse(s.showsSlot, "duplicate list slot outline hides while Pin is lit")
    XCTAssertFalse(s.enterInPlacePin(), "re-entering Pin is a no-op")
    TabDropResolver.dropOnPinnedSection(session: s, actions: actions)
    XCTAssertTrue(b.pinned, "dropping on Pin still pins even though preserved slot was unpinned")
    XCTAssertEqual(order, ["l1", "l2", "b", "a"])

    let pinDrag = TabDragSession(draggingTab: l1)
    XCTAssertTrue(pinDrag.placeAtPinnedEnd(in: ws))
    XCTAssertNil(pinDrag.hoveredTarget)
    XCTAssertEqual(pinDrag.draggedPosition, DropSlot(tab: b, above: false, membership: nil, pinned: true))
    XCTAssertFalse(pinDrag.placeAtPinnedEnd(in: ws), "calling again at pinned end reports unchanged")
    _ = l2
  }

  /// Dropping on Pin after hovering a pinned folder resolves a fresh end-of-Pinned slot outside that folder (never
  /// committing the hidden folder slot for a page, and never merging a dragged folder into the other pinned folder).
  func testDropOnInPlacePinAfterHoveringPinnedFolderPinsOutsideThatFolder() throws {
    let pf = folder("PinnedF", pinned: true)
    let p1 = tab("p1", pinned: true); put(p1, in: pf)
    let u = tab("u")
    let uf = folder("UnpinnedF")
    let u2 = tab("u2"); put(u2, in: uf)
    FolderLayout.normalize(ws)

    let pageDrag = TabDragSession(draggingTab: u)
    XCTAssertTrue(pageDrag.updateVertical(over: p1, fractionY: 0.8))
    XCTAssertEqual(pageDrag.draggedPosition?.membership?.folderID, pf.id)
    XCTAssertTrue(pageDrag.enterInPlacePin())
    XCTAssertEqual(pageDrag.draggedPosition?.membership?.folderID, pf.id, "hover keeps visual slot steady")
    TabDropResolver.dropOnPinnedSection(session: pageDrag, actions: actions)
    XCTAssertTrue(u.pinned)
    XCTAssertNil(FolderLayout.folder(of: u), "dropped on Pin: outside the pinned folder")

    let folderDrag = try XCTUnwrap(TabDragSession(draggingFolder: uf))
    XCTAssertTrue(folderDrag.updateVertical(over: p1, fractionY: 0.8))
    XCTAssertEqual(folderDrag.draggedPosition?.membership?.folderID, pf.id)
    XCTAssertTrue(folderDrag.enterInPlacePin())
    TabDropResolver.dropOnPinnedSection(session: folderDrag, actions: actions)
    XCTAssertTrue(uf.isPinned, "dragged folder pinned on its own")
    XCTAssertTrue(ws.folders.contains { $0 === uf }, "not merged into the other pinned folder")
    XCTAssertEqual(FolderLayout.folder(of: u2)?.id, uf.id, "kept its own pages")

    // Dropping a Favorite on Pin after hovering an unpinned row resolves a fresh pinned slot outside any folder.
    let fav = try XCTUnwrap(actions.addFavorite(url: URL(string: "https://fav.com")!, title: "fav", open: false))
    let favDrag = TabDragSession(draggingTab: fav)
    XCTAssertTrue(favDrag.updateVertical(over: u2, fractionY: 0.8))
    XCTAssertTrue(favDrag.enterInPlacePin())
    XCTAssertEqual(TabDropResolver.dropFavoriteOnList(favDrag, in: ws, actions: actions), .unfavorited)
    XCTAssertFalse(fav.isFavorite)
    XCTAssertTrue(fav.pinned, "favorite dropped on Pin lands pinned")
    XCTAssertNil(FolderLayout.folder(of: fav), "favorite dropped on Pin lands outside any folder")

    // `placeAtMainEnd` places a dragged page at Main's end outside a trailing open folder (even after hovering inside it).
    let loose = tab("loose")
    let trailing = folder("TrailingF")
    let t1 = tab("t1"); put(t1, in: trailing)
    FolderLayout.normalize(ws)
    let endDrag = TabDragSession(draggingTab: loose)
    XCTAssertTrue(endDrag.updateVertical(over: t1, fractionY: 0.8))
    XCTAssertEqual(endDrag.draggedPosition?.membership?.folderID, trailing.id)
    XCTAssertTrue(endDrag.placeAtMainEnd(in: ws))
    XCTAssertEqual(endDrag.draggedPosition, DropSlot(tab: t1, above: false, membership: nil, pinned: false))
    TabDropResolver.dropOnList(endDrag, actions: actions)
    XCTAssertNil(FolderLayout.folder(of: loose), "main-end drop lands outside the trailing folder")
    XCTAssertFalse(loose.pinned)

    // Moving from Pin onto another folder's center clears `.pinnedSection` and resolves a fresh slot immediately.
    let leavePin = TabDragSession(draggingTab: loose)
    XCTAssertTrue(leavePin.enterInPlacePin())
    XCTAssertEqual(leavePin.hoveredTarget, .pinnedSection)
    _ = leavePin.updateOverFolderRow(trailing, fractionY: 0.5)
    XCTAssertNil(leavePin.hoveredTarget, "entering a folder's center clears Pin immediately")
    XCTAssertEqual(leavePin.draggedPosition?.membership?.folderID, trailing.id)

    // `placeAtMainEnd` when Main has no unpinned pages targets `.createPage(.main)` so releasing unpins a pinned page.
    let wsPinnedOnly = Fixture.workspace("PinnedOnly", in: library)
    let onlyPinned = Fixture.tab("https://only.com", title: "only", in: wsPinnedOnly)
    onlyPinned.pinned = true
    onlyPinned.pinnedURL = onlyPinned.url
    let pinnedEnd = TabDragSession(draggingTab: onlyPinned)
    XCTAssertTrue(pinnedEnd.placeAtMainEnd(in: wsPinnedOnly))
    XCTAssertEqual(pinnedEnd.hoveredTarget, .createPage(.main))
    TabDropResolver.dropOnCreatePage(.main, session: pinnedEnd, actions: actions)
    XCTAssertFalse(onlyPinned.pinned, "releasing the only pinned page on the empty Side label unpins it into Main")
  }

  /// The Side section has no line and nothing pinned (`PinnedSection.canPin`): Pin on a side page is
  /// refused, a selection pins its Main pages only, and a side page pinned on a Mac on an earlier build lets go of its
  /// pin at launch and after a sync batch (`repair`).
  func testSidePagesCantBePinnedAndTheSideSectionHasNoLine() {
    let a = tab("a"); let s1 = tab("s1", side: true); let s2 = tab("s2", pinned: true, side: true)
    XCTAssertFalse(PinnedSection.canPin(s1))
    XCTAssertFalse(PinnedSection.contains(s2), "no line in the split screen to be above")
    XCTAssertEqual(shown(), ["#main", "──", "+", "a", "#side", "+side", "s1", "🔒s2"])
    actions.togglePin(s1)
    XCTAssertFalse(s1.pinned)
    XCTAssertEqual(effects.toasts.last?.title, BrowserActions.sidePagesCantBePinned)
    actions.applyPin(true, to: s1)
    XCTAssertFalse(s1.pinned)
    actions.pinTabs([s1, a], pinned: true)
    XCTAssertFalse(s1.pinned, "a selection pins its Main pages only")
    XCTAssertTrue(a.pinned)
    XCTAssertTrue(PinnedSection.repair(ws))
    XCTAssertFalse(s2.pinned)
    XCTAssertNil(s2.pinnedURL)
    XCTAssertFalse(PinnedSection.repair(ws), "nothing left to change")
    XCTAssertEqual(shown(), ["#main", "🔒a", "──", "+", "#side", "+side", "s1", "s2"])
  }

  /// A page sent to Side lets go of its pin, and its subpages of theirs: the trip back (⇧←) and ⌘Z give them back, with
  /// their pinned addresses. A drop there too, and the drop's Undo.
  func testAPageGoingToSideLetsGoOfItsPinAndGetsItBack() {
    tab("a"); let l = tab("l", pinned: true); let c = tab("c", parent: l, pinned: true); tab("s", side: true)
    FolderLayout.normalize(ws)
    actions.toggleTabInSideView(l, roundTrip: true)
    XCTAssertTrue(l.displayInSideView && c.displayInSideView)
    XCTAssertFalse(l.pinned || c.pinned)
    XCTAssertNil(l.pinnedURL)
    XCTAssertFalse(shown().contains { $0.hasPrefix("🔒") })
    actions.toggleTabInSideView(l, roundTrip: true)
    XCTAssertFalse(l.displayInSideView)
    XCTAssertTrue(l.pinned && c.pinned, "the trip back pins them again")
    XCTAssertEqual(l.pinnedURL, URL(string: "https://l.com"))
    XCTAssertEqual(shown().prefix(4), ["#main", "🔒l", "🔒c", "──"], "above the hairline again")
    actions.toggleTabInSideView(l, roundTrip: true)
    XCTAssertFalse(l.pinned)
    effects.performUndo()
    XCTAssertFalse(l.displayInSideView)
    XCTAssertTrue(l.pinned && c.pinned, "⌘Z pins them again")
    // A drop among the side pages: unpinned, and the drop's Undo pins them again.
    let drag = TabDragSession(draggingTab: l)
    drag.enterCreatePage(section: .side, in: ws)
    TabDropResolver.dropOnCreatePage(.side, session: drag, actions: actions)
    XCTAssertTrue(l.displayInSideView)
    XCTAssertFalse(l.pinned || c.pinned)
    effects.performUndo()
    XCTAssertFalse(l.displayInSideView)
    XCTAssertTrue(l.pinned && c.pinned)
    // A subpage that went back to Main on its own isn't pinned again by its page's trip back.
    actions.toggleTabInSideView(l, roundTrip: true)
    actions.toggleTabInSideView(c)
    XCTAssertFalse(c.displayInSideView)
    actions.toggleTabInSideView(l, roundTrip: true)
    XCTAssertTrue(l.pinned)
    XCTAssertFalse(c.pinned)
  }

  /// A pair is pinned through its main page: its row goes above the hairline with both pages. Its side page isn't pinned
  /// itself: pairing a pinned page takes its pin (the pair's Undo gives it back), and Pin on it is refused.
  func testAPairPinsThroughItsMainPage() {
    let m = tab("m"); let p = tab("p", pinned: true); tab("a")
    FolderLayout.normalize(ws)
    actions.setPrimary(p, in: ws)
    XCTAssertTrue(actions.attach(p, to: m))
    XCTAssertTrue(ws.attachedMain(of: p) === m)
    XCTAssertFalse(p.pinned, "a side page, paired or not, isn't pinned")
    XCTAssertNil(p.pinnedURL)
    effects.performUndo()
    XCTAssertNil(ws.attachedMain(of: p))
    XCTAssertFalse(p.displayInSideView)
    XCTAssertTrue(p.pinned, "the pair's Undo gives the pin back")
    XCTAssertTrue(actions.attach(p, to: m))
    XCTAssertFalse(p.pinned)
    actions.togglePin(p)
    XCTAssertFalse(p.pinned)
    XCTAssertEqual(effects.toasts.last?.title, BrowserActions.sidePagesCantBePinned)
    actions.togglePin(m)
    XCTAssertTrue(m.pinned)
    XCTAssertEqual(shown().prefix(2), ["🔒m", "──"], "the pair's row above the hairline")
    XCTAssertFalse(PinnedSection.isClearTarget(p), "Clear leaves the pinned pair's side page with its row")
  }

  func testNormalizeWithoutFoldersPutsThePinnedSectionFirst() {
    tab("a"); tab("l", pinned: true); tab("s", side: true); tab("b")
    FolderLayout.normalize(ws)
    XCTAssertEqual(order, ["l", "a", "s", "b"], "the side page keeps its place")
  }

  // MARK: Lock and unlock

  func testPinningAPageMovesItToThePinnedSectionsEndAndUnpinningToTheTopOfTheRest() {
    tab("l", pinned: true); tab("a"); let b = tab("b"); tab("b1", parent: b); tab("c")
    actions.togglePin(b)
    XCTAssertEqual(order, ["l", "b", "b1", "a", "c"], "with its subpage, after the last locked page")
    XCTAssertTrue(b.pinned)
    XCTAssertEqual(b.pinnedURL, b.url)
    XCTAssertFalse(named("b1").pinned, "a subpage keeps its own lock")
    actions.togglePin(named("l"))
    XCTAssertEqual(order, ["b", "b1", "l", "a", "c"], "first under the hairline")
    XCTAssertNil(named("l").pinnedURL)
  }

  func testPinIsOneUndo() {
    tab("a"); let b = tab("b"); tab("c")
    let f = folder("F"); put(b, in: f)
    FolderLayout.normalize(ws)
    actions.togglePin(b)
    XCTAssertEqual(shown(), ["🔒[F]", "🔒b", "──", "+", "a", "c"], "its folder's only page: the folder goes with it")
    XCTAssertEqual(effects.toasts.last?.showsUndo, true)
    effects.performUndo()
    XCTAssertEqual(shown(), ["──", "+", "a", "[F]", "b", "c"])
    XCTAssertFalse(f.isPinned)
    XCTAssertFalse(b.pinned)
    XCTAssertNil(b.pinnedURL)
  }

  /// Undo after more was done: a folder made since stays, and a subpage opened since stays under its page.
  func testAPinsUndoKeepsAFolderMadeSinceAndASubpageOpenedSince() throws {
    let a = tab("a"); tab("b")
    actions.togglePin(a)
    let g = try XCTUnwrap(actions.createFolder(in: ws, name: "G"))
    let sub = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://sub.com")!, parent: a, title: "sub"))
    XCTAssertEqual(order, ["a", "sub", "b"])
    effects.performUndo()
    XCTAssertFalse(a.pinned)
    XCTAssertTrue(ws.folders.contains { $0 === g }, "the folder made since is still there")
    XCTAssertTrue(sub.parent === a)
    XCTAssertEqual(order, ["a", "sub", "b"], "the subpage right after its page, not after the last page")
  }

  /// ... and a New Page opened since stays near where it opened, not at the list's end.
  func testAPinsUndoKeepsAPageOpenedSinceWhereItIs() throws {
    tab("a"); let b = tab("b"); tab("c")
    actions.togglePin(b)
    let new = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://new.com")!, placement: .sectionTop, title: "new"))
    XCTAssertEqual(order, ["b", "new", "a", "c"])
    effects.performUndo()
    XCTAssertFalse(b.pinned)
    XCTAssertEqual(order, ["a", "b", "new", "c"], "after the page it was after")
    _ = new
  }

  /// ... and one opened under a page whose pinned subpage goes back to it doesn't part them.
  func testAPinsUndoPutsASubpageBackRightUnderItsPagePastAPageOpenedSince() throws {
    let a = tab("a"); let child = tab("child", parent: a); let b = tab("b")
    actions.togglePin(child)
    XCTAssertNil(child.parent, "locked, it's a page of its own above the hairline")
    let copy = try XCTUnwrap(actions.duplicateTab(a, belowTab: a))
    XCTAssertTrue(ws.tabs.elementsEqual([child, a, copy, b], by: ===))
    effects.performUndo()
    XCTAssertTrue(child.parent === a)
    XCTAssertTrue(ws.tabs.elementsEqual([a, child, copy, b], by: ===), "\(order)")
  }

  /// No Undo on the toast when nothing was pinned: its Undo would undo whatever came before.
  func testPinningPagesThatArePinnedOffersNoUndo() {
    let a = tab("a", pinned: true); tab("b")
    actions.pinTabs([a], pinned: true)
    XCTAssertEqual(effects.toasts.last?.showsUndo, false)
    actions.pinTabs([named("b")], pinned: true)
    XCTAssertEqual(effects.toasts.last?.showsUndo, true)
  }

  /// A folder whose only page is pinned goes up with it, subpages and all, and comes back down when that page is
  /// unpinned: locking the one page of a folder never pulls that page out of the folder.
  func testPinningAFoldersOnlyPageTakesTheFolderWithItAndUnpinningBringsItBack() {
    tab("l", pinned: true); let a = tab("a"); tab("a1", parent: a); tab("a2", parent: a); tab("b")
    let f = folder("F"); put(a, in: f)
    FolderLayout.normalize(ws)
    actions.togglePin(a)
    XCTAssertTrue(f.isPinned)
    XCTAssertEqual(a.membership?.folderID, f.id, "still in its folder")
    XCTAssertEqual(shown(), ["🔒l", "🔒[F]", "🔒a", "a1", "a2", "──", "+", "b"])
    actions.togglePin(a)
    XCTAssertFalse(f.isPinned)
    XCTAssertEqual(shown(), ["🔒l", "──", "+", "[F]", "a", "a1", "a2", "b"], "first under the hairline")
  }

  /// A page pinned later shows last above the hairline, after a pinned folder without pages there; a pinned subpage
  /// doesn't jump above the last folder.
  func testAPagePinnedShowsAfterAnEmptyPinnedFolderAtTheSectionsEnd() throws {
    let a = tab("a"); let a1 = tab("a1", parent: a); let b = tab("b")
    let g = try XCTUnwrap(actions.createFolder(in: ws, name: "G", pinned: true))
    actions.togglePin(a1)
    XCTAssertEqual(shown(), ["🔒[G]", "drop[G]", "🔒a1", "──", "+", "a", "b"], "with no locked page before it")
    actions.togglePin(b)
    XCTAssertEqual(shown(), ["🔒[G]", "drop[G]", "🔒a1", "🔒b", "──", "+", "a"])
    let h = try XCTUnwrap(actions.createFolder(in: ws, name: "H", pinned: true))
    let c = tab("c")
    actions.togglePin(c)
    XCTAssertEqual(shown(), ["🔒[G]", "drop[G]", "🔒a1", "🔒b", "🔒[H]", "drop[H]", "🔒c", "──", "+", "a"], "after one at the end too")
    _ = (g, h)
  }

  func testPinningAPageInAFolderUnderTheHairlineTakesItOutOfTheFolder() {
    let a = tab("a"); let b = tab("b")
    let f = folder("F"); put(a, in: f); put(b, in: f)
    actions.togglePin(a)
    XCTAssertNil(a.membership)
    XCTAssertEqual(shown(), ["🔒a", "──", "+", "[F]", "b"])
  }

  func testUnpinningAPageInAPinnedFolderTakesItOutOfTheFolder() {
    let a = tab("a", pinned: true); let b = tab("b", pinned: true); tab("c")
    let f = folder("F", pinned: true); put(a, in: f); put(b, in: f)
    actions.togglePin(b)
    XCTAssertNil(b.membership)
    XCTAssertEqual(shown(), ["🔒[F]", "🔒a", "──", "+", "b", "c"])
  }

  func testPinningASubpageOfAnUnpinnedPageMakesItAPageOfItsOwnAboveTheHairline() {
    let a = tab("a"); let a1 = tab("a1", parent: a); tab("b")
    actions.togglePin(a1)
    XCTAssertNil(a1.parent)
    XCTAssertEqual(shown(), ["🔒a1", "──", "+", "a", "b"])
    effects.performUndo()
    XCTAssertTrue(a1.parent === a)
    XCTAssertEqual(order, ["a", "a1", "b"])
  }

  func testASubpageOfAPinnedPageKeepsItsPlaceWhateverItsPin() {
    let l = tab("l", pinned: true); let l1 = tab("l1", parent: l); tab("a")
    actions.togglePin(l1)
    XCTAssertTrue(l1.pinned)
    XCTAssertTrue(l1.parent === l)
    actions.togglePin(l1)
    XCTAssertFalse(l1.pinned)
    XCTAssertTrue(l1.parent === l)
    XCTAssertEqual(order, ["l", "l1", "a"])
  }

  func testPinningSeveralPagesKeepsTheirOrderBothWaysWithOneUndo() {
    tab("a"); let b = tab("b"); tab("c"); let d = tab("d")
    actions.pinTabs([d, b], pinned: true)
    XCTAssertEqual(order, ["b", "d", "a", "c"])
    actions.pinTabs([d, b], pinned: false)
    XCTAssertEqual(order, ["b", "d", "a", "c"], "under the hairline in their order")
    XCTAssertFalse(b.pinned || d.pinned)
    effects.performUndo()
    XCTAssertTrue(b.pinned && d.pinned)
  }

  /// A New Page can't be pinned, however Pin reaches it, and nothing is said: Pin is grayed out or not offered on it.
  func testANewPageIsntPinned() {
    let a = tab("a")
    let page = BrowserTab(url: BrowserTab.newPageURL)
    ws.addToTabs(page)
    XCTAssertFalse(PinnedSection.canPin(page))
    actions.applyPin(true, to: page)
    actions.applyDroppedPin(true, to: page)
    actions.togglePin(page)
    actions.pinTabs([page], pinned: true)
    XCTAssertFalse(page.pinned)
    XCTAssertTrue(effects.toasts.isEmpty, "nothing said")
    // With another page: that one is pinned, the New Page left as it is.
    actions.pinTabs([page, a], pinned: true)
    XCTAssertTrue(a.pinned)
    XCTAssertFalse(page.pinned)
    // With an address it's a page like any other.
    page.url = URL(string: "https://first.com")!
    XCTAssertTrue(PinnedSection.canPin(page))
  }

  // MARK: Folders

  func testPinningAFolderPinsItsPagesAndMovesItUpAndUnpinningBringsItDown() {
    tab("l", pinned: true); tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b); let c = tab("c"); tab("d")
    let f = folder("F"); put(b, in: f); put(c, in: f)
    FolderLayout.normalize(ws)
    actions.setPinned(true, for: f)
    XCTAssertEqual(shown(), ["🔒l", "🔒[F]", "🔒b", "b1", "🔒c", "──", "+", "a", "d"])
    XCTAssertEqual(b.pinnedURL, b.url)
    XCTAssertFalse(b1.pinned, "subpages keep their own lock")
    XCTAssertEqual(effects.toasts.last?.title, "Pinned “F”")
    actions.setPinned(false, for: f)
    XCTAssertEqual(shown(), ["🔒l", "──", "+", "[F]", "b", "b1", "c", "a", "d"], "first under the hairline")
    effects.performUndo()
    XCTAssertEqual(shown(), ["🔒l", "🔒[F]", "🔒b", "b1", "🔒c", "──", "+", "a", "d"])
  }

  func testAnEmptyFolderPinnedShowsAtThePinnedSectionsEnd() throws {
    tab("l", pinned: true); tab("a")
    let f = try XCTUnwrap(actions.createFolder(in: ws, name: "F"))
    XCTAssertEqual(shown(), ["🔒l", "──", "+", "a", "[F]", "drop[F]"])
    actions.setPinned(true, for: f)
    XCTAssertEqual(shown(), ["🔒l", "🔒[F]", "drop[F]", "──", "+", "a"])
    let g = try XCTUnwrap(actions.createFolder(in: ws, name: "G", pinned: true))
    XCTAssertTrue(g.isPinned)
    XCTAssertEqual(shown(), ["🔒l", "🔒[F]", "drop[F]", "🔒[G]", "drop[G]", "──", "+", "a"])
  }

  func testPagesPutInAPinnedFolderArePinnedAndInOneUnderTheHairlineUnpinned() {
    let a = tab("a"); let l = tab("l", pinned: true)
    let pinned = folder("Pinned", pinned: true), loose = folder("Loose")
    actions.move([a], into: pinned)
    XCTAssertTrue(a.pinned)
    XCTAssertEqual(a.pinnedURL, a.url)
    actions.move([l], into: loose)
    XCTAssertFalse(l.pinned)
    XCTAssertEqual(shown(), ["🔒[Pinned]", "🔒a", "──", "+", "[Loose]", "l"])
  }

  func testTurningPagesIntoAFolderPutsItOnTheFirstPagesSide() throws {
    let l = tab("l", pinned: true); let a = tab("a"); tab("b")
    guard case .folder(let f)? = actions.group([l, a]) else { return XCTFail("a folder") }
    XCTAssertTrue(f.isPinned)
    XCTAssertTrue(a.pinned, "the page that joined a locked one's folder is locked with it")
    XCTAssertEqual(shown(), ["🔒[New Folder]", "🔒l", "🔒a", "──", "+", "b"])
  }

  /// Not pinned while it's a New Page: it takes the folder's pin with its first address, its pinned address.
  func testANewPageInAPinnedFolderTakesItsPinWithItsFirstAddress() throws {
    let l = tab("l", pinned: true)
    let f = folder("F", pinned: true); put(l, in: f)
    let used = try XCTUnwrap(actions.newPage(in: f, openCommandBar: false))
    XCTAssertFalse(used.pinned)
    XCTAssertEqual(FolderLayout.folder(of: used)?.id, f.id, "in the folder")
    used.url = URL(string: "https://first.com")!
    XCTAssertTrue(used.pinned)
    XCTAssertEqual(used.pinnedURL, URL(string: "https://first.com")!)
    used.url = URL(string: "https://second.com")!
    XCTAssertEqual(used.pinnedURL, URL(string: "https://first.com")!, "only the first")
    XCTAssertEqual(FolderLayout.folder(of: used)?.id, f.id, "still in the folder")

    let page = try XCTUnwrap(actions.newPage(in: f, openCommandBar: false))
    XCTAssertFalse(page.pinned)
    XCTAssertEqual(FolderLayout.folder(of: page)?.id, f.id)
    XCTAssertFalse(PinnedSection.repair(ws, migrating: true), "a fresh New Page in a locked folder is as it should be")
    // Left as it is, it goes like any fresh New Page.
    let a = tab("a")
    actions.setPrimary(page, in: ws)
    actions.setPrimary(a, in: ws)
    XCTAssertNil(page.workspace)
    XCTAssertTrue(effects.confirmations.isEmpty, "no question")
  }

  /// Esc on its command bar (`discardNewPage`): it goes, back to the page that was shown.
  func testANewPageInAPinnedFolderIsGivenUpWithoutAWarning() throws {
    let l = tab("l", pinned: true)
    let f = folder("F", pinned: true); put(l, in: f)
    tab("a"); let b = tab("b")
    actions.goToTab(b)
    let page = try XCTUnwrap(actions.newPage(in: f, openCommandBar: false))
    XCTAssertFalse(page.pinned)
    actions.discardNewPage(page)
    XCTAssertNil(page.workspace)
    XCTAssertTrue(ws.primaryTab === b)
    XCTAssertTrue(effects.confirmations.isEmpty, "no question")
  }

  /// Pin on a New Page does nothing, so giving it up or leaving it still takes it; a page with an address isn't touched.
  func testGivingUpOrLeavingANewPageTakesItAfterPinAndLeavesRealPages() throws {
    let a = tab("a")
    actions.goToTab(a)
    let page = try XCTUnwrap(actions.newPage(openCommandBar: false))
    actions.togglePin(page)
    actions.discardNewPage(page)
    XCTAssertNil(page.workspace)
    XCTAssertTrue(effects.confirmations.isEmpty)
    actions.discardNewPage(a)
    XCTAssertTrue(a.workspace === ws)
    let left = try XCTUnwrap(actions.newPage(openCommandBar: false))
    actions.togglePin(left, notify: false)
    actions.setPrimary(a, in: ws)
    XCTAssertNil(left.workspace)
  }

  func testUnpinningAPageLetsGoOfItsPinnedSubpages() {
    let l = tab("l", pinned: true); let l1 = tab("l1", parent: l, pinned: true); let l2 = tab("l2", parent: l); tab("a")
    actions.togglePin(l)
    XCTAssertNil(l1.parent, "nothing is locked under the hairline")
    XCTAssertTrue(l2.parent === l)
    XCTAssertEqual(shown(), ["🔒l1", "──", "+", "l", "l2", "a"])
    effects.performUndo()
    XCTAssertTrue(l1.parent === l)
    XCTAssertEqual(order, ["l", "l1", "l2", "a"])
  }

  // MARK: New pages

  func testANewPageOpensRightUnderTheButton() throws {
    tab("l", pinned: true); let a = tab("a"); tab("b")
    actions.goToTab(a)
    let page = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertEqual(order, ["l", "", "a", "b"], "first under the hairline, not at the list's end")
    XCTAssertTrue(shown().starts(with: ["🔒l", "──", "+"]), "the button stays")
    XCTAssertTrue(actions.newPage(openCommandBar: false) === page, "the fresh one is reused")
    XCTAssertEqual(ws.tabs.count, 4)
  }

  /// A folder without pages that showed first under the hairline (placed by its anchor) comes after the new page.
  func testANewPageOpensAboveAnEmptyFolderAtTheTop() throws {
    tab("l", pinned: true)
    let f = try XCTUnwrap(actions.createFolder(in: ws, name: "F"))
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown(), ["🔒l", "──", "+", "[F]", "drop[F]"])
    let page = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertEqual(shown(), ["🔒l", "──", "+", "", "[F]", "drop[F]"], "the New Page (no title yet) right under the button")
    _ = (f, page)
  }

  func testAFreshNewPageFurtherDownComesUnderTheButton() throws {
    tab("a"); tab("b")
    let fresh = BrowserTab(url: BrowserTab.newPageURL)
    ws.addToTabs(fresh)
    XCTAssertTrue(actions.newPage(openCommandBar: false) === fresh)
    XCTAssertEqual(ws.tabs.first, fresh)
  }

  /// An empty workspace's button turns into its unused New Page, one row in its place, not a second row; given
  /// up, the button is back; used, the button is back above it, under the hairline.
  func testAnEmptyWorkspacesButtonTurnsIntoItsUnusedNewPage() throws {
    XCTAssertEqual(shown(), ["+"], "empty: only the button")
    let page = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertEqual(shown(), [""], "the New Page (no title yet) in the button's place, no hairline")
    XCTAssertTrue(actions.newPage(openCommandBar: false) === page, "the button and ⌘T go to it")
    XCTAssertEqual(shown(), [""])
    actions.discardNewPage(page)
    XCTAssertEqual(shown(), ["+"], "given up: the button again")

    let used = try XCTUnwrap(actions.newPage(openCommandBar: false))
    used.url = URL(string: "https://a.com")!
    used.title = "a"
    XCTAssertEqual(shown(), ["──", "+", "a"], "used: the button back above it")

    // "Allow multiple empty pages": the button stays beside the empty page, to open another.
    actions.removeTab(used, userInitiated: false, canUndo: false)
    actions.preferences.multipleEmptyPages = true
    let kept = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertEqual(shown(), ["──", "+", ""])
    XCTAssertFalse(ws.holdsFreshNewPage(inSide: false), "Classic sidebar's button stays too")
    XCTAssertFalse(actions.newPage(openCommandBar: false) === kept)
    XCTAssertEqual(shown(), ["──", "+", "", ""])
  }

  /// A New Page an extension holds is a page of its own: the button stays beside it, ⌘T makes another, leaving it keeps
  /// it and what was typed, and an unused one still goes. Esc on its own search gives it up.
  func testANewPageAnExtensionHoldsStaysUntilClosed() throws {
    let a = tab("a")
    let kept = try XCTUnwrap(actions.newPage(openCommandBar: false))
    kept.liveState.keptForExtension = true
    XCTAssertTrue(kept.staysWhenLeft)
    XCTAssertFalse(kept.staysEmpty, "Esc gives it up")
    XCTAssertFalse(ws.holdsFreshNewPage(inSide: false))
    let other = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertFalse(other === kept)
    XCTAssertTrue(ws.tabs.contains(kept))
    actions.goToTab(a)
    XCTAssertTrue(ws.tabs.contains(kept), "left: it stays")
    XCTAssertFalse(ws.tabs.contains(other), "an unused one goes")
    actions.goToTab(kept)
    actions.discardNewPage(kept)
    XCTAssertEqual(ws.tabs, [a])
    XCTAssertTrue(ws.primaryTab === a)
  }

  /// Anything else in the workspace keeps the button with the New Page under it.
  func testTheButtonStaysOverANewPageWithAnythingElseInTheWorkspace() throws {
    let s = tab("s", side: true)
    _ = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertEqual(shown(), ["#main", "──", "+", "", "#side", "+side", "s"], "a Side page")
    ws.removeFromTabs(s)
    XCTAssertEqual(shown(), [""])

    let other = tab("y")
    XCTAssertEqual(shown(), ["──", "+", "", "y"], "another page: the button")
    ws.removeFromTabs(other)
    XCTAssertEqual(shown(), [""])

    let f = folder("F")
    XCTAssertEqual(Array(shown().prefix(2)), ["──", "+"], "a folder: the hairline and the button")
    XCTAssertTrue(shown().contains("") && shown().contains("[F]"), "\(shown())")
    ws.removeFolder(f)
    XCTAssertEqual(shown(), [""])

    actions.togglePin(try XCTUnwrap(ws.tabs.first), notify: false)
    XCTAssertEqual(shown(), [""], "Pin on the New Page: nothing, it can't be pinned")
  }

  func testANewSidePageOpensFirstInTheSideList() throws {
    tab("a"); tab("s1", side: true); tab("s2", side: true)
    let page = try XCTUnwrap(actions.newPage(inSide: true, openCommandBar: false))
    XCTAssertEqual(ws.secondaryTabs.first, page)
    XCTAssertEqual(shown().prefix(6), ["#main", "──", "+", "a", "#side", "+side"])
  }

  func testAPageOpenedFromAPinnedPageGoesUnderTheButtonUnpinnedAndASubpageStaysWithIt() throws {
    let l = tab("l", pinned: true); tab("a")
    let f = folder("F", pinned: true); put(l, in: f)
    let copy = try XCTUnwrap(actions.duplicateTab(l, belowTab: l))
    XCTAssertFalse(copy.pinned)
    XCTAssertNil(copy.membership, "not into the locked folder")
    let sub = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://sub.com")!, parent: l, title: "sub"))
    XCTAssertEqual(shown(), ["🔒[F]", "🔒l", "sub", "──", "+", "l", "a"])
    _ = sub
  }

  /// With "Open new pages at" set to Bottom: new pages go at the bottom of Main (after unpinned pages, subpages,
  /// folders and empty folders) and at the bottom of Side; reusing an existing fresh New Page moves it to the bottom;
  /// duplicating a pinned page falls back to the bottom, while a subpage stays under its parent.
  func testNewPagePositionBottomCoversMainSideFoldersReuseAndPinnedFallback() throws {
    actions.preferences.newPagePosition = .bottom
    let l = tab("l", pinned: true)
    let a = tab("a")
    let b = tab("b"); tab("b1", parent: b)
    let f = folder("F"); let f1 = tab("f1"); put(f1, in: f)
    let empty = try XCTUnwrap(actions.createFolder(in: ws, name: "Empty"))
    FolderLayout.normalize(ws)
    actions.goToTab(a)

    let page = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertEqual(shown(), ["🔒l", "──", "+", "a", "b", "b1", "[F]", "f1", "[Empty]", "drop[Empty]", ""],
                   "Main New Page lands at the very bottom, after folders and empty folders")
    XCTAssertTrue(actions.newPage(openCommandBar: false) === page, "reuses the fresh New Page in place")

    // Move the fresh New Page to the top, then ask for New Page again: it moves back to the bottom.
    ws.insertIntoTabs(page, at: 1)
    FolderLayout.normalize(ws)
    XCTAssertTrue(actions.newPage(openCommandBar: false) === page)
    XCTAssertEqual(shown().last, "", "reused fresh New Page moves to the bottom")
    actions.discardNewPage(page)

    // Side section: new side page goes after existing side pages.
    let s1 = tab("s1", side: true); let s2 = tab("s2", side: true)
    let sideNew = try XCTUnwrap(actions.newPage(inSide: true, openCommandBar: false))
    XCTAssertEqual(ws.secondaryTabs, [s1, s2, sideNew], "Side New Page lands last in Side")
    actions.discardNewPage(sideNew)

    // Duplicating a pinned page falls back to the bottom, while a subpage stays under its parent.
    let copy = try XCTUnwrap(actions.duplicateTab(l, belowTab: l))
    let sub = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://sub.com")!, parent: l, title: "sub"))
    XCTAssertEqual(ws.primaryTabs.first, l)
    XCTAssertEqual(ws.primaryTabs[1], sub, "subpage stays under pinned parent")
    XCTAssertEqual(ws.primaryTabs.last, copy, "pinned duplicate falls back to bottom")
    _ = empty
  }

  /// An empty unpinned folder with no anchor yet (only folder in the section) stays above a bottom-placed New Page.
  func testNewPagePositionBottomGoesBelowAnEmptyUnanchoredFolder() throws {
    actions.preferences.newPagePosition = .bottom
    tab("l", pinned: true)
    let empty = try XCTUnwrap(actions.createFolder(in: ws, name: "Empty"))
    FolderLayout.normalize(ws)
    let page = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertEqual(shown(), ["🔒l", "──", "+", "[Empty]", "drop[Empty]", ""])
    _ = (empty, page)
  }

  /// Switching Bottom -> Top -> Bottom while reusing a fresh New Page keeps empty folders in their original place
  /// relative to other pages, and placing a page redirected into a workspace respects Top and Bottom.
  func testNewPagePositionRoundTripPreservesEmptyFoldersAndPlaceAtEdge() throws {
    actions.preferences.newPagePosition = .bottom
    let a = tab("a")
    let empty = try XCTUnwrap(actions.createFolder(in: ws, name: "Empty"))
    FolderLayout.normalize(ws)
    let blank = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertEqual(shown(), ["──", "+", "a", "[Empty]", "drop[Empty]", ""])

    actions.preferences.newPagePosition = .top
    XCTAssertTrue(actions.newPage(openCommandBar: false) === blank)
    XCTAssertEqual(shown(), ["──", "+", "", "a", "[Empty]", "drop[Empty]"], "Empty stays below a on move to Top")

    actions.preferences.newPagePosition = .bottom
    XCTAssertTrue(actions.newPage(openCommandBar: false) === blank)
    XCTAssertEqual(shown(), ["──", "+", "a", "[Empty]", "drop[Empty]", ""], "Empty stays below a on return to Bottom")
    // Reusing a New Page that is already at its edge leaves empty folder anchors untouched (no sync churn).
    empty.setAnchor(FolderAnchor(before: blank.id))
    let anchorBefore = empty.anchor
    XCTAssertTrue(actions.newPage(openCommandBar: false) === blank)
    XCTAssertEqual(empty.anchor, anchorBefore, "already at Bottom: anchor untouched")
    actions.discardNewPage(blank)

    // A fresh New Page inside a folder stays in its folder when ⌘T / newPage reuses it (no second blank outside).
    let inFolder = try XCTUnwrap(actions.newPage(in: empty, openCommandBar: false))
    XCTAssertTrue(actions.newPage(openCommandBar: false) === inFolder, "reuses the folder's fresh New Page")
    XCTAssertEqual(FolderLayout.folder(of: inFolder)?.id, empty.id, "stays inside its folder")
    actions.discardNewPage(inFolder)

    // A page moved in by a link rule respects Top and Bottom via `placeAtNewPageEdge`.
    let other = Fixture.workspace("Other", in: library)
    let incoming = Fixture.tab("https://in.com", title: "in", in: other)
    actions.preferences.newPagePosition = .top
    actions.moveTab(incoming, to: ws, canUndo: false)
    actions.placeAtNewPageEdge(incoming)
    XCTAssertEqual(ws.primaryTabs, [incoming, a], "redirected external link lands at Top when Top is selected")
    _ = empty
  }

  // MARK: Clear and Tidy

  func testClearClosesOnlyUnpinnedPagesUnderTheHairlineAndInTheSplitScreen() {
    let l = tab("l", pinned: true); tab("l1", parent: l); tab("a"); let b = tab("b"); tab("s", side: true)
    tab("sl", pinned: true, side: true)
    let f = folder("F"); put(b, in: f)
    XCTAssertEqual(PinnedSection.clearTargets(in: ws).map(\.title), ["a", "b", "s"])
    XCTAssertFalse(PinnedSection.isClearTarget(named("l1")), "an unlocked subpage of a locked page stays with it")
    actions.confirmClearWorkspace(ws)
    XCTAssertTrue(effects.confirmations.last?.message.contains("**3 pages**") == true)
    actions.clearWorkspace(ws)
    XCTAssertEqual(order, ["l", "l1", "sl"])
    effects.performUndo()
    XCTAssertEqual(Set(order), ["l", "l1", "a", "b", "s", "sl"])
  }

  func testClearKeepsThePagesOpenInThePanesAndClosesTheRest() {
    tab("l", pinned: true); let a = tab("a"); tab("b"); let c = tab("c"); let c1 = tab("c1", parent: c)
    let s = tab("s", side: true); tab("t", side: true)
    ws.primaryTab = a; ws.secondaryTab = s
    XCTAssertEqual(PinnedSection.clearTargets(in: ws).map(\.title), ["b", "c", "c1", "t"])
    XCTAssertTrue(PinnedSection.isClearTarget(a), "still a page Done may close (its tips read this)")
    actions.clearWorkspace(ws)
    XCTAssertEqual(order, ["l", "a", "s"])
    XCTAssertTrue(ws.primaryTab === a && ws.secondaryTab === s, "the pages shown stay shown")
    effects.performUndo()
    XCTAssertEqual(Set(order), ["l", "a", "b", "c", "c1", "s", "t"])

    // An open subpage stays, let go of by its page; Undo puts it back under it. (Undo showed a page it brought back.)
    ws.primaryTab = c1; ws.secondaryTab = s
    actions.clearWorkspace(ws)
    XCTAssertEqual(order, ["l", "c1", "s"])
    XCTAssertNil(c1.parent)
    XCTAssertTrue(ws.primaryTab === c1)
    effects.performUndo()
    XCTAssertTrue(c1.parent === c, "its page's Undo takes it back")
  }


  // MARK: Keyboard

  func testMoveUpAndDownStopAtTheHairline() {
    let l1 = tab("l1", pinned: true); let l2 = tab("l2", pinned: true); let a = tab("a"); tab("b")
    actions.moveTabUp(a)
    XCTAssertEqual(order, ["l1", "l2", "a", "b"], "the first page under the hairline doesn't go up")
    XCTAssertFalse(a.pinned)
    actions.moveTabDown(l2)
    XCTAssertEqual(order, ["l1", "l2", "a", "b"], "the last locked page doesn't go down")
    XCTAssertTrue(l2.pinned)
    actions.moveTabDown(l1)
    XCTAssertEqual(order, ["l2", "l1", "a", "b"], "within the section they move")
    actions.makeSubtab(a)
    XCTAssertNil(a.parent, "not a subpage of the last locked page")
  }

  // MARK: Drops

  func testAPageDroppedAboveTheHairlineIsPinnedAndOneDroppedUnderItUnpinned() {
    let l = tab("l", pinned: true); let a = tab("a"); let b = tab("b")
    let up = TabDragSession(draggingTab: b)
    XCTAssertEqual(up.draggedPosition, DropSlot(tab: a, above: false), "picked up in its place, under the hairline")
    XCTAssertTrue(up.updateVertical(over: l, fractionY: 0.8))
    XCTAssertEqual(up.draggedPosition?.pinned, true)
    XCTAssertEqual(shown(drag: up), ["🔒l", "b", "──", "+", "a"], "shown above the hairline while it's there")
    TabDropResolver.dropOnList(up, actions: actions)
    XCTAssertTrue(b.pinned)
    XCTAssertEqual(b.pinnedURL, b.url)
    XCTAssertEqual(order, ["l", "b", "a"])
    // A drop that locks is one Undo.
    effects.performUndo()
    XCTAssertFalse(b.pinned)
    XCTAssertNil(b.pinnedURL)
    XCTAssertEqual(order, ["l", "a", "b"])
    let again = TabDragSession(draggingTab: b)
    again.updateVertical(over: l, fractionY: 0.8)
    TabDropResolver.dropOnList(again, actions: actions)
    XCTAssertEqual(order, ["l", "b", "a"])

    let down = TabDragSession(draggingTab: l)
    XCTAssertEqual(down.draggedPosition, DropSlot(tab: b, above: true), "its own side: the next locked page")
    down.updateVertical(over: a, fractionY: 0.8)
    XCTAssertEqual(down.draggedPosition?.pinned, false)
    TabDropResolver.dropOnList(down, actions: actions)
    XCTAssertFalse(l.pinned)
    XCTAssertNil(l.pinnedURL)
    XCTAssertEqual(order, ["b", "a", "l"])
  }

  /// A New Page dropped among pinned pages isn't pinned: it goes under the hairline, at the top of Main.
  func testANewPageDroppedAmongPinnedPagesGoesUnderTheHairline() {
    let l1 = tab("l1", pinned: true); tab("l2", pinned: true); tab("a")
    let page = BrowserTab(url: BrowserTab.newPageURL)
    ws.addToTabs(page)
    let drag = TabDragSession(draggingTab: page)
    drag.updateVertical(over: l1, fractionY: 0.8)
    TabDropResolver.dropOnList(drag, actions: actions)
    XCTAssertFalse(page.pinned)
    XCTAssertEqual(shown(), ["🔒l1", "🔒l2", "──", "+", "", "a"])
  }

  func testThePickedUpPageNeverStartsAcrossTheHairline() {
    tab("l", pinned: true); let a = tab("a")
    let s = TabDragSession(draggingTab: a)
    XCTAssertNil(s.draggedPosition, "no other page on its side: shown in its place")
    XCTAssertEqual(shown(drag: s), ["🔒l", "──", "+", "a"])
  }

  func testTheHairlineIsThePinnedSectionsEnd() {
    tab("l", pinned: true); let a = tab("a"); let b = tab("b")
    let s = TabDragSession(draggingTab: b)
    s.enterPinnedSection(in: ws)
    XCTAssertEqual(s.hoveredTarget, .pinnedSection)
    XCTAssertEqual(s.draggedPosition?.tab.title, "l")
    XCTAssertEqual(s.draggedPosition?.above, false)
    XCTAssertEqual(s.draggedPosition?.pinned, true)
    TabDropResolver.dropOnPinnedSection(session: s, actions: actions)
    XCTAssertTrue(b.pinned)
    XCTAssertEqual(order, ["l", "b", "a"])
    _ = a
  }

  func testTheHairlinePinsAPageWhenNothingIsPinnedYet() {
    let a = tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b)
    let s = TabDragSession(draggingTab: b1)
    s.enterPinnedSection(in: ws)
    XCTAssertNil(s.draggedPosition, "no locked page to place it by: the row is the target")
    XCTAssertEqual(shown(drag: s).first, "──")
    TabDropResolver.dropOnPinnedSection(session: s, actions: actions)
    XCTAssertTrue(b1.pinned)
    XCTAssertNil(b1.parent, "a page of its own")
    XCTAssertEqual(shown(), ["🔒b1", "──", "+", "a", "b"])
    _ = a
  }

  func testTheNewPageButtonIsTheTopOfTheUnpinnedPages() {
    let l = tab("l", pinned: true); let a = tab("a"); tab("b")
    let s = TabDragSession(draggingTab: l)
    s.enterCreatePage(section: .main, in: ws)
    XCTAssertEqual(s.hoveredTarget, .createPage(.main))
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: a, above: true, membership: nil, pinned: false))
    TabDropResolver.dropOnCreatePage(.main, session: s, actions: actions)
    XCTAssertFalse(l.pinned)
    XCTAssertEqual(order, ["l", "a", "b"])
    XCTAssertEqual(shown(), ["──", "+", "l", "a", "b"])
  }

  func testTheNewPageButtonTakesAPinnedPageWhenNothingElseIsUnderTheHairline() {
    let l1 = tab("l1", pinned: true); tab("l2", pinned: true)
    let s = TabDragSession(draggingTab: l1)
    s.enterCreatePage(section: .main, in: ws)
    XCTAssertNil(s.draggedPosition)
    TabDropResolver.dropOnCreatePage(.main, session: s, actions: actions)
    XCTAssertFalse(l1.pinned)
    XCTAssertEqual(shown(), ["🔒l2", "──", "+", "l1"])
  }

  func testAFolderDraggedAcrossTheHairlineIsPinnedWithItsPages() throws {
    tab("l", pinned: true); let a = tab("a"); let b = tab("b"); tab("c")
    let f = folder("F"); put(a, in: f); put(b, in: f)
    FolderLayout.normalize(ws)
    let s = try XCTUnwrap(TabDragSession(draggingFolder: f))
    XCTAssertEqual(s.draggedPosition?.pinned, false, "picked up on its own side")
    s.updateVertical(over: named("l"), fractionY: 0.8)
    XCTAssertEqual(shown(drag: s), ["🔒l", "[F]", "──", "+", "c"], "its row above the hairline, its pages hidden")
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertTrue(f.isPinned)
    XCTAssertTrue(a.pinned && b.pinned)
    XCTAssertEqual(shown(), ["🔒l", "🔒[F]", "🔒a", "🔒b", "──", "+", "c"])
  }

  /// A workspace without pages: its folders have no pages to carry them, so the drag carries the folder itself
  /// (`TabDragSession.draggingTab` nil).
  func testAnEmptyFolderInAWorkspaceWithoutPagesIsDraggedIntoThePinnedSectionAndBack() throws {
    let f = try XCTUnwrap(actions.createFolder(in: ws, name: "F"))
    let s = TabDragSession(draggingFolder: f)
    XCTAssertNil(s.draggingTab, "no page carries it")
    XCTAssertNil(s.draggedPosition, "in its place")
    XCTAssertEqual(shown(drag: s), ["──", "+", "[F]"], "its row only, as a carried folder's")
    XCTAssertTrue(SidebarRowsBuilder.rows(for: ws, drag: s).contains { $0.kind == .pinDropArea(taken: false) },
                  "Drop here to lock shows for it, as for a page")
    s.enterPinnedSection(in: ws)
    XCTAssertEqual(s.hoveredTarget, .pinnedSection)
    XCTAssertNil(s.draggedPosition, "nothing locked to place it by: the area is the target")
    TabDropResolver.dropOnPinnedSection(session: s, actions: actions)
    XCTAssertTrue(f.isPinned)
    XCTAssertEqual(shown(), ["🔒[F]", "drop[F]", "──", "+"])
    XCTAssertTrue(effects.toasts.isEmpty, "a drop shows no toast")
    effects.performUndo()
    XCTAssertFalse(f.isPinned, "one Undo")
    XCTAssertEqual(shown(), ["──", "+", "[F]", "drop[F]"])

    // Pinned again, then back under the hairline on the New Page button.
    let again = TabDragSession(draggingFolder: f)
    again.enterPinnedSection(in: ws)
    TabDropResolver.dropOnPinnedSection(session: again, actions: actions)
    XCTAssertTrue(f.isPinned)
    let back = TabDragSession(draggingFolder: f)
    XCTAssertFalse(SidebarRowsBuilder.rows(for: ws, drag: back).contains { $0.kind == .pinDropArea(taken: false) },
                   "no Drop here to lock for what's above the hairline")
    back.enterCreatePage(section: .main, in: ws)
    XCTAssertNil(back.draggedPosition)
    TabDropResolver.dropOnCreatePage(.main, session: back, actions: actions)
    XCTAssertFalse(f.isPinned)
    XCTAssertEqual(shown(), ["──", "+", "[F]", "drop[F]"])
  }

  func testAnEmptyFolderDraggedAmongPagesShowsWhereItLandsOnEitherSideOfTheHairline() throws {
    tab("l", pinned: true); let a = tab("a"); tab("b")
    let f = try XCTUnwrap(actions.createFolder(in: ws, name: "F"))
    XCTAssertEqual(shown(), ["🔒l", "──", "+", "a", "b", "[F]", "drop[F]"])

    // Within its section: right above a, its row only while it's dragged.
    let s = TabDragSession(draggingFolder: f)
    s.updateVertical(over: a, fractionY: 0.2)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: a, above: true, membership: nil, pinned: false))
    XCTAssertEqual(shown(drag: s), ["🔒l", "──", "+", "[F]", "a", "b"])
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown(), ["🔒l", "──", "+", "[F]", "drop[F]", "a", "b"])

    // Across the hairline: under the last pinned page, pinned there.
    let up = TabDragSession(draggingFolder: f)
    up.updateVertical(over: named("l"), fractionY: 0.8)
    XCTAssertEqual(up.draggedPosition?.pinned, true)
    XCTAssertEqual(shown(drag: up), ["🔒l", "[F]", "──", "+", "a", "b"], "above the hairline")
    TabDropResolver.dropOnList(up, actions: actions)
    XCTAssertTrue(f.isPinned)
    XCTAssertEqual(shown(), ["🔒l", "🔒[F]", "drop[F]", "──", "+", "a", "b"])
    effects.performUndo()
    XCTAssertFalse(f.isPinned, "one Undo")
    XCTAssertEqual(shown(), ["🔒l", "──", "+", "[F]", "drop[F]", "a", "b"])
  }

  func testAPageDroppedIntoAPinnedFolderIsPinnedAndASubpageUnderAnUnpinnedPageUnpinned() {
    let l = tab("l", pinned: true); let a = tab("a"); let x = tab("x", pinned: true)
    let f = folder("F", pinned: true); put(l, in: f)
    FolderLayout.normalize(ws)
    let into = TabDragSession(draggingTab: a)
    into.updateVertical(over: l, fractionY: 0.8)
    XCTAssertEqual(into.draggedPosition?.membership?.folderID, f.id)
    TabDropResolver.dropOnList(into, actions: actions)
    XCTAssertTrue(a.pinned)
    XCTAssertEqual(FolderLayout.folder(of: a)?.id, f.id)

    let b = tab("b")
    let sub = TabDragSession(draggingTab: x)
    sub.updateVertical(over: b, fractionY: 0.8)
    sub.updateHorizontal(fractionX: 0.9)
    XCTAssertEqual(sub.draggedIsSubTab, true)
    TabDropResolver.dropOnList(sub, actions: actions)
    XCTAssertTrue(x.parent === b)
    XCTAssertFalse(x.pinned, "nothing is locked under the hairline")
  }

  func testAPinnedSidePageDroppedInMainUnderTheHairlineIsUnpinned() {
    let a = tab("a"); let s = tab("s", pinned: true, side: true)
    let drag = TabDragSession(draggingTab: s)
    drag.updateVertical(over: a, fractionY: 0.8)
    TabDropResolver.dropOnList(drag, actions: actions)
    XCTAssertFalse(s.displayInSideView)
    XCTAssertFalse(s.pinned)
    XCTAssertEqual(order, ["a", "s"])
    // Undo: back in the split screen (not left in Main), where nothing is pinned: the pin it had there (data from a Mac on
    // an earlier build) doesn't come back (`PinSnapshot.restore`, `PinnedSection.canPin`).
    effects.performUndo()
    XCTAssertTrue(s.displayInSideView)
    XCTAssertFalse(s.pinned)
    XCTAssertEqual(shown(), ["#main", "──", "+", "a", "#side", "+side", "s"])
  }

  /// Dew Agent names a page pinned by Lock itself or by a drop (on the Pinned section, or a slot above the hairline), not the
  /// pages pinned with their folder, nor a pinned page dropped among the pinned ones again.
  func testPinAndADropThatPinsAskForAName() {
    var named: [String] = []
    actions.onTabPinned = { named.append($0.title ?? "") }
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d"); let l = tab("l", pinned: true)
    let f = folder("F"); put(b, in: f)
    actions.togglePin(a, notify: false)
    actions.setPinned(true, for: f)
    let drag = TabDragSession(draggingTab: c)
    drag.enterPinnedSection(in: ws)
    TabDropResolver.dropOnPinnedSection(session: drag, actions: actions)
    XCTAssertTrue(a.pinned && b.pinned && c.pinned)
    XCTAssertEqual(named, ["a", "c"])
    let onSlot = TabDragSession(draggingTab: d)
    onSlot.updateVertical(over: l, fractionY: 0.8)
    TabDropResolver.dropOnList(onSlot, actions: actions)
    XCTAssertTrue(d.pinned, "dropped above the hairline")
    let again = TabDragSession(draggingTab: c)
    again.updateVertical(over: l, fractionY: 0.2)
    TabDropResolver.dropOnList(again, actions: actions)
    XCTAssertTrue(c.pinned)
    XCTAssertEqual(named, ["a", "c", "d"], "a locked page moved among the locked ones isn't named again")
    let e = tab("e")
    let inFolder = TabDragSession(draggingTab: e)
    inFolder.updateVertical(over: b, fractionY: 0.8)
    TabDropResolver.dropOnList(inFolder, actions: actions)
    XCTAssertTrue(e.pinned && e.membership?.folderID == f.id, "dropped in the locked folder")
    XCTAssertEqual(named, ["a", "c", "d"], "a page dropped in a locked folder isn't named, as the folder's lock names none")
  }

  // MARK: Existing data, and a Mac on an earlier build

  func testRepairLeavesAWorkspaceThatFollowsTheRuleAlone() {
    let l = tab("l", pinned: true); tab("l1", parent: l); tab("a")
    let f = folder("F", pinned: true); put(l, in: f)
    let g = folder("G"); put(named("a"), in: g)
    XCTAssertFalse(PinnedSection.repair(ws, migrating: true))
  }

  /// After a sync batch only a pinned subpage is put right: a folder and its pages can come in separate batches, and
  /// settling them in between would undo what the other Mac did.
  func testOutsideTheOneTimeUpdateFoldersAreLeftAsTheyCome() {
    let a = tab("a", pinned: true); let b = tab("b"); let c = tab("c")
    let f = folder("F"); put(a, in: f); put(b, in: f)
    let g = folder("G", pinned: true); put(c, in: g)
    XCTAssertFalse(PinnedSection.repair(ws))
    XCTAssertEqual(ws.folders.count, 2)
    XCTAssertFalse(f.isPinned)
    XCTAssertEqual(FolderLayout.folder(of: c)?.id, g.id)
    // What shows: each folder on its own side with its pages; Clear spares what's pinned or above the hairline.
    XCTAssertEqual(shown(), ["🔒[G]", "c", "──", "+", "[F]", "🔒a", "b"])
    XCTAssertEqual(PinnedSection.clearTargets(in: ws).map(\.title), ["b"])
  }

  func testRepairDetachesAPinnedSubpageOfAnUnpinnedPage() {
    let a = tab("a"); let a1 = tab("a1", parent: a); a1.pinned = true; let a2 = tab("a2", parent: a); tab("b")
    XCTAssertTrue(PinnedSection.repair(ws))
    XCTAssertNil(a1.parent)
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown(), ["🔒a1", "──", "+", "a", "a2", "b"], "the subpage after it stays its page's, not the promoted one's")
    XCTAssertTrue(a2.parent === a)
    XCTAssertEqual(order, ["a1", "a", "a2", "b"])
    XCTAssertFalse(PinnedSection.repair(ws), "and it's settled: nothing more at the next launch")
    // Under an unpinned page in a pinned folder (a Mac on an earlier build put it there) a pinned subpage stays: its
    // page shows above the hairline.
    let u = tab("u"); let u1 = tab("u1", parent: u, pinned: true)
    let f = folder("F", pinned: true); put(u, in: f)
    XCTAssertFalse(PinnedSection.repair(ws))
    XCTAssertTrue(u1.parent === u)
  }

  func testPinningTheFirstOfTwoSubpagesLeavesTheOtherWithItsPage() {
    let a = tab("a"); let a1 = tab("a1", parent: a); let a2 = tab("a2", parent: a)
    actions.togglePin(a1)
    XCTAssertEqual(shown(), ["🔒a1", "──", "+", "a", "a2"])
    XCTAssertTrue(a2.parent === a)
    let l = tab("l", pinned: true); let l1 = tab("l1", parent: l, pinned: true); let l2 = tab("l2", parent: l)
    FolderLayout.normalize(ws)
    actions.togglePin(l)
    XCTAssertEqual(shown(), ["🔒a1", "🔒l1", "──", "+", "l", "l2", "a", "a2"], "its locked subpage stays above, the other goes with it")
    XCTAssertTrue(l2.parent === l)
    XCTAssertNil(l1.parent)
  }

  func testAnUnpinnedSubpageMadeAPageLeavesAPinnedFolder() {
    let l = tab("l", pinned: true); let l1 = tab("l1", parent: l); tab("a")
    let f = folder("F", pinned: true); put(l, in: f)
    XCTAssertEqual(l1.membership?.folderID, f.id, "a subpage is in its page's folder")
    actions.removeSubtab(l1)
    XCTAssertNil(l1.membership)
    XCTAssertEqual(shown(), ["🔒[F]", "🔒l", "──", "+", "l1", "a"])
  }

  func testRepairPinsAFolderWhosePagesAreAllPinned() {
    let a = tab("a", pinned: true); let b = tab("b", pinned: true); tab("c")
    let f = folder("F"); put(a, in: f); put(b, in: f)
    let empty = folder("Empty")
    XCTAssertTrue(PinnedSection.repair(ws, migrating: true))
    XCTAssertTrue(f.isPinned)
    XCTAssertFalse(empty.isPinned, "one without pages stays where it is")
    XCTAssertEqual(ws.folders.count, 2)
    XCTAssertEqual(shown(), ["🔒[F]", "🔒a", "🔒b", "──", "+", "c", "[Empty]", "drop[Empty]"])
  }

  func testRepairSplitsAFolderHoldingBothIntoItAndAPinnedTwin() {
    let a = tab("a", pinned: true); let b = tab("b"); let c = tab("c", pinned: true); let d = tab("d"); let e = tab("e", pinned: true)
    let f = folder("Work", dividers: ["Docs", "Refs"])
    f.icon = "💼"
    put(a, in: f); put(b, in: f); put(c, in: f, 0); put(d, in: f, 0); put(e, in: f, 1)
    let refs = f.dividers[1]
    XCTAssertTrue(PinnedSection.repair(ws, migrating: true))
    FolderLayout.normalize(ws)
    let twin = try! XCTUnwrap(ws.folder(withID: PinnedSection.twinID(of: f.id)))
    XCTAssertTrue(twin.isPinned)
    XCTAssertFalse(f.isPinned)
    XCTAssertEqual(twin.name, "Work")
    XCTAssertEqual(twin.icon, "💼")
    XCTAssertEqual(shown(), ["🔒[Work]", "🔒a", "-Docs", "🔒c", "-Refs", "🔒e", "──", "+", "[Work]", "b", "-Docs", "d"])
    XCTAssertTrue(twin.dividers.contains(refs), "a divider with only locked pages goes over as it is")
    XCTAssertEqual(f.dividers.map(\.name), ["Docs"])
    XCTAssertEqual(twin.divider(withID: PinnedSection.twinID(of: f.dividers[0].id))?.name, "Docs", "one holding both gets a twin")
    // Again (the same update on another Mac, synced here): nothing more.
    XCTAssertFalse(PinnedSection.repair(ws, migrating: true))
    XCTAssertEqual(ws.folders.count, 2)
  }

  func testTheTwinsIdIsTheSameOnEveryMacAndNeverTheFoldersOwn() {
    let id = UUID()
    XCTAssertEqual(PinnedSection.twinID(of: id), PinnedSection.twinID(of: id))
    XCTAssertNotEqual(PinnedSection.twinID(of: id), id)
    XCTAssertNotEqual(PinnedSection.twinID(of: PinnedSection.twinID(of: id)), id, "a twin's twin isn't the folder again")
    XCTAssertNotEqual(PinnedSection.twinID(of: UUID()), PinnedSection.twinID(of: id))
  }

  func testRepairTakesAnUnpinnedPageOutOfAPinnedFolder() {
    let l = tab("l", pinned: true); let a = tab("a"); tab("b")
    let f = folder("F", pinned: true); put(l, in: f); put(a, in: f)
    XCTAssertTrue(PinnedSection.repair(ws, migrating: true))
    XCTAssertNil(a.membership)
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown(), ["🔒[F]", "🔒l", "──", "+", "a", "b"])
  }

  func testRepairingEveryWorkspaceRecordsTheChanges() {
    let a = tab("a", pinned: true)
    let f = folder("F"); put(a, in: f)
    _ = library.changeLog.drain()
    actions.repairPinnedSections(migrating: true)
    XCTAssertTrue(f.isPinned)
    XCTAssertTrue(library.changeLog.drain().folders.contains(f), "saved and synced like a change made by hand")
  }

  // MARK: Storage

  func testAFoldersPinIsSavedAndSynced() {
    let f = folder("F", pinned: true)
    XCTAssertTrue(SessionStore.record(for: f, in: ws).pinned)
    let restored = SessionStore.folders([SessionStore.record(for: f, in: ws)], dividers: [:])
    XCTAssertEqual(restored.first?.isPinned, true)
    XCTAssertEqual(LiveSyncRecords.folderRecord(f, in: library)?["pinned"]?.bool, true)
  }
}
