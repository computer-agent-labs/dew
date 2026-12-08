#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import CryptoKit
import DewCore

/// Workspace profiles: changing a workspace's profile or Incognito moves the
/// shown page to the new profile at once — a new browser in the new cookie jar, embedded in the pane; workspaces on one
/// profile share its cookies (`BrowserProfile`); a profile's sites open in it.
extension UISuites {
  /// An isolated profile's folder in the engine's data (`SafeProfileDirName`: "Isolated-" and 12 bytes of its id's SHA-256).
  @MainActor static func profileFolder(_ id: UUID) -> URL? {
    guard let root = (NSApp.delegate as? AppDelegate)?.options.dataDirectory else { return nil }
    let digest = SHA256.hash(data: Data(id.uuidString.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    return root.appendingPathComponent("Chromium/Isolated-\(digest)", isDirectory: true)
  }

  func addWorkspaceProfileTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]

    s.test("workspace settings: a profile of its own / Incognito move the shown page to the new profile (own cookies, shown in the pane)",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let page = try await ctx.workspace(d, "Profiles", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let ws = try ctx.unwrap(UUID(uuidString: page.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      let tab = try ctx.unwrap(UUID(uuidString: page["a"]).flatMap { app.library.tab(withID: $0) }, "tab")
      let host = tab.url?.host() ?? "127.0.0.1"
      ctx.onCleanup {
        app.actions.editWorkspace(ws, ownProfile: false, isPrivate: false, userInitiated: false)
        // Its own profile off keeps the profile it made (with its logins): gone here, not listed in later tests.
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
      ctx.expect(!c1.contains(cookie), "its own profile: the page has the workspace's own cookies", c1)
      ctx.expectEqual(separate.state.url?.path, "/nav/a.html", "same page reloaded")

      app.actions.editWorkspace(ws, ownProfile: false, userInitiated: false)
      let (shared, c2) = try await moved(from: separate, to: .shared, "separate-off")
      ctx.expect(c2.contains(cookie), "its own profile off: back to the shared cookies", c2)

      app.actions.editWorkspace(ws, isPrivate: true, userInitiated: false)
      let (priv, c3) = try await moved(from: shared, to: .incognito(id: tab.id.uuidString), "incognito-on")
      ctx.expect(!c3.contains(cookie), "Incognito: the page has cookies of its own", c3)

      // Incognito off with its own profile on (SigmaOS import, older callers): the workspace's own profile.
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
        // sidebar loses the shared favorites above it).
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

      // Esc while a just-made profile's name is typed takes that profile away again, and Settings stays.
      let beforeEsc = Set(app.library.profiles.map(\.id))
      let newAgain = try await ctx.visibleControl("preferences.profiles.new", in: w, "New Profile")
      await E2EInput.click(at: NSPoint(x: newAgain.midX, y: newAgain.midY), in: w)
      try await ctx.waitUntil("New Profile made another and focused its name", timeout: 3) {
        app.library.profiles.count == beforeEsc.count + 1 && w.firstResponder is NSTextView
      }
      let dropped = try ctx.unwrap(app.library.profiles.first { !beforeEsc.contains($0.id) }, "the second new profile")
      ctx.onCleanup { if app.library.profile(withID: dropped.id) != nil { app.actions.deleteProfile(dropped.id) } }
      if ctx.canUseRealInput(w) { await E2EInput.press(.escape, in: w) } else { env.modals.clickOut(keyboardShortcut: true) }
      try await ctx.waitUntil("Esc took the new profile away; Settings stays on Profiles", timeout: 3) {
        app.library.profile(withID: dropped.id) == nil && env.modals.modal == .accountPreferences(.profiles)
      }

      // One made the default while its name is still typed is in use: Esc keeps it (deleting it asks first).
      let editingName = {
        ((w.firstResponder as? NSTextView)?.delegate as? NSTextField)?.accessibilityIdentifier() == "preferences.profiles.name"
      }
      let defaultBefore = app.library.defaultProfileID
      let beforeKept = Set(app.library.profiles.map(\.id))
      let newThird = try await ctx.visibleControl("preferences.profiles.new", in: w, "New Profile")
      await E2EInput.click(at: NSPoint(x: newThird.midX, y: newThird.midY), in: w)
      try await ctx.waitUntil("New Profile made a third and focused its name", timeout: 3) {
        app.library.profiles.count == beforeKept.count + 1 && editingName()
      }
      let kept = try ctx.unwrap(app.library.profiles.first { !beforeKept.contains($0.id) }, "the third new profile")
      ctx.onCleanup {
        app.actions.setDefaultProfile(defaultBefore)
        app.actions.deleteProfile(kept.id)
      }
      app.actions.setDefaultProfile(kept.id)
      try await ctx.waitUntil("it's the default and its name is still being typed", timeout: 3) {
        app.library.defaultProfileID == kept.id && editingName()
      }
      if ctx.canUseRealInput(w) { await E2EInput.press(.escape, in: w) } else { env.modals.clickOut(keyboardShortcut: true) }
      try await ctx.waitUntil("Esc ended the typing; the profile in use stays, Settings too", timeout: 3) {
        !editingName() && env.modals.modal == .accountPreferences(.profiles)
      }
      ctx.expect(app.library.profile(withID: kept.id) != nil, "the default profile wasn't deleted by Esc")
      app.actions.setDefaultProfile(defaultBefore)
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

    s.test("per-page profiles (labs): the page menu's Profile puts one page in another profile with its own cookies and its name in the top bar (no mark on its row), the rest of the workspace stays, and the switch off brings it back",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tag = Int.random(in: 1000...9999)
      let work = app.actions.createProfile(name: "E2E Page \(tag)")
      let wasOn = app.preferences.perPageProfiles
      let page = try await ctx.workspace(d, "Page profiles", tree: [("a", []), ("b", [])],
                                         urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html")])
      let tab = try ctx.unwrap(UUID(uuidString: page["a"]).flatMap { app.library.tab(withID: $0) }, "tab a")
      let other = try ctx.unwrap(UUID(uuidString: page["b"]).flatMap { app.library.tab(withID: $0) }, "tab b")
      let host = tab.url?.host() ?? "127.0.0.1"
      ctx.onCleanup {
        app.preferences.perPageProfiles = wasOn
        await d.e2eDeleteWorkspace(id: page.ws)
        app.actions.deleteProfile(work.id)
        await app.engine.deleteWebsiteData(sites: [host], profile: .shared)
      }
      /// A view of the window by its accessibility id, shown (the row and the top bar's tag aren't registered controls).
      @MainActor func view(_ id: String) -> NSView? {
        func find(_ v: NSView) -> NSView? {
          if v.accessibilityIdentifier() == id, !v.isHiddenOrHasHiddenAncestor { return v }
          for sub in v.subviews { if let hit = find(sub) { return hit } }
          return nil
        }
        return w.contentView.flatMap(find)
      }
      /// The page's row draws a colour edge for its profile (a layer of the row's): it shouldn't, the top bar's tag says it.
      @MainActor func edge(_ page: BrowserTab) -> Bool {
        view("tabRow.\(page.id.uuidString)")?.layer?.sublayers?.contains { $0.name == "pageProfileEdge" && !$0.isHidden } == true
      }
      /// The top bar's tag on the shown page, its VoiceOver label.
      @MainActor func topBarTag() -> String? { view("topbar.pageProfileTag")?.accessibilityLabel() }
      @MainActor func profileMenu() async throws -> NSMenu {
        let row = try ctx.unwrap(await ctx.rowFrame(d, page["a"]), "row frame")
        let menu = try ctx.unwrap(UISuites.contextMenu(at: NSPoint(x: row.midX, y: row.midY), in: w), "the page's menu")
        return try ctx.unwrap(menu.items.first { $0.title == "Profile" }?.submenu, "a Profile submenu in \(menu.items.map(\.title))")
      }

      app.preferences.perPageProfiles = false
      try await ctx.clickRow(d, w, page["b"])
      try await ctx.clickRow(d, w, page["a"])
      try await ctx.waitUntil("the fixture page loaded", timeout: 10) { tab.liveState.loadState == .loaded(nil) }
      let first = try ctx.unwrap(app.runtime.browser(for: tab), "page browser")
      let cookie = "e2epage\(tag)"
      _ = try await first.evaluateJavaScript("document.cookie = '\(cookie)=1; path=/'; true")
      let row = try ctx.unwrap(await ctx.rowFrame(d, page["a"]), "row frame")
      let offMenu = try ctx.unwrap(UISuites.contextMenu(at: NSPoint(x: row.midX, y: row.midY), in: w), "the page's menu")
      ctx.expect(!offMenu.items.contains { $0.title == "Profile" }, "switch off: no Profile item", "\(offMenu.items.map(\.title))")

      app.preferences.perPageProfiles = true
      let menu = try await profileMenu()
      let titles = menu.items.map(\.title)
      ctx.log("Profile menu: \(titles)")
      ctx.expect(titles.contains("\(app.library.personalProfile.name) (default)"), "the workspace's own marked", "\(titles)")
      ctx.expect(titles.contains("New Profile") && titles.contains("Manage Profiles"), "New Profile and Manage Profiles", "\(titles)")
      ctx.expectEqual(menu.items.first { $0.title.hasSuffix("(default)") }?.state, .on, "the page follows its workspace: checked")
      let pick = try ctx.unwrap(menu.items.firstIndex { $0.title == work.name }, "the new profile's item")
      menu.performActionForItem(at: pick)
      ctx.expectEqual(tab.profileID, work.id, "the page is set to it")
      ctx.expect(other.profileID == nil, "the other page still follows its workspace")
      try await ctx.waitUntil("a new browser in the page's profile, shown and loaded", timeout: 10) {
        guard let b = app.runtime.browser(for: tab) else { return false }
        return b !== first && b.profile == work.engineProfile && b.view.window === w && tab.liveState.loadState == .loaded(nil)
      }
      let moved = try ctx.unwrap(app.runtime.browser(for: tab), "moved browser")
      let apart = try await moved.evaluateJavaScript("document.cookie") ?? ""
      ctx.expect(!apart.contains(cookie), "the page's own profile has its own cookies", apart)
      ctx.expectEqual(moved.state.url?.path, "/nav/a.html", "same page reloaded")
      try await ctx.waitUntil("the top bar shows the profile's name", timeout: 3) { topBarTag() != nil }
      ctx.expectEqual(topBarTag(), "Page profile: \(work.name)", "the top bar's tag names it")
      ctx.expect(!edge(tab), "the row draws no colour edge (the top bar's tag shows the profile)")
      let rowLabel = view("tabRow.\(tab.id.uuidString)")?.accessibilityLabel() ?? "no row"
      ctx.expect(rowLabel.hasSuffix("in \(work.name)"), "the row says it to VoiceOver", rowLabel)
      let choices = TabRowMenu.profileChoices(for: tab, app: app).map(\.title)
      ctx.expect(choices.contains(work.name) && choices.contains("\(app.library.personalProfile.name) (default)"),
                 "the tag's click lists the Profile choices", "\(choices)")
      ctx.expectEqual(try await profileMenu().items.first { $0.title == work.name }?.state, .on, "checked in the menu now")
      _ = ctx.capture(w, "page-profile-edge")

      app.preferences.perPageProfiles = false
      try await ctx.waitUntil("switch off: back in the workspace's profile", timeout: 10) {
        guard let b = app.runtime.browser(for: tab) else { return false }
        return b !== moved && b.profile == .shared && tab.liveState.loadState == .loaded(nil)
      }
      let back = try await ctx.unwrap(app.runtime.browser(for: tab), "browser").evaluateJavaScript("document.cookie") ?? ""
      ctx.expect(back.contains(cookie), "the workspace's cookies again", back)
      try await ctx.waitUntil("the top bar's tag hides", timeout: 3) { topBarTag() == nil }
      ctx.expectEqual(tab.profileID, work.id, "the choice is kept for when the switch is back on")
    }

    // Captures for review (design rule P1), light and dark: Settings › Advanced › Experimental with the switch, the
    // page's menu with Profile's submenu open (opened by the keys, as `developer mode: the Developer menu on screen`
    // does), the sidebar with a page on its own profile shown (no mark on its row), with its name in the top bar, at rest
    // and hovered, then its row hovered (the hover card's "In Work").
    s.test("per-page profiles (labs): captures of the switch, the Profile submenu and a page on its own profile", timeout: 150,
           requires: shell.union([.foreground])) { ctx in
      let (d, w) = try await ctx.shell()
      // A 2x run (`DEW_E2E_PIXEL_2X=1`, design rule P1): the window on the host's Retina screen, so the tag shows on
      // whole pixels.
      try await PixelScreen.moveToTwoX(w, ctx)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let wasOn = app.preferences.perPageProfiles, scheme = app.preferences.colorScheme
      // Work yellow, the palest colour (its dot keeps its own colour under 3:1 in light mode, design rule X15), on the
      // shown page; Home purple on a page at rest.
      let work = app.actions.createProfile(name: "Work", color: .yellow)
      let home = app.actions.createProfile(name: "Home", color: .purple)
      let page = try await ctx.workspace(d, "Reading", tree: [("a", []), ("b", []), ("c", [])],
                                         urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html"), try ctx.fixture("/nav/c.html")])
      let tab = try ctx.unwrap(UUID(uuidString: page["b"]).flatMap { app.library.tab(withID: $0) }, "tab b")
      let third = try ctx.unwrap(UUID(uuidString: page["c"]).flatMap { app.library.tab(withID: $0) }, "tab c")
      /// The window's shown view with this accessibility id.
      @MainActor func view(_ id: String) -> NSView? {
        func find(_ v: NSView) -> NSView? {
          if v.accessibilityIdentifier() == id, !v.isHiddenOrHasHiddenAncestor { return v }
          for sub in v.subviews { if let hit = find(sub) { return hit } }
          return nil
        }
        return w.contentView.flatMap(find)
      }
      ctx.onCleanup {
        env.modals.dismiss()
        NSApp.appearance = nil
        app.preferences.colorScheme = scheme
        app.updatePalette()
        app.preferences.perPageProfiles = wasOn
        await d.e2eDeleteWorkspace(id: page.ws)
        app.actions.deleteProfile(work.id)
        app.actions.deleteProfile(home.id)
      }
      app.preferences.perPageProfiles = true
      app.actions.setPageProfile(work.id, for: [tab])
      app.actions.setPageProfile(home.id, for: [third])
      try await ctx.clickRow(d, w, page["b"])
      try await ctx.env.ensureForeground(w)
      for dark in [false, true] {
        let name = dark ? "dark" : "light"
        app.preferences.colorScheme = dark ? .dark : .light
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.updatePalette()
        await ctx.sleep(0.6)

        env.modals.present(.accountPreferences(.advanced))
        await ctx.sleep(0.6)
        UIScenarios.scrollToBottom(in: w.contentView)
        await ctx.sleep(0.4)
        _ = ctx.capture(w, "per-page-profiles/settings-\(name)")
        env.modals.dismiss()
        await ctx.sleep(0.4)

        // The command bar's Change page profile on the shown page (on Work): the list it opens.
        if !dark {
          env.run(.changePageProfile)
          try await ctx.waitUntil("Change page profile's list", timeout: 3) {
            if case .pageProfileView = env.modals.modal { return true }
            return false
          }
          await ctx.sleep(0.5)
          _ = ctx.capture(w, "per-page-profiles/command-bar-list-\(name)")
          env.modals.dismiss()
          await ctx.sleep(0.4)
        }
        let row = try ctx.unwrap(await ctx.rowFrame(d, page["b"]), "row frame")
        await E2EInput.hover(to: NSPoint(x: row.maxX + 200, y: row.midY + 200), in: w)
        await ctx.sleep(0.4)
        // b selected with its tag in the top bar; no row draws a mark.
        _ = ctx.capture(w, "per-page-profiles/sidebar-and-top-bar-\(name)")
        // The tag under the pointer.
        let tagView = try ctx.unwrap(view("topbar.pageProfileTag"), "the top bar's tag")
        let tagFrame = tagView.convert(tagView.bounds, to: nil)
        await E2EInput.hover(to: NSPoint(x: tagFrame.midX, y: tagFrame.midY), in: w)
        await ctx.sleep(0.4)
        _ = ctx.capture(w, "per-page-profiles/top-bar-tag-hovered-\(name)")
        // Another page shown: b and c at rest, no tag.
        try await ctx.clickRow(d, w, page["a"])
        await E2EInput.hover(to: NSPoint(x: row.maxX + 200, y: row.midY + 200), in: w)
        await ctx.sleep(0.4)
        _ = ctx.capture(w, "per-page-profiles/sidebar-at-rest-\(name)")
        // Its row hovered while another page shows (the page on screen has no hover card): the card says "In Work".
        await E2EInput.hover(to: NSPoint(x: row.midX, y: row.midY), in: w)
        await ctx.sleep(1.6)   // the hover card's delay
        if let screen = w.screen { _ = ctx.captureScreen(screen, "per-page-profiles/row-hovered-\(name)") }
        await E2EInput.hover(to: NSPoint(x: row.maxX + 200, y: row.midY), in: w)
        try await ctx.clickRow(d, w, page["b"])

        let menu = try ctx.unwrap(UISuites.contextMenu(at: NSPoint(x: row.midX, y: row.midY), in: w), "the page's menu")
        let parent = try ctx.unwrap(menu.items.first { $0.title == "Profile" }, "Profile item")
        let open = DeveloperSubmenuOpen(target: parent, in: menu)
        open.done = {
          open.windows = E2EMenuWatch.menuWindows()
          if let screen = w.screen { _ = ctx.captureScreen(screen, "per-page-profiles/menu-\(name)") }
          menu.cancelTracking()
        }
        open.start()
        let safety = Timer(timeInterval: 12, repeats: false) { _ in MainActor.assumeIsolated { open.cancel() } }
        RunLoop.main.add(safety, forMode: .common)
        let at = w.convertPoint(toScreen: NSPoint(x: row.midX, y: row.midY))
        _ = menu.popUp(positioning: nil, at: at, in: nil)
        safety.invalidate()
        open.stop()
        ctx.expect(open.highlighted == "Profile", "the keys reached Profile", open.highlighted ?? "nothing highlighted")
        ctx.expect(open.windows.count >= 2, "Profile's submenu showed beside the menu", open.windows.joined(separator: "; "))
      }
    }

    s.test("profiles: on a private copy of a real profile, every workspace's profile and applet set is listed, the profiles workspaces had of their own kept their logins, pages load in their profile, and its records carry its profiles",
           timeout: 240, requires: shell.union([.foreground])) { ctx in
      guard E2EPrivacy.enabled else { try ctx.skip("only on a private copy of a real profile (scripts/run-e2e.sh --profile)") }
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let library = app.library
      let all = library.workspaces + library.archivedWorkspaces.filter { !library.workspaces.contains($0) }
      let others = library.profiles.filter { !$0.isPersonal }
      ctx.log("profiles: \(library.profiles.count), \(others.count) besides Personal; workspaces: \(all.count), \(all.filter { $0.profileID != nil }.count) on those")
      ctx.expectEqual(all.filter { library.profile(withID: $0.profileID) == nil }.count, 0, "every workspace's profile is listed")
      let orphanSets = library.favoriteSets.keys.filter { $0 != .shared && library.profile(withID: $0.profileID) == nil }
      ctx.expectEqual(orphanSets.count, 0, "every applet set is the shared one or a listed profile's")
      ctx.log("applets: \(library.allFavorites.count) in \(library.favoriteSets.count) sets")
      // Logins: each profile with workspaces is the Chromium profile they had (a SigmaOS workspace with cookies of its own filled its folder), so
      // its cookie store is there. On disk only: this test app can't read the copy's cookies (encrypted with the real
      // app's Keychain key).
      for (i, profile) in others.enumerated() {
        let workspaces = library.workspaces(onProfile: profile.id).count
        let store = try ctx.unwrap(Self.profileFolder(profile.id), "the profile's folder").appendingPathComponent("Cookies")
        let size = (try? FileManager.default.attributesOfItem(atPath: store.path)[.size] as? Int) ?? 0
        ctx.log("profile \(i + 1): \(workspaces) workspaces, \(library.favorites(in: .profile(profile.id)).count) applets, cookie store \(size) bytes")
        ctx.expect(workspaces == 0 || size > 0, "a profile's workspaces find its cookie store", "profile \(i + 1)")
      }

      env.modals.present(.accountPreferences(.profiles))
      ctx.onCleanup { env.modals.dismiss() }
      // Not Quick or Agents: Dew's own, on Personal for good.
      let assignable = library.profileListedWorkspaces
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

      // The session as live sync sends it: a record for every profile, and each workspace's on its profile.
      let records = LiveSyncRecords.all(LiveSyncSources(library: library))
      let profiles = records.keys.filter { $0.collection == LiveSyncRecords.profile }.map(\.id).sorted()
      ctx.expectEqual(profiles, library.profiles.map(\.id.uuidString).sorted(), "every profile is a record")
      for ws in LiveSyncRecords.syncedWorkspaces(library) {
        ctx.expectEqual(records[LiveRecordKey(LiveSyncRecords.workspace, ws.id.uuidString)]?["profile"]?.uuid, ws.profileID, "on its profile")
      }
    }
  }
}
