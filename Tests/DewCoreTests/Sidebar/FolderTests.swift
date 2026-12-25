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
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("folders-"))!), effects: effects)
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
  /// The Main section as it shows: "[F]" a folder, "-D(b c)" a divider with its pages, "a" a page (loose in a folder
  /// after its row).
  private var shown: [String] { shown(ws) }
  private func shown(_ ws: Workspace) -> [String] {
    FolderLayout.entries(of: ws).flatMap { entry -> [String] in
      switch entry {
      case .page(let family): return family.tabs.map { $0.title ?? "" }
      case .folder(let folder, let sections):
        return ["[\(folder.name)]"] + sections.flatMap { s -> [String] in
          let pages = s.families.flatMap { $0.tabs.map { $0.title ?? "" } }
          return s.divider.map { ["-\($0.name)(\(pages.joined(separator: " ")))"] } ?? pages
        }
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

  func testADividerShowsWhereItsFirstPageIsWithAllItsPages() {
    // A divider is a box, not a heading; the folder's other pages sit around it.
    let x = tab("x"); let y = tab("y"); let z = tab("z"); let w = tab("w")
    let f = folder("F", dividers: ["D1", "D2"])
    put(x, in: f, 1); put(y, in: f); put(z, in: f, 0); put(w, in: f, 1)
    XCTAssertEqual(shown, ["[F]", "-D2(x w)", "y", "-D1(z)"])
    FolderLayout.normalize(ws)
    XCTAssertEqual(order, ["x", "w", "y", "z"])
    XCTAssertEqual(f.dividers.map(\.name), ["D2", "D1"], "in the order they show")
  }

  func testAnEmptyDividerShowsAtItsAnchor() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F", dividers: ["D"])
    put(a, in: f); put(b, in: f, 0); put(c, in: f)
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown, ["[F]", "a", "-D(b)", "c"])
    ws.removeFromTabs(b)
    XCTAssertEqual(shown, ["[F]", "a", "-D()", "c"], "emptied, it stays where it was, between its neighbors")
    ws.removeFromTabs(c)
    XCTAssertEqual(shown, ["[F]", "a", "-D()"], "the page under it gone: after the one above")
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
    XCTAssertEqual(FolderLayout.membership(of: a), FolderMembership(folderID: f.id), "an unknown divider: loose in the folder")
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
      "actions", "create.main",
      "tab.\(a.id.uuidString).main", "folder.\(f.id.uuidString)", "tab.\(b.id.uuidString).main",
      "divider.\(f.dividers[0].id.uuidString)", "tab.\(c.id.uuidString).main",
    ])
    XCTAssertNil(rows[2].card)
    XCTAssertNil(rows[3].card, "the folder row isn't on the card")
    XCTAssertEqual(rows[4].card, .init(top: true, bottom: false))
    XCTAssertEqual(rows[5].card, .init(top: false, bottom: false, inDivider: true, dividerStart: true), "the divider's box starts")
    XCTAssertEqual(rows[6].card, .init(top: false, bottom: true, inDivider: true, dividerEnd: true), "and ends")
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
    XCTAssertEqual(peek?.card, .init(top: true, bottom: true, tinted: false),
                   "the shown page peeks out, indented, without the card's tint")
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
    XCTAssertEqual(rows.map(\.debugID), ["actions", "create.main", "folder.\(f.id.uuidString)", "folderEmpty.\(f.id.uuidString)"])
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

  /// A page held on the middle of another Main page's row makes a folder: at the drop a folder of the two where that
  /// page was, for its rename; several pages too, a side page among them coming to Main; a page in a folder doesn't hold
  /// (folders don't nest). One Undo each, the folder made going with it.
  func testPagesDroppedOnAPagesRowMakeAFolderThereOrJoinItsFolder() throws {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d"); let e = tab("e")
    let s = tab("s")
    s.displayInSideView = true
    let anyPage: (BrowserTab, BrowserTab) -> Bool = { _, _ in true }
    let t0 = Date()
    let drag = TabDragSession(draggingTab: d)
    XCTAssertTrue(drag.updateAttach(over: b, fractionY: 0.5, now: t0, allowed: anyPage).holding)
    XCTAssertNil(drag.attachTarget, "passing over lights nothing yet")
    XCTAssertTrue(drag.updateAttach(over: b, fractionY: 0.5, now: t0 + TabDragSession.attachDwell + 0.01, allowed: anyPage).attaching)
    guard case .madeFolder(let id) = TabDropResolver.dropOnList(drag, actions: actions) else { return XCTFail("a folder made") }
    let f = try XCTUnwrap(ws.folder(withID: id))
    XCTAssertEqual(shown, ["a", "[\(f.name)]", "b", "d", "c", "e"], "where b was, b then d")
    let later = try XCTUnwrap(actions.createFolder(in: ws), "an empty folder made since (no Undo step of its own)")
    effects.performUndo()
    XCTAssertEqual(ws.folders.map(\.id), [later.id], "the folder made goes with its Undo; the one made since stays")
    ws.removeFolder(later)
    XCTAssertEqual(shown, ["a", "b", "c", "d", "e"])

    // Several pages, a side page among them: they hold too, all go in, the side page to Main.
    ws.liveState.selection = [s, e]
    let several = TabDragSession(draggingTab: s)
    XCTAssertTrue(several.updateAttach(over: c, fractionY: 0.5, now: t0, allowed: anyPage).holding, "several pages hold too")
    _ = several.updateAttach(over: c, fractionY: 0.5, now: t0 + TabDragSession.attachDwell + 0.01, allowed: anyPage)
    guard case .madeFolder(let id2) = TabDropResolver.dropOnList(several, actions: actions) else { return XCTFail("a folder of all") }
    XCTAssertEqual([c, s, e].map(\.folderID), [id2, id2, id2])
    XCTAssertFalse(s.displayInSideView, "the side page came to Main")
    XCTAssertEqual(shown.prefix(4), ["a", "b", "[\(PageFolder.defaultName)]", "c"], "the folder where c was, c first")
    effects.performUndo()
    XCTAssertTrue(ws.folders.isEmpty && s.displayInSideView, "one Undo: no folder, s back in Side")

    // Onto a page in a folder: no hold and no folder shown (folders don't nest): its row places the page as between any
    // two pages, and the drop goes where the slot shows.
    let h = folder("H")
    put(b, in: h)
    put(c, in: h)
    let inFolder = TabDragSession(draggingTab: a)
    _ = inFolder.updateVertical(over: b, fractionY: 0.75)
    let slot = inFolder.draggedPosition
    XCTAssertFalse(inFolder.updateAttach(over: b, fractionY: 0.5, now: t0, allowed: anyPage).holding, "no hold in a folder")
    XCTAssertFalse(inFolder.updateAttach(over: b, fractionY: 0.5, now: t0 + TabDragSession.attachDwell + 0.01, allowed: anyPage).attaching)
    XCTAssertNil(inFolder.attachTarget, "b's row never lights")
    XCTAssertTrue(inFolder.showsSlot, "the slot still shows")
    XCTAssertEqual(inFolder.draggedPosition, slot)

    // A page whose folder id no longer resolves (its folder removed on another Mac) shows loose and holds as one: the
    // drop makes a folder of it and the dragged page.
    e.setMembership(FolderMembership(folderID: UUID()))
    let dangling = TabDragSession(draggingTab: a)
    _ = dangling.updateAttach(over: e, fractionY: 0.5, now: t0, allowed: anyPage)
    XCTAssertTrue(dangling.updateAttach(over: e, fractionY: 0.5, now: t0 + TabDragSession.attachDwell + 0.01, allowed: anyPage).attaching,
                  "a dangling folder id holds like a loose page")
    guard case .madeFolder(let id3) = TabDropResolver.dropOnList(dangling, actions: actions) else { return XCTFail("a folder of e and a") }
    XCTAssertEqual([e, a].map { FolderLayout.folder(of: $0)?.id }, [id3, id3])
    _ = d
  }

  /// Held on a row, a page's or a folder's, the dragged page's slot keeps its place but isn't drawn: only the held row
  /// shows where the pages go.
  func testAHeldRowHidesTheDraggedPagesSlotButKeepsItsPlace() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F")
    put(c, in: f)
    FolderLayout.normalize(ws)
    let anyPage: (BrowserTab, BrowserTab) -> Bool = { _, _ in true }
    let t0 = Date(), lit = t0 + TabDragSession.attachDwell + 0.01
    let drag = TabDragSession(draggingTab: b)
    _ = drag.updateVertical(over: a, fractionY: 0.2)
    let slot = drag.draggedPosition
    XCTAssertNotNil(slot)
    XCTAssertTrue(drag.showsSlot, "a slot, drawn")
    _ = drag.updateAttach(over: a, fractionY: 0.5, now: t0, allowed: anyPage)
    XCTAssertTrue(drag.showsSlot, "not lit yet: the slot still shows")
    _ = drag.updateAttach(over: a, fractionY: 0.5, now: lit, allowed: anyPage)
    XCTAssertTrue(drag.holdsRow)
    XCTAssertEqual(drag.draggedPosition, slot, "its place kept: nothing moves under the pointer")
    XCTAssertFalse(drag.showsSlot, "a page's row lit: no slot drawn")
    // Onto the folder's row, held there: the same.
    XCTAssertFalse(drag.updateFolderHold(over: f, fractionY: 0.5, now: lit).attaching, "another row: its own hold")
    XCTAssertFalse(drag.holdsRow, "off a's row")
    XCTAssertTrue(drag.showsSlot)
    XCTAssertTrue(drag.updateFolderHold(over: f, fractionY: 0.5, now: lit + TabDragSession.attachDwell).attaching)
    XCTAssertEqual(drag.draggedPosition, slot)
    XCTAssertFalse(drag.showsSlot, "a folder's row lit: no slot drawn")
    drag.clearAttach()
    XCTAssertTrue(drag.showsSlot, "off the row: the slot again")
  }

  /// A page held on a folder's row (its middle, as long as on a page's row, lit the same way), open or closed, with
  /// pages or without, lights that row; let go, it goes in at the folder's end, one Undo. The row's top and bottom don't
  /// hold (a closed one's place the page above and below it), nor does a folder dragged by its row; its own pages'
  /// folder does; what placing by the row clears meanwhile doesn't restart the hold.
  func testAPageHeldOnAFoldersRowLightsItAndGoesInAtItsEnd() throws {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d"); let e = tab("e")
    let open = folder("O")
    put(b, in: open); put(c, in: open)
    let closed = folder("C")
    put(d, in: closed)
    FolderLayout.normalize(ws)
    closed.isCollapsed = true
    XCTAssertEqual(shown, ["a", "[O]", "b", "c", "[C]", "d", "e"])
    let t0 = Date(), lit = t0 + TabDragSession.attachDwell + 0.01

    // The open folder's row: lit once held, and a goes in after c, its last page.
    let s = TabDragSession(draggingTab: a)
    XCTAssertTrue(s.updateFolderHold(over: open, fractionY: 0.5, now: t0).holding)
    XCTAssertNil(s.folderTarget, "passing over lights nothing yet")
    XCTAssertTrue(s.updateFolderHold(over: open, fractionY: 0.5, now: lit).attaching)
    XCTAssertTrue(s.folderTarget === open)
    XCTAssertEqual(TabDropResolver.dropOnList(s, actions: actions), .reordered)
    XCTAssertEqual(shown, ["[O]", "b", "c", "a", "[C]", "d", "e"], "at its end")
    effects.performUndo()
    XCTAssertEqual(shown, ["a", "[O]", "b", "c", "[C]", "d", "e"], "one Undo")

    // The closed folder's row: its top and bottom never hold; its middle does, and e goes in after d, the folder closed.
    let t = TabDragSession(draggingTab: e)
    XCTAssertFalse(t.updateFolderHold(over: closed, fractionY: 0.2, now: t0).holding, "its top")
    XCTAssertFalse(t.updateFolderHold(over: closed, fractionY: 0.8, now: lit).holding, "its bottom")
    _ = t.updateFolderHold(over: closed, fractionY: 0.5, now: t0)
    // Placing by the row meanwhile (a target it leaves) doesn't restart the hold.
    _ = t.placeWhileHolding(closed) { t.leaveTargets(); return false }
    XCTAssertTrue(t.updateFolderHold(over: closed, fractionY: 0.5, now: lit).attaching, "still held since t0")
    TabDropResolver.dropOnList(t, actions: actions)
    XCTAssertEqual(FolderLayout.pages(in: closed), [d, e], "in it, at its end")
    XCTAssertTrue(closed.isCollapsed, "it stays closed")

    // A closed folder without pages: lit the same, and it takes the page.
    let bare = folder("E")
    FolderLayout.normalize(ws)
    bare.isCollapsed = true
    let u = TabDragSession(draggingTab: a)
    _ = u.updateFolderHold(over: bare, fractionY: 0.5, now: t0)
    XCTAssertTrue(u.updateFolderHold(over: bare, fractionY: 0.5, now: lit).attaching)
    TabDropResolver.dropOnList(u, actions: actions)
    XCTAssertEqual(FolderLayout.pages(in: bare), [a])

    // A folder dragged by its row never holds.
    let byRow = TabDragSession(draggingFolder: closed)
    XCTAssertFalse(byRow.updateFolderHold(over: open, fractionY: 0.5, now: t0).holding)

    // Its own folder's row holds as any folder's (a drag doesn't make people remember where it started): d to the closed
    // folder's end, the folder still closed.
    XCTAssertEqual(FolderLayout.pages(in: closed), [d, e])
    let own = TabDragSession(draggingTab: d)
    _ = own.updateFolderHold(over: closed, fractionY: 0.5, now: t0)
    XCTAssertTrue(own.updateFolderHold(over: closed, fractionY: 0.5, now: lit).attaching, "d's own folder lights")
    XCTAssertTrue(own.folderTarget === closed)
    TabDropResolver.dropOnList(own, actions: actions)
    XCTAssertEqual(FolderLayout.pages(in: closed), [e, d], "d at its end")
    XCTAssertTrue(closed.isCollapsed)
    // Some pages in it, some not: the same, all at its end.
    ws.liveState.selection = [b, d]
    let some = TabDragSession(draggingTab: b)
    _ = some.updateFolderHold(over: open, fractionY: 0.5, now: t0)
    XCTAssertTrue(some.updateFolderHold(over: open, fractionY: 0.5, now: lit).attaching, "b's own folder, d from another")
    TabDropResolver.dropOnList(some, actions: actions)
    XCTAssertEqual(FolderLayout.pages(in: open), [c, b, d], "both at its end")
    XCTAssertEqual(FolderLayout.pages(in: closed), [e])
  }

  /// In a folder's left indent no hold starts, so a page held left out of its folder stays
  /// out, over the folder's next page's middle or another folder's row; right of the indent rows hold again.
  func testAPageHeldLeftInAFoldersIndentStartsNoHoldAndStaysOut() {
    let a = tab("a"); let m = tab("m"); let b = tab("b"); let c = tab("c")
    let f = folder("F")
    put(a, in: f); put(m, in: f); put(b, in: f)
    let g = folder("G")
    put(c, in: g)
    FolderLayout.normalize(ws)
    g.isCollapsed = true
    let anyPage: (BrowserTab, BrowserTab) -> Bool = { _, _ in true }
    let t0 = Date(), lit = t0 + TabDragSession.attachDwell + 0.01
    let s = TabDragSession(draggingTab: m)
    _ = s.updateVertical(over: b, fractionY: 0.8)
    _ = s.updateFolderExit(left: true)
    let outside = s.draggedPosition
    XCTAssertTrue(s.leavesFolder, "out of F, right after it")
    _ = s.updateAttach(over: b, fractionY: 0.5, now: t0, allowed: anyPage)
    _ = s.updateAttach(over: b, fractionY: 0.5, now: lit, allowed: anyPage)
    XCTAssertNil(s.attachTarget, "held on b's middle in the indent: no hold")
    XCTAssertEqual(s.draggedPosition, outside, "still out, right after the folder")
    XCTAssertTrue(s.showsSlot)
    _ = s.updateFolderHold(over: g, fractionY: 0.5, now: t0)
    XCTAssertFalse(s.updateFolderHold(over: g, fractionY: 0.5, now: lit).holding, "nor on a folder's row")
    XCTAssertFalse(s.updateFolderHold(over: f, fractionY: 0.5, now: lit).holding, "nor on its own folder's")
    XCTAssertNil(s.folderTarget)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertNil(FolderLayout.folder(of: m), "dropped out of F")

    // Right of the indent: G's row holds again (a page in a folder, as b, never holds).
    let r = TabDragSession(draggingTab: a)
    _ = r.updateVertical(over: b, fractionY: 0.8)
    _ = r.updateFolderExit(left: true)
    _ = r.updateFolderExit(left: false)
    _ = r.updateFolderHold(over: g, fractionY: 0.5, now: t0)
    XCTAssertTrue(r.updateFolderHold(over: g, fractionY: 0.5, now: lit).attaching)
    XCTAssertTrue(r.folderTarget === g)
    _ = c
  }

  /// Coming onto a folder's row, its middle keeps the slot the page had until the hold lights the folder: no slot "into"
  /// it (a subpage slot) shows first. Its top and bottom place the page as before; with no slot yet, or over its own
  /// folder, the row places it.
  func testAFoldersRowMiddleKeepsTheSlotUntilTheHoldLights() {
    let a = tab("a"); let c = tab("c"); let d = tab("d")
    let f = folder("C")
    put(c, in: f)
    FolderLayout.normalize(ws)
    f.isCollapsed = true
    XCTAssertEqual(shown, ["a", "[C]", "c", "d"])
    let t0 = Date(), lit = t0 + TabDragSession.attachDwell + 0.01
    // d, coming up from under the closed folder: its bottom, right after it; its middle keeps that, outside, unindented.
    let s = TabDragSession(draggingTab: d)
    s.updateOverFolderRow(f, fractionY: 0.85)
    let after = s.draggedPosition
    XCTAssertNil(after?.membership, "its bottom: right after it")
    XCTAssertFalse(s.updateOverFolderRow(f, fractionY: 0.5), "its middle: nothing moves")
    XCTAssertEqual(s.draggedPosition, after, "not into it before it lights")
    XCTAssertNotEqual(s.draggedIsSubTab, true)
    _ = s.updateFolderHold(over: f, fractionY: 0.5, now: t0)
    XCTAssertTrue(s.updateFolderHold(over: f, fractionY: 0.5, now: lit).attaching)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(FolderLayout.pages(in: f), [c, d], "lit: into it, at its end")

    // No slot yet (it came from another target): the middle gives it one, into the folder.
    let fresh = TabDragSession(draggingTab: a)
    fresh.leaveTargets()
    fresh.updateOverFolderRow(f, fractionY: 0.5)
    XCTAssertEqual(fresh.draggedPosition?.membership, FolderMembership(folderID: f.id))
    // Its own folder's page (it holds there too, once lit): until then the middle places it as before, into it.
    let own = TabDragSession(draggingTab: c)
    own.updateOverFolderRow(f, fractionY: 0.2)
    own.updateOverFolderRow(f, fractionY: 0.5)
    XCTAssertEqual(own.draggedPosition?.membership, FolderMembership(folderID: f.id))
  }

  /// A pointer passing through a folder's row's middle doesn't light it: the hold waits for the pointer to settle, and
  /// starts over when it moves more than `holdSettle` (moving down over a folder, the row would light and the slot below
  /// it show right after).
  func testAFoldersRowLightsOnlyOnceThePointerSettles() {
    let a = tab("a"); let c = tab("c")
    let f = folder("C")
    put(c, in: f)
    FolderLayout.normalize(ws)
    f.isCollapsed = true
    let t0 = Date()
    let s = TabDragSession(draggingTab: a)
    // Down through the middle, 2 pt every 50 ms (40 pt/s), for 0.4 s: never lit.
    for i in 0...8 {
      let y = 120 - Double(i) * 2
      XCTAssertFalse(s.updateFolderHold(over: f, fractionY: 0.32 + Double(i) * 0.04, y: y, now: t0 + Double(i) * 0.05).attaching,
                     "moving at \(i)")
    }
    XCTAssertNil(s.folderTarget)
    // Then still (within a point): lit once it's been there the hold's time.
    let still = t0 + 0.4
    _ = s.updateFolderHold(over: f, fractionY: 0.64, y: 103, now: still)
    XCTAssertFalse(s.updateFolderHold(over: f, fractionY: 0.64, y: 103, now: still + 0.1).attaching)
    XCTAssertTrue(s.updateFolderHold(over: f, fractionY: 0.64, y: 102.5, now: still + TabDragSession.attachDwell + 0.01).attaching)
    XCTAssertTrue(s.folderTarget === f)
    // Lit, a hand's drift in its middle keeps it lit.
    let drift = still + TabDragSession.attachDwell + 0.05
    XCTAssertTrue(s.updateFolderHold(over: f, fractionY: 0.5, y: 97.5, now: drift).attaching, "lit, a 5 pt drift: still lit")
    XCTAssertTrue(s.folderTarget === f)
    _ = c
  }

  /// A page row's hold waits for the pointer to settle as a folder row's does:
  /// passing down across its middle at 40 pt/s never lights it; resting within `holdSettle` does.
  func testAPageRowLightsOnlyOnceThePointerSettles() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let anyPage: (BrowserTab, BrowserTab) -> Bool = { _, _ in true }
    let t0 = Date()
    let s = TabDragSession(draggingTab: c)
    for i in 0...8 {
      let y = 120 - Double(i) * 2
      XCTAssertFalse(s.updateAttach(over: b, fractionY: 0.32 + Double(i) * 0.04, y: y, now: t0 + Double(i) * 0.05,
                                    allowed: anyPage).attaching, "moving at \(i)")
    }
    XCTAssertNil(s.attachTarget)
    let still = t0 + 0.4
    _ = s.updateAttach(over: b, fractionY: 0.64, y: 103, now: still, allowed: anyPage)
    XCTAssertFalse(s.updateAttach(over: b, fractionY: 0.64, y: 103, now: still + 0.1, allowed: anyPage).attaching)
    XCTAssertTrue(s.updateAttach(over: b, fractionY: 0.64, y: 102.5, now: still + TabDragSession.attachDwell + 0.01,
                                 allowed: anyPage).attaching)
    XCTAssertTrue(s.attachTarget === b)
    // Lit, a hand's drift in its middle keeps it lit.
    let drift = still + TabDragSession.attachDwell + 0.05
    XCTAssertTrue(s.updateAttach(over: b, fractionY: 0.5, y: 97.5, now: drift, allowed: anyPage).attaching,
                  "lit, a 5 pt drift: still lit")
    XCTAssertTrue(s.attachTarget === b)
    _ = a
  }

  func testTurningPagesOfOneFolderIntoADividerPutsItWhereTheFirstIs() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F")
    put(a, in: f); put(b, in: f); put(c, in: f)
    guard case .divider(let d)? = actions.group([a, c]) else { return XCTFail("a divider") }
    d.name = "D"
    XCTAssertEqual(f.dividers, [d])
    XCTAssertEqual(shown, ["[F]", "-D(a c)", "b"], "only the pages picked: b stays loose")
  }

  func testTurningAPageIntoADividerTakesOnlyItRightWhereItIs() throws {
    // Only that one page becomes a divider, and it stays where it is.
    let a = tab("a"); let b = tab("b"); tab("b1", parent: b); let c = tab("c")
    let f = folder("F", dividers: ["Old"])
    put(a, in: f); put(b, in: f); put(c, in: f)
    XCTAssertEqual(shown, ["[F]", "a", "b", "b1", "c", "-Old()"])
    guard case .divider(let d)? = actions.group([b]) else { return XCTFail("a divider") }
    d.name = "New"
    XCTAssertEqual(shown, ["[F]", "a", "-New(b b1)", "c", "-Old()"], "with its subpages, not the page under it")
    XCTAssertEqual(f.dividers.map(\.name), ["New", "Old"])
  }

  func testTurningAPageInADividerIntoOneGoesRightAfterThatDivider() {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d")
    let f = folder("F", dividers: ["A"])
    put(a, in: f, 0); put(b, in: f, 0); put(c, in: f, 0); put(d, in: f)
    FolderLayout.normalize(ws)
    guard case .divider(let new)? = actions.group([b]) else { return XCTFail("a divider") }
    new.name = "New"
    XCTAssertEqual(shown, ["[F]", "-A(a c)", "-New(b)", "d"], "one level of dividers: A stays whole")
  }

  func testNewDividerOnAFolderGoesAtItsEndAndOpensIt() {
    let a = tab("a")
    let f = folder("F")
    put(a, in: f)
    f.isCollapsed = true
    let d = actions.createDivider(in: f)
    d.name = "D"
    XCTAssertFalse(f.isCollapsed)
    XCTAssertEqual(shown, ["[F]", "a", "-D()"])
  }

  func testNewDividersInARowStayInTheOrderTheyWereMade() {
    let a = tab("a")
    let f = folder("F")
    put(a, in: f)
    actions.createDivider(in: f).name = "D1"
    actions.createDivider(in: f).name = "D2"
    XCTAssertEqual(shown, ["[F]", "a", "-D1()", "-D2()"])
    FolderLayout.normalize(ws)
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown, ["[F]", "a", "-D1()", "-D2()"], "the same each time")
    XCTAssertEqual(f.dividers.map(\.name), ["D1", "D2"])
  }

  func testAFoldersDividersKeepTheirOrderWhenAllItsPagesLeave() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F", dividers: ["D", "E"])
    put(a, in: f); put(b, in: f, 0); put(c, in: f, 1)
    FolderLayout.normalize(ws)
    actions.takeOutOfFolder([a, b, c])
    XCTAssertEqual(shown, ["[F]", "-D()", "-E()", "a", "b", "c"], "in their order, the pages under the folder")
  }

  func testTurningADividersOnlyPageIntoADividerKeepsThatOneAboveIt() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F", dividers: ["A"])
    put(a, in: f); put(b, in: f, 0); put(c, in: f)
    FolderLayout.normalize(ws)
    guard case .divider(let new)? = actions.group([b]) else { return XCTFail("a divider") }
    new.name = "New"
    XCTAssertEqual(shown, ["[F]", "a", "-A()", "-New(b)", "c"])
  }

  func testTurningADividerHoldingEveryPageIntoAFolderPutsItUnderItsFolder() {
    let a = tab("a"); let b = tab("b"); tab("q")
    let f = folder("F", dividers: ["D"])
    put(a, in: f, 0); put(b, in: f, 0)
    FolderLayout.normalize(ws)
    actions.makeFolder(of: f.dividers[0])
    XCTAssertEqual(shown, ["[F]", "[D]", "a", "b", "q"])
  }

  func testAFolderOfDividersMovedBetweenTwoPagesKeepsItsOrderThere() {
    let x = tab("x"); let y = tab("y"); let b = tab("b"); let c = tab("c")
    let g = folder("G")
    let f = folder("F", dividers: ["FD", "FE", "FG"])
    put(x, in: g); put(y, in: g); put(b, in: f, 0); put(c, in: f, 2)
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown, ["[G]", "x", "y", "[F]", "-FD(b)", "-FE()", "-FG(c)"])
    actions.mergeFolder(f, into: g, at: FolderLayout.Gap(below: y, last: nil, membership: FolderMembership(folderID: g.id)))
    XCTAssertEqual(shown, ["[G]", "x", "-F()", "-FD(b)", "-FE()", "-FG(c)", "y"])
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
    XCTAssertEqual(shown, ["a", "[F]", "b", "-D(c)"])
    _ = a
  }

  func testRemovingADividerLeavesItsPagesLooseWhereTheyAreAndUndoes() {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d")
    let f = folder("F", dividers: ["D1", "D2"])
    put(a, in: f); put(b, in: f, 0); put(c, in: f, 1); put(d, in: f)
    let d2 = f.dividers[1]
    actions.removeDivider(d2)
    XCTAssertEqual(shown, ["[F]", "a", "-D1(b)", "c", "d"])
    actions.removeDivider(f.dividers[0])
    XCTAssertEqual(shown, ["[F]", "a", "b", "c", "d"])
    effects.performUndo()
    XCTAssertEqual(shown, ["[F]", "a", "-D1(b)", "c", "d"])
    effects.performUndo()
    XCTAssertEqual(shown, ["[F]", "a", "-D1(b)", "-D2(c)", "d"])
  }

  func testMarkingAFolderAsDoneAsksFirstThenClosesItsPagesWithOneUndo() throws {
    let a = tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b); let c = tab("c"); let d = tab("d")
    let f = folder("F", dividers: ["D"])
    put(b, in: f); put(c, in: f, 0)
    FolderLayout.normalize(ws)
    actions.requestMarkFolderAsDone(f)
    let ask = try XCTUnwrap(effects.confirmations.last, "it asks first")
    XCTAssertEqual(ask.title, "Mark 3 pages as done?")
    XCTAssertEqual(order, ["a", "b", "b1", "c", "d"], "nothing closes before the answer")
    try XCTUnwrap(ask.buttons.first { $0.style == .main }).action()
    XCTAssertEqual(order, ["a", "d"])
    XCTAssertTrue(ws.folders.isEmpty)
    XCTAssertEqual(effects.toasts.last?.title, "Marked as done")
    effects.performUndo()
    XCTAssertEqual(ws.folders, [f])
    XCTAssertEqual(shown, ["a", "[F]", "b", "b1", "-D(c)", "d"])
    _ = (b1, d)
  }

  /// A page of a folder marked as done, picked from Recent Pages, comes back in its folder (the folder with it); the
  /// Undo then brings the rest, and no second folder.
  func testAPageOfAFolderMarkedAsDoneComesBackInItsFolder() {
    let a = tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b); let c = tab("c")
    let f = folder("F")
    put(b, in: f); put(c, in: f)
    FolderLayout.normalize(ws)
    actions.markFolderAsDone(f)
    XCTAssertTrue(ws.folders.isEmpty)
    XCTAssertTrue(actions.restoreClosedPage(b1), "a subpage that went with its page")
    XCTAssertEqual(ws.folders, [f])
    XCTAssertEqual(shown, ["a", "[F]", "b", "b1"])
    effects.performUndo()
    XCTAssertEqual(ws.folders, [f])
    XCTAssertEqual(Set(FolderLayout.pages(in: f).map { $0.title ?? "" }), ["b", "b1", "c"])
    XCTAssertEqual(shown.prefix(2), ["a", "[F]"])
    _ = (a, c)
  }

  func testMarkingAFolderAsDoneKeepsPinnedPagesAndTheFolder() throws {
    let a = tab("a"); let b = tab("b")
    let f = folder("F")
    put(a, in: f); put(b, in: f)
    b.pinned = true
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
    XCTAssertEqual(shown, ["[F]", "a", "-D(b)", "c", "s"], "loose at the folder's end, as they showed")
    actions.takeOutOfFolder([a, c])
    XCTAssertEqual(shown, ["[F]", "-D(b)", "s", "a", "c"], "right under the folder, in order")
  }

  func testMovingPagesIntoAFolderAsANewDividerPutsItAtItsEnd() throws {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F", dividers: ["D"])
    put(a, in: f, 0)
    FolderLayout.normalize(ws)
    let d = try XCTUnwrap(actions.moveAsDivider([c, b], into: f))
    d.name = "New"
    XCTAssertEqual(shown, ["[F]", "-D(a)", "-New(b c)"])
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
    XCTAssertEqual(shown, ["[F]", "a", "new", "-D()", "b"])
  }

  // MARK: Pages created, indented, navigated, selected

  func testAPageOpenedUnderAPageInAFolderGoesInIt() throws {
    let a = tab("a"); let b = tab("b")
    let f = folder("F", dividers: ["D"])
    put(a, in: f, 0)
    ws.primaryTab = b
    let opened = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://n.com")!, belowTab: a, title: "n"))
    XCTAssertEqual(opened.membership, FolderMembership(folderID: f.id, dividerID: f.dividers[0].id))
    XCTAssertEqual(shown, ["[F]", "-D(a n)", "b"])
    let sub = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://s.com")!, parent: a, title: "s"))
    XCTAssertEqual(sub.membership, a.membership, "a subpage is in its page's folder")
  }

  /// Lazy Search, a shortcut, an extension's page or popup window opened while a page in a folder is
  /// shown don't go in the folder; only a page opened from a page in it does.
  func testAPageNotOpenedFromAPageInAFolderGoesBelowTheFolder() throws {
    let a = tab("a"); let b = tab("b"); tab("c")
    let f = folder("F")
    put(a, in: f); put(b, in: f)
    FolderLayout.normalize(ws)
    ws.primaryTab = a
    let opened = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://n.com")!, switchToTab: true, title: "n"))
    XCTAssertNil(opened.folderID)
    XCTAssertEqual(shown, ["[F]", "a", "b", "n", "c"], "right below the folder, not between its pages")
    XCTAssertEqual(order, ["a", "b", "n", "c"])
    XCTAssertTrue(ws.primaryTab === opened)
    let last = try XCTUnwrap(actions.createTab(in: ws, url: BrowserTab.newPageURL, placement: .end, title: "last"))
    XCTAssertNil(last.folderID, "New Page at the end is outside folders")
    XCTAssertEqual(shown.last, "last")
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
    // From a page whose subpages are closed (⌘-click takes them along, hidden): the range starts at that page.
    actions.clearSelection(in: ws)
    b.collapseChildren = true
    actions.toggleSelection(b)
    actions.extendSelection(to: d)
    XCTAssertEqual(Set(ws.liveState.selection.map(\.title)), ["b", "b1", "c", "d"])
    // The last pick a Side page: the range runs from the last Main page picked (it toggled only the clicked page).
    actions.clearSelection(in: ws)
    let s = tab("s"); s.displayInSideView = true
    actions.toggleSelection(a)
    actions.toggleSelection(s)
    actions.extendSelection(to: c)
    XCTAssertEqual(Set(ws.liveState.selection.map(\.title)), ["a", "s", "b", "b1", "c"])
    _ = b1
  }

  // MARK: Keyboard moves

  func testMovingUpAndDownGoesInAndOutOfFoldersAndDividers() {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d")
    let f = folder("F", dividers: ["D"])
    put(b, in: f); put(c, in: f, 0)
    FolderLayout.normalize(ws)
    actions.moveTabUp(d)
    XCTAssertEqual(shown, ["a", "[F]", "b", "-D(c d)"], "the page under the folder goes in, at its end")
    actions.moveTabUp(d)
    XCTAssertEqual(shown, ["a", "[F]", "b", "-D(d c)"])
    actions.moveTabUp(d)
    XCTAssertEqual(shown, ["a", "[F]", "b", "d", "-D(c)"], "out of the divider, loose above it")
    actions.moveTabUp(d)
    actions.moveTabUp(d)
    XCTAssertEqual(shown, ["a", "d", "[F]", "b", "-D(c)"], "out of the folder, above it")
    actions.moveTabDown(d)
    XCTAssertEqual(shown, ["a", "[F]", "d", "b", "-D(c)"], "into the folder's top")
    actions.moveTabDown(d)
    actions.moveTabDown(d)
    XCTAssertEqual(shown, ["a", "[F]", "b", "-D(d c)"], "into the divider under it, at its top")
    actions.moveTabDown(d)
    actions.moveTabDown(d)
    XCTAssertEqual(shown, ["a", "[F]", "b", "-D(c)", "d"], "out of the divider, loose under it")
    _ = a
  }

  func testAPageAloneInADividerMovedOutLeavesTheDividerOnItsSide() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F", dividers: ["D"])
    put(a, in: f); put(b, in: f, 0); put(c, in: f)
    FolderLayout.normalize(ws)
    actions.moveTabUp(b)
    XCTAssertEqual(shown, ["[F]", "a", "b", "-D()", "c"])
    actions.moveTabDown(b)
    XCTAssertEqual(shown, ["[F]", "a", "-D(b)", "c"])
    actions.moveTabDown(b)
    XCTAssertEqual(shown, ["[F]", "a", "-D()", "b", "c"])
  }

  /// New Folder with Selected Pages: a folder of them; with only Side pages selected (none can go in a
  /// folder) it can't run, rather than make an empty folder and leave them where they are.
  func testNewFolderWithSelectedPagesNeedsAPageThatCanGoInAFolder() {
    let a = tab("a"); let s1 = tab("s1"); let s2 = tab("s2")
    s1.displayInSideView = true; s2.displayInSideView = true
    ws.liveState.selection = [s1, s2]
    XCTAssertFalse(actions.canMakeNewFolder(in: ws))
    XCTAssertNil(actions.newFolder(in: ws))
    XCTAssertTrue(ws.folders.isEmpty, "no empty folder")

    ws.liveState.selection = [a, s1]
    XCTAssertTrue(actions.canMakeNewFolder(in: ws))
    guard case .folder(let f)? = actions.newFolder(in: ws) else { return XCTFail("a folder of the Main page") }
    XCTAssertEqual(FolderLayout.pages(in: f), [a])

    ws.liveState.selection = []
    XCTAssertTrue(actions.canMakeNewFolder(in: ws), "no selection: an empty folder")
  }

  /// A folder's only page leaving it downward goes under the folder, which stays where it was, as a divider does:
  /// Take Out of Folder ("right under the folder") and ⌥J.
  func testAFoldersOnlyPageLeavingItDownwardGoesUnderIt() {
    tab("w"); let p = tab("p"); tab("x")
    let f = folder("F")
    put(p, in: f)
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown, ["w", "[F]", "p", "x"])
    actions.takeOutOfFolder([p])
    XCTAssertEqual(shown, ["w", "[F]", "p", "x"], "Take Out of Folder: right under the folder")
    XCTAssertNil(p.folderID)

    put(p, in: f)
    FolderLayout.normalize(ws)
    actions.moveTabDown(p)
    XCTAssertEqual(shown, ["w", "[F]", "p", "x"], "⌥J: out of the folder, under it")
    XCTAssertNil(p.folderID)
    actions.moveTabUp(p)
    XCTAssertEqual(shown, ["w", "[F]", "p", "x"], "⌥K: back in")
    XCTAssertTrue(p.folderID == f.id)
  }

  func testAPageDraggedNextToAFolderWithoutPagesShowsByItsSlotsPageAndLandsThere() {
    let w = tab("w"); let p = tab("p"); let x = tab("x")
    let f = folder("F")
    put(p, in: f)
    FolderLayout.normalize(ws)
    actions.takeOutOfFolder([p])
    XCTAssertEqual(shown, ["w", "[F]", "p", "x"])
    // The slot's page has the dragged page right next to it, the folder staying where it is: it went along with the
    // page, so the rows moved under a still pointer and the slot flipped between two places.
    let cases: [(over: BrowserTab, fractionY: Double, shows: [String], label: String)] = [
      (x, 0.8, ["w", "[F]", "x", "p"], "x's bottom half: under x, the folder under w"),
      (x, 0.2, ["w", "[F]", "p", "x"], "x's top half: right above x, under the folder"),
      (w, 0.8, ["w", "p", "[F]", "x"], "w's bottom half: right under w, above the folder"),
    ]
    for c in cases {
      let s = TabDragSession(draggingTab: p)
      XCTAssertEqual(projected(s), shown, "\(c.label): nothing jumps at pick-up")
      s.updateVertical(over: c.over, fractionY: c.fractionY)
      XCTAssertEqual(projected(s), c.shows, c.label)
      TabDropResolver.dropOnList(s, actions: actions)
      XCTAssertEqual(shown, c.shows, "\(c.label): lands where it showed")
    }
    XCTAssertEqual(projected(TabDragSession(draggingTab: p)), ["w", "p", "[F]", "x"], "right above the folder: nothing jumps at pick-up either")
    // Over the folder's row (its "Drop pages here" lit, no slot): the page in its place, the folder too; it moved above
    // the page, out from under the pointer.
    let over = TabDragSession(draggingTab: p)
    over.updateOverFolder(f, fractionY: 0.5)
    XCTAssertEqual(over.hoveredTarget, .folder(f.id))
    XCTAssertEqual(projected(over), ["w", "p", "[F]", "x"], "over the folder: nothing moves")
    XCTAssertTrue(FolderLayout.pages(in: f).isEmpty)
  }

  func testAPagePickedUpRightAboveAFolderWithoutPagesWithNoPageAboveItStaysPut() {
    let p = tab("p"); let x = tab("x")
    let f = folder("F")
    f.setAnchor(FolderAnchor(before: x.id, after: p.id))
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown, ["p", "[F]", "x"])
    let s = TabDragSession(draggingTab: p)
    XCTAssertNil(s.draggedPosition, "no slot: x's would show it under the folder")
    XCTAssertEqual(projected(s), ["p", "[F]", "x"], "nothing jumps at pick-up")
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown, ["p", "[F]", "x"], "released there: nothing moves")
  }

  /// Main's pages and folders as the list's rows show them with `drag` (the dragged page at its slot).
  private func projected(_ drag: TabDragSession) -> [String] {
    SidebarRowsBuilder.rows(for: ws, drag: drag).compactMap { row in
      row.id.kind == .folder ? "[F]" : row.id.kind == .tab && row.id.section == .main ? row.tab?.title : nil
    }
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
    XCTAssertFalse(rows.contains { $0.debugID.hasPrefix("folderEmpty.") }, "no drop area comes with it")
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
    let rows = SidebarRowsBuilder.rows(for: ws, drag: s).filter { $0.id.section == .main && $0.id.kind != .create && $0.id.kind != .header }
    XCTAssertEqual(rows.map(\.debugID).prefix(4), ["tab.\(a.id.uuidString).main", "folder.\(f.id.uuidString)",
                                                    "tab.\(c.id.uuidString).main", "tab.\(b.id.uuidString).main"])
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown, ["a", "[F]", "c", "b"])
  }

  /// A page alone in a closed folder is dragged out of it, above it or below it, as pages are: a closed folder's row is
  /// placed by as a page's is.
  func testAClosedFoldersRowTopAndBottomAreOutsideItAndItsMiddleIsIntoIt() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F")
    put(b, in: f)
    FolderLayout.normalize(ws)
    f.isCollapsed = true
    let s = TabDragSession(draggingTab: c)
    s.updateOverFolder(f, fractionY: 0.2)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: b, above: true, membership: nil), "its top: right above it")
    s.updateOverFolder(f, fractionY: 0.5)
    XCTAssertEqual(s.draggedPosition?.membership, FolderMembership(folderID: f.id), "its middle: into it")
    let down = TabDragSession(draggingTab: a)
    down.updateOverFolder(f, fractionY: 0.8)
    XCTAssertEqual(down.draggedPosition, DropSlot(tab: c, above: true, membership: nil), "its bottom: right after it")
    TabDropResolver.dropOnList(down, actions: actions)
    XCTAssertEqual(order, ["b", "a", "c"])
    XCTAssertNil(FolderLayout.folder(of: a))

    // A closed folder without pages: its whole row takes the page in (its top and bottom don't put the page back in its
    // own place, where the drop would do nothing).
    let e = folder("E")
    FolderLayout.normalize(ws)
    e.isCollapsed = true
    for fraction in [0.2, 0.5, 0.8] {
      let into = TabDragSession(draggingTab: a)
      into.updateOverFolder(e, fractionY: fraction)
      XCTAssertEqual(into.draggedPosition?.membership, FolderMembership(folderID: e.id), "into it at \(fraction)")
    }
  }

  /// The folder's only page, shown under it closed, dragged above or below its row. No other page to
  /// place the slot by: the page's own place, the folder on its other side, as shown and as dropped.
  func testAPageAloneInAFolderComesOutAboveOrBelowItByItsRow() {
    let g = tab("g")
    let f = folder("F")
    put(g, in: f)
    FolderLayout.normalize(ws)
    f.isCollapsed = true
    ws.primaryTab = g
    func rows(_ s: TabDragSession) -> [String] {
      SidebarRowsBuilder.rows(for: ws, drag: s).compactMap { row in
        switch row.kind {
        case .tab(let t, _): return t.title
        case .folder(let f): return "[\(f.name)]"
        default: return nil
        }
      }
    }

    let up = TabDragSession(draggingTab: g)
    up.updateOverFolder(f, fractionY: 0.2)
    XCTAssertNil(up.draggedPosition?.membership)
    XCTAssertEqual(rows(up), ["g", "[F]"], "shown right above it")
    TabDropResolver.dropOnList(up, actions: actions)
    XCTAssertNil(FolderLayout.folder(of: g))
    XCTAssertEqual(shown, ["g", "[F]"])
    effects.performUndo()
    XCTAssertTrue(FolderLayout.folder(of: g) === f, "one Undo")

    let into = TabDragSession(draggingTab: g)
    into.updateOverFolder(f, fractionY: 0.5)
    XCTAssertEqual(into.draggedPosition?.membership, FolderMembership(folderID: f.id), "its middle: still into it")

    let down = TabDragSession(draggingTab: g)
    down.updateOverFolder(f, fractionY: 0.8)
    XCTAssertNil(down.draggedPosition?.membership)
    XCTAssertEqual(rows(down), ["[F]", "g"], "shown right after it")
    TabDropResolver.dropOnList(down, actions: actions)
    XCTAssertNil(FolderLayout.folder(of: g))
    XCTAssertEqual(shown, ["[F]", "g"])
    effects.performUndo()

    // Open, the upper half of its row is right above it too (its lower half still its end: no other page).
    f.isCollapsed = false
    let open = TabDragSession(draggingTab: g)
    open.updateOverFolder(f, fractionY: 0.2)
    XCTAssertNil(open.draggedPosition?.membership)
    TabDropResolver.dropOnList(open, actions: actions)
    XCTAssertEqual(shown, ["g", "[F]"])
  }

  /// A page held left past its folder card's indent comes out of the folder, right after it, as a subpage held left
  /// comes out from under its page, after its family; back right, it's where it was in the folder.
  func testAPageHeldLeftPastItsFoldersIndentComesOutRightAfterTheFolder() {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d")
    let f = folder("F")
    put(a, in: f); put(b, in: f); put(c, in: f)
    FolderLayout.normalize(ws)
    func rows(_ s: TabDragSession) -> [String] {
      SidebarRowsBuilder.rows(for: ws, drag: s).compactMap { row in
        switch row.kind {
        case .tab(let t, _): return t.title.map { row.card == nil ? $0 : "  " + $0 }
        case .folder(let f): return "[\(f.name)]"
        default: return nil
        }
      }
    }
    let s = TabDragSession(draggingTab: b)
    let inFolder = s.draggedPosition
    XCTAssertEqual(inFolder?.membership, FolderMembership(folderID: f.id))
    XCTAssertTrue(s.updateFolderExit(left: true))
    XCTAssertTrue(s.leavesFolder)
    XCTAssertNil(s.draggedPosition?.membership)
    XCTAssertEqual(rows(s), ["[F]", "  a", "  c", "b", "d"], "out of its card, right after the folder")
    XCTAssertFalse(s.updateFolderExit(left: true), "held there: nothing changes")
    XCTAssertTrue(s.updateFolderExit(left: false))
    XCTAssertEqual(s.draggedPosition, inFolder, "back right: where it was in the folder")
    // Out again, then held in F's indent over its next page, c, which slid under the pointer: the drag doesn't place by c
    // again (it would put the page back in and take it out at each move, a tick each time with nothing changing).
    s.updateFolderExit(left: true)
    XCTAssertTrue(s.keepsOutside(of: FolderLayout.folder(of: c)), "held in the indent of the folder it left: it stays out")
    // Then onto d's upper half, a row in no folder, where b shows de-indented: that row has no say, its slot stays.
    s.updateVertical(over: d, fractionY: 0.2)
    s.updateHorizontal(fractionX: 0.1)
    s.updateFolderExit(left: nil)
    XCTAssertNil(s.draggedPosition?.membership, "over a row in no folder: not put back in the folder")
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertNil(FolderLayout.folder(of: b))
    XCTAssertEqual(shown, ["[F]", "a", "c", "b", "d"])

    // A loose page held left over a closed folder without pages, its middle (into it): out, where it shows, not back in
    // its own place (the drop did nothing).
    let e = folder("E")
    FolderLayout.normalize(ws)
    e.isCollapsed = true
    let over = TabDragSession(draggingTab: d)
    over.updateOverFolder(e, fractionY: 0.5)
    over.updateFolderExit(left: true)
    XCTAssertTrue(over.draggedPosition?.tab === b, "held left over a closed empty folder: where it shows, by the page before it")
  }

  /// A closed folder's only page, shown under it, held left: right after the folder.
  func testAClosedFoldersOnlyPageHeldLeftComesOutRightAfterIt() {
    let g = tab("g")
    let f = folder("F")
    put(g, in: f)
    FolderLayout.normalize(ws)
    f.isCollapsed = true
    ws.primaryTab = g
    let s = TabDragSession(draggingTab: g)
    XCTAssertNil(s.draggedPosition, "in its place")
    XCTAssertTrue(s.updateFolderExit(left: true))
    XCTAssertNil(s.draggedPosition?.membership)
    let shownRows = SidebarRowsBuilder.rows(for: ws, drag: s).compactMap { row -> String? in
      switch row.kind {
      case .tab(let t, _): return t.title
      case .folder(let f): return "[\(f.name)]"
      default: return nil
      }
    }
    XCTAssertEqual(shownRows, ["[F]", "g"])
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertNil(FolderLayout.folder(of: g))
    XCTAssertEqual(shown, ["[F]", "g"])

    // Over the folder's own row, its middle (into it, where the rows a drag brings can leave the pointer): held left, out.
    put(g, in: f)
    FolderLayout.normalize(ws)
    let back = TabDragSession(draggingTab: g)
    back.updateOverFolder(f, fractionY: 0.5)
    XCTAssertEqual(back.draggedPosition?.membership, FolderMembership(folderID: f.id))
    XCTAssertTrue(back.updateFolderExit(left: true))
    XCTAssertNil(back.draggedPosition?.membership)
  }

  func testAClosedFolderTakesThePagesAtItsEndAndShowsTheDraggedOneThere() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F")
    put(a, in: f)
    FolderLayout.normalize(ws)
    f.isCollapsed = true
    let s = TabDragSession(draggingTab: c)
    s.updateOverFolder(f, fractionY: 0.5)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: b, above: true, membership: FolderMembership(folderID: f.id)),
                   "its row's middle: the end of its pages")
    XCTAssertNil(s.hoveredTarget, "a slot, as between pages")
    let rows = SidebarRowsBuilder.rows(for: ws, drag: s).filter { $0.id.section == .main && $0.id.kind != .create && $0.id.kind != .header }
    XCTAssertEqual(Array(rows.map(\.debugID).prefix(3)), ["folder.\(f.id.uuidString)", "tab.\(c.id.uuidString).main",
                                                         "tab.\(b.id.uuidString).main"], "the dragged page on its card, its pages hidden")
    XCTAssertNotNil(rows[1].card)
    s.updateHorizontal(fractionX: 0.9)
    XCTAssertEqual(s.draggedIsSubTab, false, "never indented into a closed folder")
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(c.folderID, f.id)
    XCTAssertEqual(FolderLayout.shownOrder(of: ws, hidden: false).map(\.title), ["a", "c", "b"])
    XCTAssertTrue(f.isCollapsed, "it stays closed")
  }

  func testADividersRowIsRightAboveItLooseThenItsTop() {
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
    XCTAssertEqual(shown, ["[F]", "a", "-D(c b)"])
  }

  // MARK: Dragging a folder by its row

  func testADraggedFolderShowsAsItsRowWhereItLandsAndMovesWithItsPages() {
    let a = tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b); let c = tab("c"); let d = tab("d")
    let f = folder("F")
    put(b, in: f); put(c, in: f)
    FolderLayout.normalize(ws)
    let s = try? XCTUnwrap(TabDragSession(draggingFolder: f))
    XCTAssertEqual(s?.draggedPosition, DropSlot(tab: d, above: true, membership: nil), "right under it: nothing jumps")
    XCTAssertEqual(s?.selectedTabs.map(\.title), ["b", "b1", "c"])
    s?.updateVertical(over: d, fractionY: 0.8)
    let rows = SidebarRowsBuilder.rows(for: ws, drag: s).filter { $0.id.section == .main && $0.id.kind != .create && $0.id.kind != .header }
    XCTAssertEqual(rows.map(\.debugID), ["tab.\(a.id.uuidString).main", "tab.\(d.id.uuidString).main", "folder.\(f.id.uuidString)"],
                   "its row where it lands, its pages hidden")
    s?.updateHorizontal(fractionX: 0.9)
    XCTAssertEqual(s?.draggedIsSubTab, false, "a folder isn't indented")
    s?.updateVertical(over: d, fractionY: 0.2)
    s?.updateHorizontal(fractionX: 0.9)
    XCTAssertEqual(s?.draggedIsSubTab, false, "nor above a page")
    s?.updateVertical(over: d, fractionY: 0.8)
    if let s { TabDropResolver.dropOnList(s, actions: actions) }
    XCTAssertEqual(shown, ["a", "d", "[F]", "b", "b1", "c"])
    XCTAssertEqual(ws.folders, [f])
    _ = b1
  }

  func testAFolderDraggedIntoAnotherBecomesADividerThereWithItsDividers() throws {
    let x = tab("x"); let y = tab("y"); let b = tab("b"); let c = tab("c")
    let g = folder("G", dividers: ["GD"])
    let f = folder("F", dividers: ["FD"])
    put(x, in: g); put(y, in: g, 0); put(b, in: f); put(c, in: f, 0)
    FolderLayout.normalize(ws)
    let s = try XCTUnwrap(TabDragSession(draggingFolder: f))
    s.updateVertical(over: x, fractionY: 0.8)
    XCTAssertEqual(s.draggedPosition?.membership, FolderMembership(folderID: g.id))
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(ws.folders, [g])
    XCTAssertEqual(shown, ["[G]", "x", "-F(b)", "-FD(c)", "-GD(y)"], "right there, its dividers with it")
    effects.performUndo()
    XCTAssertEqual(Set(ws.folders.map(\.name)), ["G", "F"])
    XCTAssertEqual(shown, ["[G]", "x", "-GD(y)", "[F]", "b", "-FD(c)"])
  }

  /// A folder without pages is dragged by its row as one with pages, to the same places, its row shown where it lands.
  func testAnEmptyFolderDraggedByItsRowGoesAboveAnotherFolderAndIntoOneBecomesADivider() throws {
    let a = tab("a"); let x = tab("x"); let y = tab("y")
    let g = folder("G")
    put(x, in: g); put(y, in: g)
    let e = folder("E")
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown, ["a", "[G]", "x", "y", "[E]"])
    func rows(_ s: TabDragSession) -> [String] {
      SidebarRowsBuilder.rows(for: ws, drag: s).compactMap { row in
        switch row.kind {
        case .tab(let t, _): return t.title
        case .folder(let f): return "[\(f.name)]"
        case .divider(let d, _): return "-\(d.name)"
        default: return nil
        }
      }
    }

    // Right above the other folder.
    let s = TabDragSession(draggingFolder: e)
    s.updateOverFolder(g, fractionY: 0.2)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: x, above: true, membership: nil, pinned: false))
    XCTAssertEqual(rows(s), ["a", "[E]", "[G]", "x", "y"], "its row where it lands")
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown, ["a", "[E]", "[G]", "x", "y"])

    // Between two pages of the other folder: a divider right there, taking no page.
    let into = TabDragSession(draggingFolder: e)
    into.updateVertical(over: x, fractionY: 0.8)
    XCTAssertEqual(into.draggedPosition, DropSlot(tab: y, above: true, membership: FolderMembership(folderID: g.id)))
    XCTAssertEqual(rows(into), ["a", "[G]", "x", "[E]", "y"], "its row right there, in the card")
    TabDropResolver.dropOnList(into, actions: actions)
    XCTAssertEqual(ws.folders, [g])
    XCTAssertEqual(g.dividers.map(\.name), ["E"])
    XCTAssertEqual(FolderLayout.pages(in: g).map(\.title), ["x", "y"], "no page moved")
    effects.performUndo()
    XCTAssertEqual(Set(ws.folders.map(\.name)), ["G", "E"])
    XCTAssertEqual(shown, ["a", "[E]", "[G]", "x", "y"])
    _ = a
  }

  func testAFolderDroppedOnAClosedFolderBecomesADividerAtItsEnd() throws {
    let x = tab("x"); let y = tab("y"); let b = tab("b")
    let g = folder("G", dividers: ["GD"])
    let f = folder("F")
    put(x, in: g); put(y, in: g, 0); put(b, in: f)
    FolderLayout.normalize(ws)
    g.isCollapsed = true
    let s = try XCTUnwrap(TabDragSession(draggingFolder: f))
    XCTAssertFalse(s.updateOverFolder(f, fractionY: 0.8), "its own row: nothing changes")
    s.updateOverFolder(g, fractionY: 0.5)
    XCTAssertEqual(s.draggedPosition?.membership, FolderMembership(folderID: g.id), "its end, in no divider")
    let rows = SidebarRowsBuilder.rows(for: ws, drag: s).filter { $0.id.section == .main && $0.id.kind != .create && $0.id.kind != .header }
    XCTAssertEqual(Array(rows.map(\.debugID).prefix(2)), ["folder.\(g.id.uuidString)", "folder.\(f.id.uuidString)"],
                   "its row on the closed folder's card")
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(g.dividers.map(\.name), ["GD", "F"])
    XCTAssertEqual(FolderLayout.membership(of: b), FolderMembership(folderID: g.id, dividerID: g.dividers[1].id))
    XCTAssertTrue(g.isCollapsed, "it stays closed")
  }

  func testAFolderDroppedBetweenTwoPagesBecomesADividerRightThere() throws {
    // A folder dropped between two pages of another becomes a divider right there.
    let x = tab("x"); let y = tab("y"); let z = tab("z"); let b = tab("b")
    let g = folder("G")
    let f = folder("F")
    put(x, in: g); put(y, in: g); put(z, in: g); put(b, in: f)
    FolderLayout.normalize(ws)
    let s = try XCTUnwrap(TabDragSession(draggingFolder: f))
    s.updateVertical(over: x, fractionY: 0.8)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: y, above: true, membership: FolderMembership(folderID: g.id)), "where it is")
    let rows = SidebarRowsBuilder.rows(for: ws, drag: s).filter { $0.id.section == .main && $0.id.kind != .create && $0.id.kind != .header }
    XCTAssertEqual(Array(rows.map(\.debugID).prefix(4)), ["folder.\(g.id.uuidString)", "tab.\(x.id.uuidString).main",
                                                         "folder.\(f.id.uuidString)", "tab.\(y.id.uuidString).main"],
                   "its row right there")
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown, ["[G]", "x", "-F(b)", "y", "z"], "taking no page")
    effects.performUndo()
    XCTAssertEqual(shown, ["[G]", "x", "y", "z", "[F]", "b"])
  }

  func testAFolderDroppedAmongADividersPagesGoesRightAfterThatDivider() throws {
    let x = tab("x"); let y = tab("y"); let w = tab("w"); let b = tab("b"); let c = tab("c")
    let g = folder("G", dividers: ["GD", "GE"])
    let f = folder("F", dividers: ["FD"])
    put(x, in: g, 0); put(y, in: g, 0); put(w, in: g, 1); put(b, in: f); put(c, in: f, 0)
    FolderLayout.normalize(ws)
    let s = try XCTUnwrap(TabDragSession(draggingFolder: f))
    s.updateVertical(over: y, fractionY: 0.2)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: w, above: true, membership: FolderMembership(folderID: g.id)),
                   "one level of dividers: right after GD")
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown, ["[G]", "-GD(x y)", "-F(b)", "-FD(c)", "-GE(w)"])
    effects.performUndo()
    XCTAssertEqual(shown, ["[G]", "-GD(x y)", "-GE(w)", "[F]", "b", "-FD(c)"])
  }

  func testAClosedFoldersPeekingPageStandsForItsEnd() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F", dividers: ["D"])
    put(a, in: f); put(b, in: f, 0)
    FolderLayout.normalize(ws)
    f.isCollapsed = true
    let s = TabDragSession(draggingTab: c)
    s.updateVertical(over: a, fractionY: 0.3)
    XCTAssertEqual(s.draggedPosition?.membership, FolderMembership(folderID: f.id), "as its row: the folder's end")
    XCTAssertFalse(s.updateVertical(over: a, fractionY: 0.7), "the same slot: no new haptic")
    f.isCollapsed = false
    let d = f.dividers[0]
    d.isCollapsed = true
    s.updateVertical(over: b, fractionY: 0.5)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: b, above: false, membership: FolderMembership(folderID: f.id, dividerID: d.id)))
    let rows = SidebarRowsBuilder.rows(for: ws, drag: s).filter { $0.id.section == .main && $0.id.kind != .create && $0.id.kind != .header }
    XCTAssertEqual(Array(rows.map(\.debugID).prefix(4)), ["folder.\(f.id.uuidString)", "tab.\(a.id.uuidString).main",
                                                         "divider.\(d.id.uuidString)", "tab.\(c.id.uuidString).main"],
                   "the dragged page under the closed divider")
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown, ["[F]", "a", "-D(b c)"])
  }

  func testTheUpperHalfOfADividerUnderAClosedOneIsRightAboveItLoose() {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let x = tab("x")
    let f = folder("F", dividers: ["D1", "D2"])
    put(a, in: f); put(b, in: f, 0); put(c, in: f, 1)
    FolderLayout.normalize(ws)
    let (d1, d2) = (f.dividers[0], f.dividers[1])
    d1.isCollapsed = true
    let s = TabDragSession(draggingTab: x)
    s.updateOverDivider(d2, fractionY: 0.3)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: c, above: true, membership: FolderMembership(folderID: f.id)),
                   "loose between the two, not in the closed one")
    let rows = SidebarRowsBuilder.rows(for: ws, drag: s).filter { $0.id.section == .main && $0.id.kind != .create && $0.id.kind != .header }
    XCTAssertEqual(Array(rows.map(\.debugID).prefix(5)), ["folder.\(f.id.uuidString)", "tab.\(a.id.uuidString).main",
                                                         "divider.\(d1.id.uuidString)", "tab.\(x.id.uuidString).main",
                                                         "divider.\(d2.id.uuidString)"], "shown there, under the closed D1")
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown, ["[F]", "a", "-D1(b)", "x", "-D2(c)"])
    _ = b
  }

  func testASlotAfterAPageWithClosedSubpagesShowsUnderIt() {
    let c = tab("c"); let a = tab("a"); tab("a1", parent: a)
    let f = folder("F")
    put(a, in: f)
    a.collapseChildren = true
    FolderLayout.normalize(ws)
    f.isCollapsed = true
    let s = TabDragSession(draggingTab: c)
    s.updateOverFolder(f, fractionY: 0.5)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: a, above: false, membership: FolderMembership(folderID: f.id)),
                   "its page: the list has no row for a closed subpage")
    XCTAssertTrue(SidebarRowsBuilder.rows(for: ws, drag: s).contains { $0.tab === c }, "the dragged page shows")
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(order, ["a", "a1", "c"])
  }

  func testAnEmptyFoldersDropAreaStaysWhileAPageShowsUnderItsDivider() {
    let a = tab("a"); let b = tab("b")
    let f = folder("F", dividers: ["D"])
    f.anchor = FolderAnchor(before: b.id)
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown, ["a", "[F]", "-D()", "b"])
    let d = f.dividers[0]
    let s = TabDragSession(draggingTab: a)
    s.updateOverDivider(d, fractionY: 0.5)
    XCTAssertEqual(s.draggedPosition?.membership, FolderMembership(folderID: f.id, dividerID: d.id))
    let rows = SidebarRowsBuilder.rows(for: ws, drag: s).filter { $0.id.section == .main && $0.id.kind != .create && $0.id.kind != .header }
    XCTAssertEqual(Array(rows.map(\.debugID).prefix(4)), ["folder.\(f.id.uuidString)", "folderEmpty.\(f.id.uuidString)",
                                                         "divider.\(d.id.uuidString)", "tab.\(a.id.uuidString).main"],
                   "its drop area stays where it was, under the pointer")
  }

  func testMovingIntoAClosedFolderAndOutTicks() {
    let p = tab("p"); let x = tab("x"); tab("q"); let c = tab("c")
    let f = folder("F")
    put(x, in: f)
    FolderLayout.normalize(ws)
    f.isCollapsed = true
    let s = TabDragSession(draggingTab: c)
    s.updateVertical(over: p, fractionY: 0.8)
    XCTAssertTrue(s.updateOverFolder(f, fractionY: 0.5), "into it: a new place")
    XCTAssertTrue(s.updateVertical(over: p, fractionY: 0.8), "and back out")
  }

  func testAPeekingSubpagePickedUpKeepsItsIndentAndItsSiblingsStayHidden() {
    let b = tab("b"); tab("s1", parent: b); let t = tab("t", parent: b); let s2 = tab("s2", parent: b); tab("after")
    let f = folder("F")
    put(b, in: f)
    FolderLayout.normalize(ws)
    f.isCollapsed = true
    ws.primaryTab = t
    let s = TabDragSession(draggingTab: t)
    XCTAssertTrue(s.draggedPosition?.tab === s2, "its own place")
    s.updateHorizontal(fractionX: 0.9)
    XCTAssertEqual(s.draggedIsSubTab, true, "still a subpage there")
    s.updateHorizontal(fractionX: 0.2)
    let rows = SidebarRowsBuilder.rows(for: ws, drag: s)
    XCTAssertTrue(rows.contains { $0.tab === t })
    XCTAssertFalse(rows.contains { $0.tab === s2 }, "the closed folder's other pages stay hidden")
  }

  func testWithNoOtherPageTheDraggedOneIsTheSlotUnderAnEmptyDivider() {
    let p = tab("p")
    let f = folder("F", dividers: ["D"])
    FolderLayout.normalize(ws)
    let d = f.dividers[0]
    let s = TabDragSession(draggingTab: p)
    s.updateOverDivider(d, fractionY: 0.5)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: p, above: false, membership: FolderMembership(folderID: f.id, dividerID: d.id)))
    XCTAssertNil(s.hoveredTarget)
    let rows = SidebarRowsBuilder.rows(for: ws, drag: s).filter { $0.id.section == .main && $0.id.kind != .create && $0.id.kind != .header }
    XCTAssertEqual(Array(rows.map(\.debugID).prefix(4)), ["folder.\(f.id.uuidString)", "folderEmpty.\(f.id.uuidString)",
                                                         "divider.\(d.id.uuidString)", "tab.\(p.id.uuidString).main"],
                   "shown under the divider")
    s.updateHorizontal(fractionX: 0.9)
    XCTAssertEqual(s.draggedIsSubTab, false)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertTrue(FolderLayout.divider(of: p) === d)
  }

  func testAPeekingPagePickedUpInAClosedFolderIsntIndented() {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F")
    put(a, in: f); put(b, in: f); put(c, in: f)
    FolderLayout.normalize(ws)
    f.isCollapsed = true
    ws.primaryTab = b
    let s = TabDragSession(draggingTab: b)
    XCTAssertTrue(s.draggedPosition?.tab === c, "its own place")
    s.updateHorizontal(fractionX: 0.9)
    XCTAssertEqual(s.draggedIsSubTab, false, "not a subpage of a hidden page")
    _ = a
  }

  func testASectionsEndBelowAPageOfTheSectionBeforeIsntIndented() {
    let c = tab("c"); let a = tab("a")
    let f = folder("F", dividers: ["D"])
    put(a, in: f)
    FolderLayout.normalize(ws)
    let s = TabDragSession(draggingTab: c)
    s.updateOverDivider(f.dividers[0], fractionY: 0.5)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: a, above: false, membership: FolderMembership(folderID: f.id, dividerID: f.dividers[0].id)))
    s.updateHorizontal(fractionX: 0.9)
    XCTAssertEqual(s.draggedIsSubTab, false, "under the divider, not a's subpage")
  }

  func testAFolderPickedUpAfterAPageWithClosedSubpagesStartsUnderThatPage() throws {
    let x = tab("x"); tab("x1", parent: x); let b = tab("b")
    x.collapseChildren = true
    let f = folder("F")
    put(b, in: f)
    FolderLayout.normalize(ws)
    let s = try XCTUnwrap(TabDragSession(draggingFolder: f))
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: x, above: false, membership: nil), "a row the list has")
  }

  func testAClosedEmptyFolderTakesNothingWhenNothingCanShowWhere() {
    let side = tab("s")
    side.displayInSideView = true
    let f = folder("F")
    f.isCollapsed = true
    let s = TabDragSession(draggingTab: side)
    s.updateOverFolder(f, fractionY: 0.5)
    XCTAssertNil(s.hoveredTarget, "nothing would show it")
    XCTAssertNil(s.draggedPosition)
  }

  func testAPageAndItsSubpagesDraggedUnderAnEmptyDividerStayInOrder() {
    let p = tab("p"); let a = tab("a", parent: p); let b = tab("b", parent: p)
    let f = folder("F", dividers: ["D"])
    FolderLayout.normalize(ws)
    let d = f.dividers[0]
    ws.liveState.selection = [p, a, b]
    let s = TabDragSession(draggingTab: a)
    s.updateOverDivider(d, fractionY: 0.5)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: p, above: false, membership: FolderMembership(folderID: f.id, dividerID: d.id)),
                   "their first page's row")
    let rows = SidebarRowsBuilder.rows(for: ws, drag: s).filter { $0.id.section == .main && $0.id.kind != .create && $0.id.kind != .header }
    XCTAssertTrue(rows.contains { $0.tab === a }, "the dragged page shows")
    s.updateHorizontal(fractionX: 0.9)
    XCTAssertEqual(s.draggedIsSubTab, false)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(order, ["p", "a", "b"], "a page stays before its subpages")
    XCTAssertTrue(FolderLayout.divider(of: p) === d)
  }

  func testAFolderDraggedIntoOneBelowLeavesItInPlaceAndUndoPutsItBack() throws {
    let b = tab("b"); let c = tab("c"); tab("p"); let x = tab("x"); let y = tab("y")
    let f = folder("F")
    let g = folder("G")
    put(b, in: f); put(c, in: f); put(x, in: g); put(y, in: g)
    FolderLayout.normalize(ws)
    let s = try XCTUnwrap(TabDragSession(draggingFolder: f))
    s.updateVertical(over: x, fractionY: 0.8)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown, ["p", "[G]", "x", "-F(b c)", "y"], "the target stays where it was")
    effects.performUndo()
    XCTAssertEqual(shown, ["[F]", "b", "c", "p", "[G]", "x", "y"], "back where it was")
  }

  // MARK: Dragging a divider by its row

  func testADraggedDividerStartsInItsPlaceAsItsRowAndDroppedThereNothingChanges() throws {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d")
    let f = folder("F", dividers: ["D", "E"])
    put(a, in: f); put(b, in: f, 0); put(c, in: f, 0); put(d, in: f, 1)
    FolderLayout.normalize(ws)
    let (dv, e) = (f.dividers[0], f.dividers[1])
    let s = try XCTUnwrap(TabDragSession(draggingDivider: dv))
    XCTAssertEqual(s.selectedTabs.map(\.title), ["b", "c"])
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: d, above: true, membership: FolderMembership(folderID: f.id)),
                   "its place, loose in its folder")
    let rows = SidebarRowsBuilder.rows(for: ws, drag: s).filter { $0.id.section == .main && $0.id.kind != .create && $0.id.kind != .header }
    XCTAssertEqual(rows.map(\.debugID), ["folder.\(f.id.uuidString)", "tab.\(a.id.uuidString).main", "divider.\(dv.id.uuidString)",
                                         "divider.\(e.id.uuidString)", "tab.\(d.id.uuidString).main"],
                   "its row in its place, its pages hidden: nothing jumps")
    XCTAssertFalse(s.updateOverDivider(dv, fractionY: 0.5), "its own row: nothing changes")
    s.updateOverDivider(e, fractionY: 0.2)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: d, above: true, membership: FolderMembership(folderID: f.id)),
                   "the upper half of the one under it: right above it, the dragged one's place")
    s.updateHorizontal(fractionX: 0.9)
    XCTAssertEqual(s.draggedIsSubTab, false, "a divider isn't indented")
    s.leaveTargets()
    let off = SidebarRowsBuilder.rows(for: ws, drag: s).filter { $0.id.section == .main && $0.id.kind != .create && $0.id.kind != .header }
    XCTAssertEqual(off.map(\.debugID), rows.map(\.debugID), "off every target: its row in its place")
    s.updateOverDivider(e, fractionY: 0.2)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown, ["[F]", "a", "-D(b c)", "-E(d)"])
    XCTAssertTrue(effects.undoStack.isEmpty, "nothing moved: nothing to undo")
  }

  func testADividerDroppedBetweenTwoPagesGoesRightThereTakingNone() throws {
    let a = tab("a"); let a2 = tab("a2"); let b = tab("b"); let d = tab("d")
    let f = folder("F", dividers: ["D", "E"])
    put(a, in: f); put(a2, in: f); put(b, in: f, 0); put(d, in: f, 1)
    FolderLayout.normalize(ws)
    let (dv, e) = (f.dividers[0], f.dividers[1])
    let s = try XCTUnwrap(TabDragSession(draggingDivider: e))
    s.updateVertical(over: a2, fractionY: 0.2)
    let rows = SidebarRowsBuilder.rows(for: ws, drag: s).filter { $0.id.section == .main && $0.id.kind != .create && $0.id.kind != .header }
    XCTAssertEqual(Array(rows.map(\.debugID).prefix(6)), ["folder.\(f.id.uuidString)", "tab.\(a.id.uuidString).main",
                                                         "divider.\(e.id.uuidString)", "tab.\(a2.id.uuidString).main",
                                                         "divider.\(dv.id.uuidString)", "tab.\(b.id.uuidString).main"],
                   "its row right there, on the card")
    XCTAssertNotNil(rows[2].card)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown, ["[F]", "a", "-E(d)", "a2", "-D(b)"], "a2 stays loose")
    effects.performUndo()
    XCTAssertEqual(shown, ["[F]", "a", "a2", "-D(b)", "-E(d)"])
  }

  func testADividerMovedAboveAnotherTakesNoneOfItsPages() throws {
    // A divider moved above another doesn't take every page underneath with it.
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d")
    let f = folder("F", dividers: ["A", "B"])
    put(a, in: f, 0); put(b, in: f, 0); put(c, in: f, 1); put(d, in: f)
    FolderLayout.normalize(ws)
    let (da, db) = (f.dividers[0], f.dividers[1])
    let s = try XCTUnwrap(TabDragSession(draggingDivider: db))
    s.updateOverDivider(da, fractionY: 0.2)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: a, above: true, membership: FolderMembership(folderID: f.id)))
    s.updateOverDivider(da, fractionY: 0.8)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: d, above: true, membership: FolderMembership(folderID: f.id)),
                   "its lower half: right after it, never in it")
    s.updateVertical(over: a, fractionY: 0.2)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: d, above: true, membership: FolderMembership(folderID: f.id)), "nor among its pages")
    s.updateOverDivider(da, fractionY: 0.2)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown, ["[F]", "-B(c)", "-A(a b)", "d"])
  }

  func testADividerDraggedIntoAnotherFolderKeepsItsNameIconAndClosedState() throws {
    let a = tab("a"); let b = tab("b"); let x = tab("x"); let y = tab("y"); let side = tab("side")
    let f = folder("F", dividers: ["D"])
    let g = folder("G")
    put(a, in: f); put(b, in: f, 0); put(x, in: g); put(y, in: g); put(side, in: f, 0)
    side.displayInSideView = true
    FolderLayout.normalize(ws)
    let dv = f.dividers[0]
    dv.icon = "📚"
    dv.isCollapsed = true
    let s = try XCTUnwrap(TabDragSession(draggingDivider: dv))
    s.updateVertical(over: y, fractionY: 0.8)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown, ["[F]", "a", "[G]", "x", "y", "-D(b)"])
    XCTAssertTrue(dv.folder === g)
    XCTAssertEqual(f.dividers, [])
    XCTAssertEqual(dv.icon, "📚")
    XCTAssertTrue(dv.isCollapsed)
    XCTAssertEqual(side.membership, FolderMembership(folderID: g.id, dividerID: dv.id), "its page in the split screen goes with it")
    effects.performUndo()
    XCTAssertEqual(shown, ["[F]", "a", "-D(b)", "[G]", "x", "y"])
    XCTAssertEqual(side.membership, FolderMembership(folderID: f.id, dividerID: dv.id))
    XCTAssertTrue(dv.folder === f)
    XCTAssertEqual(g.dividers, [])
  }

  func testADividerDraggedOutOfItsFolderBecomesAFolderThere() throws {
    let p = tab("p"); let a = tab("a"); let b = tab("b"); tab("b1", parent: b); tab("q"); let away = tab("z")
    let f = folder("F", dividers: ["Reading"])
    put(a, in: f); put(b, in: f, 0); put(away, in: f, 0)
    // In the split screen now, still naming the divider: it comes back into it.
    away.displayInSideView = true
    FolderLayout.normalize(ws)
    let dv = f.dividers[0]
    dv.icon = "📚"
    let s = try XCTUnwrap(TabDragSession(draggingDivider: dv))
    s.updateVertical(over: p, fractionY: 0.2)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: p, above: true, membership: nil))
    let rows = SidebarRowsBuilder.rows(for: ws, drag: s).filter { $0.id.section == .main && $0.id.kind != .create && $0.id.kind != .header }
    XCTAssertEqual(rows.first?.debugID, "divider.\(dv.id.uuidString)", "its row right there")
    XCTAssertNil(rows.first?.card, "off the cards: it'd be a folder there")
    TabDropResolver.dropOnList(s, actions: actions)
    let made = try XCTUnwrap(ws.folders.first { $0 !== f })
    XCTAssertEqual(shown, ["[Reading]", "b", "b1", "p", "[F]", "a", "q"], "a folder there, with its pages")
    XCTAssertEqual(made.icon, "📚")
    XCTAssertEqual(f.dividers, [])
    XCTAssertEqual(away.membership, FolderMembership(folderID: made.id), "its page in the split screen goes with it")
    XCTAssertEqual(effects.toasts.last?.title, "Now a folder")
    effects.performUndo()
    XCTAssertEqual(ws.folders, [f])
    XCTAssertEqual(shown, ["p", "[F]", "a", "-Reading(b b1)", "q"])
  }

  /// The New Page button is the top of the pages: what's dropped on it goes first.
  func testAnUnnamedDividerDroppedOnTheNewPageRowIsANewFolderAtMainsTop() throws {
    let a = tab("a"); let b = tab("b"); tab("q")
    let f = folder("F", dividers: [""])
    put(a, in: f); put(b, in: f, 0)
    FolderLayout.normalize(ws)
    let s = try XCTUnwrap(TabDragSession(draggingDivider: f.dividers[0]))
    s.enterCreatePage(section: .main, in: ws)
    TabDropResolver.dropOnCreatePage(.main, session: s, actions: actions)
    XCTAssertEqual(shown, ["[\(PageFolder.defaultName)]", "b", "[F]", "a", "q"])
  }

  func testADividerHoldingEveryPageDroppedOnTheNewPageRowBecomesAFolder() throws {
    let a = tab("a"); let b = tab("b")
    let f = folder("F", dividers: ["D"])
    put(a, in: f, 0); put(b, in: f, 0)
    FolderLayout.normalize(ws)
    let dv = f.dividers[0]
    let s = try XCTUnwrap(TabDragSession(draggingDivider: dv))
    s.enterCreatePage(section: .main, in: ws)
    XCTAssertNil(s.draggedPosition, "no other page to place it by: the button is the target")
    XCTAssertEqual(s.hoveredTarget, .createPage(.main))
    TabDropResolver.dropOnCreatePage(.main, session: s, actions: actions)
    XCTAssertEqual(shown, ["[F]", "[D]", "a", "b"], "its emptied folder stays above it")
  }

  func testADividerDroppedOnAClosedFolderGoesAtItsEnd() throws {
    let a = tab("a"); let b = tab("b"); let x = tab("x"); let y = tab("y")
    let f = folder("F", dividers: ["D"])
    let g = folder("G", dividers: ["GD"])
    put(a, in: f); put(b, in: f, 0); put(x, in: g); put(y, in: g, 0)
    FolderLayout.normalize(ws)
    g.isCollapsed = true
    let dv = f.dividers[0]
    let s = try XCTUnwrap(TabDragSession(draggingDivider: dv))
    s.updateOverFolder(g, fractionY: 0.5)
    XCTAssertEqual(s.draggedPosition?.membership, FolderMembership(folderID: g.id))
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(g.dividers.map(\.name), ["GD", "D"])
    XCTAssertTrue(FolderLayout.divider(of: b) === dv)
    XCTAssertTrue(g.isCollapsed, "it stays closed")
  }

  func testADividerDroppedOnAnEmptyFolderGoesInIt() throws {
    let a = tab("a"); let b = tab("b")
    let f = folder("F", dividers: ["D"])
    let e = folder("E")
    put(a, in: f); put(b, in: f, 0)
    FolderLayout.normalize(ws)
    let dv = f.dividers[0]
    let s = try XCTUnwrap(TabDragSession(draggingDivider: dv))
    XCTAssertTrue(s.updateOverFolder(e, fractionY: 0.5))
    XCTAssertEqual(s.hoveredTarget, .folder(e.id))
    TabDropResolver.dropIntoFolder(e, session: s, actions: actions)
    XCTAssertEqual(shown, ["[F]", "a", "[E]", "-D(b)"])
  }

  func testADraggedFolderOrDividerShowsAfterAPagesSubpagesNotBetweenThem() throws {
    let x = tab("x"); let x1 = tab("x1", parent: x); let y = tab("y"); let b = tab("b"); let c = tab("c")
    let g = folder("G")
    let f = folder("F", dividers: ["D"])
    put(x, in: g); put(y, in: g); put(b, in: f); put(c, in: f, 0)
    FolderLayout.normalize(ws)
    for s in [try XCTUnwrap(TabDragSession(draggingFolder: f)), try XCTUnwrap(TabDragSession(draggingDivider: f.dividers[0]))] {
      s.updateVertical(over: x, fractionY: 0.8)
      XCTAssertEqual(s.draggedPosition, DropSlot(tab: y, above: true, membership: FolderMembership(folderID: g.id)), "below x1")
      XCTAssertFalse(s.updateVertical(over: x1, fractionY: 0.3), "the same place: no new haptic")
      XCTAssertFalse(s.updateVertical(over: y, fractionY: 0.3))
      let rows = SidebarRowsBuilder.rows(for: ws, drag: s).filter { $0.id.section == .main && $0.id.kind != .create && $0.id.kind != .header }
      XCTAssertEqual(rows.map(\.debugID).firstIndex(of: "tab.\(x1.id.uuidString).main"), 2, "x1 stays under x")
    }
    let s = try XCTUnwrap(TabDragSession(draggingDivider: f.dividers[0]))
    s.updateVertical(over: x1, fractionY: 0.3)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown, ["[G]", "x", "x1", "-D(c)", "y", "[F]", "b"])
  }

  func testAnEmptyDividerCantBeDragged() {
    tab("a")
    XCTAssertNil(TabDragSession(draggingDivider: folder("F", dividers: ["D"]).dividers[0]))
  }

  // MARK: Main's end, the split screen, empty folders

  func testTheNewPageRowIsMainsTopOutsideTheFirstFolder() throws {
    let a = tab("a"); let b = tab("b"); let c = tab("c")
    let f = folder("F")
    put(a, in: f); put(b, in: f)
    FolderLayout.normalize(ws)
    let s = TabDragSession(draggingTab: c)
    s.enterCreatePage(section: .main, in: ws)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: a, above: true, membership: nil))
    TabDropResolver.dropOnCreatePage(.main, session: s, actions: actions)
    XCTAssertEqual(shown, ["c", "[F]", "a", "b"], "a page goes above the folder, not in it")
    let g = folder("G")
    put(c, in: g)
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown, ["[G]", "c", "[F]", "a", "b"])
    let fs = try XCTUnwrap(TabDragSession(draggingFolder: f))
    fs.enterCreatePage(section: .main, in: ws)
    TabDropResolver.dropOnCreatePage(.main, session: fs, actions: actions)
    XCTAssertEqual(shown, ["[F]", "a", "b", "[G]", "c"], "a folder goes there, still a folder")
  }

  func testAPageDroppedInTheSplitScreenKeepsItsFolder() {
    let a = tab("a"); let b = tab("b"); let side = tab("s")
    side.displayInSideView = true
    let f = folder("F")
    put(a, in: f); put(b, in: f)
    FolderLayout.normalize(ws)
    let s = TabDragSession(draggingTab: b)
    s.updateVertical(over: side, fractionY: 0.8)
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertTrue(b.displayInSideView)
    XCTAssertEqual(b.folderID, f.id, "kept for when it comes back")
    actions.toggleTabInSideView(b)
    XCTAssertTrue(FolderLayout.folder(of: b) === f)
    _ = a
  }

  func testAPageBackFromTheSplitScreenJoinsItsFolderWhereItIsNow() {
    let docs = tab("docs"); let notes = tab("notes"); let r = tab("r"); let mail = tab("mail")
    let work = folder("Work", dividers: ["D"]); let home = folder("Home")
    put(docs, in: work); put(notes, in: work); put(r, in: work, 0); put(mail, in: home)
    FolderLayout.normalize(ws)
    actions.toggleTabInSideView(docs)
    // Work moved under Home while docs was away.
    actions.moveTab(notes, relativeTo: mail, isAbove: false)
    actions.moveTab(r, relativeTo: notes, isAbove: false)
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown, ["[Home]", "mail", "[Work]", "notes", "-D(r)"])
    actions.toggleTabInSideView(docs)
    XCTAssertEqual(shown, ["[Home]", "mail", "[Work]", "notes", "-D(r)", "docs"], "at the folder's end, the folder stays")
  }

  /// ⇧→ then ⇧← (a round trip): back right after the page that was above it in its folder, wherever that page is now;
  /// with that one gone from the folder, right before the one below; with neither, first if it was first, as the place
  /// a drag-in or a move without a trip takes (above) is the end.
  func testAFolderPageBackFromItsRoundTripGoesBetweenItsNeighbors() {
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d"); let mail = tab("mail")
    let work = folder("Work"); let home = folder("Home")
    put(a, in: work); put(b, in: work); put(c, in: work); put(d, in: work); put(mail, in: home)
    FolderLayout.normalize(ws)
    actions.toggleTabInSideView(b, roundTrip: true)
    // Work moved under Home while b was away.
    actions.moveTab(a, relativeTo: mail, isAbove: false)
    actions.moveTab(c, relativeTo: a, isAbove: false)
    actions.moveTab(d, relativeTo: c, isAbove: false)
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown, ["[Home]", "mail", "[Work]", "a", "c", "d"])
    actions.toggleTabInSideView(b, roundTrip: true)
    XCTAssertEqual(shown, ["[Home]", "mail", "[Work]", "a", "b", "c", "d"], "after a, not at the folder's end")
    // a moved to the folder's end meanwhile: after a there.
    actions.toggleTabInSideView(b, roundTrip: true)
    actions.moveTab(a, relativeTo: d, isAbove: false)
    FolderLayout.normalize(ws)
    actions.toggleTabInSideView(b, roundTrip: true)
    XCTAssertEqual(shown, ["[Home]", "mail", "[Work]", "c", "d", "a", "b"])
    // c was first, and d (below it) left the folder: first again.
    actions.toggleTabInSideView(c, roundTrip: true)
    put(d, in: nil)
    FolderLayout.normalize(ws)
    actions.toggleTabInSideView(c, roundTrip: true)
    XCTAssertEqual(FolderLayout.pages(in: work).map(\.title), ["c", "a", "b"])
  }

  /// A pinned page in a folder under the hairline (data from before the Pinned section, or a Mac on an earlier build),
  /// back from the split screen with its pin (⇧→ then ⇧←: the trip gives back the pin the split screen took): it shows
  /// on its lock's side, above the hairline, out of that folder (`PinnedSection`).
  func testAPinnedPageBackFromTheSplitScreenLeavesAFolderUnderTheHairline() {
    let mail = tab("mail"); let docs = tab("docs"); let notes = tab("notes")
    docs.pinned = true
    let home = folder("Home"); let work = folder("Work")
    put(mail, in: home); put(docs, in: work); put(notes, in: work)
    FolderLayout.normalize(ws)
    actions.toggleTabInSideView(docs, roundTrip: true)
    XCTAssertFalse(docs.pinned, "nothing is pinned in the split screen")
    actions.toggleTabInSideView(docs, roundTrip: true)
    XCTAssertTrue(docs.pinned)
    XCTAssertNil(docs.membership)
    XCTAssertEqual(shown, ["docs", "[Home]", "mail", "[Work]", "notes"])
  }

  func testAnEmptyFolderStaysWhereItShowsWhenThePageBeforeItGoesIn() throws {
    tab("a"); let l = tab("l")
    let f = try XCTUnwrap(actions.createFolder(in: ws, name: "F"))
    tab("n")
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown, ["a", "l", "[F]", "n"])
    let s = TabDragSession(draggingTab: l)
    s.enter(.folder(f.id))
    TabDropResolver.dropIntoFolder(f, session: s, actions: actions)
    XCTAssertEqual(shown, ["a", "[F]", "l", "n"], "where it showed during the drag")
  }

  func testAnEmptiedFolderStaysWhereItWasAfterPagesUnderItClose() async {
    let x = tab("x"); let b = tab("b"); tab("c")
    let f = folder("F")
    put(x, in: f)
    FolderLayout.normalize(ws)
    actions.removingTab(b)
    await settle()
    actions.removingTab(x)
    await settle()
    XCTAssertEqual(shown, ["[F]", "c"])
  }

  func testAnEmptyFolderAtTheTopStaysThereWhenTheFolderUnderItIsDroppedOnIt() throws {
    let p1 = tab("p1"); let p2 = tab("p2"); tab("q")
    let e = folder("E")
    let f = folder("F")
    put(p1, in: f); put(p2, in: f)
    e.anchor = FolderAnchor(before: p1.id)
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown, ["[E]", "[F]", "p1", "p2", "q"])
    let s = try XCTUnwrap(TabDragSession(draggingFolder: f))
    XCTAssertTrue(s.updateOverFolder(e, fractionY: 0.5))
    XCTAssertEqual(s.hoveredTarget, .folder(e.id), "no pages: its drop area")
    TabDropResolver.dropIntoFolder(e, session: s, actions: actions)
    XCTAssertEqual(shown, ["[E]", "-F(p1 p2)", "q"], "where it showed")
  }

  func testAnEmptyFolderAtTheTopTakesThePageUnderItInPlace() {
    let b = tab("b"); tab("c")
    let e = folder("E")
    e.anchor = FolderAnchor(before: b.id)
    FolderLayout.normalize(ws)
    actions.move([b], into: e)
    XCTAssertEqual(shown, ["[E]", "b", "c"])
  }

  func testUndoingAMergePutsAnEmptyFolderBackToo() {
    let a = tab("a"); tab("p"); let x = tab("x")
    let e = folder("E")
    let f = folder("F")
    let g = folder("G")
    put(a, in: f); put(x, in: g)
    e.anchor = FolderAnchor(before: a.id)
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown, ["[E]", "[F]", "a", "p", "[G]", "x"])
    actions.mergeFolder(f, into: g)
    effects.performUndo()
    XCTAssertEqual(shown, ["[E]", "[F]", "a", "p", "[G]", "x"])
  }

  /// Lets the folder normalizing a change scheduled on the main queue run (`Workspace.scheduleFolderNormalize`).
  private func settle() async {
    let done = expectation(description: "main queue")
    DispatchQueue.main.async { done.fulfill() }
    await fulfillment(of: [done], timeout: 1)
  }

  func testMarkingAFolderAsDoneClosesAPinnedPagesUnpinnedSubpages() throws {
    let a = tab("a"); let a1 = tab("a1", parent: a)
    let f = folder("F")
    put(a, in: f)
    a.pinned = true
    actions.requestMarkFolderAsDone(f)
    XCTAssertEqual(effects.confirmations.last?.title, "Mark 1 page as done?")
    try XCTUnwrap(effects.confirmations.last?.buttons.first { $0.style == .main }).action()
    XCTAssertEqual(order, ["a"], "its subpage closed, it stays")
    XCTAssertEqual(ws.folders, [f])
    let asked = effects.confirmations.count
    actions.requestMarkFolderAsDone(f)
    XCTAssertEqual(effects.confirmations.count, asked, "only locked pages: nothing to ask about")
    _ = a1
  }

  /// The question before a folder's pages close offers Undo, except where an incognito workspace closes with them.
  func testMarkingAFolderAsDoneSaysItCanBeUndoneOnlyWhenItCan() {
    let a = tab("a"); let f = folder("F")
    put(a, in: f)
    func says() -> Bool {
      actions.requestMarkFolderAsDone(f)
      return effects.confirmations.last?.message.contains("undo") == true
    }
    XCTAssertTrue(says())
    ws.isPrivate = true
    ws.closesWhenEmpty = true
    XCTAssertFalse(says())
    let child = tab("a1", parent: a)
    XCTAssertFalse(says(), "a subpage goes with its page")
    child.pinned = true
    XCTAssertTrue(says(), "a pinned subpage stays, and the workspace with it")
    child.pinned = false
    child.displayInSideView = true
    XCTAssertTrue(says(), "so does one in the other section")
    child.displayInSideView = false
    tab("b")
    XCTAssertTrue(says(), "another page keeps the workspace")
  }

  // MARK: Folder actions (Copy All Links, Paste Link into Folder, Move to a folder anywhere)

  func testCopyAllLinksListsTheFoldersPagesAndSubpagesInOrderWithoutNewPages() {
    let a = tab("a"); let b = tab("b"); _ = tab("b1", parent: b); _ = tab("out")
    let fresh = Fixture.tab(BrowserTab.newPageURL.absoluteString, title: "New Page", in: ws)
    let f = folder("F", dividers: ["D"])
    put(a, in: f); put(b, in: f, 0); put(fresh, in: f)
    FolderLayout.normalize(ws)
    XCTAssertEqual(actions.links(in: f).map(\.absoluteString), ["https://a.com", "https://b.com", "https://b1.com"])
    XCTAssertEqual(actions.links(in: f, divider: f.dividers[0]).map(\.absoluteString), ["https://b.com", "https://b1.com"], "a divider: only its pages")
  }

  func testPastingALinkIntoAFolderAddsThatPageAtItsEndShownAndOpensTheFolder() throws {
    let a = tab("a"); _ = tab("b")
    let f = folder("F", dividers: ["D"])
    put(a, in: f)
    f.isCollapsed = true
    let page = try XCTUnwrap(actions.newPage(in: f, url: URL(string: "https://pasted.com")!))
    XCTAssertEqual(page.url?.absoluteString, "https://pasted.com")
    XCTAssertTrue(FolderLayout.folder(of: page) === f)
    XCTAssertTrue(FolderLayout.rootPages(in: f).last === page, "at its end")
    XCTAssertTrue(FolderLayout.pages(under: f.dividers[0]).isEmpty, "loose, not in the divider")
    XCTAssertFalse(f.isCollapsed)
    XCTAssertTrue(ws.primaryTab === page, "shown")
    let underDivider = try XCTUnwrap(actions.newPage(in: f, divider: f.dividers[0], url: URL(string: "https://two.com")!))
    XCTAssertTrue(FolderLayout.pages(under: f.dividers[0]) == [underDivider])
  }

  func testMovingPagesToAFolderInAnotherWorkspaceBringsThemOverWithTheirSubpages() {
    let a = tab("a"); let a1 = tab("a1", parent: a); _ = tab("b")
    let other = Fixture.workspace("Other", in: library)
    let x = Fixture.tab("https://x.com", title: "x", in: other)
    let g = PageFolder(name: "G")
    other.insertFolder(g)
    x.setMembership(FolderMembership(folderID: g.id))
    actions.move([a], into: g)
    XCTAssertTrue(a.workspace === other && a1.workspace === other)
    XCTAssertEqual(FolderLayout.pages(in: g).map { $0.title ?? "" }, ["x", "a", "a1"])
    XCTAssertEqual(order, ["b"])
  }

  func testUndoingAMoveToAnotherWorkspacesFolderPutsThePageBackInItsOwnFolder() {
    let a = tab("a"); let a1 = tab("a1", parent: a); _ = tab("b")
    let f = folder("F", dividers: ["D"])
    put(a, in: f, 0)
    FolderLayout.normalize(ws)
    let other = Fixture.workspace("Other", in: library)
    let g = PageFolder(name: "G")
    other.insertFolder(g)
    actions.move([a], into: g)
    XCTAssertTrue(FolderLayout.folder(of: a) === g)
    // One undo, as `UndoStack` runs it: the top entry, then down its chain.
    var entries = effects.undoStack
    while let entry = entries.popLast() {
      entry.undo()
      if !entry.stack { break }
    }
    XCTAssertTrue(a.workspace === ws && a1.workspace === ws)
    XCTAssertTrue(FolderLayout.folder(of: a) === f && FolderLayout.divider(of: a) === f.dividers[0], "back under its divider")
    XCTAssertTrue(FolderLayout.folder(of: a1) === f)
  }

  /// A page moved to another workspace (its tile, Move to) leaves its folder, which is its old workspace's: moved back
  /// it's loose, before a relaunch as after one. Undo puts it back in.
  func testAPageMovedToAnotherWorkspaceLeavesItsFolderAndUndoPutsItBack() {
    let a = tab("a"); let a1 = tab("a1", parent: a); tab("b")
    let f = folder("F")
    put(a, in: f)
    FolderLayout.normalize(ws)
    let other = Fixture.workspace("Other", in: library)
    actions.moveTab(a, to: other)
    XCTAssertNil(a.folderID)
    XCTAssertNil(a1.folderID)
    actions.moveTab(a, to: ws)
    XCTAssertNil(FolderLayout.folder(of: a), "back as a loose page")
    effects.performUndo()
    effects.performUndo()
    XCTAssertTrue(a.workspace === ws)
    XCTAssertTrue(FolderLayout.folder(of: a) === f && FolderLayout.folder(of: a1) === f, "Undo: back in its folder")
  }

  func testMovingPagesAsANewDividerIntoAnotherWorkspacesFolder() throws {
    let a = tab("a")
    let other = Fixture.workspace("Other", in: library)
    let g = PageFolder(name: "G")
    other.insertFolder(g)
    let divider = try XCTUnwrap(actions.moveAsDivider([a], into: g))
    XCTAssertTrue(a.workspace === other)
    XCTAssertEqual(FolderLayout.pages(under: divider), [a])
  }

  // MARK: Filing one page by name (dew tab move --folder, --out-of-folder)

  /// Into a folder: at its end with its subpages, as a drop on the folder's row; out: right under it. Each one Undo step;
  /// a page already where it's asked to go makes none.
  func testFilingAPageIntoAFolderAndOutAgainEachUndoLikeADrop() {
    let a = tab("a"); let a1 = tab("a1", parent: a); let b = tab("b"); let c = tab("c")
    let f = folder("F")
    put(b, in: f); put(c, in: f)
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown, ["a", "a1", "[F]", "b", "c"])

    XCTAssertTrue(actions.file(a, into: f))
    XCTAssertEqual(shown, ["[F]", "b", "c", "a", "a1"])
    XCTAssertTrue(FolderLayout.folder(of: a1) === f, "its subpage with it")
    XCTAssertEqual(effects.undoStack.count, 1)
    effects.performUndo()
    XCTAssertEqual(shown, ["a", "a1", "[F]", "b", "c"], "Undo: back where it was, out of the folder")
    XCTAssertNil(a.folderID)

    XCTAssertTrue(actions.fileOutOfFolder(b))
    XCTAssertEqual(shown, ["a", "a1", "[F]", "c", "b"], "out: right under its folder")
    XCTAssertNil(b.folderID)
    effects.performUndo()
    XCTAssertEqual(shown, ["a", "a1", "[F]", "b", "c"], "Undo: back in the folder, in its place")

    XCTAssertTrue(actions.file(b, into: f), "already in it")
    XCTAssertTrue(actions.fileOutOfFolder(a), "already in none")
    XCTAssertTrue(effects.undoStack.isEmpty, "neither made an Undo step")
  }

  /// What a drop would change besides where the page shows is refused, and nothing moves: a folder of another workspace,
  /// a subpage (it shows with its page), across the hairline (the drop would pin or unpin it), a favorite.
  func testFilingRefusesWhatADropWouldChangeBesidesWhereThePageShows() throws {
    let a = tab("a"); let a1 = tab("a1", parent: a); let p = tab("p")
    p.pinned = true
    let f = folder("F")
    let pinnedFolder = PageFolder(name: "P", isPinned: true)
    ws.insertFolder(pinnedFolder)
    let other = Fixture.workspace("Other", in: library)
    let g = PageFolder(name: "G")
    other.insertFolder(g)
    let favorite = try XCTUnwrap(actions.addFavorite(url: URL(string: "https://favorite.com")!, title: "Favorite", open: false))

    XCTAssertEqual(actions.folderFilingRefusal(a, into: g), .otherWorkspace)
    XCTAssertEqual(actions.folderFilingRefusal(a1, into: f), .subpage(parent: a.id))
    XCTAssertEqual(actions.folderFilingRefusal(p, into: f), .acrossHairline(pagePinned: true))
    XCTAssertEqual(actions.folderFilingRefusal(a, into: pinnedFolder), .acrossHairline(pagePinned: false))
    XCTAssertEqual(actions.folderFilingRefusal(favorite), .favorite)
    XCTAssertNil(actions.folderFilingRefusal(p, into: pinnedFolder), "a pinned page into a pinned folder")

    for (page, folder) in [(a, g), (a1, f), (p, f), (a, pinnedFolder)] {
      XCTAssertFalse(actions.file(page, into: folder), "\(page.title ?? "") into \(folder.name)")
    }
    XCTAssertFalse(actions.fileOutOfFolder(a1))
    XCTAssertTrue(a.workspace === ws && a.folderID == nil && a1.folderID == nil, "nothing moved")
    XCTAssertTrue(p.pinned && p.folderID == nil, "still pinned, in no folder")
    XCTAssertTrue(effects.undoStack.isEmpty)
  }

  // MARK: Moving a folder to another workspace

  /// One Undo, as `UndoStack` runs it: the top step, then down its chain. Its title.
  @discardableResult
  private func undoOnce() -> String? { effects.performUndo() }

  /// "Move to ▸ a workspace" on a folder: it arrives whole (name, icon, closed, dividers, pages in order with their
  /// subpages) at the end of the target's Main, leaves the source, with one toast; one Undo puts it all back, and the
  /// Undo is the folder's ("Move Folder"). A split screen page that named it stays where it is, outside folders, and
  /// is back in it after the Undo.
  func testAFolderMovesToAnotherWorkspaceWholeAndOneUndoPutsItBack() {
    let x = tab("x"); let a = tab("a"); let a1 = tab("a1", parent: a); let b = tab("b"); let c = tab("c"); tab("y")
    let side = tab("s")
    let f = folder("F", dividers: ["D"])
    f.icon = "📁"
    f.isCollapsed = true
    put(a, in: f); put(b, in: f, 0); put(c, in: f); put(side, in: f)
    side.displayInSideView = true
    // A split-screen subpage of a folder page: it can't go (`canMove`), and is let go of by its page.
    let cs = tab("cs", parent: c)
    cs.displayInSideView = true
    put(cs, in: f)
    FolderLayout.normalize(ws)
    let before = shown
    XCTAssertEqual(before, ["x", "[F]", "a", "a1", "-D(b)", "c", "y"])
    let other = Fixture.workspace("Other", in: library)
    Fixture.tab("https://o.com", title: "o", in: other)
    let toasts = effects.toasts.count

    XCTAssertTrue(actions.moveFolder(f, to: other))
    XCTAssertTrue(f.workspace === other)
    XCTAssertTrue(ws.folders.isEmpty)
    XCTAssertEqual(shown(other), ["o", "[F]", "a", "a1", "-D(b)", "c"], "at the end of Main, its pages in their order")
    XCTAssertEqual(shown, ["x", "y"])
    XCTAssertTrue(f.isCollapsed && f.icon == "📁" && f.name == "F", "as it was")
    XCTAssertTrue(a1.workspace === other && FolderLayout.folder(of: a1) === f, "a subpage with its page")
    XCTAssertTrue(side.workspace === ws && side.folderID == nil, "a split screen page stays, outside folders")
    XCTAssertTrue(cs.workspace === ws && cs.parent == nil, "a split-screen subpage stays, on its own")
    XCTAssertNil(cs.folderID, "and outside folders: it never rejoins the folder if it comes back")
    XCTAssertEqual(effects.toasts.count, toasts + 1, "one toast for the folder")
    XCTAssertEqual(effects.toasts.last?.title, "Folder moved to \(other.titleWithIcon())")
    // Each page that went (with its subpages) is asked to open again in its new workspace's profile, at once.
    let reopened = { Set(self.effects.reopenRequests.flatMap { $0 }.map { $0.title ?? "" }) }
    XCTAssertEqual(reopened(), ["a", "a1", "b", "c"])
    let asked = effects.reopenRequests.count

    XCTAssertEqual(undoOnce(), "Folder moved")
    XCTAssertTrue(effects.undoStack.isEmpty, "one Undo for it all")
    XCTAssertTrue(f.workspace === ws && other.folders.isEmpty)
    XCTAssertEqual(shown, before)
    XCTAssertEqual(shown(other), ["o"])
    XCTAssertEqual(Set(effects.reopenRequests.dropFirst(asked).flatMap { $0 }.map { $0.title ?? "" }), ["a", "a1", "b", "c"],
                   "and again in the old one once back")
    XCTAssertEqual(side.folderID, f.id, "the split screen page is in it again")
    XCTAssertEqual(cs.folderID, f.id, "the split-screen subpage too")
    XCTAssertTrue(f.isCollapsed)
    _ = x
  }

  /// The page shown is in the folder: the workspace shows the nearest page outside it, the folder's other pages are
  /// never shown on the way (they'd wake), and the target keeps the folder's order. Undo shows that page again.
  func testMovingTheFolderOfThePageShownShowsAPageOutsideItAndUndoShowsItAgain() throws {
    let x = tab("x"); let a = tab("a"); let b = tab("b"); let c = tab("c"); let y = tab("y")
    let f = folder("F")
    put(a, in: f); put(b, in: f); put(c, in: f)
    FolderLayout.normalize(ws)
    actions.goToTab(b)
    XCTAssertTrue(ws.primaryTab === b)
    let other = Fixture.workspace("Other", in: library)
    // A page shown is stamped (`lastAccessed`): the folder's others never are on the way.
    a.lastAccessed = nil
    c.lastAccessed = nil
    XCTAssertTrue(actions.moveFolder(f, to: other))
    XCTAssertTrue(ws.primaryTab === x || ws.primaryTab === y, "a page outside the folder: \(String(describing: ws.primaryTab?.title))")
    XCTAssertNil(a.lastAccessed, "no other page of the folder shown on the way")
    XCTAssertNil(c.lastAccessed, "no other page of the folder shown on the way")
    XCTAssertEqual(shown(other), ["[F]", "a", "b", "c"], "in its order, though the page shown went last")
    undoOnce()
    XCTAssertTrue(ws.primaryTab === b, "Undo shows it again")
    XCTAssertEqual(shown, ["x", "[F]", "a", "b", "c", "y"])

    // Gone to in the other workspace, one of its pages shown there: Undo takes it back, and the other workspace shows
    // what it showed before, not a page that is no longer its own.
    let o = Fixture.tab("https://o.com", title: "o", in: other)
    actions.setPrimary(o, in: other)
    XCTAssertTrue(actions.moveFolder(f, to: other))
    actions.goToWorkspace(other)
    actions.goToTab(a)
    XCTAssertTrue(other.primaryTab === a)
    undoOnce()
    XCTAssertTrue(a.workspace === ws)
    XCTAssertTrue(other.primaryTab === o, "the other workspace shows its own page again: \(String(describing: other.primaryTab?.title))")

    // The page shown is an unused New Page of the folder: it goes as one left behind does, not with the folder.
    actions.goToWorkspace(ws)
    let fresh = try XCTUnwrap(actions.newPage(in: f, openCommandBar: false))
    XCTAssertTrue(ws.primaryTab === fresh)
    XCTAssertTrue(actions.moveFolder(f, to: other))
    XCTAssertTrue(fresh.liveState.pendingDeletion, "removed")
    XCTAssertFalse(other.tabs.contains { $0 === fresh })
    XCTAssertTrue(ws.primaryTab === x || ws.primaryTab === y, "a page outside the folder: \(String(describing: ws.primaryTab?.title))")
  }

  /// The page shown has subpages, or is one, and leaves with them: its folder moved, or the page with its subpages. The
  /// nearest page staying in sight takes its pane (left to the page move, it went to the subpage leaving with it, or
  /// emptied), never one in a closed folder, and no other leaving page is shown on the way. Gone to in the other
  /// workspace, the page shown there, Undo puts it back and the other workspace shows what it showed before, not a page
  /// that is no longer its own.
  func testMovingAShownPageWithSubpagesOrAShownSubpageShowsTheNearestPageStayingAndUndoPutsBothBack() {
    let x = tab("x"); let a = tab("a"); let a1 = tab("a1", parent: a); let b = tab("b"); let b1 = tab("b1", parent: b)
    let h = tab("h"); let y = tab("y")
    let f = folder("F")
    put(a, in: f); put(a1, in: f); put(b, in: f); put(b1, in: f)
    let g = folder("G")
    put(h, in: g)
    g.isCollapsed = true
    FolderLayout.normalize(ws)
    let other = Fixture.workspace("Other", in: library)
    let o = Fixture.tab("https://o.com", title: "o", in: other)
    // (what moves, the page shown, the page the workspace shows after, the page its Undo shows). Past the moving pages
    // the closed folder G comes first: its page h is skipped for y.
    let rows: [(move: BrowserTab?, shown: BrowserTab, after: BrowserTab, undoShows: BrowserTab)] = [
      (nil, a, y, a), (nil, a1, y, a1),
      (a, a, b, a), (a, a1, b, a),
      (b, b, y, b),
    ]
    for row in rows {
      let name = "\(row.move?.title.map { "page \($0)" } ?? "folder") moved, \(row.shown.title ?? "") shown"
      actions.goToWorkspace(ws)
      actions.goToTab(row.shown)
      actions.setPrimary(o, in: other)
      XCTAssertTrue(ws.primaryTab === row.shown, name)
      let leaving = row.move.map { [$0] + $0.childTabs } ?? [a, a1, b, b1]
      for page in leaving + [h] where page !== row.shown { page.lastAccessed = nil }
      if let page = row.move { actions.moveTab(page, to: other) } else { XCTAssertTrue(actions.moveFolder(f, to: other), name) }
      XCTAssertTrue(leaving.allSatisfy { $0.workspace === other }, name)
      XCTAssertTrue(ws.primaryTab === row.after, "\(name): the nearest page staying in sight, not \(String(describing: ws.primaryTab?.title))")
      for page in leaving + [h] where page !== row.shown {
        XCTAssertNil(page.lastAccessed, "\(name): \(page.title ?? "") not shown on the way")
      }
      actions.goToWorkspace(other)
      actions.goToTab(row.shown)
      XCTAssertTrue(other.primaryTab === row.shown, name)
      undoOnce()
      XCTAssertTrue(leaving.allSatisfy { $0.workspace === ws }, name)
      XCTAssertTrue(other.primaryTab === o, "\(name): the other workspace shows its own page again, not \(String(describing: other.primaryTab?.title))")
      XCTAssertTrue(ws.primaryTab === row.undoShows, "\(name): Undo shows \(row.undoShows.title ?? "")")
      XCTAssertEqual(shown, ["x", "[F]", "a", "a1", "b", "b1", "[G]", "h", "y"], name)
    }
    _ = x
  }

  /// Where a folder can't go, as a page can't: across the private browsing boundary, into Agents or the tour's
  /// Playground, an archived workspace, its own; nor out of Agents, nor with one of the tour's practice pages in it.
  func testAFolderMovesOnlyWhereEachOfItsPagesCould() {
    let a = tab("a")
    let f = folder("F")
    put(a, in: f)
    let other = Fixture.workspace("Other", in: library)
    let incognito = Fixture.workspace("Secret", in: library)
    incognito.isPrivate = true
    let archived = Fixture.workspace("Old", in: library)
    archived.archivedTimestamp = Date()
    let agents = actions.ensureAgents()
    let playground = Fixture.workspace("Playground", in: library, id: Workspace.playgroundWorkspaceID)
    XCTAssertTrue(actions.canMoveFolder(f, to: other))
    for (target, why) in [(ws!, "its own"), (incognito, "incognito"), (archived, "archived"), (agents, "Agents"),
                          (playground, "the Playground")] {
      XCTAssertFalse(actions.canMoveFolder(f, to: target), why)
      XCTAssertFalse(actions.moveFolder(f, to: target), why)
    }
    XCTAssertFalse(actions.folderMoveTargets(f).contains { $0 === incognito || $0 === agents || $0 === playground || $0 === ws })
    XCTAssertTrue(actions.folderMoveTargets(f).contains { $0 === other })
    XCTAssertTrue(f.workspace === ws && a.workspace === ws)

    let practice = Fixture.tab(PlaygroundPages.addressPrefix + "x", title: "practice", in: ws)
    put(practice, in: f)
    XCTAssertFalse(actions.canMoveFolderOut(f))
    XCTAssertFalse(actions.canMoveFolder(f, to: other), "the tour's practice pages stay in the Playground")

    let thread = PageFolder(name: "Thread")
    agents.insertFolder(thread)
    Fixture.tab("https://t.com", title: "t", in: agents).setMembership(FolderMembership(folderID: thread.id))
    XCTAssertFalse(actions.canMoveFolderOut(thread))
    XCTAssertFalse(actions.canMoveFolder(thread, to: other), "a thread's folder goes with its thread")

    // An incognito folder goes to incognito workspaces only.
    let secret = PageFolder(name: "S")
    incognito.insertFolder(secret)
    let more = Fixture.workspace("More secret", in: library)
    more.isPrivate = true
    XCTAssertTrue(actions.canMoveFolder(secret, to: more))
    XCTAssertFalse(actions.canMoveFolder(secret, to: other))
  }

  /// An empty folder moves too: at the end of the target's Main, after its last page.
  func testAnEmptyFolderMovesToTheEndOfTheTargetsMain() {
    tab("a")
    let f = folder("Empty")
    let other = Fixture.workspace("Other", in: library)
    let o = Fixture.tab("https://o.com", title: "o", in: other)
    XCTAssertTrue(actions.moveFolder(f, to: other))
    XCTAssertEqual(shown(other), ["o", "[Empty]"])
    XCTAssertEqual(f.anchor, FolderAnchor(after: o.id))
    undoOnce()
    XCTAssertTrue(f.workspace === ws)
    XCTAssertTrue(other.folders.isEmpty)
  }

  /// "Move to ▸ Create new workspace": a workspace named after the folder (its emoji too), the folder in it, gone to.
  func testMovingAFolderToANewWorkspaceNamesItAfterTheFolder() throws {
    let a = tab("a"); tab("b")
    let f = folder("Trip")
    f.icon = "🧭"
    put(a, in: f)
    let made = try XCTUnwrap(actions.moveFolderToNewWorkspace(f))
    XCTAssertEqual(made.title, "Trip")
    XCTAssertEqual(made.icon, "🧭")
    XCTAssertTrue(f.workspace === made && a.workspace === made)
    XCTAssertTrue(library.currentWorkspace === made)
  }

  func testAPastedLinkIsOneWebAddress() {
    XCTAssertEqual(SearchNavigation.link(fromPasted: "  example.com/a\n")?.absoluteString, "https://example.com/a")
    XCTAssertEqual(SearchNavigation.link(fromPasted: "http://x.org")?.absoluteString, "http://x.org")
    XCTAssertNil(SearchNavigation.link(fromPasted: "hello world"))
    XCTAssertNil(SearchNavigation.link(fromPasted: "two links.com three.com"))
    XCTAssertNil(SearchNavigation.link(fromPasted: "mailto:me@x.com"))
    XCTAssertNil(SearchNavigation.link(fromPasted: ""))
  }

  /// Linear `FolderLayout.normalize` preserves leading, trailing, attached, and interleaved Side tabs,
  /// groups folders/dividers/pinned sections and subpages identically to sequential family moves, and is idempotent.
  func testNormalizeMatchesReferenceAcrossPinnedFoldersDividersSubpagesAndSideTabs() {
    func side(_ n: String, attachedTo main: BrowserTab? = nil) -> BrowserTab {
      let t = tab(n)
      t.displayInSideView = true
      t.attachedToID = main?.id
      return t
    }
    let s0 = side("s0")
    let a = tab("a")
    let s1 = side("s1")
    let a1 = tab("a1", parent: a)
    let b = tab("b")
    let s2 = side("s2", attachedTo: b)
    let c = tab("c")
    let c1 = tab("c1", parent: c)
    let p = tab("p"); p.pinned = true; p.pinnedURL = p.url
    let p1 = tab("p1", parent: p)
    let d = tab("d")
    let s3 = side("s3")
    let e = tab("e")
    let s4 = side("s4")

    let pf = folder("PF", dividers: ["PD1"])
    pf.isPinned = true
    let f = folder("F", dividers: ["D1", "D2"])
    put(b, in: f, 1)
    put(d, in: f, 0)
    put(e, in: f, 1)
    put(c, in: pf, 0)
    c.pinned = true; c.pinnedURL = c.url

    // Reference sequential move algorithm on the initial snapshot.
    let initial = ws.tabs
    let desired = FolderLayout.entries(of: ws).flatMap(\.families)
    var expected = initial
    var previousLast: BrowserTab?
    for family in desired {
      let start = previousLast.flatMap { last in expected.firstIndex { $0 === last }.map { $0 + 1 } } ?? 0
      let nextMain = expected[start...].first(where: FolderLayout.isMain)
      if nextMain !== family.root {
        let moving = Set(family.tabs.map(ObjectIdentifier.init))
        expected.removeAll { moving.contains(ObjectIdentifier($0)) }
        let at = previousLast.flatMap { last in expected.firstIndex { $0 === last }.map { $0 + 1 } }
          ?? expected.firstIndex(where: FolderLayout.isMain) ?? expected.count
        expected.insert(contentsOf: family.tabs, at: at)
      }
      previousLast = family.tabs.last
    }

    XCTAssertEqual(FolderLayout.normalizedTabs(initial, desired: desired), expected)
    FolderLayout.normalize(ws)
    XCTAssertEqual(ws.tabs, expected)
    XCTAssertEqual(ws.tabs.first, s0, "leading side tab stays first")
    XCTAssertEqual(ws.tabs.last, s4, "trailing side tab stays last")
    XCTAssertEqual(ws.allSideTabs, [s0, s1, s2, s3, s4], "relative order of side tabs preserved")
    let keys = ws.tabs.map(\.sortKey)
    XCTAssertEqual(Set(keys).count, keys.count, "sort keys unique")
    XCTAssertEqual(keys, keys.sorted(), "sort keys strictly monotonic")
    assertRuns(ws, "after complex normalize")

    // Idempotent: a second normalize touches nothing.
    _ = library.changeLog.drain()
    FolderLayout.normalize(ws)
    XCTAssertTrue(library.changeLog.drain().tabs.isEmpty, "already normalized: zero tab writes")
    _ = (a1, c1, p1)
  }
}
