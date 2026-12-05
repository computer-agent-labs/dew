#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Hindsight: a page read for ten seconds is kept and found by its words; one with a password
/// field isn't; hidden text never is; clearing history takes it. And, explicit only, what keeping costs on public pages.
final class HindsightSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [
      E2ESuite("hindsight") { s in
        s.test("hindsight: a page read ten seconds is kept and found; a password page isn't; hidden text isn't; Clear history takes it",
               timeout: 120, requires: [.shellDriver, .foreground, .realEngine, .fixtures]) { ctx in
          let (d, w) = try await ctx.shell()
          let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
          let hindsight = try ctx.unwrap(app.services.hindsight, "Hindsight")
          ctx.expect(!hindsight.isOn, "off until the person turns it on")
          hindsight.turnOn()
          ctx.onCleanup { await hindsight.turnOff() }
          let store = try ctx.unwrap(await hindsight.openedStore(), "store open once on")

          let article = try ctx.fixture("/hindsight/article.html")
          let login = try ctx.fixture("/hindsight/login.html")
          let tree = try await ctx.workspace(d, "Hindsight", tree: [("article", []), ("login", [])], urls: [article, login])
          @MainActor func tab(_ name: String) throws -> BrowserTab {
            let id = try ctx.unwrap(UUID(uuidString: tree[name]), name)
            return try ctx.unwrap(app.library.tab(withID: id), name)
          }

          // 1. The article, in front: kept once it's been read ten seconds, found by a word only it has.
          let articleTab = try tab("article")
          app.actions.goToTab(articleTab)
          _ = try await ctx.readyBrowser(d, w, articleTab.id.uuidString)
          await ctx.sleep(5)
          var early = try await store.stats()
          ctx.expectEqual(early.versions, 0, "nothing kept in the first seconds")
          let reading = Date()
          while try await store.stats().versions == 0, Date().timeIntervalSince(reading) < 25 { await ctx.sleep(0.5) }
          let kept = try await store.stats()
          try ctx.require(kept.versions == 1, "the article kept", "\(kept.versions) versions")
          let hits = try await store.search(HindsightSearch("quillfeather"))
          ctx.expectEqual(hits.map(\.url.path), ["/hindsight/article.html"], "found by its words")
          let hidden = try await store.search(HindsightSearch("zephyrwhistle"))
          ctx.expect(hidden.isEmpty, "white-on-white text isn't kept")
          let beginning = try await store.search(HindsightSearch("hydr"))
          ctx.expectEqual(beginning.count, 1, "a word as it's typed")
          // On disk, encrypted: the file and its WAL hold none of the page's words, and its SQLite is SQLCipher.
          let file = app.services.dataDirectory.appendingPathComponent(HindsightDatabase.fileName)
          let bytes = HindsightDatabase.files(at: file).compactMap { try? Data(contentsOf: $0) }.reduce(Data(), +)
          ctx.expect(!bytes.isEmpty && bytes.range(of: Data("quillfeather".utf8)) == nil, "the file holds no readable words", "\(bytes.count) B")
          ctx.expect(bytes.prefix(16) != Data("SQLite format 3\u{0}".utf8), "the file has no plain SQLite header")
          let cipher = try await store.cipherVersion()
          ctx.expect(cipher != nil, "Hindsight's SQLite is SQLCipher", cipher ?? "none")
          // The app's own database, through the same SQLCipher build, stays a plain SQLite file.
          let appCipher = try await app.services.database.writer.read { db in try String.fetchOne(db, sql: "PRAGMA cipher_version") }
          let appHeader = (try? FileHandle(forReadingFrom: URL(fileURLWithPath: app.services.database.writer.path)).read(upToCount: 16)) ?? Data()
          ctx.log("SQLCipher \(cipher ?? "none") (app database: \(appCipher ?? "none"))")
          ctx.expect(appHeader == Data("SQLite format 3\u{0}".utf8), "the app's database is unkeyed")

          // 2. The page with a password field, in front as long: never kept.
          let loginTab = try tab("login")
          app.actions.goToTab(loginTab)
          _ = try await ctx.readyBrowser(d, w, loginTab.id.uuidString)
          await ctx.sleep(14)
          let password = try await store.search(HindsightSearch("lanternmoth"))
          ctx.expect(password.isEmpty, "a page with a password field isn't kept")
          ctx.expect(hindsight.recentCosts.contains { $0.skipped == .sensitive }, "skipped as sensitive")
          early = try await store.stats()
          ctx.expectEqual(early.versions, 1, "only the article")

          // 3. Clear history takes what was kept.
          try await app.history.clear()
          let after = try await store.stats()
          ctx.expectEqual(after.versions, 0, "Clear history takes it")
          let costs = hindsight.recentCosts.filter { $0.kept != nil }.map(\.milliseconds)
          ctx.log("hindsight keep: \(costs.map { Int($0) }) ms")
        }
        s.test("hindsight: History finds a page by its words; Settings turns it on and off; the offer",
               timeout: 90, requires: [.shellDriver, .foreground, .commandDriver]) { ctx in
          let (_, w) = try await ctx.shell()
          let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
          let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
          let hindsight = try ctx.unwrap(app.services.hindsight, "Hindsight")
          ctx.onCleanup { await hindsight.turnOff() }

          // 1. Off: a search History can't answer offers it.
          env.modals.present(.lazySearch(LazySearchRequest(filter: .history)))
          try await ctx.waitUntil("History open", timeout: 3) { app.commandSystem?.currentLazySearchModel?.filter == .history }
          var model = try ctx.unwrap(app.commandSystem?.currentLazySearchModel, "History's model")
          model.searchText = "quillfeather"
          try await ctx.waitUntil("the offer row", timeout: 3) { model.flatOptions.first?.action == .setUpHindsight }
          await ctx.sleep(0.3)
          ctx.capture(w, "hindsight-history-offer")
          env.modals.dismiss()

          // 2. Settings › AI: the switch turns it on.
          env.modals.present(.accountPreferences(.dewAgent))
          let toggle = try await ctx.visibleControl("preferences.toggle.Hindsight", in: w, "Hindsight switch")
          await ctx.sleep(0.3)
          ctx.capture(w, "hindsight-settings-off")
          await E2EInput.click(at: NSPoint(x: toggle.midX, y: toggle.midY), in: w)
          try await ctx.waitUntil("on", timeout: 3) { hindsight.isOn }
          await ctx.sleep(0.5)
          ctx.capture(w, "hindsight-settings-on")
          env.modals.dismiss()

          // 2b. The rows for a key the Keychain won't give (with Try again) and a set-aside copy (its day in the name).
          let folder = app.services.dataDirectory
          let copy = folder.appendingPathComponent("hindsight-locked-2026-11-05.sqlite")
          try Data(repeating: 0, count: 48_000).write(to: copy)
          ctx.onCleanup { HindsightOpening.deleteLockedCopies(in: folder) }
          hindsight.setKeyProblemForTests(.unreachable)
          ctx.onCleanup { hindsight.setKeyProblemForTests(nil) }
          env.modals.present(.accountPreferences(.dewAgent))
          _ = try await ctx.visibleControl("preferences.hindsight.keyUnreachable", in: w, "Can't reach its key row")
          _ = try await ctx.visibleControl("preferences.button.hindsight.retryKey", in: w, "Try again")
          _ = try await ctx.visibleControl("preferences.hindsight.locked", in: w, "Locked pages row")
          ctx.expect(E2EViewFrames.frame("preferences.button.hindsight.deleteLocked", in: w) != nil, "Delete on the Locked pages row")
          await ctx.sleep(0.3)
          ctx.capture(w, "hindsight-settings-key-and-locked")
          env.modals.dismiss()
          hindsight.setKeyProblemForTests(nil)

          // 3. A kept page (kept straight into the store: the reading time is the other test's): History finds it by a word
          // that's in its text, not its title.
          let store = try ctx.unwrap(await hindsight.openedStore(), "store")
          let url = URL(string: "https://notes.example/hydration")!
          try await app.history.recordVisit(.init(url: url, title: "Kitchen notes", visitTime: Date().addingTimeInterval(-86_400)))
          await app.historyIndex.reload(from: app.history)
          try await store.keep(HindsightPage(url: url, title: "Kitchen notes",
                                             text: "Sourdough hydration is the ratio of water to flour; quillfeather dough is wetter.",
                                             capturedAt: Date().addingTimeInterval(-86_400)))
          env.modals.present(.lazySearch(LazySearchRequest(filter: .history)))
          try await ctx.waitUntil("History open", timeout: 3) { app.commandSystem?.currentLazySearchModel?.filter == .history }
          model = try ctx.unwrap(app.commandSystem?.currentLazySearchModel, "History's model")
          model.searchText = "quillfeather"
          try await ctx.waitUntil("found by its words", timeout: 3) {
            model.sections.contains { $0.title == LazySearchModel.keptSectionTitle && $0.options.first?.url == url }
          }
          await ctx.sleep(0.3)
          ctx.capture(w, "hindsight-history-found")
          env.modals.dismiss()

          // 4. The one-time offer, as it shows after an hour (shown here at once, off again).
          await hindsight.turnOff()
          hindsight.resetOfferForTests()
          hindsight.showOffer()
          await ctx.sleep(0.6)
          ctx.capture(w, "hindsight-offer")
          app.activeApp.toasts.dismiss(id: HindsightService.offerToastID)
        }
        s.test("hindsight: the bar lists pages you read under Top Hits, with the passage; a question in other words finds them too",
               timeout: 60, requires: [.shellDriver, .commandDriver]) { ctx in
          let (_, w) = try await ctx.shell()
          let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
          let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
          let hindsight = try ctx.unwrap(app.services.hindsight, "Hindsight")
          hindsight.turnOn()
          let previousScheme = app.preferences.colorScheme
          ctx.onCleanup {
            await hindsight.turnOff()
            app.colorScheme = previousScheme
            env.modals.dismiss()
          }
          // Kept straight into the store (the reading time is the first test's).
          let store = try ctx.unwrap(await hindsight.openedStore(), "store")
          let pages = [
            ("https://notes.example/hydration", "Hydration, explained",
             "A 75% hydration dough feels sticky at first. Most sourdough recipes start near 70% and go up as the flour allows."),
            ("https://flour.example/strong", "Bread flour or all-purpose?",
             "Stronger flour takes up more water, so raise the hydration by a few points for the same dough."),
            ("https://travel.example/lisbon", "Where to stay in Lisbon", "The hotel near Alfama has a rooftop pool and breakfast."),
          ]
          for (index, page) in pages.enumerated() {
            try await store.keep(HindsightPage(url: URL(string: page.0)!, title: page.1, text: page.2,
                                               capturedAt: Date().addingTimeInterval(-Double(index + 1) * 86_400 * 3)))
          }
          @MainActor func open(_ text: String) async throws -> LazySearchModel {
            env.modals.dismiss()
            env.presentLazySearch()
            try await ctx.waitUntil("the bar open", timeout: 3) { app.commandSystem?.currentLazySearchModel != nil }
            let model = try ctx.unwrap(app.commandSystem?.currentLazySearchModel, "the bar's model")
            model.searchText = text
            return model
          }
          @MainActor func read(_ model: LazySearchModel) -> [LazySearchOption] {
            model.sections.first { $0.title == LazySearchModel.readSectionTitle }?.options ?? []
          }

          // Words: the page with both comes first, the one with some after it.
          var model = try await open("sourdough hydration")
          try await ctx.waitUntil("pages you read", timeout: 3) { read(model).count >= 2 }
          ctx.expectEqual(read(model).map(\.url?.host), ["notes.example", "flour.example"], "every word first, then some")
          ctx.expectEqual(read(model).first?.style, .passage, "two lines with the passage")
          ctx.expect(read(model).first?.passage?.contains("hydration") == true, "the passage around the words", read(model).first?.passage ?? "")
          try await ctx.waitUntil("the passage row on screen", timeout: 3) {
            E2EViewFrames.frame("lazySearch.passage.https://notes.example/hydration", in: w) != nil
          }
          for scheme in [ColorSchemeSetting.light, .dark] {
            app.colorScheme = scheme
            await ctx.sleep(0.5)
            ctx.capture(w, "lazy-search-pages-you-read-\(scheme.rawValue)")
          }
          app.colorScheme = .light

          // A question in other words: no page has them all; the ones with the words that say something still come.
          model = try await open("how much water does the dough need")
          try await ctx.waitUntil("found by some of the words", timeout: 3) { !read(model).isEmpty }
          ctx.expectEqual(Set(read(model).compactMap(\.url?.host)), ["notes.example", "flour.example"], "not the Lisbon page")
          await ctx.sleep(0.3)
          ctx.capture(w, "lazy-search-pages-you-read-question")

          // ⏎ on one opens it.
          let target = try ctx.unwrap(read(model).first, "a row")
          model.perform(target)
          try await ctx.waitUntil("the page opened", timeout: 5) { app.focusedTab?.url?.host == target.url?.host }
        }
        s.test("hindsight: what it kept stays out of dew ui state; no window screenshot of it, History or Settings › AI, whoever asks",
               timeout: 90, requires: [.shellDriver, .commandDriver]) { ctx in
          let (_, w) = try await ctx.shell()
          let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
          let app = try ctx.unwrap(delegate.appState, "app state")
          let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
          let hindsight = try ctx.unwrap(app.services.hindsight, "Hindsight")
          hindsight.turnOn()
          ctx.onCleanup {
            await hindsight.turnOff()
            env.modals.dismiss()
          }
          let store = try ctx.unwrap(await hindsight.openedStore(), "store")
          let kept = URL(string: "https://notes.example/hydration")!
          try await store.keep(HindsightPage(url: kept, title: "Hydration, explained",
                                             text: "A quillfeather dough at 75% hydration feels sticky at first.", capturedAt: Date().addingTimeInterval(-86_400)))
          let visited = URL(string: "https://kitchen.example/quillfeather-notes")!
          try await app.history.recordVisit(.init(url: visited, title: "Quillfeather kitchen notes", visitTime: Date().addingTimeInterval(-3_600)))
          await app.historyIndex.reload(from: app.history)

          // `dew` as the person at a terminal, as an agent from its own shell (`agentShell`), and as one through dew mcp.
          let commands = DewCommands(appDelegate: delegate)
          let person = AgentIdentity(name: "Terminal", key: "app:com.apple.Terminal", kind: .app, session: UISuites.thisProcess())
          let agent = AgentIdentity(name: "E2E Kept Bot", key: "e2e-kept-\(UUID().uuidString.prefix(6))", kind: .agent, session: UISuites.thisProcess())
          @MainActor func dew(_ argv: [String], mcp: Bool, agentShell: Bool = false) async -> (status: Int32, json: [String: Any], stderr: String) {
            let response = await DewCommands.$caller.withValue(mcp || agentShell ? agent : person) {
              await commands.handle(DewRequest(argv: argv, cwd: NSTemporaryDirectory(), json: true, client: mcp ? DewRequest.agentToolClient : nil))
            }
            let json = (try? JSONSerialization.jsonObject(with: Data(response.stdout.utf8))) as? [String: Any] ?? [:]
            return (response.exitCode, json, response.stderr)
          }
          @MainActor func bar(mcp: Bool, agentShell: Bool = false) async -> [String: Any] {
            (await dew(["ui", "state"], mcp: mcp, agentShell: agentShell).json["commandBar"] as? [String: Any]) ?? [:]
          }
          @MainActor func urls(_ bar: [String: Any]) -> [String] { (bar["rows"] as? [[String: Any]] ?? []).compactMap { $0["url"] as? String } }

          // 1. The bar with a page you read: on screen, and in the window's picture `dew screenshot` takes.
          env.presentLazySearch()
          try await ctx.waitUntil("the bar open", timeout: 3) { app.commandSystem?.currentLazySearchModel != nil }
          let model = try ctx.unwrap(app.commandSystem?.currentLazySearchModel, "the bar's model")
          model.searchText = "quillfeather"
          let rowID = "lazySearch.passage.\(kept.absoluteString)"
          try await ctx.waitUntil("the passage row on screen", timeout: 5) { E2EViewFrames.frame(rowID, in: w) != nil }
          await ctx.sleep(0.4)
          let row = try ctx.unwrap(E2EViewFrames.frame(rowID, in: w), "the row's frame")
          // The window server's own picture: `dew`'s refuses while the bar shows what Hindsight kept (step 3).
          let withBar = try ctx.unwrap(WindowServerCapture.windowImage(w), "the window's picture")
          ctx.capture(w, "hindsight-agent-bar")

          // 2. dew ui state, for anyone: the row isn't listed, a count is.
          for mcp in [false, true] {
            let state = await bar(mcp: mcp)
            ctx.expect(!urls(state).contains(kept.absoluteString), "no row of what Hindsight kept (mcp: \(mcp))", "\(urls(state))")
            ctx.expect((state["unlisted"] as? Int ?? 0) >= 1 && (state["unlistedWhy"] as? String ?? "").contains("Hindsight"),
                       "a count in its place (mcp: \(mcp))", "\(state)")
          }

          // 3. A window screenshot: none, the person's included.
          let shot = NSTemporaryDirectory() + "dew-kept-\(UUID().uuidString.prefix(6)).png"
          ctx.onCleanup { try? FileManager.default.removeItem(atPath: shot) }
          let personsShot = await dew(["screenshot", shot], mcp: false)
          ctx.expect(personsShot.status != 0 && personsShot.stderr.contains("Hindsight kept"), "the person's is refused", personsShot.stderr)
          let refused = await dew(["screenshot"], mcp: true)
          ctx.expect(refused.status != 0 && refused.stderr.contains("Hindsight kept"), "and one through dew mcp", refused.stderr)
          let page = await dew(["screenshot", "--page"], mcp: true)
          ctx.expect(!page.stderr.contains("Hindsight kept"), "the page alone isn't held to it", page.stderr)

          // The bar is in the window's picture: where the row is, the picture changes when it closes.
          env.modals.dismiss()
          try await ctx.waitUntil("the bar closed", timeout: 3) { E2EViewFrames.frame(rowID, in: w) == nil }
          await ctx.sleep(0.6)
          let withoutBar = try ctx.unwrap(WindowServerCapture.windowImage(w), "the window's picture without the bar")
          let scale = CGFloat(withBar.width) / max(w.frame.width, 1)
          var changed = 0
          for i in 0..<9 {
            for j in 0..<5 {
              let point = CGPoint(x: (row.minX + row.width * CGFloat(i) / 8) * scale,
                                  y: (w.frame.height - row.maxY + row.height * CGFloat(j) / 4) * scale)
              if WindowServerCapture.pixel(withBar, atTopLeftPoint: point, scale: 1) != WindowServerCapture.pixel(withoutBar, atTopLeftPoint: point, scale: 1) {
                changed += 1
              }
            }
          }
          ctx.expect(changed >= 10, "the window's picture has the command bar's row in it (\(changed) of 45 points changed)")

          // 4. History (⌘Y): its rows are listed for anyone, as dew history is; no window screenshot of it, whoever asks.
          env.modals.present(.lazySearch(LazySearchRequest(filter: .history)))
          try await ctx.waitUntil("History open", timeout: 3) { app.commandSystem?.currentLazySearchModel?.filter == .history }
          let history = try ctx.unwrap(app.commandSystem?.currentLazySearchModel, "History's model")
          history.searchText = "quillfeather"
          try await ctx.waitUntil("the visit listed", timeout: 5) { history.flatOptions.contains { $0.url == visited } }
          for (mcp, agentShell) in [(false, false), (false, true), (true, false)] {
            ctx.expect(urls(await bar(mcp: mcp, agentShell: agentShell)).contains(visited.absoluteString),
                       "dew ui state lists the visit (mcp: \(mcp), agent's shell: \(agentShell))")
          }
          let personsHistoryShot = await dew(["screenshot", shot], mcp: false)
          ctx.expect(personsHistoryShot.status != 0 && personsHistoryShot.stderr.contains("History"), "no window screenshot of it for the person",
                     personsHistoryShot.stderr)
          let shellShot = await dew(["screenshot", shot], mcp: false, agentShell: true)
          ctx.expect(shellShot.status != 0 && shellShot.stderr.contains("History"), "no window screenshot of it from an agent's shell", shellShot.stderr)
          let historyShot = await dew(["screenshot"], mcp: true)
          ctx.expect(historyShot.status != 0 && historyShot.stderr.contains("History"), "no window screenshot of it through dew mcp", historyShot.stderr)
          // Checked again with the picture itself (something may open while the command waits): the capture refuses too.
          let atCapture: Bool
          do { _ = try await commands.windowImage(w); atCapture = false } catch { atCapture = "\(error)".contains("History") }
          ctx.expect(atCapture, "the capture itself drops the picture")
          env.modals.dismiss()

          // 5. Settings › AI, where Hindsight lists the sites it skips.
          env.modals.present(.accountPreferences(.dewAgent))
          _ = try await ctx.visibleControl("preferences.toggle.Hindsight", in: w, "Hindsight's group")
          for mcp in [false, true] {
            let settingsShot = await dew(["screenshot"], mcp: mcp)
            ctx.expect(settingsShot.status != 0 && settingsShot.stderr.contains("Settings › AI"), "no window screenshot of it (mcp: \(mcp))",
                       settingsShot.stderr)
          }
          // Let agents control Dew and Full access are switched in Dew alone: no click of dew's reaches Settings › AI,
          // and no dew settings set changes them, the person's own terminal included.
          let click = await dew(["ui", "click", "10,10"], mcp: false)
          ctx.expect(click.status != 0 && click.stderr.contains("Settings › AI"), "dew ui click doesn't reach it", click.stderr)
          for key in ["command-line", "full-access"] {
            let set = await dew(["settings", "set", key, "true"], mcp: false)
            ctx.expect(set.status != 0 && set.stderr.contains("only in Dew"), "dew settings set \(key) is refused", set.stderr)
          }
          env.modals.dismiss()
        }
        s.test("hindsight: what it kept of a page, Don't keep this site, and Settings' paused and skipped rows",
               timeout: 90, requires: [.shellDriver, .foreground, .commandDriver, .realEngine, .fixtures]) { ctx in
          let (d, w) = try await ctx.shell()
          let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
          let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
          let hindsight = try ctx.unwrap(app.services.hindsight, "Hindsight")
          hindsight.turnOn()
          ctx.onCleanup { await hindsight.turnOff() }
          let store = try ctx.unwrap(await hindsight.openedStore(), "store")
          let article = try ctx.fixture("/hindsight/article.html")
          let tree = try await ctx.workspace(d, "Hindsight forget", tree: [("article", [])], urls: [article])
          let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tree["article"]), "article")), "article tab")
          app.actions.goToTab(tab)
          _ = try await ctx.readyBrowser(d, w, tab.id.uuidString)
          let url = try ctx.unwrap(tab.url, "address")
          // Kept straight into the store: the reading time is the first test's.
          try await store.keep(HindsightPage(url: url, title: "Bread notes", text: String(repeating: "Sourdough hydration, quillfeather. ", count: 20),
                                             capturedAt: Date(), flags: 1))

          // What it kept of this page: the panel, with Forget.
          env.run(.hindsightShowKept)
          try await ctx.waitUntil("the panel", timeout: 3) { NSApp.windows.contains { $0.title == "What Hindsight kept" && $0.isVisible } }
          await ctx.sleep(0.4)
          if let panel = NSApp.windows.first(where: { $0.title == "What Hindsight kept" }) {
            ctx.capture(panel, "hindsight-kept-panel")
            panel.close()
          }

          // Forget this page on the page in front: it isn't kept again until it moves to another address.
          env.run(.hindsightForgetPage)
          try await ctx.waitUntil("forgotten", timeout: 3) { true }
          var versions = -1
          for _ in 0..<30 where versions != 0 { versions = (try? await store.stats().versions) ?? -1; await ctx.sleep(0.1) }
          ctx.expectEqual(versions, 0, "forgotten")
          await hindsight.keepNowForTests(tab)
          let again = try await store.stats().versions
          ctx.expectEqual(again, 0, "the page in front isn't kept again until it navigates")
          try await store.keep(HindsightPage(url: url, title: "Bread notes", text: String(repeating: "Sourdough hydration, quillfeather. ", count: 20),
                                             capturedAt: Date()))

          // Don't keep this site: what was kept goes, and the site is skipped from now on.
          env.run(.hindsightExcludeSite)
          let site = try ctx.unwrap(AgentSite.site(of: url), "site")
          try await ctx.waitUntil("the site is skipped", timeout: 3) { hindsight.preferences.settings.excludedSites.contains(site) }
          let left = try await store.stats().versions
          ctx.expectEqual(left, 0, "what was kept of the site is gone")

          // Settings shows the pause on the page, and the skipped site in Hindsight's sheet (Manage).
          hindsight.pause(until: Date().addingTimeInterval(3600))
          env.modals.present(.accountPreferences(.dewAgent))
          _ = try await ctx.visibleControl("preferences.button.hindsight.resume", in: w, "Paused's Resume", scrollingIn: "preferences.dewAgent.list")
          await ctx.sleep(0.4)
          ctx.capture(w, "hindsight-settings-paused")
          try await ctx.openSettingsSheet("hindsight.manage", sheet: AISettingsSheets.hindsight, on: "dewAgent", in: w)
          _ = try await ctx.visibleControl("preferences.hindsight.skippedSites", in: w, "sites it skips", scrollingIn: "preferences.hindsight.list")
          await ctx.sleep(0.4)
          ctx.capture(w, "hindsight-settings-paused-skipped")
          env.modals.dismiss()
          hindsight.pause(until: nil)
          hindsight.include(site: site)
        }
      },
      E2ESuite("hindsight-cost", explicitOnly: true) { s in
        s.test("public pages: what keeping each costs (CPU per capture, size per page and per day at a heavy user's pace)", timeout: 900,
               requires: [.shellDriver, .realEngine, .fixtures]) { ctx in
          let (d, _) = try await ctx.shell()
          let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
          let tree = try await ctx.workspace(d, "Hindsight cost", tree: [("start", [])])
          let start = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: tree["start"]), "start")), "start")
          let workspace = try ctx.unwrap(start.workspace, "workspace")
          // A store of its own, in a file of its own (its size on disk, the index included), so the measurement keeps
          // nothing in the profile's.
          let file = FileManager.default.temporaryDirectory.appendingPathComponent("hindsight-cost-\(UUID().uuidString).sqlite")
          let database = try HindsightDatabase.open(at: file, keys: .random())
          ctx.onCleanup { HindsightDatabase.files(at: file).forEach { try? FileManager.default.removeItem(at: $0) } }
          let emptyBytes = Self.fileBytes(file)
          let store = try HindsightStore(database: database)
          var rows: [[String: Any]] = []
          for site in E2EPublicPages.sites {
            let url = try ctx.unwrap(URL(string: site.url), site.name)
            guard let tab = app.actions.createTab(in: workspace, url: url, switchToTab: false, parent: start, title: site.name) else { continue }
            _ = app.runtime.ensureBrowser(for: tab, startsHidden: true)
            let opened = Date()
            while Date().timeIntervalSince(opened) < 20, app.runtime.browser(for: tab)?.state.isLoading != false { await ctx.sleep(0.2) }
            await ctx.sleep(1)
            var row: [String: Any] = ["name": site.name]
            if let browser = app.runtime.browser(for: tab) {
              // The renderer's CPU for the read: its main thread's task time (DevTools `Performance`), before and after.
              _ = try? await browser.devToolsMethod("Performance.enable", params: [:])
              let tasksBefore = await Self.rendererTaskSeconds(browser)
              let readStart = Date()
              let read = await HindsightService.read(browser)
              let readMs = Date().timeIntervalSince(readStart) * 1000
              let tasksAfter = await Self.rendererTaskSeconds(browser)
              row["readMs"] = readMs.rounded()
              if let tasksBefore, let tasksAfter { row["readRendererCpuMs"] = ((tasksAfter - tasksBefore) * 1000 * 10).rounded() / 10 }
              if let read, !read.sensitive {
                let before = try await store.stats().bytes
                let cpuStart = Self.cpuTime()
                let keepStart = Date()
                try await store.keep(HindsightPage(url: url, title: read.title, text: read.text, capturedAt: Date()))
                row["keepMs"] = (Date().timeIntervalSince(keepStart) * 1000 * 10).rounded() / 10
                row["keepCpuMs"] = ((Self.cpuTime() - cpuStart) * 1000 * 10).rounded() / 10
                let stored = try await store.stats().bytes - before
                row["characters"] = read.text.count
                row["textBytes"] = read.text.utf8.count
                row["storedBytes"] = stored
                row["words"] = HindsightWords.words(read.text).count
              } else {
                row["error"] = read == nil ? "not read" : "sensitive"
              }
            } else {
              row["error"] = "no browser"
            }
            rows.append(row)
            ctx.log("\(site.name): read \(row["readMs"] ?? "-") ms, keep \(row["keepMs"] ?? "-") ms (cpu \(row["keepCpuMs"] ?? "-")), \(row["characters"] ?? 0) chars, \(row["storedBytes"] ?? 0) B stored")
            app.actions.removeTab(tab, userInitiated: false, canUndo: false, showPinWarning: false)
            await ctx.sleep(0.3)
          }
          let kept = rows.filter { $0["storedBytes"] != nil }
          try await database.writer.writeWithoutTransaction { db in _ = try db.checkpoint(.truncate) }
          let diskBytes = Self.fileBytes(file) - emptyBytes
          let perPage = kept.isEmpty ? 0 : diskBytes / kept.count
          // A heavy user's pace (an estimate): 1,000 visits a day, about 250 pages read long enough to keep.
          let heavyPerDay = 250
          func median(_ key: String) -> Double {
            let values = kept.compactMap { ($0[key] as? NSNumber)?.doubleValue ?? ($0[key] as? Double) ?? ($0[key] as? Int).map(Double.init) }.sorted()
            return values.isEmpty ? 0 : values[values.count / 2]
          }
          let summary: [String: Any] = ["pages": rows.count, "kept": kept.count, "medianReadMs": median("readMs"), "medianKeepMs": median("keepMs"),
                                        "medianKeepCpuMs": median("keepCpuMs"), "medianCharacters": median("characters"),
                                        "medianTextBytes": median("textBytes"), "medianStoredBytes": median("storedBytes"),
                                        "medianReadRendererCpuMs": median("readRendererCpuMs"),
                                        "diskBytesPerPage": perPage, "heavyPagesPerDay": heavyPerDay,
                                        "heavyBytesPerDay": perPage * heavyPerDay, "heavyMegabytesPerYear": Double(perPage * heavyPerDay * 365) / 1_000_000,
                                        "heavyCpuSecondsPerDay": (median("readRendererCpuMs") + median("keepCpuMs")) * Double(heavyPerDay) / 1000]
          ctx.log("hindsight cost: \(summary)")
          ctx.attachJSON(["summary": summary, "sites": rows], name: "hindsight-cost.json", allowedWhenPrivate: true)
          ctx.expect(kept.count >= rows.count / 2, "most public pages read and kept")
        }
      },
    ]
  }

  /// The page's renderer main-thread task time so far, in seconds (DevTools `Performance.getMetrics`'s TaskDuration).
  static func rendererTaskSeconds(_ browser: any BrowserHandle) async -> Double? {
    guard let json = try? await browser.devToolsMethod("Performance.getMetrics", params: [:]),
          let metrics = DewCommands.object(json)["metrics"] as? [[String: Any]] else { return nil }
    return metrics.first { $0["name"] as? String == "TaskDuration" }.flatMap { ($0["value"] as? NSNumber)?.doubleValue }
  }

  /// The database file and its WAL, in bytes.
  static func fileBytes(_ url: URL) -> Int {
    HindsightDatabase.files(at: url).reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: $1.path)[.size] as? Int) ?? 0) }
  }

  /// This process's CPU time so far, in seconds.
  static func cpuTime() -> Double {
    var t = timespec()
    clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &t)
    return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
  }
}
