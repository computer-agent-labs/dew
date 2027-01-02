#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Sync against the mock server (`scripts/mock-dew/sync.mjs`): live sync's records both ways (this Mac's edits up
/// within seconds, another Mac's down, history and settings included), and Settings › Account's Sync tiles and the
/// Auto-sync modal driven with real clicks (there's no sync button: auto-sync does it). Synthetic data on the throwaway
/// profile `run-e2e.sh` makes; never in a private run (a real profile's session is never sent, even locally).
final class DewSyncSuites: E2ESuiteProvider {
  /// A PNG of a white disc on `color`.
  private static func picture(_ color: NSColor, pixels: Int) throws -> Data {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: rep) else { throw CocoaError(.fileWriteUnknown) }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    let box = NSRect(x: 0, y: 0, width: pixels, height: pixels)
    color.setFill()
    box.fill()
    NSColor.white.setFill()
    NSBezierPath(ovalIn: box.insetBy(dx: CGFloat(pixels) / 4, dy: CGFloat(pixels) / 4)).fill()
    guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    return png
  }

  override func suites() -> [E2ESuite] {
    [E2ESuite("sync") { s in
      s.summary = "Sync: live records both ways (structure, history, settings) and the Sync tiles — mock server"

      s.test("preferences: Syncing's tiles set auto-sync (real clicks); the Auto-sync modal",
             requires: [.fixtures, .shellDriver]) { ctx in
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
          // Account's tiles scroll with its list (narrower beside the member card); the Auto Sync sheet has no list.
          let f = try await ctx.visibleControl(id, in: w, id, scrollingIn: id.hasPrefix("preferences.") ? "preferences.account.list" : nil)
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

        // The third tile is a grayed-out "Incognito · Never synced"; no Private Browsing tile shows.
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

      s.test("versions: Settings › Account lists earlier versions; Restore asks, then rewinds the sidebar (mock)",
             requires: [.fixtures, .shellDriver]) { ctx in
        try Self.refusePrivateRun(ctx)
        try await E2EDew.resetMock(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        let email = "sync-versions@example.com"
        try await E2EDew.signIn(ctx, email: email)
        let savedAutoSync = sync.autoSync
        let savedPoll = live.pollInterval, savedUrgent = live.urgentDelay
        live.pollInterval = .seconds(1)
        live.urgentDelay = .milliseconds(200)
        let ws = Workspace(title: "Versions E2E", icon: "🕰️")
        ctx.onCleanup {
          env.modals.dismiss()
          if app.library.contains(ws) { app.library.removeFromWorkspaces(ws) }
          sync.setAutoSync(savedAutoSync, showNotification: false)
          live.pollInterval = savedPoll
          live.urgentDelay = savedUrgent
        }
        app.library.insertIntoWorkspaces(ws, at: CreateWorkspaceUseCase.insertionIndex(in: app.library))
        let first = BrowserTab(url: try ctx.fixture("/nav/a.html"), title: "Version A")
        let second = BrowserTab(url: try ctx.fixture("/nav/b.html"), title: "Version B")
        ws.addToTabs(first)
        ws.addToTabs(second)
        sync.setAutoSync([.session], showNotification: false)
        func pageTitles() async throws -> Set<String> {
          Set((try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? [])
            .filter { $0["collection"].string == "page" && $0["deleted"].bool != true }
            .compactMap { $0["fields"]["title"].string })
        }
        try await ctx.waitUntil("the pages are records", timeout: 30) { try await pageTitles().isSuperset(of: ["Version A", "Version B"]) }
        // The server's copy two hours ago (the mock has no cron).
        let copied = try await E2EDew.mock(ctx, "POST", "/__mock/versions",
                                           body: ["email": email, "at": Date().timeIntervalSince1970 * 1000 - 2 * 3_600_000])
        let versionID = try ctx.unwrap(copied["id"].string, "the version's id")
        // Since then: a new page.
        let third = BrowserTab(url: try ctx.fixture("/nav/c.html"), title: "Version C")
        ws.addToTabs(third)
        try await ctx.waitUntil("the new page is a record", timeout: 30) { try await pageTitles().contains("Version C") }

        env.modals.present(.accountPreferences(.account))
        let row = try await ctx.visibleControl("preferences.link.sync.versions", in: w, "Restore a previous version",
                                               scrollingIn: "preferences.account.list")
        await ctx.sleep(0.3)
        ctx.capture(w, "versions-settings-row")
        await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
        try await ctx.waitUntil("the list shows over Settings", timeout: 10) {
          E2EViewFrames.frame("preferences.versions.row.\(versionID)", in: w) != nil && env.modals.modal == .accountPreferences(.account)
        }
        await ctx.sleep(0.3)
        ctx.capture(w, "versions-list")
        let restore = try ctx.unwrap(E2EViewFrames.frame("preferences.button.versions.restore.\(versionID)", in: w), "Restore")
        await E2EInput.click(at: NSPoint(x: restore.midX, y: restore.midY), in: w)
        try await ctx.waitUntil("it asks first", timeout: 3) { E2EViewFrames.frame("modal.button.Restore", in: w) != nil }
        await ctx.sleep(0.3)
        ctx.capture(w, "versions-confirm")
        ctx.expectEqual(try await E2EDew.mock(ctx, "GET", "/__mock/versions?email=\(email)")["restores"].int, 0, "nothing restored until confirmed")
        let confirm = try ctx.unwrap(E2EViewFrames.frame("modal.button.Restore", in: w), "the Restore button")
        await E2EInput.click(at: NSPoint(x: confirm.midX, y: confirm.midY), in: w)

        try await ctx.waitUntil("the sidebar goes back: the newer page closes", timeout: 30) {
          !ws.tabs.contains { $0.title == "Version C" } && ws.tabs.count == 2
        }
        ctx.expectEqual(ws.tabs.map(\.title), ["Version A", "Version B"], "the pages it had then, in their order")
        ctx.expect(!(try await pageTitles()).contains("Version C"), "the newer page is deleted on the server too")
        ctx.expectEqual(try await E2EDew.mock(ctx, "GET", "/__mock/versions?email=\(email)")["restores"].int, 1, "one restore")
        try await ctx.waitUntil("the list closes", timeout: 5) { E2EViewFrames.frame("preferences.sheet.versions", in: w) == nil }
        // The copy the restore kept first ("Before restore") is listed, so it can be undone.
        let kinds = (try await E2EDew.mock(ctx, "GET", "/__mock/versions?email=\(email)")["versions"].array ?? []).compactMap { $0["kind"].string }
        ctx.expect(kinds.contains("restore"), "a copy from before the restore", "\(kinds)")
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
        func set(_ fields: [String: Any], at: Double? = nil) -> [String: Any] { fields.mapValues { [$0, at ?? later] } }
        let pushed = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "other-mac", "changes": [
          ["collection": "page", "id": b.id.uuidString, "set": set(["overriddenTitle": "Renamed there"])],
          ["collection": "page", "id": added.uuidString, "create": true, "set": set([
            "workspace": ws.id.uuidString, "parent": a.id.uuidString, "order": b.sortKey + 1, "url": urlC.absoluteString, "title": "Added there",
            "favicon": NSNull(), "overriddenTitle": NSNull(), "side": false, "pinned": false, "pinnedUrl": NSNull(), "collapsed": false,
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

        // The other Mac reassigns this workspace while its fixture page is showing.
        let profileID = UUID()
        let savedWorkspace = app.currentWorkspace
        app.actions.goToTab(a, userInitiated: false)
        try await ctx.waitUntil("the page is showing in Personal", timeout: 5) {
          app.displayedPrimaryTab === a && app.runtime.browser(for: a)?.profile == .shared
        }
        ctx.onCleanup {
          if let savedWorkspace, app.library.contains(savedWorkspace) { app.actions.goToWorkspace(savedWorkspace, userInitiated: false) }
          app.actions.deleteProfile(profileID)
        }
        let favorite = try ctx.unwrap(app.actions.addFavorite(url: urlC, title: "Profile sync applet"), "the shared applet")
        ctx.onCleanup {
          if app.library.activeFavorite === favorite { app.actions.leaveFavorite() }
          app.runtime.unload(favorite)
          app.library.removeFavorite(favorite)
        }
        try await ctx.waitUntil("the shared applet is showing", timeout: 5) { app.displayedPrimaryTab === favorite }
        let profileAt = (Date().timeIntervalSince1970 + 1) * 1000
        _ = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "other-mac", "changes": [
          ["collection": "profile", "id": profileID.uuidString, "create": true, "set": set(["name": "Reading Profile"])],
          ["collection": "workspace", "id": otherWS.uuidString, "set": set(["profile": profileID.uuidString], at: profileAt)],
          ["collection": "workspace", "id": ws.id.uuidString, "set": set(["profile": NSNull()], at: profileAt)],
        ]])
        try await ctx.waitUntil("the other workspace changes profiles", timeout: 10) {
          app.library.workspace(withID: otherWS)?.profileID == profileID && !live.isSyncing
        }
        ctx.expect(app.library.activeFavorite === favorite && app.displayedPrimaryTab === favorite, "a matching active applet stays open")
        _ = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "other-mac", "changes": [
          ["collection": "workspace", "id": otherWS.uuidString, "set": set(["profile": NSNull()], at: profileAt + 1)],
          ["collection": "workspace", "id": ws.id.uuidString, "set": set(["profile": profileID.uuidString], at: profileAt + 1)],
        ]])
        try await ctx.waitUntil("the shown page uses the synced workspace profile", timeout: 10) {
          ws.profileID == profileID && app.displayedPrimaryTab === a
            && app.runtime.browser(for: a)?.profile == .isolated(id: profileID.uuidString)
        }
        ctx.expect(app.library.activeFavorite == nil && app.activeFavorite == nil, "the out-of-scope active applet is left")
        ctx.expect(favorite.isFavorite && app.runtime.browser(for: favorite)?.profile == .shared,
                   "another workspace still uses the shared applet; it stays pinned and loaded")

        // The other Mac closes page B: it goes here.
        _ = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "other-mac", "changes": [
          ["collection": "page", "id": b.id.uuidString, "delete": later + 1000],
        ]])
        try await ctx.waitUntil("their close is here", timeout: 10) { !ws.tabs.contains(b) }

        // A Mac on an earlier build still has a Junk drawer of Dew's own, under its old id: a page there goes in the ordinary
        // workspace that one is now, made when it's missing, which goes up as any does; its own record makes nothing. Snoozed
        // there too (a build from before snooze went, 2026-11-23): an ordinary page here, in the list.
        let intoJunk = UUID()
        _ = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "other-mac", "changes": [
          ["collection": "page", "id": intoJunk.uuidString, "create": true, "set": set([
            "workspace": Workspace.formerJunkDrawerID.uuidString, "parent": NSNull(), "order": 0, "url": urlB.absoluteString,
            "title": "Put there", "favicon": NSNull(), "overriddenTitle": NSNull(), "side": false, "pinned": false,
            "pinnedUrl": NSNull(), "collapsed": false, "snooze": Date().timeIntervalSince1970 + 3600, "folder": NSNull(),
            "divider": NSNull()])],
        ]])
        @MainActor func junkDrawer() -> Workspace? { app.library.workspaces.first { $0.id == Workspace.junkDrawerID } }
        try await ctx.waitUntil("their page is in the ordinary Junk drawer", timeout: 10) { junkDrawer()?.tabs.contains { $0.id == intoJunk } == true }
        let junk = try ctx.unwrap(junkDrawer(), "Junk drawer")
        ctx.onCleanup { app.actions.deleteWorkspace(junk, undoable: false, userInitiated: false) }
        let putThere = try ctx.unwrap(junk.tabs.first { $0.id == intoJunk }, "the page there")
        ctx.expect(!junk.isSpecial && junk.title == Workspace.junkDrawerTitle, "an ordinary workspace with its name", junk.title ?? "none")
        ctx.expect(junk.primaryTabs.contains(putThere), "in its list though snoozed there")
        ctx.expect(!app.library.workspaces.contains { $0.id == Workspace.formerJunkDrawerID }, "none under the old id")
        try await ctx.waitUntil("it's a record, under its own id", timeout: 10) {
          records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
          return record("workspace", Workspace.junkDrawerID) != nil
        }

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
        let otherStyle: ShortcutMappingMode = savedCommands.shortcutMappingMode == .modern ? .classic : .modern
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

      s.test("workspace icon: a picture picked here goes up small; another Mac's shows in the sidebar as it arrives, until an emoji replaces it",
             requires: [.fixtures, .shellDriver]) { ctx in
        try Self.refusePrivateRun(ctx)
        try await E2EDew.resetMock(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let sync = try ctx.unwrap(try E2EDew.backend(ctx).sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        let email = "sync-icon@example.com"
        try await E2EDew.signIn(ctx, email: email)
        let savedAutoSync = sync.autoSync, savedPoll = live.pollInterval, savedWorkspace = app.library.currentWorkspace
        live.pollInterval = .seconds(1)
        let ws = Workspace(title: "Pottery", icon: "🏺")
        app.library.insertIntoWorkspaces(ws, at: CreateWorkspaceUseCase.insertionIndex(in: app.library))
        ws.addToTabs(BrowserTab(url: try ctx.fixture("/nav/a.html"), title: "Glazes"))
        app.library.currentWorkspace = ws
        ctx.onCleanup {
          app.library.currentWorkspace = savedWorkspace
          app.library.removeFromWorkspaces(ws)
          sync.setAutoSync(savedAutoSync, showNotification: false)
          live.pollInterval = savedPoll
        }
        sync.setAutoSync([.session], showNotification: false)
        func fields() async throws -> JSONValue? {
          (try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? [])
            .first { $0["collection"].string == "workspace" && $0["id"].string == ws.id.uuidString }?["fields"]
        }
        func otherMac(_ set: [String: Any]) async throws {
          let at = (Date().timeIntervalSince1970 + 1) * 1000
          _ = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "other-mac", "changes": [
            ["collection": "workspace", "id": ws.id.uuidString, "set": set.mapValues { [$0, at] }]]])
        }
        try await ctx.waitUntil("the workspace is a record", timeout: 15) { try await fields() != nil }
        await ctx.sleep(0.5)
        ctx.capture(w, "icon-emoji")

        // Another Mac's picture.
        try await otherMac(["iconImage": try Self.picture(.systemTeal, pixels: 64).base64EncodedString()])
        try await ctx.waitUntil("the other Mac's picture is loaded here", timeout: 10) { WorkspaceIconImage.loadedImage(ws.workspaceIcon) != nil }
        await ctx.sleep(0.5)
        ctx.capture(w, "icon-picture")

        // It picks an emoji: the picture goes here too.
        try await otherMac(["icon": "🚀", "iconImage": NSNull()])
        try await ctx.waitUntil("the other Mac's emoji replaces it", timeout: 10) { ws.workspaceIcon == .symbolOrEmoji("🚀") }

        // A large picture picked here, as the icon picker saves it.
        let picked = FileManager.default.temporaryDirectory.appendingPathComponent("e2e-icon-\(UUID().uuidString).png")
        try Self.picture(.systemOrange, pixels: 1024).write(to: picked)
        defer { try? FileManager.default.removeItem(at: picked) }
        app.storeWorkspaceIcon(from: picked, for: ws)
        try await ctx.waitUntil("its small copy is on the server", timeout: 10) { try await fields()?["iconImage"].string != nil }
        let sent = try ctx.unwrap(try await fields()?["iconImage"].string.flatMap { Data(base64Encoded: $0) }, "the copy")
        ctx.expect(sent.count <= WorkspaceIconPictures.maxBytes, "it's small", "\(sent.count) bytes")
        ctx.expect(ws.iconURL?.isFileURL == true, "this Mac keeps its own file")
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

      // D, then Z while the close is on its way up (DewSyncUndoCloseTests.swift).
      Self.addUndoCloseTests(s)

      // Another Mac's delete drops only the Undo steps it breaks (DewSyncUndoDropTests.swift).
      Self.addUndoDropTests(s)
      Self.addArchiveTests(s)

      s.test("sync format: an account on a newer format pauses this Mac's sync with one notice, sends nothing, and what waited goes up once it may sync again") { ctx in
        try await E2EDew.resetMock(ctx)
        let (_, w) = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        let email = "sync-format@example.com"
        try await E2EDew.signIn(ctx, email: email)
        let savedAutoSync = sync.autoSync
        ctx.onCleanup {
          env.modals.dismiss()
          _ = try? await E2EDew.mock(ctx, "POST", "/__mock/sync-format", body: ["email": email, "format": 0])
          live.forgetUpdateRequiredForTests()
          sync.setAutoSync(savedAutoSync, showNotification: false)
        }
        @MainActor func round() async throws {
          try await ctx.waitUntil("live sync is ready", timeout: 15) { !live.isSyncing }
          app.session.flushSynchronously()
          await live.syncNow()
          try await ctx.waitUntil("live sync finished", timeout: 15) { !live.isSyncing }
        }
        @MainActor func onServer(_ id: UUID) async throws -> Bool {
          let records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
          return records.contains { $0["collection"].string == LiveSyncRecords.workspace && $0["id"].string == id.uuidString }
        }
        // Settings › Account's Sync row, as the person sees it (pictures for review).
        @MainActor func captureSyncRow(_ name: String, button: String) async throws {
          env.modals.present(.accountPreferences(.account))
          _ = try await ctx.visibleControl(button, in: w, button, scrollingIn: "preferences.account.list")
          await ctx.sleep(0.3)
          ctx.capture(w, name)
          env.modals.dismiss()
          await ctx.sleep(0.2)
        }
        sync.setAutoSync([.session], showNotification: false)
        try await round()
        ctx.expect(live.lastError == nil, "today's format syncs", live.lastError ?? "")
        try await captureSyncRow("sync-format-row-syncing", button: "preferences.button.sync.syncNow")

        _ = try await E2EDew.mock(ctx, "POST", "/__mock/sync-format", body: ["email": email, "format": LiveSyncFormat.current + 1])
        let pushes = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["pushes"].int ?? -1
        let made = Workspace(title: "Made while paused", icon: "🧪")
        app.library.insertIntoWorkspaces(made, at: CreateWorkspaceUseCase.insertionIndex(in: app.library))
        ctx.onCleanup { app.library.removeFromWorkspaces(made) }
        try await round()
        ctx.expect(live.updateRequired, "sync paused for an update")
        ctx.expectEqual(live.lastError, LiveUpdateRequired().errorDescription, "Settings › Account says why")
        try await ctx.waitUntil("one notice says so", timeout: 3) { app.toasts.visibleToasts.contains { $0.title == "Sync paused" } }
        await ctx.sleep(1.2)  // its slide-in, for the picture
        ctx.capture(w, "sync-format-notice")
        // The notice runs its time and slides out; Settings' picture waits for that (a card mid-exit isn't the notice).
        try await ctx.waitUntil("the notice has gone", timeout: 15) { !app.toasts.visibleToasts.contains { $0.title == "Sync paused" } }
        await ctx.sleep(0.6)
        try await captureSyncRow("sync-format-row-paused", button: "preferences.button.sync.updateDew")
        try await round()
        ctx.expectEqual(try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["pushes"].int, pushes, "nothing went up")
        ctx.expect(try await !onServer(made.id), "the workspace waits on this Mac")

        // Updated (here: the account back on this Dew's format, and the pause forgotten as a new launch would).
        _ = try await E2EDew.mock(ctx, "POST", "/__mock/sync-format", body: ["email": email, "format": LiveSyncFormat.current])
        live.forgetUpdateRequiredForTests()
        try await round()
        ctx.expect(live.lastError == nil, "syncs again", live.lastError ?? "")
        ctx.expect(try await onServer(made.id), "what waited went up")
      }

      s.test("sync format 1: an account from before (a favorite under applet, a page pinned as locked) shows whole and moves to favorite and pinned; a Mac still on format 0 then pauses, sends nothing and keeps what it has") { ctx in
        try await E2EDew.resetMock(ctx)
        _ = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        let email = "sync-names@example.com"
        let savedAutoSync = sync.autoSync
        ctx.onCleanup {
          LiveSyncFormat.forTests = nil
          live.forgetUpdateRequiredForTests()
          sync.setAutoSync(savedAutoSync, showNotification: false)
        }
        @MainActor func round() async throws {
          try await ctx.waitUntil("live sync is ready", timeout: 15) { !live.isSyncing }
          app.session.flushSynchronously()
          await live.syncNow()
          try await ctx.waitUntil("live sync finished", timeout: 15) { !live.isSyncing }
        }
        @MainActor func row(_ collection: String, _ id: UUID) async throws -> JSONValue? {
          let records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
          return records.first { $0["collection"].string == collection && $0["id"].string == id.uuidString }
        }
        // As a Mac from before format 1 left the account.
        let ws = UUID(), page = UUID(), favorite = UUID(), at = Date().timeIntervalSince1970 * 1000
        func set(_ fields: [String: Any]) -> [String: Any] { fields.mapValues { [$0, at] as [Any] } }
        let changes: [[String: Any]] = [
          ["collection": "workspace", "id": ws.uuidString, "create": true,
           "set": set(["incognito": false, "title": "From before", "icon": "🧪", "order": 0])],
          ["collection": "page", "id": page.uuidString, "create": true,
           "set": set(["workspace": ws.uuidString, "order": 0, "url": "https://plan.example/next", "title": "Plan",
                       "locked": true, "lockedUrl": "https://plan.example"])],
          ["collection": EarlierNames.favoriteCollection, "id": favorite.uuidString, "create": true,
           "set": set(["order": 0, "url": "https://mail.example", "title": "Mail", "locked": false])],
        ]
        try await E2EDew.signIn(ctx, email: email)
        sync.setAutoSync([.session], showNotification: false)
        try await round()
        // Then a Mac from before writes them, as one would have before this Mac moved the account (the account back on 0
        // for it: this Mac's first push raised it).
        _ = try await E2EDew.mock(ctx, "POST", "/__mock/sync-format", body: ["email": email, "format": 0])
        let planted = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "mac-before", "changes": changes, "format": 0])
        ctx.expect(planted["error"].isNull, "the Mac from before's push went in", "\(planted)")
        try await round()
        try await round()
        ctx.expect(live.lastError == nil, "format 1 syncs", live.lastError ?? "")
        let shown = app.library.allFavorites.first { $0.id == favorite }
        ctx.expect(shown?.title == "Mail", "the favorite from before is a favorite here")
        let pinned = app.library.allTabs.first { $0.id == page }
        ctx.expect(pinned?.pinned == true && pinned?.pinnedURL?.absoluteString == "https://plan.example", "the page from before is pinned, to its address")
        // Moved: the favorite under `favorite`, gone under `applet`; the page's pin under its field now; the account on this Dew's format.
        let moved = try await row(LiveSyncRecords.favorite, favorite)
        ctx.expect(moved?["deleted"].bool == false, "the favorite under its collection now")
        ctx.expect(try await row(EarlierNames.favoriteCollection, favorite)?["deleted"].bool == true, "and deleted under the old one")
        ctx.expect(try await row(LiveSyncRecords.page, page)?["fields"]["pinned"].truthy == true, "the page's pin under its field now")
        let records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")
        ctx.expectEqual(records["format"].int, LiveSyncFormat.current, "the account is on this Dew's format")

        // This Mac as one still on format 0: paused, nothing sent, what it has stays.
        LiveSyncFormat.forTests = 0
        let pushes = records["pushes"].int ?? -1
        let made = Workspace(title: "Made on format 0", icon: "🧪")
        app.library.insertIntoWorkspaces(made, at: CreateWorkspaceUseCase.insertionIndex(in: app.library))
        ctx.onCleanup { app.library.removeFromWorkspaces(made) }
        try await round()
        ctx.expect(live.updateRequired, "paused for an update")
        try await round()
        ctx.expectEqual(try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["pushes"].int, pushes, "nothing went up")
        ctx.expect(try await row(LiveSyncRecords.workspace, made.id) == nil, "the workspace waits on this Mac")
        ctx.expect(app.library.allFavorites.contains { $0.id == favorite } && app.library.allTabs.contains { $0.id == page }, "and what it had stays")
      }

      s.test("cookies opt-out: queued sets stay local past 10 seconds and resume only when enabled",
             requires: [.fixtures, .realEngine]) { ctx in
        try Self.refusePrivateRun(ctx)
        try await E2EDew.resetMock(ctx)
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        let email = "sync-cookie-opt-out@example.com"
        try await E2EDew.signIn(ctx, email: email)
        let savedAutoSync = sync.autoSync, savedNow = live.now
        let savedUrgent = live.urgentDelay, savedAmbient = live.ambientDelay
        let savedPoll = live.pollInterval, savedCookies = live.cookieInterval
        sync.setAutoSync([], showNotification: false)
        // Drive sync completion ourselves; advancing this clock needs no wall-clock wait against the mock server.
        var clock = Date()
        live.now = { clock }
        live.urgentDelay = .seconds(3600)
        live.ambientDelay = .seconds(3600)
        live.pollInterval = .seconds(3600)
        live.cookieInterval = .seconds(3600)
        let personal = app.library.profiles.filter(\.isPersonal)
        let jar = LiveCookies(store: EngineCookieStore(engine: ctx.engine))
        let site = "sync-opt-out.example"
        let key = LiveCookies.key(profileKey: "personal", site: site)
        ctx.onCleanup {
          sync.setAutoSync([], showNotification: false)
          _ = await jar.apply(LiveApplyPlan(upserts: [key: LiveCookies.emptySet]), profiles: personal)
          live.now = savedNow
          live.urgentDelay = savedUrgent
          live.ambientDelay = savedAmbient
          live.pollInterval = savedPoll
          live.cookieInterval = savedCookies
          sync.setAutoSync(savedAutoSync, showNotification: false)
        }
        @MainActor func round() async throws {
          try await ctx.waitUntil("live sync is ready", timeout: 15) { !live.isSyncing }
          app.session.flushSynchronously()
          await live.syncNow()
          try await ctx.waitUntil("live sync finished", timeout: 15) { !live.isSyncing }
          ctx.expect(live.lastError == nil, "the round completed without an error", live.lastError ?? "")
        }
        @MainActor func cookieRow(_ recordKey: LiveRecordKey? = nil) async throws -> JSONValue? {
          let records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
          return records.first { $0["collection"].string == "cookies" && $0["id"].string == (recordKey ?? key).id }
        }
        sync.setAutoSync([.session, .cookies], showNotification: false)
        try await round()
        let fields: LiveFields = [LiveCookies.field: .array([.object([
          "name": .string("t5_opt_out"), "domain": .string("." + site), "path": .string("/"),
          "value": .string("dark"), "expires": .number(clock.timeIntervalSince1970 + 604800),
        ])])]
        let stored = await jar.apply(LiveApplyPlan(upserts: [key: fields]), profiles: personal)
        ctx.expect(stored.failed.isEmpty, "the synthetic preference cookie is stored")
        await live.checkCookies()
        ctx.expect(live.state.pending[key.string] != nil, "a cookie set is queued before opting out")
        sync.setAutoSync([.session], showNotification: false)
        clock += 120
        try await round()
        let paused = try await cookieRow()
        ctx.expect(paused == nil, "a sync 120 seconds after opt-out sent no cookie set")
        ctx.expect(live.isActive && !sync.autoSync.contains(.cookies), "workspaces still sync with Cookies off")
        ctx.expect(live.state.pending[key.string] != nil, "the cookie set stays deferred")
        ctx.metric("cookies.opt_out_elapsed_seconds", 120, unit: "s")

        sync.setAutoSync([.session, .cookies], showNotification: false)
        clock += 1
        try await round()
        let resumed = try await cookieRow()
        ctx.expectEqual(resumed?["fields"]["cookies"].array?.first?["value"].string, "dark", "enabling Cookies sends the deferred set")
        ctx.expect(live.state.pending[key.string] == nil, "the resumed set is acknowledged")

        // The Preferences clear path remembers a deliberate clear while Cookies is off. Five sites would otherwise be
        // refused as an incidental wipe; its first enabled cookie check must keep the person's intent.
        let sites = (0..<5).map { "sync-paused-clear-\($0).example" }
        let keys = sites.map { LiveCookies.key(profileKey: "personal", site: $0) }
        ctx.onCleanup {
          sync.setAutoSync([], showNotification: false)
          _ = await jar.apply(LiveApplyPlan(upserts: Dictionary(uniqueKeysWithValues: keys.map { ($0, LiveCookies.emptySet) })), profiles: personal)
        }
        var seed = LiveApplyPlan()
        for (site, key) in zip(sites, keys) {
          seed.upserts[key] = [LiveCookies.field: .array([.object([
            "name": .string("t5_deferred_clear"), "domain": .string("." + site), "path": .string("/"),
            "value": .string("dark"), "expires": .number(clock.timeIntervalSince1970 + 604800),
          ])])]
        }
        let seeded = await jar.apply(seed, profiles: personal)
        ctx.expect(seeded.failed.isEmpty, "the five synthetic sites are stored")
        await live.checkCookies()
        try await round()
        sync.setAutoSync([.session], showNotification: false)
        await app.clearWebsiteData(domains: sites, profileID: nil)
        await live.checkCookies()
        clock += 120
        try await round()
        for key in keys {
          let row = try await cookieRow(key)
          ctx.expectEqual(row?["fields"]["cookies"].array?.count, 1, "the deliberate clear stays local with Cookies off")
          ctx.expect(live.state.pending[key.string] == nil, "no cookie change is queued by an off-state check")
        }
        sync.setAutoSync([.session, .cookies], showNotification: false)
        await live.checkCookies()
        ctx.expect(keys.allSatisfy { live.state.pending[$0.string]?.cleared == true }, "the resumed clear keeps its intentional-clear markers")
        try await round()
        for key in keys {
          let row = try await cookieRow(key)
          ctx.expectEqual(row?["fields"]["cookies"].array?.count, 0, "the server accepts the deliberately deferred clear")
        }
        let local = await jar.records(profiles: personal)
        ctx.expect(keys.allSatisfy { local[$0] == nil }, "the cleared sites stay cleared here")
        ctx.expectEqual(local[key]?[LiveCookies.field]?.array?.first?.object?["value"]?.string, "dark", "the uncleared site is kept")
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
    E2ESuite("sync-agents") { s in
      s.summary = "Agents' threads on the account's other Macs: another Mac's thread in Main, its reply back (mock server)"
      s.test("another Mac's thread shows in Main as a chat 'On <Mac>', drawn from its events; a reply typed here goes to that Mac",
             timeout: 120, requires: [.shellDriver, .captures]) { ctx in try await Self.agentThreadFromAnotherMac(ctx) }
    },
    E2ESuite("sync-cookie-wipe", explicitOnly: true) { s in
      s.summary = "The server refuses an accidental wipe, keeps ordinary sign-outs, and accepts confirmed cookie deletion across profiles (mock server)"
      s.test("a wipe doesn't spread; confirmed Clear all cookies clears Personal and named profiles and syncs",
             timeout: 180, requires: [.fixtures, .realEngine]) { ctx in try await Self.cookieWipe(ctx) }
    },
    E2ESuite("website-data-clear", explicitOnly: true) { s in
      s.summary = "Clear website data from disposable browser profiles, including closed sites with storage only"
      s.test("website data: clear all reaches closed sites in the selected profile",
             timeout: 120, requires: [.fixtures, .realEngine, .shellDriver]) { ctx in
        guard !E2EPrivacy.enabled else { try ctx.skip("clears website data only in a disposable profile") }
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let (_, window) = try await ctx.shell()
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        ctx.onCleanup { env.modals.dismiss() }
        let patches = DewEngineBootstrap.diagnostics(app.engine)["chromiumPatches"] as? [String] ?? []
        let nativeClear = patches.contains { $0.contains("0036-clear-website-data") }
        let expectedResult: WebsiteDataClearResult = nativeClear ? .cleared : .partial
        let named = app.actions.createProfile(name: "Website data fixture")
        ctx.onCleanup { app.actions.deleteProfile(named.id) }
        let url = try ctx.fixture("/nav/a.html")
        let host = try ctx.unwrap(url.host, "fixture host")
        var otherComponents = URLComponents(url: url, resolvingAgainstBaseURL: false)
        otherComponents?.host = host == "localhost" ? "127.0.0.1" : "localhost"
        let otherURL = try ctx.unwrap(otherComponents?.url, "distinct loopback site on the same nondefault port")
        let marker = "dew-website-clear-\(UUID().uuidString)"
        let populate = """
          (async () => {
            localStorage.setItem('\(marker)', 'yes');
            const cache = await caches.open('\(marker)');
            await cache.put('/test-value', new Response('yes'));
            await new Promise((resolve, reject) => {
              const request = indexedDB.open('\(marker)', 1);
              request.onupgradeneeded = () => request.result.createObjectStore('value');
              request.onsuccess = () => { request.result.close(); resolve(); };
              request.onerror = () => reject(request.error);
            });
            return true;
          })()
          """
        let storage = """
          (async () => [
            localStorage.getItem('\(marker)') === 'yes',
            await caches.has('\(marker)'),
            (await indexedDB.databases()).some(db => db.name === '\(marker)')
          ])()
          """
        let expected = [JSONValue.bool(true), .bool(true), .bool(true)]
        let erased = [JSONValue.bool(false), .bool(false), .bool(false)]
        @MainActor func close(_ page: E2EBrowser) async throws {
          page.handle.close(force: true)
          try await ctx.waitUntil("fixture page closed") { page.probe.closed > 0 }
        }
        for (address, profile) in [(url, ProfileKind.shared), (url, named.engineProfile), (otherURL, .shared)] {
          let page = try await ctx.openBrowser(address, profile: profile, foreground: false)
          let populated = try await ctx.js(page.handle, populate).bool
          ctx.expectEqual(populated, true, "fixture prepared persistent website stores")
          let seeded = try await ctx.js(page.handle, storage).array
          ctx.expectEqual(seeded, expected, "local storage, Cache Storage and IndexedDB are present")
          try await close(page)
          page.host.window.orderOut(nil)
        }

        let cookies = await app.engine.allCookies(profile: .shared)
        ctx.expect(cookies.isEmpty, "both Personal sites have storage and zero cookies")
        let inventory = await app.websiteDataInventory(profileID: nil)
        ctx.expectEqual(inventory.includesSiteStorage, nativeClear, "inventory knows whether Chromium can enumerate stores")
        env.modals.present(.accountPreferences(.websiteSettings(.manageWebsiteData)))
        let clearButton = "preferences.button.websites.clearData"
        try await ctx.waitUntil("Website Data loaded", timeout: 15) {
          E2EViewFrames.frame(clearButton, in: window) != nil
        }
        if nativeClear {
          let row = try ctx.unwrap(inventory.records.first { $0.domain == host }, "closed, cookie-free site is listed")
          ctx.expectEqual(Set(row.kinds), ["Local Storage", "Site storage"], "Local Storage and quota storage are listed")
          let anchor = "preferences.row.\(host)"
          try await ctx.waitUntil("closed site's actual Settings row") { E2EViewFrames.frame(anchor, in: window) != nil }
          let frame = try ctx.unwrap(E2EViewFrames.frame(anchor, in: window), "storage-only row frame")
          await E2EInput.click(at: CGPoint(x: frame.midX, y: frame.midY), in: window)
          await ctx.sleep(0.25)
          try ctx.require(ctx.capture(window, "storage-only-site-selected-before") != nil, "captured the selected storage-only row")
          let button = try ctx.unwrap(E2EViewFrames.frame(clearButton, in: window), "selected clear button")
          await E2EInput.click(at: CGPoint(x: button.midX, y: button.midY), in: window)
          try await ctx.waitUntil("selected site's row alone disappears", timeout: 20) {
            E2EViewFrames.frame(anchor, in: window) == nil &&
              E2EViewFrames.frame("preferences.row.\(otherURL.host ?? "")", in: window) != nil
          }
          await ctx.sleep(0.25)
          try ctx.require(ctx.capture(window, "selected-site-cleared-other-site-still-listed") != nil, "captured the remaining row")
        } else {
          ctx.expect(inventory.records.isEmpty, "older Chromium cannot list these storage-only sites")
          try await ctx.waitUntil("stock inventory notice") {
            E2EViewFrames.frame("preferences.websiteData.limitedInventory", in: window) != nil
          }
          try ctx.require(ctx.capture(window, "stock-engine-incomplete-inventory") != nil, "captured the stock inventory notice")
        }
        env.modals.dismiss()

        if nativeClear {
          for (address, profile, expectedData) in [(url, ProfileKind.shared, erased), (otherURL, .shared, expected),
                                                  (url, named.engineProfile, expected)] {
            let page = try await ctx.openBrowser(address, profile: profile, foreground: false)
            let contents = try await ctx.js(page.handle, storage).array
            ctx.expectEqual(contents, expectedData, "selected clear reaches its nondefault port and preserves the other site and profile")
            try await close(page)
            page.host.window.orderOut(nil)
          }
        }

        let namedClear = await app.clearWebsiteData(domains: nil, profileID: named.id)
        ctx.expectEqual(namedClear, expectedResult, "0036 fully clears the profile; the stock fallback reports partial coverage")
        let namedPage = try await ctx.openBrowser(url, profile: named.engineProfile, foreground: false)
        let namedData = try await ctx.js(namedPage.handle, storage).array
        ctx.expectEqual(namedData, nativeClear ? erased : expected, "the result matches the named profile's closed-site data")
        try await close(namedPage)

        let personalURL = nativeClear ? otherURL : url
        let personalBefore = try await ctx.openBrowser(personalURL, foreground: false)
        let otherData = try await ctx.js(personalBefore.handle, storage).array
        ctx.expectEqual(otherData, expected, "clearing the named profile does not change Personal")
        try await close(personalBefore)

        let personalClear = await app.clearWebsiteData(domains: nil, profileID: nil)
        ctx.expectEqual(personalClear, expectedResult, "Personal uses the same successful or partial clear as a named profile")
        let personalAfter = try await ctx.openBrowser(personalURL, foreground: false)
        let personalData = try await ctx.js(personalAfter.handle, storage).array
        ctx.expectEqual(personalData, nativeClear ? erased : expected, "the result matches Personal's closed-site data")
      }
    },
    E2ESuite("sync-webkit-cookies", explicitOnly: true) { s in
      s.summary = "WebKit pages' cookies in live sync (mock server): a WebKit page's sign-in goes up from WebKit's store; another Mac's set reaches the site's WebKit pages, and its cookies the set doesn't have go"
      let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]
      s.test("a WebKit page's cookie goes up to the account from WebKit's store, and reaches Chromium's as the site's two stores are made level before the check", timeout: 180,
             requires: web) { ctx in
        let t = try await WebKitCookieSync(ctx, email: "sync-webkit-up@example.com")
        let value = "v\(Int.random(in: 100_000...999_999))"
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, t.app, t.d, t.w, "/cookie/set",
                                                              query: ["name": "t5_webkit_up", "value": value, "maxAge": "604800"])
        ctx.expectEqual(page.pageEngine, .webkit, "the fixture site opens in a WebKit page")
        await t.live.checkCookies()
        try await t.round()
        let sent = try await t.sentValue("t5_webkit_up")
        ctx.expectEqual(sent, value, "the WebKit page's cookie is in the account's set of the site")
        // The site's stores are made level before sync reads them (`WebKitCookieFollow`), so Chromium's has it too.
        let chromium = await t.app.engine.allCookies(profile: .shared)
        ctx.expectEqual(chromium.first { $0.name == "t5_webkit_up" }?.value, value, "Chromium's store has it too")
      }
      s.test("another Mac's set reaches a WebKit page of the site, and the site's cookies the set doesn't have go from WebKit's store",
             timeout: 180, requires: web) { ctx in
        let t = try await WebKitCookieSync(ctx, email: "sync-webkit-down@example.com")
        _ = try await WebKitRoutingE2ESuites.open(ctx, t.app, t.d, t.w, "/cookie/set",
                                                  query: ["name": "t5_webkit_old", "value": "here", "maxAge": "604800"])
        await t.live.checkCookies()
        try await t.round()
        let first = try await t.sentValue("t5_webkit_old")
        ctx.expectEqual(first, "here", "this Mac's WebKit set went up first")
        let value = "v\(Int.random(in: 100_000...999_999))"
        let expires = (Date().timeIntervalSince1970 / 86_400 + 7).rounded(.up) * 86_400
        let answer = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": t.email, "deviceId": "e2e-other-mac", "changes": [[
          "collection": LiveSyncRecords.cookies, "id": t.key.id,
          "set": [LiveCookies.field: [[["name": "t5_webkit_new", "domain": t.host, "path": "/", "value": value, "expires": expires]],
                                      Date().timeIntervalSince1970 * 1000]],
        ] as [String: Any]]])
        ctx.expect((answer["rejected"].array ?? []).isEmpty, "the other Mac's set was taken", "\(answer["rejected"])")
        try await t.round()
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, t.app, t.d, t.w, "/drm/plain.html", query: ["n": "sync-down"])
        ctx.expectEqual(page.pageEngine, .webkit, "a WebKit page of the site")
        let cookie = try await WebKitRoutingE2ESuites.js(page, "document.cookie") as? String ?? ""
        ctx.expect(cookie.contains("t5_webkit_new=\(value)"), "the other Mac's cookie is in the WebKit page", cookie)
        ctx.expect(!cookie.contains("t5_webkit_old"), "this Mac's cookie the set doesn't have went", cookie)
      }
      // A sign-in a WebKit page made (an HttpOnly cookie from the server) goes up, and reaches Chromium's store as the
      // stores are made level; another Mac's sign-out (an empty set of the site) then leaves both stores signed out, and
      // the site's next Chromium and WebKit pages load signed out (`/cookie/get` answers with what each request carried).
      s.test("another Mac's sign-out reaches both stores: the site's next Chromium and WebKit pages load signed out",
             timeout: 180, requires: web) { ctx in
        let t = try await WebKitCookieSync(ctx, email: "sync-webkit-out@example.com")
        let name = "t5_webkit_out"
        let value = "v\(Int.random(in: 100_000...999_999))"
        _ = try await WebKitRoutingE2ESuites.open(ctx, t.app, t.d, t.w, "/cookie/set",
                                                  query: ["name": name, "value": value, "maxAge": "604800", "httpOnly": "1"])
        await t.live.checkCookies()
        try await t.round()
        ctx.expectEqual(try await t.sentValue(name), value, "the WebKit page's sign-in went up")
        @MainActor func stores() async -> [PageEngine: Bool] {
          var has: [PageEngine: Bool] = [:]
          for engine in PageEngine.allCases {
            has[engine] = (await t.app.engine.allCookies(profile: .shared, in: engine) ?? []).contains { $0.name == name }
          }
          return has
        }
        ctx.expectEqual(await stores(), [.chromium: true, .webkit: true], "both stores have the sign-in")
        let answer = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": t.email, "deviceId": "e2e-other-mac", "changes": [[
          "collection": LiveSyncRecords.cookies, "id": t.key.id,
          "set": [LiveCookies.field: [[] as [Any], Date().timeIntervalSince1970 * 1000]],
        ] as [String: Any]]])
        ctx.expect((answer["rejected"].array ?? []).isEmpty, "the other Mac's sign-out was taken", "\(answer["rejected"])")
        try await t.round()
        ctx.expectEqual(await stores(), [.chromium: false, .webkit: false], "the other Mac's sign-out reached both stores")
        @MainActor func carried(in engine: PageEngine) async throws -> Bool {
          let row = PagePreference(host: t.host)
          row.engine = engine
          t.app.library.addPagePreference(row)
          defer { t.app.library.removePagePreference(row) }
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, t.app, t.d, t.w, "/cookie/get", query: ["e": engine.rawValue])
          ctx.expectEqual(page.pageEngine, engine, "a \(engine) page of the site")
          let body = try await WebKitRoutingE2ESuites.js(page, "document.body.innerText") as? String ?? ""
          return body.contains(name)
        }
        ctx.expect(try await !carried(in: .chromium), "the site's Chromium page loads signed out")
        ctx.expect(try await !carried(in: .webkit), "the site's WebKit page loads signed out")
        ctx.expectEqual(await stores(), [.chromium: false, .webkit: false], "still signed out in both stores")
      }
    },
    // Two launches on one profile: `scripts/run-e2e.sh sync-webkit-cookies-relaunch`. A WebKit store made in a new process
    // answers no cookies (macOS 15 and 26) until it has read them, its cookies still on disk.
    E2ESuite("sync-webkit-cookies-seed", explicitOnly: true) { s in
      s.summary = "WebKit pages' cookies across a relaunch, launch 1 (mock server): a WebKit page's cookie goes up, stays in WebKit's store, and the account stays signed in with Cookies sync on"
      s.test("a WebKit page's cookie goes up to the account and stays for the relaunch", timeout: 180,
             requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        let t = try await WebKitCookieSync(ctx, email: DewSyncSuites.webKitRelaunchEmail, phase: .seed)
        let value = "v\(Int.random(in: 100_000...999_999))"
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, t.app, t.d, t.w, "/cookie/set",
                                                              query: ["name": "t5_webkit_kept", "value": value, "maxAge": "604800"])
        ctx.expectEqual(page.pageEngine, .webkit, "the fixture site opens in a WebKit page")
        await t.live.checkCookies()
        try await t.round()
        ctx.expectEqual(try await t.sentValue("t5_webkit_kept"), value, "the WebKit page's cookie is in the account's set of the site")
        // Two sites signed in in Chromium alone, which WebKit's store never has: the relaunch signs out of each.
        let signedIn = DewSyncSuites.signOutSites.map { site in
          CookieRecord(domain: "." + site, name: DewSyncSuites.signOutCookie(site), path: "/", value: "1",
                       expiresDate: Date().addingTimeInterval(604_800))
        }
        let stored = await t.app.engine.importCookies(signedIn, profile: .shared, in: .chromium)
        ctx.expectEqual(stored, signedIn.count, "Chromium has the two sites' cookies")
        await t.live.checkCookies()
        try await t.round()
        for site in DewSyncSuites.signOutSites {
          ctx.expectEqual(try await t.sentValue(DewSyncSuites.signOutCookie(site), site: site), "1", "the account is signed in to \(site)")
        }
        // A second sign-in in a WebKit page goes up, then its sign-out there, just before the quit: no check after it.
        _ = try await WebKitRoutingE2ESuites.open(ctx, t.app, t.d, t.w, "/cookie/set", query: ["name": "t5_webkit_gone", "value": value, "maxAge": "604800"])
        await t.live.checkCookies()
        try await t.round()
        ctx.expectEqual(try await t.sentValue("t5_webkit_gone"), value, "the second sign-in is in the account's set")
        let time = try ctx.unwrap(try await t.sentTime(), "the set's time")
        _ = try await WebKitRoutingE2ESuites.open(ctx, t.app, t.d, t.w, "/cookie/set", query: ["name": "t5_webkit_gone", "value": "x", "maxAge": "0"])
        let left = (await t.app.engine.allCookies(profile: .shared, in: .webkit) ?? []).filter { $0.name == "t5_webkit_gone" }
        ctx.expect(left.isEmpty, "signed out in WebKit's store")
        ctx.expectEqual(try await t.sentValue("t5_webkit_gone"), value, "not sent before the quit")
        try ctx.persistExpected(["sync-webkit-kept": value, "sync-webkit-time": String(time)])
      }
    },
    E2ESuite("sync-webkit-cookies-relaunched", explicitOnly: true) { s in
      s.summary = "WebKit pages' cookies across a relaunch, launch 2 (mock server): before any WebKit page, the launch's first cookie check opens WebKit's store (a WebKit page since its last read: its note) and sends launch 1's WebKit sign-out, the account keeping the other WebKit cookie; Chromium sign-outs go up, with what WebKit's processes cost at rest"
      s.test("relaunched with no WebKit page yet: the first cookie check sends the WebKit sign-out made just before the quit, and the account keeps the other WebKit cookie",
             timeout: 180, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        let saved = ctx.persistedExpected()
        let value = try ctx.unwrap(saved["sync-webkit-kept"], "launch 1's cookie (did sync-webkit-cookies-seed run on this profile?)")
        let time = try ctx.unwrap(saved["sync-webkit-time"].flatMap(Double.init), "launch 1's time of the set")
        let t = try await WebKitCookieSync(ctx, email: DewSyncSuites.webKitRelaunchEmail, phase: .relaunched)
        let routing = try ctx.unwrap(t.app.runtime.engine.routing, "the routing engine")
        ctx.expect(routing.webKitStoresUsed, "the relaunch knows WebKit stores were made: cookie checks read WebKit's")
        ctx.expect(t.app.runtime.webKitRouting.syncNote.isSet(.shared), "launch 1's WebKit page left the note set")
        // The launch's own check (sync starts with one) and this one.
        await t.live.checkCookies()
        try await t.round()
        ctx.expect(t.app.library.allTabs.allSatisfy { t.app.runtime.browser(for: $0)?.pageEngine != .webkit }, "still no WebKit page")
        ctx.expect(routing.webKit != nil, "the check opened WebKit's store to read it, as its note asked")
        ctx.expect(try await t.sentValue("t5_webkit_gone") == nil, "launch 1's WebKit sign-out went up before any WebKit page")
        ctx.expectEqual(try await t.sentValue("t5_webkit_kept"), value, "the account keeps the other WebKit cookie")
        let afterSignOut = try ctx.unwrap(try await t.sentTime(), "the set's time after the sign-out")
        ctx.expect(afterSignOut > time, "the site's set went up")
        await t.live.checkCookies()
        try await t.round()
        ctx.expectEqual(try await t.sentTime(), afterSignOut, "read again: nothing changed, nothing goes up")
        ctx.expect(!t.app.runtime.webKitRouting.syncNote.isSet(.shared), "read with nothing unsent and no WebKit page open: the note cleared")

        // Sign-outs in Chromium of sites WebKit never had go up; what WebKit's processes cost at rest, opened by the
        // note's read.
        @MainActor func signOut(_ site: String) async throws -> Double {
          let name = DewSyncSuites.signOutCookie(site)
          let gone = (await t.app.engine.allCookies(profile: .shared, in: .chromium) ?? []).filter { $0.name == name }.map { c -> CookieRecord in
            var c = c
            c.expiresDate = Date(timeIntervalSince1970: 1)
            return c
          }
          ctx.expectEqual(gone.count, 1, "Chromium has \(site)'s cookie")
          _ = await t.app.engine.importCookies(gone, profile: .shared, in: .chromium)
          let start = ContinuousClock.now
          await t.live.checkCookies()
          try await t.round()
          let ms = (ContinuousClock.now - start) / .milliseconds(1)
          let sent = try await t.sentValue(name, site: site)
          ctx.expect(sent == nil, "the sign-out of \(site) went up")
          return ms
        }
        let opened = PerfProcesses.usage()
        await ctx.sleep(10)
        let openedIdle = PerfProcesses.usage()
        let first = try await signOut(DewSyncSuites.signOutSites[0])
        let second = try await signOut(DewSyncSuites.signOutSites[1])
        ctx.metric("sync.cookie_signout.webkit_open_ms", (first + second) / 2)
        DewSyncSuites.recordAtRest(ctx, "opened", from: opened, to: openedIdle)
        ctx.log(String(format: "sign-out to upload with WebKit's store open: %.0f ms, %.0f ms", first, second))

        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, t.app, t.d, t.w, "/drm/plain.html", query: ["n": "sync-relaunch"])
        ctx.expectEqual(page.pageEngine, .webkit, "a WebKit page of the site")
        let cookie = try await WebKitRoutingE2ESuites.js(page, "document.cookie") as? String ?? ""
        ctx.expect(cookie.contains("t5_webkit_kept=\(value)"), "launch 1's cookie is in WebKit's store", cookie)
        await t.live.checkCookies()
        try await t.round()
        ctx.expectEqual(try await t.sentTime(), afterSignOut, "read with a WebKit page loaded: nothing changed, nothing goes up")
      }
    },
    // Two launches on one profile: `scripts/run-e2e.sh sync-cookies-at-quit`. The first ends in a real quit.
    E2ESuite("sync-cookies-at-quit-seed", explicitOnly: true) { s in
      s.summary = "Sign-outs just before a quit, launch 1 (mock server): a WebKit page and a Chromium page each sign out of their site, with no cookie check after, and Dew quits for real (its quit's last cookie check sends them)"
      s.test("a WebKit page and a Chromium page sign out just before the quit", timeout: 180,
             requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        let t = try await WebKitCookieSync(ctx, email: DewSyncSuites.atQuitEmail, phase: .seed)
        let value = "v\(Int.random(in: 100_000...999_999))"
        let week = "604800"
        let (_, webKit) = try await WebKitRoutingE2ESuites.open(ctx, t.app, t.d, t.w, "/cookie/set",
                                                               query: ["name": DewSyncSuites.atQuitWebKitCookie, "value": value, "maxAge": week])
        ctx.expectEqual(webKit.pageEngine, .webkit, "the fixture site opens in a WebKit page")
        // The fixtures' other port on `localhost`: another site to cookies (127.0.0.1's ports are all one), in Chromium.
        let fixtures = try ctx.unwrap(ctx.fixtures, "fixtures")
        var other = try ctx.unwrap(URLComponents(url: fixtures.url("/cookie/set", ["name": DewSyncSuites.atQuitChromiumCookie, "value": value,
                                                                                    "maxAge": week], alt: true),
                                                 resolvingAgainstBaseURL: false), "the other site's address")
        other.host = "localhost"
        let otherURL = try ctx.unwrap(other.url, "the other site's address")
        let tree = try await ctx.workspace(t.d, "Cookies at quit", tree: [("page", [])], urls: [otherURL])
        try await ctx.clickRow(t.d, t.w, tree["page"])
        let chromium = try await ctx.readyBrowser(t.d, t.w, tree["page"], fixtureReady: false, timeout: 30)
        ctx.expectEqual(chromium.pageEngine, .chromium, "the other site opens in a Chromium page")
        let otherSite = try ctx.unwrap(WebsiteDataCatalog.site(ofCookieDomain: "localhost"), "the other site")
        ctx.expect(otherSite != t.key.id.split(separator: "/").last.map(String.init), "two sites to cookies")
        try await ctx.waitUntil("the other site's cookie is in Chromium", timeout: 10) {
          (await t.app.engine.allCookies(profile: .shared, in: .chromium) ?? []).contains { $0.name == DewSyncSuites.atQuitChromiumCookie }
        }
        await t.live.checkCookies()
        try await t.round()
        ctx.expectEqual(try await t.sentValue(DewSyncSuites.atQuitWebKitCookie), value, "the account is signed in to the WebKit page's site")
        ctx.expectEqual(try await t.sentValue(DewSyncSuites.atQuitChromiumCookie, site: otherSite), value,
                        "and to the Chromium page's")
        // Both sign out, just before the quit: no cookie check after it.
        _ = try await WebKitRoutingE2ESuites.js(webKit, "document.cookie = '\(DewSyncSuites.atQuitWebKitCookie)=x; path=/; max-age=0'; true")
        _ = try await WebKitRoutingE2ESuites.js(chromium, "document.cookie = '\(DewSyncSuites.atQuitChromiumCookie)=x; path=/; max-age=0'; true")
        try await ctx.waitUntil("both stores signed out", timeout: 10) {
          let w = (await t.app.engine.allCookies(profile: .shared, in: .webkit) ?? []).contains { $0.name == DewSyncSuites.atQuitWebKitCookie }
          let c = (await t.app.engine.allCookies(profile: .shared, in: .chromium) ?? []).contains { $0.name == DewSyncSuites.atQuitChromiumCookie }
          return !w && !c
        }
        ctx.expectEqual(try await t.sentValue(DewSyncSuites.atQuitWebKitCookie), value, "not sent before the quit")
        ctx.expectEqual(try await t.sentValue(DewSyncSuites.atQuitChromiumCookie, site: otherSite), value, "not sent before the quit")
        try ctx.persistExpected(["sync-at-quit-other-site": otherSite])
        // The app's own quit (`applicationShouldTerminate`), as ⌘Q's, without needing the app in front.
        ctx.runner.requestRealQuit(.terminate)
      }
    },
    E2ESuite("sync-cookies-at-quit-check", explicitOnly: true) { s in
      s.summary = "Sign-outs just before a quit, launch 2 (mock server): launch 1's two sign-outs reached the account at its quit, before this launch began"
      s.test("the sign-outs made just before the quit reached the account at the quit", timeout: 120,
             requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        let saved = ctx.persistedExpected()
        let otherSite = try ctx.unwrap(saved["sync-at-quit-other-site"], "launch 1's other site (did sync-cookies-at-quit-seed run on this profile?)")
        let started = try ctx.unwrap(E2EProcess.startTime(), "this launch's start") * 1000
        // Read before anything of this launch's: its own first sync would send them too.
        let records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(DewSyncSuites.atQuitEmail)")["records"].array ?? []
        let t = try await WebKitCookieSync(ctx, email: DewSyncSuites.atQuitEmail, phase: .relaunched)
        for (site, name) in [(t.key.id.split(separator: "/").last.map(String.init) ?? "", DewSyncSuites.atQuitWebKitCookie),
                             (otherSite, DewSyncSuites.atQuitChromiumCookie)] {
          let id = LiveCookies.key(profileKey: "personal", site: site).id
          let row = try ctx.unwrap(records.first { $0["collection"].string == LiveSyncRecords.cookies && $0["id"].string == id }, "the account's set of \(site)")
          let names = (row["fields"][LiveCookies.field].array ?? []).compactMap { $0["name"].string }
          ctx.expect(!names.contains(name), "the sign-out in \(name == DewSyncSuites.atQuitWebKitCookie ? "WebKit" : "Chromium") reached the account")
          let written = try ctx.unwrap(row["writtenAt"].double, "when the mock wrote it")
          ctx.expect(written < started, "at the quit, before this launch began",
                     String(format: "written %.0f ms before this launch", started - written))
        }
      }
    },
    E2ESuite("sync-cookie-signout", explicitOnly: true) { s in
      s.summary = "Signing out with cookie sync on (run-e2e.sh launches it with --account-data): a site's sign-out syncs and stays; Log out of Dew sends nothing and leaves none of the account's cookies open; the next account gets none of them through 6 minutes of cookie checks (mock server)"
      s.test("a site's sign-out syncs and stays; Log out of Dew sends nothing and leaves none of the account's cookies open; the next account signed in here gets none of them",
             timeout: 900, requires: [.fixtures, .realEngine]) { ctx in try await Self.cookieSignOut(ctx) }
    }]
  }

  /// Test cookies of 5 sites for the cookie wipe specs: a fixture page's own 3 (Set-Cookie and document.cookie), and one
  /// each of 4 other sites written through the engine. Read from the open data's profiles (they change at a switch).
  @MainActor
  struct WipeSites {
    static let names = ["t5_wipe_a", "t5_wipe_b", "t5_wipe_c"]
    static let others = ["t5-wipe-b.example", "t5-wipe-c.example", "t5-wipe-d.example", "t5-wipe-e.example"]
    let ctx: E2EContext
    let page: URL
    let pageKey: LiveRecordKey
    let keys: [LiveRecordKey]

    init(_ ctx: E2EContext) throws {
      self.ctx = ctx
      page = try ctx.fixture("/cookie/set", ["name": Self.names[0], "value": "1", "maxAge": "604800"])
      let site = try ctx.unwrap(page.host.flatMap(WebsiteDataCatalog.site(ofCookieDomain:)), "the fixture host's site")
      pageKey = LiveCookies.key(profileKey: "personal", site: site)
      keys = [pageKey] + Self.others.map { LiveCookies.key(profileKey: "personal", site: $0) }
    }

    var personal: [BrowserProfile] { E2EDew.app?.library.profiles.filter(\.isPersonal) ?? [] }
    var jar: LiveCookies { LiveCookies(store: EngineCookieStore(engine: ctx.engine)) }

    /// The test cookies the open data has, per site key.
    func local() async -> [LiveRecordKey: Int] {
      let records = await jar.records(profiles: personal)
      return Dictionary(uniqueKeysWithValues: keys.map { key in
        (key, (records[key]?[LiveCookies.field]?.array ?? []).compactMap(\.object).filter { $0["name"]?.string?.hasPrefix("t5_") == true }.count)
      })
    }
    func total() async -> Int { await local().values.reduce(0, +) }

    /// The 4 other sites' cookies, through the engine.
    func writeOthers() async {
      let day = 86_400.0
      let expires = ((Date().timeIntervalSince1970 + 30 * day) / day).rounded(.up) * day
      var plan = LiveApplyPlan()
      for (key, site) in zip(keys.dropFirst(), Self.others) {
        plan.upserts[key] = [LiveCookies.field: .array([.object(["name": .string("t5_\(site.prefix(9).suffix(1))"), "domain": .string("." + site),
                                                                   "path": .string("/"), "value": .string("1"), "expires": .number(expires)])])]
      }
      _ = await jar.apply(plan, profiles: personal)
    }

    /// The page's 3 cookies: opening it sets the first; document.cookie the others.
    func writePage(_ handle: any BrowserHandle) async throws {
      for n in Self.names.dropFirst() {
        _ = try await handle.evaluateJavaScript("document.cookie = '\(n)=1; path=/; max-age=604800; samesite=lax'; true", userGesture: false)
      }
    }

    /// Every test cookie of the open data deleted through the engine (written expired), as 158's load leaves it.
    func deleteAll() async {
      _ = await jar.apply(LiveApplyPlan(upserts: Dictionary(uniqueKeysWithValues: keys.map { ($0, LiveCookies.emptySet) })), profiles: personal)
    }

    /// The account's cookie rows of these sites on the mock: id → (cookies, time, device).
    func rows(_ email: String, including extra: LiveRecordKey? = nil) async throws -> [String: (count: Int, time: Double, device: String)] {
      let all = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
      let ids = Set((keys + [extra].compactMap { $0 }).map(\.id))
      var out: [String: (count: Int, time: Double, device: String)] = [:]
      for r in all where r["collection"].string == "cookies" {
        guard let id = r["id"].string, ids.contains(id) else { continue }
        out[id] = (r["fields"]["cookies"].array?.count ?? -1, r["times"]["cookies"].double ?? 0, r["device"].string ?? "")
      }
      return out
    }
  }

  /// `sync-cookie-wipe`: this app is two Macs of one account in turn, with test cookies of 5 sites. As Mac B: the
  /// cookies go up; then another Mac (a 0.0.102 Mac whose cookies the engine dropped) sends all 5 sets empty, as its
  /// first cookie check after launch does: refused, and this Mac keeps its cookies (the server from before the refusal
  /// took it, and they went). Another Mac emptying one site (a sign-out) still reaches this Mac. As Mac A: live sync stops
  /// (a quit), the engine's cookies are deleted, live sync starts again (a launch: the first sync, then a cookie check at
  /// once): its 5 empty sets are refused and the server's sets come back into the engine. Then Clear data (all websites):
  /// another Mac's 5 empty sets marked `cleared` go in and this Mac's cookies go. This Mac's confirmed Clear all cookies
  /// clears Personal and a named profile with no open page, leaves other storage alone, and syncs the deletion.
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
    let sites = try WipeSites(ctx)
    ctx.onCleanup {
      await sites.deleteAll()
      sync.setAutoSync(savedAutoSync, showNotification: false)
      live.pollInterval = savedPoll
      live.ambientDelay = savedAmbient
    }
    func tally(_ rows: [String: (count: Int, time: Double, device: String)]) -> String {
      "\(rows.count) site rows: \(rows.values.filter { $0.count > 0 }.count) non-empty, \(rows.values.filter { $0.count == 0 }.count) empty"
    }

    sync.setAutoSync([.session, .cookies], showNotification: false)
    try await ctx.waitUntil("live sync's first sync", timeout: 30) { live.isActive && live.lastSynced != nil && !live.isSyncing }

    // Mac B: the cookies go up.
    let b = try await ctx.openBrowser(sites.page, foreground: false)
    try await sites.writePage(b.handle)
    await sites.writeOthers()
    try await ctx.waitUntil("the 7 test cookies are stored", timeout: 10) { await sites.total() == 7 }
    var started = Date()
    await live.checkCookies()
    var rows: [String: (count: Int, time: Double, device: String)] = [:]
    try await ctx.waitUntil("the 5 sets are on the server", timeout: 15) {
      rows = try await sites.rows(email)
      return rows.count == 5 && rows.values.allSatisfy { $0.count > 0 }
    }
    ctx.metric("wipe.b_seed_up_ms", Date().timeIntervalSince(started) * 1000)
    ctx.log("B seeded: \(tally(rows))")
    let seeded = rows

    // A 0.0.102 Mac's first cookie check: every site's set empty, based on the server's, a millisecond later.
    let wipe = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "mac-158", "changes": seeded.map { id, row in
      ["collection": "cookies", "id": id, "set": ["cookies": [[Any](), row.time + 1] as [Any]], "base": row.time] as [String: Any]
    }])
    let refused = (wipe["rejected"].array ?? []).compactMap { $0["reason"].string }
    rows = try await sites.rows(email)
    ctx.log("the 158 Mac's wipe: \(refused.count) of 5 refused (\(Set(refused).sorted())); \(tally(rows))")
    ctx.expectEqual(refused, Array(repeating: "stale", count: 5), "the server refuses the wipe")
    ctx.expect(rows.allSatisfy { seeded[$0.key]?.count == $0.value.count && seeded[$0.key]?.time == $0.value.time }, "the server's sets are as they were")
    // Three polls later, this Mac still has them.
    try await Task.sleep(for: .seconds(3))
    let kept = await sites.total()
    ctx.expectEqual(kept, 7, "B keeps its cookies")

    // Another Mac signs out of one site (an app that marks nothing): it goes in, and the site's cookie goes here.
    let one = sites.keys[4]
    let single = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "mac-other", "changes": [
      ["collection": "cookies", "id": one.id, "set": ["cookies": [[Any](), (seeded[one.id]?.time ?? 0) + 2] as [Any]], "base": seeded[one.id]?.time ?? 0],
    ]])
    ctx.expectEqual(single["rejected"].array?.count, 0, "one site's empty set is taken")
    started = Date()
    // Gone, and live sync done applying it (as for the clear-all below: a cookie written during the apply's read-back is
    // kept as this Mac's own and not sent).
    try await ctx.waitUntil("that site's cookie is gone here", timeout: 20) {
      let left = await sites.local()[one]
      return left == 0 && !live.state.unapplied.contains(one.string) && live.state.held[one.string] == nil
    }
    ctx.metric("wipe.b_one_site_ms", Date().timeIntervalSince(started) * 1000)
    let afterOne = await sites.total()
    ctx.expectEqual(afterOne, 6, "only that site's")

    // Mac A: the site back, then A quits.
    await sites.writeOthers()
    await live.checkCookies()
    try await ctx.waitUntil("the 5 sets are on the server again", timeout: 15) {
      rows = try await sites.rows(email)
      return rows.count == 5 && rows.values.allSatisfy { $0.count > 0 }
    }
    let before = rows
    let pushesBefore = (try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)"))["pushes"].int ?? 0
    sync.setAutoSync([], showNotification: false)
    try await ctx.waitUntil("live sync stopped", timeout: 10) { !live.isActive }
    // 158's load: the engine's cookies are gone.
    await sites.deleteAll()
    let left = await sites.total()
    ctx.expectEqual(left, 0, "the engine has none of the test cookies")
    // The launch: the first sync, then the first cookie check at once.
    started = Date()
    sync.setAutoSync([.session, .cookies], showNotification: false)
    try await ctx.waitUntil("A's cookies come back", timeout: 30) { await sites.total() == 7 }
    ctx.metric("wipe.a_restored_ms", Date().timeIntervalSince(started) * 1000)
    let pushes = (try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)"))["pushes"].int ?? 0
    rows = try await sites.rows(email)
    let unchanged = rows.allSatisfy { before[$0.key]?.count == $0.value.count && before[$0.key]?.time == $0.value.time }
    ctx.log("after A's launch: \(tally(rows)), \(unchanged ? "unchanged" : "changed"); pushes since the quit: \(pushes - pushesBefore)")
    ctx.expect(pushes > pushesBefore, "A sent its wipe")
    ctx.expect(unchanged, "the server's sets are as they were")

    // Another Mac's Clear data (all websites): its 5 empty sets marked `cleared` go in, and this Mac's cookies go.
    let marked = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "mac-clear", "changes": rows.map { id, row in
      ["collection": "cookies", "id": id, "set": ["cookies": [[Any](), row.time + 1] as [Any]], "base": row.time, "cleared": true] as [String: Any]
    }])
    ctx.expectEqual(marked["rejected"].array?.count, 0, "another Mac's clear on purpose is taken")
    started = Date()
    // Gone from the engine, and live sync done applying them: cookies written while its apply reads them back are kept
    // as this Mac's own (held), not sent.
    try await ctx.waitUntil("the cleared cookies are gone here", timeout: 20) {
      // The count first: the apply state is read after it, with no suspension between.
      let total = await sites.total()
      return total == 0 && sites.keys.allSatisfy { !live.state.unapplied.contains($0.string) && live.state.held[$0.string] == nil }
    }
    ctx.metric("wipe.b_clear_all_ms", Date().timeIntervalSince(started) * 1000)

    func restoreCookieSets() async throws {
      try await sites.writePage(b.handle)
      _ = try await b.handle.evaluateJavaScript("document.cookie = '\(WipeSites.names[0])=1; path=/; max-age=604800; samesite=lax'; true", userGesture: false)
      await sites.writeOthers()
      try await ctx.waitUntil("the 7 test cookies are stored again", timeout: 10) { await sites.total() == 7 }
      await live.checkCookies()
      try await ctx.waitUntil("the 5 sets are on the server again", timeout: 15) {
        rows = try await sites.rows(email)
        return rows.count == 5 && rows.values.allSatisfy { $0.count > 0 }
      }
    }
    try await restoreCookieSets()
    let device = try E2EDew.backend(ctx).config.deviceID
    let settingsClear = await app.clearWebsiteData(domains: nil, profileID: nil)
    ctx.expect(settingsClear.cookiesCleared, "Settings' clear removes cookies even on an engine with partial storage coverage")
    try await ctx.waitUntil("Settings' clear reaches the server", timeout: 20) {
      rows = try await sites.rows(email)
      return rows.count == 5 && rows.values.allSatisfy { $0.count == 0 && $0.device == device }
    }
    try await restoreCookieSets()

    // The separate Clear all cookies command also deletes a named profile's cookies without disturbing storage.
    let named = app.actions.createProfile(name: "Cookie clear fixture")
    let namedKey = LiveCookies.key(profileKey: LiveCookies.profileKey(named), site: "named-cookie-clear.example")
    let namedCookie = CookieRecord(domain: ".named-cookie-clear.example", name: "fixture", path: "/", value: "1",
                                   expiresDate: Date().addingTimeInterval(86_400))
    let stored = await app.engine.importCookies([namedCookie], profile: named.engineProfile)
    ctx.expectEqual(stored, 1, "a cookie is stored in the named profile without opening a page there")
    _ = try await b.handle.evaluateJavaScript("localStorage.setItem('dew-cookie-clear', 'keep'); true", userGesture: false)
    let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
    ctx.onCleanup {
      env.modals.dismiss()
      app.actions.deleteProfile(named.id)
      _ = try? await b.handle.evaluateJavaScript("localStorage.removeItem('dew-cookie-clear'); true", userGesture: false)
    }
    await live.checkCookies()
    try await ctx.waitUntil("the named profile's cookie is on the server", timeout: 15) {
      try await sites.rows(email, including: namedKey)[namedKey.id]?.count == 1
    }
    env.run(.clearAllCookies)
    guard case .sensitiveOperation(let confirmation) = env.modals.modal else {
      try ctx.fail("Clear all cookies didn't ask first")
    }
    let cookiesBeforeConfirmation = await sites.total()
    ctx.expectEqual(cookiesBeforeConfirmation, 7, "opening the confirmation does not clear cookies")
    if let window = app.window { ctx.capture(window, "clear-all-cookies-confirmation") }
    started = Date()
    confirmation.buttons[0].action()
    ctx.expect(env.modals.modal == nil, "the confirmation closes")
    try await ctx.waitUntil("the named profile's cookie is gone", timeout: 10) {
      await app.engine.allCookies(profile: named.engineProfile).isEmpty
    }
    let storage = try await ctx.js(b.handle, "localStorage.getItem('dew-cookie-clear')").string
    ctx.expectEqual(storage, "keep", "clearing cookies leaves website storage in place")
    try await ctx.waitUntil("this Mac's cleared sets are on the server", timeout: 20) {
      rows = try await sites.rows(email, including: namedKey)
      return rows.count == 6 && rows.values.allSatisfy { $0.count == 0 && $0.device == device }
    }
    ctx.metric("wipe.a_clear_all_up_ms", Date().timeIntervalSince(started) * 1000)
    ctx.log("after this Mac's Clear all cookies: \(tally(rows))")
    // Three polls and a cookie check later, nothing came back.
    try await Task.sleep(for: .seconds(3))
    await live.checkCookies()
    try await Task.sleep(for: .seconds(2))
    let cleared = await sites.total()
    ctx.expectEqual(cleared, 0, "the cleared cookies stay gone here")
    rows = try await sites.rows(email)
    ctx.expect(rows.values.allSatisfy { $0.count == 0 }, "and on the server, for the other Macs")
  }

  /// `sync-cookie-signout` (with --account-data: each account's data in its own folder). Account A, cookie sync on,
  /// test cookies of 5 sites up. (d) A website's own sign-out (the fixture page expires its 3 cookies): the empty set goes
  /// in and the cookies stay gone. (a) Log out of Dew: the folder no account has opens, with none of A's cookies; nothing
  /// went up for A, and A's sets are as they were for its other Macs (c). (b) Account B signs in here, cookie sync on,
  /// cookie checks every 2 seconds across repeated cycles: none of A's cookies open, none go to B's account, A's sets unchanged.
  @MainActor
  static func cookieSignOut(_ ctx: E2EContext) async throws {
    try refusePrivateRun(ctx)
    _ = try AccountDataSuites.accountData(ctx)
    try await E2EDew.resetMock(ctx)
    if try E2EDew.backend(ctx).account.isSignedIn { try ctx.skip("this launch is signed in already (run it on a fresh profile)") }
    if try AccountDataSuites.accountData(ctx).1.ownerID != nil { try ctx.skip("this launch's folder is already an account's (run it on a fresh profile)") }
    let tag = String(UUID().uuidString.prefix(6)).lowercased()
    let emailA = "signout-a-\(tag)@example.com", emailB = "signout-b-\(tag)@example.com"
    let sites = try WipeSites(ctx)
    ctx.onCleanup { await sites.deleteAll() }

    // Signed in, live sync and cookie sync on for the open data, the mock polled every second, cookies read every 2 s.
    func syncOn(_ email: String) async throws -> LiveSyncService {
      try await ctx.waitUntil("signed in to \(email) on its own data", timeout: 30) {
        let account = try E2EDew.backend(ctx).account
        return account.isSignedIn && account.profile?.email == email && account.ownsOpenData
      }
      let app = try ctx.unwrap(E2EDew.app, "app")
      let sync = try ctx.unwrap(try E2EDew.backend(ctx).sync, "cloud sync")
      let live = try ctx.unwrap(app.liveSync, "live sync")
      live.pollInterval = .seconds(1)
      live.restingPollInterval = .seconds(2)
      live.ambientDelay = .seconds(1)
      live.cookieInterval = .seconds(2)
      sync.setAutoSync([.session, .cookies], showNotification: false)
      try await ctx.waitUntil("live sync's first sync for \(email)", timeout: 30) { live.isActive && live.lastSynced != nil && !live.isSyncing }
      return live
    }
    func pushes(_ email: String) async throws -> Int { try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["pushes"].int ?? 0 }

    try await AccountDataSuites.signIn(ctx, emailA)
    // A's objects only in this block: none is kept past the sign-out, whose switch checks A's data is let go.
    var rowsA: [String: (count: Int, time: Double, device: String)] = [:]
    var pushesA = 0
    do {
      let liveA = try await syncOn(emailA)
      let app = try ctx.unwrap(E2EDew.app, "app")
      let page = try await AccountDataSuites.openPage(ctx, app, sites.page)
      try await sites.writePage(page)
      await sites.writeOthers()
      try await ctx.waitUntil("the 7 test cookies are stored", timeout: 10) { await sites.total() == 7 }
      await liveA.checkCookies()
      try await ctx.waitUntil("A's 5 sets are on the server", timeout: 15) {
        let rows = try await sites.rows(emailA)
        return rows.count == 5 && rows.values.allSatisfy { $0.count > 0 }
      }

      // (d) The website signs A out: its 3 cookies expire. The empty set goes in, and the cookies stay gone here.
      let started = Date()
      _ = try await page.evaluateJavaScript(WipeSites.names.map { "document.cookie = '\($0)=; path=/; max-age=0'" }.joined(separator: "; ") + "; true",
                                            userGesture: false)
      try await ctx.waitUntil("the site's empty set is on the server", timeout: 20) { try await sites.rows(emailA)[sites.pageKey.id]?.count == 0 }
      ctx.metric("signout.site_empty_up_ms", Date().timeIntervalSince(started) * 1000)
      let emptied = try await sites.rows(emailA)[sites.pageKey.id]
      ctx.expectEqual(emptied?.device, try E2EDew.backend(ctx).config.deviceID, "this Mac's empty set")
      try await Task.sleep(for: .seconds(6))
      let gone = await sites.local()[sites.pageKey]
      ctx.expectEqual(gone, 0, "after 3 more cookie checks, still signed out of the site")
      let stillEmpty = try await sites.rows(emailA)[sites.pageKey.id]?.count
      ctx.expectEqual(stillEmpty, 0, "and the server's set is still empty")

      // The site signs A in again (its cookies back), then A logs out of Dew.
      try await sites.writePage(page)
      _ = try await page.evaluateJavaScript("document.cookie = '\(WipeSites.names[0])=1; path=/; max-age=604800; samesite=lax'; true", userGesture: false)
      try await ctx.waitUntil("A's 5 sets are on the server again", timeout: 20) {
        let rows = try await sites.rows(emailA)
        return rows.count == 5 && rows.values.allSatisfy { $0.count > 0 }
      }
      rowsA = try await sites.rows(emailA)
      pushesA = try await pushes(emailA)
    }
    func unchanged(_ rows: [String: (count: Int, time: Double, device: String)]) -> Bool {
      rows.count == rowsA.count && rows.allSatisfy { rowsA[$0.key]?.count == $0.value.count && rowsA[$0.key]?.time == $0.value.time }
    }

    // (a) Log out of Dew.
    var started = Date()
    try await AccountDataSuites.waitForSwitch(ctx, "Log out opened no account's data") { E2EDew.app?.logOutOfDew(confirmed: true) }
    ctx.metric("signout.logout_switch_ms", Date().timeIntervalSince(started) * 1000)
    _ = try AccountDataSuites.expectOpen(ctx, email: nil, notFolders: [])
    var open = await sites.total()
    ctx.expectEqual(open, 0, "none of A's cookies are open after the sign-out")
    for _ in 0..<4 {
      try await Task.sleep(for: .seconds(2))
      open = max(open, await sites.total())
    }
    ctx.expectEqual(open, 0, "nor after several sync cycles, signed out")
    let pushesAfter = try await pushes(emailA), rowsAfter = try await sites.rows(emailA)
    ctx.expectEqual(pushesAfter, pushesA, "nothing went up for A at or after the sign-out")
    ctx.expect(unchanged(rowsAfter), "A's sets are as they were, for A's other Macs")

    // (b) B signs in here, cookie sync on, cookie checks every 2 s across 10 cycles (with explicit checks).
    try await AccountDataSuites.signIn(ctx, emailB)
    let liveB = try await syncOn(emailB)
    started = Date()
    var seen = 0, checks = 0
    var leaked: [String] = []
    while Date().timeIntervalSince(started) < 20 {
      await liveB.checkCookies()
      try await Task.sleep(for: .seconds(2))
      seen = max(seen, await sites.total())
      let rowsB = try await sites.rows(emailB)
      if !rowsB.isEmpty { leaked = rowsB.keys.sorted() }
      checks += 1
    }
    ctx.log("B signed in for \(Int(Date().timeIntervalSince(started))) s, \(checks) looks: A's test cookies open at most \(seen); A's sites in B's account: \(leaked.count)")
    ctx.expectEqual(seen, 0, "none of A's cookies were ever open for B")
    ctx.expectEqual(leaked, [], "none of A's sites went to B's account")
    let pushesEnd = try await pushes(emailA), rowsEnd = try await sites.rows(emailA)
    ctx.expectEqual(pushesEnd, pushesA, "nothing went up for A")
    ctx.expect(unchanged(rowsEnd), "A's sets are as they were")
  }

  /// Another Mac ("Studio Mac", the mock's `other-mac`) runs Claude Code in a thread that needs the person: it comes here
  /// as a chat with no folder, "On Studio Mac", drawn in Main from its events with the question's card;
  /// a reply typed here goes up for that Mac (`sending`, from this Mac), and shows what that Mac made of it.
  @MainActor
  static func agentThreadFromAnotherMac(_ ctx: E2EContext) async throws {
    try refusePrivateRun(ctx)
    try await E2EDew.resetMock(ctx)
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap(E2EDew.app, "app")
    let backend = try E2EDew.backend(ctx)
    let sync = try ctx.unwrap(backend.sync, "cloud sync")
    let live = try ctx.unwrap(app.liveSync, "live sync")
    let email = "sync-agents@example.com"
    try await E2EDew.signIn(ctx, email: email)
    let savedAutoSync = sync.autoSync, savedPoll = live.pollInterval, savedUrgent = live.urgentDelay
    let shownBefore = app.currentWorkspace?.id.uuidString
    live.pollInterval = .seconds(1)
    live.urgentDelay = .milliseconds(300)
    let threadID = UUID(), asked = UUID()
    ctx.onCleanup {
      app.actions.deleteAgentThread(threadID)
      sync.setAutoSync(savedAutoSync, showNotification: false)
      live.pollInterval = savedPoll
      live.urgentDelay = savedUrgent
      if let shownBefore { await d.e2eSelectWorkspace(id: shownBefore) }
    }
    sync.setAutoSync([.session], showNotification: false)
    try await ctx.waitUntil("live sync is on", timeout: 15) { live.isActive && !live.isSyncing }

    let now = Date().timeIntervalSince1970
    func set(_ fields: [String: Any]) -> [String: Any] { fields.mapValues { [$0, (now + 1) * 1000] } }
    func event(_ id: UUID, _ kind: String, _ text: String, at offset: Double, request: UUID? = nil) -> [String: Any] {
      ["collection": "agentevent", "id": id.uuidString, "create": true, "set": set([
        "thread": threadID.uuidString, "kind": kind, "author": "agent", "text": text, "requestId": request?.uuidString ?? NSNull(),
        "created": now - 60 + offset, "claimed": NSNull(), "delivery": NSNull(), "deliveryNote": NSNull(), "fromMac": NSNull()])]
    }
    let pushed = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "other-mac", "changes": [
      ["collection": "agentthread", "id": threadID.uuidString, "create": true, "set": set([
        "kind": "outside", "agentName": "Claude Code", "title": "Fix the login page", "titleSource": "person", "sourceWorkspace": NSNull(),
        "sourceProfile": NSNull(), "surface": "outside", "executionMac": "other-mac", "executionMacName": "Studio Mac",
        "execution": ["state": "needsYou", "runId": NSNull(), "pendingId": asked.uuidString, "pendingTitle": "Sign in to the staging site for me?"],
        "archived": NSNull(), "readAt": NSNull(), "usedAt": NSNull(), "created": now - 120, "lastMessage": now - 30, "lastActivity": now - 30])],
      event(UUID(), "say", "Looking at why the login page loops back to itself.", at: 0),
      event(UUID(), "step", "Opened staging.example.com/login", at: 10),
      event(UUID(), "say", "The session cookie is set on the wrong domain. I need to be signed in to check the fix.", at: 20),
      event(UUID(), "ask", "Sign in to the staging site for me?", at: 30, request: asked),
    ]])
    ctx.expect((pushed["seq"].int ?? 0) > 0, "the other Mac's push went through")
    try await ctx.waitUntil("the other Mac's thread is here", timeout: 15) {
      app.library.agentThread(threadID) != nil && app.library.agentThreadEvents(threadID).count == 4
    }
    let thread = try ctx.unwrap(app.library.agentThread(threadID), "the thread")
    ctx.expect(thread.isRemote, "another Mac's thread")
    ctx.expectEqual(thread.executionMacName, "Studio Mac", "named by its Mac")
    ctx.expect(thread.folderID == nil, "no folder")
    ctx.expectEqual(thread.state, .needsYou, "its Mac's state")
    let hub = try ctx.unwrap(app.library.workspace(withID: Workspace.agentsWorkspaceId), "Agents")
    let chat = try ctx.unwrap(thread.tabID.flatMap(app.library.tab(withID:)), "its chat's tab")
    ctx.expect(chat.workspace === hub, "kept with the agents' chats")

    ctx.expect(app.actions.openChatInMain(threadID), "its chat opens")
    app.refreshDisplayedTabs()
    try await ctx.waitUntil("it says which Mac, and is drawn from its events", timeout: 10) {
      E2EViewFrames.frame("agents.remote.\(threadID.uuidString)", in: w) != nil && E2EViewFrames.frame("agents.outside.thread", in: w) != nil
        && E2EViewFrames.frame("agents.outside.ask", in: w) != nil
    }
    await ctx.sleep(0.5)
    ctx.capture(w, "sync-agents-remote-thread")

    // A reply typed here: up for the other Mac to deliver, from this Mac.
    let field = try await ctx.visibleControl("agents.outside.field", in: w, "the reply field")
    await E2EInput.click(at: NSPoint(x: field.midX, y: field.midY), in: w)
    await E2EInput.type("Use the test account in the vault\n", in: w)
    try await ctx.waitUntil("the reply is in the thread", timeout: 5) {
      app.library.agentThreadEvents(threadID).contains { $0.kind == .reply && $0.text == "Use the test account in the vault" }
    }
    let reply = try ctx.unwrap(app.library.agentThreadEvents(threadID).last { $0.kind == .reply }, "the reply")
    ctx.expectEqual(reply.delivery, .sending, "sending, for the other Mac")
    ctx.expectEqual(reply.fromMac, backend.config.deviceID, "from this Mac")
    try await ctx.waitUntil("the reply is on the server", timeout: 15) {
      let records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
      return records.contains { $0["collection"].string == "agentevent" && $0["id"].string == reply.id.uuidString }
    }
    // The other Mac delivers it (its `dew replies` hands it over).
    _ = try await E2EDew.mock(ctx, "POST", "/__mock/records", body: ["email": email, "deviceId": "other-mac", "changes": [
      ["collection": "agentevent", "id": reply.id.uuidString, "set": ["delivery": ["pull", (Date().timeIntervalSince1970 + 1) * 1000],
                                                                      "claimed": [Date().timeIntervalSince1970, (Date().timeIntervalSince1970 + 1) * 1000]]],
    ]])
    try await ctx.waitUntil("what the other Mac made of it shows here", timeout: 15) {
      app.library.agentThreadEvent(reply.id)?.claimedAt != nil
    }
    ctx.expectEqual(app.library.agentThreadEvent(reply.id)?.delivery, .pull, "handed over there")
    ctx.expect(live.state.pending.keys.allSatisfy { !$0.hasPrefix("agentthread/") || !(live.state.pending[$0]?.fields.keys.contains("execution") ?? false) },
               "this Mac never writes what the other Mac's run is doing")
    await ctx.sleep(0.5)
    ctx.capture(w, "sync-agents-reply-delivered")
  }

  /// The `sync-webkit-cookies` specs' setup: signed in to the mock server with Cookies sync on, rounds the spec drives,
  /// WebKit routing on with the fixture site on the protected-video list (its pages open in WebKit), and the fixture
  /// site's test cookies gone from both engines' stores at the end. Across a relaunch (`Phase`): the first launch stays
  /// signed in with Cookies sync on and leaves its cookies, and the next carries on in the account, then cleans up.
  @MainActor
  struct WebKitCookieSync {
    enum Phase { case single, seed, relaunched }

    let ctx: E2EContext
    let email: String
    let app: AppState
    let live: LiveSyncService
    let d: any E2EShellDriving
    let w: NSWindow
    let host: String
    let key: LiveRecordKey

    init(_ ctx: E2EContext, email: String, phase: Phase = .single) async throws {
      try DewSyncSuites.refusePrivateRun(ctx)
      self.ctx = ctx
      self.email = email
      let app = try ctx.unwrap(E2EDew.app, "app")
      self.app = app
      let backend = try E2EDew.backend(ctx)
      let sync = try ctx.unwrap(backend.sync, "cloud sync")
      let live = try ctx.unwrap(app.liveSync, "live sync")
      self.live = live
      if phase == .relaunched {
        try ctx.require(backend.account.isSignedIn && backend.account.profile?.email == email, "the relaunch is still signed in to \(email)",
                        backend.account.profile?.email ?? "signed out")
        ctx.onCleanup { if backend.account.isSignedIn { backend.account.logOut() } }
      } else {
        try await E2EDew.resetMock(ctx)
        try await E2EDew.signIn(ctx, email: email, staysSignedIn: phase == .seed)
      }
      let savedAutoSync = sync.autoSync, savedPoll = live.pollInterval, savedCookies = live.cookieInterval
      let savedUrgent = live.urgentDelay, savedAmbient = live.ambientDelay
      live.urgentDelay = .seconds(3600)
      live.ambientDelay = .seconds(3600)
      live.pollInterval = .seconds(3600)
      live.cookieInterval = .seconds(3600)
      let page = try ctx.fixture("/cookie/set")
      host = try ctx.unwrap(page.host, "the fixture host")
      let site = try ctx.unwrap(WebsiteDataCatalog.site(ofCookieDomain: host), "the fixture host's site")
      key = LiveCookies.key(profileKey: "personal", site: site)
      let (_, driver, window) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
      d = driver
      w = window
      let engine = app.engine
      ctx.onCleanup {
        live.urgentDelay = savedUrgent
        live.ambientDelay = savedAmbient
        live.pollInterval = savedPoll
        live.cookieInterval = savedCookies
        // The seed's cookies and Cookies sync stay for the relaunch.
        guard phase != .seed else { return }
        sync.setAutoSync([], showNotification: false)
        for pageEngine in PageEngine.allCases {
          let mine = (await engine.allCookies(profile: .shared, in: pageEngine) ?? []).filter { $0.name.hasPrefix("t5_webkit_") }
          let gone = mine.map { c -> CookieRecord in
            var c = c
            c.expiresDate = Date(timeIntervalSince1970: 1)
            return c
          }
          if !gone.isEmpty { _ = await engine.importCookies(gone, profile: .shared, in: pageEngine) }
        }
        sync.setAutoSync(phase == .relaunched ? [] : savedAutoSync, showNotification: false)
      }
      if phase != .relaunched {
        sync.setAutoSync([.session, .cookies], showNotification: false)
        try await round()
      }
    }

    func round() async throws {
      try await ctx.waitUntil("live sync is ready", timeout: 15) { !live.isSyncing }
      app.session.flushSynchronously()
      await live.syncNow()
      try await ctx.waitUntil("live sync finished", timeout: 15) { !live.isSyncing }
      ctx.expect(live.lastError == nil, "the round completed without an error", live.lastError ?? "")
    }

    /// The account's row of a site's cookies (`{collection, id, fields, times}`): the fixture site's by default.
    private func row(_ key: LiveRecordKey? = nil) async throws -> JSONValue? {
      let id = (key ?? self.key).id
      let records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
      return records.first { $0["collection"].string == LiveSyncRecords.cookies && $0["id"].string == id }
    }

    /// The value of the cookie `name` in the account's set of the fixture site, or of `site`.
    func sentValue(_ name: String, site: String? = nil) async throws -> String? {
      let key = site.map { LiveCookies.key(profileKey: "personal", site: $0) }
      return try await row(key)?["fields"][LiveCookies.field].array?.first { $0["name"].string == name }?["value"].string
    }

    /// When the account's set of the fixture site last changed (the server's time of its field).
    func sentTime() async throws -> Double? {
      try await row()?["times"][LiveCookies.field].double
    }
  }

  /// The `sync-cookies-at-quit` launches' account, and the cookies its WebKit and Chromium pages sign out of.
  static let atQuitEmail = "sync-at-quit@example.com"
  static let atQuitWebKitCookie = "t5_webkit_quit_w"
  static let atQuitChromiumCookie = "t5_webkit_quit_c"
  /// The `sync-webkit-cookies-relaunch` launches' account.
  static let webKitRelaunchEmail = "sync-webkit-relaunch@example.com"
  /// Its two sites signed in in Chromium alone, and each one's cookie.
  static let signOutSites = ["t5-signout-a.example", "t5-signout-b.example"]
  static func signOutCookie(_ site: String) -> String { "t5_webkit_signout_" + String(site.split(separator: ".")[0].suffix(1)) }

  /// What the app and WebKit's processes cost at rest between two samples (`PerfProcesses`): footprint at the end, and CPU
  /// time and wakeups over the stretch, in all and WebKit's alone, and how many WebKit processes. Counts and timings only.
  @MainActor
  static func recordAtRest(_ ctx: E2EContext, _ name: String, from a: [String: PerfProcesses.Usage], to b: [String: PerfProcesses.Usage]) {
    let prefix = "sync.cookie_signout.at_rest.\(name)"
    let webKit = { (u: [String: PerfProcesses.Usage]) in u.filter { $0.key.hasPrefix("webkit_") } }
    func cpuMs(_ a: [String: PerfProcesses.Usage], _ b: [String: PerfProcesses.Usage]) -> Double {
      b.reduce(0) { sum, e in sum + Double(e.value.cpuNs &- (a[e.key]?.cpuNs ?? 0)) / 1e6 }
    }
    func wakeups(_ a: [String: PerfProcesses.Usage], _ b: [String: PerfProcesses.Usage]) -> Double {
      b.reduce(0) { sum, e in sum + Double(e.value.wakeups &- (a[e.key]?.wakeups ?? 0)) }
    }
    ctx.metric("\(prefix).footprint_mb.total", b.values.reduce(0) { $0 + $1.footprintMB }, unit: "MB")
    ctx.metric("\(prefix).footprint_mb.webkit", webKit(b).values.reduce(0) { $0 + $1.footprintMB }, unit: "MB")
    ctx.metric("\(prefix).footprint_mb.main", b["main"]?.footprintMB ?? 0, unit: "MB")
    ctx.metric("\(prefix).cpu_ms.total", cpuMs(a, b))
    ctx.metric("\(prefix).cpu_ms.webkit", cpuMs(webKit(a), webKit(b)))
    ctx.metric("\(prefix).wakeups.total", wakeups(a, b), unit: "count")
    ctx.metric("\(prefix).wakeups.webkit", wakeups(webKit(a), webKit(b)), unit: "count")
    ctx.metric("\(prefix).webkit_processes", Double(webKit(b).values.reduce(0) { $0 + $1.count }), unit: "count")
  }

  /// A real profile's session is never uploaded or replaced by a test, even against the local mock.
  @MainActor
  static func refusePrivateRun(_ ctx: E2EContext) throws {
    if E2EPrivacy.enabled { try ctx.skip("private run: sync tests never touch a real session") }
  }
}
