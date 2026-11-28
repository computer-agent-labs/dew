#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Set up with Dew, its core: a plan for two imported-looking windows applied in one go in the real app, then
/// one Undo. Screenshots of each workspace before, after and undone, for review. No model: the plan is written here, by
/// the ids `SetupScope` gives, as Dew Agent's would be.
final class DewSetupSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("setup-core") { s in
      s.summary = "Set up with Dew: a whole layout applied at once, and one Undo — mock server"
      let ui: Set<E2ERequirement> = [.fixtures, .shellDriver]

      s.test("a plan for two windows: new workspaces, a folder, locked pages, order, archive; then one Undo", timeout: 180, requires: ui) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        E2ECommandDriver.system?.env.modals.dismiss()

        @MainActor func workspace(_ title: String, _ pages: [String], from n: Int) async throws -> Workspace {
          let names = pages.indices.map { "p\($0)" }
          let urls = try pages.indices.reversed().map { try ctx.fixture("/tab", ["n": "\(n + $0)"]) }
          let t = try await ctx.workspace(d, title, tree: names.map { ($0, []) }, urls: urls)
          ctx.onCleanup { await d.e2eDeleteWorkspace(id: t.ws) }
          let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
          for (tab, title) in zip(ws.tabs.filter { $0.parent == nil && !$0.isNewPage }, pages) { app.actions.renameTab(tab, as: title) }
          return ws
        }
        @MainActor func show(_ ws: Workspace, _ name: String) async {
          app.actions.goToWorkspace(ws)
          await ctx.sleep(0.6)
          ctx.capture(w, name)
        }

        let one = try await workspace("Chrome window 1", [
          "Standup notes – Google Docs", "PR 812: sync fix – GitHub", "Flights to Lisbon – Google Flights",
          "PR 815: import tabs – GitHub", "Q4 roadmap – Figma", "PR 820: sidebar – GitHub", "Pasta e ceci – NYT Cooking",
          "PR 821: undo – GitHub", "Hotel in Alfama – Booking.com",
        ], from: 500)
        let two = try await workspace("Chrome window 2", [
          "Miso soup – Just One Cookbook", "Lisbon tram map", "Shakshuka – Serious Eats", "Pastéis de nata near Belém",
        ], from: 600)
        await show(one, "1-before-window-1")
        await show(two, "2-before-window-2")

        let scope = SetupScope(library: app.library)
        @MainActor func id(_ title: String) throws -> String {
          try ctx.unwrap(scope.pages.first { $0.page.titleForTabRow == title }?.id, "page \(title)")
        }
        @MainActor func ws(_ workspace: Workspace) throws -> String { try ctx.unwrap(scope.workspaces.first { $0.workspace === workspace }?.id, "workspace") }
        let prs = try ["PR 812: sync fix – GitHub", "PR 815: import tabs – GitHub", "PR 820: sidebar – GitHub", "PR 821: undo – GitHub"].map(id)
        let plan = """
          {"workspaces": [
            {"ws": "\(try ws(one))", "title": "Work", "icon": "💼", "why": "Weekday tools and reviews",
             "locked": ["\(try id("Standup notes – Google Docs"))"],
             "items": [{"folder": "Reviews", "icon": "🔍", "pages": \(prs)}, "\(try id("Q4 roadmap – Figma"))"]},
            {"new": "n1", "title": "Lisbon Trip", "icon": "✈️", "why": "Plans for the trip",
             "items": ["\(try id("Flights to Lisbon – Google Flights"))", "\(try id("Hotel in Alfama – Booking.com"))",
                       "\(try id("Lisbon tram map"))", "\(try id("Pastéis de nata near Belém"))"]},
            {"new": "n2", "title": "Recipes", "icon": "🍳", "why": "Cooking pages you keep open",
             "items": ["\(try id("Pasta e ceci – NYT Cooking"))", "\(try id("Miso soup – Just One Cookbook"))",
                       "\(try id("Shakshuka – Serious Eats"))"]}],
           "order": ["\(try ws(one))", "n1", "n2"],
           "archive": ["\(try ws(two))"]}
          """
        let change: SetupChange
        switch SetupPlanCheck.check(try ctx.unwrap(SetupPlan.parse(plan), "plan"), scope: scope, library: app.library) {
        case .success(let checked): change = checked
        case .failure(let failure): throw E2EFailure(description: "plan refused: \(failure)")
        }
        ctx.expect(change.newWorkspaces == 2 && change.movedPages == 7 && change.folders == 1,
                   "2 new workspaces, 7 pages moved, 1 folder (got \(change.newWorkspaces), \(change.movedPages), \(change.folders))")

        let (titleBefore, iconBefore) = (one.title, one.icon)
        let undoBefore = app.undoStack.actions.count
        let record = app.actions.applySetup(change, scope: scope)
        app.actions.registerSetupUndo(record)
        await ctx.sleep(0.5)
        let trip = try ctx.unwrap(app.library.workspaces.first { $0.title == "Lisbon Trip" }, "Lisbon Trip")
        let recipes = try ctx.unwrap(app.library.workspaces.first { $0.title == "Recipes" }, "Recipes")
        ctx.expect(one.title == "Work" && one.icon == "💼", "window 1 is Work 💼")
        ctx.expect(app.library.archivedWorkspaces.contains(two), "window 2, left empty, is archived")
        ctx.expect(one.tabs.first?.locked == true, "the standup notes are locked at the top")
        ctx.expect(one.folders.contains { $0.name == "Reviews" && FolderLayout.pages(in: $0).count == 4 }, "a Reviews folder with the 4 PRs")
        ctx.expect(trip.tabs.count == 4 && recipes.tabs.count == 3, "4 trip pages, 3 recipes")
        let order = app.library.workspaces.filter { [one, trip, recipes].contains($0) }
        ctx.expect(order == [one, trip, recipes], "the plan's order")
        ctx.expect(app.undoStack.actions.count == undoBefore + 1, "one Undo")
        await show(one, "3-after-work")
        await show(trip, "4-after-lisbon-trip")
        await show(recipes, "5-after-recipes")

        // ⌘Z: the one Undo.
        let undone = app.undoStack.undo()
        ctx.expect(undone == "Setup", "⌘Z undoes the setup (got \(undone ?? "nothing"))")
        await ctx.sleep(0.5)
        ctx.expect(one.title == titleBefore && one.icon == iconBefore && one.folders.isEmpty && !(one.tabs.first?.locked ?? true),
                   "window 1 as it was: its name, no folder, nothing locked")
        ctx.expect(app.library.workspaces.contains(two) && two.tabs.count == 4, "window 2 back with its 4 pages")
        ctx.expect(!app.library.workspaces.contains(trip) && !app.library.workspaces.contains(recipes), "setup's workspaces gone")
        await show(one, "6-undone-window-1")
        await show(two, "7-undone-window-2")
      }
    }]
  }
}
