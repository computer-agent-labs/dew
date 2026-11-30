#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore

/// The kept cheat sheet (`KeptCheatSheet`) stays in the window while the right panel is closed (`SidePaneCard.parked`,
/// its hosting view hidden once the close has faded), so closing and opening it takes none of its views out of the
/// window and puts none back. Closed it must be as if it weren't there: VoiceOver (the app's accessibility tree, read
/// in-process as an assistive app reads it) finds nothing of it, E2E frames read hidden, its field has no keyboard, and
/// the next opening starts over (no search, the list at its top). With `DEW_PANEL_VIEWS_REATTACH=1` its hosting view
/// leaves the window when closed, as before, and the same must hold.
extension UISuites {
  func addCheatSheetKeptTests(_ s: E2ESuite) {
    s.test("side views: the cheat sheet stays in the window while closed, out of VoiceOver's reach, and each opening starts over",
           timeout: 120, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(app.commandSystem, "command system")
      let panel = app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      ctx.onCleanup {
        panel.showing = false
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
      }
      let t = try await ctx.workspace(d, "Cheat sheet kept", tree: [("p", [])], urls: [try ctx.fixture("/tab", ["n": "82"])])
      try await ctx.clickRow(d, w, t["p"])
      _ = try await ctx.readyBrowser(d, w, t["p"])
      try await ctx.env.ensureForeground(w)
      if panel.showing { withAppAnimation(.fastSnap) { panel.showing = false }; await ctx.sleep(0.8) }
      let key = try ctx.unwrap(commands.env.shortcuts.shortcuts(for: .toggleCheatSheet).first, "the cheat sheet's key")
      try ctx.require(!RightPanelOpen.old, "the cheat sheet is kept built (DEW_RIGHT_PANEL_OPEN_OLD is not set)")
      let keeps = !SidePaneCard.reattaches
      ctx.log(keeps ? "kept in the window while closed" : "leaves the window when closed (DEW_PANEL_VIEWS_REATTACH=1)")

      /// The cheat sheet's search field: the one with its placeholder, in this window.
      @MainActor func searchField() -> NSTextField? {
        var found: NSTextField?
        func walk(_ view: NSView) {
          if found == nil, let field = view as? NSTextField, field.placeholderString == "Search Commands" { found = field }
          if found == nil { view.subviews.forEach(walk) }
        }
        if let root = w.contentView?.superview ?? w.contentView { walk(root) }
        return found
      }

      /// Its list: the scroll view around its rows (the tallest one under the field's card, in the right panel's place).
      @MainActor func list(near field: NSTextField) -> NSScrollView? {
        var found: [NSScrollView] = []
        let x = field.convert(field.bounds, to: nil).midX
        func walk(_ view: NSView) {
          if let scroll = view as? NSScrollView, scroll.window === w {
            let r = scroll.convert(scroll.bounds, to: nil)
            if r.minX - 40 < x, x < r.maxX + 40 { found.append(scroll) }
          }
          view.subviews.forEach(walk)
        }
        if let root = w.contentView { walk(root) }
        return found.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
      }

      /// What an assistive app finds of the cheat sheet: elements with its field's placeholder, its toggles' titles or its
      /// first section's title; and the whole tree's size.
      @MainActor func axRead() -> (cheatSheet: Int, elements: Int) {
        let marks: Set<String> = ["Search Commands", "Expert Mode", "Key Actions", "Side Page Shortcuts"]
        var hits = 0, n = 0
        func string(_ e: AXUIElement, _ attribute: String) -> String? {
          var v: CFTypeRef?
          guard AXUIElementCopyAttributeValue(e, attribute as CFString, &v) == .success else { return nil }
          return v as? String
        }
        func walk(_ e: AXUIElement, _ depth: Int) {
          n += 1
          guard depth < 60, n < 40000 else { return }
          for a in ["AXPlaceholderValue", kAXTitleAttribute as String, kAXDescriptionAttribute as String, kAXValueAttribute as String] {
            if let s = string(e, a), marks.contains(s) { hits += 1; break }
          }
          var v: CFTypeRef?
          guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success, let kids = v as? [AXUIElement] else { return }
          for k in kids { walk(k, depth + 1) }
        }
        walk(AXUIElementCreateApplication(getpid()), 0)
        return (hits, n)
      }

      /// `c` with the keyboard on the window, or (`fromField`) the command run while the search field has it.
      @MainActor func toggle(open: Bool, fromField: Bool = false) async throws {
        if fromField {
          commands.env.run(.toggleCheatSheet)
        } else {
          w.makeFirstResponder(nil)
          await LagInput.press(key, in: w)
        }
        try await ctx.waitUntil(open ? "the cheat sheet opened" : "the panel closed", timeout: 3) {
          open ? panel.showing && panel.sideViewType == .cheatSheet : !panel.isShowingOrOpening
        }
        // Past the open / close and the kept card's move off the window (`KeptCheatSheetSlotView.hideDelay`).
        await ctx.sleep(1.0)
      }

      // Open, search, scroll.
      try await toggle(open: true)
      let field = try ctx.unwrap(searchField(), "the cheat sheet's search field")
      let open1 = axRead()
      ctx.log("open: \(open1.cheatSheet) cheat sheet elements of \(open1.elements) in the accessibility tree")
      ctx.expect(open1.cheatSheet > 0, "open, VoiceOver finds the cheat sheet")
      // Stills for the arms' comparison (kept / `DEW_PANEL_VIEWS_REATTACH=1`): first opening, closed, opened again.
      w.makeFirstResponder(nil)
      await ctx.sleep(0.3)
      _ = ctx.capture(w, "cheatsheet-open-first")
      ctx.expect(UIAnchors.frame("settings.expert-mode", in: w) != nil, "open, its Expert Mode toggle has an E2E frame")
      let fieldFrame = field.convert(field.bounds, to: nil)
      await E2EInput.click(at: NSPoint(x: fieldFrame.midX, y: fieldFrame.midY), in: w)
      for ch in "tab" { await E2EInput.press(ch, in: w) }
      try await ctx.waitUntil("the search took the typing", timeout: 3) { field.stringValue == "tab" }
      // Cleared again (the full list, to scroll), then typed once more: an opening must start over from both.
      await E2EInput.press("a", modifiers: .command, in: w)
      await E2EInput.press(.delete, in: w)
      try await ctx.waitUntil("the search was cleared", timeout: 3) { field.stringValue.isEmpty }
      await ctx.sleep(0.3)
      let scroll = try ctx.unwrap(list(near: field), "the cheat sheet's list")
      if let doc = scroll.documentView, doc.frame.height > scroll.contentView.bounds.height + 60 {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 60))
        scroll.reflectScrolledClipView(scroll.contentView)
      }
      await ctx.sleep(0.3)
      ctx.log(String(format: "open: list scrolled to %.0f", scroll.contentView.bounds.minY))
      ctx.expect(scroll.contentView.bounds.minY > 30, "open, the list scrolled down",
                 String(format: "%.0f", scroll.contentView.bounds.minY))
      for ch in "zz" { await E2EInput.press(ch, in: w) }
      try await ctx.waitUntil("the search reads zz", timeout: 3) { field.stringValue == "zz" }

