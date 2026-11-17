import AppKit
import DewCore

// The twin's speed checks (today's side is UIRowWakeTests+SwiftUI.swift: its rows are SwiftUI's, diffed by
// SwiftUI, and its labels `Text`, so it has none of these to check):
// - a `TwinLabel` measures its text once for what it's measured from, and again after its font, words or width change,
//   to the size a new label with the same settings has;
// - showing another page wakes only the two rows whose look changes (the page shown before and the page shown now), not
//   every row of the list (`TwinRowSpace`, `TwinTabRow.activeInList`).
// `DEW_LABEL_MEASURE_EACH=1` / `DEW_ROW_FACTS_EACH=1` (the old paths): the counts are logged, not checked; the sizes are
// checked either way.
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
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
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
      app.actions.goToTab(tabs[0])
      try await ctx.waitUntil("the first page shown", timeout: 10) { app.currentWorkspace?.primaryTab === tabs[0] }
      if NSApp.isActive || E2EBackground.enabled, let content = w.contentView {
        await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
      }
      try await ctx.waitUntil("no row hovered", timeout: 2) { app.currentWorkspace?.liveState.hoveringTab == nil }
      await ctx.sleep(0.8)
      var shownBefore = tabs[0]
      for index in [1, 3, 0, 5] {
        let page = tabs[index]
        TwinTabRow.shownWakes = [:]
        app.actions.goToTab(page)
        try await ctx.waitUntil("page \(names[index]) shown", timeout: 5) { app.currentWorkspace?.primaryTab === page }
        await ctx.sleep(0.5)
        let woke = TwinTabRow.shownWakes ?? [:]
        TwinTabRow.shownWakes = nil
        let wokeNames = woke.keys.map { id in tabs.firstIndex { $0.id == id }.map { names[$0] } ?? "other" }.sorted()
        ctx.log("\(names[tabs.firstIndex { $0 === shownBefore } ?? 0]) → \(names[index]): rows woken \(wokeNames) "
                + "(\(woke.values.reduce(0, +)) readings)\(TwinRowSpace.off ? ", DEW_ROW_FACTS_EACH=1" : "")")
        ctx.metric("ui.sidebar.page_shown.rows_woken", Double(woke.count), unit: "rows")
        if !TwinRowSpace.off {
          let allowed: Set<UUID> = [shownBefore.id, page.id]
          ctx.expect(Set(woke.keys).isSubset(of: allowed), "only the rows of the page shown and the one before woke",
                     "\(wokeNames)")
        }
        shownBefore = page
      }
    }
  }
}
