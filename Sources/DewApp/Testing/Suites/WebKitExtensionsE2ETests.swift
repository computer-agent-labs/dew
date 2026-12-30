#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine
import ObjectiveC
import WebKit

/// Chromium's extensions on WebKit pages (`WebKitExtensionHost`, macOS 15.4+) in the real app, against the fixture
/// server: `scripts/run-e2e.sh webkit-extensions` (explicit only). The fixture
/// extension `Tests/Fixtures/extension/webkit-probe` is loaded into Chromium as a person's would be, and WebKit pages
/// (the fixture server's primary origin, on the DRM list for the test: `WebKitRoutingE2ESuites.setUp`) run WebKit's copy:
/// its content script marks the page, its service worker answers through chrome.storage, its blocking rule
/// (declarativeNetRequest) blocks a request, and its toolbar button opens its popup.
final class WebKitExtensionsE2ESuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    // The perf suites wait for compiles to end before each measurement; they build without this side, so it's told here.
    // Only a host with a WebKit page counts: with none, an extension turned on counts as compiling until a page opens,
    // so a row that closed its pages would wait out its timeout.
    WebKitExtensionsPerfSuites.compiling = {
      guard #available(macOS 15.4, *), let app = (NSApp.delegate as? AppDelegate)?.appState,
            let engine = app.runtime.engine.routing?.webKit as? WebKitBrowserEngine else { return false }
      return engine.extensionHosts.contains { $0.anyCompiling && !$0.pages.isEmpty }
    }
    return [E2ESuite("webkit-extensions", explicitOnly: true) { s in
      s.summary = "Extensions on WebKit pages (macOS 15.4+, patch 0077): their page side in WebKit's own extension engine, following Chromium's list"
      let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]

      s.test("Chromium's extension runs on a WebKit page: its content script from the first page, Chromium's worker answering it through chrome.storage under its Chrome id, its blocking rule, Chromium's grants; off in Dew it goes and comes back; uninstalled, a new page runs none",
             timeout: 150, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let id = try await Self.loadProbe(ctx)
        // The first WebKit page of the profile makes its host, and its first document waits for the host's first load
        // of Chromium's extensions: it runs the content script.
        let (_, first) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "wkx-first"])
        ctx.expectEqual(first.pageEngine, .webkit, "a listed page: WebKit")
        try await ctx.waitForJS(first, "document.documentElement.dataset.wkxProbe === 'cs'", timeout: 10)
        let host = try await Self.host(ctx, app)
        let context = try ctx.unwrap(host.context(for: id), "the probe's context")
        ctx.expectEqual(context.permissionStatus(for: .storage), .grantedExplicitly, "Chromium's grant: storage")
        ctx.expectEqual(context.permissionStatus(for: .declarativeNetRequest), .grantedExplicitly, "Chromium's grant: declarativeNetRequest")
        ctx.expect(context.permissionStatus(for: .tabs) != .grantedExplicitly, "nothing beyond them")
        let status = try ctx.unwrap(host.statuses.first { $0.id == id }, "the probe in WebKit's extension engine")
        ctx.log("the probe in WebKit: loaded \(status.loaded); problems: \(status.problems.joined(separator: " | "))")
        ctx.expect(status.loaded, "the probe loaded into WebKit's extension engine", status.problems.joined(separator: "; "))
        ctx.expectEqual(host.context(for: id)?.baseURL.absoluteString, "chrome-extension://\(id)/", "its pages are at Chrome's address for it")

        // A page opened now has it from its first document.
        let (_, b) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "wkx-on"])
        try await ctx.waitForJS(b, "document.documentElement.dataset.wkxProbe === 'cs'", timeout: 10)
        _ = try await ctx.js(b, "(window.postMessage({wkx: 'ping'}, '*'), true)")
        let reply = try await ctx.waitForJS(b, "document.documentElement.dataset.wkxReply || ''", timeout: 10)
        // The worker is Chromium's (Chrome's user agent); the page keeps Dew's WebKit one.
        ctx.expectEqual(reply.string, "pong:32:yes:chrome", "Chromium's worker answered through chrome.storage, its id a Chrome id")
        let pageUA = try await ctx.js(b, "navigator.userAgent").string ?? ""
        ctx.expect(!pageUA.contains("Chrome/") && pageUA.contains("Safari/"), "the page's user agent stays Dew's WebKit one", pageUA)
        // The probe's static rule reaches pages once WebKit's first compile of it lands: a page made before has no list to
        // get (a documented limit, seconds for one rule). The fetch waits for it, so this checks the rule, not the race.
        try await ctx.waitUntil("the probe's first compile in WebKit", timeout: 60) {
          !host.firstInstalls.contains(id) && !host.loadCompiling.contains(id)
        }
        _ = try await ctx.js(b, """
          (window.__wkx = {},
           fetch('/drm/plain.html?wkx-blocked-by-probe=1').then(() => window.__wkx.blocked = 'loaded', () => window.__wkx.blocked = 'blocked'),
           fetch('/drm/plain.html?wkx=allowed').then(() => window.__wkx.allowed = 'loaded', () => window.__wkx.allowed = 'blocked'),
           true)
          """)
        try await ctx.waitForJS(b, "!!(window.__wkx.blocked && window.__wkx.allowed)", timeout: 10)
        let blocked = try await ctx.js(b, "window.__wkx.blocked").string, allowed = try await ctx.js(b, "window.__wkx.allowed").string
        ctx.expectEqual(blocked, "blocked", "its blocking rule blocked the request")
        ctx.expectEqual(allowed, "loaded", "another request went through")
        _ = ctx.capture(w, "webkit-extensions/page")

        // Turned off in Dew (Chromium turns it off): it goes from WebKit; on again, it's back.
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        try await ctx.waitUntil("Dew lists the probe", timeout: 10) { system.model.info(id) != nil }
        let workspace = system.currentWorkspaceID
        // As the Extensions manager does: Turn off, then a drag back to the global list.
        var posts = 0
        let watch = NotificationCenter.default.addObserver(forName: .chromiumExtensionsChanged, object: nil, queue: .main) { _ in
          MainActor.assumeIsolated { posts += 1 }
        }
        ctx.onCleanup { NotificationCenter.default.removeObserver(watch) }
        system.disable(id)
        do {
          try await ctx.waitUntil("off: WebKit follows", timeout: 15) { host.statuses.first { $0.id == id } == nil }
        } catch {
          let chromium = ctx.engine.extensions.installed.first { $0.id == id }
          let engine = app.runtime.engine.routing?.webKit as? WebKitBrowserEngine
          let sources = await engine?.chromiumExtensionSources(for: .shared).map(\.id) ?? []
          let entries = ctx.engine.extensions.installed.filter { $0.id == id }.map(\.isEnabled)
          ctx.log("off: \(posts) change notes; Chromium's entries for it (on): \(entries); Chromium has it on: \(chromium?.isEnabled.description ?? "gone"); "
                  + "Dew's model: \(system.model.info(id) != nil); WebKit's sources: \(sources)")
          throw error
        }
        system.model.move(id, to: .global, from: workspace)
        await system.model.syncChromeEnabledState(for: workspace)
        try await ctx.waitUntil("on again: back in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        // Uninstalled: it goes from WebKit too, and a page opened then runs none.
        try await ctx.engine.extensions.uninstall(id)
        try await ctx.waitUntil("uninstalled: WebKit follows", timeout: 15) { host.statuses.first { $0.id == id } == nil }
        // What WebKit kept for its clone (its compiled rules), if anything, goes too, and the clone itself.
        try await ctx.waitUntil("uninstalled: its WebKit folder went too", timeout: 10) { !host.hasStoredData(id) }
        try await ctx.waitUntil("uninstalled: its clone went", timeout: 10) {
          !FileManager.default.fileExists(atPath: host.cloneRoot.appending(path: id).path)
        }
        let (_, off) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "wkx-off"])
        try await ctx.waitForJS(off, "document.readyState === 'complete'", timeout: 10)
        let mark = try await ctx.js(off, "document.documentElement.dataset.wkxProbe || 'none'").string
        ctx.expectEqual(mark, "none", "off: no content script on a new page")
      }

      s.test("grants and private pages follow Chromium: a grant it drops goes, unknown grants give nothing; a failed listing changes nothing; a private page runs it only when it's allowed in incognito; a separate profile's copy has what an install grants, not an update waiting for approval, and loses its WebKit folder when uninstalled while it had no page",
             timeout: 150, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let id = try await Self.loadProbe(ctx)
        let (_, first) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "wkx-grants"])
        try await ctx.waitForJS(first, "document.documentElement.dataset.wkxProbe === 'cs'", timeout: 10)
        let engine = try ctx.unwrap(app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
        let host = try await Self.host(ctx, app)
        let context = try ctx.unwrap(host.context(for: id), "the probe's context")
        let sources = await engine.chromiumExtensionSources(for: .shared)
        let source = try ctx.unwrap(sources.first { $0.id == id }, "the probe among Chromium's")
        ctx.expect(!source.incognito, "not allowed in incognito in Chromium (the default)")
        // The states below are set here, not by Chromium: its change notes (a private or separate profile's stand-in
        // opening) wait until the end.
        engine.holdsExtensionChanges = true
        ctx.onCleanup {
          engine.holdsExtensionChanges = false
          await engine.syncExtensions()
        }

        // A grant Chromium dropped goes from WebKit's copy; unknown grants: nothing.
        var dropped = source
        dropped.grants = .chromium(permissions: ["storage"], hosts: ["<all_urls>"])
        await host.sync([dropped])
        ctx.expectEqual(context.permissionStatus(for: .storage), .grantedExplicitly, "storage kept")
        ctx.expect(context.permissionStatus(for: .declarativeNetRequest) != .grantedExplicitly, "the dropped grant went")
        var unknown = source
        unknown.grants = .unknown
        await host.sync([unknown])
        ctx.expect(context.permissionStatus(for: .declarativeNetRequest) != .grantedExplicitly, "unknown: declarativeNetRequest isn't granted")
        // Its relay's own (its native port, and storage for what the relay keeps) stay Dew's whatever Chromium says.
        ctx.expectEqual(context.permissionStatus(for: .storage), .grantedExplicitly, "unknown: the relay keeps its storage")
        ctx.expect(context.permissionStatus(for: .tabs) != .grantedExplicitly, "unknown: nor its optional tabs")
        await host.sync([source])
        ctx.expectEqual(context.permissionStatus(for: .declarativeNetRequest), .grantedExplicitly, "Chromium's grants back")

        // A failed listing (empty, not current): nothing unloads, and what WebKit keeps for it (its compiled rules) stays.
        _ = try await ctx.js(first, "(window.postMessage({wkx: 'ping'}, '*'), true)")
        try await ctx.waitForJS(first, "(document.documentElement.dataset.wkxReply || '').startsWith('pong')", timeout: 10)
        let kept = host.hasStoredData(id)
        ctx.log("WebKit keeps a folder for the clone: \(kept)")
        let failed = MockExtensionsController(sample: false)
        failed.isInstalledListCurrent = false
        await engine.syncExtensions(using: failed)
        ctx.expect(host.statuses.first { $0.id == id }?.loaded == true, "a failed listing: still loaded")
        ctx.expectEqual(host.hasStoredData(id), kept, "a failed listing: its folder stays as it was")

        // A private WebKit page of the shared profile runs it only once it's allowed in incognito.
        let probe = E2EBrowserProbe(name: "private and separate pages")
        let tag = "e2e-wkx-" + UUID().uuidString.prefix(8).lowercased()
        @MainActor func page(_ profile: ProfileKind, _ n: String) async throws -> any BrowserHandle {
          let page = engine.createBrowser(BrowserConfig(initialURL: nil, profile: profile, engine: .webkit))
          page.delegate = probe
          ctx.onCleanup { page.close(force: true) }
          let f = try ctx.unwrap(ctx.fixtures, "fixtures")
          page.load(f.url("/drm/plain.html", ["n": n]))
          try await ctx.waitForJS(page, "document.readyState === 'complete'", timeout: 15)
          return page
        }
        let closed = try await page(.incognito(id: tag, parent: nil), "wkx-private-off")
        ctx.expectEqual(try await ctx.js(closed, "document.documentElement.dataset.wkxProbe || 'none'").string, "none",
                        "not allowed in incognito: a private page runs none")
        var allowed = source
        allowed.incognito = true
        await host.sync([allowed])
        ctx.expect(context.hasAccessToPrivateData, "allowed in incognito: private pages")
        let open = try await page(.incognito(id: tag + "-on", parent: nil), "wkx-private-on")
        try await ctx.waitForJS(open, "document.documentElement.dataset.wkxProbe === 'cs'", timeout: 10)
        await host.sync([source])

        // A separate profile's copy: its own host, with what a new install grants (not its optional tabs). A
        // profile no workspace is on runs the extensions on everywhere (`isolatedProfileExtensionIDs`).
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        try await ctx.waitUntil("Dew lists the probe", timeout: 10) { system.model.info(id) != nil }
        let workspace = system.currentWorkspaceID
        if system.model.scope(of: id, in: workspace) != .global { system.model.move(id, to: .global, from: workspace) }
        let separate = ProfileKind.isolated(id: UUID().uuidString)
        let theirs = await engine.chromiumExtensionSources(for: separate)
        ctx.log("the separate profile's extensions: \(theirs.map(\.id))")
        let mine = try ctx.unwrap(theirs.first { $0.id == id }, "the probe is on in a separate profile too")
        ctx.expectEqual(mine.grants, .atInstall, "a separate profile's copy: an install's grants")
        // An update waiting for the person's OK: Chromium's separate copy keeps its old version, so WebKit's runs none.
        var pending = try ctx.unwrap(ctx.engine.extensions.installed.first { $0.id == id }, "the probe in Chromium's list")
        pending.newPermissions = ["Read your browsing history"]
        let runnable = WebKitBrowserEngine.runnable([pending], in: separate) { _ in [id] }
        ctx.expect(runnable.isEmpty, "an update waiting for approval doesn't run in a separate profile")
        let other = try await page(separate, "wkx-separate")
        let otherHost = try ctx.unwrap(engine.extensionHost(for: separate), "the separate profile's host")
        ctx.expect(otherHost !== host, "its own host")
        try await ctx.waitForJS(other, "document.documentElement.dataset.wkxProbe === 'cs'", timeout: 10)
        let otherContext = try ctx.unwrap(otherHost.context(for: id), "the probe's context there")
        ctx.expectEqual(otherContext.permissionStatus(for: .storage), .grantedExplicitly, "its required storage")
        ctx.expect(otherContext.permissionStatus(for: .tabs) != .grantedExplicitly, "its optional tabs: not given")

        // Chromium's worker answers it there too (the page's stand-in is in the separate Chromium profile). Then its last
        // page closes (the host goes) and it's uninstalled: the profile's next host's first sync takes WebKit's folder for
        // it.
        // Asked once, as the page opens: its stand-in and the extension's copy in that Chromium profile may still be on
        // their way, and the bridge holds the message until they're there.
        do {
          _ = try await ctx.js(other, "(window.postMessage({wkx: 'ping'}, '*'), true)")
          try await ctx.waitForJS(other, "(document.documentElement.dataset.wkxReply || '').startsWith('pong')", timeout: 15)
        } catch {
          let reply = try? await ctx.js(other, "document.documentElement.dataset.wkxReply || 'none'")
          let standIn = (other as? WebKitBrowserHandle).flatMap { WebKitExtensionBridge.shared.standIn(for: $0) }
          ctx.log("separate profile: the page's reply \(reply?.string ?? "?"); its stand-in \(standIn.map { "\($0.id.rawValue)" } ?? "none")")
          throw error
        }
        ctx.log("WebKit keeps a folder for the separate profile's clone: \(otherHost.hasStoredData(id))")
        other.close(force: true)
        try await ctx.waitUntil("its host went with its last page", timeout: 5) {
          engine.extensionHosts.allSatisfy { $0 !== otherHost }
        }
        try await ctx.engine.extensions.uninstall(id)
        await ctx.engine.extensions.refresh()
        _ = try await page(separate, "wkx-separate-again")
        let again = try ctx.unwrap(engine.extensionHost(for: separate), "the separate profile's new host")
        ctx.expect(again !== otherHost, "a new host")
        try await ctx.waitUntil("its first sync", timeout: 10) { again.hasSynced }
        let listing = try ctx.unwrap(engine.chromiumExtensions, "Chromium's extensions")
        ctx.log("after uninstall: list current \(listing.isInstalledListCurrent), still listed \(listing.installed.contains { $0.id == id })")
        try await ctx.waitUntil("uninstalled with no page there: its WebKit folder went at the first sync", timeout: 10) {
          !again.hasStoredData(id)
        }
      }

      s.test("rule list copies: an extension's redirects to its own files work on a new WebKit page made while its rules compile, as on an open page (a copy given through WebKit's own call, with the extension's base URL)",
             timeout: 600, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let probe = try await Self.copyProbe(ctx)
        /// The ad fixture in a new WebKit tab: which of the extension's stand-ins ran (its redirect of the adsense script).
        @MainActor func standIns(_ label: String) async throws -> String {
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, probe.app, probe.d, probe.w, "/adblock/ads.html", query: ["n": "copy-redirect-\(label)"])
          _ = try? await ctx.waitForJS(page, "window.__ads", timeout: 30)
          return (try await ctx.js(page, "JSON.stringify((window.__dnrStandIns || []).slice().sort())").string) ?? "[]"
        }
        let settled = try await standIns("settled")
        ctx.log("COPY-REDIRECT|settled, a new page: stand-ins \(settled)")
        try await probe.compile(1)
        let during = try await standIns("compiling")
        let stillCompiling = probe.host.compiling.contains(probe.id)
        ctx.log("COPY-REDIRECT|\(stillCompiling ? "compiling" : "landed"), a new page: stand-ins \(during)|copies \(probe.host.copyLog.suffix(6))")
        ctx.expect(settled.contains("adsense"), "settled: a new page runs the extension's stand-in", settled)
        ctx.expect(stillCompiling, "the new page was made while the extension's rules compiled")
        ctx.expect(during.contains("adsense"), "mid-compile: a new page runs the extension's stand-in too", during)
      }

      s.test("rule list copies: an extension disabled, then one removed, while its copies are on WebKit pages stops blocking there (a new page made while its rules compile)",
             timeout: 900, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let probe = try await Self.copyProbe(ctx)
        let extensions = ctx.engine.extensions
        /// A new WebKit tab made while the extension's rules compile (on macOS 15, any new tab: Dew gives every one the
        /// copies there, WebKit none): the page.
        @MainActor func pageWhileCompiling(_ n: Int) async throws -> any BrowserHandle {
          if !WebKitRuleListCopies.givesEveryNewPage { try await probe.compile(n) }
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, probe.app, probe.d, probe.w, "/extension-matrix/light.html", query: ["n": "copy-off-\(n)"])
          return page
        }
        @MainActor func blocked(_ page: any BrowserHandle) async -> String {
          (try? await ctx.js(page, "fetch('/index.html?dew-copy-block=1&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked')"))?.string ?? "no answer"
        }
        // Disabled.
        let first = try await pageWhileCompiling(1)
        let firstBefore = await blocked(first)
        let compiling = probe.host.compiling.contains(probe.id)
        try await extensions.setEnabled(probe.id, enabled: false)
        try await ctx.waitUntil("the probe gone from WebKit", timeout: 30) { probe.host.statuses.first { $0.id == probe.id } == nil }
        await ctx.sleep(1)
        let firstAfter = await blocked(first)
        first.reload(ignoringCache: false)
        await ctx.sleep(2)
        let firstReloaded = await blocked(first)
        ctx.log("COPY-OFF|disabled (\(compiling ? "while compiling" : "after landing")): the page blocked before \(firstBefore), after \(firstAfter), reloaded \(firstReloaded)")
        ctx.expectEqual(firstBefore, "blocked", "a new page made mid-compile blocks with the copy")
        ctx.expectEqual(firstAfter, "goes", "disabled: the copy's rules stop on that page")
        ctx.expectEqual(firstReloaded, "goes", "disabled: and after its reload")
        // Removed.
        try await extensions.setEnabled(probe.id, enabled: true)
        try await ctx.waitUntil("the probe back in WebKit", timeout: 60) { probe.host.statuses.first { $0.id == probe.id }?.loaded == true }
        try await probe.settle()
        let second = try await pageWhileCompiling(2)
        let secondBefore = await blocked(second)
        try await extensions.uninstall(probe.id)
        try await ctx.waitUntil("the probe gone from WebKit", timeout: 30) { probe.host.statuses.first { $0.id == probe.id } == nil }
        await ctx.sleep(1)
        let secondAfter = await blocked(second)
        let (_, fresh) = try await WebKitRoutingE2ESuites.open(ctx, probe.app, probe.d, probe.w, "/extension-matrix/light.html", query: ["n": "copy-off-new"])
        let freshAfter = await blocked(fresh)
        ctx.log("COPY-OFF|removed: the page blocked before \(secondBefore), after \(secondAfter); a page made after \(freshAfter)")
        ctx.expectEqual(secondBefore, "blocked", "a new page made mid-compile blocks with the copy")
        ctx.expectEqual(secondAfter, "goes", "removed: the copy's rules stop on that page")
        ctx.expectEqual(freshAfter, "goes", "removed: a page made after gets no copy")
      }

      s.test("rule list copies: new WebKit tabs keep another blocker's rules while a big extension is installed, and while it's removed (a small blocker on; each new tab's own requests, every few seconds)",
             timeout: 1500, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let fm = FileManager.default
        let extensions = ctx.engine.extensions
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "windows-first"])
        let host = try await Self.host(ctx, app)
        // The small blocker: one rule, `dew-other=b`.
        let small = fm.temporaryDirectory.appending(path: "e2e-windows-small-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: small, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: small) }
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew small blocker", "version": "1.0",
                                                    "permissions": ["declarativeNetRequest"], "host_permissions": ["<all_urls>"],
                                                    "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules.json"]]]] as [String: Any])
          .write(to: small.appending(path: "manifest.json"))
        try JSONSerialization.data(withJSONObject: [["id": 1, "priority": 1, "action": ["type": "block"],
                                                     "condition": ["urlFilter": "dew-other=b", "resourceTypes": ["xmlhttprequest"]]]])
          .write(to: small.appending(path: "rules.json"))
        let smallID = try await extensions.loadUnpacked(at: small)
        ctx.onCleanup { try? await extensions.uninstall(smallID) }
        await extensions.refresh()
        try await ctx.waitUntil("the small blocker in WebKit", timeout: 60) { host.statuses.first { $0.id == smallID }?.loaded == true }
        var n = 0
        /// A new WebKit tab: what its requests meet (the small blocker's `b`, the big extension's `a`).
        @MainActor func newTab() async throws -> String {
          n += 1
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "windows-\(n)"])
          return (try? await ctx.js(page, """
            Promise.all(['b', 'a'].map((x) => fetch('/index.html?' + (x === 'b' ? 'dew-other=b' : 'dew-copy-block=1') + '&t=' + Math.random(), { cache: 'no-store' })
              .then(() => x + ' goes', () => x + ' blocked'))).then((r) => r.join(', '))
            """))?.string ?? "no answer"
        }
        try await ctx.waitUntil("the small blocker on new tabs", timeout: 120, poll: 2) { try await newTab().hasPrefix("b blocked") }
        // The big extension (the copy probe's folder: 25,000 rules, a block of `dew-copy-block=1`).
        let big = fm.temporaryDirectory.appending(path: "e2e-windows-big-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.copyItem(at: try ctx.checkoutFile("Tests/Fixtures/extension/dnr-redirect-probe"), to: big)
        ctx.onCleanup { try? fm.removeItem(at: big) }
        let manifestURL = big.appending(path: "manifest.json")
        var manifest = try ctx.unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any], "its manifest")
        manifest["name"] = "Dew big extension"
        var resources = (manifest["declarative_net_request"] as? [String: Any])?["rule_resources"] as? [[String: Any]] ?? []
        resources.append(["id": "filler", "enabled": true, "path": "filler.json"])
        manifest["declarative_net_request"] = ["rule_resources": resources]
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
        let rulesURL = big.appending(path: "rules.json")
        var rules = try ctx.unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: rulesURL)) as? [[String: Any]], "its rules")
        rules.append(["id": 50, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "dew-copy-block=1", "resourceTypes": ["xmlhttprequest"]]])
        try JSONSerialization.data(withJSONObject: rules).write(to: rulesURL)
        let filler = (0..<25_000).map { i -> [String: Any] in
          var condition: [String: Any] = ["urlFilter": "||ad\(i).example^*/banner\(i % 97)*", "domainType": "thirdParty"]
          if i % 3 == 0 { condition["initiatorDomains"] = (0..<4).map { "site\((i + $0 * 7919) % 5000).example" } }
          if i % 3 == 1 { condition["excludedInitiatorDomains"] = (0..<4).map { "site\((i + $0 * 104_729) % 5000).example" } }
          return ["id": 1000 + i, "priority": 1, "action": ["type": "block"], "condition": condition]
        }
        try JSONSerialization.data(withJSONObject: filler).write(to: big.appending(path: "filler.json"))
        /// New tabs every few seconds for `seconds` (or until `done`): each one's results, with when.
        @MainActor func window(_ label: String, seconds: Double, until done: (String) -> Bool = { _ in false }) async throws -> [String] {
          let started = Date()
          var seen: [String] = []
          while Date().timeIntervalSince(started) < seconds {
            let result = try await newTab()
            seen.append(String(format: "%.0f s %@", Date().timeIntervalSince(started), result))
            if done(result) { break }
            await ctx.sleep(1)
          }
          let lost = seen.filter { $0.contains("b goes") }.count
          ctx.log("WINDOWS|\(label)|\(seen.count) new tabs, \(lost) without the small blocker's rule|\(seen.joined(separator: " / "))|copies \(host.copyLog.suffix(6))")
          return seen
        }
        // Installed: tabs until the big extension blocks on a new tab (its first compile landed), 5 minutes at most.
        let bigID = try await extensions.loadUnpacked(at: big)
        ctx.onCleanup { try? await extensions.uninstall(bigID) }
        await extensions.refresh()
        try await ctx.waitUntil("the big extension in WebKit", timeout: 60) { host.statuses.first { $0.id == bigID }?.loaded == true }
        let installing = try await window("installed", seconds: 300) { $0.contains("a blocked") }
        // Settled.
        try await ctx.waitUntil("the big extension blocks on new tabs", timeout: 300, poll: 2) { try await newTab().contains("a blocked") }
        await ctx.sleep(5)
        // Removed: tabs for a minute.
        try await extensions.uninstall(bigID)
        let removing = try await window("removed", seconds: 60)
        let lostInstalling = installing.filter { $0.contains("b goes") }.count, lostRemoving = removing.filter { $0.contains("b goes") }.count
        ctx.expect(lostInstalling == 0, "while the big extension installs, new tabs keep the small blocker's rule", "\(lostInstalling) of \(installing.count) without it")
        ctx.expect(lostRemoving == 0, "while the big extension is removed, new tabs keep the small blocker's rule", "\(lostRemoving) of \(removing.count) without it")
      }

      s.test("relay at install: a big extension whose first compile outlasts the relay's tries still gets its dynamic rules onto WebKit pages: the state goes again when the compile writes its list (macOS 15, where WebKit turns rules changes away while it compiles)",
             timeout: 2400, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "e2e-big-first-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew big first compile", "version": "1.0",
                                                    "permissions": ["declarativeNetRequest"], "host_permissions": ["<all_urls>"],
                                                    "background": ["service_worker": "bg.js"],
                                                    "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules.json"]]]] as [String: Any])
          .write(to: folder.appending(path: "manifest.json"))
        // 60,000 rules matching nothing, kept to or off sites (WebKit's compile of them takes minutes on a macOS 15 VM).
        let filler = (0..<60_000).map { i -> [String: Any] in
          var condition: [String: Any] = ["urlFilter": "||ad\(i).example^*/banner\(i % 97)*", "domainType": "thirdParty"]
          if i % 3 == 0 { condition["initiatorDomains"] = (0..<4).map { "site\((i + $0 * 7919) % 5000).example" } }
          if i % 3 == 1 { condition["excludedInitiatorDomains"] = (0..<4).map { "site\((i + $0 * 104_729) % 5000).example" } }
          return ["id": 1000 + i, "priority": 1, "action": ["type": "block"], "condition": condition]
        }
        try JSONSerialization.data(withJSONObject: filler).write(to: folder.appending(path: "rules.json"))
        try Data("""
          chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: [78], addRules: [{ id: 78, priority: 1, action: { type: 'block' },
            condition: { urlFilter: 'dew-big-first=d', resourceTypes: ['xmlhttprequest'] } }] });
          """.utf8).write(to: folder.appending(path: "bg.js"))
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "big-first-first"])
        let host = try await Self.host(ctx, app)
        let extensions = ctx.engine.extensions
        let installed = Date()
        let id = try await extensions.loadUnpacked(at: folder)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the extension in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        var n = 0, landed: Double?
        while Date().timeIntervalSince(installed) < 1800, landed == nil {
          n += 1
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "big-first-\(n)"])
          let result = (try? await ctx.js(page, "fetch('/index.html?dew-big-first=d&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked')"))?.string
          if result == "blocked" { landed = Date().timeIntervalSince(installed) } else { await ctx.sleep(20) }
        }
        let lines = host.relayConnects.filter { $0.contains(id) }.map { $0.replacingOccurrences(of: id, with: "") }
        let busy = (host.relayAnswerHistory[id] ?? []).compactMap { (($0["report"] as? [String: Any])?["busyRetries"] as? NSNumber)?.intValue }.reduce(0, +)
        ctx.log("BIG-FIRST|macOS \(ProcessInfo.processInfo.operatingSystemVersionString)|its dynamic rule on new WebKit tabs \(landed.map { String(format: "%.0f s", $0) } ?? "not in 30 minutes") after the install|busy retries \(busy)|gave up \(lines.filter { $0.contains("gave up") }.count)|sent again at the compile \(lines.filter { $0.contains("its compile landed") }.count)|relay \(lines.suffix(30).joined(separator: "; "))")
        ctx.expect(landed != nil, "its dynamic rule reaches WebKit pages", "not in 30 minutes")
      }

      s.test("relay give-up (run with DEW_E2E_RELAY_FAIL_CALLS=8 and DEW_E2E_RELAY_BUSY_WAITS=none): a state turned away as busy past Dew's tries is given up, goes again when the extension's compiled list is next written and at its next change, and lands",
             timeout: 2400, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        guard WebKitExtensionHost.testFailCalls == 8, WebKitExtensionHost.testBusyWaits?.isEmpty == true else {
          try ctx.skip("needs DEW_E2E_RELAY_FAIL_CALLS=8 and DEW_E2E_RELAY_BUSY_WAITS=none in the app's environment")
        }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "e2e-give-up-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew give-up probe", "version": "1.0",
                                                    "permissions": ["declarativeNetRequest"], "host_permissions": ["<all_urls>"],
                                                    "action": ["default_popup": "popup.html"], "background": ["service_worker": "bg.js"],
                                                    "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules.json"]]]] as [String: Any])
          .write(to: folder.appending(path: "manifest.json"))
        // 60,000 rules (a load compile of a minute or more), and a dynamic rule set by its worker as it starts.
        let filler = (0..<60_000).map { i -> [String: Any] in
          var condition: [String: Any] = ["urlFilter": "||ad\(i).example^*/banner\(i % 97)*", "domainType": "thirdParty"]
          if i % 3 == 0 { condition["initiatorDomains"] = (0..<4).map { "site\((i + $0 * 7919) % 5000).example" } }
          if i % 3 == 1 { condition["excludedInitiatorDomains"] = (0..<4).map { "site\((i + $0 * 104_729) % 5000).example" } }
          return ["id": 1000 + i, "priority": 1, "action": ["type": "block"], "condition": condition]
        }
        try JSONSerialization.data(withJSONObject: filler).write(to: folder.appending(path: "rules.json"))
        try Data("""
          chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: [79], addRules: [{ id: 79, priority: 1, action: { type: 'block' },
            condition: { urlFilter: 'dew-give-up=0', resourceTypes: ['xmlhttprequest'] } }] });
          """.utf8).write(to: folder.appending(path: "bg.js"))
        try Data("<!doctype html><meta charset=utf-8><p>give-up probe</p>".utf8).write(to: folder.appending(path: "popup.html"))
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "give-up-first"])
        let host = try await Self.host(ctx, app)
        let extensions = ctx.engine.extensions
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        let id = try await extensions.loadUnpacked(at: folder)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the probe in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        let lines = { host.relayConnects.filter { $0.contains(id) }.map { $0.replacingOccurrences(of: id, with: "") } }
        let count = { (text: String) in lines().filter { $0.contains(text) }.count }
        // Its state's rules call turned away 4 times in a row (Dew's tries): given up, while WebKit still compiles it.
        try await ctx.waitUntil("a state given up", timeout: 600, poll: 1) { count("gave up") >= 1 }
        // The compile writes its list: the state goes again (turned away 4 more times: given up again).
        try await ctx.waitUntil("the state again at its compile", timeout: 900, poll: 1) { count("its compile landed") >= 1 }
        try await ctx.waitUntil("given up again", timeout: 600, poll: 1) { count("gave up") >= 2 }
        let secondGiveUp = lines().count
        // Its next change: the state goes again, and lands (the turned-away calls used up).
        try await ctx.waitUntil("Dew lists the probe", timeout: 30) { system.model.info(id) != nil }
        system.togglePopup(id)
        try await ctx.waitUntil("the probe's popup", timeout: 30) { system.popup?.extensionID == id && system.popup?.handle != nil }
        let popup = try ctx.unwrap(system.popup?.handle, "the popup")
        try await ctx.waitUntil("the popup's chrome", timeout: 30) { (try? await ctx.js(popup, "!!(window.chrome && chrome.declarativeNetRequest)"))?.truthy == true }
        _ = try await ctx.js(popup, """
          (chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: [80], addRules: [{ id: 80, priority: 1, action: { type: 'block' },
            condition: { urlFilter: 'dew-give-up=1', resourceTypes: ['xmlhttprequest'] } }] }), true)
          """)
        await ctx.sleep(1)
        if system.popup?.extensionID == id { system.closePopup() }
        let sentOnChange = await WebKitExtensionMatrixE2ESuites.poll(60) { lines().dropFirst(secondGiveUp).contains { $0.contains("sent a state") } }
        var n = 0, landed = false
        let started = Date()
        while Date().timeIntervalSince(started) < 600, !landed {
          n += 1
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "give-up-\(n)"])
          let result = (try? await ctx.js(page, "Promise.all(['0', '1'].map((x) => fetch('/index.html?dew-give-up=' + x + '&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked'))).then((r) => r.join(','))"))?.string
          landed = result == "blocked,blocked"
          if !landed { await ctx.sleep(10) }
        }
        let busy = (host.relayAnswerHistory[id] ?? []).compactMap { (($0["report"] as? [String: Any])?["errors"] as? [String: Any])?.values.map { "\($0)" }.joined() }.filter { $0.contains("Failed to apply rules") }.count
        ctx.log("GIVE-UP|gave up \(count("gave up")) times|sent again at the compile \(count("its compile landed"))|sent on the next change \(sentOnChange)|applies turned away as busy \(busy)|landed \(landed) after \(Int(Date().timeIntervalSince(started))) s|relay \(lines().suffix(40).joined(separator: "; "))")
        ctx.expect(count("gave up") >= 2, "given up after Dew's tries (twice: at first, and after the state went again at the compile)")
        ctx.expect(count("its compile landed") >= 1, "after a give-up, its compiled list's next write sends the state again")
        ctx.expect(sentOnChange, "after a give-up, its next change sends the state again")
        ctx.expect(landed, "both of its dynamic rules reach WebKit pages")
        // After a failed dynamic step, the same state sent again (at the compile) isn't taken as applied: its dynamic
        // step runs, not skipped.
        let skippedAfterFailure = (host.relayAnswerHistory[id] ?? []).compactMap { $0["report"] as? [String: Any] }
          .filter { $0["superseded"] as? Bool != true }.contains { ($0["skipped"] as? [String] ?? []).contains("dynamic") }
        ctx.expect(!skippedAfterFailure, "no apply after a failed dynamic step left its dynamic rules out as applied already")
      }

      s.test("relay restarted: its background gone while a state's answer is due, Dew starts it again within seconds and the state lands",
             timeout: 600, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "e2e-relay-restart-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew relay restart probe", "version": "1.0",
                                                    "permissions": ["declarativeNetRequest"], "host_permissions": ["<all_urls>"],
                                                    "action": ["default_popup": "popup.html"], "background": ["service_worker": "bg.js"]] as [String: Any])
          .write(to: folder.appending(path: "manifest.json"))
        try Data("chrome.runtime.onInstalled.addListener(() => {});".utf8).write(to: folder.appending(path: "bg.js"))
        try Data("<!doctype html><meta charset=utf-8><p>relay restart probe</p>".utf8).write(to: folder.appending(path: "popup.html"))
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "relay-restart-first"])
        let host = try await Self.host(ctx, app)
        let extensions = ctx.engine.extensions
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        let id = try await extensions.loadUnpacked(at: folder)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the probe in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitUntil("its relay connected", timeout: 60) { host.connectedRelays.contains(id) }
        let lines = { host.relayConnects.filter { $0.contains(id) }.map { $0.replacingOccurrences(of: id, with: "") } }
        let mark = lines().count
        // A change whose apply is a compile of some seconds (3,000 dynamic rules), so its answer is still due when the
        // background goes.
        try await ctx.waitUntil("Dew lists the probe", timeout: 30) { system.model.info(id) != nil }
        system.togglePopup(id)
        try await ctx.waitUntil("the probe's popup", timeout: 30) { system.popup?.extensionID == id && system.popup?.handle != nil }
        let popup = try ctx.unwrap(system.popup?.handle, "the popup")
        try await ctx.waitUntil("the popup's chrome", timeout: 30) { (try? await ctx.js(popup, "!!(window.chrome && chrome.declarativeNetRequest)"))?.truthy == true }
        _ = try await ctx.js(popup, """
          (chrome.declarativeNetRequest.updateDynamicRules({ addRules: [{ id: 1, priority: 1, action: { type: 'block' },
            condition: { urlFilter: 'dew-restart=1', resourceTypes: ['xmlhttprequest'] } }].concat(Array.from({ length: 3000 }, (_, i) => ({
            id: 100 + i, priority: 1, action: { type: 'block' }, condition: { urlFilter: '||restart' + i + '.example^', domainType: 'thirdParty' } }))) }), true)
          """)
        await ctx.sleep(1)
        if system.popup?.extensionID == id { system.closePopup() }
        let answersBefore = host.relayAnswerHistory[id]?.count ?? 0
        try await ctx.waitUntil("the change sent to its relay", timeout: 60, poll: 0.05) { lines().dropFirst(mark).contains { $0.contains("sent a state") } }
        // Its background gone (its process ended) while that state's answer is due.
        let context = try ctx.unwrap(host.context(for: id), "its WebKit context")
        let backgroundView = NSSelectorFromString("_backgroundWebView"), kill = NSSelectorFromString("_killWebContentProcessAndResetState")
        guard context.responds(to: backgroundView), let view = context.perform(backgroundView)?.takeUnretainedValue() as? WKWebView,
              view.responds(to: kill) else { try ctx.skip("this WebKit gives no look at an extension's background") }
        let dueAtKill = (host.relayAnswerHistory[id]?.count ?? 0) == answersBefore
        let killed = Date()
        _ = view.perform(kill)
        let gone = await WebKitExtensionMatrixE2ESuites.poll(20) { lines().dropFirst(mark).contains { $0.contains("disconnected") } }
        let back = await WebKitExtensionMatrixE2ESuites.poll(60) { host.connectedRelays.contains(id) && lines().dropFirst(mark).contains { $0.contains("taken") } }
        let backAfter = Date().timeIntervalSince(killed)
        let answered = await WebKitExtensionMatrixE2ESuites.poll(120) {
          (host.relayAnswerHistory[id] ?? []).dropFirst(answersBefore).contains { $0["applied"] as? Bool == true && ($0["report"] as? [String: Any])?["superseded"] as? Bool != true }
        }
        let answeredAfter = Date().timeIntervalSince(killed)
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "relay-restart-after"])
        let fetched = (try? await ctx.js(page, "fetch('/index.html?dew-restart=1&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked')"))?.string ?? "-"
        ctx.log("RELAY-RESTART|answer due at the kill \(dueAtKill)|port gone \(gone)|relay back \(back) after \(Int(backAfter)) s|answered \(answered) after \(Int(answeredAfter)) s|its rule on a new WebKit page: \(fetched)|starts \(host.relayWakes.filter { $0.contains(id) }.suffix(10))|relay \(lines().dropFirst(mark).suffix(30).joined(separator: "; "))")
        ctx.expect(dueAtKill, "the background went while the state's answer was due (else the row checked nothing)")
        ctx.expect(gone, "its relay's port went with its background")
        ctx.expect(back && backAfter < 20, "Dew started its relay again within seconds of its background going (\(Int(backAfter)) s)")
        ctx.expect(answered && answeredAfter < 60, "the state sent before its background went is answered once the relay is back (\(Int(answeredAfter)) s)")
        ctx.expectEqual(fetched, "blocked", "its dynamic rule reaches a new WebKit page")
      }

      s.test("relay idle: a relay stays loaded through 5 idle minutes (no drop, no start, one process), in the pool and store of its profile's pages",
             timeout: 600, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "e2e-relay-idle-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew relay idle probe", "version": "1.0",
                                                    "permissions": ["declarativeNetRequest"], "host_permissions": ["<all_urls>"],
                                                    "background": ["service_worker": "bg.js"]] as [String: Any])
          .write(to: folder.appending(path: "manifest.json"))
        try Data("chrome.runtime.onInstalled.addListener(() => {});".utf8).write(to: folder.appending(path: "bg.js"))
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "relay-idle"])
        let pageView = try ctx.unwrap((page as? WebKitBrowserHandle)?.webView, "the WebKit page's view")
        let host = try await Self.host(ctx, app)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: folder)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the probe in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitUntil("its relay connected", timeout: 60) { host.connectedRelays.contains(id) }
        try await ctx.waitUntil("its first state answered", timeout: 120) { host.relayAnswerHistory[id]?.isEmpty == false }
        let context = try ctx.unwrap(host.context(for: id), "its WebKit context")
        let backgroundView = NSSelectorFromString("_backgroundWebView")
        guard context.responds(to: backgroundView), let view = context.perform(backgroundView)?.takeUnretainedValue() as? WKWebView else {
          try ctx.skip("this WebKit gives no look at an extension's background")
        }
        let process = { (view.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0 }
        let processAtStart = process()
        let lines = { host.relayConnects.filter { $0.contains(id) }.map { $0.replacingOccurrences(of: id, with: "") } }
        let mark = lines().last
        func since() -> [String] {
          let all = lines()
          guard let mark, let i = all.lastIndex(of: mark) else { return all }
          return Array(all[(i + 1)...])
        }
        // Past WebKit's unload: a background that hasn't posted on its ports for 2 minutes goes at its next 30 s check.
        await ctx.sleep(330)
        let after = since()
        let dropped = after.filter { $0.contains("disconnected") || $0.contains("let go") }
        let started = after.filter { $0.contains("taken") }
        ctx.log("RELAY-IDLE|process \(processAtStart) then \(process())|lines after the first answer: \(after.count)|" + after.suffix(8).joined(separator: " | "))
        ctx.expect(processAtStart != 0, "its background has a process")
        ctx.expect(dropped.isEmpty, "its relay's port stayed open (\(dropped.count) drops)")
        ctx.expect(started.isEmpty, "no new relay port was taken (\(started.count))")
        ctx.expectEqual(process(), processAtStart, "its background is the same process")
        ctx.expect(view.configuration.processPool === pageView.configuration.processPool, "its background is in the pool of the profile's pages")
        ctx.expect(view.configuration.websiteDataStore === pageView.configuration.websiteDataStore, "its background uses the profile's store")
        ctx.expect(view.configuration.websiteDataStore.isPersistent, "its background's store is the profile's persistent one")
      }

      s.test("relay port guard: an extension's frame on a WebKit page has no native messaging, and its own page without Dew's shim can't take the relay's port, neither while the relay holds it nor in the moments after it goes",
             timeout: 600, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "e2e-port-guard-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew port guard probe", "version": "1.0",
                                                    "permissions": ["declarativeNetRequest"], "host_permissions": ["<all_urls>"],
                                                    "background": ["service_worker": "bg.js"],
                                                    "web_accessible_resources": [["resources": ["outer.html", "outer.js"], "matches": ["<all_urls>"]]]] as [String: Any])
          .write(to: folder.appending(path: "manifest.json"))
        let files = [
          "bg.js": "chrome.runtime.onInstalled.addListener(() => {});",
          // Web-accessible (Dew's shim first): says what it has, then frames the extension's other page, which isn't.
          "outer.html": "<!doctype html><meta charset=utf-8><p>outer</p><script src=outer.js></script>",
          "outer.js": """
            top.postMessage({ dewGuard: 'outer', connectNative: typeof chrome.runtime.connectNative, sendNativeMessage: typeof chrome.runtime.sendNativeMessage }, '*');
            const inner = document.createElement('iframe'); inner.src = chrome.runtime.getURL('inner.html'); document.body.appendChild(inner);
            """,
          // Not web-accessible: no shim, WebKit's own chrome. On the page's word, asks for the relay's port.
          "inner.html": "<!doctype html><meta charset=utf-8><p>inner</p><script src=inner.js></script>",
          "inner.js": """
            addEventListener('message', (e) => {
              if (e.data !== 'connect') return;
              let held = true;
              const port = chrome.runtime.connectNative('dew');
              port.onDisconnect.addListener(() => { held = false; top.postMessage({ dewGuard: 'refused' }, '*'); });
              setTimeout(() => { if (held) top.postMessage({ dewGuard: 'held' }, '*'); }, 3000);
            });
            top.postMessage({ dewGuard: 'inner', connectNative: typeof chrome.runtime.connectNative }, '*');
            """,
        ]
        for (name, text) in files { try Data(text.utf8).write(to: folder.appending(path: name)) }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "port-guard"])
        let host = try await Self.host(ctx, app)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: folder)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the probe in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitUntil("its relay connected", timeout: 60) { host.connectedRelays.contains(id) }
        // The page loads again, so its document runs the extension (one open before it loaded may not).
        page.reload(ignoringCache: false)
        try await ctx.waitForJS(page, "document.readyState === 'complete'", timeout: 15)
        ctx.expectEqual(page.pageEngine, .webkit, "a listed page: WebKit")
        // Set up again if the page's document is replaced meanwhile (Dew can load it again as the extension's rules come).
        var setups = 0
        @MainActor func setUpPage() async {
          guard (try? await ctx.js(page, "Array.isArray(window.__guard)"))?.truthy != true else { return }
          setups += 1
          _ = try? await ctx.js(page, """
            (window.__guard = [], window.addEventListener('message', (e) => { if (e.data && e.data.dewGuard) window.__guard.push(e.data); }),
             (() => { const f = document.createElement('iframe'); f.src = 'chrome-extension://\(id)/outer.html'; document.body.appendChild(f); })(), true)
            """)
        }
        await setUpPage()
        @MainActor func said(_ kind: String) async -> [JSONValue] {
          ((try? await ctx.js(page, "window.__guard || []"))?.array ?? []).filter { $0["dewGuard"].string == kind }
        }
        let both = await WebKitExtensionMatrixE2ESuites.poll(30) {
          await setUpPage()
          let outer = await said("outer"), inner = await said("inner")
          return !outer.isEmpty && !inner.isEmpty
        }
        if !both, let webkit = page as? WebKitBrowserHandle {
          let frames = (try? await ctx.js(page, "JSON.stringify([...document.querySelectorAll('iframe')].map((f) => f.src))"))?.string ?? "-"
          let posted = (try? await ctx.js(page, "JSON.stringify(window.__guard || null)"))?.string ?? "-"
          ctx.log("PORT-GUARD|set up \(setups) times; frames \(frames); posted \(posted); its own frames Dew heard \(WebKitExtensionBridge.shared.ownFrames(of: id, on: webkit).count); clone pages \(host.cloneFolder(of: id).flatMap { WebKitExtensionClone.framePages(in: $0) }.map { "\($0)" } ?? "-")")
        }
        try ctx.require(both, "both of the extension's frames said what they have")
        let outer = await said("outer").first ?? .null
        ctx.expectEqual(outer["connectNative"].string, "undefined", "no connectNative in the extension's frame with Dew's shim")
        ctx.expectEqual(outer["sendNativeMessage"].string, "undefined", "no sendNativeMessage there")
        let inner = await said("inner").first ?? .null
        guard inner["connectNative"].string == "function" else { try ctx.skip("WebKit gives the extension's page no connectNative: nothing to guard") }
        let lines = { host.relayConnects.filter { $0.contains(id) }.map { $0.replacingOccurrences(of: id, with: "") } }
        @MainActor func connect() async throws -> String {
          let before = await said("refused").count + said("held").count
          _ = try await ctx.js(page, "(document.querySelector('iframe[src^=\"chrome-extension:\"]').contentWindow.frames[0].postMessage('connect', '*'), true)")
          try await ctx.waitUntil("the page's answer", timeout: 10) { await said("refused").count + said("held").count > before }
          return await said("held").count > 0 ? "held" : "refused"
        }
        // While the relay holds the port.
        let mark = lines().count
        ctx.expectEqual(try await connect(), "refused", "the extension's own page can't take the port while the relay holds it")
        ctx.expect(lines().dropFirst(mark).contains { $0.contains("refused: a relay is connected") }, "refused as a second port", lines().suffix(5).joined(separator: "; "))
        // The relay gone (its background's process ended): before Dew starts it again, the page asks first.
        let context = try ctx.unwrap(host.context(for: id), "its WebKit context")
        let backgroundView = NSSelectorFromString("_backgroundWebView"), kill = NSSelectorFromString("_killWebContentProcessAndResetState")
        guard context.responds(to: backgroundView), let view = context.perform(backgroundView)?.takeUnretainedValue() as? WKWebView,
              view.responds(to: kill) else { try ctx.skip("this WebKit gives no look at an extension's background") }
        let killMark = lines().count
        _ = view.perform(kill)
        try await ctx.waitUntil("its port gone", timeout: 20, poll: 0.02) { lines().dropFirst(killMark).contains { $0.contains("disconnected") } }
        let afterGone = try await connect()
        ctx.expectEqual(afterGone, "refused", "the extension's own page can't take the port before Dew starts the relay")
        ctx.expect(lines().dropFirst(killMark).contains { $0.contains("refused: not after a start of Dew's") }, "refused as not after a start", lines().suffix(8).joined(separator: "; "))
        ctx.expectEqual(lines().dropFirst(killMark).filter { $0.contains("taken") }.count, 0, "and nothing took it meanwhile")
        // (Whether Dew's start then brings the relay back is the relay-restart row's: with the extension's frames in the
        // page when its background's process ends, WebKit can stop answering starts, a known limit.)
      }

      s.test("relay after a quick toggle: an extension turned off and straight back on gets its next change onto WebKit pages within a minute",
             timeout: 600, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "e2e-quick-toggle-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew quick toggle probe", "version": "1.0",
                                                    "permissions": ["declarativeNetRequest"], "host_permissions": ["<all_urls>"],
                                                    "action": ["default_popup": "popup.html"], "background": ["service_worker": "bg.js"]] as [String: Any])
          .write(to: folder.appending(path: "manifest.json"))
        try Data("chrome.runtime.onInstalled.addListener(() => {});".utf8).write(to: folder.appending(path: "bg.js"))
        try Data("<!doctype html><meta charset=utf-8><p>quick toggle probe</p>".utf8).write(to: folder.appending(path: "popup.html"))
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "quick-toggle-first"])
        let host = try await Self.host(ctx, app)
        let extensions = ctx.engine.extensions
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        let id = try await extensions.loadUnpacked(at: folder)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the probe in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitUntil("its relay connected", timeout: 60) { host.connectedRelays.contains(id) }
        let lines = { host.relayConnects.filter { $0.contains(id) }.map { $0.replacingOccurrences(of: id, with: "") } }
        @MainActor func change(_ rule: String) async throws {
          try await ctx.waitUntil("Dew lists the probe", timeout: 30) { system.model.info(id) != nil }
          system.togglePopup(id)
          try await ctx.waitUntil("the probe's popup", timeout: 30) { system.popup?.extensionID == id && system.popup?.handle != nil }
          let popup = try ctx.unwrap(system.popup?.handle, "the popup")
          try await ctx.waitUntil("the popup's chrome", timeout: 30) { (try? await ctx.js(popup, "!!(window.chrome && chrome.declarativeNetRequest)"))?.truthy == true }
          _ = try await ctx.js(popup, "(chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: [9], addRules: [{ id: 9, priority: 1, action: { type: 'block' }, condition: { urlFilter: '\(rule)', resourceTypes: ['xmlhttprequest'] } }] }), true)")
          await ctx.sleep(1)
          if system.popup?.extensionID == id { system.closePopup() }
        }
        let applied = { (after: Int) in (host.relayAnswerHistory[id] ?? []).dropFirst(after).contains { $0["applied"] as? Bool == true && ($0["report"] as? [String: Any])?["superseded"] as? Bool != true } }
        // A guard for the toggle path (a common action): it passes with the relay taken only from a loaded copy and without
        // (a toggle's unload comes from a sync, not from inside the old relay's answer, as the mend's does).
        // Its relay busy with a first change, then off and straight back on.
        var answers = host.relayAnswerHistory[id]?.count ?? 0
        try await change("dew-toggle=0")
        try await ctx.waitUntil("its first change applied", timeout: 120, poll: 0.5) { applied(answers) }
        try await extensions.setEnabled(id, enabled: false)
        try await ctx.waitUntil("the probe gone from WebKit", timeout: 60) { host.statuses.first { $0.id == id } == nil }
        await ctx.sleep(2)
        let mark = lines().count
        try await extensions.setEnabled(id, enabled: true)
        try await ctx.waitUntil("the probe back in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        answers = host.relayAnswerHistory[id]?.count ?? 0
        let changed = Date()
        try await change("dew-toggle=1")
        let landed = await WebKitExtensionMatrixE2ESuites.poll(240) {
          (host.relayAnswerHistory[id] ?? []).dropFirst(answers).contains { answer in
            answer["applied"] as? Bool == true && ((answer["report"] as? [String: Any])?["dynamicRules"] as? NSNumber)?.intValue ?? 0 >= 1
          }
        }
        let took = Date().timeIntervalSince(changed)
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "quick-toggle-after"])
        let fetched = (try? await ctx.js(page, "fetch('/index.html?dew-toggle=1&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked')"))?.string ?? "-"
        ctx.log("QUICK-TOGGLE|its change applied \(landed) after \(Int(took)) s|on a new WebKit page: \(fetched)|relay \(lines().dropFirst(mark).prefix(24).joined(separator: "; "))")
        ctx.expect(landed && took < 60, "its change after the toggle is applied within 60 s", "\(Int(took)) s")
        ctx.expectEqual(fetched, "blocked", "its rule reaches a new WebKit page")
      }

      s.test("relay in order: ten changes in quick succession (each its own read and send) leave WebKit with the last one only, and a refused script among good ones leaves the good ones registered",
             timeout: 900, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "e2e-relay-order-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew relay order probe", "version": "1.0",
                                                    "permissions": ["declarativeNetRequest", "scripting"], "host_permissions": ["<all_urls>"],
                                                    "action": ["default_popup": "popup.html"], "background": ["service_worker": "bg.js"]] as [String: Any])
          .write(to: folder.appending(path: "manifest.json"))
        try Data("chrome.runtime.onInstalled.addListener(() => {});".utf8).write(to: folder.appending(path: "bg.js"))
        try Data("<!doctype html><meta charset=utf-8><p>relay order probe</p>".utf8).write(to: folder.appending(path: "popup.html"))
        try Data("document.documentElement.dataset.dewOrderA = '1';".utf8).write(to: folder.appending(path: "a.js"))
        try Data("document.documentElement.dataset.dewOrderB = '1';".utf8).write(to: folder.appending(path: "b.js"))
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "relay-order-first"])
        let host = try await Self.host(ctx, app)
        let extensions = ctx.engine.extensions
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        let id = try await extensions.loadUnpacked(at: folder)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the probe in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitUntil("its relay connected", timeout: 60) { host.connectedRelays.contains(id) }
        let lines = { host.relayConnects.filter { $0.contains(id) }.map { $0.replacingOccurrences(of: id, with: "") } }
        try await ctx.waitUntil("Dew lists the probe", timeout: 30) { system.model.info(id) != nil }
        system.togglePopup(id)
        try await ctx.waitUntil("the probe's popup", timeout: 30) { system.popup?.extensionID == id && system.popup?.handle != nil }
        let popup = try ctx.unwrap(system.popup?.handle, "the popup")
        try await ctx.waitUntil("the popup's chrome", timeout: 30) { (try? await ctx.js(popup, "!!(window.chrome && chrome.declarativeNetRequest && chrome.scripting)"))?.truthy == true }
        // Ten changes 450 ms apart (past the 400 ms a burst is read after): rule 9 blocks `dew-order=N` for each N in turn,
        // with 20,000 other rules, so each apply is a compile of seconds and later changes come while one runs.
        let mark = lines().count
        let filler = "Array.from({ length: 20000 }, (_, i) => ({ id: 100 + i, priority: 1, action: { type: 'block' }, condition: { urlFilter: '||order' + i + '.example^*/banner' + (i % 97) + '*', domainType: 'thirdParty' } }))"
        for n in 1...10 {
          _ = try await ctx.js(popup, "(chrome.declarativeNetRequest.getDynamicRules().then((all) => chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: all.map((r) => r.id), addRules: [{ id: 9, priority: 1, action: { type: 'block' }, condition: { urlFilter: 'dew-order=\(n)', resourceTypes: ['xmlhttprequest'] } }].concat(\(filler)) })), true)")
          await ctx.sleep(0.45)
        }
        // A file the WebKit copy doesn't have (written after its clone was made; Chromium reads the folder as it is): its
        // script WebKit refuses, between two it takes.
        try Data("document.documentElement.dataset.dewOrderLate = '1';".utf8).write(to: folder.appending(path: "late.js"))
        _ = try await ctx.js(popup, """
          (chrome.scripting.registerContentScripts([
            { id: 'a', matches: ['<all_urls>'], js: ['a.js'], runAt: 'document_start' },
            { id: 'late', matches: ['<all_urls>'], js: ['late.js'], runAt: 'document_start' },
            { id: 'b', matches: ['<all_urls>'], js: ['b.js'], runAt: 'document_start' }]).then(() => 'ok', (e) => String(e)), true)
          """)
        await ctx.sleep(1)
        if system.popup?.extensionID == id { system.closePopup() }
        // Settled: every state sent answered, nothing read or compiling, and no new relay line, for 5 s. Quiet lines
        // alone aren't enough: WebKit can take seconds over one step (its content scripts) with states queued behind it.
        // An apply still running after 5 minutes fails the row as that, naming its open step: what WebKit holds then is
        // no word on the order.
        var settledCount = lines().count, quietSince = Date(), settled = false
        let started = Date()
        while Date().timeIntervalSince(started) < 300 {
          await ctx.sleep(1)
          if lines().count != settledCount || host.relayBusy(id) { (settledCount, quietSince) = (lines().count, Date()) }
          if Date().timeIntervalSince(quietSince) > 5 { settled = true; break }
        }
        try ctx.require(settled, "the relay settled within 5 minutes (its last apply ended)",
                        "its open step: \(lines().dropFirst(mark).last { $0.contains(" step ") } ?? "none")")
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "relay-order-after"])
        let fetches = (try? await ctx.js(page, "Promise.all([1, 9, 10].map((n) => fetch('/index.html?dew-order=' + n + '&t=' + Math.random(), { cache: 'no-store' }).then(() => n + ' goes', () => n + ' blocked'))).then((r) => r.join(', '))"))?.string ?? "-"
        let scripts = (try? await ctx.js(page, "[document.documentElement.dataset.dewOrderA || '-', document.documentElement.dataset.dewOrderLate || '-', document.documentElement.dataset.dewOrderB || '-'].join(',')"))?.string ?? "-"
        let reports = (host.relayAnswerHistory[id] ?? []).compactMap { $0["report"] as? [String: Any] }.filter { $0["superseded"] as? Bool != true }
        let refusedScripts = reports.compactMap { ($0["refused"] as? [String: Any])?["scripts"] as? NSNumber }.map(\.intValue).max() ?? 0
        let sends = lines().dropFirst(mark).filter { $0.contains("sent a state") }.count
        let againAfter = lines().dropFirst(mark).filter { $0.contains("one in flight, again after it") }.count
        let superseded = (host.relayAnswerHistory[id] ?? []).filter { ($0["report"] as? [String: Any])?["superseded"] as? Bool == true }.count
        let reasons = Set(reports.flatMap { ($0["refusals"] as? [[String: Any]] ?? []).compactMap { ($0["reason"] as? String).map { String($0.prefix(140)) } } })
        let calls = reports.compactMap { ($0["ruleCalls"] as? NSNumber)?.intValue }
        ctx.log("RELAY-ORDER|rules calls per apply \(calls)|refusal reasons \(reasons.sorted().prefix(4))")
        for report in reports where ((report["ruleCalls"] as? NSNumber)?.intValue ?? 0) > 1 {
          let held = ((report["held"] as? [String: Any])?["dynamic"] as? [String: Any])?["count"] ?? "-"
          ctx.log("RELAY-ORDER|an apply of \(report["ruleCalls"] ?? "-") calls: ms \(report["ms"] ?? "-")|sent dynamic \(report["dynamicRules"] ?? "-")|refused \(report["refused"] ?? "-")|WebKit then held \(held)")
        }
        ctx.log("RELAY-ORDER|sent \(sends) states, reads again after one in flight \(againAfter), superseded \(superseded)|on a new WebKit page: \(fetches)|scripts a,late,b: \(scripts)|refused scripts \(refusedScripts)|relay \(lines().dropFirst(mark).suffix(20).joined(separator: "; "))")
        ctx.expect(sends >= 2, "the changes went as more than one state (else the row checked no ordering)", "\(sends)")
        ctx.expect(againAfter + superseded > 0, "some changes came while a read or an apply was under way (else the row checked no overlap)", "again after \(againAfter), superseded \(superseded)")
        ctx.expectEqual(fetches, "1 goes, 9 goes, 10 blocked", "WebKit ends with the last change only")
        ctx.expect(refusedScripts == 1, "WebKit refused the script whose file its copy lacks (else the row checked nothing)", "\(refusedScripts)")
        ctx.expectEqual(scripts, "1,-,1", "the two good scripts run on a new WebKit page, the refused one doesn't")
      }

      s.test("relay under WebKit's rule cap: a full replace of 20,000 dynamic rules lands in two calls (all removed, then all added), not halved",
             timeout: 1200, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "e2e-relay-cap-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew relay cap probe", "version": "1.0",
                                                    "permissions": ["declarativeNetRequest"], "host_permissions": ["<all_urls>"],
                                                    "action": ["default_popup": "popup.html"], "background": ["service_worker": "bg.js"]] as [String: Any])
          .write(to: folder.appending(path: "manifest.json"))
        try Data("chrome.runtime.onInstalled.addListener(() => {});".utf8).write(to: folder.appending(path: "bg.js"))
        try Data("<!doctype html><meta charset=utf-8><p>relay cap probe</p>".utf8).write(to: folder.appending(path: "popup.html"))
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "relay-cap-first"])
        let host = try await Self.host(ctx, app)
        let extensions = ctx.engine.extensions
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        let id = try await extensions.loadUnpacked(at: folder)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the probe in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitUntil("its relay connected", timeout: 60) { host.connectedRelays.contains(id) }
        try await ctx.waitUntil("Dew lists the probe", timeout: 30) { system.model.info(id) != nil }
        system.togglePopup(id)
        try await ctx.waitUntil("the probe's popup", timeout: 30) { system.popup?.extensionID == id && system.popup?.handle != nil }
        let popup = try ctx.unwrap(system.popup?.handle, "the popup")
        try await ctx.waitUntil("the popup's chrome", timeout: 30) { (try? await ctx.js(popup, "!!(window.chrome && chrome.declarativeNetRequest)"))?.truthy == true }
        /// Every dynamic rule replaced by 20,001 new ones (ids from `base`), rule `marker` blocking `dew-cap=marker`.
        @MainActor func replace(base: Int, marker: String) async throws {
          _ = try await ctx.js(popup, """
            (chrome.declarativeNetRequest.getDynamicRules().then((all) => chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: all.map((r) => r.id),
              addRules: [{ id: \(base), priority: 1, action: { type: 'block' }, condition: { urlFilter: 'dew-cap=\(marker)', resourceTypes: ['xmlhttprequest'] } }]
                .concat(Array.from({ length: 20000 }, (_, i) => ({ id: \(base) + 1 + i, priority: 1, action: { type: 'block' }, condition: { urlFilter: '||cap\(marker)' + i + '.example^' } }))) })), true)
            """)
        }
        let applied = { (after: Int) in (host.relayAnswerHistory[id] ?? []).dropFirst(after).last { $0["applied"] as? Bool == true && ($0["report"] as? [String: Any])?["superseded"] as? Bool != true && ((($0["report"] as? [String: Any])?["dynamicRules"] as? NSNumber)?.intValue ?? 0) > 20_000 } }
        var answers = host.relayAnswerHistory[id]?.count ?? 0
        try await replace(base: 100, marker: "a")
        try await ctx.waitUntil("its 20,001 rules applied", timeout: 600, poll: 1) { applied(answers) != nil }
        answers = host.relayAnswerHistory[id]?.count ?? 0
        let mark = host.relayConnects.count
        try await replace(base: 100_000, marker: "b")
        try await ctx.waitUntil("the replace applied", timeout: 900, poll: 1) { applied(answers) != nil }
        if system.popup?.extensionID == id { system.closePopup() }
        let report = (applied(answers)?["report"] as? [String: Any]) ?? [:]
        let calls = (report["ruleCalls"] as? NSNumber)?.intValue ?? -1
        let held = (((report["held"] as? [String: Any])?["dynamic"] as? [String: Any])?["count"] as? NSNumber)?.intValue ?? -1
        let cap = ((report["refused"] as? [String: Any])?["cap"] as? NSNumber)?.intValue ?? 0
        let lines = host.relayConnects.dropFirst(mark).filter { $0.contains(id) }.map { $0.replacingOccurrences(of: id, with: "") }
        let halving = lines.filter { $0.contains("halving") }.count
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "relay-cap-after"])
        let fetched = (try? await ctx.js(page, "Promise.all(['a', 'b'].map((m) => fetch('/index.html?dew-cap=' + m + '&t=' + Math.random(), { cache: 'no-store' }).then(() => m + ' goes', () => m + ' blocked'))).then((r) => r.join(', '))"))?.string ?? "-"
        ctx.log("RELAY-CAP|the replace: \(calls) calls, halving \(halving), WebKit then held \(held), left out for the cap \(cap), ms \(report["ms"] ?? "-")|on a new WebKit page: \(fetched)|relay \(lines.prefix(12).joined(separator: "; "))")
        ctx.expect(calls >= 1 && calls <= 3 && halving == 0, "the replace took at most three calls, none halving", "\(calls) calls, \(halving) halving")
        ctx.expect(cap == 0 && held == 20_001, "WebKit holds all 20,001 new rules, none left out", "held \(held), left out \(cap)")
        ctx.expectEqual(fetched, "a goes, b blocked", "the new rules block on a new WebKit page, the old ones are gone")
      }

      s.test("relay over WebKit's rule cap: 28,000 dynamic and 5,000 session rules (Chrome takes both, WebKit 30,000 together) keep the highest-priority session rules that fit, the rest reported as left out, in a bounded number of calls",
             timeout: 1500, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "e2e-relay-over-cap-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew relay over-cap probe", "version": "1.0",
                                                    "permissions": ["declarativeNetRequest"], "host_permissions": ["<all_urls>"],
                                                    "action": ["default_popup": "popup.html"], "background": ["service_worker": "bg.js"]] as [String: Any])
          .write(to: folder.appending(path: "manifest.json"))
        try Data("chrome.runtime.onInstalled.addListener(() => {});".utf8).write(to: folder.appending(path: "bg.js"))
        try Data("<!doctype html><meta charset=utf-8><p>relay over-cap probe</p>".utf8).write(to: folder.appending(path: "popup.html"))
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "relay-over-cap-first"])
        let host = try await Self.host(ctx, app)
        let extensions = ctx.engine.extensions
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        let id = try await extensions.loadUnpacked(at: folder)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the probe in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitUntil("its relay connected", timeout: 60) { host.connectedRelays.contains(id) }
        try await ctx.waitUntil("Dew lists the probe", timeout: 30) { system.model.info(id) != nil }
        system.togglePopup(id)
        try await ctx.waitUntil("the probe's popup", timeout: 30) { system.popup?.extensionID == id && system.popup?.handle != nil }
        let popup = try ctx.unwrap(system.popup?.handle, "the popup")
        try await ctx.waitUntil("the popup's chrome", timeout: 30) { (try? await ctx.js(popup, "!!(window.chrome && chrome.declarativeNetRequest)"))?.truthy == true }
        let answers = host.relayAnswerHistory[id]?.count ?? 0
        // Session rules: 4,998 at priority 1, then a priority-1 marker (`lo`, last of them in the extension's order), then a
        // priority-100 marker (`hi`, last of all). Over the cap the highest priority stays, then the extension's order: `hi`
        // held, `lo` the first to go.
        let made = (try? await ctx.js(popup, """
          (async () => {
            const block = (id, filter, priority) => ({ id, priority, action: { type: 'block' }, condition: { urlFilter: filter, resourceTypes: ['xmlhttprequest'] } });
            await chrome.declarativeNetRequest.updateDynamicRules({ addRules: Array.from({ length: 28000 }, (_, i) => block(1000 + i, '||overcap' + i + '.example^', 1)) });
            await chrome.declarativeNetRequest.updateSessionRules({ addRules: Array.from({ length: 4998 }, (_, i) => block(100 + i, '||overcapsession' + i + '.example^', 1))
              .concat([block(1, 'dew-cap=lo', 1), block(2, 'dew-cap=hi', 100)]) });
            return (await chrome.declarativeNetRequest.getDynamicRules()).length + ' + ' + (await chrome.declarativeNetRequest.getSessionRules()).length;
          })()
          """))?.string ?? "-"
        if system.popup?.extensionID == id { system.closePopup() }
        let landed = { (host.relayAnswerHistory[id] ?? []).dropFirst(answers).last { answer in
          let report = answer["report"] as? [String: Any] ?? [:]
          return report["superseded"] as? Bool != true && ((report["sessionRules"] as? NSNumber)?.intValue ?? 0) >= 5000 && ((report["dynamicRules"] as? NSNumber)?.intValue ?? 0) >= 28000
        } }
        try await ctx.waitUntil("the state applied", timeout: 1200, poll: 2) { landed() != nil }
        let report = landed()?["report"] as? [String: Any] ?? [:]
        let calls = (report["ruleCalls"] as? NSNumber)?.intValue ?? -1
        let cap = ((report["refused"] as? [String: Any])?["cap"] as? NSNumber)?.intValue ?? 0
        let heldSession = (((report["held"] as? [String: Any])?["session"] as? [String: Any])?["count"] as? NSNumber)?.intValue ?? -1
        let heldDynamic = (((report["held"] as? [String: Any])?["dynamic"] as? [String: Any])?["count"] as? NSNumber)?.intValue ?? -1
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "relay-over-cap-after"])
        let fetched = (try? await ctx.js(page, "Promise.all(['hi', 'lo'].map((m) => fetch('/index.html?dew-cap=' + m + '&t=' + Math.random(), { cache: 'no-store' }).then(() => m + ' goes', () => m + ' blocked'))).then((r) => r.join(', '))"))?.string ?? "-"
        ctx.log("RELAY-OVER-CAP|Chromium's copy: \(made)|\(calls) calls, ms \(report["ms"] ?? "-")|WebKit holds dynamic \(heldDynamic), session \(heldSession)|left out for the cap \(cap)|refusals \((report["refusals"] as? [[String: Any]] ?? []).compactMap { $0["reason"] as? String }.prefix(3))|on a new WebKit page: \(fetched)")
        ctx.expectEqual(made, "28000 + 5000", "Chromium's copy took all of them")
        // WebKit's source caps dynamic and session rules together at 30,000; the WebKit of macOS 15, 26 and 27 measured
        // here takes more. Where it does, nothing is over its cap and this checks nothing more (not applicable); it runs as
        // written on a macOS that enforces the combined cap.
        if cap == 0, heldDynamic + heldSession > 30_000 {
          ctx.log("RELAY-OVER-CAP|not applicable: this WebKit doesn't enforce the combined limit (it holds \(heldDynamic) + \(heldSession))")
          return
        }
        ctx.expect(cap > 0 && heldDynamic + heldSession + cap >= 33_000 && heldDynamic + heldSession <= 30_000, "the rules over WebKit's cap reported as left out, the rest held", "held \(heldDynamic) + \(heldSession), left out \(cap)")
        ctx.expect(calls > 0 && calls <= 40, "a bounded number of calls (no halving to single rules)", "\(calls)")
        ctx.expectEqual(fetched, "hi blocked, lo goes", "the highest-priority session rule is held, the last priority-1 one in the extension's order is left out")
      }

      s.test("relay pause and quick resume: a site paused, then resumed while the pause still applies, blocks again on WebKit pages, and its registered script is left registered",
             timeout: 900, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "e2e-quick-resume-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        // A static list of 20,000 rules, as a blocker has: WebKit compiles it again on every change, so the pause's
        // compile lasts seconds though the relay sends it only the rule that changed, and the resume goes out while it
        // still applies.
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew quick resume probe", "version": "1.0",
                                                    "permissions": ["declarativeNetRequest", "scripting"], "host_permissions": ["<all_urls>"],
                                                    "declarative_net_request": ["rule_resources": [["id": "list", "enabled": true, "path": "rules.json"]]],
                                                    "action": ["default_popup": "popup.html"], "background": ["service_worker": "bg.js"]] as [String: Any])
          .write(to: folder.appending(path: "manifest.json"))
        try JSONSerialization.data(withJSONObject: (0..<20_000).map { i -> [String: Any] in
          ["id": i + 1, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "||quickresume\(i).example^", "domainType": "thirdParty"]]
        }).write(to: folder.appending(path: "rules.json"))
        try Data("chrome.runtime.onInstalled.addListener(() => {});".utf8).write(to: folder.appending(path: "bg.js"))
        try Data("<!doctype html><meta charset=utf-8><p>quick resume probe</p>".utf8).write(to: folder.appending(path: "popup.html"))
        try Data("document.documentElement.dataset.dewQuickResume = '1';".utf8).write(to: folder.appending(path: "cs.js"))
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "quick-resume-first"])
        let site = try ctx.unwrap(try ctx.unwrap(ctx.fixtures, "fixtures").url("/extension-matrix/light.html", ["n": "x"], alt: false).host?.lowercased(),
                                  "the fixture page's host")
        let host = try await Self.host(ctx, app)
        let extensions = ctx.engine.extensions
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        let id = try await extensions.loadUnpacked(at: folder)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the probe in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitUntil("its relay connected", timeout: 60) { host.connectedRelays.contains(id) }
        let lines = { host.relayConnects.filter { $0.contains(id) }.map { $0.replacingOccurrences(of: id, with: "") } }
        try await ctx.waitUntil("Dew lists the probe", timeout: 30) { system.model.info(id) != nil }
        // Its popup (a page opened in the window closes it: opened again for each change).
        @MainActor func openPopup() async throws -> any BrowserHandle {
          if system.popup?.extensionID != id { system.togglePopup(id) }
          try await ctx.waitUntil("the probe's popup", timeout: 30) { system.popup?.extensionID == id && system.popup?.handle != nil }
          let popup = try ctx.unwrap(system.popup?.handle, "the popup")
          try await ctx.waitUntil("the popup's chrome", timeout: 30) { (try? await ctx.js(popup, "!!(window.chrome && chrome.declarativeNetRequest)"))?.truthy == true }
          return popup
        }
        var popup = try await openPopup()
        // Its rules: a block, 10,000 others (each apply a compile of some seconds), and last an allowlist (rule 2) that
        // pauses the sites it names: a pause and its resume each take rule 2 out and put it back last, so the resume's
        // rules are the ones from before the pause, in the same order.
        // Pages and frames, as AdBlock's pause: one WebKit compiles (a pause of pages alone Dew applies itself, with none).
        let allow = { (sites: [String]) in "{ id: 2, priority: 2, action: { type: 'allowAllRequests' }, condition: { requestDomains: [\(sites.map { "'\($0)'" }.joined(separator: ", "))], resourceTypes: ['main_frame', 'sub_frame'] } }" }
        let setAllow = { (sites: [String]) in "(chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: [2], addRules: [\(allow(sites))] }), true)" }
        var mark = lines().count
        // A content script it registers (as Chrome gives it back: its world named), left registered by every later apply
        // (WebKit puts a script registered again into every open page).
        _ = try await ctx.js(popup, "(chrome.scripting.registerContentScripts([{ id: 'probe', matches: ['<all_urls>'], js: ['cs.js'], runAt: 'document_start' }]), true)")
        await ctx.sleep(1)
        _ = try await ctx.js(popup, """
          (chrome.declarativeNetRequest.updateDynamicRules({ addRules: [{ id: 1, priority: 1, action: { type: 'block' },
            condition: { urlFilter: 'dew-pause=1', resourceTypes: ['xmlhttprequest'] } }].concat(Array.from({ length: 10000 }, (_, i) => ({
            id: 100 + i, priority: 1, action: { type: 'block' }, condition: { urlFilter: '||resume' + i + '.example^', domainType: 'thirdParty' } })),
            [\(allow(["elsewhere.example"]))]) }), true)
          """)
        let applied = { (after: Int) in (host.relayAnswerHistory[id] ?? []).dropFirst(after).contains { $0["applied"] as? Bool == true && ($0["report"] as? [String: Any])?["superseded"] as? Bool != true } }
        try await ctx.waitUntil("its rules applied", timeout: 300, poll: 0.5) {
          (host.relayAnswerHistory[id] ?? []).contains { $0["applied"] as? Bool == true && ((($0["report"] as? [String: Any])?["dynamicRules"] as? NSNumber)?.intValue ?? 0) > 10_000 }
        }
        if system.popup?.extensionID == id { system.closePopup() }
        var answers = host.relayAnswerHistory[id]?.count ?? 0
        @MainActor func blocks() async throws -> String {
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "quick-resume-\(UUID().uuidString.prefix(6))"])
          return (try? await ctx.js(page, "fetch('/index.html?dew-pause=1&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked')"))?.string ?? "-"
        }
        let before = try await blocks()
        // A page on the site open through the pause: the pause must reach it (else the resume below checks nothing).
        let (_, sitePage) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "quick-resume-open"])
        // The pause, then its resume as soon as the pause is sent (its apply still running).
        popup = try await openPopup()
        await ctx.sleep(3)
        mark = lines().count
        answers = host.relayAnswerHistory[id]?.count ?? 0
        _ = try await ctx.js(popup, setAllow(["elsewhere.example", site]))
        try await ctx.waitUntil("the pause sent", timeout: 60, poll: 0.05) { lines().dropFirst(mark).contains { $0.contains("sent a state") } }
        // The pause as Chromium holds it names the site, and the site's open page goes without the rules at once (Dew takes
        // the list off it as the pause is sent; the page takes it within a second or so).
        let pauseRule = (try? await ctx.js(popup, "chrome.declarativeNetRequest.getDynamicRules().then((r) => JSON.stringify((r.find((x) => x.id === 2) || {}).condition || {}))"))?.string ?? "-"
        let pausedNow = await WebKitExtensionMatrixE2ESuites.poll(3) {
          (try? await ctx.js(sitePage, "fetch('/index.html?dew-pause=1&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked')"))?.string == "goes"
        }
        ctx.log("QUICK-RESUME|the pause: rule 2 \(pauseRule); the site's open page paused at once \(pausedNow)")
        ctx.expect(pauseRule.contains("\"\(site)\""), "the pause's rule names the site as Chromium holds it", pauseRule)
        ctx.expect(pausedNow, "the pause reached the site's open page before the resume (else the resume checks nothing)")
        _ = try await ctx.js(popup, setAllow(["elsewhere.example"]))
        try await ctx.waitUntil("the resume sent", timeout: 60, poll: 0.05) { lines().dropFirst(mark).filter { $0.contains("sent a state") }.count >= 2 }
        let dueAtResume = !applied(answers)
        if system.popup?.extensionID == id { system.closePopup() }
        let settled = await WebKitExtensionMatrixE2ESuites.poll(300) {
          (host.relayAnswerHistory[id] ?? []).dropFirst(answers).filter { ($0["report"] as? [String: Any])?["superseded"] as? Bool != true }.count >= 2
        }
        let after = try await blocks()
        let later = (host.relayAnswerHistory[id] ?? []).dropFirst(answers).compactMap { $0["report"] as? [String: Any] }.filter { $0["superseded"] as? Bool != true }
        let skipped = later.map { ($0["skipped"] as? [String] ?? []).contains("dynamic") }
        let scriptsLeft = later.map { ($0["skipped"] as? [String] ?? []).contains("scripts") }
        ctx.log("QUICK-RESUME|site \(site)|before the pause: \(before)|pause's answer due at the resume \(dueAtResume)|both answered \(settled)|dynamic skipped per answer \(skipped)|scripts left registered per answer \(scriptsLeft)|after the resume: \(after)|relay \(lines().dropFirst(mark).suffix(20).joined(separator: "; "))")
        ctx.expectEqual(before, "blocked", "its block rule reaches a WebKit page before the pause")
        ctx.expect(dueAtResume, "the resume was sent while the pause's answer was due (else the row checked nothing)")
        ctx.expect(settled, "the pause and the resume both answered")
        ctx.expectEqual(after, "blocked", "after the resume, the site's WebKit pages block again")
        ctx.expect(!scriptsLeft.isEmpty && scriptsLeft.allSatisfy { $0 }, "its registered script, unchanged, isn't registered again by the pause or the resume (\(scriptsLeft))")
        // The resume's rules differ from the pause's WebKit then held: never left as they are (they were, while the
        // pause's answer was due, the record still the state from before the pause).
        ctx.expect(skipped.count >= 2 && skipped.allSatisfy { !$0 }, "the pause and the resume each apply their dynamic rules, none left as WebKit held them (\(skipped))")
      }

      s.test("relay: a site paused again with the same rule while its resume compiles is paused at once on its WebKit pages (open and new), and stays paused once WebKit's compiles land",
             timeout: 900, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "e2e-repause-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        // A static list of 20,000 rules, as a blocker has: WebKit compiles it again on every change, so the resume's
        // compile lasts seconds though the relay sends it only the rule that changed.
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew re-pause probe", "version": "1.0",
                                                    "permissions": ["declarativeNetRequest", "scripting"], "host_permissions": ["<all_urls>"],
                                                    "declarative_net_request": ["rule_resources": [["id": "list", "enabled": true, "path": "rules.json"]]],
                                                    "action": ["default_popup": "popup.html"], "background": ["service_worker": "bg.js"]] as [String: Any])
          .write(to: folder.appending(path: "manifest.json"))
        try JSONSerialization.data(withJSONObject: (0..<20_000).map { i -> [String: Any] in
          ["id": i + 1, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "||repause\(i).example^", "domainType": "thirdParty"]]
        }).write(to: folder.appending(path: "rules.json"))
        try Data("chrome.runtime.onInstalled.addListener(() => {});".utf8).write(to: folder.appending(path: "bg.js"))
        try Data("<!doctype html><meta charset=utf-8><p>quick resume probe</p>".utf8).write(to: folder.appending(path: "popup.html"))
        try Data("document.documentElement.dataset.dewQuickResume = '1';".utf8).write(to: folder.appending(path: "cs.js"))
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "repause-first"])
        // The site by a host name, as sites have (an address like 127.0.0.1 isn't one a pause names): the fixture server
        // as `localhost`, its WebKit pages routed there too.
        let fixtureBase = try ctx.fixture("/")
        let port = try ctx.unwrap(fixtureBase.port, "the fixture port")
        let site = "localhost"
        DRMRouteMatcher.e2eHosts.insert("\(site):\(port)")
        let onSite = { (n: String) in URL(string: "http://\(site):\(port)/extension-matrix/light.html?n=\(n)")! }
        let host = try await Self.host(ctx, app)
        let extensions = ctx.engine.extensions
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        let id = try await extensions.loadUnpacked(at: folder)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the probe in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitUntil("its relay connected", timeout: 60) { host.connectedRelays.contains(id) }
        let lines = { host.relayConnects.filter { $0.contains(id) }.map { $0.replacingOccurrences(of: id, with: "") } }
        try await ctx.waitUntil("Dew lists the probe", timeout: 30) { system.model.info(id) != nil }
        // Its popup (a page opened in the window closes it: opened again for each change).
        @MainActor func openPopup() async throws -> any BrowserHandle {
          if system.popup?.extensionID != id { system.togglePopup(id) }
          try await ctx.waitUntil("the probe's popup", timeout: 30) { system.popup?.extensionID == id && system.popup?.handle != nil }
          let popup = try ctx.unwrap(system.popup?.handle, "the popup")
          try await ctx.waitUntil("the popup's chrome", timeout: 30) { (try? await ctx.js(popup, "!!(window.chrome && chrome.declarativeNetRequest)"))?.truthy == true }
          return popup
        }
        var popup = try await openPopup()
        // Its rules: a block, 10,000 others, and last an allowlist (rule 2) that
        // pauses the sites it names: a pause and its resume each take rule 2 out and put it back last, so the resume's
        // rules are the ones from before the pause, in the same order.
        // Pages and frames, as AdBlock's pause: one WebKit compiles (a pause of pages alone Dew applies itself, with none).
        let allow = { (sites: [String]) in "{ id: 2, priority: 2, action: { type: 'allowAllRequests' }, condition: { requestDomains: [\(sites.map { "'\($0)'" }.joined(separator: ", "))], resourceTypes: ['main_frame', 'sub_frame'] } }" }
        let setAllow = { (sites: [String]) in "(chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: [2], addRules: [\(allow(sites))] }), true)" }
        // A content script it registers (as Chrome gives it back: its world named), left registered by every later apply
        // (WebKit puts a script registered again into every open page).
        _ = try await ctx.js(popup, "(chrome.scripting.registerContentScripts([{ id: 'probe', matches: ['<all_urls>'], js: ['cs.js'], runAt: 'document_start' }]), true)")
        await ctx.sleep(1)
        _ = try await ctx.js(popup, """
          (chrome.declarativeNetRequest.updateDynamicRules({ addRules: [{ id: 1, priority: 1, action: { type: 'block' },
            condition: { urlFilter: 'dew-pause=1', resourceTypes: ['xmlhttprequest'] } }].concat(Array.from({ length: 10000 }, (_, i) => ({
            id: 100 + i, priority: 1, action: { type: 'block' }, condition: { urlFilter: '||resume' + i + '.example^', domainType: 'thirdParty' } })),
            [\(allow(["elsewhere.example"]))]) }), true)
          """)
        let applied = { (after: Int) in (host.relayAnswerHistory[id] ?? []).dropFirst(after).contains { $0["applied"] as? Bool == true && ($0["report"] as? [String: Any])?["superseded"] as? Bool != true } }
        try await ctx.waitUntil("its rules applied", timeout: 300, poll: 0.5) {
          (host.relayAnswerHistory[id] ?? []).contains { $0["applied"] as? Bool == true && ((($0["report"] as? [String: Any])?["dynamicRules"] as? NSNumber)?.intValue ?? 0) > 10_000 }
        }
        if system.popup?.extensionID == id { system.closePopup() }
        var answers = host.relayAnswerHistory[id]?.count ?? 0
        @MainActor func blocks() async throws -> String {
          let (_, page) = try await WebKitExtensionMatrixE2ESuites.open(ctx, app, d, w, "/", at: onSite("repause-\(UUID().uuidString.prefix(6))"))
          return (try? await ctx.js(page, "fetch('/index.html?dew-pause=1&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked')"))?.string ?? "-"
        }
        // A page on the site, open throughout: what its own requests meet now.
        let (_, open) = try await WebKitExtensionMatrixE2ESuites.open(ctx, app, d, w, "/", at: onSite("repause-open"))
        ctx.expectEqual(open.pageEngine, .webkit, "the site's page: WebKit")
        @MainActor func meets(_ page: any BrowserHandle) async -> String {
          (try? await ctx.js(page, "fetch('/index.html?dew-pause=1&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked')"))?.string ?? "-"
        }
        let before = await meets(open)
        /// The rules state `sites` (the allowlist rule, the same rule each time for the same sites), sent; until it's sent.
        @MainActor func set(_ sites: [String], _ label: String) async throws {
          popup = try await openPopup()
          let sent = lines().filter { $0.contains("sent a state") }.count
          _ = try await ctx.js(popup, setAllow(sites))
          try await ctx.waitUntil("\(label) sent", timeout: 60, poll: 0.05) { lines().filter { $0.contains("sent a state") }.count > sent }
          if system.popup?.extensionID == id { system.closePopup() }
        }
        answers = host.relayAnswerHistory[id]?.count ?? 0
        // The pause, landed: the site's pages go without its rules.
        try await set(["elsewhere.example", site], "the pause")
        _ = await WebKitExtensionMatrixE2ESuites.poll(300) { !host.compiling.contains(id) && (host.relayAnswerHistory[id] ?? []).count > answers }
        let paused = await meets(open)
        let lastReport = host.relayAnswers[id]?["report"] as? [String: Any] ?? [:]
        ctx.log("REPAUSE|after the pause: Dew's pages \(host.pages.map { $0.webView.url.map { "\($0.host ?? "-"):\($0.port ?? 0)" } ?? "-" }); open page at \((open as? WebKitBrowserHandle)?.webView.url?.absoluteString ?? "not a WebKit page"); answer applied \(host.relayAnswers[id]?["applied"] ?? "-"), dynamic \(lastReport["dynamicRules"] ?? "-"), refused \(lastReport["refused"] ?? "-"), refusals \(lastReport["refusals"] ?? [])")
        // The resume, then, while its compile runs (10,000 rules: seconds), the same pause again.
        answers = host.relayAnswerHistory[id]?.count ?? 0
        try await set(["elsewhere.example"], "the resume")
        let resumeAnswers = host.relayAnswerHistory[id]?.count ?? 0
        try await set(["elsewhere.example", site], "the same pause again")
        let early = (host.relayAnswerHistory[id]?.count ?? 0) == resumeAnswers
        await ctx.sleep(1)
        let openNow = await meets(open)
        let freshNow = try await blocks()
        ctx.log("REPAUSE|site \(site)|before \(before)|paused \(paused)|paused again during the resume's compile (\(early ? "compiling" : "landed")): open \(openNow), new \(freshNow)|copies \(host.copyLog.filter { $0.contains(id) }.suffix(6).map { $0.replacingOccurrences(of: id, with: "") })")
        ctx.expectEqual(before, "blocked", "before the pause, its block rule reaches the site's WebKit page")
        ctx.expectEqual(paused, "goes", "the pause, landed: the site's open page goes without its rules")
        ctx.expect(early, "the same pause went again before the resume's compile landed (else the row checked nothing)")
        ctx.expectEqual(openNow, "goes", "paused again during the resume's compile: the site's open page is paused at once")
        ctx.expectEqual(freshNow, "goes", "paused again during the resume's compile: a new page on the site is paused at once")
        // The resume's compile landing while the pause again still waits: WebKit puts the resume's list (no pause in it) on
        // the site's pages then, and Dew takes it off again, as the pause is still on its way.
        _ = await WebKitExtensionMatrixE2ESuites.poll(300) { (host.relayAnswerHistory[id]?.count ?? 0) > resumeAnswers }
        await ctx.sleep(1)
        let between = (host.relayAnswerHistory[id]?.count ?? 0) == resumeAnswers + 1
        let afterResume = "open \(await meets(open)); new \(try await blocks())"
        ctx.log("REPAUSE|after the resume's compile landed (the pause again \(between ? "still compiling" : "landed too")): \(afterResume)|copies \(host.copyLog.filter { $0.contains(id) }.suffix(4).map { $0.replacingOccurrences(of: id, with: "") })")
        ctx.expectEqual(afterResume, "open goes; new goes", "the resume's compile landed before the pause again's: the site stays paused")
        _ = await WebKitExtensionMatrixE2ESuites.poll(300) { !host.compiling.contains(id) && (host.relayAnswerHistory[id]?.count ?? 0) >= resumeAnswers + 2 }
        await ctx.sleep(2)
        let settled = "open \(await meets(open)); new \(try await blocks())"
        ctx.log("REPAUSE|after WebKit's compiles landed: \(settled)")
        ctx.expectEqual(settled, "open goes; new goes", "once WebKit's compiles land, the site stays paused")
      }

      s.test("relay: a site pause of pages alone is Dew's own: the site's open and new WebKit pages go at once and WebKit compiles nothing; a later compile of the extension takes the pause into it (none of the site's requests blocked across it); a look-alike allow rule (one path of a site) isn't one; the resume of a pause compiled in blocks again at once and compiles once; a pause and resume never compiled in compile nothing",
             timeout: 900, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "e2e-held-pause-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        // A static list of 20,000 rules, as a blocker has: a change WebKit compiles takes seconds, so one is seen.
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew held pause probe", "version": "1.0",
                                                    "permissions": ["declarativeNetRequest"], "host_permissions": ["<all_urls>"],
                                                    "declarative_net_request": ["rule_resources": [["id": "list", "enabled": true, "path": "rules.json"]]],
                                                    "action": ["default_popup": "popup.html"], "background": ["service_worker": "bg.js"]] as [String: Any])
          .write(to: folder.appending(path: "manifest.json"))
        try JSONSerialization.data(withJSONObject: (0..<20_000).map { i -> [String: Any] in
          ["id": i + 1, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "||heldpause\(i).example^", "domainType": "thirdParty"]]
        }).write(to: folder.appending(path: "rules.json"))
        try Data("chrome.runtime.onInstalled.addListener(() => {});".utf8).write(to: folder.appending(path: "bg.js"))
        try Data("<!doctype html><meta charset=utf-8><p>held pause probe</p>".utf8).write(to: folder.appending(path: "popup.html"))
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "held-pause-first"])
        // The site by a host name (an address like 127.0.0.1 isn't one a pause names): the fixture server as `localhost`;
        // its pages at 127.0.0.1 are another site.
        let port = try ctx.unwrap(try ctx.fixture("/").port, "the fixture port")
        let site = "localhost"
        DRMRouteMatcher.e2eHosts.insert("\(site):\(port)")
        let onSite = { (n: String) in URL(string: "http://\(site):\(port)/extension-matrix/light.html?n=\(n)")! }
        let host = try await Self.host(ctx, app)
        let extensions = ctx.engine.extensions
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        let id = try await extensions.loadUnpacked(at: folder)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the probe in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitUntil("its relay connected", timeout: 60) { host.connectedRelays.contains(id) }
        let lines = { host.relayConnects.filter { $0.contains(id) }.map { $0.replacingOccurrences(of: id, with: "") } }
        try await ctx.waitUntil("Dew lists the probe", timeout: 30) { system.model.info(id) != nil }
        @MainActor func openPopup() async throws -> any BrowserHandle {
          if system.popup?.extensionID != id { system.togglePopup(id) }
          try await ctx.waitUntil("the probe's popup", timeout: 30) { system.popup?.extensionID == id && system.popup?.handle != nil }
          let popup = try ctx.unwrap(system.popup?.handle, "the popup")
          try await ctx.waitUntil("the popup's chrome", timeout: 30) { (try? await ctx.js(popup, "!!(window.chrome && chrome.declarativeNetRequest)"))?.truthy == true }
          return popup
        }
        /// A change to its dynamic rules from its popup, until its state is sent: the answers before it.
        @MainActor func send(_ update: String, _ label: String) async throws -> Int {
          let popup = try await openPopup()
          let sent = lines().filter { $0.contains("sent a state") }.count
          let answers = host.relayAnswerHistory[id]?.count ?? 0
          _ = try await ctx.js(popup, "(chrome.declarativeNetRequest.updateDynamicRules(\(update)), true)")
          try await ctx.waitUntil("\(label) sent", timeout: 60, poll: 0.05) { lines().filter { $0.contains("sent a state") }.count > sent }
          if system.popup?.extensionID == id { system.closePopup() }
          return answers
        }
        /// Until the relay answered the state after `answers` (5 minutes at most): its report, and whether WebKit compiled
        /// meanwhile: a rules call of the relay's. `host.compiling` spans every rules step, a no-op apply's too, so it says
        /// the relay was busy, not that WebKit compiled.
        @MainActor func settle(_ answers: Int) async -> (report: [String: Any], compiled: Bool) {
          let calls = { lines().filter { $0.contains("step rules call") }.count }
          let before = calls()
          _ = await WebKitExtensionMatrixE2ESuites.poll(300) {
            !host.compiling.contains(id)
              && (host.relayAnswerHistory[id] ?? []).dropFirst(answers).contains { ($0["report"] as? [String: Any])?["superseded"] as? Bool != true }
          }
          let report = (host.relayAnswerHistory[id] ?? []).dropFirst(answers).last { ($0["report"] as? [String: Any])?["superseded"] as? Bool != true }?["report"] as? [String: Any] ?? [:]
          return (report, calls() > before)
        }
        let noCompile = { (r: (report: [String: Any], compiled: Bool)) -> Bool in
          !r.compiled && (r.report["ruleCalls"] as? NSNumber)?.intValue == 0
        }
        let summary = { (r: (report: [String: Any], compiled: Bool)) -> String in
          "compiled \(r.compiled), rule calls \(r.report["ruleCalls"] ?? "-"), skipped \(r.report["skipped"] ?? "-"), dynamic \(r.report["dynamicRules"] ?? "-")"
        }
        let pause = "{ id: 2, priority: 2, action: { type: 'allowAllRequests' }, condition: { requestDomains: ['\(site)'], resourceTypes: ['main_frame'] } }"
        let block = "{ id: 1, priority: 1, action: { type: 'block' }, condition: { urlFilter: 'dew-pause=1', resourceTypes: ['xmlhttprequest'] } }"
        var answers = try await send("{ addRules: [\(block)] }", "its block rule")
        _ = await settle(answers)
        @MainActor func meets(_ page: any BrowserHandle) async -> String {
          (try? await ctx.js(page, "fetch('/index.html?dew-pause=1&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked')"))?.string ?? "-"
        }
        @MainActor func fresh(_ n: String) async throws -> String {
          await meets(try await WebKitExtensionMatrixE2ESuites.open(ctx, app, d, w, "/", at: onSite("held-\(n)-\(UUID().uuidString.prefix(4))")).1)
        }
        /// Whether `page` meets `want` within 3 s (at once), and when it first did: ms after the call, watched up to 30 s
        /// (nil: not by then).
        @MainActor func turns(_ page: any BrowserHandle, to want: String) async -> (atOnce: Bool, ms: Int?) {
          let start = Date()
          var at: Int?
          _ = await WebKitExtensionMatrixE2ESuites.poll(30) {
            guard await meets(page) == want else { return false }
            at = Int(Date().timeIntervalSince(start) * 1000)
            return true
          }
          return ((at ?? .max) <= 3000, at)
        }
        let (_, open) = try await WebKitExtensionMatrixE2ESuites.open(ctx, app, d, w, "/", at: onSite("held-open"))
        let (_, elsewhere) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "held-elsewhere"])
        ctx.expectEqual(open.pageEngine, .webkit, "the site's page: WebKit")
        let before = "open \(await meets(open)), elsewhere \(await meets(elsewhere))"
        ctx.expectEqual(before, "open blocked, elsewhere blocked", "before the pause, its block rule reaches both sites' WebKit pages")

        // The pause: Dew's own, at once.
        answers = try await send("{ removeRuleIds: [2], addRules: [\(pause)] }", "the pause")
        let pausedOpen = await WebKitExtensionMatrixE2ESuites.poll(3) { await meets(open) == "goes" }
        let paused = "open \(pausedOpen ? "goes" : "blocked"); new \(try await fresh("new")); elsewhere \(await meets(elsewhere))"
        let pauseAnswer = await settle(answers)
        ctx.log("HELD-PAUSE|the pause: \(paused)|held \(host.heldPauses[id] ?? [])|\(summary(pauseAnswer))|copies \(host.copyLog.filter { $0.contains(id) }.suffix(4).map { $0.replacingOccurrences(of: id, with: "") })")
        ctx.expectEqual(paused, "open goes; new goes; elsewhere blocked", "the pause: the site's open and new pages go at once, another site's keep blocking")
        ctx.expectEqual(host.heldPauses[id] ?? [], [site], "Dew holds the site paused")
        ctx.expect(noCompile(pauseAnswer), "the pause: WebKit compiles nothing", summary(pauseAnswer))

        /// Requests from the site's open page every 10 ms or so while `during` runs: how many, how many blocked, and the
        /// span from the first blocked to the last (ms; 0 when none).
        @MainActor func watch(_ during: () async throws -> Void) async rethrows -> (of: Int, blocked: Int, spanMs: Int, changes: [String]) {
          _ = try? await ctx.js(open, """
            (window.__dewWatch = { of: 0, blocked: 0, first: -1, last: -1, on: true }, (async () => { while (window.__dewWatch.on) {
              const t = performance.now();
              const r = await fetch('/index.html?dew-pause=1&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked');
              const w = window.__dewWatch; w.of++;
              if (r !== w.state) { (w.changes = w.changes || []).push(Math.round(t) + ' ' + r); w.state = r; }
              if (r === 'blocked') { w.blocked++; if (w.first < 0) w.first = t; w.last = performance.now(); }
              await new Promise((x) => setTimeout(x, 10)); } })(), true)
            """)
          try await during()
          let r = (try? await ctx.js(open, "(window.__dewWatch.on = false, JSON.stringify(window.__dewWatch))"))?.string ?? "{}"
          let w = (try? JSONSerialization.jsonObject(with: Data(r.utf8))) as? [String: Any] ?? [:]
          let number = { (key: String) in (w[key] as? NSNumber)?.doubleValue ?? -1 }
          return (Int(number("of")), Int(number("blocked")), number("first") < 0 ? 0 : Int(number("last") - number("first")), w["changes"] as? [String] ?? [])
        }
        /// The open page's clock (ms), for marks against its requests' changes.
        @MainActor func now() async -> String {
          ((try? await ctx.js(open, "Math.round(performance.now())"))?.double).map { "\(Int($0))" } ?? "?"
        }

        // A later change WebKit compiles (it puts the list back on every page as it lands): the site stays paused, and
        // no request of the site's open page is blocked meanwhile.
        var later: (report: [String: Any], compiled: Bool) = ([:], false)
        let laterWatch = try await watch {
          answers = try await send("{ addRules: [{ id: 5, priority: 1, action: { type: 'block' }, condition: { urlFilter: 'dew-later=1', resourceTypes: ['xmlhttprequest'] } }] }", "a later change")
          later = await settle(answers)
          await ctx.sleep(1)
        }
        ctx.log("HELD-PAUSE-WINDOW|across a later compile of the extension: \(laterWatch.blocked) of \(laterWatch.of) requests from the paused site's open page blocked, over \(laterWatch.spanMs) ms")
        let afterLater = "open \(await meets(open)); new \(try await fresh("later")); elsewhere \(await meets(elsewhere))"
        ctx.log("HELD-PAUSE|after a later compile: \(afterLater)|\(summary(later))|copies \(host.copyLog.filter { $0.contains(id) }.suffix(4).map { $0.replacingOccurrences(of: id, with: "") })")
        ctx.expect(later.compiled || ((later.report["ruleCalls"] as? NSNumber)?.intValue ?? 0) > 0, "the later change compiled (else this checked nothing)", summary(later))
        ctx.expectEqual(afterLater, "open goes; new goes; elsewhere blocked", "after a later compile of the extension, the site stays paused")
        ctx.expect(laterWatch.blocked == 0, "no request of the paused site's open page blocked across the later compile", "\(laterWatch.blocked) of \(laterWatch.of) over \(laterWatch.spanMs) ms")
        // A compile that ran anyway took the held pause with it: in WebKit's list from then on.
        ctx.expectEqual(host.compiledPauseSites(id), [site], "the later compile took the held pause into WebKit's list")

        // Turned off and on: its clone is made again, so its load compiles its list (as a launch does after an update).
        // The held pause comes back from its file, and the open page's requests are watched throughout.
        let workspace = app.currentWorkspaceID
        var marks: [String] = []
        let copiesBefore = host.copyLog.count
        let loadWatch = try await watch {
          marks.append("off \(await now())")
          system.model.move(id, to: .disabled, from: workspace)
          await system.model.syncChromeEnabledState(for: workspace)
          try await ctx.waitUntil("the probe off in WebKit", timeout: 60, poll: 0.05) { host.statuses.first { $0.id == id }?.loaded != true }
          marks.append("unloaded \(await now())")
          system.model.move(id, to: .global, from: workspace)
          await system.model.syncChromeEnabledState(for: workspace)
          try await ctx.waitUntil("the probe back in WebKit", timeout: 60, poll: 0.05) { host.statuses.first { $0.id == id }?.loaded == true }
          marks.append("loaded \(await now())")
          await ctx.sleep(12)
        }
        let loadCompiled = host.loadCompiling.contains(id) || host.copyLog.dropFirst(copiesBefore).contains { $0.contains(id) && $0.contains("load compile landed") }
        let afterLoad = "open \(await meets(open)); new \(try await fresh("reloaded")); elsewhere \(await meets(elsewhere))"
        ctx.log("HELD-PAUSE-WINDOW|across turning it off and on (Dew counted its load as \(loadCompiled ? "compiling" : "reusing its list")): \(loadWatch.blocked) of \(loadWatch.of) requests from the paused site's open page blocked, over \(loadWatch.spanMs) ms|marks \(marks)|changes \(loadWatch.changes.prefix(20))|then \(afterLoad)|held \(host.heldPauses[id] ?? [])|copies \(host.copyLog.dropFirst(copiesBefore).filter { $0.contains(id) }.prefix(16).map { $0.replacingOccurrences(of: id, with: "") })")
        ctx.expectEqual(host.heldPauses[id] ?? [], [site], "turned off and on, it still holds the site paused")
        ctx.expectEqual(afterLoad, "open goes; new goes; elsewhere blocked", "turned off and on, the site stays paused")
        // WebKit puts the list back with no word to Dew; the first request it blocks there is the word (Dew takes it off).
        ctx.expect(loadWatch.blocked <= 1, "at most one request of the paused site's open page blocked across turning it off and on (the one that tells Dew)", "\(loadWatch.blocked) of \(loadWatch.of) over \(loadWatch.spanMs) ms")

        // A look-alike: an allow for every request of one path of 127.0.0.1's. Not a whole-site pause: WebKit compiles
        // it, and once it lands that site's other pages keep blocking.
        answers = try await send("{ addRules: [{ id: 3, priority: 2, action: { type: 'allowAllRequests' }, condition: { urlFilter: '||127.0.0.1/extension-matrix/look-alike^', resourceTypes: ['main_frame'] } }] }", "the look-alike")
        // While WebKit compiles it, 127.0.0.1's page keeps its list (no pause taken for it).
        let duringLookAlike = await meets(elsewhere)
        let lookAlikeCompiling = host.compiling.contains(id)
        let lookAlike = await settle(answers)
        ctx.log("HELD-PAUSE|the look-alike sent (\(lookAlikeCompiling ? "compiling" : "not compiling yet")): elsewhere \(duringLookAlike)")
        ctx.expectEqual(duringLookAlike, "blocked", "the look-alike as it's sent: 127.0.0.1's page keeps blocking")
        await ctx.sleep(1)
        let (_, elsewhereNew) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "held-elsewhere-new"])
        let afterLookAlike = "elsewhere \(await meets(elsewhere)); new elsewhere \(await meets(elsewhereNew)); open \(await meets(open))"
        ctx.log("HELD-PAUSE|the look-alike landed: \(afterLookAlike)|held \(host.heldPauses[id] ?? [])|\(summary(lookAlike))")
        ctx.expect(lookAlike.compiled || ((lookAlike.report["ruleCalls"] as? NSNumber)?.intValue ?? 0) > 0, "WebKit compiled the look-alike", summary(lookAlike))
        ctx.expectEqual(host.heldPauses[id] ?? [], [site], "the look-alike isn't held: only the site")
        ctx.expectEqual(afterLookAlike, "elsewhere blocked; new elsewhere blocked; open goes", "the look-alike's site keeps blocking on its other pages, the paused site stays paused")

        // The resume of a pause compiled in: its rule leaves WebKit's list (one compile, the look-alike's removal in it);
        // the site's pages get the list from before the pause at once, until it lands.
        answers = try await send("{ removeRuleIds: [2, 3] }", "the resume")
        let resumedOpen = await turns(open, to: "blocked")
        let resumed = "open \(resumedOpen.atOnce ? "blocked" : "goes"); new \(try await fresh("resumed"))"
        let resumeAnswer = await settle(answers)
        await ctx.sleep(1)
        let resumeLanded = "open \(await meets(open)); new \(try await fresh("resumed-landed"))"
        ctx.log("HELD-PAUSE|the resume of a pause compiled in: \(resumed)|open blocked after \(resumedOpen.ms.map { "\($0) ms" } ?? "over 30 s")|landed: \(resumeLanded)|held \(host.heldPauses[id] ?? []), compiled in \(host.compiledPauseSites(id))|\(summary(resumeAnswer))")
        ctx.expectEqual(resumed, "open blocked; new blocked", "the resume: the site's open and new pages block again at once")
        ctx.expect(host.heldPauses[id] == nil && host.compiledPauseSites(id).isEmpty, "nothing held or compiled in after the resume")
        let resumeCalls = (resumeAnswer.report["ruleCalls"] as? NSNumber)?.intValue ?? 0
        ctx.expect(resumeCalls >= 1 && resumeCalls <= 2, "the resume of a pause compiled in: one compile (a busy retry at most)", summary(resumeAnswer))
        ctx.expectEqual(resumeLanded, "open blocked; new blocked", "the resume's compile landed: the site's open and new pages block")

        // A pause and its resume that no compile ran with: neither compiles, both at once.
        answers = try await send("{ addRules: [\(pause)] }", "the pause again")
        let againOpen = await WebKitExtensionMatrixE2ESuites.poll(3) { await meets(open) == "goes" }
        let again = "open \(againOpen ? "goes" : "blocked"); new \(try await fresh("again"))"
        let againAnswer = await settle(answers)
        answers = try await send("{ removeRuleIds: [2] }", "its resume")
        let freeOpen = await turns(open, to: "blocked")
        let free = "open \(freeOpen.atOnce ? "blocked" : "goes"); new \(try await fresh("free"))"
        let freeAnswer = await settle(answers)
        ctx.log("HELD-PAUSE|a pause never compiled in: \(again)|\(summary(againAnswer))|its resume: \(free)|open blocked after \(freeOpen.ms.map { "\($0) ms" } ?? "over 30 s")|\(summary(freeAnswer))|compiled in \(host.compiledPauseSites(id))")
        ctx.expectEqual(again, "open goes; new goes", "paused again alone: the site's pages go at once")
        ctx.expect(noCompile(againAnswer), "paused again alone: WebKit compiles nothing", summary(againAnswer))
        ctx.expectEqual(free, "open blocked; new blocked", "the resume of a pause never compiled in: the site's pages block again at once")
        ctx.expect(noCompile(freeAnswer), "the resume of a pause never compiled in: WebKit compiles nothing", summary(freeAnswer))
      }

      s.test("an extension without rulesets (content scripts only) doesn't count as compiling: no load-compile wait, no file watch, and new WebKit pages get no copies of it (others the profile has loaded are logged)",
             timeout: 300, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "e2e-no-rulesets-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew no rulesets probe", "version": "1.0",
                                                    "content_scripts": [["matches": ["<all_urls>"], "js": ["cs.js"], "run_at": "document_start"]]] as [String: Any])
          .write(to: folder.appending(path: "manifest.json"))
        try Data("document.documentElement.dataset.dewNoRulesets = '1';".utf8).write(to: folder.appending(path: "cs.js"))
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "no-rulesets-first"])
        let host = try await Self.host(ctx, app)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: folder)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the probe in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        await ctx.sleep(5)
        let others = host.statuses.map(\.id).filter { $0 != id }
        let mark = host.copyLog.count
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "no-rulesets-after"])
        let runs = (try? await ctx.js(page, "document.documentElement.dataset.dewNoRulesets || '-'"))?.string ?? "-"
        let pageLines = host.copyLog.dropFirst(mark).filter { $0.contains("a new page got") }
        let ofIt = host.copyLog.filter { $0.contains(id) }
        ctx.log("NO-RULESETS|other extensions loaded \(others)|compiling \(host.anyCompiling) (load \(host.loadCompiling.sorted()), relay \(host.compiling.sorted()))|its content script on a new page: \(runs)|new page lines \(pageLines)|its copy lines \(ofIt)")
        ctx.expect(!host.anyCompiling && !host.loadCompiling.contains(id), "nothing counts as compiling with it loaded")
        ctx.expect(ofIt.isEmpty, "no copy taken or looked for (no list file watched)", "\(ofIt)")
        ctx.expect(pageLines.allSatisfy { !$0.contains(id) }, "a new WebKit page gets no copy of it", "\(pageLines)")
        ctx.expectEqual(runs, "1", "its content script runs on a new WebKit page")
      }

      s.test("clones: WebKit data left for an extension Chromium no longer has (one unloaded while Chromium still listed it, its uninstall not over) goes at the next sync",
             timeout: 300, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "left-data"])
        let host = try await Self.host(ctx, app)
        let extensions = ctx.engine.extensions
        // Something installed, so the list is a real one (not the empty list the host won't act on).
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the probe in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitUntil("its WebKit folder", timeout: 60) { host.hasStoredData(id) }
        // What such an unload leaves: the WebKit folder of an extension no longer installed, not loaded, after the first sync.
        let gone = String(repeating: "abcdefghijklmnop", count: 2)
        let folder = try ctx.unwrap(host.storedDataFolder(gone), "the host's storage folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("left".utf8).write(to: folder.appending(path: "DeclarativeNetRequestContentRuleList.data"))
        ctx.onCleanup { try? FileManager.default.removeItem(at: folder) }
        await host.sync(host.loadedSources, installed: Set(extensions.installed.map(\.id)))
        let removed = await WebKitExtensionMatrixE2ESuites.poll(10) { !host.hasStoredData(gone) }
        ctx.log("LEFT-DATA|removed at the next sync \(removed)|the probe's kept \(host.hasStoredData(id))")
        ctx.expect(removed, "the next sync with Chromium's list removes the folder of an extension it no longer has")
        ctx.expect(host.hasStoredData(id), "an installed extension's folder stays")
      }

      s.test("clones: a turned-off extension keeps its WebKit data (Chromium still lists it, off), and an empty installed list while extensions are installed removes none",
             timeout: 300, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "keep-data"])
        let host = try await Self.host(ctx, app)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the probe in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitUntil("its WebKit folder", timeout: 60) { host.hasStoredData(id) }
        // Its worker answering first, its listeners added: turned off while the worker its load started is still
        // starting, then on again, Chromium ends that worker's process when it adds them. The page's new document runs
        // the probe's content script, whose ping its worker answers.
        _ = try await ctx.js(page, "(window.__bppOld = true, true)")
        page.reload(ignoringCache: false)
        try await ctx.waitForJS(page, "!window.__bppOld && document.readyState !== 'loading' && document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 15)
        try await ctx.waitUntil("its worker answering", timeout: 30) {
          (try? await WebKitExtensionBridgeE2ESuites.ask(ctx, page, "ping", "1", key: "bppPong", timeout: 3))?["pong"].double != nil
        }
        // Turned off: unloaded from WebKit, still in Chromium's list (off), its data kept.
        try await extensions.setEnabled(id, enabled: false)
        try await ctx.waitUntil("the probe gone from WebKit", timeout: 60) { host.statuses.first { $0.id == id } == nil }
        await ctx.sleep(3)
        let listedOff = extensions.installed.first { $0.id == id }.map { !$0.isEnabled } ?? false
        let keptOff = host.hasStoredData(id)
        try await extensions.setEnabled(id, enabled: true)
        try await ctx.waitUntil("the probe back in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        // An empty installed list, with the sources as they are and with none: nothing deleted.
        let sources = host.loadedSources
        await host.sync(sources, installed: [])
        await ctx.sleep(2)
        let keptEmpty = host.hasStoredData(id)
        await host.sync([], installed: [])
        await ctx.sleep(2)
        let keptEmptyUnloaded = host.hasStoredData(id)
        await host.sync(sources, installed: Set(extensions.installed.map(\.id)))
        try await ctx.waitUntil("the probe loaded again", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        ctx.log("KEEP-DATA|listed off \(listedOff)|kept off \(keptOff)|kept at an empty list \(keptEmpty)|kept at an empty list, unloaded \(keptEmptyUnloaded)|after: \(host.hasStoredData(id))")
        ctx.expect(listedOff, "Chromium's installed list has it, off")
        ctx.expect(keptOff, "turned off, its WebKit data is kept")
        ctx.expect(keptEmpty && keptEmptyUnloaded, "an empty installed list while it's installed deletes nothing (with its sources and with none)")
        ctx.expect(host.hasStoredData(id), "its data still there once the list is right again")
      }

      s.test("relay at install: an extension whose only ruleset on is rules WebKit refuses gets its dynamic rules onto WebKit pages promptly",
             timeout: 600, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "e2e-refused-only-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew refused-only rules", "version": "1.0",
                                                    "permissions": ["declarativeNetRequest"], "host_permissions": ["<all_urls>"],
                                                    "background": ["service_worker": "bg.js"],
                                                    "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules.json"]]]] as [String: Any])
          .write(to: folder.appending(path: "manifest.json"))
        // Rules Chromium takes and WebKit refuses (an alternation, which Chrome's regular expressions have and WebKit's
        // rule lists don't), and nothing else on.
        let refused = (1...20).map { i -> [String: Any] in
          ["id": i, "priority": 1, "action": ["type": "block"], "condition": ["regexFilter": "^https?://x\(i)\\.example/(a|b)", "resourceTypes": ["xmlhttprequest"]]]
        }
        try JSONSerialization.data(withJSONObject: refused).write(to: folder.appending(path: "rules.json"))
        // Its worker (the Chromium copy's) sets one dynamic rule as it starts.
        try Data("""
          chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: [77], addRules: [{ id: 77, priority: 1, action: { type: 'block' },
            condition: { urlFilter: 'dew-refused-only=d', resourceTypes: ['xmlhttprequest'] } }] });
          """.utf8).write(to: folder.appending(path: "bg.js"))
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "refused-only-first"])
        let host = try await Self.host(ctx, app)
        let extensions = ctx.engine.extensions
        let installed = Date()
        let id = try await extensions.loadUnpacked(at: folder)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the extension in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        var n = 0, landed: Double?
        while Date().timeIntervalSince(installed) < 300, landed == nil {
          n += 1
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "refused-only-\(n)"])
          let result = (try? await ctx.js(page, "fetch('/index.html?dew-refused-only=d&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked')"))?.string
          if result == "blocked" { landed = Date().timeIntervalSince(installed) } else { await ctx.sleep(3) }
        }
        let lines = host.relayConnects.filter { $0.contains(id) }.map { $0.replacingOccurrences(of: id, with: "") }
        ctx.log("REFUSED-ONLY|its dynamic rule on new WebKit tabs \(landed.map { String(format: "%.0f s", $0) } ?? "not in 300 s") after the install|compiled list written: \(host.storedDataFolder(id).map { fm.fileExists(atPath: $0.appendingPathComponent(WebKitRuleListCopies.fileName).path) } ?? false)|relay \(lines.suffix(20).joined(separator: "; "))")
        ctx.expect((landed ?? 999) < 180, "its dynamic rule reaches WebKit pages within 3 minutes of the install", landed.map { String(format: "%.0f s", $0) } ?? "not in 300 s")
      }

      s.test("relay mend: an extension turned off while WebKit compiles its rule change, then on: its broken rules store refuses a change, is mended once and the state applies, and later changes apply with nothing refused; an open page's blocking and content scripts through it all logged",
             timeout: 1500, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let probe = try await Self.copyProbe(ctx, heartbeat: true)
        let extensions = ctx.engine.extensions
        let host = probe.host, id = probe.id
        // An open page from before it goes off: its own block of `dew-copy-block=1`, and how old its content script's
        // last mark is, every second, with what Dew was doing.
        let (_, open) = try await WebKitRoutingE2ESuites.open(ctx, probe.app, probe.d, probe.w, "/extension-matrix/light.html", query: ["n": "mend-open"])
        var phase = "on"
        var timeline: [String] = []
        let watch = Task { @MainActor in
          let started = Date()
          while !Task.isCancelled, Date().timeIntervalSince(started) < 900 {
            let r = (try? await ctx.js(open, """
              fetch('/index.html?dew-copy-block=1&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked')
                .then((b) => b + ' beat ' + (document.documentElement.dataset.dewBeat ? Math.round((Date.now() - Number(document.documentElement.dataset.dewBeat)) / 100) / 10 + ' s ago' : 'none'))
              """))?.string ?? "-"
            let mending = host.relayConnects.contains { $0.contains(id) && $0.contains("mending") }
            timeline.append(String(format: "%.0f %@%@ %@", Date().timeIntervalSince(started), phase, mending ? "+mend" : "", r))
            try? await Task.sleep(for: .seconds(1))
          }
        }
        await ctx.sleep(3)
        let answersBefore = host.relayAnswerHistory[id]?.count ?? 0
        try await probe.compile(1)
        let compilingThen = host.compiling.contains(id)
        phase = "off"
        let offAt = host.relayConnects.count
        try await extensions.setEnabled(id, enabled: false)
        try await ctx.waitUntil("the probe gone from WebKit", timeout: 60) { host.statuses.first { $0.id == id } == nil }
        // Whether WebKit leaves the store broken is its own timing (some runs it doesn't): the store is made to refuse
        // here instead. The turn-off left it with no rules, so the state on the way back is a change WebKit has to make.
        // A refused insert is what WebKit's own break answers ("Failed to add dynamic rule.").
        let store = try ctx.unwrap(host.storedDataFolder(id), "its stored data folder").appending(path: "DeclarativeNetRequestRules.db")
        var rowsBefore = ""
        // A run that ends before the mend leaves no refusing store behind (the probe's copy has its own id each run).
        ctx.onCleanup { _ = try? Self.sqlite(store, "drop trigger if exists dew_e2e_refuse;") }
        // WebKit lets the store go a moment after the unload: until then it's locked (a failed try is tried again).
        try await ctx.waitUntil("the store made to refuse", timeout: 60, poll: 1) {
          rowsBefore = try Self.sqlite(store, "select id from dynamic_rules order by id;")
          _ = try Self.sqlite(store, "create trigger if not exists dew_e2e_refuse before insert on dynamic_rules begin select raise(abort, 'refused'); end;")
          return true
        }
        ctx.log("MEND|the store after the turn-off held rules [\(rowsBefore.split(separator: "\n").joined(separator: ", "))]; made to refuse inserts")
        await ctx.sleep(3)
        phase = "back on"
        try await extensions.setEnabled(id, enabled: true)
        try await ctx.waitUntil("the probe back in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        // Its state on the way back (the change from before it went off) meets the broken store: refused, mended.
        do {
          try await ctx.waitUntil("a mend", timeout: 300, poll: 1) { host.relayConnects.contains { $0.contains(id) && $0.contains("mending") } }
        } catch {
          let refused = (host.relayAnswerHistory[id] ?? []).dropFirst(answersBefore).compactMap { $0["report"] as? [String: Any] }
            .flatMap { ($0["refusals"] as? [[String: Any]] ?? []).compactMap { $0["reason"] as? String } }
          ctx.log("MEND|no mend: macOS \(ProcessInfo.processInfo.operatingSystemVersionString); turned off while compiling \(compilingThen); refused since \(refused)|relay \(host.relayConnects.filter { $0.contains(id) }.suffix(30).map { $0.replacingOccurrences(of: id, with: "") }.joined(separator: "; "))")
          throw error
        }
        // From the mend's own line: the reload and its first send can come within 0.1 s of it, before this poll sees it.
        let mendAt = (host.relayConnects.firstIndex { $0.contains(id) && $0.contains("mending") } ?? host.relayConnects.count) + 1
        let mendStarted = Date()
        let answersAtMend = host.relayAnswerHistory[id]?.count ?? 0
        // The answer that carried the broken store's refusal: the last before the new copy's.
        let answersBeforeMend = (host.relayAnswerHistory[id] ?? []).lastIndex { answer in
          ((answer["report"] as? [String: Any])?["refusals"] as? [[String: Any]] ?? []).contains { ($0["reason"] as? String).map(WebKitExtensionHost.isBrokenStore) == true }
        } ?? max(0, answersAtMend - 1)
        defer { ctx.log("MEND-TIME|the state applied \(Int(Date().timeIntervalSince(mendStarted))) s after the mend began|relay from the turn-off \(host.relayConnects.dropFirst(offAt).filter { $0.contains(id) || $0.contains("no loaded copy") }.prefix(60).map { $0.replacingOccurrences(of: id, with: "") }.joined(separator: "; "))|starts \(host.relayWakes.filter { $0.contains(id) }.suffix(10))") }
        try await ctx.waitUntil("the state applied after the mend", timeout: 600, poll: 1) {
          host.relayConnects.dropFirst(mendAt).contains { $0.contains(id) && $0.contains("sent a state") }
            && !host.compiling.contains(id) && (host.relayAnswerHistory[id]?.last?["applied"] as? Bool) == true
        }
        let mendTook = Date().timeIntervalSince(mendStarted)
        // Its rule from before the mend (rule 9, `dew-never-1`), on a new WebKit page, before the changes below replace it.
        // A new page every 10 s, 3 minutes at most: when it first blocks, and what Dew and WebKit had then (copies given
        // to it, compiling, the compiled list file's date).
        var blocks = "-", staticBlocks = "-", blockedAfter = -1
        var blockSeen: [String] = []
        let listFile = host.storedDataFolder(id)?.appending(path: WebKitRuleListCopies.fileName)
        let checkStarted = Date()
        while Date().timeIntervalSince(checkStarted) < 180 {
          let at = Int(Date().timeIntervalSince(checkStarted))
          let pageMark = host.copyLog.count
          let (_, after) = try await WebKitRoutingE2ESuites.open(ctx, probe.app, probe.d, probe.w, "/extension-matrix/light.html", query: ["n": "mend-after-\(at)"])
          blocks = (try? await ctx.js(after, "fetch('/index.html?dew-never-1&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked')"))?.string ?? "-"
          staticBlocks = (try? await ctx.js(after, "fetch('/index.html?dew-copy-block=1&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked')"))?.string ?? "-"
          let given = host.copyLog.dropFirst(pageMark).first { $0.contains("a new page got") }.map { $0.contains(id) ? "its copy" : "no copy of it" } ?? "no copies"
          let fileDate = listFile.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date }.map { "\(Int(Date().timeIntervalSince($0))) s old" } ?? "none"
          blockSeen.append("\(at) s dynamic \(blocks), static \(staticBlocks) (\(given), compiling \(host.anyCompiling), list file \(fileDate))")
          if blocks == "blocked", staticBlocks == "blocked" { blockedAfter = at; break }
          await ctx.sleep(10)
        }
        ctx.log("MEND-TIMELINE|\(blockSeen.joined(separator: "; "))")
        ctx.log("MEND-BLOCK|its rule from before the mend on new WebKit pages: \(blocks)\(blockedAfter >= 0 ? " after \(blockedAfter) s" : " for 180 s")|compiling \(host.compiling.contains(id)) load \(host.loadCompiling.contains(id))|copies \(host.copyLog.filter { $0.contains(id) || $0.contains("a new page got") }.suffix(12))")
        for answer in (host.relayAnswerHistory[id] ?? []).dropFirst(max(0, answersAtMend - 2)) {
          let report = answer["report"] as? [String: Any] ?? [:]
          ctx.log("MEND-ANSWER|applied \(answer["applied"] ?? "-")|superseded \(report["superseded"] ?? false)|skipped \(report["skipped"] ?? "-")|errors \(report["errors"] ?? answer["error"] ?? "-")|refusals \((report["refusals"] as? [[String: Any]] ?? []).compactMap { $0["reason"] as? String })|sent dynamic \(report["dynamicRules"] ?? "-")|rulesets \(report["rulesetChange"] ?? "-")|calls \(report["ruleCalls"] ?? "-")")
        }
        phase = "mended"
        let answers = (host.relayAnswerHistory[id] ?? []).dropFirst(answersBefore).compactMap { $0["report"] as? [String: Any] }
        let refusedBefore = answers.flatMap { ($0["refusals"] as? [[String: Any]] ?? []).compactMap { $0["reason"] as? String } }
        let afterMend = (host.relayAnswerHistory[id]?.last?["report"] as? [String: Any])?["refusals"] as? [[String: Any]] ?? []
        let next = try await Self.relayChange(ctx, probe, rule: "dew-mend-2", label: "a change after the mend")
        let again = try await Self.relayChange(ctx, probe, rule: "dew-mend-3", label: "and another")
        await ctx.sleep(5)
        watch.cancel()
        let mends = host.relayConnects.filter { $0.contains(id) && $0.contains("mending") }.count
        ctx.log("MEND|refused before the mend: \(refusedBefore)|relay \(host.relayConnects.filter { $0.contains(id) }.suffix(30).map { $0.replacingOccurrences(of: id, with: "") }.joined(separator: "; "))")
        ctx.log("MEND|the open page every second: \(timeline.joined(separator: ", "))")
        ctx.expect(compilingThen, "it was turned off while WebKit compiled its change")
        ctx.expect(refusedBefore.contains(where: WebKitExtensionHost.isBrokenStore), "its broken store refused a change", refusedBefore.joined(separator: "; "))
        ctx.expectEqual(mends, 1, "mended once")
        // Its state lands from the mended copy's first apply: one compile of its rules (57 to 67 s for this probe's on a
        // loaded M1), not after a background's idle end and restart (120 s more).
        ctx.expect(mendTook < 150, "the state applied within 150 s of the mend", "\(Int(mendTook)) s")
        // The new store's first apply takes all its dynamic rules (the store is empty: none left out as applied already),
        // and the rule from before the mend blocks on a new WebKit page.
        let firstAfter = (host.relayAnswerHistory[id] ?? []).dropFirst(answersBeforeMend + 1).compactMap { $0["report"] as? [String: Any] }
          .first { $0["superseded"] as? Bool != true }
        let skippedAfter = (firstAfter?["skipped"] as? [String] ?? []).contains("dynamic")
        let sentAfter = (firstAfter?["dynamicRules"] as? NSNumber)?.intValue ?? 0
        ctx.expect(firstAfter != nil && !skippedAfter && sentAfter > 0, "the first apply after the mend applied its dynamic rules", "sent \(sentAfter), dynamic skipped \(skippedAfter)")
        ctx.expectEqual(blocks, "blocked", "its rule from before the mend blocks on a new WebKit page after it")
        ctx.expectEqual(staticBlocks, "blocked", "its static rules block on a new WebKit page after the mend")
        ctx.expect(afterMend.isEmpty, "after the mend the whole state applied, nothing refused", "\(afterMend)")
        ctx.expect(next.answered && next.refusals.isEmpty && again.answered && again.refusals.isEmpty, "later changes apply, nothing refused",
                   (next.refusals + again.refusals).joined(separator: "; "))
      }

      s.test("relay: a rule WebKit refuses as invalid is left out and doesn't mend the rules store",
             timeout: 900, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let probe = try await Self.copyProbe(ctx)
        // An alternation of words: Chromium takes it, WebKit's rule lists refuse it as an unsupported regular expression (one
        // of single characters Dew would write as a class, which WebKit takes).
        let change = try await Self.relayChange(ctx, probe, rule: nil, label: "an invalid rule", regex: "^https?://a\\.example/(bb|cc)")
        let mends = probe.host.relayConnects.filter { $0.contains(probe.id) && $0.contains("mending") }.count
        ctx.expect(change.refusals.contains { $0.contains("is invalid") || $0.contains("not a supported") }, "WebKit refused the rule as invalid", change.refusals.joined(separator: "; "))
        ctx.expectEqual(mends, 0, "no mend for an invalid rule")
      }

      s.test("relay after a reload: an extension's dynamic rule changes still reach WebKit after it's turned off and on, and after a relaunch as the relay sees one (its rule ids taken again), with no rule refused; the relay's reads, steps and answers logged",
             timeout: 1800, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let probe = try await Self.copyProbe(ctx)
        let extensions = ctx.engine.extensions
        let system = try ctx.unwrap(probe.app.extensions, "the extensions system")
        let host = probe.host, id = probe.id
        /// A dynamic rule change from the popup (its Chromium copy), no waiting for WebKit.
        @MainActor func change(_ n: Int) async throws -> String {
          try await ctx.waitUntil("Dew lists the probe", timeout: 30) { system.model.info(id) != nil }
          system.togglePopup(id)
          defer { if system.popup?.extensionID == id { system.closePopup() } }
          try await ctx.waitUntil("the probe's popup", timeout: 30) { system.popup?.extensionID == id && system.popup?.handle != nil }
          let popup = try ctx.unwrap(system.popup?.handle, "the popup")
          try await ctx.waitUntil("the popup's chrome", timeout: 30) { (try? await ctx.js(popup, "!!(window.chrome && chrome.declarativeNetRequest)"))?.truthy == true }
          _ = try await ctx.js(popup, """
            (window.__dewChange = null, chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: [9], addRules: [{ id: 9, priority: 1, action: { type: 'block' },
              condition: { urlFilter: 'dew-reload-\(n)', resourceTypes: ['xmlhttprequest'] } }] })
              .then(() => chrome.declarativeNetRequest.getDynamicRules()).then((r) => { window.__dewChange = JSON.stringify(r.map((x) => x.condition.urlFilter)); },
                    (e) => { window.__dewChange = 'error: ' + e; }), true)
            """)
          var answer = ""
          _ = await WebKitExtensionMatrixE2ESuites.poll(15) { answer = (try? await ctx.js(popup, "window.__dewChange == null ? '' : String(window.__dewChange)"))?.string ?? ""; return !answer.isEmpty }
          return answer.isEmpty ? "no answer" : answer
        }
        /// After `change`, until WebKit holds the new rule (a relay answer whose report's dynamic ids include 9 and whose
        /// state came after the change), 5 minutes at most; then the relay's lines and answers since `mark`.
        @MainActor func follow(_ label: String, since lines: Int, answers: Int) async {
          let started = Date()
          var reached = false
          while Date().timeIntervalSince(started) < 300, !reached {
            await ctx.sleep(1)
            let sent = host.relayConnects.dropFirst(lines).contains { $0.contains(id) && $0.contains("sent a state") }
            reached = sent && (host.relayAnswerHistory[id]?.count ?? 0) > answers && !host.compiling.contains(id)
          }
          let lines = host.relayConnects.dropFirst(lines).filter { $0.contains(id) }.map { $0.replacingOccurrences(of: id, with: "") }
          let summaries = (host.relayAnswerHistory[id] ?? []).dropFirst(answers).map { answer -> String in
            let report = answer["report"] as? [String: Any] ?? [:]
            let ms = (report["ms"] as? [String: Any] ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            return "applied \(answer["applied"] ?? "-") calls \(report["ruleCalls"] ?? "-") ms {\(ms)} refusals \(report["refusals"] ?? []) known \(report["knownRefused"] ?? 0) memory \(report["refusedMemory"] ?? "-") errors \(report["errors"] ?? answer["error"] ?? "-")"
          }
          ctx.log("RELOAD-RELAY|\(label)|reached WebKit: \(reached) after \(Int(Date().timeIntervalSince(started))) s|lines \(lines.suffix(40).joined(separator: "; "))|answers \(summaries.joined(separator: " / "))")
          ctx.expect(reached, "\(label): the change reached WebKit")
          // A rule WebKit turned away only because it was busy compiling isn't a refusal: none left out, none remembered.
          let refused = (host.relayAnswerHistory[id] ?? []).dropFirst(answers).compactMap { ($0["report"] as? [String: Any])?["refusals"] as? [Any] }.joined().count
          ctx.expect(refused == 0, "\(label): no rule left out as refused", summaries.joined(separator: " / "))
        }
        // A dynamic rule in WebKit first (its id taken again below), then turned off and on, the change made as soon as
        // WebKit has it loaded again.
        var lines = host.relayConnects.count, answers = host.relayAnswerHistory[id]?.count ?? 0
        ctx.log("RELOAD-RELAY|before: popup's rules \(try await change(0))")
        await follow("before turning it off", since: lines, answers: answers)
        try await extensions.setEnabled(id, enabled: false)
        try await ctx.waitUntil("the probe gone from WebKit", timeout: 60) { host.statuses.first { $0.id == id } == nil }
        lines = host.relayConnects.count
        answers = host.relayAnswerHistory[id]?.count ?? 0
        try await extensions.setEnabled(id, enabled: true)
        try await ctx.waitUntil("the probe back in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        ctx.log("RELOAD-RELAY|re-enabled: popup's rules \(try await change(1))")
        await follow("re-enabled", since: lines, answers: answers)
        // A relaunch as the relay sees one: every extension unloaded and loaded again, the change made at once.
        let engine = try ctx.unwrap(probe.app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
        lines = host.relayConnects.count
        answers = host.relayAnswerHistory[id]?.count ?? 0
        host.unloadAll()
        await engine.syncExtensions()
        try await ctx.waitUntil("the probe in WebKit again", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        ctx.log("RELOAD-RELAY|relaunched: popup's rules \(try await change(2))")
        await follow("relaunched", since: lines, answers: answers)
        // Dew's record of what WebKit holds, from another WebKit (a macOS update): not trusted at the next load, so the same
        // state's dynamic rules are applied, not left as WebKit held them.
        let recordURL = host.appliedFile(id)
        var record = try ctx.unwrap((try? JSONSerialization.jsonObject(with: Data(contentsOf: recordURL))) as? [String: Any], "its record")
        let recordedWebKit = record["webkit"] as? String ?? "-"
        record["webkit"] = "another WebKit"
        try JSONSerialization.data(withJSONObject: record).write(to: recordURL)
        answers = host.relayAnswerHistory[id]?.count ?? 0
        host.unloadAll()
        await engine.syncExtensions()
        try await ctx.waitUntil("the probe in WebKit once more", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitUntil("its state applied", timeout: 300, poll: 1) {
          (host.relayAnswerHistory[id] ?? []).dropFirst(answers).contains { ($0["report"] as? [String: Any])?["superseded"] as? Bool != true && $0["applied"] as? Bool == true }
        }
        let first = (host.relayAnswerHistory[id] ?? []).dropFirst(answers).compactMap { $0["report"] as? [String: Any] }.first { $0["superseded"] as? Bool != true } ?? [:]
        let skipped = (first["skipped"] as? [String] ?? []).contains("dynamic")
        ctx.log("RELOAD-RELAY|a record from another WebKit (it was \(recordedWebKit)): dynamic skipped \(skipped), calls \(first["ruleCalls"] ?? "-")")
        ctx.expect(recordedWebKit == WebKitExtensionHost.webKitVersion, "the record names the WebKit it was made with", recordedWebKit)
        ctx.expect(!skipped, "a record from another WebKit isn't trusted: the dynamic rules are applied")
      }

      s.test("rule list copies: a compiled list file that's missing, cut short or from another WebKit version gives no copy, and a page then gets nothing from Dew (WebKit's own lists only)",
             timeout: 120, requires: [.fixtures]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "e2e-copy-fallback-\(UUID().uuidString)", directoryHint: .isDirectory)
        ctx.onCleanup { try? fm.removeItem(at: root) }
        // A compiled list in WebKit's own format, as a store writes it (an extension's file is the same format).
        let source = root.appending(path: "source", directoryHint: .isDirectory)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        let store = try ctx.unwrap(WKContentRuleListStore(url: source), "a store")
        _ = try await store.compileContentRuleList(forIdentifier: "dew-fallback",
                                                   encodedContentRuleList: #"[{"trigger":{"url-filter":"dew-fallback=1"},"action":{"type":"block"}}]"#)
        let good = source.appending(path: "ContentRuleList-dew-fallback")
        ctx.expect(fm.fileExists(atPath: good.path), "the store wrote its file")
        let copies = root.appending(path: "copies", directoryHint: .isDirectory)
        var results: [String: Bool] = [:]
        results["whole"] = await WebKitRuleListCopies.open(good, id: "dew-whole", in: copies) != nil
        results["missing"] = await WebKitRuleListCopies.open(source.appending(path: "nothing-here"), id: "dew-missing", in: copies) != nil
        let cut = root.appending(path: "cut.data")
        try Data(try Data(contentsOf: good).prefix(64)).write(to: cut)
        results["cut short"] = await WebKitRuleListCopies.open(cut, id: "dew-cut", in: copies) != nil
        // Another WebKit version's header (the store's own test call marks a file so).
        let damaged = root.appending(path: "damaged", directoryHint: .isDirectory)
        try fm.createDirectory(at: damaged, withIntermediateDirectories: true)
        try fm.copyItem(at: good, to: damaged.appending(path: "ContentRuleList-dew-fallback"))
        let damagedStore = try ctx.unwrap(WKContentRuleListStore(url: damaged), "a second store")
        let mark = NSSelectorFromString("_invalidateContentRuleListHeaderForIdentifier:")
        if damagedStore.responds(to: mark) { _ = damagedStore.perform(mark, with: "dew-fallback") }
        results["another version"] = await WebKitRuleListCopies.open(damaged.appending(path: "ContentRuleList-dew-fallback"), id: "dew-version", in: copies) != nil
        ctx.log("COPY-FALLBACK|opened: \(results.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        ctx.expectEqual(results["whole"], true, "a whole compiled list opens")
        for kind in ["missing", "cut short", "another version"] { ctx.expectEqual(results[kind], false, "a \(kind) file gives no copy") }
        // An extension whose file doesn't open: no copy, and a page gets nothing from Dew.
        let set = WebKitRuleListCopies(folder: copies)
        let refreshed = await set.refresh("dew-cut", from: cut, baseURL: try ctx.unwrap(URL(string: "webkit-extension://dew-cut/"), "a base"))
        let controller = WKUserContentController()
        let given = set.give(to: controller)
        ctx.log("COPY-FALLBACK|refresh from a cut-short file: \(refreshed), copies \(set.copies.count), given to a page \(given)")
        ctx.expect(!refreshed && set.copies.isEmpty && given.isEmpty, "no copy from a file that doesn't open, nothing given")
        // A copy is off disk once its extension goes (uninstalled or turned off: unloaded); a list kept from before a pause
        // stays for its next load, which takes it back only when compiled from the same (its stamp), and goes with the
        // extension's data. Every one goes once its profile's extension data goes.
        let kept = WebKitRuleListCopies(folder: copies)
        let keptBase = try ctx.unwrap(URL(string: "chrome-extension://dew-kept/"), "a base")
        let copyFile = copies.appending(path: "ContentRuleList-dew-kept"), beforeFile = copies.appending(path: "before-pause/ContentRuleList-dew-kept")
        _ = await kept.refresh("dew-kept", from: good, baseURL: keptBase)
        await kept.keepBeforePause("dew-kept", from: good, baseURL: keptBase, stamp: "one")
        kept.dropBeforePause("dew-kept")
        ctx.expect(!fm.fileExists(atPath: beforeFile.path) && fm.fileExists(atPath: copyFile.path),
                   "no pause in force any more: the list from before it is off disk, the copy stays", "")
        for round in ["unloaded", "profile removed"] {
          _ = await kept.refresh("dew-kept", from: good, baseURL: keptBase)
          await kept.keepBeforePause("dew-kept", from: good, baseURL: keptBase, stamp: "one")
          ctx.expect(kept.hasBeforePause("dew-kept") && fm.fileExists(atPath: copyFile.path) && fm.fileExists(atPath: beforeFile.path),
                     "\(round): the copy and the list from before a pause are kept on disk", "")
          if round == "unloaded" {
            kept.forget("dew-kept")
            ctx.expect(!kept.hasBeforePause("dew-kept") && !fm.fileExists(atPath: copyFile.path) && fm.fileExists(atPath: beforeFile.path),
                       "unloaded: the copy is off disk, the list from before a pause kept for its next load", "")
            let same = await kept.restoreBeforePause("dew-kept", baseURL: keptBase, stamp: "one")
            ctx.expect(same && kept.hasBeforePause("dew-kept"), "its next load, compiled from the same: the list from before a pause back", "")
            kept.forget("dew-kept")
            let other = await kept.restoreBeforePause("dew-kept", baseURL: keptBase, stamp: "two")
            ctx.expect(!other && !kept.hasBeforePause("dew-kept") && !fm.fileExists(atPath: beforeFile.path),
                       "its next load, compiled from something else (updated): the list from before a pause goes", "")
            await kept.keepBeforePause("dew-kept", from: good, baseURL: keptBase, stamp: "one")
            kept.forget("dew-kept")
            _ = await kept.refresh("dew-kept", from: good, baseURL: keptBase)
            kept.removeFiles { $0 == "dew-kept" }
            ctx.expect(!fm.fileExists(atPath: beforeFile.path) && !fm.fileExists(atPath: copyFile.path) && !kept.hasFiles("dew-kept"),
                       "its data removed (uninstalled, while Dew was closed too): the copy and the list from before a pause are off disk", "")
          } else {
            kept.removeAll()
            ctx.expect(!kept.hasBeforePause("dew-kept") && !fm.fileExists(atPath: copyFile.path) && !fm.fileExists(atPath: beforeFile.path),
                       "\(round): both are off disk", "")
          }
        }
        ctx.expect(!fm.fileExists(atPath: copies.path), "profile removed: the copies' folder is gone", "")
        // In the host's folder, beside its clones: the clone prune after each sync leaves it (a list kept from before a
        // pause is there for the next launch) and takes the clones no host loads.
        let profile = root.appending(path: "profile", directoryHint: .isDirectory)
        let hosted = WebKitRuleListCopies(folder: profile.appending(path: WebKitRuleListCopies.folderName(UUID()), directoryHint: .isDirectory))
        let unused = profile.appending(path: String(repeating: "a", count: 32), directoryHint: .isDirectory).appending(path: "1.0", directoryHint: .isDirectory)
        try fm.createDirectory(at: unused, withIntermediateDirectories: true)
        await hosted.keepBeforePause("dew-pruned", from: good, baseURL: keptBase, stamp: "one")
        WebKitExtensionClone.prune(keeping: [], root: profile)
        hosted.forget("dew-pruned")
        let afterPrune = await hosted.restoreBeforePause("dew-pruned", baseURL: keptBase, stamp: "one")
        ctx.log("COPY-FALLBACK|after the clone prune: \(hosted.beforePauseOnDisk("dew-pruned")), restored \(afterPrune), an unused clone \(fm.fileExists(atPath: unused.path) ? "kept" : "gone")")
        ctx.expect(afterPrune, "the clone prune leaves a list kept from before a pause for the next load", hosted.beforePauseOnDisk("dew-pruned"))
        ctx.expect(!fm.fileExists(atPath: unused.path), "the clone prune still takes a clone no host loads", "")
      }

      s.test("a rule that swaps a page's script for the extension's own stand-in (as uBlock Origin Lite's do) works on a WebKit page as on a Chromium page, a dynamic-URL stand-in too",
             timeout: 90, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/dnr-redirect-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "dnr-redirect-first"])
        let host = try await Self.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        let context = host.context(for: id)
        ctx.expectEqual(context?.permissionStatus(for: .declarativeNetRequestWithHostAccess), .grantedExplicitly,
                        "WebKit's copy may redirect (declarativeNetRequest and host access in Chromium)")
        ctx.log("WebKit's copy: problems \(host.statuses.first { $0.id == id }?.problems ?? []); declarativeNetRequest "
                + "\(context.map { "\($0.permissionStatus(for: .declarativeNetRequest).rawValue)" } ?? "-"), all hosts "
                + "\(context.map { "\($0.permissionStatus(for: URL(string: "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js")!).rawValue)" } ?? "-")")
        // The fixture's two ad scripts: swapped, each says so (no request leaves; nothing needs the network).
        var seen: [String: [String]] = [:]
        for alt in [true, false] {
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/adblock/ads.html", query: ["n": "dnr-redirect-\(alt ? "c" : "w")"], alt: alt)
          ctx.expectEqual(page.pageEngine, alt ? .chromium : .webkit, "the page in its engine")
          let ads = try await ctx.waitForJS(page, "window.__ads", timeout: 30)
          let swapped = (try await ctx.js(page, "JSON.stringify((window.__dnrStandIns || []).slice().sort())").string) ?? "[]"
          let name = alt ? "Chromium" : "WebKit"
          ctx.log("\(name): scripts \(ads.brief()), stand-ins that ran \(swapped)")
          seen[name] = (try? JSONSerialization.jsonObject(with: Data(swapped.utf8))) as? [String] ?? []
        }
        // Each kind of redirect (to an extension path, to a data: URL, by a regex substitution) and a block, on scripts
        // from a host that doesn't resolve: both engines run the extension's own stand-in (WebKit doesn't follow a
        // redirect to a data: URL, and logs it).
        var kinds: [String: [String]] = [:]
        for alt in [true, false] {
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/redirects.html",
                                                                query: ["n": "dnr-kinds-\(alt ? "c" : "w")"], alt: alt)
          let outcome = try await ctx.waitForJS(page, "window.__redirects", timeout: 30)
          let ran = (try await ctx.js(page, "JSON.stringify(window.__ran.slice().sort())").string) ?? "[]"
          ctx.log("\(alt ? "Chromium" : "WebKit") redirect kinds: \(outcome.brief()), ran \(ran)")
          kinds[alt ? "Chromium" : "WebKit"] = (try? JSONSerialization.jsonObject(with: Data(ran.utf8))) as? [String] ?? []
        }
        ctx.expect(kinds["Chromium"]?.contains("path") == true && kinds["WebKit"]?.contains("path") == true,
                   "a redirect to the extension's own file runs in both engines", "\(kinds)")
        ctx.expectEqual(seen["Chromium"] ?? [], ["adsense", "gpt"], "on a Chromium page both stand-ins ran")
        ctx.expectEqual(seen["WebKit"] ?? [], seen["Chromium"] ?? [], "on a WebKit page the same stand-ins ran")
      }

      s.test("clones: an extension's web-accessible pages get Dew's shim as their first script in new files (Chromium's untouched), a page whose own policy would block it is left as it is and counted, and a page that isn't web-accessible stays the hard link",
             timeout: 30, requires: []) { ctx in
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appending(path: "e2e-frame-pages-\(UUID().uuidString)", directoryHint: .isDirectory)
        ctx.onCleanup { try? fm.removeItem(at: base) }
        let original = base.appending(path: "ext", directoryHint: .isDirectory)
        try fm.createDirectory(at: original.appending(path: "menu"), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "frame pages", "version": "1",
                                                    "content_scripts": [["matches": ["<all_urls>"], "js": ["cs.js"]]],
                                                    "web_accessible_resources": [["resources": ["head.html", "bare.html", "blocked.html", "menu/*", "icon.png"],
                                                                                  "matches": ["<all_urls>"]]]] as [String: Any])
          .write(to: original.appending(path: "manifest.json"))
        let pages = [
          "head.html": "<!doctype html><html lang=en><head data-x=1><meta charset=utf-8><script src=a.js integrity=\"sha384-x\"></script></head><body></body></html>",
          "bare.html": "<p>no head</p><script src=a.js></script>",
          "blocked.html": "<!doctype html><head><meta http-equiv=\"Content-Security-Policy\" content=\"script-src 'sha256-abc'\"></head><script src=a.js></script>",
          "menu/list.html": "<!doctype html><HTML><body><script src=../a.js></script></body></HTML>",
          "private.html": "<!doctype html><head></head><script src=a.js></script>",
          "cs.js": "", "a.js": "",
        ]
        for (path, text) in pages { try Data(text.utf8).write(to: original.appending(path: path)) }
        let clone = try await WebKitExtensionClone.make(from: original, id: "dewframepagesprobeaaaaaaaaaaaaaa", version: "1", root: base.appending(path: "clones"))
        let record = WebKitExtensionClone.framePages(in: clone)
        ctx.expectEqual(record, .init(given: 3, blocked: ["blocked.html"]), "three pages given the shim, the one whose policy leaves out the extension's own scripts counted")
        let tag = "<script src=\"/\(WebKitExtensionShim.fileName)\"></script>"
        func read(_ folder: URL, _ path: String) -> String { (try? String(contentsOf: folder.appending(path: path), encoding: .utf8)) ?? "" }
        func inode(_ folder: URL, _ path: String) -> Int? { (try? fm.attributesOfItem(atPath: folder.appending(path: path).path))?[.systemFileNumber] as? Int }
        ctx.expectEqual(read(clone, "head.html"), pages["head.html"]!.replacingOccurrences(of: "<head data-x=1>", with: "<head data-x=1>" + tag), "first in its head, its own script and hash as they were")
        ctx.expectEqual(read(clone, "bare.html"), tag + pages["bare.html"]!, "first in a page with no head or html tag")
        ctx.expectEqual(read(clone, "menu/list.html"), pages["menu/list.html"]!.replacingOccurrences(of: "<HTML>", with: "<HTML>" + tag), "a page a pattern names, after its html tag")
        for path in ["head.html", "bare.html", "menu/list.html"] {
          ctx.expectEqual(read(original, path), pages[path], "the extension's own \(path) untouched")
          ctx.expect(inode(clone, path) != inode(original, path), "the copy's \(path) is a file of its own")
        }
        for path in ["blocked.html", "private.html"] {
          ctx.expectEqual(read(clone, path), pages[path], "\(path) as it was")
          ctx.expect(inode(clone, path) != nil && inode(clone, path) == inode(original, path), "\(path) still the hard link to the extension's own")
        }
        let manifest = (try? JSONSerialization.jsonObject(with: Data(contentsOf: clone.appending(path: "manifest.json")))) as? [String: Any] ?? [:]
        let resources = ((manifest["web_accessible_resources"] as? [[String: Any]])?.first?["resources"] as? [String]) ?? []
        ctx.expect(resources.contains(WebKitExtensionShim.fileName), "the shim is web-accessible where the pages are", "\(resources)")
      }

      s.test("clones: an update's old version and an uninstalled extension's clone go, the extension's own files stay, and a file of the clone's own names in its folder is never written through",
             timeout: 30, requires: []) { ctx in
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appending(path: "e2e-clones-\(UUID().uuidString)", directoryHint: .isDirectory)
        ctx.onCleanup { try? fm.removeItem(at: scratch) }
        let root = scratch.appending(path: "clones", directoryHint: .isDirectory)
        @MainActor func extensionFolder(_ name: String, version: String) throws -> URL {
          let folder = scratch.appending(path: name, directoryHint: .isDirectory)
          try fm.createDirectory(at: folder, withIntermediateDirectories: true)
          let manifest: [String: Any] = ["manifest_version": 3, "name": name, "version": version,
                                         "content_scripts": [["matches": ["<all_urls>"], "js": ["cs.js"]]]]
          try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appending(path: "manifest.json"))
          try Data("// \(name)".utf8).write(to: folder.appending(path: "cs.js"))
          // Files named as the clone's own: Chromium's, never to be changed through a hard link.
          try Data("theirs".utf8).write(to: folder.appending(path: WebKitExtensionShim.fileName))
          try Data("theirs".utf8).write(to: folder.appending(path: ".dew-clone"))
          return folder
        }
        let id = "abcdefghijklmnopabcdefghijklmnop", other = "ponmlkjihgfedcbaponmlkjihgfedcba"
        let v1 = try extensionFolder("one-1", version: "1")
        let old = try await WebKitExtensionClone.make(from: v1, id: id, version: "1", root: root)
        ctx.expectEqual(try String(contentsOf: v1.appending(path: WebKitExtensionShim.fileName), encoding: .utf8), "theirs",
                        "the extension's file named as the shim is untouched")
        ctx.expectEqual(try String(contentsOf: v1.appending(path: ".dew-clone"), encoding: .utf8), "theirs",
                        "and its file named as the clone's stamp")
        ctx.expectEqual(try String(contentsOf: old.appending(path: WebKitExtensionShim.fileName), encoding: .utf8), WebKitExtensionShim.source,
                        "the clone has the shim")
        let v2 = try extensionFolder("one-2", version: "2")
        let new = try await WebKitExtensionClone.make(from: v2, id: id, version: "2", root: root)
        let gone = try await WebKitExtensionClone.make(from: try extensionFolder("other", version: "1"), id: other, version: "1", root: root)
        // An update loaded (version 2 in use) and the other extension uninstalled: only version 2's clone stays.
        WebKitExtensionClone.prune(keeping: [new], root: root)
        ctx.expect(!fm.fileExists(atPath: old.path), "the old version's clone went")
        ctx.expect(!fm.fileExists(atPath: gone.path) && !fm.fileExists(atPath: root.appending(path: other).path), "the uninstalled one's went")
        ctx.expect(fm.fileExists(atPath: new.appending(path: "cs.js").path), "the version in use stays")
        ctx.expect(fm.fileExists(atPath: v1.appending(path: "cs.js").path), "the extension's own files stay")
        try await ctx.waitUntil("what was moved aside is deleted", timeout: 10) {
          ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).allSatisfy { !$0.hasPrefix(".gone-") }
        }
        // Made again right after, a clone starts afresh.
        let again = try await WebKitExtensionClone.make(from: v1, id: id, version: "1", root: root)
        ctx.expect(fm.fileExists(atPath: again.appending(path: "cs.js").path), "a clone made again after a prune is whole")
      }

      s.test("live: Chrome Web Store installs run on WebKit pages: uBlock Origin Lite blocks a page's ads there (they load before it's in); Bitwarden's page side loads and its popup (Chromium's, over the WebKit page) shows its own page",
             timeout: 600, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let ublock = "ddkjiahejlhfcafbddmgiahcphecmpfh", bitwarden = "nngceckbapebfimnlniiiahkandclblb"
        // Before they're in: a WebKit page's ads load (the ad networks answer from this Mac).
        let (_, plain) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/adblock/ads.html", query: ["n": "wkx-ads-off"])
        let shown = try await ctx.waitForJS(plain, "window.__ads", timeout: 30)
        ctx.log("before: \(shown.brief())")
        guard shown["adsense"].string == "loaded" else { try ctx.skip("the ad networks don't answer from this Mac (or a blocker is in): \(shown.brief())") }
        // In: the store installs reach WebKit by themselves.
        try await Self.installFromStore(ctx, ublock, "uBlock Origin Lite")
        try await Self.installFromStore(ctx, bitwarden, "Bitwarden")
        let host = try await Self.host(ctx, app)
        for status in host.statuses {
          ctx.log("\(status.name) (\(status.id)): loaded \(status.loaded); problems: \(status.problems.joined(separator: " | "))")
        }
        for id in [ublock, bitwarden] {
          let status = host.statuses.first { $0.id == id }
          ctx.expect(status?.loaded == true, "\(id) loaded into WebKit", status?.problems.joined(separator: "; "))
        }
        // A worker's first run may open a page of its own (a welcome page, Chromium's) in front: let it come first.
        await ctx.sleep(4)
        // Its first run may switch its rule lists, which WebKit compiles again: the page is loaded again until they block
        // (each load's requests are new ones), and how long that took is logged.
        let (_, ads) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/adblock/ads.html", query: ["n": "wkx-ads-on"])
        let started = Date()
        var blocked = try await ctx.waitForJS(ads, "window.__ads", timeout: 30)
        ctx.log("on, first load: \(blocked.brief())")
        // The same page on Chromium, as uBlock Origin Lite leaves it there.
        var chromiumSource: JSONValue?
        if let (_, chromiumAds) = try? await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/adblock/ads.html", query: ["n": "wkx-ads-chromium"], alt: true),
           (try? await ctx.waitForJS(chromiumAds, "window.__ads", timeout: 30)) != nil {
          chromiumSource = try? await ctx.waitForJS(chromiumAds, "window.__adsSource", timeout: 10)
          ctx.log("the Chromium page's ad scripts: \(chromiumSource?.brief() ?? "-")")
        }
        // Kept from the network: blocked, or a blocker's stand-in in its place (uBlock Origin Lite redirects both scripts to
        // its own, on Chromium pages too).
        var source = (try? await ctx.waitForJS(ads, "window.__adsSource", timeout: 30)) ?? .null
        let kept = { (s: JSONValue) in ["adsense", "gpt"].allSatisfy { ["blocked", "stand-in"].contains(s[$0].string ?? "") } }
        while !kept(source), Date().timeIntervalSince(started) < 90 {
          await ctx.sleep(5)
          _ = try await ctx.js(ads, "(window.__wkxOld = true)")
          ads.reload(ignoringCache: true)
          // A reload as the relay's compile lands has been seen to take longer: how long, and what the page was doing.
          let reloaded = Date()
          let again = await WebKitExtensionMatrixE2ESuites.poll(60) { (try? await ctx.js(ads, "window.__wkxOld !== true")).map(\.truthy) == true }
          let took = Date().timeIntervalSince(reloaded)
          if took > 15 || !again {
            let doing = (try? await ctx.js(ads, "[document.readyState, location.search, !!window.__wkxOld].join(' ')"))?.string ?? "no answer"
            ctx.log("ADS-RELOAD|the reload at \(Int(reloaded.timeIntervalSince(started))) s: \(again ? "loaded after \(Int(took)) s" : "not loaded in 60 s"); the page: \(doing); loading \((ads as? WebKitBrowserHandle)?.webView.isLoading.description ?? "-"); compiling \(host.compiling.contains(ublock))")
          }
          ctx.expect(again && took <= 15, "the page loaded again within 15 s", "\(Int(took)) s")
          guard again else { break }
          blocked = try await ctx.waitForJS(ads, "window.__ads", timeout: 30)
          source = (try? await ctx.waitForJS(ads, "window.__adsSource", timeout: 30)) ?? .null
          ctx.log("on, \(Int(Date().timeIntervalSince(started))) s: \(blocked.brief()), from \(source.brief())")
        }
        ctx.metric("webkit_extensions.ublock_blocks_after_s", Date().timeIntervalSince(started), unit: "s")
        ctx.expect(["blocked", "stand-in"].contains(source["adsense"].string ?? ""), "uBlock Origin Lite kept AdSense's script from the WebKit page (blocked or its stand-in)", source.brief())
        ctx.expect(["blocked", "stand-in"].contains(source["gpt"].string ?? ""), "uBlock Origin Lite kept Google's ad tag from the WebKit page (blocked or its stand-in)", source.brief())
        if let chromiumSource {
          ctx.expectEqual(source.brief(), chromiumSource.brief(), "the WebKit page's ad scripts as the Chromium page's")
        }
        _ = ctx.capture(w, "webkit-extensions/live-ads")
        // Bitwarden's toolbar button over a WebKit page in front: Chromium's popup, its own page, over the WebKit page.
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "wkx-bitwarden"])
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        try await ctx.waitUntil("Dew lists Bitwarden", timeout: 10) { system.model.info(bitwarden) != nil }
        system.togglePopup(bitwarden)
        ctx.onCleanup { if system.popup?.extensionID == bitwarden { system.closePopup() } }
        try await ctx.waitUntil("Bitwarden's popup shows", timeout: 15) { system.popup?.extensionID == bitwarden && system.popup?.handle != nil }
        let popup = try ctx.unwrap(system.popup?.handle, "Bitwarden's popup page")
        do {
          try await ctx.waitForJS(popup, "document.body && document.body.innerText.trim().length > 0", timeout: 45)
        } catch {
          let state = try? await ctx.js(popup, "JSON.stringify({ready: document.readyState, html: document.documentElement.outerHTML.length})")
          ctx.log("Bitwarden's popup: \(popup.state.url?.absoluteString ?? "no address"), \(state?.string ?? "no answer")")
          throw error
        }
        let text = try await ctx.js(popup, "document.body.innerText.trim().slice(0, 300)").string ?? ""
        ctx.log("Bitwarden's popup says: \(text.replacingOccurrences(of: "\n", with: " / "))")
        _ = ctx.capture(w, "webkit-extensions/live-bitwarden-popup")
      }

      s.test("live: how long WebKit takes to block with uBlock Origin Lite's rules, kept on disk or not (its controller persistent or not)",
             timeout: 600, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let ublock = "ddkjiahejlhfcafbddmgiahcphecmpfh"
        let (_, plain) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/adblock/ads.html", query: ["n": "wkx-compile-off"])
        let shown = try await ctx.waitForJS(plain, "window.__ads", timeout: 30)
        guard shown["adsense"].string == "loaded" else { try ctx.skip("the ad networks don't answer from this Mac (or a blocker is in): \(shown.brief())") }
        try await Self.installFromStore(ctx, ublock, "uBlock Origin Lite")
        let engine = try ctx.unwrap(app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
        let source = try ctx.unwrap(await engine.chromiumExtensionSources(for: .shared).first { $0.id == ublock }, "uBlock Origin Lite in Chromium")
        let clone = try await WebKitExtensionClone.make(from: source.folder, id: ublock, version: source.version,
                                                  root: FileManager.default.temporaryDirectory.appending(path: "e2e-compile-\(UUID().uuidString)"))
        ctx.onCleanup { try? FileManager.default.removeItem(at: clone.deletingLastPathComponent().deletingLastPathComponent()) }
        var load = 0
        /// From loading the clone into a controller of `configuration` until a page's ads are blocked (each try a new load).
        @MainActor func blocked(_ configuration: WKWebExtensionController.Configuration, _ label: String) async throws -> Double {
          let controller = WKWebExtensionController(configuration: configuration)
          let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: clone))
          context.uniqueIdentifier = ublock
          // The page's store is a throwaway one, which WebKit counts as private.
          context.hasAccessToPrivateData = true
          WebKitExtensionHost.grant(.atInstall, to: context)
          let pageConfiguration = WKWebViewConfiguration()
          pageConfiguration.webExtensionController = controller
          pageConfiguration.websiteDataStore = .nonPersistent()
          let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: pageConfiguration)
          let started = Date()
          try controller.load(context)
          defer { try? controller.unload(context) }
          var last = ""
          while Date().timeIntervalSince(started) < 90 {
            load += 1
            let n = "wkx-compile-\(load)"
            view.load(URLRequest(url: try ctx.fixture("/adblock/ads.html", ["n": n]), cachePolicy: .reloadIgnoringLocalAndRemoteCacheData))
            let asked = Date()
            while Date().timeIntervalSince(asked) < 30 {
              try? await Task.sleep(for: .milliseconds(100))
              let state = (try? await view.evaluateJavaScript("location.search.includes('n=\(n)') && window.__adsSource ? JSON.stringify(window.__adsSource) : ''")) as? String ?? ""
              guard !state.isEmpty else { continue }
              last = state
              break
            }
            let ads = (try? JSONSerialization.jsonObject(with: Data(last.utf8))) as? [String: Any] ?? [:]
            // Kept from the network: blocked, or its stand-in in the script's place (its redirect rules).
            if ["adsense", "gpt"].allSatisfy({ ["blocked", "stand-in"].contains(ads[$0] as? String ?? "") }) {
              let seconds = Date().timeIntervalSince(started)
              ctx.log("\(label): kept from the network \(String(format: "%.2f", seconds)) s after the load (\(load) page loads so far): \(last)")
              return seconds
            }
          }
          throw E2EFailure(description: "\(label): never kept from the network in 90 s (last: \(last))")
        }
        let cold = UUID()
        ctx.onCleanup { WebKitExtensionHost.removeAllData(identifier: cold) }
        let nonPersistent = try await blocked(.nonPersistent(), "not kept, first")
        let nonPersistentAgain = try await blocked(.nonPersistent(), "not kept, again in the same run")
        let persistentCold = try await blocked(.init(identifier: cold), "kept, first (compiles)")
        let persistentWarm = try await blocked(.init(identifier: cold), "kept, again (compiled rules on disk)")
        ctx.metric("webkit_extensions.ublock_nonpersistent_block_s", nonPersistent, unit: "s")
        ctx.metric("webkit_extensions.ublock_nonpersistent_again_block_s", nonPersistentAgain, unit: "s")
        ctx.metric("webkit_extensions.ublock_persistent_cold_block_s", persistentCold, unit: "s")
        ctx.metric("webkit_extensions.ublock_persistent_warm_block_s", persistentWarm, unit: "s")
      }

      for (size, label) in [(30000, ""), (120000, " (a big blocker's size)")] {
      s.test("WebKit's rule compiles (measured)\(label): a page's blocking while a big ruleset compiles at load, at a ruleset change and at a session-rule change; two changes at once; a change as the extension loads",
             timeout: 600, requires: [.fixtures]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "e2e-compiles-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root.appending(path: "rules"), withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: root) }
        let manifest: [String: Any] = [
          "manifest_version": 3, "name": "Compiles", "version": "1.0", "permissions": ["declarativeNetRequest", "nativeMessaging"],
          "background": ["service_worker": "bg.js"],
          "declarative_net_request": ["rule_resources": [
            ["id": "main", "enabled": true, "path": "rules/main.json"],
            ["id": "extra", "enabled": false, "path": "rules/extra.json"],
            ["id": "extra2", "enabled": false, "path": "rules/extra2.json"],
          ]],
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: root.appending(path: "manifest.json"))
        /// `size` rules that match nothing the page asks for, after `first`.
        func ruleset(_ name: String, first: [[String: Any]]) throws {
          var rules = first
          for i in 0..<size {
            rules.append(["id": 1000 + i, "priority": 1, "action": ["type": "block"],
                          "condition": ["urlFilter": "||dew-\(name)-\(i).invalid^", "resourceTypes": ["xmlhttprequest", "script", "image"]]])
          }
          try JSONSerialization.data(withJSONObject: rules).write(to: root.appending(path: "rules/\(name).json"))
        }
        try ruleset("main", first: [["id": 1, "priority": 1, "action": ["type": "block"],
                                     "condition": ["urlFilter": "dew-compile=a", "resourceTypes": ["xmlhttprequest"]]]])
        try ruleset("extra", first: [["id": 2, "priority": 1, "action": ["type": "block"],
                                      "condition": ["urlFilter": "dew-compile=x", "resourceTypes": ["xmlhttprequest"]]]])
        try ruleset("extra2", first: [])
        try Data("""
          const dnr = chrome.declarativeNetRequest;
          const session = (id) => ({ id, priority: 1, action: { type: 'block' }, condition: { urlFilter: '||dew-session-' + id + '.invalid^', resourceTypes: ['ping'] } });
          const ops = {
            enable: () => dnr.updateEnabledRulesets({ enableRulesetIds: ['extra'] }),
            disable: () => dnr.updateEnabledRulesets({ disableRulesetIds: ['extra'] }),
            session: async () => { const now = await dnr.getSessionRules(); return dnr.updateSessionRules({ removeRuleIds: now.map((r) => r.id), addRules: [session(now.length ? 2 : 1)] }); },
            twoAtOnce: () => Promise.allSettled([dnr.updateEnabledRulesets({ enableRulesetIds: ['extra'] }), dnr.updateEnabledRulesets({ enableRulesetIds: ['extra2'] })])
              .then((all) => { const bad = all.filter((r) => r.status === 'rejected').map((r) => String(r.reason && r.reason.message || r.reason)); if (bad.length) throw new Error(bad.join(' | ')); }),
            enabled: () => dnr.getEnabledRulesets(),
            mainOff: () => dnr.updateEnabledRulesets({ disableRulesetIds: ['main'] }),
            mainOn: () => dnr.updateEnabledRulesets({ enableRulesetIds: ['main'] }),
          };
          const port = chrome.runtime.connectNative('dew');
          port.onMessage.addListener(async (m) => {
            const at = Date.now();
            try { const value = await ops[m.op](); port.postMessage({ op: m.op, ok: true, ms: Date.now() - at, value: value === undefined ? null : value }); }
            catch (e) { port.postMessage({ op: m.op, ok: false, ms: Date.now() - at, error: String(e && e.message || e) }); }
          });
          port.postMessage({ hello: true });
          """.utf8).write(to: root.appending(path: "bg.js"))

        let pageConfiguration = WKWebViewConfiguration()
        pageConfiguration.websiteDataStore = .nonPersistent()
        var view = WKWebView()
        var catcher = NativePortCatcher()
        var controller = WKWebExtensionController(configuration: .nonPersistent())
        var context: WKWebExtensionContext?
        /// A new controller (kept on disk, as Dew's host: its own folder, so nothing is compiled already) and the
        /// extension loaded into it; `then` runs as soon as its background says hello.
        @MainActor func load(_ then: ((NativePortCatcher) -> Void)? = nil) async throws -> Date {
          if let context { try? controller.unload(context) }
          let store = UUID()
          ctx.onCleanup { WebKitExtensionHost.removeAllData(identifier: store) }
          controller = WKWebExtensionController(configuration: .init(identifier: store))
          catcher = NativePortCatcher()
          controller.delegate = catcher
          let next = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: root))
          next.uniqueIdentifier = "dew-compiles"
          next.hasAccessToPrivateData = true
          WebKitExtensionHost.grant(.atInstall, to: next)
          next.setPermissionStatus(.grantedExplicitly, for: .nativeMessaging)
          let configuration = pageConfiguration.copy() as! WKWebViewConfiguration
          configuration.webExtensionController = controller
          view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
          let loaded = Date()
          try controller.load(next)
          context = next
          try await ctx.waitUntil("the background says hello", timeout: 30) { catcher.message?["hello"] as? Bool == true }
          then?(catcher)
          view.load(URLRequest(url: try ctx.fixture("/index.html", ["n": "compiles"])))
          try await ctx.waitUntil("the page", timeout: 15) { (try? await view.evaluateJavaScript("document.readyState") as? String) == "complete" }
          return loaded
        }
        /// Whether the page's request for the blocked address is blocked now ("goes", "blocked" or "hangs").
        @MainActor func sample(_ what: String = "a") async -> String {
          (try? await view.callAsyncJavaScript("""
            const gone = new AbortController(); const timer = setTimeout(() => gone.abort(), 2000);
            try { await fetch('/index.html?dew-compile=\(what)&t=' + Math.random(), { signal: gone.signal, cache: 'no-store' }); return 'goes'; }
            catch (e) { return gone.signal.aborted ? 'hangs' : 'blocked'; } finally { clearTimeout(timer); }
            """, contentWorld: .page) as? String) ?? "no answer"
        }
        /// `op` in the background while the page samples every 250 ms: the op's answer and what the page saw.
        @MainActor func during(_ op: String) async -> String {
          let before = catcher.messages.count
          // The app's main thread meanwhile (Chromium's UI thread too): what WebKit does there for the change.
          let stalls = MainThreadStalls()
          stalls.start()
          defer { stalls.stop() }
          catcher.port?.sendMessage(["op": op]) { _ in }
          var seen: [String: Int] = [:]
          let started = Date()
          while catcher.messages.count == before, Date().timeIntervalSince(started) < 180 {
            seen[await sample(), default: 0] += 1
            try? await Task.sleep(for: .milliseconds(250))
          }
          let answer = catcher.messages.count > before ? catcher.messages[before] : ["op": op, "ok": "no answer in 180 s"]
          return "\(op): ok \(answer["ok"] ?? "-") in \(answer["ms"] ?? "-") ms\(answer["error"].map { " (\($0))" } ?? ""); the page meanwhile \(seen.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")); main thread \(stalls.summary)"
        }

        // At load: how long until the page is blocked, and what it sees before.
        let loadStalls = MainThreadStalls()
        loadStalls.start()
        let loaded = try await load()
        var first: [String: Int] = [:]
        var blockedAt: Double?
        while Date().timeIntervalSince(loaded) < 180 {
          let now = await sample()
          first[now, default: 0] += 1
          if now == "blocked" { blockedAt = Date().timeIntervalSince(loaded); break }
          try? await Task.sleep(for: .milliseconds(250))
        }
        loadStalls.stop()
        ctx.log("COMPILE|load|blocked \(blockedAt.map { String(format: "%.1f s", $0) } ?? "never in 180 s") after the load; before that the page saw \(first.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))|main thread \(loadStalls.summary)")
        for op in ["session", "enable", "disable", "enable", "disable", "twoAtOnce", "disable"] {
          ctx.log("COMPILE|\(await during(op))")
        }
        // A change as the extension loads (its own compile at load still running).
        _ = try await load { catcher in catcher.port?.sendMessage(["op": "enable"]) { _ in } }
        try await ctx.waitUntil("the change's answer", timeout: 180) { catcher.messages.count > 1 }
        let atLoad = catcher.messages[1]
        ctx.log("COMPILE|enable as it loads: ok \(atLoad["ok"] ?? "-") in \(atLoad["ms"] ?? "-") ms\(atLoad["error"].map { " (\($0))" } ?? "")")
        let settle = Date()
        var after = ""
        while Date().timeIntervalSince(settle) < 120 {
          after = await sample()
          if after == "blocked" { break }
          try? await Task.sleep(for: .milliseconds(500))
        }
        let before = catcher.messages.count
        catcher.port?.sendMessage(["op": "enabled"]) { _ in }
        try await ctx.waitUntil("the enabled rulesets", timeout: 30) { catcher.messages.count > before }
        try? await Task.sleep(for: .seconds(5))
        ctx.log("COMPILE|after a change as it loads: a \(after) \(Int(Date().timeIntervalSince(settle))) s on, x (extra's rule) \(await sample("x")) 5 s later; enabled \(catcher.messages[before]["value"] ?? "-")")
        // Every rule turned off (an extension left with no rules: WebKit removes its compiled list) as the extension
        // loads, and again once it's settled.
        _ = try await load { catcher in catcher.port?.sendMessage(["op": "mainOff"]) { _ in } }
        try await ctx.waitUntil("the answer", timeout: 180) { catcher.messages.count > 1 }
        let off = catcher.messages[1]
        ctx.log("COMPILE|every rule off as it loads: ok \(off["ok"] ?? "-") in \(off["ms"] ?? "-") ms\(off["error"].map { " (\($0))" } ?? "")")
        for op in ["mainOn", "mainOff"] { ctx.log("COMPILE|\(await during(op)) (settled)") }
        if let context { try? controller.unload(context) }
      }
      }

      s.test("an allow rule limited to other sites (initiatorDomains) leaves a block rule blocking on a WebKit page, as in Chrome (measured: a dynamic and a static rule each way)",
             timeout: 120, requires: [.fixtures]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "e2e-allow-scope-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: root) }
        let rules: [[String: Any]] = [
          ["id": 1, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "dew-scope=a", "resourceTypes": ["xmlhttprequest"]]],
          ["id": 2, "priority": 20000, "action": ["type": "allow"], "condition": ["urlFilter": "dew-scope=a", "initiatorDomains": ["example.org"]]],
          ["id": 3, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "dew-scope=b", "resourceTypes": ["xmlhttprequest"]]],
          ["id": 4, "priority": 20000, "action": ["type": "allow"], "condition": ["urlFilter": "dew-scope=b", "initiatorDomains": ["example.org"], "resourceTypes": ["xmlhttprequest"]]],
          ["id": 5, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "dew-scope=c", "resourceTypes": ["xmlhttprequest"]]],
          ["id": 6, "priority": 20000, "action": ["type": "allow"], "condition": ["urlFilter": "dew-scope=c", "excludedInitiatorDomains": ["127.0.0.1", "localhost"]]],
        ]
        let manifest: [String: Any] = ["manifest_version": 3, "name": "Allow scope", "version": "1.0", "permissions": ["declarativeNetRequest"],
                                       "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules.json"]]]]
        try JSONSerialization.data(withJSONObject: manifest).write(to: root.appending(path: "manifest.json"))
        try JSONSerialization.data(withJSONObject: rules).write(to: root.appending(path: "rules.json"))
        let controller = WKWebExtensionController(configuration: .nonPersistent())
        let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: root))
        context.hasAccessToPrivateData = true
        WebKitExtensionHost.grant(.atInstall, to: context)
        try controller.load(context)
        defer { try? controller.unload(context) }
        let configuration = WKWebViewConfiguration()
        configuration.webExtensionController = controller
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        view.load(URLRequest(url: try ctx.fixture("/index.html", ["n": "allow-scope"])))
        try await ctx.waitUntil("the page", timeout: 15) { (try? await view.evaluateJavaScript("document.readyState") as? String) == "complete" }
        var result = ""
        let started = Date()
        while Date().timeIntervalSince(started) < 20 {
          result = (try? await view.callAsyncJavaScript("""
            const one = (n) => fetch('/index.html?dew-scope=' + n + '&t=' + Math.random(), { cache: 'no-store' }).then(() => n + ' goes', () => n + ' blocked');
            return (await Promise.all([one('a'), one('b'), one('c')])).join(', ');
            """, contentWorld: .page) as? String) ?? ""
          if result.contains("blocked") { break }
          try? await Task.sleep(for: .milliseconds(500))
        }
        ctx.log("ALLOW-SCOPE|macOS \(ProcessInfo.processInfo.operatingSystemVersionString)|\(result) (Chrome: all blocked)|errors \(context.errors.map(\.localizedDescription))")
        ctx.expectEqual(result, "a blocked, b blocked, c blocked", "allow rules limited to other sites don't apply here, as in Chrome")
      }

      s.test("block rules matched by requestDomains, with and without an excludedInitiatorDomains list, and under a higher-priority modifyHeaders rule, on a WebKit page as in Chrome (measured; as DuckDuckGo's tracker rules are)",
             timeout: 120, requires: [.fixtures]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "e2e-request-domains-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: root) }
        let others = (0..<500).map { "dew-site-\($0).example" }
        // Each rule blocks the fixture's other host (localhost) for one query; the page is at 127.0.0.1.
        let headers: [String: Any] = ["type": "modifyHeaders", "requestHeaders": [["header": "cookie", "operation": "remove"]],
                                      "responseHeaders": [["header": "set-cookie", "operation": "remove"]]]
        let rules: [[String: Any]] = [
          // A block under a higher-priority modifyHeaders rule (cookies taken off) for the same request: Chrome blocks it.
          ["id": 4, "priority": 10000, "action": ["type": "block"], "condition": ["urlFilter": "dew-rd=d"]],
          ["id": 5, "priority": 40000, "action": headers, "condition": ["urlFilter": "dew-rd=d"]],
          ["id": 1, "priority": 10000, "action": ["type": "block"], "condition": ["requestDomains": ["localhost"], "urlFilter": "dew-rd=a"]],
          ["id": 2, "priority": 10000, "action": ["type": "block"], "condition": ["requestDomains": ["localhost"], "urlFilter": "dew-rd=b",
                                                                                   "excludedInitiatorDomains": Array(others.prefix(5))]],
          ["id": 3, "priority": 10000, "action": ["type": "block"], "condition": ["requestDomains": ["localhost"], "urlFilter": "dew-rd=c",
                                                                                   "excludedInitiatorDomains": others]],
        ]
        let manifest: [String: Any] = ["manifest_version": 3, "name": "Request domains", "version": "1.0", "permissions": ["declarativeNetRequest"],
                                       "host_permissions": ["<all_urls>"],
                                       "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules.json"]]]]
        try JSONSerialization.data(withJSONObject: manifest).write(to: root.appending(path: "manifest.json"))
        try JSONSerialization.data(withJSONObject: rules).write(to: root.appending(path: "rules.json"))
        let controller = WKWebExtensionController(configuration: .nonPersistent())
        let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: root))
        context.hasAccessToPrivateData = true
        WebKitExtensionHost.grant(.atInstall, to: context)
        try controller.load(context)
        defer { try? controller.unload(context) }
        let configuration = WKWebViewConfiguration()
        configuration.webExtensionController = controller
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        let page = try ctx.fixture("/index.html", ["n": "request-domains"])
        view.load(URLRequest(url: page))
        try await ctx.waitUntil("the page", timeout: 15) { (try? await view.evaluateJavaScript("document.readyState") as? String) == "complete" }
        let other = "http://localhost:\(page.port ?? 80)/index.html"
        var result = ""
        let started = Date()
        while Date().timeIntervalSince(started) < 20 {
          result = (try? await view.callAsyncJavaScript("""
            const one = (n) => fetch(other + '?dew-rd=' + n + '&t=' + Math.random(), { cache: 'no-store', mode: 'no-cors' }).then(() => n + ' goes', () => n + ' blocked');
            return (await Promise.all([one('a'), one('b'), one('c'), one('d')])).join(', ');
            """, arguments: ["other": other], contentWorld: .page) as? String) ?? ""
          if result == "a blocked, b blocked, c blocked, d blocked" { break }
          try? await Task.sleep(for: .milliseconds(500))
        }
        ctx.log("REQUEST-DOMAINS|macOS \(ProcessInfo.processInfo.operatingSystemVersionString)|\(result) (Chrome: all blocked)|errors \(context.errors.map(\.localizedDescription))")
        ctx.expectEqual(result, "a blocked, b blocked, c blocked, d blocked", "these block rules block here, as in Chrome")
      }

      s.test("live: block rules matched by a registrable domain alone (requestDomains, no urlFilter) block its subdomains on a WebKit page, as in Chrome (measured, with real ad hosts; as DuckDuckGo's are)",
             timeout: 120, requires: [.fixtures]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "e2e-subdomains-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: root) }
        let others = (0..<117).map { "dew-site-\($0).example" }
        let rules: [[String: Any]] = [
          ["id": 1, "priority": 10000, "action": ["type": "block"], "condition": ["requestDomains": ["doubleclick.net"]]],
          ["id": 2, "priority": 10000, "action": ["type": "block"], "condition": ["requestDomains": ["amazon-adsystem.com"], "excludedInitiatorDomains": others]],
          ["id": 3, "priority": 10000, "action": ["type": "block"], "condition": ["requestDomains": ["googlesyndication.com", "2mdn.net"],
                                                                                   "excludedInitiatorDomains": Array(repeating: others, count: 4).flatMap { $0 } .prefix(479).map { $0 }]],
        ]
        let manifest: [String: Any] = ["manifest_version": 3, "name": "Subdomains", "version": "1.0", "permissions": ["declarativeNetRequest"],
                                       "host_permissions": ["<all_urls>"],
                                       "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules.json"]]]]
        try JSONSerialization.data(withJSONObject: manifest).write(to: root.appending(path: "manifest.json"))
        try JSONSerialization.data(withJSONObject: rules).write(to: root.appending(path: "rules.json"))
        let controller = WKWebExtensionController(configuration: .nonPersistent())
        let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: root))
        context.hasAccessToPrivateData = true
        WebKitExtensionHost.grant(.atInstall, to: context)
        try controller.load(context)
        defer { try? controller.unload(context) }
        let configuration = WKWebViewConfiguration()
        configuration.webExtensionController = controller
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        view.load(URLRequest(url: try ctx.fixture("/index.html", ["n": "subdomains"])))
        try await ctx.waitUntil("the page", timeout: 15) { (try? await view.evaluateJavaScript("document.readyState") as? String) == "complete" }
        // Well-known script addresses of those hosts (nothing read from them: an opaque answer or a refusal).
        let targets = ["https://securepubads.g.doubleclick.net/tag/js/gpt.js", "https://ad.doubleclick.net/favicon.ico",
                       "https://c.amazon-adsystem.com/aax2/apstag.js", "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js"]
        var result = ""
        let started = Date()
        while Date().timeIntervalSince(started) < 30 {
          result = (try? await view.callAsyncJavaScript("""
            const one = (u) => fetch(u + '?t=' + Math.random(), { cache: 'no-store', mode: 'no-cors' }).then(() => new URL(u).host + ' goes', () => new URL(u).host + ' blocked');
            return (await Promise.all(targets.map(one))).join(', ');
            """, arguments: ["targets": targets], contentWorld: .page) as? String) ?? ""
          if !result.contains("goes") { break }
          try? await Task.sleep(for: .seconds(1))
        }
        ctx.log("SUBDOMAINS|macOS \(ProcessInfo.processInfo.operatingSystemVersionString)|\(result) (Chrome: all blocked)|errors \(context.errors.map(\.localizedDescription))")
        ctx.expect(!result.isEmpty && !result.contains("goes"), "a registrable domain's block rule blocks its subdomains, as in Chrome", result)
      }

      s.test("WebKit alone: a session allow rule limited to requests of no tab (tabIds [-1], as DuckDuckGo sets) lets a page's blocked request through, where Chrome keeps it blocked: WebKit drops a rule's tab condition, so Dew's relay leaves such rules out (measured)",
             timeout: 120, requires: [.fixtures]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "e2e-tab-ids-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: root) }
        let rules: [[String: Any]] = [["id": 1, "priority": 10000, "action": ["type": "block"], "condition": ["urlFilter": "dew-tab=a"]]]
        let manifest: [String: Any] = ["manifest_version": 3, "name": "Tab ids", "version": "1.0", "permissions": ["declarativeNetRequest", "nativeMessaging"],
                                       "host_permissions": ["<all_urls>"], "background": ["service_worker": "bg.js"],
                                       "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules.json"]]]]
        try JSONSerialization.data(withJSONObject: manifest).write(to: root.appending(path: "manifest.json"))
        try JSONSerialization.data(withJSONObject: rules).write(to: root.appending(path: "rules.json"))
        try Data("""
          const port = chrome.runtime.connectNative('dew');
          port.onMessage.addListener(async (m) => {
            try { await chrome.declarativeNetRequest.updateSessionRules({ removeRuleIds: m.remove || [], addRules: m.session }); port.postMessage({ ok: true }); }
            catch (e) { port.postMessage({ ok: false, error: String(e && e.message || e) }); }
          });
          port.postMessage({ hello: true });
          """.utf8).write(to: root.appending(path: "bg.js"))
        let catcher = NativePortCatcher()
        let controller = WKWebExtensionController(configuration: .nonPersistent())
        controller.delegate = catcher
        let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: root))
        context.hasAccessToPrivateData = true
        WebKitExtensionHost.grant(.atInstall, to: context)
        context.setPermissionStatus(.grantedExplicitly, for: .nativeMessaging)
        try controller.load(context)
        defer { try? controller.unload(context) }
        try await ctx.waitUntil("the background", timeout: 30) { catcher.message?["hello"] as? Bool == true }
        let configuration = WKWebViewConfiguration()
        configuration.webExtensionController = controller
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        view.load(URLRequest(url: try ctx.fixture("/index.html", ["n": "tab-ids"])))
        try await ctx.waitUntil("the page", timeout: 15) { (try? await view.evaluateJavaScript("document.readyState") as? String) == "complete" }
        @MainActor func outcome() async -> String {
          var last = ""
          for _ in 0..<10 {
            last = (try? await view.callAsyncJavaScript(
              "return await fetch('/index.html?dew-tab=a&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked');",
              arguments: [:], contentWorld: .page) as? String) ?? ""
            if last == "blocked" { break }
            try? await Task.sleep(for: .milliseconds(500))
          }
          return last
        }
        let before = await outcome()
        catcher.port?.sendMessage(["session": [["id": 20002, "priority": 1000000, "action": ["type": "allow"], "condition": ["tabIds": [-1]]]]]) { _ in }
        try await ctx.waitUntil("the session rule set", timeout: 30) { catcher.messages.count > 1 }
        await ctx.sleep(3)
        var after = ""
        for _ in 0..<6 {
          after = (try? await view.callAsyncJavaScript(
            "return await fetch('/index.html?dew-tab=a&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked');",
            arguments: [:], contentWorld: .page) as? String) ?? ""
          try? await Task.sleep(for: .milliseconds(500))
        }
        ctx.log("TAB-IDS|macOS \(ProcessInfo.processInfo.operatingSystemVersionString)|tabIds [-1]|before \(before)|session rule \(catcher.messages[1])|after \(after) (Chrome: blocked)")
        // Measured too: an allow for one other tab (a real id), and an allow for every tab but one (excludedTabIds).
        for (name, condition) in [("tabIds [12345]", ["tabIds": [12345]]), ("excludedTabIds [12345]", ["excludedTabIds": [12345]])] as [(String, [String: Any])] {
          let count = catcher.messages.count
          catcher.port?.sendMessage(["session": [["id": 20003, "priority": 1000000, "action": ["type": "allow"], "condition": condition]], "remove": [20002, 20003]]) { _ in }
          try await ctx.waitUntil("the session rule set", timeout: 30) { catcher.messages.count > count }
          await ctx.sleep(3)
          var now = ""
          for _ in 0..<6 {
            now = (try? await view.callAsyncJavaScript(
              "return await fetch('/index.html?dew-tab=a&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked');",
              arguments: [:], contentWorld: .page) as? String) ?? ""
            try? await Task.sleep(for: .milliseconds(500))
          }
          ctx.log("TAB-IDS|macOS \(ProcessInfo.processInfo.operatingSystemVersionString)|\(name)|session rule \(catcher.messages.last ?? [:])|after \(now) (Chrome: \(name.hasPrefix("excluded") ? "goes (this page's tab isn't the excluded one)" : "blocked"))")
        }
        // WebKit's behavior as measured (macOS 15.7.7, 26.6.2, 27.2.1): a change means WebKit keeps tab conditions now,
        // and the relay's leaving them out can be looked at again.
        ctx.expectEqual(after, "goes", "WebKit drops the tab condition: the allow for requests of no tab lets the page's request through (Chrome: blocked)")
      }

      s.test("WebKit alone: a content script for about:blank frames in a frame a page writes with document.open and write, how many times it runs (measured: WebKit's own injection, no Dew bridge)",
             timeout: 120, requires: [.fixtures]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        let fm = FileManager.default
        for aboutBlank in [true, false] {
          let root = fm.temporaryDirectory.appending(path: "e2e-blank-\(UUID().uuidString)", directoryHint: .isDirectory)
          try fm.createDirectory(at: root, withIntermediateDirectories: true)
          defer { try? fm.removeItem(at: root) }
          var script: [String: Any] = ["matches": ["<all_urls>"], "js": ["cs.js"], "all_frames": true, "run_at": "document_start"]
          if aboutBlank { script["match_about_blank"] = true }
          let manifest: [String: Any] = ["manifest_version": 3, "name": "Blank", "version": "1.0", "content_scripts": [script],
                                         "host_permissions": ["<all_urls>"]]
          try JSONSerialization.data(withJSONObject: manifest).write(to: root.appending(path: "manifest.json"))
          // Counts its runs in the frame's window (the content world's own global), and leaves a mark on the document.
          try Data("""
            let dewOnce = 1;
            globalThis.__dewRuns = (globalThis.__dewRuns || 0) + 1;
            document.documentElement && document.documentElement.setAttribute('data-dew-runs', String(globalThis.__dewRuns));
            """.utf8).write(to: root.appending(path: "cs.js"))
          let controller = WKWebExtensionController(configuration: .nonPersistent())
          let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: root))
          context.hasAccessToPrivateData = true
          WebKitExtensionHost.grant(.atInstall, to: context)
          try controller.load(context)
          defer { try? controller.unload(context) }
          let configuration = WKWebViewConfiguration()
          configuration.webExtensionController = controller
          configuration.websiteDataStore = .nonPersistent()
          let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
          view.load(URLRequest(url: try ctx.fixture("/index.html", ["n": "blank-\(aboutBlank)"])))
          try await ctx.waitUntil("the page", timeout: 15) { (try? await view.evaluateJavaScript("document.readyState") as? String) == "complete" }
          var steps: [String] = []
          for (name, make) in [("empty", ""),
                               ("appended", "f.contentDocument.body.appendChild(f.contentDocument.createElement('p'));"),
                               ("written", "f.contentDocument.open(); f.contentDocument.write('<p>written</p>'); f.contentDocument.close();")] {
            let made = try? await view.evaluateJavaScript("""
              (() => { const f = document.createElement('iframe'); f.id = '\(name)'; document.body.appendChild(f); \(make) return true; })()
              """)
            try? await Task.sleep(for: .milliseconds(1500))
            let runs = (try? await view.evaluateJavaScript("document.getElementById('\(name)').contentDocument.documentElement.getAttribute('data-dew-runs')")) ?? nil
            let alive = (try? await view.evaluateJavaScript("1")) != nil
            steps.append("\(name): made \(made != nil), runs \(runs.map { "\($0)" } ?? "none"), page alive \(alive)")
          }
          let result = steps.joined(separator: "; ")
          let errors = context.errors.map(\.localizedDescription).filter { $0.contains("duplicate variable") }
          ctx.log("BLANK|match_about_blank \(aboutBlank)|runs \(result)|duplicate-variable errors \(errors.count)")
        }
      }

      s.test("rules WebKit refused aren't tried again: a regex WebKit can't take found before any call, a second apply of the same rules is one WebKit call, a refused rule that changed is asked about again, and after the copy loads again (as at a relaunch) the refusals are still known; a change sends only the rules that changed, a refused one among them leaves WebKit holding the rest, and an apply cut short is followed by a full replace",
             timeout: 240, requires: [.fixtures]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "e2e-relay-refused-\(UUID().uuidString)", directoryHint: .isDirectory)
        ctx.onCleanup { try? fm.removeItem(at: root) }
        let original = root.appending(path: "chromium", directoryHint: .isDirectory)
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
          "manifest_version": 3, "name": "Relay refusals", "version": "1.0", "permissions": ["declarativeNetRequest", "webRequest"],
          "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules.json"]]],
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: original.appending(path: "manifest.json"))
        try Data("[]".utf8).write(to: original.appending(path: "rules.json"))
        let clone = try await WebKitExtensionClone.make(from: original, id: "dewrelayrefusedprobeaaaaaaaaaaaa", version: "1.0",
                                                  root: root.appending(path: "clones"))
        let store = UUID()
        ctx.onCleanup { WebKitExtensionHost.removeAllData(identifier: store) }
        var catcher = NativePortCatcher()
        var controller = WKWebExtensionController(configuration: .init(identifier: store))
        var context: WKWebExtensionContext?
        /// The copy loaded into a controller kept on disk (the same one each time, as Dew's host after a relaunch).
        @MainActor func load() async throws {
          if let context { try? controller.unload(context) }
          catcher = NativePortCatcher()
          controller = WKWebExtensionController(configuration: .init(identifier: store))
          controller.delegate = catcher
          let next = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: clone))
          next.uniqueIdentifier = "dew-relay-refused"
          next.hasAccessToPrivateData = true
          WebKitExtensionHost.grant(.atInstall, to: next)
          try controller.load(next)
          context = next
          try await ctx.waitUntil("the relay connects", timeout: 20) { catcher.port != nil }
          // An extension with webRequest (its Chromium copy's listeners): the WebKit copy asks for none, so WebKit
          // reports no error about its background.
          let webRequestErrors = next.errors.filter { $0.localizedDescription.contains("webRequest") }.map(\.localizedDescription)
          ctx.expectEqual(webRequestErrors, [], "no webRequest error from the WebKit copy")
        }
        ctx.onCleanup { if let context { try? controller.unload(context) } }
        /// The relay's report for dynamic rules `rules`.
        @MainActor func relay(_ rules: [[String: Any]], _ label: String, session: [[String: Any]] = [], extra: [String: Any] = [:]) async throws -> [String: Any] {
          let before = catcher.messages.count
          let state: [String: Any] = ["enabledRulesets": ["main"], "dynamicRules": rules, "sessionRules": session, "contentScripts": []]
          catcher.port?.sendMessage(state.merging(extra) { $1 }) { _ in }
          @MainActor func answer() -> [String: Any]? { catcher.messages.dropFirst(before).last { $0["progress"] == nil } }
          try await ctx.waitUntil("the relay answers (\(label))", timeout: 60) { answer() != nil }
          let report = answer()?["report"] as? [String: Any] ?? [:]
          ctx.log("REFUSED-MEMORY|\(label)|calls \(report["ruleCalls"] ?? "-")|refused calls \(report["refusedCalls"] ?? "-")|regexes left out \(report["regexUnsupported"] ?? "-")|known refused \(report["knownRefused"] ?? 0)|refused \(report["refused"] ?? "-")|refusals \(report["refusals"] ?? [])|memory \(report["refusedMemory"] ?? "-")|diff \(report["diff"] ?? "-")|full \(report["full"] ?? "-")|errors \(report["errors"] ?? "-")")
          return report
        }
        // Three rules WebKit refuses (a regex lookahead, which its rule lists don't support) among two it takes.
        let ok = { (id: Int, filter: String) -> [String: Any] in
          ["id": id, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": filter, "resourceTypes": ["xmlhttprequest"]]]
        }
        let bad = { (id: Int, pattern: String) -> [String: Any] in
          ["id": id, "priority": 1, "action": ["type": "block"], "condition": ["regexFilter": pattern, "resourceTypes": ["xmlhttprequest"]]]
        }
        let refused = [bad(11, "^https?://a(?=b)"), bad(12, "^https?://c(?=d)"), bad(13, "^https?://e(?=f)")]
        try await load()
        let first = try await relay([ok(1, "dew-refused=a")] + refused + [ok(2, "dew-refused=b")], "first apply")
        // WebKit's isRegexSupported finds the three before any call (no call refused for one).
        ctx.expectEqual((first["regexUnsupported"] as? NSNumber)?.intValue ?? -1, 3, "the first apply finds the three refusals up front")
        ctx.expectEqual((first["refusedCalls"] as? NSNumber)?.intValue ?? -1, 0, "with no call refused for one")
        ctx.expectEqual((first["ruleCalls"] as? NSNumber)?.intValue ?? -1, 1, "the first apply is one WebKit call")
        // The same refused rules with their keys in another order (at the top and in the condition: a rule comes
        // through dictionaries that keep no order), and a rule that changed (so there's something to apply): one call.
        let reordered = refused.map { Self.reordered($0) }
        let orders = { (rules: [[String: Any]]) in rules.map { "\(Array($0.keys))|\(Array(($0["condition"] as? [String: Any] ?? [:]).keys))" } }
        ctx.expect(orders(reordered) != orders(refused), "the refused rules sent again with their keys in another order",
                   "\(orders(refused).first ?? "-") → \(orders(reordered).first ?? "-")")
        let second = try await relay([ok(1, "dew-refused=c")] + reordered + [ok(2, "dew-refused=b")], "second apply, keys reordered")
        ctx.expectEqual((second["ruleCalls"] as? NSNumber)?.intValue ?? -1, 1, "a second apply is one WebKit call")
        ctx.expectEqual((second["knownRefused"] as? NSNumber)?.intValue ?? -1, 3, "the three left out up front")
        // A refused rule that changed is asked about again (still unsupported here: found up front, no call more).
        let changed = try await relay([ok(1, "dew-refused=c")] + [bad(11, "^https?://g(?=h)")] + refused.dropFirst() + [ok(2, "dew-refused=b")], "a refused rule changed")
        ctx.expectEqual((changed["regexUnsupported"] as? NSNumber)?.intValue ?? -1, 1, "the changed rule asked about again")
        // Nothing WebKit takes changed (the changed rule is still refused, up front): no call at all.
        ctx.expectEqual((changed["ruleCalls"] as? NSNumber)?.intValue ?? -1, 0, "no WebKit call: nothing it holds changed")
        ctx.expectEqual((changed["knownRefused"] as? NSNumber)?.intValue ?? -1, 2, "the other two still left out")
        // Loaded again (a relaunch): still known. WebKit writes an extension's storage to disk a few seconds after the
        // call (a copy loaded again 0.2 or 3 s after it read the save before; 4.7 s after, this one).
        await ctx.sleep(8)
        try await load()
        let after = try await relay([ok(1, "dew-refused=d")] + [bad(11, "^https?://g(?=h)")] + refused.dropFirst() + [ok(2, "dew-refused=b")], "after loading again")
        ctx.expectEqual((after["ruleCalls"] as? NSNumber)?.intValue ?? -1, 1, "after loading again, one call")
        ctx.expectEqual((after["knownRefused"] as? NSNumber)?.intValue ?? -1, 3, "all three refusals still known")
        // Rules WebKit refuses for something other than a regex, which the regex check can't see: the walk, a call refused
        // for each (WebKit names only the first invalid rule), finds them; then they're remembered as the others are.
        let invalid: [[String: Any]] = [
          ["id": 21, "priority": 1, "action": ["type": "block"],
           "condition": ["urlFilter": "dew-refused=e", "regexFilter": "^https?://e\\.example/", "resourceTypes": ["xmlhttprequest"]]],
          ["id": 22, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "dew-refused=f", "requestDomains": [String](), "resourceTypes": ["xmlhttprequest"]]],
          ["id": 23, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "dew-refused=g", "resourceTypes": ["dew-no-such-type"]]],
        ]
        let rest = [bad(11, "^https?://g(?=h)")] + Array(refused.dropFirst()) + [ok(2, "dew-refused=b")]
        let walked = try await relay([ok(1, "dew-refused=e")] + rest + invalid, "other refusals")
        let walkedCalls = (walked["refusedCalls"] as? NSNumber)?.intValue ?? -1
        ctx.expect(walkedCalls >= 1, "a rule refused for something other than a regex: found by a call refused for it", "\(walked["refusals"] ?? [])")
        ctx.expectEqual((walked["ruleCalls"] as? NSNumber)?.intValue ?? -1, walkedCalls + 1, "a call each, then the rest in one")
        let remembered = try await relay([ok(1, "dew-refused=f")] + rest + invalid, "other refusals, again")
        ctx.expectEqual((remembered["refusedCalls"] as? NSNumber)?.intValue ?? -1, 0, "applied again: no call refused (all remembered)")
        ctx.expectEqual((remembered["ruleCalls"] as? NSNumber)?.intValue ?? -1, 1, "applied again: one call")
        ctx.expectEqual((remembered["knownRefused"] as? NSNumber)?.intValue ?? -1, 3 + walkedCalls, "applied again: the walk's refusals left out up front")

        // A change sends only what changed (the relay's record of what WebKit holds): rule 1 changed, rule 2 left alone.
        let diff = { (report: [String: Any], kind: String) -> String in
          let d = (report["diff"] as? [String: Any])?[kind] as? [String: Any] ?? [:]
          return ["add", "remove", "untouched"].map { "\($0) \((d[$0] as? NSNumber)?.intValue ?? -1)" }.joined(separator: ", ")
        }
        let full = { (report: [String: Any], kind: String) in (report["full"] as? [String: Any])?[kind] as? String ?? "-" }
        let heldIDs = { (report: [String: Any]) in ((report["dynamicIds"] as? [NSNumber]) ?? []).map(\.intValue).sorted() }
        let one = try await relay([ok(1, "dew-refused=g")] + rest + invalid, "one rule changed")
        ctx.expectEqual(diff(one, "dynamic"), "add 1, remove 1, untouched 1", "one rule changed: it alone removed and added, the other left alone")
        ctx.expectEqual(full(one, "dynamic"), "-", "not a full replace")
        ctx.expectEqual((one["ruleCalls"] as? NSNumber)?.intValue ?? -1, 1, "one WebKit call")
        ctx.expectEqual(heldIDs(one), [1, 2], "WebKit holds rules 1 and 2")
        // A refused rule among the changes: the rest go in, WebKit holds the untouched and accepted ones, and the same
        // state again makes no call (the refusal remembered, nothing else changed).
        let refusedAdd: [String: Any] = ["id": 32, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "dew-refused=i", "resourceTypes": ["dew-no-such-type"]]]
        let withNew = [ok(1, "dew-refused=g")] + rest + invalid + [ok(31, "dew-refused=h"), refusedAdd]
        let added = try await relay(withNew, "a refused rule among the changes")
        ctx.expectEqual(diff(added, "dynamic"), "add 2, remove 0, untouched 2", "two rules added, the two held left alone")
        ctx.expectEqual((added["refusedCalls"] as? NSNumber)?.intValue ?? -1, 1, "one call refused for the bad one")
        ctx.expectEqual(full(added, "dynamic"), "-", "still not a full replace")
        ctx.expectEqual(heldIDs(added), [1, 2, 31], "WebKit holds the untouched rules and the good new one")
        let same = try await relay(withNew, "the same state again")
        ctx.expectEqual((same["ruleCalls"] as? NSNumber)?.intValue ?? -1, 0, "the same state again: no WebKit call")
        ctx.expectEqual(heldIDs(same), [1, 2, 31], "and WebKit holds the same")
        // An apply cut short (its call turned away as busy, no tries left): its record dropped, so the next apply is a
        // full replace, and WebKit ends as wanted.
        let cut = try await relay([ok(1, "dew-refused=j")] + rest + invalid + [ok(31, "dew-refused=h")], "cut short", extra: ["failCalls": 1, "busyWaits": [Int]()])
        ctx.expect(((cut["errors"] as? [String: Any])?["dynamic"]) != nil, "the cut-short apply failed (else this checked nothing)", "\(cut["errors"] ?? "-")")
        let afterCut = try await relay([ok(1, "dew-refused=k")] + rest + invalid + [ok(31, "dew-refused=h")], "after one cut short")
        ctx.expectEqual(full(afterCut, "dynamic"), "no record", "after an apply cut short, a full replace")
        ctx.expectEqual(heldIDs(afterCut), [1, 2, 31], "WebKit holds what was sent (the refused rule left out)")
        let next = try await relay([ok(1, "dew-refused=l")] + rest + invalid + [ok(31, "dew-refused=h")], "after the full replace")
        ctx.expectEqual(diff(next, "dynamic"), "add 1, remove 1, untouched 2", "and the next change is a diff again")
        // Session rules after the copy loads again (as at a relaunch): whatever WebKit kept of them, it ends holding what
        // was sent; a record its ids no longer match is a full replace.
        let session: [[String: Any]] = [["id": 41, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "dew-refused=s", "resourceTypes": ["xmlhttprequest"]]]]
        let rulesNow = [ok(1, "dew-refused=l")] + rest + invalid + [ok(31, "dew-refused=h")]
        _ = try await relay(rulesNow, "a session rule", session: session)
        await ctx.sleep(8)
        try await load()
        let reloaded = try await relay(rulesNow, "after loading again, the session rule sent again", session: session)
        let heldSession = (((reloaded["held"] as? [String: Any])?["session"] as? [String: Any])?["count"] as? NSNumber)?.intValue ?? -1
        ctx.log("REFUSED-MEMORY|after loading again: session \(full(reloaded, "session") == "-" ? "a diff (\(diff(reloaded, "session")))" : "a full replace (\(full(reloaded, "session")))"), dynamic \(full(reloaded, "dynamic") == "-" ? "a diff (\(diff(reloaded, "dynamic")))" : full(reloaded, "dynamic"))")
        ctx.expectEqual(heldSession, 1, "after loading again, WebKit holds the session rule")
        ctx.expectEqual(heldIDs(reloaded), [1, 2, 31], "and the dynamic ones it kept")
        ctx.expectEqual(diff(reloaded, "dynamic"), "add 0, remove 0, untouched 3", "the dynamic rules WebKit kept: nothing sent")
      }

      s.test("rules with tab conditions through the relay: one for requests outside any tab and one for named tabs left out (the page stays blocked), one for every tab but another kept, and a note when the excluded tab is a WebKit page's",
             timeout: 180, requires: [.fixtures]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "e2e-relay-tabs-\(UUID().uuidString)", directoryHint: .isDirectory)
        ctx.onCleanup { try? fm.removeItem(at: root) }
        let original = root.appending(path: "chromium", directoryHint: .isDirectory)
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
          "manifest_version": 3, "name": "Relay tabs", "version": "1.0", "permissions": ["declarativeNetRequest"],
          "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules.json"]]],
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: original.appending(path: "manifest.json"))
        let block: [[String: Any]] = [["id": 1, "priority": 10000, "action": ["type": "block"], "condition": ["urlFilter": "dew-tabs=a"]]]
        try JSONSerialization.data(withJSONObject: block).write(to: original.appending(path: "rules.json"))
        let clone = try await WebKitExtensionClone.make(from: original, id: "dewrelaytabsprobeaaaaaaaaaaaaaaa", version: "1.0",
                                                  root: root.appending(path: "clones"))
        let catcher = NativePortCatcher()
        let controller = WKWebExtensionController(configuration: .nonPersistent())
        controller.delegate = catcher
        let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: clone))
        context.hasAccessToPrivateData = true
        WebKitExtensionHost.grant(.atInstall, to: context)
        try controller.load(context)
        defer { try? controller.unload(context) }
        try await ctx.waitUntil("the relay connects", timeout: 20) { catcher.port != nil }
        let configuration = WKWebViewConfiguration()
        configuration.webExtensionController = controller
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        view.load(URLRequest(url: try ctx.fixture("/index.html", ["n": "relay-tabs"])))
        try await ctx.waitUntil("the page", timeout: 15) { (try? await view.evaluateJavaScript("document.readyState") as? String) == "complete" }
        @MainActor func outcome() async -> String {
          var last = ""
          for _ in 0..<8 {
            last = (try? await view.callAsyncJavaScript(
              "return await fetch('/index.html?dew-tabs=a&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked');",
              arguments: [:], contentWorld: .page) as? String) ?? ""
            try? await Task.sleep(for: .milliseconds(400))
          }
          return last
        }
        /// The relay's answer to a state whose session rules are `session` (and WebKit pages' tabs `webkitTabs`).
        @MainActor func relay(_ session: [[String: Any]], webkitTabs: [Int] = []) async throws -> [String: Any] {
          let before = catcher.messages.count
          catcher.port?.sendMessage(["enabledRulesets": ["main"], "dynamicRules": [], "sessionRules": session, "contentScripts": [],
                                     "webkitTabIds": webkitTabs]) { _ in }
          // Its answer, past the steps it reports as they start (`progress`).
          @MainActor func answer() -> [String: Any]? { catcher.messages.dropFirst(before).last { $0["progress"] == nil } }
          try await ctx.waitUntil("the relay answers", timeout: 30) { answer() != nil }
          await ctx.sleep(2)
          return answer()?["report"] as? [String: Any] ?? [:]
        }
        let allow = { (id: Int, condition: [String: Any]) -> [String: Any] in
          ["id": id, "priority": 1000000, "action": ["type": "allow"], "condition": condition.merging(["urlFilter": "dew-tabs=a"]) { $1 }]
        }
        let cases: [(String, [String: Any], [Int], String)] = [
          ("tabIds [-1]", ["tabIds": [-1]], [], "blocked"),
          ("tabIds [12345] (not a WebKit page)", ["tabIds": [12345]], [], "blocked"),
          ("tabIds [777] (a WebKit page's)", ["tabIds": [777]], [777], "blocked"),
          ("excludedTabIds [12345] (not a WebKit page)", ["excludedTabIds": [12345]], [], "goes"),
          ("excludedTabIds [777] (a WebKit page's)", ["excludedTabIds": [777]], [777], "goes"),
        ]
        for (index, (name, condition, tabs, wanted)) in cases.enumerated() {
          let report = try await relay([allow(100 + index, condition)], webkitTabs: tabs)
          let now = await outcome()
          ctx.log("RELAY-TABS|\(name)|page \(now) (wanted \(wanted))|refused \(report["refusals"] ?? "-")|notes \(report["notes"] ?? "-")")
          ctx.expectEqual(now, wanted, "\(name): the page as in Chrome")
          if wanted == "blocked" {
            ctx.expect("\(report["refusals"] ?? "")".contains("\(100 + index)"), "\(name): left out, with its reason", "\(report["refusals"] ?? "")")
          }
          if tabs.contains(777), condition["excludedTabIds"] != nil {
            ctx.expect("\(report["notes"] ?? "")".contains("WebKit page"), "\(name): noted", "\(report["notes"] ?? "")")
          }
          _ = try await relay([])
        }
      }

      s.test("WebKit alone: one extension's rules off one page by the page's own rule-list setting (pause on this tab, measured): whether the page goes unblocked, through rules changes and its loads, while others stay blocked",
             timeout: 240, requires: [.fixtures]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "e2e-pause2-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: root) }
        let manifest: [String: Any] = ["manifest_version": 3, "name": "Pause", "version": "1.0", "permissions": ["declarativeNetRequest", "nativeMessaging"],
                                       "background": ["service_worker": "bg.js"],
                                       "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules.json"]]]]
        try JSONSerialization.data(withJSONObject: manifest).write(to: root.appending(path: "manifest.json"))
        try JSONSerialization.data(withJSONObject: [["id": 1, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "dew-pause=a"]]])
          .write(to: root.appending(path: "rules.json"))
        try Data("""
          const port = chrome.runtime.connectNative('dew');
          port.onMessage.addListener(async (m) => {
            await chrome.declarativeNetRequest.updateSessionRules({ removeRuleIds: [9], addRules: [{ id: 9, priority: 1, action: { type: 'block' }, condition: { urlFilter: 'dew-pause=never-' + m.n } }] });
            port.postMessage({ changed: m.n });
          });
          port.postMessage({ hello: true });
          """.utf8).write(to: root.appending(path: "bg.js"))
        let catcher = NativePortCatcher()
        let controller = WKWebExtensionController(configuration: .nonPersistent())
        controller.delegate = catcher
        let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: root))
        context.uniqueIdentifier = "dew-pause-probe"
        context.hasAccessToPrivateData = true
        WebKitExtensionHost.grant(.atInstall, to: context)
        context.setPermissionStatus(.grantedExplicitly, for: .nativeMessaging)
        try controller.load(context)
        defer { try? controller.unload(context) }
        try await ctx.waitUntil("the background", timeout: 30) { catcher.message?["hello"] as? Bool == true }
        let policy = PagePauseProbe.Policy()
        @MainActor func page() throws -> WKWebView {
          let configuration = WKWebViewConfiguration()
          configuration.webExtensionController = controller
          configuration.websiteDataStore = .nonPersistent()
          let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
          view.navigationDelegate = policy
          view.load(URLRequest(url: try ctx.fixture("/index.html", ["n": "pause-\(UUID().uuidString.prefix(4))"])))
          return view
        }
        let paused = try page(), other = try page()
        // The other page keeps the default (no exceptions) for its loads: only `paused` takes the policy's.
        let plain = PagePauseProbe.Plain()
        other.navigationDelegate = plain
        for view in [paused, other] {
          try await ctx.waitUntil("a page", timeout: 15) { (try? await view.evaluateJavaScript("document.readyState") as? String) == "complete" }
        }
        @MainActor func outcome(_ view: WKWebView) async -> String {
          (try? await view.callAsyncJavaScript("return await fetch('/index.html?dew-pause=a&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked');",
                                               arguments: [:], contentWorld: .page) as? String) ?? "no answer"
        }
        /// Requests from the paused page every 50 ms while `during` runs: how many were blocked.
        @MainActor func watch(_ during: () async throws -> Void) async rethrows -> (blocked: Int, of: Int) {
          _ = try? await paused.evaluateJavaScript("""
            (window.__dewWatch = { blocked: 0, of: 0, on: true }, (async () => { while (window.__dewWatch.on) {
              const r = await fetch('/index.html?dew-pause=a&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked');
              window.__dewWatch.of++; if (r === 'blocked') window.__dewWatch.blocked++; await new Promise((x) => setTimeout(x, 50)); } })(), true)
            """)
          try await during()
          let r = (try? await paused.evaluateJavaScript("(window.__dewWatch.on = false, JSON.stringify(window.__dewWatch))") as? String) ?? "{}"
          let d = (try? JSONSerialization.jsonObject(with: Data(r.utf8))) as? [String: Any] ?? [:]
          return ((d["blocked"] as? NSNumber)?.intValue ?? -1, (d["of"] as? NSNumber)?.intValue ?? -1)
        }
        try await ctx.waitUntil("both pages blocked", timeout: 20) {
          let a = await outcome(paused)
          let b = await outcome(other)
          return a == "blocked" && b == "blocked"
        }
        // Pause: the page's own setting, now (its current document) and for its loads.
        policy.exceptions = [context.uniqueIdentifier]
        PagePauseProbe.update(paused, exceptions: policy.exceptions)
        await ctx.sleep(0.5)
        ctx.log("PAUSE2|\(ProcessInfo.processInfo.operatingSystemVersionString)|paused now: paused page \(await outcome(paused)), other \(await outcome(other))|delegate calls \(policy.calls)|list id \(context.uniqueIdentifier)")
        // Diagnostic: every rule list off for a third page's document, by the same update call.
        let third = try page()
        third.navigationDelegate = plain
        try await ctx.waitUntil("a third page", timeout: 15) { (try? await third.evaluateJavaScript("document.readyState") as? String) == "complete" }
        let all = WKWebpagePreferences()
        _ = all.perform(NSSelectorFromString("_setContentBlockersEnabled:"), with: nil)
        _ = third.perform(NSSelectorFromString("_updateWebpagePreferences:"), with: all)
        await ctx.sleep(0.5)
        ctx.log("PAUSE2|every list off by update: \(await outcome(third))")
        // Diagnostic: a page whose own load is made with every rule list off (its navigation's preferences), and one with
        // only this extension's off.
        for only in [nil, context.uniqueIdentifier] as [String?] {
          let off = PagePauseProbe.Off()
          off.only = only
          let configuration = WKWebViewConfiguration()
          configuration.webExtensionController = controller
          configuration.websiteDataStore = .nonPersistent()
          let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
          view.navigationDelegate = off
          view.load(URLRequest(url: try ctx.fixture("/index.html", ["n": "pause-off"])))
          try await ctx.waitUntil("an off page", timeout: 15) { (try? await view.evaluateJavaScript("document.readyState") as? String) == "complete" }
          ctx.log("PAUSE2|\(only == nil ? "every list" : "only its list") off for the load: \(await outcome(view))")
        }

        // Rules changes (each a compile, the list added to every page again), watched from the paused page throughout.
        var n = 0
        let compiles = try await watch {
          for _ in 0..<3 {
            n += 1
            let before = catcher.messages.count
            catcher.port?.sendMessage(["n": n]) { _ in }
            try await ctx.waitUntil("the rules change", timeout: 30) { catcher.messages.count > before }
            await ctx.sleep(1)
          }
        }
        ctx.log("PAUSE2|through 3 rules changes: \(compiles.blocked) of \(compiles.of) requests blocked; other page \(await outcome(other))")

        // Loads within the tab: a reload and a new address, each through the delegate.
        paused.reload()
        try await ctx.waitUntil("reloaded", timeout: 15) { (try? await paused.evaluateJavaScript("document.readyState") as? String) == "complete" }
        ctx.log("PAUSE2|after a reload: \(await outcome(paused))")
        paused.load(URLRequest(url: try ctx.fixture("/index.html", ["n": "pause-next"])))
        try await ctx.waitUntil("navigated", timeout: 15) { (try? await paused.evaluateJavaScript("location.search.includes('pause-next') && document.readyState === 'complete'") as? Bool) == true }
        ctx.log("PAUSE2|after a navigation in the tab: \(await outcome(paused))")
        // Unpause: the setting taken off the current document (measured), then the page's next load.
        policy.exceptions = []
        PagePauseProbe.update(paused, exceptions: [])
        await ctx.sleep(0.5)
        let atOnce = await outcome(paused)
        paused.reload()
        try await ctx.waitUntil("reloaded", timeout: 15) { (try? await paused.evaluateJavaScript("document.readyState") as? String) == "complete" }
        let afterLoad = await outcome(paused)
        ctx.log("PAUSE2|unpaused: current document \(atOnce), after its next load \(afterLoad)")

      }

      s.test("a site pause bridged on WebKit pages (probe): the extension's rules taken off that site's open pages while WebKit compiles the pause, back with the allow when it lands; another extension's and Dew's own rule lists stay, and the site's other pages keep blocking",
             timeout: 2400, requires: [.fixtures]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "e2e-bridge-pause-\(UUID().uuidString)", directoryHint: .isDirectory)
        ctx.onCleanup { try? fm.removeItem(at: root) }
        /// An extension in `folder`: `rules` as its one ruleset, and a background that applies the rule Dew sends as id 100
        /// of its dynamic rules (none: takes it away) through its native port, saying when WebKit's call returned.
        func write(_ folder: String, _ rules: [[String: Any]]) throws -> URL {
          let dir = root.appending(path: folder, directoryHint: .isDirectory)
          try fm.createDirectory(at: dir, withIntermediateDirectories: true)
          let manifest: [String: Any] = ["manifest_version": 3, "name": folder, "version": "1.0",
                                         "permissions": ["declarativeNetRequest", "nativeMessaging"], "background": ["service_worker": "bg.js"],
                                         "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules.json"]]]]
          try JSONSerialization.data(withJSONObject: manifest).write(to: dir.appending(path: "manifest.json"))
          try JSONSerialization.data(withJSONObject: rules).write(to: dir.appending(path: "rules.json"))
          try Data("""
            const port = chrome.runtime.connectNative('dew');
            port.onMessage.addListener(async (m) => {
              const started = Date.now();
              try {
                await chrome.declarativeNetRequest.updateDynamicRules(m.rule ? { removeRuleIds: [100], addRules: [Object.assign({ id: 100 }, m.rule)] } : { removeRuleIds: [100] });
                port.postMessage({ done: true, ms: Date.now() - started });
              } catch (e) { port.postMessage({ done: false, error: String(e), ms: Date.now() - started }); }
            });
            port.postMessage({ hello: true });
            """.utf8).write(to: dir.appending(path: "bg.js"))
          return dir
        }
        let block = { (id: Int, filter: String, priority: Int) -> [String: Any] in
          ["id": id, "priority": priority, "action": ["type": "block"], "condition": ["urlFilter": filter, "resourceTypes": ["xmlhttprequest"]]]
        }
        // A big blocker's list, so WebKit's compile takes a while: rules for third-party hosts, most limited to or kept
        // off some sites (WebKit's compile grows with those), its rule for `a`, and one above a pause's priority.
        let filler = (0..<25_000).map { i -> [String: Any] in
          var condition: [String: Any] = ["urlFilter": "||ad\(i).example^*/banner\(i % 97)*", "domainType": "thirdParty"]
          if i % 3 == 0 { condition["initiatorDomains"] = (0..<4).map { "site\((i + $0 * 7919) % 5000).example" } }
          if i % 3 == 1 { condition["excludedInitiatorDomains"] = (0..<4).map { "site\((i + $0 * 104_729) % 5000).example" } }
          return ["id": 1000 + i, "priority": 1, "action": ["type": "block"], "condition": condition]
        }
        let first = try write("bridge-a", [block(1, "dew-bridge=a", 1), block(2, "dew-bridge=hi", 100)] + filler)
        let second = try write("bridge-b", [block(1, "dew-bridge=b", 1)])
        let catcherA = NativePortCatcher(), catcherB = NativePortCatcher()
        let delegates = NativePortCatchers()
        let controller = WKWebExtensionController(configuration: .nonPersistent())
        controller.delegate = delegates
        // Dew's own rule list (as its offline pages' rules are), on every page.
        let store = try ctx.unwrap(WKContentRuleListStore(url: root.appending(path: "own-lists", directoryHint: .isDirectory)), "a rule list store")
        let ownList = try ctx.unwrap(try await store.compileContentRuleList(forIdentifier: "dew-own",
                                                                           encodedContentRuleList: #"[{"trigger":{"url-filter":"dew-bridge=own"},"action":{"type":"block"}}]"#),
                                     "Dew's own list")
        let data = WKWebsiteDataStore.nonPersistent()
        let site = try ctx.fixture("/index.html", ["n": "bridge"])
        let siteHost = try ctx.unwrap(site.host, "the site's host")
        let sitePort = site.port ?? 80
        /// `url` with another host for the same server: a page on another site.
        let elsewhere = { (url: URL) -> URL in
          var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
          c.host = "localhost"
          return c.url!
        }
        let at = { (url: URL, p: String) -> URL in url.appending(queryItems: [URLQueryItem(name: "p", value: p)]) }
        var views: [WKWebView] = []
        /// A's list taken off `view` alone (WebKit names an extension's list by its context's identifier).
        @MainActor func off(_ view: WKWebView) {
          _ = view.configuration.userContentController.perform(NSSelectorFromString("_removeUserContentFilter:"), with: "dew-bridge-a")
        }
        // A request the page makes as its document starts (`early`): whether its own load's requests were blocked.
        let earlyFetch = WKUserScript(source: "window.__dewEarly = fetch('/index.html?dew-bridge=a&early=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked');",
                                      injectionTime: .atDocumentStart, forMainFrameOnly: true)
        let hooks = NavigationHooks()
        @MainActor func page(_ url: URL?, takeOff: Bool = false, at hook: NavigationHooks.When? = nil) throws -> WKWebView {
          let configuration = WKWebViewConfiguration()
          configuration.webExtensionController = controller
          configuration.websiteDataStore = data
          configuration.userContentController.add(ownList)
          configuration.userContentController.addUserScript(earlyFetch)
          let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
          views.append(view)
          if let hook { hooks.once[ObjectIdentifier(view)] = (hook, { off($0) }) }
          view.navigationDelegate = hooks
          if takeOff { off(view) }
          if let url { view.load(URLRequest(url: url)) }
          return view
        }
        @MainActor func loaded(_ view: WKWebView, _ p: String) async throws {
          try await ctx.waitUntil("page \(p)", timeout: 20) {
            (try? await view.evaluateJavaScript("location.search.includes('p=\(p)') && document.readyState === 'complete'") as? Bool) == true
          }
        }
        @MainActor func go(_ view: WKWebView, _ p: String) async throws {
          view.load(URLRequest(url: at(view.url.map { $0.host == "localhost" ? elsewhere(site) : site } ?? site, p)))
          try await loaded(view, p)
        }
        @MainActor func reload(_ view: WKWebView) async throws {
          let p = URLComponents(url: try ctx.unwrap(view.url, "the page's address"), resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "p" }?.value ?? ""
          view.reload()
          await ctx.sleep(0.3)
          try await loaded(view, p)
        }
        /// Each probe request from the page's document: `a` (A's rule), `hi` (A's rule above a pause), `b` (another
        /// extension's), `own` (Dew's own list); `early`, the request its document made as it started.
        @MainActor func outcome(_ view: WKWebView) async -> String { await outcomeWithEarly(view).components(separatedBy: "; ").first ?? "" }
        @MainActor func outcomeWithEarly(_ view: WKWebView) async -> String {
          (try? await view.callAsyncJavaScript("""
            const one = (n) => fetch('/index.html?dew-bridge=' + n + '&t=' + Math.random(), { cache: 'no-store' }).then(() => n + ' goes', () => n + ' blocked');
            const early = 'early ' + (window.__dewEarly ? await window.__dewEarly : 'none');
            return (await Promise.all(['a', 'hi', 'b', 'own'].map(one))).join(', ') + '; ' + early;
            """, arguments: [:], contentWorld: .page) as? String) ?? "no answer"
        }
        var contexts: [WKWebExtensionContext] = []
        var loadStarted = Date()
        // B first, its rule in before A loads: on macOS 15.7.7 an extension loaded while another's first compile runs
        // never had its rules applied (600 s).
        for (dir, id, catcher) in [(second, "dew-bridge-b", catcherB), (first, "dew-bridge-a", catcherA)] {
          let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: dir))
          context.uniqueIdentifier = id
          context.hasAccessToPrivateData = true
          WebKitExtensionHost.grant(.atInstall, to: context)
          context.setPermissionStatus(.grantedExplicitly, for: .nativeMessaging)
          delegates.byContext[ObjectIdentifier(context)] = catcher
          try controller.load(context)
          contexts.append(context)
          if id == "dew-bridge-b" {
            let probe = try page(at(site, "b"))
            try await loaded(probe, "b")
            let bIn = await WebKitExtensionMatrixE2ESuites.poll(120) { await outcome(probe).contains("b blocked") }
            ctx.log("BRIDGE|B's rule in before A loads: \(bIn) after \(Int(Date().timeIntervalSince(loadStarted))) s")
            loadStarted = Date()
          }
        }
        defer { for context in contexts { try? controller.unload(context) } }
        // A's background kept loaded (this probe posts nothing while a compile runs, and WebKit unloads a background that
        // hasn't posted on its ports for 2 minutes).
        let contextA = contexts[1]
        let keepAlive = Task { @MainActor in
          while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(15))
            contextA.loadBackgroundContent { _ in }
          }
        }
        defer { keepAlive.cancel() }
        try await ctx.waitUntil("both backgrounds", timeout: 60) { catcherA.port != nil && catcherB.port != nil }
        /// `rule` (nil: none) sent to A as its rule 100; the seconds until WebKit's call returned.
        @MainActor func apply(_ rule: [String: Any]?) async throws -> Double {
          let sent = Date(), count = catcherA.messages.count
          catcherA.port?.sendMessage(rule.map { ["rule": $0] } ?? [:]) { _ in }
          try await ctx.waitUntil("A's rules call", timeout: 600) { catcherA.messages.count > count }
          if catcherA.messages.last?["done"] as? Bool != true { ctx.log("BRIDGE|A's call failed: \(catcherA.messages.last ?? [:])") }
          return Date().timeIntervalSince(sent)
        }
        let blockedAll = "a blocked, hi blocked, b blocked, own blocked"
        let pausedOutcome = "a goes, hi blocked, b blocked, own blocked"
        let sitePage = try page(at(site, "1"))
        let other = try page(at(elsewhere(site), "2"))
        try await loaded(sitePage, "1")
        try await loaded(other, "2")
        var lastSeen = ""
        let listsOn = await WebKitExtensionMatrixE2ESuites.poll(600) {
          let one = await outcome(sitePage)
          let two = await outcome(other)
          lastSeen = "\(one) / \(two)"
          return one == blockedAll && two == blockedAll
        }
        ctx.log("BRIDGE|A's and B's lists on both pages: \(listsOn) after \(Int(Date().timeIntervalSince(loadStarted))) s (last seen \(lastSeen))")
        guard listsOn else { throw E2EFailure(description: "A's and B's lists never on both pages: \(lastSeen)") }
        ctx.log("BRIDGE|macOS \(ProcessInfo.processInfo.operatingSystemVersionString)|A's first compile done \(Int(Date().timeIntervalSince(loadStarted))) s after load (\(filler.count + 2) rules)")
        // Which form of a site pause WebKit honors on the site's next load (as each blocker writes its own).
        let forms: [(String, [String: Any])] = [
          ("allowAllRequests, requestDomains", ["priority": 50, "action": ["type": "allowAllRequests"], "condition": ["requestDomains": [siteHost], "resourceTypes": ["main_frame", "sub_frame"]]]),
          ("allowAllRequests, urlFilter", ["priority": 50, "action": ["type": "allowAllRequests"], "condition": ["urlFilter": "|http://\(siteHost):\(sitePort)/", "resourceTypes": ["main_frame", "sub_frame"]]]),
          ("allow, initiatorDomains", ["priority": 50, "action": ["type": "allow"], "condition": ["initiatorDomains": [siteHost]]]),
        ]
        var form: [String: Any]?
        for (name, rule) in forms {
          let pauseSeconds = try await apply(rule)
          try await reload(sitePage)
          let now = await outcome(sitePage)
          try await reload(other)
          let elsewhereNow = await outcome(other)
          let resumeSeconds = try await apply(nil)
          ctx.log("BRIDGE|pause form \(name): compile \(String(format: "%.1f", pauseSeconds)) s|the site's page reloaded \(now)|the other site's \(elsewhereNow)|resume compile \(String(format: "%.1f", resumeSeconds)) s")
          if form == nil, now == pausedOutcome, elsewhereNow == blockedAll { form = rule }
        }
        let pause = try ctx.unwrap(form, "a pause form WebKit honors on the site's next load")
        try await reload(sitePage)
        let resumedBefore = await outcome(sitePage)
        ctx.expectEqual(resumedBefore, blockedAll, "resumed before the bridge")
        // The bridge: the pause sent to A, and A's list taken off the site's open page in the same turn.
        let sent = Date(), answers = catcherA.messages.count
        catcherA.port?.sendMessage(["rule": pause]) { _ in }
        off(sitePage)
        let landed = { catcherA.messages.count > answers }
        var steps: [String] = []
        @MainActor func note(_ label: String, _ view: WKWebView) async {
          steps.append("\(String(format: "%.1f", Date().timeIntervalSince(sent))) s \(landed() ? "landed" : "compiling") \(label): \(await outcomeWithEarly(view))")
        }
        await note("current document", sitePage)
        try await reload(sitePage); await note("reloaded", sitePage)
        try await go(sitePage, "1b"); await note("a load in the tab", sitePage)
        try await reload(sitePage); await note("reloaded again", sitePage)
        await note("the other site's page", other)
        // Pages opened on the site meanwhile: taken off as the web view is made, after its load (then a reload), or after
        // it commits (then nothing more).
        let early = try page(at(site, "3"), takeOff: true)
        try await loaded(early, "3"); await note("new page taken off as made", early)
        let late = try page(at(site, "4"))
        try await loaded(late, "4"); await note("new page not taken off", late)
        off(late); await note("taken off after its load, current document", late)
        try await reload(late); await note("then reloaded", late)
        let atStart = try page(at(site, "5"), at: .start)
        try await loaded(atStart, "5"); await note("new page taken off as its load starts", atStart)
        let atCommit = try page(at(site, "6"), at: .commit)
        try await loaded(atCommit, "6"); await note("new page taken off as its load commits", atCommit)
        // New pages on the other site meanwhile, nothing taken off: whether a page made during a compile gets the
        // extensions' lists at all.
        var plain: [WKWebView] = []
        for i in 1...3 {
          let view = try page(at(elsewhere(site), "7\(i)"))
          try await loaded(view, "7\(i)"); await note("new page on the other site \(i)", view)
          plain.append(view)
          await ctx.sleep(3)
        }
        let compiling = !landed()
        ctx.log("BRIDGE|bridge with the pause form that held: \(steps.joined(separator: " | "))")
        ctx.expect(compiling, "the bridge's checks ran while WebKit compiled the pause")
        // The compile lands: WebKit adds A's list back on every page, with the pause's allow in it.
        try await ctx.waitUntil("the pause's compile", timeout: 600) { landed() }
        let compileSeconds = Date().timeIntervalSince(sent)
        steps = []
        await ctx.sleep(1)
        for (label, view) in [("site page", sitePage), ("early", early), ("late", late), ("at start", atStart), ("at commit", atCommit), ("other site", other)]
          + plain.enumerated().map({ ("new on the other site \($0.offset + 1)", $0.element) }) { await note(label, view) }
        try await reload(sitePage); await note("site page reloaded", sitePage)
        try await reload(other); await note("other site reloaded", other)
        ctx.log("BRIDGE|the compile landed after \(String(format: "%.1f", compileSeconds)) s: \(steps.joined(separator: " | "))")
        let resumeSeconds = try await apply(nil)
        try await reload(sitePage)
        ctx.log("BRIDGE|resume landed after \(String(format: "%.1f", resumeSeconds)) s|the site's page reloaded \(await outcome(sitePage))")
      }

      s.test("the last compiled rule lists given to new WebKit pages while an extension's rules compile (probe): where WebKit keeps each extension's compiled list, whether Dew can find it mid-compile and add it to a new page, and what happens when WebKit's own add lands",
             timeout: 2400, requires: [.fixtures]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        let fm = FileManager.default
        let testStart = Date()
        let root = fm.temporaryDirectory.appending(path: "e2e-old-lists-\(UUID().uuidString)", directoryHint: .isDirectory)
        ctx.onCleanup { try? fm.removeItem(at: root) }
        // What WebKit offers by name about rule lists, on the controller, a context and a page's content controller.
        for cls in [WKWebExtensionController.self, WKWebExtensionContext.self, WKUserContentController.self, WKContentRuleListStore.self] as [AnyClass] {
          var count: UInt32 = 0
          var names: [String] = []
          if let list = class_copyMethodList(cls, &count) {
            for i in 0..<Int(count) { names.append(NSStringFromSelector(method_getName(list[i]))) }
            free(list)
          }
          ctx.log("OLD-LISTS|\(NSStringFromClass(cls)) methods: \(names.filter { $0.localizedCaseInsensitiveContains("rule") || $0.localizedCaseInsensitiveContains("filter") || $0.localizedCaseInsensitiveContains("declarative") }.sorted())")
        }
        func write(_ folder: String, _ rules: [[String: Any]]) throws -> URL {
          let dir = root.appending(path: folder, directoryHint: .isDirectory)
          try fm.createDirectory(at: dir, withIntermediateDirectories: true)
          let manifest: [String: Any] = ["manifest_version": 3, "name": folder, "version": "1.0",
                                         "permissions": ["declarativeNetRequest", "nativeMessaging"], "background": ["service_worker": "bg.js"],
                                         "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules.json"]]],
                                         "host_permissions": ["<all_urls>"],
                                         "web_accessible_resources": [["resources": ["stub.js"], "matches": ["<all_urls>"]]]]
          try JSONSerialization.data(withJSONObject: manifest).write(to: dir.appending(path: "manifest.json"))
          try JSONSerialization.data(withJSONObject: rules).write(to: dir.appending(path: "rules.json"))
          try Data("""
            const port = chrome.runtime.connectNative('dew');
            port.onMessage.addListener(async (m) => {
              const started = Date.now();
              try {
                await chrome.declarativeNetRequest.updateDynamicRules(m.rule ? { removeRuleIds: [100], addRules: [Object.assign({ id: 100 }, m.rule)] } : { removeRuleIds: [100] });
                port.postMessage({ done: true, ms: Date.now() - started });
              } catch (e) { port.postMessage({ done: false, error: String(e), ms: Date.now() - started }); }
            });
            port.postMessage({ hello: true });
            """.utf8).write(to: dir.appending(path: "bg.js"))
          return dir
        }
        let block = { (id: Int, filter: String) -> [String: Any] in
          ["id": id, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": filter, "resourceTypes": ["xmlhttprequest"]]]
        }
        let filler = (0..<25_000).map { i -> [String: Any] in
          var condition: [String: Any] = ["urlFilter": "||ad\(i).example^*/banner\(i % 97)*", "domainType": "thirdParty"]
          if i % 3 == 0 { condition["initiatorDomains"] = (0..<4).map { "site\((i + $0 * 7919) % 5000).example" } }
          if i % 3 == 1 { condition["excludedInitiatorDomains"] = (0..<4).map { "site\((i + $0 * 104_729) % 5000).example" } }
          return ["id": 1000 + i, "priority": 1, "action": ["type": "block"], "condition": condition]
        }
        // A's redirect to a file of its own (a stand-in script), which WebKit resolves against the extension's base URL.
        let redirect: [String: Any] = ["id": 3, "priority": 1, "action": ["type": "redirect", "redirect": ["extensionPath": "/stub.js"]],
                                       "condition": ["urlFilter": "dew-old-redirect.js", "resourceTypes": ["script"]]]
        let first = try write("old-lists-a", [block(1, "dew-old=a"), redirect] + filler)
        try Data("window.__dewStub = 'the extension\\'s file';".utf8).write(to: first.appending(path: "stub.js"))
        let second = try write("old-lists-b", [block(1, "dew-old=b")])
        let catcherA = NativePortCatcher(), catcherB = NativePortCatcher()
        let delegates = NativePortCatchers()
        // As Dew's host: a controller kept on disk.
        let storeID = UUID()
        ctx.onCleanup { WebKitExtensionHost.removeAllData(identifier: storeID) }
        let controller = WKWebExtensionController(configuration: .init(identifier: storeID))
        controller.delegate = delegates
        let data = WKWebsiteDataStore.nonPersistent()
        let site = try ctx.fixture("/index.html", ["n": "old-lists"])
        let siteHost = try ctx.unwrap(site.host, "the site's host")
        let elsewhere = { (url: URL) -> URL in
          var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
          c.host = "localhost"
          return c.url!
        }
        let at = { (url: URL, p: String) -> URL in url.appending(queryItems: [URLQueryItem(name: "p", value: p)]) }
        var views: [WKWebView] = []
        @MainActor func page(_ url: URL, adding lists: [WKContentRuleList] = []) -> WKWebView {
          let configuration = WKWebViewConfiguration()
          configuration.webExtensionController = controller
          configuration.websiteDataStore = data
          for list in lists { configuration.userContentController.add(list) }
          let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
          views.append(view)
          view.load(URLRequest(url: url))
          return view
        }
        @MainActor func loaded(_ view: WKWebView, _ p: String) async throws {
          try await ctx.waitUntil("page \(p)", timeout: 20) {
            (try? await view.evaluateJavaScript("location.search.includes('p=\(p)') && document.readyState === 'complete'") as? Bool) == true
          }
        }
        @MainActor func outcome(_ view: WKWebView) async -> String {
          (try? await view.callAsyncJavaScript("""
            const one = (n) => fetch('/index.html?dew-old=' + n + '&t=' + Math.random(), { cache: 'no-store' }).then(() => n + ' goes', () => n + ' blocked');
            return (await Promise.all(['a', 'b'].map(one))).join(', ');
            """, arguments: [:], contentWorld: .page) as? String) ?? "no answer"
        }
        var contexts: [WKWebExtensionContext] = []
        for (dir, id, catcher) in [(second, "dew-old-b", catcherB), (first, "dew-old-a", catcherA)] {
          let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: dir))
          context.uniqueIdentifier = id
          context.hasAccessToPrivateData = true
          WebKitExtensionHost.grant(.atInstall, to: context)
          context.setPermissionStatus(.grantedExplicitly, for: .nativeMessaging)
          delegates.byContext[ObjectIdentifier(context)] = catcher
          try controller.load(context)
          contexts.append(context)
          if id == "dew-old-b" {
            let probe = page(at(site, "b"))
            try await loaded(probe, "b")
            _ = await WebKitExtensionMatrixE2ESuites.poll(120) { await outcome(probe).contains("b blocked") }
          }
        }
        defer { for context in contexts { try? controller.unload(context) } }
        let contextA = contexts[1]
        let keepAlive = Task { @MainActor in
          while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(15))
            contextA.loadBackgroundContent { _ in }
          }
        }
        defer { keepAlive.cancel() }
        try await ctx.waitUntil("both backgrounds", timeout: 60) { catcherA.port != nil && catcherB.port != nil }
        let blocked = "a blocked, b blocked"
        let sitePage = page(at(site, "1"))
        try await loaded(sitePage, "1")
        let listsOn = await WebKitExtensionMatrixE2ESuites.poll(240) { await outcome(sitePage) == blocked }
        ctx.log("OLD-LISTS|macOS \(ProcessInfo.processInfo.operatingSystemVersionString)|both lists on a page: \(listsOn) after \(Int(Date().timeIntervalSince(testStart))) s (\(await outcome(sitePage)))")
        // Where WebKit keeps the compiled lists: every file written since the test started under this app's WebKit
        // folder and temp (names only), and the folders holding a compiled list.
        let home = URL(fileURLWithPath: NSHomeDirectory())
        var listDirs: Set<URL> = []
        var written: [String] = []
        for base in [home.appending(path: "Library/WebKit"), fm.temporaryDirectory] {
          guard let walk = fm.enumerator(at: base, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]) else { continue }
          while let file = walk.nextObject() as? URL {
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true, (values?.contentModificationDate ?? .distantPast) >= testStart.addingTimeInterval(-2) else { continue }
            let relative = file.path.replacingOccurrences(of: home.path, with: "~")
            if relative.contains("e2e-old-lists-") { continue }
            written.append(relative)
            if file.lastPathComponent.hasPrefix("ContentRuleList") { listDirs.insert(file.deletingLastPathComponent()) }
          }
        }
        ctx.log("OLD-LISTS|files written since the start: \(written.filter { $0.contains("/WebExtensions/") }.sorted())")
        // Each extension's compiled list is one file, `<controller>/<extension>/DeclarativeNetRequestContentRuleList.data`:
        // copied into a store of the probe's own under the name a store gives a list (`ContentRuleList-<identifier>`).
        let ownStore = root.appending(path: "copied-lists", directoryHint: .isDirectory)
        try fm.createDirectory(at: ownStore, withIntermediateDirectories: true)
        for path in written where path.hasSuffix("/DeclarativeNetRequestContentRuleList.data") {
          let file = URL(fileURLWithPath: path.replacingOccurrences(of: "~", with: home.path, options: .anchored))
          let ext = file.deletingLastPathComponent().lastPathComponent
          do {
            try fm.copyItem(at: file, to: ownStore.appending(path: "ContentRuleList-\(ext)"))
            listDirs.insert(ownStore)
          } catch { ctx.log("OLD-LISTS|copy of \(ext)'s list failed: \(error.localizedDescription)") }
        }
        /// Every list in each store found, by identifier.
        @MainActor func lookUp() async -> [String: WKContentRuleList] {
          var found: [String: WKContentRuleList] = [:]
          for store in listDirs.compactMap({ WKContentRuleListStore(url: $0) }) {
            let ids: [String] = await withCheckedContinuation { done in store.getAvailableContentRuleListIdentifiers { done.resume(returning: $0 ?? []) } }
            for id in ids {
              do {
                if let list = try await store.contentRuleList(forIdentifier: id) { found[id] = list }
              } catch { ctx.log("OLD-LISTS|look-up of \(id) failed: \(error.localizedDescription)") }
            }
          }
          return found
        }
        let settledLists = await lookUp()
        ctx.log("OLD-LISTS|lists found once settled: \(settledLists.keys.sorted())")
        if !listsOn {
          // WebKit didn't give a page made after the loads every list (macOS 15): new pages given the copies instead,
          // through the public add and the private one, with A's redirect.
          let copied = ["dew-old-a", "dew-old-b"].compactMap { settledLists[$0] }
          let plainNew = page(at(elsewhere(site), "p15"))
          let given = page(at(elsewhere(site), "g15"), adding: copied)
          let configuration = WKWebViewConfiguration()
          configuration.webExtensionController = controller
          configuration.websiteDataStore = data
          let addPrivately = NSSelectorFromString("_addContentRuleList:extensionBaseURL:")
          for list in copied { _ = configuration.userContentController.perform(addPrivately, with: list, with: contexts[1].baseURL) }
          let privately = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
          views.append(privately)
          privately.load(URLRequest(url: at(elsewhere(site), "q15")))
          for (view, p) in [(plainNew, "p15"), (given, "g15"), (privately, "q15")] { try await loaded(view, p) }
          let redirectCheck = """
            window.__dewStub = undefined;
            return await new Promise((done) => { const s = document.createElement('script');
              s.src = '/dew-old-redirect.js?t=' + Math.random();
              s.onload = () => done(window.__dewStub || 'loaded, not the extension\\'s file'); s.onerror = () => done('failed');
              document.head.appendChild(s); setTimeout(() => done('no answer in 5 s'), 5000); });
            """
          let redirect = { (view: WKWebView) async -> String in
            (try? await view.callAsyncJavaScript(redirectCheck, arguments: [:], contentWorld: .page) as? String) ?? "no answer"
          }
          ctx.log("OLD-LISTS|macOS 15 path|a new page: \(await outcome(plainNew)), redirect \(await redirect(plainNew))"
                  + "|given the copies (add): \(await outcome(given))|given the copies (_addContentRuleList:extensionBaseURL:): \(await outcome(privately)), redirect \(await redirect(privately))")
          // A rules change of A: does WebKit's add then reach these pages, and replace the copy?
          let answers = catcherA.messages.count
          catcherA.port?.sendMessage(["rule": ["priority": 50, "action": ["type": "allowAllRequests"], "condition": ["requestDomains": ["localhost"], "resourceTypes": ["main_frame", "sub_frame"]]]]) { _ in }
          try await ctx.waitUntil("A's compile", timeout: 600) { catcherA.messages.count > answers }
          await ctx.sleep(2)
          ctx.log("OLD-LISTS|macOS 15 path, A's pause on the other site landed|the new page \(await outcome(plainNew)); given the copies \(await outcome(privately)); a page made now \(await outcome(try await { let v = page(at(elsewhere(site), "n15")); try await loaded(v, "n15"); return v }()))")
          contexts.first.map { try? controller.unload($0) }
          await ctx.sleep(1)
          ctx.log("OLD-LISTS|macOS 15 path, B unloaded|given the copies \(await outcome(privately))")
          return
        }
        // A's compile (a pause on the site), and meanwhile: the lists still found, and new pages with and without them.
        let sent = Date(), answers = catcherA.messages.count
        catcherA.port?.sendMessage(["rule": ["priority": 50, "action": ["type": "allowAllRequests"], "condition": ["requestDomains": [siteHost], "resourceTypes": ["main_frame", "sub_frame"]]]]) { _ in }
        let landed = { catcherA.messages.count > answers }
        await ctx.sleep(3)
        // The lists found once settled (A's being compiled again now), by their extension's identifier.
        let idA = settledLists.keys.first { $0.localizedCaseInsensitiveContains("dew-old-a") }
        let idB = settledLists.keys.first { $0.localizedCaseInsensitiveContains("dew-old-b") }
        let oldA = idA.flatMap { settledLists[$0] }, oldB = idB.flatMap { settledLists[$0] }
        ctx.log("OLD-LISTS|\(String(format: "%.1f", Date().timeIntervalSince(sent))) s into A's compile (\(landed() ? "landed" : "compiling")): A's list \(idA ?? "not found"), B's \(idB ?? "not found")")
        let plain = page(at(elsewhere(site), "2"))
        let given = page(at(elsewhere(site), "3"), adding: [oldA, oldB].compactMap { $0 })
        let bridged = page(at(site, "4"), adding: [oldB].compactMap { $0 })
        let siteGiven = page(at(site, "5"), adding: [oldA, oldB].compactMap { $0 })
        for (view, p) in [(plain, "2"), (given, "3"), (bridged, "4"), (siteGiven, "5")] { try await loaded(view, p) }
        var steps: [String] = []
        @MainActor func note(_ label: String) async {
          steps.append("\(String(format: "%.1f", Date().timeIntervalSince(sent))) s \(landed() ? "landed" : "compiling"): plain \(await outcome(plain)); given the old lists \(await outcome(given)); on the site given B's only \(await outcome(bridged)); on the site given both \(await outcome(siteGiven)) [\(label)]")
        }
        await note("new pages")
        let midLists = await lookUp()
        ctx.log("OLD-LISTS|lists found mid-compile (\(landed() ? "landed" : "compiling")): \(midLists.keys.sorted())")
        try await ctx.waitUntil("A's compile", timeout: 600) { landed() }
        await ctx.sleep(1)
        await note("WebKit's add landed")
        for view in [given, siteGiven] { for list in [oldA, oldB].compactMap({ $0 }) { view.configuration.userContentController.remove(list) } }
        await ctx.sleep(0.5)
        await note("Dew's added lists taken off again")
        for view in [plain, given, bridged, siteGiven] { view.reload() }
        await ctx.sleep(1)
        for (view, p) in [(plain, "2"), (given, "3"), (bridged, "4"), (siteGiven, "5")] { try await loaded(view, p) }
        await note("each reloaded")
        ctx.log("OLD-LISTS|\(steps.joined(separator: " | "))")
        let after = await lookUp()
        ctx.log("OLD-LISTS|lists found after the compile: \(after.keys.sorted())")

        // A's redirect to its own file: on a page with WebKit's own lists, and on new pages given the copies mid-compile
        // through the public add or the private one WebKit uses (with the extension's base URL).
        @MainActor func redirected(_ view: WKWebView) async -> String {
          (try? await view.callAsyncJavaScript("""
            window.__dewStub = undefined;
            return await new Promise((done) => { const s = document.createElement('script');
              s.src = '/dew-old-redirect.js?t=' + Math.random();
              s.onload = () => done(window.__dewStub || 'loaded, not the extension\\'s file'); s.onerror = () => done('failed');
              document.head.appendChild(s); });
            """, arguments: [:], contentWorld: .page) as? String) ?? "no answer"
        }
        let addPrivately = NSSelectorFromString("_addContentRuleList:extensionBaseURL:")
        let baseA = contexts[1].baseURL
        steps = []
        let withWebKit = page(at(elsewhere(site), "8"))
        try await loaded(withWebKit, "8")
        steps.append("WebKit's own lists: \(await redirected(withWebKit))")
        // Another compile of A (its pause taken away), and new pages given the copies meanwhile.
        let resumeSent = Date(), resumeAnswers = catcherA.messages.count
        catcherA.port?.sendMessage([:]) { _ in }
        let resumeLanded = { catcherA.messages.count > resumeAnswers }
        await ctx.sleep(3)
        let publicAdd = page(at(elsewhere(site), "9"), adding: [oldA, oldB].compactMap { $0 })
        let configuration = WKWebViewConfiguration()
        configuration.webExtensionController = controller
        configuration.websiteDataStore = data
        if let oldA, configuration.userContentController.responds(to: addPrivately) {
          _ = configuration.userContentController.perform(addPrivately, with: oldA, with: baseA)
        }
        if let oldB { configuration.userContentController.add(oldB) }
        let privateAdd = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        views.append(privateAdd)
        privateAdd.load(URLRequest(url: at(elsewhere(site), "10")))
        let plainAgain = page(at(elsewhere(site), "11"))
        for (view, p) in [(publicAdd, "9"), (privateAdd, "10"), (plainAgain, "11")] { try await loaded(view, p) }
        let when = { "\(String(format: "%.1f", Date().timeIntervalSince(resumeSent))) s \(resumeLanded() ? "landed" : "compiling")" }
        steps.append("\(when()): plain \(await outcome(plainAgain)), redirect \(await redirected(plainAgain))")
        steps.append("\(when()): copies through add \(await outcome(publicAdd)), redirect \(await redirected(publicAdd))")
        steps.append("\(when()): copies through _addContentRuleList:extensionBaseURL: \(await outcome(privateAdd)), redirect \(await redirected(privateAdd))")
        ctx.log("OLD-LISTS|redirects: \(steps.joined(separator: " | "))")

        // An extension unloaded (disabled or removed) while copies of its list are on pages: mid-compile (B, while A
        // compiles), then after (A, once its compile landed).
        steps = []
        if let contextB = contexts.first {
          try? controller.unload(contextB)
          await ctx.sleep(1)
          steps.append("\(when()) B unloaded: copies page \(await outcome(publicAdd)); private-add page \(await outcome(privateAdd)); plain \(await outcome(plainAgain)); an open page \(await outcome(sitePage))")
        }
        try await ctx.waitUntil("A's compile", timeout: 600) { resumeLanded() }
        await ctx.sleep(1)
        steps.append("\(when()): copies page \(await outcome(publicAdd)); plain \(await outcome(plainAgain))")
        try? controller.unload(contexts[1])
        await ctx.sleep(1)
        steps.append("A unloaded: copies page \(await outcome(publicAdd)); private-add page \(await outcome(privateAdd)); plain \(await outcome(plainAgain)); an open page \(await outcome(sitePage))")
        publicAdd.reload()
        try await loaded(publicAdd, "9")
        steps.append("copies page reloaded \(await outcome(publicAdd))")
        ctx.log("OLD-LISTS|unloads: \(steps.joined(separator: " | "))")

        // When the file isn't there or isn't this WebKit's: each look-up fails, and nothing else happens.
        var fallbacks: [String] = []
        let copies = try ctx.unwrap(WKContentRuleListStore(url: ownStore), "the probe's store")
        @MainActor func tryLookUp(_ id: String) async -> String {
          do { return try await copies.contentRuleList(forIdentifier: id) == nil ? "none" : "opened" } catch { return "failed: \((error as NSError).domain) \((error as NSError).code)" }
        }
        fallbacks.append("missing: \(await tryLookUp("dew-old-missing"))")
        let source = ownStore.appending(path: "ContentRuleList-dew-old-a")
        for (name, damage) in [("version", "_invalidateContentRuleListVersionForIdentifier:"), ("header", "_invalidateContentRuleListHeaderForIdentifier:")] {
          let id = "dew-old-a-\(name)"
          try? fm.copyItem(at: source, to: ownStore.appending(path: "ContentRuleList-\(id)"))
          if copies.responds(to: NSSelectorFromString(damage)) { _ = copies.perform(NSSelectorFromString(damage), with: id) }
          fallbacks.append("\(name) changed: \(await tryLookUp(id))")
        }
        let truncated = "dew-old-a-truncated"
        if let bytes = try? Data(contentsOf: source) {
          try? bytes.prefix(max(16, bytes.count / 3)).write(to: ownStore.appending(path: "ContentRuleList-\(truncated)"))
          fallbacks.append("cut short: \(await tryLookUp(truncated))")
        }
        ctx.log("OLD-LISTS|fallbacks: \(fallbacks.joined(separator: " | "))")
      }

      s.test("which extensions' rule lists WebKit pages keep after each extension's compile (probe): two small extensions, each changing its rules in turn, an open page and a new one checked after each change",
             timeout: 900, requires: [.fixtures]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "e2e-turns-\(UUID().uuidString)", directoryHint: .isDirectory)
        ctx.onCleanup { try? fm.removeItem(at: root) }
        func write(_ name: String) throws -> URL {
          let dir = root.appending(path: name, directoryHint: .isDirectory)
          try fm.createDirectory(at: dir, withIntermediateDirectories: true)
          let manifest: [String: Any] = ["manifest_version": 3, "name": name, "version": "1.0",
                                         "permissions": ["declarativeNetRequest", "nativeMessaging"], "background": ["service_worker": "bg.js"],
                                         "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules.json"]]]]
          try JSONSerialization.data(withJSONObject: manifest).write(to: dir.appending(path: "manifest.json"))
          try JSONSerialization.data(withJSONObject: [["id": 1, "priority": 1, "action": ["type": "block"],
                                                      "condition": ["urlFilter": "dew-turn=\(name)", "resourceTypes": ["xmlhttprequest"]]]])
            .write(to: dir.appending(path: "rules.json"))
          // A change that blocks nothing the page asks for: a compile of this extension's rules.
          try Data("""
            const port = chrome.runtime.connectNative('dew');
            port.onMessage.addListener(async (m) => {
              await chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: [9], addRules: [{ id: 9, priority: 1, action: { type: 'block' }, condition: { urlFilter: 'dew-never-' + m.n } }] });
              port.postMessage({ changed: m.n });
            });
            port.postMessage({ hello: true });
            """.utf8).write(to: dir.appending(path: "bg.js"))
          return dir
        }
        let delegates = NativePortCatchers()
        let storeID = UUID()
        ctx.onCleanup { WebKitExtensionHost.removeAllData(identifier: storeID) }
        let controller = WKWebExtensionController(configuration: .init(identifier: storeID))
        controller.delegate = delegates
        let data = WKWebsiteDataStore.nonPersistent()
        var views: [WKWebView] = []
        var n = 0
        @MainActor func page() async throws -> WKWebView {
          n += 1
          let configuration = WKWebViewConfiguration()
          configuration.webExtensionController = controller
          configuration.websiteDataStore = data
          let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
          views.append(view)
          view.load(URLRequest(url: try ctx.fixture("/index.html", ["n": "turn-\(n)"])))
          let mark = "turn-\(n)"
          try await ctx.waitUntil("page \(n)", timeout: 20) {
            (try? await view.evaluateJavaScript("location.search.includes('\(mark)') && document.readyState === 'complete'") as? Bool) == true
          }
          return view
        }
        @MainActor func outcome(_ view: WKWebView) async -> String {
          (try? await view.callAsyncJavaScript("""
            const one = (n) => fetch('/index.html?dew-turn=' + n + '&t=' + Math.random(), { cache: 'no-store' }).then(() => n + ' goes', (e) => n + ' blocked');
            // A request no rule names: when it fails too, the page's fetches fail for another reason.
            const control = await fetch('/index.html?dew-control&t=' + Math.random(), { cache: 'no-store' }).then(() => '', (e) => ' (control failed: ' + e + ')');
            return (await Promise.all(['a', 'b', 'c'].map(one))).join(', ') + control;
            """, arguments: [:], contentWorld: .page) as? String) ?? "no answer"
        }
        var catchers: [String: NativePortCatcher] = [:]
        let open = try await page()
        var log: [String] = []
        @MainActor func check(_ label: String) async throws {
          await ctx.sleep(3)
          let fresh = try await page()
          log.append("\(label): open page \(await outcome(open)); new page \(await outcome(fresh))")
        }
        for name in ["a", "b", "c"] {
          let catcher = NativePortCatcher()
          catchers[name] = catcher
          let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: try write(name)))
          context.uniqueIdentifier = "dew-turn-\(name)"
          context.hasAccessToPrivateData = true
          WebKitExtensionHost.grant(.atInstall, to: context)
          context.setPermissionStatus(.grantedExplicitly, for: .nativeMessaging)
          delegates.byContext[ObjectIdentifier(context)] = catcher
          try controller.load(context)
          ctx.onCleanup { try? controller.unload(context) }
          try await ctx.waitUntil("\(name)'s background", timeout: 60) { catcher.port != nil }
          try await check("\(name) loaded")
        }
        for round in 1...2 {
          for name in ["a", "b", "c"] {
            let catcher = try ctx.unwrap(catchers[name], name)
            let before = catcher.messages.count
            catcher.port?.sendMessage(["n": round]) { _ in }
            try await ctx.waitUntil("\(name)'s change", timeout: 120) { catcher.messages.count > before }
            try await check("\(name) changed (round \(round))")
          }
        }
        ctx.log("TURNS|macOS \(ProcessInfo.processInfo.operatingSystemVersionString)|\(log.joined(separator: " | "))")
        let lastNew = log.last ?? ""
        ctx.expect(lastNew.hasSuffix("new page a blocked, b blocked, c blocked"), "after every extension's change, a new page has every extension's rules", lastNew)
        ctx.expect(!log.joined().contains("control failed"), "every page's control request went through", log.filter { $0.contains("control failed") }.joined(separator: " | "))
      }

      s.test("WebKit alone: its cap on an extension's dynamic and session rules, measured: rules added 2,500 a call until refused, single adds into an empty store, and session rules beside dynamic ones",
             timeout: 2400, requires: [.fixtures]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appending(path: "e2e-dnr-cap-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: dir) }
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "dnr-cap", "version": "1.0",
                                                    "permissions": ["declarativeNetRequest", "nativeMessaging"],
                                                    "background": ["service_worker": "bg.js"]] as [String: Any])
          .write(to: dir.appending(path: "manifest.json"))
        try Data("""
          const dnr = chrome.declarativeNetRequest;
          const rules = (from, n) => Array.from({ length: n }, (_, i) => ({ id: from + i, priority: 1, action: { type: 'block' }, condition: { urlFilter: '||cap' + (from + i) + '.example^' } }));
          const clear = async () => {
            await dnr.updateDynamicRules({ removeRuleIds: (await dnr.getDynamicRules()).map((r) => r.id) });
            await dnr.updateSessionRules({ removeRuleIds: (await dnr.getSessionRules()).map((r) => r.id) });
          };
          const tryAdd = async (update, list) => { try { await update.call(dnr, { addRules: list }); return 'taken'; } catch (e) { return 'refused: ' + String(e).slice(0, 160); } };
          const port = chrome.runtime.connectNative('dew');
          port.onMessage.addListener(async () => {
            const out = { steps: [], fresh: {}, session: {} };
            try {
              await clear();
              let next = 1, refusal = '';
              while (next < 40000) {
                const r = await tryAdd(dnr.updateDynamicRules, rules(next, 2500));
                if (r !== 'taken') { refusal = r; break; }
                next += 2500;
              }
              out.incremental = { held: (await dnr.getDynamicRules()).length, refusal };
              for (const n of [30000, 29999, 20000, 15001, 15000]) {
                await clear();
                out.fresh[n] = await tryAdd(dnr.updateDynamicRules, rules(1, n));
              }
              for (const [d, s] of [[14000, 3000], [14000, 1000], [20000, 500], [5000, 5000]]) {
                await clear();
                const dyn = await tryAdd(dnr.updateDynamicRules, rules(1, d));
                out.session[d + '+' + s] = dyn === 'taken' ? await tryAdd(dnr.updateSessionRules, rules(100000, s)) : 'dynamic ' + dyn;
              }
              await clear();
            } catch (e) { out.error = String(e); }
            port.postMessage(out);
          });
          port.postMessage({ hello: true });
          """.utf8).write(to: dir.appending(path: "bg.js"))
        let catcher = NativePortCatcher()
        let delegates = NativePortCatchers()
        let storeID = UUID()
        ctx.onCleanup { WebKitExtensionHost.removeAllData(identifier: storeID) }
        let controller = WKWebExtensionController(configuration: .init(identifier: storeID))
        controller.delegate = delegates
        let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: dir))
        context.uniqueIdentifier = "dew-dnr-cap"
        WebKitExtensionHost.grant(.atInstall, to: context)
        context.setPermissionStatus(.grantedExplicitly, for: .nativeMessaging)
        delegates.byContext[ObjectIdentifier(context)] = catcher
        try controller.load(context)
        ctx.onCleanup { try? controller.unload(context) }
        try await ctx.waitUntil("its background", timeout: 60) { catcher.port != nil }
        // The background stays loaded while it answers (each call a compile): woken every 20 s.
        let keep = Task { @MainActor in while !Task.isCancelled { try? await Task.sleep(for: .seconds(20)); context.loadBackgroundContent { _ in } } }
        defer { keep.cancel() }
        let before = catcher.messages.count
        catcher.port?.sendMessage(["measure": true]) { _ in }
        try await ctx.waitUntil("its measurement", timeout: 2200, poll: 2) { catcher.messages.count > before }
        let out = catcher.messages.last ?? [:]
        ctx.log("DNR-CAP|macOS \(ProcessInfo.processInfo.operatingSystemVersionString)|added 2,500 a call: \(out["incremental"] ?? "-")|single adds into an empty store: \(out["fresh"] ?? "-")|session rules after dynamic ones (dynamic+session): \(out["session"] ?? "-")|error \(out["error"] ?? "-")")
        ctx.expect(out["incremental"] != nil && out["error"] == nil, "the measurement ran")
      }

      s.test("taking an extension's rules off one WebKit page (pause on this tab, measured): what WebKit offers, whether it holds on that page only, and whether it holds after the next rules change",
             timeout: 180, requires: [.fixtures]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        // What a content controller offers to take a list off by name (beyond the public call, which needs WebKit's list).
        var count: UInt32 = 0
        var all: [String] = []
        if let list = class_copyMethodList(WKUserContentController.self, &count) {
          for i in 0..<Int(count) { all.append(NSStringFromSelector(method_getName(list[i]))) }
          free(list)
        }
        ctx.log("PAUSE|content controller: \(all.filter { $0.localizedCaseInsensitiveContains("filter") || $0.localizedCaseInsensitiveContains("rulelist") }.sorted())")
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "e2e-pause-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: root) }
        let manifest: [String: Any] = ["manifest_version": 3, "name": "Pause", "version": "1.0", "permissions": ["declarativeNetRequest", "nativeMessaging"],
                                       "background": ["service_worker": "bg.js"],
                                       "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules.json"]]]]
        try JSONSerialization.data(withJSONObject: manifest).write(to: root.appending(path: "manifest.json"))
        try JSONSerialization.data(withJSONObject: [["id": 1, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "dew-pause=a"]]])
          .write(to: root.appending(path: "rules.json"))
        try Data("""
          const port = chrome.runtime.connectNative('dew');
          port.onMessage.addListener(async (m) => {
            await chrome.declarativeNetRequest.updateSessionRules({ removeRuleIds: [9], addRules: [{ id: 9, priority: 1, action: { type: 'block' }, condition: { urlFilter: 'dew-pause=never-' + m.n } }] });
            port.postMessage({ changed: m.n });
          });
          port.postMessage({ hello: true });
          """.utf8).write(to: root.appending(path: "bg.js"))
        let catcher = NativePortCatcher()
        let controller = WKWebExtensionController(configuration: .nonPersistent())
        controller.delegate = catcher
        let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: root))
        context.uniqueIdentifier = "dew-pause-probe"
        context.hasAccessToPrivateData = true
        WebKitExtensionHost.grant(.atInstall, to: context)
        context.setPermissionStatus(.grantedExplicitly, for: .nativeMessaging)
        try controller.load(context)
        defer { try? controller.unload(context) }
        try await ctx.waitUntil("the background", timeout: 30) { catcher.message?["hello"] as? Bool == true }
        @MainActor func page() throws -> WKWebView {
          let configuration = WKWebViewConfiguration()
          configuration.webExtensionController = controller
          configuration.websiteDataStore = .nonPersistent()
          let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
          view.load(URLRequest(url: try ctx.fixture("/index.html", ["n": "pause-\(UUID().uuidString.prefix(4))"])))
          return view
        }
        let paused = try page(), other = try page()
        for view in [paused, other] {
          try await ctx.waitUntil("a page", timeout: 15) { (try? await view.evaluateJavaScript("document.readyState") as? String) == "complete" }
        }
        @MainActor func outcome(_ view: WKWebView) async -> String {
          (try? await view.callAsyncJavaScript("return await fetch('/index.html?dew-pause=a&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked');",
                                               arguments: [:], contentWorld: .page) as? String) ?? "no answer"
        }
        try await ctx.waitUntil("both pages blocked", timeout: 20) {
          let first = await outcome(paused)
          let second = await outcome(other)
          return first == "blocked" && second == "blocked"
        }
        // By name, as WebKit names an extension's list (its unique identifier), through each way offered.
        var tried: [String] = []
        for selector in ["_removeUserContentFilter:", "_removeContentRuleListWithIdentifier:", "removeContentRuleListWithIdentifier:"]
        where paused.configuration.userContentController.responds(to: NSSelectorFromString(selector)) {
          _ = paused.configuration.userContentController.perform(NSSelectorFromString(selector), with: "dew-pause-probe")
          tried.append(selector)
        }
        await ctx.sleep(1)
        ctx.log("PAUSE|tried \(tried)|paused page \(await outcome(paused)), other page \(await outcome(other))")
        // The next rules change (a compile): WebKit adds the list to every page again.
        let before = catcher.messages.count
        catcher.port?.sendMessage(["n": 1]) { _ in }
        try await ctx.waitUntil("the rules change", timeout: 30) { catcher.messages.count > before }
        await ctx.sleep(2)
        ctx.log("PAUSE|after a rules change|paused page \(await outcome(paused)), other page \(await outcome(other))")
      }

      s.test("WebKit alone: a page-world message handler, called from an extension's frame at chrome-extension:// and from a web page's frames, and what WebKit says each sender is (measured: WKFrameInfo's origin)",
             timeout: 180, requires: [.fixtures]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "e2e-ext-handler-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: root) }
        let manifest: [String: Any] = ["manifest_version": 3, "name": "handler probe", "version": "1.0",
                                       "content_scripts": [["matches": ["<all_urls>"], "js": ["cs.js"], "run_at": "document_end"]],
                                       "web_accessible_resources": [["resources": ["frame.html", "frame.js"], "matches": ["<all_urls>"]]]]
        try JSONSerialization.data(withJSONObject: manifest).write(to: root.appending(path: "manifest.json"))
        let files: [String: String] = [
          "frame.html": "<!doctype html><meta charset=utf-8><p>extension frame</p><script src=frame.js></script>",
          "frame.js": """
            let tries = 0;
            const say = () => {
              let reached = 'no handler';
              try { webkit.messageHandlers.dewProbe.postMessage({ from: 'extension frame', claims: 'extension frame' }); reached = 'posted'; } catch (e) { reached = 'error: ' + e; }
              const hidden = typeof (self.webkit && webkit.messageHandlers.dewHidden);
              parent.postMessage({ dewProbeFrame: reached + ', the hidden handler here: ' + hidden }, '*');
              if (++tries < 10) setTimeout(say, 500);
            };
            say();
            """,
          "cs.js": """
            if (window === top) {
              const frame = document.createElement('iframe');
              frame.src = chrome.runtime.getURL('frame.html');
              document.body.appendChild(frame);
            }
            """,
        ]
        for (name, text) in files { try Data(text.utf8).write(to: root.appending(path: name)) }
        let id = "dewhandlerprobeaaaaaaaaaaaaaaaaa"
        WKWebExtension.MatchPattern.registerCustomURLScheme("chrome-extension")
        let controller = WKWebExtensionController(configuration: .nonPersistent())
        let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: root))
        context.uniqueIdentifier = id
        context.baseURL = try ctx.unwrap(URL(string: "chrome-extension://\(id)/"), "the address")
        // The page's website data isn't kept (nonPersistent), which WebKit treats as private: the extension needs access.
        context.hasAccessToPrivateData = true
        WebKitExtensionHost.grant(.atInstall, to: context)
        context.setPermissionStatus(.grantedExplicitly, for: try WKWebExtension.MatchPattern(string: "<all_urls>"))
        try controller.load(context)
        ctx.onCleanup { try? controller.unload(context) }
        let catcher = HandlerProbeCatcher()
        let configuration = WKWebViewConfiguration()
        configuration.webExtensionController = controller
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(catcher, contentWorld: .page, name: "dewProbe")
        // A second handler, hidden from every frame that isn't an extension's by a page-world script at document start
        // (WebKit has no way to register a handler for some frames only): does hiding hold, and in which frames?
        configuration.userContentController.add(catcher, contentWorld: .page, name: "dewHidden")
        configuration.userContentController.addUserScript(WKUserScript(source: """
          if (location.protocol !== 'chrome-extension:') {
            const handlers = self.webkit && webkit.messageHandlers;
            let how = 'none';
            if (handlers) {
              try { if (delete handlers.dewHidden && typeof handlers.dewHidden === 'undefined') how = 'delete'; } catch (e) {}
              if (how === 'none') {
                try { Object.defineProperty(handlers, 'dewHidden', { value: undefined, configurable: false }); if (typeof handlers.dewHidden === 'undefined') how = 'defineProperty'; } catch (e) {}
              }
            }
            self.__dewHideHow = how;
          }
          """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        // Every web frame (page world) posts too, claiming to be the extension's frame.
        configuration.userContentController.addUserScript(WKUserScript(source: """
          if (location.protocol.startsWith('http')) {
            let tries = 0;
            const say = () => {
              try { webkit.messageHandlers.dewProbe.postMessage({ from: window === top ? 'web page' : 'web subframe', claims: 'chrome-extension://\(id)' }); } catch (e) {}
              if (window !== top) {
                parent.postMessage({ dewProbeWeb: location.origin + ' loaded, the hidden handler here: ' + typeof webkit.messageHandlers.dewHidden + ' (hidden by ' + self.__dewHideHow + ')' }, '*');
                if (++tries < 5) setTimeout(say, 500);
              }
            };
            say();
            if (window === top) {
              window.__frameSaid = [];
              window.__webSaid = [];
              window.addEventListener('message', (e) => {
                if (e.data && e.data.dewProbeFrame) window.__frameSaid.push(e.origin + ': ' + e.data.dewProbeFrame);
                if (e.data && e.data.dewProbeWeb) window.__webSaid.push(e.data.dewProbeWeb);
              });
            }
          }
          """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        let page = try ctx.fixture("/index.html", ["n": "handler"])
        let fixtures = try ctx.unwrap(ctx.fixtures, "fixtures")
        let other = try ctx.unwrap(fixtures.altOrigin.map { _ in fixtures.url("/index.html", ["n": "handler-sub"], alt: true) }, "the fixtures' other origin")
        // The web subframe and a same-origin srcdoc frame are in the page's own HTML: WebKit may load the page again as
        // the extension comes in, which would drop frames added afterwards.
        let html = "<!doctype html><meta charset=utf-8><body><p>handler probe</p><iframe src=\"\(other.absoluteString)\"></iframe>"
          + "<iframe srcdoc=\"<p>blank</p>\"></iframe></body>"
        view.loadHTMLString(html, baseURL: page)
        try await ctx.waitUntil("the page", timeout: 20) { (try? await view.evaluateJavaScript("document.readyState") as? String) == "complete" }
        await ctx.sleep(10)
        let frameSaid = (try? await view.evaluateJavaScript("JSON.stringify(window.__frameSaid || [])") as? String) ?? "-"
        let frames = (try? await view.evaluateJavaScript("JSON.stringify([...document.querySelectorAll('iframe')].map((f) => f.src || 'srcdoc'))") as? String) ?? "-"
        let webSaid = (try? await view.evaluateJavaScript("JSON.stringify(window.__webSaid || [])") as? String) ?? "-"
        let added = (try? await view.evaluateJavaScript("""
          (() => { const blank = [...document.querySelectorAll('iframe')].find((f) => f.hasAttribute('srcdoc'));
            let inBlank = 'no srcdoc frame'; try { inBlank = typeof blank.contentWindow.webkit.messageHandlers.dewHidden; } catch (e) { inBlank = 'error: ' + e; }
            return 'a same-origin srcdoc frame sees the hidden handler: ' + inBlank + ', the page: ' + typeof webkit.messageHandlers.dewHidden + ' (hidden by ' + self.__dewHideHow + ')'; })()
          """) as? String) ?? "-"
        ctx.log("HANDLER-PROBE|macOS \(ProcessInfo.processInfo.operatingSystemVersionString)|messages: \(Array(Set(catcher.seen)).sorted())|the extension frame said: \(Array(Set((JSONValue.parse(frameSaid).array ?? []).compactMap(\.string))).sorted())|frames in the page \(frames)|adding the web subframe: \(added)|the web subframe said: \(Array(Set((JSONValue.parse(webSaid).array ?? []).compactMap(\.string))).sorted())")
        ctx.expect(!catcher.seen.isEmpty, "the handler heard something")
      }

      s.test("a web page reaches an extension's web-accessible files in WebKit's copy at chrome-extension://<id>/ only, its other files refused there, and nothing at webkit-extension://<id>/",
             timeout: 120, requires: [.fixtures]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "e2e-ext-reach-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: root) }
        let manifest: [String: Any] = [
          "manifest_version": 3, "name": "Reach probe", "version": "1.0",
          "content_scripts": [["matches": ["<all_urls>"], "js": ["cs.js"], "run_at": "document_end"]],
          "web_accessible_resources": [["resources": ["pic.svg"], "matches": ["<all_urls>"]]],
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: root.appending(path: "manifest.json"))
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4"><rect width="4" height="4"/></svg>"#
        for (name, text) in ["pic.svg": svg, "secret.svg": svg, "cs.js": "document.documentElement.dataset.dewGetUrl = chrome.runtime.getURL('');"] {
          try Data(text.utf8).write(to: root.appending(path: name))
        }
        let id = "dewreachprobeaaaaaaaaaaaaaaaaaaa"
        // WebKit's copy as Dew loads it (`WebKitExtensionHost`): at Chrome's address for the extension.
        WKWebExtension.MatchPattern.registerCustomURLScheme("chrome-extension")
        let controller = WKWebExtensionController(configuration: .nonPersistent())
        let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: root))
        context.uniqueIdentifier = id
        context.baseURL = try ctx.unwrap(URL(string: "chrome-extension://\(id)/"), "the address")
        // Its pages here are a non-persistent store's (as a private page's).
        context.hasAccessToPrivateData = true
        WebKitExtensionHost.grant(.atInstall, to: context)
        context.setPermissionStatus(.grantedExplicitly, for: try WKWebExtension.MatchPattern(string: "<all_urls>"))
        try controller.load(context)
        ctx.onCleanup { try? controller.unload(context) }
        let configuration = WKWebViewConfiguration()
        configuration.webExtensionController = controller
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        view.load(URLRequest(url: try ctx.fixture("/index.html", ["n": "reach"])))
        try await ctx.waitUntil("its content script ran", timeout: 20) {
          ((try? await view.evaluateJavaScript("document.documentElement.dataset.dewGetUrl || ''")) as? String ?? "").isEmpty == false
        }
        let getURL = (try? await view.evaluateJavaScript("document.documentElement.dataset.dewGetUrl") as? String) ?? ""
        ctx.expectEqual(getURL, "chrome-extension://\(id)/", "its content script's getURL is Chrome's address")
        /// What the page's own scripts get from `base`: an image and a fetch of the web-accessible file and of another.
        @MainActor func reach(_ base: String) async -> JSONValue {
          let raw = (try? await view.callAsyncJavaScript("""
            const img = (name) => new Promise((done) => { const i = new Image(); i.onload = () => done('loads'); i.onerror = () => done('refused'); i.src = base + name; });
            const fetched = (name) => fetch(base + name).then((r) => 'status ' + r.status, () => 'refused');
            return JSON.stringify({ image: await img('pic.svg'), otherImage: await img('secret.svg'), fetch: await fetched('pic.svg'), otherFetch: await fetched('secret.svg') });
            """, arguments: ["base": base], contentWorld: .page) as? String) ?? "{}"
          ctx.log("REACH|\(base)|\(raw)")
          return JSONValue.parse(raw)
        }
        let chrome = await reach("chrome-extension://\(id)/")
        ctx.expectEqual(chrome["image"].string, "loads", "at chrome-extension://: the page loads its web-accessible file as an image")
        ctx.expectEqual(chrome["fetch"].string, "status 200", "and fetches it")
        ctx.expectEqual(chrome["otherImage"].string, "refused", "at chrome-extension://: its other file is refused as an image")
        ctx.expectEqual(chrome["otherFetch"].string, "refused", "and as a fetch")
        let webkit = await reach("webkit-extension://\(id)/")
        for key in ["image", "otherImage", "fetch", "otherFetch"] {
          ctx.expect(webkit[key].string == "refused", "at webkit-extension://<id>/: \(key) refused (WebKit's copy isn't there)", webkit[key].string)
        }
      }
      s.test("static rules Chromium's copy turned off: the WebKit copy's ruleset goes without them and WebKit reads it again (relay), also after a reload; turned on again, they block again",
             timeout: 240, requires: [.fixtures]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "e2e-static-off-\(UUID().uuidString)", directoryHint: .isDirectory)
        ctx.onCleanup { try? fm.removeItem(at: root) }
        let original = root.appending(path: "chromium", directoryHint: .isDirectory)
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
          "manifest_version": 3, "name": "Static rules off", "version": "1.0", "permissions": ["declarativeNetRequest"],
          "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules/main.json"]]],
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: original.appending(path: "manifest.json"))
        let rules: [[String: Any]] = ["a", "b"].enumerated().map { index, name in
          ["id": index + 1, "priority": 1, "action": ["type": "block"],
           "condition": ["urlFilter": "dew-static=\(name)", "resourceTypes": ["xmlhttprequest"]]]
        }
        try fm.createDirectory(at: original.appending(path: "rules"), withIntermediateDirectories: true)
        let rulesData = try JSONSerialization.data(withJSONObject: rules)
        try rulesData.write(to: original.appending(path: "rules/main.json"))
        let clone = try await WebKitExtensionClone.make(from: original, id: "dewstaticoffprobeaaaaaaaaaaaaaaa", version: "1.0",
                                                  root: root.appending(path: "clones"))
        let store = UUID()
        ctx.onCleanup { WebKitExtensionHost.removeAllData(identifier: store) }
        // As Dew's host: a controller kept on disk (its compiled rules too), the page in a throwaway store.
        let controller = WKWebExtensionController(configuration: .init(identifier: store))
        let pageConfiguration = WKWebViewConfiguration()
        pageConfiguration.webExtensionController = controller
        pageConfiguration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: pageConfiguration)
        var catcher = NativePortCatcher()
        @MainActor func load() async throws -> WKWebExtensionContext {
          catcher = NativePortCatcher()
          controller.delegate = catcher
          let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: clone))
          context.uniqueIdentifier = "dew-static-off"
          context.hasAccessToPrivateData = true
          WebKitExtensionHost.grant(.atInstall, to: context)
          context.setPermissionStatus(.grantedExplicitly, for: .nativeMessaging)
          try controller.load(context)
          try await ctx.waitUntil("the relay connects", timeout: 20) { catcher.port != nil }
          return context
        }
        /// Whether the page's requests for a and b are blocked, once that's what's `wanted` (WebKit compiles a while).
        @MainActor func expect(_ wanted: String, _ step: String) async throws {
          var last = ""
          let started = Date()
          while Date().timeIntervalSince(started) < 30 {
            view.load(URLRequest(url: try ctx.fixture("/index.html", ["n": "static-off-\(UUID().uuidString.prefix(6))"])))
            try? await Task.sleep(for: .milliseconds(500))
            last = (try? await view.callAsyncJavaScript("""
              const one = (n) => fetch('/index.html?dew-static=' + n + '&t=' + Math.random(), { cache: 'no-store' })
                .then(() => n + ' goes', () => n + ' blocked');
              return (await Promise.all([one('a'), one('b')])).join(', ');
              """, contentWorld: .page) as? String) ?? last
            if last == wanted { ctx.log("\(step): \(last)"); return }
          }
          throw E2EFailure(description: "\(step): \(last.isEmpty ? "no answer" : last), not \(wanted)")
        }
        /// The relay's answer to `state` (its last message).
        @MainActor func relay(_ reload: [String], session: [[String: Any]] = []) async throws {
          let before = catcher.messages.count
          catcher.port?.sendMessage(["enabledRulesets": ["main"], "dynamicRules": [], "sessionRules": session, "contentScripts": [],
                                     "rulesetsToReload": reload]) { _ in }
          // Its answer, past the steps it reports as they start (`progress`).
          @MainActor func answer() -> [String: Any]? { catcher.messages.dropFirst(before).last { $0["progress"] == nil } }
          try await ctx.waitUntil("the relay answers", timeout: 20) { answer() != nil }
          let answer = answer() ?? [:]
          guard answer["applied"] as? Bool == true else { throw E2EFailure(description: "the relay: \(answer)") }
        }
        var context = try await load()
        try await expect("a blocked, b blocked", "as loaded")

        let changed = try await WebKitExtensionClone.applyDisabledRules(["main": [1]], clone: clone, original: original)
        try ctx.require(changed == ["main"], "the ruleset changed: \(changed)")
        try ctx.require(try Data(contentsOf: original.appending(path: "rules/main.json")) == rulesData, "Chromium's ruleset is untouched")
        let again = try await WebKitExtensionClone.applyDisabledRules(["main": [1]], clone: clone, original: original)
        try ctx.require(again.isEmpty, "the same rules off again change nothing")
        try await relay(changed)
        try await expect("a goes, b blocked", "rule 1 off, ruleset read again")

        try controller.unload(context)
        context = try await load()
        try await expect("a goes, b blocked", "after a reload (its compiled rules kept on disk)")

        let back = try await WebKitExtensionClone.applyDisabledRules([:], clone: clone, original: original)
        try ctx.require(back == ["main"], "the ruleset changed back: \(back)")
        try await relay(back)
        try await expect("a blocked, b blocked", "rule 1 on again")

        // Measured, not required: does a session-rule change alone (no turn-off and on) make WebKit read a rewritten
        // ruleset file again? One compile instead of two if it does.
        _ = try await WebKitExtensionClone.applyDisabledRules(["main": [1]], clone: clone, original: original)
        let unrelated: [String: Any] = ["id": 99, "priority": 1, "action": ["type": "block"],
                                        "condition": ["urlFilter": "dew-static=unrelated", "resourceTypes": ["xmlhttprequest"]]]
        try await relay([], session: [unrelated])
        var readAgain = false
        do { try await expect("a goes, b blocked", "measured: rule 1 off with a session-rule change alone"); readAgain = true } catch {
          ctx.log("measured: a session-rule change alone doesn't read the rewritten file again (\(error))")
        }
        ctx.log("SESSION-ONLY|reads the rewritten file again: \(readAgain)")
        try? controller.unload(context)
      }
    }]
  }

  /// `id` installed from the Chrome Web Store as a person's install is (removed after the test, unless it was there
  /// already); the test is skipped when the store can't be reached.
  @MainActor static func installFromStore(_ ctx: E2EContext, _ id: String, _ name: String) async throws {
    let extensions = ctx.engine.extensions
    await extensions.refresh()
    if let had = extensions.installed.first(where: { $0.id == id }) {
      if !had.isEnabled { try await extensions.setEnabled(id, enabled: true) }
      ctx.log("\(name) was installed already")
      return
    }
    let version = WebStoreManifest.chromeVersion(fromEngineDescription: ctx.engine.versionDescription) ?? WebStoreManifest.fallbackChromeVersion
    guard case .manifest(let manifest) = await WebStoreManifest.fetch(id, chromeVersion: version) else {
      try ctx.skip("the Chrome Web Store doesn't answer from this Mac (\(name))")
    }
    let (installed, result) = await extensions.installFromWebStore(id, manifest: manifest, name: name)
    ctx.log("\(name) from the Chrome Web Store: \(result)")
    guard installed else { try ctx.fail("\(name) didn't install from the Chrome Web Store: \(result)") }
    ctx.onCleanup { try? await extensions.uninstall(id) }
    await extensions.refresh()
  }

  /// The probe, loaded into Chromium as a person's unpacked extension is (removed after the test).
  @MainActor static func loadProbe(_ ctx: E2EContext) async throws -> String {
    let extensions = ctx.engine.extensions
    let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/webkit-probe"))
    ctx.onCleanup { try? await extensions.uninstall(id) }
    await extensions.refresh()
    ctx.expect(extensions.installed.first { $0.id == id }?.isEnabled == true, "the probe is on in Chromium")
    return id
  }

  /// The shared profile's extension host in the WebKit engine, with Chromium's extensions loaded.
  @available(macOS 15.4, *)
  @MainActor static func host(_ ctx: E2EContext, _ app: AppState) async throws -> WebKitExtensionHost {
    // The first WebKit page makes the WebKit engine; a test that asks before one opened makes it here, as that page would.
    let routing = try ctx.unwrap(app.runtime.engine.routing, "WebKit routing")
    let engine = try ctx.unwrap(routing.webKitEngine() as? WebKitBrowserEngine, "the WebKit engine")
    let host = try ctx.unwrap(engine.extensionHost(for: .shared), "the extensions' host")
    await engine.syncExtensions()
    // The test's relay lines in its log at its end, once a test: a rules call that went silent shows in any row.
    if relayLinesLogged !== ctx {
      relayLinesLogged = ctx
      let mark = host.relayConnects.last
      ctx.onCleanup { logRelayLines(ctx, host, after: mark) }
    }
    return host
  }

  /// The test whose relay lines are already set to go in its log.
  @MainActor private static weak var relayLinesLogged: E2EContext?

  /// The relay lines since `mark` (the last line before the test), 40 to a log line: step names and counts, each extension
  /// as e1, e2 and so on, with no error text and no addresses.
  @available(macOS 15.4, *)
  @MainActor static func logRelayLines(_ ctx: E2EContext, _ host: WebKitExtensionHost, after mark: String?) {
    let all = host.relayConnects
    let start = mark.flatMap { m in all.lastIndex(of: m).map { $0 + 1 } } ?? 0
    guard start < all.count else { return }
    var tags: [String: String] = [:]
    let lines = all[start...].map { line -> String in
      var line = line.replacingOccurrences(of: #"[a-z][a-z0-9+.-]*://\S+"#, with: "<url>", options: .regularExpression)
      for match in line.matches(of: /\b[a-p]{32}\b/).map({ String(line[$0.range]) }) where tags[match] == nil {
        tags[match] = "e\(tags.count + 1)"
      }
      for (id, tag) in tags { line = line.replacingOccurrences(of: id, with: tag) }
      // Free text (an error's, a refused port's) cut at its colon: the step's name stays.
      for step in ["send failed", "disconnected", "rules store cleared", "refused: no relay"] {
        if let r = line.range(of: step) { line = String(line[..<r.upperBound]) }
      }
      return line
    }
    let parts = stride(from: 0, to: lines.count, by: 40).map { Array(lines[$0..<min($0 + 40, lines.count)]) }
    for (i, part) in parts.enumerated() {
      ctx.log("RELAY-LINES|\(lines.count) lines, part \(i + 1) of \(parts.count)|\(part.joined(separator: "; "))")
    }
  }
}

