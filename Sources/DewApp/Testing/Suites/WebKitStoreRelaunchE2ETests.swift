#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import WebKit

/// A profile whose WebKit store an earlier launch made, deleted in a launch with no WebKit page yet: two launches on
/// one profile, `scripts/run-e2e.sh webkit-store-relaunch` (explicit only). WebKit's class-level store calls crashed
/// the app when they were the process's first WebKit call (`WebKitBrowserEngine.deleteProfileData`).
/// - webkit-store-write: a protected-video (DRM-listed) page in a workspace on a new profile loads in WebKit, which
///   makes that profile's store.
/// - webkit-store-delete: relaunched, the flag that stores were made (`webKitStoresUsed`) is in this data folder's
///   settings, not the Mac-wide domain; no WebKit page made, Delete Profile on it (Settings › Profiles › Delete
///   Profile): the app keeps running and the store's folder is gone (the app group's, or WebKit's own place).
/// - webkit-store-deleted: relaunched again, the deleted store's folder hasn't come back.
/// - webkit-store-group-old, -move, -kept, -gone (`run-e2e.sh webkit-store-group`): a store kept in WebKit's place moves
///   into the app group's folder at its first page with a sign-in cookie, is the same store after an account switch and
///   back, keeps its cookies and local storage through a relaunch; Delete Profile clears it, and the next launch removes
///   its folder.
///
/// A saved store's cookies in a new process, `scripts/run-e2e.sh webkit-cookie-relaunch` (explicit only): on macOS 15 and
/// 26 a saved store reads as having no cookies, and loses writes, until a page on it has loaded, unless the engine
/// readies it first (`WebKitBrowserEngine.readyCookies`). Later macOS doesn't do this, so only a run there (`--macos`)
/// tells the readying apart.
/// - webkit-cookie-write: a fixture page in WebKit on the shared profile sets a cookie, which WebKit's store then lists;
///   then a persistent and a session cookie put straight into Chromium (as sync does) come with the site's next WebKit
///   page.
/// - webkit-cookie-read: relaunched, before any WebKit page, WebKit's store lists that cookie and takes an imported one;
///   then a WebKit page's request carries both; and the site's later WebKit pages need no check and each carries the
///   session cookie.
final class WebKitStoreRelaunchE2ESuites: E2ESuiteProvider {
  static let keptName = "dewkept", importedName = "dewimported"
  /// A persistent and a session cookie the site has in Chromium, which follow it into WebKit.
  static let followedName = "dewfollowed", followedSessionName = "dewfollowedsession"

  /// The fixture server's pages open in WebKit for the rest of the test.
  @MainActor static func fixturesInWebKit(_ ctx: E2EContext) throws {
    let base = try ctx.fixture("/")
    DRMRouteMatcher.e2eHosts = [try ctx.unwrap(base.host, "fixture host") + ":" + String(try ctx.unwrap(base.port, "fixture port"))]
    ctx.onCleanup { DRMRouteMatcher.e2eHosts = [] }
  }

  /// A page of `url` in a new workspace, shown and loaded, on the shared profile in WebKit.
  @MainActor static func webKitPage(_ ctx: E2EContext, _ d: any E2EShellDriving, _ w: NSWindow, _ title: String, _ url: URL,
                                    fixtureReady: Bool) async throws -> any BrowserHandle {
    let a = try await ctx.workspace(d, title, tree: [("page", [])], urls: [url])
    try await ctx.clickRow(d, w, a["page"])
    let b = try await ctx.readyBrowser(d, w, a["page"], fixtureReady: fixtureReady, timeout: 30)
    ctx.expectEqual(b.pageEngine, .webkit, "the page's engine")
    ctx.expectEqual(b.profile, .shared, "the page's profile")
    return b
  }

