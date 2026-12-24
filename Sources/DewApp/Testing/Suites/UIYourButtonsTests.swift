
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

@MainActor private final class Outcomes { var by: [String: (folded: Bool, unfolded: Bool, docked: Bool)] = [:] }

/// "Your buttons": the top bar's, the title bar's and the sidebar row's buttons follow
/// `Preferences.buttonLayout`, edited in place (`ButtonEditing`). Dew's own buttons by default;
/// "Customize Buttons…" (the command bar, Settings › General, a right-click) makes the three places editable with a
/// panel under the top bar: a built-in dragged into another place, a command added by search, a built-in hidden with
/// its − or dropped on Hidden (and put back from its card), a command dragged off and removed, Undo and ⌘Z; Esc or Done
/// ends it; Reset brings Dew's buttons back. A narrow window with every place full keeps the title readable and folds
/// the rest into a "…". Spaces from the panel group buttons.
extension UISuites {
  func addYourButtonsTests(_ s: E2ESuite) {
    // In front (`.foreground`): Settings' list is scrolled to its Customize Buttons with the wheel, which a window in the
    // background doesn't get (the host's background runs: "Customize… in sight — nil").
    s.test("your buttons: customize in the bars (drag between them, add by search, −, drag off, Esc, Settings, Reset), a narrow window",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = app.preferences.buttonLayout
      let frame = w.frame
      defer {
        app.buttonEditing.done()
        env.modals.dismiss()
        app.preferences.buttonLayout = saved
        w.setFrame(frame, display: true)
      }
      app.preferences.buttonLayout = .dewAgentInTopBar
      // One button in the sidebar's row, as Lazy Search's own made it: an empty row widens into a drop area while customizing.
      app.preferences.buttonLayout.add(.lazySearch, to: .sidebar)
      @MainActor func shown(_ id: String) -> Bool { E2EViewFrames.frame(id, in: w) != nil }
      @MainActor func center(_ id: String, _ what: String) async throws -> NSPoint {
        let f = try await ctx.visibleControl(id, in: w, what)
        return NSPoint(x: f.midX, y: f.midY)
      }
      @MainActor func click(_ id: String, _ what: String) async throws {
        await E2EInput.click(at: try await center(id, what), in: w)
      }
      let layout = { app.preferences.buttonLayout }

      let ids = try await ctx.workspace(d, "Buttons", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let tabID = try ctx.unwrap(UUID(uuidString: ids["a"]), "tab id")
      let tab = try ctx.unwrap(app.library.tab(withID: tabID), "tab")
      try await ctx.clickSettledRow(d, w, ids["a"])
      try await ctx.waitUntil("the page loaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }

      // The engine's list of extensions read, so the title pill has its extensions before the bars are read at rest
      // (read later, the puzzle arrives mid-test and moves Copy link).
      try await ctx.waitUntil("the extensions listed", timeout: 10) { app.extensions?.model.isInstalledListCurrent != false }
      // Default: Dew's own buttons.
      try await ctx.waitUntil("the standard top-bar buttons", timeout: 3) {
        shown("topbar.focusMode") && shown("topbar.dewAgent") && shown("topbar.splitScreen") && shown("topbar.button.link")
      }
      ctx.capture(w, "buttons-default")

      // "Customize Buttons" from the command bar: a − on every button, the panel under the top bar. Nothing in the bars
      // moves, reload included (it shows at rest); downloads (none yet) is listed under Shown when needed.
      try await self.windowAtRest(ctx, "bars at rest", in: w)
      let rest = YourButtonsLayout.controls(in: w)
      env.run(.editButtons)
      try await ctx.waitUntil("customizing", timeout: 3) {
        app.buttonEditing.isEditing && shown("buttonEditor.panel") && shown("buttonEditor.remove.topBar.focusMode")
          && shown("buttonEditor.remove.titleBar.copyLink")
      }
      try await self.windowAtRest(ctx, "customizing bars at rest", in: w)
      YourButtonsLayout.expectSame(rest, in: w, ctx, "the bars")
      ctx.expect(shown("buttonEditor.whenNeeded.downloads") && !shown("buttonEditor.whenNeeded.reload"), "downloads under Shown when needed, not reload",
                 "\(E2EViewFrames.ids(prefix: "buttonEditor.whenNeeded.", in: w))")
      ctx.expect(!shown("topbar.downloads") && !shown("buttonEditor.remove.topBar.downloads"), "downloads isn't in the top bar")
      do {
        let savedScheme = app.preferences.colorScheme
        defer { app.preferences.colorScheme = savedScheme; app.updatePalette() }
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
          ctx.capture(w, "buttons-customize-\(scheme.rawValue)")
        }
      }
      try await self.windowAtRest(ctx, "scheme restored", in: w)

      // Hidden (the review: its own section, not "Taken away" in the Space's row): with nothing hidden it says
      // what it's for, and a bar's button let go over it is hidden, the section lit while it's held there. Its card shows
      // what to do with it; a click puts it back where it was.
      ctx.expect(shown("buttonEditor.hidden.empty"), "with nothing hidden, Hidden says to drag a button there")
      ctx.expect(shown("buttonEditor.space") && shown("buttonEditor.search"), "the Space beside the search")
      if let space = E2EViewFrames.frame("buttonEditor.space", in: w), let search = E2EViewFrames.frame("buttonEditor.search", in: w) {
        ctx.expect(abs(space.midY - search.midY) < 4 && space.minX >= search.maxX, "the Space is on the search's row, after it",
                   "space \(space), search \(search)")
      }
      let topAtRest = layout().topBar
      let dewAgentAt = try await center("topbar.dewAgent", "Ask Dew")
      let empty = try await ctx.visibleControl("buttonEditor.hidden.empty", in: w, "Hidden's empty drop area")
      let hideGesture = await E2EDragGesture.begin(at: dewAgentAt, in: w)
      await hideGesture.move(to: NSPoint(x: empty.midX, y: empty.midY), duration: 0.4)
      await hideGesture.hover(0.25)
      ctx.expect(app.buttonEditing.isOverHiddenSection, "held over Hidden, the section lights up")
      ctx.capture(w, "buttons-hidden-drop-over")
      await hideGesture.release()
      try await ctx.waitUntil("Ask Dew dropped on Hidden: hidden, its card there", timeout: 3) {
        !layout().contains(.dewAgent) && shown("buttonEditor.hidden.dewAgent") && !shown("buttonEditor.hidden.empty") && !shown("topbar.dewAgent")
      }
      ctx.expect(!app.buttonEditing.isOverHiddenSection, "let go, the section isn't lit")
      try await click("buttonEditor.hidden.dewAgent", "Ask Dew's card")
      // Put back in its default place: the sidebar's row, after the sidebar button.
      try await ctx.waitUntil("a click on its card put Ask Dew back in its own place", timeout: 3) {
        layout().topBar == topAtRest.filter { $0 != .builtIn(.dewAgent) } && layout().place(of: .dewAgent) == .sidebar
          && shown("topbar.dewAgent") && shown("buttonEditor.hidden.empty")
      }
      try await self.windowAtRest(ctx, "Ask Dew restored", in: w)

      // A built-in dragged from the top bar into the title bar, dropped on copy link's leading edge: copy link starts the
      // title bar's right-hand side, so it lands right after it.
      let focusAt = try await center("topbar.focusMode", "focus mode")
      let link = try await ctx.visibleControl("topbar.button.link", in: w, "copy link")
      let gesture = await E2EDragGesture.begin(at: focusAt, in: w)
      await gesture.move(to: NSPoint(x: link.minX + 3, y: link.midY), duration: 0.4)
      await gesture.hover(0.25)
      ctx.expect(shown("buttonEditor.dragging"), "the button follows the pointer")
      ctx.capture(w, "buttons-customize-dragging")
      await gesture.release()
      try await ctx.waitUntil("focus mode is in the title bar, right after copy link", timeout: 3) {
        let title = layout().titleBar
        guard let f = title.firstIndex(of: .builtIn(.focusMode)), let l = title.firstIndex(of: .builtIn(.copyLink)) else { return false }
        return f == l + 1 && !layout().topBar.contains(.builtIn(.focusMode))
      }
      try await ctx.waitUntil("drawn in the title bar", timeout: 3) { shown("topbar.button.focusMode") && !shown("topbar.focusMode") }

      // Commands added by search (the command bar's filter): ⏎ adds the top result (customizing goes on), and a result
      // dragged from the panel lands where it's dropped.
      let pin = CommandID.pinMainPage, rename = CommandID.renameMainPage
      let pageView = try ctx.unwrap(app.runtime.browser(for: tab)?.view, "page view")
      ctx.expect((w.firstResponder as? NSView)?.isDescendant(of: pageView) != true, "customizing took the keyboard from the page")
      try await click("buttonEditor.search", "the panel's search")
      try await ctx.waitUntil("the search takes typing", timeout: 3) { w.firstResponder is NSTextView }
      let field = try ctx.unwrap(w.firstResponder as? NSTextView, "the search field")
      field.insertText("pin page", replacementRange: field.selectedRange())
      // Matched, not just suggested (with nothing typed a few are offered, Pin page among them): New page has gone.
      try await ctx.waitUntil("Pin page is offered", timeout: 3) {
        shown("buttonEditor.result.\(pin.rawValue)") && !shown("buttonEditor.result.\(CommandID.newPage.rawValue)")
      }
      ctx.capture(w, "buttons-customize-panel")
      E2EInput.pressNow(.returnKey, in: w)
      try await ctx.waitUntil("⏎ added Pin page at the top bar's end", timeout: 3) { layout().topBar.last == .command(pin) }
      ctx.expect(app.buttonEditing.isEditing, "⏎ in the search didn't end customizing")
      field.selectAll(nil)
      field.insertText("rename page", replacementRange: field.selectedRange())
      try await ctx.waitUntil("Rename page is offered", timeout: 3) { shown("buttonEditor.result.\(rename.rawValue)") }
      // Laid out first: a background run's window lays out late (Pin page, just added, reached the bar mid-drag).
      w.contentView?.layoutSubtreeIfNeeded()
      w.displayIfNeeded()
      try await self.windowAtRest(ctx, "bars laid out", in: w)
      let result = try await ctx.visibleControl("buttonEditor.result.\(rename.rawValue)", in: w, "Rename page's result")
      let linkNow = try await ctx.visibleControl("topbar.button.link", in: w, "copy link")
      await E2EInput.drag(from: NSPoint(x: result.midX, y: result.midY), to: NSPoint(x: linkNow.minX + 3, y: linkNow.midY), in: w)
      try await ctx.waitUntil("Rename page dragged into the title bar, right after copy link", timeout: 3) {
        let title = layout().titleBar
        guard let r = title.firstIndex(of: .command(rename)), let l = title.firstIndex(of: .builtIn(.copyLink)) else { return false }
        return r == l + 1 && !layout().topBar.contains(.command(rename))
      }

      // The − hides split screen, with Undo (the toast's, and ⌘Z) putting it back where it was; the panel's Hidden lists it.
      let topBefore = layout().topBar
      try await click("buttonEditor.remove.topBar.splitScreen", "split screen's −")
      try await ctx.waitUntil("split screen hidden, in Hidden", timeout: 3) {
        !layout().contains(.splitScreen) && shown("buttonEditor.hidden.splitScreen") && !shown("buttonEditor.hidden.empty")
      }
      ctx.expect(app.toasts.visibleToasts.contains { $0.title == "Hid Side page" && $0.action?.title == "Undo" },
                 "a toast says it was hidden, with Undo", app.toasts.visibleToasts.map(\.title).joined(separator: ", "))
      do {
        let savedScheme = app.preferences.colorScheme
        defer { app.preferences.colorScheme = savedScheme; app.updatePalette() }
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
          ctx.capture(w, "buttons-removed-undo-\(scheme.rawValue)")
        }
      }
      await E2EInput.press("z", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘Z put split screen back where it was", timeout: 3) { layout().topBar == topBefore }
      ctx.expect(app.buttonEditing.isEditing, "⌘Z didn't end customizing")
      try await click("buttonEditor.remove.topBar.splitScreen", "split screen's −")
      try await ctx.waitUntil("split screen hidden again", timeout: 3) {
        !layout().contains(.splitScreen) && shown("buttonEditor.hidden.splitScreen")
      }

      // Downloads (none, so hidden: its chip under Shown when needed) dragged from its chip onto copy link's leading edge:
      // it moves into the title bar right after copy link, still hidden, and shows there once a download starts. Its
      // chip's − hides it.
      let chip = try await ctx.visibleControl("buttonEditor.whenNeeded.downloads", in: w, "Downloads' chip")
      let linkThen = try await ctx.visibleControl("topbar.button.link", in: w, "copy link")
      await E2EInput.drag(from: NSPoint(x: chip.midX + 20, y: chip.midY), to: NSPoint(x: linkThen.minX + 3, y: linkThen.midY), in: w)
      try await ctx.waitUntil("Downloads moved into the title bar, right after copy link", timeout: 3) {
        let title = layout().titleBar
        guard let dl = title.firstIndex(of: .builtIn(.downloads)), let l = title.firstIndex(of: .builtIn(.copyLink)) else { return false }
        return dl == l + 1 && !layout().topBar.contains(.builtIn(.downloads))
      }
      ctx.expect(shown("buttonEditor.whenNeeded.downloads") && !shown("topbar.button.downloads"), "still hidden there, its chip listed")
      let download = app.downloads.start(AccountDataSuites.RunningDownload())
      do {
        defer {
          download.state = .cancelled
          app.downloads.clearInactive()
        }
        try await ctx.waitUntil("a download: Downloads shows where it was put, its chip gone", timeout: 3) {
          guard let dl = E2EViewFrames.frame("topbar.button.downloads", in: w), let l = E2EViewFrames.frame("topbar.button.link", in: w) else { return false }
          return dl.minX >= l.maxX - 1 && !shown("buttonEditor.whenNeeded.downloads")
        }
      }
      try await ctx.waitUntil("no downloads: hidden again, its chip back", timeout: 3) {
        shown("buttonEditor.whenNeeded.downloads") && !shown("topbar.button.downloads")
      }
      try await click("buttonEditor.whenNeeded.remove.downloads", "Downloads' chip's −")
      try await ctx.waitUntil("Downloads hidden, in Hidden", timeout: 3) {
        !layout().contains(.downloads) && shown("buttonEditor.hidden.downloads") && !shown("buttonEditor.whenNeeded.downloads")
      }

      // Done: the bars work again, and nothing about the commands changed.
      try await click("buttonEditor.done", "Done")
      try await ctx.waitUntil("customizing ended", timeout: 3) { !app.buttonEditing.isEditing && !shown("buttonEditor.panel") }
      // Only a key window gives the page the keyboard (a background run's window never is).
      if w.isKeyWindow {
        try await ctx.waitUntil("the page has the keyboard again", timeout: 3) {
          (w.firstResponder as? NSView)?.isDescendant(of: pageView) == true
        }
      } else {
        ctx.log("the window isn't key (background run): the page's keyboard isn't checked")
      }
      ctx.expect(env.shortcuts.displayShortcut(for: .toggleRightPanel) != nil, "split screen keeps its shortcut")
      try await click("topbar.own.\(pin.rawValue)", "the lock page button")
      try await ctx.waitUntil("the button ran Pin page", timeout: 3) { tab.pinned }
      env.run(.unpinMainPage)
      try await ctx.waitUntil("unlocked", timeout: 3) { !tab.pinned }
      ctx.capture(w, "buttons-custom")

      // Customizing again: Rename page dragged off the bar onto the (dimmed) page is removed, and didn't run. On the way,
      // held over Hidden, the section doesn't light: a command let go there is removed, not kept.
      env.run(.editButtons)
      try await ctx.waitUntil("customizing again", timeout: 3) { app.buttonEditing.isEditing && shown("buttonEditor.panel") }
      try await self.windowAtRest(ctx, "customizing panel open", in: w)
      let renameAt = try await center("topbar.button.own.\(rename.rawValue)", "the rename page button")
      let page = pageView.convert(pageView.bounds, to: nil)
      let hiddenSection = try await ctx.visibleControl("buttonEditor.hidden", in: w, "the Hidden section")
      let offGesture = await E2EDragGesture.begin(at: renameAt, in: w)
      await offGesture.move(to: NSPoint(x: hiddenSection.midX, y: hiddenSection.midY), duration: 0.4)
      await offGesture.hover(0.25)
      ctx.expect(app.buttonEditing.drag != nil && !app.buttonEditing.isOverHiddenSection, "a command held over Hidden doesn't light it")
      await offGesture.move(to: NSPoint(x: page.midX, y: page.minY + 60), duration: 0.4)
      await offGesture.hover(0.15)
      await offGesture.release()
      try await ctx.waitUntil("dragged off: removed", timeout: 3) { !layout().titleBar.contains(.command(rename)) }
      // A command isn't hidden (only built-ins are): it's gone, and the toast says so.
      ctx.expect(app.toasts.visibleToasts.contains { $0.title == "Removed Rename page" && $0.action?.title == "Undo" },
                 "a command's toast says it was removed, with Undo", app.toasts.visibleToasts.map(\.title).joined(separator: ", "))
      ctx.expect(env.modals.modal == nil, "the drag didn't run it")

      // Esc ends customizing (and never resets); Settings' entry starts it.
      E2EInput.pressNow(.escape, in: w)
      try await ctx.waitUntil("Esc ended it", timeout: 3) { !app.buttonEditing.isEditing }
      ctx.expect(!layout().isStandard, "Esc kept the changes")
      env.modals.present(.accountPreferences(.appearance))
      let edit = try await ctx.visibleControl("preferences.button.editButtons", in: w, "Customize Buttons", scrollingIn: "preferences.appearance.list")
      await E2EInput.click(at: NSPoint(x: edit.midX, y: edit.midY), in: w)
      try await ctx.waitUntil("Settings closed, customizing", timeout: 3) { env.modals.modal == nil && app.buttonEditing.isEditing }
      try await self.windowAtRest(ctx, "editor panel slid in", in: w)
      try await click("buttonEditor.reset", "Reset to default")
      try await ctx.waitUntil("Dew's buttons again", timeout: 3) { layout().isStandard }
      try await click("buttonEditor.done", "Done")
      try await ctx.waitUntil("the standard buttons are back", timeout: 3) {
        !app.buttonEditing.isEditing && shown("topbar.focusMode") && shown("topbar.splitScreen") && shown("topbar.button.link")
      }

      // A narrow window with four of the person's own in each place (`ButtonFit`): the title keeps its least width, the
      // buttons with no room fold into a "…" at the end of their place, and its list runs them.
      let own: [CommandID] = [.pinMainPage, .renameMainPage, .copyLinkMainPage, .moveMainPage]
      app.preferences.buttonLayout = .dewAgentInTopBar
      for id in own {
        app.preferences.buttonLayout.add(id, to: .topBar)
        app.preferences.buttonLayout.add(id, to: .titleBar)
      }
      // 640 pt: with the sidebar hidden the page's pill follows the band's buttons, and at 760 pt four
      // of them and the title's least width all fit.
      w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 640, height: frame.height), display: true)
      try await self.windowAtRest(ctx, "narrow 640 pt window settled", in: w)
      try await ctx.waitUntil("a \"…\" shows", timeout: 3) { shown("topbar.overflow.topBar") || shown("topbar.overflow.titleBar") }
      // The two rows fold in later layouts, with nothing in motion.
      let folding = ["topbar.titleArea", "topbar.overflow.topBar", "topbar.overflow.titleBar", "topbar.focusMode"]
        + own.flatMap { ["topbar.own.\($0.rawValue)", "topbar.button.own.\($0.rawValue)"] }
      try await ctx.waitUntilSteady("640 pt: what folds", interval: 0.1) { folding.map { E2EViewFrames.frames($0, in: w) } }
      let contentWidth = try ctx.unwrap(w.contentView?.bounds.width, "content width")
      let titleArea = try ctx.unwrap(E2EViewFrames.frame("topbar.titleArea", in: w), "the title's room")
      ctx.metric("buttons.narrow_title_room", Double(titleArea.width), unit: "pt")
      ctx.expect(titleArea.width >= ButtonFit.titleMinimum - 1, "the title keeps its least width",
                 "\(titleArea.width) pt, at least \(ButtonFit.titleMinimum)")
      let topShown = own.filter { shown("topbar.own.\($0.rawValue)") }, titleShown = own.filter { shown("topbar.button.own.\($0.rawValue)") }
      ctx.log("640 pt: top bar shows \(topShown.map(\.rawValue)), title bar \(titleShown.map(\.rawValue))")
      for id in ["topbar.overflow.topBar", "topbar.overflow.titleBar", "topbar.focusMode", "topbar.dewAgent"] + own.map({ "topbar.own.\($0.rawValue)" }) {
        guard let f = E2EViewFrames.frame(id, in: w) else { continue }
        ctx.expect(f.maxX <= contentWidth + 0.5, "\(id) is inside the window", "\(f.maxX) of \(contentWidth)")
      }
      ctx.capture(w, "buttons-narrow")
      // The "…" lists what folded, last-placed first to fold: a row runs its command. With one page the page's row's "…"
      // lists the top bar's folded buttons too (after its own), and the top bar draws none.
      let place = shown("topbar.overflow.topBar") ? "topBar" : "titleBar"
      let folded = place == "topBar" ? own.filter { !topShown.contains($0) }
        : own.filter { !titleShown.contains($0) || !topShown.contains($0) }
      // The last-placed: it opens a modal (Pin page's toasts would stack over the sheet's buttons later on).
      let pick = try ctx.unwrap(folded.last, "a folded button of the person's")
      ctx.expect(pick == own.last, "the last-placed folded")
      ctx.capture(w, "buttons-overflow")
      // In the window's light or dark, not the page band's: Dew's theme the opposite of the Mac's first, then the same.
      let savedScheme = app.preferences.colorScheme
      defer { app.preferences.colorScheme = savedScheme; app.updatePalette() }
      let systemDark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
      for scheme in systemDark ? [ColorSchemeSetting.light, .dark] : [.dark, .light] {
        app.preferences.colorScheme = scheme
        app.updatePalette()
        try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
        try await click("topbar.overflow.\(place)", "the \"…\"")
        // The list is a popover: its own window.
        let (list, row) = try await E2EWindowHelpers.frameInAnyWindow(ctx, "buttonOverflow.command:\(pick.rawValue)", timeout: 3)
        ctx.expect(E2EViewFrames.frame("buttonOverflow.editButtons", in: list) != nil, "Customize Buttons at the bottom")
        let dark = list.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ctx.log("\(scheme.rawValue): window \(w.effectiveAppearance.name.rawValue), list \(list.effectiveAppearance.name.rawValue) (set: \(list.appearance?.name.rawValue ?? "none")), palette \(app.palette.resolvedColorScheme), content \(E2EViewFrames.frame("buttonOverflow.dark", in: list) != nil ? "dark" : "light")")
        ctx.expect(dark == (scheme == .dark), "\(scheme.rawValue) theme on a \(systemDark ? "dark" : "light") Mac: the list is \(scheme.rawValue)",
                   dark ? "dark" : "light")
        ctx.capture(list, "buttons-overflow-list-\(scheme.rawValue)")
        // Sent, not posted: a posted mouse-down to the popover's window arrives elsewhere in a foreground run (its location
        // came in as (141, -172) on a test Mac).
        await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: list, via: .send)
        // Move page asks where to: its modal is the sign it ran (this round's: the last one was closed).
        try await ctx.waitUntil("its command ran", timeout: 3) { env.lastExecutedCommandID == pick && env.modals.modal != nil }
        env.modals.dismiss()
      }