/// The private calls a per-page rule-list setting would take (measured: WebKit doesn't apply it to an extension's rules):
/// `-[WKWebpagePreferences _setContentRuleListsEnabled:exceptions:]` and `-[WKWebView _updateWebpagePreferences:]`.
/// A local extension for the rule list copies' rows: the redirect probe's stand-ins, a block of `dew-copy-block=1`, a
/// big ruleset of rules matching nothing (so WebKit's compile of its rules takes a while) and a popup whose dynamic rule
/// change starts a compile.
@available(macOS 15.4, *)
@MainActor
struct CopyProbe {
  let app: AppState
  let d: any E2EShellDriving
  let w: NSWindow
  let host: WebKitExtensionHost
  let id: String
  /// A dynamic rule change from its popup (its Chromium copy), until WebKit's copy is compiling it.
  let compile: @MainActor (Int) async throws -> Void
  /// Until its relay's last apply ended and its copy is made.
  let settle: @MainActor () async throws -> Void
}

extension WebKitExtensionsE2ESuites {
  /// A dynamic rule change from the copy probe's popup (its Chromium copy): rule 9 blocking `rule`, or matching `regex`;
  /// then until the relay answered a state sent after it (2 minutes at most): whether it did, its refusals, the relay's
  /// lines since.
  @available(macOS 15.4, *)
  @MainActor static func relayChange(_ ctx: E2EContext, _ probe: CopyProbe, rule: String?, label: String, regex: String? = nil) async throws
    -> (answered: Bool, refusals: [String], lines: [String]) {
    let host = probe.host, id = probe.id
    let system = try ctx.unwrap(probe.app.extensions, "the extensions system")
    let lines = host.relayConnects.count, answers = host.relayAnswerHistory[id]?.count ?? 0
    try await ctx.waitUntil("Dew lists the probe", timeout: 30) { system.model.info(id) != nil }
    system.togglePopup(id)
    try await ctx.waitUntil("the probe's popup", timeout: 30) { system.popup?.extensionID == id && system.popup?.handle != nil }
    let popup = try ctx.unwrap(system.popup?.handle, "the popup")
    try await ctx.waitUntil("the popup's chrome", timeout: 30) { (try? await ctx.js(popup, "!!(window.chrome && chrome.declarativeNetRequest)"))?.truthy == true }
    let condition = regex.map { "{ regexFilter: '\($0)', resourceTypes: ['xmlhttprequest'] }" } ?? "{ urlFilter: '\(rule ?? "dew-change")', resourceTypes: ['xmlhttprequest'] }"
    _ = try await ctx.js(popup, """
      (chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: [9], addRules: [{ id: 9, priority: 1, action: { type: 'block' }, condition: \(condition) }] }), true)
      """)
    await ctx.sleep(1)
    if system.popup?.extensionID == id { system.closePopup() }
    let answered = await WebKitExtensionMatrixE2ESuites.poll(300) {
      host.relayConnects.dropFirst(lines).contains { $0.contains(id) && $0.contains("sent a state") } && (host.relayAnswerHistory[id]?.count ?? 0) > answers && !host.compiling.contains(id)
    }
    let reports = (host.relayAnswerHistory[id] ?? []).dropFirst(answers).compactMap { $0["report"] as? [String: Any] }
    let refusals = reports.flatMap { ($0["refusals"] as? [[String: Any]] ?? []).map { "\($0["id"] ?? "-"): \($0["reason"] ?? "-")" } }
    let since = host.relayConnects.dropFirst(lines).filter { $0.contains(id) }.map { $0.replacingOccurrences(of: id, with: "") }
    ctx.log("RELAY-CHANGE|\(label)|answered \(answered)|refusals \(refusals)|relay \(since.suffix(14).joined(separator: "; "))")
    if !answered {
      ctx.log("RELAY-CHANGE|\(label)|before the change: \(host.relayConnects.prefix(lines).filter { $0.contains(id) }.suffix(16).map { $0.replacingOccurrences(of: id, with: "") }.joined(separator: "; "))|starts \(host.relayWakes.filter { $0.contains(id) }.suffix(6))|connected \(host.connectedRelays.contains(id))|loaded \(host.statuses.first { $0.id == id }.map { "\($0.loaded) \($0.problems)" } ?? "no")|compiling \(host.compiling.contains(id)) load \(host.loadCompiling.contains(id))")
    }
    return (answered, refusals, since)
  }

