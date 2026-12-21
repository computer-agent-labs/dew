#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Naming a shelf: a click on empty space in the Shelves modal keeps the name being typed, in a
/// shelf's card header and on the New shelf card, as Return does, and Esc still drops it. Empty space takes no focus,
/// so before the mouse-down monitor (`savesOnClickAway`) the field stayed open with the typing unsaved. The fields open
/// as ⋯ › Rename and a click on New shelf open them, from `ShelvesModalView.scenarioRows` (a run in the background
/// can't type into a window that isn't key); the click away is a real click posted to the window. ⋯ › Rename again while
/// a name is typed puts the shelf's name back with nothing of the replaced typing left to undo.
extension UISuites {
  func addShelfNameTests(_ s: E2ESuite) {
    s.test("shelves: a click on empty space keeps a shelf's name, in its header and on New shelf; Esc drops it",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let library = app.library
      let scheme = app.preferences.colorScheme
      app.preferences.colorScheme = .light
      app.updatePalette()
      DemoContent.clearShelves(app: app)
      ctx.onCleanup {
        ShelvesModalView.scenarioRows = .init()
        // Shelves is the command layer's modal (`env.modals`), not one of the page's questions (`app.modals`): left
        // open, the next test's keys went to it.
        env.modals.dismiss()
        while app.cards.top != nil { app.cards.topList.dismiss() }
        DemoContent.clearShelves(app: app)
        app.preferences.colorScheme = scheme
        app.updatePalette()
      }
      let recipes = library.addShelf(title: "Recipes", icon: "🍞", at: Date())
      @MainActor func title() -> String? { library.shelfItem(recipes.id)?.title }
      @MainActor func shelfTitles() -> [String] { library.shelves.map(\.title) }
      @MainActor func open(_ rows: ShelvesModalView.ScenarioRows) async throws {
        while app.cards.top != nil { app.cards.topList.dismiss() }
        await ctx.sleep(0.3)
        ShelvesModalView.scenarioRows = rows
        env.modals.present(.shelves)
        try await ctx.waitUntil("Shelves open", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "shelves" }
        await ctx.sleep(0.6)   // the field laid out and focused (its `.task`)
        ShelvesModalView.scenarioRows = .init()
      }
      // A click at `dx, dy` points from the modal panel's top left.
      @MainActor func click(_ dx: CGFloat, _ dy: CGFloat) async throws {
        let view = try ctx.unwrap(w.contentView, "content view")
        let size = view.bounds.size
        let geo = ShellGeometry(.shell(of: app, windowSize: size))
        let card = DewUIState.Layout.modalCard(for: .shelves, windowSize: size, topBarBottom: geo.topBar.maxY)
        let fromTop = CGFloat(card.y) + dy
        let point = NSPoint(x: CGFloat(card.x ?? 0) + dx, y: view.isFlipped ? fromTop : size.height - fromTop)
        await E2EInput.click(at: view.convert(point, to: nil), in: w)
      }
      // Inside the panel, above its title: nothing there takes a click.
      @MainActor func clickEmptySpace() async throws { try await click(30, 20) }

      // The header: a new name typed. A click in its own field leaves it open; one on empty space keeps the name.
      try await open(.init(draft: "Recipes to try", renamingShelf: recipes.id))
      _ = ctx.capture(w, "1-header-editing")
      // Recipes' card is the second (the strip's 45 pt inset, Unsorted's 300 and 20 between), its name 20 pt in and
      // 160 pt below the panel's top.
      try await click(45 + 300 + 20 + 60, 160)
      await ctx.sleep(0.5)
      ctx.expectEqual(title(), "Recipes", "a click in the field itself keeps it open, the name not saved yet")
      ctx.expect(w.firstResponder is NSTextView, "the field still has the keyboard")
      try await clickEmptySpace()
      try await ctx.waitUntil("the header's name kept", timeout: 3) { title() == "Recipes to try" }
      await ctx.sleep(0.3)
      _ = ctx.capture(w, "2-header-kept")

      // ⋯ › Rename while a name is being typed puts the shelf's name back, and the typing it replaces leaves the field's
      // Undo: left there, its steps named ranges of the longer words, and ⌘Z ran one on the shorter ones (an
      // out-of-range exception, and Dew quit).
      try await open(.init(draft: "Recipes to try", renamingShelf: recipes.id))
      let typed = try ctx.unwrap(w.firstResponder as? NSTextView, "the name field has the keyboard")
      typed.moveToEndOfDocument(nil)
      typed.insertText(" this weekend", replacementRange: typed.selectedRange())
      typed.breakUndoCoalescing()
      ctx.expect(typed.undoManager?.canUndo == true, "the typing can be undone")
      @MainActor func card(_ view: NSView?) -> ShelfCard? {
        guard let view else { return nil }
        if let card = view as? ShelfCard, card.shelfID == recipes.id { return card }
        return view.subviews.lazy.compactMap(card).first
      }
      try ctx.unwrap(card(w.contentView), "Recipes' card").beginRename()
      ctx.expectEqual(typed.string, "Recipes to try", "Rename again puts the shelf's name back in the field")
      ctx.expect(typed.undoManager?.canUndo != true, "the typing it replaced is gone from the field's Undo")
      typed.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
      await ctx.sleep(0.3)
      ctx.expectEqual(title(), "Recipes to try", "Esc kept the name as it was")

      // Esc drops it: a click after that changes nothing.
      try await open(.init(draft: "Dropped", renamingShelf: recipes.id))
      let field = try ctx.unwrap(w.firstResponder as? NSTextView, "the name field has the keyboard")
      field.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
      await ctx.sleep(0.3)
      try await clickEmptySpace()
      await ctx.sleep(0.5)
      ctx.expectEqual(title(), "Recipes to try", "Esc dropped the name")

      // New shelf: a name typed, a click on empty space makes the shelf.
      try await open(.init(draft: "Reading", newShelf: true))
      _ = ctx.capture(w, "3-new-shelf-editing")
      try await clickEmptySpace()
      try await ctx.waitUntil("the new shelf made", timeout: 3) { shelfTitles() == ["Recipes to try", "Reading"] }
      await ctx.sleep(0.3)
      _ = ctx.capture(w, "4-new-shelf-made")

      // New shelf left empty: the click just closes the field.
      try await open(.init(draft: "", newShelf: true))
      try await clickEmptySpace()
      await ctx.sleep(0.5)
      ctx.expectEqual(shelfTitles(), ["Recipes to try", "Reading"], "no shelf without a name")

      // A quick click on the backdrop closes Shelves on its release (`ModalBackdropLayer`'s tap), before the save's
      // beat, so the save runs once the card's views are gone: the name is kept all the same. Left of the panel.
      @MainActor func shelvesOpen() -> Bool { E2EDrivers.commands?.e2ePresentedModalID == "shelves" }
      // Reading goes, so New shelf is in view again (the strip only makes the cards it shows).
      _ = library.removeShelfItems(library.shelves.filter { $0.title == "Reading" }.map(\.id))
      try await open(.init(draft: "Weekend", newShelf: true))
      ctx.expect(w.firstResponder is NSTextView, "New shelf's field is open")
      try await click(-30, 120)
      try await ctx.waitUntil("Shelves closed by the backdrop", timeout: 3) { !shelvesOpen() }
      ctx.log("New shelf: closed with \(shelfTitles().contains("Weekend") ? "the shelf already made" : "the save still to come")")
      try await ctx.waitUntil("the new shelf made after Shelves closed", timeout: 3) {
        shelfTitles() == ["Recipes to try", "Weekend"]
      }
      try await open(.init(draft: "Recipes for later", renamingShelf: recipes.id))
      ctx.expect(w.firstResponder is NSTextView, "the header's field is open")
      try await click(-30, 120)
      try await ctx.waitUntil("Shelves closed by the backdrop", timeout: 3) { !shelvesOpen() }
      ctx.log("header: closed with \(title() == "Recipes for later" ? "the name already kept" : "the save still to come")")
      try await ctx.waitUntil("the header's name kept after Shelves closed", timeout: 3) { title() == "Recipes for later" }
      // Shelves again shows both.
      try await open(.init())
      _ = ctx.capture(w, "5-after-backdrop")
    }
  }
}