      // Close while the field has the keyboard.
      ctx.expect(((w.firstResponder as? NSTextView)?.delegate as AnyObject?) === field, "open, the search field has the keyboard")
      try await toggle(open: false, fromField: true)
      let closed = axRead()
      ctx.log("closed: \(closed.cheatSheet) cheat sheet elements of \(closed.elements) in the accessibility tree")
      ctx.metric("cheatsheet.closed.ax_elements", Double(closed.elements), unit: "count")
      ctx.metric("cheatsheet.open.ax_elements", Double(open1.elements), unit: "count")
      _ = ctx.capture(w, "cheatsheet-closed")
      ctx.expect(closed.cheatSheet == 0, "closed, VoiceOver finds nothing of the cheat sheet", "\(closed.cheatSheet) found")
      ctx.expect(UIAnchors.frame("settings.expert-mode", in: w) == nil, "closed, its E2E frames read hidden")
      let responder = w.firstResponder
      ctx.expect(((responder as? NSTextView)?.delegate as AnyObject?) !== field && responder !== field,
                 "closed, its field has no keyboard", "\(responder.map { String(describing: type(of: $0)) } ?? "none")")
      if keeps {
        ctx.expect(field.window === w, "closed, its field stays in the window")
        ctx.expect(field.isHiddenOrHasHiddenAncestor, "closed, it's hidden (no drawing, clicks or cursor over the page)")
        // The page under its place takes the clicks and scrolls again.
        let slot = sequence(first: field as NSView, next: { $0.superview }).first { $0 is KeptCheatSheetSlotView }
        if let content = w.contentView, let slot {
          let r = slot.convert(slot.bounds, to: nil)
          let hit = content.superview?.hitTest(NSPoint(x: r.midX, y: r.midY))
          ctx.expect(hit.map { !$0.isDescendant(of: slot) } ?? true, "closed, a click at its place doesn't reach it",
                     hit.map { String(describing: type(of: $0)) } ?? "none")
        } else {
          ctx.expect(false, "its slot is found")
        }
      } else {
        ctx.expect(field.window == nil, "closed, its field left the window (switch on)")
      }
      // Keys go to the window again, not the hidden field: `c` (the keyboard left where closing put it) opens it once more.
      await LagInput.press(key, in: w)
      try await ctx.waitUntil("c opened it again", timeout: 3) { panel.showing && panel.sideViewType == .cheatSheet }
      await ctx.sleep(1.0)
      let field2 = try ctx.unwrap(searchField(), "the search field again")
      // Kept closed, the same field; taken out of the window, it may be made again as it rejoins.
      if keeps { ctx.expect(field2 === field, "opened again, the same field: none of its views left the window") }
      ctx.expect(!field2.isHiddenOrHasHiddenAncestor, "opened again, it shows")
      ctx.expect(field2.stringValue.isEmpty, "opened again, the search is empty", "'\(field2.stringValue)'")
      if let scroll2 = list(near: field2) {
        ctx.expect(scroll2.contentView.bounds.minY < 1, "opened again, the list is at its top",
                   String(format: "%.0f", scroll2.contentView.bounds.minY))
      } else {
        ctx.expect(false, "opened again, its list is there")
      }
      w.makeFirstResponder(nil)
      await ctx.sleep(0.3)
      _ = ctx.capture(w, "cheatsheet-open-again")
      let open2 = axRead()
      ctx.expect(open2.cheatSheet > 0, "opened again, VoiceOver finds it")
      ctx.expect(open2.cheatSheet == open1.cheatSheet, "opened again, VoiceOver finds the same of it as at first",
                 "\(open1.cheatSheet) then \(open2.cheatSheet)")
      try await toggle(open: false)
    }

    // With Side Page off (how every sheet starts) only the side page's own shortcuts are hidden, not every one with ⇧
    // (a rule from when ⇧ always meant the side page): Close window ⇧⌘W, Show all workspaces and incognito stay.
    s.test("side views: the cheat sheet lists ⇧ shortcuts (Close window ⇧⌘W); Side Page adds the side page's own",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let panel = app.rightPanel
      let (wasType, wasShowing, wasOld) = (panel.sideViewType, panel.showing, RightPanelOpen.old)
      RightPanelOpen.old = false
      ctx.onCleanup {
        panel.showing = false
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
        RightPanelOpen.old = wasOld
      }
      let t = try await ctx.workspace(d, "Cheat sheet shift", tree: [("p", [])], urls: [try ctx.fixture("/tab", ["n": "83"])])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: t.ws) }
      try await ctx.clickRow(d, w, t["p"])
      if panel.showing { panel.showing = false; await ctx.sleep(0.8) }
      app.toggleSideView(.cheatSheet)
      try await ctx.waitUntil("the cheat sheet shows", timeout: 3) { panel.showing && panel.sideViewType == .cheatSheet }
      let kept = try ctx.unwrap(app.keptCheatSheet, "the kept cheat sheet")
      try await ctx.waitUntil("it drew its rows", timeout: 3) { !kept.model.drawnKeycaps.isEmpty }
      ctx.expect(!kept.model.includeSplitScreen, "Side Page starts off")
      let closeKeys = env.shortcuts.shortcuts(for: .closeWindow)
      ctx.expect(closeKeys.contains { $0.modifiers.contains(.shift) }, "Close window has a ⇧ key", "\(closeKeys)")
      ctx.expect(kept.model.drawnKeycaps[CommandID.closeWindow.rawValue] != nil, "Close window (⇧⌘W) is listed with Side Page off")
      ctx.expect(kept.model.drawnKeycaps[CommandID.doneSidePage.rawValue] == nil, "the side page's own Done isn't")
      kept.model.includeSplitScreen = true
      _ = await ctx.poll(timeout: 2) { kept.model.drawnKeycaps[CommandID.doneSidePage.rawValue] != nil }
      ctx.expect(kept.model.drawnKeycaps[CommandID.doneSidePage.rawValue] != nil, "Side Page on: the side page's Done is listed")
      ctx.expect(kept.model.drawnKeycaps[CommandID.closeWindow.rawValue] != nil, "Side Page on: Close window still is")
      _ = ctx.capture(w, "cheatsheet-side-page-on")
      kept.model.includeSplitScreen = false
    }

    // Divider drags: building all the sheet's rows again on every step (about 8 ms each) drops about half the drag's
    // frames, so a new width alone moves the built rows; they must land where a sheet built at that width
    // and place puts them, on the window's pixel grid (a title put on it from where it already was drifted 3 pt over
    // one drag). In a window, its right edge still and its width changed in fractional steps, as a divider drag does.
    s.test("side views: the cheat sheet at a new width keeps its built rows, placed as a sheet built there (a drag in fractional steps, narrower and wider; Side Page off and on)",
           requires: [.shellDriver]) { ctx in
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let right: CGFloat = 900
      @MainActor func window() -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: right + 40, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
      }
      @MainActor func make(width: CGFloat, sidePage: Bool, in window: NSWindow) -> CheatSheet {
        let model = CheatSheetModel()
        model.includeSplitScreen = sidePage
        let sheet = CheatSheet(env: env, palette: app.palette, kept: model)
        window.contentView?.addSubview(sheet)
        resize(sheet, to: width)
        return sheet
      }
      @MainActor func resize(_ sheet: CheatSheet, to width: CGFloat) {
        sheet.frame = CGRect(x: right - width, y: 20, width: width, height: 640)
        sheet.needsLayout = true
        sheet.layoutSubtreeIfNeeded()
      }
      @MainActor func list(_ sheet: CheatSheet) -> NSView? { sheet.subviews.lazy.compactMap { $0 as? NSScrollView }.first?.documentView }
      /// The list's frame, its labels' (text and frame) and its own layers' frames (the rules and key caps; not the
      /// labels' backing layers), in order.
      @MainActor func placed(_ sheet: CheatSheet) -> (texts: [String], frames: [CGRect], views: [ObjectIdentifier]) {
        guard let list = list(sheet) else { return ([], [], []) }
        let labels = list.subviews.compactMap { $0 as? NSTextField }
        let layers = (list.layer?.sublayers ?? []).filter { !($0.delegate is NSView) }
        return (labels.map(\.stringValue), [list.frame] + labels.map(\.frame) + layers.map(\.frame),
                labels.map { ObjectIdentifier($0) } + layers.map { ObjectIdentifier($0) })
      }
      func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.001 && abs(a.minY - b.minY) < 0.001 && abs(a.width - b.width) < 0.001 && abs(a.height - b.height) < 0.001
      }
      let moving = window(), fresh = window()
      ctx.onCleanup { moving.close(); fresh.close() }
      for sidePage in [false, true] {
        for (from, to) in [(CGFloat(400), CGFloat(260.3)), (260, 561.7), (400, 213.5)] {
          let name = "\(Int(from)) to \(to) pt, Side Page \(sidePage ? "on" : "off")"
          let sheet = make(width: from, sidePage: sidePage, in: moving)
          let before = placed(sheet)
          // A drag's steps: 7.37 pt apart, then the last one.
          let step: CGFloat = to < from ? -7.37 : 7.37
          var width = from
          while (to - width) / step > 1 { width += step; resize(sheet, to: width) }
          resize(sheet, to: to)
          let moved = placed(sheet)
          let built = make(width: to, sidePage: sidePage, in: fresh)
          let expected = placed(built)
          ctx.expect(!expected.texts.isEmpty && expected.texts.count > 20, "\(name): the sheet built its rows", "\(expected.texts.count) labels")
          ctx.expect(moved.views == before.views, "\(name): the same rows, none made again")
          let mismatch = zip(moved.frames, expected.frames).enumerated().first { !near($0.element.0, $0.element.1) }
          ctx.expect(moved.texts == expected.texts && moved.frames.count == expected.frames.count && mismatch == nil,
                     "\(name): placed as a sheet built there",
                     mismatch.map { "item \($0.offset): \($0.element.0) against \($0.element.1)" } ?? "\(moved.frames.count) against \(expected.frames.count) frames")
          sheet.removeFromSuperview()
          built.removeFromSuperview()
        }
      }
    }
  }
}