  /// Runs `sql` on the SQLite database at `file` (WebKit's rules store, the extension unloaded): what it printed.
  static func sqlite(_ file: URL, _ sql: String) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    process.arguments = [file.path, sql]
    let out = Pipe()
    process.standardOutput = out
    process.standardError = out
    try process.run()
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw E2EFailure(description: "sqlite3 \(process.terminationStatus): \(text)") }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  @available(macOS 15.4, *)
  @MainActor static func copyProbe(_ ctx: E2EContext, heartbeat: Bool = false) async throws -> CopyProbe {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appending(path: "e2e-copy-probe-\(UUID().uuidString)", directoryHint: .isDirectory)
    try fm.copyItem(at: try ctx.checkoutFile("Tests/Fixtures/extension/dnr-redirect-probe"), to: folder)
    ctx.onCleanup { try? fm.removeItem(at: folder) }
    let manifestURL = folder.appending(path: "manifest.json")
    var manifest = try ctx.unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any], "its manifest")
    manifest["name"] = "Dew rule list copy probe"
    manifest["action"] = ["default_popup": "popup.html"]
    if heartbeat {
      // A content script that marks the page every 500 ms while it runs (whether an open page's content scripts run).
      manifest["content_scripts"] = [["matches": ["<all_urls>"], "js": ["beat.js"], "run_at": "document_start"]]
      try Data("setInterval(() => { document.documentElement.dataset.dewBeat = String(Date.now()); }, 500);".utf8)
        .write(to: folder.appending(path: "beat.js"))
    }
    var resources = (manifest["declarative_net_request"] as? [String: Any])?["rule_resources"] as? [[String: Any]] ?? []
    resources.append(["id": "filler", "enabled": true, "path": "filler.json"])
    manifest["declarative_net_request"] = ["rule_resources": resources]
    try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
    let rulesURL = folder.appending(path: "rules.json")
    var rules = try ctx.unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: rulesURL)) as? [[String: Any]], "its rules")
    rules.append(["id": 50, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "dew-copy-block=1", "resourceTypes": ["xmlhttprequest"]]])
    try JSONSerialization.data(withJSONObject: rules).write(to: rulesURL)
    let filler = (0..<25_000).map { i -> [String: Any] in
      var condition: [String: Any] = ["urlFilter": "||ad\(i).example^*/banner\(i % 97)*", "domainType": "thirdParty"]
      if i % 3 == 0 { condition["initiatorDomains"] = (0..<4).map { "site\((i + $0 * 7919) % 5000).example" } }
      if i % 3 == 1 { condition["excludedInitiatorDomains"] = (0..<4).map { "site\((i + $0 * 104_729) % 5000).example" } }
      return ["id": 1000 + i, "priority": 1, "action": ["type": "block"], "condition": condition]
    }
    try JSONSerialization.data(withJSONObject: filler).write(to: folder.appending(path: "filler.json"))
    try Data("<!doctype html><meta charset=utf-8><p>copy probe</p>".utf8).write(to: folder.appending(path: "popup.html"))
    let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
    let extensions = ctx.engine.extensions
    let id = try await extensions.loadUnpacked(at: folder)
    ctx.onCleanup { try? await extensions.uninstall(id) }
    await extensions.refresh()
    _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "copy-probe-first"])
    let host = try await host(ctx, app)
    try await ctx.waitUntil("the probe in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
    let system = try ctx.unwrap(app.extensions, "the extensions system")
    let settle: @MainActor () async throws -> Void = {
      // Its rules in (its first compile at load: a page blocks), then no apply running and a copy made.
      let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "copy-probe-settle"])
      try await ctx.waitUntil("the probe's rules on a page", timeout: 300, poll: 2) {
        (try? await ctx.js(page, "fetch('/index.html?dew-copy-block=1&t=' + Math.random(), { cache: 'no-store' }).then(() => 'goes', () => 'blocked')"))?.string == "blocked"
      }
      try await ctx.waitUntil("the probe settled, with a copy", timeout: 300, poll: 1) {
        !host.compiling.contains(id) && host.listCopies.copies[id] != nil
      }
    }
    try await settle()
    let compile: @MainActor (Int) async throws -> Void = { n in
      try await ctx.waitUntil("Dew lists the probe", timeout: 15) { system.model.info(id) != nil }
      system.togglePopup(id)
      defer { if system.popup?.extensionID == id { system.closePopup() } }
      try await ctx.waitUntil("the probe's popup", timeout: 15) { system.popup?.extensionID == id && system.popup?.handle != nil }
      let popup = try ctx.unwrap(system.popup?.handle, "the popup")
      try await ctx.waitUntil("the popup's chrome", timeout: 15) { (try? await ctx.js(popup, "!!(window.chrome && chrome.declarativeNetRequest)"))?.truthy == true }
      let readsBefore = host.relayConnects.count
      _ = try await ctx.js(popup, """
        (window.__dewCompile = null, chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: [9], addRules: [{ id: 9, priority: 1, action: { type: 'block' },
          condition: { urlFilter: 'dew-never-\(n)', resourceTypes: ['xmlhttprequest'] } }] })
          .then(() => chrome.declarativeNetRequest.getDynamicRules()).then((r) => { window.__dewCompile = JSON.stringify(r.map((x) => x.condition.urlFilter)); },
                (e) => { window.__dewCompile = 'error: ' + e; }), true)
        """)
      var readBack = ""
      _ = await WebKitExtensionMatrixE2ESuites.poll(15) { readBack = (try? await ctx.js(popup, "window.__dewCompile == null ? '' : String(window.__dewCompile)"))?.string ?? ""; return !readBack.isEmpty }
      ctx.log("COPY-PROBE|change \(n): the Chromium copy's dynamic rules now \(readBack.isEmpty ? "no answer" : readBack)")
      do {
        try await ctx.waitUntil("WebKit compiling the probe's change", timeout: 90, poll: 0.2) { host.compiling.contains(id) }
      } catch {
        let refusals = (host.relayAnswerHistory[id] ?? []).suffix(4).map { "\((($0["report"] as? [String: Any])?["refusals"]) ?? "-")" }
        ctx.log("COPY-PROBE|no compile: relay since the change \(host.relayConnects.dropFirst(readsBefore).filter { $0.contains(id) }.map { $0.replacingOccurrences(of: id, with: "") }.joined(separator: "; "))|before \(host.relayConnects.prefix(readsBefore).filter { $0.contains(id) }.suffix(12).map { $0.replacingOccurrences(of: id, with: "") }.joined(separator: "; "))|refusals \(refusals)|starts \(host.relayWakes.filter { $0.contains(id) }.suffix(5))|connected \(host.connectedRelays.contains(id))|status \(host.statuses.first { $0.id == id }.map { "\($0.loaded)" } ?? "none")")
        throw error
      }
      // A second in: WebKit gives new pages no extension list from about then.
      await ctx.sleep(1.5)
    }
    return CopyProbe(app: app, d: d, w: w, host: host, id: id, compile: compile, settle: settle)
  }
}