      // The narrow window with the sidebar docked and shown: the row, the bars and their "…", at rest and customizing (the
      // editor's panel stays in the window).
      do {
        let sidebarLayout = E2ESidebarLayout(app.layout)
        defer {
          app.buttonEditing.done()
          sidebarLayout.restore(app.layout)
        }
        app.layout.leftPanelFloatingEnabled = false
        app.layout.showLeftPanel = true
        app.layout.leftPanelWidth = 240
        try await ctx.waitUntil("the sidebar docked and shown", timeout: 3) { app.layout.sidebarVisible && app.layout.leftPanelWidth > 0 }
        try await self.windowAtRest(ctx, "narrow sidebar docked", in: w)
        try await ctx.waitUntilSteady("narrow sidebar: what folds", interval: 0.1) { folding.map { E2EViewFrames.frames($0, in: w) } }
        for id in ["topbar.overflow.topBar", "topbar.overflow.titleBar", "topbar.focusMode"] {
          guard let f = E2EViewFrames.frame(id, in: w) else { continue }
          ctx.expect(f.maxX <= contentWidth + 0.5, "with the sidebar: \(id) is inside the window", "\(f.maxX) of \(contentWidth)")
        }
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
          ctx.capture(w, "buttons-narrow-sidebar-\(scheme.rawValue)")
        }
        env.run(.editButtons)
        try await ctx.waitUntil("customizing", timeout: 3) { app.buttonEditing.isEditing && shown("buttonEditor.panel") }
        try await self.windowAtRest(ctx, "narrow sidebar customizing", in: w)
        let panel = try ctx.unwrap(E2EViewFrames.frame("buttonEditor.panel", in: w), "the editor's panel")
        ctx.expect(panel.minX >= -0.5 && panel.maxX <= contentWidth + 0.5, "the editor's panel is inside the window", "\(panel)")
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
          ctx.capture(w, "buttons-narrow-sidebar-customize-\(scheme.rawValue)")
        }
        app.preferences.colorScheme = savedScheme
        app.updatePalette()
      }

      // An empty top bar (every built-in hidden, none added): the title bar's own still fold before
      // the title goes under its least width. At the window's least width (700 pt) four of them fit beside it, so the
      // main row is narrowed with split screen, its side panel widened step by step.
      app.preferences.buttonLayout = .dewAgentInTopBar
      for b in [ButtonLayout.BuiltIn.focusMode, .dewAgent, .downloads, .splitScreen] { app.preferences.buttonLayout.remove(.builtIn(b), from: .topBar) }
      for id in own { app.preferences.buttonLayout.add(id, to: .titleBar) }
      w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 700, height: frame.height), display: true)
      if !app.rightPanel.showing { app.toggleSplitScreen() }
      try await ctx.waitUntil("split screen", timeout: 3) { app.rightPanel.showing }
      defer { if app.rightPanel.showing { app.toggleSplitScreen() } }
      try await self.windowAtRest(ctx, "empty top bar 700 pt settled", in: w)
      ctx.expect(!shown("topbar.overflow.topBar") && !shown("topbar.focusMode"), "nothing in the top bar")
      var sawTitleFold = false
      for sideWidth in stride(from: CGFloat(260), through: app.rightPanel.maxWidth, by: 20) {
        app.rightPanel.width = sideWidth
        try await self.windowAtRest(ctx, "side width \(Int(sideWidth)) settled", in: w)
        // The buttons fold in a later layout, with nothing in motion.
        try await ctx.waitUntilSteady("side width \(Int(sideWidth)): the title's room", interval: 0.1) { [E2EViewFrames.frame("topbar.titleArea", in: w)] }
        guard let room = E2EViewFrames.frame("topbar.titleArea", in: w)?.width else { continue }
        let ownOut = own.filter { shown("topbar.button.own.\($0.rawValue)") }
        if shown("topbar.overflow.titleBar") && !sawTitleFold {
          sawTitleFold = true
          ctx.metric("buttons.empty_top_title_room", Double(room), unit: "pt")
          ctx.capture(w, "buttons-empty-top-bar")
        }
        if room < ButtonFit.titleMinimum - 1 {
          ctx.expect(ownOut.isEmpty, "side \(Int(sideWidth)) pt: the title (\(Int(room)) pt) is under its least only once its buttons folded",
                     "still out: \(ownOut.map(\.rawValue))")
        }
      }
      ctx.expect(sawTitleFold, "the title bar's own folded into its \"…\" with an empty top bar")
      if app.rightPanel.showing { app.toggleSplitScreen() }

      try await ctx.waitUntil("split screen closed", timeout: 3) { !app.rightPanel.showing && app.rightPanel.width == 0 }
    }

    // One of the person's own commands (a3) as a button. Offered with nothing typed; when it can't run
    // here (off, for another workspace) it's hidden, named from the library in its chip and doesn't take a place; deleted,
    // its button goes.
    s.test("your buttons: your own command as a button: offered with nothing typed, named and not counted when it can't run here, gone when deleted",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let library = app.library
      let saved = app.preferences.buttonLayout, savedScheme = app.preferences.colorScheme
      let before = Set(library.tweaks.map(\.id))
      defer {
        app.buttonEditing.done()
        app.preferences.buttonLayout = saved
        app.preferences.colorScheme = savedScheme
        app.updatePalette()
        for t in library.tweaks where !before.contains(t.id) { library.removeTweak(id: t.id) }
      }
      app.preferences.buttonLayout = .dewAgentInTopBar
      @MainActor func shown(_ id: String) -> Bool { E2EViewFrames.frame(id, in: w) != nil }
      @MainActor func click(_ id: String, _ what: String) async throws {
        let f = try await ctx.visibleControl(id, in: w, what)
        await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
      }
      let layout = { app.preferences.buttonLayout }
      let ids = try await ctx.workspace(d, "Own button", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      try await ctx.clickSettledRow(d, w, ids["a"])
      let here = try ctx.unwrap(app.currentWorkspace, "the workspace in front")
      let elsewhere = try ctx.unwrap(library.workspaces.first { $0.id != here.id }, "another workspace")
      let tweak = try library.addTweak(TweakRecipe(name: "Zoom back", emoji: "🔍", kind: .command, steps: [
        .object(["run": .string(CommandID.zoomReset.rawValue)]),
      ])).get()
      let id = UserCommands.id(tweak.id)
      try await ctx.waitUntil("its command", timeout: 3) { env.row(id) != nil }

      // Nothing typed: the person's own command and a few of Dew's are offered; a click puts it at the top bar's end.
      env.run(.editButtons)
      try await ctx.waitUntil("customizing", timeout: 3) { app.buttonEditing.isEditing && shown("buttonEditor.panel") }
      try await ctx.waitUntil("offered with nothing typed", timeout: 3) {
        shown("buttonEditor.result.\(id.rawValue)") && shown("buttonEditor.result.\(CommandID.duplicateMainPage.rawValue)")
      }
      try await self.windowAtRest(ctx, "suggestions settled", in: w)
      ctx.capture(w, "buttons-customize-suggestions")
      try await click("buttonEditor.result.\(id.rawValue)", "Zoom back")
      try await ctx.waitUntil("Zoom back at the top bar's end", timeout: 3) { layout().topBar.last == .command(id) && shown("topbar.own.\(id.rawValue)") }
      ctx.expect(!shown("buttonEditor.result.\(id.rawValue)"), "no longer offered: it's on a bar")

      // Turned off: hidden, named in its chip, and it doesn't take one of the four places.
      library.setTweak(tweak.id, on: false)
      try await ctx.waitUntil("hidden, its chip shown", timeout: 3) {
        !shown("topbar.own.\(id.rawValue)") && shown("buttonEditor.whenNeeded.command:\(id.rawValue)")
      }
      let chip = WhenNeededButton.all(app).first { $0.item == .command(id) }
      ctx.expectEqual(chip?.note, "while it's on", "its chip says when it shows")
      ctx.expectEqual(BarButtons.title(.command(id), app: app), "Zoom back", "named from the library, not its id")
      for own in [CommandID.pinMainPage, .renameMainPage, .copyLinkMainPage] { app.buttonEditing.add(own, app: app) }
      // One button per command: offered again, it's refused (it's in the top bar).
      app.buttonEditing.add(.pinMainPage, to: .titleBar, app: app)
      ctx.expect(!layout().titleBar.contains(.command(.pinMainPage)), "Pin page isn't added to a second place")
      try await ctx.waitUntil("three more", timeout: 3) { layout().topBar.filter(\.isOwn).count == 4 }
      ctx.expect(layout().canAdd(to: .topBar, counting: BarButtons.counting(app)), "the off one takes no place: room for a fourth")
      captureBoth: do {
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
          ctx.capture(w, "buttons-customize-own-command-off-\(scheme.rawValue)")
        }
        app.preferences.colorScheme = savedScheme
        app.updatePalette()
      }

      // For another workspace: its chip says which.
      library.setTweak(tweak.id, on: true)
      var scoped = tweak.recipe
      scoped.scope = TweakWhere(workspaceID: elsewhere.id)
      _ = library.changeTweak(tweak.id, to: scoped)
      try await ctx.waitUntil("hidden here", timeout: 3) { env.row(id) == nil && shown("buttonEditor.whenNeeded.command:\(id.rawValue)") }
      ctx.expectEqual(WhenNeededButton.all(app).first { $0.item == .command(id) }?.note, "only in \(elsewhere.title ?? "")",
                      "its chip names the workspace")

      // Deleted: its button goes with it.
      library.removeTweak(id: tweak.id)
      try await ctx.waitUntil("its button gone", timeout: 3) { !layout().topBar.contains(.command(id)) && !shown("buttonEditor.whenNeeded.command:\(id.rawValue)") }
      ctx.expect(layout().topBar.filter(\.isOwn).count == 3, "the others stay")
    }

    // The sidebar's top row, a third place: main's row by default (the
    // sidebar button and Ask Dew), customized where it is, in every state of the sidebar. Where Lazy Search's button was
    // (it went on 2026-12-05), one of the person's own stands at the row's end, Ask Dew in the top bar.
    s.test("your buttons: the sidebar's row is a third place: main's row by default, moves, a space, reset, narrow, hidden and floating sidebars",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = app.preferences.buttonLayout, savedScheme = app.preferences.colorScheme
      let sidebarLayout = E2ESidebarLayout(app.layout)
      defer {
        app.buttonEditing.done()
        app.preferences.buttonLayout = saved
        app.preferences.colorScheme = savedScheme
        app.updatePalette()
        sidebarLayout.restore(app.layout)
      }
      app.preferences.buttonLayout = .standard
      app.layout.leftPanelFloatingEnabled = false
      app.layout.leftPanelWidth = 260
      // One of the person's own at the row's end, a plain button as Lazy Search's was; Ask Dew in the top bar.
      let own = CommandID.copyLinkMainPage
      let ownItem = ButtonLayout.Item.command(own), ownID = "topbar.own.\(own.rawValue)"
      var ownInRow = ButtonLayout.dewAgentInTopBar
      ownInRow.add(own, to: .sidebar)
      @MainActor func shown(_ id: String) -> Bool { E2EViewFrames.frame(id, in: w) != nil }
      @MainActor func frame(_ id: String, _ what: String) async throws -> CGRect { try await ctx.visibleControl(id, in: w, what) }
      let layout = { app.preferences.buttonLayout }
      /// Where a button is as the drop sees it (`ButtonEditing`'s probes), in the window's points: the frame of one
      /// that just moved can be a step behind.
      @MainActor func dropFrame(_ item: ButtonLayout.Item, in place: ButtonLayout.Place, _ what: String) async throws -> CGRect {
        // Wait for any bar-slide animation to settle, then confirm the probe frame holds steady across reads.
        try await self.windowAtRest(ctx, "\(what) settled", in: w)
        let top = try await ctx.waitUntilSteady("\(what) laid out and still", timeout: 3, interval: 0.03, consecutiveReads: 3) {
          w.contentView?.layoutSubtreeIfNeeded()
          return app.buttonEditing.itemFrames(place)[item]
        }
        // From the content's top left there; the window's points (from its bottom left) for the input.
        let height = try ctx.unwrap(w.contentView?.bounds.height, "content height")
        return CGRect(x: top.minX, y: height - top.maxY, width: top.width, height: top.height)
      }
      /// A bar's button dragged (its own drag surface) to just inside another's left edge: it lands before that one.
      /// Both points are on screen, and `drawn` (the target's control as drawn, the copy on screen) is where the drop
      /// aims: a copy of a place off screen (the hidden floating panel's row) registering the frames would put the drop
      /// there.
      @MainActor func drag(_ item: ButtonLayout.Item, from source: ButtonLayout.Place, before target: ButtonLayout.Item,
                           in place: ButtonLayout.Place, drawn: String? = nil, _ what: String) async throws {
        let from = try await dropFrame(item, in: source, what), to = try await dropFrame(target, in: place, "where \(what) goes")
        let content = try ctx.unwrap(w.contentView?.bounds, "content bounds")
        for (point, name) in [(CGPoint(x: from.midX, y: from.midY), what), (CGPoint(x: to.midX, y: to.midY), "where \(what) goes")]
          where !content.contains(point) {
          throw E2EFailure(description: "\(name) is off screen: \(point) outside \(content)")
        }
        if let drawn {
          let seen = try ctx.unwrap(E2EViewFrames.frame(drawn, in: w), "\(drawn) on screen")
          let gap = hypot(seen.midX - to.midX, seen.midY - to.midY)
          if gap > 40 { throw E2EFailure(description: "the drop aims \(Int(gap)) pt from \(drawn) as drawn: \(to) vs \(seen)") }
        }
        let gesture = await E2EDragGesture.begin(at: NSPoint(x: from.midX + 4, y: from.midY + 4), in: w)
        await gesture.move(to: NSPoint(x: to.minX + 3, y: to.midY), duration: 0.4)
        await gesture.hover(0.2)
        await gesture.release()
      }
      /// The panel's Space dragged (the window's mouse watch) to just inside a button's left edge.
      @MainActor func dragSpace(before target: ButtonLayout.Item, in place: ButtonLayout.Place) async throws {
        w.contentView?.layoutSubtreeIfNeeded()
        let from = try await frame("buttonEditor.space", "the panel's Space"), to = try await dropFrame(target, in: place, "where the space goes")
        await E2EInput.drag(from: NSPoint(x: from.midX, y: from.midY), to: NSPoint(x: to.minX + 3, y: to.midY), in: w)
      }
      /// The frames of these controls as drawn now (the ones shown).
      @MainActor func drawn(_ ids: [String]) -> [String: CGRect] {
        Dictionary(uniqueKeysWithValues: ids.compactMap { id in E2EViewFrames.frame(id, in: w).map { (id, $0) } })
      }
      /// A "…" list's window showing `id`, once it has opened all the way (a popover grows in), and that control's frame
      /// in it.
      @MainActor func openList(_ id: String) async throws -> (NSWindow, CGRect) {
        let (list, _) = try await E2EWindowHelpers.frameInAnyWindow(ctx, id, timeout: 3)
        try await ctx.waitUntil("the list opened", timeout: 3) { list.frame.width >= 250 }
        try await self.windowAtRest(ctx, "the list settled", in: list)
        return (list, try ctx.unwrap(E2EViewFrames.frame(id, in: list), id))
      }
      @MainActor func captureBoth(_ name: String) async throws {
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
          ctx.capture(w, "\(name)-\(scheme.rawValue)")
        }
        app.preferences.colorScheme = savedScheme
        app.updatePalette()
      }

      let ids = try await ctx.workspace(d, "Sidebar row", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let tabID = try ctx.unwrap(UUID(uuidString: ids["a"]), "tab id")
      let tab = try ctx.unwrap(app.library.tab(withID: tabID), "tab")
      try await ctx.clickSettledRow(d, w, ids["a"])
      try await ctx.waitUntil("the page loaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }

      // By default the row is main's, exactly: the sidebar button, then Ask Dew at the end. No clean-up, no ⌘, no
      // Lazy Search.
      try await ctx.waitUntil("main's row", timeout: 3) {
        shown("topbar.sidebarToggle") && shown("topbar.dewAgent") && !shown("topbar.overflow.sidebar")
      }
      ctx.expectEqual(layout().sidebar, [.builtIn(.sidebarToggle), .builtIn(.dewAgent)], "the row's buttons")
      ctx.expect(!shown("topbar.cleanUp") && !shown("topbar.commandLine"), "no clean-up or Command Line in the row")
      let toggle = try await frame("topbar.sidebarToggle", "the sidebar button"), dewAgent = try await frame("topbar.dewAgent", "Ask Dew")
      ctx.expect(dewAgent.minX > toggle.maxX + 20, "Ask Dew at the row's end", "\(toggle.maxX) → \(dewAgent.minX)")

      // From here the row's last is one of the person's own, a plain button (Ask Dew in the top bar).
      app.preferences.buttonLayout = ownInRow
      try await ctx.waitUntil("the person's own at the row's end", timeout: 3) {
        shown(ownID) && layout().sidebar == [.builtIn(.sidebarToggle), ownItem]
      }

      // Hidden, the page's pill follows the row's last button on the band, its back button first (the Summarize button
      // off for now), never alone mid-bar where the hidden sidebar would end.
      let browser = try await ctx.readyBrowser(d, w, try ctx.unwrap(ids["a"], "tab id"))
      try await ctx.loadFixture(browser, "/nav/b.html")
      try await ctx.waitUntil("the page has back", timeout: 5) { shown("topbar.back") }
      app.layout.showLeftPanel = false
      try await ctx.waitUntil("the row on the band", timeout: 3) { app.layout.leftPanelWidth == 0 && shown(ownID) }
      try await self.windowAtRest(ctx, "row on band settled", in: w)
      let bandOwn = try await frame(ownID, "the row's last on the band")
      let bandPill = try ctx.unwrap(E2EViewFrames.frame("topbar.titleBar", in: w), "the page's pill")
      let bandBack = try await frame("topbar.back", "back on the band")
      ctx.expect((0..<20).contains(bandPill.minX - bandOwn.maxX), "the page's pill follows the row on the band", "\(bandOwn.maxX) → \(bandPill.minX)")
      ctx.expect(bandBack.minX - bandPill.minX < 4, "back leads the pill", "pill \(bandPill.minX), back \(bandBack.minX)")
      ctx.expect(!shown("topbar.summarize"), "no Summarize button (off for now)")
      ctx.capture(w, "buttons-sidebar-band-default")
      // Docked again (hidden, it would come back as the floating panel).
      app.layout.leftPanelFloatingEnabled = false
      app.layout.showLeftPanel = true
      try await ctx.waitUntil("the sidebar back", timeout: 3) { app.layout.leftPanelWidth > 0 && E2EViewFrames.frame("sidebar", in: w) != nil }
      try await self.windowAtRest(ctx, "docked sidebar back settled", in: w)

      // Customizing: nothing moves; a − on the person's own, none on the sidebar button.
      let rest = YourButtonsLayout.controls(in: w)
      env.run(.editButtons)
      try await ctx.waitUntil("the row is editable", timeout: 3) {
        app.buttonEditing.isEditing && shown("buttonEditor.remove.sidebar.\(ownItem.id)") && shown("buttonEditor.panel")
      }
      try await self.windowAtRest(ctx, "docked row customizing settled", in: w)
      YourButtonsLayout.expectSame(rest, in: w, ctx, "the docked sidebar's row and the bars")
      ctx.expect(!shown("buttonEditor.remove.sidebar.sidebarToggle"), "the sidebar button has no −")
      try await captureBoth("buttons-sidebar-customize")

      // Split screen's button into the row, before the person's own; a space between them; then theirs to the top bar.
      try await drag(.builtIn(.splitScreen), from: .topBar, before: ownItem, in: .sidebar, "the side page's button")
      try await ctx.waitUntil("in the row, before the person's own", timeout: 3) {
        layout().sidebar == [.builtIn(.sidebarToggle), .builtIn(.splitScreen), ownItem]
          && shown("buttonEditor.remove.sidebar.splitScreen") && !layout().topBar.contains(.builtIn(.splitScreen))
      }
      try await dragSpace(before: ownItem, in: .sidebar)
      try await ctx.waitUntil("a space between them, drawn", timeout: 3) {
        layout().sidebar.contains { $0.isSpace } && !E2EViewFrames.ids(prefix: "buttonEditor.remove.sidebar.space", in: w).isEmpty
      }
      try await captureBoth("buttons-sidebar-space")
      try await drag(ownItem, from: .sidebar, before: .builtIn(.focusMode), in: .topBar, "the person's own")
      try await ctx.waitUntil("the person's own leads the top bar", timeout: 3) {
        layout().topBar.first == ownItem && layout().sidebar == [.builtIn(.sidebarToggle), .builtIn(.splitScreen)]
      }
      // Reset: Dew's own row, Ask Dew back in it (its default place).
      let reset = try await frame("buttonEditor.reset", "Reset to default")
      await E2EInput.click(at: NSPoint(x: reset.midX, y: reset.midY), in: w)
      try await ctx.waitUntil("Dew's own row after Reset", timeout: 3) {
        layout().isStandard && layout().sidebar == [.builtIn(.sidebarToggle), .builtIn(.dewAgent)] && shown("topbar.dewAgent")
      }
      app.buttonEditing.done()
      try await ctx.waitUntil("customizing ended", timeout: 3) { !app.buttonEditing.isEditing }

      // The narrowest docked sidebar whose row has a "…" (`TopBar.wholeRowWidth`) with three of the person's own: the
      // last-placed fold into the row's "…", inside the sidebar; customizing keeps it so.
      for id: CommandID in [.pinMainPage, .renameMainPage, .copyLinkMainPage] { app.preferences.buttonLayout.add(id, to: .sidebar) }
      app.layout.leftPanelWidth = TopBar.wholeRowWidth
      try await ctx.waitUntil("the row's \"…\"", timeout: 3) { shown("topbar.overflow.sidebar") }
      try await self.windowAtRest(ctx, "narrow sidebar row settled", in: w)
      let overflow = try await frame("topbar.overflow.sidebar", "the row's \"…\"")
      let sidebarEdge = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w), "the sidebar").maxX
      ctx.expect(overflow.maxX <= sidebarEdge, "the row's \"…\" is on the sidebar", "\(overflow.maxX) of \(sidebarEdge)")
      ctx.expect(shown("topbar.dewAgent") && !shown("topbar.own.\(CommandID.copyLinkMainPage.rawValue)"), "Ask Dew stays, the last-placed folded")
      try await captureBoth("buttons-sidebar-narrow")
      let narrowRest = YourButtonsLayout.controls(in: w)
      env.run(.editButtons)
      try await ctx.waitUntil("customizing", timeout: 3) { app.buttonEditing.isEditing && shown("buttonEditor.panel") }
      try await self.windowAtRest(ctx, "narrow sidebar customizing settled", in: w)
      YourButtonsLayout.expectSame(narrowRest, in: w, ctx, "the narrow sidebar's row and the bars")
      try await captureBoth("buttons-sidebar-narrow-customize")
      // Its "…" holds the folded ones to edit.
      await E2EInput.click(at: NSPoint(x: overflow.midX, y: overflow.midY), in: w)
      let (list, _) = try await openList("buttonOverflow.remove.command:\(CommandID.copyLinkMainPage.rawValue)")
      ctx.capture(list, "buttons-sidebar-overflow-list-customize")
      list.orderOut(nil)
      app.buttonEditing.done()
      try await ctx.waitUntil("customizing ended", timeout: 3) { !app.buttonEditing.isEditing }

      // The narrowest sidebar (180 pt): no "…"; what has no room hides, Ask Dew (its glyph) stays, on the sidebar.
      app.layout.leftPanelWidth = LayoutState.minLeftPanelWidth
      try await ctx.waitUntil("the narrowest sidebar's row without its \"…\"", timeout: 3) {
        !shown("topbar.overflow.sidebar") && shown("topbar.dewAgent")
      }
      try await self.windowAtRest(ctx, "narrowest sidebar settled", in: w)
      let narrowest = try await frame("topbar.dewAgent", "Ask Dew at the narrowest")
      let narrowestEdge = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w), "the sidebar").maxX
      ctx.expect(narrowest.maxX <= narrowestEdge - Metrics.appMargin + 0.5, "Ask Dew ends inside the narrowest sidebar",
                 "\(narrowest.maxX) of \(narrowestEdge)")
      try await captureBoth("buttons-sidebar-narrowest")
      // Hidden: the row rides on the main card's band, folding as it would over the sidebar (its saved width).
      app.layout.showLeftPanel = false
      try await ctx.waitUntil("the row on the band", timeout: 3) {
        app.layout.leftPanelWidth == 0 && shown("topbar.sidebarToggle") && shown("topbar.overflow.sidebar")
      }
      try await self.windowAtRest(ctx, "narrowest band row settled", in: w)
      try await ctx.waitUntilSteady("narrowest band: the title's room", interval: 0.1) { [E2EViewFrames.frame("topbar.titleArea", in: w)] }
      let bandTitle = try ctx.unwrap(E2EViewFrames.frame("topbar.titleArea", in: w), "the page's title")
      ctx.expect(bandTitle.width >= ButtonFit.titleMinimum - 1, "the page's title keeps its room beside the band's row", "\(bandTitle.width) pt")
      ctx.capture(w, "buttons-sidebar-band")

      // Floating and shown: the panel's own row is the one customized (the strip's under it isn't), once. The person's own
      // again, so the band's row is it alone and the page's pill starts under the panel's row.
      app.preferences.buttonLayout = ownInRow
      app.layout.leftPanelFloatingEnabled = true
      app.layout.leftPanelWidth = 300
      app.layout.showLeftPanel = true
      try await ctx.waitUntil("the floating panel", timeout: 3) { app.layout.sidebarVisible && E2EViewFrames.frame("sidebar", in: w) != nil }
      try await self.windowAtRest(ctx, "floating panel settled", in: w)
      let floatingRest = YourButtonsLayout.controls(in: w)
      env.run(.editButtons)
      try await ctx.waitUntil("customizing", timeout: 3) { app.buttonEditing.isEditing && shown("buttonEditor.remove.sidebar.\(ownItem.id)") }
      try await self.windowAtRest(ctx, "floating panel customizing settled", in: w)
      let copies = E2EViewFrames.frames("buttonEditor.remove.sidebar.\(ownItem.id)", in: w)
      if copies.count != 1 { throw E2EFailure(description: "the sidebar's row is customizable \(copies.count) times: \(copies)") }
      YourButtonsLayout.expectSame(floatingRest, in: w, ctx, "the floating panel's row and the bars")
      // The page's pill starts under the panel (after the band's buttons): a drop on the panel's row goes to the row.
      let panelOwn = try ctx.unwrap(app.buttonEditing.itemFrames(.sidebar)[ownItem], "the person's own in the panel's row")
      let panelPoint = CGPoint(x: panelOwn.minX + 3, y: panelOwn.midY)
      ctx.expect(app.buttonEditing.barFrames[.titleBar]?.insetBy(dx: -8, dy: -10).contains(panelPoint) == true,
                 "the title bar's drop area runs under the panel's row there", "\(String(describing: app.buttonEditing.barFrames[.titleBar]))")
      let panelDrop = app.buttonEditing.target(at: panelPoint,
                                               for: .init(item: .builtIn(.focusMode), source: .topBar, location: .zero))
      ctx.expect(panelDrop == .bar(.sidebar, before: ownItem), "a drop on the panel's row lands in it, not in the title bar under it",
                 "\(panelDrop)")
      try await captureBoth("buttons-sidebar-floating-customize")
      app.buttonEditing.done()
      try await ctx.waitUntil("customizing ended", timeout: 3) { !app.buttonEditing.isEditing }

      // The floating panel hidden again: it stays mounted off screen; only the row in sight (on the band) is customized,
      // and a top-bar button dropped on it lands there.
      app.layout.showLeftPanel = false
      try await ctx.waitUntil("the panel hidden", timeout: 3) {
        app.layout.leftPanelWidth == 0 && E2EViewFrames.frame("topbar.sidebarToggle", in: w).map { $0.minX > 0 } == true
      }
      try await self.windowAtRest(ctx, "floating panel hidden settled", in: w)
      env.run(.editButtons)
      try await ctx.waitUntil("the band's row is editable", timeout: 3) { app.buttonEditing.isEditing && shown("buttonEditor.remove.sidebar.\(ownItem.id)") }
      try await self.windowAtRest(ctx, "band row customizing settled", in: w)
      let hiddenCopies = E2EViewFrames.frames("buttonEditor.remove.sidebar.\(ownItem.id)", in: w)
      if hiddenCopies.count != 1 { throw E2EFailure(description: "the sidebar's row is customizable \(hiddenCopies.count) times: \(hiddenCopies)") }
      try await drag(.builtIn(.dewAgent), from: .topBar, before: ownItem, in: .sidebar, drawn: ownID, "Dew Agent")
      try await ctx.waitUntil("Dew Agent in the band's row, before the person's own", timeout: 3) {
        let row = layout().sidebar
        guard let a = row.firstIndex(of: .builtIn(.dewAgent)), let l = row.firstIndex(of: ownItem) else { return false }
        return a < l && !layout().topBar.contains(.builtIn(.dewAgent))
      }
    }

    // A space dropped into the docked row after other drops sometimes wasn't drawn (about 1 in 5): the drop's
    // change was made in `withAnimation`, whose flush of what the drag left pending drew some views that then never saw
    // it. Ten rounds of the same drops, each drawn.
    s.test("your buttons: a space dropped into the docked row after other drops is drawn, every time", timeout: 150,
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = app.preferences.buttonLayout, savedScheme = app.preferences.colorScheme
      let sidebarLayout = E2ESidebarLayout(app.layout)
      defer {
        app.buttonEditing.done()
        app.preferences.buttonLayout = saved
        app.preferences.colorScheme = savedScheme
        app.updatePalette()
        sidebarLayout.restore(app.layout)
      }
      app.preferences.buttonLayout = .dewAgentInTopBar
      app.layout.leftPanelFloatingEnabled = false
      app.layout.leftPanelWidth = 260
      @MainActor func shown(_ id: String) -> Bool { E2EViewFrames.frame(id, in: w) != nil }
      @MainActor func frame(_ id: String, _ what: String) async throws -> CGRect { try await ctx.visibleControl(id, in: w, what) }
      let layout = { app.preferences.buttonLayout }
      /// Where a button is as the drop sees it (`ButtonEditing`'s probes), in the window's points: the frame of one
      /// that just moved can be a step behind.
      @MainActor func dropFrame(_ item: ButtonLayout.Item, in place: ButtonLayout.Place, _ what: String) async throws -> CGRect {
        // Wait for any bar-slide animation to settle, then confirm the probe frame holds steady across reads.
        try await self.windowAtRest(ctx, "\(what) settled", in: w)
        let top = try await ctx.waitUntilSteady("\(what) laid out and still", timeout: 3, interval: 0.03, consecutiveReads: 3) {
          w.contentView?.layoutSubtreeIfNeeded()
          return app.buttonEditing.itemFrames(place)[item]
        }
        // From the content's top left there; the window's points (from its bottom left) for the input.
        let height = try ctx.unwrap(w.contentView?.bounds.height, "content height")
        return CGRect(x: top.minX, y: height - top.maxY, width: top.width, height: top.height)
      }
      /// A bar's button dragged (its own drag surface) to just inside another's left edge: it lands before that one.
      /// Both points are on screen, and `drawn` (the target's control as drawn, the copy on screen) is where the drop
      /// aims: a copy of a place off screen (the hidden floating panel's row) registering the frames would put the drop
      /// there.
      @MainActor func drag(_ item: ButtonLayout.Item, from source: ButtonLayout.Place, before target: ButtonLayout.Item,
                           in place: ButtonLayout.Place, drawn: String? = nil, _ what: String) async throws {
        let from = try await dropFrame(item, in: source, what), to = try await dropFrame(target, in: place, "where \(what) goes")
        let content = try ctx.unwrap(w.contentView?.bounds, "content bounds")
        for (point, name) in [(CGPoint(x: from.midX, y: from.midY), what), (CGPoint(x: to.midX, y: to.midY), "where \(what) goes")]
          where !content.contains(point) {
          throw E2EFailure(description: "\(name) is off screen: \(point) outside \(content)")
        }
        if let drawn {
          let seen = try ctx.unwrap(E2EViewFrames.frame(drawn, in: w), "\(drawn) on screen")
          let gap = hypot(seen.midX - to.midX, seen.midY - to.midY)
          if gap > 40 { throw E2EFailure(description: "the drop aims \(Int(gap)) pt from \(drawn) as drawn: \(to) vs \(seen)") }
        }
        let gesture = await E2EDragGesture.begin(at: NSPoint(x: from.midX + 4, y: from.midY + 4), in: w)
        await gesture.move(to: NSPoint(x: to.minX + 3, y: to.midY), duration: 0.4)
        await gesture.hover(0.2)
        await gesture.release()
      }
      /// The panel's Space dragged (the window's mouse watch) to just inside a button's left edge.
      @MainActor func dragSpace(before target: ButtonLayout.Item, in place: ButtonLayout.Place) async throws {
        w.contentView?.layoutSubtreeIfNeeded()
        let from = try await frame("buttonEditor.space", "the panel's Space"), to = try await dropFrame(target, in: place, "where the space goes")
        await E2EInput.drag(from: NSPoint(x: from.midX, y: from.midY), to: NSPoint(x: to.minX + 3, y: to.midY), in: w)
      }
      /// The frames of these controls as drawn now (the ones shown).
      @MainActor func drawn(_ ids: [String]) -> [String: CGRect] {
        Dictionary(uniqueKeysWithValues: ids.compactMap { id in E2EViewFrames.frame(id, in: w).map { (id, $0) } })
      }
      /// A "…" list's window showing `id`, once it has opened all the way (a popover grows in), and that control's frame
      /// in it.
      @MainActor func openList(_ id: String) async throws -> (NSWindow, CGRect) {
        let (list, _) = try await E2EWindowHelpers.frameInAnyWindow(ctx, id, timeout: 3)
        try await ctx.waitUntil("the list opened", timeout: 3) { list.frame.width >= 250 }
        try await self.windowAtRest(ctx, "the list settled", in: list)
        return (list, try ctx.unwrap(E2EViewFrames.frame(id, in: list), id))
      }
      @MainActor func captureBoth(_ name: String) async throws {
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
          ctx.capture(w, "\(name)-\(scheme.rawValue)")
        }
        app.preferences.colorScheme = savedScheme
        app.updatePalette()
      }

      let ids = try await ctx.workspace(d, "Space loop", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let tabID = try ctx.unwrap(UUID(uuidString: ids["a"]), "tab id")
      let tab = try ctx.unwrap(app.library.tab(withID: tabID), "tab")
      try await ctx.clickSettledRow(d, w, ids["a"])
      try await ctx.waitUntil("the page loaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }

      // One of the person's own at the row's end (where Lazy Search's button was), Ask Dew in the top bar.
      let ownItem = ButtonLayout.Item.command(.copyLinkMainPage)
      var ownInRow = ButtonLayout.dewAgentInTopBar
      ownInRow.add(.copyLinkMainPage, to: .sidebar)
      var misses = 0
      for round in 0..<10 {
        app.preferences.buttonLayout = ownInRow
        try await ctx.waitUntil("round \(round) layout applied", timeout: 3) {
          shown("topbar.own.\(CommandID.copyLinkMainPage.rawValue)")
        }
        try await self.windowAtRest(ctx, "round \(round) reset", in: w)
        env.run(.editButtons)
        try await ctx.waitUntil("customizing", timeout: 3) { app.buttonEditing.isEditing && shown("buttonEditor.remove.sidebar.\(ownItem.id)") }
        try await self.windowAtRest(ctx, "round \(round) customizing", in: w)
        try await drag(.builtIn(.splitScreen), from: .topBar, before: ownItem, in: .sidebar, "the side page's button")
        try await ctx.waitUntil("split in row", timeout: 3) { layout().sidebar.contains(.builtIn(.splitScreen)) }
        try await dragSpace(before: .builtIn(.dewAgent), in: .topBar)
        try await ctx.waitUntil("top space", timeout: 3) { layout().topBar.contains { $0.isSpace } }
        try await dragSpace(before: ownItem, in: .sidebar)
        try await ctx.waitUntil("row space in layout", timeout: 3) { layout().sidebar.contains { $0.isSpace } }
        let drawnOK = await ctx.poll(timeout: 3, interval: 0.05) {
          E2EViewFrames.ids(prefix: "buttonEditor.remove.sidebar.space", in: w).count == 1
        }
        ctx.log("round \(round): drawn \(drawnOK)")
        if !drawnOK {
          misses += 1
          ctx.log("missed: layout \(layout().sidebar.map(\.id)), drawn \(E2EViewFrames.ids(prefix: "buttonEditor.remove.sidebar", in: w))")
          ctx.capture(w, "space-not-drawn-\(round)")
        }
        app.buttonEditing.done()
        try await ctx.waitUntil("done", timeout: 3) { !app.buttonEditing.isEditing }
      }
      ctx.expect(misses == 0, "every space drawn", "\(misses) of 10 missed")
    }

    // A download starting adds Downloads to the cluster, which keeps its buttons (keyed by how many
    // showed, the cluster was torn down and rebuilt: the focus button's layer, Dew Agent, the side page's button). And at the
    // window's least width with a wide sidebar, the right-hand buttons stay in the window (the page's row is cut instead).
    s.test("your buttons: a download starting keeps the top bar's buttons, and at the least width the buttons stay in the window",
           timeout: 90, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let saved = app.preferences.buttonLayout
      let frame = w.frame
      let sidebarLayout = E2ESidebarLayout(app.layout)
      defer {
        app.preferences.buttonLayout = saved
        w.setFrame(frame, display: true)
        sidebarLayout.restore(app.layout)
      }
      app.preferences.buttonLayout = .dewAgentInTopBar
      @MainActor func shown(_ id: String) -> Bool { E2EViewFrames.frame(id, in: w) != nil }
      let ids = try await ctx.workspace(d, "Download start", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      try await ctx.clickSettledRow(d, w, ids["a"])
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: ids["a"]), "tab id")), "tab")
      try await ctx.waitUntil("the page loaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }
      try await ctx.waitUntil("the standard buttons, no downloads", timeout: 3) {
        shown("topbar.focusMode") && shown("topbar.dewAgent") && shown("topbar.splitScreen") && !shown("topbar.downloads")
      }
      try await self.windowAtRest(ctx, "buttons before download", in: w)
      let kept = ["topbar.focusMode", "topbar.dewAgent", "topbar.splitScreen"]
      let before = Dictionary(uniqueKeysWithValues: kept.compactMap { id in E2EViewFrames.taggedView(id, in: w).map { (id, ObjectIdentifier($0)) } })
      ctx.expectEqual(before.count, kept.count, "each button's view found")
      let download = app.downloads.start(AccountDataSuites.RunningDownload())
      try await ctx.waitUntil("Downloads in the cluster", timeout: 3) { shown("topbar.downloads") }
      try await self.windowAtRest(ctx, "buttons during download", in: w)
      for id in kept {
        let now = E2EViewFrames.taggedView(id, in: w).map(ObjectIdentifier.init)
        ctx.expect(now != nil && now == before[id], "\(id) is the same view as a download starts", "rebuilt: \(now == nil ? "gone" : "a new view")")
      }
      ctx.capture(w, "buttons-download-started")
      download.state = .cancelled
      app.downloads.clearInactive()
      try await ctx.waitUntil("Downloads gone", timeout: 3) { !shown("topbar.downloads") }
      try await self.windowAtRest(ctx, "buttons after download", in: w)
      for id in kept {
        ctx.expect(E2EViewFrames.taggedView(id, in: w).map(ObjectIdentifier.init) == before[id], "\(id) is the same view as the download goes")
      }

      // The tightest rows a person gets, with a page with a video (Picture in Picture shows) and four of their own in each
      // bar: a 350 pt docked sidebar at the least width it stays docked (1000 pt: narrower, the window's small-window
      // mode floats it), and a 350 pt floating sidebar shown in the window's least width (700 pt). The right-hand
      // buttons and their "…" stay in the window at every width.
      for id: CommandID in [.pinMainPage, .renameMainPage, .copyLinkMainPage, .moveMainPage] { app.preferences.buttonLayout.add(id, to: .topBar) }
      for id: CommandID in [.duplicateMainPage, .findText, .newFolder, .zoomReset] { app.preferences.buttonLayout.add(id, to: .titleBar) }
      tab.liveState.hasVideo = true
      defer { tab.liveState.hasVideo = false }
      for (docked, from) in [(true, CGFloat(1000)), (false, CGFloat(700))] {
        for width in stride(from: from, through: from + 60, by: 10) {
          w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: width, height: frame.height), display: true)
          try await self.windowAtRest(ctx, "width \(Int(width)) frame", in: w)
          app.layout.leftPanelFloatingEnabled = !docked
          app.layout.showLeftPanel = true
          app.layout.leftPanelWidth = 350
          try await self.windowAtRest(ctx, "width \(Int(width)) sidebar", in: w)
          try await ctx.waitUntilSteady("width \(Int(width)): the right-hand buttons", interval: 0.1) {
            ["topbar.overflow.topBar", "topbar.focusMode", "topbar.dewAgent", "topbar.splitScreen"].map { E2EViewFrames.frames($0, in: w) }
          }
          let sidebar = docked ? "docked" : "floating"
          ctx.expect(app.layout.showLeftPanel && app.layout.leftPanelFloatingEnabled == !docked && app.layout.leftPanelWidth == 350,
                     "at \(Int(width)) pt the 350 pt sidebar is shown \(sidebar)")
          let content = try ctx.unwrap(w.contentView?.bounds.width, "content width")
          // Unclipped (`frames`): a control pushed past the window's edge shows as such.
          let cluster = ["topbar.overflow.topBar", "topbar.focusMode", "topbar.dewAgent", "topbar.splitScreen"]
            + [CommandID.pinMainPage, .renameMainPage, .copyLinkMainPage, .moveMainPage].map { "topbar.own.\($0.rawValue)" }
          let right = cluster.flatMap { E2EViewFrames.frames($0, in: w) }.map(\.maxX).max() ?? 0
          ctx.expect(right <= content + 0.5, "at \(Int(width)) pt, \(sidebar), the right-hand buttons are in the window", "\(right) of \(content)")
          ctx.expect(shown("topbar.overflow.topBar") || shown("topbar.splitScreen"), "at \(Int(width)) pt, \(sidebar), the right-hand buttons show")
          if width == from { ctx.capture(w, "buttons-least-width-\(sidebar)-sidebar") }
        }
      }
    }

    // Esc and ⏎ are the customizing window's only, never another window's or a modal's.
    s.test("your buttons: while one window customizes, ⏎ in another window's command bar runs that window's command",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let first = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(first.commandSystem?.env, "command environment")
      let windows = try ctx.unwrap(first.services.windows, "windows")
      let b = try await ctx.workspace(d, "Keys B", tree: [("b", [])], urls: [try ctx.fixture("/nav/b.html")])
      let workspaceB = try ctx.unwrap(first.library.workspaces.first { $0.id.uuidString == b.ws }, "workspace B")
      let tabB = try ctx.unwrap(first.library.tab(withID: try ctx.unwrap(UUID(uuidString: b["b"]), "tab id")), "page b")
      first.customizeButtons()
      try await ctx.waitUntil("the first window customizes", timeout: 3) { first.buttonEditing.isEditing }
      let second = windows.openWindow(showing: workspaceB, frame: NSRect(x: w.frame.minX + 60, y: w.frame.minY + 40, width: 900, height: 640))
      let w2 = try ctx.unwrap(second.window, "second window")
      ctx.onCleanup {
        env.modals.dismiss()
        if !second.isClosed { w2.close() }
        first.buttonEditing.done()
        if tabB.pinned { tabB.pinned = false }
      }
      try await ctx.waitUntil("the second window is the active one", timeout: 4) { windows.active === second }
      second.goToTab(tabB.id)
      try await ctx.waitUntil("the second window shows page b", timeout: 4) { second.focusedTab?.id == tabB.id }
      env.modals.present(.lazySearch(LazySearchRequest(filter: .command)))
      try await ctx.waitUntil("its command bar takes typing", timeout: 3) { w2.firstResponder is NSTextView }
      let field = try ctx.unwrap(w2.firstResponder as? NSTextView, "the command bar's field")
      field.insertText("pin page", replacementRange: field.selectedRange())
      let model = try ctx.unwrap(first.commandSystem?.currentLazySearchModel, "the command bar's model")
      try await ctx.waitUntil("Pin page is listed", timeout: 3) { model.flatOptions.contains { $0.title == "Pin page" } }
      // The first window's key watch lets the second window's ⏎ through, not to the first window. Handed a real event
      // for the second window: in background runs a pressed key reaches the key window only.
      let enter = try ctx.unwrap(WindowInput.keyEvent(.keyDown, key: .returnKey, modifiers: [], in: w2), "a ⏎ in the second window")
      ctx.expect(first.buttonEditing.handle(enter) === enter, "the first window's customizing passes the second window's ⏎ on")
      // What the command bar's ⏎ does: its highlighted row runs (here Pin page's).
      model.choose(at: try ctx.unwrap(model.flatOptions.firstIndex { $0.title == "Pin page" }, "Pin page's row"))
      try await ctx.waitUntil("⏎ ran Pin page in the second window", timeout: 4) { env.lastExecutedCommandID == .pinMainPage }
      env.run(.unpinMainPage)
      ctx.expect(first.buttonEditing.isEditing, "the first window still customizes")
      // The customizing window's own ⏎: the command bar's while it shows, else it ends customizing.
      let own = try ctx.unwrap(WindowInput.keyEvent(.keyDown, key: .returnKey, modifiers: [], in: w), "a ⏎ in the first window")
      env.modals.present(.lazySearch(LazySearchRequest(filter: .command)))
      ctx.expect(first.buttonEditing.handle(own) === own, "over the command bar, ⏎ is the command bar's")
      env.modals.dismiss()
      ctx.expect(first.buttonEditing.handle(own) == nil && !first.buttonEditing.isEditing, "with nothing over it, ⏎ ends customizing")
    }

    // The floating top bar (focus mode) is wiped by the card's edge as it comes and goes, never faded (faded, the
    // page ran over fading icons). The row and its buttons are one `TopBarRowLayout`, the view the
    // bar adds and removes, so the wipe is on it. Slowed to 2.5 s; frames captured for an eye, and Dew Agent's
    // button, wholly above the cut 80% of the way in, drawn at its full ink.
    s.test("your buttons: in focus mode the floating top bar's row is wiped in and out by the card's edge, not faded",
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = app.preferences.buttonLayout
      defer {
        app.layout.showTopBar = false
        app.layout.guideHoldsTopBar = false
        app.preferences.buttonLayout = saved
        if app.focus.focusMode { env.run(.focusMode) }
      }
      app.preferences.buttonLayout = .dewAgentInTopBar
      let ids = try await ctx.workspace(d, "Focus wipe", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let tab = try ctx.unwrap(UUID(uuidString: ids["a"]).flatMap { app.library.tab(withID: $0) }, "tab")
      try await ctx.clickSettledRow(d, w, ids["a"])
      // The page in front and loaded before focus mode: its card carries the title pill (copy link).
      do {
        try await ctx.waitUntil("the page in front and loaded", timeout: 10) {
          app.primaryTabID == tab.id && tab.liveState.loadState == .loaded(nil)
        }
      } catch {
        ctx.log("in front: \(app.primaryTabID == tab.id) (\(app.primaryTabID?.uuidString ?? "none")), load: \(tab.liveState.loadState), "
                + "sidebar: \(app.layout.sidebarVisible), focus mode: \(app.focus.focusMode), workspace: \(app.currentWorkspace?.title ?? "–")")
        throw error
      }
      if !app.focus.focusMode { env.run(.focusMode) }
      try await ctx.waitUntil("focus mode, the top bar hidden", timeout: 4) { app.focus.focusMode && !app.layout.currentShowTopBar }
      // The pointer well away from the top, so the edge reveal doesn't show or hide the bar itself.
      let content = try ctx.unwrap(w.contentView?.bounds, "content")
      await E2EInput.hover(to: NSPoint(x: content.midX, y: content.midY), in: w)
      try await self.windowAtRest(ctx, "focus mode at rest", in: w)
      // The darkest pixel in Dew Agent's button's frame: its icon's ink, the same at rest and under a wipe; a fade
      // lightens it.
      @MainActor func ink(_ image: CGImage?, _ rect: NSRect) -> Int? {
        guard let image else { return nil }
        let scale = CGFloat(image.width) / w.frame.width
        var darkest: Int?
        for x in stride(from: rect.minX + 2, to: rect.maxX - 2, by: 1) {
          for y in stride(from: rect.minY + 2, to: rect.maxY - 2, by: 1) {
            guard let p = E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: x, y: w.frame.height - y), scale: scale) else { continue }
            let v = (p.r + p.g + p.b) / 3
            darkest = min(darkest ?? v, v)
          }
        }
        return darkest
      }
      // Held as a guide holds it: the edge reveal hides a bar it didn't show once a pointer reading comes from below it.
      UISuites.holdTopBarSlowly(true, app: app)
      var frames: [(Double, CGImage?)] = []
      var elapsed = 0.0
      for at in [0.5, 1.25, 2.0] {
        await ctx.sleep(at - elapsed)  // capture 20%/50%/80% keyframes of the 2.5 s slow reveal.
        elapsed = at
        frames.append((at, ctx.capture(w, "focus-wipe-in-\(Int(at * 100))")))
      }
      try await self.windowAtRest(ctx, "top bar reveal finished", in: w)
      let button = try ctx.unwrap(E2EViewFrames.frame("topbar.dewAgent", in: w), "Dew Agent's button")
      let rest = ink(ctx.capture(w, "focus-wipe-shown"), button)
      let atEighty = ink(frames.last?.1, button)
      ctx.log("Dew Agent's button ink: at rest \(rest.map(String.init) ?? "–"), 80% in \(atEighty.map(String.init) ?? "–")")
      if let rest, let atEighty {
        ctx.expect(abs(rest - atEighty) <= 16, "80% into the reveal the button is drawn at its full ink (wiped, not faded)",
                   "\(atEighty) against \(rest) at rest")
      }
      UISuites.holdTopBarSlowly(false, app: app)
      elapsed = 0
      for at in [0.5, 1.25, 2.0] {
        await ctx.sleep(at - elapsed)  // capture 20%/50%/80% keyframes of the 2.5 s slow hide.
        elapsed = at
        let image = ctx.capture(w, "focus-wipe-out-\(Int(at * 100))")
        // 20% of the way out the button is still wholly above the cut.
        if at == 0.5, let rest, let early = ink(image, button) {
          ctx.expect(abs(rest - early) <= 16, "20% into the hiding the button is drawn at its full ink", "\(early) against \(rest) at rest")
        }
      }
      try await ctx.waitUntil("the bar hid", timeout: 3) { !app.layout.currentShowTopBar }
      try await self.windowAtRest(ctx, "top bar hide finished", in: w)
      ctx.expect(!app.layout.currentShowTopBar, "the bar hid")
    }

    // A floating top bar (focus mode) stays shown while customizing, and a drop lands.
    s.test("your buttons: in focus mode, customizing from the command bar shows the bars, they stay, and a drop lands",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = app.preferences.buttonLayout
      defer {
        app.buttonEditing.done()
        app.preferences.buttonLayout = saved
        if app.focus.focusMode { env.run(.focusMode) }
      }
      app.preferences.buttonLayout = .dewAgentInTopBar
      @MainActor func shown(_ id: String) -> Bool { E2EViewFrames.frame(id, in: w) != nil }
      let ids = try await ctx.workspace(d, "Focus buttons", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let tab = try ctx.unwrap(UUID(uuidString: ids["a"]).flatMap { app.library.tab(withID: $0) }, "tab")
      try await ctx.clickSettledRow(d, w, ids["a"])
      // The page in front and loaded before focus mode: its card carries the title pill (copy link).
      do {
        try await ctx.waitUntil("the page in front and loaded", timeout: 10) {
          app.primaryTabID == tab.id && tab.liveState.loadState == .loaded(nil)
        }
      } catch {
        ctx.log("in front: \(app.primaryTabID == tab.id) (\(app.primaryTabID?.uuidString ?? "none")), load: \(tab.liveState.loadState), "
                + "sidebar: \(app.layout.sidebarVisible), focus mode: \(app.focus.focusMode), workspace: \(app.currentWorkspace?.title ?? "–")")
        throw error
      }
      if !app.focus.focusMode { env.run(.focusMode) }
      try await ctx.waitUntil("focus mode, the top bar hidden", timeout: 4) { app.focus.focusMode && !app.layout.currentShowTopBar }
      env.run(.editButtons)
      try await ctx.waitUntil("customizing shows the bars", timeout: 3) {
        app.buttonEditing.isEditing && app.layout.currentShowTopBar && shown("topbar.dewAgent") && shown("buttonEditor.panel")
      }
      // The pointer goes down to the panel, away from the top: the bar stays.
      let panel = try ctx.unwrap(E2EViewFrames.frame("buttonEditor.panel", in: w), "the panel")
      await E2EInput.hover(to: NSPoint(x: panel.midX, y: panel.minY + 10), in: w)
      _ = await ctx.poll(timeout: 0.8) { !app.layout.currentShowTopBar || !shown("topbar.dewAgent") }
      ctx.expect(app.layout.currentShowTopBar && shown("topbar.dewAgent"), "the top bar stays while customizing")
      ctx.capture(w, "buttons-customize-focus-mode")
      // A drop lands: Dew Agent into the title bar.
      let dewAgent = try ctx.unwrap(E2EViewFrames.frame("topbar.dewAgent", in: w), "Dew Agent")
      let link = try ctx.unwrap(E2EViewFrames.frame("topbar.button.link", in: w), "copy link")
      await E2EInput.drag(from: NSPoint(x: dewAgent.midX, y: dewAgent.midY), to: NSPoint(x: link.minX + 3, y: link.midY), in: w)
      try await ctx.waitUntil("Dew Agent is in the title bar", timeout: 3) { app.preferences.buttonLayout.place(of: .dewAgent) == .titleBar }
    }

    // The title pill folding its buttons as the docked sidebar came back (a narrow window widened, the shell's fastSnap)
    // drew the fold it switched to from `ViewThatFits`'s unplaced place: the title's click area 2^45 pt wide at x −2^44
    // (AppKit's clamp of an infinite frame), off the window for about 0.3 s.
    s.test("your buttons: as the title pill folds and unfolds with the sidebar coming back, every view stays laid out where it goes, and its hover still fades",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let panel = app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      let frame = w.frame
      let page = try await LagPage.red(ctx, d, w, "Folded pill")
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.tabs.contains { d.e2eBrowser(tabID: $0.id.uuidString)?.view === page } },
                                     "the page's workspace")
      let tabID = try ctx.unwrap(workspace.tabs.first { d.e2eBrowser(tabID: $0.id.uuidString)?.view === page }, "the page").id
      ctx.onCleanup {
        w.setFrame(frame, display: true)
        workspace.liveState.focusedOn = .primary
        if panel.isShowingOrOpening { app.toggleSplitScreen() }
        panel.sideViewType = wasType
        panel.showing = wasShowing
      }
      // Docked: the sidebar comes back as the window widens past the small-window width, on the shell's animation.
      let restoreSidebar = LagLayout.dock(app)
      ctx.onCleanup { restoreSidebar() }
      try await self.windowAtRest(ctx, "sidebar docked", in: w)
      /// The pill's "…": shown while it has folded.
      @MainActor func folded() -> Bool { E2EViewFrames.frame("topbar.overflow.titleBar", in: w) != nil }
      /// The window by its corner to 600 × 380 pt and set back to its size: whether the pill folded while narrow, and
      /// unfolded with the docked sidebar back once wide.
      @MainActor func narrowAndBack() async throws -> (folded: Bool, unfolded: Bool, docked: Bool) {
        let inside = w.contentRect(forFrameRect: w.frame).size
        _ = await LagInput.dragCorner(of: w, dx: 600 - inside.width, dy: inside.height - 380)
        try await self.windowAtRest(ctx, "window narrowed", in: w)
        // The pill folds and unfolds in a later layout, with nothing in motion.
        let narrow = await ctx.poll(timeout: 0.8) { folded() }
        w.setFrame(frame, display: true)
        try await ctx.waitUntil("sidebar docked back", timeout: 3) {
          app.layout.showLeftPanel && !app.layout.leftPanelFloatingEnabled
        }
        try await self.windowAtRest(ctx, "window widened", in: w)
        let unfolded = await ctx.poll(timeout: 0.8) { !folded() }
        return (narrow, unfolded, app.layout.showLeftPanel && !app.layout.leftPanelFloatingEnabled)
      }
      // The side panel and split screen phases fold the pill while narrow and unfold it as the sidebar comes back: they
      // test a fold. One page alone doesn't fold at the window's least width: with the sidebar hidden the pill follows
      // the band's buttons and keeps room to spare, also with four of the person's own buttons in each bar.
      // It still narrows and widens, and is checked for views laid out at absurd places.
      let outcome = Outcomes()
      let phases: [(String, @MainActor () async throws -> Void)] = [
        ("one page", { outcome.by["one page"] = try await narrowAndBack() }),
        ("side panel", {
          panel.sideViewType = .home
          if !panel.showing { panel.showing = true }
          try await ctx.waitUntil("the side panel shows", timeout: 5) { panel.showing }
          try await self.windowAtRest(ctx, "side panel settled", in: w)
          outcome.by["side panel"] = try await narrowAndBack()
        }),
        ("split screen", {
          let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                          displayInSideView: true), "side page")
          try await ctx.waitUntil("the split screen shows the side page", timeout: 10) {
            panel.showing && d.e2eBrowser(tabID: side.id.uuidString)?.view.window === w
          }
          try await self.windowAtRest(ctx, "split screen settled", in: w)
          outcome.by["split screen"] = try await narrowAndBack()
        }),
      ]
      for (name, run) in phases {
        let bad = try await WindowLayoutScan.during(w, run)
        ctx.expect(bad.isEmpty, "\(name): no view laid out at an infinite or absurd place", bad.joined(separator: "; "))
        let o = outcome.by[name]
        ctx.log("\(name): folded while narrow \(o?.folded == true), unfolded once wide \(o?.unfolded == true), sidebar docked \(o?.docked == true)")
        ctx.expect(o?.docked == true, "\(name): the sidebar came back docked")
        if name == "one page" {
          ctx.expect(o?.unfolded == true, "\(name): the pill shows all its buttons once wide", "unfolded \(o?.unfolded == true)")
        } else {
          ctx.expect(o?.folded == true && o?.unfolded == true, "\(name): the pill folded while narrow and unfolded as the sidebar came back",
                     "folded \(o?.folded == true), unfolded \(o?.unfolded == true)")
        }
      }

      // Reload stays steady at rest beside Back/Forward, and hovering the title lights the title's hover plate without
      // moving Reload.
      let away = try ctx.unwrap(page.superview.map { $0.convert(NSPoint(x: page.frame.midX, y: page.frame.midY), to: nil) }, "the page")
      let pill = try ctx.unwrap(E2EViewFrames.tagged("topbar.titleBar", in: w)?.view.superview as? TitlePill, "main title pill")
      var hoveredCheck: (titleBefore: Double, titleAfter: Double, reloadBefore: CGRect, reloadAfter: CGRect)?
      for attempt in 1...3 where hoveredCheck == nil {
        await E2EInput.hover(to: away, in: w)
        _ = await ctx.poll(timeout: 1) { !pill.isTitleHovered }
        try await self.windowAtRest(ctx, "hover \(attempt) away", in: w)
        let title = try ctx.unwrap(UIAnchors.frame("topbar.title.\(tabID.uuidString)", in: w), "the title")
        let titleArea = try ctx.unwrap(E2EViewFrames.frame("topbar.titleArea", in: w), "the title hover area")
        // Sample the 8 pt left plate padding inside `titleArea` clear of the favicon and title text so a brightness
        // shift proves the hover plate itself painted (not just brighter text ink).
        let plateMargin = NSRect(x: titleArea.minX + 1, y: titleArea.minY + 4,
                                 width: max(2, title.minX - titleArea.minX - 2), height: max(4, titleArea.height - 8))
        let reloadBefore = try ctx.unwrap(E2EViewFrames.frame("topbar.button.arrow.clockwise", in: w), "steady reload at rest")
        let before = try ctx.unwrap(ctx.capture(w, "hover \(attempt) before"), "a capture")
        await E2EInput.hover(to: NSPoint(x: title.midX, y: title.midY), in: w)
        _ = await ctx.poll(timeout: 1) { pill.isTitleHovered }
        try await self.windowAtRest(ctx, "hover \(attempt) on title", in: w)
        guard pill.isTitleHovered else {
          ctx.log("hover \(attempt): title hover did not settle")
          continue
        }
        let reloadAfter = try ctx.unwrap(E2EViewFrames.frame("topbar.button.arrow.clockwise", in: w), "steady reload while hovered")
        let after = try ctx.unwrap(ctx.capture(w, "hover \(attempt) after"), "a capture")
        hoveredCheck = (WindowLayoutScan.luma(before, plateMargin, in: w), WindowLayoutScan.luma(after, plateMargin, in: w), reloadBefore, reloadAfter)
      }
      let hover = try ctx.unwrap(hoveredCheck, "title hover plate settled with steady reload")
      ctx.log(String(format: "hover: title luma %.2f → %.2f, reload before %@ after %@",
                     hover.titleBefore, hover.titleAfter, NSStringFromRect(hover.reloadBefore), NSStringFromRect(hover.reloadAfter)))
      ctx.expect(abs(hover.reloadAfter.minX - hover.reloadBefore.minX) <= 0.5 && abs(hover.reloadAfter.width - hover.reloadBefore.width) <= 0.5,
                 "reload stays steady at rest and on title hover",
                 "\(NSStringFromRect(hover.reloadBefore)) → \(NSStringFromRect(hover.reloadAfter))")
      ctx.expect(abs(hover.titleAfter - hover.titleBefore) > 0.5, "hovering the title lights its hover plate",
                 String(format: "%.2f → %.2f", hover.titleBefore, hover.titleAfter))
    }

    // At no width may what folds flip back and forth (a risk over an 8 pt band, with a download's group).
    s.test("your buttons: stepping a narrow window's width 1 pt at a time, what folds holds still at every width",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let saved = app.preferences.buttonLayout
      let frame = w.frame
      let download = app.downloads.start(AccountDataSuites.RunningDownload())
      defer {
        app.preferences.buttonLayout = saved
        w.setFrame(frame, display: true)
        download.state = .cancelled
        app.downloads.clearInactive()
      }
      let ids = try await ctx.workspace(d, "Sweep", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      try await ctx.clickSettledRow(d, w, ids["a"])
      // Loaded first: a page that finishes loading mid-sweep brings its summary button into the pill, a real change.
      let sweepTab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: ids["a"]), "tab id")), "tab")
      try await ctx.waitUntil("the page loaded", timeout: 10) { sweepTab.liveState.loadState == .loaded(nil) }
      try await self.windowAtRest(ctx, "sweep ready", in: w)
      let own: [CommandID] = [.pinMainPage, .renameMainPage, .copyLinkMainPage, .moveMainPage]
      app.preferences.buttonLayout = .dewAgentInTopBar
      for id in own {
        app.preferences.buttonLayout.add(id, to: .topBar)
        app.preferences.buttonLayout.add(id, to: .titleBar)
      }
      @MainActor func folds() -> String {
        let top = ["topbar.focusMode", "topbar.dewAgent", "topbar.downloads", "topbar.splitScreen"] + own.map { "topbar.own.\($0.rawValue)" }
          + ["topbar.overflow.topBar", "topbar.button.link"] + own.map { "topbar.button.own.\($0.rawValue)" } + ["topbar.overflow.titleBar"]
        return top.map { E2EViewFrames.frame($0, in: w) != nil ? "1" : "0" }.joined()
      }
      /// What folds at `width`, once settled.
      @MainActor func settled(at width: CGFloat) async -> String {
        w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: width, height: frame.height), display: true)
        var first = folds(), still = 0
        _ = await ctx.poll(timeout: 2, interval: 0.1) {
          let now = folds()
          still = now == first ? still + 1 : 0
          first = now
          return still > 3
        }
        return first
      }
      // Where a fold happens, found in 10 pt steps from the window's least width (where it is depends on the bar's
      // controls): the sweep goes 1 pt at a time across it.
      var boundary: CGFloat?
      // (From 600: the sidebar's row lost Lazy Search's button, so the first fold comes about its width narrower.)
      var last = await settled(at: 600)
      for width in stride(from: CGFloat(610), through: 1000, by: 10) {
        let now = await settled(at: width)
        if now != last { boundary = width; break }
        last = now
      }
      let around = try ctx.unwrap(boundary, "a fold between 600 and 1000 pt")
      var states = Set<String>()
      for width in stride(from: around - 20, through: around + 10, by: 1) {
        w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: width, height: frame.height), display: true)
        // Settled first (in a background run a resize can take a few frames to reach the bar): then it must hold.
        var first = folds(), still = 0
        _ = await ctx.poll(timeout: 2, interval: 0.1) {
          let now = folds()
          still = now == first ? still + 1 : 0
          first = now
          return still > 3
        }
        if still <= 3 { try ctx.fail("at \(Int(width)) pt what folds never settled") }
        states.insert(first)
        var drifted: String?
        _ = await ctx.poll(timeout: 0.5, interval: 0.05) {
          let now = folds()
          if now != first { drifted = now; return true }
          return false
        }
        if let now = drifted { try ctx.fail("at \(Int(width)) pt what folds changed by itself: \(first) → \(now)") }
      }
      ctx.log("fold states across \(Int(around - 20))–\(Int(around + 10)) pt: \(states.sorted())")
      ctx.expect(states.count >= 2, "the sweep crossed at least one fold", "\(states.count) state(s)")
    }

    // A pixel census (24 Nov): after a 760 pt window with the person's own buttons went back to 1200 pt and
    // Dew's buttons in one turn, the top bar's right-hand buttons stayed gone, "…" and all, until light or dark changed.
    // Both ways back: the layout and the width together (as that test's cleanup), and the width alone with the docked
    // sidebar coming back on the shell's animation (as a person drags the window).
    s.test("your buttons: a window made narrow and then wide again shows the top bar's right-hand buttons again at once",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let saved = app.preferences.buttonLayout
      let savedScheme = app.preferences.colorScheme
      let frame = w.frame
      ctx.onCleanup {
        app.preferences.buttonLayout = saved
        app.preferences.colorScheme = savedScheme
        app.updatePalette()
        w.setFrame(frame, display: true)
      }
      let ids = try await ctx.workspace(d, "Wide again", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      try await ctx.clickSettledRow(d, w, ids["a"])
      app.preferences.buttonLayout = .dewAgentInTopBar
      app.preferences.colorScheme = .light
      app.updatePalette()
      let wide = NSRect(x: frame.minX, y: frame.maxY - frame.height, width: 1200, height: frame.height)
      w.setFrame(wide, display: true)
      try await self.waitAppearance(ctx, in: w, dark: false)
      var withOwn = ButtonLayout.dewAgentInTopBar
      let own: [CommandID] = [.pinMainPage, .renameMainPage, .copyLinkMainPage, .moveMainPage]
      for id in own {
        withOwn.add(id, to: .topBar)
        withOwn.add(id, to: .titleBar)
      }
      let builtIns = ["topbar.focusMode", "topbar.dewAgent", "topbar.splitScreen"]
      /// The right-hand buttons drawn in the window: each built-in's frame inside it, on the top bar.
      @MainActor func drawn() -> [String: NSRect] {
        builtIns.reduce(into: [:]) { out, id in
          let top = (w.contentView?.bounds.height ?? 0) - Metrics.topBarHeight
          if let f = E2EViewFrames.visibleFrame(id, in: w), f.width >= 20, f.midY > top { out[id] = f }
        }
      }
      /// The top bar's buttons fold into a "…": its own, or the page's row's right before them, which lists them after its
      /// own while the bar draws none.
      @MainActor func overflow() -> Bool {
        if E2EViewFrames.frame("topbar.overflow.topBar", in: w) != nil { return true }
        var view = E2EViewFrames.tagged("topbar.overflow.titleBar", in: w)?.view
        while let v = view, !(v is TitlePill) { view = v.superview }
        return (view as? TitlePill).map { !$0.barFolded.isEmpty } ?? false
      }
      /// The cluster is as wide as what it draws: every button and its "…" inside its frame (its width is worked out, not
      /// measured, `TopBarRightButtons.width`).
      @MainActor func expectInsideCluster(_ phase: String) {
        guard let cluster = E2EViewFrames.frame("topbar.buttons", in: w) else {
          ctx.expect(false, "\(phase): the cluster's frame")
          return
        }
        for id in builtIns + ["topbar.overflow.topBar"] + own.map({ "topbar.own.\($0.rawValue)" }) {
          guard let f = E2EViewFrames.frame(id, in: w) else { continue }
          ctx.expect(f.minX >= cluster.minX - 0.5 && f.maxX <= cluster.maxX + 0.5, "\(phase): \(id) is inside the cluster",
                     "\(NSStringFromRect(f)) in \(NSStringFromRect(cluster))")
        }
      }
      /// The right end of the top bar, where the buttons are (in window points), and its mean luma in a capture now.
      @MainActor func clusterLuma(_ name: String) -> Double? {
        guard let content = w.contentView?.bounds else { return nil }
        let rect = NSRect(x: content.maxX - 150, y: content.maxY - Metrics.topBarHeight + 8, width: 135, height: Metrics.topBarHeight - 12)
        return ctx.capture(w, name).map { WindowLayoutScan.luma($0, rect, in: w) }
      }
      await E2EInput.hover(to: NSPoint(x: w.frame.width * 0.5, y: w.frame.height * 0.5), in: w)
      try await self.windowAtRest(ctx, "hover away settled", in: w)
      try ctx.require(drawn().count == builtIns.count, "at 1200 pt the right-hand buttons show", "\(drawn().keys.sorted())")
      let reference = clusterLuma("wide-before")

      /// After `back`, the buttons are drawn again within a second, and stay.
      @MainActor func expectBack(_ phase: String) async {
        var seen: [String: NSRect] = [:]
        _ = await ctx.poll(timeout: 1, interval: 0.05) {
          seen = drawn()
          return seen.count == builtIns.count
        }
        ctx.log("\(phase): drawn \(seen.keys.sorted()), \"…\" \(overflow()), frames \(builtIns.map { E2EViewFrames.frames($0, in: w).map(NSStringFromRect) })")
        ctx.expect(seen.count == builtIns.count, "\(phase): focus mode, Dew Agent and the side page's button are back in the top bar within a second",
                   "drawn: \(seen.keys.sorted())")
        _ = await ctx.poll(timeout: 0.6) { drawn().count < builtIns.count }
        ctx.expect(drawn().count == builtIns.count, "\(phase): and they stay", "drawn: \(drawn().keys.sorted())")
        ctx.expect(!overflow(), "\(phase): nothing folded into a \"…\" at 1200 pt")
        expectInsideCluster(phase)
        // As wide as what it draws, not just around it: its first and last buttons at its edges.
        if let cluster = E2EViewFrames.frame("topbar.buttons", in: w), let first = drawn()["topbar.focusMode"],
           let last = drawn()["topbar.splitScreen"] {
          ctx.expect(abs(first.minX - cluster.minX) <= 0.5 && abs(last.maxX - cluster.maxX) <= 0.5,
                     "\(phase): the cluster ends at its first and last buttons", "\(NSStringFromRect(first))…\(NSStringFromRect(last)) in \(NSStringFromRect(cluster))")
        }
        if let reference, let now = clusterLuma("\(phase)-after") {
          ctx.expect(abs(now - reference) < 2, "\(phase): the buttons' corner looks as it did before the window narrowed",
                     String(format: "mean luma %.2f, before %.2f", now, reference))
        }
      }

      // 1. The layout and the width at once, both ways (the census's test and its cleanup), with light and dark changing
      // while narrow (as it did) and light again before it widened.
      let bad1 = try await WindowLayoutScan.during(w) {
        app.preferences.buttonLayout = withOwn
        // 640 pt: with the sidebar hidden the page's pill follows the band's buttons, and at 760 pt
        // four of the person's own and the title's least width all fit.
        w.setFrame(NSRect(x: wide.minX, y: wide.minY, width: 640, height: wide.height), display: true)
        try await self.windowAtRest(ctx, "640 pt settled", in: w)
        _ = await ctx.poll(timeout: 0.8) { overflow() }  // Folds in a later layout, with nothing in motion.
        try await ctx.waitUntilSteady("640 pt: the right-hand buttons", interval: 0.1) {
          (builtIns + ["topbar.overflow.topBar", "topbar.buttons"]).map { E2EViewFrames.frames($0, in: w) }
        }
        ctx.expect(overflow(), "at 640 pt with four of the person's own, the top bar folds into a \"…\"")
        expectInsideCluster("640 pt")
        for scheme in [ColorSchemeSetting.dark, .light] {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
        }
        app.preferences.buttonLayout = .dewAgentInTopBar
        w.setFrame(wide, display: true)
        await expectBack("layout and width together")
      }
      ctx.expect(bad1.isEmpty, "layout and width together: no view laid out at an infinite or absurd place", bad1.joined(separator: "; "))

      // 2. The width alone, the person's own buttons kept, with the sidebar docked: narrower than the small-window width
      // it floats, and it docks again on the shell's animation as the window widens.
      let restoreSidebar = LagLayout.dock(app)
      ctx.onCleanup { restoreSidebar() }
      app.preferences.buttonLayout = withOwn
      try await self.windowAtRest(ctx, "docked sidebar withOwn settled", in: w)
      let bad2 = try await WindowLayoutScan.during(w) {
        w.setFrame(NSRect(x: wide.minX, y: wide.minY, width: 640, height: wide.height), display: true)
        try await self.windowAtRest(ctx, "docked 640 pt settled", in: w)
        _ = await ctx.poll(timeout: 0.8) { overflow() }  // As above.
        ctx.expect(overflow(), "docked sidebar, 640 pt: the top bar folds into a \"…\"")
        w.setFrame(wide, display: true)
        try await ctx.waitUntil("the sidebar docked again", timeout: 3) {
          app.layout.showLeftPanel && !app.layout.leftPanelFloatingEnabled
        }
        try await self.windowAtRest(ctx, "docked 1200 pt settled", in: w)
        ctx.expect(app.layout.showLeftPanel && !app.layout.leftPanelFloatingEnabled, "the sidebar docked again")
        var seen: [String: NSRect] = [:]
        _ = await ctx.poll(timeout: 1, interval: 0.05) {
          seen = drawn()
          return seen.count == builtIns.count
        }
        ctx.log("width alone: drawn \(seen.keys.sorted()), \"…\" \(overflow())")
        // With the sidebar docked and four of their own, some of theirs may still fold at 1200 pt: Dew's, placed first, show.
        ctx.expect(seen.count == builtIns.count, "width alone: focus mode, Dew Agent and the side page's button are back in the top bar",
                   "drawn: \(seen.keys.sorted()), \"…\" \(overflow())")
        expectInsideCluster("width alone")
      }
      ctx.expect(bad2.isEmpty, "width alone: no view laid out at an infinite or absurd place", bad2.joined(separator: "; "))
    }

    // The top bar's popovers take the window's light or dark, not the page band's.
    s.test("your buttons: the site settings popover is in the window's light or dark over a dark or a light page",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let savedScheme = app.preferences.colorScheme
      defer { app.preferences.colorScheme = savedScheme; app.updatePalette() }
      for (page, scheme) in [("/theme/night.html", ColorSchemeSetting.light), ("/theme/none.html", .dark)] {
        let ids = try await ctx.workspace(d, "Popover \(scheme.rawValue)", tree: [("t", [])], urls: [try ctx.fixture(page)])
        let tabID = try ctx.unwrap(UUID(uuidString: ids["t"]), "tab id")
        try await ctx.clickSettledRow(d, w, ids["t"])
        let tab = try ctx.unwrap(app.library.tab(withID: tabID), "tab")
        try await ctx.waitUntil("the page loaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }
        app.preferences.colorScheme = scheme
        app.updatePalette()
        try await self.waitAppearance(ctx, in: w, dark: scheme == .dark)
        NotificationCenter.default.post(name: TitlePill.showSiteSettings, object: tabID)
        let (popover, _) = try await E2EWindowHelpers.frameInAnyWindow(ctx, "topbar.sitePreferences", timeout: 3)
        try await self.windowAtRest(ctx, "site settings popover settled", in: popover)
        let dark = popover.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ctx.log("\(page) in \(scheme.rawValue): band \(PaneToolbarTint.main(app, palette: app.palette).colorScheme.map { "\($0)" } ?? "none"), popover \(popover.effectiveAppearance.name.rawValue)")
        ctx.expect(dark == (scheme == .dark), "\(page) in the \(scheme.rawValue) theme: the popover is \(scheme.rawValue)", dark ? "dark" : "light")
        ctx.capture(w, "site-settings-window-\(scheme.rawValue)")
        ctx.capture(popover, "site-settings-popover-\(scheme.rawValue)")
        // A window capture draws this see-through popover flat gray whatever its appearance: the check above is the proof.
        popover.close()
        try await ctx.waitUntil("site settings popover closed", timeout: 2) { !popover.isVisible }
      }
    }

    // `dew buttons` (and Dew Agent's buttons tool, which runs it after its card): the same layout Customize Buttons sets, with
    // a toast and its Undo; its refusals; a change through dew mcp is the person's, and Dew Agent's only with its card's yes.
    s.test("your buttons: dew buttons add puts Pin page in the top bar and Undo takes it back; through dew mcp too, and Dew Agent's with no toast of its own",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = app.preferences.buttonLayout
      defer { app.preferences.buttonLayout = saved }
      app.preferences.buttonLayout = .standard
      let ids = try await ctx.workspace(d, "Buttons CLI", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      try await ctx.clickRow(d, w, ids["a"])
      let commands = DewCommands(appDelegate: delegate)
      @MainActor func dew(_ argv: String..., mcp: Bool = false) async -> (status: Int32, stdout: String, stderr: String) {
        let response = await commands.handle(DewRequest(argv: argv, cwd: NSTemporaryDirectory(), json: false, client: mcp ? DewRequest.agentToolClient : nil))
        return (response.exitCode, response.stdout, response.stderr)
      }
      let pin = CommandID.pinMainPage
      let ownID = "topbar.own.\(pin.rawValue)"

      let listed = await dew("buttons")
      ctx.expect(listed.status == 0 && listed.stdout.contains("Top bar (top): Focus mode, Downloads (when needed), Side page")
                 && listed.stdout.contains("Hidden: none"), "dew buttons lists each place", listed.stdout + listed.stderr)

      let added = await dew("buttons", "add", "Pin", "page")
      try ctx.require(added.status == 0, "dew buttons add Pin page", added.stderr)
      ctx.expectEqual(added.stdout, "Added Pin page to the top bar", "it says what changed")
      ctx.expectEqual(app.preferences.buttonLayout.topBar.last, .command(pin), "Pin page at the top bar's end")
      try await ctx.waitUntil("its button drawn in the top bar", timeout: 3) { E2EViewFrames.frame(ownID, in: w) != nil }
      ctx.expect(app.toasts.visibleToasts.contains { $0.title == "Added Pin page to the top bar" && $0.action?.title == "Undo" },
                 "a toast with Undo", app.toasts.visibleToasts.map(\.title).joined(separator: ", "))
      ctx.capture(w, "dew-buttons-added")
      // Undo (the toast's, ⌘Z's command) takes it back.
      env.run(.undoLastAction)
      try await ctx.waitUntil("Undo took it back", timeout: 3) { app.preferences.buttonLayout == .standard && E2EViewFrames.frame(ownID, in: w) == nil }

      // The rules Customize Buttons keeps, in words; what's already so changes nothing and isn't a failure.
      let sidebar = await dew("buttons", "hide", "sidebar")
      ctx.expect(sidebar.status == 1 && sidebar.stderr.contains("can't be hidden"), "the sidebar button stays", sidebar.stderr)
      let back = await dew("buttons", "move", "back and forward", "--in", "top")
      ctx.expect(back.status == 1 && back.stderr.contains("stay at the title bar's left"), "back and forward stay", back.stderr)
      let shown = await dew("buttons", "show", "downloads")
      ctx.expect(shown.status == 0 && shown.stdout.contains("Nothing changed"), "already shown: nothing to do", shown.stdout + shown.stderr)
      let bad = await dew("buttons", "add", "Pin", "page", "--in", "menu")
      ctx.expectEqual(bad.status, 2, "--in takes top, pill, sidebar, sidebar-bottom, sidebar-actions or page-row")
      let moved = await dew("buttons", "move", "Focus", "mode", "--in", "pill", "--after", "reload")
      // After reload, past copy link: copy link starts the pill's right-hand side.
      ctx.expect(moved.status == 0 && app.preferences.buttonLayout.titleBar == [.builtIn(.backForward), .builtIn(.reload), .builtIn(.copyLink), .builtIn(.focusMode)],
                 "move into the pill after reload", moved.stderr)
      ctx.expectEqual(await dew("buttons", "reset").status, 0, "reset")
      ctx.expectEqual(app.preferences.buttonLayout, .standard, "Dew's own buttons back")

      // Through dew mcp a change is made as the person's is (an agent could edit the layout around Dew anyway).
      let agent = await dew("buttons", "add", "Pin", "page", mcp: true)
      ctx.expect(agent.status == 0 && app.preferences.buttonLayout.topBar.last == .command(pin), "an agent's change is made", agent.stderr)
      ctx.expectEqual(await dew("buttons", "reset", mcp: true).status, 0, "and put back")
      ctx.expectEqual(app.preferences.buttonLayout, .standard, "Dew's own buttons back")
      ctx.expectEqual(await dew("buttons", "list", mcp: true).status, 0, "an agent can list them")
      let toastsBefore = app.toasts.visibleToasts.filter { $0.title == "Added Pin page to the top bar" }.count
      let allowed = await DewCommands.$buttonsAllowedOnCard.withValue(true) { await dew("buttons", "add", "Pin", "page", mcp: true) }
      ctx.expect(allowed.status == 0 && app.preferences.buttonLayout.topBar.last == .command(pin), "with the card's yes, it's made", allowed.stderr)
      // Its Undo is the chat's step: no toast (or ⌘Z) of its own beside it.
      ctx.expect(app.toasts.visibleToasts.filter { $0.title == "Added Pin page to the top bar" }.count <= toastsBefore,
                 "Dew Agent's change shows no toast of its own")
    }

    // A command's icon (`CommandIcons`, 2026-11-30): set through `dew buttons icon`, its button and its Lazy Search
    // row show it, a built-in's own button draws it at rest, Reset keeps it and reset-icons puts Dew's back.
    // In front: its Lazy Search step types into the bar's field, which a window in the background lane never gives the keys.
    s.test("your buttons: a command's icon shows on its button, a built-in's and its Lazy Search row; reset-icons puts Dew's back",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      // At 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`, design rule P1); nothing
      // otherwise.
      try await PixelScreen.moveToTwoX(w, ctx)
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let saved = app.preferences.buttonLayout
      defer { app.preferences.buttonLayout = saved }
      app.preferences.buttonLayout = .standard
      let ids = try await ctx.workspace(d, "Button icons", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      try await ctx.clickRow(d, w, ids["a"])
      let commands = DewCommands(appDelegate: delegate)
      @MainActor func dew(_ argv: String..., mcp: Bool = false) async -> (status: Int32, stdout: String, stderr: String) {
        let response = await commands.handle(DewRequest(argv: argv, cwd: NSTemporaryDirectory(), json: false, client: mcp ? DewRequest.agentToolClient : nil))
        return (response.exitCode, response.stdout, response.stderr)
      }
      @MainActor func views(_ view: NSView?) -> [NSView] { view.map { [$0] + $0.subviews.flatMap(views) } ?? [] }
      @MainActor func button(_ id: String) -> TopBarButton? {
        views(w.contentView).first { $0.accessibilityIdentifier() == id && $0 is TopBarButton } as? TopBarButton
      }
      let pin = CommandID.pinMainPage
      let ownID = "topbar.own.\(pin.rawValue)"
      let pinIcon = app.commandSystem?.env.row(pin)?.icon

      @MainActor func pinRow() -> LazySearchOption? {
        system.currentLazySearchModel?.flatOptions.first { if case .command(let id) = $0.action { return id == pin } else { return false } }
      }
      /// Lazy Search open on "Pin page", its row drawn with `icon`, captured as `name` in light and dark, then closed.
      @MainActor func lazySearchRow(_ icon: IconSpec?, _ name: String) async throws {
        let key = try ctx.unwrap(system.env.shortcuts.shortcuts(for: .lazySearch).first, "Lazy Search's key")
        w.makeFirstResponder(nil)
        await LagInput.press(key, in: w)
        try await ctx.waitUntil("Lazy Search open", timeout: 3) { system.currentLazySearchModel != nil }
        try await ctx.waitUntil("its field has the keys", timeout: 3) { NSApp.keyWindow?.firstResponder is NSTextView }
        await E2EInput.type("Pin page", in: w)
        try await ctx.waitUntil("Pin page's row with its icon", timeout: 3) { pinRow() != nil && (icon == nil || pinRow()?.icon == icon) }
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, name)
        await LagInput.press(Shortcut(.escape), in: w)
        try await ctx.waitUntil("Lazy Search closed", timeout: 3) { system.currentLazySearchModel == nil }
      }

      try ctx.require(await dew("buttons", "add", "Pin", "page").status == 0, "Pin page's button")
      try await ctx.waitUntil("its button drawn", timeout: 3) { button(ownID) != nil }
      // Before: Dew's own icons (as main draws them).
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "command-icons-top-bar-before")
      try await lazySearchRow(nil, "command-icons-lazy-search-before")
      let set = await dew("buttons", "icon", "Pin", "page", "flame.fill")
      ctx.expect(set.status == 0 && set.stdout == "Pin page now shows flame.fill", "dew buttons icon", set.stdout + set.stderr)
      ctx.expectEqual(app.preferences.buttonLayout.icons[pin], .symbol("flame.fill"), "kept in the layout")
      try await ctx.waitUntil("its button shows it", timeout: 3) { button(ownID)?.icon == .symbol("flame.fill") }
      // A built-in's own button (Side page, at home in the top bar), an emoji.
      let side = await dew("buttons", "icon", "Side", "page", "🚀")
      ctx.expect(side.status == 0, "an emoji for Side page", side.stderr)
      try await ctx.waitUntil("Side page's own button shows it", timeout: 3) { button("topbar.splitScreen")?.chosen.icon == .emoji("🚀") }
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "command-icons-top-bar")
      let listed = await dew("buttons", "list")
      ctx.expect(listed.stdout.contains("Pin page (icon: flame.fill)") && listed.stdout.contains("Side page (icon: 🚀)"), "listed with their icons", listed.stdout)

      // Lazy Search's row for the command shows it too.
      try await lazySearchRow(.symbol("flame.fill"), "command-icons-lazy-search")

      // A custom Ask Dew icon yields to the close action for an open chat.
      ctx.expectEqual(await dew("buttons", "icon", "Ask", "Dew", "bubble.left").status, 0, "an icon for Ask Dew")
      let chosen = BarButtons.chosen(.dewAgent, app: app).spec(for: DewAgentButton.askSymbol)
      ctx.expect(chosen != nil && BarButtons.liveIcon(.dewAgent, app: app) == chosen, "at rest: the chosen icon")
      if app.preferences.buttonLayout.place(of: .dewAgent) != .topBar {
        let refused = app.preferences.buttonLayout.place(.builtIn(.dewAgent), in: .topBar)
        ctx.expect(refused == nil, "Ask Dew in the top bar", String(describing: refused))
      }
      try await ctx.waitUntil("Ask Dew's button in the top bar", timeout: 3) { button("topbar.dewAgent") != nil }
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      env.run(.toggleAssistant)
      ctx.onCleanup { if app.rightPanel.showing { env.run(.toggleRightPanel) } }
      try await ctx.waitUntil("Ask Dew lit", timeout: 4) {
        app.rightPanel.showing && app.rightPanel.sideViewType == .assistant && button("topbar.dewAgent")?.tint != nil
      }
      ctx.expect(BarButtons.liveIcon(.dewAgent, app: app) == .symbol(DewAgentButton.closeSymbol), "open chat offers Close Chat")
      ctx.expectEqual(button("topbar.dewAgent")?.chosen.icon, .symbol("bubble.left"), "keeps the chosen icon for when the chat closes")
      try await self.windowAtRest(ctx, "Ask Dew panel settled", in: w)
      ctx.capture(w, "ask-dew-lit-chosen-icon")
      env.run(.toggleRightPanel)
      try await ctx.waitUntil("Ask Dew at rest again", timeout: 4) { !app.rightPanel.showing }

      // What it says when it can't; an agent through dew mcp changes it as the person's change is made.
      let typo = await dew("buttons", "icon", "Pin", "page", "flame.filll")
      ctx.expect(typo.status == 1 && typo.stderr.contains("There's no icon called flame.filll on this Mac. Close ones:") && typo.stderr.contains("flame.fill"),
                 "a name this Mac doesn't have, with close ones", typo.stderr)
      let arrows = await dew("buttons", "icon", "back", "and", "forward", "arrow.left")
      ctx.expect(arrows.status == 1 && arrows.stderr.contains("Back and forward keep their arrows."), "back and forward keep theirs", arrows.stderr)
      let agent = await dew("buttons", "icon", "Pin", "page", "lock.fill", mcp: true)
      ctx.expect(agent.status == 0 && app.preferences.buttonLayout.icons[pin] == .symbol("lock.fill"), "an agent's icon change is made",
                 agent.stdout + agent.stderr)

      // A drawn icon (`dew symbol draw`): an agent may draw one through dew mcp (its picture comes back
      // in the call); the person puts it on Pin page with its custom:<id>, and the draft is kept.
      let teapot = UISuites.drawnSamples[0].svg
      ctx.expectEqual(await dew("symbol", "draw", "--name", "Teapot", "--svg", teapot, mcp: true).status, 0, "an agent may draw one")
      let bad = await dew("symbol", "draw", "--svg", "<svg viewBox=\"0 0 120 120\"><text>Hi</text></svg>")
      ctx.expect(bad.status == 1 && bad.stderr.contains("The SVG has <text"), "a bad SVG says what to change", bad.stderr)
      let drew = await dew("symbol", "draw", "--name", "Teapot", "--svg", teapot)
      let drawnID = drew.stdout.split(separator: " ").first { $0.hasPrefix("custom:") }.map { String($0.dropLast()) } ?? ""
      ctx.expect(drew.status == 0 && drew.stdout.hasPrefix("Drew Teapot: custom:"), "dew symbol draw", drew.stdout + drew.stderr)
      let onPin = await dew("buttons", "icon", "Pin", "page", drawnID)
      ctx.expect(onPin.status == 0 && onPin.stdout == "Pin page now shows Teapot (drawn)", "a drawn icon on Pin page", onPin.stdout + onPin.stderr)
      let drawnSpec = IconSpec.drawn(String(drawnID.dropFirst("custom:".count)))
      try await ctx.waitUntil("its button draws it", timeout: 3) { button(ownID)?.icon == drawnSpec }
      ctx.expect(app.library.drawnSymbols.contains { "custom:" + DrawnSymbol.text(for: $0.id) == drawnID }, "the draft kept once it's used")
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "command-icons-top-bar-drawn")

      // Reset puts the places back and keeps the icons; reset-icons puts Dew's back.
      ctx.expectEqual(await dew("buttons", "reset").status, 0, "reset")
      ctx.expect(app.preferences.buttonLayout.placesAreStandard && app.preferences.buttonLayout.icons.count == 3, "the places back, the icons kept")
      let back = await dew("buttons", "reset-icons")
      ctx.expect(back.status == 0 && back.stdout == "Put back Dew's icons", "reset-icons", back.stdout + back.stderr)
      ctx.expectEqual(app.preferences.buttonLayout, .standard, "Dew's own buttons and icons")
      try await ctx.waitUntil("Side page's glyph back", timeout: 3) { button("topbar.splitScreen")?.chosen.icon == nil }
      ctx.expectEqual(app.commandSystem?.env.row(pin)?.icon, pinIcon, "Pin page's row has its own icon again")
    }

    // The sidebar's bottom row and the row above the pages are places of their own (Dew Agent and `dew buttons` only): the
    // person's buttons drawn as the row's own, the "…" at the narrowest sidebar, Dew's own hidden and back,
    // and the Add favorites "+" and the New Page row hidden; nothing moves while nothing's changed.
    s.test("your buttons: the sidebar's bottom row and the row above the pages take your buttons; Clear, New, the Add favorites \"+\" and the New Page row hide",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      try workspaceRowOn(ctx, app)
      let saved = app.preferences.buttonLayout
      let savedWidth = app.layout.leftPanelWidth
      ctx.onCleanup {
        app.preferences.buttonLayout = saved
        app.layout.leftPanelWidth = savedWidth
      }
      app.preferences.buttonLayout = .standard
      app.layout.leftPanelWidth = 300
      Self.isolatePrivateFavoriteFixtures(ctx, app)
      let favoritesBefore = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { Self.removeFavorites(app, except: favoritesBefore) }
      let ids = try await ctx.workspace(d, "Sidebar rows", tree: [("a", []), ("f", [])],
                                        urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html")])
      try await ctx.clickRow(d, w, ids["a"])
      // One favorite, so the set shows its "+" after the tile (with none, the set shows only while a page is dragged).
      let ws = try ctx.unwrap(app.currentWorkspace, "workspace")
      if app.library.favorites(for: ws).isEmpty {
        let f = try ctx.unwrap(ids.byName["f"].flatMap(UUID.init(uuidString:)).flatMap(app.library.tab(withID:)), "page f")
        ctx.expect(app.actions.makeFavorite(f), "f a favorite")
      }
      let commands = DewCommands(appDelegate: delegate)
      @MainActor func dew(_ argv: String...) async -> (status: Int32, stdout: String, stderr: String) {
        let response = await commands.handle(DewRequest(argv: argv, cwd: NSTemporaryDirectory(), json: false, client: nil))
        return (response.exitCode, response.stdout, response.stderr)
      }
      @MainActor func frame(_ id: String) -> CGRect? { E2EViewFrames.frame(id, in: w) }
      @MainActor func newPageRow() -> Bool { app.dragController.tabList?.rows.contains { $0.debugID.hasPrefix("create.") } ?? false }
      try await ctx.waitUntil("main's rows", timeout: 5) {
        frame("sidebar.create") != nil && frame("sidebar.cleanUp") != nil && frame("applets.slot.0") != nil && newPageRow()
      }
      // Main's look, for the before and after (nothing of it changes).
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "sidebar-rows-default")
      let createAtRest = try ctx.unwrap(frame("sidebar.create"), "New at rest")
      let clearAtRest = try ctx.unwrap(frame("sidebar.cleanUp"), "Clear at rest")
      let listed = await dew("buttons")
      ctx.expect(listed.stdout.contains("Bottom of the sidebar (sidebar-bottom): Workspaces")
                 && listed.stdout.contains("Above your pages (sidebar-actions): Tidy, Clear")
                 && listed.stdout.contains("Sidebar parts: Add favorites (shown), New Page row (shown)"), "listed", listed.stdout)

      // The person's own, in each row.
      let pinID = "sidebar.bottom.command:\(CommandID.pinMainPage.rawValue)"
      let renameID = "sidebar.actions.command:\(CommandID.renameMainPage.rawValue)"
      let bottom = await dew("buttons", "add", "Pin", "page", "--in", "sidebar-bottom")
      ctx.expectEqual(bottom.stdout, "Added Pin page to the bottom of the sidebar", "it says where")
      let line = await dew("buttons", "add", "Rename", "page", "--in", "sidebar-actions")
      ctx.expectEqual(line.stdout, "Added Rename page to the row above your pages", "it says where")
      // Too long for the toast's one-line title: the place goes under it, never cut.
      ctx.expect(app.toasts.visibleToasts.contains { $0.title == "Added Rename page" && $0.text == "To the row above your pages" },
                 "the toast's title and the place under it", app.toasts.visibleToasts.map { "\($0.title) / \($0.text)" }.joined(separator: ", "))
      try await ctx.waitUntil("both drawn", timeout: 3) { frame(pinID) != nil && frame(renameID) != nil }
      let pinFrame = try ctx.unwrap(frame(pinID), "Pin page's button")
      ctx.expect(abs(pinFrame.midY - createAtRest.midY) <= 0.5, "on the bottom row's line", "\(pinFrame) \(createAtRest)")
      ctx.expect(pinFrame.maxX < createAtRest.minX, "between the corners")
      let renameFrame = try ctx.unwrap(frame(renameID), "Rename page's chip")
      let tidy = frame("sidebar.tidy")
      ctx.expect(renameFrame.maxX <= (tidy ?? clearAtRest).minX, "left of Tidy and Clear", "\(renameFrame) \(String(describing: tidy))")
      ctx.expect(frame("sidebar.cleanUp").map { abs($0.minX - clearAtRest.minX) <= 0.5 } ?? false, "Clear stays put")
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "sidebar-rows-own-buttons")
      // Dew's filled glyph shows as its outline here; an icon the person chose stays as chosen.
      ctx.expectEqual(await dew("buttons", "icon", "Pin", "page", "star.fill").status, 0, "a chosen icon")
      ctx.expectEqual(BarButtons.rowGlyph(.command(.pinMainPage), app: app), .symbol("star.fill"), "kept filled")
      ctx.expectEqual(await dew("buttons", "icon", "Pin", "page", "default").status, 0, "Dew's back")
      // A click runs its command.
      try await E2EWindowHelpers.click(ctx, pinID, in: w)
      try await ctx.waitUntil("Pin page ran", timeout: 3) { app.mainPaneTab?.pinned == true }
      app.mainPaneTab?.pinned = false

      // At the narrowest sidebar, the person's own fold into the row's "…"; Dew's own workspaces don't.
      for words in [["Duplicate", "page"], ["Find", "in", "page"]] {
        let added = await commands.handle(DewRequest(argv: ["buttons", "add"] + words + ["--in", "sidebar-bottom"], cwd: NSTemporaryDirectory(),
                                                     json: false, client: nil))
        ctx.expectEqual(added.exitCode, 0, "\(words.joined(separator: " ")) added")
      }
      app.layout.leftPanelWidth = LayoutState.minLeftPanelWidth
      try await ctx.waitUntil("the \u{2026} at the narrowest", timeout: 3) { frame("sidebar.bottom.more") != nil }
      try await self.sidebarAtRest(ctx, "narrow bottom row settled", in: w)
      // The workspaces leave before the person's own fold: only the current one is left, first, and everything fits.
      let tiles = E2EViewFrames.ids(prefix: "sidebar.bottomWorkspace.tile.", in: w).filter { frame($0) != nil }
      ctx.expectEqual(tiles, ["sidebar.bottomWorkspace.tile.\(app.currentWorkspace?.id.uuidString ?? "")"], "the current workspace alone")
      let leftCorner = try ctx.unwrap(frame("sidebar.allWorkspaces"), "the picker's button at the narrowest")
      let rightCorner = try ctx.unwrap(frame("sidebar.create"), "New at the narrowest")
      let narrowRow = (tiles + ["sidebar.bottom.more"]).compactMap { frame($0) }
      ctx.expect(narrowRow.count == 2 && narrowRow.allSatisfy { $0.minX >= leftCorner.midX && $0.maxX <= rightCorner.midX },
                 "the narrowest row between the corners", "\(narrowRow) \(leftCorner) \(rightCorner)")
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "sidebar-rows-narrow")
      app.layout.leftPanelWidth = 300
      try await ctx.waitUntil("room again: no \u{2026}", timeout: 3) { frame("sidebar.bottom.more") == nil }

      // Dew's own, hidden and put back; the parts hidden.
      ctx.expectEqual(await dew("buttons", "hide", "Clear").stdout, "Hid Clear", "Clear")
      ctx.expectEqual(await dew("buttons", "hide", "New").stdout, "Hid New", "New")
      ctx.expectEqual(await dew("buttons", "hide", "Add favorites").stdout, "Hid the Add favorites button", "the \"+\"")
      ctx.expectEqual(await dew("buttons", "hide", "New Page row").stdout, "Hid the New Page row", "the row")
      try await ctx.waitUntil("all four gone", timeout: 3) {
        frame("sidebar.cleanUp") == nil && frame("sidebar.create") == nil && frame("applets.slot.0") == nil && !newPageRow()
      }
      let moved = await dew("buttons", "move", "Clear", "--in", "top")
      ctx.expect(moved.status == 1 && moved.stderr.contains("stays in the row above your pages"), "Clear stays home", moved.stderr)
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "sidebar-rows-hidden")
      ctx.expectEqual(await dew("buttons", "reset").status, 0, "reset")
      try await ctx.waitUntil("main's rows again", timeout: 3) {
        frame("sidebar.create") != nil && frame("sidebar.cleanUp") != nil && frame("applets.slot.0") != nil && newPageRow()
          && frame(pinID) == nil && frame(renameID) == nil
      }
      ctx.expect(frame("sidebar.create").map { abs($0.minX - createAtRest.minX) <= 0.5 } ?? false, "New back where it was")
    }

    // Every page's row (`ButtonLayout.Place.pageRow`): 2 of the person's page commands show on hover with ⋯ and run on
    // that row's page, a narrow row lists them at the top of its menu, a window command is refused, Dew's ⋯, pin and ✓
    // hide (a hidden pin takes a pinned page's mark at rest too), the rename hint hides, and a Side page's row does the same.
    s.test("your buttons: page rows take two of your page commands on hover and run them on their own page; narrow rows fold them into ⋯; Pin, ⋯, ✓ and the rename hint hide",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = app.preferences.buttonLayout
      let savedWidth = app.layout.leftPanelWidth
      let savedSection = app.preferences.pinnedSectionForTests
      ctx.onCleanup {
        app.preferences.buttonLayout = saved
        app.layout.leftPanelWidth = savedWidth
        app.preferences.pinnedSectionForTests = savedSection
      }
      app.preferences.buttonLayout = .standard
      app.layout.leftPanelWidth = 300
      let t = try await ctx.workspace(d, "Page rows", tree: [("a", []), ("b", []), ("c", [])],
                                      urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html"), try ctx.fixture("/nav/c.html")])
      try await ctx.clickRow(d, w, t["a"])
      let a = try ctx.unwrap(UUID(uuidString: t["a"]), "page a"), b = try ctx.unwrap(UUID(uuidString: t["b"]), "page b")
      let c = try ctx.unwrap(UUID(uuidString: t["c"]), "page c")
      let commands = DewCommands(appDelegate: delegate)
      @MainActor func dew(_ argv: String...) async -> (status: Int32, stdout: String, stderr: String) {
        let response = await commands.handle(DewRequest(argv: argv, cwd: NSTemporaryDirectory(), json: false, client: nil))
        return (response.exitCode, response.stdout, response.stderr)
      }
      @MainActor func row(_ page: UUID) -> TabRow? {
        var found: TabRow?
        @MainActor func walk(_ view: NSView) {
          if found == nil, let row = view as? TabRow, !row.isPreview, row.window === w, row.tab.id == page { found = row }
          for sub in view.subviews where found == nil { walk(sub) }
        }
        if let content = w.contentView { walk(content) }
        return found
      }
      @MainActor func own(_ id: CommandID, _ page: UUID) -> CGRect? { E2EViewFrames.frame("tabRow.own.\(id.rawValue).\(page.uuidString)", in: w) }
      @MainActor func action(_ name: String, _ page: UUID) -> CGRect? { UIAnchors.frame("tabRow.\(name).\(page.uuidString)", in: w) }
      @MainActor func hover(_ page: UUID) async throws {
        let f = try ctx.unwrap(await ctx.rowFrame(d, page.uuidString), "the row's frame")
        await E2EInput.hover(to: NSPoint(x: f.midX, y: f.midY), in: w)
      }
      @MainActor func away() async {
        let bounds = w.contentView?.bounds ?? .zero
        await E2EInput.hover(to: NSPoint(x: bounds.maxX - 80, y: bounds.midY), in: w)
      }
      let link = CommandID.copyLinkMainPage, duplicate = CommandID.duplicateMainPage

      // Copy link names the title bar's button: on page rows it's the command, and the title bar keeps its own.
      let added = await dew("buttons", "add", "Copy", "link", "--in", "page-row")
      ctx.expect(added.status == 0 && added.stdout.hasSuffix("to every page's row"), "Copy link added", added.stdout + added.stderr)
      ctx.expectEqual(await dew("buttons", "add", "Duplicate", "page", "--in", "page-row").status, 0, "Duplicate page added")
      ctx.expectEqual(app.preferences.buttonLayout.pageRow.filter { if case .command = $0 { true } else { false } }.count, 2, "two of theirs")
      ctx.expectEqual(app.preferences.buttonLayout.titleBar, ButtonLayout.standard.titleBar, "the title bar's Copy link stays")
      let window = await dew("buttons", "add", "Focus", "mode", "--in", "page-row")
      ctx.expect(window.status == 1 && window.stderr.contains("act on that row's page"), "a window command is refused", window.stderr)
      let third = await dew("buttons", "add", "Pin", "page", "--in", "page-row")
      ctx.expect(third.status == 1 && third.stderr.contains("takes 2"), "2 at most", third.stderr)

      // At rest none show; hovered, they come with ⋯, and run on their row's page, whatever page is in front.
      await away()
      try await self.sidebarAtRest(ctx, "away from rows", in: w)
      ctx.expect(own(link, b) == nil && own(duplicate, b) == nil, "nothing new at rest")
      try await hover(b)
      try await ctx.waitUntil("b's own with ⋯ on hover", timeout: 3) { own(link, b) != nil && own(duplicate, b) != nil && action("options", b) != nil }
      let linkFrame = try ctx.unwrap(own(link, b), "Copy link's button"), more = try ctx.unwrap(action("options", b), "⋯")
      ctx.expect(abs(linkFrame.midY - more.midY) <= 1 && linkFrame.maxX <= more.minX + 0.5, "on the row's line, before ⋯", "\(linkFrame) \(more)")
      NSPasteboard.general.clearContents()
      try await E2EWindowHelpers.click(ctx, "tabRow.own.\(link.rawValue).\(b.uuidString)", in: w)
      try await ctx.waitUntil("b's address copied", timeout: 3) { NSPasteboard.general.string(forType: .string)?.contains("b.html") == true }
      ctx.expectEqual(app.mainPaneTab?.id, a, "page a still in front")

      // Narrow: the title keeps its room and the person's own go to the top of ⋯'s menu, in their order.
      app.layout.leftPanelWidth = LayoutState.minLeftPanelWidth
      try await hover(b)
      try await ctx.waitUntil("⋯ on the narrow row, without theirs", timeout: 3) {
        action("options", b) != nil && own(link, b) == nil && own(duplicate, b) == nil
      }
      // Duplicate page is the menu's own Duplicate: listed once.
      ctx.expectEqual(row(b)?.ownInMenuForTesting ?? [], [link], "⋯'s menu lists theirs first, not one it lists already")
      let menu = TabRowMenu.items(for: try ctx.unwrap(app.library.tab(withID: b), "page b"), app: app, own: row(b)?.ownInMenuForTesting ?? [])
      let titles = menu.map(\.title)
      ctx.expect(titles.filter { $0.hasPrefix("Duplicate") } == ["Duplicate"], "one Duplicate", "\(titles)")
      ctx.expect(menu.count > 2, "the menu has Dew's items after them")
      app.layout.leftPanelWidth = 300

      // ⋯ and ✓ hide, and come back.
      ctx.expectEqual(await dew("buttons", "hide", "Page", "options").stdout, "Hid Page options", "⋯ hidden")
      ctx.expectEqual(await dew("buttons", "hide", "checkmark").stdout, "Hid Mark as done", "✓ hidden")
      let moved = await dew("buttons", "move", "Page", "options", "--in", "page-row")
      ctx.expect(moved.status == 1, "⋯ doesn't move", moved.stderr)
      try await hover(c)
      try await ctx.waitUntil("c hovered: theirs, no ⋯ or ✓", timeout: 3) { own(link, c) != nil }
      _ = await ctx.poll(timeout: 0.5) { action("options", c) != nil || action("done", c) != nil }
      ctx.expect(action("options", c) == nil && action("done", c) == nil, "⋯ and ✓ hidden on hover")
      ctx.expectEqual(await dew("buttons", "show", "Page", "options").status, 0, "⋯ back")
      ctx.expectEqual(await dew("buttons", "show", "checkmark").status, 0, "✓ back")

      // Pin hidden: a pinned page's mark at rest goes too (Classic, where the mark is the only cue at rest).
      app.preferences.pinnedSectionForTests = false
      env.run(.pinMainPage, target: .page(a))
      await away()
      try await ctx.waitUntil("a's pin mark at rest", timeout: 3) { action("lock", a) != nil }
      ctx.expectEqual(await dew("buttons", "hide", "pin").stdout, "Hid Pin", "Pin hidden")
      try await ctx.waitUntil("no pin mark", timeout: 3) { action("lock", a) == nil }
      ctx.expectEqual(app.library.tab(withID: a)?.pinned, true, "still pinned")
      env.run(.unpinMainPage, target: .page(a))
      ctx.expectEqual(await dew("buttons", "show", "pin").status, 0, "Pin back")
      app.preferences.pinnedSectionForTests = savedSection

      // The rename hint: shown on the page in front a moment into its hover, hidden by name.
      await away()
      try await self.sidebarAtRest(ctx, "away before rename hint", in: w)
      try await hover(a)
      try await ctx.waitUntil("the rename hint", timeout: 5) { row(a)?.testState.nudge == true }
      ctx.expectEqual(await dew("buttons", "hide", "double-click", "to", "rename").stdout, "Hid the rename hint", "hint hidden")
      await away()
      try await hover(a)
      _ = await ctx.poll(timeout: 1) { row(a)?.testState.nudge == true }
      ctx.expect(row(a)?.testState.nudge == false, "no hint on a long hover")

      // A Side page's row: the same buttons, run on it.
      env.run(.sendToSideView, target: .page(c))
      try await ctx.waitUntil("c on the Side", timeout: 3) { app.library.tab(withID: c)?.displayInSideView == true }
      // Its row moves under the Side header as the split screen opens: hovered where it settled.
      await away()
      try await ctx.waitUntilSteady("c's row under the Side header", interval: 0.1) { await ctx.rowFrame(d, c.uuidString) }
      try await hover(c)
      try await ctx.waitUntil("c's own on the Side", timeout: 3) { own(link, c) != nil }
      NSPasteboard.general.clearContents()
      try await E2EWindowHelpers.click(ctx, "tabRow.own.\(link.rawValue).\(c.uuidString)", in: w)
      try await ctx.waitUntil("c's address copied", timeout: 3) { NSPasteboard.general.string(forType: .string)?.contains("c.html") == true }

      // Taken off page rows by name, the title bar's Copy link stays; reset puts back Dew's own.
      ctx.expectEqual(await dew("buttons", "hide", "Copy", "link", "--in", "page-row").status, 0, "off page rows")
      ctx.expect(!app.preferences.buttonLayout.pageRow.contains(.command(link)) && app.preferences.buttonLayout.titleBar.contains(.builtIn(.copyLink)),
                 "the title bar's stays")
      ctx.expectEqual(await dew("buttons", "reset").status, 0, "reset")
      ctx.expectEqual(app.preferences.buttonLayout, .standard, "Dew's own")
    }

    // Stills of page rows, main vs this branch: every step is a `dew buttons` line (refused on main, where page rows take
    // nothing), so main's look is the "before" of each.
    s.test("your buttons: page rows stills, at rest, hovered, narrow, pinned, the rename hint and a Side row, light and dark",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      // At 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`, design rule P1); nothing
      // otherwise.
      try await PixelScreen.moveToTwoX(w, ctx)
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = app.preferences.buttonLayout
      let savedWidth = app.layout.leftPanelWidth
      let savedSection = app.preferences.pinnedSectionForTests
      ctx.onCleanup {
        app.preferences.buttonLayout = saved
        app.layout.leftPanelWidth = savedWidth
        app.preferences.pinnedSectionForTests = savedSection
      }
      app.preferences.buttonLayout = .standard
      app.layout.leftPanelWidth = 300
      let t = try await ctx.workspace(d, "Page row stills", tree: [("a", []), ("b", []), ("c", [])],
                                      urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html"), try ctx.fixture("/nav/c.html")])
      try await ctx.clickRow(d, w, t["a"])
      let a = try ctx.unwrap(UUID(uuidString: t["a"]), "page a"), b = try ctx.unwrap(UUID(uuidString: t["b"]), "page b")
      let c = try ctx.unwrap(UUID(uuidString: t["c"]), "page c")
      let commands = DewCommands(appDelegate: delegate)
      @MainActor func dew(_ argv: String...) async {
        _ = await commands.handle(DewRequest(argv: argv, cwd: NSTemporaryDirectory(), json: false, client: nil))
      }
      @MainActor func row(_ page: UUID) -> TabRow? {
        w.contentView.flatMap { UISuites.firstDescendant(of: TabRow.self, in: $0) { !$0.isPreview && $0.tab.id == page } }
      }
      @MainActor func hover(_ page: UUID, waitNudge: Bool = false) async throws {
        let f = try ctx.unwrap(await ctx.rowFrame(d, page.uuidString), "the row's frame")
        await E2EInput.hover(to: NSPoint(x: f.midX, y: f.midY), in: w)
        if waitNudge {
          _ = await ctx.poll(timeout: 2) { row(page)?.testState.nudge == true }
          try await self.sidebarAtRest(ctx, "row hovered", in: w)
        } else {
          let optionsReady: @MainActor () -> Bool = {
            guard let v = E2EViewFrames.tagged("tabRow.options.\(page.uuidString)", in: w)?.view,
                  !v.isHidden, v.alphaValue >= 0.99,
                  (v.layer?.presentation()?.opacity ?? v.layer?.opacity ?? 1) >= 0.99
            else { return false }
            return E2EViewFrames.frame("tabRow.options.\(page.uuidString)", in: w) != nil
          }
          _ = await ctx.poll(timeout: 2) { optionsReady() }
          try await self.sidebarAtRest(ctx, "row hovered", in: w)
          // Re-verify after at-rest in case a prior away() hide completion cleared ⋯ before longHoverIntent fired.
          if !optionsReady() {
            _ = await ctx.poll(timeout: 2) { optionsReady() }
            try await self.sidebarAtRest(ctx, "row hover actions settled", in: w)
          }
        }
      }
      @MainActor func away() async throws {
        let bounds = w.contentView?.bounds ?? .zero
        await E2EInput.hover(to: NSPoint(x: bounds.maxX - 80, y: bounds.midY), in: w)
        _ = await ctx.poll(timeout: 1) {
          [a, b, c].allSatisfy { E2EViewFrames.frame("tabRow.options.\($0.uuidString)", in: w) == nil }
        }
        try await self.sidebarAtRest(ctx, "pointer away", in: w)
      }
      await dew("buttons", "add", "Copy", "link", "--in", "page-row")
      await dew("buttons", "add", "Duplicate", "page", "--in", "page-row")
      try await away()
      try await PageRowStills.both(ctx, w, "page-row-rest") { try await away() }
      try await PageRowStills.both(ctx, w, "page-row-hovered") { try await hover(b) }
      app.layout.leftPanelWidth = LayoutState.minLeftPanelWidth
      try await PageRowStills.both(ctx, w, "page-row-narrow") { try await hover(b) }
      // ⋯'s menu open on the narrow row: on this branch it starts with the person's own that folded.
      // (Each round opens it afresh and closes it by its own tracking, as the sidebar's ⋯ test does.)
      let menus = E2EMenuWatch()
      defer { menus.stop() }
      try await PageRowStills.both(ctx, w, "page-row-narrow-menu", prepare: {
        try await away()
        try await hover(b)
        let dots = try ctx.unwrap(E2EViewFrames.frame("tabRow.options.\(b.uuidString)", in: w), "⋯ on the narrow row")
        let opened = menus.opened.count
        await E2EInput.click(at: NSPoint(x: dots.midX, y: dots.midY), in: w)
        // (A picture, not a check: the sidebar's ⋯ test checks the menu opens, in front.)
        if (try? await ctx.waitUntil("⋯'s menu opens", timeout: 3) { menus.opened.count > opened }) == nil {
          ctx.log("page-row-narrow-menu: ⋯'s menu didn't open (not in front?)")
        }
        try await self.windowAtRest(ctx, "narrow menu settled", in: w)
      }, after: {
        let closed = menus.closed
        menus.opened.last?.cancelTracking()
        try? await ctx.waitUntil("⋯'s menu closes", timeout: 2) { menus.closed > closed }
        try? await away()
      })
      app.layout.leftPanelWidth = 300
      // A pinned page in Classic, its pin shown, then hidden.
      app.preferences.pinnedSectionForTests = false
      env.run(.pinMainPage, target: .page(a))
      try await PageRowStills.both(ctx, w, "page-row-pinned") { try await away() }
      await dew("buttons", "hide", "pin")
      try await PageRowStills.both(ctx, w, "page-row-pin-hidden") { try await away() }
      env.run(.unpinMainPage, target: .page(a))
      await dew("buttons", "show", "pin")
      app.preferences.pinnedSectionForTests = savedSection
      // The rename hint on the page in front, then hidden.
      try await PageRowStills.both(ctx, w, "page-row-rename-hint") { try await away(); try await hover(a, waitNudge: true) }
      await dew("buttons", "hide", "double-click", "to", "rename")
      try await PageRowStills.both(ctx, w, "page-row-rename-hint-hidden") {
        try await away()
        try await hover(a)
        _ = await ctx.poll(timeout: 0.8) { row(a)?.testState.nudge == true }
      }
      // A Side page's row hovered.
      env.run(.sendToSideView, target: .page(c))
      try await PageRowStills.both(ctx, w, "page-row-side") {
        try await away()
        try await self.windowAtRest(ctx, "side row settled", in: w)
        try await hover(c)
      }
      await dew("buttons", "reset")
    }

    // Split screen: the side page's title pill shows the person's own title-bar commands that act on one page, each run
    // on the side page; a window command stays on the main pill; they fold into the side pill's "…".
    s.test("your buttons: in split screen the side page's title pill shows your page commands and runs them on the side page; the others stay on the main pill",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let panel = app.rightPanel
      let (saved, frameBefore, wasShowing, wasWidth) = (app.preferences.buttonLayout, w.frame, panel.showing, panel.width)
      ctx.onCleanup {
        app.preferences.buttonLayout = saved
        w.setFrame(frameBefore, display: true)
        if panel.isShowingOrOpening != wasShowing { app.toggleSplitScreen() }
        panel.width = wasWidth
      }
      app.preferences.buttonLayout = .standard
      let t = try await ctx.workspace(d, "Side pill", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      try await ctx.clickRow(d, w, t["a"])
      let main = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap { app.library.tab(withID: $0) }, "page a")
      let workspace = try ctx.unwrap(main.workspace, "workspace")
      let commands = DewCommands(appDelegate: delegate)
      @MainActor func dew(_ argv: String...) async -> (status: Int32, stdout: String, stderr: String) {
        let response = await commands.handle(DewRequest(argv: argv, cwd: NSTemporaryDirectory(), json: false, client: nil))
        return (response.exitCode, response.stdout, response.stderr)
      }
      ctx.expectEqual(await dew("buttons", "add", "Duplicate", "page", "--in", "pill").status, 0, "Duplicate page in the title bar")
      ctx.expectEqual(await dew("buttons", "add", "New", "page", "--in", "pill").status, 0, "New page in the title bar")
      // Dew's own extensions in first (its ad blocker lands after the engine lists them, then the side row takes the
      // puzzle), and room for the side row's own buttons beside it: they're checked shown, then folded as it narrows.
      _ = try? await ctx.waitUntil("Dew's own extensions in", timeout: 10) {
        app.extensions.map { $0.model.isInstalledListCurrent && !$0.model.installed.isEmpty } ?? true
      }
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                      displayInSideView: true), "side page")
      try await ctx.waitUntil("the split screen shows", timeout: 10) { panel.showing }
      let sideWidth = panel.width
      panel.width = 560
      @MainActor func frame(_ id: String) -> CGRect? { E2EViewFrames.frame(id, in: w) }
      let sideDuplicate = "topbar.side.button.own.\(CommandID.duplicateMainPage.rawValue)"
      try await ctx.waitUntil("Duplicate page on both pills, New page on the main one only", timeout: 5) {
        frame(sideDuplicate) != nil && frame("topbar.button.own.\(CommandID.duplicateMainPage.rawValue)") != nil
          && frame("topbar.button.own.\(CommandID.newPage.rawValue)") != nil
      }
      ctx.expect(frame("topbar.side.button.own.\(CommandID.newPage.rawValue)") == nil, "New page acts on the window: not on the side pill")
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "side-pill-own")
      @MainActor func count(_ page: String) -> Int { workspace.tabs.filter { $0.url?.lastPathComponent == page }.count }
      /// `id`'s frame in `window` once it has held still for 0.25 s: focus moving between the pages hands the pinned
      /// extensions between the rows, which glide (and an open "…" list's rows follow its row), so a click aims after.
      @MainActor func stillFrame(_ id: String, in window: NSWindow) async throws -> NSRect {
        var last: NSRect?
        var since = ProcessInfo.processInfo.systemUptime
        try await ctx.waitUntil("\(id) holds still", timeout: 3) {
          let now = E2EViewFrames.frame(id, in: window)
          if now == nil || now != last { last = now; since = ProcessInfo.processInfo.systemUptime }
          return now != nil && ProcessInfo.processInfo.systemUptime - since >= 0.25
        }
        return try ctx.unwrap(last, id)
      }
      let (sideBefore, mainBefore) = (count("c.html"), count("a.html"))
      // A click on the side pill's runs on the side page, whatever page has focus.
      workspace.liveState.focusedOn = .primary
      try await E2EWindowHelpers.click(ctx, sideDuplicate, in: w)
      try await ctx.waitUntil("the side page duplicated", timeout: 5) { count("c.html") == sideBefore + 1 }
      ctx.expectEqual(count("a.html"), mainBefore, "not the main page")
      ctx.expect(workspace.tabs.filter { $0.url?.lastPathComponent == "c.html" }.allSatisfy(\.displayInSideView), "the copy in Side, with it")
      // Narrow: the side pill keeps its title and folds its own into its "…", which lists them and runs them on its page.
      panel.width = sideWidth
      var folded = false
      for width in stride(from: w.frame.width, through: 640, by: -40) {
        w.setFrame(NSRect(x: frameBefore.minX, y: frameBefore.minY, width: width, height: frameBefore.height), display: true)
        try await self.windowAtRest(ctx, "split width \(Int(width))", in: w)
        if frame(sideDuplicate) == nil, frame("topbar.side.overflow.titleBar") != nil { folded = true; break }
      }
      ctx.expect(folded, "folded into the side pill's \u{2026}",
                 "side page \(Int(panel.width)) pt (was \(Int(sideWidth))), window \(Int(w.frame.width)), its Duplicate \(frame(sideDuplicate) != nil), "
                   + "its \u{2026} \(frame("topbar.side.overflow.titleBar") != nil)")
      if folded {
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "side-pill-folded")
        _ = try await stillFrame("topbar.side.overflow.titleBar", in: w)
        try await E2EWindowHelpers.click(ctx, "topbar.side.overflow.titleBar", in: w)
        // The list is a popover: its own window.
        let rowID = "buttonOverflow.command:\(CommandID.duplicateMainPage.rawValue)"
        let (list, _) = try await E2EWindowHelpers.frameInAnyWindow(ctx, rowID, timeout: 3)
        let row = try await stillFrame(rowID, in: list)
        E2EWindowHelpers.captureWithPopovers(ctx, w, "side-pill-folded-list")
        let (before, mainThen) = (count("c.html"), count("a.html"))
        await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: list, via: .send)
        _ = try? await ctx.waitUntil("the list's Duplicate ran", timeout: 5) { count("c.html") != before || count("a.html") != mainThen }
        ctx.expectEqual(count("a.html"), mainThen, "the list's Duplicate: not the main page")
        ctx.expectEqual(count("c.html"), before + 1, "the side page duplicated from the list")
      }
      _ = side
    }

    // Stills of split screen's title pills, main vs this branch (every step one main has too).
    s.test("your buttons: split screen title pills stills with your own buttons, light and dark", requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      try await PixelScreen.moveToTwoX(w, ctx)
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let panel = app.rightPanel
      let (saved, frameBefore, wasShowing, wasWidth) = (app.preferences.buttonLayout, w.frame, panel.showing, panel.width)
      ctx.onCleanup {
        app.preferences.buttonLayout = saved
        w.setFrame(frameBefore, display: true)
        if panel.isShowingOrOpening != wasShowing { app.toggleSplitScreen() }
        if wasShowing { panel.width = wasWidth }
      }
      app.preferences.buttonLayout = .standard
      let t = try await ctx.workspace(d, "Split stills", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      try await ctx.clickRow(d, w, t["a"])
      let main = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap { app.library.tab(withID: $0) }, "page a")
      let workspace = try ctx.unwrap(main.workspace, "workspace")
      let commands = DewCommands(appDelegate: delegate)
      for words in [["Duplicate", "page"], ["New", "page"]] {
        _ = await commands.handle(DewRequest(argv: ["buttons", "add"] + words + ["--in", "pill"], cwd: NSTemporaryDirectory(), json: false, client: nil))
      }
      _ = app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true, displayInSideView: true)
      try await ctx.waitUntil("the split screen shows", timeout: 10) { panel.showing }
      try await self.windowAtRest(ctx, "split pills settled", in: w)
      try await PageRowStills.both(ctx, w, "split-pills")
      w.setFrame(NSRect(x: w.frame.minX, y: w.frame.minY, width: 760, height: w.frame.height), display: true)
      try await self.windowAtRest(ctx, "split pills narrow settled", in: w)
      try await PageRowStills.both(ctx, w, "split-pills-narrow")
    }

    // Settings › General › Look's resets (`PreferencesView.buttonResets`): Reset buttons and Reset icons show under
    // Buttons only while what each puts back differs from Dew's own, ask first, apply as `dew buttons reset` and
    // `reset-icons` do (a toast with Undo), and go once there's nothing left to put back. In the background: the rows
    // are scrolled into sight in code, not with the wheel.
    s.test("your buttons: Settings' Reset buttons and Reset icons show while something differs, ask first, put back Dew's own with Undo, and go",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = app.preferences.buttonLayout
      ctx.onCleanup {
        while env.modals.modal != nil { env.modals.dismiss() }
        app.preferences.buttonLayout = saved
      }
      let layout = { app.preferences.buttonLayout }
      @MainActor func shows(_ id: String) -> Bool { SettingsStills.shows(id, in: w) }
      @MainActor func click(_ id: String, _ what: String) async throws {
        try await ctx.waitUntil("\(what) on screen", timeout: 3) { shows(id) }
        SettingsStills.reveal(id, in: w)
        try await self.windowAtRest(ctx, "\(what) revealed", in: w)
        let f = try await ctx.visibleControl(id, in: w, what)
        await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
      }
      @MainActor func toast(_ title: String) -> Bool {
        app.toasts.visibleToasts.contains { $0.title == title && $0.action?.title == "Undo" }
      }
      let resetButtons = "preferences.button.resetButtons", resetIcons = "preferences.button.resetIcons"

      // Dew's own: Buttons alone.
      app.preferences.buttonLayout = .standard
      env.modals.present(.accountPreferences(.appearance))
      try await ctx.waitUntil("Settings › Appearance's Buttons", timeout: 5) { shows("preferences.button.editButtons") }
      ctx.expect(!shows(resetButtons) && !shows(resetIcons), "Dew's own: no resets")

      // Changed where only Dew Agent and `dew buttons` reach: a page row's part, the bottom row, an icon.
      var changed = ButtonLayout.standard
      changed.set(.renameHint, hidden: true)
      changed.remove(.builtIn(.allWorkspaces), from: .sidebarBottom)
      changed.setIcon(.emoji("🚀"), for: .newPage)
      app.preferences.buttonLayout = changed
      try await ctx.waitUntil("both resets show", timeout: 3) { shows(resetButtons) && shows(resetIcons) }
      ctx.expectEqual(SettingsStills.view(resetIcons, in: w)?.accessibilityLabel(), "Reset icons (1)", "its count")

      // Cancel leaves it as it is.
      try await click(resetButtons, "Reset buttons")
      try await ctx.waitUntil("it asks first", timeout: 3) { shows("modal.button.Reset buttons") }
      try await click("modal.button.Cancel", "Cancel")
      try await ctx.waitUntil("the question closed", timeout: 3) { !shows("modal.button.Cancel") }
      ctx.expectEqual(layout(), changed, "Cancel changed nothing")

      // Reset buttons: every place and part back, the icon kept; the row goes, Reset icons stays.
      try await click(resetButtons, "Reset buttons")
      try await click("modal.button.Reset buttons", "the question's Reset buttons")
      try await ctx.waitUntil("Dew's own places", timeout: 3) { layout().placesAreStandard }
      ctx.expectEqual(layout().icons, changed.icons, "the icon stays")
      ctx.expect(toast("Put back Dew's own buttons"), "a toast with Undo", app.toasts.visibleToasts.map(\.title).joined(separator: ", "))
      try await ctx.waitUntil("Reset buttons gone, Reset icons still there", timeout: 3) { !shows(resetButtons) && shows(resetIcons) }

      // Undo puts the layout back, and the row with it.
      app.undo()
      try await ctx.waitUntil("Undo put it back", timeout: 3) { layout() == changed }
      try await ctx.waitUntil("Reset buttons again", timeout: 3) { shows(resetButtons) }

      // Reset icons: the icon goes, the places stay.
      try await click(resetIcons, "Reset icons")
      try await ctx.waitUntil("it asks first", timeout: 3) { shows("modal.button.Reset 1 icon") }
      try await click("modal.button.Reset 1 icon", "the question's Reset 1 icon")
      try await ctx.waitUntil("Dew's icons", timeout: 3) { layout().icons.isEmpty }
      ctx.expect(layout().hides(.renameHint) && !layout().contains(.allWorkspaces), "the places stay")
      ctx.expect(toast("Put back Dew's icons"), "a toast with Undo", app.toasts.visibleToasts.map(\.title).joined(separator: ", "))
      try await ctx.waitUntil("Reset icons gone", timeout: 3) { !shows(resetIcons) && shows(resetButtons) }

      // Both done: the standard layout, and no resets.
      try await click(resetButtons, "Reset buttons")
      try await click("modal.button.Reset buttons", "the question's Reset buttons")
      try await ctx.waitUntil("the standard layout", timeout: 3) { layout().isStandard }
      try await ctx.waitUntil("no resets", timeout: 3) { !shows(resetButtons) && !shows(resetIcons) }
    }

    // Stills for review: Settings › General › Look's Buttons with buttons and an icon changed (Reset buttons and Reset
    // icons under it), Reset icons' question, and Tips' rows, light and dark. Only by ids, so it runs on main as well
    // (there: no resets, no question, Tips alone).
    s.test("your buttons: Settings' Look › Buttons stills with the resets, their question and Tips' rows, light and dark",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      // At 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`, design rule P1); nothing
      // otherwise.
      try await PixelScreen.moveToTwoX(w, ctx)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = app.preferences.buttonLayout
      ctx.onCleanup {
        while env.modals.modal != nil { env.modals.dismiss() }
        app.preferences.buttonLayout = saved
      }
      var changed = ButtonLayout.standard
      changed.set(.renameHint, hidden: true)
      changed.remove(.builtIn(.allWorkspaces), from: .sidebarBottom)
      changed.setIcon(.emoji("🚀"), for: .newPage)
      changed.setIcon(.symbol("flame.fill"), for: .pinMainPage)
      app.preferences.buttonLayout = changed
      env.modals.present(.accountPreferences(.appearance))
      try await ctx.waitUntil("Settings › Appearance's Buttons", timeout: 5) { SettingsStills.view("preferences.button.editButtons", in: w) != nil }
      try await PageRowStills.both(ctx, w, "settings-buttons-resets") {
        SettingsStills.reveal("preferences.button.editButtons", in: w, below: 150)
        try await self.windowAtRest(ctx, "buttons resets revealed", in: w)
      }
      if let reset = SettingsStills.view("preferences.button.resetIcons", in: w) {
        SettingsStills.reveal("preferences.button.resetIcons", in: w)
        try await self.windowAtRest(ctx, "reset icons revealed", in: w)
        let f = try await ctx.visibleControl("preferences.button.resetIcons", in: w, "Reset icons")
        await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
        try await ctx.waitUntil("Reset icons asks", timeout: 3) { SettingsStills.shows("modal.button.Cancel", in: w) }
        try await PageRowStills.both(ctx, w, "settings-buttons-reset-icons-question")
        PreferencesView.sheets(for: env)?.closeSheet()
        try await ctx.waitUntil("the question closed", timeout: 3) { !SettingsStills.shows("modal.button.Cancel", in: w) }
        ctx.log("\(reset.accessibilityLabel() ?? "")")
      }
      try await PageRowStills.both(ctx, w, "settings-tips-rows") {
        SettingsStills.reveal("preferences.toggle.Fewer hints", in: w, below: 110)
        try await self.windowAtRest(ctx, "tips rows revealed", in: w)
      }
    }

    // Customize Buttons offers the sidebar rows' commands to add (Clean up workspace, Tidy, New workspace, Show all
    // workspaces), as on main: only the bars' built-ins' commands are left out.
    s.test("your buttons: Customize Buttons' search offers Clean up workspace and the sidebar rows' other commands, as on main",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = app.preferences.buttonLayout
      ctx.onCleanup {
        if app.buttonEditing.isEditing { app.buttonEditing.done(refocus: false) }
        app.preferences.buttonLayout = saved
      }
      app.preferences.buttonLayout = .standard
      let ids = try await ctx.workspace(d, "Customize search", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      try await ctx.clickRow(d, w, ids["a"])
      @MainActor func shown(_ id: String) -> Bool { E2EViewFrames.frame(id, in: w) != nil }
      env.run(.editButtons)
      try await ctx.waitUntil("customizing", timeout: 3) { app.buttonEditing.isEditing && shown("buttonEditor.search") }
      try await E2EWindowHelpers.click(ctx, "buttonEditor.search", in: w)
      try await ctx.waitUntil("the search takes typing", timeout: 3) { w.firstResponder is NSTextView }
      let field = try ctx.unwrap(w.firstResponder as? NSTextView, "the search field")
      field.insertText("clean up", replacementRange: field.selectedRange())
      try await ctx.waitUntil("Clean up workspace is offered", timeout: 3) { shown("buttonEditor.result.\(CommandID.clearWorkspace.rawValue)") }
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "customize-search-clean-up")
      for (words, id) in [("create workspace", CommandID.createWorkspace), ("show all workspaces", .showAllWorkspaces)] {
        field.selectAll(nil)
        field.insertText(words, replacementRange: field.selectedRange())
        try await ctx.waitUntil("\(words) is offered", timeout: 3) { shown("buttonEditor.result.\(id.rawValue)") }
      }
      app.buttonEditing.done(refocus: false)
      try await ctx.waitUntil("customizing ended", timeout: 3) { !app.buttonEditing.isEditing }
    }

    // A built-in keeps its guide anchor wherever it's moved (`ButtonLayout.BuiltIn.anchorID`): a guide pointing at Ask
    // Dew Agent boxes it in the title pill, then in the sidebar's row. The player draws only while Dew is in front, which
    // a background run counts it as (`PanelKeyboard.appIsActive`).
    s.test("your buttons: a guide's box finds Ask Dew moved into the title pill and into the sidebar's row",
           requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let saved = app.preferences.buttonLayout
      defer {
        GuidePlayer.shared.end()
        app.preferences.buttonLayout = saved
      }
      let ids = try await ctx.workspace(d, "Guide buttons", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      try await ctx.clickRow(d, w, ids["a"])
      try await ctx.env.ensureForeground(w)
      let guide = Guide(id: "e2e-where-dew-agent", title: "Where Dew Agent is",
                        steps: [.init(point: "topbar.dewAgent", note: "Dew Agent is here: click it to ask about the page or about Dew.", until: "next")])
      @MainActor func boxed(_ place: ButtonLayout.Place, drawnAs tag: String) async throws {
        var layout = ButtonLayout.standard
        try ctx.require(layout.place(.builtIn(.dewAgent), in: place) == nil, "Ask Dew moved to the \(place.title.lowercased())")
        app.preferences.buttonLayout = layout
        try await ctx.waitUntil("Ask Dew drawn in the \(place.title.lowercased())", timeout: 3) { E2EViewFrames.frame(tag, in: w) != nil }
        try await self.windowAtRest(ctx, "Ask Dew button settled", in: w)
        GuidePlayer.shared.play(guide, app: app, env: env)
        try await ctx.waitUntil("the guide points at Ask Dew", timeout: 4) { GuidePlayer.shared.pointedAt?.id == "topbar.dewAgent" }
        let screen = try ctx.unwrap(GuidePlayer.shared.pointedAt?.screen, "where it points")
        let button = try ctx.unwrap(E2EViewFrames.frame(tag, in: w), "Ask Dew's button")
        let anchor = try ctx.unwrap(UIAnchors.visibleFrame("topbar.dewAgent", in: w), "Ask Dew's anchor")
        ctx.expect(anchor.equalTo(button), "the anchor is on the button in the \(place.title.lowercased())", "\(anchor) vs \(button)")
        ctx.expect(w.convertToScreen(button).equalTo(screen), "the box is on it", "\(screen) vs \(w.convertToScreen(button))")
        _ = ctx.captureScreen(w.screen ?? NSScreen.main!, "guide-dew-agent-in-\(place.rawValue)")
        GuidePlayer.shared.end()
        try await ctx.waitUntil("the guide ended", timeout: 3) { !GuidePlayer.shared.isPlaying }
      }
      try await boxed(.titleBar, drawnAs: "topbar.button.dewAgent")
      try await boxed(.sidebar, drawnAs: "topbar.dewAgent")
    }
  }
}

