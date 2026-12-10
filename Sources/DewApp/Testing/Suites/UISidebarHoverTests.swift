#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

@MainActor private final class Seen { var pill: NSRect?; var pointer = NSPoint.zero }

/// Found: hovering a page row's favicon, title or buttons didn't count as hovering the row (no tint, no ⋯ /
/// lock / ✓, no select box) — the hover zones sat on a layer behind the row's content. Only the row's padding worked.
///
/// The pointer is moved with `E2EInput.hover` (real cursor + posted move): the rows live in NSTableView cells, each its
/// own NSHostingView, and AppKit re-checks those tracking areas against the hardware cursor — a posted move alone got
/// "entered" at the row and "exited" at the real cursor's position right after, so the row never stayed hovered. In
/// background mode the pointer is the test's own (`E2EVirtualPointer`), so these run without the foreground.
extension UISuites {
  func addSidebarHoverTests(_ s: E2ESuite) {
    s.test("sidebar: hovering a row's favicon or title counts as hovering the row", requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Hover", tree: [("a", []), ("b", [])])
      let id = try ctx.unwrap(ids["b"], "row b")
      try await ctx.env.ensureForeground(w)
      let f = try ctx.unwrap(await ctx.rowFrame(d, id), "row frame")
      @MainActor func hoveredID() -> String? { app.currentWorkspace?.liveState.hoveringTab?.id.uuidString }
      @MainActor func control(_ name: String) -> NSRect? { E2EViewFrames.frame("tabRow.\(name).\(id)", in: w) }
      let content = try ctx.unwrap(w.contentView, "content view")
      let away = NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY)   // over the page, off the sidebar
      for (label, x) in [("title", f.midX), ("favicon", f.minX + 22)] {
        await E2EInput.hover(to: away, in: w)
        try await ctx.waitUntil("no row hovered before the \(label)", timeout: 2) { hoveredID() == nil }
        await E2EInput.hover(to: NSPoint(x: x, y: f.midY), in: w)
        try await ctx.waitUntil("pointer on the row's \(label) hovers the row", timeout: 2) { hoveredID() == id }
        await ctx.sleep(0.4)   // ⋯ / lock appear after 0.3 s
        ctx.expect(hoveredID() == id, "the row stays hovered on its \(label)")
      }
      // The favicon is in the left third: the select zone (the favicon turns into the grip).
      try await ctx.waitUntil("the favicon (left third) shows the grip", timeout: 2) { control("grip") != nil }
      // The long-hover buttons show and hovering them keeps the row hovered.
      try await ctx.waitUntil("⋯, lock and ✓ show on a hovered row", timeout: 2) {
        control("options") != nil && control("lock") != nil && control("done") != nil
      }
      ctx.capture(w, "row-hovered")
      for name in ["options", "lock", "done"] {
        let b = try ctx.unwrap(control(name), "\(name) button")
        await E2EInput.hover(to: NSPoint(x: b.midX, y: b.midY), in: w)
        await ctx.sleep(0.25)
        ctx.expect(hoveredID() == id, "pointer on the row's \(name) button keeps the row hovered", hoveredID() ?? "nil")
        ctx.expect(control(name) != nil, "the \(name) button stays while hovered")
      }
      await E2EInput.hover(to: away, in: w)
      try await ctx.waitUntil("leaving the row ends the hover", timeout: 2) { hoveredID() == nil }
      try await ctx.waitUntil("⋯ and ✓ go away with the hover", timeout: 2) { control("options") == nil && control("done") == nil }
    }

    // Found: clicking a page row's ⋯ showed nothing. It opens the page's menu (the right-click one), on
    // screen, until an item is picked. Only a real click failed (a posted one opened it either way): this guards the menu
    // itself; the fix is a pop-up button that opens the menu on the press.
    s.test("sidebar: a page row's ⋯ opens the page's menu", requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Row menu", tree: [("a", []), ("b", [])])
      let id = try ctx.unwrap(ids["b"], "row b")
      try await ctx.env.ensureForeground(w)
      let menus = E2EMenuWatch()
      defer { menus.stop() }
      @MainActor func options() -> NSRect? { E2EViewFrames.frame("tabRow.options.\(id)", in: w) }
      @MainActor func openMenu(nearCorner: Bool = false) async throws -> NSMenu {
        let row = try ctx.unwrap(await ctx.rowFrame(d, id), "row frame")
        await E2EInput.hover(to: NSPoint(x: row.midX, y: row.midY), in: w)
        try await ctx.waitUntil("⋯ shows on the hovered row", timeout: 2) { options() != nil }
        let b = try await ctx.waitUntilSteady("⋯ settled on the hovered row", timeout: 3) { options() }
        // Its whole box takes the click, not only the dots.
        let point = nearCorner ? NSPoint(x: b.minX + 3, y: b.maxY - 4) : NSPoint(x: b.midX, y: b.midY)
        await E2EInput.hover(to: point, in: w)
        try await self.waitViewAtRest(ctx, "⋯ hover settled") { E2EViewFrames.tagged("tabRow.options.\(id)", in: w)?.view }
        ctx.capture(w, "row-options-hovered")
        let opened = menus.opened.count
        await E2EInput.click(at: point, in: w)
        try await ctx.waitUntil("clicking ⋯ opens a menu", timeout: 2) { menus.opened.count > opened }
        return try ctx.unwrap(menus.opened.last, "the ⋯ menu")
      }

      let menu = try await openMenu()
      let closed = menus.closed
      await ctx.sleep(0.8)
      // The menu is a window of its own: the screen's picture has it over the row.
      if let screen = w.screen { ctx.captureScreen(screen, "row-menu-open") }
      ctx.expectEqual(menus.closed, closed, "the menu stays open")
      ctx.expect(options() != nil, "⋯ stays while its menu is open")
      ctx.expect(E2EMenuWatch.hasMenuWindow(), "the menu shows on screen", "\(E2EMenuWatch.menuWindows())")
      let titles = menu.items.map(\.title)
      ctx.log("⋯ menu: \(titles)")
      for title in ["Mark as done", "Pin", "Rename", "Duplicate", "Move to"] {
        ctx.expect(titles.contains(title), "the menu has “\(title)”", "\(titles)")
      }
      ctx.expect(!titles.contains("Co-browsing"), "no Co-browsing: Dew doesn't have it", "\(titles)")
      menu.cancelTracking()
      try await ctx.waitUntil("the menu closes", timeout: 2) { menus.closed > closed }

      // An item picked from it acts on the page.
      let again = try await openMenu()
      let rename = try ctx.unwrap(again.items.firstIndex { $0.title == "Rename" }, "Rename item")
      again.cancelTracking()
      again.performActionForItem(at: rename)
      try await ctx.waitUntil("Rename from ⋯ starts renaming the page", timeout: 2) { app.sidebar.renamingTabID?.uuidString == id }
      app.sidebar.renamingTabID = nil

      // Near the corner of its box, not on the dots: the menu still opens (the whole highlighted box takes the click).
      let corner = try await openMenu(nearCorner: true)
      corner.cancelTracking()

      // Settings for its site: Website settings opens with that site chosen.
      let page = try ctx.unwrap(UUID(uuidString: id).flatMap(app.findTab), "page b")
      let host = try ctx.unwrap(page.url?.host(), "b's site")
      let modals = try ctx.unwrap(app.commandSystem?.env.modals, "the command modals")
      ctx.onCleanup { modals.dismiss() }
      let siteMenu = try await openMenu()
      let settings = try ctx.unwrap(siteMenu.items.firstIndex { $0.title == "Settings for \(host)" }, "Settings for \(host)")
      ctx.expect(siteMenu.items[settings].isEnabled, "Settings for its site can be picked")
      siteMenu.cancelTracking()
      siteMenu.performActionForItem(at: settings)
      try await ctx.waitUntil("Website settings opens on the page's site", timeout: 3) {
        if case .preferencesList(let chosen)? = modals.modal { return chosen == host }
        return false
      }
      try await self.windowAtRest(ctx, "Website settings settled", in: w)
      ctx.capture(w, "website-settings-for-site")
      modals.dismiss()

      // The workspace's menu (its title in the sidebar): Settings for it opens its settings, with no More Settings beside it.
      let ws = try ctx.unwrap(page.workspace, "b's workspace")
      let titleFrame = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceTitle", in: w), "the workspace's title")
      let titlePoint = NSPoint(x: titleFrame.midX, y: titleFrame.midY)
      let settingsTitle = "Settings for \(ws.titleWithIcon())"
      // The real pointer to the title first: the menu opens under it, not under the row clicked before.
      await E2EInput.hover(to: titlePoint, in: w)
      let wsTitles = try ctx.unwrap(await DewAccountSuites.rightClickMenu(ctx, at: titlePoint, in: w, capture: "workspace-menu-open"),
                                    "the workspace's menu")
      ctx.log("workspace menu: \(wsTitles)")
      ctx.expect(wsTitles.first == settingsTitle, "the workspace's menu starts with “\(settingsTitle)”", "\(wsTitles)")
      ctx.expect(!wsTitles.contains("More Settings"), "no More Settings beside it", "\(wsTitles)")
      let wsMenu = try ctx.unwrap(UISuites.contextMenu(at: titlePoint, in: w), "the workspace's menu, to pick from")
      let wsSettings = try ctx.unwrap(wsMenu.items.firstIndex { $0.title == settingsTitle }, settingsTitle)
      ctx.expect(wsMenu.items[wsSettings].isEnabled, "Settings for the workspace can be picked")
      ctx.onCleanup { ws.liveState.editingAttribute = nil }
      wsMenu.performActionForItem(at: wsSettings)
      // Its settings open in a popover beside the title: a window of its own, so the shot is of the screen.
      @MainActor func settingsPopover() -> NSWindow? {
        NSApp.windows.first { $0 !== w && $0.isVisible && E2EViewFrames.frame("workspaceSettings.name", in: $0) != nil }
      }
      try await ctx.waitUntil("Settings for the workspace opens its settings", timeout: 3) {
        ws.liveState.editingAttribute == .settings && settingsPopover() != nil
      }
      try await self.waitViewAtRest(ctx, "workspace settings popover settled") { settingsPopover()?.contentView }
      if let screen = w.screen { ctx.captureScreen(screen, "workspace-settings-open") }
    }

