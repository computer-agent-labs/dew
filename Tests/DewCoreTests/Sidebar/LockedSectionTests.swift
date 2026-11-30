import XCTest
@testable import DewCore

/// The Locked section (`LockedSection`): locked pages and locked folders above the workspace's
/// hairline, the New Page button and the rest under it. Where things show, what locking, unlocking and drops do, what
/// Clear and Tidy leave alone, new pages' places, and existing data.
@MainActor
final class LockedSectionTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var effects: RecordingEffects!

  override func setUp() async throws {
    library = Fixture.library()
    ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "locked-\(UUID())")!), effects: effects)
  }

  @discardableResult
  private func tab(_ n: String, parent: BrowserTab? = nil, locked: Bool = false, side: Bool = false) -> BrowserTab {
    let t = Fixture.tab("https://\(n).com", title: n, in: ws, parent: parent)
    t.displayInSideView = side
    if locked { t.locked = true; t.lockedURL = t.url }
    return t
  }
  private func folder(_ name: String, locked: Bool = false, dividers: [String] = []) -> PageFolder {
    let f = PageFolder(name: name, isLocked: locked)
    ws.insertFolder(f)
    for d in dividers { f.insertDivider(PageDivider(name: d), at: f.dividers.count) }
    return f
  }
  private func put(_ tab: BrowserTab, in folder: PageFolder?, _ divider: Int? = nil) {
    tab.setMembership(folder.map { FolderMembership(folderID: $0.id, dividerID: divider.map { folder!.dividers[$0].id }) })
  }
  private var order: [String] { ws.tabs.map { $0.title ?? "" } }
  private func named(_ n: String) -> BrowserTab { ws.tabs.first { $0.title == n }! }

  /// The list as it shows: "[F]" a folder, "🔒[F]" a locked one, "-D(b c)" a divider with its pages, "a" a page,
  /// "🔒a" a locked one, "──" the hairline, "+" a New Page button, "+side" the Side section's.
  /// "──side" the Side section's line, "#main" / "#side" the sections' labels.
  /// (In a drag, without what every drag brings: the labels, "Drop here to lock", the empty Side section's drop area.
  /// Without one, "Drop here to lock" only with `lockArea`: it shows while nothing is locked.)
  private func shown(drag: TabDragSession? = nil, lockArea: Bool = false) -> [String] {
    SidebarRowsBuilder.rows(for: ws, drag: drag, revealLockDropArea: lockArea).filter { row in
      guard drag != nil else { return true }
      switch row.kind {
      case .header, .lockDropArea, .emptyDropArea(.side): return false
      default: return true
      }
    }.map { row in
      switch row.kind {
      case .actions: return "──"
      case .lockDropArea: return "drop.lock"
      case .sideLockLine: return "──side"
      case .createPage(let s): return s == .side ? "+side" : "+"
      case .tab(let t, _): return (t.locked ? "🔒" : "") + (t.title ?? "")
      case .folder(let f): return (f.isLocked ? "🔒" : "") + "[\(f.name)]"
      case .divider(let d, _): return "-\(d.name)"
      case .header(let s): return "#\(s.rawValue)"
      case .emptyDropArea(let s): return "drop.\(s.rawValue)"
      case .folderDropArea(let f): return "drop[\(f.name)]"
      case .newChat: return "+chat"
      case .liveWall: return "@work"
      case .hubHeader(let s, _): return "#\(s.rawValue)"
      }
    }
  }

  // MARK: Where things show

  func testLockedPagesAndLockedFoldersShowAboveTheHairlineInTheirOrder() {
    tab("a"); tab("l1", locked: true); let b = tab("b"); let l2 = tab("l2", locked: true); tab("l2a", parent: l2); let c = tab("c")
    let pinned = folder("Pinned", locked: true), loose = folder("Loose")
    put(c, in: pinned); c.locked = true
    put(b, in: loose)
    XCTAssertEqual(shown(), ["🔒l1", "🔒l2", "l2a", "🔒[Pinned]", "🔒c", "──", "+", "a", "[Loose]", "b"])
    FolderLayout.normalize(ws)
    XCTAssertEqual(order, ["l1", "l2", "l2a", "c", "a", "b"], "the list keeps the order shown")
    XCTAssertTrue(LockedSection.isShown(in: ws))
    XCTAssertEqual(LockedSection.pages(in: ws).map(\.title), ["l1", "l2", "l2a", "c"])
    XCTAssertEqual(LockedSection.boundaryIndex(in: ws), 4)
  }

  func testWithoutLockedPagesTheListStartsWithTheHairline() {
    tab("a"); tab("s", side: true)
    XCTAssertEqual(shown(), ["#main", "──", "+", "a", "#side", "+side", "s"])
    XCTAssertFalse(LockedSection.isShown(in: ws))
    XCTAssertEqual(LockedSection.boundaryIndex(in: ws), 0)
    // "Drop here to lock" is hidden at rest (zero empty gap) and revealed on hover until a page is locked.
    XCTAssertFalse(shown().contains("drop.lock"), "at rest: no empty lock drop row")
    XCTAssertEqual(shown(lockArea: true), ["#main", "drop.lock", "──", "+", "a", "#side", "+side", "s"])
    actions.toggleLock(named("a"))
    XCTAssertFalse(shown(lockArea: true).contains("drop.lock"), "a page locked: the section shows it instead")
  }

  /// The Side section has its own line: its locked pages above it, the others under its button.
  func testALockedSidePageShowsAboveTheSideSectionsLine() {
    tab("a"); tab("s1", side: true); tab("s2", locked: true, side: true)
    XCTAssertEqual(shown(), ["#main", "──", "+", "a", "#side", "🔒s2", "──side", "+side", "s1"])
    XCTAssertFalse(LockedSection.isShown(in: ws), "Main has no Locked section for it")
    FolderLayout.normalize(ws)
    XCTAssertEqual(order, ["a", "s2", "s1"], "the list keeps the order shown")
  }

  func testLockingASidePagePutsItAtTheEndOfTheLockedOnesAndUnlockingRightUnderTheButton() {
    tab("a"); let s1 = tab("s1", side: true); let s2 = tab("s2", side: true); let s3 = tab("s3", side: true)
    actions.toggleLock(s2)
    XCTAssertEqual(shown().suffix(6), ["#side", "🔒s2", "──side", "+side", "s1", "s3"])
    actions.toggleLock(s3)
    XCTAssertEqual(shown().suffix(6), ["#side", "🔒s2", "🔒s3", "──side", "+side", "s1"])
    actions.toggleLock(s2)
    XCTAssertEqual(shown().suffix(6), ["#side", "🔒s3", "──side", "+side", "s2", "s1"], "first under the New Side Page button")
    effects.performUndo()
    XCTAssertEqual(shown().suffix(6), ["#side", "🔒s2", "🔒s3", "──side", "+side", "s1"])
    _ = s1
  }

  /// The split screen's line as Main's: a subpage locked under an unlocked side page is a page of
  /// its own above the line, and unlocking a side page leaves its locked subpage above it.
  func testASideSubpageFollowsMainsRuleAcrossTheSideSectionsLine() {
    tab("a"); let s1 = tab("s1", side: true); let c = tab("c", parent: s1, side: true); tab("s2", side: true)
    actions.toggleLock(c)
    XCTAssertNil(c.parent)
    XCTAssertEqual(shown().suffix(6), ["#side", "🔒c", "──side", "+side", "s1", "s2"])
    effects.performUndo()
    XCTAssertTrue(c.parent === s1)
    XCTAssertFalse(c.locked)
    actions.toggleLock(s1)
    actions.toggleLock(c)
    XCTAssertTrue(c.parent === s1, "under a locked side page it stays")
    actions.toggleLock(s1)
    XCTAssertNil(c.parent)
    XCTAssertEqual(shown().suffix(6), ["#side", "🔒c", "──side", "+side", "s1", "s2"])
    effects.performUndo()
    XCTAssertTrue(c.parent === s1, "Undo puts it back under its page")
    XCTAssertTrue(s1.locked)
  }

  /// With only locked pages in the split screen, its New Page button has no page to place a slot by: a page dropped on
  /// it still comes under the line, unlocked, and Undo locks it again.
  func testAPageDroppedOnNewSidePageWithOnlyLockedSidePagesIsUnlocked() {
    let a = tab("a", locked: true); let s1 = tab("s1", locked: true, side: true); let s2 = tab("s2", locked: true, side: true)
    var drag = TabDragSession(draggingTab: s2)
    drag.enterCreatePage(section: .side, in: ws)
    XCTAssertNil(drag.draggedPosition, "no unlocked side page to place a slot by")
    TabDropResolver.dropOnCreatePage(.side, session: drag, actions: actions)
    XCTAssertFalse(s2.locked)
    XCTAssertEqual(shown().suffix(5), ["#side", "🔒s1", "──side", "+side", "s2"])
    effects.performUndo()
    XCTAssertTrue(s2.locked)
    XCTAssertEqual(shown().suffix(5), ["#side", "🔒s1", "🔒s2", "──side", "+side"])
    // A locked Main page onto it: to the split screen, unlocked.
    drag = TabDragSession(draggingTab: a)
    drag.enterCreatePage(section: .side, in: ws)
    TabDropResolver.dropOnCreatePage(.side, session: drag, actions: actions)
    XCTAssertTrue(a.displayInSideView)
    XCTAssertFalse(a.locked)
    XCTAssertEqual(shown().suffix(6), ["#side", "🔒s1", "🔒s2", "──side", "+side", "a"])
    // A subpage of a locked side page onto it: a page of its own under the line.
    actions.toggleLock(a)
    let c = tab("c", parent: s1, side: true)
    XCTAssertTrue(LockedSection.contains(c), "above the line with its page")
    drag = TabDragSession(draggingTab: c)
    drag.enterCreatePage(section: .side, in: ws)
    XCTAssertNil(drag.draggedPosition)
    TabDropResolver.dropOnCreatePage(.side, session: drag, actions: actions)
    XCTAssertNil(c.parent)
    XCTAssertFalse(LockedSection.contains(c))
    XCTAssertEqual(shown().last, "c")
  }

  /// The Side section's line takes a page: the end of its locked pages, locked there. A side page dropped under the
  /// line is unlocked, as in Main.
  func testAPageDroppedOnTheSideSectionsLineIsLockedAndOneDroppedUnderItUnlocked() {
    let a = tab("a"); let s1 = tab("s1", locked: true, side: true); let s2 = tab("s2", side: true); let s3 = tab("s3", side: true)
    var drag = TabDragSession(draggingTab: s3)
    drag.enterSideLockedSection(in: ws)
    XCTAssertEqual(drag.hoveredTarget, .sideLockedSection)
    XCTAssertEqual(drag.draggedPosition, DropSlot(tab: s1, above: false, membership: nil, locked: true))
    TabDropResolver.dropOnSideLockedSection(session: drag, actions: actions)
    XCTAssertTrue(s3.locked)
    XCTAssertEqual(shown().suffix(5), ["🔒s1", "🔒s3", "──side", "+side", "s2"])
    // A Main page onto the line: it comes to the split screen, locked.
    drag = TabDragSession(draggingTab: a)
    drag.enterSideLockedSection(in: ws)
    TabDropResolver.dropOnSideLockedSection(session: drag, actions: actions)
    XCTAssertTrue(a.displayInSideView)
    XCTAssertTrue(a.locked)
    // A locked side page dropped under the line: unlocked.
    drag = TabDragSession(draggingTab: s1)
    drag.updateVertical(over: s2, fractionY: 0.8)
    XCTAssertEqual(drag.draggedPosition?.locked, false)
    TabDropResolver.dropOnList(drag, actions: actions)
    XCTAssertFalse(s1.locked)
    XCTAssertEqual(ws.secondaryTabs.map(\.title), ["s3", "a", "s2", "s1"])
  }

  func testNormalizeWithoutFoldersPutsTheLockedSectionFirst() {
    tab("a"); tab("l", locked: true); tab("s", side: true); tab("b")
    FolderLayout.normalize(ws)
    XCTAssertEqual(order, ["l", "a", "s", "b"], "the side page keeps its place")
  }

  // MARK: Lock and unlock

  func testLockingAPageMovesItToTheLockedSectionsEndAndUnlockingToTheTopOfTheRest() {
    tab("l", locked: true); tab("a"); let b = tab("b"); tab("b1", parent: b); tab("c")
    actions.toggleLock(b)
    XCTAssertEqual(order, ["l", "b", "b1", "a", "c"], "with its subpage, after the last locked page")
    XCTAssertTrue(b.locked)
    XCTAssertEqual(b.lockedURL, b.url)
    XCTAssertFalse(named("b1").locked, "a subpage keeps its own lock")
    actions.toggleLock(named("l"))
    XCTAssertEqual(order, ["b", "b1", "l", "a", "c"], "first under the hairline")
    XCTAssertNil(named("l").lockedURL)
  }

  func testLockIsOneUndo() {
    tab("a"); let b = tab("b"); tab("c")
    let f = folder("F"); put(b, in: f)
    FolderLayout.normalize(ws)
    actions.toggleLock(b)
    XCTAssertEqual(shown(), ["🔒[F]", "🔒b", "──", "+", "a", "c"], "its folder's only page: the folder goes with it")
    XCTAssertEqual(effects.toasts.last?.showsUndo, true)
    effects.performUndo()
    XCTAssertEqual(shown(), ["──", "+", "a", "[F]", "b", "c"])
    XCTAssertFalse(f.isLocked)
    XCTAssertFalse(b.locked)
    XCTAssertNil(b.lockedURL)
  }

  /// Undo after more was done: a folder made since stays, and a subpage opened since stays under its page.
  func testALocksUndoKeepsAFolderMadeSinceAndASubpageOpenedSince() throws {
    let a = tab("a"); tab("b")
    actions.toggleLock(a)
    let g = try XCTUnwrap(actions.createFolder(in: ws, name: "G"))
    let sub = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://sub.com")!, parent: a, title: "sub"))
    XCTAssertEqual(order, ["a", "sub", "b"])
    effects.performUndo()
    XCTAssertFalse(a.locked)
    XCTAssertTrue(ws.folders.contains { $0 === g }, "the folder made since is still there")
    XCTAssertTrue(sub.parent === a)
    XCTAssertEqual(order, ["a", "sub", "b"], "the subpage right after its page, not after the last page")
  }

  /// ... and a New Page opened since stays near where it opened, not at the list's end.
  func testALocksUndoKeepsAPageOpenedSinceWhereItIs() throws {
    tab("a"); let b = tab("b"); tab("c")
    actions.toggleLock(b)
    let new = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://new.com")!, placement: .sectionTop, title: "new"))
    XCTAssertEqual(order, ["b", "new", "a", "c"])
    effects.performUndo()
    XCTAssertFalse(b.locked)
    XCTAssertEqual(order, ["a", "b", "new", "c"], "after the page it was after")
    _ = new
  }

  /// ... and one opened under a page whose locked subpage goes back to it doesn't part them.
  func testALocksUndoPutsASubpageBackRightUnderItsPagePastAPageOpenedSince() throws {
    let a = tab("a"); let child = tab("child", parent: a); let b = tab("b")
    actions.toggleLock(child)
    XCTAssertNil(child.parent, "locked, it's a page of its own above the hairline")
    let copy = try XCTUnwrap(actions.duplicateTab(a, belowTab: a))
    XCTAssertTrue(ws.tabs.elementsEqual([child, a, copy, b], by: ===))
    effects.performUndo()
    XCTAssertTrue(child.parent === a)
    XCTAssertTrue(ws.tabs.elementsEqual([a, child, copy, b], by: ===), "\(order)")
  }

  /// No Undo on the toast when nothing was locked: its Undo would undo whatever came before.
  func testLockingPagesThatAreLockedOffersNoUndo() {
    let a = tab("a", locked: true); tab("b")
    actions.lockTabs([a], locked: true)
    XCTAssertEqual(effects.toasts.last?.showsUndo, false)
    actions.lockTabs([named("b")], locked: true)
    XCTAssertEqual(effects.toasts.last?.showsUndo, true)
  }

  /// A folder whose only page is locked goes up with it, subpages and all, and comes back down when that page is
  /// unlocked: locking the one page of a folder never pulls that page out of the folder.
  func testLockingAFoldersOnlyPageTakesTheFolderWithItAndUnlockingBringsItBack() {
    tab("l", locked: true); let a = tab("a"); tab("a1", parent: a); tab("a2", parent: a); tab("b")
    let f = folder("F"); put(a, in: f)
    FolderLayout.normalize(ws)
    actions.toggleLock(a)
    XCTAssertTrue(f.isLocked)
    XCTAssertEqual(a.membership?.folderID, f.id, "still in its folder")
    XCTAssertEqual(shown(), ["🔒l", "🔒[F]", "🔒a", "a1", "a2", "──", "+", "b"])
    actions.toggleLock(a)
    XCTAssertFalse(f.isLocked)
    XCTAssertEqual(shown(), ["🔒l", "──", "+", "[F]", "a", "a1", "a2", "b"], "first under the hairline")
  }

  /// A page locked later shows last above the hairline, after a locked folder without pages there; a locked subpage
  /// doesn't jump above the last folder.
  func testAPageLockedShowsAfterAnEmptyLockedFolderAtTheSectionsEnd() throws {
    let a = tab("a"); let a1 = tab("a1", parent: a); let b = tab("b")
    let g = try XCTUnwrap(actions.createFolder(in: ws, name: "G", locked: true))
    actions.toggleLock(a1)
    XCTAssertEqual(shown(), ["🔒[G]", "drop[G]", "🔒a1", "──", "+", "a", "b"], "with no locked page before it")
    actions.toggleLock(b)
    XCTAssertEqual(shown(), ["🔒[G]", "drop[G]", "🔒a1", "🔒b", "──", "+", "a"])
    let h = try XCTUnwrap(actions.createFolder(in: ws, name: "H", locked: true))
    let c = tab("c")
    actions.toggleLock(c)
    XCTAssertEqual(shown(), ["🔒[G]", "drop[G]", "🔒a1", "🔒b", "🔒[H]", "drop[H]", "🔒c", "──", "+", "a"], "after one at the end too")
    _ = (g, h)
  }

  func testLockingAPageInAFolderUnderTheHairlineTakesItOutOfTheFolder() {
    let a = tab("a"); let b = tab("b")
    let f = folder("F"); put(a, in: f); put(b, in: f)
    actions.toggleLock(a)
    XCTAssertNil(a.membership)
    XCTAssertEqual(shown(), ["🔒a", "──", "+", "[F]", "b"])
  }

  func testUnlockingAPageInALockedFolderTakesItOutOfTheFolder() {
    let a = tab("a", locked: true); let b = tab("b", locked: true); tab("c")
    let f = folder("F", locked: true); put(a, in: f); put(b, in: f)
    actions.toggleLock(b)
    XCTAssertNil(b.membership)
    XCTAssertEqual(shown(), ["🔒[F]", "🔒a", "──", "+", "b", "c"])
  }

  func testLockingASubpageOfAnUnlockedPageMakesItAPageOfItsOwnAboveTheHairline() {
    let a = tab("a"); let a1 = tab("a1", parent: a); tab("b")
    actions.toggleLock(a1)
    XCTAssertNil(a1.parent)
    XCTAssertEqual(shown(), ["🔒a1", "──", "+", "a", "b"])
    effects.performUndo()
    XCTAssertTrue(a1.parent === a)
    XCTAssertEqual(order, ["a", "a1", "b"])
  }

  func testASubpageOfALockedPageKeepsItsPlaceWhateverItsLock() {
    let l = tab("l", locked: true); let l1 = tab("l1", parent: l); tab("a")
    actions.toggleLock(l1)
    XCTAssertTrue(l1.locked)
    XCTAssertTrue(l1.parent === l)
    actions.toggleLock(l1)
    XCTAssertFalse(l1.locked)
    XCTAssertTrue(l1.parent === l)
    XCTAssertEqual(order, ["l", "l1", "a"])
  }

  func testLockingSeveralPagesKeepsTheirOrderBothWaysWithOneUndo() {
    tab("a"); let b = tab("b"); tab("c"); let d = tab("d")
    actions.lockTabs([d, b], locked: true)
    XCTAssertEqual(order, ["b", "d", "a", "c"])
    actions.lockTabs([d, b], locked: false)
    XCTAssertEqual(order, ["b", "d", "a", "c"], "under the hairline in their order")
    XCTAssertFalse(b.locked || d.locked)
    effects.performUndo()
    XCTAssertTrue(b.locked && d.locked)
  }

  func testLockingASidePageLeavesItInTheSideListAndItForgetsAFolderAcrossTheHairline() {
    tab("a"); let s = tab("s", side: true)
    let f = folder("F"); put(s, in: f)
    actions.toggleLock(s)
    XCTAssertTrue(s.locked)
    XCTAssertTrue(s.displayInSideView)
    XCTAssertNil(s.membership)
    actions.toggleTabInSideView(s)
    XCTAssertEqual(shown(), ["🔒s", "──", "+", "a", "[F]", "drop[F]"], "back in Main: above the hairline")
  }

  func testANewPageLockedTakesItsFirstAddress() {
    let page = BrowserTab(url: BrowserTab.newPageURL)
    ws.addToTabs(page)
    actions.applyLock(true, to: page)
    XCTAssertTrue(page.locked)
    XCTAssertNil(page.lockedURL)
    page.url = URL(string: "https://first.com")!
    XCTAssertEqual(page.lockedURL, URL(string: "https://first.com")!)
    page.url = URL(string: "https://second.com")!
    XCTAssertEqual(page.lockedURL, URL(string: "https://first.com")!, "only the first")
  }

  // MARK: Folders

  func testLockingAFolderLocksItsPagesAndMovesItUpAndUnlockingBringsItDown() {
    tab("l", locked: true); tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b); let c = tab("c"); tab("d")
    let f = folder("F"); put(b, in: f); put(c, in: f)
    FolderLayout.normalize(ws)
    actions.setLocked(true, for: f)
    XCTAssertEqual(shown(), ["🔒l", "🔒[F]", "🔒b", "b1", "🔒c", "──", "+", "a", "d"])
    XCTAssertEqual(b.lockedURL, b.url)
    XCTAssertFalse(b1.locked, "subpages keep their own lock")
    XCTAssertEqual(effects.toasts.last?.title, "Pinned “F”")
    actions.setLocked(false, for: f)
    XCTAssertEqual(shown(), ["🔒l", "──", "+", "[F]", "b", "b1", "c", "a", "d"], "first under the hairline")
    effects.performUndo()
    XCTAssertEqual(shown(), ["🔒l", "🔒[F]", "🔒b", "b1", "🔒c", "──", "+", "a", "d"])
  }

  func testAnEmptyFolderLockedShowsAtTheLockedSectionsEnd() throws {
    tab("l", locked: true); tab("a")
    let f = try XCTUnwrap(actions.createFolder(in: ws, name: "F"))
    XCTAssertEqual(shown(), ["🔒l", "──", "+", "a", "[F]", "drop[F]"])
    actions.setLocked(true, for: f)
    XCTAssertEqual(shown(), ["🔒l", "🔒[F]", "drop[F]", "──", "+", "a"])
    let g = try XCTUnwrap(actions.createFolder(in: ws, name: "G", locked: true))
    XCTAssertTrue(g.isLocked)
    XCTAssertEqual(shown(), ["🔒l", "🔒[F]", "drop[F]", "🔒[G]", "drop[G]", "──", "+", "a"])
  }

  func testPagesPutInALockedFolderAreLockedAndInOneUnderTheHairlineUnlocked() {
    let a = tab("a"); let l = tab("l", locked: true)
    let pinned = folder("Pinned", locked: true), loose = folder("Loose")
    actions.move([a], into: pinned)
    XCTAssertTrue(a.locked)
    XCTAssertEqual(a.lockedURL, a.url)
    actions.move([l], into: loose)
    XCTAssertFalse(l.locked)
    XCTAssertEqual(shown(), ["🔒[Pinned]", "🔒a", "──", "+", "[Loose]", "l"])
  }

  func testTurningPagesIntoAFolderPutsItOnTheFirstPagesSide() throws {
    let l = tab("l", locked: true); let a = tab("a"); tab("b")
    guard case .folder(let f)? = actions.group([l, a]) else { return XCTFail("a folder") }
    XCTAssertTrue(f.isLocked)
    XCTAssertTrue(a.locked, "the page that joined a locked one's folder is locked with it")
    XCTAssertEqual(shown(), ["🔒[New Folder]", "🔒l", "🔒a", "──", "+", "b"])
  }

  func testANewPageInALockedFolderIsLocked() throws {
    let l = tab("l", locked: true)
    let f = folder("F", locked: true); put(l, in: f)
    let page = try XCTUnwrap(actions.newPage(in: f, openCommandBar: false))
    XCTAssertTrue(page.locked)
    XCTAssertEqual(FolderLayout.folder(of: page)?.id, f.id)
    XCTAssertFalse(LockedSection.repair(ws, migrating: true), "a fresh New Page in a locked folder is as it should be")
    // Left as it is, it goes like any fresh New Page, locked or not.
    let a = tab("a")
    actions.setPrimary(page, in: ws)
    actions.setPrimary(a, in: ws)
    XCTAssertNil(page.workspace)
    XCTAssertTrue(effects.confirmations.isEmpty, "no \"It's pinned\"")
  }

  /// Esc on its command bar (`discardNewPage`): it goes though it's locked, back to the page that was shown.
  func testANewPageInALockedFolderIsGivenUpWithoutAWarning() throws {
    let l = tab("l", locked: true)
    let f = folder("F", locked: true); put(l, in: f)
    tab("a"); let b = tab("b")
    actions.goToTab(b)
    let page = try XCTUnwrap(actions.newPage(in: f, openCommandBar: false))
    XCTAssertTrue(page.locked)
    actions.discardNewPage(page)
    XCTAssertNil(page.workspace)
    XCTAssertTrue(ws.primaryTab === b)
    XCTAssertTrue(effects.confirmations.isEmpty, "no \"It's pinned\"")
  }

  /// A New Page the person locked themselves stays, also without the warning; a page with an address isn't touched.
  func testGivingUpANewPageLeavesALockedOneAndRealPages() throws {
    let a = tab("a")
    actions.goToTab(a)
    let page = try XCTUnwrap(actions.newPage(openCommandBar: false))
    actions.toggleLock(page)
    actions.discardNewPage(page)
    XCTAssertTrue(page.workspace === ws)
    XCTAssertTrue(effects.confirmations.isEmpty)
    actions.discardNewPage(a)
    XCTAssertTrue(a.workspace === ws)
  }

  func testUnlockingAPageLetsGoOfItsLockedSubpages() {
    let l = tab("l", locked: true); let l1 = tab("l1", parent: l, locked: true); let l2 = tab("l2", parent: l); tab("a")
    actions.toggleLock(l)
    XCTAssertNil(l1.parent, "nothing is locked under the hairline")
    XCTAssertTrue(l2.parent === l)
    XCTAssertEqual(shown(), ["🔒l1", "──", "+", "l", "l2", "a"])
    effects.performUndo()
    XCTAssertTrue(l1.parent === l)
    XCTAssertEqual(order, ["l", "l1", "l2", "a"])
  }

  // MARK: New pages

  func testANewPageOpensRightUnderTheButton() throws {
    tab("l", locked: true); let a = tab("a"); tab("b")
    actions.goToTab(a)
    let page = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertEqual(order, ["l", "", "a", "b"], "first under the hairline, not at the list's end")
    XCTAssertTrue(shown().starts(with: ["🔒l", "──", "+"]), "the button stays")
    XCTAssertTrue(actions.newPage(openCommandBar: false) === page, "the fresh one is reused")
    XCTAssertEqual(ws.tabs.count, 4)
  }

  /// A folder without pages that showed first under the hairline (placed by its anchor) comes after the new page.
  func testANewPageOpensAboveAnEmptyFolderAtTheTop() throws {
    tab("l", locked: true)
    let f = try XCTUnwrap(actions.createFolder(in: ws, name: "F"))
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown(), ["🔒l", "──", "+", "[F]", "drop[F]"])
    let page = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertEqual(shown(), ["🔒l", "──", "+", "", "[F]", "drop[F]"], "the New Page (no title yet) right under the button")
    _ = (f, page)
  }

  /// A New Page the person locked themselves stays when they leave it (as before); only one made in a locked folder goes.
  func testABlankPageLockedByHandIsKept() throws {
    let a = tab("a")
    let page = try XCTUnwrap(actions.newPage(openCommandBar: false))
    actions.toggleLock(page, notify: false)
    actions.setPrimary(a, in: ws)
    XCTAssertTrue(page.workspace === ws)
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

    actions.toggleLock(try XCTUnwrap(ws.tabs.first), notify: false)
    XCTAssertEqual(shown(), ["🔒", "──", "+"], "a New Page locked by hand: above the hairline, the button under it")
  }

  func testANewSidePageOpensFirstInTheSideList() throws {
    tab("a"); tab("s1", side: true); tab("s2", side: true)
    let page = try XCTUnwrap(actions.newPage(inSide: true, openCommandBar: false))
    XCTAssertEqual(ws.secondaryTabs.first, page)
    XCTAssertEqual(shown().prefix(6), ["#main", "──", "+", "a", "#side", "+side"])
  }

  func testAPageOpenedFromALockedPageGoesUnderTheButtonUnlockedAndASubpageStaysWithIt() throws {
    let l = tab("l", locked: true); tab("a")
    let f = folder("F", locked: true); put(l, in: f)
    let copy = try XCTUnwrap(actions.duplicateTab(l, belowTab: l))
    XCTAssertFalse(copy.locked)
    XCTAssertNil(copy.membership, "not into the locked folder")
    let sub = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://sub.com")!, parent: l, title: "sub"))
    XCTAssertEqual(shown(), ["🔒[F]", "🔒l", "sub", "──", "+", "l", "a"])
    _ = sub
  }

  // MARK: Clear and Tidy

  func testClearClosesOnlyUnlockedPagesUnderTheHairlineAndInTheSplitScreen() {
    let l = tab("l", locked: true); tab("l1", parent: l); tab("a"); let b = tab("b"); tab("s", side: true)
    tab("sl", locked: true, side: true)
    let f = folder("F"); put(b, in: f)
    XCTAssertEqual(LockedSection.clearTargets(in: ws).map(\.title), ["a", "b", "s"])
    XCTAssertFalse(LockedSection.isClearTarget(named("l1")), "an unlocked subpage of a locked page stays with it")
    actions.confirmClearWorkspace(ws)
    XCTAssertTrue(effects.confirmations.last?.message.contains("**3 pages**") == true)
    actions.clearWorkspace(ws)
    XCTAssertEqual(order, ["l", "l1", "sl"])
    effects.performUndo()
    XCTAssertEqual(Set(order), ["l", "l1", "a", "b", "s", "sl"])
  }

  // MARK: Keyboard

  func testMoveUpAndDownStopAtTheHairline() {
    let l1 = tab("l1", locked: true); let l2 = tab("l2", locked: true); let a = tab("a"); tab("b")
    actions.moveTabUp(a)
    XCTAssertEqual(order, ["l1", "l2", "a", "b"], "the first page under the hairline doesn't go up")
    XCTAssertFalse(a.locked)
    actions.moveTabDown(l2)
    XCTAssertEqual(order, ["l1", "l2", "a", "b"], "the last locked page doesn't go down")
    XCTAssertTrue(l2.locked)
    actions.moveTabDown(l1)
    XCTAssertEqual(order, ["l2", "l1", "a", "b"], "within the section they move")
    actions.makeSubtab(a)
    XCTAssertNil(a.parent, "not a subpage of the last locked page")
  }

  // MARK: Drops

  func testAPageDroppedAboveTheHairlineIsLockedAndOneDroppedUnderItUnlocked() {
    let l = tab("l", locked: true); let a = tab("a"); let b = tab("b")
    let up = TabDragSession(draggingTab: b)
    XCTAssertEqual(up.draggedPosition, DropSlot(tab: a, above: false), "picked up in its place, under the hairline")
    XCTAssertTrue(up.updateVertical(over: l, fractionY: 0.8))
    XCTAssertEqual(up.draggedPosition?.locked, true)
    XCTAssertEqual(shown(drag: up), ["🔒l", "b", "──", "+", "a"], "shown above the hairline while it's there")
    TabDropResolver.dropOnList(up, actions: actions)
    XCTAssertTrue(b.locked)
    XCTAssertEqual(b.lockedURL, b.url)
    XCTAssertEqual(order, ["l", "b", "a"])
    // A drop that locks is one Undo.
    effects.performUndo()
    XCTAssertFalse(b.locked)
    XCTAssertNil(b.lockedURL)
    XCTAssertEqual(order, ["l", "a", "b"])
    let again = TabDragSession(draggingTab: b)
    again.updateVertical(over: l, fractionY: 0.8)
    TabDropResolver.dropOnList(again, actions: actions)
    XCTAssertEqual(order, ["l", "b", "a"])

    let down = TabDragSession(draggingTab: l)
    XCTAssertEqual(down.draggedPosition, DropSlot(tab: b, above: true), "its own side: the next locked page")
    down.updateVertical(over: a, fractionY: 0.8)
    XCTAssertEqual(down.draggedPosition?.locked, false)
    TabDropResolver.dropOnList(down, actions: actions)
    XCTAssertFalse(l.locked)
    XCTAssertNil(l.lockedURL)
    XCTAssertEqual(order, ["b", "a", "l"])
  }

  func testThePickedUpPageNeverStartsAcrossTheHairline() {
    tab("l", locked: true); let a = tab("a")
    let s = TabDragSession(draggingTab: a)
    XCTAssertNil(s.draggedPosition, "no other page on its side: shown in its place")
    XCTAssertEqual(shown(drag: s), ["🔒l", "──", "+", "a"])
  }

  func testTheHairlineIsTheLockedSectionsEnd() {
    tab("l", locked: true); let a = tab("a"); let b = tab("b")
    let s = TabDragSession(draggingTab: b)
    s.enterLockedSection(in: ws)
    XCTAssertEqual(s.hoveredTarget, .lockedSection)
    XCTAssertEqual(s.draggedPosition?.tab.title, "l")
    XCTAssertEqual(s.draggedPosition?.above, false)
    XCTAssertEqual(s.draggedPosition?.locked, true)
    TabDropResolver.dropOnLockedSection(session: s, actions: actions)
    XCTAssertTrue(b.locked)
    XCTAssertEqual(order, ["l", "b", "a"])
    _ = a
  }

  func testTheHairlineLocksAPageWhenNothingIsLockedYet() {
    let a = tab("a"); let b = tab("b"); let b1 = tab("b1", parent: b)
    let s = TabDragSession(draggingTab: b1)
    s.enterLockedSection(in: ws)
    XCTAssertNil(s.draggedPosition, "no locked page to place it by: the row is the target")
    XCTAssertEqual(shown(drag: s).first, "──")
    TabDropResolver.dropOnLockedSection(session: s, actions: actions)
    XCTAssertTrue(b1.locked)
    XCTAssertNil(b1.parent, "a page of its own")
    XCTAssertEqual(shown(), ["🔒b1", "──", "+", "a", "b"])
    _ = a
  }

  func testTheNewPageButtonIsTheTopOfTheUnlockedPages() {
    let l = tab("l", locked: true); let a = tab("a"); tab("b")
    let s = TabDragSession(draggingTab: l)
    s.enterCreatePage(section: .main, in: ws)
    XCTAssertEqual(s.hoveredTarget, .createPage(.main))
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: a, above: true, membership: nil, locked: false))
    TabDropResolver.dropOnCreatePage(.main, session: s, actions: actions)
    XCTAssertFalse(l.locked)
    XCTAssertEqual(order, ["l", "a", "b"])
    XCTAssertEqual(shown(), ["──", "+", "l", "a", "b"])
  }

  func testTheNewPageButtonTakesALockedPageWhenNothingElseIsUnderTheHairline() {
    let l1 = tab("l1", locked: true); tab("l2", locked: true)
    let s = TabDragSession(draggingTab: l1)
    s.enterCreatePage(section: .main, in: ws)
    XCTAssertNil(s.draggedPosition)
    TabDropResolver.dropOnCreatePage(.main, session: s, actions: actions)
    XCTAssertFalse(l1.locked)
    XCTAssertEqual(shown(), ["🔒l2", "──", "+", "l1"])
  }

  func testAFolderDraggedAcrossTheHairlineIsLockedWithItsPages() throws {
    tab("l", locked: true); let a = tab("a"); let b = tab("b"); tab("c")
    let f = folder("F"); put(a, in: f); put(b, in: f)
    FolderLayout.normalize(ws)
    let s = try XCTUnwrap(TabDragSession(draggingFolder: f))
    XCTAssertEqual(s.draggedPosition?.locked, false, "picked up on its own side")
    s.updateVertical(over: named("l"), fractionY: 0.8)
    XCTAssertEqual(shown(drag: s), ["🔒l", "[F]", "──", "+", "c"], "its row above the hairline, its pages hidden")
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertTrue(f.isLocked)
    XCTAssertTrue(a.locked && b.locked)
    XCTAssertEqual(shown(), ["🔒l", "🔒[F]", "🔒a", "🔒b", "──", "+", "c"])
  }

  /// A folder dragged into the locked section of an empty workspace: its folders have no pages to carry them, so the
  /// drag carries the folder itself (`TabDragSession.draggingTab` nil).
  func testAnEmptyFolderInAWorkspaceWithoutPagesIsDraggedIntoTheLockedSectionAndBack() throws {
    let f = try XCTUnwrap(actions.createFolder(in: ws, name: "F"))
    let s = TabDragSession(draggingFolder: f)
    XCTAssertNil(s.draggingTab, "no page carries it")
    XCTAssertNil(s.draggedPosition, "in its place")
    XCTAssertEqual(shown(drag: s), ["──", "+", "[F]"], "its row only, as a carried folder's")
    XCTAssertTrue(SidebarRowsBuilder.rows(for: ws, drag: s).contains { $0.kind == .lockDropArea(taken: false) },
                  "Drop here to lock shows for it, as for a page")
    s.enterLockedSection(in: ws)
    XCTAssertEqual(s.hoveredTarget, .lockedSection)
    XCTAssertNil(s.draggedPosition, "nothing locked to place it by: the area is the target")
    TabDropResolver.dropOnLockedSection(session: s, actions: actions)
    XCTAssertTrue(f.isLocked)
    XCTAssertEqual(shown(), ["🔒[F]", "drop[F]", "──", "+"])
    XCTAssertTrue(effects.toasts.isEmpty, "a drop shows no toast")
    effects.performUndo()
    XCTAssertFalse(f.isLocked, "one Undo")
    XCTAssertEqual(shown(), ["──", "+", "[F]", "drop[F]"])

    // Locked again, then back under the hairline on the New Page button.
    let again = TabDragSession(draggingFolder: f)
    again.enterLockedSection(in: ws)
    TabDropResolver.dropOnLockedSection(session: again, actions: actions)
    XCTAssertTrue(f.isLocked)
    let back = TabDragSession(draggingFolder: f)
    XCTAssertFalse(SidebarRowsBuilder.rows(for: ws, drag: back).contains { $0.kind == .lockDropArea(taken: false) },
                   "no Drop here to lock for what's above the hairline")
    back.enterCreatePage(section: .main, in: ws)
    XCTAssertNil(back.draggedPosition)
    TabDropResolver.dropOnCreatePage(.main, session: back, actions: actions)
    XCTAssertFalse(f.isLocked)
    XCTAssertEqual(shown(), ["──", "+", "[F]", "drop[F]"])
  }

  func testAnEmptyFolderDraggedAmongPagesShowsWhereItLandsOnEitherSideOfTheHairline() throws {
    tab("l", locked: true); let a = tab("a"); tab("b")
    let f = try XCTUnwrap(actions.createFolder(in: ws, name: "F"))
    XCTAssertEqual(shown(), ["🔒l", "──", "+", "a", "b", "[F]", "drop[F]"])

    // Within its section: right above a, its row only while it's dragged.
    let s = TabDragSession(draggingFolder: f)
    s.updateVertical(over: a, fractionY: 0.2)
    XCTAssertEqual(s.draggedPosition, DropSlot(tab: a, above: true, membership: nil, locked: false))
    XCTAssertEqual(shown(drag: s), ["🔒l", "──", "+", "[F]", "a", "b"])
    TabDropResolver.dropOnList(s, actions: actions)
    XCTAssertEqual(shown(), ["🔒l", "──", "+", "[F]", "drop[F]", "a", "b"])

    // Across the hairline: under the last locked page, locked there.
    let up = TabDragSession(draggingFolder: f)
    up.updateVertical(over: named("l"), fractionY: 0.8)
    XCTAssertEqual(up.draggedPosition?.locked, true)
    XCTAssertEqual(shown(drag: up), ["🔒l", "[F]", "──", "+", "a", "b"], "above the hairline")
    TabDropResolver.dropOnList(up, actions: actions)
    XCTAssertTrue(f.isLocked)
    XCTAssertEqual(shown(), ["🔒l", "🔒[F]", "drop[F]", "──", "+", "a", "b"])
    effects.performUndo()
    XCTAssertFalse(f.isLocked, "one Undo")
    XCTAssertEqual(shown(), ["🔒l", "──", "+", "[F]", "drop[F]", "a", "b"])
  }

  func testAPageDroppedIntoALockedFolderIsLockedAndASubpageUnderAnUnlockedPageUnlocked() {
    let l = tab("l", locked: true); let a = tab("a"); let x = tab("x", locked: true)
    let f = folder("F", locked: true); put(l, in: f)
    FolderLayout.normalize(ws)
    let into = TabDragSession(draggingTab: a)
    into.updateVertical(over: l, fractionY: 0.8)
    XCTAssertEqual(into.draggedPosition?.membership?.folderID, f.id)
    TabDropResolver.dropOnList(into, actions: actions)
    XCTAssertTrue(a.locked)
    XCTAssertEqual(FolderLayout.folder(of: a)?.id, f.id)

    let b = tab("b")
    let sub = TabDragSession(draggingTab: x)
    sub.updateVertical(over: b, fractionY: 0.8)
    sub.updateHorizontal(fractionX: 0.9)
    XCTAssertEqual(sub.draggedIsSubTab, true)
    TabDropResolver.dropOnList(sub, actions: actions)
    XCTAssertTrue(x.parent === b)
    XCTAssertFalse(x.locked, "nothing is locked under the hairline")
  }

  func testALockedSidePageDroppedInMainUnderTheHairlineIsUnlocked() {
    let a = tab("a"); let s = tab("s", locked: true, side: true)
    let drag = TabDragSession(draggingTab: s)
    drag.updateVertical(over: a, fractionY: 0.8)
    TabDropResolver.dropOnList(drag, actions: actions)
    XCTAssertFalse(s.displayInSideView)
    XCTAssertFalse(s.locked)
    XCTAssertEqual(order, ["a", "s"])
    // Undo: locked again, and back in the split screen (not left in Main, where its lock would put it above the hairline).
    effects.performUndo()
    XCTAssertTrue(s.locked)
    XCTAssertTrue(s.displayInSideView)
    XCTAssertEqual(shown(), ["#main", "──", "+", "a", "#side", "🔒s", "──side", "+side"])
  }

  /// Dew Agent names a page locked by Lock itself or by a drop (on the Locked section, or a slot above the hairline), not the
  /// pages locked with their folder, nor a locked page dropped among the locked ones again.
  func testLockAndADropThatLocksAskForAName() {
    var named: [String] = []
    actions.onTabLocked = { named.append($0.title ?? "") }
    let a = tab("a"); let b = tab("b"); let c = tab("c"); let d = tab("d"); let l = tab("l", locked: true)
    let f = folder("F"); put(b, in: f)
    actions.toggleLock(a, notify: false)
    actions.setLocked(true, for: f)
    let drag = TabDragSession(draggingTab: c)
    drag.enterLockedSection(in: ws)
    TabDropResolver.dropOnLockedSection(session: drag, actions: actions)
    XCTAssertTrue(a.locked && b.locked && c.locked)
    XCTAssertEqual(named, ["a", "c"])
    let onSlot = TabDragSession(draggingTab: d)
    onSlot.updateVertical(over: l, fractionY: 0.8)
    TabDropResolver.dropOnList(onSlot, actions: actions)
    XCTAssertTrue(d.locked, "dropped above the hairline")
    let again = TabDragSession(draggingTab: c)
    again.updateVertical(over: l, fractionY: 0.2)
    TabDropResolver.dropOnList(again, actions: actions)
    XCTAssertTrue(c.locked)
    XCTAssertEqual(named, ["a", "c", "d"], "a locked page moved among the locked ones isn't named again")
    let e = tab("e")
    let inFolder = TabDragSession(draggingTab: e)
    inFolder.updateVertical(over: b, fractionY: 0.8)
    TabDropResolver.dropOnList(inFolder, actions: actions)
    XCTAssertTrue(e.locked && e.membership?.folderID == f.id, "dropped in the locked folder")
    XCTAssertEqual(named, ["a", "c", "d"], "a page dropped in a locked folder isn't named, as the folder's lock names none")
  }

  // MARK: Existing data, and a Mac on an earlier build

  func testRepairLeavesAWorkspaceThatFollowsTheRuleAlone() {
    let l = tab("l", locked: true); tab("l1", parent: l); tab("a")
    let f = folder("F", locked: true); put(l, in: f)
    let g = folder("G"); put(named("a"), in: g)
    XCTAssertFalse(LockedSection.repair(ws, migrating: true))
  }

  /// After a sync batch only a locked subpage is put right: a folder and its pages can come in separate batches, and
  /// settling them in between would undo what the other Mac did.
  func testOutsideTheOneTimeUpdateFoldersAreLeftAsTheyCome() {
    let a = tab("a", locked: true); let b = tab("b"); let c = tab("c")
    let f = folder("F"); put(a, in: f); put(b, in: f)
    let g = folder("G", locked: true); put(c, in: g)
    XCTAssertFalse(LockedSection.repair(ws))
    XCTAssertEqual(ws.folders.count, 2)
    XCTAssertFalse(f.isLocked)
    XCTAssertEqual(FolderLayout.folder(of: c)?.id, g.id)
    // What shows: each folder on its own side with its pages; Clear spares what's locked or above the hairline.
    XCTAssertEqual(shown(), ["🔒[G]", "c", "──", "+", "[F]", "🔒a", "b"])
    XCTAssertEqual(LockedSection.clearTargets(in: ws).map(\.title), ["b"])
  }

  func testRepairDetachesALockedSubpageOfAnUnlockedPage() {
    let a = tab("a"); let a1 = tab("a1", parent: a); a1.locked = true; let a2 = tab("a2", parent: a); tab("b")
    XCTAssertTrue(LockedSection.repair(ws))
    XCTAssertNil(a1.parent)
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown(), ["🔒a1", "──", "+", "a", "a2", "b"], "the subpage after it stays its page's, not the promoted one's")
    XCTAssertTrue(a2.parent === a)
    XCTAssertEqual(order, ["a1", "a", "a2", "b"])
    XCTAssertFalse(LockedSection.repair(ws), "and it's settled: nothing more at the next launch")
    // Under an unlocked page in a locked folder (a Mac on an earlier build put it there) a locked subpage stays: its
    // page shows above the hairline.
    let u = tab("u"); let u1 = tab("u1", parent: u, locked: true)
    let f = folder("F", locked: true); put(u, in: f)
    XCTAssertFalse(LockedSection.repair(ws))
    XCTAssertTrue(u1.parent === u)
  }

  func testLockingTheFirstOfTwoSubpagesLeavesTheOtherWithItsPage() {
    let a = tab("a"); let a1 = tab("a1", parent: a); let a2 = tab("a2", parent: a)
    actions.toggleLock(a1)
    XCTAssertEqual(shown(), ["🔒a1", "──", "+", "a", "a2"])
    XCTAssertTrue(a2.parent === a)
    let l = tab("l", locked: true); let l1 = tab("l1", parent: l, locked: true); let l2 = tab("l2", parent: l)
    FolderLayout.normalize(ws)
    actions.toggleLock(l)
    XCTAssertEqual(shown(), ["🔒a1", "🔒l1", "──", "+", "l", "l2", "a", "a2"], "its locked subpage stays above, the other goes with it")
    XCTAssertTrue(l2.parent === l)
    XCTAssertNil(l1.parent)
  }

  func testAnUnlockedSubpageMadeAPageLeavesALockedFolder() {
    let l = tab("l", locked: true); let l1 = tab("l1", parent: l); tab("a")
    let f = folder("F", locked: true); put(l, in: f)
    XCTAssertEqual(l1.membership?.folderID, f.id, "a subpage is in its page's folder")
    actions.removeSubtab(l1)
    XCTAssertNil(l1.membership)
    XCTAssertEqual(shown(), ["🔒[F]", "🔒l", "──", "+", "l1", "a"])
  }

  func testRepairLocksAFolderWhosePagesAreAllLocked() {
    let a = tab("a", locked: true); let b = tab("b", locked: true); tab("c")
    let f = folder("F"); put(a, in: f); put(b, in: f)
    let empty = folder("Empty")
    XCTAssertTrue(LockedSection.repair(ws, migrating: true))
    XCTAssertTrue(f.isLocked)
    XCTAssertFalse(empty.isLocked, "one without pages stays where it is")
    XCTAssertEqual(ws.folders.count, 2)
    XCTAssertEqual(shown(), ["🔒[F]", "🔒a", "🔒b", "──", "+", "c", "[Empty]", "drop[Empty]"])
  }

  func testRepairSplitsAFolderHoldingBothIntoItAndALockedTwin() {
    let a = tab("a", locked: true); let b = tab("b"); let c = tab("c", locked: true); let d = tab("d"); let e = tab("e", locked: true)
    let f = folder("Work", dividers: ["Docs", "Refs"])
    f.icon = "💼"
    put(a, in: f); put(b, in: f); put(c, in: f, 0); put(d, in: f, 0); put(e, in: f, 1)
    let refs = f.dividers[1]
    XCTAssertTrue(LockedSection.repair(ws, migrating: true))
    FolderLayout.normalize(ws)
    let twin = try! XCTUnwrap(ws.folder(withID: LockedSection.twinID(of: f.id)))
    XCTAssertTrue(twin.isLocked)
    XCTAssertFalse(f.isLocked)
    XCTAssertEqual(twin.name, "Work")
    XCTAssertEqual(twin.icon, "💼")
    XCTAssertEqual(shown(), ["🔒[Work]", "🔒a", "-Docs", "🔒c", "-Refs", "🔒e", "──", "+", "[Work]", "b", "-Docs", "d"])
    XCTAssertTrue(twin.dividers.contains(refs), "a divider with only locked pages goes over as it is")
    XCTAssertEqual(f.dividers.map(\.name), ["Docs"])
    XCTAssertEqual(twin.divider(withID: LockedSection.twinID(of: f.dividers[0].id))?.name, "Docs", "one holding both gets a twin")
    // Again (the same update on another Mac, synced here): nothing more.
    XCTAssertFalse(LockedSection.repair(ws, migrating: true))
    XCTAssertEqual(ws.folders.count, 2)
  }

  func testTheTwinsIdIsTheSameOnEveryMacAndNeverTheFoldersOwn() {
    let id = UUID()
    XCTAssertEqual(LockedSection.twinID(of: id), LockedSection.twinID(of: id))
    XCTAssertNotEqual(LockedSection.twinID(of: id), id)
    XCTAssertNotEqual(LockedSection.twinID(of: LockedSection.twinID(of: id)), id, "a twin's twin isn't the folder again")
    XCTAssertNotEqual(LockedSection.twinID(of: UUID()), LockedSection.twinID(of: id))
  }

  func testRepairTakesAnUnlockedPageOutOfALockedFolder() {
    let l = tab("l", locked: true); let a = tab("a"); tab("b")
    let f = folder("F", locked: true); put(l, in: f); put(a, in: f)
    XCTAssertTrue(LockedSection.repair(ws, migrating: true))
    XCTAssertNil(a.membership)
    FolderLayout.normalize(ws)
    XCTAssertEqual(shown(), ["🔒[F]", "🔒l", "──", "+", "a", "b"])
  }

  func testRepairingEveryWorkspaceRecordsTheChanges() {
    let a = tab("a", locked: true)
    let f = folder("F"); put(a, in: f)
    _ = library.changeLog.drain()
    actions.repairLockedSections(migrating: true)
    XCTAssertTrue(f.isLocked)
    XCTAssertTrue(library.changeLog.drain().folders.contains(f), "saved and synced like a change made by hand")
  }

  // MARK: Storage

  func testAFoldersLockIsSavedAndSynced() {
    let f = folder("F", locked: true)
    XCTAssertTrue(SessionStore.record(for: f, in: ws).locked)
    let restored = SessionStore.folders([SessionStore.record(for: f, in: ws)], dividers: [:])
    XCTAssertEqual(restored.first?.isLocked, true)
    XCTAssertEqual(LiveSyncRecords.folderRecord(f, in: library)?["locked"]?.bool, true)
  }
}
