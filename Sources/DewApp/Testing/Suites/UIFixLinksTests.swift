#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Fix links against the mock server: the link caught in Dew and from another app, the
/// sheet in each state, Follow and Get it early reaching the server, Settings' row with Stop, What's new's Fixed for you,
/// and `dew://` addresses from outside opening nothing else. Screenshots of each, light and dark.
extension UISuites {
  func addFixLinksTests(_ s: E2ESuite) {
    // A fix's test build: the sheet before and while trying it (Go back · Got it) and once it's ended, Settings' row
    // trying it (Go back), after going back and after the team ended it, About's label, and Report a problem's version
    // row naming the fix. Screenshots of each, light and dark.
    s.test("fix links: a test build's sheet, Settings while trying it, after going back and once ended, About's label and the report's version", requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let backend = try E2EDew.backend(ctx)
      try await E2EDew.resetMock(ctx)
      try await E2EDew.signIn(ctx, email: "fixes@example.com", name: "Follower")
      let token = "K7Q2M9XR4T"
      let canGetEarly = AppState.canGetFixEarly
      let canTry = AppState.canTryTestBuild
      let onTestBuild = backend.fixes.onTestBuild
      let nightlyAvailable = GeneralPreferences.nightlyAvailable
      let scheme = app.preferences.colorScheme
      AppState.canGetFixEarly = { true }
      AppState.canTryTestBuild = { true }
      GeneralPreferences.nightlyAvailable = { true }
      let account = try ctx.unwrap(backend.account.profile.map({ $0.userID ?? $0.email.lowercased() }), "account")
      let reportInfo = ReportSheet.info
      ctx.onCleanup {
        ReportSheet.info = reportInfo
        AppState.canGetFixEarly = canGetEarly
        AppState.canTryTestBuild = canTry
        backend.fixes.onTestBuild = onTestBuild
        GeneralPreferences.nightlyAvailable = nightlyAvailable
        app.preferences.colorScheme = scheme
        app.updatePalette()
        env.modals.dismiss()
        backend.fixes.signedOut(account: account)
        UserDefaults.standard.removeObject(forKey: TestBuilds.key)
      }
      @MainActor func look(_ dark: Bool) {
        app.preferences.colorScheme = dark ? .dark : .light
        app.updatePalette()
      }
      @MainActor func shots(_ name: String) async {
        for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
        await ctx.sleep(0.4)
        for dark in [false, true] {
          look(dark)
          await ctx.sleep(0.5)
          ctx.capture(w, "\(name)-\(dark ? "dark" : "light")")
        }
        look(false)
      }
      @MainActor func sheet(_ fix: DewFix, following: DewFix.Mode?, _ name: String, says words: String,
                            buttons: [String]? = nil) async throws {
        app.presentFixSheet(.init(fix: fix, following: following), currentBuild: 400)
        try await ctx.waitUntil("the fix's sheet", timeout: 8) { env.modals.modal.map { if case .modalAlert = $0 { return true }; return false } ?? false }
        if case .modalAlert(let content, _)? = env.modals.modal {
          ctx.expectEqual(content.text, words, name)
          if let buttons {
            ctx.expectEqual(content.buttons.map(\.title), buttons, "\(name): its buttons")
            ctx.expectEqual(content.buttons.last?.style, .mainAction, "\(name): the last is the main one, on ↩")
          }
        }
        await shots(name)
        env.modals.dismiss()
        await ctx.sleep(0.4)
      }
      @MainActor func settings(_ fix: DewFix, mode: DewFix.Mode?) {
        FixWatches.set(account: account, fix: fix, mode: mode, currentBuild: 400)
        NotificationCenter.default.post(name: FixLinksStore.didChange, object: nil)
      }
      try await E2EDew.mock(ctx, "POST", "/__mock/fix", body: ["token": token, "title": "Touch support", "state": "waiting"])
      var fix = try await backend.fixes.look(token).fix
      let feed = URL(string: "https://updates.dewbrowser.com/previews/abcdefghijklmnopqrstuvwx/appcast.xml")!
      fix.preview = DewFix.Preview(label: "0.0.289-preview.1", version: "0.0.289", build: "403.1", feed: feed,
                                   wayBack: ["stable": "0.0.285", "beta": "0.0.285"])
      try await sheet(fix, following: nil, "test-build-sheet-offered",
                      says: "The Dew team made a test build of this fix. It isn't released yet and may have more bugs.")
      try await sheet(fix, following: .tryIt, "test-build-sheet-trying",
                      says: "You're trying the test build.\nIf something's off, tell the Dew team in Help › Report a problem.",
                      buttons: ["Go back", "Got it"])

      // Trying it: Settings' row, and its list with Go back.
      settings(fix, mode: .tryIt)
      env.modals.present(.accountPreferences(.general))
      let row = try await ctx.visibleControl("preferences.link.settings.fixes", in: w, "Fixes you follow", scrollingIn: "preferences.general.list")
      await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
      try await ctx.waitUntil("the list shows over Settings", timeout: 5) { E2EViewFrames.frame("preferences.sheet.fixes", in: w) != nil }
      // The tag is a probe view inside the button: the button is its superview.
      ctx.expectEqual(E2EViewFrames.tagged("preferences.button.settings.fix.\(token)", in: w)?.view.superview?.accessibilityLabel(), "Go back",
                      "trying it has Go back")
      await shots("test-build-settings-trying")

      // On the test build, after Go back: going back, nothing to stop.
      backend.fixes.onTestBuild = { true }
      settings(fix, mode: .follow)
      await ctx.sleep(0.6)
      ctx.expect(E2EViewFrames.frame("preferences.button.settings.fix.\(token)", in: w) == nil, "going back has no button")
      await shots("test-build-settings-after-stop")

      // Ended by the team while trying it: the same, and it says so; the sheet too.
      var ended = fix
      ended.preview?.ended = true
      settings(ended, mode: .tryIt)
      await ctx.sleep(0.6)
      await shots("test-build-settings-ended")
      env.modals.dismiss()
      await ctx.sleep(0.4)
      try await sheet(ended, following: .tryIt, "test-build-sheet-ended",
                      says: "The Dew team ended the test build. Going back to your usual version, Dew 0.0.285. Restart Dew when it's ready.")

      // About, as a test build shows it.
      let info: [String: Any] = ["CFBundleShortVersionString": "0.0.289", "DewReleaseLabel": "0.0.289-preview.1",
                                 "SUFeedURL": "https://updates.dewbrowser.com/stable/appcast.xml", "CFBundleVersion": "403.1"]
      ctx.expectEqual(AppVersion.display(info: info), "0.0.289 (0.0.289-preview.1)", "About's version")
      let before = Set(NSApp.windows.map { ObjectIdentifier($0) })
      NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "Dew", .applicationVersion: AppVersion.display(info: info), .version: ""])
      await ctx.sleep(0.8)
      let panel = try ctx.unwrap(NSApp.windows.first { !before.contains(ObjectIdentifier($0)) }, "About panel")
      for dark in [false, true] {
        look(dark)
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        await ctx.sleep(0.5)
        ctx.capture(panel, "test-build-about-\(dark ? "dark" : "light")", drawn: true)
      }
      panel.close()