    // Found: on the shown page's row, hovering ✓ struck the title through while "double-click to rename" had moved
    // it up, so the line ran above the words. The nudge goes while the title is struck, and the title comes back down.
    s.test("sidebar: hovering Mark as done hides the rename nudge, so the line runs through the title",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let t = try await ctx.workspace(d, "Done nudge", tree: [("a", []), ("b", [])])
      await d.e2eSelectTab(id: t["a"])
      @MainActor func row() -> TabRow? {
        var found: TabRow?
        @MainActor func walk(_ view: NSView) {
          if found == nil, let row = view as? TabRow, row.window === w, !row.isPreview, !row.drawOnly,
             row.tab.id.uuidString == t["a"] { found = row }
          for sub in view.subviews where found == nil { walk(sub) }
        }
        if let content = w.contentView { walk(content) }
        return found
      }
      try await ctx.env.ensureForeground(w)
      let r = try ctx.unwrap(await ctx.rowFrame(d, t["a"]), "a's row")
      await E2EInput.hover(to: NSPoint(x: r.midX, y: r.midY), in: w)
      try await ctx.waitUntil("a, the shown page, says double-click to rename", timeout: 3) {
        row()?.testState.activeInList == true && row()?.testState.nudge == true
      }
      var doneFrame: NSRect?
      try await ctx.waitUntil("a's ✓", timeout: 2) {
        doneFrame = E2EViewFrames.frame("tabRow.done.\(t["a"])", in: w)
        return doneFrame != nil
      }
      let done = try ctx.unwrap(doneFrame, "a's ✓")
      await E2EInput.hover(to: NSPoint(x: done.midX, y: done.midY), in: w)
      try await ctx.waitUntil("a's title struck through, without the nudge", timeout: 2) {
        row()?.testState.struck == true && row()?.testState.nudge == false
      }
      ctx.capture(w, "done-hover-no-nudge")
      // Back onto the row: the line goes and the nudge comes back.
      await E2EInput.hover(to: NSPoint(x: r.midX, y: r.midY), in: w)
      try await ctx.waitUntil("a's nudge back, its title not struck", timeout: 2) {
        row()?.testState.struck == false && row()?.testState.nudge == true
      }
    }

