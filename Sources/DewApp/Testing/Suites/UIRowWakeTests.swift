#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import Observation

private struct Here {
  var list: [TabRow] = []
  var previews: [TabRow] = []
  var swipes: [WorkspaceSwipeView] = []
}

private struct Counted {
  var view: ObjectIdentifier
  var page: UUID
  var readings: Int
  var place: String
}

private struct Woken {
  var list: [Counted] = []
  var previews: [Counted] = []
  var elsewhere: [Counted] = []
}

// The row speed checks: - a `Label` measures its text once for what it's measured from, and again after its font,
// words or width change, to the size a new label with the same settings has; - showing another page wakes the two rows
// whose look changes (the page shown before and the page shown now), and only them, not every row of the list
// (`RowSpace`, `TabRow.activeInList`): exactly two list row views, one per page, by where each view was as it read, in
// the test's own window and workspace (previews too), once its pages are loaded and this window's rows and swipe
// previews have settled; - a row put back in its window draws a change made in that same turn in its first
// frame. `DEW_LABEL_MEASURE_EACH=1` / `DEW_ROW_FACTS_EACH=1` (the old paths): the counts are logged, not
// checked, and the row counts go under their own metric names (`….facts_each`); the two rows waking and what the rows
// show are checked either way, and so are the sizes.
extension UISuites {
  func addRowWakeTests(_ s: E2ESuite) {
    s.test("sidebar: a label keeps its measured size, and measures again after its font, words or width change",
           timeout: 20) { ctx in
      @MainActor func makeLabel(_ text: String, font: NSFont) -> Label {
        let label = Label(labelWithString: text)
        label.font = font
        return label
      }
      @MainActor func same(_ a: NSSize, _ b: NSSize) -> Bool { abs(a.width - b.width) < 0.01 && abs(a.height - b.height) < 0.01 }
      let small = NSFont.systemFont(ofSize: 13), big = NSFont.systemFont(ofSize: 22)
      let subject = makeLabel("Measured once", font: small)
      let first = subject.intrinsicContentSize
      let measures = Label.measures
      for _ in 0..<5 { _ = subject.intrinsicContentSize }
      let again = Label.measures - measures
      ctx.log("asked 5 more times with nothing changed: \(again) measures (\(Label.measuresEachTime ? "each time, DEW_LABEL_MEASURE_EACH=1" : "kept"))")
      if !Label.measuresEachTime {
        ctx.expect(again == 0, "a label asked again with nothing changed keeps its size", "\(again) measures")
      }
      ctx.expect(same(subject.intrinsicContentSize, first), "the kept size is the measured one")

      subject.font = big
      ctx.expect(same(subject.intrinsicContentSize, makeLabel("Measured once", font: big).intrinsicContentSize),
                 "after a font change it has a new label's size", "\(subject.intrinsicContentSize) vs \(first)")
      ctx.expect(subject.intrinsicContentSize.width > first.width, "a bigger font measures wider")

      subject.stringValue = "Measured once, then longer"
      ctx.expect(same(subject.intrinsicContentSize, makeLabel("Measured once, then longer", font: big).intrinsicContentSize),
                 "after its words change it has a new label's size")

      let words = NSAttributedString(string: "Bold words", attributes: [.font: NSFont.boldSystemFont(ofSize: 30)])
      subject.attributedStringValue = words
      let reference = Label(labelWithString: "")
      reference.attributedStringValue = words
      ctx.expect(same(subject.intrinsicContentSize, reference.intrinsicContentSize),
                 "after an attributed string with its own font it has a new label's size")

      // Wrapping: the width it breaks at (its preferred width, or its frame's).
      let long = "A label long enough to break onto more than one line at a narrow width, and onto fewer at a wide one"
      @MainActor func wrapping(_ width: CGFloat, frame: CGFloat) -> Label {
        let label = makeLabel(long, font: small)
        label.cell?.wraps = true
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.usesSingleLineMode = false
        label.preferredMaxLayoutWidth = width
        label.frame = NSRect(x: 0, y: 0, width: frame, height: 20)
        return label
      }
      let wraps = wrapping(120, frame: 120)
      let narrow = wraps.intrinsicContentSize
      wraps.preferredMaxLayoutWidth = 400
      let wide = wraps.intrinsicContentSize
      ctx.expect(same(wide, wrapping(400, frame: 120).intrinsicContentSize), "after its preferred width changes it has a new label's size",
                 "\(wide)")
      ctx.expect(wide.height < narrow.height, "wider, it takes fewer lines", "\(narrow.height) → \(wide.height)")
      wraps.preferredMaxLayoutWidth = 0
      wraps.frame.size.width = 300
      ctx.expect(same(wraps.intrinsicContentSize, wrapping(0, frame: 300).intrinsicContentSize),
                 "with no preferred width, after its frame's width changes it has a new label's size")
      wraps.frame.size.width = 140
      ctx.expect(same(wraps.intrinsicContentSize, wrapping(0, frame: 140).intrinsicContentSize),
                 "and again at another width")
    }

    s.test("sidebar: showing another page wakes only its row and the row of the page shown before",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let previousScheme = app.preferences.colorScheme
      ctx.onCleanup {
        TabRow.shownWakes = nil
        app.colorScheme = previousScheme
      }
      // Not Magic: there the page shown sets the window's colours, and every row's tint changes with them.
      app.colorScheme = .light
      let names = ["a", "b", "c", "d", "e", "f"]
      let t = try await ctx.workspace(d, "Row wakes", tree: names.map { ($0, []) })
      let tabs = try names.map { name in try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.library.tab(withID:)), "page \(name)") }
      let space = try ctx.unwrap(tabs[0].workspace, "the test's workspace")
      @MainActor func name(_ id: UUID) -> String { tabs.firstIndex { $0.id == id }.map { names[$0] } ?? "other" }
      // Every page loaded before anything is counted: a load, title or favicon finishing during a move wakes its row for
      // a reason that isn't the move.
      for page in tabs { _ = app.runtime.ensureBrowser(for: page, startsHidden: true) }
      app.actions.goToTab(tabs[0])
      try await ctx.waitUntil("the six pages loaded and the first shown", timeout: 20) {
        app.currentWorkspace === space && space.primaryTab === tabs[0]
          && tabs.allSatisfy { $0.liveState.loadState != .notLoaded && !$0.liveState.loadState.isLoading }
      }
      if NSApp.isActive || E2EBackground.enabled, let content = w.contentView {
        await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
      }
      try await ctx.waitUntil("no row hovered", timeout: 2) { space.liveState.hoveringTab == nil }
      // The row views of the test's pages in this window as they are in the view tree now (a row the table replaced is no
      // longer one of them): the list's, and the swipe's preview copies; and the swipe column, with the workspace row on.
      @MainActor func here() -> Here {
        var out = Here()
        @MainActor func walk(_ view: NSView) {
          if let swipe = view as? WorkspaceSwipeView { out.swipes.append(swipe) }
          if let row = view as? TabRow, row.window === w, tabs.contains(where: { $0 === row.tab }) {
            if row.isPreview { out.previews.append(row) } else { out.list.append(row) }
          }
          for sub in view.subviews { walk(sub) }
        }
        if let content = w.contentView { walk(content) }
        return out
      }
      @MainActor func listRows() -> [TabRow] { here().list }
      // Nothing of this window's left over before counting (scoped, not the process-wide update queue, which other
      // windows' work keeps busy; that's logged):
      // - the pages still, and the list's feed showing their last title, address, favicon and load;
      // - the swipe column's previews built, none left to go, and none waiting to be built again or for its observation
      //   (`previewsSettledForTesting`): its warm-up builds the nearest after 0.25 s and the rest 0.05 s apart, the
      //   parked current one after the nearest, and each preview's rows start observing as they're made;
      // - every row view of the test's pages here (list rows and preview copies) observing, with no change waiting for
      //   the update flush; every list row as it would read now, laid out.
      // Held on two polls in a row, a turn apart: a stale input the first poll's reading refreshes marks its rows pending
      // for the second.
      @MainActor func ready() -> Bool {
        guard tabs.allSatisfy({ !$0.liveState.loadState.isLoading }), list.rowFieldsMismatchFreshReading().isEmpty else { return false }
        let now = here()
        return now.swipes.allSatisfy { $0.previewsSettledForTesting }
          && now.list.count >= tabs.count
          && now.list.allSatisfy { $0.observesForTesting && !$0.updatePendingForTesting }
          // A preview copy observing with nothing waiting; a draw-only one off screen by design not observing,
          // with nothing waiting either.
          && now.previews.allSatisfy { $0.settledForTesting }
          && now.list.allSatisfy { $0.testState.current && $0.testState.laidOut }
      }
      @MainActor func settle(_ when: String, timeout: TimeInterval = 5) async throws {
        var held = 0
        try await ctx.waitUntil("this window's rows and previews settled (\(when))", timeout: timeout) {
          held = ready() ? held + 1 : 0
          return held >= 2
        }
        let now = here()
        ctx.log("settled (\(when)): \(now.list.count) list rows, \(now.previews.count) preview copies, "
                + "\(now.swipes.isEmpty ? "no swipe column (workspace row off)" : "swipe column's previews built"); "
                + "process-wide update queue \(UpdateCycle.shared.pendingCount) (not waited for)")
      }
      try await settle("before the first move", timeout: 10)
      // Sorted by where each row view was as it read (`TabRow.Wake.Scope`, taken at the reading): this window's list
      // rows of the test's workspace (counted), this window's preview copies of the test's pages (another view each;
      // checked to be the same two pages), and everything else (another window, its previews of the test's pages too,
      // another workspace or page: logged, not checked).
      let windowID = ObjectIdentifier(w), spaceID = space.id
      @MainActor func sorted(_ wakes: [ObjectIdentifier: TabRow.Wake]) -> Woken {
        var out = Woken()
        for (view, wake) in wakes {
          for (scope, readings) in wake.readings {
            let ours = tabs.contains { $0.id == scope.page }
            let inWindow = scope.window == windowID, inSpace = scope.workspace == spaceID
            if ours, inWindow, inSpace {
              let counted = Counted(view: view, page: scope.page, readings: readings, place: scope.preview ? "preview" : "list")
              if scope.preview { out.previews.append(counted) } else { out.list.append(counted) }
            } else {
              let place = !inWindow ? (scope.window == nil ? "out of a window" : "another window")
                : !inSpace ? "another workspace" : "another page"
              out.elsewhere.append(Counted(view: view, page: scope.page, readings: readings,
                                           place: "\(scope.preview ? "preview, " : "")\(place)"))
            }
          }
        }
        return out
      }
      @MainActor func describe(_ wakes: [Counted], places: Bool = false) -> String {
        wakes.map { "\(name($0.page))×\($0.readings)\(places ? " (\($0.place))" : "")" }.sorted().joined(separator: " ")
      }
      // At rest, for the log: what wakes in the process with nothing done (another window's page, a timer).
      TabRow.shownWakes = [:]
      await ctx.sleep(0.3)
      let rest = sorted(TabRow.shownWakes ?? [:])
      ctx.log("at rest 0.3 s: list [\(describe(rest.list))], previews [\(describe(rest.previews))], "
              + "elsewhere \(rest.elsewhere.count) [\(describe(rest.elsewhere, places: true))]")
      // `DEW_ROW_FACTS_EACH=1` (A/B, the old reads): every row wakes; its counts go under their own metric names and are
      // logged, not checked.
      let ab = RowSpace.off
      let metricSuffix = ab ? ".facts_each" : ""
      var shownBefore = tabs[0]
      for index in [1, 3, 0, 5] {
        let page = tabs[index], before = shownBefore
        TabRow.shownWakes = [:]
        app.actions.goToTab(page)
        try await ctx.waitUntil("page \(names[index]) shown, its row and the row before it drawn as such", timeout: 5) {
          guard space.primaryTab === page else { return false }
          let rows = listRows()
          guard let now = rows.first(where: { $0.tab === page })?.testState,
                let old = rows.first(where: { $0.tab === before })?.testState else { return false }
          return now.activeInList && now.current && now.laidOut && !old.activeInList && old.current && old.laidOut
        }
        try await settle("after \(names[index])")
        // A few frames more for a late wake.
        await ctx.sleep(0.1)
        let woke = sorted(TabRow.shownWakes ?? [:])
        TabRow.shownWakes = nil
        let views = Set(woke.list.map(\.view))
        let pages = Set(woke.list.map(\.page))
        ctx.log("\(name(before.id)) → \(names[index]): list row views woken \(views.count) [\(describe(woke.list))], "
                + "preview copies [\(describe(woke.previews))], elsewhere \(woke.elsewhere.count) "
                + "[\(describe(woke.elsewhere, places: true))]\(ab ? ", DEW_ROW_FACTS_EACH=1 (A/B)" : "")")
        ctx.metric("ui.sidebar.page_shown.row_views_woken\(metricSuffix)", Double(views.count), unit: "views")
        ctx.metric("ui.sidebar.page_shown.pages_woken\(metricSuffix)", Double(pages.count), unit: "pages")
        // Both rows whose look changes woke, on every path (an observation that missed the move fails here).
        ctx.expect(pages.contains(before.id), "the row of the page shown before woke", describe(woke.list))
        ctx.expect(pages.contains(page.id), "the row of the page shown now woke", describe(woke.list))
        if !ab {
          // Exactly two list row views: one showing the page before, one showing the page now (two views of one page,
          // or one view read for both, fail here; the page count alone didn't tell).
          let oldViews = Set(woke.list.filter { $0.page == before.id }.map(\.view))
          let newViews = Set(woke.list.filter { $0.page == page.id }.map(\.view))
          ctx.expect(views.count == 2 && woke.list.count == 2 && oldViews.count == 1 && newViews.count == 1
                       && oldViews.isDisjoint(with: newViews),
                     "exactly two list row views woke, one for the page shown before and one for the page shown now",
                     "\(views.count) views: \(describe(woke.list))")
          let allowed: Set<UUID> = [before.id, page.id]
          ctx.expect(Set(woke.previews.map(\.page)).isSubset(of: allowed),
                     "no other preview copy of the list's pages in this window woke", describe(woke.previews))
        }
        // What they show: the page shown now in front, no other; every row as it would read now, laid out.
        let rows = listRows()
        let fronts = rows.filter { $0.testState.activeInList }.map { name($0.tab.id) }
        ctx.expect(!fronts.isEmpty && Set(fronts) == [names[index]], "only the row of the page shown is in front", "\(fronts)")
        let stale = rows.filter { !$0.testState.current || !$0.testState.laidOut }.map { name($0.tab.id) }
        ctx.expect(stale.isEmpty, "every row shows its page as it is now", "\(stale)")
        shownBefore = page
      }
    }

    // A row the list keeps (it leaves its window and comes back) stops observing while out and starts again
    // at the app's next update flush. A change made in the turn it came back, after it read what it shows, must reach its
    // first frame: AppKit lays out and draws after that turn's flush, before the next turn's deferred start.
    s.test("sidebar: a row put back in its window draws a change made in the same turn in its first frame",
           timeout: 40, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let names = ["a", "b", "c"]
      let t = try await ctx.workspace(d, "Row back", tree: names.map { ($0, []) })
      let tabs = try names.map { name in try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.library.tab(withID:)), "page \(name)") }
      let page = tabs[1]
      let savedTitle = page.overriddenTitle
      ctx.onCleanup { page.overriddenTitle = savedTitle }
      @MainActor func listRow() -> TabRow? {
        var found: TabRow?
        @MainActor func walk(_ view: NSView) {
          if found == nil, let row = view as? TabRow, !row.isPreview, row.window === w, row.tab === page { found = row }
          for sub in view.subviews where found == nil { walk(sub) }
        }
        if let content = w.contentView { walk(content) }
        return found
      }
      app.actions.goToTab(tabs[0])
      try await ctx.waitUntil("page b's row observing its page", timeout: 5) {
        app.currentWorkspace?.primaryTab === tabs[0] && listRow()?.observesForTesting == true
      }
      let row = try ctx.unwrap(listRow(), "page b's row")
      let parent = try ctx.unwrap(row.superview, "the row's cell")

      // One turn, no await: out of the window, back in its place, the page renamed, this turn's update flush (as the run
      // loop runs it, before AppKit's layout and display), then the row laid out as that frame lays it out.
      let renamed = "Renamed in the turn it came back"
      let index = try ctx.unwrap(parent.subviews.firstIndex(of: row), "the row in its cell")
      let next = parent.subviews.indices.contains(index + 1) ? parent.subviews[index + 1] : nil
      row.removeFromSuperview()
      let observedOut = row.observesForTesting
      if let next { parent.addSubview(row, positioned: .below, relativeTo: next) } else { parent.addSubview(row) }
      page.overriddenTitle = renamed
      UpdateCycle.shared.flush()
      row.layoutSubtreeIfNeeded()
      let first = row.testState
      ctx.log("out of the window it \(observedOut ? "kept observing (DEW_ROWS_OBSERVE_OUT_OF_WINDOW=1)" : "stopped observing"); "
              + "first frame back: \"\(first.title)\", current \(first.current), laid out \(first.laidOut)")
      ctx.expect(page.titleForTabRow == renamed, "the page has its new name")
      ctx.expect(first.title == renamed, "the row's first frame back shows the name given in that turn", first.title)
      ctx.expect(first.current && first.laidOut, "the row's first frame back shows its page as it is now")

      // And it observes again: a later change reaches it on its own.
      try await ctx.waitUntil("the row observing again", timeout: 2) { row.observesForTesting }
      let later = "Renamed once it was back"
      page.overriddenTitle = later
      try await ctx.waitUntil("the row shows a later name", timeout: 2) {
        row.testState.title == later && row.testState.current && row.testState.laidOut
      }
    }

    // A page row makes the controls it may show (the hover's ⋯, the lock and ✓; the slot's faces; the grip's place;
    // "(N pages)"; Save; the nudge) and their tooltips the first time each shows, and keeps them; the accessibility tree
    // shows the same buttons as before: none at rest, ⋯ and ✓ while hovered, none once the pointer has gone. Checked:
    // - a new row is checked apart (made, at rest: none made), and reuse apart (a row handed another page keeps what it
    //   made, and shows the new page's face): the list's own row may be a reused one that made controls for another page;
    // - hovering the list's row makes only the controls it hasn't made, and keeps the ones it has;
    // - a swipe's preview copies, with the workspace row on and a neighbour built: draw-only, with no tooltip or tracking
    //   area (the ← after a hovered pinned parent's caret too), not observing off screen; a swipe begun after its pages
    //   changed off screen (a load finished, an icon loaded, sub-pages hidden) draws them as they are in its first frame,
    //   with nothing moving; a change while it's on screen moves as before; the swipe let go, they stop observing again.
    // `DEW_ROW_CONTROLS_EAGER=1` / `DEW_PREVIEW_ROWS_FULL=1` (the old paths): what's made is logged, not checked, and full
    // preview copies are checked to be full rows observing; the accessibility checks hold either way.
    s.test("sidebar: a page row makes its buttons as they first show and keeps them, with the same elements",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      // At 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`, design rule P1); nothing otherwise.
      try await PixelScreen.moveToTwoX(w, ctx)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Row controls", tree: [("a", []), ("b", []), ("r", ["s"])])
      let page = try ctx.unwrap(UUID(uuidString: t["b"]).flatMap(app.library.tab(withID:)), "page b")
      let parent = try ctx.unwrap(UUID(uuidString: t["r"]).flatMap(app.library.tab(withID:)), "page r")
      let space = try ctx.unwrap(page.workspace, "the test's workspace")
      let eager = TabRow.controlsEager
      @MainActor func listRow() -> TabRow? {
        var found: TabRow?
        @MainActor func walk(_ view: NSView) {
          if found == nil, let row = view as? TabRow, row.window === w, !row.isPreview, !row.drawOnly, row.tab === page { found = row }
          for sub in view.subviews where found == nil { walk(sub) }
        }
        if let content = w.contentView { walk(content) }
        return found
      }
      /// The row's buttons in the accessibility tree, by id (`tabRow.options`, `tabRow.done`, `tabRow.lock`).
      @MainActor func elements(_ row: TabRow) -> Set<String> {
        Set((row.accessibilityChildren() ?? []).compactMap { ($0 as? NSView)?.accessibilityIdentifier() }.filter { $0.hasPrefix("tabRow.") })
      }
      try await ctx.env.ensureForeground(w)
      if let content = w.contentView {
        await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
      }
      try await ctx.waitUntil("page b's row at rest", timeout: 5) {
        space.liveState.hoveringTab == nil && listRow()?.testState.laidOut == true
      }

      // A new row, made as the list makes one (out of the window, at the list's width), at rest: none of its controls made.
      @MainActor func content(_ tab: BrowserTab) -> RowContent {
        RowContent(app: app, kind: .page(tab, .main, isSubTab: false, card: nil))
      }
      let fresh = try ctx.unwrap(content(page).view(reusing: nil) as? TabRow, "a new row for page b")
      let made = fresh.controlsForTesting
      fresh.frame = NSRect(x: 0, y: 0, width: 260, height: RowSize.pitch)
      fresh.layoutSubtreeIfNeeded()
      let freshRest = fresh.controlsForTesting
      ctx.log("a new row: made [\(made.made.joined(separator: " "))] as made, [\(freshRest.made.joined(separator: " "))] laid out at rest, "
              + "\(freshRest.tooltips) control tooltips\(eager ? " (DEW_ROW_CONTROLS_EAGER=1)" : "")")
      if !eager {
        ctx.expect(made.made.isEmpty && made.tooltips == 0, "a new row has made none of its controls, nor their tooltips",
                   "\(made.made) \(made.tooltips)")
        ctx.expect(freshRest.made.isEmpty && freshRest.tooltips == 0, "laid out at rest it still has none",
                   "\(freshRest.made) \(freshRest.tooltips)")
      }
      ctx.expect(fresh.drawnForTesting.face == "favicon", "its slot shows the favicon", fresh.drawnForTesting.face)
      // Reuse: handed a parent whose sub-pages are hidden, the same row makes the "(1 page)" it shows at rest (its slot
      // keeps the favicon: the caret only comes with the pointer); handed page b again, it keeps it (the same views, not
      // shown) and its slot shows b's favicon at once.
      let parentCollapsed = parent.collapseChildren
      ctx.onCleanup { if parent.collapseChildren != parentCollapsed { app.actions.toggleCollapse(parent) } }
      if !parent.collapseChildren { app.actions.toggleCollapse(parent) }
      let reused = content(parent).view(reusing: fresh)
      ctx.expect(reused === fresh, "a row handed another page is the same row (reused)")
      fresh.layoutSubtreeIfNeeded()
      let onParent = fresh.controlsForTesting
      ctx.expect(!onParent.made.contains("caret") && onParent.made.contains("count") && fresh.drawnForTesting.face == "favicon",
                 "on the parent with its sub-pages hidden it makes and shows \"(1 page)\", its favicon at rest, no caret",
                 "\(onParent.made) \(fresh.drawnForTesting.face)")
      _ = content(page).view(reusing: fresh)
      fresh.layoutSubtreeIfNeeded()
      let back = fresh.controlsForTesting
      ctx.expect(back.made == onParent.made && back.views == onParent.views && back.subviews == onParent.subviews,
                 "handed page b again it keeps what it made (the same views), made for no other page",
                 "\(back.made) \(back.subviews) vs \(onParent.made) \(onParent.subviews)")
      ctx.expect(fresh.drawnForTesting.face == "favicon", "and its slot shows page b's favicon", fresh.drawnForTesting.face)
      if parent.collapseChildren != parentCollapsed { app.actions.toggleCollapse(parent) }

      // The list's row (made for this page, or reused from another and keeping what it made then): at rest no button of
      // it is in the accessibility tree.
      let row = try ctx.unwrap(listRow(), "page b's row")
      let rest = row.controlsForTesting
      ctx.log("the list's row at rest: made [\(rest.made.joined(separator: " "))], \(rest.subviews) subviews, \(rest.tooltips) control "
              + "tooltips, \(rest.trackingAreas) tracking areas (a reused row keeps what it made for another page)")
      ctx.expect(elements(row).isEmpty, "at rest no button of the row is in the accessibility tree", "\(elements(row).sorted())")

      // Hovered past 0.3 s: ✓ at once, ⋯ and the lock after; their elements and anchors as before. Only the ones it hadn't
      // made are made (one view each); the ones it had are the same views.
      let frame = row.convert(row.bounds, to: nil)
      await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.midY), in: w)
      let id = page.id.uuidString
      try await ctx.waitUntil("⋯ and ✓ on the hovered row", timeout: 3) {
        UIAnchors.frame("tabRow.options.\(id)", in: w) != nil && UIAnchors.frame("tabRow.done.\(id)", in: w) != nil
      }
      let hovered = row.controlsForTesting
      ctx.log("hovered: made [\(hovered.made.joined(separator: " "))], \(hovered.subviews) subviews, \(hovered.tooltips) control tooltips")
      ctx.expect(["more", "lock", "done"].allSatisfy(hovered.made.contains), "hovered, ⋯, the lock and ✓ are made",
                 hovered.made.joined(separator: " "))
      let kept = rest.views.filter { hovered.views[$0.key] != $0.value }.map(\.key)
      ctx.expect(kept.isEmpty, "the controls it had made are kept, not made again", kept.sorted().joined(separator: " "))
      ctx.expect(hovered.subviews - rest.subviews == hovered.made.count - rest.made.count,
                 "only the controls it hadn't made are made, one view each",
                 "\(rest.subviews) → \(hovered.subviews) subviews, \(rest.made.count) → \(hovered.made.count) made")
      ctx.expect(elements(row).isSuperset(of: ["tabRow.options", "tabRow.done"]), "⋯ and ✓ are in the accessibility tree",
                 "\(elements(row).sorted())")

      // The pointer gone: they fade and leave the tree, and stay made.
      if let content = w.contentView {
        await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
      }
      try await ctx.waitUntil("the row's buttons gone from the tree", timeout: 3) {
        space.liveState.hoveringTab == nil && elements(row).isEmpty
      }
      let after = row.controlsForTesting
      ctx.expect(after.made == hovered.made && after.views == hovered.views && after.subviews == hovered.subviews
                   && after.tooltips == hovered.tooltips,
                 "the pointer gone, the row keeps what it made (nothing made or taken away)",
                 "\(after.made) \(after.subviews) \(after.tooltips) vs \(hovered.made) \(hovered.subviews) \(hovered.tooltips)")
      // Hovered again: nothing new is made, and the same buttons show.
      await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.midY), in: w)
      try await ctx.waitUntil("⋯ and ✓ again", timeout: 3) {
        UIAnchors.frame("tabRow.options.\(id)", in: w) != nil && UIAnchors.frame("tabRow.done.\(id)", in: w) != nil
      }
      let again = row.controlsForTesting
      ctx.expect(again.made == hovered.made && again.views == hovered.views && again.subviews == hovered.subviews
                   && again.tooltips == hovered.tooltips,
                 "hovered again, nothing more is made", "\(again.made) \(again.subviews) vs \(hovered.made) \(hovered.subviews)")
      if let content = w.contentView {
        await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
      }

      // A swipe's preview copies: the workspace row on (restored after), a neighbour with a parent page (shown there) and
      // another page, built and settled beside this workspace's column.
      if app.layout.isSmallWindow {
        ctx.log("small window: the sidebar is forced floating, no workspace row; the preview copies aren't checked here")
        return
      }
      try workspaceRowOn(ctx, app)
      let n = try await ctx.workspace(d, "Row controls next", tree: [("p", ["c"]), ("q", [])])
      let p = try ctx.unwrap(UUID(uuidString: n["p"]).flatMap(app.library.tab(withID:)), "page p")
      let q = try ctx.unwrap(UUID(uuidString: n["q"]).flatMap(app.library.tab(withID:)), "page q")
      let neighbour = try ctx.unwrap(p.workspace, "the neighbour workspace")
      app.actions.goToTab(p)
      try await ctx.waitUntil("p shown in its workspace", timeout: 5) { neighbour.primaryTab === p }
      await d.e2eSelectWorkspace(id: t.ws)
      try await ctx.waitUntil("the test's workspace current", timeout: 5) { app.currentWorkspace === space }
      let controller = try ctx.unwrap(app.workspaceRow, "workspace row controller")
      /// The neighbour's page rows in the swipe's previews.
      @MainActor func copies() -> [TabRow] {
        var out: [TabRow] = []
        @MainActor func walk(_ view: NSView) {
          if let row = view as? TabRow, row.tab.workspace === neighbour { out.append(row) }
          for sub in view.subviews { walk(sub) }
        }
        if let swipe = controller.swipe.view { walk(swipe) }
        return out
      }
      @MainActor func copy(_ tab: BrowserTab) -> TabRow? { copies().first { $0.tab === tab } }
      try await ctx.waitUntil("the neighbour's preview built and settled, with its page rows", timeout: 10) {
        controller.swipe.view?.previewsSettledForTesting == true && copy(p) != nil && copy(q) != nil
      }
      let found = copies()
      ctx.log("preview copies of the neighbour's pages: \(found.count), draw-only \(found.filter { $0.drawOnly }.count)"
              + "\(TabRow.previewRowsFull ? " (DEW_PREVIEW_ROWS_FULL=1)" : "")")
      if TabRow.previewRowsFull {
        ctx.expect(found.allSatisfy { !$0.drawOnly }, "DEW_PREVIEW_ROWS_FULL=1: every preview copy is a full row, as before")
        try await ctx.waitUntil("DEW_PREVIEW_ROWS_FULL=1: the copies observe their pages off screen too, as before", timeout: 3) {
          copies().allSatisfy { $0.observesForTesting }
        }
        return
      }
      @MainActor func drawOnlyContract(_ when: String) {
        let rows = copies()
        ctx.expect(!rows.isEmpty && rows.allSatisfy { $0.drawOnly }, "every preview copy is draw-only (\(when))",
                   "\(rows.filter { $0.drawOnly }.count) of \(rows.count)")
        let tracked = rows.filter { $0.ownsTrackingAreas || $0.controlsForTesting.trackingAreas > 0 || $0.controlsForTesting.tooltips > 0 }
        ctx.expect(tracked.isEmpty, "no preview copy has a tooltip or a tracking area, nor may own one (\(when))",
                   tracked.map { "\($0.tab.title ?? "?"): \($0.controlsForTesting.made)" }.joined(separator: "; "))
      }
      @MainActor func parked() -> Bool { copies().allSatisfy { $0.settledForTesting && !$0.observesForTesting } }
      drawOnlyContract("parked")
      try await ctx.waitUntil("the copies off screen, not observing", timeout: 3) { parked() }

      // What's changed on p and q here, put back after; a swipe left open let go.
      let saved = (onlyColorLoaded: app.preferences.onlyColorLoadedTabIcons, pLoad: p.liveState.loadState,
                   pContent: p.liveState.mainContentLoadedAt, pPending: p.liveState.navigationPendingSince, qLoad: q.liveState.loadState,
                   pCollapsed: p.collapseChildren, pPinned: p.pinned, pPinnedURL: p.pinnedURL)
      ctx.onCleanup {
        // A swipe left on screen by a failed wait: a new one takes its place and is let go.
        if controller.swipe.isActive, let token = controller.debugBeginSwipe() { controller.debugSwipe(token, amount: 0, complete: true) }
        p.liveState.sidebarHover = .none
        p.pinned = saved.pPinned
        p.pinnedURL = saved.pPinnedURL
        if p.collapseChildren != saved.pCollapsed { app.actions.toggleCollapse(p) }
        p.liveState.loadState = saved.pLoad
        p.liveState.mainContentLoadedAt = saved.pContent
        p.liveState.navigationPendingSince = saved.pPending
        q.liveState.loadState = saved.qLoad
        app.preferences.onlyColorLoadedTabIcons = saved.onlyColorLoaded
      }
      /// A swipe begun (the copies come on screen and are laid out for its first frame before it returns).
      @MainActor func begin() throws -> UUID {
        try ctx.unwrap(controller.debugBeginSwipe(), "a swipe")
      }
      @MainActor func letGo(_ token: UUID) async throws {
        controller.debugSwipe(token, amount: 0, complete: true)
        try await ctx.waitUntil("the swipe let go", timeout: 3) { !controller.swipe.isActive }
        try await ctx.waitUntil("the copies off screen again, not observing", timeout: 3) { parked() }
      }

      // On screen once: p loading at 30 %, q not loaded (its icon faded: only loaded pages' icons in colour).
      app.preferences.onlyColorLoadedTabIcons = true
      p.liveState.mainContentLoadedAt = nil
      p.liveState.navigationPendingSince = nil
      p.liveState.loadState = .loading(0.3)
      q.liveState.loadState = .notLoaded
      let first = try begin()
      let pCopy = try ctx.unwrap(copy(p), "p's copy"), qCopy = try ctx.unwrap(copy(q), "q's copy")
      ctx.expect(pCopy.testState.current && pCopy.drawnForTesting.fillCurrent && qCopy.testState.current,
                 "on screen, the copies draw p loading and q not loaded, as they are")
      try await letGo(first)

      // Off screen: p's load finishes, q loads, p's sub-page is hidden and p hovered (the list's hover, which a preview
      // reads: its caret shows only hovered). Longer than any of their motions would run.
      p.liveState.loadState = .loaded(nil)
      q.liveState.loadState = .loaded(nil)
      app.actions.toggleCollapse(p)
      p.liveState.sidebarHover = .row
      ctx.onCleanup { p.liveState.sidebarHover = .none }
      await ctx.sleep(0.8)
      ctx.expect(parked(), "off screen the copies don't wake for those changes")

      // The swipe's first frame (nothing awaited since it began): both draw their pages as they are, nothing moving.
      let second = try begin()
      let pNow = try ctx.unwrap(copy(p), "p's copy"), qNow = try ctx.unwrap(copy(q), "q's copy")
      let pDrawn = pNow.drawnForTesting, qDrawn = qNow.drawnForTesting
      ctx.log("first frame: p motions [\(pDrawn.motions.joined(separator: " "))], fill current \(pDrawn.fillCurrent), face "
              + "\(pDrawn.face); q motions [\(qDrawn.motions.joined(separator: " "))]"
              + "\(AnimationPolicy.app.enabled ? "" : " (animations off: nothing would move anyway)")")
      ctx.expect(pNow === pCopy && qNow === qCopy, "the copies on screen are the ones that waited off screen")
      ctx.expect(pNow.testState.current && pNow.testState.laidOut && qNow.testState.current && qNow.testState.laidOut,
                 "in the swipe's first frame both copies draw their pages as they are now")
      ctx.expect(pDrawn.fillCurrent, "p's fill is full there: its load finished off screen")
      ctx.expect(pDrawn.face == "caret" && pNow.controlsForTesting.made.contains("caret") && pNow.controlsForTesting.made.contains("count"),
                 "p's slot shows its caret and \"(1 page)\" there", "\(pDrawn.face) \(pNow.controlsForTesting.made)")
      ctx.expect(pDrawn.motions.isEmpty && qDrawn.motions.isEmpty,
                 "nothing that changed off screen moves in that frame (no fill spring, icon fade or slot turn)",
                 "p [\(pDrawn.motions.joined(separator: " "))] q [\(qDrawn.motions.joined(separator: " "))]")
      drawOnlyContract("on screen")
      // On screen they observe from the next update flush; a change then moves as it would on any row.
      UpdateCycle.shared.flush()
      ctx.expect(pNow.observesForTesting && qNow.observesForTesting, "on screen the copies observe their pages")
      app.actions.toggleCollapse(p)
      p.liveState.sidebarHover = .none
      UpdateCycle.shared.flush()
      controller.swipe.view?.layoutSubtreeIfNeeded()
      let moved = pNow.drawnForTesting
      ctx.log("p's sub-page shown again and the pointer gone while on screen: face \(moved.face), motions [\(moved.motions.joined(separator: " "))]")
      ctx.expect(moved.face == "favicon" && pNow.testState.current, "p's slot shows its favicon again", moved.face)
      if AnimationPolicy.app.enabled {
        ctx.expect(!moved.motions.isEmpty, "a change while on screen moves (the slot turns), as on a list row")
      }
      try await letGo(second)
      drawOnlyContract("parked again")

      // The ← after the caret: p pinned on another address, its page hovered (the list's hover, which a preview reads),
      // its sub-page shown; drawn in the copy as the preview draws it, with no pointer, hover area or tooltip.
      p.pinned = true
      p.pinnedURL = URL(string: "https://example.com/w125-locked-elsewhere")
      p.liveState.sidebarHover = .row
      ctx.expect(p.canGoBackToPinnedURL, "p can go back to its locked page")
      let third = try begin()
      let pBack = try ctx.unwrap(copy(p), "p's copy")
      ctx.expect(pBack.controlsForTesting.made.contains("backAfter") && pBack.drawnForTesting.face == "caret",
                 "p's copy draws its caret and the ← after it", "\(pBack.controlsForTesting.made) \(pBack.drawnForTesting.face)")
      drawOnlyContract("with the ← after p's caret, on screen")
      try await letGo(third)
      p.liveState.sidebarHover = .none
      drawOnlyContract("with the ← after p's caret, parked")
    }

    s.test("sidebar: observation reads once per fire, palette keeps derived identity, and Magic flips skip idle rows",
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
      let box = ObservationReadBox()
      var reads = 0
      var delivered: [Int] = []
      let obs = StateObservation(value: {
        reads += 1
        _ = box.other
        return box.count
      }, onChange: { value, _ in
        delivered.append(value)
      })
      ctx.expect(reads == 1, "init reads value once", "reads=\(reads)")
      // Mutating another observed property while the derived value stays unchanged re-tracks once and skips onChange.
      box.other = 1
      UpdateCycle.shared.flush()
      ctx.expect(reads == 2 && delivered.isEmpty, "unchanged write reads once and skips onChange", "reads=\(reads) delivered=\(delivered)")
      // Writing a new value reads once and delivers it directly to onChange.
      box.count = 7
      UpdateCycle.shared.flush()
      ctx.expect(reads == 3 && delivered == [7], "changed write reads once and delivers new value", "reads=\(reads) delivered=\(delivered)")
      obs.cancel()

      // A nested run loop opened during a beforeWaiting flush must not leak an unmatched outerFlushed entry and block
      // idle disarming (Core Foundation suppresses the firing observer's nested exit while still firing entry).
      try await ctx.waitUntil("UpdateCycle idle before nested flush check", timeout: 2) {
        !UpdateCycle.shared.isArmedForTesting
      }
      var depthBefore = -1
      var depthAfter = -1
      var ranInObserver = false
      UpdateCycle.shared.enqueue {
        ranInObserver = UpdateCycle.shared.isInObserverForTesting
        depthBefore = UpdateCycle.shared.outerFlushedDepthForTesting
        CFRunLoopRunInMode(.defaultMode, 0, true)
        depthAfter = UpdateCycle.shared.outerFlushedDepthForTesting
      }
      try await ctx.waitUntil("nested flush ran and UpdateCycle disarmed once idle", timeout: 2) {
        depthAfter >= 0 && !UpdateCycle.shared.isArmedForTesting
      }
      ctx.expect(ranInObserver, "nested flush probe must execute inside the run-loop flush observer")
      ctx.expect(depthAfter == depthBefore,
                 "nested run loop inside beforeWaiting flush must not leak outerFlushed entries",
                 "before=\(depthBefore) after=\(depthAfter)")

      // Palette derived dynamic colour caching and change-guarded writes.
      let palette = Palette(setting: .magic)
      palette.apply(page: PageColors(sampledTop: RGBA(hex: "202124"), themeColor: RGBA(hex: "3B5998")))
      let firstHighlight = palette.frameHighlight
      let firstTile = palette.accentTileSelection
      let firstAlt = palette.accentAlt
      ctx.expect(palette.frameHighlight == firstHighlight, "frameHighlight preserves identity when background is unchanged")
      ctx.expect(palette.accentTileSelection == firstTile, "accentTileSelection preserves identity when accent is unchanged")
      var accentWakes = 0
      let accentWatch = StateObservation(read: { _ = palette.accent; _ = palette.frameGradient; _ = palette.frameGrain },
                                        changed: { _ in accentWakes += 1 })
      // Flipping only the sampled top background between two dark colours must not rewrite unchanged accent/gradient/grain.
      palette.apply(page: PageColors(sampledTop: RGBA(hex: "302030"), themeColor: RGBA(hex: "3B5998")))
      UpdateCycle.shared.flush()
      ctx.expect(accentWakes == 0, "unchanged palette outputs do not wake observers", "accentWakes=\(accentWakes)")
      ctx.expect(palette.accentAlt == firstAlt, "accentAlt stays memoised for the same accent source")
      ctx.expect(palette.accentTileSelection == firstTile, "accentTileSelection stays equal for the same accent")
      accentWatch.cancel()

      // Magic-mode palette colour flips must not wake inactive, unhovered sidebar rows.
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previousScheme = app.preferences.colorScheme
      ctx.onCleanup {
        TabRow.shownWakes = nil
        app.colorScheme = previousScheme
      }
      app.colorScheme = .magic
      let names = ["a", "b", "c", "d"]
      let t = try await ctx.workspace(d, "Magic row wakes", tree: names.map { ($0, []) })
      let tabs = try names.map { name in try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.library.tab(withID:)), "page \(name)") }
      let space = try ctx.unwrap(tabs[0].workspace, "workspace")
      for page in tabs { _ = app.runtime.ensureBrowser(for: page, startsHidden: true) }
      app.actions.goToTab(tabs[0])
      try await ctx.waitUntil("magic test pages settled", timeout: 20) {
        app.currentWorkspace === space && space.primaryTab === tabs[0]
          && tabs.allSatisfy { $0.liveState.loadState != .notLoaded && !$0.liveState.loadState.isLoading }
      }
      if NSApp.isActive || E2EBackground.enabled, let content = w.contentView {
        await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
      }
      try await ctx.waitUntil("no row hovered", timeout: 2) { space.liveState.hoveringTab == nil }
      await ctx.sleep(0.2)
      TabRow.shownWakes = [:]
      app.palette.apply(page: PageColors(sampledTop: RGBA(hex: "C05050"), themeColor: RGBA(hex: "C05050")))
      UpdateCycle.shared.flush()
      app.palette.apply(page: PageColors(sampledTop: RGBA(hex: "5050C0"), themeColor: RGBA(hex: "5050C0")))
      UpdateCycle.shared.flush()
      await ctx.sleep(0.1)
      let wakes = TabRow.shownWakes ?? [:]
      TabRow.shownWakes = nil
      let activeID = tabs[0].id
      let inactiveIDs = Set(tabs.dropFirst().map(\.id))
      let allScopes = wakes.values.flatMap { $0.readings.keys }
        .filter { !$0.preview && $0.window == ObjectIdentifier(w) && $0.workspace == space.id }
      let wokenActive = allScopes.filter { $0.page == activeID }
      let wokenInactive = allScopes.filter { inactiveIDs.contains($0.page) }
      ctx.expect(!wokenActive.isEmpty, "Magic palette flips still wake the active row (proving observation is live)",
                 "wokenActive=\(wokenActive.count)")
      ctx.expect(wokenInactive.isEmpty, "Magic palette flips wake zero inactive, unhovered rows",
                 "wokenInactive=\(wokenInactive.count)")
    }
  }
}

@MainActor @Observable private final class ObservationReadBox {
  var count = 0
  var other = 0
}
