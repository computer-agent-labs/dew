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
final class WebKitStoreRelaunchE2ESuites: E2ESuiteProvider {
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
    ]
  }
}
