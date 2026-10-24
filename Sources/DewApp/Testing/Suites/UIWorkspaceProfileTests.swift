import AppKit
import CryptoKit
import DewCore

/// Workspace profiles: changing a workspace's profile or Incognito moves the
/// shown page to the new profile at once — a new browser in the new cookie jar, embedded in the pane; workspaces on one
/// profile share its cookies (`BrowserProfile`); a profile's sites open in it.
extension UISuites {
  /// An isolated profile's folder in the engine's data (`SafeProfileDirName`: "Isolated-" and 12 bytes of its id's SHA-256).
  @MainActor static func profileFolder(_ id: UUID) -> URL? {
    guard let root = (NSApp.delegate as? AppDelegate)?.options.resolvedUserDataDirectory else { return nil }
    let digest = SHA256.hash(data: Data(id.uuidString.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    return root.appendingPathComponent("Chromium/Isolated-\(digest)", isDirectory: true)
  }

  func addWorkspaceProfileTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .foreground, .fixtures, .realEngine]

    s.test("workspace settings: Separate Profiles / Incognito move the shown page to the new profile (own cookies, shown in the pane)",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let page = try await ctx.workspace(d, "Profiles", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let ws = try ctx.unwrap(UUID(uuidString: page.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      let tab = try ctx.unwrap(UUID(uuidString: page["a"]).flatMap { app.library.tab(withID: $0) }, "tab")
      let host = tab.url?.host() ?? "127.0.0.1"
      ctx.onCleanup {
        app.actions.editWorkspace(ws, ownProfile: false, isPrivate: false, userInitiated: false)
        // Separate Profiles off keeps the profile it made (with its logins): gone here, not listed in later tests.
        app.actions.deleteProfile(ws.id)
        await app.engine.deleteProfileData(.isolated(id: ws.id.uuidString))
        await app.engine.deleteWebsiteData(sites: [host], profile: .shared)
      }
      try await ctx.clickRow(d, w, page["a"])
      try await ctx.waitUntil("the fixture page loaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }
      let first = try ctx.unwrap(app.runtime.browser(for: tab), "page browser")
      ctx.expectEqual(first.profile, .shared, "a new workspace uses the shared profile")
      let cookie = "e2eprof\(Int.random(in: 1000...9999))"
      _ = try await first.evaluateJavaScript("document.cookie = '\(cookie)=1; path=/'; true")

      /// Waits for the page's new browser in `expected`, embedded in the main window's pane and loaded.
      @MainActor func moved(from old: any BrowserHandle, to expected: ProfileKind, _ label: String) async throws -> (any BrowserHandle, String) {
        try await ctx.waitUntil("\(label): a new browser in \(expected)", timeout: 5) {
          guard let b = app.runtime.browser(for: tab) else { return false }
          return b !== old && b.profile == expected
        }
        let b = try ctx.unwrap(app.runtime.browser(for: tab), "new browser")
        try await ctx.waitUntil("\(label): the pane shows the new browser", timeout: 5) { b.view.window === w && b.view.superview != nil }
        try await ctx.waitUntil("\(label): the page loaded again", timeout: 10) { tab.liveState.loadState == .loaded(nil) }
        _ = ctx.capture(w, "profiles-\(label)")
        let cookies = try await b.evaluateJavaScript("document.cookie") ?? ""
        ctx.log("\(label): profile=\(b.profile) url=\(b.state.url?.absoluteString ?? "nil") cookies=\(cookies)")
        return (b, cookies)
      }

      app.actions.editWorkspace(ws, ownProfile: true, userInitiated: false)
      let (separate, c1) = try await moved(from: first, to: .isolated(id: ws.id.uuidString), "separate-on")
      ctx.expect(!c1.contains(cookie), "Separate Profiles: the page has the workspace's own cookies", c1)
      ctx.expectEqual(separate.state.url?.path, "/nav/a.html", "same page reloaded")

      app.actions.editWorkspace(ws, ownProfile: false, userInitiated: false)
      let (shared, c2) = try await moved(from: separate, to: .shared, "separate-off")
      ctx.expect(c2.contains(cookie), "Separate Profiles off: back to the shared cookies", c2)

      app.actions.editWorkspace(ws, isPrivate: true, userInitiated: false)
      let (priv, c3) = try await moved(from: shared, to: .incognito(id: tab.id.uuidString), "incognito-on")
      ctx.expect(!c3.contains(cookie), "Incognito: the page has cookies of its own", c3)

      // Incognito off with Separate Profiles on (SigmaOS import, older callers): the workspace's own profile.
      app.actions.editWorkspace(ws, ownProfile: true, isPrivate: false, userInitiated: false)
      _ = try await moved(from: priv, to: .isolated(id: ws.id.uuidString), "incognito-off")
    }

    s.test("profiles: two workspaces on one profile share its cookies, another profile has its own, Preferences › Profiles lists them and New Profile takes a typed name, deleting one signs its workspaces out",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let tag = Int.random(in: 1000...9999)
      let team = app.actions.createProfile(name: "E2E Team \(tag)")
      let other = app.actions.createProfile(name: "E2E Other \(tag)")
      let cookie = "e2eteam\(tag)"
      ctx.onCleanup {
        env.modals.dismiss()
        app.actions.deleteProfile(team.id)
        app.actions.deleteProfile(other.id)
      }

      /// A workspace on `profile` with the fixture page shown and loaded; its browser.
      @MainActor func open(_ title: String, on profile: BrowserProfile) async throws -> (Workspace, BrowserTab, any BrowserHandle) {
        let page = try await ctx.workspace(d, title, tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: page.ws) }
        let ws = try ctx.unwrap(UUID(uuidString: page.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
        let tab = try ctx.unwrap(UUID(uuidString: page["a"]).flatMap { app.library.tab(withID: $0) }, "tab")
        // Shown first, then moved: the page goes to the profile at once (a click after the move could miss its row, as the
        // sidebar loses the shared applets above it).
        try await ctx.clickRow(d, w, page["a"])
        app.actions.setProfile(profile.id, for: ws)
        let started = Date()
        do {
          try await ctx.waitUntil("\(title): a browser in its profile, loaded", timeout: 10) {
            app.runtime.browser(for: tab)?.profile == profile.engineProfile && tab.liveState.loadState == .loaded(nil)
          }
        } catch {
          let browser = app.runtime.browser(for: tab)
          ctx.log("\(title): browser \(browser == nil ? "none" : browser?.profile == profile.engineProfile ? "in the profile" : "in another profile"), on the profile \(ws.profileID == profile.id), current \(app.currentWorkspace === ws), shown \(tab.isPrimary), loading \(tab.liveState.loadState.isLoading)")
          throw error
        }
        ctx.log("\(title): in its profile and loaded after \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        return (ws, tab, try ctx.unwrap(app.runtime.browser(for: tab), "browser"))
      }

      let (first, _, a) = try await open("Team A", on: team)
      _ = try await a.evaluateJavaScript("document.cookie = '\(cookie)=1; path=/'; true")
      let (second, secondTab, b) = try await open("Team B", on: team)
      let shared = try await b.evaluateJavaScript("document.cookie") ?? ""
      ctx.expect(shared.contains(cookie), "the second workspace on the profile is signed in too", shared)

      app.actions.setProfile(other.id, for: second)
      try await ctx.waitUntil("moved to the other profile", timeout: 10) {
        app.runtime.browser(for: secondTab).map { $0 !== b && $0.profile == other.engineProfile } == true
          && secondTab.liveState.loadState == .loaded(nil)
      }
      let apart = try await ctx.unwrap(app.runtime.browser(for: secondTab), "moved browser").evaluateJavaScript("document.cookie") ?? ""
      ctx.expect(!apart.contains(cookie), "another profile has its own cookies", apart)

      env.modals.present(.accountPreferences(.profiles))
      try await ctx.waitUntil("Preferences › Profiles shows both profiles and the workspaces", timeout: 3) {
        E2EViewFrames.frame("preferences.profiles.row.\(team.name)", in: w) != nil
          && E2EViewFrames.frame("preferences.profiles.row.\(other.name)", in: w) != nil
          && E2EViewFrames.frame("preferences.profiles.new", in: w) != nil
          && E2EViewFrames.frame("profilePicker.\(first.id.uuidString)", in: w) != nil
      }
      _ = ctx.capture(w, "preferences-profiles")

      // A real click on New Profile makes one with its name field focused; the typed name and Return name it.
      let before = Set(app.library.profiles.map(\.id))
      let newButton = try await ctx.visibleControl("preferences.profiles.new", in: w, "New Profile")
      await E2EInput.click(at: NSPoint(x: newButton.midX, y: newButton.midY), in: w)
      try await ctx.waitUntil("New Profile made a profile and focused its name", timeout: 3) {
        app.library.profiles.count == before.count + 1 && w.firstResponder is NSTextView
      }
      let made = try ctx.unwrap(app.library.profiles.first { !before.contains($0.id) }, "the new profile")
      ctx.onCleanup { app.actions.deleteProfile(made.id) }
      ctx.expectEqual(made.name, "New Profile", "named New Profile until it's typed")
      let typed = "E2E Typed \(tag)"
      await E2EInput.press("a", modifiers: .command, in: w)
      await E2EInput.type(typed, in: w)
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("Return named it", timeout: 3) {
        app.library.profile(withID: made.id)?.name == typed && E2EViewFrames.frame("preferences.profiles.row.\(typed)", in: w) != nil
      }
      _ = ctx.capture(w, "preferences-profiles-named")
      env.modals.dismiss()

      app.actions.deleteProfile(team.id)
      ctx.expect(first.profileID == nil, "its workspace went to the default profile (Personal)")
      ctx.expect(app.library.profile(withID: team.id) == nil, "the profile is gone")
      // Its folder (site storage too) goes at the next launch: Chromium holds it open until then.
      let folder = try ctx.unwrap(Self.profileFolder(team.id), "the profile's folder")
      try await ctx.waitUntil("the deleted profile's folder is listed for removal at the next launch", timeout: 5) {
        let list = folder.deletingLastPathComponent().appendingPathComponent("Deleted Profiles.plist")
        return (NSArray(contentsOf: list) as? [String])?.contains(folder.lastPathComponent) == true
      }
    }

    s.test("profiles: a site typed in Preferences › Profiles always opens in its profile, from another app's link (also after a redirect) and from the command bar",
           requires: shell.union([.commandDriver])) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let commands = try ctx.unwrap(E2EDrivers.commands, "command driver")
      let tag = Int.random(in: 1000...9999)
      let profile = app.actions.createProfile(name: "E2E Sites \(tag)")
      ctx.onCleanup {
        env.modals.dismiss()
        for ws in app.library.workspaces(onProfile: profile.id) { await d.e2eDeleteWorkspace(id: ws.id.uuidString) }
        app.actions.deleteProfile(profile.id)
      }
      let here = try await ctx.workspace(d, "Sites here", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: here.ws) }
      let hereWS = try ctx.unwrap(UUID(uuidString: here.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      try await ctx.clickRow(d, w, here["a"])

      // Preferences › Profiles: a click selects the profile; a site typed in its field and Return make it the profile's.
      env.modals.present(.accountPreferences(.profiles))
      let row = try await ctx.visibleControl("preferences.profiles.row.\(profile.name)", in: w, "the profile's row")
      await E2EInput.click(at: NSPoint(x: row.maxX - 70, y: row.midY), in: w)
      try await ctx.waitUntil("the click selected it", timeout: 3) { E2EViewFrames.frame("preferences.profiles.sites.\(profile.name)", in: w) != nil }
      // The profile's site: the fixtures under another name, so a page at their own address has no rule.
      let site = "localhost"
      @MainActor func onSite(_ path: String, _ query: [String: String]) throws -> URL {
        var parts = try ctx.unwrap(URLComponents(url: try ctx.fixture(path, query), resolvingAgainstBaseURL: false), "fixture URL")
        parts.host = site
        return try ctx.unwrap(parts.url, "the page at the site")
      }
      let field = try await ctx.visibleControl("preferences.profiles.sites.field", in: w, "the sites field")
      await E2EInput.click(at: NSPoint(x: field.midX, y: field.midY), in: w)
      try await ctx.waitUntil("typing goes to the sites field", timeout: 2) { w.firstResponder is NSTextView }
      await E2EInput.type(site, in: w)
      await E2EInput.press(.returnKey, in: w)
      try await ctx.waitUntil("the site is the profile's, shown as a chip", timeout: 3) {
        app.library.profile(withID: profile.id)?.sites == [site] && E2EViewFrames.frame("preferences.profiles.site.\(site)", in: w) != nil
      }
      _ = ctx.capture(w, "preferences-profiles-sites")
      env.modals.dismiss()

      // A link from another app: in a workspace on the profile (a new one, named after it: it had none), in its cookies.
      let external = try onSite("/nav/b.html", ["via": "app-\(tag)"])
      delegate.open(external)
      try await ctx.waitUntil("the link's page is in a workspace on the profile", timeout: 5) {
        app.library.workspaces.flatMap(\.tabs).first { $0.url == external }?.workspace?.profileID == profile.id
      }
      let linked = try ctx.unwrap(app.library.workspaces.flatMap(\.tabs).first { $0.url == external }, "the link's page")
      if let mini = d.e2eMiniWindow(tabID: linked.id.uuidString) { ctx.env.registerOwnWindow(mini) }
      let made = try ctx.unwrap(linked.workspace, "its workspace")
      ctx.expectEqual(made.title, profile.name, "named after the profile")
      try await ctx.waitUntil("the link loaded in the profile", timeout: 10) {
        app.runtime.browser(for: linked)?.profile == profile.engineProfile && linked.liveState.loadState == .loaded(nil)
      }
      app.actions.removeTab(linked, canUndo: false)

      // A link from another app to a page without a rule that redirects to the site: moved to the profile's workspace once
      // redirected, and opened again in its cookies.
      let redirected = try onSite("/nav/a.html", ["via": "redirect-\(tag)"])
      delegate.open(try ctx.fixture("/redirect", ["to": redirected.absoluteString]))
      try await ctx.waitUntil("the redirected link's page is in the profile's workspace, in its cookies", timeout: 10) {
        guard let page = made.tabs.first(where: { $0.url == redirected }) else { return false }
        return app.runtime.browser(for: page)?.profile == profile.engineProfile && page.liveState.loadState == .loaded(nil)
      }
      if let page = made.tabs.first(where: { $0.url == redirected }) {
        if let mini = d.e2eMiniWindow(tabID: page.id.uuidString) { ctx.env.registerOwnWindow(mini) }
        app.actions.removeTab(page, canUndo: false)
      }

      // A page typed in the command bar in a workspace on Personal: in the profile's workspace, shown there.
      app.actions.goToWorkspace(hereWS)
      try await ctx.env.ensureForeground(w)
      await E2EInput.press("t", modifiers: .command, in: w)
      try await ctx.waitUntil("⌘T opens the command bar, its field takes typing", timeout: 3) {
        commands.e2eIsCommandBarOpen && NSApp.keyWindow?.firstResponder is NSTextView
      }
      let typed = try onSite("/nav/c.html", ["via": "typed-\(tag)"])
      await E2EInput.type(typed.absoluteString, in: w)
      // Typed as the bar appeared, the first key can be lost ("ttp://…"): once more, over it.
      if (try? await ctx.waitUntil("the address typed", timeout: 2) { commands.e2eCommandBarText == typed.absoluteString }) == nil {
        ctx.log("retyped the address (the bar had \(commands.e2eCommandBarText.count) of \(typed.absoluteString.count) characters)")
        await E2EInput.press("a", modifiers: .command, in: w)
        await E2EInput.type(typed.absoluteString, in: w)
      }
      // Return once the top result is the typed address (on a real profile, a large history updates the results later).
      do {
        try await ctx.waitUntil("the typed address is the top result", timeout: 5) {
          commands.e2eCommandBarText == typed.absoluteString
            && commands.e2eCommandBarResults().first.map { "\($0.title) \($0.subtitle ?? "")".contains("typed-\(tag)") } == true
        }
      } catch {
        ctx.log("command bar text: \(commands.e2eCommandBarText) (typed \(typed.absoluteString))")
        for row in commands.e2eCommandBarResults().prefix(3) { ctx.log("result: \(row.kind) | \(row.title) | \(row.subtitle ?? "-")") }
        throw error
      }
      await E2EInput.press(.returnKey, in: w)
      do {
        try await ctx.waitUntil("the typed page opened in the profile's workspace, shown", timeout: 5) {
          app.currentWorkspace === made && made.tabs.contains { $0.url == typed }
        }
      } catch {
        let holder = app.library.workspaces.first { $0.tabs.contains { $0.url == typed } }
        ctx.log("typed page in \(holder == nil ? "no workspace" : holder === made ? "the profile's" : holder === hereWS ? "the one typed in" : "another"); current is \(app.currentWorkspace === made ? "the profile's" : app.currentWorkspace === hereWS ? "the one typed in" : "another"); command bar open \(commands.e2eIsCommandBarOpen); new pages here \(hereWS.tabs.filter(\.isNewPage).count)")
        for (name, ws) in [("here", hereWS), ("profile's", made)] {
          for (i, t) in ws.tabs.enumerated() {
            ctx.log("\(name) page \(i): new \(t.isNewPage), at the site \(t.url?.host() == site), same path \(t.url?.path == typed.path), same query \(t.url?.query == typed.query), shown \(t.isPrimary)")
          }
        }
        throw error
      }
      let page = try ctx.unwrap(made.tabs.first { $0.url == typed }, "the typed page")
      try await ctx.waitUntil("the typed page loaded in the profile", timeout: 10) {
        app.runtime.browser(for: page)?.profile == profile.engineProfile && page.liveState.loadState == .loaded(nil)
      }
      ctx.expect(!hereWS.tabs.contains { $0.url == typed }, "not in the workspace it was typed in")
      _ = ctx.capture(w, "profiles-site-typed")
    }

    s.test("profiles: on a private copy of a real profile, every workspace's profile and applet set is listed, the profiles from Separate Profiles kept their logins, pages load in their profile, and the session goes up with its profiles",
           timeout: 240, requires: shell) { ctx in
      guard E2EPrivacy.enabled else { try ctx.skip("only on a private copy of a real profile (scripts/run-e2e.sh --profile)") }
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let library = app.library
      let all = library.workspaces + library.archivedWorkspaces.filter { !library.workspaces.contains($0) }
      let others = library.profiles.filter { !$0.isPersonal }
      ctx.log("profiles: \(library.profiles.count), \(others.count) besides Personal; workspaces: \(all.count), \(all.filter { $0.profileID != nil }.count) on those")
      ctx.expectEqual(all.filter { library.profile(withID: $0.profileID) == nil }.count, 0, "every workspace's profile is listed")
      let orphanSets = library.appletSets.keys.filter { $0 != .shared && library.profile(withID: $0.profileID) == nil }
      ctx.expectEqual(orphanSets.count, 0, "every applet set is the shared one or a listed profile's")
      ctx.log("applets: \(library.allApplets.count) in \(library.appletSets.count) sets")
      // Logins: each profile with workspaces is the Chromium profile they had (SigmaOS's Separate Profiles filled its folder), so
      // its cookie store is there. On disk only: this test app can't read the copy's cookies (encrypted with the real
      // app's Keychain key).
      for (i, profile) in others.enumerated() {
        let workspaces = library.workspaces(onProfile: profile.id).count
        let store = try ctx.unwrap(Self.profileFolder(profile.id), "the profile's folder").appendingPathComponent("Cookies")
        let size = (try? FileManager.default.attributesOfItem(atPath: store.path)[.size] as? Int) ?? 0
        ctx.log("profile \(i + 1): \(workspaces) workspaces, \(library.applets(in: .profile(profile.id)).count) applets, cookie store \(size) bytes")
        ctx.expect(workspaces == 0 || size > 0, "a profile's workspaces find its cookie store", "profile \(i + 1)")
      }

      env.modals.present(.accountPreferences(.profiles))
      ctx.onCleanup { env.modals.dismiss() }
      // Not Quick or Agents: Dew's own, on Personal for good.
      let assignable = library.workspaces.filter { !$0.isPrivate && !$0.isSpecial }
      ctx.expect(!assignable.contains(where: \.isQuick), "Quick has no profile picker")
      try await ctx.waitUntil("Preferences › Profiles lists every profile and every workspace's picker", timeout: 5) {
        library.profiles.allSatisfy { E2EViewFrames.frame("preferences.profiles.row.\($0.name)", in: w) != nil }
          && assignable.allSatisfy { E2EViewFrames.frame("profilePicker.\($0.id.uuidString)", in: w) != nil }
      }
      env.modals.dismiss()

      // Up to three workspaces on a profile besides Personal: their shown page opens in that profile.
      let onProfiles = library.workspaces.filter { ws in
        ws.profileID != nil && !ws.isPrivate && ["http", "https"].contains(ws.primaryTab?.url?.scheme ?? "")
      }
      for ws in onProfiles.prefix(3) {
        let tab = try ctx.unwrap(ws.primaryTab, "its shown page")
        app.actions.goToWorkspace(ws)
        try await ctx.waitUntil("a workspace on a profile shows its page in that profile", timeout: 15) {
          app.runtime.browser(for: tab).map { $0.profile == ws.persistentProfile } == true
        }
      }
    }
  }
}