  override func suites() -> [E2ESuite] {
    let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]
    return [
      E2ESuite("webkit-store-write", explicitOnly: true) { s in
        s.test("a protected-video page on its own profile makes that profile's WebKit store", timeout: 90, requires: web) { ctx in
          let (_, _) = try await ctx.shell()
          let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
          let base = try ctx.fixture("/")
          DRMRouteMatcher.e2eHosts = [try ctx.unwrap(base.host, "fixture host") + ":" + String(try ctx.unwrap(base.port, "fixture port"))]
          ctx.onCleanup { DRMRouteMatcher.e2eHosts = [] }
          ctx.expect(app.preferences.playProtectedVideoWithWebKit, "Play protected video with WebKit is on")
          let profile = app.actions.createProfile(name: "WebKit Store")
          let ws = app.actions.createWorkspace(title: "WebKit Store", icon: "🧪", profileID: profile.id, goTo: true)
          let tab = try ctx.unwrap(app.actions.createTab(in: ws, url: try ctx.fixture("/drm/plain.html"), switchToTab: true), "page")
          app.runtime.ensureBrowser(for: tab)
          try await ctx.waitUntil("the page loaded in WebKit", timeout: 30) {
            tab.liveState.pageEngine == .webkit && tab.liveState.loadState == .loaded(nil)
          }
          let engine = try ctx.unwrap(app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
          let id = try ctx.unwrap(engine.storeIdentifier(for: profile.engineProfile), "the profile's store id")
          // Something on disk in the store, as a site's sign-in would leave.
          let cookie = try ctx.unwrap(HTTPCookie(properties: [.domain: "example.com", .path: "/", .name: "store", .value: "1",
                                                              .expires: Date().addingTimeInterval(86_400)]), "cookie")
          await engine.store(for: profile.engineProfile).httpCookieStore.setCookie(cookie)
          await Self.flushCookies(engine.store(for: profile.engineProfile))
          let folder = Self.folder(of: engine, id)
          try await ctx.waitUntil("the profile's store is on disk", timeout: 15) { Self.cookieFile(in: folder) != nil }
          try ctx.persistExpected(["webkit-store-profile": profile.id.uuidString, "webkit-store-id": id.uuidString])
        }
      },
      E2ESuite("webkit-store-delete", explicitOnly: true) { s in
        s.test("relaunched with no WebKit page, Delete Profile on that profile: the app keeps running, the store is gone",
               timeout: 60, requires: web) { ctx in
          let (_, _) = try await ctx.shell()
          let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
          let app = try ctx.unwrap(delegate.appState, "app state")
          let saved = ctx.persistedExpected()
          let pid = try ctx.unwrap(saved["webkit-store-profile"].flatMap(UUID.init(uuidString:)), "webkit-store-write's profile")
          let id = try ctx.unwrap(saved["webkit-store-id"].flatMap(UUID.init(uuidString:)), "webkit-store-write's store id")
          ctx.expect(app.library.profile(withID: pid) != nil, "the profile came back with the relaunch")
          let routing = try ctx.unwrap(app.runtime.engine.routing, "the routing engine")
          ctx.expect(routing.webKitStoresUsed, "the relaunch knows WebKit stores were made")
          // The flag is this data folder's (its stores are), so other runs and dev copies don't inherit it.
          ctx.expect(delegate.options.userDataDirectory != nil, "the run has a data folder of its own")
          ctx.expect(AppDelegate.profileDefaults(delegate.options).bool(forKey: "webKitStoresUsed"),
                     "webKitStoresUsed is in the run's own settings")
          ctx.expect(routing.webKit == nil, "no WebKit engine made in this launch yet")
          app.actions.deleteProfile(pid)
          ctx.expect(app.library.profile(withID: pid) == nil, "the profile is gone")
          // The deletion reaches WebKit after Chromium's (the WebKit engine is made for it); the crash came in the
          // removal's completion. Nothing of WebKit is touched here before then: the test's own first call would hide it.
          try await ctx.waitUntil("the deletion reached WebKit", timeout: 30, poll: 0.1) { routing.webKit != nil }
          await ctx.sleep(5)
          let engine = try ctx.unwrap(routing.webKit as? WebKitBrowserEngine, "the WebKit engine")
          let places = [engine.storeLocation.folder(for: id), engine.storeLocation.identifierFolder(for: id)].compactMap { $0 }
          try await ctx.waitUntil("the store is gone from disk", timeout: 20, poll: 0.5) {
            !places.contains { FileManager.default.fileExists(atPath: $0.path) }
          }
          // Nothing had it open, so nothing writes it back.
          await ctx.sleep(5)
          ctx.expect(!places.contains { FileManager.default.fileExists(atPath: $0.path) }, "still gone 5 s later")
        }
      },
      E2ESuite("webkit-store-deleted", explicitOnly: true) { s in
        s.test("relaunched after Delete Profile, the store's folder hasn't come back", timeout: 60, requires: web) { ctx in
          let id = try ctx.unwrap(ctx.persistedExpected()["webkit-store-id"].flatMap(UUID.init(uuidString:)), "webkit-store-write's store id")
          let location = WebKitBrowserEngine.makeStoreLocation()
          for place in [location.folder(for: id), location.identifierFolder(for: id)].compactMap({ $0 }) {
            ctx.expect(!FileManager.default.fileExists(atPath: place.path), "no folder in \(place == location.identifierFolder(for: id) ? "WebKit's place" : "the group's")")
          }
        }
      },
      // MARK: The app group's folder (webkit-store-group: three launches on one profile)

      E2ESuite("webkit-store-group-old", explicitOnly: true) { s in
        s.test("with no app group, a page's sign-in cookie is kept in WebKit's own place", timeout: 90, requires: web) { ctx in
          let (app, engine, profile, workspace) = try await Self.groupSetUp(ctx, profile: nil)
          ctx.expectEqual(engine.storeLocation.root, nil, "no group claimed (--webkit-store-team=none)")
          let id = try ctx.unwrap(engine.storeIdentifier(for: profile.engineProfile), "the profile's store id")
          let value = "g\(Int.random(in: 100_000...999_999))"
          _ = try await Self.groupPage(ctx, app, workspace, "/cookie/set", ["name": "dewgroup", "value": value, "maxAge": "86400", "httpOnly": "1"])
          ctx.expectEqual(engine.storePlace(for: profile.engineProfile), .identifier(id), "an identifier store")
          await Self.flushCookies(engine.store(for: profile.engineProfile))
          let old = engine.storeLocation.identifierFolder(for: id)
          try await ctx.waitUntil("the cookie file is in WebKit's place", timeout: 15) { Self.cookieFile(in: old) != nil }
          try ctx.persistExpected(["group-profile": profile.id.uuidString, "group-store": id.uuidString, "group-cookie": value])
        }
      },
      E2ESuite("webkit-store-group-move", explicitOnly: true) { s in
        s.test("with the app group, the store moves into its folder at its first page and the sign-in comes along", timeout: 90,
               requires: web) { ctx in
          let saved = ctx.persistedExpected()
          let id = try ctx.unwrap(saved["group-store"].flatMap(UUID.init(uuidString:)), "webkit-store-group-old's store")
          // Before this run's first WebKit page (the setup's), which makes the store and moves it.
          let before = WebKitBrowserEngine.makeStoreLocation()
          let old = before.identifierFolder(for: id)
          let folder = try ctx.unwrap(before.folder(for: id), "the store's folder in the group's (--webkit-store-team)")
          ctx.expect(FileManager.default.fileExists(atPath: old.path), "before its first page the store is in WebKit's place")
          ctx.expect(!FileManager.default.fileExists(atPath: folder.path), "and not in the group's yet")
          let (app, engine, profile, workspace) = try await Self.groupSetUp(ctx, profile: saved["group-profile"])
          ctx.expectEqual(engine.storeLocation, before, "the engine's stores go where they were looked for")
          let root = try ctx.unwrap(engine.storeLocation.root, "the group's folder (--webkit-store-team)")
          let container = try ctx.unwrap(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: try ctx.unwrap(
            WebKitBrowserEngine.e2eClaimedGroups?.first, "the claimed group")), "macOS's folder for the group")
          ctx.expectEqual(root, container.appendingPathComponent("WebKit", isDirectory: true), "the stores go in the group's container")
          let carried = try await Self.carriesCookie(ctx, app, workspace, saved["group-cookie"] ?? "")
          ctx.expect(carried, "the moved store's sign-in cookie came with the first request")
          ctx.expectEqual(engine.storePlace(for: profile.engineProfile), .folder(folder), "a store made from the group's folder")
          ctx.expect(engine.store(for: profile.engineProfile).identifier == nil, "a folder store has no identifier")
          ctx.expect(!FileManager.default.fileExists(atPath: old.path), "nothing left in WebKit's place")
          ctx.expect(Self.cookieFile(in: folder) != nil, "its cookie file is in the group's folder")
          // A new sign-in made now is kept there too.
          let value = "h\(Int.random(in: 100_000...999_999))"
          _ = try await Self.groupPage(ctx, app, workspace, "/cookie/set", ["name": "dewgroup2", "value": value, "maxAge": "86400", "httpOnly": "1"])
          await Self.flushCookies(engine.store(for: profile.engineProfile))
          let files = Self.fileCount(folder)
          ctx.log("group store: \(files) files")
          ctx.expect(files > 0, "the store's files are in the group's folder")
          // Another account and back: the same store, never a second one on its folder.
          let store = engine.store(for: profile.engineProfile)
          let account = engine.account
          await engine.closeAccountProfiles()
          engine.openProfiles(ofAccount: "e2e-other-account")
          ctx.expect(engine.store(for: profile.engineProfile) !== store, "the other account's own store")
          await engine.closeAccountProfiles()
          engine.openProfiles(ofAccount: account ?? "")  // the store id reads no account as ""
          ctx.expect(engine.store(for: profile.engineProfile) === store, "switched back, the same store")
          ctx.expectEqual(engine.storeIdentifier(for: profile.engineProfile), id, "and the same id")
          // Local storage set after the switch is kept with the cookies.
          let stored = "s\(Int.random(in: 100_000...999_999))"
          let page = try await Self.groupPage(ctx, app, workspace, "/drm/plain.html", ["n": "storage"])
          _ = try await ctx.js(page, "(localStorage.setItem('dewgroup', '\(stored)'), 1)")
          ctx.expectEqual(try await ctx.js(page, "localStorage.getItem('dewgroup')"), .string(stored), "local storage set")
          await Self.flushCookies(engine.store(for: profile.engineProfile))
          await ctx.sleep(2)  // WebKit writes local storage on its own short timer
          var keep = saved
          keep["group-cookie2"] = value
          keep["group-storage"] = stored
          try ctx.persistExpected(keep)
        }
      },
      E2ESuite("webkit-store-group-kept", explicitOnly: true) { s in
        s.test("relaunched, the group's store still has both sign-ins and its local storage; Delete Profile clears it", timeout: 90, requires: web) { ctx in
          let saved = ctx.persistedExpected()
          let id = try ctx.unwrap(saved["group-store"].flatMap(UUID.init(uuidString:)), "webkit-store-group-old's store")
          let pid = try ctx.unwrap(saved["group-profile"].flatMap(UUID.init(uuidString:)), "the profile")
          let (app, engine, profile, workspace) = try await Self.groupSetUp(ctx, profile: saved["group-profile"])
          let folder = try ctx.unwrap(engine.storeLocation.folder(for: id), "the store's folder")
          ctx.expect(try await Self.carriesCookie(ctx, app, workspace, saved["group-cookie"] ?? ""), "the moved sign-in is still sent")
          ctx.expect(try await Self.carriesCookie(ctx, app, workspace, saved["group-cookie2"] ?? "", name: "dewgroup2"),
                     "the one made in the group's folder is too")
          let page = try await Self.groupPage(ctx, app, workspace, "/drm/plain.html", ["n": "storage"])
          ctx.expectEqual(try await ctx.js(page, "localStorage.getItem('dewgroup')"), .string(saved["group-storage"] ?? "?"),
                          "the local storage set after the account switch is kept")
          ctx.expectEqual(engine.storePlace(for: profile.engineProfile), .folder(folder), "the same folder store")
          ctx.expect(!FileManager.default.fileExists(atPath: engine.storeLocation.identifierFolder(for: id).path),
                     "WebKit's place stays empty")
          // Open this run: WebKit clears it now, and the folder goes at the next launch (webkit-store-group-gone).
          let mark = folder.appendingPathComponent(".dew-deleted")
          app.actions.deleteProfile(pid)
          try await ctx.waitUntil("Delete Profile cleared the store and marked its folder", timeout: 30, poll: 0.5) {
            FileManager.default.fileExists(atPath: mark.path)
          }
          ctx.expect(!FileManager.default.fileExists(atPath: engine.storeLocation.identifierFolder(for: id).path),
                     "and left nothing in WebKit's place")
        }
      },
      E2ESuite("webkit-store-group-gone", explicitOnly: true) { s in
        s.test("relaunched after Delete Profile, the store's folder is removed before any store opens", timeout: 90, requires: web) { ctx in
          let id = try ctx.unwrap(ctx.persistedExpected()["group-store"].flatMap(UUID.init(uuidString:)), "webkit-store-group-old's store")
          let before = WebKitBrowserEngine.makeStoreLocation()
          let folder = try ctx.unwrap(before.folder(for: id), "the store's folder (--webkit-store-team)")
          ctx.expect(FileManager.default.fileExists(atPath: folder.path), "the marked folder is there before the engine starts")
          let (_, engine, _, _) = try await Self.groupSetUp(ctx, profile: nil)
          ctx.expectEqual(engine.storeLocation.root, before.root, "the group's folder")
          ctx.expect(!FileManager.default.fileExists(atPath: folder.path), "the deleted store's folder is gone")
          ctx.expect(!FileManager.default.fileExists(atPath: before.identifierFolder(for: id).path), "nothing in WebKit's place")
        }
      },
      E2ESuite("webkit-cookie-write", explicitOnly: true) { s in
        s.test("a cookie a WebKit page on the shared profile sets is in WebKit's store as Dew quits", timeout: 90, requires: web) { ctx in
          let (d, w) = try await ctx.shell()
          let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
          ctx.expect(app.preferences.playProtectedVideoWithWebKit, "Play protected video with WebKit is on")
          try Self.fixturesInWebKit(ctx)
          let value = "v\(Int.random(in: 100_000...999_999))"
          _ = try await Self.webKitPage(ctx, d, w, "WebKit cookies", try ctx.fixture("/cookie/set", ["name": Self.keptName, "value": value,
                                                                                                    "maxAge": "3600"]), fixtureReady: true)
          let engine = try ctx.unwrap(app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
          try await ctx.waitUntil("WebKit's store lists the cookie", timeout: 10) {
            await engine.allCookies(profile: .shared).contains { $0.name == Self.keptName && $0.value == value }
          }
          try ctx.persistExpected(["webkit-cookie-value": value])
        }
        s.test("a site's Chromium cookies, a session one too, follow it into its WebKit page before Dew quits", timeout: 90,
               requires: web) { ctx in
          let (d, w) = try await ctx.shell()
          let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
          let routing = try ctx.unwrap(app.runtime.engine.routing, "the routing engine")
          try Self.fixturesInWebKit(ctx)
          // The cookie the WebKit page set goes to Chromium first, so only Chromium's side changes below (with both changed,
          // the side with the site's page open would lead).
          await app.runtime.webKitRouting.follow.checkAll()
          let host = try ctx.unwrap(try ctx.fixture("/").host, "fixture host")
          let stored = await routing.importCookies([
            CookieRecord(domain: host, name: Self.followedName, path: "/", value: "p", isSecure: false, sameSite: .lax,
                         expiresDate: Date().addingTimeInterval(3600), partitionKey: nil),
            CookieRecord(domain: host, name: Self.followedSessionName, path: "/", value: "s", isSecure: false, sameSite: .lax,
                         expiresDate: nil, partitionKey: nil),
          ], profile: .shared, in: .chromium)
          ctx.expectEqual(stored, 2, "Chromium has the site's two cookies")
          // Put in directly, as another Mac's sign-in comes by sync: the joined site's next WebKit page checks it.
          let b = try await Self.webKitPage(ctx, d, w, "WebKit follows", try ctx.fixture("/cookie/get"), fixtureReady: false)
          let body = try await ctx.js(b, "document.body.innerText").string ?? ""
          let sent = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: String] ?? [:]
          ctx.expect(sent[Self.followedName] != nil, "the persistent one came with the WebKit page's request")
          ctx.expect(sent[Self.followedSessionName] != nil, "the session one too")
        }
      },
      E2ESuite("webkit-cookie-read", explicitOnly: true) { s in
        s.test("relaunched, before any WebKit page, WebKit's store lists its saved cookie and keeps an imported one; a page gets both",
               timeout: 90, requires: web) { ctx in
          let (d, w) = try await ctx.shell()
          let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
          let value = try ctx.unwrap(ctx.persistedExpected()["webkit-cookie-value"], "webkit-cookie-write's cookie")
          let routing = try ctx.unwrap(app.runtime.engine.routing, "the routing engine")
          ctx.expect(routing.webKit == nil, "no WebKit engine made in this launch yet")
          let engine = try ctx.unwrap(routing.webKitEngine() as? WebKitBrowserEngine, "the WebKit engine")
          let saved = await engine.allCookies(profile: .shared)
          ctx.expect(saved.contains { $0.name == Self.keptName && $0.value == value }, "WebKit's store lists the saved cookie",
                     "\(saved.count) cookies")
          let host = try ctx.unwrap(try ctx.fixture("/").host, "fixture host")
          let imported = "i\(Int.random(in: 100_000...999_999))"
          let stored = await engine.importCookies([CookieRecord(domain: host, name: Self.importedName, path: "/", value: imported,
                                                                isSecure: false, sameSite: .lax, expiresDate: Date().addingTimeInterval(3600),
                                                                partitionKey: nil)], profile: .shared)
          ctx.expectEqual(stored, 1, "the import's count")
          try Self.fixturesInWebKit(ctx)
          let b = try await Self.webKitPage(ctx, d, w, "WebKit cookies back", try ctx.fixture("/cookie/get"), fixtureReady: false)
          let body = try await ctx.js(b, "document.body.innerText").string ?? ""
          let sent = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: String] ?? [:]
          ctx.expectEqual(sent[Self.keptName], value, "the saved cookie came with the page's request")
          ctx.expectEqual(sent[Self.importedName], imported, "the imported one too")
        }
        s.test("relaunched, a site's WebKit pages after its first need no check, and each gets its session cookie", timeout: 120,
               requires: web) { ctx in
          let (d, w) = try await ctx.shell()
          let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
          let follow = app.runtime.webKitRouting.follow
          try Self.fixturesInWebKit(ctx)
          // The site's first WebKit load of this run (the test above) checked it and topped up its session cookie.
          var checks = 0, sessionSent = 0
          for i in 0..<5 {
            let before = follow.reports.count
            let b = try await Self.webKitPage(ctx, d, w, "WebKit settles \(i)", try ctx.fixture("/cookie/get", ["n": "settle-\(i)"]),
                                              fixtureReady: false)
            let body = try await ctx.js(b, "document.body.innerText").string ?? ""
            let sent = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: String] ?? [:]
            if sent[Self.followedSessionName] != nil { sessionSent += 1 }
            await ctx.sleep(1)
            checks += follow.reports.dropFirst(before).filter { $0.sites > 0 }.count
          }
          ctx.expectEqual(checks, 0, "no later load checked the site again")
          ctx.expectEqual(sessionSent, 5, "the session cookie came with every load")
        }
      },
    ]
  }

  /// The group launches' setup: WebKit routing for the fixture host, the profile (new, or webkit-store-group-old's) in
  /// a workspace of its own, and the WebKit engine (made now: its store location is the launch's).
  @MainActor static func groupSetUp(_ ctx: E2EContext, profile id: String?) async throws
    -> (AppState, WebKitBrowserEngine, BrowserProfile, Workspace) {
    _ = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let base = try ctx.fixture("/")
    DRMRouteMatcher.e2eHosts = [try ctx.unwrap(base.host, "fixture host") + ":" + String(try ctx.unwrap(base.port, "fixture port"))]
    ctx.onCleanup { DRMRouteMatcher.e2eHosts = [] }
    ctx.expect(app.preferences.playProtectedVideoWithWebKit, "Play protected video with WebKit is on")
    let profile: BrowserProfile
    if let id {
      profile = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.profile(withID: $0) }, "the profile came back with the relaunch")
    } else {
      profile = app.actions.createProfile(name: "WebKit Group")
    }
    let workspace = app.actions.createWorkspace(title: "WebKit Group", icon: "🧪", profileID: profile.id, goTo: true)
    let routing = try ctx.unwrap(app.runtime.engine.routing, "the routing engine")
    _ = try await groupPage(ctx, app, workspace, "/drm/plain.html", ["n": "group"])
    let engine = try ctx.unwrap(routing.webKit as? WebKitBrowserEngine, "the WebKit engine")
    return (app, engine, profile, workspace)
  }

  /// A page at fixture `path` in `workspace`, loaded in WebKit.
  @MainActor static func groupPage(_ ctx: E2EContext, _ app: AppState, _ workspace: Workspace, _ path: String,
                                   _ query: [String: String]) async throws -> any BrowserHandle {
    let tab = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture(path, query), switchToTab: true), "page")
    let b = try ctx.unwrap(app.runtime.ensureBrowser(for: tab), "its page")
    try await ctx.waitUntil("\(path) loaded in WebKit", timeout: 30) {
      tab.liveState.pageEngine == .webkit && tab.liveState.loadState == .loaded(nil)
    }
    return b
  }

  /// Whether a WebKit page's request carried the test's (HttpOnly) cookie: the fixture's /cookie/get answers with the
  /// cookies its request carried. Only the answer is logged, never the cookie.
  @MainActor static func carriesCookie(_ ctx: E2EContext, _ app: AppState, _ workspace: Workspace, _ value: String,
                                       name: String = "dewgroup") async throws -> Bool {
    let b = try await groupPage(ctx, app, workspace, "/cookie/get", ["n": name])
    // Test names and values are letters and digits (the fixture drops anything else).
    let check = "(JSON.parse(document.body.innerText || '{}')['\(name)'] === '\(value)')"
    return try await ctx.js(b, check) == .bool(true)
  }

  /// WebKit writes cookies to disk on its own schedule: its private flush, where this WebKit has it.
  @MainActor static func flushCookies(_ store: WKWebsiteDataStore) async {
    let flush = NSSelectorFromString("_flushCookiesToDiskWithCompletionHandler:")
    let cookies = store.httpCookieStore
    guard cookies.responds(to: flush), let imp = cookies.method(for: flush) else { return }
    typealias Flush = @convention(c) (AnyObject, Selector, @escaping @convention(block) () -> Void) -> Void
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      unsafeBitCast(imp, to: Flush.self)(cookies, flush) { done.resume() }
    }
  }

  /// The folder of a store this run made: in the app group's folder or WebKit's own place.
  @MainActor static func folder(of engine: WebKitBrowserEngine, _ id: UUID) -> URL {
    if let folder = engine.storeLocation.folder(for: id) { return folder }
    return engine.storeLocation.identifierFolder(for: id)
  }

  /// A store folder's cookie file, nil when there's none yet.
  static func cookieFile(in folder: URL) -> URL? {
    let file = folder.appendingPathComponent("Cookies/Cookies.binarycookies")
    return FileManager.default.fileExists(atPath: file.path) ? file : nil
  }

  static func fileCount(_ folder: URL) -> Int {
    (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects.count) ?? 0
  }
}