/// A probe's navigation delegate: a page's one-time action as its next load starts or commits.
@MainActor
final class NavigationHooks: NSObject, WKNavigationDelegate {
  enum When { case start, commit }
  var once: [ObjectIdentifier: (When, (WKWebView) -> Void)] = [:]
  private func fire(_ when: When, _ view: WKWebView) {
    guard let (wanted, action) = once[ObjectIdentifier(view)], wanted == when else { return }
    once[ObjectIdentifier(view)] = nil
    action(view)
  }
  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { fire(.start, webView) }
  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { fire(.commit, webView) }
}

extension WebKitExtensionsE2ESuites {
  /// `rule` with the same keys and values, its dictionaries (the top and any inside) rebuilt until their keys come in
  /// another order: a dictionary keeps no order, and this makes another one certain rather than left to chance.
  static func reordered(_ rule: [String: Any]) -> [String: Any] {
    func rebuilt(_ dictionary: [String: Any]) -> [String: Any] {
      let values = dictionary.mapValues { value -> Any in (value as? [String: Any]).map(rebuilt) ?? value }
      for capacity in [64, 3, 17, 128, 9, 256, 33] {
        var next: [String: Any] = [:]
        next.reserveCapacity(capacity)
        for key in dictionary.keys.reversed() { next[key] = values[key] }
        if dictionary.count < 2 || Array(next.keys) != Array(dictionary.keys) { return next }
      }
      return values
    }
    return rebuilt(rule)
  }
}

