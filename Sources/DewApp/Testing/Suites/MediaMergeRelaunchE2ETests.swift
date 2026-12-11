#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A camera / microphone answer a separate-cookies workspace's profile kept before such answers were rows becomes the
/// site's row once that profile has loaded in a later launch (`SavedSiteContentSettings`' one-time merge, run from
/// `whenProfileReady`): two launches on one profile with account data, `scripts/run-e2e.sh media-merge-relaunch`
/// (explicit only). Read before the profile has loaded, Chromium's settings are all the default: the merge would find
/// nothing and still count the profile merged.
/// - media-merge-seed: a workspace with its own profile and a page of the fixture site; a Never for the site's microphone
///   kept in that profile only, and an Allow kept in the shared profile only, as an earlier build's cards left them; no
///   row; both profiles' merges marked not done.
/// - media-merge-verify: relaunched, the shared profile's Allow fills the row as it loads; that workspace's page shown,
///   its Never wins (the rows' Allow isn't written into it before its merge reads it): the row ends at Never.
final class MediaMergeRelaunchE2ESuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]
    return [
      E2ESuite("media-merge-seed", explicitOnly: true) { s in
        s.test("a microphone Never kept in a separate-cookies workspace's profile only, with no row, its merge not done",
               timeout: 90, requires: web) { ctx in
          let (d, _) = try await ctx.shell()
          let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
          let gum = try ctx.fixture("/media/gum.html", ["video": "0", "audio": "1"])
          let host = try ctx.unwrap(SitePreferenceRules.mediaRowHost(of: gum), "its host")
          let tree = try await ctx.workspace(d, "Kept microphone", tree: [("gum", [])], urls: [gum], keep: true)
          let ws = try ctx.unwrap(UUID(uuidString: tree.ws).flatMap(app.library.workspace(withID:)), "workspace")
          app.actions.editWorkspace(ws, ownProfile: true, userInitiated: false)
          let isolated = ProfileKind.isolated(id: tree.ws)
          let tab = try ctx.unwrap(UUID(uuidString: tree["gum"]).flatMap(app.library.tab(withID:)), "its page")
          await d.e2eSelectTab(id: tree["gum"])
          try await ctx.waitUntil("its page in the workspace's own profile, loaded", timeout: 20) {
            app.runtime.browser(for: tab)?.profile == isolated && tab.liveState.loadState == .loaded(nil)
          }
          let page = try ctx.unwrap(app.runtime.browser(for: tab), "its browser")
          let origin = try ctx.unwrap(page.state.url.flatMap { URL(string: "\($0.scheme ?? "http")://\($0.host() ?? ""):\($0.port ?? 80)/") },
                                      "its origin")
          // The old answers (Chromium's own store), as an earlier build's cards kept them: Never in that profile, Allow in
          // the shared one.
          app.engine.setContentSetting(.microphone, origin: origin, value: .block, profile: isolated)
          app.engine.setContentSetting(.microphone, origin: origin, value: .allow, profile: .shared)
          ctx.expectEqual(app.engine.contentSetting(.microphone, origin: origin, profile: isolated), .block, "kept in the profile")
          ctx.expectEqual(app.engine.contentSetting(.microphone, origin: origin, profile: .shared), .allow, "kept in the shared profile")
          for row in app.library.pagePreferencesArray where PagePreference.normalizedHost(row.host) == host {
            app.library.removePagePreference(row)
          }
          // Its merge not done yet (it ran as the page loaded, before the answer was there).
          ctx.log("merge state before: \(app.runtime.savedSiteSettings.mediaMergeState)")
          let store = app.preferences.store
          let merged = (store.stringArray(forKey: "savedSiteContentSettings.mediaMerged") ?? []).filter { $0 != "isolated:\(tree.ws)" && $0 != "shared" }
          store.set(merged, forKey: "savedSiteContentSettings.mediaMerged")
          ctx.log("origins noted in the profile: \(app.engine.mediaOrigins(profile: isolated).map(\.absoluteString))")
          // Nothing of the merge comes later in this launch (it ran as the page loaded).
          await ctx.sleep(3)
          let rows = app.library.pagePreferencesArray.filter { PagePreference.normalizedHost($0.host) == host }
          ctx.log("after 3 s: rows \(rows.map { "\($0.host ?? "?") mic=\(String(describing: $0.microphone))" }), merged "
                  + "\(store.stringArray(forKey: "savedSiteContentSettings.mediaMerged") ?? [])")
          ctx.expect(rows.isEmpty, "no row in this launch")
          // Another workspace in front at the quit: the next launch doesn't load this one's profile until it's shown.
          let other = try ctx.unwrap(app.library.workspaces.first { $0.id != ws.id }, "another workspace")
          await d.e2eSelectWorkspace(id: other.id.uuidString)
          try await ctx.waitUntil("another workspace in front", timeout: 5) { app.library.currentWorkspace?.id == other.id }
          try ctx.persistExpected(["media-merge-workspace": tree.ws, "media-merge-page": tree["gum"], "media-merge-host": host])
        }
      },
      E2ESuite("media-merge-verify", explicitOnly: true) { s in
        s.test("relaunched, the workspace's page shown: its profile's kept Never is the site's row", timeout: 90, requires: web) { ctx in
          let (d, _) = try await ctx.shell()
          let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
          let saved = ctx.persistedExpected()
          let wsID = try ctx.unwrap(saved["media-merge-workspace"], "the seed's workspace")
          let pageID = try ctx.unwrap(saved["media-merge-page"], "the seed's page")
          let host = try ctx.unwrap(saved["media-merge-host"], "the seed's site")
          let ws = try ctx.unwrap(UUID(uuidString: wsID).flatMap(app.library.workspace(withID:)), "the workspace came back")
          ctx.onCleanup {
            for row in app.library.pagePreferencesArray where PagePreference.normalizedHost(row.host) == host {
              app.library.removePagePreference(row)
            }
            app.actions.editWorkspace(ws, ownProfile: false, isPrivate: false, userInitiated: false)
            app.actions.deleteProfile(ws.id)
            await app.engine.deleteProfileData(.isolated(id: wsID))
          }
          @MainActor func row() -> PagePreference? {
            app.library.pagePreferencesArray.first { PagePreference.normalizedHost($0.host) == host }
          }
          ctx.log("at start: merge state \(app.runtime.savedSiteSettings.mediaMergeState), current workspace "
                  + "\(app.library.currentWorkspace?.id.uuidString ?? "none")")
          try await ctx.waitUntil("the shared profile merged as it loaded: its old Allow filled the row", timeout: 10) {
            app.runtime.savedSiteSettings.mediaMergeState.merged.contains("shared") && row()?.microphone == .always
          }
          ctx.expect(!app.runtime.savedSiteSettings.mediaMergeState.merged.contains("isolated:\(wsID)"), "not merged before it loads")
          await d.e2eSelectWorkspace(id: wsID)
          await d.e2eSelectTab(id: pageID)
          let tab = try ctx.unwrap(UUID(uuidString: pageID).flatMap(app.library.tab(withID:)), "its page")
          try await ctx.waitUntil("its page in the workspace's own profile", timeout: 20) {
            app.runtime.browser(for: tab)?.profile == .isolated(id: wsID)
          }
          try await ctx.waitUntil("the workspace's kept Never wins: the site's row", timeout: 20) { row()?.microphone == .deny }
          // Marked merged only now that it was read (the merge's own record: the settings the run carries over between its
          // launches shadow what this launch saves under the same key).
          ctx.expect(app.runtime.savedSiteSettings.mediaMergeState.merged.contains("isolated:\(wsID)"), "marked merged once it was read",
                     "\(app.runtime.savedSiteSettings.mediaMergeState)")
        }
      },
    ]
  }
}
