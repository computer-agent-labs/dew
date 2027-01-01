import XCTest
@testable import DewCore

@MainActor
final class TabDragRulesTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var effects: RecordingEffects!

  override func setUp() async throws {
    library = Fixture.library()
    ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("drag-"))!), effects: effects)
  }

  @discardableResult
  private func tab(_ n: String, parent: BrowserTab? = nil) -> BrowserTab { Fixture.tab("https://\(n).com", title: n, in: ws, parent: parent) }
  private var order: [String] { ws.tabs.map { $0.title ?? "" } }
  private func parentOf(_ n: String) -> String? { ws.tabs.first { $0.title == n }?.parent?.title }

  func testInitialSlotIsNextNonSelectedTabBelowElseAbove() {
    let a = tab("a"); let b = tab("b"); tab("b1", parent: b); let c = tab("c")
    let s = TabDragSession(draggingTab: b)
    XCTAssertEqual(s.selectedTabs.map(\.title), ["b", "b1"])
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: c, above: true))
    let last = TabDragSession(draggingTab: c)
    XCTAssertEqual(last.draggedPosition?.tab.title, "b1")
    XCTAssertEqual(last.draggedPosition?.above, false)
    _ = a
  }

  func testVerticalRuleMidlineAndHapticCondition() {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d")
    let s = TabDragSession(draggingTab: d)                // initial: (c, below)
    XCTAssertTrue(s.updateVertical(over: b, fractionY: 0.8), "same side (below), different row → haptic")
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: b, above: false))
    XCTAssertFalse(s.updateVertical(over: c, fractionY: 0.2), "below b → above c is the same gap → no haptic")
    XCTAssertTrue(s.updateVertical(over: c, fractionY: 0.7), "flip within a row → haptic")
    XCTAssertFalse(s.updateVertical(over: d, fractionY: 0.1), "rows in the selection are ignored")
    XCTAssertFalse(s.updateVertical(over: c, fractionY: 0.9), "no change → no haptic")
    _ = a
  }

  func testHorizontalHysteresisAndTopSlotRule() {
    let a = tab("a"); let b = tab("b"); tab("c")
    let s = TabDragSession(draggingTab: b)
    XCTAssertTrue(s.updateHorizontal(fractionX: 0.6))
    XCTAssertEqual(s.draggedIsSubTab, true)
    XCTAssertFalse(s.updateHorizontal(fractionX: 0.5), "45–55 % keeps the previous value")
    XCTAssertEqual(s.draggedIsSubTab, true)
    XCTAssertTrue(s.updateHorizontal(fractionX: 0.4))
    XCTAssertEqual(s.draggedIsSubTab, false)
    s.updateVertical(over: a, fractionY: 0.1)             // top slot of the section
    s.updateHorizontal(fractionX: 0.9)
    XCTAssertEqual(s.draggedIsSubTab, false, "no indent at the very top slot")
  }

  func testWorkspaceTilesAndPlusTickOnEntryButSplitScreenDoesNot() {
    let one = Fixture.workspace("One", in: library), two = Fixture.workspace("Two", in: library)
    let a = tab("a"); tab("b")
    let s = TabDragSession(draggingTab: a)
    XCTAssertTrue(s.enter(.workspace(one.id)), "onto a tile → haptic")
    XCTAssertFalse(s.enter(.workspace(one.id)), "still on that tile → none")
    XCTAssertTrue(s.enter(.workspace(two.id)), "onto the next tile → haptic")
    s.hoveredTarget = nil                                  // the gap between two tiles
    XCTAssertTrue(s.enter(.workspace(two.id)), "back onto a tile after the gap → haptic")
    XCTAssertTrue(s.enter(.newWorkspaceButton), "onto \"+\" → haptic")
    XCTAssertFalse(s.enter(.splitScreen(toSide: true)), "split-screen target → none")
    XCTAssertEqual(s.hoveredTarget, .splitScreen(toSide: true))
    XCTAssertNil(s.draggedPosition, "the split-screen target still clears the slot")
  }

  /// One target at a time: a target off the list takes the slot's place, over nothing there's
  /// neither (the page back in its place, its own indent), and back over a row the slot returns.
  func testATargetOffTheListOrNothingLeavesNoSlot() {
    let one = Fixture.workspace("One", in: library)
    let a = tab("a"); let b = tab("b"); tab("c")
    let s = TabDragSession(draggingTab: ws.tabs[2])
    for target in [SidebarDropTarget.workspace(one.id), .newWorkspaceButton, .favorites, .emptyArea(.side), .splitScreen(toSide: true)] {
      s.updateVertical(over: a, fractionY: 0.2)
      XCTAssertEqual(s.draggedPosition, DropSlot(tab: a, above: true))
      XCTAssertNil(s.hoveredTarget, "the slot is the target")
      s.enter(target)
      XCTAssertEqual(s.hoveredTarget, target)
      XCTAssertNil(s.draggedPosition, "\(target): no slot in the list besides it")
    }
    XCTAssertTrue(s.enter(.emptyArea(.main)), "an empty area ticks")
    s.updateVertical(over: b, fractionY: 0.8)
    s.updateHorizontal(fractionX: 0.9)
    XCTAssertEqual(s.draggedIsSubTab, true)
    s.leaveTargets()
    XCTAssertNil(s.hoveredTarget)
    XCTAssertNil(s.draggedPosition)
    XCTAssertNil(s.draggedIsSubTab, "its own indent")
    XCTAssertEqual(SidebarRowsBuilder.rows(for: ws, drag: s).compactMap(\.tab).map(\.title), ["a", "b", "c"],
                   "over nothing the page is back in its place")
  }

  /// Its own section's empty area as the target keeps the page out of that section: the area (there because the page was
  /// shown elsewhere) stays under the pointer. Putting the page back took it away, and the targets flipped at each move.
  func testItsOwnSectionsEmptyAreaKeepsThePageOutOfIt() {
    let a = tab("a"); let side = tab("s"); side.displayInSideView = true
    let s = TabDragSession(draggingTab: a)
    func rows() -> [String] { SidebarRowsBuilder.rows(for: ws, drag: s).map(\.debugID) }
    s.updateVertical(over: side, fractionY: 0.2)
    XCTAssertTrue(rows().contains("empty.main"), "Main's only page shown in Side: Main's empty area")
    s.enter(.emptyArea(.main))
    XCTAssertTrue(rows().contains("empty.main"), "the area stays while it's the target")
    XCTAssertFalse(rows().contains("tab.\(a.id).main"))
    s.enter(.emptyArea(.side))
    XCTAssertTrue(rows().contains("tab.\(a.id).main"), "another section's area: the page in its place")
    s.leaveTargets()
    XCTAssertFalse(rows().contains("empty.main"), "over nothing: back in Main")
  }

  /// The Side section presented with the same logic as Main: while a page is
  /// dragged, a Side section with pages shows no drop area, only the slot among its pages, under its New Side Page row.
  /// One that looks empty is its drop area alone, which as the target keeps its own page out of it.
  func testTheSideSectionShowsItsDropAreaOnlyWhenItLooksEmptyAsMain() {
    let a = tab("a"); let side = tab("s"); side.displayInSideView = true
    func rows(_ s: TabDragSession) -> [String] { SidebarRowsBuilder.rows(for: ws, drag: s).map(\.debugID) }
    let main = TabDragSession(draggingTab: a)
    XCTAssertEqual(rows(main).suffix(2), ["create.side", "tab.\(side.id).side"], "pages: no drop area")
    main.updateVertical(over: side, fractionY: 0.8)
    XCTAssertEqual(rows(main).suffix(3), ["create.side", "tab.\(side.id).side", "tab.\(a.id).side"], "the slot among them")
    let own = TabDragSession(draggingTab: side)
    XCTAssertFalse(rows(own).contains("empty.side"), "its only page in its place: no drop area")
    own.updateVertical(over: a, fractionY: 0.8)
    XCTAssertEqual(rows(own).suffix(3), ["tab.\(side.id).main", "header.side", "empty.side"], "its only page shown in Main: its drop area")
    own.enter(.emptyArea(.side))
    XCTAssertEqual(rows(own).suffix(3), ["tab.\(a.id).main", "header.side", "empty.side"], "the area stays while it's the target")
    own.leaveTargets()
    XCTAssertEqual(rows(own).suffix(2), ["create.side", "tab.\(side.id).side"], "over nothing: back in Side")
  }

  /// Main's label (beside Side pages, an empty Main too), the in-place Pin target (replacing the hairline with zero shift)
  /// and the New Page row stay at the top of the list whatever is dragged where: Main's drop area stands for an empty Main.
  func testTheHairlineAndTheNewPageRowStayDuringADrag() {
    let a = tab("a"); let side = tab("s"); side.displayInSideView = true
    let s = TabDragSession(draggingTab: a)
    let before = SidebarRowsBuilder.rows(for: ws, drag: s).map(\.debugID)
    XCTAssertEqual(Array(before.prefix(3)), ["header.main", "lockDrop", "create.main"])
    s.updateVertical(over: side, fractionY: 0.2)
    let rows = SidebarRowsBuilder.rows(for: ws, drag: s).map(\.debugID)
    XCTAssertEqual(Array(rows.prefix(4)), ["header.main", "lockDrop", "create.main", "empty.main"],
                   "the same rows, and Main's drop area stands for the empty Main")
    a.displayInSideView = true
    XCTAssertEqual(SidebarRowsBuilder.rows(for: ws, drag: nil).prefix(3).map(\.debugID),
                   ["header.main", "actions", "create.main"],
                   "an empty Main without a drag beside Side pages: its label, the hairline (Clear takes the Side pages too) and the button")
  }

  /// Main's New Page row while the dragged page is Main's only one: no slot left behind in the list it came over.
  func testNewPageOfAListWithOnlyTheDraggedPageLeavesNoSlotElsewhere() {
    let a = tab("a"); let side = tab("s"); side.displayInSideView = true
    let s = TabDragSession(draggingTab: a)
    s.updateVertical(over: side, fractionY: 0.8)
    s.enterCreatePage(section: .main, in: ws)
    XCTAssertEqual(s.hoveredTarget, .createPage(.main))
    XCTAssertNil(s.draggedPosition, "the page in its place in Main, not in the Side section")
  }

  func testProjectionShowsDraggedTabAtSlotAndHidesSelection() {
    let a = tab("a"); let b = tab("b"); tab("b1", parent: b); let c = tab("c")
    let s = TabDragSession(draggingTab: b)
    s.updateVertical(over: a, fractionY: 0.1)
    let rows = SidebarRowsBuilder.rows(for: ws, drag: s)
    let tabRows = rows.compactMap(\.tab).map(\.title)
    XCTAssertEqual(tabRows, ["b", "a", "c"], "children hidden; dragged row at the projected slot")
    XCTAssertEqual(rows.prefix(2).map(\.debugID), ["lockDrop", "create.main"],
                   "without Side pages, no Main header is inserted and the in-place Pin target replaces the hairline")
    XCTAssertEqual(rows.suffix(2).map(\.debugID), ["header.side", "empty.side"], "the Side section's label and drop area appear")
    _ = c
  }

  func testRowsWithoutDrag() {
    let a = tab("a"); tab("a1", parent: a); let b = tab("b"); b.displayInSideView = true
    let rows = SidebarRowsBuilder.rows(for: ws, drag: nil).map(\.debugID)
    XCTAssertEqual(Array(rows.prefix(3)), ["header.main", "actions", "create.main"])
    XCTAssertEqual(Array(rows.suffix(3)), ["header.side", "create.side", "tab.\(b.id).side"])
    let revealed = SidebarRowsBuilder.rows(for: ws, drag: nil, revealPinDropArea: true).map(\.debugID)
    XCTAssertEqual(Array(revealed.prefix(4)), ["header.main", "lockDrop", "actions", "create.main"])
    a.collapseChildren = true
    let collapsed = SidebarRowsBuilder.rows(for: ws, drag: nil).compactMap(\.tab).map(\.title)
    XCTAssertEqual(collapsed, ["a", "b"])
  }

  func testDropReorderTopLevelSkipsFamilies() {
    let a = tab("a"); tab("a1", parent: a); let b = tab("b"); tab("c")
    let s = TabDragSession(draggingTab: b)
    s.updateVertical(over: a, fractionY: 0.9)            // "below a" → after a's family, top level
    s.updateHorizontal(fractionX: 0.2)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(order, ["a", "a1", "b", "c"])
    XCTAssertNil(parentOf("b"))
  }

  func testDropAboveChildAtTopLevelLandsAfterFamily() {
    let a = tab("a"); tab("a1", parent: a); tab("a2", parent: a); tab("b"); let c = tab("c")
    let s = TabDragSession(draggingTab: c)
    s.updateVertical(over: ws.tabs[2], fractionY: 0.1)   // above a2 (a child) at top level
    s.updateHorizontal(fractionX: 0.1)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(order, ["a", "a1", "a2", "c", "b"], "top-level drops never land between a parent and its children")
  }

  func testDropIndentAttachesToRowAboveTheGap() {
    let a = tab("a"); tab("a1", parent: a); let b = tab("b"); let c = tab("c")
    let s = TabDragSession(draggingTab: c)
    s.updateVertical(over: b, fractionY: 0.1)            // above b → row above the gap is a1 (child of a)
    s.updateHorizontal(fractionX: 0.9)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(order, ["a", "a1", "c", "b"])
    XCTAssertEqual(parentOf("c"), "a", "indent attaches to the row's parent when that row is a child")
  }

  func testDropParentAsSubtabFlattensItsChildren() {
    let a = tab("a"); let b = tab("b"); tab("b1", parent: b); tab("c")
    let s = TabDragSession(draggingTab: b)
    s.updateVertical(over: a, fractionY: 0.8)
    s.updateHorizontal(fractionX: 0.9)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(parentOf("b"), "a")
    XCTAssertEqual(parentOf("b1"), "a", "depth ≤ 1: the dragged parent's children are re-parented")
  }

  func testMultiDropAtEndKeepsSelectionOrder() {
    tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d")
    actions.toggleSelection(b)           // first ⌘-click adds the active tab (none here)
    actions.toggleSelection(c)
    let s = TabDragSession(draggingTab: b)
    s.updateVertical(over: d, fractionY: 0.9)            // below the last tab
    s.updateHorizontal(fractionX: 0.1)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(order, ["a", "d", "b", "c"], "no reversal at the end of the list (fixed quirk)")
  }

  func testMultiDropAtEndKeepsEachPagesSubpagesWithIt() {
    tab("a"); let b = tab("b"); tab("b1", parent: b); let c = tab("c"); let d = tab("d")
    actions.toggleSelection(b)
    actions.toggleSelection(c)
    let s = TabDragSession(draggingTab: b)
    s.updateVertical(over: d, fractionY: 0.9)
    s.updateHorizontal(fractionX: 0.1)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(order, ["a", "d", "b", "b1", "c"], "the next page after the subpages, not between them")
    XCTAssertEqual(parentOf("b1"), "b")
  }

  func testAnUnselectedPageDraggedInSelectModeKeepsItsSubpages() {
    let a = tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b); let c = tab("c"); let d = tab("d")
    actions.toggleSelection(a)
    actions.toggleSelection(d)
    XCTAssertTrue(ws.isSelectMode)
    let s = TabDragSession(draggingTab: b)
    XCTAssertEqual(s.selectedTabs.map(\.title), ["b", "b1", "a", "d"], "the page, its subpages, then the selection")
    XCTAssertTrue(s.isSelected(b1), "its subpage isn't shown left behind (nor a slot next to it)")
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: c, above: true))
    let rows = SidebarRowsBuilder.rows(from: SidebarRowsBuilder.base(for: ws), drag: s)
    XCTAssertFalse(rows.contains { $0.tab === b1 }, "the subpage moves with its page")
  }

  /// A page's menu acts on `selectionRoots`: a selection listing a sub-page before its parent (an upward ⇧-click range
  /// gives [x, p1, p]) sends the page to the split screen with its sub-page still under it.
  func testSelectionRootsKeepASubpageListedBeforeItsParent() {
    let p = tab("p"); let p1 = tab("p1", parent: p); let x = tab("x"); let q = tab("q"); let q1 = tab("q1", parent: q)
    let roots = [x, p1, p, q1].selectionRoots
    XCTAssertEqual(roots.map(\.title), ["x", "p", "q1"], "a sub-page goes with its selected parent; one whose parent isn't selected stays")
    for t in roots where !t.displayInSideView { actions.toggleTabInSideView(t) }
    XCTAssertTrue(p1.parent === p, "the sub-page stays under its page")
    XCTAssertTrue(p1.displayInSideView, "and goes to the split screen with it")
    XCTAssertTrue(q1.displayInSideView && q1.parent == nil, "a sub-page selected alone goes on its own")
    XCTAssertFalse(q.displayInSideView)
  }

  func testDropNextToSideTabMovesToSideArea() {
    let a = tab("a"); let b = tab("b"); let s1 = tab("s1"); s1.displayInSideView = true
    actions.setPrimary(a, in: ws)
    let s = TabDragSession(draggingTab: a)
    s.updateVertical(over: s1, fractionY: 0.8)
    s.updateHorizontal(fractionX: 0.1)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertTrue(a.displayInSideView)
    XCTAssertTrue(ws.secondaryTab === a)
    XCTAssertTrue(ws.primaryTab === b)
    // As ⇧→: Main goes on to the page after it, not the one before.
    let c = tab("c"); let d = tab("d")
    actions.setPrimary(c, in: ws)
    let s2 = TabDragSession(draggingTab: c)
    s2.updateVertical(over: s1, fractionY: 0.8)
    s2.updateHorizontal(fractionX: 0.1)
    TabDropResolver.dropOnList(s2, actions: actions)
    XCTAssertTrue(c.displayInSideView)
    XCTAssertTrue(ws.primaryTab === d, "the page after it")
  }

  func testAPageGoingToSideWhileMainShowsItsSubpageTakesItFromMain() {
    let a = tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b); let c = tab("c"); let s1 = tab("s1"); s1.displayInSideView = true
    actions.setPrimary(b1, in: ws)
    let s = TabDragSession(draggingTab: b)
    s.updateVertical(over: s1, fractionY: 0.8)
    s.updateHorizontal(fractionX: 0.1)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertTrue(b.displayInSideView && b1.displayInSideView, "dragged with its subpage")
    XCTAssertTrue(ws.primaryTab === c, "Main no longer shows the subpage, now a Side page: the next page outside them")
    XCTAssertTrue(ws.secondaryTab === b)
    // ⇧→ on the page (Move to Side from its menu) the same; with no page after them, the one before.
    actions.setPrimary(a, in: ws)
    let d = tab("d"); let d1 = tab("d1", parent: d)
    actions.setPrimary(d1, in: ws)
    actions.toggleTabInSideView(d)
    XCTAssertTrue(d1.displayInSideView)
    XCTAssertTrue(ws.primaryTab === c, "⇧→: Main no longer shows the subpage either")
    // A page without subpages still leaves Main on the page after it.
    let e = tab("e"); tab("f")
    actions.setPrimary(e, in: ws)
    actions.toggleTabInSideView(e)
    XCTAssertEqual(ws.primaryTab?.title, "f")
    // Back the other way (Side: s1, b, b1, d, d1, e): Side gives up the subpage it shows for the next Side page outside
    // the family, by a drag into the Main section and by ⇧←.
    actions.setSecondary(b1, in: ws)
    let back = TabDragSession(draggingTab: b)
    back.updateVertical(over: a, fractionY: 0.8)
    TabDropResolver.dropOnList(back, actions: actions)
    XCTAssertFalse(b.displayInSideView || b1.displayInSideView, "dragged back with its subpage")
    XCTAssertTrue(ws.secondaryTab === d, "Side no longer shows the subpage, now a Main page")
    XCTAssertTrue(ws.primaryTab === b)
    actions.setSecondary(d1, in: ws)
    actions.toggleTabInSideView(d)
    XCTAssertFalse(d1.displayInSideView)
    XCTAssertTrue(ws.secondaryTab === e, "⇧←: Side no longer shows the subpage either")
    XCTAssertTrue(ws.primaryTab === d)
    // With no page left outside them, the pane is left empty.
    let solo = Fixture.workspace("Solo", in: library)
    let g = Fixture.tab("https://g.com", title: "g", in: solo)
    let g1 = Fixture.tab("https://g1.com", title: "g1", in: solo, parent: g)
    actions.setPrimary(g1, in: solo)
    actions.toggleTabInSideView(g)
    XCTAssertTrue(g1.displayInSideView)
    XCTAssertNil(solo.primaryTab, "no page left for Main")
    // A subpage leaving on its own stays in its family first, as ⌘W, in Main and in Side: the last one goes to its
    // sibling before it, a middle one (by a drag) to its sibling after it, not to the page after the family.
    let kin = Fixture.workspace("Kin", in: library)
    func page(_ n: String, parent: BrowserTab? = nil, side: Bool = false) -> BrowserTab {
      let t = Fixture.tab("https://\(n).com", title: n, in: kin, parent: parent)
      t.displayInSideView = side
      return t
    }
    let k = page("k"); page("k1", parent: k); let k2 = page("k2", parent: k); let k3 = page("k3", parent: k)
    let k4 = page("k4", parent: k)
    page("m"); let h = page("h", side: true); let h1 = page("h1", parent: h, side: true)
    let h2 = page("h2", parent: h, side: true); page("n", side: true)
    actions.setPrimary(k4, in: kin)
    actions.toggleTabInSideView(k4)
    XCTAssertTrue(kin.primaryTab === k3, "⇧→ on the last subpage: Main on its sibling")
    actions.setSecondary(h2, in: kin)
    actions.toggleTabInSideView(h2)
    XCTAssertTrue(kin.secondaryTab === h1, "⇧← on the last subpage: Side on its sibling")
    actions.setPrimary(k2, in: kin)
    let lone = TabDragSession(draggingTab: k2)
    lone.updateVertical(over: h1, fractionY: 0.8)
    lone.updateHorizontal(fractionX: 0.1)
    TabDropResolver.dropOnList(lone, actions: actions)
    XCTAssertTrue(k2.displayInSideView)
    XCTAssertTrue(kin.primaryTab === k3, "a middle subpage dragged into Side: Main on its sibling after it")
  }

  /// ⇧→ then ⇧← puts back what ⇧→ changed, and ⇧← then ⇧→ the same way: a subpage under its
  /// parent, right after the subpage that was above it wherever that is now; the page the other pane showed; the split
  /// screen closed when it was and nothing is left in Side; the subpages it opened collapsed. ⌘W then ⌘Z in between
  /// keeps the trip. A parent no longer in Main falls back to the move without a trip, and a drag forgets the trip.
  func testShiftRightThenShiftLeftPutsBackWhatItChanged() {
    let p = tab("p"); let p1 = tab("p1", parent: p); let p2 = tab("p2", parent: p); let p3 = tab("p3", parent: p)
    tab("p4", parent: p); let q = tab("q")
    effects.panel = RightPanelShown(showing: false, view: .sideWebView)
    actions.setPrimary(p2, in: ws)
    actions.toggleTabInSideView(p2, roundTrip: true)
    XCTAssertNil(p2.parent)
    XCTAssertEqual(effects.splitScreenOpen, true)
    // p's subpages reordered while p2 is away: p3, p1, p4.
    actions.moveTab(p3, relativeTo: p1, isAbove: true, updateSection: false)
    actions.toggleTabInSideView(p2, roundTrip: true)
    XCTAssertTrue(p2.parent === p, "a subpage of p again")
    XCTAssertEqual(order, ["p", "p3", "p1", "p2", "p4", "q"], "right after p1, the subpage that was above it")
    XCTAssertTrue(ws.primaryTab === p2)
    XCTAssertEqual(effects.splitScreenOpen, false, "closed again: it was closed, and nothing is left in Side")

    // Side goes back to the page it showed (s2), not to its next page (s1); the split screen stays open for them.
    let s1 = tab("s1"); let s2 = tab("s2"); s1.displayInSideView = true; s2.displayInSideView = true
    actions.setSecondary(s2, in: ws)
    effects.setSplitScreen(open: true)
    actions.setPrimary(q, in: ws)
    actions.toggleTabInSideView(q, roundTrip: true)
    XCTAssertTrue(ws.secondaryTab === q)
    actions.toggleTabInSideView(q, roundTrip: true)
    XCTAssertTrue(ws.secondaryTab === s2, "the page Side showed")
    XCTAssertEqual(effects.splitScreenOpen, true)

    // ⇧← then ⇧→: Main goes back to the page it showed (p), not to the one before s1 (q).
    actions.setPrimary(p, in: ws)
    actions.setSecondary(s1, in: ws)
    actions.toggleTabInSideView(s1, roundTrip: true)
    XCTAssertTrue(ws.primaryTab === s1)
    actions.toggleTabInSideView(s1, roundTrip: true)
    XCTAssertTrue(ws.primaryTab === p, "the page Main showed")
    XCTAssertTrue(ws.secondaryTab === s1)

    // A collapsed page's subpages, opened to go to Side, collapse again when it's back.
    let r = tab("r"); tab("r1", parent: r)
    r.collapseChildren = true
    actions.setPrimary(r, in: ws)
    actions.toggleTabInSideView(r, roundTrip: true)
    XCTAssertFalse(r.collapseChildren)
    actions.toggleTabInSideView(r, roundTrip: true)
    XCTAssertTrue(r.collapseChildren)

    // Closed in Side, then ⌘Z (the same page back): ⇧← still puts it back under p, after p1.
    actions.setPrimary(p2, in: ws)
    actions.toggleTabInSideView(p2, roundTrip: true)
    actions.removingTab(p2)
    effects.performUndo()
    XCTAssertTrue(p2.displayInSideView)
    actions.toggleTabInSideView(p2, roundTrip: true)
    XCTAssertTrue(p2.parent === p)
    XCTAssertEqual(ws.tabs.filter { $0.parent === p }.map(\.title), ["p3", "p1", "p2", "p4"])

    // p collapsed while p2 was away (Main went to p): p2 comes back shown, so p opens, as going to it does.
    actions.setPrimary(p2, in: ws)
    actions.toggleTabInSideView(p2, roundTrip: true)
    actions.toggleCollapse(p)
    XCTAssertTrue(p.collapseChildren && ws.primaryTab === p)
    actions.toggleTabInSideView(p2, roundTrip: true)
    XCTAssertTrue(p2.parent === p && ws.primaryTab === p2)
    XCTAssertFalse(p.collapseChildren, "no page shown under a collapsed one")

    // Its parent went to Side meanwhile (a drag): p2 comes back a page of its own, as without a trip.
    actions.setPrimary(p2, in: ws)
    actions.toggleTabInSideView(p2, roundTrip: true)
    actions.toggleTabInSideView(p)
    actions.toggleTabInSideView(p2, roundTrip: true)
    XCTAssertFalse(p2.displayInSideView)
    XCTAssertNil(p2.parent)
    // A drag across forgets a trip.
    actions.toggleTabInSideView(p2, roundTrip: true)
    XCTAssertNotNil(p2.liveState.sideTrip)
    actions.toggleTabInSideView(p2)
    XCTAssertNil(p2.liveState.sideTrip)

    // A subpage that went across and back with its parent since forgets its own trip: ⇧← on it alone doesn't put it
    // back under the parent it had two moves before.
    let t = tab("t"); let c = tab("c", parent: t); let s3 = tab("s3"); s3.displayInSideView = true
    actions.toggleTabInSideView(c, roundTrip: true)
    c.parent = s3
    actions.toggleTabInSideView(s3, roundTrip: true)
    XCTAssertNil(c.liveState.sideTrip, "went to Main with s3")
    actions.toggleTabInSideView(s3, roundTrip: true)
    actions.toggleTabInSideView(c, roundTrip: true)
    XCTAssertFalse(c.displayInSideView)
    XCTAssertNil(c.parent, "not back under t")
  }

  /// ⌘Z undoes ⇧→ with the restore ⇧← does, and ⇧← the other way, with no toast; the undo's own move
  /// registers nothing, so ⌘Z again doesn't redo it. Pages sent together undo as one step; a drag registers no undo.
  func testUndoOfShiftRightIsTheShiftLeftRestore() {
    let p = tab("p"); tab("p1", parent: p); let p2 = tab("p2", parent: p); tab("p3", parent: p); let a = tab("a")
    effects.panel = RightPanelShown(showing: false, view: .sideWebView)
    actions.setPrimary(p2, in: ws)
    actions.toggleTabInSideView(p2, roundTrip: true)
    XCTAssertTrue(effects.toasts.isEmpty, "no toast")
    effects.performUndo()
    XCTAssertTrue(p2.parent === p && !p2.displayInSideView, "back under p")
    XCTAssertEqual(order, ["p", "p1", "p2", "p3", "a"])
    XCTAssertTrue(ws.primaryTab === p2)
    XCTAssertEqual(effects.splitScreenOpen, false, "the split screen closed again")
    XCTAssertTrue(effects.undoStack.isEmpty, "nothing to redo")
    // ⇧← undone: back in Side, showing it.
    actions.toggleTabInSideView(a, roundTrip: true)
    actions.toggleTabInSideView(a, roundTrip: true)
    effects.performUndo()
    XCTAssertTrue(a.displayInSideView && ws.secondaryTab === a)
    // Two pages sent together: one step.
    actions.toggleTabInSideView(p, roundTrip: true, stackUndo: true)
    effects.performUndo()
    XCTAssertFalse(a.displayInSideView || p.displayInSideView, "a's ⇧→ and p's ⇧→, one ⌘Z")
    // A drag (no round trip) registers none.
    let before = effects.undoStack.count
    actions.toggleTabInSideView(a)
    XCTAssertEqual(effects.undoStack.count, before)
    // Split screen closed while Side still has a: ⌘Z of the ⇧→ that opened it closes it again, Side back on a.
    let b = tab("b")
    effects.restoreRightPanel(RightPanelShown(showing: false, view: .sideWebView))
    actions.toggleTabInSideView(b, roundTrip: true)
    XCTAssertEqual(effects.splitScreenOpen, true)
    effects.performUndo()
    XCTAssertFalse(b.displayInSideView)
    XCTAssertEqual(effects.splitScreenOpen, false, "⌘Z puts the layout back, whatever Side holds")
    XCTAssertTrue(ws.secondaryTab === a, "Side shows the page it showed")
    // The same with ⇧← instead of ⌘Z: it stays open on a, since Side isn't empty.
    actions.toggleTabInSideView(b, roundTrip: true)
    actions.toggleTabInSideView(b, roundTrip: true)
    XCTAssertEqual(effects.splitScreenOpen, true, "⇧← closes it only with Side empty")
    XCTAssertTrue(ws.secondaryTab === a)
  }

  /// Each way a page moves or comes back keeps every page's subpages right after it, together, in its section, and
  /// each row is a way that has broken it: a subpage that leaves its page is taken out of the run (`Workspace.detach`),
  /// a page comes back by its neighbors (`PageSpot`), not an old index.
  func testEveryMoveKeepsEachPagesSubpagesTogether() {
    @discardableResult func t(_ n: String, _ parent: BrowserTab? = nil) -> BrowserTab {
      Fixture.tab("https://\(n).com", title: n, in: ws, parent: parent)
    }
    let newPage = { _ = self.actions.createTab(in: self.ws, url: URL(string: "https://n.com")!, placement: .sectionTop, title: "n") }
    /// A drag let go over the top of `over`, indented or not.
    func drop(_ page: BrowserTab, over: BrowserTab, indented: Bool) {
      let drag = TabDragSession(draggingTab: page)
      drag.updateVertical(over: over, fractionY: 0.1)
      drag.updateHorizontal(fractionX: indented ? 0.9 : 0.1)
      TabDropResolver.dropOnList(drag, actions: actions)
    }
    let rows: [(String, () -> Void)] = [
      ("⇧→ a subpage, its trip forgotten (a relaunch), then ⇧←", {
        let p = t("p"); t("c1", p); let c2 = t("c2", p); t("c3", p); t("x")
        self.actions.sendPagesAcross([c2], toSide: true)
        c2.liveState.sideTrip = nil
        self.actions.sendPagesAcross([c2], toSide: false)
      }),
      ("a subpage dropped on the split screen, then back", {
        let p = t("p"); t("c1", p); let c2 = t("c2", p); t("c3", p)
        TabDropResolver.dropOnSplitScreen(session: TabDragSession(draggingTab: c2), actions: self.actions)
        TabDropResolver.dropOnSplitScreen(session: TabDragSession(draggingTab: c2), actions: self.actions)
      }),
      ("⇧→ a subpage, then ⇧→ its page", {
        let p = t("p"); t("c1", p); let c2 = t("c2", p); t("c3", p); t("x")
        self.actions.sendPagesAcross([c2], toSide: true)
        self.actions.sendPagesAcross([p], toSide: true)
      }),
      ("a side page dropped unindented above a side subpage", {
        let s0 = t("s"); t("s1", s0); let s2 = t("s2", s0); let x = t("x")
        for page in self.ws.tabs { page.displayInSideView = true }
        let drag = TabDragSession(draggingTab: x)
        drag.updateVertical(over: s2, fractionY: 0.1)
        drag.updateHorizontal(fractionX: 0.1)
        TabDropResolver.dropOnList(drag, actions: self.actions)
      }),
      ("a page dropped indented into the middle of a run", {
        let a = t("a"); t("a1", a); let a2 = t("a2", a); let c = t("c")
        drop(c, over: a2, indented: true)
        XCTAssertEqual(self.ws.primaryTabs.map(\.title), ["a", "a1", "c", "a2"], "where it showed")
        XCTAssertTrue(c.parent === a)
      }),
      ("a subpage dragged indented above its first sibling", {
        let p = t("p"); let p1 = t("p1", p); let p2 = t("p2", p); t("q")
        drop(p2, over: p1, indented: true)
        XCTAssertEqual(self.ws.primaryTabs.map(\.title), ["p", "p2", "p1", "q"], "the subpages reordered")
      }),
      ("a Main page dropped above a Side page, a Main page's run around it in the list", {
        let a = t("a"); let s1 = t("s1"); t("a1", a); let x = t("x")
        s1.displayInSideView = true
        drop(x, over: s1, indented: false)
        XCTAssertEqual(self.ws.secondaryTabs.map(\.title), ["x", "s1"], "where it showed")
      }),
      ("a Side page dropped above a Main page, a Side page's run around it in the list", {
        let s0 = t("s"); let r = t("r"); t("s1", s0); t("r1", r); let x = t("x")
        for page in [s0, x] + s0.childTabs { page.displayInSideView = true }
        drop(x, over: r, indented: false)
        XCTAssertEqual(self.ws.primaryTabs.map(\.title), ["x", "r", "r1"], "where it showed, r's subpage still after it")
      }),
      ("a subpage dragged to Side and back, no trip either way", {
        let p = t("p"); t("c1", p); let c2 = t("c2", p); t("c3", p); t("x")
        TabDropResolver.dropOnSection(.side, session: TabDragSession(draggingTab: c2), actions: self.actions)
        TabDropResolver.dropOnSection(.main, session: TabDragSession(draggingTab: c2), actions: self.actions)
      }),
      ("a link from a subpage, after the page it opened last went under another page", {
        let p = t("p"); let s0 = t("s", p); t("q")
        let n1 = self.actions.createTab(in: self.ws, url: URL(string: "https://n1.com")!, parent: s0, title: "n1")!
        self.actions.removeSubtab(n1, canUndo: false)
        self.actions.moveTabDown(n1)
        self.actions.makeSubtab(n1, canUndo: false)
        XCTAssertEqual(n1.parent?.title, "q")
        _ = self.actions.createTab(in: self.ws, url: URL(string: "https://n2.com")!, parent: s0, title: "n2")
      }),
      ("a page closed, ⌘T, then ⌘Z", {
        let y = t("y"); t("y1", y); let r = t("r"); t("z")
        self.actions.removeTab(r)
        newPage()
        self.effects.performUndo()
      }),
      ("a subpage closed, its page sent to Side and left inside another page's run (loading, normalize), then the subpage back from Recent Pages", {
        let p = t("p"); let c = t("c", p); let m = t("m"); let m1 = t("m1", m)
        self.actions.removeTab(c)
        p.displayInSideView = true
        self.ws.insertIntoTabs(p, at: self.ws.tabs.filter { $0 !== p }.firstIndex { $0 === m1 }!)
        XCTAssertTrue(self.actions.restoreClosedPage(c))
        XCTAssertTrue(c.parent == nil && !c.liveState.pendingDeletion && !c.displayInSideView, "back, a Main page of its own")
      }),
      ("a subpage closed, then its page, then the subpage back from Recent Pages", {
        let p = t("p"); t("s1", p); let s2 = t("s2", p); let q = t("q"); t("q1", q); t("q2", q)
        self.actions.removeTab(s2)
        self.actions.removeTab(p)
        XCTAssertTrue(self.actions.restoreClosedPage(s2))
      }),
      ("a page moved to another workspace, ⌘T, then ⌘Z", {
        let other = Fixture.workspace("other", in: self.library)
        let x = t("x"); t("x1", x); let b = t("b"); t("z")
        self.actions.moveTab(b, to: other)
        newPage()
        self.effects.performUndo()
      }),
      ("a subpage moved to another workspace, ⌘T, then ⌘Z", {
        let other = Fixture.workspace("other", in: self.library)
        let p = t("p"); let c1 = t("c1", p); t("c2", p); t("r")
        self.actions.moveTab(c1, to: other)
        newPage()
        self.effects.performUndo()
      }),
    ]
    for (label, run) in rows {
      ws = Fixture.workspace(label, in: library)
      library.currentWorkspace = ws
      run()
      assertRuns(ws, label)
    }
  }

  /// An unused New Page dragged to the other section and back with ⌘Z stays, shown again: the pane it left mustn't
  /// prune it as a New Page left behind. Both ways.
  func testUndoingADropOfAFreshNewPageKeepsIt() throws {
    let a = tab("a"); let s1 = tab("s1"); s1.displayInSideView = true
    actions.setSecondary(s1, in: ws)
    let fresh = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertTrue(ws.primaryTab === fresh)
    TabDropResolver.dropOnSection(.side, session: TabDragSession(draggingTab: fresh), actions: actions)
    XCTAssertTrue(fresh.displayInSideView)
    effects.performUndo()
    XCTAssertTrue(ws.tabs.contains(fresh) && !fresh.liveState.pendingDeletion, "Main → Side: the New Page is still there")
    XCTAssertFalse(fresh.displayInSideView)
    XCTAssertTrue(ws.primaryTab === fresh)
    XCTAssertTrue(ws.secondaryTab === s1)
    let sideFresh = try XCTUnwrap(actions.newPage(inSide: true, openCommandBar: false))
    XCTAssertTrue(ws.secondaryTab === sideFresh)
    actions.setPrimary(a, in: ws)
    TabDropResolver.dropOnSection(.main, session: TabDragSession(draggingTab: sideFresh), actions: actions)
    XCTAssertFalse(sideFresh.displayInSideView)
    effects.performUndo()
    XCTAssertTrue(ws.tabs.contains(sideFresh) && !sideFresh.liveState.pendingDeletion, "Side → Main: still there")
    XCTAssertTrue(sideFresh.displayInSideView)
    XCTAssertTrue(ws.secondaryTab === sideFresh)
    XCTAssertTrue(ws.primaryTab === a)
    // Side showing only an unused New Page: a Main page dropped there takes its place (the New Page goes), and ⌘Z
    // leaves Side with no page, on Side home.
    s1.displayInSideView = false
    actions.setSecondary(sideFresh, in: ws)
    let b = tab("b")
    TabDropResolver.dropOnSection(.side, session: TabDragSession(draggingTab: b), actions: actions)
    XCTAssertTrue(ws.secondaryTab === b)
    XCTAssertTrue(!ws.tabs.contains(sideFresh) || sideFresh.liveState.pendingDeletion, "the unused New Page it took the place of goes")
    let homes = effects.sideHomeShown
    effects.performUndo()
    XCTAssertFalse(b.displayInSideView)
    XCTAssertNil(ws.secondaryTab, "not the pruned New Page")
    XCTAssertEqual(effects.sideHomeShown, homes + 1, "Side home")
  }

  /// A page with folded subpages dragged to Side comes back folded with ⌘Z (the drop unfolds it).
  func testUndoingADropFoldsThePageAgain() {
    let a = tab("a"); tab("a1", parent: a); tab("b")
    a.collapseChildren = true
    TabDropResolver.dropOnSection(.side, session: TabDragSession(draggingTab: a), actions: actions)
    XCTAssertFalse(a.collapseChildren)
    effects.performUndo()
    XCTAssertTrue(a.collapseChildren)
    XCTAssertFalse(a.displayInSideView)
  }

  /// A drop is one ⌘Z, with no toast: every page move is undoable, and toasts are only for what leaves view.
  func testADropReorderIsOneUndoWithNoToast() {
    let a = tab("a"); tab("a1", parent: a); tab("b"); let c = tab("c")
    let s = TabDragSession(draggingTab: a)
    s.updateVertical(over: c, fractionY: 0.8)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(order, ["b", "c", "a", "a1"])
    XCTAssertEqual(effects.undoStack.map(\.title), [BrowserActions.pageMovedTitle])
    XCTAssertTrue(effects.toasts.isEmpty)
    effects.performUndo()
    XCTAssertEqual(order, ["a", "a1", "b", "c"])
    XCTAssertEqual(parentOf("a1"), "a")
    // Dropped back where it was: nothing to undo.
    let again = TabDragSession(draggingTab: c)
    TabDropResolver.dropOnList(again, actions: actions)
    XCTAssertTrue(effects.undoStack.isEmpty)
  }

  func testColumnDropsThatCancelEachOtherIgnoreAnIndependentFolderTieReorder() {
    let a = tab("a"), b = tab("b"), anchor = tab("anchor"), side = tab("side")
    side.displayInSideView = true
    actions.setPrimary(anchor, in: ws)
    actions.setSecondary(side, in: ws)
    effects.panel = RightPanelShown(showing: true, view: .sideWebView)
    let elsewhere = Fixture.workspace("Elsewhere", in: library)
    let f = PageFolder(name: "F"), g = PageFolder(name: "G")
    for folder in [f, g] {
      ws.insertFolder(folder)
      folder.setAnchor(FolderAnchor(after: anchor.id))
    }

    let first = TabDragSession(draggingTab: a)
    first.updateVertical(over: b, fractionY: 0.8)
    TabDropResolver.dropOnList(first, actions: actions)
    XCTAssertEqual(order, ["b", "a", "anchor", "side"])
    XCTAssertEqual(effects.undoStack.count, 1)

    let applier = LiveSyncApplier(sources: LiveSyncSources(library: library))
    let key = LiveRecordKey(LiveSyncRecords.folder, f.id.uuidString)
    XCTAssertTrue(applier.apply(LiveApplyPlan(upserts: [key: ["workspace": LiveValue(elsewhere.id)]])).0.failed.isEmpty)
    XCTAssertTrue(applier.apply(LiveApplyPlan(upserts: [key: [
      "workspace": LiveValue(ws.id), "before": .null, "after": LiveValue(anchor.id),
    ]])).0.failed.isEmpty)
    XCTAssertEqual(ws.folders, [g, f])
    XCTAssertEqual(effects.undoStack.count, 1, "remote folder updates register no local Undo")

    let reverse = TabDragSession(draggingTab: a)
    reverse.updateVertical(over: b, fractionY: 0.2)
    TabDropResolver.dropOnList(reverse, actions: actions)
    XCTAssertEqual(order, ["a", "b", "anchor", "side"])
    XCTAssertEqual(ws.folders, [g, f])
    XCTAssertTrue(effects.undoStack.isEmpty, "the two column page drops cancel, as before the strip")
  }

  func testADropIntoAFolderIsUndone() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = PageFolder(name: "F")
    ws.insertFolder(f)
    c.setMembership(FolderMembership(folderID: f.id, dividerID: nil))
    FolderLayout.normalize(ws)
    let s = TabDragSession(draggingTab: a)
    s.updateVertical(over: c, fractionY: 0.8)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(a.membership?.folderID, f.id, "dropped under c, in its folder")
    XCTAssertEqual(effects.undoStack.count, 1)
    effects.performUndo()
    XCTAssertNil(a.membership)
    XCTAssertEqual(order, ["a", "b", "c"])
    // Onto the folder's row too.
    let into = TabDragSession(draggingTab: b)
    TabDropResolver.dropIntoFolder(f, session: into, actions: actions)
    XCTAssertEqual(b.membership?.folderID, f.id)
    XCTAssertEqual(effects.undoStack.count, 1)
    effects.performUndo()
    XCTAssertNil(b.membership)
    XCTAssertEqual(order, ["a", "b", "c"])
  }

  /// Main → Side, by its drop area (through ⇧→'s `toggleTabInSideView`): one step, and Undo puts the pages and the panes
  /// back, the split screen closed again.
  func testAMainToSideDropIsOneUndoWithThePanesBack() {
    let a = tab("a"); tab("a1", parent: a); let b = tab("b"); let s1 = tab("s1"); s1.displayInSideView = true
    actions.setPrimary(a, in: ws)
    effects.panel = RightPanelShown(showing: false, view: .sideWebView)
    let s = TabDragSession(draggingTab: a)
    TabDropResolver.dropOnSection(.side, session: s, actions: actions)
    XCTAssertTrue(a.displayInSideView && ws.tabs[1].displayInSideView)
    XCTAssertTrue(ws.secondaryTab === a)
    XCTAssertTrue(ws.primaryTab !== a)
    XCTAssertEqual(effects.splitScreenOpen, true)
    XCTAssertEqual(effects.undoStack.count, 1, "one step for the drop, none of ⇧→'s own")
    effects.performUndo()
    XCTAssertFalse(a.displayInSideView || ws.tabs[1].displayInSideView)
    XCTAssertEqual(parentOf("a1"), "a")
    XCTAssertEqual(order, ["a", "a1", "b", "s1"])
    XCTAssertTrue(ws.primaryTab === a)
    XCTAssertNil(ws.secondaryTab)
    XCTAssertEqual(effects.panel?.showing, false, "the split screen the drop opened closes")
    XCTAssertTrue(effects.undoStack.isEmpty, "the Undo registered nothing")
    // A page picked since stays: b dropped in Side, then s1 shown there, then Undo.
    let d = TabDragSession(draggingTab: b)
    TabDropResolver.dropOnSection(.side, session: d, actions: actions)
    actions.setSecondary(s1, in: ws)
    effects.performUndo()
    XCTAssertFalse(b.displayInSideView)
    XCTAssertTrue(ws.secondaryTab === s1)
  }

  func testDropOnWorkspaceTileMovesRootsWithChildrenAndIsUndoable() {
    let other = Fixture.workspace("Other", in: library)
    let a = tab("a"); tab("a1", parent: a); tab("b")
    let s = TabDragSession(draggingTab: a)
    TabDropResolver.dropOnWorkspace(other, session: s, actions: actions)
    XCTAssertEqual(other.tabs.map(\.title), ["a", "a1"])
    XCTAssertEqual(other.tabs[1].parent?.title, "a", "children travel with their parent (fixed quirk)")
    XCTAssertEqual(order, ["b"])
    effects.performUndo()
    XCTAssertEqual(order, ["a", "a1", "b"])
    XCTAssertEqual(parentOf("a1"), "a")
    // Agents' tile takes no page.
    let agents = library.ensureAgents()
    XCTAssertFalse(TabDropResolver.tileTakesDrops(agents), "Agents' tile doesn't light under a dragged page")
    XCTAssertEqual(TabDropResolver.dropOnWorkspace(agents, session: TabDragSession(draggingTab: a), actions: actions), .cancelled)
    XCTAssertEqual(order, ["a", "a1", "b"], "nothing moved into Agents")
    XCTAssertTrue(agents.tabs.isEmpty)
  }

  /// A drop on "+" makes an ordinary workspace named for the first page's site, not a quick workspace with a random
  /// name, gone once emptied.
  func testDropOnPlusCreatesANamedWorkspaceWithWholeSelection() {
    tab("x"); let a = tab("a"); let b = tab("b")
    actions.toggleSelection(a); actions.toggleSelection(b)
    var made: [Workspace] = []
    actions.onWorkspaceMadeForPages = { made.append($0) }
    let s = TabDragSession(draggingTab: a)
    TabDropResolver.dropOnNewWorkspaceButton(session: s, actions: actions)
    let created = library.currentWorkspace!
    XCTAssertFalse(created === ws)
    XCTAssertFalse(created.closesWhenEmpty)
    XCTAssertFalse(created.isSpecial)
    XCTAssertEqual(created.title, "a.com")
    XCTAssertEqual(created.tabs.map(\.title), ["a", "b"], "multi-select branch runs (fixed bug)")
    XCTAssertTrue(created.primaryTab === a)
    XCTAssertTrue(ws.liveState.selection.isEmpty)
    XCTAssertEqual(made.map(\.id), [created.id], "Dew Agent may name it from its pages")
    actions.removeTab(a)
    actions.removeTab(b)
    actions.windowDidLeave(created)
    XCTAssertTrue(library.workspaces.contains(created), "emptied, it stays")
  }

  /// A private page dropped on "+" still makes an incognito workspace.
  func testAPrivatePageDroppedOnPlusMakesAnIncognitoWorkspace() {
    let secret = Fixture.workspace("Secret", in: library)
    secret.isPrivate = true
    let page = Fixture.tab("https://secret.example", title: "secret", in: secret)
    TabDropResolver.dropOnNewWorkspaceButton(session: TabDragSession(draggingTab: page), actions: actions)
    let created = library.currentWorkspace!
    XCTAssertTrue(created.isPrivate && created.closesWhenEmpty)
    XCTAssertTrue(page.workspace === created)
  }

  func testDropOutsideWindowOpensMiniWindowsOrAsks() {
    let a = tab("a"); tab("a1", parent: a); tab("a2", parent: a); tab("a3", parent: a)
    let s = TabDragSession(draggingTab: a)
    s.releasePoint = CGPoint(x: 300, y: 200)
    TabDropResolver.dropOutsideWindow(session: s, actions: actions, effects: effects)
    XCTAssertEqual(effects.miniWindowRequests.last?.map(\.title), ["a"], "children don't count toward the > 3 alert")
    XCTAssertEqual(effects.miniWindowPoints, [CGPoint(x: 300, y: 200)], "where it was let go")
    let many = (0..<5).map { tab("m\($0)") }
    for t in many { actions.toggleSelection(t) }
    let s2 = TabDragSession(draggingTab: many[0])
    s2.releasePoint = CGPoint(x: -400, y: 900)
    XCTAssertEqual(TabDropResolver.dropOutsideWindow(session: s2, actions: actions, effects: effects), .miniWindowConfirmationRequested)
    effects.confirmations.last?.buttons.first?.action()
    XCTAssertEqual(effects.miniWindowRequests.last?.count, 5, "“Open N pages” works after the drag ended (fixed bug)")
    effects.confirmations.last?.buttons.last?.action()
    XCTAssertEqual(effects.miniWindowRequests.last?.map(\.title), ["m0"], "or only the dragged one")
    XCTAssertEqual(effects.miniWindowPoints.suffix(2), [CGPoint(x: -400, y: 900), CGPoint(x: -400, y: 900)],
                   "both where the pages were let go, not where the button is")
    // An agent thread's chat stays in the hub: alone, nothing opens; with pages, only they go.
    let thread = Fixture.tab(DewPage.agentThreadURL(UUID()).absoluteString, title: "chat", in: ws)
    ws.liveState.selection = []
    let requests = effects.miniWindowRequests.count
    XCTAssertEqual(TabDropResolver.dropOutsideWindow(session: TabDragSession(draggingTab: thread), actions: actions, effects: effects), .cancelled)
    XCTAssertEqual(effects.miniWindowRequests.count, requests, "no mini-window for the chat")
    let b = tab("b")
    actions.toggleSelection(thread); actions.toggleSelection(b)
    TabDropResolver.dropOutsideWindow(session: TabDragSession(draggingTab: thread), actions: actions, effects: effects)
    XCTAssertEqual(effects.miniWindowRequests.last?.map(\.title), ["b"], "the page beside it goes, the chat stays")
  }

  /// ⌥ held as the page is let go outside: a new workspace with it and its subpages, named for its site, in a new window
  /// where it was let go; one Undo puts them back and closes that window, and the emptied workspace goes. Not a
  /// mini-window.
  func testDropOutsideWindowWithOptionOpensANewWindowAndOneUndoClosesIt() {
    let a = tab("a"); tab("a1", parent: a); tab("b")
    let s = TabDragSession(draggingTab: a)
    s.opensNewWindow = true
    s.newWindowFrame = CGRect(x: 100, y: 200, width: 900, height: 700)
    XCTAssertEqual(TabDropResolver.dropOutsideWindow(session: s, actions: actions, effects: effects), .openedWindow)
    let request = effects.newWindowRequests.last
    let made = request?.workspace
    XCTAssertEqual(request?.frame, s.newWindowFrame)
    XCTAssertEqual(made?.title, "a.com")
    XCTAssertEqual(made?.tabs.map(\.title), ["a", "a1"], "its subpages go with it")
    XCTAssertEqual(order, ["b"])
    XCTAssertTrue(effects.miniWindowRequests.isEmpty)
    effects.performUndo()
    XCTAssertEqual(order, ["a", "a1", "b"], "one Undo puts them back")
    XCTAssertTrue(effects.closedWindows.last === made, "and closes the window")
    XCTAssertFalse(made.map(library.workspaces.contains) ?? true, "the emptied workspace goes with it")

    // A tour's practice page among them stays in the Playground: no window, so the card's plain look and a mini-window.
    let practice = Fixture.tab(PlaygroundPages.url(for: PlaygroundPages.pageOne).absoluteString, title: "practice", in: ws)
    let b = ws.tabs.first { $0.title == "b" }!
    XCTAssertFalse(TabDropResolver.opensInNewWindow([practice, b]))
    XCTAssertTrue(TabDropResolver.opensInNewWindow([b]))
    ws.liveState.selection = [practice, b]
    let s2 = TabDragSession(draggingTab: b)
    XCTAssertEqual(s2.roots.count, 2)
    s2.opensNewWindow = true
    let windows = effects.newWindowRequests.count
    XCTAssertEqual(TabDropResolver.dropOutsideWindow(session: s2, actions: actions, effects: effects), .miniWindows(count: 2),
                   "with ⌥ set all the same, the drop opens mini-windows, as without it")
    XCTAssertEqual(effects.newWindowRequests.count, windows)
  }

  /// A private page with ⌥: a new private workspace (closes once emptied), as a drop on "+" makes.
  func testDropOutsideWindowWithOptionPutsAPrivatePageInAPrivateWorkspace() {
    let secret = Fixture.workspace("Secret", in: library)
    secret.isPrivate = true
    let page = Fixture.tab("https://secret.example", title: "secret", in: secret)
    let s = TabDragSession(draggingTab: page)
    s.opensNewWindow = true
    XCTAssertEqual(TabDropResolver.dropOutsideWindow(session: s, actions: actions, effects: effects), .openedWindow)
    let made = effects.newWindowRequests.last?.workspace
    XCTAssertTrue(made?.isPrivate == true && made?.closesWhenEmpty == true)
    XCTAssertTrue(page.workspace === made)
    XCTAssertNil(effects.newWindowRequests.last?.frame, "no frame: cascaded")
  }

  /// The only page of a workspace torn off with ⌥, incognito or not: the workspace it left stays (Undo's way back), and
  /// one Undo puts the page back, closes the new window and leaves nothing more to undo.
  func testTearingOffAWorkspacesOnlyPageTakesOneUndo() {
    for isPrivate in [true, false] {
      let source = Fixture.workspace(isPrivate ? "Secret" : "Solo", in: library)
      source.isPrivate = isPrivate
      source.closesWhenEmpty = isPrivate
      library.currentWorkspace = source
      let page = Fixture.tab("https://only.example", title: "only", in: source)
      let s = TabDragSession(draggingTab: page)
      s.opensNewWindow = true
      XCTAssertEqual(TabDropResolver.dropOutsideWindow(session: s, actions: actions, effects: effects), .openedWindow)
      let made = effects.newWindowRequests.last?.workspace
      XCTAssertTrue(page.workspace === made && made !== source, "private \(isPrivate)")
      XCTAssertTrue(library.workspaces.contains(source), "the emptied workspace stays, where Undo puts it back (private \(isPrivate))")
      effects.performUndo()
      XCTAssertTrue(page.workspace === source, "one Undo puts it back (private \(isPrivate))")
      XCTAssertTrue(effects.closedWindows.last === made, "and closes the new window (private \(isPrivate))")
      XCTAssertFalse(made.map(library.workspaces.contains) ?? true, "whose workspace goes (private \(isPrivate))")
      XCTAssertTrue(effects.undoStack.isEmpty, "nothing left to undo (private \(isPrivate))")
    }
  }

  /// Let go over another browser window: into the workspace it shows (its toast), not a mini-window, ⌥ or not; where
  /// that workspace can't take it (across the private browsing boundary), a mini-window as before.
  func testDropOutsideWindowOverAnotherWindowMovesThePageThere() {
    let a = tab("a"); tab("a1", parent: a); tab("b")
    let reading = Fixture.workspace("Reading", in: library)
    let s = TabDragSession(draggingTab: a)
    s.otherWindowWorkspace = reading
    s.opensNewWindow = true
    XCTAssertEqual(TabDropResolver.dropOutsideWindow(session: s, actions: actions, effects: effects), .movedToWorkspace)
    XCTAssertEqual(reading.tabs.map(\.title), ["a", "a1"])
    XCTAssertEqual(effects.toasts.last?.title, "Page moved to \(reading.titleWithIcon())")
    XCTAssertTrue(effects.miniWindowRequests.isEmpty && effects.newWindowRequests.isEmpty)
    XCTAssertTrue(effects.windowRequests.last?.workspace === reading, "that window comes forward, its toast in it")

    let secret = Fixture.workspace("Secret", in: library)
    secret.isPrivate = true
    let b = ws.tabs.first { $0.title == "b" }!
    let s2 = TabDragSession(draggingTab: b)
    s2.otherWindowWorkspace = secret
    XCTAssertFalse(TabDropResolver.otherWindowTakes(secret, roots: [b], actions: actions), "so the drag shows no move there")
    XCTAssertTrue(TabDropResolver.otherWindowTakes(reading, roots: [b], actions: actions))
    XCTAssertFalse(TabDropResolver.otherWindowTakes(ws, roots: [b], actions: actions), "nor into its own workspace")
    XCTAssertEqual(TabDropResolver.dropOutsideWindow(session: s2, actions: actions, effects: effects), .miniWindows(count: 1))
    XCTAssertTrue(b.workspace === ws, "a normal page stays out of a private workspace")
    XCTAssertEqual(effects.miniWindowRequests.last?.map(\.title), ["b"])
  }

  func testWorkspaceDragReorders() {
    let w2 = Fixture.workspace("W2", in: library)
    let w3 = Fixture.workspace("W3", in: library)
    let s = WorkspaceDragSession(draggingWorkspace: ws, in: library)
    s.updateVertical(over: w3, fractionY: 0.9)
    XCTAssertEqual(s.projected(library.visibleWorkspaces).map(\.title), ["W2", "W3", "W"])
    s.drop(actions: actions)
    XCTAssertEqual(library.workspaces.map(\.title), ["W2", "W3", "W"])
    _ = w2
  }
}