    // Found: a page's title stayed struck through, or its ✓ showed, with the pointer elsewhere. Rows kept their own
    // hover and missed "exited" when they moved, were handed another page or were covered under a still pointer; a
    // parent's ✓ preview stayed on its sub-pages. The list now hands the hover to the row under the real pointer.
    s.test("sidebar: the hover follows the rows under a still pointer, and a ✓ preview ends with it",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Still pointer", tree: [("P", ["c"]), ("a", []), ("b", [])])
      @MainActor func page(_ name: String) throws -> BrowserTab {
        try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.findTab), "page \(name)")
      }
      let parent = try page("P"), a = try page("a")
      @MainActor func hoveredID() -> String? { app.currentWorkspace?.liveState.hoveringTab?.id.uuidString }
      try await ctx.env.ensureForeground(w)

      // The parent's ✓ previews its sub-page as done.
      let p = try ctx.unwrap(await ctx.rowFrame(d, t["P"]), "P's row")
      await E2EInput.hover(to: NSPoint(x: p.midX, y: p.midY), in: w)
      try await ctx.waitUntil("P hovered", timeout: 2) { hoveredID() == t["P"] }
      // The ✓ is drawn in the display pass after the hover is set: waited for, not read in the same instant.
      var doneFrame: NSRect?
      try await ctx.waitUntil("P's ✓", timeout: 2) {
        doneFrame = E2EViewFrames.frame("tabRow.done.\(t["P"])", in: w)
        return doneFrame != nil
      }
      let done = try ctx.unwrap(doneFrame, "P's ✓")
      await E2EInput.hover(to: NSPoint(x: done.midX, y: done.midY), in: w)
      try await ctx.waitUntil("P's ✓ strikes its sub-page through", timeout: 2) { parent.liveState.sidebarDonePreview }
      ctx.capture(w, "still-pointer-done-preview")

      // Another workspace's list under the same pointer, then back: the rows' cells are handed other pages.
      _ = try await ctx.workspace(d, "Still pointer away", tree: [("x", []), ("y", [])])
      try await ctx.waitUntil("P's preview and hover end with its row", timeout: 2) {
        !parent.liveState.sidebarDonePreview && parent.liveState.sidebarHover == .none
      }
      await d.e2eSelectWorkspace(id: t.ws)
      try await ctx.waitUntil("back on P's workspace", timeout: 3) { d.e2eCurrentWorkspaceID() == t.ws }
      // The pointer is still on P's ✓, so its preview may show again: that one is real.
      try await ctx.waitUntil("P's row is under the pointer again", timeout: 2) { hoveredID() == t["P"] }
      ctx.capture(w, "still-pointer-back")

      // A row leaving from under the pointer: the one below slides into its place and gets the hover.
      let r = try ctx.unwrap(await ctx.rowFrame(d, t["a"]), "a's row")
      let point = NSPoint(x: r.midX, y: r.midY)
      await E2EInput.hover(to: point, in: w)
      try await ctx.waitUntil("a hovered", timeout: 2) { hoveredID() == t["a"] }
      ctx.expect(!parent.liveState.sidebarDonePreview, "P's preview ends with its hover")
      app.actions.removeTab(a)
      var under: String?
      try await ctx.waitUntil("the row now under the pointer is hovered", timeout: 2) {
        guard let id = hoveredID(), id != t["a"], let f = await ctx.rowFrame(d, id), f.contains(point) else { return false }
        under = id
        return true
      }
      let next = try ctx.unwrap(under, "the row under the pointer")
      ctx.expectEqual(a.liveState.sidebarHover, .none, "the page marked done isn't hovered")
      try await ctx.waitUntil("only that row shows ✓", timeout: 2) {
        t.order.filter { $0 != t["a"] }.allSatisfy { (E2EViewFrames.frame("tabRow.done.\($0)", in: w) != nil) == ($0 == next) }
      }

      // A modal over the list: no row is hovered under it; closing it gives the hover back.
      app.actions.confirmClearWorkspace(try ctx.unwrap(app.currentWorkspace, "workspace"))
      try await ctx.waitUntil("no row hovered under the modal", timeout: 2) { hoveredID() == nil }
      app.cards.topList.dismiss()
      try await ctx.waitUntil("the row hovered again once the modal is gone", timeout: 3) { hoveredID() == next }
      // Settings too (a command modal, in its own layer): no row hovered under it; closed, the hover is back.
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      env.modals.present(.accountPreferences(.general))
      ctx.onCleanup { env.modals.dismiss() }
      try await ctx.waitUntil("no row hovered under Settings", timeout: 2) { hoveredID() == nil }
      env.modals.dismiss()
      try await ctx.waitUntil("the row hovered again once Settings is gone", timeout: 3) { hoveredID() == next }
      let samples = SidebarCellCounters.hoverSamples
      ctx.log("row hover: \(samples) pointer samples, \(SidebarCellCounters.hoverMs / Double(max(1, samples))) ms each")
    }

    s.test("sidebar: Dew's diagonal pin speaks as the system's pin to VoiceOver (command bar rows, alerts, toasts)") { ctx in
      // Dew's own symbols aren't the system's, so asking the system alone named them by their raw name ("dew.pin.fill").
      for (name, system) in [("dew.pin", "pin"), ("dew.pin.fill", "pin.fill"), ("dew.pin.slash", "pin.slash"), ("dew.pin.slash.fill", "pin.slash.fill")] {
        let spoken = SymbolImages.spokenName(name), expected = SymbolImages.spokenName(system)
        ctx.expect(spoken.isSymbol, "\(name) is a symbol, not text")
        ctx.expectEqual(spoken.name, expected.name, "\(name) speaks as \(system)")
      }
      // The element a command bar row (Pin page) or an alert gives its icon: an image named as the system's pin.
      let parent = NSView(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
      let element = try ctx.unwrap(AccessibilityFixes.iconElement(.symbol("dew.pin.fill"), parent: parent, frame: parent.bounds, reuse: nil),
                                   "Pin page's icon element")
      ctx.expectEqual(element.accessibilityRole(), .image, "an image, not the symbol's name as text")
      ctx.expectEqual(element.accessibilityLabel(), SymbolImages.spokenName("pin.fill").name, "named as the system's pin")
    }

    s.test("sidebar: lock button toggles from every edge of its rectangle", requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let ids = try await ctx.workspace(d, "Lock hit area", tree: [("a", []), ("b", [])])
      let id = try ctx.unwrap(ids["b"], "row b")
      let activeID = d.e2eActiveTabID()
      try await ctx.env.ensureForeground(w)
      @MainActor func buttonFrame() -> NSRect? { E2EViewFrames.frame("tabRow.lock.\(id)", in: w) }
      for (edge, x, y) in [("left", 0.05, 0.5), ("right", 0.95, 0.5), ("top", 0.5, 0.95), ("bottom", 0.5, 0.05)] {
        // Locking moves the row and removes its Done button; reacquire its geometry for each click.
        for pinned in [true, false] {
          let row = try ctx.unwrap(await ctx.rowFrame(d, id), "row frame")
          await E2EInput.hover(to: NSPoint(x: row.midX, y: row.midY), in: w)
          try await ctx.waitUntil("lock button visible", timeout: 2) { buttonFrame() != nil }
          let frame = try await ctx.waitUntilSteady("lock button settled", timeout: 3) { buttonFrame() }
          let point = NSPoint(x: frame.minX + frame.width * x, y: frame.minY + frame.height * y)
          await E2EInput.hover(to: point, in: w)
          await ctx.sleep(0.35)   // the icon's hover flip must not shrink the target
          await E2EInput.click(at: point, in: w)
          try await ctx.waitUntil("\(edge) edge sets locked=\(pinned)", timeout: 2) { ctx.tab(d, id)?.isPinned == pinned }
          ctx.expectEqual(d.e2eActiveTabID(), activeID, "the lock click does not select the page row")
        }
      }
      ctx.capture(w, "lock-button-edges")
      ctx.checkTree(d, "after toggling the lock at every edge")
    }

    // A pinned page's ✓ or its menu's Mark as done marks it done at once, without "It's pinned"; Undo brings
    // it back pinned.
    s.test("sidebar: a pinned row's ✓ and its menu's Mark as done mark it done without asking", requires: [.shellDriver, .foreground, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Pinned done", tree: [("a", []), ("b", []), ("c", [])])
      let a = try ctx.unwrap(UUID(uuidString: ids["a"]).flatMap(app.findTab), "page a")
      let b = try ctx.unwrap(UUID(uuidString: ids["b"]).flatMap(app.findTab), "page b")
      app.actions.pinTabs([a, b], pinned: true)
      try await ctx.env.ensureForeground(w)

      // The rows settle in the Pinned section first (pinning moves them and draws the hairline).
      try await ctx.waitUntil("a and b in the Pinned section", timeout: 3) { PinnedSection.contains(a) && PinnedSection.contains(b) }
      try await ctx.waitUntilSteady("a and b settled in the Pinned section", timeout: 3) {
        [d.e2eSidebarRowFrame(tabID: ids["a"]), d.e2eSidebarRowFrame(tabID: ids["b"])]
      }

      // The ✓ on a hovered pinned row.
      var doneFrame: NSRect?
      for attempt in 0..<3 where doneFrame == nil {
        let row = try ctx.unwrap(await ctx.rowFrame(d, ids["a"]), "a's row")
        await E2EInput.hover(to: NSPoint(x: row.midX, y: row.midY), in: w)
        _ = await ctx.poll(timeout: 2) {
          doneFrame = E2EViewFrames.frame("tabRow.done.\(ids["a"])", in: w)
          return doneFrame != nil
        }
        if doneFrame == nil {
          ctx.log("attempt \(attempt): row \(row), a's hover \(a.liveState.sidebarHover), its pin shown "
                  + "\(E2EViewFrames.frame("tabRow.lock.\(ids["a"])", in: w) != nil), ⋯ shown \(E2EViewFrames.frame("tabRow.options.\(ids["a"])", in: w) != nil)")
          ctx.capture(w, "pinned-row-no-done-\(attempt)")
        }
      }
      try ctx.require(doneFrame != nil, "a pinned row shows its ✓")
      // ✓ just left of the pin, the pin keeping its place at the row's end as ✓ and ⋯ come in.
      @MainActor func frame(_ part: String, _ name: String = "a") -> NSRect? { E2EViewFrames.frame("tabRow.\(part).\(ids[name])", in: w) }
      let pinAtFirst = try ctx.unwrap(frame("lock"), "a's pin with its ✓")
      // The hover animations, and ⋯ 0.3 s into the hover: ⋯ shown, and ✓, the pin and ⋯ where they were a poll ago.
      try await ctx.waitUntilSteady("a's ⋯ shown and its actions still", timeout: 3) {
        let parts = [frame("done"), frame("lock"), frame("options")]
        return parts[2] != nil ? parts : nil
      }
      let done = try ctx.unwrap(frame("done") ?? doneFrame, "a's ✓")
      let pin = try ctx.unwrap(frame("lock"), "a's pin")
      let more = try ctx.unwrap(frame("options"), "a's ⋯")
      func near(_ x: CGFloat, _ y: CGFloat) -> Bool { abs(x - y) <= 0.5 }
      ctx.log("⋯ \(more), ✓ \(done), pin \(pin) (pin at first \(pinAtFirst))")
      ctx.expect(near(done.maxX, pin.minX) && near(done.midY, pin.midY) && near(done.height, pin.height),
                 "✓ just left of the pin, on its line", "✓ \(done), pin \(pin)")
      ctx.expect(near(more.maxX, done.minX) && near(more.midY, done.midY), "⋯ just left of ✓, on its line", "⋯ \(more), ✓ \(done)")
      func same(_ a: NSRect?, _ b: NSRect) -> Bool { a.map { near($0.minX, b.minX) && near($0.maxX, b.maxX) && near($0.midY, b.midY) } == true }
      ctx.expect(same(pin, pinAtFirst), "the pin stays put as ⋯ comes in", "\(pinAtFirst) → \(pin)")
      await E2EInput.hover(to: NSPoint(x: done.midX, y: done.midY), in: w)
      ctx.capture(w, "pinned-row-done-hovered")
      ctx.expect(same(frame("lock"), pin), "the pin stays put with the pointer on ✓", "\(pin) → \(frame("lock").map { "\($0)" } ?? "gone")")
      // The pin where an unpinned row's ✓ is: at the row's end.
      let cRow = try ctx.unwrap(await ctx.rowFrame(d, ids["c"]), "c's row")
      await E2EInput.hover(to: NSPoint(x: cRow.midX, y: cRow.midY), in: w)
      try await ctx.waitUntil("c's ✓", timeout: 2) { frame("done", "c") != nil }
      let cDone = try await ctx.waitUntilSteady("c's ✓ settled", timeout: 3) { frame("done", "c") }
      ctx.expect(near(cDone.maxX, pin.maxX) && near(cDone.width, pin.width), "a pinned row's pin in the column of an unpinned row's ✓",
                 "c's ✓ \(cDone), a's pin \(pin)")
      ctx.capture(w, "unpinned-row-hovered")
      await E2EInput.hover(to: NSPoint(x: done.midX, y: done.midY), in: w)
      try await ctx.waitUntil("a's ✓ again", timeout: 2) { frame("done").map { near($0.minX, done.minX) } == true }
      await E2EInput.click(at: NSPoint(x: done.midX, y: done.midY), in: w)
      try await ctx.waitUntil("✓ marks the pinned page done", timeout: 2) { a.liveState.pendingDeletion }
      await ctx.sleep(0.3)
      ctx.expect(app.modals.current == nil, "no \"It's pinned\"", "\(app.modals.current.map(\.id) ?? "")")
      ctx.capture(w, "pinned-row-done-clicked")
      app.undo()
      try await ctx.waitUntil("Undo brings it back", timeout: 2) { !a.liveState.pendingDeletion && a.workspace != nil }
      ctx.expect(a.pinned, "back pinned")

      // Mark as done from its menu.
      let item = try ctx.unwrap(TabRowMenu.items(for: b, app: app).first { $0.title == "Mark as done" }, "Mark as done item")
      if case .action(let action) = item.kind { action() }
      try await ctx.waitUntil("the menu's Mark as done marks the pinned page done", timeout: 2) { b.liveState.pendingDeletion }
      await ctx.sleep(0.3)
      ctx.expect(app.modals.current == nil, "no \"It's pinned\" from the menu", "\(app.modals.current.map(\.id) ?? "")")

      // Pinned where the row stays (no Pinned section): its pin and ✓ keep their places under the pointer, ✓ not slid
      // under it to be clicked next; the pinned order (✓, then the pin) once the pointer comes again.
      let sectionBefore = app.preferences.pinnedSectionForTests
      ctx.onCleanup {
        app.preferences.pinnedSectionForTests = sectionBefore
        await E2EInput.settle(0.3)
      }
      app.preferences.pinnedSectionForTests = false
      let cRow2 = try await ctx.waitUntilSteady("c's row settled, no Pinned section", timeout: 3) { d.e2eSidebarRowFrame(tabID: ids["c"]) }
      let c = try ctx.unwrap(UUID(uuidString: ids["c"]).flatMap(app.findTab), "page c")
      await E2EInput.hover(to: NSPoint(x: cRow2.midX, y: cRow2.midY), in: w)
      try await ctx.waitUntil("c's pin and ✓", timeout: 2) { frame("lock", "c") != nil && frame("done", "c") != nil }
      try await ctx.waitUntilSteady("c's pin and ✓ settled", timeout: 3) { [frame("lock", "c"), frame("done", "c")] }
      let cPin = try ctx.unwrap(frame("lock", "c"), "c's pin"), cCheck = try ctx.unwrap(frame("done", "c"), "c's ✓")
      ctx.expect(near(cPin.maxX, cCheck.minX), "an unpinned row: the pin, then ✓", "pin \(cPin), ✓ \(cCheck)")
      await E2EInput.hover(to: NSPoint(x: cPin.midX, y: cPin.midY), in: w)
      await E2EInput.click(at: NSPoint(x: cPin.midX, y: cPin.midY), in: w)
      try await ctx.waitUntil("c pinned", timeout: 2) { c.pinned }
      try await ctx.waitUntilSteady("c's pin and ✓ settled after pinning", timeout: 3) { [frame("lock", "c"), frame("done", "c")] }
      ctx.expect(same(frame("lock", "c"), cPin) && same(frame("done", "c"), cCheck), "the pin and ✓ stay put under the pointer",
                 "pin \(cPin) → \(frame("lock", "c").map { "\($0)" } ?? "gone"), ✓ \(cCheck) → \(frame("done", "c").map { "\($0)" } ?? "gone")")
      ctx.capture(w, "classic-pinned-under-pointer")
      await E2EInput.hover(to: NSPoint(x: cRow2.maxX + 300, y: cRow2.midY), in: w)
      try await ctx.waitUntil("c's ✓ gone with the pointer", timeout: 2) { frame("done", "c") == nil }
      await E2EInput.hover(to: NSPoint(x: cRow2.midX, y: cRow2.midY), in: w)
      try await ctx.waitUntil("c's ✓ again", timeout: 2) { frame("done", "c") != nil }
      try await ctx.waitUntilSteady("c's pinned pin and ✓ settled", timeout: 3) { [frame("lock", "c"), frame("done", "c")] }
      let cPin2 = try ctx.unwrap(frame("lock", "c"), "c's pin, pinned"), cCheck2 = try ctx.unwrap(frame("done", "c"), "c's ✓, pinned")
      ctx.expect(near(cCheck2.maxX, cPin2.minX) && near(cPin2.maxX, cCheck.maxX), "pinned: ✓, then the pin at the row's end",
                 "✓ \(cCheck2), pin \(cPin2)")
      ctx.capture(w, "classic-pinned-hovered-again")
      // Unpinned at once as the pointer comes (before ⋯, 0.3 s in): the pin stays, drawn unpinned, and ✓ where it was.
      await E2EInput.hover(to: NSPoint(x: cRow2.maxX + 300, y: cRow2.midY), in: w)
      try await ctx.waitUntil("c's ✓ gone with the pointer, again", timeout: 2) { frame("done", "c") == nil }
      await E2EInput.hover(to: NSPoint(x: cPin2.midX, y: cPin2.midY), in: w)
      try await ctx.waitUntil("c's pin and ✓, pinned", timeout: 2) { frame("lock", "c") != nil && frame("done", "c") != nil }
      await E2EInput.click(at: NSPoint(x: cPin2.midX, y: cPin2.midY), in: w)
      try await ctx.waitUntil("c unpinned", timeout: 2) { !c.pinned }
      try await ctx.waitUntilSteady("c's pin and ✓ settled after unpinning", timeout: 3) { [frame("lock", "c"), frame("done", "c")] }
      ctx.expect(same(frame("lock", "c"), cPin2) && same(frame("done", "c"), cCheck2), "unpinned at once: the pin and ✓ stay put under the pointer",
                 "pin \(cPin2) → \(frame("lock", "c").map { "\($0)" } ?? "gone"), ✓ \(cCheck2) → \(frame("done", "c").map { "\($0)" } ?? "gone")")
      ctx.capture(w, "classic-unpinned-under-pointer")
      ctx.checkTree(d, "after marking pinned pages done")
    }

    // Found (with the old Auto-order pinned pages setting): unlocking a subpage whose siblings were all pinned sent
    // it to the end of the list, where it showed as a subpage of the last page. With the Pinned section a
    // subpage of a pinned page keeps its place whatever its own lock: it stays under its page, above the hairline.
    s.test("sidebar: an unlocked subpage stays under its locked page", requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Unlock subpage", tree: [("A", ["a1", "a2"]), ("B", []), ("C", [])])
      for name in ["A", "a1", "a2"] {
        let tab = try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.findTab), "tab \(name)")
        app.actions.togglePin(tab, notify: false)
      }
      let family = [t["A"], t["a1"], t["a2"]]
      let others = ctx.order(d, t.ws).filter { !family.contains($0) }
      ctx.expectEqual(ctx.order(d, t.ws), family + others, "locked A, a1, a2 come first")
      let id = t["a1"]
      try await ctx.env.ensureForeground(w)
      @MainActor func buttonFrame() -> NSRect? { E2EViewFrames.frame("tabRow.lock.\(id)", in: w) }
      // The family goes above the line as it's pinned: a1's row is read once it's where it stays. Above the line a
      // lock shows only with the pointer on its row, so a place read too early loses the hover, and the lock with it.
      let row = try await ctx.waitUntilSteady("a1's row is where it stays", timeout: 3) { d.e2eSidebarRowFrame(tabID: id) }
      await E2EInput.hover(to: NSPoint(x: row.midX, y: row.midY), in: w)
      try await ctx.waitUntil("a1's lock button visible", timeout: 2) { buttonFrame() != nil }
      let frame = try await ctx.waitUntilSteady("a1's lock button settled", timeout: 3) { buttonFrame() }
      await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
      try await ctx.waitUntil("a1 unlocked", timeout: 2) { ctx.tab(d, id)?.isPinned == false }
      ctx.expectEqual(ctx.order(d, t.ws), family + others, "a1 stays where it was, not at the end")
      ctx.expectEqual(ctx.tab(d, id)?.parentID, t["A"], "a1 is still A's subpage")
      try await ctx.waitUntilSteady("a1's row settled after unlocking", timeout: 3) { d.e2eSidebarRowFrame(tabID: id) }
      ctx.capture(w, "unlocked-subpage")
      ctx.checkTree(d, "after unlocking the subpage")
    }

    // Found: a rename opened with the page title already filled in (and selected). A rename starts from the page's
    // custom title — empty when it has none, the title showing as the placeholder. The context-menu path never reset
    // the field, and recycled table cells kept the previous page's text.
    s.test("sidebar: renaming a page without a custom title starts empty, its title as the placeholder",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ids = try await ctx.workspace(d, "Rename", tree: [("a", []), ("b", [])])
      let b = try ctx.unwrap(UUID(uuidString: ids["b"]), "row b")
      @MainActor func renameField(in view: NSView) -> SidebarNSTextField? {
        if let field = view as? SidebarNSTextField { return field }
        for sub in view.subviews { if let found = renameField(in: sub) { return found } }
        return nil
      }
      app.sidebar.renamingTabID = b   // the context menu's "Rename"
      defer { app.sidebar.renamingTabID = nil }
      try await ctx.waitUntil("rename field shown", timeout: 3) { w.contentView.flatMap(renameField) != nil }
      let field = try ctx.unwrap(w.contentView.flatMap(renameField), "rename field")
      ctx.expectEqual(field.stringValue, "", "no text filled in")
      // The page's title, else its URL (a page whose title is still empty — loading, no <title> — showed an empty one).
      let tab = try ctx.unwrap(app.library.tab(withID: b), "page b")
      ctx.expect(!(field.placeholderString ?? "").isEmpty, "the page title shows as the placeholder", field.placeholderString ?? "nil")
      try await ctx.waitUntil("the placeholder is the page's title, else its URL", timeout: 2) {
        field.placeholderString == tab.renamePlaceholder
      }
      try await ctx.waitUntil("rename owns the active editor", timeout: 3) {
        field.currentEditor() != nil && w.firstResponder === field.currentEditor()
      }
      let editor = try ctx.unwrap(field.currentEditor() as? NSTextView, "rename editor")
      ctx.expect(!field.drawsBackground && field.backgroundColor?.alphaComponent == 0,
                 "the rename field blends into the row")
      ctx.expect(!editor.drawsBackground && editor.backgroundColor.alphaComponent == 0,
                 "the active editor has no opaque rectangle")
      await E2EInput.type("Blended rename", in: w)
      try await ctx.waitUntil("typing reaches the rename field", timeout: 2) { field.stringValue == "Blended rename" }
      ctx.capture(w, "rename-blended-typing")
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("Return saves the rename", timeout: 2) {
        tab.overriddenTitle == "Blended rename" && app.sidebar.renamingTabID == nil
      }
      app.sidebar.renamingTabID = b
      try await ctx.waitUntil("rename reopens with an editor", timeout: 3) {
        w.contentView.flatMap(renameField)?.currentEditor() != nil
      }
      await E2EInput.type("Do not save", in: w)
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Escape closes rename", timeout: 2) { app.sidebar.renamingTabID == nil }
      ctx.expectEqual(tab.overriddenTitle, "Blended rename", "Escape keeps the saved title")

      // A click elsewhere keeps what was typed, as Return does.
      app.sidebar.renamingTabID = b
      try await ctx.waitUntil("rename reopens for a click away", timeout: 3) {
        w.contentView.flatMap(renameField)?.currentEditor() != nil
      }
      await E2EInput.press("a", modifiers: .command, in: w)
      await E2EInput.type("Clicked away", in: w)
      try await ctx.waitUntil("typing reaches the field", timeout: 2) { w.contentView.flatMap(renameField)?.stringValue == "Clicked away" }
      try await ctx.clickRow(d, w, ids["a"])
      try await ctx.waitUntil("a click away ends rename and keeps the name", timeout: 3) {
        app.sidebar.renamingTabID == nil && tab.overriddenTitle == "Clicked away"
      }
    }

    // Speed: hovering Clean up (Clear) strikes through the pages it would close, and only those
    // rows read the hover (`TabRow.struckByCleanUp`): the pinned rows above the line don't redraw on each hover in and
    // out. Counts the row views laid out per hover change (`SidebarCellCounters.distinct`). With
    // `DEW_CLEANUP_HOVER_ALL_ROWS=1` every row reads it as before: the counts are logged, not checked.
    s.test("sidebar: hovering Clean up redraws only the rows it would clear", requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let names = ["a", "b", "c", "d", "e", "f", "g", "h"]
      let t = try await ctx.workspace(d, "Clear hover", tree: names.map { ($0, []) })
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: t.ws) }
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      // Six pinned (above the line), two left for Clear.
      for name in names.prefix(6) {
        let tab = try ctx.unwrap(UUID(uuidString: t[name]).flatMap { app.library.tab(withID: $0) }, "page \(name)")
        if !tab.pinned { app.actions.togglePin(tab, notify: false) }
      }
      try await ctx.waitUntil("six pages locked above the line", timeout: 3) {
        ws.tabs.filter { $0.pinned }.count >= 6 && PinnedSection.clearTargets(in: ws).count >= 2
      }
      let targets = PinnedSection.clearTargets(in: ws).count
      let rows = ws.tabs.filter { !$0.liveState.pendingDeletion }.count
      // No row hovered: the pointer is over the page, off the sidebar.
      let content = try ctx.unwrap(w.contentView, "content view")
      await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
      try await self.sidebarAtRest(ctx, "sidebar settled", in: w)
      app.sidebar.hoveringCleanUp = false
      ctx.onCleanup {
        app.sidebar.hoveringCleanUp = false
        SidebarCellCounters.distinct = nil
      }
      let oldArm = TabRow.cleanUpHoverAllRows
      var laidOut: [Double] = []
      for round in 0..<3 {
        for on in [true, false] {
          await ctx.sleep(0.3)   // the list settled
          SidebarCellCounters.distinct = []
          app.sidebar.hoveringCleanUp = on
          await ctx.sleep(0.2)   // a few frames: every row the change reached has laid out
          let n = SidebarCellCounters.distinct?.count ?? 0
          SidebarCellCounters.distinct = nil
          laidOut.append(Double(n))
          if on && round == 0 { ctx.capture(w, "clean-up-hovered") }
          ctx.log("Clean up hover \(on ? "in" : "out") \(round): \(n) row views laid out (\(targets) clear targets, \(rows) pages)")
          // The rows Clear closes, and one spare for the line's own row (Tidy and Clear).
          if !oldArm { ctx.expect(n <= targets + 1, "only the rows Clear would close redraw", "\(n) laid out, \(targets) targets") }
        }
      }
      ctx.metric("ui.sidebar.cleanup_hover.rows_laid_out", samples: laidOut, unit: "rows")
      ctx.expect(!app.sidebar.hoveringCleanUp, "the hover ends")
    }

    // Signed in, locking a page asks Dew to name it, and the new title shimmers once (`TabLiveState.dewAgentNameShimmer`).
    // Only that page's row reads the shimmer: as it starts and 1.5 s later as it ends, the other rows don't lay out. They
    // all did while every row read one set of shimmering pages (each name Dew Agent gave laid out the whole workspace twice).
    s.test("sidebar: a name Dew Agent gives a page as it's locked redraws only its row as the shimmer starts and ends",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try await E2EDew.resetMock(ctx)
      _ = try await E2EDew.signIn(ctx, email: "shimmer@example.com", name: "Shimmer")
      let backend = try E2EDew.backend(ctx)
      ctx.onCleanup { if backend.account.isSignedIn { backend.account.logOut() } }
      let names = ["a", "b", "c", "d", "e", "f", "g", "h"]
      let t = try await ctx.workspace(d, "Name shimmer", tree: names.map { ($0, []) })
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: t.ws) }
      let pages = try names.map { name in try ctx.unwrap(UUID(uuidString: t[name]).flatMap { app.library.tab(withID: $0) }, "page \(name)") }
      // Five named and settled first, so the one counted after is the only shimmer.
      for page in pages.prefix(5) where !page.pinned { app.actions.togglePin(page, notify: false) }
      try await ctx.waitUntil("Dew Agent names the five locked pages", timeout: 10) { pages.prefix(5).allSatisfy { $0.overriddenTitle != nil } }
      let content = try ctx.unwrap(w.contentView, "content view")
      await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)   // off the sidebar
      await ctx.sleep(2)   // their shimmers over
      ctx.onCleanup { SidebarCellCounters.distinct = nil }

      let page = pages[5]
      SidebarCellCounters.distinct = []
      app.actions.togglePin(page, notify: false)
      try await ctx.waitUntil("Dew Agent names the page", timeout: 5) { page.overriddenTitle != nil }
      let named = ProcessInfo.processInfo.systemUptime
      await ctx.sleep(0.25)   // the shimmer started: every row it reached has laid out
      let atStart = SidebarCellCounters.distinct?.count ?? 0
      ctx.expect(page.liveState.dewAgentNameShimmer, "the named page's title shimmers")
      await ctx.sleep(max(0, named + 1.3 - ProcessInfo.processInfo.systemUptime))
      SidebarCellCounters.distinct = []
      await ctx.sleep(0.5)   // the shimmer ends at 1.5 s
      let atEnd = SidebarCellCounters.distinct?.count ?? 0
      ctx.expect(!page.liveState.dewAgentNameShimmer, "the shimmer ends after 1.5 s")
      SidebarCellCounters.distinct = nil
      ctx.log("rows laid out: \(atStart) as the page was locked, named and its shimmer started, \(atEnd) as the shimmer ended (\(pages.count) pages)")
      ctx.metric("ui.sidebar.dew_agent_name_shimmer.rows_laid_out", samples: [Double(atStart), Double(atEnd)], unit: "rows")
      // The lock itself moves the page above the line (signed out: 3 rows, one spare here); the shimmer adds only its own
      // row, which the lock already laid out.
      ctx.expect(atStart <= 4, "locking and naming lays out only the rows near the page", "\(atStart) laid out")
      ctx.expect(atEnd <= 1, "the shimmer ending lays out only its row", "\(atEnd) laid out")
    }

    // Speed: pointer moves inside a folder's row reuse the row's "nothing covers it" answer
    // for 0.1 s, as page rows do, instead of asking the window server on every move. A window over the row still ends
    // the hover; away again, the hover comes back. `DEW_HOVER_QUERY_EACH=1` asks on every move, as before.
    s.test("sidebar: moves over a folder's row ask the window server once per 0.1 s, not per move; a window over the row still ends its hover",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Folder hover", tree: [("a", []), ("b", []), ("c", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let pages = try t.order.map { id in try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == id }, "page") }
      guard case .folder(let folder)? = app.actions.group(Array(pages[1...])) else { try ctx.fail("a folder") }
      folder.isCollapsed = true
      let rowID = "folderRow.\(folder.id.uuidString)"
      try await ctx.waitUntil("the closed folder's row", timeout: 3) { E2EViewFrames.frame(rowID, in: w) != nil }
      try await ctx.env.ensureForeground(w)
      let aRow = try ctx.unwrap(await ctx.rowFrame(d, t["a"]), "row a")
      await E2EInput.hover(to: NSPoint(x: aRow.midX, y: aRow.midY), in: w)
      try await ctx.waitUntil("page a hovered first", timeout: 2) { app.currentWorkspace?.liveState.hoveringTab?.id.uuidString == t["a"] }
      let row = try ctx.unwrap(E2EViewFrames.frame(rowID, in: w), "the folder's row")
      await E2EInput.hover(to: NSPoint(x: row.minX + row.width * 0.3, y: row.midY), in: w)
      try await ctx.waitUntil("the folder's row hovered", timeout: 2) { app.sidebar.hoveredFolderItemID == folder.id }

      // 1. Thirty moves along the row, ~8 ms apart (as a hand moves, at 120 Hz).
      let moves0 = SidebarCellCounters.hoverMoveSamples, asks0 = SidebarCellCounters.hoverWindowQueries
      let start = CACurrentMediaTime()
      var lost = 0
      for i in 0..<30 {
        await E2EInput.hover(to: NSPoint(x: row.minX + row.width * (0.3 + 0.01 * Double(i)), y: row.midY), in: w)
        await ctx.sleep(0.008)
        if app.sidebar.hoveredFolderItemID != folder.id { lost += 1 }
      }
      let seconds = CACurrentMediaTime() - start
      let moves = SidebarCellCounters.hoverMoveSamples - moves0, asks = SidebarCellCounters.hoverWindowQueries - asks0
      ctx.log("folder row: \(moves) move samples, \(asks) window-server asks in \(String(format: "%.2f", seconds)) s"
              + (SidebarDragFixes.hoverQueriesEachMove ? " (DEW_HOVER_QUERY_EACH: one per move)" : ""))
      ctx.expectEqual(lost, 0, "the folder's row stays hovered while the pointer moves along it")
      ctx.expect(moves >= 20, "the moves reached the list", "\(moves) samples")
      if SidebarDragFixes.hoverQueriesEachMove {
        ctx.expect(asks >= moves, "with the switch on, one ask per move", "\(asks) asks, \(moves) moves")
      } else {
        // One for each 0.1 s recheck (and the first move's full sample); twice that is slack for a late timer.
        let allowed = 2 * (Int(seconds / 0.1) + 1)
        ctx.expect(asks <= allowed, "at most one ask per 0.1 s, not one per move", "\(asks) asks, \(moves) moves, allowed \(allowed)")
      }

      // 2. A window over the row: moves inside the row end its hover by the next recheck.
      let cover = NSWindow(contentRect: w.convertToScreen(row.insetBy(dx: -4, dy: -4)), styleMask: .borderless, backing: .buffered, defer: false)
      cover.isReleasedWhenClosed = false
      cover.backgroundColor = .gray
      cover.level = .floating
      cover.orderFront(nil)
      ctx.onCleanup { cover.orderOut(nil) }
      for i in 0..<4 {
        await E2EInput.hover(to: NSPoint(x: row.minX + row.width * (0.5 + 0.02 * Double(i)), y: row.midY), in: w)
        await ctx.sleep(0.008)
      }
      try await ctx.waitUntil("a window over the row ends its hover", timeout: 0.5) { app.sidebar.hoveredFolderItemID == nil }

      // 3. Gone again: the next move hovers the row again.
      cover.orderOut(nil)
      await E2EInput.hover(to: NSPoint(x: row.minX + row.width * 0.4, y: row.midY), in: w)
      try await ctx.waitUntil("the row hovered again once the window is gone", timeout: 2) { app.sidebar.hoveredFolderItemID == folder.id }

      // 4. Page rows are unchanged: onto page a, hovered; the folder's row isn't.
      await E2EInput.hover(to: NSPoint(x: aRow.midX, y: aRow.midY), in: w)
      try await ctx.waitUntil("page a hovered again", timeout: 2) {
        app.currentWorkspace?.liveState.hoveringTab?.id.uuidString == t["a"] && app.sidebar.hoveredFolderItemID == nil
      }
    }

    /// Where a posted hover at `point` (window coordinates) goes: the window the background pointer takes for it, what the
    /// window's frame view hit-tests there, and every view whose tracking area holds the point (topmost last).
    @MainActor func pointerDiagnosis(_ w: NSWindow, _ point: NSPoint) -> String {
      let screen = w.convertPoint(toScreen: point)
      let number = E2EVirtualPointer.windowNumber(at: screen, below: 0)
      let target = NSApp.window(withWindowNumber: number)
      let root = w.contentView?.superview ?? w.contentView
      let hit = root.flatMap { $0.hitTest($0.superview?.convert(point, from: nil) ?? point) }
      var areas: [String] = []
      func walk(_ v: NSView) {
        guard !v.isHidden else { return }
        for area in v.trackingAreas where area.owner != nil {
          let rect = area.options.contains(.inVisibleRect) ? v.visibleRect : area.rect
          if v.convert(rect, to: nil).contains(point) { areas.append("\(type(of: v))[\(area.options.rawValue)]") }
        }
        v.subviews.forEach(walk)
      }
      if let root { walk(root) }
      let own = hit.map { v in
        "hit's visible rect \(NSStringFromRect(v.visibleRect)), frame in window \(NSStringFromRect(v.convert(v.bounds, to: nil))), its areas: "
          + v.trackingAreas.map { "\(NSStringFromRect($0.rect)) opts \($0.options.rawValue) owner \($0.owner.map { "\(type(of: $0))" } ?? "nil")" }
            .joined(separator: "; ")
      } ?? ""
      return "pointer window \(target.map { "\(type(of: $0)) #\($0.windowNumber)" } ?? "none") (main #\(w.windowNumber)), "
        + "hit \(hit.map { "\(type(of: $0))" } ?? "none"), \(own), areas \(areas.joined(separator: ", "))"
    }

    // The sidebar's resize divider: the split handle's pill, centered in the 8 pt hit area at the pointer's height and
    // kept inside it, neutral on hover, accent while dragging and still under the pointer; the drag still resizes.
    @MainActor func dividerShell(_ ctx: E2EContext) async throws -> (NSWindow, AppState, NSRect) {
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      _ = try await ctx.workspace(d, "Divider", tree: [("a", [])])
      try await ctx.env.ensureForeground(w)
      let sidebarLayout = E2ESidebarLayout(app.layout)
      ctx.onCleanup { sidebarLayout.restore(app.layout) }
      let scheme = app.preferences.colorScheme
      ctx.onCleanup {
        app.preferences.colorScheme = scheme
        app.updatePalette()
      }
      app.layout.leftPanelFloatingEnabled = false
      app.layout.showLeftPanel = true
      app.layout.leftPanelWidth = Metrics.sidebarDefaultWidth
      try await ctx.waitUntil("the docked sidebar's divider is on screen", timeout: 3) {
        E2EViewFrames.frame("sidebar.divider", in: w).map { $0.height > 200 } == true
      }
      let divider = try ctx.unwrap(E2EViewFrames.frame("sidebar.divider", in: w), "divider")
      ctx.log("divider \(divider)")
      return (w, app, divider)
    }

    // Hover reaches it in background mode (`E2EVirtualPointer`).
    s.test("sidebar divider: hovering shows a pill under the pointer, on the sidebar's side of the divider and kept inside it",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (w, app, divider) = try await dividerShell(ctx)
      @MainActor func pill() -> NSRect? { E2EViewFrames.frame("sidebar.dividerPill", in: w) }
      let content = try ctx.unwrap(w.contentView, "content view")
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.preferences.colorScheme = scheme
        app.updatePalette()
        try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
        for (label, y) in [("high", divider.maxY - divider.height * 0.3), ("low", divider.minY + divider.height * 0.3),
                           ("bottom edge", divider.minY + 2)] {
          await E2EInput.hover(to: NSPoint(x: divider.midX, y: y), in: w)
          _ = await ctx.poll(timeout: 2) { pill() != nil }
          if pill() != nil {
            _ = await ctx.poll(timeout: 2) {
              guard let v = E2EViewFrames.tagged("sidebar.dividerPill", in: w)?.view else { return false }
              return Self.layersAtRest(in: v) && (v.layer.map { ($0.presentation()?.opacity ?? $0.opacity) >= 0.99 } ?? true)
            }
          }
          ctx.capture(w, "divider-hover-\(label)-\(scheme.rawValue)")
          guard let pill = pill() else {
            ctx.expect(false, "hovering the divider (\(label), \(scheme.rawValue)) shows the pill")
            ctx.log("no pill: \(pointerDiagnosis(w, NSPoint(x: divider.midX, y: y)))")
            continue
          }
          ctx.log("\(label), \(scheme.rawValue): pointer y \(y), pill \(pill)")
          ctx.expect(abs(pill.maxX - divider.midX) < 0.5 && abs(pill.width - 6) < 0.5, "the pill is 6 pt wide, its right edge on the page card's edge", "\(pill)")
          if label == "bottom edge" {
            ctx.expect(pill.minY >= divider.minY - 0.5, "the pill stays inside the divider at its bottom edge", "\(pill) in \(divider)")
          } else {
            ctx.expect(abs(pill.midY - y) < 1, "the pill is centered on the pointer (\(label))", "pill \(pill.midY), pointer \(y)")
          }
        }
        await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
        try await ctx.waitUntil("leaving the divider hides the pill (\(scheme.rawValue))", timeout: 2) { pill() == nil }
      }
      // The sidebar on the right: its divider is in the column's own gap, and the pill stays in it, off the page.
      let placement = app.sidebarPlacement
      ctx.onCleanup { app.sidebarPlacement = placement }
      app.sidebarPlacement = .right
      try await ctx.waitUntil("the right column's divider", timeout: 3) {
        E2EViewFrames.frame("sidebar.divider", in: w).map { $0.minX > content.bounds.midX } ?? false
      }
      let right = try await ctx.waitUntilSteady("the right divider settled", timeout: 3) {
        E2EViewFrames.frame("sidebar.divider", in: w)
      }
      let y = right.maxY - right.height * 0.3
      await E2EInput.hover(to: NSPoint(x: right.midX, y: y), in: w)
      _ = await ctx.poll(timeout: 2) { pill() != nil }
      if pill() != nil {
        _ = await ctx.poll(timeout: 2) {
          guard let v = E2EViewFrames.tagged("sidebar.dividerPill", in: w)?.view else { return false }
          return Self.layersAtRest(in: v) && (v.layer.map { ($0.presentation()?.opacity ?? $0.opacity) >= 0.99 } ?? true)
        }
      }
      ctx.capture(w, "divider-hover-right")
      let rightPill = try ctx.unwrap(pill(), "hovering the right divider shows the pill")
      ctx.expect(rightPill.minX >= right.minX - 0.5 && rightPill.maxX <= right.maxX + 0.5 && abs(rightPill.width - 6) < 0.5,
                 "on the right, the 6 pt pill stays in the column's gap", "pill \(rightPill), divider \(right)")
      ctx.expect(abs(rightPill.midY - y) < 1, "centered on the pointer", "pill \(rightPill.midY), pointer \(y)")

      // Hidden with the pointer on it (the sidebar closed), the pointer gone meanwhile: the sidebar back, its divider
      // shows no pill until the pointer comes.
      let shown = app.layout.showLeftPanel, floating = app.layout.leftPanelFloatingEnabled
      ctx.onCleanup { app.setLeftPanel(showing: shown, floating: floating) }
      app.setLeftPanel(showing: false, floating: false)
      try await ctx.waitUntil("the sidebar closed, its divider hidden", timeout: 3) { E2EViewFrames.frame("sidebar.divider", in: w) == nil }
      await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: content.bounds.midY), in: w)
      await ctx.sleep(0.3)
      app.setLeftPanel(showing: true, floating: false)
      try await ctx.waitUntil("the sidebar back, its divider", timeout: 3) { E2EViewFrames.frame("sidebar.divider", in: w) != nil }
      await ctx.sleep(0.5)
      ctx.expect(pill() == nil, "hidden while hovered: the pill doesn't come back with the sidebar")
    }

    // A drag needs the window in front: the root view takes no first mouse, so in an inactive window the press only
    // brings it forward (as for a person).
    s.test("sidebar divider: dragging turns the pill accent under the pointer, and resizes the sidebar",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (w, app, _) = try await dividerShell(ctx)
      @MainActor func dragging() -> NSRect? { E2EViewFrames.frame("sidebar.dividerPill.dragging", in: w) }
      // Narrower in the light theme (315 → 255), back wider in the dark one: the widest is 350.
      for (scheme, dx) in [(ColorSchemeSetting.light, CGFloat(-60)), (.dark, 60)] {
        app.preferences.colorScheme = scheme
        app.updatePalette()
        try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
        let divider = try ctx.unwrap(E2EViewFrames.frame("sidebar.divider", in: w), "divider")
        // Pressed on the sidebar's side of the hit area, clear of the page card's edge.
        let start = NSPoint(x: divider.minX + 2, y: divider.midY)
        let end = NSPoint(x: start.x + dx, y: start.y + 40)
        await E2EInput.hover(to: start, in: w)
        let before = app.layout.leftPanelWidth
        let seen = Seen()
        await E2EInput.drag(from: start, to: end, in: w, duration: 0.45, holdAtEnd: 0.2) { step, point in
          guard step == 40, seen.pill == nil else { return }
          _ = await ctx.poll(timeout: 1) { dragging() != nil }
          seen.pill = dragging()
          seen.pointer = point
          ctx.capture(w, "divider-dragging-\(scheme.rawValue)")
        }
        ctx.log("dragging, \(scheme.rawValue): pointer \(seen.pointer), pill \(String(describing: seen.pill))")
        ctx.expect(seen.pill != nil, "while dragging the pill shows in the accent color (\(scheme.rawValue))")
        if let pill = seen.pill {
          ctx.expect(abs(pill.midY - seen.pointer.y) < 3, "while dragging the pill stays under the pointer", "pill \(pill.midY), pointer \(seen.pointer.y)")
        }
        try await ctx.waitUntil("the drag moved the sidebar's edge by about \(Int(dx)) pt", timeout: 3) {
          abs(app.layout.leftPanelWidth - (before + dx)) < 2
        }
        try await ctx.waitUntil("after the drag the pill is no longer accent", timeout: 2) { dragging() == nil }
      }
    }

    s.test("sidebar: hovering the space above the hairline reveals Drop here to lock and its trailing tooltip",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let list = try ctx.unwrap(app.dragController.tabList, "tab list")
      _ = try await ctx.workspace(d, "Lock Hover", tree: [("a", []), ("b", [])])
      try await ctx.env.ensureForeground(w)
      let content = try ctx.unwrap(w.contentView, "content view")
      let away = NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY)
      // The glide's sample once its first frame is committed: read in the same turn as the reveal, the drop box's
      // presentation is still the one before it (its height already there, no offset). One that never moves stays at 0
      // and still fails.
      @MainActor func glideSample() async -> PinDropAnimationSample {
        _ = await ctx.poll(timeout: 0.2) { abs(list.debugPinDropAnimationSample().dropOffsetY ?? 0) > 0.5 }
        return list.debugPinDropAnimationSample()
      }
      @MainActor func tipWindow() -> ToolTipWindow? {
        w.childWindows?.compactMap { $0 as? ToolTipWindow }.first { $0.isVisible && $0.alphaValue > 0.9 }
      }
      let prevIdleMode = SidebarDragFixes.inPlaceIdlePinHover
      ctx.onCleanup { SidebarDragFixes.inPlaceIdlePinHover = prevIdleMode }
      await E2EInput.hover(to: away, in: w)
      try await ctx.waitUntil("no lockDrop row at rest", timeout: 2) {
        !app.sidebar.hoveringPinDropArea && !list.rows.contains { $0.debugID == "lockDrop" }
      }
      ctx.expectEqual(list.rows.first?.debugID, "actions", "the hairline sits right under the title with no empty gap")
      await ctx.sleep(0.2)
      ctx.capture(w, "lock-drop-rest")

      // Hovering Clear on the right side of the actions row must NOT reveal the lock drop area.
      let actions = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceActions", in: w), "workspace actions row")
      await E2EInput.hover(to: NSPoint(x: actions.maxX - 18, y: actions.midY), in: w)
      await ctx.sleep(0.35)
      ctx.expect(!app.sidebar.hoveringPinDropArea && !list.rows.contains { $0.debugID == "lockDrop" },
                 "hovering Clear does not trigger the lock drop reveal")

      // Default mode (`inPlaceIdlePinHover == true`): hovering the hairline shows the in-place hint + trailing tooltip
      // with zero row insertion and zero layout shift.
      await E2EInput.hover(to: NSPoint(x: actions.minX + 36, y: actions.midY), in: w)
      try await ctx.waitUntil("in-place hover activates pin hint", timeout: 2) { app.sidebar.hoveringPinDropArea }
      ctx.expectEqual(list.rows.first?.debugID, "actions", "in-place hover inserts no lockDrop row (0 pt shift)")
      try await ctx.waitUntil("in-place trailing tooltip shows", timeout: 3) { tipWindow() != nil }
      await E2EInput.hover(to: away, in: w)
      try await ctx.waitUntil("leaving clears in-place pin hint and tooltip", timeout: 2) {
        !app.sidebar.hoveringPinDropArea && tipWindow() == nil
      }

      // Legacy slide-down mode (`inPlaceIdlePinHover == false`): hovering the hairline space reveals "Drop here to lock"
      // + trailing tooltip.
      SidebarDragFixes.inPlaceIdlePinHover = false
      await E2EInput.hover(to: NSPoint(x: actions.minX + 36, y: actions.midY), in: w)
      try await ctx.waitUntil("hovering the space reveals Drop here to lock", timeout: 2) {
        app.sidebar.hoveringPinDropArea && list.rows.first?.debugID == "lockDrop"
          && E2EViewFrames.frame("sidebar.lockDropArea", in: w) != nil
      }
      ctx.capture(w, "lock-drop-unscrolled-mid")
      try await ctx.waitUntil("the trailing tooltip shows beside the lock area", timeout: 3) { tipWindow() != nil }
      if let tip = tipWindow(), let area = E2EViewFrames.frame("sidebar.lockDropArea", in: w) {
        let areaOnScreen = w.convertToScreen(area)
        ctx.expect(tip.frame.minX >= areaOnScreen.maxX - 2, "tooltip sits to the trailing side of the lock drop area",
                   "tip \(tip.frame) vs area \(areaOnScreen)")
      }
      ctx.capture(w, "lock-drop-hovered")

      // Moving down onto Clear while revealed keeps the drop area open so Clear doesn't jump away from the pointer.
      if let shiftedActions = E2EViewFrames.frame("sidebar.workspaceActions", in: w) {
        await E2EInput.hover(to: NSPoint(x: shiftedActions.maxX - 18, y: shiftedActions.midY), in: w)
        await ctx.sleep(0.25)
        ctx.expect(app.sidebar.hoveringPinDropArea && list.rows.first?.debugID == "lockDrop",
                   "moving onto Clear while revealed keeps the drop area open")
      }

      await E2EInput.hover(to: away, in: w)
      try await ctx.waitUntil("leaving collapses Drop here to lock back to zero gap", timeout: 2) {
        !app.sidebar.hoveringPinDropArea && !list.rows.contains { $0.debugID == "lockDrop" }
      }
      try await ctx.waitUntil("leaving dismisses the tooltip", timeout: 2) { tipWindow() == nil }

      // Existing scrolled workspace with a Side page (like Playful Picasso): hovering the stuck hairline copy reveals
      // "Drop here to lock" inside the stuck copy too.
      let long = try await ctx.workspace(d, "Lock Hover Scrolled", tree: (1...40).map { ("\($0)", []) })
      if let sideTab = UUID(uuidString: long.order.last ?? "").flatMap(app.findTab) {
        app.actions.sendPagesAcross([sideTab], toSide: true)
      }
      let container = try ctx.unwrap(list.container, "list container")
      try await ctx.waitUntil("side section present", timeout: 3) {
        list.rows.first?.debugID == "header.main" && E2EViewFrames.frame("sidebar.workspaceActions", in: w) != nil
      }
      // Unscrolled WITH "Main" label: the same.
      let mainActions = try ctx.unwrap(E2EViewFrames.frame("sidebar.workspaceActions", in: w), "main actions row")
      await E2EInput.hover(to: NSPoint(x: mainActions.minX + 36, y: mainActions.midY), in: w)
      try await ctx.waitUntil("unscrolled with Main reveals Drop here to lock", timeout: 2) {
        app.sidebar.hoveringPinDropArea && list.rows.contains { $0.debugID == "lockDrop" }
          && E2EViewFrames.frame("sidebar.lockDropArea", in: w) != nil
      }
      ctx.capture(w, "lock-drop-main-unscrolled-mid")
      await E2EInput.hover(to: away, in: w)
      try await ctx.waitUntil("leaving collapses unscrolled with Main reveal", timeout: 2) {
        !app.sidebar.hoveringPinDropArea && !list.rows.contains { $0.debugID == "lockDrop" }
      }

      let listCenter = container.convert(NSPoint(x: container.bounds.midX, y: container.bounds.midY), to: nil)
      E2EInput.scroll(dy: -400, at: listCenter, in: w)
      try await ctx.waitUntil("scrolled down: Main title + hairline stuck on top edge", timeout: 3) {
        container.main.label?.section == .main && container.main.label?.top == 0
      }
      let stuckLabel = try ctx.unwrap(container.main.label, "stuck label")
      let baseStuckHeight = stuckLabel.height
      let stuckRect = container.convert(NSRect(x: 0, y: container.main.frame.minY + stuckLabel.top, width: container.bounds.width, height: stuckLabel.height), to: nil)
      // Hairline sits directly above the `RowSize.pitch` New Page button at the bottom of the stuck unit.
      let stuckHairlinePoint = NSPoint(x: stuckRect.minX + 44, y: stuckRect.minY + RowSize.pitch + WorkspaceActionsRow.height / 2)
      await E2EInput.hover(to: stuckHairlinePoint, in: w)
      try await ctx.waitUntil("hovering the stuck hairline reveals Drop here to lock", timeout: 2) {
        app.sidebar.hoveringPinDropArea && (container.main.label?.height ?? 0) > baseStuckHeight + 30
          && E2EViewFrames.frame("sidebar.lockDropArea", in: w) != nil
      }
      let midScrolled = await glideSample()
      ctx.log("mid scrolled sample: \(midScrolled)")
      ctx.expect(midScrolled.dropHasAnim, "scrolled drop box runs Core Animation slide")
      if let dy = midScrolled.dropOffsetY {
        ctx.expect(dy < -2, "scrolled drop box glides DOWN from under Main (never static or up from bottom)", "dropOffsetY=\(dy)")
      }
      if let op = midScrolled.dropOpacity, let rop = midScrolled.rowOpacity {
        ctx.expect(op > 0.99 && rop > 0.99, "scrolled drop box glides as a solid component (opacity 1.0)",
                   "dropOpacity=\(op) rowOpacity=\(rop)")
      }
      if let ty = midScrolled.titleMinY {
        ctx.expect(abs(ty) < 0.5, "Main title stays pinned at y = 0 during reveal", "titleMinY=\(ty)")
      }
      ctx.capture(w, "lock-drop-scrolled-mid")
      try await ctx.waitUntil("the trailing tooltip shows on the scrolled stuck reveal", timeout: 3) { tipWindow() != nil }
      ctx.capture(w, "lock-drop-scrolled-hovered")
      await E2EInput.hover(to: away, in: w)
      try await ctx.waitUntil("leaving collapses the scrolled stuck reveal", timeout: 2) {
        !app.sidebar.hoveringPinDropArea && abs((container.main.label?.height ?? 0) - baseStuckHeight) < 1
      }

      // Back to default in-place mode: dragging a page while scrolled morphs the stuck header in-place (zero shift),
      // exposes "sidebar.lockDropArea", lights it up as the pinnedSection target, and locks the page on release.
      SidebarDragFixes.inPlaceIdlePinHover = prevIdleMode
      let dragTabID = try ctx.unwrap(long.order.first { id in
        guard let f = d.e2eSidebarRowFrame(tabID: id) else { return false }
        return f.maxY < stuckRect.minY - 8
      }, "visible page under stuck header to drag")
      let dragRowFrame = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: dragTabID), "visible page row frame")
      let dragStart = NSPoint(x: dragRowFrame.midX, y: dragRowFrame.midY)
      let g = await E2EDragGesture.begin(at: dragStart, in: w)
      await g.move(to: NSPoint(x: dragStart.x, y: dragStart.y + 14), duration: 0.12)
      try await ctx.waitUntil("drag shows in-place Pin target inside stuck header with zero shift", timeout: 3) {
        app.sidebar.tabDrag != nil && abs((container.main.label?.height ?? 0) - baseStuckHeight) < 1
          && E2EViewFrames.frame("sidebar.lockDropArea", in: w) != nil
      }
      let dragPinArea = try ctx.unwrap(E2EViewFrames.frame("sidebar.lockDropArea", in: w), "stuck drag lock drop area")
      await g.move(to: NSPoint(x: dragPinArea.midX, y: dragPinArea.midY), duration: 0.25)
      try await ctx.waitUntil("dragging onto upper stuck Drop here to lock targets lockedSection", timeout: 3) {
        app.sidebar.tabDrag?.hoveredTarget == .pinnedSection
      }
      ctx.capture(w, "lock-drop-scrolled-drag")
      await g.release()
      try await ctx.waitUntil("releasing locks the dragged page", timeout: 3) {
        app.sidebar.tabDrag == nil && ctx.tab(d, dragTabID)?.isPinned == true
      }
    }
  }
}

