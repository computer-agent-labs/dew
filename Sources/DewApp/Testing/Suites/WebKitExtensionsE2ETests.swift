#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine
import WebKit

/// Chromium's extensions on WebKit pages (`WebKitExtensionHost`, macOS 15.4+) in the real app, against the fixture
/// server: `scripts/run-e2e.sh webkit-extensions` (explicit only). The fixture
/// extension `Tests/Fixtures/extension/webkit-probe` is loaded into Chromium as a person's would be, and WebKit pages
/// (the fixture server's primary origin, on the DRM list for the test: `WebKitRoutingE2ESuites.setUp`) run WebKit's copy:
/// its content script marks the page, its service worker answers through chrome.storage, its blocking rule
/// (declarativeNetRequest) blocks a request, and its toolbar button opens its popup.
final class WebKitExtensionsE2ESuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("webkit-extensions", explicitOnly: true) { s in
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
        ctx.expectEqual(host.context(for: id)?.baseURL.absoluteString, "webkit-extension://\(id)/", "its pages are under its Chrome id")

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
        ctx.expect(context.permissionStatus(for: .storage) != .grantedExplicitly, "unknown: storage isn't granted")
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
        let old = try WebKitExtensionClone.make(from: v1, id: id, version: "1", root: root)
        ctx.expectEqual(try String(contentsOf: v1.appending(path: WebKitExtensionShim.fileName), encoding: .utf8), "theirs",
                        "the extension's file named as the shim is untouched")
        ctx.expectEqual(try String(contentsOf: v1.appending(path: ".dew-clone"), encoding: .utf8), "theirs",
                        "and its file named as the clone's stamp")
        ctx.expectEqual(try String(contentsOf: old.appending(path: WebKitExtensionShim.fileName), encoding: .utf8), WebKitExtensionShim.source,
                        "the clone has the shim")
        let v2 = try extensionFolder("one-2", version: "2")
        let new = try WebKitExtensionClone.make(from: v2, id: id, version: "2", root: root)
        let gone = try WebKitExtensionClone.make(from: try extensionFolder("other", version: "1"), id: other, version: "1", root: root)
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
        let again = try WebKitExtensionClone.make(from: v1, id: id, version: "1", root: root)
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
        while blocked["adsense"].string != "blocked" || blocked["gpt"].string != "blocked", Date().timeIntervalSince(started) < 90 {
          await ctx.sleep(5)
          _ = try await ctx.js(ads, "(window.__wkxOld = true)")
          ads.reload(ignoringCache: true)
          try await ctx.waitUntil("the page loaded again", timeout: 15) { (try? await ctx.js(ads, "window.__wkxOld !== true")).map(\.truthy) == true }
          blocked = try await ctx.waitForJS(ads, "window.__ads", timeout: 30)
          ctx.log("on, \(Int(Date().timeIntervalSince(started))) s: \(blocked.brief())")
        }
        ctx.metric("webkit_extensions.ublock_blocks_after_s", Date().timeIntervalSince(started), unit: "s")
        ctx.expectEqual(blocked["adsense"].string, "blocked", "uBlock Origin Lite blocked AdSense on the WebKit page")
        ctx.expectEqual(blocked["gpt"].string, "blocked", "uBlock Origin Lite blocked Google's ad tag on the WebKit page")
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
        let clone = try WebKitExtensionClone.make(from: source.folder, id: ublock, version: source.version,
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
              let state = (try? await view.evaluateJavaScript("location.search.includes('n=\(n)') && window.__ads ? JSON.stringify(window.__ads) : ''")) as? String ?? ""
              guard !state.isEmpty else { continue }
              last = state
              break
            }
            let ads = (try? JSONSerialization.jsonObject(with: Data(last.utf8))) as? [String: Any] ?? [:]
            if ads["adsense"] as? String == "blocked", ads["gpt"] as? String == "blocked" {
              let seconds = Date().timeIntervalSince(started)
              ctx.log("\(label): blocked \(String(format: "%.2f", seconds)) s after the load (\(load) page loads so far)")
              return seconds
            }
          }
          throw E2EFailure(description: "\(label): never blocked in 90 s (last: \(last))")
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
    return host
  }
}
