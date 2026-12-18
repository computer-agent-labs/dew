import XCTest
@testable import DewCore

/// The strip's rows (`SidebarStripRow`): their gaps land a dragged page where the slot showed it, as a drop in the list
/// does (in or out of a folder, as a subpage), a pill's middle takes it into a folder or a page, or pairs it.
@MainActor
final class SidebarStripRowTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var actions: BrowserActions!
  private var effects: RecordingEffects!
  private var defaults: UserDefaults!
  private var suiteName = ""

  override func setUp() async throws {
    suiteName = "DewCoreTests.SidebarStripRow.\(name)"
    defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    library = Fixture.library()
    ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: defaults), effects: effects)
  }

  override func tearDown() async throws {
    defaults.removePersistentDomain(forName: suiteName)
  }

  @discardableResult
  private func tab(_ n: String, parent: BrowserTab? = nil, side: Bool = false) -> BrowserTab {
    let t = Fixture.tab("https://\(n).com", title: n, in: ws, parent: parent)
    t.displayInSideView = side
    return t
  }

  private func folder(_ name: String, _ pages: [BrowserTab]) -> PageFolder {
    let f = PageFolder(name: name)
    ws.insertFolder(f)
    for p in pages { p.setMembership(FolderMembership(folderID: f.id)) }
    FolderLayout.normalize(ws)
    return f
  }

  /// The list as the strip shows it: "a(a1)", "[F b c]", "side(s)".
  private var shown: String {
    SidebarStripItems.items(for: ws).map { item in
      @MainActor func page(_ t: BrowserTab) -> String {
        let subs = t.childTabs.filter { !$0.liveState.pendingDeletion }
        return (t.title ?? "") + (subs.isEmpty ? "" : "(\(subs.map { $0.title ?? "" }.joined(separator: " ")))")
      }
      switch item {
      case .page(let t, _), .pinned(let t, _): return page(t)
      case .side(let t, _): return "side(\(page(t)))"
      case .folder(let f, _): return "[\(f.name) \(FolderLayout.rootPages(in: f).map(page).joined(separator: " "))]"
      }
    }.joined(separator: " ")
  }

  /// Entries of a row by name: "a", "[F]" (a folder), "b" (a page in a drawer).
  private func names(_ row: SidebarStripRow) -> [String] {
    row.entries.map { e in
      switch e.kind {
      case .item(.folder(let f, _)): return "[\(f.name)]"
      case .item(let item): return item.pages.first?.title ?? ""
      case .member(let t, _, _, _): return t.title ?? ""
      }
    }
  }

  private func entry(_ row: SidebarStripRow, _ name: String) -> StripRowEntry {
    zip(row.entries, names(row)).first { $0.1 == name }!.0
  }

  // MARK: Drops through the gaps

  func testDropsLandWhereTheSlotShowedThem() {
    // One table: the row, what's dragged, the gap (left or right of an entry), the list after the drop.
    struct Row { var name: String; var drag: String; var gap: (String, Bool); var after: String }
    let rows: [Row] = [
      Row(name: "before a pill", drag: "d", gap: ("a", true), after: "d a(a1) [F b c] e"),
      Row(name: "after a pill", drag: "a", gap: ("e", false), after: "[F b c] d e a(a1)"),
      Row(name: "right before a folder: outside it", drag: "e", gap: ("[F]", true), after: "a(a1) e [F b c] d"),
    ]
    for (i, r) in rows.enumerated() {
      ws = Fixture.workspace("W\(i)", in: library)
      library.currentWorkspace = ws
      let a = tab("a"); tab("a1", parent: a)
      let b = tab("b"); let c = tab("c")
      tab("d"); tab("e")
      _ = folder("F", [b, c])
      // e after d, outside the folder, at the end.
      let dragged = page(r.drag)!
      let row = SidebarStripRow.strip(for: ws, dragged: .page(dragged))
      let e = entry(row, r.gap.0)
      XCTAssertTrue(row.drop(.page(dragged), at: .gap(r.gap.1 ? e.gapBefore : e.gapAfter), actions: actions), r.name)
      XCTAssertEqual(shown, r.after, r.name)
    }
  }

  private func page(_ title: String) -> BrowserTab? { ws.tabs.first { $0.title == title } }

  /// A pinned pill has its gaps as every pill does (it had none, so it couldn't be picked up at all): dragged, it lands
  /// where the slot showed it among the pinned ones; a page dropped among them is pinned there.
  func testPinnedPillsHaveGapsAndADropAmongThemPins() {
    let p1 = tab("p1"); let p2 = tab("p2"); tab("a"); let b = tab("b")
    actions.togglePin(p1)
    actions.togglePin(p2)
    XCTAssertEqual(shown, "p1 p2 a b")
    let still = SidebarStripRow.strip(for: ws)
    XCTAssertTrue(still.entries.prefix(2).allSatisfy { $0.gapBefore >= 0 && $0.gapAfter >= 0 }, "the pinned pills have gaps: they can be picked up")

    let row = SidebarStripRow.strip(for: ws, dragged: .page(p2))
    XCTAssertTrue(row.drop(.page(p2), at: .gap(entry(row, "p1").gapBefore), actions: actions), "a pinned pill reorders")
    XCTAssertEqual(shown, "p2 p1 a b")
    XCTAssertTrue(p2.pinned, "still pinned")

    let into = SidebarStripRow.strip(for: ws, dragged: .page(b))
    XCTAssertTrue(into.drop(.page(b), at: .gap(entry(into, "p1").gapAfter), actions: actions), "a page among the pinned ones")
    XCTAssertTrue(b.pinned, "dropped among the pinned pills, it's pinned")
    XCTAssertEqual(shown, "p2 p1 b a")
  }

  /// A short lift of Main's only page sent it to Side (the last gap won with no pill left in view)
  /// or, after a pinned pill, pinned it; a folder let go beside a Side page went to Side, emptied.
  func testAShortLiftStaysInItsSectionAndAFolderNeverGoesToSide() {
    let a = tab("a")
    let lone = SidebarStripRow.strip(for: ws, dragged: .page(a))
    XCTAssertNil(lone.target(x: 40, frames: [:], slot: nil, current: nil, dragged: .page(a)),
                 "nothing else in view: no place to move it to")

    let p = tab("p")
    actions.togglePin(p)
    let row = SidebarStripRow.strip(for: ws, dragged: .page(a))
    let frames = [p.id: CGFloat(0)...36]
    let past = row.target(x: 60, frames: frames, slot: nil, current: nil, dragged: .page(a))
    XCTAssertEqual(past, .gap(row.pinnedGaps.upperBound), "past the pinned pill: Main's place, not the Pinned section's end")
    XCTAssertTrue(row.drop(.page(a), at: past!, actions: actions))
    XCTAssertFalse(a.pinned, "not pinned")
    XCTAssertFalse(a.displayInSideView, "still Main's")

    let b = tab("b"); let c = tab("c"); tab("s", side: true)
    let f = folder("F", [b, c])
    let withSide = SidebarStripRow.strip(for: ws, dragged: .folder(f))
    XCTAssertFalse(withSide.drop(.folder(f), at: .gap(entry(withSide, "s").gapBefore), actions: actions), "Side takes no folder")
    XCTAssertEqual(FolderLayout.rootPages(in: f).count, 2, "the folder keeps its pages")
    XCTAssertFalse(b.displayInSideView || c.displayInSideView)
  }

  /// A folder lifted a little (one pinned page, the folder Main's only item) let go on Main's empty
  /// place lost its pages, unfiled; a page let go in a Pinned section of only an empty folder landed in Main.
  func testAFolderKeepsItsPagesOnAnEmptyPlaceAndAnEmptyPinnedSectionPins() {
    let p = tab("p"); let b = tab("b"); let c = tab("c")
    actions.togglePin(p)
    let f = folder("F", [b, c])
    let row = SidebarStripRow.strip(for: ws, dragged: .folder(f))
    XCTAssertFalse(row.drop(.folder(f), at: .gap(row.pinnedGaps.upperBound), actions: actions), "where it is already")
    XCTAssertEqual(FolderLayout.rootPages(in: f).count, 2, "the folder keeps its pages")

    ws = Fixture.workspace("E", in: library)
    library.currentWorkspace = ws
    let pinnedFolder = PageFolder(name: "P")
    ws.insertFolder(pinnedFolder)
    pinnedFolder.isPinned = true
    let d = tab("d")
    let only = SidebarStripRow.strip(for: ws, dragged: .page(d))
    let gap = entry(only, "[P]").gapBefore
    XCTAssertTrue(only.pinnedGaps.contains(gap))
    XCTAssertTrue(only.drop(.page(d), at: .gap(gap), actions: actions))
    XCTAssertTrue(d.pinned, "the Pinned section's place pins it")
  }

  /// A short lift let go where it was picked up comes home (the only pin unpinned, its home
  /// read as Main's first place); off the pills the Pinned line decides the section (3 pt left of it stayed Main's);
  /// before a Pinned section's only, empty folder, a folder stayed in Main and a page went after it.
  func testAShortLiftComesHomeAndThePinnedLineDecidesTheSection() throws {
    let p = tab("p"); tab("m"); tab("n")
    actions.togglePin(p)
    let home = try XCTUnwrap(SidebarStripRow.home(of: .page(p), in: ws))
    let lifted = SidebarStripRow.strip(for: ws, dragged: .page(p))
    XCTAssertTrue(lifted.pinnedGaps.contains(home), "the only pin's home is the Pinned section's place")
    XCTAssertTrue(lifted.drop(.page(p), at: .gap(home), actions: actions))
    XCTAssertTrue(p.pinned, "let go at home, still pinned")
    XCTAssertEqual(shown, "p m n")

    let b = tab("b"); let c = tab("c"); let d = tab("d"); let e = tab("e")
    let alpha = folder("Alpha", [b, c]), bravo = folder("Bravo", [d, e])
    let folderHome = try XCTUnwrap(SidebarStripRow.home(of: .folder(alpha), in: ws))
    let withoutAlpha = SidebarStripRow.strip(for: ws, dragged: .folder(alpha))
    XCTAssertEqual(folderHome, entry(withoutAlpha, "[Bravo]").gapBefore, "a folder's home: before the folder after it")
    XCTAssertTrue(withoutAlpha.drop(.folder(alpha), at: .gap(folderHome), actions: actions))
    XCTAssertEqual(FolderLayout.rootPages(in: alpha).count, 2)
    XCTAssertEqual(FolderLayout.rootPages(in: bravo).count, 2, "no folder took the other")

    // Off the pills, the line's side: left of it the Pinned section's end, right of it Main's first place.
    let m = page("m")!
    let row = SidebarStripRow.strip(for: ws, dragged: .page(m))
    let frames = [p.id: CGFloat(0)...36, page("n")!.id: CGFloat(100)...200]
    let left = row.target(x: 45, frames: frames, slot: nil, current: nil, dragged: .page(m), ruleX: 48)
    XCTAssertEqual(left, .gap(entry(row, "p").gapAfter), "left of the line: the Pinned section's end")
    let right = row.target(x: 51, frames: frames, slot: nil, current: nil, dragged: .page(m), ruleX: 48)
    XCTAssertEqual(right, .gap(row.pinnedGaps.upperBound), "right of the line: Main's first place")
    XCTAssertTrue(row.drop(.page(m), at: left!, actions: actions))
    XCTAssertTrue(m.pinned, "let go left of the line, pinned")

    // A Pinned section of only an empty folder: what's let go before it is pinned before it, a folder with its pages.
    ws = Fixture.workspace("E", in: library)
    library.currentWorkspace = ws
    let empty = PageFolder(name: "P")
    ws.insertFolder(empty)
    empty.isPinned = true
    let x = tab("x"), y = tab("y")
    let filed = folder("F", [x, y])
    let before = SidebarStripRow.strip(for: ws, dragged: .folder(filed))
    XCTAssertTrue(before.drop(.folder(filed), at: .gap(entry(before, "[P]").gapBefore), actions: actions))
    XCTAssertTrue(PinnedSection.isPinned(filed), "the folder is pinned")
    XCTAssertEqual(FolderLayout.rootPages(in: filed).count, 2, "with its pages")
    XCTAssertEqual(names(SidebarStripRow.strip(for: ws)).prefix(2), ["[F]", "[P]"], "before the empty folder")

    ws = Fixture.workspace("G", in: library)
    library.currentWorkspace = ws
    let alone = PageFolder(name: "P")
    ws.insertFolder(alone)
    alone.isPinned = true
    let z = tab("z")
    let pageRow = SidebarStripRow.strip(for: ws, dragged: .page(z))
    XCTAssertTrue(pageRow.drop(.page(z), at: .gap(entry(pageRow, "[P]").gapBefore), actions: actions))
    XCTAssertTrue(z.pinned)
    XCTAssertEqual(names(SidebarStripRow.strip(for: ws)).prefix(2), ["z", "[P]"], "before the empty folder")
  }

  /// Every Main page pinned and Side pages after the line (2026-12-06): right of the line, short of Side's first pill, is
  /// Main's empty place, not Side's top; a pin let go there comes to Main, unpinned, as on the column's empty Main area.
  /// Main's drop area takes it the same way: a new session of a pin among pins starts at its pinned place, and entered
  /// as Main's New Page (no Main page to place by) it has none, so the drop unpins it.
  func testWithEveryMainPagePinnedRightOfTheLineIsMainsEmptyPlace() throws {
    let p = tab("p"), q = tab("q")
    let s = tab("s", side: true), t = tab("t", side: true)
    actions.togglePin(p)
    actions.togglePin(q)
    XCTAssertEqual(shown, "p q side(s) side(t)")
    let row = SidebarStripRow.strip(for: ws, dragged: .page(q))
    let frames = [p.id: CGFloat(0)...36, s.id: CGFloat(120)...220, t.id: CGFloat(224)...324]
    let right = row.target(x: 60, frames: frames, slot: nil, current: nil, dragged: .page(q), ruleX: 48)
    XCTAssertEqual(right, .gap(row.pinnedGaps.upperBound), "right of the line, before Side: Main's empty place")
    let onSide = row.target(x: 130, frames: frames, slot: nil, current: nil, dragged: .page(q), ruleX: 48)
    XCTAssertEqual(onSide, .gap(entry(row, "s").gapBefore), "on Side's first pill: Side's top")
    XCTAssertEqual(row.sectionHeaderGap(.main), row.firstMainGap, "without New Page, an empty Main area survives below the pins")
    let scrolled = [s.id: CGFloat(120)...220, t.id: CGFloat(224)...324]
    for (x, expected) in [(CGFloat(105), row.pinnedGaps.upperBound), (113, entry(row, "s").gapBefore),
                          (222, entry(row, "t").gapBefore), (326, entry(row, "t").gapAfter)] {
      XCTAssertEqual(row.target(x: x, frames: scrolled, slot: nil, current: nil, dragged: .page(q), sideLabelX: 110),
                     .gap(expected), "the Side label still bounds Main when the hairline scrolls away")
    }
    // The slot's room kept from Side's top (where it stood before the row scrolled) is still Main's place there.
    let sideTop = StripTarget.gap(entry(row, "s").gapBefore)
    XCTAssertEqual(row.target(x: 100, frames: scrolled, slot: 94...106, current: sideTop, dragged: .page(q), sideLabelX: 110),
                   .gap(row.pinnedGaps.upperBound), "a room kept from Side's top, left of the Side label, is Main's place")
    let original = ws.tabs.map(\.id)
    XCTAssertTrue(row.drop(.page(q), at: try XCTUnwrap(right), actions: actions))
    XCTAssertFalse(q.pinned, "let go right of the line: unpinned")
    XCTAssertFalse(q.displayInSideView, "in Main, not Side")
    XCTAssertEqual(shown, "p q side(s) side(t)")

    effects.performUndo()
    XCTAssertEqual(ws.tabs.map(\.id), original)
    XCTAssertTrue(q.pinned)
    XCTAssertEqual(q.pinnedURL, q.url)
    let session = TabDragSession(draggingTab: q)
    XCTAssertNotNil(session.draggedPosition, "a new session of a pin among pins starts at its pinned place")
    let cell = try XCTUnwrap(StripSectionTarget.mainCell(for: session, showsCreate: true))
    XCTAssertEqual(cell, .empty(.main))
    cell.prepare(session, in: ws)
    XCTAssertNil(session.draggedPosition, "the empty area clears the pickup position")
    XCTAssertEqual(cell.drop(session, in: ws, actions: actions), .sectionChanged)
    XCTAssertFalse(q.pinned, "Main's drop area: unpinned")
    XCTAssertFalse(q.displayInSideView)
    effects.performUndo()
    XCTAssertEqual(ws.tabs.map(\.id), original)

    ws.liveState.selection = [p, q]
    let multi = TabDragSession(draggingTab: q)
    let projected = SidebarStripRow.strip(for: ws, dragged: .page(q), session: multi)
    XCTAssertEqual(projected.entries.map(\.id), [s.id, t.id])
    cell.prepare(multi, in: ws)
    XCTAssertEqual(cell.drop(multi, in: ws, actions: actions), .sectionChanged)
    XCTAssertFalse(p.pinned || q.pinned)
    XCTAssertEqual(ws.liveState.selection, [p, q])
    effects.performUndo()
    XCTAssertTrue(p.pinned && q.pinned)
    XCTAssertEqual(ws.tabs.map(\.id), original)
  }

  func testTheEmptyMainCellAndNamedCreateHaveDifferentSourcePolicies() throws {
    let s = tab("s", side: true), another = tab("another", side: true)
    let side = TabDragSession(draggingTab: s)
    let empty = StripSectionTarget.empty(.main)
    XCTAssertEqual(StripSectionTarget.mainCell(for: side, showsCreate: false), empty)
    XCTAssertNotNil(side.draggedPosition)
    empty.prepare(side, in: ws)
    XCTAssertNil(side.draggedPosition)
    XCTAssertEqual(empty.drop(side, in: ws, actions: actions), .sectionChanged)
    XCTAssertFalse(s.displayInSideView)
    XCTAssertTrue(another.displayInSideView)

    for hasPages in [true, false] {
      ws = Fixture.workspace("Folder destination", in: library)
      library.currentWorkspace = ws
      let main = tab("main")
      let f = folder("F", hasPages ? [tab("member")] : [])
      actions.applyPin(true, toFolder: f)
      let session = TabDragSession(draggingFolder: f)
      XCTAssertNil(StripSectionTarget.mainCell(for: session, showsCreate: false))
      XCTAssertFalse(empty.accepts(session, in: ws))
      XCTAssertEqual(empty.drop(session, in: ws, actions: actions), .cancelled)
      XCTAssertTrue(PinnedSection.isPinned(f))
      let create = try XCTUnwrap(StripSectionTarget.mainCell(for: session, showsCreate: true))
      XCTAssertEqual(create, .create(.main))
      create.prepare(session, in: ws)
      XCTAssertEqual(session.draggedPosition?.tab.id, main.id)
      XCTAssertEqual(create.drop(session, in: ws, actions: actions), .reordered)
      XCTAssertFalse(PinnedSection.isPinned(f))
      XCTAssertEqual(FolderLayout.rootPages(in: f).count, hasPages ? 1 : 0)
    }
  }

  func testSectionCreateUsesClassicOrderAndQuickRejectsPinning() throws {
    let pinned = PinnedSection.isEnabled
    defer { PinnedSection.isEnabled = pinned }
    let first = tab("first"), lifted = tab("lifted"), last = tab("last")
    actions.togglePin(first)
    let create = StripSectionTarget.create(.main)
    PinnedSection.isEnabled = false
    let classic = TabDragSession(draggingTab: lifted)
    let classicRow = SidebarStripRow.strip(for: ws, dragged: .page(lifted))
    XCTAssertTrue(classicRow.pinnedGaps.isEmpty || !classicRow.pinnedGaps.contains(entry(classicRow, "first").gapBefore))
    XCTAssertFalse(StripSectionTarget.pin.accepts(classic, in: ws))
    create.prepare(classic, in: ws)
    XCTAssertEqual(classic.draggedPosition, DropSlot(tab: last, above: false))
    XCTAssertEqual(create.drop(classic, in: ws, actions: actions), .reordered)
    XCTAssertEqual(ws.primaryTabs.map(\.id), [first.id, last.id, lifted.id])
    XCTAssertTrue(first.pinned)

    PinnedSection.isEnabled = true
    ws = library.ensureQuick()
    let quickPage = tab("quick")
    let quick = TabDragSession(draggingTab: quickPage)
    XCTAssertFalse(StripSectionTarget.pin.accepts(quick, in: ws))
    XCTAssertEqual(StripSectionTarget.pin.drop(quick, in: ws, actions: actions), .cancelled)
    XCTAssertFalse(quickPage.pinned)
  }

  func testTheEmptySideLabelUsesMainLastFolderWithoutStartingAHold() throws {
    let first = tab("first"), second = tab("second"), last = tab("last")
    let group = folder("Last folder", [first, second, last])
    let session = TabDragSession(draggingTab: first)
    let strip = SidebarStripRow.strip(for: ws, dragged: .page(first), session: session)
    let placement = try XCTUnwrap(strip.projectEmptySideLabel(session: session, in: ws, library: library,
                                                             showsCreate: false, openFolderID: nil))
    XCTAssertEqual(session.keptEmpty, .side)
    XCTAssertEqual(placement.target, .folder(group))
    XCTAssertFalse(session.holdsRow)
    XCTAssertEqual(placement.drop(session, in: ws, actions: actions), .reordered)
    XCTAssertEqual(FolderLayout.rootPages(in: group).map(\.id), [second.id, last.id, first.id])
  }

  func testSectionHeaderVisitsTheFirstEmptyFolder() throws {
    let a = tab("a"), moving = tab("moving")
    let first = folder("First", [])
    first.setAnchor(FolderAnchor(before: a.id))
    let original = PinnedSection.isEnabled
    defer { PinnedSection.isEnabled = original }
    for enabled in [false, true] {
      PinnedSection.isEnabled = enabled
      let dragged = StripDragged.page(moving)
      let row = SidebarStripRow.strip(for: ws, dragged: dragged)
      let session = TabDragSession(draggingTab: moving)
      let gap = try XCTUnwrap(row.sectionHeaderGap(.main))
      let header = try XCTUnwrap(row.projectHeaderGap(gap, session: session, in: ws, library: library, openFolderID: nil))
      XCTAssertEqual(header.target, .folder(first))
      XCTAssertEqual(header.drop(session, in: ws, actions: actions), .reordered)
      XCTAssertEqual(moving.folderID, first.id)
      effects.performUndo()
    }
  }

  func testABatchReservesTheFirstSurvivingGapAfterItsGrabbedPage() {
    let a = tab("a"); tab("b"); let c = tab("c"); tab("d"); tab("e")
    ws.liveState.selection = [a, c]
    let carried = StripDragged.page(c)
    let row = SidebarStripRow.strip(for: ws, dragged: carried)
    XCTAssertEqual(SidebarStripRow.home(of: carried, in: ws), entry(row, "d").gapBefore)
  }

  func testStuckHeaderAndViewportEdgesUseExposedPills() throws {
    let a = tab("a"), b = tab("b"), c = tab("c")
    let row = SidebarStripRow.strip(for: ws, dragged: .page(c))
    let frames = [a.id: CGFloat(-20)...40, b.id: CGFloat(44)...98]
    XCTAssertEqual(row.firstExposedGap(after: 15, frames: frames), entry(row, "b").gapBefore)
    XCTAssertEqual(row.firstExposedGap(after: 15, frames: [a.id: CGFloat(-20)...40]), entry(row, "a").gapBefore)
    let overhang = row.target(x: -6, frames: frames, slot: nil, current: nil, dragged: .page(c),
                              viewport: 0...150, canScrollBefore: true)
    XCTAssertEqual(overhang, .gap(entry(row, "a").gapBefore))
    let outside = row.target(x: -6, frames: frames, slot: nil, current: nil, dragged: .page(c),
                             viewport: 0...150)
    XCTAssertNil(outside)
    let rounded = row.target(x: 98.5, frames: frames, slot: nil, current: nil, dragged: .page(c), viewport: 0...150)
    XCTAssertEqual(rounded, .gap(entry(row, "b").gapAfter))
    // The spacing after the last pill is still "after it", as between two pills; past it, blank.
    let inSpacing = row.target(x: 101, frames: frames, slot: nil, current: nil, dragged: .page(c), viewport: 0...150)
    XCTAssertEqual(inSpacing, .gap(entry(row, "b").gapAfter))
    let pastEnd = row.target(x: 103, frames: frames, slot: nil, current: nil, dragged: .page(c), viewport: 0...150)
    XCTAssertNil(pastEnd)
    let dead = row.target(x: 132, frames: frames, slot: nil, current: nil, dragged: .page(c), viewport: 0...150)
    XCTAssertNil(dead)
  }

  /// The row opens for the slot, so the pills next to the pointer move off as it shows: beside the slot's room is the
  /// slot's place, as beside a pill is that pill's side, or the place went and came back at every move (and under a
  /// still pointer), each time with a tick.
  func testBesideTheSlotsRoomIsTheSlotsPlace() throws {
    let a = tab("a"), b = tab("b"), c = tab("c")
    let row = SidebarStripRow.strip(for: ws, dragged: .page(c))
    let first = StripTarget.gap(entry(row, "a").gapBefore)
    // The slot first in the row, the pills after it: just before it is still before a.
    let opened = [a.id: CGFloat(50)...90, b.id: CGFloat(94)...134]
    XCTAssertEqual(row.target(x: 5, frames: opened, slot: 10...46, current: first, dragged: .page(c), viewport: 0...300), first)
    // Closed up (no slot), the same point is a's left side: the same place either way.
    XCTAssertEqual(row.target(x: 5, frames: [a.id: CGFloat(10)...50, b.id: CGFloat(54)...94], slot: nil, current: nil,
                              dragged: .page(c), viewport: 0...300), first)
    // The slot last: its spacing is still its place; past that, blank, as past the last pill.
    let last = StripTarget.gap(entry(row, "b").gapAfter)
    let ends = [a.id: CGFloat(0)...40, b.id: CGFloat(44)...84]
    XCTAssertEqual(row.target(x: 126, frames: ends, slot: 88...124, current: last, dragged: .page(c), viewport: 0...300), last)
    XCTAssertNil(row.target(x: 130, frames: ends, slot: 88...124, current: last, dragged: .page(c), viewport: 0...300))
    // Two pills far apart (a label between them): each point between is the nearer pill's side, never blank.
    let apart = [a.id: CGFloat(0)...40, b.id: CGFloat(80)...120]
    XCTAssertEqual(row.target(x: 59, frames: apart, slot: nil, current: nil, dragged: .page(c), viewport: 0...300),
                   .gap(entry(row, "a").gapAfter))
    XCTAssertEqual(row.target(x: 61, frames: apart, slot: nil, current: nil, dragged: .page(c), viewport: 0...300),
                   .gap(entry(row, "b").gapBefore))
  }

  func testADropBetweenEmptyPinnedFoldersKeepsThemOnEachSideOfTheSlot() throws {
    let p = tab("pin"), moving = tab("moving")
    actions.togglePin(p)
    let leading = PageFolder(name: "Leading", isPinned: true)
    let trailing = PageFolder(name: "Trailing", isPinned: true)
    ws.insertFolder(leading)
    ws.insertFolder(trailing)
    leading.setAnchor(FolderAnchor(after: p.id))
    trailing.setAnchor(FolderAnchor(after: p.id))
    let session = TabDragSession(draggingTab: moving)
    let row = SidebarStripRow.strip(for: ws, dragged: .page(moving))
    let gap = entry(row, "[Trailing]").gapBefore
    let placement = try XCTUnwrap(row.projectGap(gap, session: session, in: ws, library: library))
    XCTAssertEqual(placement.target, .gap(gap))
    XCTAssertEqual(placement.drop(session, in: ws, actions: actions), .reordered)
    XCTAssertTrue(moving.pinned)
    XCTAssertEqual(names(SidebarStripRow.strip(for: ws)), ["pin", "[Leading]", "moving", "[Trailing]"])
    effects.performUndo()
    XCTAssertFalse(moving.pinned)
    XCTAssertEqual(names(SidebarStripRow.strip(for: ws)), ["pin", "[Leading]", "[Trailing]", "moving"])

    let empty = PageFolder(name: "Empty", isPinned: true)
    ws.insertFolder(empty)
    empty.setAnchor(FolderAnchor(after: p.id))
    let groupRow = SidebarStripRow.strip(for: ws, dragged: .folder(empty))
    XCTAssertTrue(groupRow.drop(.folder(empty), at: .gap(entry(groupRow, "[Trailing]").gapBefore), actions: actions))
    XCTAssertEqual(names(SidebarStripRow.strip(for: ws)), ["pin", "[Leading]", "[Empty]", "[Trailing]", "moving"])
    let x = PageFolder(name: "X")
    let y = PageFolder(name: "Y")
    ws.insertFolder(x)
    ws.insertFolder(y)
    x.setAnchor(FolderAnchor(after: moving.id))
    y.setAnchor(FolderAnchor(after: moving.id))
    effects.performUndo()
    XCTAssertEqual(ws.folders.map(\.name), ["Leading", "Trailing", "Empty", "X", "Y"])

    let untouched = tab("untouched")
    let secondDrop = SidebarStripRow.strip(for: ws, dragged: .folder(empty))
    XCTAssertTrue(secondDrop.drop(.folder(empty), at: .gap(entry(secondDrop, "[Trailing]").gapBefore), actions: actions))
    ws.reorderFolders([leading, empty, trailing, y, x])
    x.setAnchor(FolderAnchor(before: moving.id))
    untouched.setMembership(FolderMembership(folderID: y.id))
    ws.reorderTabs([p, untouched, moving])
    XCTAssertEqual(names(SidebarStripRow.strip(for: ws)).filter { ["[X]", "moving"].contains($0) }, ["[X]", "moving"])
    effects.performUndo()
    XCTAssertEqual(ws.folders.map(\.name), ["Leading", "Trailing", "Empty", "Y", "X"],
                   "Undo puts back the moved folder and preserves the later order of its peers")
    XCTAssertEqual(names(SidebarStripRow.strip(for: ws)).filter { ["[X]", "moving"].contains($0) }, ["[X]", "moving"],
                   "Undo preserves the visible position of an independently moved empty folder")
    XCTAssertEqual(untouched.folderID, y.id)
    XCTAssertEqual(ws.tabs.map(\.id), [p.id, untouched.id, moving.id])
  }

  func testEmptyFolderDropUndoPreservesItsLaterWorkspaceRoundTrip() throws {
    let anchor = tab("anchor")
    let elsewhere = Fixture.workspace("Elsewhere", in: library)
    let folders = ["A", "B", "C", "D"].map { PageFolder(name: $0) }
    for folder in folders {
      ws.insertFolder(folder)
      folder.setAnchor(FolderAnchor(after: anchor.id))
    }
    let b = folders[1]
    let row = SidebarStripRow.strip(for: ws, dragged: .folder(b))
    XCTAssertTrue(row.drop(.folder(b), at: .gap(entry(row, "[D]").gapBefore), actions: actions))
    XCTAssertEqual(names(SidebarStripRow.strip(for: ws)), ["anchor", "[A]", "[C]", "[B]", "[D]"])
    XCTAssertEqual(effects.undoStack.count, 1)

    let applier = LiveSyncApplier(sources: LiveSyncSources(library: library))
    let key = LiveRecordKey(LiveSyncRecords.folder, b.id.uuidString)
    XCTAssertTrue(applier.apply(LiveApplyPlan(upserts: [key: ["workspace": LiveValue(elsewhere.id)]])).0.failed.isEmpty)
    XCTAssertTrue(applier.apply(LiveApplyPlan(upserts: [key: ["workspace": LiveValue(ws.id)]])).0.failed.isEmpty)
    XCTAssertTrue(ws.folder(withID: b.id) === b)
    XCTAssertEqual(b.anchor, FolderAnchor(after: anchor.id))
    let afterRoundTrip = ["anchor", "[A]", "[C]", "[D]", "[B]"]
    XCTAssertEqual(names(SidebarStripRow.strip(for: ws)), afterRoundTrip)
    XCTAssertEqual(effects.undoStack.count, 1, "the workspace updates did not add a step")

    effects.performUndo()
    XCTAssertEqual(names(SidebarStripRow.strip(for: ws)), afterRoundTrip,
                   "Undo keeps the newer placement of the folder that came back")
  }

  func testEmptyFolderDropCanBeUndoneAfterUndoingItsRemoval() throws {
    try checkEmptyFolderDropAfterUndoing { folder in
      actions.removeFolder(folder)
      XCTAssertNil(folder.workspace)
    }
  }

  func testEmptyFolderDropCanBeUndoneAfterUndoingItsTransfer() throws {
    let elsewhere = Fixture.workspace("Elsewhere", in: library)
    try checkEmptyFolderDropAfterUndoing { folder in
      XCTAssertTrue(actions.moveFolder(folder, to: elsewhere))
      XCTAssertTrue(folder.workspace === elsewhere)
    }
  }

  private func checkEmptyFolderDropAfterUndoing(_ leave: (PageFolder) -> Void) throws {
    let anchor = tab("anchor")
    let folders = ["A", "B", "C"].map { PageFolder(name: $0) }
    for folder in folders {
      ws.insertFolder(folder)
      folder.setAnchor(FolderAnchor(after: anchor.id))
    }
    let b = folders[1]
    let original = ["anchor", "[A]", "[B]", "[C]"]
    let dropped = ["anchor", "[A]", "[C]", "[B]"]

    let row = SidebarStripRow.strip(for: ws, dragged: .folder(b))
    XCTAssertTrue(row.drop(.folder(b), at: .gap(entry(row, "[C]").gapAfter), actions: actions))
    XCTAssertEqual(names(SidebarStripRow.strip(for: ws)), dropped)
    leave(b)
    effects.performUndo()
    XCTAssertTrue(b.workspace === ws)
    XCTAssertEqual(names(SidebarStripRow.strip(for: ws)), dropped)

    XCTAssertEqual(effects.undoStack.count, 1, "the earlier drag is still undoable")
    effects.performUndo()
    XCTAssertEqual(names(SidebarStripRow.strip(for: ws)), original, "Undo restores the order before the drag")
    XCTAssertEqual(effects.undoStack.count, 0)
  }

  func testUndoOfPinningAVisuallyEmptyFolderPreservesItsSideMember() throws {
    let member = tab("member")
    tab("other")
    let source = folder("Folder", [member])
    actions.toggleTabInSideView(member)
    let item = { SidebarStripItems.items(for: self.ws).first { $0.id == source.id } }
    XCTAssertEqual(item()?.inPinnedSection, false)
    XCTAssertTrue(member.displayInSideView)
    XCTAssertEqual(member.folderID, source.id)
    XCTAssertTrue(FolderLayout.rootPages(in: source).isEmpty)

    let session = TabDragSession(draggingFolder: source)
    let pin = StripSectionTarget.pin
    pin.prepare(session, in: ws)
    XCTAssertEqual(pin.drop(session, in: ws, actions: actions), .reordered)
    XCTAssertTrue(source.isPinned)
    XCTAssertEqual(item()?.inPinnedSection, true)
    effects.performUndo()
    XCTAssertFalse(source.isPinned)
    XCTAssertEqual(item()?.inPinnedSection, false)
    XCTAssertTrue(member.displayInSideView)
    actions.toggleTabInSideView(member)
    XCTAssertEqual(FolderLayout.rootPages(in: source), [member], "the page comes back to its original folder")
  }

  /// A pinned folder is the Pinned section's, before its line, as in the list (it was among Main's pills, after the line):
  /// its gaps are the section's, so a page let go beside it is pinned (the section's outline lights).
  func testAPinnedFolderIsInThePinnedSection() {
    let p1 = tab("p1"); tab("a"); let b = tab("b")
    let f = folder("F", [b])
    actions.togglePin(p1)
    actions.togglePin(b)
    XCTAssertTrue(PinnedSection.isPinned(f), "locking a folder's only page pins the folder")
    let row = SidebarStripRow.strip(for: ws)
    XCTAssertEqual(Set(names(row).prefix(2)), ["p1", "[F]"], "the Pinned section first")
    XCTAssertEqual(names(row).dropFirst(2).first, "a")
    XCTAssertEqual(row.pinnedGaps.count, 3, "before p1, before F, the section's end")
    XCTAssertTrue(row.pinnedGaps.contains(entry(row, "[F]").gapAfter), "after the folder: still the Pinned section")
    XCTAssertFalse(row.pinnedGaps.contains(entry(row, "a").gapBefore), "before a: Main")
  }

  /// The Side section's gaps: a Main page dropped among Side's pills goes to Side there, a Side page dropped among Main's
  /// comes to Main; the section's end gap is its own.
  func testSideSectionGapsMoveAPageAcross() {
    struct Row { var name: String; var drag: String; var gap: (String, Bool); var after: String }
    let rows: [Row] = [
      Row(name: "a Main page before a Side one: to Side", drag: "a", gap: ("s", true), after: "b side(a) side(s)"),
      Row(name: "a Main page after the last Side one: to Side, last", drag: "a", gap: ("s", false), after: "b side(s) side(a)"),
      Row(name: "a Side page before a Main one: to Main", drag: "s", gap: ("a", true), after: "s a b"),
    ]
    for (i, r) in rows.enumerated() {
      ws = Fixture.workspace("S\(i)", in: library)
      library.currentWorkspace = ws
      tab("a"); tab("b"); tab("s", side: true)
      let dragged = page(r.drag)!
      let row = SidebarStripRow.strip(for: ws, dragged: .page(dragged))
      let e = entry(row, r.gap.0)
      XCTAssertTrue(row.drop(.page(dragged), at: .gap(r.gap.1 ? e.gapBefore : e.gapAfter), actions: actions), r.name)
      XCTAssertEqual(shown, r.after, r.name)
    }
  }

  /// A folder takes the page in. A page's plain face offers the closer positional gap until a choice is hit.
  func testAPlainPagePillOffersTheNearerGapAndAFolderStillTakesItIn() {
    let a = tab("a"); tab("a1", parent: a)
    let b = tab("b"); let c = tab("c"); let d = tab("d")
    let f = folder("F", [b])
    let row = SidebarStripRow.strip(for: ws, dragged: .page(c))
    var frames: [UUID: ClosedRange<CGFloat>] = [:]
    var x: CGFloat = 0
    for e in row.entries { frames[e.id] = x...(x + 100); x += 104 }
    func at(_ name: String, _ fraction: CGFloat) -> StripTarget? {
      let r = frames[entry(row, name).id]!
      return row.target(x: r.lowerBound + 100 * fraction, frames: frames, slot: nil, current: nil, dragged: .page(c))
    }
    XCTAssertEqual(at("[F]", 0.5), .folder(f), "a folder's middle")
    XCTAssertEqual(at("a", 0.5), .gap(entry(row, "a").gapAfter), "a page with subpages: the gap after its family")
    XCTAssertEqual(at("d", 0.5), .gap(entry(row, "d").gapAfter), "a page alone: the gap after it")
    XCTAssertEqual(at("d", 0.1), .gap(entry(row, "d").gapBefore), "its left end: the gap before it")
    XCTAssertEqual(at("d", 0.9), .gap(entry(row, "d").gapAfter), "its right end: the gap after it")
    let asFolder = row.target(x: frames[f.id]!.lowerBound + 50, frames: frames, slot: nil, current: nil, dragged: .folder(f))
    XCTAssertEqual(asFolder, .folder(f), "a folder over a folder merges it (the list's drop)")

    XCTAssertTrue(row.drop(.page(c), at: .folder(f), actions: actions))
    XCTAssertEqual(shown, "a(a1) [F b c] d")
  }

  /// A favorite dragged off the strip's well and let go among the pills: it leaves the favorites for the place its slot
  /// showed (a gap, a folder's middle, an open drawer's gap), as over the column's list; a page's middle makes no pair.
  func testAFavoriteLetGoOnTheStripBecomesAPageWhereItsSlotShowed() {
    tab("a"); let b = tab("b"); let c = tab("c"); tab("d")
    let f = folder("F", [b, c])
    func favorite(_ n: String) -> BrowserTab { actions.addFavorite(url: URL(string: "https://\(n).com")!, title: n, open: false)! }
    let x = favorite("x")
    let row = SidebarStripRow.strip(for: ws, dragged: .page(x))
    XCTAssertFalse(row.dropFavorite(x, at: .folderWith(page("d")!), in: ws, actions: actions), "a favorite makes no folder")
    XCTAssertTrue(x.isFavorite)
    XCTAssertTrue(row.dropFavorite(x, at: .gap(entry(row, "d").gapBefore), in: ws, actions: actions), "before d")
    XCTAssertFalse(x.isFavorite, "it left the favorites")
    XCTAssertEqual(shown, "a [F b c] x d")

    let y = favorite("y")
    let into = SidebarStripRow.strip(for: ws, dragged: .page(y))
    XCTAssertTrue(into.dropFavorite(y, at: .folder(f), in: ws, actions: actions), "a folder's middle")
    XCTAssertEqual(shown, "a [F b c y] x d")

    let z = favorite("z")
    let item = SidebarStripItems.items(for: ws).first { $0.id == f.id }!
    let drawer = SidebarStripRow.drawer(for: item, dragged: .page(z))
    XCTAssertTrue(drawer.dropFavorite(z, at: .gap(entry(drawer, "b").gapAfter), in: ws, actions: actions), "an open drawer's gap")
    XCTAssertEqual(shown, "a [F b z c y] x d")
  }

  func testTheEndsOfAFolderPillUseItsFirstAndLastPagesInSectionOrder() throws {
    let a = tab("a"), c = tab("c"), e = tab("e"), b = tab("b")
    let f = folder("F", [c, e])
    let divider = try XCTUnwrap(actions.createDivider(with: [c], in: f))
    let row = SidebarStripRow.strip(for: ws, dragged: .page(b))
    let pill = try XCTUnwrap(row.entries.first { $0.id == f.id })

    XCTAssertEqual(FolderLayout.pages(in: f), [c, e])
    XCTAssertEqual(row.gaps[pill.gapBefore].slot, DropSlot(tab: c, above: true, membership: nil))
    XCTAssertEqual(row.gaps[pill.gapAfter].slot, DropSlot(tab: e, above: false, membership: nil))
    XCTAssertTrue(row.drop(.page(b), at: .gap(pill.gapBefore), actions: actions))
    XCTAssertEqual(ws.primaryTabs, [a, b, c, e])
    XCTAssertNil(b.folderID)
    XCTAssertEqual(c.dividerID, divider.id)
    XCTAssertNil(e.dividerID)
  }

  func testTheFolderChoiceOnAPinnedIconMakesAPinnedFolder() {
    let p = tab("p"); let c = tab("c")
    actions.togglePin(p)
    let row = SidebarStripRow.strip(for: ws, dragged: .page(c))
    let frames = [p.id: CGFloat(0)...36]
    XCTAssertEqual(SidebarStripRow.pageDropChoices(over: p, session: TabDragSession(draggingTab: c), actions: actions),
                   [.folder, .subpage], "a loose pinned page can group or parent")
    XCTAssertEqual(row.target(x: 3, frames: frames, slot: nil, current: nil, dragged: .page(c)),
                   .gap(entry(row, "p").gapBefore), "its left end: the gap before it")
    guard case .madeFolder(let id) = row.dropOnPage(c, p, actions: actions) else { return XCTFail("a folder made") }
    XCTAssertTrue(p.folderID == id && c.folderID == id, "both in it")
    XCTAssertTrue(ws.folders.first { $0.id == id }?.isPinned == true, "a pinned folder")
  }

  func testSubpageChoiceFollowsColumnEligibilityAndUndoesTheDrop() {
    let parent = tab("parent")
    let first = tab("first", parent: parent)
    let moving = tab("moving", parent: parent)
    let last = tab("last", parent: parent)
    let f = folder("F", [parent])
    f.isCollapsed = false
    let session = TabDragSession(draggingTab: moving)
    let row = SidebarStripRow.strip(for: ws, dragged: .page(moving))
    XCTAssertEqual(SidebarStripRow.pageDropChoices(over: parent, session: session, actions: actions), [.subpage])
    XCTAssertEqual(SidebarStripRow.pageDropChoices(over: last, session: session, actions: actions), [])
    XCTAssertFalse(row.drop(.page(moving), at: .folderWith(parent), actions: actions))
    XCTAssertTrue(row.drop(.page(moving), at: .subpageOf(parent), actions: actions))
    XCTAssertEqual(ws.tabs.map(\.id), [parent.id, first.id, last.id, moving.id])
    XCTAssertTrue(moving.parent === parent)
    effects.performUndo()
    XCTAssertEqual(ws.tabs.map(\.id), [parent.id, first.id, moving.id, last.id])
    XCTAssertTrue(moving.parent === parent)
  }

  func testSubpageChoiceUsesTheVisiblePaneOfAMixedPaneFamily() {
    let moving = tab("moving")
    let parent = tab("side-parent", side: true)
    let sideChild = tab("side-child", parent: parent, side: true)
    let mainChild = tab("older-main-child", parent: parent)
    ws.reorderTabs([moving, parent, sideChild, mainChild])

    let row = SidebarStripRow.strip(for: ws, dragged: .page(moving))
    XCTAssertTrue(row.drop(.page(moving), at: .subpageOf(parent), actions: actions))
    XCTAssertTrue(moving.parent === parent)
    XCTAssertEqual(ws.secondaryTabs, [parent, sideChild, moving])
    XCTAssertFalse(mainChild.displayInSideView)
    effects.performUndo()
    XCTAssertTrue(moving.parent == nil && !moving.displayInSideView)

    sideChild.displayInSideView = false
    let withoutSideChildren = SidebarStripRow.strip(for: ws, dragged: .page(moving))
    XCTAssertTrue(withoutSideChildren.drop(.page(moving), at: .subpageOf(parent), actions: actions))
    XCTAssertTrue(moving.parent === parent)
    XCTAssertEqual(ws.secondaryTabs, [parent, moving], "fall back to the parent when none of its children are in Side")
  }

  /// Held on a loose page: make a folder. A filed row continues to offer its positional gap.
  func testAPageHeldOnAPageMakesAFolderOfTheTwo() {
    let a = tab("a"); let b = tab("b"); tab("c")
    let row = SidebarStripRow.strip(for: ws, dragged: .page(b))
    guard case .madeFolder(let id) = row.dropOnPage(b, a, actions: actions) else { return XCTFail("a folder made") }
    XCTAssertTrue(a.folderID == id && b.folderID == id, "both in the new folder")
    XCTAssertNil(ws.attachedSide(of: a), "no pair")
    XCTAssertEqual(shown.split(separator: " ").last, "c", "the folder where a was, c after it")

    let d = tab("d")
    let folder = ws.folder(withID: id)!
    let item = SidebarStripItems.items(for: ws).first { $0.id == id }!
    let into = SidebarStripRow.drawer(for: item, dragged: .page(d))
    let onMiddle = into.target(x: 50, frames: [a.id: CGFloat(0)...100], slot: nil, current: nil, dragged: .page(d))
    XCTAssertEqual(onMiddle, .gap(entry(into, "a").gapAfter))
    XCTAssertTrue(into.drop(.page(d), at: onMiddle!, actions: actions))
    XCTAssertEqual(d.folderID, id)
    XCTAssertEqual(FolderLayout.rootPages(in: folder).map(\.id), [a.id, d.id, b.id])
  }

  func testADrawersGapsPlaceInTheFolderOrAsASubpage() {
    let b = tab("b"); let c = tab("c"); let d = tab("d")
    let f = folder("F", [b, c])
    let item = SidebarStripItems.items(for: ws).first { $0.id == f.id }!
    let drawer = SidebarStripRow.drawer(for: item, dragged: .page(d))
    XCTAssertEqual(names(drawer), ["b", "c"])
    XCTAssertTrue(drawer.drop(.page(d), at: .gap(entry(drawer, "c").gapBefore), actions: actions))
    XCTAssertEqual(shown, "[F b d c]")

    let a = tab("a"); tab("a1", parent: a)
    let pageItem = SidebarStripItems.items(for: ws).first { $0.id == a.id }!
    let pageDrawer = SidebarStripRow.drawer(for: pageItem, dragged: .page(b))
    XCTAssertEqual(names(pageDrawer), ["a", "a1"])
    XCTAssertTrue(pageDrawer.drop(.page(b), at: .gap(entry(pageDrawer, "a1").gapAfter), actions: actions))
    XCTAssertEqual(shown, "[F d c] a(a1 b)")
  }

  func testTheProjectedDepthCanMakeAFirstChildAndKeepsTheMiddleBand() throws {
    let a = tab("a"), b = tab("b"), c = tab("c")
    let item = SidebarStripItems.items(for: ws).first { $0.id == a.id }!
    let dragged = StripDragged.page(b)
    let session = TabDragSession(draggingTab: b)
    let drawer = SidebarStripRow.drawer(for: item, dragged: dragged, session: session)
    let gap = entry(drawer, "a").gapAfter
    for (fraction, depth) in [(0.56, true), (0.45, true), (0.44, false), (0.55, false), (0.56, true)] {
      XCTAssertNotNil(drawer.projectGap(gap, session: session, in: ws, library: library, fractionAcross: fraction))
      XCTAssertEqual(session.draggedIsSubTab, depth)
    }
    let position = try XCTUnwrap(drawer.projectGap(gap, session: session, in: ws, library: library, fractionAcross: 0.5))
    XCTAssertEqual(position.drop(session, in: ws, actions: actions), .reordered)
    XCTAssertTrue(b.parent === a)
    XCTAssertEqual(shown, "a(b) c")

    actions.togglePin(a)
    let strip = SidebarStripRow.strip(for: ws, dragged: .page(b))
    let after = entry(strip, "c").gapAfter
    XCTAssertTrue(strip.drop(.page(b), at: .gap(after), actions: actions))
    XCTAssertNil(b.parent)
    XCTAssertFalse(b.pinned)
    XCTAssertTrue(a.pinned)
    XCTAssertTrue(c.parent == nil)
  }

  func testALevelDrawerDropShowsAfterTheWholeFamily() throws {
    let root = tab("root"), c1 = tab("c1", parent: root), c2 = tab("c2", parent: root)
    let next = tab("next"), moving = tab("moving")
    let f = folder("Folder", [root, next])
    let item = SidebarStripItems.items(for: ws).first { $0.id == f.id }!
    let session = TabDragSession(draggingTab: moving)
    let drawer = SidebarStripRow.drawer(for: item, dragged: .page(moving))
    let inner = entry(drawer, "c2").gapBefore
    let level = try XCTUnwrap(drawer.projectGap(inner, session: session, in: ws, library: library, fractionAcross: 0.3))
    XCTAssertEqual(level.target, .gap(entry(drawer, "c2").gapAfter))
    XCTAssertEqual(level.drop(session, in: ws, actions: actions), .reordered)
    XCTAssertEqual(FolderLayout.pages(in: f).map(\.id), [root.id, c1.id, c2.id, moving.id, next.id])
    XCTAssertNil(moving.parent)
    effects.performUndo()

    let favorite = try XCTUnwrap(actions.addFavorite(url: URL(string: "https://favorite.com")!, title: "Favorite", open: false))
    let fromFavorite = TabDragSession(draggingTab: favorite)
    let levelFavorite = try XCTUnwrap(drawer.projectGap(inner, session: fromFavorite, in: ws, library: library, fractionAcross: 0.3))
    XCTAssertEqual(levelFavorite.target, .gap(entry(drawer, "c2").gapAfter))
    XCTAssertEqual(levelFavorite.drop(fromFavorite, in: ws, actions: actions), .unfavorited)
    XCTAssertEqual(FolderLayout.pages(in: f).map(\.id), [root.id, c1.id, c2.id, favorite.id, next.id])
    XCTAssertNil(favorite.parent)
  }

  func testLoosePageHoldUsesThePriorSlotUntilItSettles() throws {
    let a = tab("a"), b = tab("b"), dragged = tab("dragged")
    let row = SidebarStripRow.strip(for: ws, dragged: .page(dragged))
    let session = TabDragSession(draggingTab: dragged)
    let gap = entry(row, "a").gapBefore
    _ = try XCTUnwrap(row.projectGap(gap, session: session, in: ws, library: library))
    let t0 = Date(timeIntervalSinceReferenceDate: 0)
    func hold(_ other: BrowserTab, y: Double, elapsed: TimeInterval) -> Bool {
      session.updateAttach(over: other, fractionY: 0.5, y: y, now: t0.addingTimeInterval(elapsed)) { _, _ in true }.attaching
    }
    XCTAssertFalse(hold(b, y: 20, elapsed: 0))
    XCTAssertFalse(hold(b, y: 20, elapsed: 0.199))
    XCTAssertEqual(row.projectSession(session, in: ws, library: library)?.target, .gap(gap))
    XCTAssertTrue(hold(b, y: 20, elapsed: 0.2))
    XCTAssertEqual(row.projectSession(session, in: ws, library: library)?.target, .folderWith(b))
    XCTAssertFalse(hold(a, y: 20, elapsed: 1), "a different row waits again")
    XCTAssertFalse(hold(a, y: 25, elapsed: 1.199), "moving more than four points restarts the wait")
    XCTAssertFalse(hold(a, y: 25, elapsed: 1.2))
    session.clearAttach()
    XCTAssertFalse(hold(a, y: 25, elapsed: 2), "a scroll can clear the waiting row")
    XCTAssertTrue(hold(a, y: 25, elapsed: 2.201))
    let held = try XCTUnwrap(row.projectSession(session, in: ws, library: library))
    guard case .madeFolder(let id) = held.drop(session, in: ws, actions: actions) else { return XCTFail("the held row takes the drop") }
    XCTAssertEqual(a.folderID, id)
    XCTAssertEqual(dragged.folderID, id)
    XCTAssertNil(b.folderID)
  }

  func testFolderRimsAndASettledFolderEndUseDifferentDestinations() throws {
    let a = tab("a"), child = tab("child", parent: a), b = tab("b"), c = tab("c")
    let f = folder("Folder", [b, c])
    let session = TabDragSession(draggingTab: child)
    let strip = SidebarStripRow.strip(for: ws, dragged: .page(child))
    for (fraction, open, inside) in [(0.1, false, false), (0.9, false, false), (0.9, true, true)] {
      session.leaveTargets()
      session.updateOverFolderRow(f, fractionY: fraction, isOpen: open)
      XCTAssertEqual(session.draggedPosition?.membership?.folderID, inside ? f.id : nil)
      XCTAssertNotNil(strip.projectSession(session, in: ws, library: library, fallback: entry(strip, "[Folder]").gapAfter))
    }
    let inSlot = try XCTUnwrap(session.draggedPosition)
    session.updateFolderExit(left: true)
    XCTAssertNil(session.draggedPosition?.membership)
    session.updateFolderExit(left: false)
    XCTAssertEqual(session.draggedPosition, inSlot)
    let t0 = Date(timeIntervalSinceReferenceDate: 0)
    XCTAssertFalse(session.updateFolderHold(over: f, fractionY: 0.5, y: 50, now: t0).attaching)
    XCTAssertFalse(session.updateFolderHold(over: f, fractionY: 0.5, y: 50, now: t0.addingTimeInterval(0.199)).attaching)
    XCTAssertTrue(session.updateFolderHold(over: f, fractionY: 0.5, y: 50, now: t0.addingTimeInterval(0.2)).attaching)
    let end = try XCTUnwrap(strip.projectSession(session, in: ws, library: library))
    XCTAssertEqual(end.target, .folder(f))
    XCTAssertEqual(end.drop(session, in: ws, actions: actions), .reordered)
    XCTAssertEqual(FolderLayout.rootPages(in: f).map(\.id), [b.id, c.id, a.id])
    XCTAssertTrue(child.parent === a, "an explicit folder end carries the parent family")
  }

  /// A folder's drawer lists its pages as the sidebar does: a divider's heading before its pages, a page's subpages under
  /// it while it's open, folded into it while it isn't.
  func testADrawerListsDividersAndFoldsSubpagesInPlace() {
    let b = tab("b"); tab("b1", parent: b); let c = tab("c")
    let f = folder("F", [b, c])
    let divider = PageDivider(name: "D")
    f.insertDivider(divider, at: 0)
    c.setMembership(FolderMembership(folderID: f.id, dividerID: divider.id))
    FolderLayout.normalize(ws)
    var item: SidebarStripItem { SidebarStripItems.items(for: ws).first { $0.id == f.id }! }
    let open = SidebarStripRow.drawer(for: item)
    XCTAssertEqual(names(open), ["b", "b1", "c"])
    XCTAssertTrue(open.headers[2] === divider, "the divider's heading before c")
    b.collapseChildren = true
    XCTAssertEqual(names(SidebarStripRow.drawer(for: item)), ["b", "c"], "folded into b")
    let emptyBefore = PageDivider(name: "Before"), emptyAfter = PageDivider(name: "After")
    f.insertDivider(emptyBefore, at: 0)
    f.insertDivider(emptyAfter, at: f.dividers.count)
    let drawer = SidebarStripRow.drawer(for: item)
    XCTAssertEqual(drawer.dividerHeadings[1]?.map(\.id), [emptyBefore.id, divider.id])
    XCTAssertEqual(drawer.dividerHeadings[2]?.map(\.id), [emptyAfter.id])
    divider.isCollapsed = true
    ws.primaryTab = c
    XCTAssertEqual(names(SidebarStripRow.drawer(for: item)), ["b", "c"], "the shown page peeks out")
    ws.primaryTab = b
    XCTAssertEqual(names(SidebarStripRow.drawer(for: item)), ["b"], "other closed-divider pages stay folded")
  }

  func testDividersResolveBothHalvesAndGroupGapsFollowTheWholeDivider() throws {
    let b = tab("b"), c = tab("c"), d = tab("d"), moving = tab("moving"), groupPage = tab("group")
    let f = folder("Target", [b, c, d])
    let divider = PageDivider(name: "Divider")
    f.insertDivider(divider, at: 0)
    let membership = FolderMembership(folderID: f.id, dividerID: divider.id)
    c.setMembership(membership)
    d.setMembership(membership)
    FolderLayout.normalize(ws)
    let session = TabDragSession(draggingTab: moving)
    let item = SidebarStripItems.items(for: ws).first { $0.id == f.id }!
    let withMoving = SidebarStripRow.drawer(for: item, dragged: .page(moving))
    let belowLoose = entry(withMoving, "b").gapAfter
    XCTAssertNotEqual(belowLoose, entry(withMoving, "c").gapBefore)
    let loose = try XCTUnwrap(withMoving.projectGap(belowLoose, session: session, in: ws, library: library))
    XCTAssertEqual(loose.drop(session, in: ws, actions: actions), .reordered)
    XCTAssertEqual(FolderLayout.membership(of: moving), FolderMembership(folderID: f.id))
    XCTAssertEqual(FolderLayout.pages(in: f).map(\.id), [b.id, moving.id, c.id, d.id])
    XCTAssertEqual(SidebarStripRow.drawerHome(of: .page(moving), in: item)?.gap, belowLoose,
                   "a short drawer pickup also stays on its own side of the divider")
    effects.performUndo()
    session.updateOverDivider(divider, fractionY: 0.25)
    XCTAssertEqual(session.draggedPosition?.membership, FolderMembership(folderID: f.id))
    session.updateOverDivider(divider, fractionY: 0.75)
    XCTAssertEqual(session.draggedPosition, DropSlot(tab: c, above: true, membership: membership))
    divider.isCollapsed = true
    session.updateOverDivider(divider, fractionY: 0.75)
    XCTAssertEqual(session.draggedPosition, DropSlot(tab: groupPage, above: true, membership: membership))
    f.isCollapsed = true
    session.updateVertical(over: c, fractionY: 0.5, openFolderID: f.id)
    XCTAssertEqual(session.draggedPosition?.membership, membership)
    let depth = try XCTUnwrap(withMoving.projectGap(belowLoose, session: session, in: ws, library: library, fractionAcross: 0.7))
    XCTAssertEqual(depth.drop(session, in: ws, actions: actions), .reordered)
    XCTAssertTrue(moving.parent === b, "the open drawer allows a child despite the saved column collapse")
    effects.performUndo()

    divider.isCollapsed = false
    let source = folder("Source", [groupPage])
    let drawer = SidebarStripRow.drawer(for: item, dragged: .folder(source))
    let group = TabDragSession(draggingFolder: source)
    let placement = try XCTUnwrap(drawer.projectGap(entry(drawer, "c").gapAfter, session: group, in: ws, library: library))
    XCTAssertEqual(placement.target, .gap(entry(drawer, "d").gapAfter))
    XCTAssertEqual(group.draggedPosition?.membership, FolderMembership(folderID: f.id))
    XCTAssertEqual(placement.drop(group, in: ws, actions: actions), .reordered)
    XCTAssertEqual(f.dividers.map(\.name), ["Divider", "Source"])
    XCTAssertEqual(FolderLayout.divider(of: groupPage)?.name, "Source")
  }

  func testAgentsRejectSectionTargetsAndRequireEveryCarriedRootToShareAThread() throws {
    func thread(_ title: String) -> AgentThread {
      let thread = AgentThread(title: title, sourceWorkspaceID: ws.id, sourceProfileID: BrowserProfile.personalID, surface: .panel)
      actions.openAgentThread(thread)
      return thread
    }
    let a = thread("A"), b = thread("B")
    let a1 = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://a1.example")!, thread: a.id))
    let a2 = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://a2.example")!, thread: a.id))
    let b1 = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://b1.example")!, thread: b.id))
    let hub = actions.ensureAgents()
    let aFolder = try XCTUnwrap(FolderLayout.folder(of: a1))
    let item = try XCTUnwrap(SidebarStripItems.items(for: hub).first { $0.id == aFolder.id })
    let drawer = SidebarStripRow.drawer(for: item, dragged: .page(a2))
    let gap = try XCTUnwrap(drawer.entries.first { $0.id == a1.id }).gapBefore
    let own = TabDragSession(draggingTab: a2)
    XCTAssertFalse(StripSectionTarget.empty(.side).accepts(own, in: hub))
    XCTAssertFalse(StripSectionTarget.create(.main).accepts(own, in: hub))
    let reorder = try XCTUnwrap(drawer.projectGap(gap, session: own, in: hub, library: library, fractionAcross: 1))
    XCTAssertEqual(own.draggedIsSubTab, false)
    XCTAssertEqual(reorder.drop(own, in: hub, actions: actions), .reordered)
    XCTAssertNil(a2.parent)

    hub.liveState.selection = [a2, b1]
    let mixed = TabDragSession(draggingTab: a2)
    XCTAssertNil(drawer.projectGap(gap, session: mixed, in: hub, library: library))
    let other = TabDragSession(draggingTab: b1)
    XCTAssertNil(drawer.projectGap(gap, session: other, in: hub, library: library))
    XCTAssertEqual(library.agentThread(owning: b1)?.id, b.id)
  }

  func testAnEmptyFoldersDrawerTakesTheDropIntoIt() {
    let a = tab("a")
    let f = PageFolder(name: "F")
    ws.insertFolder(f)
    let item = SidebarStripItems.items(for: ws).first { $0.id == f.id }!
    let drawer = SidebarStripRow.drawer(for: item, dragged: .page(a))
    XCTAssertEqual(drawer.gaps.count, 1)
    XCTAssertTrue(drawer.drop(.page(a), at: .gap(0), actions: actions))
    XCTAssertEqual(shown, "[F a]")
  }
}
