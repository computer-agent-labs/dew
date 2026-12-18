#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// A site pause Dew holds for an extension (`WebKitSitePauses`), across a relaunch with the site's page restored: two
/// launches on one profile, `scripts/run-e2e.sh webkit-held-pause-relaunch` (explicit only; the fixture hosts go to
/// WebKit from each launch's start, `--e2e-drm-routes`).
/// - webkit-held-pause-seed: a probe extension with 20,000 static rules adds a dynamic block rule and a pause of
///   `localhost` in one change (the block rule compiles, so the pause goes into that compile: in WebKit's list), then a
///   pause of `127.0.0.1` alone (held: no compile, WebKit's list never has it); a workspace of eight other WebKit pages
///   and each site's page, which requests an address the block rule matches every 10 ms from its first moment
///   (`pause-watch.html`), the two side by side and shown last. Dew quits.
/// - webkit-held-pause-restored: relaunched, the pages restore as the probe loads (WebKit puts its list on the open pages
///   once it has looked it up): how many of each restored page's requests were blocked, and when, against the probe's
///   load: none on the site compiled in, at most one (the word Dew takes it off by) on the site held only.
final class WebKitHeldPauseRelaunchE2ESuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]
    return [
      E2ESuite("webkit-held-pause-seed", explicitOnly: true) { s in
        s.test("held pause relaunch: a probe holds a pause of localhost compiled into its list and one of 127.0.0.1 held only, each site's page and eight others open as Dew quits (phase 1)",
               timeout: 600, requires: web) { ctx in
          guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
          guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
          let (d, w) = try await ctx.shell()
          let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
          // On for both launches (kept: the setting is the profile's).
          WebKitRoutingE2ESuites.setSwitch(app, true)
          let fm = FileManager.default
          let folder = fm.temporaryDirectory.appending(path: "e2e-held-relaunch-\(UUID().uuidString)", directoryHint: .isDirectory)
          try fm.createDirectory(at: folder, withIntermediateDirectories: true)
          try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew held pause relaunch probe", "version": "1.0",
                                                      "permissions": ["declarativeNetRequest", "storage"], "host_permissions": ["<all_urls>"],
                                                      "declarative_net_request": ["rule_resources": [["id": "list", "enabled": true, "path": "rules.json"]]],
                                                      "action": ["default_popup": "popup.html"], "background": ["service_worker": "bg.js"]] as [String: Any])
            .write(to: folder.appending(path: "manifest.json"))
          try JSONSerialization.data(withJSONObject: (0..<20_000).map { i -> [String: Any] in
            ["id": i + 1, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "||heldrelaunch\(i).example^", "domainType": "thirdParty"]]
          }).write(to: folder.appending(path: "rules.json"))
          // Its session rules again as it starts (WebKit and Chromium keep none over a relaunch), as uBO Lite does.
          try Data("""
            // Its own steps, in its storage (counts, times and error names only), for the test to read.
            const t0 = Date.now(), steps = [];
            const step = (s) => { steps.push(`${Date.now() - t0} ms ${s}`); chrome.storage.local.set({ steps }).catch(() => {}); };
            const restore = (why) => { step(`restore (${why})`); return chrome.storage.local.get('session').then(({ session }) => {
              step(`its saved session rules: ${session ? session.length : 'none'}`);
              return session && chrome.declarativeNetRequest.getSessionRules().then((have) => {
                step(`getSessionRules answered: ${have.length}`);
                return chrome.declarativeNetRequest.updateSessionRules({ removeRuleIds: have.map((r) => r.id), addRules: session });
              }).then(() => step('updateSessionRules answered'));
            }).catch((e) => step(`failed: ${e && e.name}`)); };
            step('worker started');
            chrome.runtime.onStartup.addListener(() => restore('onStartup'));
            chrome.runtime.onInstalled.addListener(() => {});
            restore('load');
            """.utf8).write(to: folder.appending(path: "bg.js"))
          try Data("<!doctype html><meta charset=utf-8><p>held pause relaunch probe</p>".utf8).write(to: folder.appending(path: "popup.html"))
          let f = try ctx.unwrap(ctx.fixtures, "fixtures")
          let port = try ctx.unwrap(try ctx.fixture("/").port, "the fixture port")
          var urls = (0..<8).map { f.url("/extension-matrix/light.html", ["n": "held-relaunch-other-\($0)"]) }
          urls.append(try ctx.unwrap(URL(string: "http://localhost:\(port)/extension-matrix/pause-watch.html?n=held-relaunch-site"), "the site's page"))
          let names = (0..<8).map { "other\($0)" } + ["site"]
          let tree = try await ctx.workspace(d, "Held pause relaunch", tree: names.map { ($0, []) }, urls: urls, keep: true)
          await d.e2eSelectWorkspace(id: tree.ws)
          // The pages first: the first WebKit page makes the WebKit engine, and the extensions' host with it.
          for name in names {
            try await ctx.clickRow(d, w, tree[name])
            _ = try await ctx.readyBrowser(d, w, tree[name], timeout: 30)
          }
          let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
          let extensions = ctx.engine.extensions
          let system = try ctx.unwrap(app.extensions, "the extensions system")
          let id = try await extensions.loadUnpacked(at: folder)
          await extensions.refresh()
          try await ctx.waitUntil("the probe in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
          try await ctx.waitUntil("its relay connected", timeout: 60) { host.connectedRelays.contains(id) }
          try await ctx.waitUntil("Dew lists the probe", timeout: 30) { system.model.info(id) != nil }
          // Its block rule first, from its popup, applied in WebKit's list; then another rule with a pause of the site: that
          // change compiles, so the pause goes into it (WebKit's list from before it kept, as for any pause compiled in).
          if system.popup?.extensionID != id { system.togglePopup(id) }
          try await ctx.waitUntil("the probe's popup", timeout: 30) { system.popup?.extensionID == id && system.popup?.handle != nil }
          let popup = try ctx.unwrap(system.popup?.handle, "the popup")
          try await ctx.waitUntil("the popup's chrome", timeout: 30) { (try? await ctx.js(popup, "!!(window.chrome && chrome.declarativeNetRequest)"))?.truthy == true }
          let first = host.relayAnswerHistory[id]?.count ?? 0
          _ = try await ctx.js(popup, """
            (chrome.declarativeNetRequest.updateDynamicRules({ addRules: [
              { id: 1, priority: 1, action: { type: 'block' }, condition: { urlFilter: 'dew-pause=1', resourceTypes: ['xmlhttprequest'] } }] }), true)
            """)
          try await ctx.waitUntil("its block rule applied", timeout: 120, poll: 0.2) {
            (host.relayAnswerHistory[id] ?? []).dropFirst(first).contains { $0["applied"] as? Bool == true } && !host.compiling.contains(id)
          }
          // The rule blocks the site's open page before any pause: else a pause that holds can't be told from a rule that
          // never reached the page.
          let sitePage = try ctx.unwrap(d.e2eBrowser(tabID: tree["site"]), "the site's page")
          let blocking = await WebKitExtensionMatrixE2ESuites.poll(30) { (try? await ctx.js(sitePage, "__dewWatch.first > 0"))?.truthy == true }
          ctx.expect(blocking, "before the pause, the block rule blocks the site's open page")
          _ = try await ctx.js(popup, """
            (chrome.declarativeNetRequest.updateDynamicRules({ addRules: [
              { id: 4, priority: 1, action: { type: 'block' }, condition: { urlFilter: 'dew-other=1', resourceTypes: ['xmlhttprequest'] } },
              { id: 2, priority: 2, action: { type: 'allowAllRequests' }, condition: { requestDomains: ['localhost'], resourceTypes: ['main_frame'] } }] }), true)
            """)
          try await ctx.waitUntil("Dew holds the site paused", timeout: 120, poll: 0.02) { host.heldPauses[id] == ["localhost"] }
          // When the pause took hold (ms since 1970, the page's clock): no request the page starts from then on is blocked.
          let pausedAt = Date().timeIntervalSince1970 * 1000
          try await ctx.waitUntil("its pause's compile done", timeout: 120, poll: 0.2) { !host.compiling.contains(id) }
          // Its block rule compiled into WebKit's list, the pause with it (the next load reuses it, or compiles it).
          _ = await WebKitExtensionMatrixE2ESuites.poll(120) { !host.compiling.contains(id) && !host.loadCompiling.contains(id) }
          await ctx.sleep(3)
          // The second site's pause as a session rule, with a session block rule: that kind compiles, so the pause goes into
          // it. As Dew quits, it's in WebKit's list; the probe adds both again as it starts, before WebKit applied anything.
          let answers = host.relayAnswerHistory[id]?.count ?? 0
          _ = try await ctx.js(popup, """
            (() => { const session = [
                { id: 5, priority: 1, action: { type: 'block' }, condition: { urlFilter: 'dew-session=1', resourceTypes: ['xmlhttprequest'] } },
                { id: 3, priority: 2, action: { type: 'allowAllRequests' }, condition: { requestDomains: ['127.0.0.1'], resourceTypes: ['main_frame'] } }];
              chrome.storage.local.set({ session }); chrome.declarativeNetRequest.updateSessionRules({ addRules: session }); return true; })()
            """)
          system.closePopup()
          try await ctx.waitUntil("Dew has both sites paused", timeout: 120, poll: 0.2) {
            host.heldPauses[id] == ["127.0.0.1", "localhost"] && (host.relayAnswerHistory[id] ?? []).dropFirst(answers).contains { $0["applied"] as? Bool == true }
              && !host.compiling.contains(id)
          }
          let secondPause = (host.relayAnswerHistory[id] ?? []).dropFirst(answers).last?["report"] as? [String: Any] ?? [:]
          ctx.log("HELD-RELAUNCH|seeded pauses: compiled in \(host.compiledPauseSites(id)), held \(host.heldPauses[id] ?? []); the session pause's rule calls \(secondPause["ruleCalls"] ?? "-")")
          ctx.expectEqual(host.compiledPauseSites(id), ["127.0.0.1", "localhost"], "both pauses went into a compile that ran anyway")
          await ctx.sleep(3)
          // The site's page in front as Dew quits (the one restored at once), another WebKit page beside it in a split, and a
          // second window with WebKit pages of its own and a split: pages that restore live as the probe loads.
          // The second window first, on a workspace of its own (open at quit: the runner leaves it), each of its pages
          // shown once so it's live, and a split there.
          let tree2 = try await ctx.workspace(d, "Held pause relaunch 2", tree: (0..<4).map { ("p\($0)", []) },
                                              urls: (0..<4).map { f.url("/extension-matrix/light.html", ["n": "held-relaunch-w2-\($0)"]) }, keep: true)
          let workspace2 = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == tree2.ws }, "the second workspace")
          await d.e2eSelectWorkspace(id: tree.ws)
          let windows = try ctx.unwrap(app.services.windows, "windows")
          let second = windows.openWindow(showing: workspace2, frame: NSRect(x: w.frame.minX + 60, y: w.frame.minY + 40, width: 1100, height: 680),
                                          makeKey: false)
          let w2 = try ctx.unwrap(second.window, "the second window")
          ctx.env.registerOwnWindow(w2)
          ctx.keptOpenWindows.append(second)
          for n in 0..<4 {
            guard let tab = UUID(uuidString: tree2["p\(n)"]) else { continue }
            second.goToTab(tab)
            _ = await WebKitExtensionMatrixE2ESuites.poll(15) { second.library.tab(withID: tab).map { second.runtime.browser(for: $0) != nil } == true }
          }
          _ = second.actions.createTab(in: workspace2, url: f.url("/extension-matrix/light.html", ["n": "held-relaunch-w2-side"]),
                                       switchToTab: true, displayInSideView: true)
          // The first window: the site's page in front as Dew quits (the one restored at once), the second site's page
          // beside it in a split.
          // (Its window not made key: the first stays the active one, whose rows the driver reads.)
          await d.e2eSelectWorkspace(id: tree.ws)
          try await ctx.clickRow(d, w, tree["site"])
          let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == tree.ws }, "the workspace")
          let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.unwrap(URL(string: "http://127.0.0.1:\(port)/extension-matrix/pause-watch.html?n=held-relaunch-site2"), "the second site's page"),
                                                          switchToTab: true, displayInSideView: true), "the split's other page")
          await ctx.sleep(3)
          let live = app.library.workspaces.flatMap(\.tabs).filter { app.runtime.browser(for: $0) != nil }.count
          ctx.log("HELD-RELAUNCH|seeded windows \(NSApp.windows.filter { $0.isVisible && $0.styleMask.contains(.titled) }.count), pages live \(live)")
          let site = try ctx.unwrap(d.e2eBrowser(tabID: tree["site"]), "the site's page")
          let watched = (try? await ctx.js(site, "JSON.stringify([__dewWatch.of, __dewWatch.blocked])"))?.string ?? "-"
          // The site's page's blocked requests split at the pause's hold, by when each started.
          let split = (try? await ctx.js(site, """
            JSON.stringify([__dewWatch.blockedAt.filter((t) => t < \(Int(pausedAt))).length, __dewWatch.blockedAt.filter((t) => t >= \(Int(pausedAt))).length,
                            Math.round(__dewWatch.last - \(Int(pausedAt)))])
            """))?.string ?? "-"
          let parts = (try? JSONSerialization.jsonObject(with: Data(split.utf8))) as? [Int] ?? []
          ctx.log("HELD-RELAUNCH|seeded: the site's page's blocked requests (before the pause took hold, after) \(parts.prefix(2)), "
                  + "the last answered \(parts.count > 2 ? "\(parts[2]) ms" : "-") from the hold")
          ctx.expectEqual(parts.count > 1 ? parts[1] : -1, 0, "no request the site's page starts once its pause took hold is blocked")
          ctx.log("HELD-RELAUNCH|seeded: held \(host.heldPauses[id] ?? []), the site's page's requests (of, blocked) \(watched)"
                  + "|its list from before the pause: \(host.listCopies.hasBeforePause(id) ? "kept" : "none"), on disk \(host.listCopies.beforePauseOnDisk(id))")
          try ctx.persistExpected(["held-relaunch-id": id, "held-relaunch-folder": folder.path, "held-relaunch-site": tree["site"],
                                   "held-relaunch-site2": side.id.uuidString, "held-relaunch-ws": tree.ws])
        }
      },
      E2ESuite("webkit-held-pause-restored", explicitOnly: true) { s in
        s.test("held pause relaunch: each site's restored page as the probe loads: none of its requests blocked on the site compiled in, at most one on the site held only; then the compiled-in site resumed blocks again at once (phase 2; counts and times only)",
               timeout: 300, requires: web) { ctx in
          guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
          let (d, w) = try await ctx.shell()
          let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
          let saved = ctx.persistedExpected()
          let id = try ctx.unwrap(saved["held-relaunch-id"], "phase 1's probe")
          let siteTab = try ctx.unwrap(saved["held-relaunch-site"], "phase 1's site page")
          let folder = URL(fileURLWithPath: try ctx.unwrap(saved["held-relaunch-folder"], "phase 1's probe folder"))
          let extensions = ctx.engine.extensions
          ctx.onCleanup {
            try? await extensions.uninstall(id)
            try? FileManager.default.removeItem(at: folder)
          }
          let live = app.library.workspaces.flatMap(\.tabs).filter { app.runtime.browser(for: $0) != nil }.count
          let windowCount = NSApp.windows.filter { $0.isVisible && $0.styleMask.contains(.titled) }.count
          let site = try await ctx.readyBrowser(d, w, siteTab, timeout: 60)
          let site2Tab = try ctx.unwrap(saved["held-relaunch-site2"], "phase 1's second site page")
          try await ctx.waitUntil("the second site's page restored", timeout: 60, poll: 0.1) { d.e2eBrowser(tabID: site2Tab) != nil }
          let site2 = try ctx.unwrap(d.e2eBrowser(tabID: site2Tab), "the second site's page")
          let engine = try ctx.unwrap(app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
          let host = try ctx.unwrap(engine.extensionHost(for: .shared), "the extensions' host")
          try await ctx.waitUntil("the probe in WebKit", timeout: 120, poll: 0.1) { host.statuses.first { $0.id == id }?.loaded == true }
          let loadedAt = host.heldLoadedAt[id]
          await ctx.sleep(15)
          /// A restored page's watch: its requests blocked, the span, and when it changed, against the probe's load.
          @MainActor func read(_ page: any BrowserHandle, _ label: String) async -> (blocked: Int, of: Int, line: String) {
            let raw = (try? await ctx.js(page, "JSON.stringify(__dewWatch)"))?.string ?? "{}"
            let watch = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? [:]
            let number = { (key: String) in (watch[key] as? NSNumber)?.doubleValue ?? 0 }
            let load = loadedAt.map { $0.timeIntervalSince1970 * 1000 }
            let rel = { (t: Double) -> String in load.map { "\(Int(t - $0)) ms from the load" } ?? "\(Int(t - number("started"))) ms from the page's start" }
            let changes = (watch["changes"] as? [[Any]] ?? []).compactMap { c -> String? in
              guard let t = (c.first as? NSNumber)?.doubleValue, let r = c.last as? String else { return nil }
              return "\(r) at \(rel(t))"
            }
            let blocked = Int(number("blocked"))
            let window = blocked == 0 ? 0 : Int(number("last") - number("first"))
            let pageStart = load.map { "\(Int(number("started") - $0)) ms from the load" } ?? "-"
            return (blocked, Int(number("of")), "\(label): \(blocked) of \(Int(number("of"))) requests from the restored page blocked, over \(window) ms|the page started \(pageStart)|changes \(changes)")
          }
          // The probe's session rules back, as it started (they compile anyway: none in WebKit's list over a relaunch).
          _ = await WebKitExtensionMatrixE2ESuites.poll(30) {
            (host.relayAnswerHistory[id] ?? []).contains { (($0["report"] as? [String: Any])?["sessionRules"] as? NSNumber)?.intValue ?? 0 >= 1 }
          }
          let sessionBack = (host.relayAnswerHistory[id] ?? []).first { (($0["report"] as? [String: Any])?["sessionRules"] as? NSNumber)?.intValue ?? 0 >= 1 }?["report"] as? [String: Any]
          await ctx.sleep(2)
          ctx.log("HELD-RELAUNCH|its session rules back: \(sessionBack.map { "sent \($0["sessionRules"] ?? "-"), rule calls \($0["ruleCalls"] ?? "-")" } ?? "not within 30 s")"
                  + "|relay answers \(host.relayAnswerHistory[id]?.count ?? 0)|relay \(host.relayConnects.suffix(40).filter { $0.contains(id) }.suffix(8).map { $0.replacingOccurrences(of: id, with: "") })")
          if sessionBack == nil {
            // The probe's own steps (its storage, read from its popup): whether its worker ran and called, or Dew didn't answer.
            let system = try ctx.unwrap(app.extensions, "the extensions system")
            if system.popup?.extensionID != id { system.togglePopup(id) }
            _ = await WebKitExtensionMatrixE2ESuites.poll(30) { system.popup?.extensionID == id && system.popup?.handle != nil }
            var steps = "no popup"
            if let popup = system.popup?.handle {
              steps = (try? await ctx.js(popup, "chrome.storage.local.get('steps').then(({ steps }) => JSON.stringify(steps || []))"))?.string ?? "unread"
            }
            system.closePopup()
            ctx.log("HELD-RELAUNCH|the probe's own steps: \(steps)")
            // Dew's side: its starts of the relay, and every relay line (one refused before its load is known has no id).
            ctx.log("HELD-RELAUNCH|relay starts: \(host.relayWakes.suffix(12).map { $0.replacingOccurrences(of: id, with: "") })|relay lines: \(host.relayConnects.suffix(12).map { $0.replacingOccurrences(of: id, with: "") })|WebKit's errors with its copy: \(host.statuses.first { $0.id == id }?.problems ?? ["not loaded"])")
          }
          ctx.expect(sessionBack != nil, "the probe's session rules came back as it started")
          let compiled = await read(site, "compiled in (localhost)"), held = await read(site2, "session pause, compiled in before the relaunch (127.0.0.1)")
          ctx.log("HELD-RELAUNCH|restored: \(compiled.line)")
          ctx.log("HELD-RELAUNCH|restored: \(held.line)|held \(host.heldPauses[id] ?? []), compiled in \(host.compiledPauseSites(id))|list acts on held pages \(host.heldListActs)|pages live at the test's start \(live) in \(windowCount) windows|copies \(host.copyLog.filter { $0.contains(id) }.prefix(16).map { $0.replacingOccurrences(of: id, with: "") })")
          ctx.expectEqual(host.heldPauses[id] ?? [], ["127.0.0.1", "localhost"], "relaunched, it still holds both sites paused")
          ctx.expect(host.compiledPauseSites(id).contains("localhost"), "relaunched, it knows the dynamic pause is in WebKit's list", "\(host.compiledPauseSites(id))")
          ctx.expectEqual(compiled.blocked, 0, "none of the restored page's requests blocked on the site whose pause is in WebKit's list")
          // WebKit puts the list on the page with no word to Dew; the first request it blocks there is the word.
          ctx.expect(held.blocked <= 1, "at most one of the restored page's requests blocked on the site whose session pause came back held (the one that tells Dew)", "\(held.blocked) of \(held.of)")
          @MainActor func meets(_ page: any BrowserHandle) async -> String {
            (try? await ctx.js(page, "fetch('/index.html?dew-pause=1&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked')"))?.string ?? "-"
          }
          for (page, label) in [(site, "the compiled-in site's"), (site2, "the held site's")] {
            ctx.expectEqual(await meets(page), "goes", "\(label) restored page's request goes now")
          }

          // Resumed right after the relaunch: the site whose pause is in WebKit's list blocks again at once (its list from
          // before the pause, kept from the last launch), long before WebKit's compile of the resume lands.
          let system = try ctx.unwrap(app.extensions, "the extensions system")
          try await ctx.waitUntil("Dew lists the probe", timeout: 30) { system.model.info(id) != nil }
          let restoredCopy = host.copyLog.contains { $0.contains(id) && $0.contains("kept from the last launch: restored") }
          if system.popup?.extensionID != id { system.togglePopup(id) }
          try await ctx.waitUntil("the probe's popup", timeout: 30) { system.popup?.extensionID == id && system.popup?.handle != nil }
          let popup = try ctx.unwrap(system.popup?.handle, "the popup")
          try await ctx.waitUntil("the popup's chrome", timeout: 30) { (try? await ctx.js(popup, "!!(window.chrome && chrome.declarativeNetRequest)"))?.truthy == true }
          let answers = host.relayAnswerHistory[id]?.count ?? 0
          let started = Date()
          _ = try await ctx.js(popup, "(chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: [2] }), true)")
          system.closePopup()
          let atOnce = await WebKitExtensionMatrixE2ESuites.poll(30) { await meets(site) == "blocked" }
          let blockedMs = Int(Date().timeIntervalSince(started) * 1000)
          try await ctx.waitUntil("the resume's compile", timeout: 180, poll: 0.1) {
            (host.relayAnswerHistory[id] ?? []).dropFirst(answers).contains { ($0["report"] as? [String: Any])?["superseded"] as? Bool != true } && !host.compiling.contains(id)
          }
          let landedMs = Int(Date().timeIntervalSince(started) * 1000)
          let report = (host.relayAnswerHistory[id] ?? []).dropFirst(answers).last?["report"] as? [String: Any] ?? [:]
          await ctx.sleep(1)
          // What Dew did with its copies from the resume on (the list from before the pause given, or not).
          ctx.log("HELD-RELAUNCH|copies, last before and after the resume (the log is capped): \(host.copyLog.suffix(120).filter { $0.contains(id) && !$0.contains("list off again") }.suffix(12).map { $0.replacingOccurrences(of: id, with: "") })")
          let after = "site \(await meets(site)); held site \(await meets(site2))"
          ctx.log("HELD-RELAUNCH|resumed after the relaunch: the compiled-in site's page blocked \(atOnce ? "after \(blockedMs) ms" : "not within 30 s"), the resume's compile landed after \(landedMs) ms (rule calls \(report["ruleCalls"] ?? "-"))|its list from before the pause kept from the last launch: \(restoredCopy)|then \(after)|held \(host.heldPauses[id] ?? []), compiled in \(host.compiledPauseSites(id))")
          ctx.expect(restoredCopy, "its list from before the pause came back from the last launch")
          ctx.expect(atOnce && blockedMs <= 2000, "the resumed site's page blocks again within 2 s of the resume", "\(blockedMs) ms; the compile landed after \(landedMs) ms")
          ctx.expectEqual(after, "site blocked; held site goes", "the resume's compile landed: the resumed site blocks, the held one stays paused")
          ctx.expectEqual(host.heldPauses[id] ?? [], ["127.0.0.1"], "only the other site held after the resume")

          // Its session pause resumed too: the site blocks again at once.
          if system.popup?.extensionID != id { system.togglePopup(id) }
          try await ctx.waitUntil("the probe's popup again", timeout: 30) { system.popup?.extensionID == id && system.popup?.handle != nil }
          let popup2 = try ctx.unwrap(system.popup?.handle, "the popup")
          try await ctx.waitUntil("the popup's chrome again", timeout: 30) { (try? await ctx.js(popup2, "!!(window.chrome && chrome.declarativeNetRequest)"))?.truthy == true }
          let sessionAnswers = host.relayAnswerHistory[id]?.count ?? 0
          let sessionStarted = Date()
          _ = try await ctx.js(popup2, """
            (chrome.storage.local.get('session').then(({ session }) => chrome.storage.local.set({ session: (session || []).filter((r) => r.id !== 3) })),
             chrome.declarativeNetRequest.updateSessionRules({ removeRuleIds: [3] }), true)
            """)
          system.closePopup()
          let sessionAtOnce = await WebKitExtensionMatrixE2ESuites.poll(30) { await meets(site2) == "blocked" }
          let sessionMs = Int(Date().timeIntervalSince(sessionStarted) * 1000)
          _ = await WebKitExtensionMatrixE2ESuites.poll(60) { (host.relayAnswerHistory[id]?.count ?? 0) > sessionAnswers && !host.compiling.contains(id) }
          let sessionReport = (host.relayAnswerHistory[id] ?? []).dropFirst(sessionAnswers).last?["report"] as? [String: Any] ?? [:]
          ctx.log("HELD-RELAUNCH|its session pause resumed: the site's page blocked \(sessionAtOnce ? "after \(sessionMs) ms" : "not within 30 s") (rule calls \(sessionReport["ruleCalls"] ?? "-"))|held \(host.heldPauses[id] ?? []), compiled in \(host.compiledPauseSites(id))")
          ctx.expect(sessionAtOnce && sessionMs <= 2000, "the session pause's resume: the site's page blocks again within 2 s", "\(sessionMs) ms")
          ctx.expect(host.heldPauses[id] == nil, "nothing held after both resumes")
        }
      },
    ]
  }
}
