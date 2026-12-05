#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A site's Location and Notifications that arrived without an edit here (another Mac, an import) reach Chromium:
/// the shared profile once the rows change, and a "separate cookies" workspace's profile when its first page loads.
extension UISuites {
  func addSavedSiteSettingsTests(_ s: E2ESuite) {
    s.test("site settings: a synced or imported Location and Notifications reach Chromium, in a separate-cookies workspace too",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let engine = app.engine
      let tag = Int.random(in: 1000...9999)
      let host = "saved-site-\(tag).example"
      let origins = SitePreferenceRules.origins(host: host, pageURL: nil)
      let team = app.actions.createProfile(name: "E2E Saved Sites \(tag)")
      // Added as live sync and imports add rows: straight into the library, no Settings edit.
      let row = PagePreference(host: host)
      row.location = .deny
      row.notifications = .always
      app.library.addPagePreference(row)
      ctx.onCleanup {
        app.library.removePagePreference(row)
        app.runtime.savedSiteSettings.refresh()
        app.actions.deleteProfile(team.id)
      }
      @MainActor func values(_ profile: ProfileKind) -> String {
        origins.map { "\(engine.contentSetting(.geolocation, origin: $0, profile: profile))/\(engine.contentSetting(.notifications, origin: $0, profile: profile))" }
          .joined(separator: " ")
      }
      ctx.log("shared before the rows change: \(values(.shared))")

      // 1. The rows changed (what live sync and an import call): the shared profile holds them.
      app.runtime.savedSiteSettings.refresh()
      for origin in origins {
        ctx.expectEqual(engine.contentSetting(.geolocation, origin: origin, profile: .shared), .block, "\(origin) Location: Never")
        ctx.expectEqual(engine.contentSetting(.notifications, origin: origin, profile: .shared), .allow, "\(origin) Notifications: Allow")
      }

      // 2. A separate-cookies workspace's first page: its profile gets the rows before the page loads.
      let page = try await ctx.workspace(d, "Saved sites \(tag)", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: page.ws) }
      let ws = try ctx.unwrap(UUID(uuidString: page.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      let tab = try ctx.unwrap(UUID(uuidString: page["a"]).flatMap { app.library.tab(withID: $0) }, "tab")
      app.actions.setProfile(team.id, for: ws)
      try await ctx.clickRow(d, w, page["a"])
      let kind = team.engineProfile
      try await ctx.waitUntil("a page in the workspace's own profile, loaded", timeout: 60, poll: 0.1) {
        app.runtime.browser(for: tab)?.profile == kind && tab.liveState.loadState == .loaded(nil)
      }
      ctx.log("\(kind): \(values(kind))")
      for origin in origins {
        ctx.expectEqual(engine.contentSetting(.geolocation, origin: origin, profile: kind), .block, "\(origin) Location in the workspace's profile")
        ctx.expectEqual(engine.contentSetting(.notifications, origin: origin, profile: kind), .allow, "\(origin) Notifications in the workspace's profile")
      }

      // Cost with 200 saved rows, in a profile Chromium already has open: the first time (every row written, as on
      // the first launch with this build) and a later launch (rows only checked against Chromium).
      let many = (0..<200).map { n -> PagePreference in
        let r = PagePreference(host: "timing-\(n)-\(tag).example")
        r.location = .deny
        r.notifications = n.isMultiple(of: 2) ? .always : nil
        r.autoPlay = n.isMultiple(of: 3) ? .deny : nil
        return r
      }
      for r in many { app.library.addPagePreference(r) }
      let suite = try ctx.unwrap(UserDefaults(suiteName: "e2e-saved-sites-\(tag)"), "a scratch store")
      ctx.onCleanup { suite.removePersistentDomain(forName: "e2e-saved-sites-\(tag)") }
      @MainActor func launch() -> SavedSiteContentSettings {
        SavedSiteContentSettings(engine: engine, defaults: suite) { app.library.pagePreferencesArray }
      }
      @MainActor func ms(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
      }
      let first = ms { launch().profileWillLoad(kind) }
      let later = launch()
      let next = ms { later.profileWillLoad(kind) }
      ctx.metric("saved_sites.200_rows.first_load", first)
      ctx.metric("saved_sites.200_rows.next_launch", next)
      ctx.log("200 rows: first load \(first) ms, a later launch \(next) ms")
      ctx.expectEqual(engine.contentSetting(.geolocation, origin: try ctx.unwrap(URL(string: "https://timing-7-\(tag).example"), "url"),
                                            profile: kind), .block, "a timing row reached the profile")
      for r in many { app.library.removePagePreference(r) }
      later.refresh()
      ctx.expect(engine.contentSetting(.geolocation, origin: try ctx.unwrap(URL(string: "https://timing-7-\(tag).example"), "url"),
                                       profile: kind) != .block, "and went with its row")

      // 3. The row goes back to the default: both profiles drop the Never and the Allow.
      row.location = nil
      row.notifications = nil
      app.runtime.savedSiteSettings.refresh()
      for profile in [ProfileKind.shared, kind] {
        for origin in origins {
          ctx.expect(engine.contentSetting(.geolocation, origin: origin, profile: profile) != .block, "\(profile) \(origin) Location no longer Never")
          ctx.expect(engine.contentSetting(.notifications, origin: origin, profile: profile) != .allow, "\(profile) \(origin) Notifications no longer Allow")
        }
      }
    }

    s.test("site settings: another Mac's notification setting and switches reach Chromium through the sync's finish",
           timeout: 60, requires: [.shellDriver, .realEngine]) { ctx in
      _ = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let engine = app.engine
      let origin = try ctx.unwrap(URL(string: "https://synced-\(Int.random(in: 1000...9999)).example"), "origin")
      let saved = (notifications: app.preferences.notificationSetting, signIn: app.preferences.allowSignInPrompts)
      ctx.onCleanup {
        app.preferences.notificationSetting = saved.notifications
        app.preferences.setSyncedBool(.allowSignInPrompts, saved.signIn)
        var restore = LiveSyncApplySummary()
        restore.notificationSettingChanged = true
        restore.changedSwitches = [.allowSignInPrompts]
        app.finishLiveSync(restore)
      }
      // As the applier leaves them: the stored values changed, nothing applied yet.
      app.preferences.notificationSetting = .none
      app.preferences.setSyncedBool(.allowSignInPrompts, !saved.signIn)
      var summary = LiveSyncApplySummary()
      summary.changed = 1
      summary.notificationSettingChanged = true
      summary.changedSwitches = [.allowSignInPrompts]
      app.finishLiveSync(summary)
      ctx.expectEqual(engine.contentSetting(.notifications, origin: origin, profile: .shared), .block, "None blocks notifications in Chromium")
      ctx.expectEqual(engine.contentSetting(.signInPrompts, origin: origin, profile: .shared), saved.signIn ? .block : .allow,
                      "Sign-in prompts follow the other Mac")
    }
  }
}
