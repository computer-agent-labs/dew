#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The Workspaces sheet (`WorkspaceOverviewModalView`, "Show all workspaces"): every workspace as a card with its pages;
/// a click on a card goes to its workspace, a drag moves a page to another workspace with the sheet staying up, typing
/// searches.
extension UISuites {
  func addWorkspaceOverviewTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures]

    /// Opens the sheet and waits for its search field to have the keyboard.
    @MainActor func openOverview(_ ctx: E2EContext, _ env: CommandEnvironment, _ w: NSWindow) async throws {
      env.run(.showAllWorkspaces)
      try await searchHasKeyboard(ctx, env, w)
      // The cards in their places: read while the opening's fan slides them, a card's frame is on its way there.
      try await ctx.waitUntil("the opening's fan ends", timeout: 3) { WorkspaceOverviewState.shown?.fanning == false }
    }

    /// The sheet is up and its search field has the keyboard.
    @MainActor func searchHasKeyboard(_ ctx: E2EContext, _ env: CommandEnvironment, _ w: NSWindow) async throws {
      try await ctx.waitUntil("the Workspaces sheet opens", timeout: 3) { env.modals.modal == .workspaceOverview }
      try await ctx.waitUntil("its search field has the keyboard", timeout: 3) {
        @MainActor func isEditingSearch(_ view: NSView) -> Bool {
          if let field = view as? NavigableNSTextField, field.placeholderString == "Search pages",
             let editor = field.currentEditor(), editor === w.firstResponder { return true }
          return view.subviews.contains(where: isEditingSearch)
        }
        // From the frame view: the sheet is in the command layer beside the content view (`CommandLayer`), or in the
        // root with `DEW_COMMAND_LAYER_IN_ROOT=1`.
        return (w.contentView?.superview ?? w.contentView).map(isEditingSearch) ?? false
      }
    }

    /// The part of a tagged view of the sheet that shows (in its list and in the strip), once it does.
    @MainActor func shown(_ ctx: E2EContext, _ id: String, in w: NSWindow, _ what: String) async throws -> NSRect {
      try await ctx.waitUntil("\(what) shows", timeout: 3) { (E2EViewFrames.visibleFrame(id, in: w)?.width ?? 0) > 20 }
      // Where it stays: the strip may still be scrolling to the card it opens on (a card past this window's own).
      var last = E2EViewFrames.visibleFrame(id, in: w)
      for _ in 0..<20 {
        await ctx.sleep(0.1)
        let now = E2EViewFrames.visibleFrame(id, in: w)
        if let now, let before = last, abs(now.minX - before.minX) < 0.5, abs(now.minY - before.minY) < 0.5 { break }
        last = now
      }
      let frame = try ctx.unwrap(E2EViewFrames.visibleFrame(id, in: w), what)
      ctx.log("\(what) at \(frame)")
      return frame
    }

    /// The close's flicker: the modal layer, hidden with the sheet in the close's own frame, showed again with
    /// its backdrop still fading out, and the dim came back for a moment. Watched from the sheet's close on (the key is
    /// handled a moment after it's posted): whenever the layer shows, nothing of the backdrop is left.
    @MainActor func expectTheDimStaysGone(_ ctx: E2EContext, _ env: CommandEnvironment, _ system: CommandSystem,
                                          _ what: String) async throws {
      try await ctx.waitUntil("\(what) closes the sheet", timeout: 3, poll: 0.002) { env.modals.modal == nil }
      let t0 = CACurrentMediaTime()
      var layerBack = false, dim: Float = 0
      while CACurrentMediaTime() - t0 < 0.5 {
        if let layer = system.modalHostingView, layer.alphaValue > 0.5 {
          layerBack = true
          dim = max(dim, system.modalBackdrop?.e2eHostOpacity ?? 0)
        }
        await ctx.sleep(0.004)
      }
      ctx.expect(layerBack, "\(what): the modal layer shows again after the sheet went")
      ctx.expect(dim < 0.01, "\(what): no dim comes back with it", "the backdrop at \(dim) with the layer shown")
    }

    @MainActor func page(_ id: String) -> String { "workspaceOverview.page.\(id)" }
    @MainActor func card(_ id: String) -> String { "workspaceOverview.card.\(id)" }

    s.test("workspace overview: opens on this workspace's card with every workspace's pages; a click on a page, a card's name or the room under its pages goes to the workspace as it was",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      ctx.onCleanup { env.modals.dismiss() }
      let first = try await ctx.workspace(d, "Overview A", tree: [("a", ["a1"]), ("b", [])])
      let second = try await ctx.workspace(d, "Overview B", tree: [("c", [])])
      // The first workspace shows a, the second c.
      await d.e2eSelectWorkspace(id: first.ws)
      try await ctx.waitUntil("its rows show", timeout: 5) { await ctx.rowFrame(d, first["a"]) != nil }
      try await ctx.clickRow(d, w, first["a"])
      await d.e2eSelectWorkspace(id: second.ws)
      try await ctx.waitUntil("its rows show", timeout: 5) { await ctx.rowFrame(d, second["c"]) != nil }
      try await ctx.clickRow(d, w, second["c"])
      ctx.expectEqual(d.e2eCurrentWorkspaceID(), second.ws, "the second workspace is shown")

      try await openOverview(ctx, env, w)
      let here = try await shown(ctx, card(second.ws), in: w, "this workspace's card")
      ctx.expect(here.width > 200, "the sheet opens with this workspace's card in view", "\(here)")
      for name in ["a", "a1", "b"] {
        _ = try await shown(ctx, page(first[name]), in: w, "page \(name) on the other workspace's card")
      }
      _ = try await shown(ctx, page(second["c"]), in: w, "page c on this workspace's card")
      let parent = try await shown(ctx, page(first["a"]), in: w, "a"), child = try await shown(ctx, page(first["a1"]), in: w, "a1")
      ctx.expect(child.minY < parent.minY, "a subpage is listed under its page", "a \(parent) a1 \(child)")
      _ = ctx.capture(w, "workspace-overview")
      // The pointer on the other card: it rises as this workspace's card is.
      let other = try await shown(ctx, card(first.ws), in: w, "the other card")
      await E2EInput.hover(to: NSPoint(x: other.midX, y: other.maxY - 20), in: w)
      await ctx.sleep(0.4)
      // Only the real pointer counts (`E2EInput.hover` moves it only in an active foreground run): elsewhere it stays
      // where it rested, no hover counts, and this picture shows no card raised.
      _ = ctx.capture(w, "workspace-overview-hover")
      if NSApp.isActive && !E2EBackground.enabled {
        ctx.expectEqual(WorkspaceOverviewState.shown?.pointedCard?.uuidString, first.ws, "the card under the pointer is the raised one")
      }

      // A click on a page: the sheet closes on its workspace, showing the page it showed (a), not the one clicked.
      let b = try await shown(ctx, page(first["b"]), in: w, "page b")
      await E2EInput.click(at: NSPoint(x: b.midX, y: b.midY), in: w)
      try await ctx.waitUntil("the sheet closes and the page's workspace shows", timeout: 5) {
        env.modals.modal == nil && d.e2eCurrentWorkspaceID() == first.ws
      }
      try await ctx.waitUntil("page a is still the page shown", timeout: 10) { ctx.isDisplayed(d, w, first["a"]) }
      ctx.expect(!ctx.isDisplayed(d, w, first["b"]), "the page clicked isn't opened")
      ctx.expectEqual(ctx.order(d, first.ws), first.order, "nothing moved")

      // A click under a card's pages: that workspace (once the strip has scrolled to this workspace's card).
      try await openOverview(ctx, env, w)
      await ctx.sleep(0.4)
      let empty = try await shown(ctx, card(second.ws), in: w, "the other card")
      let last = try await shown(ctx, page(second["c"]), in: w, "its page")
      ctx.expect(empty.minY < last.minY - 40, "room under the card's pages", "card \(empty) c \(last)")
      await E2EInput.click(at: NSPoint(x: empty.midX, y: empty.minY + 20), in: w)
      try await ctx.waitUntil("the sheet closes on that workspace", timeout: 5) {
        env.modals.modal == nil && d.e2eCurrentWorkspaceID() == second.ws
      }
      try await ctx.waitUntil("its page is shown", timeout: 10) { ctx.isDisplayed(d, w, second["c"]) }
      await d.e2eSelectWorkspace(id: first.ws)

      // A click on a card's name: that workspace.
      try await openOverview(ctx, env, w)
      let header = try await shown(ctx, "workspaceOverview.header.\(second.ws)", in: w, "the other card's name")
      await E2EInput.click(at: NSPoint(x: header.minX + 30, y: header.midY), in: w)
      try await ctx.waitUntil("the sheet closes on that workspace", timeout: 5) {
        env.modals.modal == nil && d.e2eCurrentWorkspaceID() == second.ws
      }
    }

    // The real pointer only moves in a run in front (`E2EInput.hover`): a hover held back while it rests never counts.
    s.test("workspace overview: the pointer off a card, in the gap beside it, keeps that card raised, not this workspace's; ↩ goes to it",
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      ctx.onCleanup { env.modals.dismiss() }
      let home = try await ctx.workspace(d, "Overview gap A", tree: [("a", [])])
      let other = try await ctx.workspace(d, "Overview gap B", tree: [("b", [])])
      await d.e2eSelectWorkspace(id: home.ws)
      try await openOverview(ctx, env, w)
      let here = try await shown(ctx, card(home.ws), in: w, "this workspace's card")
      let there = try await shown(ctx, card(other.ws), in: w, "the other card")
      // The two are side by side (new workspaces come one after the other): the gap is between them.
      let gapX = there.minX > here.maxX ? (here.maxX + there.minX) / 2 : (there.maxX + here.minX) / 2
      let gapWidth = there.minX > here.maxX ? there.minX - here.maxX : here.minX - there.maxX
      ctx.expect(abs(gapWidth - WorkspaceOverviewLayout.cardSpacing) < 1, "the two cards are side by side", "here \(here) there \(there)")
      @MainActor func raised() -> String? { WorkspaceOverviewState.shown?.raisedCard?.uuidString }
      await E2EInput.hover(to: NSPoint(x: there.midX, y: there.midY), in: w)
      try await ctx.waitUntil("the card under the pointer rises", timeout: 3) { raised() == other.ws }
      // Off it, into the gap: on no card, the one last pointed at stays raised (it went back to this window's own).
      await E2EInput.hover(to: NSPoint(x: gapX, y: there.midY), in: w)
      await ctx.sleep(0.4)
      _ = ctx.capture(w, "workspace-overview-gap")
      ctx.expectEqual(raised(), other.ws, "in the gap the card last pointed at is still the raised one")
      let homeID = try ctx.unwrap(UUID(uuidString: home.ws), "this workspace's id")
      ctx.expect(WorkspaceOverviewState.shown?.drawFlag(homeID).raised == false, "this workspace's card doesn't rise in the gap")
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("↩ goes to the raised card's workspace", timeout: 5) {
        env.modals.modal == nil && d.e2eCurrentWorkspaceID() == other.ws
      }
    }

    s.test("workspace overview: the workspace column's last tile opens it; the first arrow steps off this workspace's card, the arrows go a card at a time, ↩ goes to the card's workspace",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.classicSidebarSwitchShown()
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      // The tile is the workspace column's (the workspace row has no column).
      let rowWasOn = app.preferences.enableWorkspaceRow
      app.preferences.enableWorkspaceRow = false
      ctx.onCleanup {
        env.modals.dismiss()
        app.preferences.enableWorkspaceRow = rowWasOn
        app.workspaceRowSettingChanged()
      }
      let first = try await ctx.workspace(d, "Overview keys A", tree: [("a", []), ("b", []), ("c", [])])
      let second = try await ctx.workspace(d, "Overview keys B", tree: [("d", []), ("e", [])])
      await d.e2eSelectWorkspace(id: first.ws)
      try await ctx.clickRow(d, w, first["b"])

      try await ctx.waitUntil("the column's last tile shows", timeout: 3) { E2EViewFrames.frame("sidebar.allWorkspaces", in: w) != nil }
      let tile = try ctx.unwrap(E2EViewFrames.frame("sidebar.allWorkspaces", in: w), "the All workspaces tile")
      // Agent hub comes last: the tile is under it.
      ctx.expect(app.library.visibleWorkspaces.last?.isSpecial == true, "Agent hub is the last workspace")
      let special = app.library.visibleWorkspaces.last(where: \.isSpecial).flatMap { d.e2eWorkspaceTileFrame(workspaceID: $0.id.uuidString) }
      if let special { ctx.expect(tile.maxY <= special.minY + 0.5, "it is under the special workspaces' tiles", "tile \(tile) last special \(special)") }
      // Its box at rest, then hovered: the lid up and the clutter hopped (`ClutterBoxGlyph`).
      ctx.log("All workspaces tile \(tile)")
      _ = ctx.capture(w, "all-workspaces-tile-rest")
      // A quick pass of the pointer: the box settles back as it was, no piece dipping into it.
      await E2EInput.hover(to: NSPoint(x: tile.midX, y: tile.midY), in: w)
      await ctx.sleep(0.05)
      await E2EInput.hover(to: NSPoint(x: tile.maxX + 60, y: tile.midY), in: w)
      await ctx.sleep(0.3)
      _ = ctx.capture(w, "all-workspaces-tile-quick-pass")
      // Hovered: on its way out after 0.1 s (the lid part-way up), all out by 0.8 s.
      await E2EInput.hover(to: NSPoint(x: tile.midX, y: tile.midY), in: w)
      await ctx.sleep(0.1)
      _ = ctx.capture(w, "all-workspaces-tile-opening")
      await ctx.sleep(0.7)
      _ = ctx.capture(w, "all-workspaces-tile-hovered")
      await E2EInput.click(at: NSPoint(x: tile.midX, y: tile.midY), in: w)
      try await searchHasKeyboard(ctx, env, w)
      _ = try await shown(ctx, card(first.ws), in: w, "this workspace's card")

      @MainActor func highlight() -> String? { WorkspaceOverviewState.shown?.highlight?.uuidString }
      // The two cards are side by side; which is at the left is the library's order.
      let order = WorkspaceOverview.workspaces(in: app.library).map(\.id.uuidString)
      let (atFirst, atSecond) = (try ctx.unwrap(order.firstIndex(of: first.ws), "first card"), try ctx.unwrap(order.firstIndex(of: second.ws), "second card"))
      ctx.expectEqual(abs(atFirst - atSecond), 1, "the two workspaces' cards are side by side")
      let toSecond: E2EInput.Key = atFirst < atSecond ? .rightArrow : .leftArrow, toFirst: E2EInput.Key = atFirst < atSecond ? .leftArrow : .rightArrow
      let names = [first.ws: "the first card", second.ws: "the second card"]
      @MainActor func on() -> String { highlight().map { names[$0] ?? "another card" } ?? "nothing" }
      /// Presses a key and waits for the highlight to be on a card.
      @MainActor func press(_ key: E2EInput.Key, _ what: String, lands id: String) async throws {
        await E2EInput.press(key, in: w)
        await ctx.sleep(0.25)
        ctx.log("\(what): on \(on())")
        try await ctx.waitUntil(what, timeout: 3) { highlight() == id }
      }
      ctx.expect(highlight() == nil, "nothing is highlighted before a key")
      try await press(toSecond, "the first arrow goes from this workspace's card to the one beside", lands: second.ws)
      _ = ctx.capture(w, "workspace-overview-keys")
      try await press(toFirst, "the other arrow comes back", lands: first.ws)
      try await press(atFirst < atSecond ? .downArrow : .upArrow, "↑ / ↓ go a card at a time too", lands: second.ws)
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("↩ goes to its workspace", timeout: 5) {
        env.modals.modal == nil && d.e2eCurrentWorkspaceID() == second.ws
      }

      // With a search typed, ← and → are the field's own: the highlight stays.
      try await openOverview(ctx, env, w)
      await E2EInput.type("Overview keys A", in: w)
      try await ctx.waitUntil("the search leaves this card", timeout: 3) {
        E2EViewFrames.frame(card(second.ws), in: w) == nil && highlight() == first.ws
      }
      await E2EInput.press(.leftArrow, in: w)
      await ctx.sleep(0.2)
      ctx.expectEqual(highlight(), first.ws, "← moved the caret, not the highlight")

      // With the workspace row (no column), the button is in the sidebar's bottom-left corner, under the pages, and opens the
      // workspace picker, whose last line opens the sheet.
      env.modals.dismiss()
      app.preferences.enableWorkspaceRow = true
      app.workspaceRowSettingChanged()
      try await ctx.waitUntil("the button shows with the workspace row", timeout: 3) {
        E2EViewFrames.frame("sidebar.allWorkspaces", in: w) != nil
      }
      let corner = try ctx.unwrap(E2EViewFrames.frame("sidebar.allWorkspaces", in: w), "the bottom-left button")
      let sidebar = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w), "sidebar")
      ctx.expect(corner.minX - sidebar.minX < 24 && corner.minY - sidebar.minY < 24, "in the sidebar's bottom-left corner",
                 "button \(corner) sidebar \(sidebar)")
      ctx.log("bottom-left button \(corner)")
      _ = ctx.capture(w, "all-workspaces-corner-rest")
      await E2EInput.hover(to: NSPoint(x: corner.midX, y: corner.midY), in: w)
      await ctx.sleep(0.8)
      _ = ctx.capture(w, "all-workspaces-corner-hovered")
      await E2EInput.click(at: NSPoint(x: corner.midX, y: corner.midY), in: w)
      try await ctx.waitUntil("the picker opens", timeout: 3) { app.workspaceRow.isInteractive }
      ctx.expect(env.modals.modal == nil, "not the sheet")
      try await E2EWindowHelpers.click(ctx, "workspaceRow.gallery", in: w)
      try await searchHasKeyboard(ctx, env, w)
      app.preferences.enableWorkspaceRow = false
      app.workspaceRowSettingChanged()

      // ⇧⌘A closes the sheet from its search field, and opens it again.
      await E2EInput.press("a", modifiers: [.command, .shift], in: w)
      try await ctx.waitUntil("⇧⌘A closes the sheet", timeout: 3) { env.modals.modal == nil }
      await E2EInput.press("a", modifiers: [.command, .shift], in: w)
      try await ctx.waitUntil("⇧⌘A opens it again", timeout: 5) { env.modals.modal == .workspaceOverview }
    }

    s.test("workspace overview: a page dragged onto another card moves there with its subpage and the sheet stays; ⌘Z and the toast's Undo put it back",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      ctx.onCleanup { env.modals.dismiss() }
      let first = try await ctx.workspace(d, "Overview from", tree: [("a", ["a1"]), ("b", [])])
      let second = try await ctx.workspace(d, "Overview to", tree: [("c", [])])
      try await ctx.clickRow(d, w, second["c"])
      for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }

      @MainActor func dragToSecond(_ label: String) async throws {
        let from = try await shown(ctx, page(first["a"]), in: w, "page a")
        let to = try await shown(ctx, card(second.ws), in: w, "the other card")
        var lit = false
        await E2EInput.drag(from: NSPoint(x: from.minX + 60, y: from.midY), to: NSPoint(x: to.midX, y: to.midY), in: w, duration: 0.7,
                            holdAtEnd: 0.3) { _, _ in
          if E2EViewFrames.frame("workspaceOverview.dragPreview", in: w) != nil { lit = true }
        }
        ctx.expect(lit, "\(label): the page floats under the pointer during the drag")
        try await ctx.waitUntil("\(label): the page and its subpage are in the other workspace, at its end", timeout: 5) {
          ctx.order(d, second.ws) == [second["c"], first["a"], first["a1"]]
        }
        ctx.expectEqual(ctx.order(d, first.ws), [first["b"]], "\(label): they left their workspace")
        ctx.expect(ctx.isDescendant(d, first["a1"], of: first["a"]), "\(label): still its subpage")
        ctx.expect(env.modals.modal == .workspaceOverview, "\(label): the sheet stays up")
        ctx.expectEqual(d.e2eCurrentWorkspaceID(), second.ws, "\(label): the window stays on its workspace")
        _ = try await shown(ctx, page(first["a"]), in: w, "\(label): the moved page on its new card")
      }
      @MainActor func backInPlace(_ label: String) async throws {
        try await ctx.waitUntil("\(label): the page is back in its place with its subpage", timeout: 5) {
          ctx.order(d, first.ws) == first.order && ctx.order(d, second.ws) == [second["c"]]
        }
        ctx.expect(env.modals.modal == .workspaceOverview, "\(label): the sheet is still up")
        ctx.expectEqual(d.e2eCurrentWorkspaceID(), second.ws, "\(label): nothing was gone to")
      }

      try await openOverview(ctx, env, w)
      try await dragToSecond("first drag")
      _ = ctx.capture(w, "workspace-overview-moved")
      // ⌘Z with nothing typed in the search field: the app's undo.
      await E2EInput.press("z", modifiers: .command, in: w)
      try await backInPlace("⌘Z")

      try await dragToSecond("second drag")
      // The toast shows above the sheet, and its Undo takes the click there.
      try await ctx.waitUntil("the move's toast offers Undo above the sheet", timeout: 3) {
        E2EViewFrames.frame("toast.action", in: w) != nil && app.toasts.visibleToasts.contains { $0.action?.title == "Undo" }
      }
      // The pointer rests on it first (the toast slides in, and takes the first toast's place): then its frame is read.
      var undo = try ctx.unwrap(E2EViewFrames.frame("toast.action", in: w), "the toast's Undo")
      await E2EInput.hover(to: NSPoint(x: undo.midX, y: undo.midY), in: w)
      await ctx.sleep(0.5)
      undo = E2EViewFrames.frame("toast.action", in: w) ?? undo
      await E2EInput.click(at: NSPoint(x: undo.midX, y: undo.midY), in: w)
      try await backInPlace("the toast's Undo")

      // Dropped on its own card, or outside any card: nothing moves.
      let from = try await shown(ctx, page(first["a"]), in: w, "page a")
      let own = try await shown(ctx, card(first.ws), in: w, "its own card")
      await E2EInput.drag(from: NSPoint(x: from.minX + 60, y: from.midY), to: NSPoint(x: own.midX, y: own.minY + 30), in: w)
      let search = try await shown(ctx, "workspaceOverview.search", in: w, "the search field")
      await E2EInput.drag(from: NSPoint(x: from.minX + 60, y: from.midY), to: NSPoint(x: search.maxX + 40, y: search.midY), in: w)
      await ctx.sleep(0.3)
      ctx.expectEqual(ctx.order(d, first.ws), first.order, "a drop on its own card or off the cards moves nothing")
      ctx.expect(env.modals.modal == .workspaceOverview, "and the sheet is still up")
      ctx.expect(E2EViewFrames.frame("workspaceOverview.dragPreview", in: w) == nil, "the floating page is gone")
    }

    s.test("workspace overview: search opens matching pages by keyboard, pointer and click; a name match opens its workspace; Esc clears then closes",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      ctx.onCleanup { env.modals.dismiss() }
      // Names no page of a real profile has.
      let tag = "ov\(Int.random(in: 10_000...99_999))"
      let workspaceName = "\(tag)-workspace"
      let first = try await ctx.workspace(d, "Overview find \(workspaceName)", tree: [("\(tag)alpha", ["\(tag)kid"]), ("\(tag)beta", [])])
      let second = try await ctx.workspace(d, "Overview other \(workspaceName)", tree: [("\(tag)gamma", [])])
      await d.e2eSelectWorkspace(id: first.ws)
      try await ctx.clickRow(d, w, first["\(tag)alpha"])
      await d.e2eSelectWorkspace(id: second.ws)
      try await ctx.clickRow(d, w, second["\(tag)gamma"])

      try await openOverview(ctx, env, w)
      await E2EInput.type("\(tag)be", in: w)
      _ = try await shown(ctx, page(first["\(tag)beta"]), in: w, "the match")
      try await ctx.waitUntil("only the match's card is left", timeout: 3) {
        E2EViewFrames.frame(card(second.ws), in: w) == nil && E2EViewFrames.frame(page(first["\(tag)alpha"]), in: w) == nil
      }
      _ = ctx.capture(w, "workspace-overview-search")
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("↩ opens the matched page rather than the workspace's last page", timeout: 5) {
        env.modals.modal == nil && ctx.isDisplayed(d, w, first["\(tag)beta"])
      }

      // A subpage found, its page not a match: the page isn't shown, and the subpage opens.
      await d.e2eSelectWorkspace(id: second.ws)
      try await openOverview(ctx, env, w)
      await E2EInput.type("\(tag)ki", in: w)
      let subpage = try await shown(ctx, page(first["\(tag)kid"]), in: w, "the matching subpage")
      ctx.expect(E2EViewFrames.frame(page(first["\(tag)alpha"]), in: w) == nil, "its page, no match, isn't shown")
      await E2EInput.click(at: NSPoint(x: subpage.midX, y: subpage.midY), in: w)
      try await ctx.waitUntil("a click opens the matched subpage", timeout: 5) {
        env.modals.modal == nil && ctx.isDisplayed(d, w, first["\(tag)kid"])
      }

      // Search for all fixture pages. The keys follow their displayed order within each card.
      let firstMatch = try ctx.unwrap(first.order.first, "the first result")
      let nextMatch = try ctx.unwrap(first.order.dropFirst().first, "the second result")
      try await ctx.clickRow(d, w, firstMatch)
      await d.e2eSelectWorkspace(id: second.ws)
      try await openOverview(ctx, env, w)
      await E2EInput.type(tag, in: w)
      _ = try await shown(ctx, page(nextMatch), in: w, "the second result in the first workspace")
      await E2EInput.press(.downArrow, in: w)
      await E2EInput.press(.upArrow, in: w)
      await E2EInput.press(.downArrow, in: w)
      let otherMatch = try await shown(ctx, page(second["\(tag)gamma"]), in: w, "a match in the other workspace")
      _ = ctx.capture(w, "workspace-overview-search-selection")
      // The pointer picks a match too: moving onto another card's matching row moves the highlight there.
      let gamma = try ctx.unwrap(UUID(uuidString: second["\(tag)gamma"]), "the other match's ID")
      let lastMatch = try ctx.unwrap(first.order.last, "the last result in the first workspace")
      await E2EInput.hover(to: NSPoint(x: otherMatch.midX, y: otherMatch.midY), in: w)
      try await ctx.waitUntil("the pointer is over the other matching card", timeout: 3) {
        WorkspaceOverviewState.shown?.pointedCard?.uuidString == second.ws
      }
      // What a pick costs, as the pointer goes between matching rows on two cards, then on one: the two rows it moves
      // between, and the raise's two cards (as the pointer alone raises them; some runs those cards' rows too), never
      // the sheet. Read on the cheapest pick: what a pick itself costs comes with every one, and the app redrawing for
      // its own reasons (a page loading elsewhere) only adds to some.
      if let ownRow = E2EViewFrames.frame(page(lastMatch), in: w), let topRow = E2EViewFrames.frame(page(firstMatch), in: w) {
        func counts() -> [Int] { [WorkspaceOverviewModalView.bodies, WorkspaceOverviewCardView.bodies, WorkspaceOverviewPageRow.bodies] }
        func moves(_ a: CGRect, _ b: CGRect) async -> [[Int]] {
          var picks: [[Int]] = []
          for _ in 0..<2 {
            for row in [a, b] {
              let before = counts()
              await E2EInput.hover(to: NSPoint(x: row.midX, y: row.midY), in: w)
              await ctx.sleep(0.15)
              picks.append(zip(counts(), before).map { $0 - $1 })
            }
          }
          return picks
        }
        await ctx.sleep(0.3)
        let across = await moves(ownRow, otherMatch), within = await moves(topRow, ownRow)
        for (label, picks) in [("across", across), ("within", within)] {
          for (i, name) in ["sheet", "card", "row"].enumerated() {
            ctx.metric("pick \(label): \(name) bodies per pick", Double(picks.map { $0[i] }.reduce(0, +)) / Double(picks.count), unit: "count")
          }
          ctx.expect(picks.contains { $0[0] == 0 }, "a pick \(label) cards doesn't re-evaluate the sheet",
                     "sheet, card, row bodies by pick: \(picks)")
        }
        await E2EInput.hover(to: NSPoint(x: otherMatch.midX, y: otherMatch.midY), in: w)
      }
      _ = await ctx.poll(timeout: 1) { WorkspaceOverviewState.shown?.highlightedPage == gamma }
      await ctx.sleep(0.3)
      _ = ctx.capture(w, "workspace-overview-search-hover")
      ctx.expectEqual(WorkspaceOverviewState.shown?.highlightedPage, gamma, "the pointer moves the highlight to the matching row under it")
      ctx.expectEqual(WorkspaceOverviewState.shown?.raisedCard?.uuidString, second.ws, "the raised card is the highlighted page's")
      // The keys go on from it, to the first card's last result (from the keys' own match ↑ would have gone to the first
      // result), and the pointer resting on the row doesn't take the highlight back.
      await E2EInput.press(.upArrow, in: w)
      await ctx.sleep(0.3)
      ctx.expectEqual(WorkspaceOverviewState.shown?.highlightedPage?.uuidString, lastMatch,
                      "↑ goes on from the pointer's match, and the resting pointer leaves it there")
      ctx.expectEqual(WorkspaceOverviewState.shown?.raisedCard?.uuidString, first.ws, "the raise goes with the keys' match")
      await E2EInput.hover(to: NSPoint(x: otherMatch.midX + 4, y: otherMatch.midY), in: w)
      try await ctx.waitUntil("a move on the row takes the highlight again", timeout: 3) {
        WorkspaceOverviewState.shown?.highlightedPage == gamma
      }
      // Typing under the pointer resting on that row: the search starts on its first match again, and the rows laid out
      // anew under the still pointer don't take the highlight back.
      await E2EInput.press(.delete, in: w)
      await E2EInput.type(String(tag.suffix(1)), in: w)
      await ctx.sleep(0.3)
      ctx.expectEqual(WorkspaceOverviewState.shown?.highlightedPage?.uuidString, firstMatch,
                      "typing under a resting pointer leaves the highlight on the search's first match")
      await E2EInput.hover(to: NSPoint(x: otherMatch.midX - 4, y: otherMatch.midY), in: w)
      try await ctx.waitUntil("a move on the row takes the highlight after typing", timeout: 3) {
        WorkspaceOverviewState.shown?.highlightedPage == gamma
      }
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("Return opens the match the pointer picked", timeout: 5) {
        env.modals.modal == nil && ctx.isDisplayed(d, w, second["\(tag)gamma"])
      }

      // A page highlight holds while the pointer is on its card's rows, the gaps between them included; off them (here a
      // card's name) it goes, and ↩ goes to the raised card's workspace.
      await d.e2eSelectWorkspace(id: second.ws)
      try await openOverview(ctx, env, w)
      await E2EInput.type(tag, in: w)
      let topRow = try await shown(ctx, page(firstMatch), in: w, "the first result")
      let nextRow = try await shown(ctx, page(nextMatch), in: w, "the second result")
      let pickedTop = try ctx.unwrap(UUID(uuidString: firstMatch), "the first result's ID")
      await E2EInput.hover(to: NSPoint(x: topRow.midX, y: topRow.midY), in: w)
      try await ctx.waitUntil("the pointer picks the first result", timeout: 3) {
        WorkspaceOverviewState.shown?.highlightedPage == pickedTop
      }
      let (lower, upper) = topRow.minY < nextRow.minY ? (topRow, nextRow) : (nextRow, topRow)
      await E2EInput.hover(to: NSPoint(x: topRow.midX, y: (lower.maxY + upper.minY) / 2), in: w)
      await ctx.sleep(0.3)
      ctx.expectEqual(WorkspaceOverviewState.shown?.highlightedPage, pickedTop, "the gap between two rows keeps the highlight")
      let gammaRow = try await shown(ctx, page(second["\(tag)gamma"]), in: w, "the other card's match")
      await E2EInput.hover(to: NSPoint(x: gammaRow.midX, y: gammaRow.midY), in: w)
      try await ctx.waitUntil("the pointer picks the other card's match", timeout: 3) {
        WorkspaceOverviewState.shown?.highlightedPage == gamma
      }
      let firstName = try await shown(ctx, "workspaceOverview.header.\(first.ws)", in: w, "the first card's name")
      await E2EInput.hover(to: NSPoint(x: firstName.midX, y: firstName.midY), in: w)
      try await ctx.waitUntil("off its card's rows the page loses the highlight, and the card under the pointer is raised", timeout: 3) {
        WorkspaceOverviewState.shown?.highlightedPage == nil && WorkspaceOverviewState.shown?.raisedCard?.uuidString == first.ws
      }
      // The results changing (a matching page opening on the card the pointer left) keep it so: no page highlighted
      // there, the card under the pointer still raised.
      let extra = await d.e2eCreateTab(url: try ctx.fixture("/tab", ["n": "\(tag)delta"]), workspaceID: second.ws, parentID: nil, select: false)
      _ = try await shown(ctx, page(extra), in: w, "a new match on the card the pointer left")
      await ctx.sleep(0.2)
      ctx.expect(WorkspaceOverviewState.shown?.highlightedPage == nil && WorkspaceOverviewState.shown?.raisedCard?.uuidString == first.ws,
                 "the results changing bring no page highlight back",
                 "page \(WorkspaceOverviewState.shown?.highlightedPage?.uuidString ?? "none"), raised \(WorkspaceOverviewState.shown?.raisedCard?.uuidString ?? "none")")
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("Return goes to the raised card's workspace", timeout: 5) {
        env.modals.modal == nil && d.e2eCurrentWorkspaceID() == first.ws
      }
      await d.e2eCloseTab(id: extra)

      // A page the keys chose stays highlighted wherever the pointer goes: ↩ opens it with the pointer on another card's
      // name, that card raised.
      await d.e2eSelectWorkspace(id: second.ws)
      try await openOverview(ctx, env, w)
      await E2EInput.type(tag, in: w)
      _ = try await shown(ctx, page(nextMatch), in: w, "the second result")
      await E2EInput.press(.downArrow, in: w)
      let keyed = try ctx.unwrap(UUID(uuidString: nextMatch), "the second result's ID")
      ctx.expectEqual(WorkspaceOverviewState.shown?.highlightedPage, keyed, "↓ highlights the second result")
      let secondName = try await shown(ctx, "workspaceOverview.header.\(second.ws)", in: w, "the other card's name")
      await E2EInput.hover(to: NSPoint(x: secondName.midX, y: secondName.midY), in: w)
      try await ctx.waitUntil("the card under the pointer is raised", timeout: 3) {
        WorkspaceOverviewState.shown?.raisedCard?.uuidString == second.ws
      }
      await ctx.sleep(0.3)
      ctx.expectEqual(WorkspaceOverviewState.shown?.highlightedPage, keyed, "the keys' page keeps the highlight off its card")
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("Return opens the keys' page", timeout: 5) {
        env.modals.modal == nil && ctx.isDisplayed(d, w, nextMatch)
      }

      await d.e2eSelectWorkspace(id: second.ws)
      try await openOverview(ctx, env, w)
      await E2EInput.type("Overview find", in: w)
      _ = try await shown(ctx, page(first["\(tag)alpha"]), in: w, "the pages of a workspace found by name")
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("a workspace-name match opens its last page", timeout: 5) {
        env.modals.modal == nil && ctx.isDisplayed(d, w, nextMatch)
      }

      // If only workspace names match, Return follows the raised card.
      try await openOverview(ctx, env, w)
      await E2EInput.type(workspaceName, in: w)
      let otherCard = try await shown(ctx, card(second.ws), in: w, "the other workspace-name match")
      ctx.expectEqual(WorkspaceOverviewState.shown?.highlight?.uuidString, first.ws, "the keyboard starts on the first workspace")
      ctx.expect(WorkspaceOverviewState.shown?.highlightedPage == nil, "the workspace-name search highlights a card")
      await E2EInput.hover(to: NSPoint(x: otherCard.midX, y: otherCard.midY), in: w)
      try await ctx.waitUntil("the pointer raises the other workspace-name match", timeout: 3) {
        WorkspaceOverviewState.shown?.raisedCard?.uuidString == second.ws
      }
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("Return opens the raised workspace when only workspace names match", timeout: 5) {
        env.modals.modal == nil && ctx.isDisplayed(d, w, second["\(tag)gamma"])
      }

      try await openOverview(ctx, env, w)
      await E2EInput.type("\(tag)zzz", in: w)
      try await ctx.waitUntil("nothing matches", timeout: 3) {
        E2EViewFrames.frame("workspaceOverview.noMatch", in: w) != nil && E2EViewFrames.frame(card(first.ws), in: w) == nil
      }
      await E2EInput.press(.returnKey, in: w)
      ctx.expect(env.modals.modal == .workspaceOverview, "Return has no result to open")
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("Esc clears the search: every card is back", timeout: 3) {
        E2EViewFrames.frame(card(first.ws), in: w) != nil && E2EViewFrames.frame(card(second.ws), in: w) != nil
      }
      ctx.expect(env.modals.modal == .workspaceOverview, "the sheet is still up after the first Esc")
      // ↓ goes to a card; Esc closes without going there, the backdrop going with the sheet.
      await E2EInput.press(.downArrow, in: w)
      let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
      for event in CommandTrackSuites.keyEvents(.escape, in: w) { E2EInput.dispatch(event) }
      try await expectTheDimStaysGone(ctx, env, system, "Esc")
      ctx.expectEqual(d.e2eCurrentWorkspaceID(), second.ws, "nothing was gone to")
    }

    s.test("workspace overview: a search leaves out a page that doesn't match; its matching subpages show on their own, as top-level rows",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let scheme = app.colorScheme
      ctx.onCleanup {
        env.modals.dismiss()
        app.colorScheme = scheme
      }
      // A page that matches on its own, then a page that doesn't over two subpages that do: in this order in the sidebar
      // people have (with Classic sidebar on, the other way up: the parent first).
      let trip = try await ctx.workspace(d, "Weekend", tree: [("ctxpack", []), ("ctxparent", ["ctxa", "ctxb"])])
      for (name, title) in [("ctxparent", "Weekend plans"), ("ctxa", "Trip notes: Lisbon"), ("ctxb", "Trip notes: Porto"),
                            ("ctxpack", "Trip notes: packing list")] {
        app.renameTab(try ctx.unwrap(UUID(uuidString: trip[name]), name), title: title)
      }
      let other = try await ctx.workspace(d, "Elsewhere", tree: [("ctxother", [])])
      await d.e2eSelectWorkspace(id: other.ws)
      app.colorScheme = .light
      try await openOverview(ctx, env, w)
      await E2EInput.type("trip notes", in: w)
      for name in ["ctxa", "ctxb", "ctxpack"] { _ = try await shown(ctx, page(trip[name]), in: w, "match \(name)") }
      ctx.expect(E2EViewFrames.frame(page(trip["ctxparent"]), in: w) == nil, "the page that doesn't match isn't shown")
      let found = try ctx.unwrap(WorkspaceOverviewState.shown?.searchCards?.first { $0.id.uuidString == trip.ws }, "the card")
      ctx.expect(found.rows.allSatisfy { !$0.isSubpage }, "its subpages are top-level rows",
                 found.rows.map { "\($0.page.map { WorkspaceOverview.title(of: $0) } ?? $0.id) \($0.isSubpage ? "subpage" : "top")" }.joined(separator: ", "))
      // In the sidebar's order, as people have it: the packing list, then Lisbon and Porto (on their own).
      let lisbon = try ctx.unwrap(UUID(uuidString: trip["ctxa"]), "Lisbon")
      ctx.expectEqual(found.rows.compactMap { $0.page?.id.uuidString }, [trip["ctxpack"], trip["ctxa"], trip["ctxb"]],
                      "the matches in the sidebar's order")
      await E2EInput.press(.downArrow, in: w)
      ctx.expectEqual(WorkspaceOverviewState.shown?.highlightedPage, lisbon, "↓ goes from the first match to the next")
      if let card = E2EViewFrames.frame(card(trip.ws), in: w) { ctx.log("card \(card)") }
      _ = ctx.capture(w, "workspace-overview-search-subpages-light")
      app.colorScheme = .dark
      await ctx.sleep(0.6)
      _ = ctx.capture(w, "workspace-overview-search-subpages-dark")
    }

    // A search narrows the matching cards, down to one, and they show in their places at once, not sliding there.
    // Watched on
    // screen from a strip opened in the middle of a row of cards (as a real profile's is): each key that narrows the
    // matching cards, down to one, or brings them back, changes the strip in one frame, with nothing sliding after it.
    // Recorded with ScreenCaptureKit's window stream, the frames the window server shows: a window image has the window as
    // of its last commit, so a slide the AppKit app ran on Core Animation from one commit would show there only at its
    // ends. The card the keys raise eases its own look (the raise spec above): blanked where it eases in place.
    s.test("workspace overview: a search that narrows or widens the cards shows them in their places at once, with no slide",
           requires: shell.union([.captures])) { ctx in
      guard E2EWindowStream.isAvailable else { try ctx.skip("no Screen Recording permission (the window stream needs it)") }
      let (d, w) = try await ctx.shell()
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      ctx.onCleanup { env.modals.dismiss() }
      let tag = "sl\(Int.random(in: 10_000...99_999))"
      // A row of cards, five of them matching the tag between others that don't; "b" leaves the third and fifth of
      // them, "bq" the fifth.
      let pages: [[String]] = [["other1"], ["\(tag)a"], ["other2"], ["\(tag)a"], ["other3"], ["\(tag)b"], ["other4"],
                               ["\(tag)a"], ["other5"], ["\(tag)a", "\(tag)bq"], ["other6"]]
      var trees: [E2ETree] = []
      for (i, titles) in pages.enumerated() {
        let tree = try await ctx.workspace(d, "Overview slide \(i)", tree: titles.map { ($0, []) })
        if titles.contains(where: { $0.hasPrefix(tag) }) { for id in tree.order { try await ctx.clickRow(d, w, id) } }
        trees.append(tree)
      }
      let ids = try trees.map { try ctx.unwrap(UUID(uuidString: $0.ws), "a card's id") }
      // Opened on a card in the middle: the strip is scrolled.
      await d.e2eSelectWorkspace(id: trees[4].ws)
      try await openOverview(ctx, env, w)
      let state = try ctx.unwrap(WorkspaceOverviewState.shown, "the sheet's state")
      let strip = try ctx.unwrap(E2EViewFrames.frame("workspaceOverview.strip", in: w), "the strip")
      // Recorded only when asked for (`DEW_E2E_RECORD_VIDEO=1` in `DEW_E2E_APP_ENV`, for a before/after pair).
      let recorder = E2EVideoRecorder.isRequested ? E2EVideoRecorder(window: w, rect: strip) : nil
      ctx.onCleanup { _ = try? await recorder?.finish(to: ctx.artifactDirectory.appendingPathComponent("search-video")) }
      @MainActor func shownCards() -> [Int] { (state.searchCards ?? []).compactMap { ids.firstIndex(of: $0.id) } }
      @MainActor func xs() -> String {
        shownCards().map { i in "\(i)@\(state.cardFrames[ids[i]].map { "\(Int($0.minX))" } ?? "-")" }.joined(separator: " ")
      }

      /// `image` (a capture of `rect`, window coordinates) with `parts` (window coordinates) painted black.
      func blanked(_ image: CGImage, _ parts: [NSRect], in rect: NSRect) -> CGImage? {
        guard !parts.isEmpty else { return image }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let sx = CGFloat(image.width) / rect.width, sy = CGFloat(image.height) / rect.height
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for part in parts {
          context.fill(CGRect(x: (part.minX - rect.minX) * sx, y: (part.minY - rect.minY) * sy, width: part.width * sx, height: part.height * sy))
        }
        return context.makeImage()
      }
      /// The strip's frames from `act` until the cards are `expected` and 0.6 s after: how many changed from the one
      /// before. The first few that changed are kept as pictures.
      @MainActor func changes(_ name: String, expected: [Int], _ act: () async -> Void) async throws -> Int {
        // The pointer off the cards: a card rising under it is a change of its own.
        await E2EInput.hover(to: NSPoint(x: 6, y: 6), in: w)
        await ctx.sleep(0.6)
        let before = xs()
        @MainActor func frame(_ id: UUID?) -> NSRect? { id.flatMap { E2EViewFrames.frame(card($0.uuidString), in: w) } }
        let raisedBefore = state.raisedCard, raisedWas = frame(raisedBefore)
        let stream = try await E2EWindowStream.start(w, maxFrames: 200)
        // Stopped however the test ends (a failed step mustn't leave it recording into later tests).
        ctx.onCleanup { _ = await stream.stop() }
        try await ctx.waitUntil("\(name): the window stream's first frame", timeout: 3) { stream.frameCount > 0 }
        await ctx.sleep(0.05)
        let t0 = ProcessInfo.processInfo.systemUptime
        await act()
        try await ctx.waitUntil("\(name): the cards \(expected) show", timeout: 3) { shownCards() == expected }
        await ctx.sleep(0.6)
        let frames = await stream.stop().filter { $0.contentScale == 1 }
        // Only what eases in place, with its lift's shadow round it: the raised card where it is now (its lift plays
        // there), and the card raised before only when it's another card still shown where it was (it eases down in
        // place). A raised card that moved leaves its old place in the picture, so a slide of its own shows.
        let raisedNow = state.raisedCard
        var eases = [frame(raisedNow)]
        if let before = raisedBefore, before != raisedNow, let was = raisedWas, let now = frame(before),
           abs(now.minX - was.minX) < 0.5, abs(now.minY - was.minY) < 0.5 { eases.append(was) }
        let blanks = eases.compactMap { $0?.insetBy(dx: -14, dy: -14) }
        let shotRect = NSRect(origin: .zero, size: w.frame.size)
        let samples: [(time: TimeInterval, image: CGImage, thumb: [UInt8]?)] = frames.compactMap { f in
          guard let image = E2EScreenSampler.crop(f.image, part: strip, of: shotRect).flatMap({ blanked($0, blanks, in: strip) }) else { return nil }
          return (f.time, image, E2EScreenSampler.thumbnail(of: image))
        }
        // As fine as the stream allows: its frames are the same to the level while nothing moves (no frame but the
        // change itself differed by even 2 levels anywhere), and a card slid 40 pt over 0.3 s moves only 0.2-0.6 % of a
        // 64-pixel-wide thumbnail by more than 2 levels a frame (almost none by more than 8).
        let pairs = zip(samples.dropFirst(), samples).filter {
          (E2EScreenSampler.changedFraction($0.thumb, $1.thumb, threshold: 2) ?? 0) > 0.001
        }
        // A recording with few frames would pass "at most two changed" by having nothing to compare: a slide's 0.3 s
        // shows in about 18 frames at 60 Hz, and the change and the 0.6 s after it in about 40 (61-77 on the hosts).
        ctx.expect(samples.count >= 20, "\(name): the strip was recorded through the change", "\(samples.count) frames")
        ctx.log("\(name): \(pairs.count) of \(samples.count) captures changed, at " +
                pairs.map { String(format: "%.0f", ($0.0.time - t0) * 1000) }.joined(separator: ", ") + " ms; cards (index@x) \(before) → \(xs())")
        for (i, pair) in pairs.prefix(8).enumerated() {
          guard let png = NSBitmapImageRep(cgImage: pair.0.image).representation(using: .png, properties: [:]) else { continue }
          ctx.attach(png, name: String(format: "%@-%02d-%03.0fms.png", name, i, (pair.0.time - t0) * 1000), allowedWhenPrivate: true)
        }
        ctx.metric("wso.search.\(name)_frames_changed", samples: [Double(pairs.count)], unit: "count")
        return pairs.count
      }
      @MainActor func key(_ c: Character) async { await E2EInput.press(c, in: w) }
      // The tag as typed, a key at a time; then the keys that narrow it to one card, and the ones that bring them back.
      for c in tag { await key(c); await ctx.sleep(0.05) }
      try await ctx.waitUntil("the five matching cards show", timeout: 3) { shownCards() == [1, 3, 5, 7, 9] }
      // One change is the cards going; a second and a third, the next frame's rows, or the ease of a card that moved and
      // was lowered in the same update (its new place isn't blanked, so a slide of its own would show). Clean steps
      // showed at most three; up to five leaves room for those. A slide is many: a card slid 40 pt over 0.3 s changed
      // 17-20 frames, and any slide longer than about 100 ms changes 6 or more at 60 Hz.
      let steps: [(String, [Int], () async -> Void)] = [
        ("narrow-b", [5, 9], { await key("b") }),
        ("narrow-q", [9], { await key("q") }),
        ("widen-q", [5, 9], { await E2EInput.press(.delete, in: w) }),
        ("widen-b", [1, 3, 5, 7, 9], { await E2EInput.press(.delete, in: w) }),
      ]
      for (name, expected, act) in steps {
        let changed = try await changes(name, expected: expected, act)
        ctx.expect(changed <= 5, "\(name): the cards are in their places at once", "\(changed) frames changed")
      }
    }

    // The raise eases a card's own look (its fill, emboss, lift) over 0.15 s, and nothing else that changes in the same
    // update. Read on screen as the pointer moves
    // onto another card's matching row: the card rises with the pointer, and the row's highlight comes in the same
    // update. The row is lit at once; the card's fill under its rows goes up over the frames after.
    s.test("workspace overview: a raise eases the card's own look, and a row highlighted with it is lit at once",
           requires: shell.union([.captures])) { ctx in
      // Recorded with ScreenCaptureKit's window stream: the frames the window server shows. A window image
      // (`E2EScreenSampler`) has the window as of its last commit, so a raise the AppKit app hands to Core Animation in
      // one commit showed there only at its two ends on the hosts, where people (and the stream) see it ease.
      guard E2EWindowStream.isAvailable else { try ctx.skip("no Screen Recording permission (the window stream needs it)") }
      let (d, w) = try await ctx.shell()
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      ctx.onCleanup { env.modals.dismiss() }
      let tag = "rs\(Int.random(in: 10_000...99_999))"
      let first = try await ctx.workspace(d, "Overview raise one", tree: [("\(tag)one", [])])
      for id in first.order { try await ctx.clickRow(d, w, id) }
      let second = try await ctx.workspace(d, "Overview raise two", tree: [("\(tag)two", [])])
      for id in second.order { try await ctx.clickRow(d, w, id) }
      await d.e2eSelectWorkspace(id: first.ws)
      try await openOverview(ctx, env, w)
      await E2EInput.type(tag, in: w)
      let row = try await shown(ctx, page(second["\(tag)two"]), in: w, "the other card's match")
      let cardFrame = try await shown(ctx, card(second.ws), in: w, "the other card")
      let strip = try ctx.unwrap(E2EViewFrames.frame("workspaceOverview.strip", in: w), "the strip")
      let two = try ctx.unwrap(UUID(uuidString: second["\(tag)two"]), "the match's ID")
      // The keys' match is the first card's; the pointer off the cards.
      await E2EInput.hover(to: NSPoint(x: 6, y: 6), in: w)
      await ctx.sleep(0.6)
      ctx.expectEqual(WorkspaceOverviewState.shown?.raisedCard?.uuidString, first.ws, "the keys' card is raised first")
      // The row lit, and the card's empty fill under its rows (clear of its edge, its outline and the list's fade).
      let rowPart = row.insetBy(dx: 12, dy: 6)
      let fillPart = NSRect(x: cardFrame.minX + 24, y: cardFrame.minY + 24, width: cardFrame.width - 48, height: 40)
      // The fill's ease, as Core Animation draws it (its layer's presentation each few ms): window captures can go quiet
      // for longer than the raise right after the pointer moves, so they show how much it changes, not how.
      let cardView = try ctx.unwrap(E2EViewFrames.tagged(card(second.ws), in: w)?.view.superview as? WorkspaceOverviewSheet.CardView,
                                    "the other card's view")
      let fillLayer = try ctx.unwrap(cardView.subviews.first { $0 is WorkspaceOverviewSheet.Surface && $0.frame == cardView.bounds }?.layer,
                                     "the card's fill")
      @MainActor func rgba(_ color: CGColor?) -> [CGFloat] {
        guard let color = color?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let c = color.components, c.count >= 4 else { return [] }
        return Array(c.prefix(4))
      }
      @MainActor func distance(_ a: [CGFloat], _ b: [CGFloat]) -> CGFloat {
        a.count == 4 && b.count == 4 ? zip(a, b).map { abs($0 - $1) }.max() ?? 0 : 0
      }
      let fillFrom = rgba(fillLayer.backgroundColor)
      let stream = try await E2EWindowStream.start(w, maxFrames: 160)
      // Stopped however the test ends (a failed step mustn't leave it recording into later tests).
      ctx.onCleanup { _ = await stream.stop() }
      try await ctx.waitUntil("the window stream's first frame", timeout: 3) { stream.frameCount > 0 }
      let t0 = ProcessInfo.processInfo.systemUptime
      await E2EInput.hover(to: NSPoint(x: row.midX, y: row.midY), in: w)
      var fillPartWay: [String] = []
      let fillDone = await ctx.poll(timeout: 2, interval: 0.004) {
        let to = rgba(fillLayer.backgroundColor), full = distance(fillFrom, to)
        guard full > 0 else { return false }
        let done = 1 - distance(rgba(fillLayer.presentation()?.backgroundColor), to) / full
        if done > 0.15 && done < 0.85 {
          fillPartWay.append(String(format: "%.0f ms %.0f%%", (ProcessInfo.processInfo.systemUptime - t0) * 1000, done * 100))
        }
        return done >= 0.999
      }
      try await ctx.waitUntil("the pointer's row is highlighted", timeout: 3) { WorkspaceOverviewState.shown?.highlightedPage == two }
      await ctx.sleep(0.6)
      // The window's frames, in its own coordinates (the parts' window frames, bottom-left origin).
      // Frames ScreenCaptureKit scaled down to fit (a child window past the window's bounds) map differently: left out.
      let shots = await stream.stop().filter { $0.contentScale == 1 }.map { (time: $0.time, image: $0.image) }
      let shotRect = NSRect(origin: .zero, size: w.frame.size)
      ctx.expectEqual(WorkspaceOverviewState.shown?.raisedCard?.uuidString, second.ws, "the pointer's card is raised")

      /// How far each capture from `t0` is between the part's look before and its settled look (0–1), and the change's
      /// size (0–255 in the most changed channel of the part's mean color).
      func progress(_ part: NSRect) -> (full: Double, steps: [(time: Double, done: Double)]) {
        let means = shots.compactMap { E2EScreenSampler.mean(of: $0.image, part: part, of: shotRect, at: $0.time) }
        guard let before = means.last(where: { $0.time < t0 }), let settled = means.last else { return (0, []) }
        let full = settled.distance(to: before)
        guard full > 0 else { return (0, []) }
        return (full, means.filter { $0.time >= t0 }.map { ($0.time - t0, 1 - $0.distance(to: settled) / full) })
      }
      func between(_ steps: [(time: Double, done: Double)], _ low: Double, _ high: Double) -> [String] {
        steps.filter { $0.done > low && $0.done < high }.map { String(format: "%.0f ms %.0f%%", $0.time * 1000, $0.done * 100) }
      }
      let lit = progress(rowPart), fill = progress(fillPart)
      let litMid = between(lit.steps, 0.25, 0.75), fillMid = between(fill.steps, 0.15, 0.85)
      ctx.log(String(format: "row: %.0f levels, part way: %@; card fill: %.0f levels, part way: %@", lit.full,
                     litMid.joined(separator: ", "), fill.full, fillMid.joined(separator: ", ")))
      // Frames of the change, for a before/after strip.
      var last: CGImage?
      var kept = 0
      for shot in shots where shot.time >= t0 - 0.05 && kept < 14 {
        let image = shot.image
        if let last, let a = E2EScreenSampler.mean(of: image, part: fillPart, of: shotRect, at: 0),
           let b = E2EScreenSampler.mean(of: last, part: fillPart, of: shotRect, at: 0),
           let c = E2EScreenSampler.mean(of: image, part: rowPart, of: shotRect, at: 0),
           let e = E2EScreenSampler.mean(of: last, part: rowPart, of: shotRect, at: 0),
           a.distance(to: b) < 0.5 && c.distance(to: e) < 0.5 { continue }
        last = image
        // The strip, as the window image shows it (its pixels per point; y from the top).
        let sx = CGFloat(image.width) / shotRect.width, sy = CGFloat(image.height) / shotRect.height
        let crop = CGRect(x: strip.minX * sx, y: (shotRect.maxY - strip.maxY) * sy, width: strip.width * sx, height: strip.height * sy)
        guard let png = NSBitmapImageRep(cgImage: image.cropping(to: crop.integral) ?? image).representation(using: .png, properties: [:])
        else { continue }
        ctx.attach(png, name: String(format: "raise-%02d-%+04.0fms.png", kept, (shot.time - t0) * 1000), allowedWhenPrivate: true)
        kept += 1
      }
      ctx.expect(lit.full >= 8, "the row's highlight shows", String(format: "%.0f levels", lit.full))
      // No frame shows the row part way. The window stream sends nothing for a little over 0.1 s after the pointer moves,
      // so this catches only a fade longer than that gap, not one that runs with the card's quick raise.
      ctx.expect(litMid.isEmpty, "the row is lit at once, not faded in with the card's raise", litMid.joined(separator: ", "))
      ctx.expect(fill.full >= 2, "the card's fill changes with the raise", String(format: "%.0f levels", fill.full))
      ctx.expect(fillDone && !fillPartWay.isEmpty, "the card's fill eases up, as Core Animation draws it",
                 "part way: \(fillPartWay.joined(separator: ", ")); reached: \(fillDone)")
    }

    s.test("workspace overview: a page held on the strip's edge brings in the cards past it and drops on one, its own card out of sight",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      ctx.onCleanup { env.modals.dismiss() }
      // Enough workspaces that the strip scrolls, whatever the profile has: the target first, the page's own last.
      let target = try await ctx.workspace(d, "Overview far", tree: [("t", [])])
      for i in 1...4 { _ = try await ctx.workspace(d, "Overview between \(i)", tree: [("f\(i)", [])]) }
      let source = try await ctx.workspace(d, "Overview near", tree: [("a", []), ("b", [])])
      try await ctx.clickRow(d, w, source["b"])

      try await openOverview(ctx, env, w)
      let from = try await shown(ctx, page(source["a"]), in: w, "page a")
      let strip = try await shown(ctx, "workspaceOverview.strip", in: w, "the strip of cards")
      try ctx.require((E2EViewFrames.visibleFrame(card(target.ws), in: w)?.width ?? 0) < 200, "the far card starts out of sight",
                      "window \(w.frame.size)")
      let drag = await E2EDragGesture.begin(at: NSPoint(x: from.minX + 60, y: from.midY), in: w)
      // Held just inside the strip's leading edge: the strip brings in a card at a time.
      await drag.move(to: NSPoint(x: strip.minX + 20, y: from.midY), duration: 0.5)
      var steps = 0
      while (E2EViewFrames.visibleFrame(card(target.ws), in: w)?.width ?? 0) < 270, steps < 80 {
        await drag.hover(0.15)
        steps += 1
      }
      let arrived = try ctx.unwrap(E2EViewFrames.visibleFrame(card(target.ws), in: w), "the far card, brought into the strip")
      ctx.expect(arrived.width >= 270, "the strip scrolled the far card into view under the held page", "\(arrived) after \(steps) holds")
      ctx.log("its own card now: \(String(describing: E2EViewFrames.visibleFrame(card(source.ws), in: w)))")
      ctx.expect(E2EViewFrames.frame("workspaceOverview.dragPreview", in: w) != nil, "the page is still held")
      // Off the edge, the strip stops (a card may still be on its way in): then the far card is where it stays.
      await drag.move(to: NSPoint(x: strip.midX, y: from.midY), duration: 0.2)
      await drag.hover(0.7)
      let far = try ctx.unwrap(E2EViewFrames.visibleFrame(card(target.ws), in: w), "the far card, once the strip is still")
      try ctx.require(far.width >= 200, "the far card is still in the strip", "\(far)")
      await drag.move(to: NSPoint(x: far.midX, y: far.midY), duration: 0.4)
      await drag.hover(0.2)
      ctx.expectEqual(WorkspaceOverviewState.shown?.dropTarget?.uuidString, target.ws, "the far card is the one the page would land on")
      await drag.release()
      do {
        try await ctx.waitUntil("the page is in the far workspace", timeout: 5) { ctx.order(d, target.ws) == [target["t"], source["a"]] }
      } catch {
        let holder = d.e2eWorkspaces().first { $0.tabs.contains { $0.id == source["a"] } }
        ctx.log("the page is in \(holder?.id == source.ws ? "its own workspace" : holder?.id == target.ws ? "the far one" : "another workspace")")
        throw error
      }
      ctx.expectEqual(ctx.order(d, source.ws), [source["b"]], "it left its workspace")
      ctx.expect(env.modals.modal == .workspaceOverview, "the sheet stays up")
      ctx.expectEqual(d.e2eCurrentWorkspaceID(), source.ws, "the window stays on its workspace")
    }

    s.test("workspace overview: a card far out of sight draws no pages until the strip brings it near; then they show",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      ctx.onCleanup { env.modals.dismiss() }
      // The far card first, its page's own last, enough cards between them that the strip can't show both.
      let far = try await ctx.workspace(d, "Overview drawn later", tree: [("t", [])])
      for i in 1...6 { _ = try await ctx.workspace(d, "Overview gap \(i)", tree: [("g\(i)", [])]) }
      let here = try await ctx.workspace(d, "Overview here", tree: [("a", [])])
      try await ctx.clickRow(d, w, here["a"])

      try await openOverview(ctx, env, w)
      _ = try await shown(ctx, page(here["a"]), in: w, "this workspace's page, from the start")
      try ctx.require(E2EViewFrames.visibleFrame(card(far.ws), in: w) == nil, "the far card starts out of sight", "window \(w.frame.size)")
      ctx.expect(E2EViewFrames.frame(card(far.ws), in: w, pastLeftEdge: true) != nil, "it has its frame (pages can be dropped on it)")
      await ctx.sleep(0.5)
      ctx.expect(E2EViewFrames.frame(page(far["t"]), in: w, pastLeftEdge: true) == nil, "its page isn't drawn")
      // The keys walk to it: the strip brings it in, with its page.
      var presses = 0
      while WorkspaceOverviewState.shown?.highlight?.uuidString != far.ws, presses < 40 {
        await E2EInput.press(.leftArrow, in: w)
        await ctx.sleep(0.1)
        presses += 1
      }
      _ = try await shown(ctx, page(far["t"]), in: w, "its page, once the card is in view")
      _ = ctx.capture(w, "far-card-pages")
    }

    s.test("workspace overview: an incognito workspace's card keeps its pages back and takes no page from a normal workspace",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      let incognito = app.actions.createPrivateWorkspace(goTo: false)
      ctx.onCleanup {
        env.modals.dismiss()
        app.actions.deleteWorkspace(incognito, undoable: false, userInitiated: false)
      }
      let secret = try ctx.unwrap(app.actions.createTab(in: incognito, url: try ctx.fixture("/tab", ["n": "secret"])), "an incognito page")
      let normal = try await ctx.workspace(d, "Overview normal", tree: [("a", []), ("b", [])])
      try await ctx.clickRow(d, w, normal["b"])

      try await openOverview(ctx, env, w)
      let hat = try await shown(ctx, card(incognito.id.uuidString), in: w, "the incognito workspace's card")
      ctx.expect(E2EViewFrames.frame(page(secret.id.uuidString), in: w) == nil, "its page isn't listed from a normal workspace")
      let from = try await shown(ctx, page(normal["a"]), in: w, "page a")
      await E2EInput.drag(from: NSPoint(x: from.minX + 60, y: from.midY), to: NSPoint(x: hat.midX, y: hat.midY), in: w, holdAtEnd: 0.3)
      await ctx.sleep(0.3)
      ctx.expectEqual(ctx.order(d, normal.ws), normal.order, "a normal page doesn't go into an incognito workspace")
      ctx.expectEqual(incognito.tabs.filter { !$0.isFreshNewPage }.map(\.id), [secret.id], "and nothing arrived there")
      env.modals.dismiss()

      // From the incognito workspace, its pages show.
      await d.e2eSelectWorkspace(id: incognito.id.uuidString)
      try await ctx.waitUntil("the incognito workspace shows", timeout: 3) { d.e2eCurrentWorkspaceID() == incognito.id.uuidString }
      try await openOverview(ctx, env, w)
      _ = try await shown(ctx, page(secret.id.uuidString), in: w, "its page, listed from an incognito workspace")
    }
  }
}
