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
///   Profile): the app keeps running and WebKit no longer lists the store.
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
          let ids = await WKWebsiteDataStore.allDataStoreIdentifiers
          ctx.expect(ids.contains(id), "WebKit lists the profile's store", "\(ids)")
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
          try await ctx.waitUntil("WebKit no longer lists the store", timeout: 20, poll: 0.5) {
            !(await WKWebsiteDataStore.allDataStoreIdentifiers).contains(id)
          }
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
}
