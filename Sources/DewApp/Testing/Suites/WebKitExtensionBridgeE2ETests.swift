#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine
import WebKit

/// One extension, Chromium's, on WebKit pages (the C series; engine patch 0077, `WebKitExtensionBridge`): a WebKit page's
/// content scripts run from WebKit's clone with Dew's shim, and everything else is the extension's Chromium copy.
/// `webkit-extension-bridge` (explicit only; needs an engine with patch 0077: `submit --engine ID`).
final class WebKitExtensionBridgeE2ESuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("webkit-extension-bridge", explicitOnly: true) { s in
      s.summary = "One extension, Chromium's, on WebKit pages: the page side in WebKit (Dew's shim), the rest Chromium's (patch 0077)"
      let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]

      s.test("a WebKit page's content script is the extension's Chromium copy's: messages, ports, storage both ways with onChanged, its worker's tabs.sendMessage, scripting, insertCSS and captures, a stand-in at the page's address, and another site's frame as its own frame",
             timeout: 180, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "bridge"])
        ctx.expectEqual(page.pageEngine, .webkit, "a listed page: WebKit")
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        let webkit = try ctx.unwrap(page as? WebKitBrowserHandle, "the WebKit page")
        // The page that ran first may predate the probe: a fresh document runs its content script with the shim first.
        // The old document is marked, so the wait is for the new one's content script.
        _ = try await ctx.js(page, "(window.__bppOld = true, true)")
        page.reload(ignoringCache: false)
        try await ctx.waitForJS(page, "!window.__bppOld && document.readyState !== 'loading' && document.documentElement.dataset.bppProbe === '\"top\"'",
                                timeout: 15)
        let shimmed = try await webkit.webView.callAsyncJavaScript("return typeof globalThis.__dewBridge", arguments: [:], in: nil,
                                                                  contentWorld: WebKitExtensionBridge.world(id)) as? String
        ctx.expectEqual(shimmed, "object", "Dew's shim is in the extension's content-script world")
        let manifest = host.context(for: id)?.webExtension.manifest ?? [:]
        ctx.expect(manifest["background"] == nil, "WebKit's copy has no background (Chromium's runs it)", "\(manifest.keys.sorted())")

        @MainActor func ask(_ op: String, _ value: String = "undefined", key: String, timeout: TimeInterval = 15) async throws -> JSONValue {
          try await Self.ask(ctx, page, op, value, key: key, timeout: timeout)
        }
        _ = try await ask("listen", key: "bppListening")

        // A message: Chromium's worker answers, with the stand-in at the page's address as the sender's tab.
        let started = Date()
        let pong = try await ask("ping", "7", key: "bppPong")
        ctx.metric("bridge.first_message_ms", Date().timeIntervalSince(started) * 1000)
        ctx.log("pong: \(pong.brief())")
        ctx.expectEqual(pong["engine"].string, "chromium", "Chromium's worker answered")
        ctx.expectEqual(pong["pong"].double, 7, "with the message's value")
        let address = try ctx.unwrap(webkit.webView.url?.absoluteString, "the page's address")
        ctx.expectEqual(pong["tabUrl"].string, address, "its sender's tab is the stand-in at the page's address")
        ctx.expectEqual(pong["frameId"].double, 0, "and the top frame")

        // Storage: Chromium's, both ways, and its changes told to the page.
        ctx.expectEqual(try await ask("set", "'from-webkit'", key: "bppSet").string, "from-webkit", "a WebKit content script writes storage")
        let read = try await ask("ping", "8", key: "bppPong")
        ctx.expectEqual(read["k"].string, "from-webkit", "Chromium's worker reads what the WebKit page wrote")
        _ = try await ctx.js(page, "(delete document.documentElement.dataset.bppChanged, true)")
        _ = try await ask("bgSet", "'from-worker'", key: "bpp_bgSet")
        let changed = try await ctx.waitForJS(page, "document.documentElement.dataset.bppChanged || ''", timeout: 10).string
        ctx.expectEqual(changed, "\"local:from-worker\"", "storage.onChanged from Chromium's worker reached the page")
        ctx.expectEqual(try await ask("get", key: "bppGet").string, "from-worker", "and the page reads it")

        // A port, both ways.
        let echoed = try await ask("port", "'there'", key: "bppPort")
        ctx.expectEqual(echoed["echo"]["hi"].string, "there", "a port's message came back from Chromium's worker")
        ctx.expectEqual(echoed["name"].string, "echo", "with its name")

        // The worker's tabs.sendMessage to the stand-in reaches the page, whose answer reaches the worker.
        let pushed = try await ask("push", "'hello'", key: "bpp_push")
        ctx.expectEqual(try await ctx.js(page, "document.documentElement.dataset.bppBg || ''").string, "\"hello\"", "tabs.sendMessage reached the page")
        ctx.expectEqual(pushed["answer"]["got"].string, "hello", "and its answer reached the worker")

        // scripting.executeScript and insertCSS on the stand-in run on the page; captureVisibleTab is the page's picture.
        let exec = try await ask("exec", key: "bpp_exec")
        ctx.log("exec: \(exec.brief())")
        ctx.expectEqual(exec["results"][0]["result"].string, "A light page", "executeScript ran on the WebKit page (its title)")
        let css = try await ask("css", key: "bpp_css")
        ctx.expect(css["ok"].truthy, "insertCSS done", css.brief())
        try await ctx.waitUntil("the style applies", timeout: 5) {
          (try? await ctx.js(page, "getComputedStyle(document.body).outlineColor"))?.string == "rgb(1, 2, 3)"
        }
        let capture = try await ask("capture", key: "bpp_capture", timeout: 20)
        ctx.expectEqual(capture["prefix"].string, "data:image/png;base64,", "captureVisibleTab gave the page's picture")
        ctx.expect((capture["length"].double ?? 0) > 1000, "a real picture", capture.brief())

        // One stand-in, at the page's address, among Chromium's tabs.
        let tabs = try await ask("tabs", key: "bpp_tabs")
        let urls = tabs["urls"].array?.compactMap(\.string) ?? []
        ctx.expectEqual(urls.filter { $0 == address }.count, 1, "the page's stand-in is one tab at its address")

        // The toolbar over the WebKit page is the Chromium copy's, on the stand-in: the page's badge, and a click's popup
        // with the stand-in as its current tab, whose script runs on the page.
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        let workspace = try ctx.unwrap(system.currentWorkspaceID, "the workspace")
        try await ctx.waitUntil("Dew lists the probe", timeout: 10) { system.model.info(id) != nil }
        let badge = try await ask("badge", "'7'", key: "bpp_badge")
        ctx.expect(badge["ok"].truthy, "setBadgeText for the stand-in", badge.brief())
        try await ctx.waitUntil("the page's badge is the stand-in's", timeout: 10) {
          system.actionAppearance(id, in: workspace)?.badgeText == "7"
        }
        system.togglePopup(id)
        ctx.onCleanup { if system.popup?.extensionID == id { system.closePopup() } }
        try await ctx.waitUntil("Chromium's popup shows over the WebKit page", timeout: 15) {
          system.popup?.extensionID == id && system.popup?.handle != nil
        }
        let popup = try ctx.unwrap(system.popup?.handle, "the popup")
        let raw = try await ctx.waitForJS(popup, "document.documentElement.dataset.bppPopup || ''", timeout: 15).string ?? ""
        let popped = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))).map { JSONValue(any: $0) } ?? .null
        ctx.log("popup: \(popped.brief())")
        ctx.expectEqual(popped["url"].string, address, "the popup's current tab is the stand-in at the page's address")
        ctx.expectEqual(popped["title"].string, "A light page", "and its executeScript ran on the WebKit page")
        _ = ctx.capture(w, "webkit-extension-bridge/popup")
        system.closePopup()

        // Another site's frame in a WebKit page, with a second extension's content scripts in each frame too: its own
        // frame to the extension, whose one message at document_start (no retry, as an extension's) reaches the worker.
        let second = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-second-probe"))
        ctx.onCleanup { try? await extensions.uninstall(second) }
        await extensions.refresh()
        try await ctx.waitUntil("the second probe in WebKit", timeout: 15) { host.statuses.first { $0.id == second }?.loaded == true }
        let (_, framed) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/framed.html", query: ["n": "bridge-framed"])
        try await ctx.waitForJS(framed, "window.__ready === true", timeout: 15)
        var frame: JSONValue = .null
        do {
          try await ctx.waitUntil("the frame's message reached Chromium's worker", timeout: 20) {
            _ = try? await ctx.js(framed, "(delete document.documentElement.dataset.bpp_lastFrame, window.postMessage({bpp: 'lastFrame'}, '*'), true)")
            try? await Task.sleep(for: .milliseconds(400))
            let raw = (try? await ctx.js(framed, "document.documentElement.dataset.bpp_lastFrame || ''"))?.string ?? ""
            frame = (try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed)).map { JSONValue(any: $0) } ?? .null
            return (frame["url"].string ?? "").contains("framed=1")
          }
        } catch {
          let failed = try? await ctx.js(framed, "document.documentElement.dataset.bppFrameError || 'none'")
          ctx.log("the frame's message: \(failed?.string ?? "?"); bridge: \((framed as? WebKitBrowserHandle).map { WebKitExtensionBridge.shared.debugState(for: $0) } ?? "-")")
          throw error
        }
        ctx.log("frame: \(frame.brief())")
        ctx.expect((frame["frameId"].double ?? 0) > 0, "the frame has a frame id of its own", frame.brief())
        ctx.expect((frame["url"].string ?? "").hasPrefix("http://localhost:"), "with its own address", frame.brief())
        ctx.expectEqual(try await ctx.js(framed, "document.documentElement.dataset.bppFrameError || 'none'").string, "none",
                        "the frame's one message didn't fail")

        // tabs.sendMessage to every frame: the frame has no listener, the top answers late; the channel stays for the top's
        // answer (Chrome keeps it until every frame is done, and the first answer wins).
        _ = try await Self.ask(ctx, framed, "listen", key: "bppListening")
        let late = try await Self.ask(ctx, framed, "pushAll", "'all'", key: "bpp_pushAll")
        ctx.log("to every frame: \(late.brief())")
        ctx.expectEqual(late["answer"]["late"].string, "all", "the top's late answer reached the worker")
        // tabs.connect to every frame: the frame leaves inside its onConnect, the top later; the worker's port ends then.
        let ended = try await Self.ask(ctx, framed, "connectAll", "true", key: "bpp_connectAll")
        ctx.log("a port to every frame: \(ended.brief())")
        ctx.expect(ended["disconnected"].bool == true, "the worker's port ended once the last frame left", ended.brief())

        // executeScript in all frames: once in each WebKit frame, though two extensions' content scripts name each.
        var runs: JSONValue = .null
        for attempt in 0..<20 {
          runs = try await Self.ask(ctx, framed, "execAll", "'r\(attempt)'", key: "bpp_execAll")
          if (runs["results"].array?.count ?? 0) >= 2 { break }
          await ctx.sleep(0.5)
        }
        ctx.log("executeScript in all frames: \(runs.brief())")
        let results = runs["results"].array ?? []
        ctx.expectEqual(results.count, 2, "one result per frame (the top and the other site's frame)")
        ctx.expect(results.allSatisfy { $0["result"].double == 1 }, "each frame ran it once", runs.brief())
        ctx.expectEqual(Set(results.compactMap { $0["frameId"].double }).count, results.count, "with frame ids of their own")
        _ = ctx.capture(w, "webkit-extension-bridge/page")
      }

      s.test("the current tab an extension's worker asks for is a WebKit page's stand-in while that page is in front (tabs.query active in the current window and in the last-focused one, windows.getLastFocused's active tab), the Chromium page's own when that one is, a WebKit page loaded ahead behind it, or given a stand-in as the extension comes on, leaving it so, and the stand-in again on switching back, after another window had the focus, and after a workspace switch turned it off and on",
             timeout: 300, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let (webTab, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "current-tab"])
        ctx.expectEqual(page.pageEngine, .webkit, "a listed page: WebKit")
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        let webkit = try ctx.unwrap(page as? WebKitBrowserHandle, "the WebKit page")
        // The page that ran first may predate the probe: a fresh document runs its content script with the shim first. The
        // old document is marked, so the wait is for the new one's content script.
        _ = try await ctx.js(page, "(window.__bppOld = true, true)")
        page.reload(ignoringCache: false)
        try await ctx.waitForJS(page, "!window.__bppOld && document.readyState !== 'loading' && document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 15)
        let address = try ctx.unwrap(webkit.webView.url?.absoluteString, "the page's address")
        let standInTab = try ctx.unwrap((try await Self.ask(ctx, page, "ping", "1", key: "bppPong"))["tabId"].double, "the stand-in's tab id")
        /// The three answers, each as (tab id, address).
        @MainActor func current(_ when: String) async throws -> [(Double?, String?)] {
          var answer = JSONValue.null
          try await ctx.waitUntil("the worker's current tab (\(when))", timeout: 10) {
            answer = (try? await Self.ask(ctx, page, "activeTabs", key: "bpp_activeTabs")) ?? .null
            return answer["current"]["id"].double != nil
          }
          ctx.log("CURRENT-TAB|\(when)|\(answer.brief())")
          return ["current", "lastFocused", "window"].map { (answer[$0]["id"].double, answer[$0]["url"].string) }
        }
        @MainActor func expectStandIn(_ when: String) async throws {
          for (kind, (tab, url)) in zip(["tabs.query current window", "tabs.query last-focused window", "windows.getLastFocused"], try await current(when)) {
            ctx.expect(tab == standInTab && url == address, "\(when): \(kind) gives the WebKit page's stand-in, at its address", "\(tab.map { "\($0)" } ?? "-") \(url ?? "-")")
          }
        }
        try await expectStandIn("the WebKit page in front")
        // A Chromium page in front: its own tab.
        let (chromiumTab, chromium) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "current-tab-c"], alt: true)
        ctx.expectEqual(chromium.pageEngine, .chromium, "the other site's page is a Chromium page")
        let chromiumAddress = chromium.state.url?.absoluteString
        await ctx.sleep(1)
        for (kind, (tab, url)) in zip(["tabs.query current window", "tabs.query last-focused window", "windows.getLastFocused"], try await current("the Chromium page in front")) {
          ctx.expect(tab != standInTab && url == chromiumAddress, "the Chromium page in front: \(kind) gives that page's tab", "\(tab.map { "\($0)" } ?? "-") \(url ?? "-")")
        }
        // A WebKit page loaded ahead behind it (not shown): its stand-in, made now, leaves the Chromium page current. Asked
        // through the Chromium page's own content script.
        var ahead = try ctx.unwrap(URLComponents(string: address), "the WebKit page's address")
        ahead.queryItems = [URLQueryItem(name: "n", value: "current-tab-ahead")]
        let workspace = try ctx.unwrap(app.currentWorkspace, "the Chromium page's workspace")
        let aheadTab = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.unwrap(ahead.url, "its address"), switchToTab: false), "a page loaded ahead")
        ctx.onCleanup { app.closeTab(aheadTab.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false) }
        let aheadPage = try ctx.unwrap(app.runtime.ensureBrowser(for: aheadTab, startsHidden: true, stampsAccess: false) as? WebKitBrowserHandle, "the page loaded ahead, in WebKit")
        try await ctx.waitUntil("its stand-in ready", timeout: 20) { WebKitExtensionBridge.shared.isStandInReady(for: aheadPage) }
        ctx.expect(aheadPage.webView.window == nil, "the page loaded ahead isn't shown", "")
        await ctx.sleep(1)
        var behind = JSONValue.null
        try await ctx.waitUntil("the worker's current tab (a WebKit page loaded ahead)", timeout: 10) {
          behind = (try? await Self.ask(ctx, chromium, "activeTabs", key: "bpp_activeTabs")) ?? .null
          return behind["current"]["id"].double != nil
        }
        ctx.log("CURRENT-TAB|a WebKit page loaded ahead behind the Chromium page|\(behind.brief())")
        for (kind, key) in zip(["tabs.query current window", "tabs.query last-focused window", "windows.getLastFocused"], ["current", "lastFocused", "window"]) {
          ctx.expect(behind[key]["url"].string == chromiumAddress, "a WebKit page loaded ahead: \(kind) still gives the Chromium page in front", "\(behind[key]["id"].double.map { "\($0)" } ?? "-") \(behind[key]["url"].string ?? "-")")
        }
        // The extension turned on while a WebKit page with no stand-in yet is open behind the Chromium page: `serve` makes
        // one for it then, and the Chromium page stays current. (A page's stand-in outlives an extension turned off, so
        // the page is opened while it's off.)
        // Off and on as Dew's extension menus do it: its place in the model (off; then on in every workspace), then Chrome's
        // enabled state made to match.
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        try await ctx.waitUntil("Dew lists the probe", timeout: 10) { system.model.info(id) != nil }
        // Every other extension WebKit runs goes off too (a page with any extension has a stand-in), and comes back after.
        let others = host.statuses.map(\.id).filter { $0 != id }
        for other in [id] + others { system.model.move(other, to: .disabled, from: app.currentWorkspaceID) }
        await system.model.syncChromeEnabledState(for: app.currentWorkspaceID)
        // On again for the rows after this one, should a step before the row's own turning on fail.
        ctx.onCleanup {
          for other in others { system.model.move(other, to: .global, from: app.currentWorkspaceID) }
          await system.model.syncChromeEnabledState(for: app.currentWorkspaceID)
        }
        try await ctx.waitUntil("no extension in WebKit", timeout: 60) { host.statuses.isEmpty }
        ahead.queryItems = [URLQueryItem(name: "n", value: "current-tab-on")]
        let offTab = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.unwrap(ahead.url, "its address"), switchToTab: false), "a page opened while it's off")
        ctx.onCleanup { app.closeTab(offTab.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false) }
        let offPage = try ctx.unwrap(app.runtime.ensureBrowser(for: offTab, startsHidden: true, stampsAccess: false) as? WebKitBrowserHandle, "that page, in WebKit")
        try await ctx.waitUntil("that page loaded", timeout: 20) { offPage.webView.url != nil && !offPage.webView.isLoading }
        await ctx.sleep(1)
        ctx.expect(WebKitExtensionBridge.shared.standIn(for: offPage) == nil, "a page opened while no extension is on has no stand-in", "")
        system.model.move(id, to: .global, from: app.currentWorkspaceID)
        await system.model.syncChromeEnabledState(for: app.currentWorkspaceID)
        try await ctx.waitUntil("the probe back in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitUntil("the page's stand-in ready, made as the extension came on", timeout: 20) { WebKitExtensionBridge.shared.isStandInReady(for: offPage) }
        ctx.expect(offPage.webView.window == nil, "that page isn't shown", "")
        // The Chromium page's content script ended with the extension: a fresh document runs it again.
        _ = try await ctx.js(chromium, "(window.__bppOld = true, true)")
        chromium.reload(ignoringCache: false)
        try await ctx.waitForJS(chromium, "!window.__bppOld && document.readyState !== 'loading' && document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 15)
        await ctx.sleep(1)
        var turnedOn = JSONValue.null
        try await ctx.waitUntil("the worker's current tab (the extension turned on)", timeout: 10) {
          turnedOn = (try? await Self.ask(ctx, chromium, "activeTabs", key: "bpp_activeTabs")) ?? .null
          return turnedOn["current"]["id"].double != nil
        }
        ctx.log("CURRENT-TAB|the extension turned on with a WebKit page open behind the Chromium page|\(turnedOn.brief())")
        for (kind, key) in zip(["tabs.query current window", "tabs.query last-focused window", "windows.getLastFocused"], ["current", "lastFocused", "window"]) {
          ctx.expect(turnedOn[key]["url"].string == chromiumAddress, "the extension turned on: \(kind) still gives the Chromium page in front", "\(turnedOn[key]["id"].double.map { "\($0)" } ?? "-") \(turnedOn[key]["url"].string ?? "-")")
        }
        for other in others { system.model.move(other, to: .global, from: app.currentWorkspaceID) }
        await system.model.syncChromeEnabledState(for: app.currentWorkspaceID)
        try await ctx.waitUntil("the other extensions back in WebKit", timeout: 60) { others.allSatisfy { other in host.statuses.contains { $0.id == other && $0.loaded } } }
        // Back to the WebKit page.
        app.goToTab(webTab.id)
        try await ctx.waitUntil("the WebKit page in front again", timeout: 10) { app.runtime.browser(for: webTab) === page && webkit.webView.window != nil }
        // Its content script ended with the extension turned off: a fresh document runs it again.
        _ = try await ctx.js(page, "(window.__bppOld = true, true)")
        page.reload(ignoringCache: false)
        try await ctx.waitForJS(page, "!window.__bppOld && document.readyState !== 'loading' && document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 15)
        await ctx.sleep(1)
        // Whether the page's content script reaches the worker again after the extension was off and on.
        _ = try? await ctx.js(page, "(delete document.documentElement.dataset.bppPong, delete document.documentElement.dataset.bppError, window.postMessage({bpp: 'ping', v: 1, n: 1}, '*'), true)")
        let pinged = await WebKitExtensionMatrixE2ESuites.poll(8) { ((try? await ctx.js(page, "document.documentElement.dataset.bppPong || ''"))?.string ?? "").isEmpty == false }
        ctx.expect(pinged, "after the extension was off and on, the reloaded WebKit page's message reaches its worker", "")
        try await expectStandIn("back on the WebKit page")
        // Another window has the focus, then this one again.
        let windows = try ctx.unwrap(app.services.windows, "windows")
        let second = try ctx.unwrap(windows.openNewWindow(presentsSearch: false), "a second browser window")
        ctx.onCleanup { second.window?.close() }
        let w2 = try ctx.unwrap(second.window, "the second window")
        try await ctx.env.ensureForeground(w2)
        await ctx.sleep(1)
        try await ctx.env.ensureForeground(w)
        await ctx.sleep(1)
        try await expectStandIn("its window in front again")
        // On in the WebKit page's workspace only: a switch to the Chromium page's workspace turns it off, the switch back on
        // again (Chrome's enabled state follows the workspace), and the page left open there still reaches its worker.
        let home = try ctx.unwrap(webTab.workspace?.id, "the WebKit page's workspace")
        system.model.move(id, to: .workspace(home), from: home)
        await system.model.syncChromeEnabledState(for: app.currentWorkspaceID)
        app.goToTab(chromiumTab.id)
        try await ctx.waitUntil("the probe off in WebKit in the other workspace", timeout: 60) { host.statuses.first { $0.id == id } == nil }
        app.goToTab(webTab.id)
        try await ctx.waitUntil("the probe back in WebKit in its workspace", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitUntil("the WebKit page in front again", timeout: 10) { app.runtime.browser(for: webTab) === page && webkit.webView.window != nil }
        await ctx.sleep(1)
        let pong = try await Self.ask(ctx, page, "ping", "2", key: "bppPong")
        ctx.log("CURRENT-TAB|after a workspace switch and back, the open WebKit page's ping|\(pong.brief())")
        ctx.expectEqual(pong["tabId"].double, standInTab, "after a workspace switch and back: the open WebKit page's message reaches its worker, from its stand-in")
        // Its next document there too (where a served document kept from before the switch would hold its calls).
        _ = try await ctx.js(page, "(window.__bppOld = true, true)")
        page.reload(ignoringCache: false)
        try await ctx.waitForJS(page, "!window.__bppOld && document.readyState !== 'loading' && document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 15)
        let reloaded = try await Self.ask(ctx, page, "ping", "3", key: "bppPong")
        ctx.expectEqual(reloaded["tabId"].double, standInTab, "after a workspace switch and back, then a reload: the page's message reaches its worker, from its stand-in")
        try await expectStandIn("after a workspace switch and back")
        system.model.move(id, to: .global, from: home)
        await system.model.syncChromeEnabledState(for: app.currentWorkspaceID)
      }

      s.test("a script an extension with no content scripts injects on a click talks to its Chromium worker from the WebKit page",
             timeout: 120, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-inject-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "inject"])
        ctx.expectEqual(page.pageEngine, .webkit, "a listed page: WebKit")
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitForJS(page, "window.__ready === true", timeout: 15)
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        try await ctx.waitUntil("Dew lists the probe", timeout: 10) { system.model.info(id) != nil }
        // Its click (no popup): Chromium's onClicked, its executeScript on the stand-in, run on the WebKit page.
        system.togglePopup(id)
        let answer = try await ctx.waitForJS(page, "document.documentElement.dataset.bipAnswer || ''", timeout: 20).string ?? ""
        ctx.log("injected script's answer: \(answer)")
        ctx.expectEqual(answer, #"{"ok":true}"#, "the injected script's message reached Chromium's worker and its answer came back")
      }

      s.test("tab calls on a WebKit page's stand-in act on the page: navigate, back, reload, front, mute, duplicate, a refused discard, and remove; the tab is complete, and follows the page's History API address for tabs.get and a script",
             timeout: 180, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        let (tab, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "tab-a"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        let webkit = try ctx.unwrap(page as? WebKitBrowserHandle, "the WebKit page")
        /// The page's document at `n` (its own `location`: WebKit's `url` shows a new address as its load starts, before the
        /// document commits) with the probe's script running; `new`: a document other than the one marked gone (a reload,
        /// at the same address; a page back from the back-forward cache keeps its window, mark and all).
        @MainActor func fresh(_ n: String = "tab-a", new: Bool = false) async throws {
          try await ctx.waitForJS(page, "\(new ? "!window.__bppGone && " : "")location.search.includes('n=\(n)') "
                                    + "&& document.readyState !== 'loading' && document.documentElement.dataset.bppProbe === '\"top\"'",
                                  timeout: 15)
        }
        @MainActor func leaving() async throws { _ = try await ctx.js(page, "(window.__bppGone = true, true)") }
        _ = try await ctx.js(page, "(window.__bppOld = true, true)")
        page.reload(ignoringCache: false)
        try await ctx.waitForJS(page, "!window.__bppOld", timeout: 15)
        try await fresh()
        @MainActor func call(_ call: String, url: URL? = nil) async throws {
          let target = url.map { ", url: '\($0.absoluteString)'" } ?? ""
          _ = try await ctx.js(page, "(delete document.documentElement.dataset.bpp_tabCall, window.postMessage({bpp: 'tabCall', v: {call: '\(call)'\(target)}}, '*'), true)")
        }
        @MainActor func answer() async throws -> JSONValue {
          let raw = try await ctx.waitForJS(page, "document.documentElement.dataset.bpp_tabCall || ''", timeout: 15).string ?? ""
          return (try? JSONSerialization.jsonObject(with: Data(raw.utf8))).map { JSONValue(any: $0) } ?? .null
        }

        // The calls the extension's worker got (its storage, read through the page's stand-in).
        @MainActor func storedCalls() async -> String {
          guard let browser = WebKitExtensionBridge.shared.standIn(for: webkit)?.id.rawValue else { return "no stand-in" }
          return await withCheckedContinuation { c in
            let started = DewExtensionBridge.storage(inBrowser: browser, extension: id, area: "local", operation: "get",
                                                    argumentsJSON: #""calls""#, fromContentScript: false) { _, json in c.resume(returning: json) }
            if !started { c.resume(returning: "not started") }
          }
        }
        // The WebKit page's address and loading as they change (a failure's log).
        let started = Date()
        var timeline: [String] = []
        let view = webkit.webView
        let watch = [
          view.observe(\.url, options: [.new]) { _, change in
            let query = (change.newValue ?? nil)?.query ?? "-"
            MainActor.assumeIsolated { timeline.append(String(format: "%.0f url %@", Date().timeIntervalSince(started) * 1000, query)) }
          },
          view.observe(\.isLoading, options: [.new]) { _, change in
            let loading = change.newValue == true
            MainActor.assumeIsolated { timeline.append(String(format: "%.0f loading %@", Date().timeIntervalSince(started) * 1000, loading ? "yes" : "no")) }
          },
        ]
        ctx.onCleanup { _ = watch }
        // tabs.update's url: the WebKit page goes there (its stand-in follows).
        let b = f.url("/extension-matrix/light.html", ["n": "tab-b"])
        try await call("navigate", url: b)
        try await ctx.waitUntil("the WebKit page went to the address", timeout: 15) { webkit.webView.url?.absoluteString == b.absoluteString }
        ctx.expectEqual(page.pageEngine, .webkit, "still a WebKit page")
        try await ctx.waitUntil("its stand-in followed", timeout: 15) {
          WebKitExtensionBridge.shared.standIn(for: webkit)?.state.url?.absoluteString == b.absoluteString
        }
        try await fresh("tab-b")
        ctx.log("after navigate: \(webkit.webView.backForwardList.backList.count) back; bridge: \(WebKitExtensionBridge.shared.debugState(for: webkit))")
        let afterNavigate = timeline.count
        // goBack: the WebKit page's history.
        try await call("back")
        do {
          try await ctx.waitUntil("the WebKit page went back", timeout: 15) { webkit.webView.url?.absoluteString.contains("n=tab-a") == true }
        } catch {
          let said = try? await ctx.js(page, "document.documentElement.dataset.bpp_tabCall || document.documentElement.dataset.bppError || 'nothing'")
          ctx.log("timeline: \(timeline.joined(separator: ", "))")
          let workerCalls = await storedCalls()
          ctx.log("counts: copies \((try? await ctx.js(page, "document.documentElement.dataset.bppCopies || '0'"))?.string ?? "?"), "
                  + "sent \((try? await ctx.js(page, "document.documentElement.dataset.bppSent || '0'"))?.string ?? "?"); worker's calls \(workerCalls)")
          ctx.log("back: the page's answer \(said?.string ?? "?"); at \(webkit.webView.url?.absoluteString ?? "-"); "
                  + "\(webkit.webView.backForwardList.backList.count) back; bridge: \(WebKitExtensionBridge.shared.debugState(for: webkit))")
          throw error
        }
        try await fresh()
        ctx.log("timeline to back: \(timeline.joined(separator: ", ")) (navigate's ended at \(afterNavigate))")
        let workerCalls = await storedCalls()
        ctx.log("counts: copies \((try? await ctx.js(page, "document.documentElement.dataset.bppCopies || '0'"))?.string ?? "?"); "
                + "worker's calls \(workerCalls); bridge: \(WebKitExtensionBridge.shared.debugState(for: webkit))")
        // reload.
        _ = try await ctx.js(page, "(window.__bppMark = true, true)")
        try await leaving()
        try await call("reload")
        do {
          try await ctx.waitForJS(page, "!window.__bppMark", timeout: 15)
        } catch {
          let said = try? await ctx.js(page, "document.documentElement.dataset.bpp_tabCall || document.documentElement.dataset.bppError || 'nothing'")
          ctx.log("reload: the page's answer \(said?.string ?? "?"); at \(webkit.webView.url?.absoluteString ?? "-")")
          throw error
        }
        try await fresh(new: true)
        // tabs.update({active}): the WebKit page comes in front of another.
        let (other, _) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "tab-other"])
        try await ctx.waitUntil("the other page in front", timeout: 10) { app.displayedPrimaryTab?.id == other.id }
        try await call("front")
        try await ctx.waitUntil("the WebKit page came in front", timeout: 10) { app.displayedPrimaryTab?.id == tab.id }
        let fronted = try await answer()
        ctx.expect(fronted["ok"].truthy && fronted["id"].double == fronted["of"].double, "tabs.update answered with the tab", fronted.brief())
        // tabs.update({muted}): the WebKit page muted, then unmuted (Dew's own mute: its sound button follows).
        try await call("mute")
        try await ctx.waitUntil("the WebKit page muted", timeout: 10) { page.state.isMuted }
        _ = try await answer()
        try await call("unmute")
        try await ctx.waitUntil("the WebKit page unmuted", timeout: 10) { !page.state.isMuted }
        _ = try await answer()
        // Muted in Dew (its sound button): the stand-in follows, so the extension's mutedInfo agrees; then unmuted.
        for muted in [true, false] {
          app.setAudioMuted(tab.id, muted: muted)
          var got: JSONValue = .null
          do {
            try await ctx.waitUntil("the extension's mutedInfo says \(muted ? "muted" : "not muted")", timeout: 10, poll: 0.3) {
              try await call("get")
              got = try await answer()
              return got["muted"].bool == muted
            }
          } catch {
            ctx.log("tabs.get after Dew's \(muted ? "mute" : "unmute"): \(got.brief())")
            throw error
          }
        }
        // To extensions the tab is complete once its page is (the stand-in's load ends with its placeholder's), and after
        // the page changes its address by the History API, the tab has the new address and a script an extension sends
        // runs on it (an injection checked against an address the stand-in didn't follow is refused as moved on).
        var seen: JSONValue = .null
        do {
          try await ctx.waitUntil("the tab is complete to the extension", timeout: 15, poll: 0.3) {
            try await call("get")
            seen = try await answer()
            return seen["status"].string == "complete"
          }
          _ = try await ctx.js(page, "(history.pushState(null, '', location.pathname + location.search + '&spa=1'), true)")
          try await ctx.waitUntil("the tab's address follows pushState", timeout: 15, poll: 0.3) {
            try await call("get")
            seen = try await answer()
            return seen["url"].string?.contains("spa=1") == true && seen["status"].string == "complete"
          }
          try await call("script")
          seen = try await answer()
          ctx.expect(seen["ok"].truthy && seen["url"].string?.contains("spa=1") == true, "a script runs on the page's new address", seen.brief())
        } catch {
          ctx.log("tabs.get / executeScript around pushState: \(seen.brief()); bridge: \(WebKitExtensionBridge.shared.debugState(for: webkit))")
          throw error
        }
        // tabs.duplicate: Dew's Duplicate; the new tab is the copy's stand-in.
        let pagesAt = { app.currentWorkspace?.tabs.filter { $0.url?.absoluteString.contains("n=tab-a") == true }.count ?? 0 }
        let before = pagesAt()
        try await call("duplicate")
        let made = try await answer()
        ctx.log("duplicate: \(made.brief())")
        ctx.expect(made["ok"].truthy && (made["id"].double ?? 0) > 0 && made["id"].double != made["of"].double, "a new tab", made.brief())
        try await ctx.waitUntil("a copy of the page", timeout: 10) { pagesAt() > before }
        // tabs.discard: refused (a stand-in's page is Dew's).
        try await call("discard")
        let discarded = try await answer()
        ctx.expect((discarded["error"].string ?? "").contains("Cannot discard"), "discard refused", discarded.brief())
        // tabs.remove: the WebKit page closes.
        try await call("remove")
        try await ctx.waitUntil("the WebKit page closed", timeout: 15) { app.runtime.tab(for: page) == nil }
        _ = ctx.capture(w, "webkit-extension-bridge/tab-calls")
      }

      s.test("a page runs only its profile's extensions: no stand-in without one, storage changes only from its profile (a separate profile's apart, a private page's from its parent), a click on a private page's button runs the extension there, and an account's close ends its stand-ins",
             timeout: 180, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let bridge = WebKitExtensionBridge.shared
        let (_, shared) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "profiles-shared"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        let engine = try ctx.unwrap(app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
        _ = try await ctx.js(shared, "(window.__bppOld = true, true)")
        shared.reload(ignoringCache: false)
        try await ctx.waitForJS(shared, "!window.__bppOld && document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 15)
        // The incognito allowance is set here (an unpacked probe can't be allowed in Chromium): Chromium's change notes
        // wait until the end.
        engine.holdsExtensionChanges = true
        ctx.onCleanup {
          engine.holdsExtensionChanges = false
          await engine.syncExtensions()
        }
        let probe = E2EBrowserProbe(name: "profiles")
        @MainActor func page(_ profile: ProfileKind, _ n: String) async throws -> WebKitBrowserHandle {
          let page = try ctx.unwrap(engine.createBrowser(BrowserConfig(initialURL: nil, profile: profile, engine: .webkit)) as? WebKitBrowserHandle,
                                    "a WebKit page")
          page.delegate = probe
          ctx.onCleanup { page.close(force: true) }
          page.load(try ctx.fixture("/extension-matrix/light.html", ["n": n]))
          try await ctx.waitForJS(page, "document.readyState === 'complete'", timeout: 15)
          return page
        }

        // A private page runs none (not allowed in incognito): no stand-in, no content script.
        let tag = "e2e-bridge-" + UUID().uuidString.prefix(8).lowercased()
        let hidden = try await page(.incognito(id: tag, parent: nil), "profiles-private")
        ctx.expect(bridge.standIn(for: hidden) == nil, "a private page running no extension has no stand-in")
        ctx.expectEqual(try await ctx.js(hidden, "document.documentElement.dataset.bppProbe || 'none'").string, "none", "nor its content script")
        // A click on the probe's button over it: a stand-in for the click; once WebKit's copy may run there (allowed in
        // incognito), the page loads again and runs it.
        let target = await bridge.clickTarget(for: hidden, extension: id)
        ctx.expect(target != nil && bridge.standIn(for: hidden) === target, "the click's stand-in")
        let sources = await engine.chromiumExtensionSources(for: .shared)
        var allowed = try ctx.unwrap(sources.first { $0.id == id }, "the probe among Chromium's")
        allowed.incognito = true
        _ = try await ctx.js(hidden, "(window.__bppOld = true, true)")
        await host.sync(sources.filter { $0.id != id } + [allowed])
        try await ctx.waitForJS(hidden, "!window.__bppOld && document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 15)
        try await ctx.waitUntil("its stand-in at its address", timeout: 10) {
          bridge.standIn(for: hidden)?.state.url?.absoluteString == hidden.webView.url?.absoluteString
        }

        // A separate profile's page (the probe on everywhere): its own Chromium copy.
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        try await ctx.waitUntil("Dew lists the probe", timeout: 10) { system.model.info(id) != nil }
        let workspace = system.currentWorkspaceID
        if system.model.scope(of: id, in: workspace) != .global { system.model.move(id, to: .global, from: workspace) }
        let separate = try await page(.isolated(id: UUID().uuidString), "profiles-separate")
        try await ctx.waitForJS(separate, "document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 15)

        // Storage changes: the shared profile's reach its page and the private page (its parent's), not the separate
        // profile's; the separate profile's reach only its own.
        for target in [shared, hidden, separate] as [any BrowserHandle] { _ = try await Self.ask(ctx, target, "listen", key: "bppListening") }
        _ = try await Self.ask(ctx, shared, "bgSet", "'from-shared'", key: "bpp_bgSet")
        for (target, name) in [(shared, "its own page"), (hidden, "the private page")] as [(any BrowserHandle, String)] {
          let heard = try await ctx.waitForJS(target, "document.documentElement.dataset.bppChanged || ''", timeout: 10).string
          ctx.expectEqual(heard, "\"local:from-shared\"", "the shared profile's change reached \(name)")
        }
        let separateFirst = try await Self.ask(ctx, separate, "bgSet", "'from-separate'", key: "bpp_bgSet", timeout: 20)
        ctx.expect(separateFirst["ok"].truthy, "the separate profile's worker wrote", separateFirst.brief())
        let own = try await ctx.waitForJS(separate, "document.documentElement.dataset.bppChanged || ''", timeout: 10).string
        ctx.expectEqual(own, "\"local:from-separate\"", "the separate profile's page heard only its own change")
        await ctx.sleep(1)
        for (target, name) in [(shared, "the shared page"), (hidden, "the private page")] as [(any BrowserHandle, String)] {
          ctx.expectEqual(try await ctx.js(target, "document.documentElement.dataset.bppChanged || ''").string, "\"local:from-shared\"",
                          "the separate profile's change didn't reach \(name)")
        }

        // An account's close (its switch): every WebKit page closes, and its stand-in with it.
        ctx.expect(bridge.standInCount > 0, "stand-ins before")
        await engine.closeAccountProfiles()
        ctx.expectEqual(bridge.standInCount, 0, "none after the account's pages closed")
      }
    }]
  }

  /// Asks the probe's content script on `page` (`op`, by window message) and reads its answer (`key`, JSON in the root
  /// element's dataset).
  @MainActor static func ask(_ ctx: E2EContext, _ page: any BrowserHandle, _ op: String, _ value: String = "undefined", key: String,
                             timeout: TimeInterval = 15) async throws -> JSONValue {
    _ = try await ctx.js(page, "(delete document.documentElement.dataset.\(key), delete document.documentElement.dataset.bppError, window.postMessage({bpp: '\(op)', v: \(value), n: \(value)}, '*'), true)")
    do {
      let raw = try await ctx.waitForJS(page, "document.documentElement.dataset.\(key) || ''", timeout: timeout).string ?? ""
      return (try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed)).map { JSONValue(any: $0) } ?? .null
    } catch {
      let err = try? await ctx.js(page, "document.documentElement.dataset.bppError || ''").string
      ctx.log("\(op): no answer; error: \(err ?? "")")
      throw error
    }
  }
}
