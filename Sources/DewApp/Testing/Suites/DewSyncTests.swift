import AppKit
import DewCore

/// Sync against the mock server (`scripts/mock-dew/sync.mjs`): live sync's records both ways (this Mac's edits up
/// within seconds, another Mac's down, history and settings included), and Settings › Account's Sync tiles, the Auto-sync
/// modal and the sidebar footer's sync button ("Last sync" tooltip, sync now) driven with real clicks. Synthetic data on
/// the throwaway profile `run-e2e.sh` makes; never in a private run (a real profile's session is never sent, even
/// locally).
final class DewSyncSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("sync") { s in
      s.summary = "Sync: live records both ways (structure, history, settings) and the Sync tiles — mock server"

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
        // Turned on: it syncs at once.
        func pageRecords() async throws -> [JSONValue] {
          (try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []).filter { $0["collection"].string == "page" }
        }
        try await ctx.waitUntil("the page is a record", timeout: 30) {
          try await pageRecords().contains { $0["fields"]["title"].string == "Sync prefs" } && sync.status == .idle
        }
        await ctx.sleep(0.4)
        ctx.capture(w, "preferences-syncing")

        // The third tile is a greyed-out "Incognito · Never synced"; no Private Browsing tile shows.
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
        try await ctx.waitUntil("synced", timeout: 30) { sync.status == .idle && sync.lastSync != nil }
        let button = try await ctx.visibleControl("sidebarFooter.sync", in: w, "the footer's sync button")
        let buttonCenter = NSPoint(x: button.midX, y: button.midY)
        await E2EInput.hover(to: buttonCenter, in: w)
        try await ctx.waitUntil("its tooltip shows", timeout: 3) {
          NSApp.windows.contains { $0 is TopBarToolTipWindow && $0.isVisible }
        }
        ctx.capture(w, "sidebar-last-save")
        ws.addToTabs(BrowserTab(url: try ctx.fixture("/nav/b.html"), title: "Sync prefs 2"))
        await E2EInput.click(at: buttonCenter, in: w)
        try await ctx.waitUntil("a click syncs the new page", timeout: 30) {
          try await pageRecords().contains { $0["fields"]["title"].string == "Sync prefs 2" } && sync.status == .idle
        }
        // Signed out: "Auto-sync off", and a click opens Auto-sync preferences.
        backend.account.logOut()
        try await ctx.waitUntil("signed out", timeout: 3) { !backend.account.isSignedIn }
        await E2EInput.click(at: buttonCenter, in: w)
        try await ctx.waitUntil("signed out, a click opens Auto-sync preferences", timeout: 3) { env.modals.modal == .autoSyncPreferences }
        env.modals.dismiss()
      }

      s.test("live: this Mac's edits go up as records within seconds, and another Mac's come down without a snapshot",
             requires: [.fixtures]) { ctx in
        try Self.refusePrivateRun(ctx)
        try await E2EDew.resetMock(ctx)
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        let email = "sync-live@example.com"
        try await E2EDew.signIn(ctx, email: email)
        let savedAutoSync = sync.autoSync
        // The mock has no WebSocket: live sync polls it, every second here.
        let savedPoll = live.pollInterval, savedAmbient = live.ambientDelay
        live.pollInterval = .seconds(1)
        live.ambientDelay = .seconds(1)
        sync.setAutoSync([], showNotification: false)
        ctx.expect(!live.isActive, "off while Workspaces & Pages is off")
        var made: [Workspace] = []
        ctx.onCleanup {
          for ws in made where app.library.contains(ws) { app.library.removeFromWorkspaces(ws) }
          sync.setAutoSync(savedAutoSync, showNotification: false)
          live.pollInterval = savedPoll
          live.ambientDelay = savedAmbient
        }

        // This Mac: a workspace with a page and a subpage, and an incognito workspace that never goes up.
        let ws = Workspace(title: "Live sync E2E", icon: "⚡️")
        app.library.insertIntoWorkspaces(ws, at: CreateWorkspaceUseCase.insertionIndex(in: app.library))
        made.append(ws)
        let urlA = try ctx.fixture("/nav/a.html"), urlB = try ctx.fixture("/nav/b.html"), urlC = try ctx.fixture("/nav/c.html")
        let a = BrowserTab(url: urlA, title: "Live A")
        let b = BrowserTab(url: urlB, title: "Live B")
        ws.addToTabs(a)
        ws.addToTabs(b)
        b.parent = a
        let secret = Workspace(title: "Live sync secret")
        secret.isPrivate = true
        app.library.insertIntoWorkspaces(secret, at: CreateWorkspaceUseCase.insertionIndex(in: app.library))
        made.append(secret)
        secret.addToTabs(BrowserTab(url: urlC, title: "Live secret"))

        sync.setAutoSync([.session], showNotification: false)
        ctx.expect(live.isActive, "on with Workspaces & Pages")
        var records: [JSONValue] = []
        func record(_ collection: String, _ id: UUID) -> JSONValue? {
          records.first { $0["collection"].string == collection && $0["id"].string == id.uuidString }
        }
        try await ctx.waitUntil("this Mac's workspace and pages are records", timeout: 15) {
          records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
          return record("page", b.id) != nil
        }
        ctx.expectEqual(record("workspace", ws.id)?["fields"]["title"].string, "Live sync E2E", "the workspace")
        ctx.expectEqual(record("page", a.id)?["fields"]["url"].string, urlA.absoluteString, "the page's URL")
        ctx.expectEqual(record("page", b.id)?["fields"]["parent"].string, a.id.uuidString, "the subpage's parent")
        ctx.expectEqual(record("page", a.id)?["device"].string, backend.config.deviceID, "from this Mac")
        ctx.expect(record("workspace", secret.id) == nil, "an incognito workspace never goes up")
        ctx.expect(!records.contains { $0["fields"]["title"].string == "Live secret" }, "nor its pages")

        // An edit here goes up by itself, about a second later.
        let started = Date()
        a.overriddenTitle = "Renamed here"
        try await ctx.waitUntil("the rename is on the server", timeout: 10) {
          records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
          return record("page", a.id)?["fields"]["overriddenTitle"].string == "Renamed here"
        }
        ctx.log("rename reached the server in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")

        // The other Mac: renames page B, adds a page under A, and makes a workspace with a page.
        let later = (Date().timeIntervalSince1970 + 1) * 1000
        let added = UUID(), otherWS = UUID(), otherPage = UUID()
        func set(_ fields: [String: Any]) -> [String: Any] { fields.mapValues { [$0, later] } }
        let pushed = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "other-mac", "changes": [
          ["collection": "page", "id": b.id.uuidString, "set": set(["overriddenTitle": "Renamed there"])],
          ["collection": "page", "id": added.uuidString, "create": true, "set": set([
            "workspace": ws.id.uuidString, "parent": a.id.uuidString, "order": b.sortKey + 1, "url": urlC.absoluteString, "title": "Added there",
            "favicon": NSNull(), "overriddenTitle": NSNull(), "side": false, "locked": false, "lockedUrl": NSNull(), "collapsed": false,
            "snooze": NSNull(), "folder": NSNull(), "divider": NSNull()])],
          ["collection": "workspace", "id": otherWS.uuidString, "create": true, "set": set([
            "title": "From the other Mac", "icon": "🛰️", "iconUrl": NSNull(), "profile": NSNull(), "autoClosing": false, "archived": NSNull(),
            "order": (app.library.regularVisibleWorkspaces.last?.sortKey ?? 0) + 1024])],
          ["collection": "page", "id": otherPage.uuidString, "create": true, "set": set([
            "workspace": otherWS.uuidString, "parent": NSNull(), "order": 0, "url": urlA.absoluteString, "title": "Other Mac's page"])],
        ]])
        ctx.expect((pushed["seq"].int ?? 0) > 0, "the other Mac's push went through")
        let arrived = Date()
        try await ctx.waitUntil("the other Mac's changes are here", timeout: 10) {
          app.library.workspace(withID: otherWS)?.tabs.isEmpty == false && ws.tabs.contains { $0.id == added }
        }
        ctx.log("the other Mac's changes arrived in \(String(format: "%.1f", Date().timeIntervalSince(arrived))) s (polling every second)")
        if let theirs = app.library.workspace(withID: otherWS) { made.append(theirs) }
        ctx.expectEqual(b.overriddenTitle, "Renamed there", "their rename")
        ctx.expectEqual(ws.tabs.map(\.id), [a.id, b.id, added], "their page in its place")
        ctx.expectEqual(ws.tabs.first { $0.id == added }?.parent?.id, a.id, "under page A")
        ctx.expectEqual(app.library.workspace(withID: otherWS)?.icon, "🛰️", "their workspace")
        ctx.expectEqual(app.library.workspace(withID: otherWS)?.tabs.first?.title, "Other Mac's page", "with its page")
        ctx.expect(!app.library.contains(secret) || secret.tabs.count == 1, "the incognito workspace is untouched")

        // The other Mac closes page B: it goes here.
        _ = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "other-mac", "changes": [
          ["collection": "page", "id": b.id.uuidString, "delete": later + 1000],
        ]])
        try await ctx.waitUntil("their close is here", timeout: 10) { !ws.tabs.contains(b) }

        // Quick goes up like any workspace, under its one id; a page another Mac sends into it locked (a Mac on a build from
        // before Quick) arrives unlocked. Snoozed there too (a build from before snooze went,
        // 2026-11-23): an ordinary page here, in the list.
        ctx.expect(record("workspace", Workspace.quickWorkspaceId) != nil, "Quick is a record")
        let quick = try ctx.unwrap(app.library.workspaces.first(where: \.isQuick), "Quick")
        let intoQuick = UUID()
        _ = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "other-mac", "changes": [
          ["collection": "page", "id": intoQuick.uuidString, "create": true, "set": set([
            "workspace": Workspace.quickWorkspaceId.uuidString, "parent": NSNull(), "order": 0, "url": urlB.absoluteString,
            "title": "Locked there", "favicon": NSNull(), "overriddenTitle": NSNull(), "side": false, "locked": true,
            "lockedUrl": urlB.absoluteString, "collapsed": false, "snooze": Date().timeIntervalSince1970 + 3600, "folder": NSNull(),
            "divider": NSNull()])],
        ]])
        try await ctx.waitUntil("their page is in Quick", timeout: 10) { quick.tabs.contains { $0.id == intoQuick } }
        let arrivedInQuick = try ctx.unwrap(quick.tabs.first { $0.id == intoQuick }, "the page in Quick")
        ctx.onCleanup { app.actions.removingTab(arrivedInQuick, userInitiated: false, canUndo: false) }
        ctx.expect(!arrivedInQuick.locked && arrivedInQuick.lockedURL == nil, "unlocked in Quick")
        ctx.expect(quick.primaryTabs.contains(arrivedInQuick), "shown in Quick's list though snoozed there")

        // History is records too: a visit here goes up; the other Mac's visit comes down.
        let visitURL = try ctx.fixture("/nav/a.html", ["live": "visit"])
        try await app.history.recordVisit(.init(url: visitURL, title: "Live visit", workspaceId: ws.id, tabId: a.id))
        live.visitRecorded()
        try await ctx.waitUntil("the visit is a record", timeout: 10) {
          records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
          return records.contains { $0["collection"].string == "visit" && $0["fields"]["url"].string == visitURL.absoluteString }
        }
        let theirVisit = try ctx.fixture("/nav/b.html", ["live": "theirs"])
        _ = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "other-mac", "changes": [
          ["collection": "visit", "id": UUID().uuidString, "create": true, "set": set([
            "url": theirVisit.absoluteString, "title": "Their visit", "time": Date().timeIntervalSince1970 - 60])],
        ]])
        try await ctx.waitUntil("their visit is here", timeout: 10) {
          let visits = try await app.history.visits(for: theirVisit)
          return !visits.isEmpty
        }

        // No whole session went either way, and nothing was offered.
        let counters = try await E2EDew.mock(ctx, "GET", "/__mock/state")["counters"].object ?? [:]
        ctx.expect((counters["/v1/sync/records"]?.int ?? 0) > 0, "it went through the records API")
        // No snapshot either way while live sync runs (a download always asks for its URL first).
        ctx.expect(!counters.keys.contains { $0.hasPrefix("/v1/sync/snapshots") }, "no snapshot went up or came down")
        ctx.expect(app.commandSystem?.env.modals.modal == nil, "no \"Continue where you left off?\"")
        ctx.expect(!live.state.hasPending, "nothing left to send")

        sync.setAutoSync([], showNotification: false)
        ctx.expect(!live.isActive, "off again")
      }
    }]
  }

  /// A real profile's session is never uploaded or replaced by a test, even against the local mock.
  @MainActor
  static func refusePrivateRun(_ ctx: E2EContext) throws {
    if E2EPrivacy.enabled { try ctx.skip("private run: sync tests never touch a real session") }
  }
}
