#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// The bug this guards: an extension installed with the prompt's "Add to all workspaces" (Dashlane) was missing in a
/// workspace on another profile. Every profile but Personal is its own Chromium profile; the engine installs the
/// extensions active in its workspaces into it (`CEFExtensionsController` isolated sync).
extension UISuites {
  func addExtensionProfileTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]

    s.test("profiles: an extension added to all workspaces from the Web Store reaches the workspaces of every profile, installed from a Personal workspace, again after an uninstall, and from another profile's workspace",
           timeout: 900, requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let extensions = try ctx.unwrap(app.commandSystem?.extensions, "extensions system")
      let engine = app.engine
      // Google Translate: MV3, from the Web Store, does nothing on the fixture pages, and its install opens no page of its own.
      let id = "aapbdbdomjkkjkaonfhkkikfgjllcleb"
      if extensions.model.info(id) != nil { try ctx.skip("the test extension is installed already") }
      let tag = Int.random(in: 1000...9999)
      let team = app.actions.createProfile(name: "E2E Ext Team \(tag)")
      let other = app.actions.createProfile(name: "E2E Ext Other \(tag)")
      ctx.onCleanup {
        env.modals.dismiss()
        if extensions.model.info(id) != nil { try? await extensions.model.uninstall(id) }
        app.actions.deleteProfile(team.id)
        app.actions.deleteProfile(other.id)
      }

      /// A workspace on `profile` (nil: the default, Personal) with the fixture page shown and loaded.
      @MainActor func open(_ title: String, on profile: BrowserProfile?) async throws -> (ws: String, page: String, tab: BrowserTab) {
        let page = try await ctx.workspace(d, title, tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: page.ws) }
        let ws = try ctx.unwrap(UUID(uuidString: page.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
        let tab = try ctx.unwrap(UUID(uuidString: page["a"]).flatMap { app.library.tab(withID: $0) }, "tab")
        try await ctx.clickRow(d, w, page["a"])
        if let profile { app.actions.setProfile(profile.id, for: ws) }
        let kind = profile?.engineProfile ?? .shared
        do {
          try await ctx.waitUntil("\(title): a browser in its profile, loaded", timeout: 60, poll: 0.1) {
            app.runtime.browser(for: tab)?.profile == kind && tab.liveState.loadState == .loaded(nil)
          }
        } catch {
          let browser = app.runtime.browser(for: tab)
          ctx.log("\(title): browser \(browser.map { "\($0.profile)" } ?? "none") wanted \(kind), workspace profile \(app.library.profile(of: ws).id == BrowserProfile.personalID ? "Personal" : "another"), current \(app.currentWorkspace === ws), shown \(tab.isPrimary), load \(tab.liveState.loadState)")
          throw error
        }
        return (page.ws, page["a"], tab)
      }

      /// The extension's copy in `profile`'s Chromium profile (nil: not installed there).
      @MainActor func copy(in profile: BrowserProfile) async -> ExtensionInfo? {
        await DewEngineBootstrap.isolatedProfileExtensions(engine, profileID: profile.id.uuidString)?.first { $0.id == id }
      }

      @MainActor func syncReport(_ profile: BrowserProfile) -> String {
        DewEngineBootstrap.isolatedExtensionSyncState(engine).reports[profile.id.uuidString]?.joined(separator: " | ") ?? "none"
      }

      /// "Add to Dew" on the extension's Web Store page in `row`'s page (a real click), then "All workspaces".
      @MainActor func install(from ws: String, row: String, tab: BrowserTab, _ label: String) async throws {
        await d.e2eSelectWorkspace(id: ws)
        try await ctx.waitUntil("\(label): its workspace is current", timeout: 5) { d.e2eCurrentWorkspaceID() == ws }
        try await ctx.clickRow(d, w, row)
        let br = try ctx.unwrap(app.runtime.browser(for: tab), "\(label): page browser")
        br.load(URL(string: "https://chromewebstore.google.com/detail/\(id)")!)
        let button = "[...document.querySelectorAll('button')].find(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || ''))"
        var rejected = false
        // Dew's store hook first (the button only reaches Dew's prompt through it), then the page's button.
        try await ctx.waitUntil("\(label): the Web Store page shows Add to Dew, with Dew's install hook", timeout: 60, poll: 0.25) {
          // In Europe Google's consent page comes first (`rejectGoogleConsent`).
          if !rejected, await ctx.rejectGoogleConsent(br) {
            rejected = true
            return false
          }
          return (try? await ctx.js(br, "!!(window.chrome && chrome.webstorePrivate && chrome.webstorePrivate.beginInstallWithManifest3 && chrome.webstorePrivate.beginInstallWithManifest3.__dew) && !!(\(button))").bool) == true
        }
        await ctx.sleep(1)  // the store's own scripts wire the button after it shows
        let rect = try await ctx.js(br, "(() => { const b = \(button); b.scrollIntoView({block: 'center'}); const r = b.getBoundingClientRect(); return {x: r.left + r.width / 2, y: r.top + r.height / 2}; })()")
        let x = try ctx.unwrap(rect["x"].double, "button x"), y = try ctx.unwrap(rect["y"].double, "button y")
        let zoom = pow(1.2, br.state.zoomLevel)
        let v = br.view
        await E2EInput.click(at: v.convert(NSPoint(x: x * zoom, y: v.isFlipped ? y * zoom : v.bounds.height - y * zoom), to: nil), in: w)
        @MainActor func prompted() -> Bool {
          if case .installExtensionPrompt = env.modals.modal { return true }
          return false
        }
        if await !ctx.poll(timeout: 10, interval: 0.1, { prompted() }) {
          // A posted click that didn't reach the button (window not in front): the page's own click, with a gesture.
          ctx.log("\(label): no prompt after the posted click; clicking the button in the page")
          _ = try? await ctx.js(br, "(() => { const b = \(button); if (!b) return 'no-button'; b.click(); return 'clicked'; })()", userGesture: true)
        }
        try await ctx.waitUntil("\(label): Dew's install prompt", timeout: 20) { prompted() }
        _ = ctx.capture(w, "extension-install-prompt-\(label)")
        extensions.answerInstall(.global)  // "All workspaces"
        try await ctx.waitUntil("\(label): Dew lists it, active in all workspaces", timeout: 120, poll: 0.25) {
          extensions.model.info(id) != nil && extensions.model.scope(of: id, in: nil) == .global
        }
        extensions.model.dismissNewExtension()
      }

      /// Every profile but Personal gets an enabled copy, a Web Store one, which the engine installed itself: no hidden
      /// store page in that profile (in Europe, Google's consent page stopped that page).
      /// `installedIn`: the profile whose store page the person installed it from has that page's own copy.
      @MainActor func expectEverywhere(_ label: String, installedIn: BrowserProfile? = nil) async {
        for profile in [team, other] {
          var direct = false
          let ok = await ctx.poll(timeout: 150, interval: 1) {
            if syncReport(profile).contains("from the Web Store, directly: installed") { direct = true }
            return await copy(in: profile)?.isEnabled == true
          }
          if syncReport(profile).contains("from the Web Store, directly: installed") { direct = true }
          let c = await copy(in: profile)
          ctx.expect(ok, "\(label): \(profile.name) has it, enabled",
                     "copy=\(c.map { "en=\($0.isEnabled)" } ?? "none") sync=\(syncReport(profile))")
          ctx.expect(c.map { !$0.isUnpacked } ?? true, "\(label): \(profile.name)'s copy is the Web Store's")
          if profile.id != installedIn?.id {
            ctx.expect(!ok || direct, "\(label): \(profile.name)'s copy was installed by the engine, with no store page",
                       "sync=\(syncReport(profile))")
          }
        }
      }

      let home = try await open("Ext Home", on: nil)
      let teamPage = try await open("Ext Team", on: team)
      _ = try await open("Ext Other", on: other)

      // 1. From a Personal workspace.
      try await install(from: home.ws, row: home.page, tab: home.tab, "personal")
      await expectEverywhere("installed from Personal")

      // 2. Uninstalled: gone from every profile; installed again the same way (it's known to Dew already).
      try await extensions.model.uninstall(id)
      for profile in [team, other] {
        let gone = await ctx.poll(timeout: 90, interval: 1) { await copy(in: profile) == nil }
        ctx.expect(gone, "uninstalled: gone from \(profile.name)", "sync=\(syncReport(profile))")
      }
      try await install(from: home.ws, row: home.page, tab: home.tab, "personal-again")
      await expectEverywhere("installed again from Personal")
      try await extensions.model.uninstall(id)
      _ = await ctx.poll(timeout: 90, interval: 1) {
        let a = await copy(in: team), b = await copy(in: other)
        return a == nil && b == nil
      }

      // 3. From a workspace on another profile: mirrored into Personal (Dew lists it) and the third profile.
      try await install(from: teamPage.ws, row: teamPage.page, tab: teamPage.tab, "team")
      ctx.expect(engine.extensions.installed.contains { $0.id == id }, "installed from \(team.name): Personal (the shared profile) has it")
      await expectEverywhere("installed from \(team.name)", installedIn: team)
    }
  }
}
