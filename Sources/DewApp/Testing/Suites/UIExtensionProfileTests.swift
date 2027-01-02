#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// The bug this guards: an extension installed with the prompt's "Add to all workspaces" (Dashlane) was missing in a
/// workspace on another profile. Every profile but Personal is its own Chromium profile; the engine installs the
/// extensions on in that profile into it (`CEFExtensionsController` isolated sync). Extensions are per profile: one turned off in a profile is off in that profile's copy only, and Personal's state is Chrome's own.
extension UISuites {
  func addExtensionProfileTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]

    s.test("profiles: an extension added to all profiles from the Web Store reaches the workspaces of every profile, installed from a Personal workspace, again after an uninstall, and from another profile's workspace; off in one profile, it's off there only",
           timeout: 900, requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let extensions = try ctx.unwrap(app.commandSystem?.extensions, "extensions system")
      let engine = app.engine
      // Google Translate: MV3, from the Web Store, does nothing on the fixture pages, and its install opens no page of its own.
      let id = "aapbdbdomjkkjkaonfhkkikfgjllcleb"
      if extensions.model.info(id) != nil { try ctx.skip("the test extension is installed already") }
      // Registered first, run last: the workspace in front at the start is in front again (the next tests open popups
      // on its page).
      let startWorkspace = d.e2eCurrentWorkspaceID()
      ctx.onCleanup { if let startWorkspace { await d.e2eSelectWorkspace(id: startWorkspace) } }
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

      /// "Add to Dew" on the extension's Web Store page in `row`'s page (a real click), then "All profiles".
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
        extensions.answerInstall(.everywhere)  // "All profiles"
        try await ctx.waitUntil("\(label): Dew lists it, on in every profile", timeout: 120, poll: 0.25) {
          extensions.model.info(id) != nil && extensions.model.onProfiles(id).count == extensions.model.profileIDs.count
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

      // 4. Off in one profile: its copy is off; the other profile's and Personal's stay on, whichever workspace is in front.
      @MainActor func sharedEnabled() async -> Bool {
        await engine.extensions.refresh()
        return engine.extensions.installed.first { $0.id == id }?.isEnabled == true
      }
      extensions.model.setOn(id, false, inProfiles: [team.id])
      let teamOff = await ctx.poll(timeout: 90, interval: 1) { await copy(in: team)?.isEnabled == false }
      ctx.expect(teamOff, "off in \(team.name): its copy is off", "sync=\(syncReport(team))")
      ctx.expect(await copy(in: other)?.isEnabled == true, "still on in \(other.name)", "sync=\(syncReport(other))")
      ctx.expect(await sharedEnabled(), "still on in Personal (Chrome's own profile)")
      ctx.expect(!extensions.model.isActive(id, in: UUID(uuidString: teamPage.ws)), "\(team.name)'s workspace doesn't list it")
      // Its popup asked for on a page of that profile (the manager showing another profile's tile): a toast, no popup.
      await d.e2eSelectWorkspace(id: teamPage.ws)
      try await ctx.clickRow(d, w, teamPage.page)
      app.toasts.clearAll()
      extensions.togglePopup(id)
      try await ctx.waitUntil("off in \(team.name): a toast says so", timeout: 5) {
        app.toasts.visibleToasts.contains { $0.title.hasSuffix("is off in \(team.name)") }
      }
      await ctx.sleep(1)
      ctx.expect(extensions.popup == nil, "no popup opens on \(team.name)'s page")

      // 5. Off in Personal only: off in Chrome's own profile, and it stays off after switching workspaces (it used to
      // follow the workspace in front); the other profiles keep their copies on.
      extensions.model.setOn(id, true, inProfiles: [team.id])
      extensions.model.setOn(id, false, inProfiles: [BrowserProfile.personalID])
      let personalOff = await ctx.poll(timeout: 20, interval: 0.5) { await !sharedEnabled() }
      ctx.expect(personalOff, "off in Personal: off in Chrome's own profile")
      await d.e2eSelectWorkspace(id: teamPage.ws)
      await d.e2eSelectWorkspace(id: home.ws)
      await ctx.sleep(1)
      ctx.expect(await !sharedEnabled(), "a workspace round trip leaves Personal's state alone")
      let teamOn = await ctx.poll(timeout: 90, interval: 1) { await copy(in: team)?.isEnabled == true }
      ctx.expect(teamOn, "on again in \(team.name)", "sync=\(syncReport(team))")
      ctx.expect(await copy(in: other)?.isEnabled == true, "still on in \(other.name)")

      // 6. Off in Personal, then on for the first time in a new profile (which starts with Personal's states, so off and
      // without a copy): the engine installs its copy from the store, with the disabled shared copy as the manifest.
      let fresh = app.actions.createProfile(name: "E2E Ext Fresh \(tag)")
      ctx.onCleanup { app.actions.deleteProfile(fresh.id) }
      ctx.expectEqual(extensions.model.state(id, inProfile: fresh.id), .off, "a new profile starts off, as Personal is")
      _ = try await open("Ext Fresh", on: fresh)
      await ctx.sleep(3)
      ctx.expect(await copy(in: fresh) == nil, "off in the new profile: no copy there", "sync=\(syncReport(fresh))")
      extensions.model.setOn(id, true, inProfiles: [fresh.id])
      var direct = false
      let freshOn = await ctx.poll(timeout: 150, interval: 1) {
        if syncReport(fresh).contains("from the Web Store, directly: installed") { direct = true }
        return await copy(in: fresh)?.isEnabled == true
      }
      if syncReport(fresh).contains("from the Web Store, directly: installed") { direct = true }
      ctx.expect(freshOn, "on in the new profile: its copy is installed and on", "sync=\(syncReport(fresh))")
      ctx.expect(!freshOn || direct, "installed by the engine from the disabled shared copy's manifest", "sync=\(syncReport(fresh))")
      ctx.expect(await !sharedEnabled(), "Personal's copy stays off")
    }

    // Earlier builds kept extensions per workspace (extensions.json). The first launch of this one moves them to profiles
    // once: on in a workspace → on (and pinned) in its profile; Chrome's own state and the other profiles' copies follow.
    s.test("profiles: per-workspace extension settings move to profiles once: the probe on and pinned in a Personal workspace is on and pinned in Personal, off in another profile and its copy",
           timeout: 300, requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let extensions = try ctx.unwrap(app.commandSystem?.extensions, "extensions system")
      let model = extensions.model
      let engine = app.engine
      let startWorkspace = d.e2eCurrentWorkspaceID()
      ctx.onCleanup { if let startWorkspace { await d.e2eSelectWorkspace(id: startWorkspace) } }
      let probe = try await ctx.probeExtension()
      try await ctx.waitUntil("Dew lists the probe", timeout: 10) { model.info(probe.id) != nil }
      let savedSettings = model.settings, savedStates = model.profileStates
      let work = app.actions.createProfile(name: "E2E Migrate \(Int.random(in: 1000...9999))")
      ctx.onCleanup {
        model.replaceSettings(savedSettings, states: savedStates)
        await model.syncChromeEnabledState()
        app.actions.deleteProfile(work.id)
      }
      let home = try await ctx.workspace(d, "Migrate Home", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: home.ws) }
      let away = try await ctx.workspace(d, "Migrate Work", tree: [("a", [])], urls: [try ctx.fixture("/nav/b.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: away.ws) }
      let awayWS = try ctx.unwrap(UUID(uuidString: away.ws).flatMap { app.library.workspace(withID: $0) }, "work workspace")
      app.actions.setProfile(work.id, for: awayWS)
      let awayTab = try ctx.unwrap(UUID(uuidString: away["a"]).flatMap { app.library.tab(withID: $0) }, "work tab")
      try await ctx.clickRow(d, w, away["a"])
      try await ctx.waitUntil("the work page in its profile", timeout: 60, poll: 0.1) {
        app.runtime.browser(for: awayTab)?.profile == work.engineProfile
      }

      // An earlier build's settings: the probe on and pinned in the Personal workspace only.
      var legacy = savedSettings
      legacy.profilesMigrated = false
      legacy.knownIDs = model.installed.map(\.id)
      legacy.globalActiveIDs = model.installed.map(\.id).filter { $0 != probe.id }
      legacy.globalPinnedIDs = []
      legacy.workspaceActiveIDs = [home.ws: [probe.id]]
      legacy.workspacePinnedIDs = [home.ws: [probe.id]]
      model.replaceSettings(legacy, states: ExtensionProfileStates())
      model.migrateToProfiles()
      ctx.expect(model.settings.profilesMigrated, "migrated")
      ctx.expectEqual(model.state(probe.id, inProfile: BrowserProfile.personalID), .pinned, "on and pinned in Personal")
      ctx.expectEqual(model.state(probe.id, inProfile: work.id), .off, "off in the other profile")
      ctx.expect(model.isPinned(probe.id, in: UUID(uuidString: home.ws)), "pinned in the home workspace's title row")
      for id in legacy.globalActiveIDs {
        ctx.expect(model.onProfiles(id).count == model.profileIDs.count, "\(model.info(id)?.name ?? id): on everywhere stays on everywhere")
      }
      let personalOn = await ctx.poll(timeout: 20, interval: 0.5) {
        await engine.extensions.refresh()
        return engine.extensions.installed.first { $0.id == probe.id }?.isEnabled == true
      }
      ctx.expect(personalOn, "on in Chrome's own profile (Personal)")
      let copyOff = await ctx.poll(timeout: 120, interval: 1) {
        let copy = await DewEngineBootstrap.isolatedProfileExtensions(engine, profileID: work.id.uuidString)?.first { $0.id == probe.id }
        return copy == nil || copy?.isEnabled == false
      }
      ctx.expect(copyOff, "the other profile's copy is off (or not installed)")
      // Once only: running it again changes nothing.
      model.setOn(probe.id, false, inProfiles: [BrowserProfile.personalID])
      model.migrateToProfiles()
      ctx.expectEqual(model.state(probe.id, inProfile: BrowserProfile.personalID), .off, "a later change isn't undone")
    }

    // An extension asked for on a page whose profile has it off (`togglePopup`): no popup, a toast that says so, and its
    // Turn on, clicked for real, turns it on in that profile only and closes the toast.
    s.test("profiles: an extension off in the page's profile shows a toast, and its Turn on turns it on in that profile only",
           timeout: 180, requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let extensions = try ctx.unwrap(app.commandSystem?.extensions, "extensions system")
      let model = extensions.model
      let startWorkspace = d.e2eCurrentWorkspaceID()
      ctx.onCleanup { if let startWorkspace { await d.e2eSelectWorkspace(id: startWorkspace) } }
      let probe = try await ctx.probeExtension()
      try await ctx.waitUntil("Dew lists the probe", timeout: 10) { model.info(probe.id) != nil }
      let savedSettings = model.settings, savedStates = model.profileStates
      let tag = Int.random(in: 1000...9999)
      let work = app.actions.createProfile(name: "E2E Toast Work \(tag)")
      let spare = app.actions.createProfile(name: "E2E Toast Spare \(tag)")
      let toastID = "extension.offInProfile"
      ctx.onCleanup {
        app.toasts.dismiss(id: toastID)
        model.replaceSettings(savedSettings, states: savedStates)
        await model.syncChromeEnabledState()
        app.actions.deleteProfile(work.id)
        app.actions.deleteProfile(spare.id)
      }
      model.setOn(probe.id, true, inProfiles: [BrowserProfile.personalID])
      model.setOn(probe.id, false, inProfiles: [work.id, spare.id])
      let page = try await ctx.workspace(d, "Toast Work", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: page.ws) }
      let ws = try ctx.unwrap(UUID(uuidString: page.ws).flatMap { app.library.workspace(withID: $0) }, "work workspace")
      app.actions.setProfile(work.id, for: ws)
      await d.e2eSelectWorkspace(id: page.ws)
      try await ctx.clickRow(d, w, page["a"])
      ctx.expect(!model.isActive(probe.id, in: ws.id), "off in \(work.name): its workspace doesn't list it")

      app.toasts.clearAll()
      extensions.togglePopup(probe.id)
      try await ctx.waitUntil("a toast says it's off in \(work.name)", timeout: 5) {
        app.toasts.visibleToasts.contains { $0.id == toastID && $0.title == "\(probe.name) is off in \(work.name)" }
          && E2EViewFrames.frame("toast.action", in: w) != nil
      }
      ctx.expectEqual(app.toasts.visibleToasts.first { $0.id == toastID }?.action?.title, "Turn on", "with Turn on")
      ctx.expect(extensions.popup == nil, "no popup opens on \(work.name)'s page")
      // Held, so the click can't come after it went by itself.
      app.toasts.update(id: toastID) { $0.sticky = true }
      let root = try ctx.unwrap(w.contentView, "window content")
      let stack: NSView = ToastHostingView.find(in: root.superview ?? root) ?? root
      try await ctx.waitUntilStill("the toast settles", view: stack)
      let pill = try await ctx.waitUntilSteady("Turn on at rest") { E2EViewFrames.frame("toast.action", in: w) }
      await E2EInput.click(at: NSPoint(x: pill.midX, y: pill.midY), in: w)
      try await ctx.waitUntil("Turn on: on in \(work.name)", timeout: 5) { model.isOn(probe.id, inProfile: work.id) }
      ctx.expect(model.isActive(probe.id, in: ws.id), "its workspace lists it now")
      ctx.expectEqual(model.state(probe.id, inProfile: spare.id), .off, "still off in \(spare.name)")
      ctx.expect(model.isOn(probe.id, inProfile: BrowserProfile.personalID), "still on in Personal")
      try await ctx.waitUntil("the toast closes", timeout: 3) { !app.toasts.visibleToasts.contains { $0.id == toastID } }

      // A New Page's search open in Side: the click acts on that New Page, in its workspace's profile (Personal), not
      // on Main's page, which is on Work of its own. The bar, the off check and its toast go by the New Page.
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      let perPage = app.preferences.perPageProfiles
      app.preferences.perPageProfiles = true
      let side = try await ctx.workspace(d, "Toast Side", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      ctx.onCleanup {
        extensions.closePopup()
        env.modals.dismiss()
        await d.e2eDeleteWorkspace(id: side.ws)
        app.preferences.perPageProfiles = perPage
      }
      let sideWS = try ctx.unwrap(UUID(uuidString: side.ws).flatMap { app.library.workspace(withID: $0) }, "side workspace")
      await d.e2eSelectWorkspace(id: side.ws)
      try await ctx.clickRow(d, w, side["a"])
      let main = try ctx.unwrap(UUID(uuidString: side["a"]).flatMap(app.library.tab(withID:)), "Main's page")
      app.setPageProfile(work.id, tabIDs: [main.id])
      try await ctx.waitUntil("Main's page on \(work.name)", timeout: 10) { app.library.profileID(of: main) == work.id }
      env.run(.newPageInSide)
      try await ctx.waitUntil("a New Page in Side with its search", timeout: 5) {
        sideWS.secondaryTab?.isNewPage == true && env.isEmbeddedNewPageSearch(env.modals.modal)
      }
      let newPage = try ctx.unwrap(sideWS.secondaryTab, "Side's New Page")
      ctx.log("acts on the New Page: \(app.pageExtensionsActOn === newPage), active page is Main's: \(app.activeTabID == main.id)")
      await ctx.sleep(0.5)

      model.setOn(probe.id, true, inProfiles: [BrowserProfile.personalID])
      model.setOn(probe.id, false, inProfiles: [work.id])
      ctx.expect(model.isActive(probe.id, in: sideWS.id), "on in Personal: the bar lists it over the New Page")
      app.toasts.clearAll()
      extensions.togglePopup(probe.id)
      try await ctx.waitUntil("its popup opens over the New Page", timeout: 10) {
        extensions.popup?.handle?.state.isLoading == false && extensions.popup?.handle?.state.documentURL != nil
      }
      ctx.expect(!app.toasts.visibleToasts.contains { $0.id == toastID }, "no off toast")
      ctx.expectEqual(app.runtime.browser(for: newPage)?.profile, app.runtime.expectedProfile(for: newPage), "the tab behind it is Personal's")
      extensions.closePopup()
      try await ctx.waitUntil("the popup closes", timeout: 5) { extensions.popup == nil }

      model.setOn(probe.id, true, inProfiles: [work.id])
      model.setOn(probe.id, false, inProfiles: [BrowserProfile.personalID])
      ctx.expect(!model.isActive(probe.id, in: sideWS.id), "off in Personal: the bar doesn't list it over the New Page")
      app.toasts.clearAll()
      extensions.togglePopup(probe.id)
      let personal = app.library.personalProfile.name
      try await ctx.waitUntil("a toast says it's off in \(personal)", timeout: 5) {
        app.toasts.visibleToasts.contains { $0.id == toastID && $0.title == "\(probe.name) is off in \(personal)" }
      }
      ctx.expect(extensions.popup == nil, "no popup opens")
    }

    s.test("profiles: Settings › Profiles lists each extension and where it's on, and counts each profile's; a pick there turns it on or off in that profile, and the Extensions panel follows",
           timeout: 120, requires: shell) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let extensions = try ctx.unwrap(app.commandSystem?.extensions, "extensions system")
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      let model = extensions.model
      let probe = try await ctx.probeExtension()
      try await ctx.waitUntil("Dew lists the probe", timeout: 10) { model.info(probe.id) != nil }
      let savedSettings = model.settings, savedStates = model.profileStates
      let panel = app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      let work = app.actions.createProfile(name: "E2E Settings Work \(Int.random(in: 1000...9999))")
      ctx.onCleanup {
        env.modals.dismiss()
        extensions.managerProfileID = nil
        panel.showing = wasShowing
        panel.sideViewType = wasType
        model.replaceSettings(savedSettings, states: savedStates)
        await model.syncChromeEnabledState()
        if app.library.profile(withID: work.id) != nil { app.actions.deleteProfile(work.id) }
      }
      let personal = BrowserProfile.personalID
      model.setOn(probe.id, true, inProfiles: [personal])
      model.setOn(probe.id, false, inProfiles: [work.id])
      // The panel on Personal, under Settings.
      extensions.managerProfileID = personal
      panel.sideViewType = .extensions
      panel.showing = true
      @MainActor func inPanel(_ section: String) -> Bool {
        guard let tile = E2EViewFrames.frame("extension.tile.\(probe.id)", in: w),
              let zone = E2EViewFrames.frame("extension.section.\(section)", in: w) else { return false }
        return zone.contains(NSPoint(x: tile.midX, y: tile.midY))
      }
      try await ctx.waitUntil("the panel has the probe on in Personal", timeout: 5) { inPanel("on") }
      // The panel's profile row: the profile's badge and "<name> profile ⌄", the badge on the sections' edge (its
      // padding out past it); its section just "On".
      @MainActor func panelProfile() -> HeaderWordButton? {
        E2EViewFrames.tagged("extensions.profile", in: w)?.view.superview as? HeaderWordButton
      }
      let personalName = app.library.personalProfile.name
      try await ctx.waitUntil("the panel says \(personalName) profile", timeout: 5) { panelProfile()?.title == "\(personalName) profile" }
      let tilesEdge = model.installed.compactMap { E2EViewFrames.frame("extension.tile.\($0.id)", in: w)?.minX }.min()
      if let button = panelProfile(), let tilesEdge, let frame = E2EViewFrames.frame("extensions.profile", in: w) {
        ctx.expect(button.profile?.id == personal, "its badge is Personal's")
        ctx.expect(abs(frame.minX + 7 - tilesEdge) < 0.5, "its badge on the tiles' left edge", "button \(frame.minX), tiles \(tilesEdge)")
      } else {
        ctx.expect(false, "the panel's profile row and its tiles")
      }
      ctx.expectEqual(ExtensionsManager.ProfileRow.title("Client profile"), "Client profile", "no second \"profile\"")
      ctx.expect(E2EViewFrames.frame("extension.sectionTitle.On", in: w) != nil, "its section says On")

      env.modals.present(.accountPreferences(.profiles))
      let pickerID = "extensionProfilesPicker.\(probe.id)"
      // An anchor's view is the probe placed inside the control it tags.
      @MainActor func tagged(_ id: String) -> NSView? { E2EViewFrames.tagged(id, in: w).map { $0.view.superview ?? $0.view } }
      @MainActor func shown() -> String? { (tagged(pickerID) as? WorkspaceSettings.ProfileButton)?.accessibilityLabel() }
      try await ctx.waitUntil("Settings › Profiles lists the probe, on in Personal", timeout: 5) {
        E2EViewFrames.frame("preferences.profiles.extension.\(probe.name)", in: w) != nil && shown() == app.library.personalProfile.name
      }
      // The default password manager and ad blocker are on everywhere: no picker.
      for id in [model.settings.defaultPasswordManager, model.settings.defaultAdBlocker] where model.info(id) != nil {
        ctx.expect(E2EViewFrames.frame("extensionProfilesPicker.\(id)", in: w) == nil, "\(model.info(id)?.name ?? id): no picker")
      }
      @MainActor func menu() async throws -> [DewMenuEntry] {
        let picker = try await ctx.visibleControl(pickerID, in: w, "the probe's profiles")
        return try ctx.unwrap(DewBackgroundMenus.items(at: NSPoint(x: picker.midX, y: picker.midY), in: w), "its menu")
      }
      @MainActor func pick(_ title: String) async throws {
        try ctx.unwrap(try await menu().first { $0.title == title }, "\(title) in its menu").pick()
      }
      let titles = try await menu()
      ctx.expectEqual(titles.map(\.title), ["All profiles"] + app.library.profiles.map(\.name), "All profiles, then each profile")
      ctx.expectEqual(titles.map(\.checked), [false] + app.library.profiles.map(\.isPersonal), "Personal ticked")
      _ = ctx.capture(w, "preferences-profiles-extensions")

      // Personal unticked: off everywhere, and the panel moves it to Off.
      try await pick(app.library.personalProfile.name)
      try await ctx.waitUntil("Off, in Settings and in the panel", timeout: 5) { shown() == "Off" && inPanel("off") }
      ctx.expect(!model.isOn(probe.id, inProfile: personal), "off in Personal")
      // All profiles: on in each, and back in the panel's On.
      try await pick("All profiles")
      try await ctx.waitUntil("All profiles, and On in the panel", timeout: 5) { shown() == "All profiles" && inPanel("on") }
      ctx.expect(model.isOn(probe.id, inProfile: work.id), "on in \(work.name) too")
      // Picked again while it's on everywhere: nothing changes.
      try await pick("All profiles")
      ctx.expect(model.isOn(probe.id, inProfile: personal) && model.isOn(probe.id, inProfile: work.id), "still on in both")
      // Work unticked: Personal only, the panel (on Personal) keeps it on; the panel on Work has it off.
      try await pick(work.name)
      try await ctx.waitUntil("Personal only", timeout: 5) { shown() == app.library.personalProfile.name }
      ctx.expect(inPanel("on"), "still On in the panel on Personal")
      extensions.managerProfileID = work.id
      try await ctx.waitUntil("Off in the panel on \(work.name)", timeout: 5) { inPanel("off") }
      ctx.expect(panelProfile()?.title == "\(work.name) profile" && panelProfile()?.profile?.id == work.id,
                 "the panel says \(work.name) profile, with its badge", panelProfile()?.title)

      // Each profile's row counts its extensions.
      let count = model.installed.filter { model.isOn($0.id, inProfile: work.id) }.count
      let rowText = tagged("preferences.profiles.row.\(work.name)").map(Self.allText) ?? []
      let counted = count == 0 ? "No extensions" : "\(count) \(count == 1 ? "extension" : "extensions")"
      ctx.expect(rowText.contains { $0.hasSuffix(counted) }, "\(work.name)'s row counts \(count)",
                 "\(rowText)")

      // With Personal alone: no list.
      app.actions.deleteProfile(work.id)
      try await ctx.waitUntil("one profile: no Extensions list", timeout: 5) { E2EViewFrames.frame(pickerID, in: w) == nil }
    }
  }

  /// Every label's words under `view`.
  @MainActor static func allText(_ view: NSView) -> [String] {
    ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(allText)
  }
}