private struct PinDropAnimationSample {
  var mode: String
  var tableLayerFlipped: Bool?
  var rowLayerFlipped: Bool?
  var dropHasAnim: Bool
  var dropOffsetY: CGFloat?
  var dropHeight: CGFloat?
  var dropOpacity: Float?
  var rowOpacity: Float?
  var actionsOffsetY: CGFloat?
  var titleMinY: CGFloat?
}

@MainActor
private extension TabListController {
  func debugPinDropAnimationSample() -> PinDropAnimationSample {
    if isPinDropStuckLabel, let container {
      let layers = container.main.pinDropLayers
      let dropOffset = layers.drop.flatMap { l in l.presentation().map { $0.position.y - l.position.y } }
      let labelOffset = layers.label.flatMap { l in l.presentation().map { $0.position.y - l.position.y } }
      return PinDropAnimationSample(
        mode: "stuckLabel",
        tableLayerFlipped: table?.layer?.isGeometryFlipped,
        rowLayerFlipped: layers.clip?.isGeometryFlipped,
        dropHasAnim: layers.drop?.animation(forKey: "dew.lockDrop.slide") != nil,
        dropOffsetY: dropOffset,
        dropHeight: layers.drop?.presentation()?.bounds.height ?? layers.drop?.bounds.height,
        dropOpacity: layers.drop?.presentation()?.opacity ?? layers.drop?.opacity,
        rowOpacity: layers.clip?.presentation()?.opacity ?? layers.clip?.opacity,
        actionsOffsetY: labelOffset,
        titleMinY: layers.titleMinY
      )
    }
    var dropHasAnim = false
    var dropOffset: CGFloat?
    var dropH: CGFloat?
    var dropOpacity: Float?
    var rowOpacity: Float?
    var rowFlipped: Bool?
    var actionsOffset: CGFloat?
    if let table {
      for i in 0..<min(table.numberOfRows, rows.count) {
        switch row(i, in: table)?.kind {
        case .pinDropArea?:
          if let rv = table.rowView(atRow: i, makeIfNecessary: false) {
            rowFlipped = rv.layer?.isGeometryFlipped
            rowOpacity = rv.layer?.presentation()?.opacity ?? rv.layer?.opacity
            if let cell = table.view(atColumn: 0, row: i, makeIfNecessary: false), let cl = cell.layer {
              dropHasAnim = cl.animation(forKey: "dew.lockDrop.slide") != nil
              dropOffset = cl.presentation().map { $0.position.y - cl.position.y }
              dropH = cl.presentation()?.bounds.height ?? cl.bounds.height
              dropOpacity = cl.presentation()?.opacity ?? cl.opacity
            }
          }
        case .actions?:
          if let rv = table.rowView(atRow: i, makeIfNecessary: false), let rl = rv.layer {
            actionsOffset = rl.presentation().map { $0.position.y - rl.position.y }
          }
        default: break
        }
      }
    }
    return PinDropAnimationSample(
      mode: "table",
      tableLayerFlipped: table?.layer?.isGeometryFlipped,
      rowLayerFlipped: rowFlipped,
      dropHasAnim: dropHasAnim,
      dropOffsetY: dropOffset,
      dropHeight: dropH,
      dropOpacity: dropOpacity,
      rowOpacity: rowOpacity,
      actionsOffsetY: actionsOffset,
      titleMinY: nil
    )
  }
}

