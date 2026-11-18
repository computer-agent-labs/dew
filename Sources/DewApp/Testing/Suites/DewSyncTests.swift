import AppKit
import DewCore

/// Sync against the mock server (`scripts/mock-dew/sync.mjs`): live sync's records both ways (this Mac's edits up
/// within seconds, another Mac's down, history and settings included), and Settings › Account's Sync tiles and the
/// Auto-sync modal driven with real clicks (there's no sync button: auto-sync does it). Synthetic data on the throwaway
/// profile `run-e2e.sh` makes; never in a private run (a real profile's session is never sent, even locally).
final class DewSyncSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("sync") { s in
      s.summary = "Sync: live records both ways (structure, history, settings) and the Sync tiles — mock server"

      s.test("preferences: Syncing's tiles set auto-sync (real clicks); the Auto-sync modal",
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

        // Signed out at the end.
        backend.account.logOut()
        try await ctx.waitUntil("signed out", timeout: 3) { !backend.account.isSignedIn }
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

        // History and settings are records too: a visit here goes up; the other Mac's visit and its Dew Agent Tidy instructions come down.
        let visitURL = try ctx.fixture("/nav/a.html", ["live": "visit"])
        try await app.history.recordVisit(.init(url: visitURL, title: "Live visit", workspaceId: ws.id, tabId: a.id))
        live.visitRecorded()
        try await ctx.waitUntil("the visit is a record", timeout: 10) {
          records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
          return records.contains { $0["collection"].string == "visit" && $0["fields"]["url"].string == visitURL.absoluteString }
        }
        let theirVisit = try ctx.fixture("/nav/b.html", ["live": "theirs"])
        let savedTidy = backend.dewAgentSettings.tidyInstructions
        ctx.onCleanup { backend.dewAgentSettings.tidyInstructions = savedTidy }
        _ = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "other-mac", "changes": [
          ["collection": "visit", "id": UUID().uuidString, "create": true, "set": set([
            "url": theirVisit.absoluteString, "title": "Their visit", "time": Date().timeIntervalSince1970 - 60])],
          ["collection": "settings", "id": LiveSyncRecords.dewAgentID, "set": set(["tidyInstructions": "E2E by topic"])],
        ]])
        try await ctx.waitUntil("their visit and Tidy instructions are here", timeout: 10) {
          let visits = try await app.history.visits(for: theirVisit)
          return !visits.isEmpty && backend.dewAgentSettings.tidyInstructions == "E2E by topic"
        }

        // The keyboard and search settings: the other Mac's come down as they are (the shortcuts rebuilt with them), and
        // an edit here goes up.
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        let savedCommands = env.settings.settings
        ctx.onCleanup {
          env.settings.restore(savedCommands)
          env.shortcuts.rebuild()
        }
        let otherStyle: ShortcutMappingMode = savedCommands.shortcutMappingMode == .modern ? .traditional : .modern
        let theirKeys = [Shortcut("y", [.command, .option])]
        _ = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "other-mac", "changes": [
          ["collection": "commandsettings", "id": "all", "create": true, "set": set(["style": otherStyle.rawValue, "searchEngine": "duckDuckGo"])],
          ["collection": "remap", "id": CommandID.tidyWorkspace.rawValue, "create": true, "set": set(["keys": [["command", "option", "y"]]])],
        ]])
        try await ctx.waitUntil("their keyboard settings are here", timeout: 10) {
          env.shortcuts.mappingMode == otherStyle && env.settings.settings.preferredSearchEngine == .duckDuckGo
            && env.shortcuts.shortcuts(for: .tidyWorkspace) == theirKeys
        }
        let expert = !env.settings.settings.expertMode
        env.settings.settings.expertMode = expert
        try await ctx.waitUntil("this Mac's edit is on the server", timeout: 10) {
          records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
          return records.contains { $0["collection"].string == "commandsettings" && $0["fields"]["expertMode"].bool == expert }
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

      s.test("join: a Mac with its own session asks before joining an account that has one; nothing goes up until Combine",
             timeout: 120, requires: [.fixtures, .shellDriver]) { ctx in
        try Self.refusePrivateRun(ctx)
        try await E2EDew.resetMock(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        // An account this profile never synced: its first sync is a join.
        let email = "sync-join-\(UUID().uuidString.prefix(8).lowercased())@example.com"
        try await E2EDew.signIn(ctx, email: email)
        // How late a 0.1 s sleep wakes, five times (metrics: before, while asking, closed).
        @MainActor func lateness(_ phase: String) async {
          var latest = 0.0
          for _ in 0..<5 {
            let before = Date()
            await ctx.sleep(0.1)
            latest = max(latest, Date().timeIntervalSince(before) - 0.1)
          }
          ctx.metric("join.late_\(phase)_ms", latest * 1000)
        }
        await lateness("before")
        let savedAutoSync = sync.autoSync, savedPoll = live.pollInterval, savedKeys = sync.secondsSinceLastKey
        live.pollInterval = .seconds(1)
        // The user's typing elsewhere doesn't hold the question back here.
        sync.secondsSinceLastKey = { 60 }
        sync.setAutoSync([], showNotification: false)
        var made: [Workspace] = []
        ctx.onCleanup {
          if case .sensitiveOperation(let op) = env.modals.modal, op.title == SyncService.joinTitle { env.modals.dismiss() }
          for ws in made where app.library.contains(ws) { app.library.removeFromWorkspaces(ws) }
          sync.setAutoSync(savedAutoSync, showNotification: false)
          live.pollInterval = savedPoll
          sync.secondsSinceLastKey = savedKeys
        }

        // This Mac's own workspace, and the account's session from another Mac.
        let ws = Workspace(title: "Join E2E here", icon: "🧭")
        app.library.insertIntoWorkspaces(ws, at: CreateWorkspaceUseCase.insertionIndex(in: app.library))
        made.append(ws)
        ws.addToTabs(BrowserTab(url: try ctx.fixture("/nav/a.html"), title: "Join here"))
        let theirWS = UUID(), theirPage = UUID(), at = Date().timeIntervalSince1970 * 1000
        func set(_ fields: [String: Any]) -> [String: Any] { fields.mapValues { [$0, at] } }
        _ = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "other-mac", "changes": [
          ["collection": "workspace", "id": theirWS.uuidString, "create": true, "set": set([
            "title": "Join E2E there", "icon": "🛰️", "iconUrl": NSNull(), "profile": NSNull(), "autoClosing": false, "archived": NSNull(),
            "order": (app.library.regularVisibleWorkspaces.last?.sortKey ?? 0) + 1024])],
          ["collection": "page", "id": theirPage.uuidString, "create": true, "set": set([
            "workspace": theirWS.uuidString, "parent": NSNull(), "order": 0, "url": try ctx.fixture("/nav/b.html").absoluteString,
            "title": "Join there"])],
        ]])
        let deviceID = backend.config.deviceID
        @MainActor func mine() async throws -> [JSONValue] {
          let records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
          return records.filter { $0["device"].string == deviceID }
        }

        sync.setAutoSync([.session], showNotification: false)
        var question: SensitiveOperation?
        try await ctx.waitUntil("the join asks", timeout: 15) {
          if case .sensitiveOperation(let op) = env.modals.modal, op.title == SyncService.joinTitle { question = op }
          return question != nil
        }
        await ctx.sleep(0.4)
        ctx.capture(w, "join-question")
        let op = try ctx.unwrap(question, "the question")
        ctx.expectEqual(op.buttons.map(\.title), ["Combine", "Use your account's session", "Cancel"], "its two answers, and Cancel")
        ctx.expect(op.message.contains("Your account: 1 workspace, 1 page"), "the account's counts", op.message)
        ctx.expect(live.state.joining, "the join waits")
        ctx.expect(app.library.workspace(withID: theirWS) == nil, "nothing of the account's applied yet")
        // A few polls go by: nothing of this Mac's goes up.
        await lateness("modal")
        // Closed unanswered (Esc): still waiting, nothing goes up; "Sync now" shows it again.
        env.modals.clickOut(keyboardShortcut: true)
        ctx.expect(env.modals.modal == nil, "Esc closes it")
        await lateness("closed")
        await sync.syncNow()
        try await ctx.waitUntil("Sync now shows it again", timeout: 10) {
          if case .sensitiveOperation(let again) = env.modals.modal { return again.title == SyncService.joinTitle }
          return false
        }
        let sentWhileAsking = try await mine().count
        ctx.expectEqual(sentWhileAsking, 0, "nothing of this Mac's went up while it asks")

        let combined = Date()
        guard case .sensitiveOperation(let shown) = env.modals.modal else { try ctx.fail("the question isn't up") }
        shown.buttons[0].action()
        try await ctx.waitUntil("both sessions, here and on the server", timeout: 60) {
          // Driven here, not by the poll's timer (a background app's timers may be held back).
          await live.syncNow()
          let ours = try await mine()
          return app.library.workspace(withID: theirWS) != nil && ours.contains { $0["id"].string == ws.id.uuidString } && !live.state.joining
        }
        ctx.metric("join.combine_ms", Date().timeIntervalSince(combined) * 1000)
        if let theirs = app.library.workspace(withID: theirWS) { made.append(theirs) }
        ctx.expect(env.modals.modal == nil, "the question went away")
        ctx.expectEqual(app.library.workspace(withID: theirWS)?.tabs.first?.title, "Join there", "the account's page")
        sync.setAutoSync([], showNotification: false)
      }

      s.test("cookies: a site's set reads back exactly as applied, and a page's cookies read the same each time (nothing is sent again)",
             requires: [.fixtures, .realEngine]) { ctx in
        try Self.refusePrivateRun(ctx)
        let app = try ctx.unwrap(E2EDew.app, "app")
        let personal = app.library.profiles.filter(\.isPersonal)
        let jar = LiveCookies(store: EngineCookieStore(engine: ctx.engine))
        func record(_ key: LiveRecordKey) async -> LiveFields? { await jar.records(profiles: personal)[key] }
        func differences(_ a: LiveFields?, _ b: LiveFields?) -> String {
          let x = a?[LiveCookies.field]?.array ?? [], y = b?[LiveCookies.field]?.array ?? []
          var out: [String] = ["\(x.count) vs \(y.count) cookies"]
          for (c, d) in zip(x, y) where c != d {
            let co = c.object ?? [:], dobj = d.object ?? [:]
            let keys = Set(co.keys).union(dobj.keys).filter { co[$0] != dobj[$0] }.sorted()
            out.append("\(co["name"]?.string ?? "?"): \(keys.joined(separator: ","))")
          }
          return out.joined(separator: "; ")
        }

        // A page's own cookies: Set-Cookie with Max-Age, and document.cookie with an expiry.
        let page = try ctx.fixture("/cookie/set", ["name": "e2e_http", "value": "1", "maxAge": "604800"])
        let b = try await ctx.openBrowser(page, foreground: false)
        _ = try await ctx.waitForJS(b.handle, "(document.cookie = 'e2e_js=2; path=/; max-age=604800; samesite=strict', true)", timeout: 5)
        let host = try ctx.unwrap(page.host, "fixture host")
        let site = try ctx.unwrap(WebsiteDataCatalog.site(ofCookieDomain: host), "the fixture host's site")
        let key = LiveCookies.key(profileKey: "personal", site: site)
        ctx.onCleanup { _ = await jar.apply(LiveApplyPlan(upserts: [key: LiveCookies.emptySet]), profiles: personal) }
        try await ctx.waitUntil("the page's cookies are stored", timeout: 10) {
          ((await record(key))?[LiveCookies.field]?.array?.count ?? 0) >= 2
        }
        let first = await record(key)
        try await Task.sleep(for: .seconds(2))
        let second = await record(key)
        ctx.expectEqual(second, first, "read twice, the same set (\(differences(first, second)))")
        // The page sets its cookie again (a new Max-Age from now): the set is the same to the day.
        b.handle.reload(ignoringCache: false)
        try await ctx.waitForLoad(b, url: page)
        let reloaded = await record(key)
        ctx.expectEqual(reloaded, first, "after the page set it again, the same set (\(differences(first, reloaded)))")
        // Applied as another Mac would send it, it reads back the same.
        if let first { _ = await jar.apply(LiveApplyPlan(upserts: [key: first]), profiles: personal) }
        let roundTrip = await record(key)
        ctx.expectEqual(roundTrip, first, "applied back, the same set (\(differences(first, roundTrip)))")

        // Another Mac's set with every kind of cookie: host-only and domain, a path, Secure, HttpOnly, each SameSite, a
        // priority, a __Host- and a __Secure- name.
        let day = 86_400.0
        let expires = ((Date().timeIntervalSince1970 + 30 * day) / day).rounded(.up) * day
        let other = "e2e-cookies.example"
        func cookie(_ name: String, _ domain: String, path: String = "/", secure: Bool = false, httpOnly: Bool = false,
                    sameSite: String? = nil, priority: String? = nil) -> LiveValue {
          var o: [String: LiveValue] = ["name": .string(name), "domain": .string(domain), "path": .string(path), "value": .string("v-\(name)"),
                                        "expires": .number(expires)]
          if secure { o["secure"] = .bool(true) }
          if httpOnly { o["httpOnly"] = .bool(true) }
          if let sameSite { o["sameSite"] = .string(sameSite) }
          if let priority { o["priority"] = .string(priority) }
          return .object(o)
        }
        let set: [LiveValue] = [
          cookie("__Host-a", other, secure: true, sameSite: "lax"),
          cookie("__Secure-b", "." + other, secure: true, sameSite: "none"),
          cookie("c", "." + other, httpOnly: true, sameSite: "strict"),
          cookie("d", "www." + other, path: "/app", priority: "high"),
          cookie("e", other, priority: "low"),
        ]
        let otherKey = LiveCookies.key(profileKey: "personal", site: other)
        let sent: LiveFields = [LiveCookies.field: .array(set.sorted { a, b in
          let x = a.object ?? [:], y = b.object ?? [:]
          return (x["domain"]?.string ?? "", x["path"]?.string ?? "", x["name"]?.string ?? "")
            < (y["domain"]?.string ?? "", y["path"]?.string ?? "", y["name"]?.string ?? "")
        })]
        ctx.onCleanup { _ = await jar.apply(LiveApplyPlan(upserts: [otherKey: LiveCookies.emptySet]), profiles: personal) }
        let applied = await jar.apply(LiveApplyPlan(upserts: [otherKey: sent]), profiles: personal)
        ctx.expect(applied.failed.isEmpty, "applied")
        ctx.expect(applied.stored.isEmpty, "the engine stored it as sent", "\(applied.stored.keys)")
        let read = await record(otherKey)
        ctx.expectEqual(read, sent, "the set reads back exactly (\(differences(sent, read)))")
        let again = await record(otherKey)
        ctx.expectEqual(again, read, "and reads the same again")
        // Applying what was read changes nothing: no set goes up again.
        if let read { _ = await jar.apply(LiveApplyPlan(upserts: [otherKey: read]), profiles: personal) }
        let reapplied = await record(otherKey)
        ctx.expectEqual(reapplied, read, "applied again, the same (\(differences(read, reapplied)))")
      }
    },
    E2ESuite("sync-cookie-wipe", explicitOnly: true) { s in
      s.summary = "Engine 158 drops every saved cookie at first launch: a Mac whose cookies are gone sends empty sets; the server refuses an empty set over a site's cookies (mock server)"
      s.test("a cookie wipe doesn't spread: another Mac's empty set is refused and this Mac keeps its cookies; this Mac's own wipe at launch is refused and its cookies come back",
             timeout: 180, requires: [.fixtures, .realEngine]) { ctx in try await Self.cookieWipe(ctx) }
    }]
  }

  /// `sync-cookie-wipe`: this app is two Macs of one account in turn. As Mac B: test cookies of a fixture site go up,
  /// then another Mac (a 0.0.102 Mac whose cookies the engine dropped) sends that site's set empty, as its first cookie
  /// check after launch does: refused, and this Mac keeps its cookies (before the refusal they went). As Mac A: live
  /// sync stops (a quit), the engine's cookies are deleted (what 158's load leaves), live sync starts again (a launch:
  /// the first sync, then a cookie check at once): its empty set is refused and the server's set comes back into the
  /// engine (before the refusal the server's set became empty). Test cookies only; times from the run's clock.
  @MainActor
  static func cookieWipe(_ ctx: E2EContext) async throws {
    try refusePrivateRun(ctx)
    try await E2EDew.resetMock(ctx)
    let app = try ctx.unwrap(E2EDew.app, "app")
    let backend = try E2EDew.backend(ctx)
    let sync = try ctx.unwrap(backend.sync, "cloud sync")
    let live = try ctx.unwrap(app.liveSync, "live sync")
    let email = "cookie-wipe@example.com"
    try await E2EDew.signIn(ctx, email: email)
    let savedAutoSync = sync.autoSync, savedPoll = live.pollInterval, savedAmbient = live.ambientDelay
    // The mock has no WebSocket: live sync polls it every second here, and a lazy push goes a second later.
    live.pollInterval = .seconds(1)
    live.ambientDelay = .seconds(1)
    let personal = app.library.profiles.filter(\.isPersonal)
    let jar = LiveCookies(store: EngineCookieStore(engine: ctx.engine))
    let names = ["t5_wipe_a", "t5_wipe_b", "t5_wipe_c"]
    let page = try ctx.fixture("/cookie/set", ["name": names[0], "value": "1", "maxAge": "604800"])
    let site = try ctx.unwrap(page.host.flatMap(WebsiteDataCatalog.site(ofCookieDomain:)), "the fixture host's site")
    let key = LiveCookies.key(profileKey: "personal", site: site)
    ctx.onCleanup {
      _ = await jar.apply(LiveApplyPlan(upserts: [key: LiveCookies.emptySet]), profiles: personal)
      sync.setAutoSync(savedAutoSync, showNotification: false)
      live.pollInterval = savedPoll
      live.ambientDelay = savedAmbient
    }
    func local() async -> Int {
      (await jar.records(profiles: personal)[key]?[LiveCookies.field]?.array ?? []).compactMap(\.object)
        .filter { names.contains($0["name"]?.string ?? "") }.count
    }
    var rows: [JSONValue] = []
    func readRows() async throws { rows = (try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []).filter { $0["collection"].string == "cookies" } }
    func row() -> JSONValue? { rows.first { $0["id"].string == key.id } }
    func count() -> Int { row()?["fields"]["cookies"].array?.count ?? -1 }
    func time() -> Double { row()?["times"]["cookies"].double ?? 0 }
    func tally() -> String { "\(rows.count) cookie rows: \(rows.filter { ($0["fields"]["cookies"].array?.count ?? 0) > 0 }.count) non-empty, \(rows.filter { $0["fields"]["cookies"].array?.isEmpty == true }.count) empty" }
    func seed() async throws {
      let b = try await ctx.openBrowser(page, foreground: false)
      for n in names.dropFirst() {
        _ = try await ctx.waitForJS(b.handle, "(document.cookie = '\(n)=1; path=/; max-age=604800; samesite=lax', true)", timeout: 5)
      }
      try await ctx.waitUntil("the 3 test cookies are stored", timeout: 10) { await local() == 3 }
    }

    sync.setAutoSync([.session, .cookies], showNotification: false)
    try await ctx.waitUntil("live sync's first sync", timeout: 30) { live.isActive && live.lastSynced != nil && !live.isSyncing }

    // Mac B: the cookies go up.
    try await seed()
    var started = Date()
    await live.checkCookies()
    try await ctx.waitUntil("the site's set is on the server", timeout: 15) { try await readRows(); return count() >= 3 }
    ctx.metric("wipe.b_seed_up_ms", Date().timeIntervalSince(started) * 1000)
    ctx.log("B seeded: \(tally()); the site's set: \(count()) cookies")
    let seeded = time()

    // A 0.0.102 Mac's first cookie check: the site's set empty, based on the server's set, a millisecond later.
    let pushed = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "mac-158", "changes": [
      ["collection": "cookies", "id": key.id, "set": ["cookies": [[Any](), seeded + 1] as [Any]], "base": seeded],
    ]])
    let rejected = pushed["rejected"].array ?? []
    try await readRows()
    ctx.log("the 158 Mac's empty set: \(rejected.isEmpty ? "taken" : "refused (\(rejected.compactMap { $0["reason"].string }))"); \(tally())")
    ctx.expectEqual(rejected.compactMap { $0["reason"].string }, ["stale"], "the server refuses the empty set")
    ctx.expectEqual(count(), 3, "the server's set keeps its cookies")
    ctx.expectEqual(time(), seeded, "and its time")
    // Three polls later, this Mac still has them.
    try await Task.sleep(for: .seconds(3))
    let kept = await local()
    ctx.expectEqual(kept, 3, "B keeps its cookies")

    // Mac A: quits.
    let before = time()
    let pushesBefore = (try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)"))["pushes"].int ?? 0
    sync.setAutoSync([], showNotification: false)
    try await ctx.waitUntil("live sync stopped", timeout: 10) { !live.isActive }
    // 158's load: the engine's cookies are gone (written expired, which deletes them).
    _ = await jar.apply(LiveApplyPlan(upserts: [key: LiveCookies.emptySet]), profiles: personal)
    let left = await local()
    ctx.expectEqual(left, 0, "the engine has none of the site's cookies")
    // The launch: the first sync, then the first cookie check at once.
    started = Date()
    sync.setAutoSync([.session, .cookies], showNotification: false)
    try await ctx.waitUntil("A's cookies come back", timeout: 30) { await local() == 3 }
    ctx.metric("wipe.a_restored_ms", Date().timeIntervalSince(started) * 1000)
    let pushes = (try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)"))["pushes"].int ?? 0
    try await readRows()
    ctx.log("after A's launch: \(tally()); the site's set: \(count()) cookies, time \(time() == before ? "unchanged" : "changed"); pushes since the quit: \(pushes - pushesBefore)")
    ctx.expect(pushes > pushesBefore, "A sent its empty set")
    ctx.expectEqual(count(), 3, "the server's set keeps its cookies")
    ctx.expectEqual(time(), before, "and its time")
  }

  /// A real profile's session is never uploaded or replaced by a test, even against the local mock.
  @MainActor
  static func refusePrivateRun(_ ctx: E2EContext) throws {
    if E2EPrivacy.enabled { try ctx.skip("private run: sync tests never touch a real session") }
  }
}
