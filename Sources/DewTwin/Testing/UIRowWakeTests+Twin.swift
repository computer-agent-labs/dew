import AppKit
import DewCore

// The twin's speed checks (today's side is UIRowWakeTests+SwiftUI.swift: its rows are SwiftUI's, diffed by
// SwiftUI, and its labels `Text`, so it has none of these to check):
// - a `TwinLabel` measures its text once for what it's measured from, and again after its font, words or width change,
//   to the size a new label with the same settings has;
// - showing another page wakes the two rows whose look changes (the page shown before and the page shown now), and only
//   them, not every row of the list (`TwinRowSpace`, `TwinTabRow.activeInList`), counted by row view in the test's own
//   window and workspace once its pages are loaded and its rows settled;
// - a row put back in its window draws a change made in that same turn in its first frame.
// `DEW_LABEL_MEASURE_EACH=1` / `DEW_ROW_FACTS_EACH=1` (the old paths): the counts are logged, not checked (the two rows
// waking and what the rows show are checked either way); the sizes are checked either way.
extension UISuites {
  func addRowWakeTests(_ s: E2ESuite) {
    s.test("sidebar: a twin label keeps its measured size, and measures again after its font, words or width change",
           timeout: 20) { ctx in
      @MainActor func makeLabel(_ text: String, font: NSFont) -> TwinLabel {
        let label = TwinLabel(labelWithString: text)
        label.font = font
        return label
      }
      @MainActor func same(_ a: NSSize, _ b: NSSize) -> Bool { abs(a.width - b.width) < 0.01 && abs(a.height - b.height) < 0.01 }
      let small = NSFont.systemFont(ofSize: 13), big = NSFont.systemFont(ofSize: 22)
      let subject = makeLabel("Measured once", font: small)
      let first = subject.intrinsicContentSize
      let measures = TwinLabel.measures
      for _ in 0..<5 { _ = subject.intrinsicContentSize }
      let again = TwinLabel.measures - measures
      ctx.log("asked 5 more times with nothing changed: \(again) measures (\(TwinLabel.measuresEachTime ? "each time, DEW_LABEL_MEASURE_EACH=1" : "kept"))")
      if !TwinLabel.measuresEachTime {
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
      let reference = TwinLabel(labelWithString: "")
      reference.attributedStringValue = words
      ctx.expect(same(subject.intrinsicContentSize, reference.intrinsicContentSize),
                 "after an attributed string with its own font it has a new label's size")

      // Wrapping: the width it breaks at (its preferred width, or its frame's).
      let long = "A label long enough to break onto more than one line at a narrow width, and onto fewer at a wide one"
      @MainActor func wrapping(_ width: CGFloat, frame: CGFloat) -> TwinLabel {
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

    s.test("sidebar: showing another page wakes only its row and the row of the page shown before (twin)",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      let previousScheme = app.preferences.colorScheme
      ctx.onCleanup {
        TwinTabRow.shownWakes = nil
        app.colorScheme = previousScheme
      }
      // Not Magic: there the page shown sets the window's colours, and every row's tint changes with them (today's rows
      // draw again for it too).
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
          && tabs.allSatisfy { !$0.liveState.isNotLoaded && !$0.liveState.loadState.isLoading }
      }
      if NSApp.isActive || E2EBackground.enabled, let content = w.contentView {
        await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
      }
      try await ctx.waitUntil("no row hovered", timeout: 2) { space.liveState.hoveringTab == nil }
      // The rows of this window's list showing the test's pages, as they are in the view tree now (a row the table
      // replaced is no longer one of them).
      @MainActor func listRows() -> [TwinTabRow] {
        var rows: [TwinTabRow] = []
        @MainActor func walk(_ view: NSView) {
          if let row = view as? TwinTabRow, !row.isPreview, row.window === w, tabs.contains(where: { $0 === row.tab }) { rows.append(row) }
          for sub in view.subviews { walk(sub) }
        }
        if let content = w.contentView { walk(content) }
        return rows
      }
      // Nothing left over before counting: the pages still, the list's feed showing their last title, address, favicon
      // and load, no twin update waiting, and every row of the test's pages laid out from what it would read now.
      @MainActor func settle(_ when: String) async throws {
        try await ctx.waitUntil("the rows settled (\(when))", timeout: 5) {
          tabs.allSatisfy { !$0.liveState.loadState.isLoading } && list.rowFieldsMismatchFreshReading().isEmpty
            && TwinUpdateCycle.shared.pendingCount == 0
            && listRows().count >= tabs.count && listRows().allSatisfy { $0.testState.current && $0.testState.laidOut }
        }
      }
      try await settle("before the first move")
      // Sorted out by where each row view is: this window's list rows of the test's pages (the ones counted), preview
      // copies of the test's pages (another view each; logged and checked to be the same two pages), and anything else
      // (another window, workspace or page: logged, not counted).
      struct Woken {
        var list: [TwinTabRow.Wake] = []
        var previews: [TwinTabRow.Wake] = []
        var unrelated: [TwinTabRow.Wake] = []
      }
      @MainActor func sorted(_ wakes: [ObjectIdentifier: TwinTabRow.Wake]) -> Woken {
        var out = Woken()
        for wake in wakes.values {
          let ours = tabs.contains { $0.id == wake.page }
          if ours, wake.preview { out.previews.append(wake) } else if ours, wake.row?.window === w, wake.row?.tab.workspace === space {
            out.list.append(wake)
          } else {
            out.unrelated.append(wake)
          }
        }
        return out
      }
      @MainActor func describe(_ wakes: [TwinTabRow.Wake]) -> String {
        wakes.map { "\(name($0.page))×\($0.readings)" }.sorted().joined(separator: " ")
      }
      // At rest, for the log: what wakes in the process with nothing done (another window's page, a timer).
      TwinTabRow.shownWakes = [:]
      await ctx.sleep(0.3)
      let rest = sorted(TwinTabRow.shownWakes ?? [:])
      ctx.log("at rest 0.3 s: list [\(describe(rest.list))], previews [\(describe(rest.previews))], "
              + "unrelated \(rest.unrelated.count) row views")
      var shownBefore = tabs[0]
      for index in [1, 3, 0, 5] {
        let page = tabs[index], before = shownBefore
        TwinTabRow.shownWakes = [:]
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
        let woke = sorted(TwinTabRow.shownWakes ?? [:])
        TwinTabRow.shownWakes = nil
        let pages = Set(woke.list.map(\.page))
        ctx.log("\(name(before.id)) → \(names[index]): list row views woken [\(describe(woke.list))], "
                + "preview copies [\(describe(woke.previews))], unrelated \(woke.unrelated.count) row views "
                + "[\(describe(woke.unrelated))]\(TwinRowSpace.off ? ", DEW_ROW_FACTS_EACH=1" : "")")
        ctx.metric("ui.sidebar.page_shown.row_views_woken", Double(woke.list.count), unit: "views")
        ctx.metric("ui.sidebar.page_shown.pages_woken", Double(pages.count), unit: "pages")
        // Both rows whose look changes woke (an observation that missed the move fails here, with nothing woken).
        ctx.expect(pages.contains(before.id), "the row of the page shown before woke", describe(woke.list))
        ctx.expect(pages.contains(page.id), "the row of the page shown now woke", describe(woke.list))
        if !TwinRowSpace.off {
          let allowed: Set<UUID> = [before.id, page.id]
          ctx.expect(pages.isSubset(of: allowed), "no other row of the list woke", describe(woke.list))
          ctx.expect(Set(woke.previews.map(\.page)).isSubset(of: allowed), "no other preview copy of the list's pages woke",
                     describe(woke.previews))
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
    // at the twin's next update flush. A change made in the turn it came back, after it read what it shows, must reach its
    // first frame: AppKit lays out and draws after that turn's flush, before the next turn's deferred start.
    s.test("sidebar: a row put back in its window draws a change made in the same turn in its first frame (twin)",
           timeout: 40, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let names = ["a", "b", "c"]
      let t = try await ctx.workspace(d, "Row back", tree: names.map { ($0, []) })
      let tabs = try names.map { name in try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.library.tab(withID:)), "page \(name)") }
      let page = tabs[1]
      let savedTitle = page.overriddenTitle
      ctx.onCleanup { page.overriddenTitle = savedTitle }
      @MainActor func listRow() -> TwinTabRow? {
        var found: TwinTabRow?
        @MainActor func walk(_ view: NSView) {
          if found == nil, let row = view as? TwinTabRow, !row.isPreview, row.window === w, row.tab === page { found = row }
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
      TwinUpdateCycle.shared.flush()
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
  }
}