/// Counts the app's menus opening and closing (`NSMenu` tracking).
@MainActor
final class E2EMenuWatch: NSObject {
  private(set) var opened: [NSMenu] = []
  private(set) var closed = 0

  override init() {
    super.init()
    NotificationCenter.default.addObserver(self, selector: #selector(began), name: NSMenu.didBeginTrackingNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(ended), name: NSMenu.didEndTrackingNotification, object: nil)
  }

  func stop() { NotificationCenter.default.removeObserver(self) }

  /// This app's on-screen windows above the normal level.
  private static func raisedWindows() -> [[String: Any]] {
    let pid = ProcessInfo.processInfo.processIdentifier
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int ?? 0) > 0 }
  }

  /// An opaque menu window of this app is on screen.
  static func hasMenuWindow() -> Bool {
    raisedWindows().contains { ($0[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.popUpMenuWindow))
      && ($0[kCGWindowAlpha as String] as? Double ?? 0) > 0.9 }
  }

  /// Level, bounds (screen, top-left origin) and alpha of this app's raised windows (menus).
  static func menuWindows() -> [String] {
    raisedWindows().map { info in
      let b = info[kCGWindowBounds as String] as? [String: Any] ?? [:]
      return "L\(info[kCGWindowLayer as String] ?? "?") \(b["X"] ?? "?"),\(b["Y"] ?? "?") \(b["Width"] ?? "?")×\(b["Height"] ?? "?") α\(info[kCGWindowAlpha as String] ?? "?")"
    }
  }

  @objc private func began(_ note: Notification) { if let menu = note.object as? NSMenu { opened.append(menu) } }
  @objc private func ended(_ note: Notification) { closed += 1 }
}