@MainActor
final class BrowserActionsTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var effects: RecordingEffects!

  override func setUp() async throws {
    library = Fixture.library()
    ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("actions-"))!), effects: effects)
    actions.clock = { [unowned self] in self.now }
  }

  /// The clock keyboard moves join their steps by (`BrowserActions.moveMergeWindow`).
  private var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
  private func wait(_ seconds: TimeInterval) { now += seconds }

  @discardableResult
  private func tab(_ n: String, parent: BrowserTab? = nil) -> BrowserTab { Fixture.tab("https://\(n).com", title: n, in: ws, parent: parent) }
  private var order: [String] { ws.tabs.map { $0.title ?? "" } }
  private func parentOf(_ n: String) -> String? { ws.tabs.first { $0.title == n }?.parent?.title }

  /// "Keep loaded" goes on only once the person says so on its warning (one only they answer), each time until they
  /// choose "Keep loaded and don't ask again" in its ⌄; off at once, with Undo. An agent's input does none of it, nor
  /// answers the warning. Not offered on a Favorite or a New Page, and a kept page made a Favorite is no longer kept.
  func testKeepLoadedAsksFirst() async {
    let page = tab("page")
    actions.setKeepLoaded(true, for: page)
    XCTAssertEqual(effects.confirmations.count, 1)
    let warning = effects.confirmations.last
    XCTAssertEqual(warning?.personOnly, true, "dew dialog can't say yes for the person")
    XCTAssertFalse(page.keepLoaded, "nothing until they answer")
    // An agent's click on Keep loaded: refused, the warning stays unanswered.
    AgentInput.refused = nil
    await AgentInput.during { warning?.buttons.first { $0.style == .main }?.action() }
    XCTAssertFalse(page.keepLoaded)
    XCTAssertEqual(AgentInput.refused, BrowserActions.agentRefusal)
    XCTAssertEqual(effects.dismissedModals, 0, "the warning stays open, unanswered")
    AgentInput.refused = nil
    warning?.buttons.first { $0.style == .cancel }?.action()
    XCTAssertFalse(page.keepLoaded)
    XCTAssertEqual(effects.dismissedModals, 1, "Cancel closes it")
    actions.setKeepLoaded(true, for: page)
    XCTAssertEqual(effects.confirmations.count, 2, "asked again")
    effects.confirmations.last?.buttons.first { $0.style == .main }?.action()
    XCTAssertTrue(page.keepLoaded)
    // An agent can't take it off, nor ask for it again.
    await AgentInput.during { actions.setKeepLoaded(false, for: page) }
    XCTAssertTrue(page.keepLoaded)
    AgentInput.refused = nil
    let toasts = effects.toasts.count
    actions.setKeepLoaded(false, for: page)
    XCTAssertFalse(page.keepLoaded)
    XCTAssertEqual(effects.confirmations.count, 2, "off asks nothing")
    XCTAssertEqual(effects.toasts.count, toasts + 1)
    XCTAssertEqual(effects.toasts.last?.showsUndo, true, "one click on the row's ∞ can be undone")
    // An agent's Undo (⌘Z sent by `dew`) puts nothing back and leaves the step for the person's, which puts it back
    // with no warning: it was their choice.
    let steps = effects.undoStack.count
    await AgentInput.during { _ = effects.performUndo() }
    AgentInput.refused = nil
    XCTAssertFalse(page.keepLoaded)
    XCTAssertEqual(effects.undoStack.count, steps, "the person's Undo still has it")
    XCTAssertEqual(effects.performUndo(), BrowserActions.KeepLoadedCopy.allowed)
    XCTAssertTrue(page.keepLoaded, "Undo keeps it loaded again")
    XCTAssertEqual(effects.confirmations.count, 2, "Undo asks nothing")
    actions.setKeepLoaded(false, for: page)
    XCTAssertFalse(page.keepLoaded)
    await AgentInput.during { actions.setKeepLoaded(true, for: page) }
    AgentInput.refused = nil
    XCTAssertEqual(effects.confirmations.count, 2, "an agent opens no warning")

    let newPage = Fixture.tab(BrowserTab.newPageURLPrefix, in: ws)
    actions.setKeepLoaded(true, for: newPage)
    XCTAssertEqual(effects.confirmations.count, 2, "a New Page has nothing to keep")
    actions.setKeepLoaded(true, for: page)
    effects.confirmations.last?.buttons.first { $0.style == .main }?.action()
    XCTAssertTrue(actions.makeFavorite(page))
    XCTAssertFalse(page.keepLoaded, "a Favorite is never freed anyway; its mark goes")
    actions.setKeepLoaded(true, for: page)
    XCTAssertEqual(effects.confirmations.count, 3, "a Favorite isn't offered it")

    // "Keep loaded and don't ask again", in Keep loaded's ⌄: an agent's press keeps nothing and leaves the warning on.
    let other = tab("other")
    actions.setKeepLoaded(true, for: other)
    XCTAssertEqual(effects.confirmations.count, 4)
    let stopAsking = effects.confirmations.last?.buttons.first { $0.style == .main }?.more.first
    XCTAssertEqual(stopAsking?.title, BrowserActions.KeepLoadedCopy.confirmAndStopAsking)
    await AgentInput.during { stopAsking?.action() }
    AgentInput.refused = nil
    XCTAssertFalse(other.keepLoaded)
    XCTAssertTrue(actions.preferences.askBeforeKeepingLoaded, "an agent can't stop the warning")
    stopAsking?.action()
    XCTAssertTrue(other.keepLoaded)
    XCTAssertFalse(actions.preferences.askBeforeKeepingLoaded, "the person's: no warning from now on")
    // Not asked any more: on at once, still only for the person and only where it's offered.
    let third = tab("third")
    actions.setKeepLoaded(true, for: third)
    XCTAssertTrue(third.keepLoaded)
    XCTAssertEqual(effects.confirmations.count, 4, "no warning")
    let fourth = tab("fourth")
    await AgentInput.during { actions.setKeepLoaded(true, for: fourth) }
    AgentInput.refused = nil
    XCTAssertFalse(fourth.keepLoaded, "an agent still can't")
    actions.setKeepLoaded(true, for: newPage)
    XCTAssertFalse(newPage.keepLoaded, "a New Page still has nothing to keep")

    // The same through the app's own Undo stack (`UndoStack`, as `AppEffects` registers to it), which takes the step
    // off before it runs: an agent's ⌘Z leaves it there; the person's keeps the page loaded again.
    let app = UndoStackEffects()
    let appActions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("keep-undo-"))!),
                                    effects: app)
    appActions.setKeepLoaded(false, for: third)
    XCTAssertFalse(third.keepLoaded)
    await AgentInput.during { app.stack.undo() }
    AgentInput.refused = nil
    XCTAssertFalse(third.keepLoaded)
    XCTAssertEqual(app.stack.actions.map(\.title), [BrowserActions.KeepLoadedCopy.allowed])
    app.stack.undo()
    XCTAssertTrue(third.keepLoaded)
    XCTAssertTrue(app.stack.actions.isEmpty)
  }

  func testRemoveActiveTabSelectsNextThenPreviousAndUndoRestores() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    actions.goToTab(b)
    actions.removeTab(b)
    XCTAssertEqual(order, ["a", "c"])
    XCTAssertTrue(ws.primaryTab === c, "voluntary removal focuses the next tab")
    actions.removeTab(c)
    XCTAssertTrue(ws.primaryTab === a, "…or the previous when it was last")
    XCTAssertEqual(effects.toasts.last?.title, "Marked as done")
    effects.performUndo()
    XCTAssertEqual(order, ["a", "c"])
    effects.performUndo()
    XCTAssertEqual(order, ["a", "b", "c"])
    XCTAssertTrue(ws.primaryTab === b)
    XCTAssertTrue(effects.unloaded.contains(b))
  }

  /// Real steps name what they act on (`UndoScope`), so another Mac's delete drops only what it breaks: a guard against a
  /// tag drifting from its closure.
  func testUndoStepsNameWhatTheyActOn() {
    let a = tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b); tab("c")
    actions.removeTab(b)
    XCTAssertEqual(effects.undoScopes.last, UndoScope(pages: [b.id, b1.id], workspaces: [ws.id]),
                   "Mark as done: the page and its subpage it brings back, and their workspace")
    actions.movePages([a], up: false)
    XCTAssertEqual(effects.undoScopes.last, .orderOf([ws]), "a move in place: the workspace's whole list")
  }

  /// The page the runtime loads ahead (`pageAfterClosing`) is the one marking the shown page as done really shows: the
  /// next page, else the one before; a subpage's family first; past the subpages going with it; past none that stay
  /// (pinned); the page used last after a change the person didn't make.
  func testPageAfterClosingIsThePageMarkingItAsDoneShows() {
    struct Row { let name: String; let tabs: [(String, String?)]; let shown: String; let byPerson: Bool; let pinned: String?; let expected: String }
    let rows = [
      Row(name: "middle: the next", tabs: [("a", nil), ("b", nil), ("c", nil)], shown: "b", byPerson: true, pinned: nil, expected: "c"),
      Row(name: "last: the one before", tabs: [("a", nil), ("b", nil), ("c", nil)], shown: "c", byPerson: true, pinned: nil, expected: "b"),
      Row(name: "its subpages go with it", tabs: [("a", nil), ("a1", "a"), ("b", nil)], shown: "a", byPerson: true, pinned: nil, expected: "b"),
      Row(name: "a locked subpage stays", tabs: [("a", nil), ("a1", "a"), ("b", nil)], shown: "a", byPerson: true, pinned: "a1", expected: "a1"),
      Row(name: "a subpage: its sibling", tabs: [("a", nil), ("a1", "a"), ("a2", "a"), ("b", nil)], shown: "a1", byPerson: true, pinned: nil, expected: "a2"),
      Row(name: "a last subpage: the one before", tabs: [("a", nil), ("a1", "a"), ("a2", "a"), ("b", nil)], shown: "a2", byPerson: true, pinned: nil, expected: "a1"),
      Row(name: "not the person's: the page used last", tabs: [("a", nil), ("b", nil), ("c", nil)], shown: "c", byPerson: false, pinned: nil, expected: "a"),
    ]
    for (r, row) in rows.enumerated() {
      ws = Fixture.workspace(row.name, in: library)
      library.currentWorkspace = ws
      var made: [String: BrowserTab] = [:]
      for (name, parent) in row.tabs { made[name] = tab(name, parent: parent.flatMap { made[$0] }) }
      if let pinned = row.pinned { made[pinned]!.pinned = true }
      // Each row's pages used after the earlier rows' (the page used last is looked for in every workspace, and an earlier
      // row's page shown after its close was stamped now).
      for (i, (name, _)) in row.tabs.enumerated() { made[name]!.lastAccessed = Date().addingTimeInterval(Double(1_000 * (r + 1) - i)) }
      let shown = made[row.shown]!
      actions.goToTab(shown)
      // A change the person didn't make (a workspace switch that followed a page, a page closing itself).
      if !row.byPerson { actions.voluntaryChange = false }
      shown.lastAccessed = Date()
      let predicted = actions.pageAfterClosing(shown)
      XCTAssertEqual(predicted?.title, row.expected, row.name)
      actions.removeTab(shown)
      XCTAssertTrue(ws.primaryTab === predicted, "\(row.name): closing shows \(ws.primaryTab?.title ?? "nothing")")
    }

    // The reviews' cases: a last subpage under a collapsed page (the page opens as it goes: its sibling before, not the
    // page), and the page used last when that's a subpage going with the page closed.
    ws = Fixture.workspace("collapsed", in: library)
    library.currentWorkspace = ws
    let p = tab("p"), p1 = tab("p1", parent: p), p2 = tab("p2", parent: p)
    tab("q")
    actions.goToTab(p2)
    p.collapseChildren = true
    XCTAssertTrue(actions.pageAfterClosing(p2) === p1)
    actions.removeTab(p2)
    XCTAssertTrue(ws.primaryTab === p1)

    ws = Fixture.workspace("used last", in: library)
    library.currentWorkspace = ws
    let r = tab("r"), r1 = tab("r1", parent: r), s1 = tab("s")
    actions.goToTab(r)
    actions.voluntaryChange = false
    s1.lastAccessed = Date().addingTimeInterval(100_000)
    r1.lastAccessed = Date().addingTimeInterval(200_000)
    r.lastAccessed = Date().addingTimeInterval(300_000)
    XCTAssertTrue(actions.pageAfterClosing(r) === s1, "not r1: it goes with r")
    actions.removeTab(r)
    XCTAssertTrue(ws.primaryTab === s1)
  }

  /// "When closing a page: Last visited page": the page on screen before the closed one, in its workspace and pane, and
  /// the one the runtime loads ahead (`pageAfterClosing`) is the same.
  func testClosingAPageShowsTheLastVisitedOneWhenAsked() {
    /// Pages of a fresh workspace, visited in `visits`' order (the last one is on screen).
    func pages(_ name: String, _ names: [(String, String?)], visits: [String]) -> [String: BrowserTab] {
      ws = Fixture.workspace(name, in: library)
      library.currentWorkspace = ws
      var made: [String: BrowserTab] = [:]
      for (name, parent) in names { made[name] = tab(name, parent: parent.flatMap { made[$0] }) }
      for page in made.values { page.lastAccessed = nil }
      for (i, visit) in visits.enumerated() {
        actions.goToTab(made[visit]!)
        made[visit]!.lastAccessed = Date().addingTimeInterval(Double(i - 1_000))
      }
      return made
    }
    func close(_ page: BrowserTab, shows expected: BrowserTab?, _ why: String) {
      XCTAssertEqual(actions.pageAfterClosing(page)?.title, expected?.title, "\(why): loaded ahead")
      actions.removeTab(page)
      XCTAssertEqual(ws.primaryTab?.title, expected?.title, why)
    }
    let flat: [(String, String?)] = [("a", nil), ("b", nil), ("c", nil), ("d", nil)]
    var p = pages("default", flat, visits: ["d", "a", "b"])
    close(p["b"]!, shows: p["c"], "by default the next in the list")

    actions.preferences.pageAfterClosing = .lastVisited
    p = pages("another workspace", flat, visits: ["a"])
    let elsewhere = p["a"]!
    p = pages("last visited", flat, visits: ["a", "d", "b"])
    elsewhere.lastAccessed = Date().addingTimeInterval(-1)
    close(p["b"]!, shows: p["d"], "the page visited before it, not the next, nor another workspace's visited since")
    close(p["d"]!, shows: p["a"], "and closing goes on back")
    close(p["a"]!, shows: p["c"], "none visited is left: the nearest")

    p = pages("family", [("a", nil), ("p", nil), ("p1", "p"), ("p2", "p")], visits: ["a", "p1", "p"])
    close(p["p"]!, shows: p["a"], "not its subpage: it goes with it")
    p = pages("subpage", [("a", nil), ("p", nil), ("p1", "p"), ("p2", "p")], visits: ["a", "p1"])
    close(p["p1"]!, shows: p["a"], "a subpage too, not its sibling")
    p = pages("family closed from a subpage", [("a", nil), ("p", nil), ("p1", "p"), ("z", nil)], visits: ["a", "p", "p1"])
    actions.removeTab(p["p"]!)
    XCTAssertTrue(ws.primaryTab === p["a"], "its page closed with it on screen")

    // Moving a page away isn't closing it: the nearest takes the pane.
    let other = Fixture.workspace("move target", in: library)
    p = pages("move", flat, visits: ["d", "b"])
    let from = ws!
    actions.moveTab(p["b"]!, to: other, inPlace: true)
    XCTAssertTrue(from.primaryTab === p["c"])
  }

  func testRemoveParentTakesSameAreaChildrenAndUndoRestoresFamily() {
    let a = tab("a"); tab("a1", parent: a); tab("b")
    actions.removeTab(a)
    XCTAssertEqual(order, ["b"])
    effects.performUndo()
    XCTAssertEqual(order, ["a", "a1", "b"])
    XCTAssertEqual(ws.tabs[1].parent?.title, "a")
  }

  /// Dew Agent's Undo for one close (`restoreClosedPage(_:)` by id) brings back that page and its subpages, not the person's last close;
  /// Dew's own ⌘Z for it afterwards does nothing more.
  func testRestoreClosedPageByIDBringsBackThatPageOnly() {
    let a = tab("a"); tab("a1", parent: a); let b = tab("b"); tab("c")
    actions.removeTab(a)
    actions.removeTab(b)
    XCTAssertEqual(Set(order), ["c"])
    XCTAssertTrue(actions.restoreClosedPage(a.id))
    XCTAssertEqual(Set(order), ["a", "a1", "c"], "a and its subpage back; b, closed after it, stays closed")
    XCTAssertFalse(actions.restoreClosedPage(a.id), "once")
    effects.performUndo()
    XCTAssertEqual(Set(order), ["a", "a1", "b", "c"], "Dew's undo of the last close brings b")
    effects.performUndo()
    XCTAssertEqual(order.count, 4, "and its undo of a's close finds it already back")
  }

  /// A pinned page's close (⌘W, D, `dew close`, Lazy Search's ✕) frees it instead, with no question: it stays pinned in
  /// its place, unloaded, its subpages with it; Undo puts it back in its pane. With `freesPinned` off nothing happens.
  func testPinnedTabIsFreedNotClosed() {
    let a = tab("a"); a.pinned = true
    tab("a1", parent: a)
    actions.goToTab(a)
    XCTAssertTrue(actions.removeTab(a), "an Undo step")
    XCTAssertEqual(order, ["a", "a1"], "it and its subpage stay")
    XCTAssertTrue(effects.confirmations.isEmpty, "no question")
    XCTAssertTrue(effects.unloaded.contains { $0 === a })
    XCTAssertNil(ws.primaryTab)
    effects.performUndo()
    XCTAssertTrue(ws.primaryTab === a, "Undo: shown again")
    XCTAssertTrue(a.pinned)

    let b = tab("b"); b.pinned = true
    XCTAssertFalse(actions.removeTab(b, freesPinned: false))
    XCTAssertFalse(effects.unloaded.contains { $0 === b }, "an agent's or the app's own close leaves it")
  }

  /// A ✓ or a menu's Mark as done on a pinned page (`donePinned`) marks it done, not freed; Undo brings it back pinned,
  /// in its place.
  func testPinnedTabDoneByPointerGoesWithoutAsking() {
    let a = tab("a"); a.pinned = true
    tab("a1", parent: a)
    let b = tab("b"); b.pinned = true
    tab("c")
    actions.removeTab(a, donePinned: true)
    XCTAssertEqual(order, ["b", "c"], "its subpage goes with it")
    effects.performUndo()
    XCTAssertEqual(order, ["a", "a1", "b", "c"])
    XCTAssertTrue(ws.tabs[1].parent === a, "a1 back under a")
    XCTAssertTrue(a.pinned, "back pinned")

    // A selected page and its selected pinned subpage, as the menu passes them: its page lets it go, then it goes too;
    // one Undo brings both back, nested as they were.
    let r = tab("r"); let p = tab("p", parent: r); p.pinned = true
    XCTAssertTrue(actions.removeTab(r, donePinned: true))
    actions.removeTab(p, stackUndo: true, donePinned: true)
    XCTAssertFalse(order.contains("r") || order.contains("p"))
    XCTAssertTrue(effects.confirmations.isEmpty)
    effects.performUndo()
    XCTAssertTrue(order.contains("r") && order.contains("p"), "one Undo brings both")
    XCTAssertTrue(p.parent === r && p.pinned, "p back under r, pinned")
  }

  func testCleanUpIsOneUndo() {
    let a = tab("a"); a.pinned = true
    tab("b"); tab("c"); tab("d")
    actions.clearWorkspace(ws)
    XCTAssertEqual(order, ["a"])
    effects.performUndo()
    XCTAssertEqual(order, ["a", "b", "c", "d"], "stacked undo restores the whole batch")

    // An older, unrelated step under it: the batch doesn't take it back with it. The page you're on stays. (The shown,
    // unused New Page, which goes with no step, was the case here; it's open now, so Clear keeps it, below.)
    let x = tab("x")
    actions.removeTab(x)
    actions.goToTab(ws.tabs[1])
    actions.clearWorkspace(ws)
    XCTAssertEqual(order, ["a", "b"])
    effects.performUndo()
    XCTAssertEqual(order, ["a", "b", "c", "d"], "x, marked as done before, stays done")

    // The shown, unused New Page is the page you're on: it stays too.
    actions.newPage(openCommandBar: false)
    let fresh = ws.primaryTab
    XCTAssertTrue(fresh?.isFreshNewPage == true)
    actions.clearWorkspace(ws)
    XCTAssertEqual(ws.tabs.count, 2)
    XCTAssertTrue(ws.tabs.contains { $0 === fresh })
  }

  /// ⌘Z after Indent (⌥→) of a page with subpages: the page and its subpages as they were, the subpages under it.
  func testUndoingIndentOfAPageWithSubpagesPutsItsFamilyBack() {
    tab("p"); let t = tab("t"); tab("t1", parent: t); tab("t2", parent: t); tab("q")
    actions.makeSubtab(t)
    XCTAssertEqual(order, ["p", "t", "t1", "t2", "q"])
    XCTAssertEqual(parentOf("t2"), "p")
    XCTAssertTrue(effects.toasts.isEmpty, "no toast: the page stays in view")
    effects.performUndo()
    XCTAssertEqual(order, ["p", "t", "t1", "t2", "q"])
    XCTAssertNil(t.parent)
    XCTAssertEqual(parentOf("t1"), "t")
    XCTAssertEqual(parentOf("t2"), "t")
  }

  /// A Side page's Side subpages go with it, and come back with it as pages (they stayed pending deletion: in the list,
  /// with no browser to load). A Main subpage of a Side page is only let go of, and stays a page of its own.
  func testUndoingASidePageBringsItsSideSubpagesBack() {
    tab("a")
    let side = actions.createTab(in: ws, url: URL(string: "https://side.com")!, displayInSideView: true)!
    let child = actions.createTab(in: ws, url: URL(string: "https://child.com")!, displayInSideView: true, parent: side)!
    let mainChild = tab("main-child", parent: side)
    XCTAssertTrue(child.parent === side)
    actions.removeTab(side)
    XCTAssertTrue(child.liveState.pendingDeletion)
    XCTAssertNil(child.workspace)
    XCTAssertNil(mainChild.parent)
    XCTAssertFalse(mainChild.liveState.pendingDeletion)
    effects.performUndo()
    XCTAssertTrue(side.workspace === ws)
    XCTAssertFalse(side.liveState.pendingDeletion)
    XCTAssertTrue(child.workspace === ws)
    XCTAssertFalse(child.liveState.pendingDeletion, "a page again")
    XCTAssertTrue(child.parent === side)
    XCTAssertNil(mainChild.parent, "a Main page stays a page of its own: a subpage is in its page's section")
  }

  /// A subpage that was only let go of (the other pane's) and marked as done afterwards stays done when its page comes
  /// back, and stays in Recent Pages.
  func testUndoingAPageLeavesASubpageClosedSinceInRecentPages() {
    tab("a")
    let side = actions.createTab(in: ws, url: URL(string: "https://side.com")!, displayInSideView: true)!
    let mainChild = tab("main-child", parent: side)
    actions.removeTab(side)
    actions.removeTab(mainChild)
    XCTAssertTrue(actions.recentlyClosed.contains { $0 === mainChild })
    effects.undoStack.first?.undo()   // the page's close, undone with the subpage still closed
    XCTAssertTrue(side.workspace === ws)
    XCTAssertTrue(mainChild.liveState.pendingDeletion)
    XCTAssertNil(mainChild.workspace)
    XCTAssertTrue(actions.recentlyClosed.contains { $0 === mainChild }, "still a closed page to reopen")
  }

  /// A subpage that was only let go of and has moved to another workspace since stays there when its page comes back
  /// (an undo out of order: Reopen closed page).
  func testUndoingAPageLeavesASubpageMovedSinceWhereItIs() {
    tab("a")
    let side = actions.createTab(in: ws, url: URL(string: "https://side.com")!, displayInSideView: true)!
    let mainChild = tab("main-child", parent: side)
    let other = Fixture.workspace("Other", in: library)
    actions.removeTab(side)
    other.addToTabs(mainChild)
    effects.undoStack.first?.undo()
    XCTAssertTrue(side.workspace === ws)
    XCTAssertTrue(mainChild.workspace === other)
    XCTAssertNil(mainChild.parent)
  }

  /// A subpage marked as done, its parent moved to another workspace since: it comes back where it was, as a page of
  /// its own (an undo out of order: Reopen closed page), not as a subpage of a page of another workspace.
  func testUndoingASubpageWhoseParentLeftBringsItBackAsAPage() {
    let a = tab("a"); let a1 = tab("a1", parent: a); tab("b")
    let other = Fixture.workspace("Other", in: library)
    actions.removeTab(a1)
    other.addToTabs(a)
    effects.undoStack.first?.undo()
    XCTAssertTrue(a1.workspace === ws)
    XCTAssertFalse(a1.liveState.pendingDeletion)
    XCTAssertNil(a1.parent)
    XCTAssertTrue(a.workspace === other)
  }

  /// A subpage comes back as its parent's subpage only while the parent is in its own section (a subpage sits in its
  /// parent's section): a Side subpage of a Side page is its subpage again, and a page of its own once the parent went
  /// to Main since; a Main page whose parent is in Side (older data) comes back as a page of its own.
  func testUndoingASubpageKeepsItsParentOnlyInTheSameSection() {
    tab("a")
    let side = actions.createTab(in: ws, url: URL(string: "https://side.com")!, displayInSideView: true)!
    let child = actions.createTab(in: ws, url: URL(string: "https://side.com/child")!, displayInSideView: true, parent: side)!
    actions.removeTab(child)
    effects.performUndo()
    XCTAssertTrue(ws.tabs.contains(child))
    XCTAssertTrue(child.parent === side, "its parent is in Side, as it is")

    actions.removeTab(child)
    side.displayInSideView = false
    effects.performUndo()
    XCTAssertTrue(ws.tabs.contains(child))
    XCTAssertNil(child.parent, "its parent went to Main since")

    side.displayInSideView = true
    let mainChild = tab("mainChild", parent: side)
    actions.removeTab(mainChild)
    effects.performUndo()
    XCTAssertTrue(ws.tabs.contains(mainChild))
    XCTAssertNil(mainChild.parent, "a Main page isn't a subpage of a Side page")
  }

  /// Its workspace archived since: the page comes back with its workspace, not into the archive.
  func testUndoingAPageOfAWorkspaceArchivedSinceBringsTheWorkspaceBack() {
    let a = tab("a"); tab("b")
    Fixture.workspace("Other", in: library)
    actions.goToTab(a)
    actions.removeTab(a)
    actions.archiveWorkspace(ws)
    XCTAssertNotNil(ws.archivedTimestamp)
    effects.undoStack.first?.undo()
    XCTAssertNil(ws.archivedTimestamp)
    XCTAssertTrue(a.workspace === ws)
    XCTAssertFalse(a.liveState.pendingDeletion)
    XCTAssertTrue(library.currentWorkspace === ws)
    XCTAssertTrue(ws.primaryTab === a)
  }

  /// Clear history: the closed pages leave Recent Pages (their titles and addresses were still listed and searchable),
  /// and their closes' Undo still brings them back.
  func testClearingHistoryForgetsTheClosedPagesButNotTheirUndo() {
    let a = tab("a"), b = tab("b")
    actions.goToTab(a)
    actions.removeTab(b)
    XCTAssertTrue(actions.recentlyClosed.contains { $0 === b })
    actions.historyCleared()
    XCTAssertTrue(actions.recentlyClosed.isEmpty, "no longer listed or searchable")
    XCTAssertFalse(actions.restoreClosedPage(b.id), "nor picked from Recent Pages")
    effects.performUndo()
    XCTAssertFalse(b.liveState.pendingDeletion, "Undo and Reopen closed page still bring it back")
    XCTAssertTrue(b.workspace === ws)
  }

  /// A closed page picked from Recent Pages comes back where it was (here: the Side pane of a workspace the window has
  /// left) and is shown, whatever was done since; its Undo step then has nothing left to do.
  func testRestoringAClosedPagePutsItBackWhereItWasAndShowsIt() {
    let a = tab("a")
    actions.goToTab(a)
    let side = actions.createTab(in: ws, url: URL(string: "https://side.com")!, displayInSideView: true)!
    let other = Fixture.workspace("Other", in: library)
    let there = Fixture.tab("https://there.com", in: other)
    actions.removeTab(side)
    actions.togglePin(a, notify: false)   // done since
    actions.goToWorkspace(other)
    actions.goToTab(there)
    XCTAssertTrue(actions.restoreClosedPage(side))
    XCTAssertTrue(library.currentWorkspace === ws, "shown: its workspace is in front")
    XCTAssertTrue(side.workspace === ws)
    XCTAssertTrue(side.displayInSideView)
    XCTAssertTrue(ws.secondaryTab === side)
    XCTAssertFalse(side.liveState.pendingDeletion)
    XCTAssertTrue(a.pinned, "what was done since stays done")
    XCTAssertFalse(actions.recentlyClosed.contains { $0 === side })
    XCTAssertEqual(other.tabs.count, 1, "no copy was opened in the workspace that was in front")

    // Its own Undo step, when its turn comes, undoes nothing more, and says so to Reopen closed page (which passes over it): also
    // when the page was closed again since (that close has its own step).
    XCTAssertEqual([actions.undosPassedOver, actions.closeUndosRun], [0, 1])
    XCTAssertFalse(actions.restoreClosedPage(side), "it isn't closed any more")
    actions.removingTab(side, userInitiated: false, canUndo: false)
    let order = ws.tabs.map(\.id)
    effects.undoStack.first?.undo()
    XCTAssertEqual(ws.tabs.map(\.id), order)
    XCTAssertTrue(side.liveState.pendingDeletion)
    XCTAssertEqual([actions.undosPassedOver, actions.closeUndosRun], [1, 1])
  }

  /// Undo of a shelf's Open leaves Recent Pages as it was (`keepingRecentlyClosed`): a page its pages pushed out is
  /// back in the list, and still comes back where it was.
  func testRecentPagesKeptAsTheyWereStillBringTheirPagesBack() {
    let a = tab("a"); _ = tab("b")
    actions.removeTab(a)
    actions.keepingRecentlyClosed {
      for i in 0..<BrowserActions.recentlyClosedLimit { actions.removingTab(tab("t\(i)"), userInitiated: false, canUndo: false) }
    }
    XCTAssertEqual(actions.recentlyClosed.map(\.id), [a.id])
    XCTAssertTrue(actions.restoreClosedPage(a))
    XCTAssertEqual(order.first, "a")
  }

  /// A subpage that went with its page comes back with it, and is the one shown. A page closed without an Undo can't
  /// come back this way.
  func testRestoringAClosedSubpageBringsItsPageBackToo() {
    let a = tab("a"); let a1 = tab("a1", parent: a); let b = tab("b")
    actions.goToTab(b)
    actions.removeTab(a)
    XCTAssertTrue(a1.liveState.pendingDeletion)
    XCTAssertTrue(actions.restoreClosedPage(a1))
    XCTAssertEqual(order, ["a", "a1", "b"])
    XCTAssertTrue(a1.parent === a)
    XCTAssertTrue(ws.primaryTab === a1, "the page picked is the one shown")

    actions.removeTab(b, userInitiated: false, canUndo: false)
    XCTAssertFalse(actions.restoreClosedPage(b), "closed without an Undo: its address opens instead")
    XCTAssertTrue(b.liveState.pendingDeletion)
  }

  func testFreshNewPageIsPrunedWhenLeavingIt() {
    let a = tab("a")
    actions.goToTab(a)
    let page = actions.newPage()
    XCTAssertNotNil(page)
    XCTAssertTrue(ws.primaryTab === page)
    XCTAssertEqual(effects.newPageCommandBarRequests, [false])
    actions.goToTab(a)
    XCTAssertEqual(order, ["a"], "a fresh New Page disappears when you switch away")
  }

  // MARK: Allow multiple empty pages

  /// On: every New Page asked for is another one, each stays when left (for a page, for another workspace), and closing
  /// one goes back to the one before it.
  func testWithMultipleEmptyPagesOnEachNewPageIsAnotherAndStays() throws {
    let a = tab("a")
    let other = Fixture.workspace("Other", in: library)
    actions.goToTab(a)
    actions.preferences.multipleEmptyPages = true
    let pages = try (0..<3).map { _ in try XCTUnwrap(actions.newPage(openCommandBar: false)) }
    XCTAssertEqual(Set(pages.map(\.id)).count, 3, "three presses, three pages")
    XCTAssertTrue(ws.primaryTab === pages[2])
    let sides = try (0..<2).map { _ in try XCTUnwrap(actions.newPage(inSide: true, openCommandBar: false)) }
    XCTAssertEqual(ws.secondaryTabs.count, 2, "the Side Page's too")

    actions.goToTab(a)
    actions.goToWorkspace(other)
    actions.goToWorkspace(ws)
    XCTAssertEqual(ws.tabs.filter(\.isFreshNewPage).count, 5, "none goes when it's left")

    actions.goToTab(pages[2])
    pages[2].liveState.shownBeforeNewPage = pages[1]
    actions.removeTab(pages[2])
    XCTAssertTrue(ws.primaryTab === pages[1], "closed: the empty page before it")
    XCTAssertFalse(ws.tabs.contains(pages[2]))
    _ = sides
  }

  /// Turned off again: the empty pages there are taken up and go as they're left, as ever.
  func testTurningMultipleEmptyPagesOffTidiesThemAsTheyAreLeft() throws {
    let a = tab("a")
    let other = Fixture.workspace("Other", in: library)
    actions.goToTab(a)
    actions.preferences.multipleEmptyPages = true
    for _ in 0..<3 { actions.newPage(openCommandBar: false) }
    actions.preferences.multipleEmptyPages = false
    actions.newPage(openCommandBar: false)
    XCTAssertLessThanOrEqual(ws.tabs.filter(\.isFreshNewPage).count, 3, "no new one while one is there")
    actions.goToWorkspace(other)
    XCTAssertEqual(ws.tabs, [a], "leaving the workspace takes them all")
  }

  /// An incognito workspace that closes when empty isn't kept open by empty pages alone; with a page in it, both stay.
  func testAnIncognitoWorkspaceOfOnlyEmptyPagesStillCloses() throws {
    actions.preferences.multipleEmptyPages = true
    let empty = actions.createPrivateWorkspace()
    for _ in 0..<2 { actions.newPage(openCommandBar: false) }
    XCTAssertEqual(empty.tabs.count, 2)
    actions.goToWorkspace(ws)
    XCTAssertFalse(library.workspaces.contains(empty))

    let used = actions.createPrivateWorkspace()
    actions.createTab(in: used, url: URL(string: "https://a.example")!, switchToTab: true)
    actions.newPage(openCommandBar: false)
    actions.goToWorkspace(ws)
    XCTAssertTrue(library.workspaces.contains(used))
    XCTAssertEqual(used.tabs.count, 2)
  }

  /// The setting, everywhere it's found and changed: `dew settings`, Dew Agent's card, sync, Settings' and Lazy Search's.
  func testMultipleEmptyPagesIsASettingDewAgentCanChange() throws {
    let key = "multiple-empty-pages"
    let context = PreviewCommandContext.sample()
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    XCTAssertEqual(try DewSettings.set(key, to: "on", env: env), "true")
    XCTAssertTrue(context.boolPreference(.multipleEmptyPages))
    XCTAssertEqual(DewSettings.helpAccess(key), .card)
    XCTAssertTrue(DewSettings.syncs(key))
    XCTAssertTrue(LiveSyncRecords.syncedSwitches.contains(.multipleEmptyPages))
    XCTAssertTrue(UIAnchors.isPointable("settings.\(key)"))
    XCTAssertTrue(SettingsSearch.entries().contains { $0.anchor == "settings.\(key)" })
    XCTAssertEqual(try DewSettings.set(key, to: "off", env: env), "false")
    XCTAssertEqual(LazySearchSettings.rows(for: "multiple empty pages on", env: env).first?.key, key)
  }

  /// ⌘T then Esc (the command bar's click-out removes the unused New Page this way): back to the page left, not the
  /// one after the New Page, which is first under the New Page button.
  func testAnUnusedNewPageGoesBackToThePageShownBeforeIt() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    for page in [a, b, c] {
      actions.goToTab(page)
      let fresh = actions.newPage(openCommandBar: false)!
      XCTAssertTrue(ws.primaryTab === fresh)
      actions.removeTab(fresh, userInitiated: false, canUndo: false)
      XCTAssertTrue(ws.primaryTab === page, "back on \(page.title ?? "")")
      XCTAssertEqual(order, ["a", "b", "c"])
    }
    XCTAssertTrue(effects.undoStack.isEmpty, "nothing to undo")
  }

  func testAnUnusedNewPageMarkedAsDoneGoesBackToo() {
    tab("a"); let b = tab("b")
    actions.goToTab(b)
    let fresh = actions.newPage(openCommandBar: false)!
    actions.removeTab(fresh)
    XCTAssertTrue(ws.primaryTab === b)
  }

  /// ⌘T on the New Page already shown changes nothing about where it came from.
  func testANewPageAskedForTwiceKeepsThePageShownBeforeIt() {
    tab("a"); let b = tab("b")
    actions.goToTab(b)
    let fresh = actions.newPage(openCommandBar: false)!
    XCTAssertTrue(actions.newPage(openCommandBar: false) === fresh)
    actions.removeTab(fresh, userInitiated: false, canUndo: false)
    XCTAssertTrue(ws.primaryTab === b)
  }

  func testAnUnusedNewPageWhosePageIsGoneGoesBackToThePageShownLast() {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); tab("d")
    let elsewhere = Fixture.tab("https://elsewhere.com", in: Fixture.workspace("Other", in: library))
    actions.goToTab(c); actions.goToTab(a); actions.goToTab(b)
    let fresh = actions.newPage(openCommandBar: false)!
    c.lastAccessed = Date(timeIntervalSinceNow: -30); a.lastAccessed = Date(timeIntervalSinceNow: -20)
    elsewhere.lastAccessed = Date(timeIntervalSinceNow: -1)
    actions.removeTab(b, userInitiated: false, canUndo: false)
    XCTAssertTrue(ws.primaryTab === fresh, "a page closed behind the New Page leaves it shown")
    actions.removeTab(fresh, userInitiated: false, canUndo: false)
    XCTAssertTrue(ws.primaryTab === a, "the page of this workspace shown last, not the next in the list or another workspace's")
    XCTAssertTrue(library.currentWorkspace === ws)
  }

  func testAnUnusedNewPageWithNoPageBeforeItShowsNoPageAgain() {
    tab("a"); tab("b")
    XCTAssertNil(ws.primaryTab)
    let fresh = actions.newPage(openCommandBar: false)!
    actions.removeTab(fresh, userInitiated: false, canUndo: false)
    XCTAssertNil(ws.primaryTab, "no page was shown: none again, nothing loads")
  }

  func testAnUnusedNewPageInAnEmptyWorkspaceLeavesItEmpty() {
    let fresh = actions.newPage(openCommandBar: false)!
    actions.removeTab(fresh, userInitiated: false, canUndo: false)
    XCTAssertNil(ws.primaryTab)
    XCTAssertTrue(ws.tabs.isEmpty)
  }

  func testAnUnusedSideNewPageGoesBackToTheSidePageShownBeforeIt() {
    let a = tab("a")
    actions.goToTab(a)
    let sides = ["s1", "s2", "s3"].map { actions.createTab(in: ws, url: URL(string: "https://\($0).com")!, displayInSideView: true)! }
    actions.goToTab(sides[1])
    XCTAssertTrue(ws.secondaryTab === sides[1])
    let fresh = actions.newPage(inSide: true, openCommandBar: false)!
    XCTAssertTrue(ws.secondaryTab === fresh)
    actions.removeTab(fresh, userInitiated: false, canUndo: false)
    XCTAssertTrue(ws.secondaryTab === sides[1], "the Side page left, not the next Side page")
    XCTAssertTrue(ws.primaryTab === a, "the Main pane is as it was")
    XCTAssertEqual(effects.splitScreenOpen, true)
  }

  /// A fresh New Page that isn't shown is brought forward (⌘T finds it): it goes back to the page left for it.
  func testAFreshNewPageBroughtForwardGoesBackToThePageLeftForIt() {
    tab("a"); let b = tab("b")
    actions.goToTab(b)
    let fresh = actions.createTab(in: ws, url: BrowserTab.newPageURL)!
    XCTAssertTrue(ws.primaryTab === b)
    actions.goToTab(fresh)
    XCTAssertTrue(ws.primaryTab === fresh)
    actions.discardNewPage(fresh)
    XCTAssertTrue(ws.primaryTab === b)
    XCTAssertNil(fresh.workspace)
  }

  /// The pane that had the keyboard has it again: a Side New Page asked for from Main, a Main one from Side.
  func testAnUnusedNewPageGivesTheKeyboardBackToThePaneThatHadIt() {
    let a = tab("a")
    let side = actions.createTab(in: ws, url: URL(string: "https://side.com")!, displayInSideView: true)!
    actions.goToTab(side); actions.goToTab(a)
    ws.liveState.focusedOn = .primary
    let inSide = actions.newPage(inSide: true, openCommandBar: false)!
    XCTAssertEqual(ws.liveState.focusedOn, .secondary)
    actions.discardNewPage(inSide)
    XCTAssertTrue(ws.secondaryTab === side)
    XCTAssertEqual(ws.liveState.focusedOn, .primary)

    ws.liveState.focusedOn = .secondary
    let inMain = actions.newPage(openCommandBar: false)!
    XCTAssertEqual(ws.liveState.focusedOn, .primary)
    actions.discardNewPage(inMain)
    XCTAssertTrue(ws.primaryTab === a)
    XCTAssertEqual(ws.liveState.focusedOn, .secondary)
  }

  /// Brought forward from another workspace, with nothing to go back to there: its workspace is left empty, and the
  /// page used last (another workspace's) isn't gone to.
  func testAnUnusedNewPageWithNothingToGoBackToStaysInItsWorkspace() {
    let a = tab("a")
    actions.goToTab(a)
    let other = Fixture.workspace("Other", in: library)
    let fresh = actions.createTab(in: other, url: BrowserTab.newPageURL)!
    actions.goToTab(fresh)
    XCTAssertTrue(library.currentWorkspace === other)
    actions.discardNewPage(fresh)
    XCTAssertTrue(library.currentWorkspace === other)
    XCTAssertNil(other.primaryTab)
    XCTAssertTrue(ws.primaryTab === a)
  }

  /// The split screen shown is the current workspace's: the last Side page of another workspace going, or its unused
  /// Side New Page pruned as the window leaves, doesn't close it. Nor does a last Side page going close a right panel
  /// showing something else.
  func testAnotherWorkspacesLastSidePageGoingLeavesTheSplitScreenOpen() {
    let other = Fixture.workspace("Other", in: library)
    let theirs = actions.createTab(in: other, url: URL(string: "https://theirs.com")!, displayInSideView: true)!
    actions.setSecondary(theirs, in: other)
    let mine = actions.createTab(in: ws, url: URL(string: "https://mine.com")!, displayInSideView: true)!
    actions.goToTab(mine)
    XCTAssertEqual(effects.splitScreenOpen, true)
    actions.removeTab(theirs)
    XCTAssertNil(other.secondaryTab)
    XCTAssertEqual(effects.splitScreenOpen, true)

    // ⌘T in the Side pane of a workspace with no other Side page, then another workspace that shows one.
    actions.goToWorkspace(other)
    let fresh = actions.newPage(inSide: true, openCommandBar: false)!
    XCTAssertTrue(other.secondaryTab === fresh)
    actions.goToWorkspace(ws)
    XCTAssertNil(fresh.workspace)
    XCTAssertEqual(effects.splitScreenOpen, true)

    // This workspace's last Side page marked as done while the right panel shows Dew Agent: Dew Agent stays out.
    effects.restoreRightPanel(RightPanelShown(showing: true, view: .assistant))
    XCTAssertTrue(ws.secondaryTab === mine)
    actions.removeTab(mine)
    XCTAssertNil(ws.secondaryTab)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .assistant))
  }

  /// A Side New Page takes the right panel from Dew Agent: given up, Dew Agent is back, and the Side page that was there is
  /// still the workspace's Side page. From a hidden panel, the panel hides again.
  func testAnUnusedSideNewPageGivesTheRightPanelBack() {
    let a = tab("a")
    actions.goToTab(a)
    let side = actions.createTab(in: ws, url: URL(string: "https://side.com")!, displayInSideView: true)!
    actions.setSecondary(side, in: ws)
    effects.panel = RightPanelShown(showing: true, view: .assistant)
    let fresh = actions.newPage(inSide: true, openCommandBar: false)!
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .sideWebView), "the split screen, for the New Page")
    actions.discardNewPage(fresh)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .assistant), "Dew Agent again")
    XCTAssertTrue(ws.secondaryTab === side)
    XCTAssertTrue(ws.primaryTab === a)

    effects.panel = RightPanelShown(showing: false, view: .sideWebView)
    let again = actions.newPage(inSide: true, openCommandBar: false)!
    XCTAssertEqual(effects.panel?.showing, true)
    actions.discardNewPage(again)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: false, view: .sideWebView), "hidden again")
    XCTAssertTrue(ws.secondaryTab === side)

    // With no Side page there at all: the panel as it was, here Downloads.
    actions.removeTab(side, userInitiated: false, canUndo: false)
    effects.panel = RightPanelShown(showing: true, view: .downloadManager)
    let alone = actions.newPage(inSide: true, openCommandBar: false)!
    actions.discardNewPage(alone)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .downloadManager))
    XCTAssertNil(ws.secondaryTab)
  }

  /// The panel changed while the Side New Page was shown (Dew Agent took it): given up, the New Page leaves it there. Brought
  /// back over it (New Side Page on the hidden Side New Page), it takes the panel from Dew Agent: given up, Dew Agent is back.
  func testAnUnusedSideNewPageLeavesAPanelThatChangedSince() {
    tab("a")
    effects.panel = RightPanelShown(showing: true, view: .downloadManager)
    let fresh = actions.newPage(inSide: true, openCommandBar: false)!
    effects.panel = RightPanelShown(showing: true, view: .assistant)
    actions.discardNewPage(fresh)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .assistant), "not back on Downloads")
    XCTAssertNil(fresh.workspace)

    effects.panel = RightPanelShown(showing: true, view: .downloadManager)
    let hidden = actions.newPage(inSide: true, openCommandBar: false)!
    effects.panel = RightPanelShown(showing: true, view: .assistant)
    actions.goToTab(hidden)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .sideWebView), "the split screen on it again")
    actions.discardNewPage(hidden)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .assistant), "Dew Agent again, not Downloads")

    // Brought back over an extension's own view (no panel state to give back): given up, the split closes, as on the
    // first time, not back on Downloads.
    effects.panel = RightPanelShown(showing: true, view: .downloadManager)
    let overExtension = actions.newPage(inSide: true, openCommandBar: false)!
    effects.panel = nil
    actions.goToTab(overExtension)
    actions.discardNewPage(overExtension)
    XCTAssertNotEqual(effects.panel, RightPanelShown(showing: true, view: .downloadManager), "not back on Downloads")
    XCTAssertEqual(effects.panel?.showing, false, "the split closed")
  }

  /// Taken from the split screen whose Side page went meanwhile: the panel closes, not opens again with nothing in it.
  func testAnUnusedSideNewPageClosesASplitScreenLeftWithoutAPage() {
    tab("a")
    let side = actions.createTab(in: ws, url: URL(string: "https://side.com")!, displayInSideView: true)!
    actions.goToTab(side)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .sideWebView))
    let fresh = actions.newPage(inSide: true, openCommandBar: false)!
    actions.removeTab(side, userInitiated: false, canUndo: false)
    actions.discardNewPage(fresh)
    XCTAssertNil(ws.secondaryTab)
    XCTAssertEqual(effects.panel?.showing, false)
  }

  /// A Side New Page that gets an address keeps the split screen: nothing is put back when it's closed later.
  func testASideNewPageThatWasUsedDoesNotGiveThePanelBack() {
    tab("a")
    effects.panel = RightPanelShown(showing: true, view: .assistant)
    let fresh = actions.newPage(inSide: true, openCommandBar: false)!
    fresh.url = URL(string: "https://used.com")!
    actions.removeTab(fresh)
    XCTAssertNotEqual(effects.panel, RightPanelShown(showing: true, view: .assistant))
  }

  /// The window leaves the workspace with its New Page unused (⌘T, then another workspace): coming back shows the page
  /// that was shown, and the workspace left isn't brought forward for it.
  func testLeavingAWorkspaceWithAnUnusedNewPageKeepsThePageShownBeforeIt() {
    tab("a"); let b = tab("b")
    let other = Fixture.workspace("Other", in: library)
    actions.goToTab(b)
    _ = actions.newPage(openCommandBar: false)
    actions.goToWorkspace(other)
    XCTAssertTrue(library.currentWorkspace === other)
    XCTAssertTrue(ws.primaryTab === b)
    XCTAssertEqual(order, ["a", "b"])
  }

  /// A workspace whose last page closes stays, and so does the window in it.
  func testAnEmptiedWorkspaceStaysWithTheWindowInIt() {
    let other = Fixture.workspace("Other", in: library)
    let only = Fixture.tab("https://x.com", in: other)
    actions.goToTab(only)
    actions.removeTab(only)
    XCTAssertTrue(other.tabs.isEmpty)
    XCTAssertTrue(library.workspaces.contains(other))
    XCTAssertTrue(library.currentWorkspace === other)
  }

  /// ⌥J ×3, a second apart, then ⌘Z: back where the run started, in one step. A pause past the window starts another.
  func testARunOfMovesOnOnePageIsOneUndo() {
    let a = tab("a"); tab("b"); tab("c"); tab("d"); tab("e")
    for _ in 0..<3 { actions.movePages([a], up: false); wait(1) }
    XCTAssertEqual(order, ["b", "c", "d", "a", "e"])
    XCTAssertEqual(effects.undoStack.map(\.title), [BrowserActions.pageMovedTitle])
    XCTAssertTrue(effects.toasts.isEmpty)
    wait(BrowserActions.moveMergeWindow)
    actions.movePages([a], up: false)
    XCTAssertEqual(order, ["b", "c", "d", "e", "a"])
    XCTAssertEqual(effects.undoStack.count, 2, "past the window from the last press: a step of its own")
    actions.movePages([a], up: false)
    XCTAssertEqual(effects.undoStack.count, 2, "at the end: nothing moved, nothing registered")
    effects.performUndo()
    XCTAssertEqual(order, ["b", "c", "d", "a", "e"])
    effects.performUndo()
    XCTAssertEqual(order, ["a", "b", "c", "d", "e"])
    XCTAssertTrue(effects.undoStack.isEmpty)
  }

  /// ⌥J ×10 then ⌥K ×10, 3 s apart: everything as it was, so no step; ⌘Z goes to the step before. The same for a drop
  /// and the drop straight back.
  func testMovesThatEndWhereTheirStepStartedLeaveNoStep() {
    let pages = (0..<11).map { tab("p\($0)") }
    let before = order
    actions.movePages([pages[10]], up: true)
    wait(10)
    for _ in 0..<10 { actions.movePages([pages[0]], up: false); wait(3) }
    for _ in 0..<10 { actions.movePages([pages[0]], up: true); wait(3) }
    XCTAssertEqual(effects.undoStack.count, 1, "only p10's move is left")
    effects.performUndo()
    XCTAssertEqual(order, before)

    let p0 = pages[0], p1 = pages[1], p2 = pages[2]
    func drag(_ page: BrowserTab, over: BrowserTab, above: Bool) {
      let s = TabDragSession(draggingTab: page)
      s.updateVertical(over: over, fractionY: above ? 0.2 : 0.8)
      TabDropResolver.dropOnList(s, actions: actions)
    }
    func undoAll() { while !effects.undoStack.isEmpty { effects.performUndo() } }
    // Dragged under p2, then straight back within the window: no step.
    wait(10)
    drag(p0, over: p2, above: false); wait(2)
    XCTAssertEqual(Array(order.prefix(3)), ["p1", "p2", "p0"])
    drag(p0, over: p1, above: true)
    XCTAssertEqual(order, before)
    XCTAssertTrue(effects.undoStack.isEmpty, "a drop straight back takes the drop's step off")
    // Back after the window: two steps.
    wait(10)
    drag(p0, over: p2, above: false); wait(6)
    drag(p0, over: p1, above: true)
    XCTAssertEqual(effects.undoStack.count, 2, "past the window: both stay")
    effects.performUndo()
    XCTAssertEqual(Array(order.prefix(3)), ["p1", "p2", "p0"])
    effects.performUndo()
    XCTAssertEqual(order, before)
    // Back to another spot within the window: two steps (drops never join).
    wait(10)
    drag(p0, over: p2, above: false); wait(1)
    drag(p0, over: p2, above: true)
    XCTAssertEqual(Array(order.prefix(3)), ["p1", "p0", "p2"])
    XCTAssertEqual(effects.undoStack.count, 2, "not where it started: both stay")
    undoAll()
    XCTAssertEqual(order, before)
    // To Side's drop area and back by Main's: the split screen the first opened is still open, so not as it was: two
    // steps, and ⌘Z closes it.
    actions.setPrimary(p0, in: ws)
    effects.panel = RightPanelShown(showing: false, view: .sideWebView)
    wait(10)
    TabDropResolver.dropOnSection(.side, session: TabDragSession(draggingTab: p0), actions: actions); wait(1)
    TabDropResolver.dropOnSection(.main, session: TabDragSession(draggingTab: p0), actions: actions)
    XCTAssertEqual(order, before)
    XCTAssertEqual(effects.panel?.showing, true)
    XCTAssertEqual(effects.undoStack.count, 2, "the split screen is open: both stay")
    undoAll()
    XCTAssertEqual(effects.panel?.showing, false)
    XCTAssertEqual(order, before)
    // A drop never takes off a keyboard move's step, nor ⌥J / ⌥K a drop's.
    wait(10)
    actions.movePages([p0], up: false); wait(1)
    drag(p0, over: p1, above: true)
    XCTAssertEqual(order, before)
    XCTAssertEqual(effects.undoStack.count, 2)
    undoAll()
    wait(10)
    drag(p0, over: p1, above: false); wait(1)
    actions.movePages([p0], up: true)
    XCTAssertEqual(order, before)
    XCTAssertEqual(effects.undoStack.count, 2)
    undoAll()
    XCTAssertEqual(order, before)
  }

  /// ⌥→ then the ⌥← that reverses it, within the window: no step. After 6 s, or when ⌥← doesn't reverse it (the page's
  /// subpages stayed with the page above), both stay. ⇧→ / ⇧← the same way.
  func testIndentThenItsReverseLeavesNoStep() {
    tab("p"); let t = tab("t"); tab("q")
    actions.makeSubtab(t); wait(2)
    actions.removeSubtab(t)
    XCTAssertTrue(effects.undoStack.isEmpty)
    XCTAssertTrue(effects.toasts.isEmpty)
    wait(10)
    actions.makeSubtab(t); wait(6)
    actions.removeSubtab(t)
    XCTAssertEqual(effects.undoStack.map(\.title), ["Made subpage", "Removed subpage"])
    effects.performUndo()
    XCTAssertTrue(t.parent?.title == "p")
    effects.performUndo()
    XCTAssertNil(t.parent)
    XCTAssertEqual(order, ["p", "t", "q"])
    // t's subpage goes under p with it, and stays p's when t comes out: not a reverse.
    let t1 = tab("t1", parent: t)
    let start = order
    wait(10)
    actions.makeSubtab(t); wait(1)
    actions.removeSubtab(t)
    XCTAssertTrue(t1.parent?.title == "p")
    XCTAssertEqual(effects.undoStack.count, 2)
    effects.performUndo(); effects.performUndo()
    XCTAssertEqual(order, start)
    XCTAssertTrue(t1.parent === t)

    // ⇧→ then ⇧← within the window: no step, the split screen ⇧→ opened closed again. After 6 s, two steps.
    let x = tab("x"); let y = tab("y")
    let layout = order
    effects.panel = RightPanelShown(showing: false, view: .sideWebView)
    actions.setPrimary(x, in: ws)
    wait(10)
    actions.sendPagesAcross([x], toSide: true); wait(2)
    XCTAssertTrue(x.displayInSideView && effects.panel?.showing == true)
    XCTAssertEqual(effects.undoStack.count, 1)
    actions.sendPagesAcross([x], toSide: false)
    XCTAssertEqual(order, layout)
    XCTAssertEqual(effects.panel?.showing, false)
    XCTAssertTrue(effects.undoStack.isEmpty, "⇧→ then ⇧← within 5 s: no step")
    wait(10)
    actions.sendPagesAcross([x], toSide: true); wait(6)
    actions.sendPagesAcross([x], toSide: false)
    XCTAssertEqual(effects.undoStack.count, 2, "past the window: both stay")
    effects.performUndo()
    XCTAssertTrue(x.displayInSideView)
    effects.performUndo()
    XCTAssertFalse(x.displayInSideView)
    XCTAssertEqual(order, layout)
    // A selection sent and sent back, Main ending on the page it showed: its step comes off whole.
    wait(10)
    actions.sendPagesAcross([x, y], toSide: true); wait(1)
    actions.sendPagesAcross([y, x], toSide: false)
    XCTAssertEqual(order, layout)
    XCTAssertTrue(effects.undoStack.isEmpty, "both selection steps off, stacked pages included")
    // ⇧→ then a drag back: not the same kind of step, both stay. And the drag to Side by its drop area is one step, with
    // none of ⇧→'s inside it.
    wait(10)
    actions.sendPagesAcross([x], toSide: true); wait(1)
    TabDropResolver.dropOnSection(.main, session: TabDragSession(draggingTab: x), actions: actions)
    XCTAssertEqual(effects.undoStack.count, 2)
    effects.performUndo(); effects.performUndo()
    XCTAssertEqual(order, layout)
    wait(10)
    TabDropResolver.dropOnSection(.side, session: TabDragSession(draggingTab: x), actions: actions)
    XCTAssertEqual(effects.undoStack.map(\.title), [BrowserActions.pageMovedTitle], "a drag to Side: one step")
    effects.performUndo()
    XCTAssertFalse(x.displayInSideView)
  }

  /// ⌥J on one page, ⌥K on another: two steps. And a run ends at anything undoable in between, an Undo too.
  func testMovesOfOtherPagesOrWithAStepBetweenAreTheirOwnSteps() {
    let a = tab("a"); tab("b"); let c = tab("c"); tab("d")
    actions.movePages([a], up: false)
    actions.movePages([c], up: true)
    XCTAssertEqual(order, ["b", "c", "a", "d"])
    XCTAssertEqual(effects.undoStack.count, 2)
    effects.performUndo()
    XCTAssertEqual(order, ["b", "a", "c", "d"], "c back, a still moved")
    actions.movePages([a], up: false)
    XCTAssertEqual(effects.undoStack.count, 2, "after an Undo, a's move is a step of its own")
    effects.performUndo()
    XCTAssertEqual(order, ["b", "a", "c", "d"])
    effects.performUndo()
    XCTAssertEqual(order, ["a", "b", "c", "d"])
    // A selection (sorted as the command does, last first for down) is one step per press, and a run while it is the same.
    let b = ws.tabs[1]
    actions.movePages([b, a], up: false)
    actions.movePages([b, a], up: false)
    XCTAssertEqual(effects.undoStack.count, 1)
    effects.performUndo()
    XCTAssertEqual(order, ["a", "b", "c", "d"])
  }

  /// The row menu's Indent / Remove indents on a selection: one step.
  func testIndentingASelectionFromTheMenuIsOneUndo() {
    tab("a"); let b = tab("b"); let c = tab("c")
    actions.indentPages([b, c], indent: true)
    XCTAssertEqual([parentOf("b"), parentOf("c")], ["a", "a"])
    XCTAssertEqual(effects.undoStack.count, 1)
    effects.performUndo()
    XCTAssertNil(b.parent); XCTAssertNil(c.parent)
    XCTAssertEqual(order, ["a", "b", "c"])
    actions.indentPages([b, c], indent: true)
    actions.indentPages([b, c], indent: false)
    XCTAssertEqual(effects.undoStack.count, 2, "Remove indents is a step too")
    effects.performUndo()
    XCTAssertEqual([parentOf("b"), parentOf("c")], ["a", "a"])
  }

  /// A step something inside a move registers (⇧→ inside a drop to Side, ⌥→) isn't one of its own: the move's covers it.
  func testAStepRegisteredInsideAMoveIsPartOfIt() {
    tab("p"); let t = tab("t")
    actions.undoableMove(in: ws) { actions.makeSubtab(t) }
    XCTAssertEqual(effects.undoStack.map(\.title), [BrowserActions.pageMovedTitle])
    effects.performUndo()
    XCTAssertNil(t.parent)
    actions.makeSubtab(t)
    XCTAssertEqual(effects.undoStack.map(\.title), ["Made subpage"], "outside a move, as before")
  }

  func testToggleSideMovesFamilyAndOpensSplitScreen() {
    let a = tab("a"); tab("a1", parent: a); let b = tab("b")
    actions.goToTab(a)
    actions.toggleTabInSideView(a)
    XCTAssertTrue(a.displayInSideView)
    XCTAssertTrue(ws.tabs[1].displayInSideView, "children follow")
    XCTAssertTrue(ws.secondaryTab === a)
    XCTAssertEqual(effects.splitScreenOpen, true)
    XCTAssertTrue(ws.primaryTab === b, "Main goes on to the next page outside the family")
  }

  /// The side page dropped on the main card (dragged by its address or its row): it's the main page,
  /// and with Side left empty the split screen closes, so the next main page dragged finds the side's drop area again
  /// (it opens only over a closed split screen). ⌘Z puts it back, open on it. With another side page left, it stays
  /// open on that one.
  func testASidePageDroppedOnMainClosesTheSplitScreenItLeavesEmpty() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    actions.goToTab(a)
    actions.toggleTabInSideView(b)
    XCTAssertEqual(effects.splitScreenOpen, true)
    TabDropResolver.dropOnSplitScreen(session: TabDragSession(draggingTab: b), actions: actions)
    XCTAssertTrue(!b.displayInSideView && ws.primaryTab === b, "b is the main page")
    XCTAssertEqual(effects.splitScreenOpen, false, "Side empty: the split screen closes")
    effects.performUndo()
    XCTAssertTrue(b.displayInSideView && ws.secondaryTab === b, "⌘Z: back in Side")
    XCTAssertEqual(effects.splitScreenOpen, true, "and the split screen open on it")
    // Two side pages: the one left shows, the split screen stays open.
    actions.toggleTabInSideView(c)
    TabDropResolver.dropOnSplitScreen(session: TabDragSession(draggingTab: c), actions: actions)
    XCTAssertTrue(!c.displayInSideView && ws.secondaryTab === b)
    XCTAssertEqual(effects.splitScreenOpen, true, "b still in Side: open")
  }

  /// With two pages open, one of them let go on the other's card: they swap, in one Undo. A pair stays one, turned round.
  func testAPageDroppedOnTheOtherPagesCardSwapsTheTwo() {
    let a = tab("a"); let b = tab("b"); tab("c")
    effects.panel = RightPanelShown(showing: false, view: .sideWebView)
    actions.goToTab(a)
    actions.toggleTabInSideView(b)
    let steps = effects.undoStack.count
    TabDropResolver.dropOnSplitScreen(session: TabDragSession(draggingTab: a), actions: actions, toSide: true)
    XCTAssertTrue(ws.primaryTab === b && ws.secondaryTab === a, "the main page on the side card")
    XCTAssertEqual(effects.splitScreenOpen, true)
    XCTAssertEqual(effects.undoStack.count, steps + 1, "one Undo")
    effects.performUndo()
    XCTAssertTrue(ws.primaryTab === a && ws.secondaryTab === b)
    TabDropResolver.dropOnSplitScreen(session: TabDragSession(draggingTab: b), actions: actions, toSide: false)
    XCTAssertTrue(ws.primaryTab === b && ws.secondaryTab === a, "the side page on the main card")

    XCTAssertTrue(actions.attach(a, to: b))
    TabDropResolver.dropOnSplitScreen(session: TabDragSession(draggingTab: b), actions: actions, toSide: true)
    XCTAssertTrue(ws.primaryTab === a && ws.secondaryTab === b && ws.attachedSide(of: a) === b, "still kept together")
  }

  /// A third page let go on a card shows there, whichever section it's in, and the other card keeps its page.
  func testAThirdPageDroppedOnACardTakesThatCardAlone() {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d"); let e = tab("e")
    effects.panel = RightPanelShown(showing: false, view: .sideWebView)
    // Closing the side page as another page is picked isn't this: the page was put there by hand.
    for closes in [false, true] {
      actions.preferences.closeSidePageOnNavigation = closes
      for (page, toSide) in [(c, true), (d, false), (e, true)] {
        for side in [b, e] where !side.displayInSideView { actions.toggleTabInSideView(side) }
        if d.displayInSideView { actions.toggleTabInSideView(d) }
        if c.displayInSideView { actions.toggleTabInSideView(c) }
        actions.goToTab(a)
        actions.goToTab(b)
        XCTAssertTrue(ws.primaryTab === a && ws.secondaryTab === b)
        TabDropResolver.dropOnSplitScreen(session: TabDragSession(draggingTab: page), actions: actions, toSide: toSide)
        XCTAssertTrue(ws.primaryTab === (toSide ? a : page), "\(page.title ?? "") to \(toSide ? "Side" : "Main"): Main")
        XCTAssertTrue(ws.secondaryTab === (toSide ? page : b), "\(page.title ?? "") to \(toSide ? "Side" : "Main"): Side")
        XCTAssertEqual(effects.splitScreenOpen, true)
      }
    }
  }

  /// A third page let go beside a page kept with another: it shows there, and the two are still kept together. Undo brings
  /// the other back.
  func testAPageDroppedBesideAKeptPairLeavesThePairKept() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    effects.panel = RightPanelShown(showing: false, view: .sideWebView)
    actions.attach(b, to: a)
    actions.goToTab(a)
    XCTAssertTrue(ws.secondaryTab === b)
    TabDropResolver.dropOnSplitScreen(session: TabDragSession(draggingTab: c), actions: actions, toSide: true)
    XCTAssertTrue(ws.primaryTab === a && ws.secondaryTab === c)
    XCTAssertTrue(ws.attachedSide(of: a) === b)
    effects.performUndo()
    XCTAssertTrue(ws.primaryTab === a && ws.secondaryTab === b)
  }

  /// Several pages dropped on Side Page in one go: every one
  /// goes, in one Undo.
  func testSeveralPagesDroppedOnSidePageAllGoThere() {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d")
    actions.goToTab(a)
    ws.liveState.selection = [b, c, d]
    TabDropResolver.dropOnSplitScreen(session: TabDragSession(draggingTab: b), actions: actions, toSide: true)
    XCTAssertTrue([b, c, d].allSatisfy(\.displayInSideView), "all three in Side")
    XCTAssertFalse(a.displayInSideView)
    effects.performUndo()
    XCTAssertTrue([b, c, d].allSatisfy { !$0.displayInSideView }, "one Undo brings them all back")
  }

  func testDuplicateIntoTheCurrentWorkspaceAfterTheShownPage() {
    // Lazy Search's ⌘⏎: a page of another workspace is copied here.
    let other = Fixture.workspace("O", in: library)
    let page = Fixture.tab("https://page.com", title: "page", in: other)
    page.overriddenTitle = "Mine"
    let a = tab("a"); tab("a1", parent: a); tab("b")
    actions.goToTab(a)
    let copy = actions.duplicateTab(page, in: ws, switchToTab: true, openInSide: false)
    XCTAssertTrue(library.currentWorkspace === ws, "no jump to the page's workspace")
    XCTAssertEqual(order, ["a", "a1", "page", "b"], "after the shown page and its subpages")
    XCTAssertTrue(ws.primaryTab === copy, "shown")
    XCTAssertEqual(copy?.overriddenTitle, "Mine copy")
    XCTAssertEqual(other.tabs, [page], "the page stays where it is")

    let side = actions.duplicateTab(page, in: ws, switchToTab: true, openInSide: true)
    XCTAssertEqual(side?.displayInSideView, true)
    XCTAssertTrue(ws.secondaryTab === side, "⇧: in split screen")
  }

  func testDuplicateBelowThePage() {
    // The row menu's Duplicate and the Duplicate page commands. The copy first goes in after the shown page: above the
    // page when the shown one is higher up, which put it one row too far down (below b).
    let p = tab("p"); let a = tab("a"); tab("a1", parent: a); let b = tab("b")
    for shown in [p, b] {
      actions.goToTab(shown)
      let copy = actions.duplicateTab(a, belowTab: a)
      XCTAssertEqual(order, ["p", "a", "a1", "a", "b"], "right below the page's family, \(shown.title ?? "") shown")
      XCTAssertTrue(ws.primaryTab === shown, "not shown")
      copy.map { ws.removeFromTabs($0) }
    }
  }

  func testMoveTabToWorkspaceUndo() {
    let other = Fixture.workspace("O", in: library)
    let a = tab("a"); tab("b")
    actions.moveTab(a, to: other)
    XCTAssertEqual(other.tabs, [a])
    effects.performUndo()
    XCTAssertEqual(order, ["a", "b"])
  }

  func testWorkspaceNumberNavigationAndArchiveUndo() {
    let w2 = Fixture.workspace("W2", in: library)
    Fixture.tab("https://z.com", in: w2)
    actions.goToWorkspace(number: 2)
    XCTAssertTrue(library.currentWorkspace === w2)
    // The Preferred workspace for links from other apps goes with it, and comes back with its Undo.
    library.defaultPagePreference.openInWorkspace = .workspace(workspaceId: w2.id.uuidString)
    actions.archiveWorkspace(w2)
    XCTAssertTrue(library.archivedWorkspaces.contains(w2))
    XCTAssertTrue(library.currentWorkspace === ws)
    XCTAssertNil(library.defaultPagePreference.openInWorkspace)
    effects.performUndo()
    XCTAssertTrue(library.workspaces.contains(w2))
    XCTAssertTrue(library.currentWorkspace === w2)
    XCTAssertEqual(library.defaultPagePreference.openInWorkspace, .workspace(workspaceId: w2.id.uuidString))

    actions.deleteWorkspace(w2)
    XCTAssertNil(library.defaultPagePreference.openInWorkspace)
    effects.performUndo()
    XCTAssertTrue(library.workspaces.contains(w2))
    XCTAssertEqual(library.defaultPagePreference.openInWorkspace, .workspace(workspaceId: w2.id.uuidString),
                   "the delete's Undo brings it back too")
  }

  /// An archived or deleted workspace's Peeks close before its pages unload (a mini-window's goes with its page), with no
  /// Undo step of their own, and come back only when the workspace can.
  func testAWorkspacesPeeksCloseWithItAndComeBackOnlyIfItCan() {
    let app = UndoStackEffects()
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("peek-undo-"))!),
                                 effects: app)
    func workspace(incognito: Bool = false) -> Workspace {
      let ws = Fixture.workspace("w", in: library)
      ws.isPrivate = incognito
      _ = Fixture.tab("https://a.com", in: ws)
      return ws
    }
    let rows: [(name: String, go: () -> Void, comesBack: Bool, steps: Int)] = [
      ("archived", { actions.archiveWorkspace(workspace()) }, true, 1),
      ("incognito, archived", { actions.archiveWorkspace(workspace(incognito: true)) }, true, 1),
      ("deleted", { actions.deleteWorkspace(workspace()) }, true, 1),
      ("deleted without Undo", { actions.deleteWorkspace(workspace(), undoable: false) }, false, 0),
      ("incognito, deleted", { actions.deleteWorkspace(workspace(incognito: true)) }, false, 0),
    ]
    for row in rows {
      app.pageCalls = []
      let steps = app.stack.actions.count
      row.go()
      XCTAssertEqual(app.pageCalls, ["peek, comes back: \(row.comesBack)", "unload", "pop-ups"], row.name)
      XCTAssertEqual(app.stack.actions.count - steps, row.steps, row.name)
    }
    let archived = workspace()
    actions.archiveWorkspace(archived)
    app.pageCalls = []
    actions.deleteWorkspace(archived)
    XCTAssertEqual(app.pageCalls.first, "peek, comes back: false", "deleted from Archived")
  }

  /// Esc on a workspace's name field cancels a new one; one that holds pages, never named, keeps them.
  func testEscOnAnUnnamedWorkspacesNameCancelsItOnlyWhileNothingIsInIt() {
    let fresh = actions.createUntitledWorkspace()
    actions.cancelNaming(fresh)
    XCTAssertFalse(library.workspaces.contains(fresh), "a new workspace is canceled")

    let used = actions.createUntitledWorkspace()
    Fixture.tab("https://kept.com", in: used)
    actions.cancelNaming(used)
    XCTAssertTrue(library.workspaces.contains(used), "an unnamed workspace with a page stays")
    XCTAssertEqual(used.tabs.count, 1)
    XCTAssertNil(used.liveState.editingAttribute, "its name field closes")
  }

  /// A workspace created to be named tells the app once, when it first gets a name, whichever way its settings closed
  /// (the app opens Lazy Search in it); an icon alone, a later rename, or a workspace made without its name field don't.
  func testAWorkspaceCreatedToBeNamedReportsItsFirstNameOnce() {
    var named: [Workspace] = []
    actions.onNamedAfterCreating = { named.append($0) }
    let fresh = actions.createUntitledWorkspace()
    actions.editWorkspace(fresh, icon: "star")
    actions.editWorkspace(fresh, title: "  ")
    XCTAssertTrue(named.isEmpty, "no name yet")
    actions.editWorkspace(fresh, title: "Trip", icon: "star")
    XCTAssertEqual(named.map(\.id), [fresh.id], "its first name")
    actions.editWorkspace(fresh, title: "Trip 2")
    XCTAssertEqual(named.count, 1, "a rename later doesn't")
    let plain = actions.createWorkspace(title: "", icon: "")
    actions.editWorkspace(plain, title: "Work")
    XCTAssertEqual(named.count, 1, "a workspace made without its name field doesn't")
    let unnamed = actions.createUntitledWorkspace()
    actions.editWorkspace(unnamed, icon: "star")
    unnamed.liveState.editingAttribute = nil
    actions.editWorkspace(unnamed, title: "Later")
    XCTAssertEqual(named.count, 1, "its settings closed unnamed: a name given later doesn't")
  }

  /// A new workspace's settings handing its naming to its colors' picker keep it: nothing is named while the picker is
  /// open, and they come back with the typed name, still new (a click outside cancels it as before) and still waiting
  /// for the first name that finishes making it. Only a first naming hands off.
  func testANewWorkspacesNamingHandedToItsColorsPickerComesBackAsItWas() {
    var named: [Workspace] = []
    actions.onNamedAfterCreating = { named.append($0) }
    let fresh = actions.createUntitledWorkspace()
    fresh.liveState.typedTitle = "Tri"
    XCTAssertTrue(fresh.liveState.handOffNaming())
    XCTAssertNil(fresh.liveState.editingAttribute, "its settings close for the picker")
    XCTAssertTrue(fresh.title?.isEmpty != false, "the typed name isn't given yet")
    XCTAssertTrue(named.isEmpty)

    XCTAssertTrue(fresh.liveState.resumeNaming(), "the picker put away")
    XCTAssertEqual(fresh.liveState.editingAttribute, .title, "its settings open again on the name")
    XCTAssertEqual(fresh.liveState.takeResumedTitle(), "Tri", "with the typed name")
    XCTAssertNil(fresh.liveState.takeResumedTitle(), "once: a later showing starts from its title")
    XCTAssertEqual(fresh.liveState.untouchedSinceCreated, .init(fresh), "still as new: a click outside cancels it")
    XCTAssertFalse(fresh.liveState.resumeNaming(), "nothing more to resume")
    actions.editWorkspace(fresh, title: "Trip")
    XCTAssertEqual(named.map(\.id), [fresh.id], "its first name still finishes making it")

    let other = actions.createUntitledWorkspace()
    other.liveState.typedTitle = "Lat"
    XCTAssertTrue(other.liveState.handOffNaming())
    XCTAssertEqual(other.liveState.dropNamingHandoff()?.typedTitle, "Lat", "ended away from it: the typed name to keep")
    XCTAssertFalse(other.liveState.resumeNaming())

    XCTAssertFalse(fresh.liveState.handOffNaming(), "a named workspace's settings just close")
    fresh.liveState.editingAttribute = .settings
    XCTAssertFalse(fresh.liveState.handOffNaming())
    XCTAssertEqual(fresh.liveState.editingAttribute, .settings, "nothing changed")
  }

  func testCommandClickSelectionAddsActiveTabFirst() {
    let a = tab("a"); let b = tab("b"); tab("b1", parent: b)
    actions.goToTab(a)
    actions.toggleSelection(b)
    XCTAssertEqual(ws.liveState.selection.map(\.title), ["a", "b", "b1"])
    actions.toggleSelection(ws.tabs[2])
    XCTAssertEqual(ws.liveState.selection.count, 3, "a child can't be deselected while its parent is selected")
  }

  func testNextPreviousWrapAndSkipCollapsed() {
    let a = tab("a"); tab("a1", parent: a); let b = tab("b")
    a.collapseChildren = true
    actions.goToTab(a)
    actions.goToNextTab()
    XCTAssertTrue(ws.primaryTab === b)
    actions.goToNextTab()
    XCTAssertTrue(ws.primaryTab === a, "wraps")
    actions.goToPreviousTab()
    XCTAssertTrue(ws.primaryTab === b)
  }

  /// Dropping any Main page (including a background one) next to a Side page opens the split screen showing the moved
  /// page, and Undo restores both the previous Side page and the exact pre-drag panel state (2026-12-07).
  func testBackgroundMainDroppedIntoPopulatedSideOpensSplitAndUndoRestoresPanel() {
    let a = tab("a"); let b = tab("b"); let s1 = tab("s1"); s1.displayInSideView = true
    actions.setPrimary(a, in: ws)
    actions.setSecondary(s1, in: ws)
    effects.panel = RightPanelShown(showing: false, view: .home)

    let dragClosed = TabDragSession(draggingTab: b)
    dragClosed.updateVertical(over: s1, fractionY: 0.8)
    dragClosed.updateHorizontal(fractionX: 0.1)
    TabDropResolver.dropOnList(dragClosed, actions: actions)
    XCTAssertTrue(b.displayInSideView && ws.secondaryTab === b, "background Main page becomes shown in Side")
    XCTAssertTrue(ws.primaryTab === a, "Main keeps a")
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .sideWebView), "split screen opens showing b")

    effects.performUndo()
    XCTAssertFalse(b.displayInSideView)
    XCTAssertTrue(ws.secondaryTab === s1, "previous Side page restored")
    XCTAssertEqual(effects.panel, RightPanelShown(showing: false, view: .home), "Undo closes split screen back to prior state")

    // With Downloads open: dropping b into populated Side switches to Side showing b, and Undo restores Downloads.
    effects.panel = RightPanelShown(showing: true, view: .downloadManager)
    let dragDownloads = TabDragSession(draggingTab: b)
    dragDownloads.updateVertical(over: s1, fractionY: 0.8)
    dragDownloads.updateHorizontal(fractionX: 0.1)
    TabDropResolver.dropOnList(dragDownloads, actions: actions)
    XCTAssertTrue(b.displayInSideView && ws.secondaryTab === b)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .sideWebView))

    effects.performUndo()
    XCTAssertFalse(b.displayInSideView)
    XCTAssertTrue(ws.secondaryTab === s1)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .downloadManager), "Undo restores Downloads")

    // Non-drag `moveTab(_:relativeTo:)` (commands, menus, shortcuts, sync) keeps pre-PR e2bfe39bf behavior: moving a
    // background Main page next to a Side tab does NOT hijack `secondaryTab` or open a closed split screen (2026-12-07).
    effects.panel = RightPanelShown(showing: false, view: .home)
    actions.moveTab(b, relativeTo: s1, isAbove: false)
    XCTAssertTrue(b.displayInSideView)
    XCTAssertTrue(ws.secondaryTab === s1, "non-drag moveTab keeps existing Side tab")
    XCTAssertEqual(effects.panel, RightPanelShown(showing: false, view: .home), "non-drag moveTab does not open closed split screen")
  }

  /// F6: returning a displayed Side page to Main through a positional gap matches e2bfe39bf and does NOT resurrect its
  /// dormant pair; ordinary `moveTab` also preserves e2bfe39bf's `lastLooseSide` behavior (2026-12-07).
  func testDisplayedSidePageReturnedToMainDoesNotResurrectDormantPair() {
    let a = tab("a"); let m = tab("m")
    let s = tab("s"); s.displayInSideView = true
    let r = tab("r"); r.displayInSideView = true
    actions.setPrimary(m, in: ws)
    XCTAssertTrue(actions.attach(s, to: m))
    XCTAssertEqual(s.attachedToID, m.id)

    // Send M to Side and keep a dormant attachment ID on S (as when synced/restored while M is in Side), with loose R
    // as M's normal Side successor.
    actions.toggleTabInSideView(m, roundTrip: true)
    s.attachedToID = m.id
    XCTAssertTrue(m.displayInSideView && ws.secondaryTab === m)
    XCTAssertEqual(s.attachedToID, m.id)
    XCTAssertNil(ws.attachedSide(of: m), "dormant while M is in Side")
    actions.moveTab(m, relativeTo: r, isAbove: true, updateSection: false)
    actions.setSecondary(m, in: ws)

    // Drag displayed M onto a positional Main gap beside A: R becomes shown in Side; dormant pair S is NOT resurrected.
    let dragBack = TabDragSession(draggingTab: m)
    dragBack.updateVertical(over: a, fractionY: 0.8)
    dragBack.updateHorizontal(fractionX: 0.1)
    TabDropResolver.dropOnList(dragBack, actions: actions)
    XCTAssertFalse(m.displayInSideView)
    XCTAssertTrue(ws.primaryTab === m)
    XCTAssertTrue(ws.secondaryTab === r, "F6: returning displayed Side page to Main must leave successor R showing, not resurrect dormant pair S")

    // Baseline callback ordering on ordinary relative move: moving shown Main page A into Side leaves `lastLooseSide` untouched.
    actions.setPrimary(a, in: ws, followsPair: false)
    ws.liveState.lastLooseSide = r
    actions.moveTab(a, relativeTo: r, isAbove: false)
    XCTAssertTrue(a.displayInSideView && ws.secondaryTab === a)
    XCTAssertTrue(ws.liveState.lastLooseSide === r, "ordinary moveTab preserves e2bfe39bf lastLooseSide ordering")
  }

  /// H1 / R2 / R8 guard: dropping an untouched active New Page N with a background page B beside Side page S preserves
  /// both page identities in both pickup orders ([N, B] and [B, N]) with one Undo; dropping an inactive favorite onto
  /// Main preserves the baseline Undo stack (2026-12-07).
  func testGroupedSideDropKeepsFreshNewPageAndFavoriteMainDropKeepsBaselineUndo() throws {
    let a = tab("a"); let b = tab("b"); let s = tab("s"); s.displayInSideView = true
    let fresh = try XCTUnwrap(actions.newPage(openCommandBar: false))
    // Order: N, A, B in Main; S in Side (matches review 9 H1).
    XCTAssertEqual(ws.primaryTabs.map(\.id), [fresh.id, a.id, b.id])
    XCTAssertTrue(fresh.isFreshNewPage)
    actions.setPrimary(fresh, in: ws)
    actions.setSecondary(s, in: ws)
    let closed = RightPanelShown(showing: false, view: .sideWebView)

    // Pickup order 1 (H1): lift N with B selected -> [N, B] beside S. Both N and B survive in Side; 1 Undo restores both.
    effects.panel = RightPanelShown(showing: true, view: .sideWebView)
    effects.isRightPanelHoverPreview = true
    ws.liveState.selection = [fresh, b]
    let undoBefore1 = effects.undoStack.count
    let dragN = TabDragSession(draggingTab: fresh)
    dragN.updateVertical(over: s, fractionY: 0.8)
    dragN.updateHorizontal(fractionX: 0.1)
    TabDropResolver.dropOnList(dragN, actions: actions)
    XCTAssertTrue(fresh.displayInSideView && b.displayInSideView)
    XCTAssertTrue(fresh.workspace === ws && !fresh.liveState.pendingDeletion, "H1 [N, B]: fresh New Page N survives")
    XCTAssertTrue(b.workspace === ws && !b.liveState.pendingDeletion, "H1 [N, B]: companion B survives")
    XCTAssertTrue(ws.tabs.contains { $0 === fresh } && ws.tabs.contains { $0 === b })
    XCTAssertTrue(ws.primaryTab === a)
    XCTAssertTrue(ws.secondaryTab === fresh)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .sideWebView))
    XCTAssertEqual(effects.undoStack.count, undoBefore1 + 1, "H1 [N, B]: one Undo step")
    effects.performUndo()
    XCTAssertEqual(ws.primaryTabs.map(\.id), [fresh.id, a.id, b.id])
    XCTAssertFalse(fresh.displayInSideView || b.displayInSideView)
    XCTAssertTrue(ws.primaryTab === fresh && ws.secondaryTab === s)
    XCTAssertEqual(effects.panel, closed, "H1 [N, B]: Undo closes Side opened from hover preview")

    // Pickup order 2 (opposite order): lift B with N selected -> [B, N] beside S. Both survive; 1 Undo restores both.
    effects.panel = RightPanelShown(showing: true, view: .sideWebView)
    effects.isRightPanelHoverPreview = true
    ws.liveState.selection = [fresh, b]
    let undoBefore2 = effects.undoStack.count
    let dragB = TabDragSession(draggingTab: b)
    dragB.updateVertical(over: s, fractionY: 0.8)
    dragB.updateHorizontal(fractionX: 0.1)
    TabDropResolver.dropOnList(dragB, actions: actions)
    XCTAssertTrue(b.displayInSideView && fresh.displayInSideView)
    XCTAssertTrue(fresh.workspace === ws && !fresh.liveState.pendingDeletion, "H1 [B, N]: fresh New Page N survives")
    XCTAssertTrue(b.workspace === ws && !b.liveState.pendingDeletion, "H1 [B, N]: lifted B survives")
    XCTAssertTrue(ws.primaryTab === a)
    XCTAssertTrue(ws.secondaryTab === fresh)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .sideWebView))
    XCTAssertEqual(effects.undoStack.count, undoBefore2 + 1, "H1 [B, N]: one Undo step")
    effects.performUndo()
    XCTAssertEqual(ws.primaryTabs.map(\.id), [fresh.id, a.id, b.id])
    XCTAssertFalse(fresh.displayInSideView || b.displayInSideView)
    XCTAssertTrue(ws.primaryTab === fresh && ws.secondaryTab === s)
    XCTAssertEqual(effects.panel, closed)
    ws.liveState.selection = []

    // R8: left-only favorite drop onto Main adds no conversion Undo step over an earlier edit.
    let fav = tab("fav")
    let unrelated = tab("unrelated")
    actions.setPrimary(a, in: ws)
    XCTAssertTrue(actions.makeFavorite(fav))
    actions.removeTab(unrelated)
    let undoDepthBefore = effects.undoStack.count
    let favMain = TabDragSession(draggingTab: fav)
    favMain.updateVertical(over: a, fractionY: 0.8)
    favMain.updateHorizontal(fractionX: 0.1)
    XCTAssertEqual(TabDropResolver.dropFavoriteOnList(favMain, in: ws, actions: actions), .unfavorited)
    XCTAssertEqual(effects.undoStack.count, undoDepthBefore, "R8: favorite -> Main drop adds no conversion Undo step")
  }

  /// H5: scoping the provisional hover-preview panel adjustment to an actual Side delivery preserves e2bfe39bf's
  /// inverse-reorder coalescing when Side is toggled open between two Main-only drops, while still closing Side on Undo
  /// of an actual Side delivery (2026-12-07).
  func testMainOnlyInverseDropsWithSideToggleCoalesceUndoWhileSideDeliveryRecordsClosedPanel() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let s = tab("s"); s.displayInSideView = true
    actions.setPrimary(a, in: ws)
    actions.setSecondary(s, in: ws)

    // Drop 1: Main-only reorder B after C while hover preview is up (Side was closed before lift).
    effects.panel = RightPanelShown(showing: true, view: .sideWebView)
    effects.isRightPanelHoverPreview = true
    let drop1 = TabDragSession(draggingTab: b)
    drop1.updateVertical(over: c, fractionY: 0.8)
    drop1.updateHorizontal(fractionX: 0.1)
    TabDropResolver.dropOnList(drop1, actions: actions)
    XCTAssertEqual(ws.primaryTabs.map(\.id), [a.id, c.id, b.id])
    XCTAssertEqual(effects.undoStack.count, 1)

    // Hover closes on finish, then user opens real Side (⌘→): same view `.sideWebView`, real open panel, no Undo.
    effects.isRightPanelHoverPreview = false
    effects.panel = RightPanelShown(showing: true, view: .sideWebView)

    // Drop 2 (within 5s): inverse Main-only reorder B back before C -> removes Drop 1's Undo instead of adding a 2nd.
    let drop2 = TabDragSession(draggingTab: b)
    drop2.updateVertical(over: c, fractionY: 0.2)
    drop2.updateHorizontal(fractionX: 0.1)
    TabDropResolver.dropOnList(drop2, actions: actions)
    XCTAssertEqual(ws.primaryTabs.map(\.id), [a.id, b.id, c.id])
    XCTAssertTrue(effects.undoStack.isEmpty, "H5: inverse Main reorder after opening Side coalesces Drop 1's Undo")

    // Actual Side delivery while hover preview is up DOES record closed panel so Undo closes Side.
    effects.panel = RightPanelShown(showing: true, view: .sideWebView)
    effects.isRightPanelHoverPreview = true
    let toSide = TabDragSession(draggingTab: b)
    toSide.updateVertical(over: s, fractionY: 0.8)
    toSide.updateHorizontal(fractionX: 0.1)
    TabDropResolver.dropOnList(toSide, actions: actions)
    XCTAssertTrue(b.displayInSideView && ws.secondaryTab === b)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .sideWebView))
    XCTAssertEqual(effects.undoStack.count, 1)
    effects.performUndo()
    XCTAssertFalse(b.displayInSideView)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: false, view: .sideWebView),
                   "Side delivery from hover preview records closed panel for Undo")
  }

  /// The only side page dragged to Main while the split screen is up only for the drag (closed before it): Undo puts
  /// the page back in Side and leaves the split screen closed, dropped between rows or on a page's row.
  func testUndoOfSidePageDroppedInMainFromHoverPreviewLeavesTheSplitScreenClosed() {
    let a = tab("a"); let b = tab("b")
    let s = tab("s"); s.displayInSideView = true
    actions.setPrimary(a, in: ws)
    actions.setSecondary(s, in: ws)
    for onPage in [false, true] {
      effects.setSplitScreen(open: true)
      effects.isRightPanelHoverPreview = true
      let drag = TabDragSession(draggingTab: s)
      if onPage {
        _ = TabDropResolver.dropOnPage(b, session: drag, actions: actions)
      } else {
        drag.updateVertical(over: b, fractionY: 0.8)
        drag.updateHorizontal(fractionX: 0.1)
        TabDropResolver.dropOnList(drag, actions: actions)
      }
      XCTAssertFalse(s.displayInSideView, "on a page: \(onPage)")
      // The drag ends: its split screen goes.
      effects.isRightPanelHoverPreview = false
      effects.setSplitScreen(open: false)
      effects.performUndo()
      XCTAssertTrue(s.displayInSideView && ws.secondaryTab === s, "on a page: \(onPage)")
      XCTAssertEqual(effects.panel, RightPanelShown(showing: false, view: .sideWebView), "on a page: \(onPage)")
    }
    // Attached to the main page shown, the closed panel last on another view: the pair is back, and it stays closed.
    actions.attach(s, to: a)
    for onPage in [false, true] {
      let closed = RightPanelShown(showing: false, view: .home)
      effects.restoreRightPanel(closed)
      let drag = TabDragSession(draggingTab: s)
      if onPage {
        _ = TabDropResolver.dropOnPage(b, session: drag, actions: actions)
      } else {
        drag.updateVertical(over: b, fractionY: 0.8)
        drag.updateHorizontal(fractionX: 0.1)
        TabDropResolver.dropOnList(drag, actions: actions)
      }
      XCTAssertFalse(s.displayInSideView, "attached, on a page: \(onPage)")
      XCTAssertEqual(effects.panel, closed, "attached, on a page: \(onPage)")
      effects.performUndo()
      XCTAssertTrue(ws.primaryTab === a && ws.secondaryTab === s && ws.attachedSide(of: a) === s, "attached, on a page: \(onPage)")
      XCTAssertEqual(effects.panel, closed, "attached, on a page: \(onPage)")
    }
  }

  /// Lifting paired Side half P while fresh active New Page N is selected ([P, N]) and dropping level
  /// beside loose Side page T must preserve both P and N (not prune N during pair finalization), keep Side open, and
  /// restore both N in Main and P's pair on M with one Undo (2026-12-07).
  func testDetachedPairedSideHalfWithSelectedFreshNewPagePreservesBothAndUndoRestoresPair() throws {
    let a = tab("a"); let m = tab("m")
    let p = tab("p"); p.displayInSideView = true
    let t = tab("t"); t.displayInSideView = true
    XCTAssertTrue(actions.attach(p, to: m))
    XCTAssertEqual(p.attachedToID, m.id)

    let fresh = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertEqual(ws.primaryTabs.map(\.id), [fresh.id, a.id, m.id])
    XCTAssertTrue(fresh.isFreshNewPage && ws.primaryTab === fresh)
    actions.setSecondary(t, in: ws)

    // Select N only; lifting unselected paired Side half P carries [P, N].
    ws.liveState.selection = [fresh]
    effects.panel = RightPanelShown(showing: true, view: .sideWebView)
    effects.isRightPanelHoverPreview = true
    let undoBefore = effects.undoStack.count
    let drag = TabDragSession(draggingTab: p)
    XCTAssertEqual(drag.roots.map(\.id), [p.id, fresh.id])
    drag.updateVertical(over: t, fractionY: 0.8)
    drag.updateHorizontal(fractionX: 0.1)
    TabDropResolver.dropOnList(drag, actions: actions)

    XCTAssertNil(p.attachedToID, "H1: P detached from M")
    XCTAssertTrue(p.displayInSideView && fresh.displayInSideView)
    XCTAssertTrue(fresh.workspace === ws && !fresh.liveState.pendingDeletion, "H1: fresh New Page N survives")
    XCTAssertTrue(p.workspace === ws && !p.liveState.pendingDeletion, "H1: detached Side page P survives")
    XCTAssertTrue(ws.tabs.contains { $0 === fresh } && ws.tabs.contains { $0 === p })
    XCTAssertTrue(ws.primaryTab === a)
    XCTAssertTrue(ws.secondaryTab === fresh)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: true, view: .sideWebView))
    XCTAssertEqual(effects.undoStack.count, undoBefore + 1, "H1: one Undo step")

    effects.performUndo()
    XCTAssertEqual(ws.primaryTabs.map(\.id), [fresh.id, a.id, m.id])
    XCTAssertFalse(fresh.displayInSideView)
    XCTAssertTrue(p.displayInSideView && p.attachedToID == m.id, "H1: Undo restores P's pair on M")
    XCTAssertTrue(ws.primaryTab === fresh && ws.secondaryTab === t)
    XCTAssertEqual(effects.panel, RightPanelShown(showing: false, view: .sideWebView),
                   "H1: Undo closes Side opened from hover preview")
  }
}