/// Customizing keeps the real layout: nothing shows, hides, moves or folds as it starts.
@MainActor enum YourButtonsLayout {
  /// Every control of the three places as drawn now (the strip's, the pills', the sidebar's row), every copy: `frames` of
  /// every `topbar.` id.
  static func controls(in w: NSWindow) -> [String: [CGRect]] {
    Dictionary(uniqueKeysWithValues: E2EViewFrames.ids(prefix: "topbar.", in: w).map { ($0, E2EViewFrames.frames($0, in: w)) })
  }

  /// Every control drawn at rest is drawn while customizing, as many times, each copy's center within 0.5 pt and as wide
  /// as at rest or, a button's glyph drawn smaller (`ButtonEditing.glyphScale`), that much narrower; and none shows that
  /// didn't.
  static func expectSame(_ rest: [String: [CGRect]], in w: NSWindow, _ ctx: E2EContext, _ what: String) {
    let now = controls(in: w)
    for id in Set(rest.keys).union(now.keys).sorted() {
      let before = (rest[id] ?? []).sorted { ($0.midX, $0.midY) < ($1.midX, $1.midY) }
      let after = (now[id] ?? []).sorted { ($0.midX, $0.midY) < ($1.midX, $1.midY) }
      let same = before.count == after.count && zip(before, after).allSatisfy { b, a in
        abs(a.midX - b.midX) <= 0.5 && abs(a.midY - b.midY) <= 0.5
          && [1, ButtonEditing.glyphScale].contains { abs(a.width - b.width * $0) <= 0.5 }
      }
      ctx.expect(same, "\(what): \(id) as at rest while customizing", "\(before) → \(after)")
    }
  }
}

