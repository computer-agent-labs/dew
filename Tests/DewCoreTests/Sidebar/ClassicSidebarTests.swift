import XCTest
@testable import DewCore

/// Classic sidebar on, which turns both features off: no Pinned section
/// (`PinnedSection.isEnabled` false), the sidebar as it was before it. The rows, locking, Clear, new pages' places, drops
/// and older data are as on main before the Pinned section; "Keep pinned pages on top" orders pinned pages again.
@MainActor
final class ClassicSidebarTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var effects: RecordingEffects!
  private var preferences: Preferences!

  override func setUp() async throws {
    PinnedSection.isEnabled = false
    library = Fixture.library()
    ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    effects = RecordingEffects()
    preferences = Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("classic-sidebar-"))!)
    actions = BrowserActions(library: library, preferences: preferences, effects: effects)
  }

  override func tearDown() async throws {
    PinnedSection.isEnabled = true
  }

  @discardableResult
  private func tab(_ n: String, parent: BrowserTab? = nil, pinned: Bool = false, side: Bool = false) -> BrowserTab {
    let t = Fixture.tab("https://\(n).com", title: n, in: ws, parent: parent)
    t.displayInSideView = side
    if pinned { t.pinned = true; t.pinnedURL = t.url }
    return t
  }

  private var order: [String] { ws.tabs.map { $0.title ?? "" } }

  /// "+" a New Page button ("+?" the empty workspace's), "#main" / "#side" the labels.
  private func shown() -> [String] {
    SidebarRowsBuilder.rows(for: ws, drag: nil).map { row in
      switch row.kind {
      case .actions: return "──"
      case .createPage(let s): return s == .side ? "+side" : s == nil ? "+?" : "+"
      case .tab(let t, _): return (t.pinned ? "🔒" : "") + (t.title ?? "")
      case .header(let s): return "#\(s.rawValue)"
      default: return "?"
      }
    }
  }

  func testTheRowsAreAsBeforeThePinnedSection() {
    XCTAssertEqual(shown(), ["+?"], "an empty workspace has its own New Page row")
    let alone = tab("only", side: true)
    XCTAssertEqual(shown(), ["+?", "#side", "only", "+side"], "no label over an empty Main: its New Page row is first")
    alone.displayInSideView = false
    alone.title = "a"
    tab("b", pinned: true)
    XCTAssertEqual(shown(), ["a", "🔒b", "+"], "no line in the list, locked pages where they are, New Page last")
    tab("s", side: true)
    XCTAssertEqual(shown(), ["#main", "a", "🔒b", "+", "#side", "s", "+side"])
  }

  func testPinningLeavesThePageWhereItIs() {
    let a = tab("a"); tab("b"); let c = tab("c")
    actions.togglePin(c)
    XCTAssertTrue(c.pinned)
    XCTAssertEqual(order, ["a", "b", "c"], "nothing moves")
    actions.togglePin(c)
    XCTAssertFalse(c.pinned)
    XCTAssertEqual(order, ["a", "b", "c"])
    _ = a
  }

  func testKeepPinnedPagesOnTopOrdersThemAsBefore() {
    tab("a"); tab("b"); let c = tab("c")
    preferences.orderedPinnedTabList = true
    actions.togglePin(c)
    XCTAssertEqual(order, ["c", "a", "b"], "the locked page goes first among its siblings")
  }

  func testClearClosesEveryUnpinnedPage() {
    let a = tab("a", pinned: true); let sub = tab("sub", parent: a); let b = tab("b")
    XCTAssertTrue(PinnedSection.isClearTarget(sub), "an unlocked subpage of a locked page is closed, as before")
    XCTAssertTrue(PinnedSection.isClearTarget(b))
    XCTAssertFalse(PinnedSection.isClearTarget(a))
    XCTAssertEqual(PinnedSection.clearTargets(in: ws).map { $0.title ?? "" }, ["sub", "b"])
  }

  func testANewPageGoesLast() throws {
    tab("a", pinned: true); let b = tab("b"); tab("c")
    actions.goToTab(b)
    let page = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertTrue(ws.tabs.last === page, "after the workspace's last page")
    actions.discardNewPage(page)
    ws.primaryTab = nil
    let noSelection = try XCTUnwrap(actions.newPage(openCommandBar: false))
    XCTAssertTrue(ws.tabs.last === noSelection, "still last when no Main page is selected")
  }

  func testADropDoesNotChangeAPin() {
    let a = tab("a", pinned: true); let b = tab("b"); let c = tab("c")
    var drag = TabDragSession(draggingTab: c)
    drag.updateVertical(over: a, fractionY: 0.2)
    TabDropResolver.dropOnList(drag, actions: actions)
    XCTAssertFalse(c.pinned, "dropped among locked pages, it stays unlocked")
    XCTAssertEqual(order, ["c", "a", "b"])
    drag = TabDragSession(draggingTab: a)
    drag.updateVertical(over: b, fractionY: 0.8)
    TabDropResolver.dropOnList(drag, actions: actions)
    XCTAssertTrue(a.pinned, "dropped among unlocked pages, it stays locked")
  }

  func testTheListKeepsItsOrderAndANewPageDropGoesToItsEnd() {
    let a = tab("a"); tab("b", pinned: true); let c = tab("c")
    FolderLayout.normalize(ws)
    XCTAssertEqual(order, ["a", "b", "c"], "a locked page isn't sorted first")
    var drag = TabDragSession(draggingTab: a)
    drag.enterCreatePage(section: .main, in: ws)
    XCTAssertEqual(drag.draggedPosition, DropSlot(tab: c, above: false), "New Page is the list's end")
    TabDropResolver.dropOnCreatePage(.main, session: drag, actions: actions)
    XCTAssertEqual(order, ["b", "c", "a"])
    XCTAssertEqual(effects.undoStack.count, 1, "a drop is one Undo")
    effects.performUndo()
    XCTAssertEqual(order, ["a", "b", "c"])
  }

  func testOlderDataIsLeftAlone() {
    let a = tab("a"); let sub = tab("sub", parent: a, pinned: true)
    let folder = PageFolder(name: "F")
    ws.insertFolder(folder)
    let f1 = tab("f1", pinned: true); let f2 = tab("f2")
    f1.setMembership(FolderMembership(folderID: folder.id, dividerID: nil))
    f2.setMembership(FolderMembership(folderID: folder.id, dividerID: nil))
    XCTAssertFalse(PinnedSection.repair(ws, migrating: true))
    XCTAssertTrue(sub.parent === a, "a locked subpage stays under its page")
    XCTAssertEqual(ws.folders.count, 1, "no locked twin")
    XCTAssertFalse(folder.isPinned)
  }
}