/// Effects whose Undo is the app's own stack, as `AppEffects` registers to it (`UndoStack.push`).
@MainActor
final class UndoStackEffects: ActionEffects {
  let stack = UndoStack()
  private(set) var toasts: [ActionToast] = []
  /// Holds what `askBeforeLeaving` would run after Leave, for a test to run; nil: it runs at once.
  var heldLeaves: [@MainActor () -> Void]?
  /// What pages were asked to let go of, in order.
  var pageCalls: [String] = []
  func closePeekQuietly(of tab: BrowserTab, comesBack: Bool) { pageCalls.append("peek, comes back: \(comesBack)") }
  func unload(_ tab: BrowserTab) { pageCalls.append("unload") }
  func closePopups(ofUnloaded tab: BrowserTab) { pageCalls.append("pop-ups") }
  func present(toast: ActionToast) { toasts.append(toast) }
  func askBeforeLeaving(_ pages: [BrowserTab], _ action: LeaveAction, go: @escaping @MainActor () -> Void) {
    if heldLeaves == nil { go() } else { heldLeaves?.append(go) }
  }
  func forgetUndo(where matches: (UndoScope) -> Bool) { stack.forget(where: matches) }
  var undoChangeCount: Int? { stack.changeCount }
  func registerUndo(title: String, menuName: String?, stack stackUndo: Bool, scope: UndoScope, undo: @escaping @MainActor () -> Void,
                    cleanup: (@MainActor () -> Void)?) {
    stack.push(title: title, menuName: menuName, stackUndo: stackUndo, scope: scope, undo: undo, cleanup: cleanup ?? {})
  }
}