extension E2EContext {
  /// `clickRow` once the row holds still: a spec before may have left the sidebar sliding back in (focus mode turned off
  /// in its cleanup), and a click at where the row was misses it.
  func clickSettledRow(_ d: any E2EShellDriving, _ w: NSWindow, _ id: String) async throws {
    try await waitUntilSteady("the row holds still", timeout: 3, interval: 0.1) { await self.rowFrame(d, id) }
    try await clickRow(d, w, id)
  }
}

private final class Seen { var bad: [String] = [] }

/// Every view in a window, checked at the end of each main run-loop pass while `work` runs: the ones laid out at a
/// non-finite or absurd place (AppKit clamps an infinite one to ±2^44 pt, an infinite width to 2^45), named with the E2E
/// or guide anchor they carry.
@MainActor enum WindowLayoutScan {
  static func during(_ w: NSWindow, _ work: @MainActor () async throws -> Void) async rethrows -> [String] {
    let seen = Seen()
    func scan(_ view: NSView) {
      let f = view.frame
      if ![f.minX, f.minY, f.width, f.height].allSatisfy({ $0.isFinite && abs($0) < 1e7 }) {
        let id = Mirror(reflecting: view).children.first { $0.label == "id" }?.value as? String
        let line = "\(type(of: view))\(id.map { " \"\($0)\"" } ?? "") \(NSStringFromRect(f))"
        if !seen.bad.contains(line), seen.bad.count < 8 { seen.bad.append(line) }
      }
      for sub in view.subviews { scan(sub) }
    }
    guard let root = w.contentView?.superview ?? w.contentView else { return [] }
    let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_000_002) { _, _ in
      MainActor.assumeIsolated { scan(root) }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
    try await work()
    scan(root)
    return seen.bad
  }

  /// The mean luma (0–255) of `rect` (window points) in a capture of `w`.
  static func luma(_ image: CGImage, _ rect: NSRect, in w: NSWindow) -> Double {
    let scale = CGFloat(image.width) / w.frame.width
    let crop = CGRect(x: rect.minX * scale, y: (w.frame.height - rect.maxY) * scale, width: rect.width * scale,
                      height: rect.height * scale).integral
    guard let part = image.cropping(to: crop), part.width > 0, part.height > 0 else { return -1 }
    var pixels = [UInt8](repeating: 0, count: part.width * part.height * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard let context = CGContext(data: buffer.baseAddress, width: part.width, height: part.height, bitsPerComponent: 8,
                                    bytesPerRow: part.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      context.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
      return true
    }
    guard drawn else { return -1 }
    var sum = 0.0
    for i in stride(from: 0, to: pixels.count, by: 4) {
      sum += 0.299 * Double(pixels[i]) + 0.587 * Double(pixels[i + 1]) + 0.114 * Double(pixels[i + 2])
    }
    return sum / Double(part.width * part.height)
  }
}