      // Report a problem on the test build: the row that says the version names the fix this Mac tried.
      ReportSheet.info = info
      UserDefaults.standard.set(try JSONEncoder().encode(fix), forKey: TestBuilds.key)
      env.run(.openFeedbackForm)
      try await ctx.waitUntil("the report sheet", timeout: 5) { E2EViewFrames.frame("report.sendReady", in: w) != nil }
      try await self.windowAtRest(ctx, "the report sheet settled", in: w)
      @MainActor func texts(_ view: NSView) -> [String] {
        ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts)
      }
      let rows = texts(try ctx.unwrap(w.contentView, "content"))
      ctx.expect(rows.contains("Dew 0.0.289, test build for Touch support"), "the version row names the fix",
                 rows.filter { $0.hasPrefix("Dew ") }.joined(separator: " | "))
      await shots("test-build-report-sheet")
    }

    s.test("fix links: the link opens its sheet; Get it early and Follow reach the server; Settings lists the fix with Stop; What's new says it under Fixed for you; other dew:// addresses from outside open nothing",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let backend = try E2EDew.backend(ctx)
      try await E2EDew.resetMock(ctx)
      try await E2EDew.signIn(ctx, email: "fixes@example.com", name: "Follower")
      let token = "K7Q2M9XR4T"
      let canGetEarly = AppState.canGetFixEarly
      let nightlyAvailable = GeneralPreferences.nightlyAvailable
      let scheme = app.preferences.colorScheme
      // As a published build: it reads a Nightly feed, so the sheet offers Get it early and Settings shows the switch.
      AppState.canGetFixEarly = { true }
      GeneralPreferences.nightlyAvailable = { true }
      ctx.onCleanup {
        AppState.canGetFixEarly = canGetEarly
        GeneralPreferences.nightlyAvailable = nightlyAvailable
        app.preferences.colorScheme = scheme
        app.updatePalette()
        env.modals.dismiss()
        app.modals.remove(id: "whatsNew")
        if let account = backend.account.profile.map({ $0.userID ?? $0.email.lowercased() }) { backend.fixes.signedOut(account: account) }
      }
      @MainActor func look(_ dark: Bool) {
        app.preferences.colorScheme = dark ? .dark : .light
        app.updatePalette()
      }
      // An earlier step's toast (Following the fix) gone, so a capture shows only what it's of.
      // Settings' search lists Fixes you follow while the row shows.
      @MainActor func searchFinds() -> Bool {
        SettingsSearch.search("fixes you follow", in: SettingsSearch.entries()).contains {
          $0.anchor == "preferences.find.followed-fixes" && SettingsSearch.shownNow($0, env: env)
        }
      }
      @MainActor func clearToasts() async {
        for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
        await ctx.sleep(0.4)
      }
      @MainActor func sheet(_ name: String) async throws {
        try await ctx.waitUntil("the fix's sheet", timeout: 8) { app.commandSystem?.env.modals.modal.map { if case .modalAlert = $0 { return true }; return false } ?? false }
        await clearToasts()
        for dark in [false, true] {
          look(dark)
          await ctx.sleep(0.4)
          ctx.capture(w, "fix-sheet-\(name)-\(dark ? "dark" : "light")")
        }
        look(false)
      }
      @MainActor func click(_ title: String) async throws {
        let button = try await ctx.visibleControl("modal.button.\(title)", in: w, title)
        await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
        await ctx.sleep(0.4)
      }
      func follows() async throws -> [String: String] {
        let fixes = try await E2EDew.mock(ctx, "GET", "/__mock/fixes")
        var out: [String: String] = [:]
        if case .object(let map)? = fixes.array?.first(where: { $0["token"].string == token })?["follows"] {
          for (email, mode) in map { out[email] = mode.string }
        }
        return out
      }

      // Not out yet, from a page's link: Not now, Follow and Get it early (the main one).
      try await E2EDew.mock(ctx, "POST", "/__mock/fix", body: ["token": token, "title": "Pages slow after sleep", "state": "waiting"])
      ctx.expect(app.handleOwnLink(URL(string: "https://dewbrowser.com/fix/\(token.lowercased())")!), "a fix page's link is Dew's")
      try await sheet("waiting")
      for title in ["Not now", "Follow", "Get it early"] {
        ctx.expect(E2EViewFrames.frame("modal.button.\(title)", in: w) != nil, "\(title) offered")
      }
      // The three share the row equally (design rule K3).
      @MainActor func oneWidth(_ titles: [String]) {
        let widths = titles.compactMap { E2EViewFrames.frame("modal.button.\($0)", in: w)?.width }
        ctx.expect(widths.count == titles.count && (widths.max()! - widths.min()!) <= 1, "\(titles) at one width: \(widths)")
      }
      oneWidth(["Not now", "Follow", "Get it early"])
      try await click("Get it early")
      try await ctx.waitUntil("the follow reached the server", timeout: 5) { (try? await follows())?["fixes@example.com"] == "early" }
      ctx.expectEqual(backend.fixes.followed.map(\.mode), [.early], "kept on this Mac at once")

      // From another app, as dew:// (the page's Open in Dew): getting it early, Stop and Done.
      delegate.open(URL(string: "dew://fix/\(token)")!)
      try await sheet("early")
      ctx.expect(E2EViewFrames.frame("modal.button.Stop", in: w) != nil, "Stop offered")
      oneWidth(["Stop", "Done"])
      try await click("Done")

      // Out on Nightly, and the check-in: under Nightly updates, Fixes you follow (1) opens the list, the fix with Stop.
      try await E2EDew.mock(ctx, "POST", "/__mock/fix", body: ["token": token, "state": "nightly", "build": 200, "version": "0.0.160",
                                                               "note": "Pages stay fast after waking from sleep"])
      await backend.account.checkIn()
      ctx.expectEqual(backend.fixes.followed.first?.state, .nightly, "the check-in brought the tie")
      env.modals.present(.accountPreferences(.general))
      let row = try await ctx.visibleControl("preferences.link.settings.fixes", in: w, "Fixes you follow", scrollingIn: "preferences.general.list")
      ctx.expect(E2EViewFrames.frame("preferences.button.settings.fix.\(token)", in: w) == nil, "General lists no fix itself")
      // Its anchor reads hidden in a build with no Nightly feed (`dew settings` can't set it there), so by the rows' titles.
      @MainActor func titleY(_ title: String) -> CGFloat? {
        func find(_ v: NSView) -> NSTextField? {
          if let field = v as? NSTextField, field.stringValue == title, !field.isHiddenOrHasHiddenAncestor { return field }
          for sub in v.subviews { if let found = find(sub) { return found } }
          return nil
        }
        return w.contentView.flatMap(find).map { $0.convert($0.bounds, to: nil).midY }
      }
      let nightlyY = titleY("Nightly updates"), followY = titleY(FollowedFixesSettings.title)
      ctx.expect(nightlyY != nil && followY != nil && nightlyY! > followY!, "Nightly updates shows above it, in Updates",
                 "Nightly updates at \(String(describing: nightlyY)), Fixes you follow at \(String(describing: followY)) (window, y up)")
      ctx.expect(searchFinds(), "Settings' search finds Fixes you follow")
      ctx.expectEqual(UIAnchors.frame("preferences.find.followed-fixes", in: w).map { abs($0.midY - row.midY) < 2 }, true,
                      "a search's jump lands on the row")
      await clearToasts()
      for dark in [false, true] {
        look(dark)
        await ctx.sleep(0.5)
        ctx.capture(w, "fix-settings-row-\(dark ? "dark" : "light")")
      }
      look(false)
      await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
      try await ctx.waitUntil("the list shows over Settings", timeout: 5) { E2EViewFrames.frame("preferences.button.settings.fix.\(token)", in: w) != nil }
      // As tall as its one row, not the panel's one size.
      if let list = E2EViewFrames.frame("preferences.sheet.fixes", in: w) {
        ctx.expect(list.height < SettingsSheetMetrics.panelHeight - 1, "the list is as tall as its rows: \(Int(list.height)) pt")
      }
      await ctx.sleep(0.4)
      for dark in [false, true] {
        look(dark)
        await ctx.sleep(0.5)
        ctx.capture(w, "fix-settings-list-\(dark ? "dark" : "light")")
      }
      look(false)
      let stop = try ctx.unwrap(E2EViewFrames.frame("preferences.button.settings.fix.\(token)", in: w), "the fix's Stop")
      await E2EInput.click(at: NSPoint(x: stop.midX, y: stop.midY), in: w)
      try await ctx.waitUntil("Stop reached the server", timeout: 5) { (try? await follows())?["fixes@example.com"] == nil }
      // The last one stopped: the list closes, and General has no Fixes you follow row.
      try await ctx.waitUntil("the list closed", timeout: 5) { E2EViewFrames.frame("preferences.sheet.fixes", in: w) == nil }
      try await ctx.waitUntil("the row went", timeout: 5) { E2EViewFrames.frame("preferences.link.settings.fixes", in: w) == nil }
      ctx.expect(!searchFinds(), "nor does the search list it")
      env.modals.dismiss()

      // Not following, out on Nightly; then Follow.
      app.openFixLink(token)
      try await sheet("nightly")
      try await click("Follow")
      try await ctx.waitUntil("following", timeout: 5) { (try? await follows())?["fixes@example.com"] == "follow" }
      app.openFixLink(token)
      try await sheet("following")
      oneWidth(["Stop", "Get it early", "Done"])
      // Short of room (a narrow pane, a larger Text size): never one row at unequal widths; one width, or stacked.
      @MainActor func card(_ v: NSView) -> PromptCard? {
        if let card = v as? PromptCard { return card }
        for sub in v.subviews { if let found = card(sub) { return found } }
        return nil
      }
      let prompt = try ctx.unwrap(w.contentView.flatMap(card), "the sheet's card")
      prompt.fit(room: 260)
      prompt.superview?.layoutSubtreeIfNeeded()
      prompt.layoutSubtreeIfNeeded()
      await ctx.sleep(0.3)
      let short = ["Stop", "Get it early", "Done"].compactMap { E2EViewFrames.frame("modal.button.\($0)", in: w) }
      let oneRow = Set(short.map { Int($0.minY.rounded()) }).count == 1
      ctx.expect(short.count == 3 && (!oneRow || short.map(\.width).max()! - short.map(\.width).min()! <= 1),
                 "in a 260 pt card the buttons stack, or keep one width", "\(short)")
      prompt.fit(room: 2000)
      prompt.layoutSubtreeIfNeeded()
      await ctx.sleep(0.3)
      try await click("Done")

      // On stable; and once this Mac has it.
      try await E2EDew.mock(ctx, "POST", "/__mock/fix", body: ["token": token, "state": "stable"])
      let stable = try await backend.fixes.look(token)
      app.presentFixSheet(.init(fix: stable.fix, following: nil))
      try await sheet("stable")
      env.modals.dismiss()
      app.presentFixSheet(stable, currentBuild: 200)
      try await sheet("have-it")
      env.modals.dismiss()

      // The update that brought it: What's new opens with Fixed for you.
      for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
      app.modals.present(.whatsNew(WhatsNewCard(version: "0.0.160", build: 200,
                                                releases: [.init(build: 200, version: "0.0.160", notes: ["Split view keeps both pages' zoom"])],
                                                fromVersion: "0.0.159", fixesAfter: 199, fixesThrough: 200, afterUpdate: true)))
      try await ctx.waitUntil("Fixed for you", timeout: 5) { E2EViewFrames.frame("whatsNew.fixed", in: w) != nil }
      for dark in [false, true] {
        look(dark)
        await ctx.sleep(0.5)
        ctx.capture(w, "fix-whats-new-\(dark ? "dark" : "light")")
      }
      look(false)
      app.modals.remove(id: "whatsNew")

      // A link that doesn't work any more: a toast, no sheet.
      try await E2EDew.mock(ctx, "POST", "/__mock/fix", body: ["token": token, "revoked": true])
      app.openFixLink(token)
      try await ctx.waitUntil("the toast", timeout: 5) { app.toasts.toasts.contains { $0.title == "This link doesn't work any more" } }
      ctx.expect(env.modals.modal == nil, "no sheet for a revoked link")

      // Any other dew:// address from another app opens nothing (Dew's own pages open only from inside Dew).
      let tabs = app.library.allTabsIncludingArchived.count
      delegate.open(URL(string: "dew://settings")!)
      await ctx.sleep(0.8)
      ctx.expectEqual(app.library.allTabsIncludingArchived.count, tabs, "no page opened")
      ctx.expect(env.modals.modal == nil, "nothing presented")
    }
  }
}
