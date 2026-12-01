#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// D closes a page and its subpages and Z brings them back, with Edit ▸ Undo still on. With Workspaces & Pages syncing,
/// Z pressed while the close is on its way up must keep the pages: the push's answer (the close's own rows) mustn't
/// close them again, nor the app clear every Undo with them (`willRemoveTabs`). D and Z run as their keys do
/// (`CommandEnvironment.run(_:keyboardShortcut:)`, what the key pipeline calls): the race is sync's, whichever window
/// has the keyboard, so it runs in the background.
/// How many times live sync took pages away during the test (`willRemoveTabs`).
@MainActor private final class RemovalCount { var value = 0 }

extension DewSyncSuites {
  static func addUndoCloseTests(_ s: E2ESuite) {
    s.test("live: D on a page with subpages, then Z while the close is on its way up: the pages come back and stay, with the Undo before them",
           timeout: 90, requires: [.fixtures, .shellDriver]) { ctx in
      try Self.refusePrivateRun(ctx)
      try await E2EDew.resetMock(ctx)
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let backend = try E2EDew.backend(ctx)
      let sync = try ctx.unwrap(backend.sync, "cloud sync")
      let live = try ctx.unwrap(app.liveSync, "live sync")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let email = "sync-undo-close@example.com"
      try await E2EDew.signIn(ctx, email: email)
      let savedAutoSync = sync.autoSync, savedPoll = live.pollInterval
      ctx.onCleanup {
        _ = try? await E2EDew.mock(ctx, "POST", "/__mock/hold-pushes", body: ["email": email, "ms": 0])
        sync.setAutoSync(savedAutoSync, showNotification: false)
        live.pollInterval = savedPoll
      }
      // The mock has no WebSocket: live sync polls it, every second here.
      live.pollInterval = .seconds(1)
      sync.setAutoSync([.session], showNotification: false)
      try ctx.require(live.isActive, "live sync on with Workspaces & Pages")

      let t = try await ctx.workspace(d, "Undo close sync", tree: [("a", []), ("p", ["p1", "p2"]), ("c", [])])
      let page = try ctx.unwrap(UUID(uuidString: t["p"]).flatMap(app.findTab), "page p")
      let earlier = try ctx.unwrap(UUID(uuidString: t["c"]).flatMap(app.findTab), "page c")
      let subpages = try ["p1", "p2"].map { try ctx.unwrap(UUID(uuidString: t[$0]).flatMap(app.findTab), "subpage \($0)") }
      let workspace = try ctx.unwrap(app.currentWorkspace, "workspace")
      // Every time live sync takes pages away here (the app clears Undo then), logged with the stack around it.
      let removals = RemovalCount()
      let ours = [page, earlier] + subpages
      let appRemoval = live.willRemoveTabs
      live.willRemoveTabs = { tabs in
        removals.value += 1
        let mine = tabs.filter { tab in ours.contains { $0 === tab } }.count
        ctx.log("live sync removes \(tabs.count) page(s) here (\(mine) of this test's); Undo stack \(app.undoStack.actions.count) before")
        appRemoval?(tabs)
        ctx.log("Undo stack \(app.undoStack.actions.count) after")
      }
      ctx.onCleanup { live.willRemoveTabs = appRemoval }
      @MainActor func row(_ tab: BrowserTab) async throws -> JSONValue? {
        let records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
        return records.first { $0["collection"].string == "page" && $0["id"].string == tab.id.uuidString }
      }
      @MainActor func onServer(_ tabs: [BrowserTab]) async throws -> Bool {
        for tab in tabs { guard let r = try await row(tab), r["deleted"].bool != true else { return false } }
        return true
      }
      try await ctx.waitUntil("the pages are on the server", timeout: 15) { try await onServer([page, earlier] + subpages) }
      @MainActor func show(_ tab: BrowserTab) async throws {
        await d.e2eSelectTab(id: tab.id.uuidString)
        try await ctx.waitUntil("\(tab === page ? "p" : "c") shown", timeout: 5) { app.mainPaneTab === tab }
      }

      // The Undo stack is the app's: earlier tests in the launch leave their steps on it. This test counts its own.
      app.undoStack.removeAll { _ in true }

      // An earlier step: c marked as done, its close on the server.
      try await show(earlier)
      env.run(.doneMainPage, keyboardShortcut: true)
      try await ctx.waitUntil("c closed, on the server too", timeout: 10) {
        guard earlier.liveState.pendingDeletion else { return false }
        return try await row(earlier)?["deleted"].bool == true
      }
      try ctx.require(app.undoStack.actions.count == 1, "c's close is the one Undo", "\(app.undoStack.actions.map(\.title))")
      let order = workspace.tabs.map(\.id)

      // A slow network: the next close's push reaches the server, and its answer comes 3 s later.
      try await show(page)
      try await E2EDew.mock(ctx, "POST", "/__mock/hold-pushes", body: ["email": email, "ms": 3000])
      try await ctx.step("D: the page and its subpages are marked done") {
        env.run(.doneMainPage, keyboardShortcut: true)
        try await ctx.waitUntil("closed", timeout: 3) { page.liveState.pendingDeletion && subpages.allSatisfy(\.liveState.pendingDeletion) }
        ctx.expectEqual(app.undoStack.menuTitle, "Undo Mark as Done", "Edit ▸ Undo names the close")
        ctx.log("after D: Undo stack \(app.undoStack.actions.count)")
        try await ctx.waitUntil("the close is on the server, its answer on its way", timeout: 10) {
          try await row(page)?["deleted"].bool == true
        }
      }

      try await ctx.step("Z before the answer: the pages come back, and stay once the answer is in") {
        env.run(.undoLastAction, keyboardShortcut: true)
        @MainActor func back() -> Bool {
          !page.liveState.pendingDeletion && subpages.allSatisfy { !$0.liveState.pendingDeletion && $0.parent === page }
            && workspace.tabs.map(\.id) == order
        }
        try await ctx.waitUntil("Z brought them back, in place", timeout: 3) { back() }
        ctx.log("after Z: Undo stack \(app.undoStack.actions.count)")
        // The held answer (3 s), its apply, and polls after it.
        let closedAgain = await ctx.poll(timeout: 10) { !back() }
        ctx.log("after the answer: Undo stack \(app.undoStack.actions.count), live sync removals \(removals.value)")
        ctx.expect(!closedAgain, "the pages are still there after the close's answer came in",
                   "gone from the list again: \(([page] + subpages).filter { !workspace.tabs.contains($0) }.count) of 3")
        ctx.expect(app.undoStack.actions.count == 1, "c's close is still there to undo", "\(app.undoStack.actions.map(\.title))")
        try await E2EDew.mock(ctx, "POST", "/__mock/hold-pushes", body: ["email": email, "ms": 0])
        let up = await ctx.poll(timeout: 10) { (try? await onServer([page] + subpages)) == true }
        ctx.expect(up, "and they're on the server again")
      }
    }
  }
}