extension ButtonLayout {
  /// Dew's own buttons with Ask Dew in the top bar's cluster, just left of Downloads, not in the sidebar's row:
  /// these tests move and hide it there.
  static var dewAgentInTopBar: ButtonLayout {
    var layout = ButtonLayout.standard
    layout.place(.builtIn(.dewAgent), in: .topBar, before: .builtIn(.downloads), from: .sidebar)
    return layout
  }
}

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The top bar's slow hold for captures (`AnimationTransaction`, ungated).

extension UISuites {
  /// The top bar held as a guide holds it (or let go) on a slow linear curve (2.5 s), so a capture catches it mid-reveal.
  @MainActor static func holdTopBarSlowly(_ hold: Bool, app: AppState) {
    AnimationTransaction.with(.linear(duration: 2.5)) { app.layout.guideHoldsTopBar = hold }
  }
}

/// The stills of page rows and split screen's pills for people (main vs a branch): a capture of the screen in the
/// window's frame, so ⋯'s menu, the side pill's list and the tooltips show as they do on screen, at the screen's scale
/// (2x on a Retina one). Without screen captures (a background run, or none asked for: `--screen-capture`), the window's
/// own with Dew's popovers laid in (`E2EWindowHelpers.captureWithPopovers`).
@MainActor enum PageRowStills {
  static func both(_ ctx: E2EContext, _ w: NSWindow, _ name: String,
                   prepare: (@MainActor () async throws -> Void)? = nil,
                   after: (@MainActor () async -> Void)? = nil) async throws {
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let saved = app.preferences.colorScheme
    defer { app.colorScheme = saved }
    for scheme in [ColorSchemeSetting.light, .dark] {
      app.colorScheme = scheme
      try await UISuites().waitAppearance(ctx, in: w, dark: scheme == .dark)
      try await prepare?()
      let shot = "\(name)-\(scheme.rawValue)"
      if let image = E2ECapture.screenImage(in: w.frame), let png = E2ECapture.pngData(image) {
        _ = ctx.attach(png, name: "\(shot).png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
      } else {
        ctx.log("\(shot): window capture (\(E2ECapture.screenCaptureSkipReason ?? "background run"))")
        E2EWindowHelpers.captureWithPopovers(ctx, w, shot)
      }
      await after?()
    }
  }
}

/// Settings' rows by their accessibility id, and scrolling one into sight in code: a window in the background gets no
/// wheel (`E2EContext.visibleControl`'s scroll).
@MainActor enum SettingsStills {
  static func view(_ id: String, in w: NSWindow) -> NSView? {
    func find(_ v: NSView) -> NSView? {
      if v.accessibilityIdentifier() == id { return v }
      for sub in v.subviews { if let found = find(sub) { return found } }
      return nil
    }
    return w.contentView.flatMap { find($0.superview ?? $0) }
  }

  /// A Settings control (its accessibility id) or a dialog's button (its E2E frame, `modal.button.<title>`).
  static func shows(_ id: String, in w: NSWindow) -> Bool { view(id, in: w) != nil || E2EViewFrames.frame(id, in: w) != nil }

  /// `id`'s view in sight, with `below` points under it shown too.
  static func reveal(_ id: String, in w: NSWindow, below: CGFloat = 40) {
    guard let v = view(id, in: w) else { return }
    var rect = v.bounds.insetBy(dx: 0, dy: -40)
    if v.isFlipped { rect.size.height += below } else { rect.origin.y -= below; rect.size.height += below }
    v.scrollToVisible(rect)
  }
}
