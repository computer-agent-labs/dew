import AppKit
import DewCore

/// Sync's switches against the mock server (`scripts/mock-dew/sync.mjs`): Preferences › Syncing's tiles, the Auto-sync
/// modal and the sidebar footer's sync button ("Last save" tooltip, a click) driven with real clicks. Synthetic data on
/// the throwaway profile `run-e2e.sh` makes; never in a private run (a real profile's session is never sent, even
/// locally).
final class DewSyncSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("sync") { s in
      s.summary = "Sync: the Syncing tab\'s tiles, the Auto-sync modal and the footer\'s sync button — mock server"

      s.test("preferences: Syncing's tiles set auto-sync (real clicks); the Auto-sync modal; the footer's sync button",
             requires: [.fixtures, .shellDriver, .foreground]) { ctx in
        try Self.refusePrivateRun(ctx)
        try await E2EDew.resetMock(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let email = "sync-prefs@example.com"
        try await E2EDew.signIn(ctx, email: email)
        let savedAutoSync = sync.autoSync
        sync.setAutoSync([], showNotification: false)
        ctx.onCleanup {
          env.modals.dismiss()
          sync.setAutoSync(savedAutoSync, showNotification: false)
        }
        @MainActor func click(_ id: String) async throws {
          let f = try await ctx.visibleControl(id, in: w, id)
          await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
        }
        // A page to sync.
        let ws = Workspace(title: "Sync prefs E2E", icon: "🧪")
        app.library.insertIntoWorkspaces(ws, at: CreateWorkspaceUseCase.insertionIndex(in: app.library))
        ws.addToTabs(BrowserTab(url: try ctx.fixture("/nav/a.html"), title: "Sync prefs"))
        ctx.onCleanup { app.library.removeFromWorkspaces(ws) }

        env.modals.present(.accountPreferences(.account))
        try await click("preferences.sync.tile.Cookies")
        try await ctx.waitUntil("Cookies on turns Workspaces & Pages on", timeout: 3) { sync.autoSync == [.session, .cookies] }
        ctx.expectEqual(SyncService.storedAutoSync(in: app.defaults), [.session, .cookies], "saved")
        await ctx.sleep(0.4)
        ctx.capture(w, "preferences-syncing")

        // The third tile is a greyed-out "Incognito · Never synced" (2026-10-12).
        ctx.expect(E2EViewFrames.frame("preferences.sync.tile.Private Browsing", in: w) == nil, "no Private Browsing tile")
        ctx.expect(E2EViewFrames.frame("preferences.sync.tile.Incognito", in: w) != nil, "the Incognito tile says it never syncs")
        let row = env.registry[.editAutoSyncPreferences]?.row?(env)
        ctx.expectEqual(row?.subtitle, "Session, Cookies", "the command's subtitle names the setting")
        try await click("preferences.sync.tile.Workspaces & Pages")
        try await ctx.waitUntil("Workspaces & Pages off turns everything off", timeout: 3) { sync.autoSync.isEmpty }
        ctx.expectEqual(env.registry[.editAutoSyncPreferences]?.row?(env)?.subtitle, "off", "command subtitle: off")
        await ctx.sleep(0.3)
        ctx.capture(w, "preferences-syncing-off")

        // The Auto-sync preferences modal: preselected Workspaces & Pages + Cookies while off.
        env.modals.present(.autoSyncPreferences)
        try await click("autoSync.tile.Cookies")
        ctx.expect(E2EViewFrames.frame("autoSync.tile.Private Browsing", in: w) == nil, "no Private Browsing tile in the modal either")
        ctx.expect(E2EViewFrames.frame("autoSync.tile.Incognito", in: w) != nil, "nor in the modal: Incognito, never synced")
        await ctx.sleep(0.3)
        ctx.capture(w, "autosync-modal")
        env.modals.dismiss()
        ctx.expect(sync.autoSync.isEmpty, "closing the modal without its button saves nothing")

        // The sidebar footer's sync button (`LastSyncView`: "Last save: …" is its tooltip; a click syncs now).
        sync.setAutoSync([.session], showNotification: false)
        let button = try await ctx.visibleControl("sidebarFooter.sync", in: w, "the footer's sync button")
        let buttonCenter = NSPoint(x: button.midX, y: button.midY)
        await E2EInput.hover(to: buttonCenter, in: w)
        try await ctx.waitUntil("its tooltip shows", timeout: 3) {
          NSApp.windows.contains { $0 !== w && $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
        }
        ctx.capture(w, "sidebar-last-save")
        ws.addToTabs(BrowserTab(url: try ctx.fixture("/nav/b.html"), title: "Sync prefs 2"))
        await E2EInput.click(at: buttonCenter, in: w)
        // Signed out: "Auto-sync off", and a click opens Auto-sync preferences.
        backend.account.logOut()
        try await ctx.waitUntil("signed out", timeout: 3) { !backend.account.isSignedIn }
        await E2EInput.click(at: buttonCenter, in: w)
        try await ctx.waitUntil("signed out, a click opens Auto-sync preferences", timeout: 3) { env.modals.modal == .autoSyncPreferences }
        env.modals.dismiss()
      }
    }]
  }

  /// A real profile's session is never uploaded or replaced by a test, even against the local mock.
  @MainActor
  static func refusePrivateRun(_ ctx: E2EContext) throws {
    if E2EPrivacy.enabled { try ctx.skip("private run: sync tests never touch a real session") }
  }
}
