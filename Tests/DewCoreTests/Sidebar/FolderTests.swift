import XCTest
@testable import DewCore

/// Folders of Main pages (`PageFolder`, `PageDivider`): where they show (`FolderLayout`), their rows
/// (`SidebarRowsBuilder`), what the actions do, keyboard moves, and drags.
@MainActor
final class FolderLayoutTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var effects: RecordingEffects!

  override func setUp() async throws {
    library = Fixture.library()
    ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "folders-\(UUID())")!), effects: effects)
  }

  @discardableResult
  private func tab(_ n: String, parent: BrowserTab? = nil) -> BrowserTab { Fixture.tab("https://\(n).com", title: n, in: ws, parent: parent) }
  private func folder(_ name: String, dividers: [String] = []) -> PageFolder {
    let f = PageFolder(name: name)
    ws.insertFolder(f)
    for d in dividers { f.insertDivider(PageDivider(name: d), at: f.dividers.count) }
    return f
  }
  private func put(_ tab: BrowserTab, in folder: PageFolder?, _ divider: Int? = nil) {
    tab.setMembership(folder.map { FolderMembership(folderID: $0.id, dividerID: divider.map { folder!.dividers[$0].id }) })
  }
  private var order: [String] { ws.tabs.map { $0.title ?? "" } }
  /// The Main section as it shows: "[F]" a folder, "-D" a divider, "a" a page.
  private var shown: [String] {
    FolderLayout.entries(of: ws).flatMap { entry -> [String] in
      switch entry {
      case .page(let family): return family.tabs.map { $0.title ?? "" }
      case .folder(let folder, let sections):
        return ["[\(folder.name)]"] + sections.flatMap { s in (s.divider.map { ["-\($0.name)"] } ?? []) + s.families.flatMap { $0.tabs.map { $0.title ?? "" } } }
      }
    }
  }

  // MARK: Where things show

  func testFolderShowsWhereItsFirstPageIsWithAllItsPagesAndNormalizeGathersThem() {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d")
    let f = folder("F")
    put(b, in: f); put(d, in: f)
    XCTAssertEqual(shown, ["a", "[F]", "b", "d", "c"])
    FolderLayout.normalize(ws)
    XCTAssertEqual(order, ["a", "b", "d", "c"])
    XCTAssertEqual(f.anchor, FolderAnchor(before: c.id, after: a.id))
  }

  func testDividersFollowTheFoldersOwnPagesInTheirOrder() {
    let x = tab("x"); let y = tab("y"); let z = tab("z")
    let f = folder("F", dividers: ["D1", "D2"])
    put(x, in: f, 1); put(y, in: f); put(z, in: f, 0)
    XCTAssertEqual(shown, ["[F]", "y", "-D1", "z", "-D2", "x"])
    FolderLayout.normalize(ws)
    XCTAssertEqual(order, ["y", "z", "x"])
  }

  func testSubpagesFollowTheirPageAndTakeItsFolder() {
    let a = tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b)
    let f = folder("F")
    put(b, in: f)
    XCTAssertEqual(b1.membership, b.membership, "a subpage is in its page's folder")
    let c = tab("c")
    c.parent = b
    XCTAssertEqual(c.membership?.folderID, f.id, "made a subpage: it takes the folder")
    XCTAssertEqual(shown, ["a", "[F]", "b", "b1", "c"])
  }

  func testOnlyMainPagesOfTheWorkspaceShowInFolders() {
    let a = tab("a"); let s = tab("s")
    let f = folder("F")
    put(a, in: f); put(s, in: f)
    s.displayInSideView = true
    XCTAssertEqual(FolderLayout.membership(of: a)?.folderID, f.id)
    XCTAssertNil(FolderLayout.membership(of: s), "a split screen page isn't in folders")
    XCTAssertEqual(s.folderID, f.id, "…but keeps its folder for when it's back")
    let other = PageFolder(name: "Elsewhere")
    a.setMembership(FolderMembership(folderID: other.id))
    XCTAssertNil(FolderLayout.membership(of: a), "a folder the workspace doesn't have")
    put(a, in: f)
    a.setMembership(FolderMembership(folderID: f.id, dividerID: UUID()))
    XCTAssertEqual(FolderLayout.membership(of: a), FolderMembership(folderID: f.id), "an unknown divider: the folder's own pages")
  }

  func testEmptyFolderShowsAtItsAnchor() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F")
    put(b, in: f)
    FolderLayout.normalize(ws)
    ws.removeFromTabs(b)
    XCTAssertEqual(shown, ["a", "[F]", "c"], "emptied, it stays where it was")
    ws.removeFromTabs(c)
    XCTAssertEqual(shown, ["a", "[F]"], "the page under it gone: after the one above")
    _ = a
  }

  func testShownOrderLeavesOutClosedPagesButTheShownOne() {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d")
    let f = folder("F", dividers: ["D"])
    put(b, in: f); put(c, in: f, 0)
    FolderLayout.normalize(ws)
    f.dividers[0].isCollapsed = true
    XCTAssertEqual(FolderLayout.shownOrder(of: ws).map(\.title), ["a", "b", "d"])
    f.isCollapsed = true
    XCTAssertEqual(FolderLayout.shownOrder(of: ws, keeping: c).map(\.title), ["a", "c", "d"])
    XCTAssertEqual(FolderLayout.shownOrder(of: ws, hidden: false).map(\.title), ["a", "b", "c", "d"])
    _ = (a, d)
  }

  // MARK: Rows

  func testRowsShowTheFolderRowThenItsCard() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F", dividers: ["D"])
    put(b, in: f); put(c, in: f, 0)
    let rows = SidebarRowsBuilder.rows(for: ws, drag: nil)
    XCTAssertEqual(rows.map(\.debugID), [
      "tab.\(a.id.uuidString).main", "folder.\(f.id.uuidString)", "tab.\(b.id.uuidString).main",
      "divider.\(f.dividers[0].id.uuidString)", "tab.\(c.id.uuidString).main", "create.main",
    ])
    XCTAssertNil(rows[0].card)
    XCTAssertNil(rows[1].card, "the folder row isn't on the card")
    XCTAssertEqual(rows[2].card, .init(top: true, bottom: false))
    XCTAssertEqual(rows[3].card, .init(top: false, bottom: false))
    XCTAssertEqual(rows[4].card, .init(top: false, bottom: true))
  }

  func testClosedFolderShowsItsRowOnlyAndTheShownPagePeeksOut() {
    tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F")
    put(b, in: f); put(c, in: f)
    f.isCollapsed = true
    var rows = SidebarRowsBuilder.rows(for: ws, drag: nil)
    XCTAssertFalse(rows.contains { $0.tab === b || $0.tab === c })
    ws.primaryTab = c
    rows = SidebarRowsBuilder.rows(for: ws, drag: nil)
    let peek = try? XCTUnwrap(rows.first { $0.tab === c })
    XCTAssertEqual(peek?.card, .init(top: true, bottom: true), "the shown page peeks out on the card (Arc)")
    XCTAssertFalse(rows.contains { $0.tab === b })
  }

  func testEmptyOpenFolderShowsItsDropArea() {
    tab("a")
    let f = folder("F")
    let rows = SidebarRowsBuilder.rows(for: ws, drag: nil)
    XCTAssertTrue(rows.contains { $0.debugID == "folderEmpty.\(f.id.uuidString)" })
    f.isCollapsed = true
    XCTAssertFalse(SidebarRowsBuilder.rows(for: ws, drag: nil).contains { $0.debugID.hasPrefix("folderEmpty") })
  }

  func testWorkspaceWithOnlyAFolderShowsItAndNewPage() {
    let f = folder("F")
    let rows = SidebarRowsBuilder.rows(for: ws, drag: nil)
    XCTAssertEqual(rows.map(\.debugID), ["folder.\(f.id.uuidString)", "folderEmpty.\(f.id.uuidString)", "create.main"])
  }

  // MARK: Actions

  func testGroupMakesAFolderWhereTheFirstPageIsWithThePagesInOrder() throws {
    let a = tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b); let c = tab("c"); let d = tab("d")
    guard case .folder(let f)? = actions.group([d, b]) else { return XCTFail("a folder") }
    XCTAssertEqual(f.name, PageFolder.defaultName)
    XCTAssertEqual(shown, ["a", "[\(f.name)]", "b", "b1", "d", "c"])
    XCTAssertEqual(order, ["a", "b", "b1", "d", "c"])
    XCTAssertEqual(b1.folderID, f.id)
    _ = (a, c)
  }

  func testGroupingPagesOfOneFolderMakesADividerThere() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F")
    put(a, in: f); put(b, in: f); put(c, in: f)
    guard case .divider(let d)? = actions.group([a, c]) else { return XCTFail("a divider") }
    d.name = "D"
    XCTAssertEqual(f.dividers, [d])
    XCTAssertEqual(shown, ["[F]", "b", "-D", "a", "c"], "the pages not picked stay above it")
  }

  func testNewDividerAboveSplitsThePagesSection() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F", dividers: ["Old"])
    put(a, in: f); put(b, in: f); put(c, in: f)
    let d = try? XCTUnwrap(actions.createDivider(above: b))
    d?.name = "New"
    XCTAssertEqual(shown, ["[F]", "a", "-New", "b", "c", "-Old"])
    XCTAssertEqual(f.dividers.map(\.name), ["New", "Old"])
  }

  func testNewDividerOnAFolderGoesAtItsEndAndOpensIt() {
    let a = tab("a")
    let f = folder("F")
    put(a, in: f)
    f.isCollapsed = true
    let d = actions.createDivider(in: f)
    d.name = "D"
    XCTAssertFalse(f.isCollapsed)
    XCTAssertEqual(shown, ["[F]", "a", "-D"])
  }

  func testRemovingAFolderKeepsItsPagesInPlaceAndUndoBringsItBack() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F", dividers: ["D"])
    put(b, in: f); put(c, in: f, 0)
    FolderLayout.normalize(ws)
    actions.removeFolder(f)
    XCTAssertTrue(ws.folders.isEmpty)
    XCTAssertEqual(shown, ["a", "b", "c"])
    XCTAssertNil(b.folderID)
    XCTAssertEqual(effects.toasts.last?.title, "Folder removed")
    effects.performUndo()
    XCTAssertEqual(ws.folders, [f])
    XCTAssertEqual(shown, ["a", "[F]", "b", "-D", "c"])
    _ = a
  }

  func testRemovingADividerPutsItsPagesInTheSectionAboveAndUndoes() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F", dividers: ["D1", "D2"])
    put(a, in: f); put(b, in: f, 0); put(c, in: f, 1)
    let d2 = f.dividers[1]
    actions.removeDivider(d2)
    XCTAssertEqual(shown, ["[F]", "a", "-D1", "b", "c"])
    actions.removeDivider(f.dividers[0])
    XCTAssertEqual(shown, ["[F]", "a", "b", "c"])
    effects.performUndo()
    XCTAssertEqual(shown, ["[F]", "a", "-D1", "b", "c"])
    effects.performUndo()
    XCTAssertEqual(shown, ["[F]", "a", "-D1", "b", "-D2", "c"])
  }

  func testMarkingAFolderAsDoneAsksFirstThenClosesItsPagesWithOneUndo() throws {
    let a = tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b); let c = tab("c"); let d = tab("d")
    let f = folder("F", dividers: ["D"])
    put(b, in: f); put(c, in: f, 0)
    FolderLayout.normalize(ws)
    actions.requestMarkFolderAsDone(f)
    let ask = try XCTUnwrap(effects.confirmations.last, "it asks first (2026-10-24)")
    XCTAssertEqual(ask.title, "Mark 3 pages as done?")
    XCTAssertEqual(order, ["a", "b", "b1", "c", "d"], "nothing closes before the answer")
    try XCTUnwrap(ask.buttons.first { $0.style == .main }).action()
    XCTAssertEqual(order, ["a", "d"])
    XCTAssertTrue(ws.folders.isEmpty)
    XCTAssertEqual(effects.toasts.last?.title, "Marked as done")
    effects.performUndo()
    XCTAssertEqual(ws.folders, [f])
    XCTAssertEqual(shown, ["a", "[F]", "b", "b1", "-D", "c", "d"])
    _ = (b1, d)
  }

  func testMarkingAFolderAsDoneKeepsLockedPagesAndTheFolder() throws {
    let a = tab("a"); let b = tab("b")
    let f = folder("F")
    put(a, in: f); put(b, in: f)
    b.locked = true
    actions.markFolderAsDone(f)
    XCTAssertEqual(ws.folders, [f])
    XCTAssertEqual(shown, ["[F]", "b"])
    _ = a
  }

  func testAnEmptyFolderGoesWithoutAsking() {
    let f = folder("F")
    actions.requestMarkFolderAsDone(f)
    XCTAssertTrue(effects.confirmations.isEmpty)
    XCTAssertTrue(ws.folders.isEmpty)
  }

  func testMovingPagesIntoAFolderAndOutOfIt() {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let s = tab("s")
    s.displayInSideView = true
    let f = folder("F", dividers: ["D"])
    put(a, in: f); put(b, in: f, 0)
    FolderLayout.normalize(ws)
    actions.move([s, c], into: f)
    XCTAssertFalse(s.displayInSideView, "a split screen page comes to Main")
    XCTAssertEqual(shown, ["[F]", "a", "c", "s", "-D", "b"], "at the end of the folder's own pages, as they showed")
    actions.takeOutOfFolder([a, c])
    XCTAssertEqual(shown, ["[F]", "s", "-D", "b", "a", "c"], "right under the folder, in order")
  }

  func testRenamingAFolderToNothingGivesItsNameBack() {
    let f = folder("F")
    actions.renameFolder(f, as: "  ")
    XCTAssertEqual(f.name, PageFolder.defaultName)
    let d = actions.createDivider(in: f)
    actions.renameDivider(d, as: "  Reading ")
    XCTAssertEqual(d.name, "Reading")
  }

  func testNewFolderGoesAfterTheLastMainPage() {
    tab("a")
    let f = actions.createFolder(in: ws)!
    tab("b")
    XCTAssertEqual(shown, ["a", "[\(f.name)]", "b"], "pages added at the end show under it")
  }

  func testNewPageInAFolderGoesAtTheEndOfItsSectionAndShows() throws {
    let a = tab("a"); tab("b")
    let f = folder("F", dividers: ["D"])
    put(a, in: f)
    f.isCollapsed = true
    let page = try XCTUnwrap(actions.newPage(in: f, openCommandBar: false))
    page.title = "new"
    XCTAssertFalse(f.isCollapsed)
    XCTAssertTrue(ws.primaryTab === page)
    XCTAssertEqual(shown, ["[F]", "a", "new", "-D", "b"])
  }

  // MARK: Pages created, indented, navigated, selected

  func testAPageOpenedUnderAPageInAFolderGoesInIt() throws {
    let a = tab("a"); let b = tab("b")
    let f = folder("F")
    put(a, in: f)
    ws.primaryTab = a
    let opened = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://n.com")!, title: "n"))
    XCTAssertEqual(opened.folderID, f.id)
    XCTAssertEqual(shown, ["[F]", "a", "n", "b"])
    let last = try XCTUnwrap(actions.createTab(in: ws, url: BrowserTab.newPageURL, createLastTab: true, title: "last"))
    XCTAssertNil(last.folderID, "New Page at the end is outside folders")
  }

  func testNoIndentAcrossAFoldersEdge() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F")
    put(b, in: f)
    FolderLayout.normalize(ws)
    XCTAssertNil(SubtabUseCase.attachmentParent(for: b), "the folder's first page")
    XCTAssertNil(SubtabUseCase.attachmentParent(for: c), "the page under the folder")
    put(c, in: f)
    XCTAssertTrue(SubtabUseCase.attachmentParent(for: c) === b)
    _ = a
  }

  func testArrowKeysSkipAClosedFolderButItsShownPage() {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d")
    let f = folder("F")
    put(b, in: f); put(c, in: f)
    FolderLayout.normalize(ws)
    f.isCollapsed = true
    actions.setPrimary(a, in: ws)
    actions.goToNextTab(in: ws)
    XCTAssertTrue(ws.primaryTab === d)
    actions.goToPreviousTab(in: ws)
    XCTAssertTrue(ws.primaryTab === a)
  }

  func testShiftClickSelectsTheShownRange() {
    let a = tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b); let c = tab("c"); let d = tab("d")
    let f = folder("F")
    put(d, in: f)
    FolderLayout.normalize(ws)
    actions.toggleSelection(a)
    actions.extendSelection(to: b)
    XCTAssertEqual(ws.liveState.selection.map(\.title), ["a", "b", "b1"])
    actions.clearSelection(in: ws)
    actions.toggleSelection(d)
    actions.extendSelection(to: c)
    XCTAssertEqual(Set(ws.liveState.selection.map(\.title)), ["d", "c"], "as shown: the folder above the page under it")
    _ = b1
  }

  // MARK: Keyboard moves

  func testMovingUpAndDownGoesInAndOutOfFoldersAndDividers() {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d")
    let f = folder("F", dividers: ["D"])
    put(b, in: f); put(c, in: f, 0)
    FolderLayout.normalize(ws)
    actions.moveTabUp(d)
    XCTAssertEqual(shown, ["a", "[F]", "b", "-D", "c", "d"], "the page under the folder goes in, at its end")
    actions.moveTabUp(d)
    XCTAssertEqual(shown, ["a", "[F]", "b", "-D", "d", "c"])
    actions.moveTabUp(d)
    XCTAssertEqual(shown, ["a", "[F]", "b", "d", "-D", "c"], "out of the divider, into the section above")
    actions.moveTabUp(d)
    actions.moveTabUp(d)
    XCTAssertEqual(shown, ["a", "d", "[F]", "b", "-D", "c"], "out of the folder, above it")
    actions.moveTabDown(d)
    XCTAssertEqual(shown, ["a", "[F]", "d", "b", "-D", "c"], "into the folder's top")
    _ = a
  }

  func testMovingPastAClosedFolderJumpsOverIt() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F")
    put(b, in: f)
    FolderLayout.normalize(ws)
    f.isCollapsed = true
    actions.moveTabDown(a)
    XCTAssertEqual(shown, ["[F]", "b", "a", "c"])
    XCTAssertNil(a.folderID)
    actions.moveTabUp(a)
    XCTAssertEqual(shown, ["a", "[F]", "b", "c"])
    _ = c
  }

  // MARK: Drags

  func testPickingUpAPageKeepsItInItsFolder() {
    tab("a"); let b = tab("b"); tab("c")
    let f = folder("F")
    put(b, in: f)
    FolderLayout.normalize(ws)
    let s = TabDragSession(draggingTab: b)
    XCTAssertEqual(s.draggedPosition?.membership?.folderID, f.id, "nothing jumps at pick-up")
    let rows = SidebarRowsBuilder.rows(for: ws, drag: s)
    XCTAssertNotNil(rows.first { $0.tab === b }?.card, "shown on the folder's card")
  }

  func testDroppingNextToAPageTakesItsSection() {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d")
    let f = folder("F")
    put(b, in: f); put(c, in: f)
    FolderLayout.normalize(ws)
    var s = TabDragSession(draggingTab: d)
    s.updateVertical(over: c, fractionY: 0.8)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown, ["a", "[F]", "b", "c", "d"], "below the folder's last page: in it")
    s = TabDragSession(draggingTab: a)
    s.updateVertical(over: b, fractionY: 0.2)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown, ["[F]", "a", "b", "c", "d"], "above its first page: in it")
    s = TabDragSession(draggingTab: d)
    s.updateVertical(over: b, fractionY: 0.2)
    s.updateHorizontal(fractionX: 0.9)
    XCTAssertEqual(s.draggedIsSubTab, true)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertTrue(d.parent === a, "indented: a subpage of the page above, in the folder")
    XCTAssertEqual(d.folderID, f.id)
  }

  func testAFoldersRowIsAboveItThenItsTop() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F")
    put(b, in: f)
    FolderLayout.normalize(ws)
    let s = TabDragSession(draggingTab: c)
    s.updateOverFolder(f, fractionY: 0.2)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: b, above: true, membership: nil))
    s.updateOverFolder(f, fractionY: 0.8)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: b, above: true, membership: FolderMembership(folderID: f.id)))
    let rows = SidebarRowsBuilder.rows(for: ws, drag: s).filter { !$0.debugID.hasPrefix("header") }
    XCTAssertEqual(rows.map(\.debugID).prefix(4), ["tab.\(a.id.uuidString).main", "folder.\(f.id.uuidString)",
                                                    "tab.\(c.id.uuidString).main", "tab.\(b.id.uuidString).main"])
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown, ["a", "[F]", "c", "b"])
  }

  func testAClosedOrEmptyFolderIsOneTargetAndTakesThePages() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F")
    put(a, in: f)
    f.isCollapsed = true
    let s = TabDragSession(draggingTab: c)
    XCTAssertTrue(s.updateOverFolder(f, fractionY: 0.8))
    XCTAssertEqual(s.hoveredTarget, .folder(f.id))
    XCTAssertNil(s.draggedPosition, "one target at a time")
    TabDropResolver.dropIntoFolder(f, session: s, actions: actions)
    XCTAssertEqual(c.folderID, f.id)
    XCTAssertEqual(FolderLayout.shownOrder(of: ws, hidden: false).map(\.title), ["a", "c", "b"])
    XCTAssertTrue(f.isCollapsed, "it stays closed")
  }

  func testADividersRowEndsTheSectionAboveThenStartsItsOwn() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F", dividers: ["D"])
    put(a, in: f); put(b, in: f, 0)
    FolderLayout.normalize(ws)
    let d = f.dividers[0]
    let s = TabDragSession(draggingTab: c)
    s.updateOverDivider(d, fractionY: 0.2)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: b, above: true, membership: FolderMembership(folderID: f.id)))
    s.updateOverDivider(d, fractionY: 0.8)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: b, above: true, membership: FolderMembership(folderID: f.id, dividerID: d.id)))
    s.updateHorizontal(fractionX: 0.9)
    XCTAssertEqual(s.draggedIsSubTab, false, "no indent at the top of a divider's section")
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown, ["[F]", "a", "-D", "c", "b"])
  }
}