@MainActor enum PagePauseProbe {
  /// Rule-list settings for a page's navigations (as Dew's own delegate would give them).
  final class Policy: NSObject, WKNavigationDelegate {
    var exceptions: Set<String> = []
    var calls = 0
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
      calls += 1
      if navigationAction.targetFrame?.isMainFrame != false { PagePauseProbe.apply(exceptions, to: preferences) }
      decisionHandler(.allow, preferences)
    }
  }
  /// The default settings for a page's loads.
  final class Plain: NSObject, WKNavigationDelegate {}
  /// A page's own load made with every rule list off, or only `only`'s.
  final class Off: NSObject, WKNavigationDelegate {
    var only: String?
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
      if let only {
        PagePauseProbe.apply([only], to: preferences)
      } else {
        _ = preferences.perform(NSSelectorFromString("_setContentBlockersEnabled:"), with: nil)
      }
      decisionHandler(.allow, preferences)
    }
  }
  private static let setEnabled = NSSelectorFromString("_setContentRuleListsEnabled:exceptions:")
  private static let update = NSSelectorFromString("_updateWebpagePreferences:")
  static func apply(_ exceptions: Set<String>, to preferences: WKWebpagePreferences) {
    guard !exceptions.isEmpty, preferences.responds(to: setEnabled) else { return }
    typealias Setter = @convention(c) (AnyObject, Selector, Bool, NSSet) -> Void
    unsafeBitCast(preferences.method(for: setEnabled), to: Setter.self)(preferences, setEnabled, true, NSSet(set: exceptions))
  }
  static func update(_ view: WKWebView, exceptions: Set<String>) {
    let preferences = WKWebpagePreferences()
    guard preferences.responds(to: setEnabled), view.responds(to: update) else { return }
    typealias Setter = @convention(c) (AnyObject, Selector, Bool, NSSet) -> Void
    unsafeBitCast(preferences.method(for: setEnabled), to: Setter.self)(preferences, setEnabled, true, NSSet(set: exceptions))
    _ = view.perform(update, with: preferences)
  }
}

/// The handler probe's messages: where each came from, as WebKit says.
private final class HandlerProbeCatcher: NSObject, WKScriptMessageHandler {
  var seen: [String] = []
  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    let origin = message.frameInfo.securityOrigin
    let body = message.body as? [String: Any] ?? [:]
    seen.append("\(body["from"] ?? "-") (claims \(body["claims"] ?? "-")): WebKit says \(origin.protocol)://\(origin.host)\(origin.port > 0 ? ":\(origin.port)" : ""), main frame \(message.frameInfo.isMainFrame)")
  }
}
