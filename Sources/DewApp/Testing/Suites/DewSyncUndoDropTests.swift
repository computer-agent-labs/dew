#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Another Mac's delete takes away only the Undo steps it breaks (`UndoStack.drop`): a page closed here in another
/// workspace stays undoable, a step that restores the deleted page's workspace list goes, with its toast (also one titled
/// otherwise than its step, whose Undo would take back the step under it).
extension DewSyncSuites {
  static func addUndoDropTests(_ s: E2ESuite) {
    s.test("live: another Mac's delete drops only the Undo steps it breaks; a page closed here in another workspace still comes back",
           timeout: 90, requires: [.fixtures, .shellDriver]) { ctx in
      try Self.refusePrivateRun(ctx)
      try await E2EDew.resetMock(ctx)
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let backend = try E2EDew.backend(ctx)
      let sync = try ctx.unwrap(backend.sync, "cloud sync")
      let live = try ctx.unwrap(app.liveSync, "live sync")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let email = "sync-undo-drop@example.com"
      try await E2EDew.signIn(ctx, email: email)
      let savedAutoSync = sync.autoSync, savedPoll = live.pollInterval
      ctx.onCleanup {
        sync.setAutoSync(savedAutoSync, showNotification: false)
        live.pollInterval = savedPoll
      }
      // The mock has no WebSocket: live sync polls it, every second here.
      live.pollInterval = .seconds(1)
      sync.setAutoSync([.session], showNotification: false)
      try ctx.require(live.isActive, "live sync on with Workspaces & Pages")
      await ctx.lockedSectionOn()

      let tb = try await ctx.workspace(d, "Undo drop B", tree: [("y", []), ("z", [])])
      let workspaceB = try ctx.unwrap(app.currentWorkspace, "workspace B")
      let ta = try await ctx.workspace(d, "Undo drop A", tree: [("x", []), ("m", []), ("n", [])])
      let workspaceA = try ctx.unwrap(app.currentWorkspace, "workspace A")
      @MainActor func tab(_ t: E2ETree, _ name: String) throws -> BrowserTab {
        try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.findTab), "page \(name)")
      }
      let x = try tab(ta, "x"), m = try tab(ta, "m"), n = try tab(ta, "n"), y = try tab(tb, "y")
      let folder = try ctx.unwrap(app.actions.createFolder(in: workspaceA), "a folder in A")
      app.actions.move([m, n], into: folder)
      try await ctx.waitUntil("the pages are on the server", timeout: 15) {
        let records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
        let pages = Set(records.filter { $0["collection"].string == "page" && $0["deleted"].bool != true }.compactMap { $0["id"].string })
        return [x, m, n, y].allSatisfy { pages.contains($0.id.uuidString) }
      }

      // Here: y closed in B (by its key's command), then A's folder locked (its list restored on Undo; its toast,
      // "Pinned “…”", isn't titled as its step, "Folder pinned").
      await d.e2eSelectWorkspace(id: tb.ws)
      await d.e2eSelectTab(id: y.id.uuidString)
      try await ctx.waitUntil("y shown", timeout: 5) { app.mainPaneTab === y }
      let stepsBefore = app.undoStack.actions.count
      env.run(.doneMainPage, keyboardShortcut: true)
      try await ctx.waitUntil("y closed", timeout: 3) { y.liveState.pendingDeletion }
      app.actions.setLocked(true, for: folder)
      let titles = { app.undoStack.actions.dropFirst(stepsBefore).map(\.title) }
      try ctx.require(titles() == [BrowserActions.markedAsDoneTitle, "Folder pinned"], "two steps", "\(titles())")
      @MainActor func folderToast() -> Bool { app.allWindows.contains { $0.toasts.toasts.contains { $0.id.hasPrefix("undo.Pinned") } } }
      try ctx.require(folderToast(), "the folder's Undo toast is up")

      try await ctx.step("another Mac deletes x, in A: only A's folder step goes, and its toast") {
        let at = (Date().timeIntervalSince1970 + 1) * 1000
        _ = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "other-mac", "changes": [
          ["collection": "page", "id": x.id.uuidString, "delete": at],
        ]])
        try await ctx.waitUntil("x gone here", timeout: 10) { !workspaceA.tabs.contains(x) }
        ctx.expectEqual(titles(), [BrowserActions.markedAsDoneTitle], "y's close stays; A's folder step went")
        ctx.expectEqual(app.undoStack.menuTitle, "Undo Mark as Done", "Edit ▸ Undo names y's close")
        ctx.expect(!folderToast(), "the folder step's toast went with it")
      }

      try await ctx.step("Z: y comes back in B") {
        env.run(.undoLastAction, keyboardShortcut: true)
        try await ctx.waitUntil("y back", timeout: 3) { !y.liveState.pendingDeletion && workspaceB.tabs.contains(y) }
      }
    }
  }
}
