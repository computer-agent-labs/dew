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
        ctx.expect(WebKitExtensionClone.hasRelay(manifest), "WebKit's copy runs Dew's relay, not the extension's background (Chromium's runs it)",
                   "\(manifest["background"] ?? "none")")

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
        // Its whole answer: the tab, then what the script on it gave.
        let raw = try await ctx.waitForJS(popup, "/title|scriptError|\"error\"/.test(document.documentElement.dataset.bppPopup || '') ? document.documentElement.dataset.bppPopup : ''", timeout: 15).string ?? ""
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
            var raw = ""
            _ = await ctx.poll(timeout: 0.4) {
              raw = (try? await ctx.js(framed, "document.documentElement.dataset.bpp_lastFrame || ''"))?.string ?? ""
              return !raw.isEmpty
            }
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

      s.test("an extension's insertCSS on a WebKit page cascades as it does on a Chromium page, at author and user level, !important included, in the top frame and a subframe, and is there as soon as the call resolves; the WebKit page's scripts never see it, another tab never gets it, removeCSS and a new document take it off",
             timeout: 300, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        // The WebKit page first (WebKit's extensions come with it), then the probe loaded there.
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/cascade.html", query: ["n": "css-w"])
        ctx.expectEqual(page.pageEngine, .webkit, "a listed page: WebKit")
        let webkit = try ctx.unwrap(page as? WebKitBrowserHandle, "the WebKit page")
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        let bridge = WebKitExtensionBridge.shared
        ctx.log("WebKit user stylesheets here: \(WebKitExtensionBridge.UserSheets.available)")
        ctx.onCleanup { WebKitExtensionBridge.testStyleElementsOnly = false }

        // The extension's rules against the page's (cascade.html): a and the frame's a tie the page's, b both !important,
        // c the extension's alone !important, d the page's alone !important, e the extension's alone.
        let css = "#a { color: rgb(2, 2, 2); } #b { color: rgb(2, 2, 2) !important; } #c { color: rgb(2, 2, 2) !important; } "
          + "#d { color: rgb(2, 2, 2); } #e { color: rgb(2, 2, 2); }"
        @MainActor func call(_ page: any BrowserHandle, _ origin: String, _ frames: String, remove: Bool = false) async throws -> String {
          let arg = "{css: \(WebKitExtensionBridge.jsonString(css)), origin: '\(origin)', frames: '\(frames)', remove: \(remove), ids: ['a', 'b', 'c', 'd', 'e']}"
          let answer = try await Self.ask(ctx, page, "cssCall", arg, key: "bpp_cssCall", timeout: 20)
          guard answer["ok"].truthy else { try ctx.fail("cssCall: \(answer.brief())") }
          // The top frame's colors, then the subframe's, as read in each as soon as the call resolved.
          let frames = answer["frames"].array ?? []
          let top = frames.first { $0["top"].truthy }?["colors"].array?.map { $0.string ?? "-" } ?? []
          let sub = frames.first { !$0["top"].truthy }?["colors"].array?.map { $0.string ?? "-" } ?? []
          return "top " + top.joined(separator: ",") + " | frame " + sub.joined(separator: ",")
        }
        @MainActor func ready(_ page: any BrowserHandle) async throws {
          // A fresh document runs the probe's content script in every frame (the page may predate it).
          _ = try await ctx.js(page, "(window.__bppOld = true, true)")
          page.reload(ignoringCache: false)
          try await ctx.waitForJS(page, "!window.__bppOld && window.__ready === true && document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
          try await ctx.waitUntil("the probe's content script in the frame", timeout: 10) {
            (try? await ctx.js(page, "document.getElementById('frame').contentDocument.documentElement.dataset.bppProbe || ''"))?.string == "\"frame\""
          }
        }
        // The same steps on a page: each origin in the top frame then all frames, each taken off, then the subframe alone.
        let steps: [(String, String, String, Bool)] = [
          ("author, top frame", "AUTHOR", "top", false), ("author, top frame, removed", "AUTHOR", "top", true),
          ("user, top frame", "USER", "top", false), ("user, top frame, removed", "USER", "top", true),
          ("author, all frames", "AUTHOR", "all", false), ("author, all frames, removed", "AUTHOR", "all", true),
          ("user, all frames", "USER", "all", false), ("user, all frames, removed", "USER", "all", true),
          ("author, the subframe", "AUTHOR", "sub", false), ("author, the subframe, removed", "AUTHOR", "sub", true),
        ]
        @MainActor func run(_ page: any BrowserHandle) async throws -> [String] {
          var out: [String] = []
          for (_, origin, frames, remove) in steps { out.append(try await call(page, origin, frames, remove: remove)) }
          return out
        }

        // Chromium's own, on the fixtures' other origin.
        let (_, chromium) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/cascade.html", query: ["n": "css-c"], alt: true)
        ctx.expectEqual(chromium.pageEngine, .chromium, "the other origin's page: Chromium")
        try await ready(chromium)
        let expected = try await run(chromium)

        // The WebKit page: the same, step by step.
        try await ready(page)
        let seenBefore = try await ctx.js(page, "[document.styleSheets.length, document.querySelectorAll('style').length, window.__styleAdds].join(',')").string
        let fallbacksBefore = WebKitExtensionBridge.e2eStyleElementInserts
        let got = try await run(page)
        for (i, step) in steps.enumerated() {
          ctx.log("\(step.0): chromium \(expected[i]); webkit \(got[i])")
          ctx.expectEqual(got[i], expected[i], "\(step.0): as on Chromium")
        }
        // Only the subframe's insert went in as a style element.
        ctx.expectEqual(WebKitExtensionBridge.e2eStyleElementInserts - fallbacksBefore, WebKitExtensionBridge.UserSheets.available ? 3 : 7,
                        "style elements: the subframe's alone (each all-frames insert's subframe, and the subframe's own)")

        // The page's scripts see nothing of the top frame's CSS, and another tab doesn't get it.
        _ = try await call(page, "AUTHOR", "top")
        ctx.expectEqual(bridge.insertedSheetCount(for: webkit), WebKitExtensionBridge.UserSheets.available ? 1 : 0, "one user stylesheet in the top document")
        let seenAfter = try await ctx.js(page, "[document.styleSheets.length, document.querySelectorAll('style').length, window.__styleAdds].join(',')").string
        if WebKitExtensionBridge.UserSheets.available {
          ctx.expectEqual(seenAfter, seenBefore, "the page sees no style element, sheet or added node (sheets, styles, added)")
        }
        let (_, other) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/cascade.html", query: ["n": "css-other"])
        ctx.expectEqual(try await ctx.js(other, "getComputedStyle(document.getElementById('e')).color").string, "rgb(0, 0, 0)",
                        "another tab's page doesn't get it")
        ctx.expectEqual(try await ctx.js(page, "getComputedStyle(document.getElementById('e')).color").string, "rgb(2, 2, 2)",
                        "while the page it was inserted in has it")

        // A new document takes it off (Chrome's CSS belongs to the document).
        _ = try await ctx.js(page, "(window.__bppOld = true, true)")
        page.reload(ignoringCache: false)
        try await ctx.waitForJS(page, "!window.__bppOld && window.__ready === true", timeout: 20)
        ctx.expectEqual(try await ctx.js(page, "getComputedStyle(document.getElementById('e')).color").string, "rgb(0, 0, 0)",
                        "the new document doesn't have it")
        ctx.expectEqual(bridge.insertedSheetCount(for: webkit), 0, "and no sheet of the old one is kept")

        // Without user stylesheets (as a WebKit lacking them): style elements, the page's to see.
        WebKitExtensionBridge.testStyleElementsOnly = true
        try await ready(page)
        // As style elements, each step cascades as on Chromium too.
        let asElements = try await run(page)
        for (i, step) in steps.enumerated() {
          ctx.expectEqual(asElements[i], expected[i], "as style elements, \(step.0): as on Chromium")
        }
        ctx.expectEqual(try await ctx.js(page, "document.querySelectorAll('style[data-dew-extension-style]').length").int, 0, "every style element taken off")
        ctx.log("style elements this run: \(WebKitExtensionBridge.e2eStyleElementInserts)")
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
        /// Waits (bounded) until the worker's current tab, asked through `asker`, is at `url` (`same`) or isn't (`!same`).
        @MainActor func currentTab(is url: String?, via asker: any BrowserHandle, timeout: TimeInterval, same: Bool = true) async {
          _ = await ctx.poll(timeout: timeout, interval: 0.2) {
            guard let answer = try? await Self.ask(ctx, asker, "activeTabs", key: "bpp_activeTabs"),
                  let got = answer["current"]["url"].string else { return false }
            return (got == url) == same
          }
        }
        try await expectStandIn("the WebKit page in front")
        // The stand-in's size is its page's, as extensions read it off the tab (a hidden browser is otherwise 1280 by 800).
        let size = (try? await Self.ask(ctx, page, "activeTabs", key: "bpp_activeTabs")) ?? .null
        let viewport = webkit.webView.bounds.size
        ctx.expect(size["current"]["width"].double == Double(Int(viewport.width)) && size["current"]["height"].double == Double(Int(viewport.height)),
                   "the stand-in's tab has its page's size", "\(size["current"]["width"].brief())x\(size["current"]["height"].brief()) vs \(viewport)")
        // A Chromium page in front: its own tab.
        let (chromiumTab, chromium) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "current-tab-c"], alt: true)
        ctx.expectEqual(chromium.pageEngine, .chromium, "the other site's page is a Chromium page")
        let chromiumAddress = chromium.state.url?.absoluteString
        await currentTab(is: chromiumAddress, via: page, timeout: 5)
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
        let aheadPage = try ctx.unwrap(app.runtime.ensureBrowser(for: aheadTab, startsHidden: true) as? WebKitBrowserHandle, "the page loaded ahead, in WebKit")
        try await ctx.waitUntil("its stand-in ready", timeout: 20) { WebKitExtensionBridge.shared.isStandInReady(for: aheadPage) }
        ctx.expect(aheadPage.webView.window == nil, "the page loaded ahead isn't shown", "")
        await currentTab(is: chromiumAddress, via: chromium, timeout: 1, same: false)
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
        let offPage = try ctx.unwrap(app.runtime.ensureBrowser(for: offTab, startsHidden: true) as? WebKitBrowserHandle, "that page, in WebKit")
        try await ctx.waitUntil("that page loaded", timeout: 20) { offPage.webView.url != nil && !offPage.webView.isLoading }
        _ = await ctx.poll(timeout: 1) { WebKitExtensionBridge.shared.standIn(for: offPage) != nil }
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
        await currentTab(is: chromiumAddress, via: chromium, timeout: 1, same: false)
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
        try await ctx.waitUntil("its stand-in ready", timeout: 10) { WebKitExtensionBridge.shared.isStandInReady(for: webkit) }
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
        await currentTab(is: address, via: page, timeout: 1, same: false)
        try await ctx.env.ensureForeground(w)
        await currentTab(is: address, via: page, timeout: 5)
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
        try await ctx.waitUntil("its stand-in ready", timeout: 10) { WebKitExtensionBridge.shared.isStandInReady(for: webkit) }
        // The document left open through it (macOS 26 on; on macOS 15, as in Chrome, an extension turned off and on reaches
        // the pages open then at their next load, below).
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 {
          let pong = try await Self.ask(ctx, page, "ping", "2", key: "bppPong")
          ctx.log("CURRENT-TAB|after a workspace switch and back, the open WebKit page's ping|\(pong.brief())")
          ctx.expectEqual(pong["tabId"].double, standInTab, "after a workspace switch and back: the open WebKit page's message reaches its worker, from its stand-in")
        }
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

      s.test("an extension's own frame on a WebKit page (a web-accessible page, as an inline menu) is the extension's Chromium copy's frame: messages with its own address as the sender, storage an extension page's, a port, its tab, no native messaging; the page and another site's frame claiming to be it get nothing",
             timeout: 180, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let original = try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe")
        let id = try await extensions.loadUnpacked(at: original)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "own-frame"])
        ctx.expectEqual(page.pageEngine, .webkit, "a listed page: WebKit")
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        let webkit = try ctx.unwrap(page as? WebKitBrowserHandle, "the WebKit page")

        // The clone's web-accessible page has Dew's shim first, in a file of its own: Chromium's is as it was.
        let clone = try ctx.unwrap(host.cloneFolder(of: id), "the WebKit copy's folder")
        ctx.expectEqual(WebKitExtensionClone.framePages(in: clone), .init(given: 1, blocked: []), "its one web-accessible page has the shim")
        let cloned = (try? String(contentsOf: clone.appending(path: "frame.html"), encoding: .utf8)) ?? ""
        let theirs = (try? String(contentsOf: original.appending(path: "frame.html"), encoding: .utf8)) ?? ""
        ctx.expect(cloned.contains("<script src=\"/\(WebKitExtensionShim.fileName)\"></script>"), "the copy's page loads the shim", cloned)
        ctx.expect(!theirs.contains(WebKitExtensionShim.fileName), "the extension's own file is untouched (not written through the hard link)")

        let other = try ctx.unwrap(ctx.fixtures?.url("/extension-matrix/light.html", ["n": "own-frame-sub"], alt: true), "the fixtures' other origin")
        // Another site's frame on the page claims the extension's id on the page-world handler, then says it did.
        let claims = """
          [{ op: 'hello' }, { op: 'storage', area: 'local', method: 'set', args: JSON.stringify({ k: 'from-web' }) }, { op: 'send', data: '{"ping":11}' }]
            .map((c, i) => webkit.messageHandlers.\(WebKitExtensionBridge.frameHandlerName).postMessage(Object.assign({ frame: 'web' + i, call: String(i), url: 'chrome-extension://\(id)/frame.html', origin: 'chrome-extension://\(id)' }, c)))
          """
        webkit.webView.configuration.userContentController.addUserScript(WKUserScript(source: """
          if (location.protocol.startsWith('http') && window !== top) top.postMessage({ bppDiag: location.href }, '*');
          if (location.protocol.startsWith('http') && window !== top && location.port === '\(other.port.map(String.init) ?? "")') {
            parent.postMessage({ bppWebSubLoaded: location.origin }, '*');
            // Settled or not within 2 s: either way nothing came back.
            try { Promise.race([Promise.all(\(claims)).then((answers) => answers.map((a) => a === undefined || a === null ? 'nothing' : typeof a).join(' '), () => 'a refusal'),
                          new Promise((r) => setTimeout(() => r('nothing settled'), 2000))])
              .then((got) => parent.postMessage({ bppWebSub: location.origin + ' posted, got ' + got }, '*'));
            } catch (e) { parent.postMessage({ bppWebSub: location.origin + ' threw ' + e }, '*'); }
          }
          """, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .page))
        page.reload(ignoringCache: false)
        try await ctx.waitForJS(page, "document.readyState === 'complete' && document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 15)
        let refusedBefore = WebKitExtensionBridge.shared.framesRefused
        // The page itself claims the id: nothing comes back (WebKit's own empty answer, as for every call on that handler).
        let topGot = try await webkit.webView.callAsyncJavaScript("return await Promise.all(\(claims)).then((answers) => answers.map((a) => a === undefined || a === null ? 'nothing' : typeof a).join(' '), () => 'a refusal')",
                                                                 arguments: [:], in: nil, contentWorld: .page) as? String
        // WebKit's own empty answer: undefined on macOS 26 and 27, null on 15; either is nothing.
        ctx.expectEqual(topGot, "nothing nothing nothing", "the page's calls get nothing back")
        // The listener and the two frames, set up again if the page's document is replaced meanwhile (Dew can load it again
        // as the extension comes).
        var setups = 0
        @MainActor func setUpPage() async {
          guard (try? await ctx.js(page, "window.__bppSetUp === true"))?.truthy != true else { return }
          setups += 1
          _ = try? await ctx.js(page, """
            (window.__bppSetUp = true, window.addEventListener('message', (e) => {
               if (e.data && e.data.bppOwnFrame) document.documentElement.dataset.bppOwnFrame = JSON.stringify(e.data.bppOwnFrame);
               if (e.data && e.data.bppWebSub) document.documentElement.dataset.bppWebSub = e.data.bppWebSub;
               if (e.data && e.data.bppWebSubLoaded) document.documentElement.dataset.bppWebSubLoaded = e.data.bppWebSubLoaded;
               if (e.data && e.data.bppDiag) document.documentElement.dataset.bppDiag = (document.documentElement.dataset.bppDiag || '') + ' ' + e.data.bppDiag;
             }), (() => { for (const src of ['\(other.absoluteString)', 'chrome-extension://\(id)/frame.html']) {
               const f = document.createElement('iframe'); f.src = src; document.body.appendChild(f); } })(), true)
            """)
        }
        await setUpPage()
        let loaded = await WebKitExtensionMatrixE2ESuites.poll(30) {
          await setUpPage()
          return ((try? await ctx.js(page, "document.documentElement.dataset.bppWebSub || ''"))?.string ?? "").isEmpty == false
        }
        let frames = (try? await ctx.js(page, "JSON.stringify([...document.querySelectorAll('iframe')].map((f) => f.src))"))?.string ?? "-"
        let diag = (try? await ctx.js(page, "document.documentElement.dataset.bppDiag || ''"))?.string ?? "-"
        ctx.log("set up \(setups) times; the other site's frame reported \(loaded); the page's frames \(frames); subframes whose script ran: \(diag)")
        let sub = try await ctx.waitForJS(page, "document.documentElement.dataset.bppWebSub || ''", timeout: 15).string ?? ""
        ctx.log("the other site's frame: \(sub)")
        ctx.expect(sub.hasSuffix("posted, got nothing nothing nothing") || sub.hasSuffix("posted, got nothing settled"),
                   "the other site's frame loaded, claimed the id and got nothing back", sub)
        let raw = try await ctx.waitForJS(page, "document.documentElement.dataset.bppOwnFrame || ''", timeout: 30).string ?? ""
        let own = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))).map { JSONValue(any: $0) } ?? .null
        ctx.log("own frame: \(own.brief())")
        let refused = WebKitExtensionBridge.shared.framesRefused - refusedBefore
        ctx.expect(refused >= 6 && refused % 3 == 0, "the page's and the other site's calls refused, three each time (\(refused))")

        // The extension's frame: Chromium's worker answers, with the frame's own address as the sender's, on the page's tab.
        ctx.expectEqual(own["shim"].string, "object", "Dew's shim ran first in the extension's page")
        ctx.expectEqual(own["connectNative"].string, "undefined", "no connectNative in the extension's frame")
        ctx.expectEqual(own["sendNativeMessage"].string, "undefined", "no sendNativeMessage in the extension's frame")
        ctx.expect(own["ping"]["ok"].truthy, "Chromium's worker answered the frame", own["ping"].brief())
        ctx.expectEqual(own["sender"]["url"].string, "chrome-extension://\(id)/frame.html", "with the frame's own address as the sender's")
        ctx.expect((own["sender"]["frameId"].double ?? 0) > 0, "a subframe", own["sender"].brief())
        let address = try ctx.unwrap(webkit.webView.url?.absoluteString, "the page's address")
        ctx.expectEqual(own["sender"]["tabUrl"].string, address, "on the stand-in at the page's address")
        ctx.expectEqual(own["session"].string, "frame", "the session area, which a content script can't reach unasked: an extension page's storage")
        ctx.expectEqual(own["port"]["echo"]["hi"].string, "frame", "a port to the worker and back")
        // A claimed storage write now, after the frame's: it never reaches Chromium's storage.
        _ = try await webkit.webView.callAsyncJavaScript("return (\(claims)).length", arguments: [:], in: nil, contentWorld: .page)
        let read = try await Self.ask(ctx, page, "ping", "12", key: "bppPong")
        ctx.expectEqual(read["k"].string, "from-frame", "Chromium's worker reads what the frame wrote, and the claimed write never got there")
        ctx.expect(own["tab"].double != nil && own["tab"].double == read["tabId"].double, "tabs.getCurrent is the page's tab", "\(own["tab"].brief()) vs \(read["tabId"].brief())")
        // A port the extension's frame opens has the page's tab, its own frame and address as its sender (as in Chrome).
        ctx.expect(own["portSender"]["tabId"].double != nil && own["portSender"]["tabId"].double == read["tabId"].double,
                   "a port from the extension's frame has the page's tab as its sender's", own["portSender"].brief())
        ctx.expect((own["portSender"]["frameId"].double ?? 0) > 0, "and its own frame", own["portSender"].brief())
        ctx.expectEqual(own["portSender"]["url"].string, "chrome-extension://\(id)/frame.html", "and its own address")
        // The worker's tab messages with no frame id reach the content script only, never the extension's own frame on
        // the page (as in Chrome), and the content script's answer is the one the worker gets.
        let whoami = try await Self.ask(ctx, page, "whoami", key: "bpp_whoami")
        ctx.expect(whoami["answer"].string == "content script", "tabs.sendMessage with no frame id is answered by the content script", whoami.brief())
        let whoconnect = try await Self.ask(ctx, page, "whoconnect", key: "bpp_whoconnect")
        ctx.expect(whoconnect["heard"].array?.compactMap(\.string) == ["content script"], "tabs.connect reaches the content script only", whoconnect.brief())
      }

      s.test("an extension's frame whose page puts a document of its own there (about:blank, a blob:) gets nothing more: what the worker posts on the frame's port never reaches the page, and the channel closes",
             timeout: 120, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "frame-taken"])
        ctx.expectEqual(page.pageEngine, .webkit, "a listed page: WebKit")
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        _ = try await ctx.js(page, "(window.__bppOld = true, true)")
        page.reload(ignoringCache: false)
        try await ctx.waitForJS(page, "!window.__bppOld && document.readyState === 'complete' && document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 15)
        // Anything handed to a `__dewBridge` the page defines, or posted to it from the frame, is kept here.
        _ = try await ctx.js(page, """
          (window.__leaks = [], window.__ready = [], addEventListener('message', (e) => {
            if (e.data && e.data.bppLeak) window.__leaks.push(String(e.data.bppLeak).slice(0, 80));
            if (e.data && e.data.bppNavReady) window.__ready.push(e.data.bppNavReady);
          }), true)
          """)
        var closedBefore = 0
        for kind in ["about:blank", "blob:"] {
          // The extension's frame, its port open and the worker posting on it.
          _ = try await ctx.js(page, """
            (() => { const f = document.createElement('iframe'); f.id = 'taken-\(kind.prefix(5))'; f.src = 'chrome-extension://\(id)/frame.html';
              f.addEventListener('load', () => f.contentWindow.postMessage({ bppNavPort: '\(kind)' }, '*'), { once: true });
              document.body.appendChild(f); return true; })()
            """)
          try await ctx.waitForJS(page, "window.__ready.includes('\(kind)')", timeout: 15)
          // The page's own document in that frame, with a `__dewBridge` of its own that keeps whatever it's handed.
          let catcher = "window.__dewBridge = { frame: 'any', dispatch: (json) => { parent.postMessage({ bppLeak: json }, '*'); return {}; } };"
          if kind == "about:blank" {
            _ = try await ctx.js(page, """
              (() => { const f = document.getElementById('taken-about'); f.addEventListener('load', () => { f.contentWindow.eval(\(Self.jsonLiteral(catcher))); }, { once: true });
                f.src = 'about:blank'; return true; })()
              """)
          } else {
            _ = try await ctx.js(page, """
              (() => { const f = document.getElementById('taken-blob:'); const html = '<!doctype html><script>' + \(Self.jsonLiteral(catcher)) + '<' + '/script>';
                f.src = URL.createObjectURL(new Blob([html], { type: 'text/html' })); return true; })()
              """)
          }
          _ = await ctx.poll(timeout: 3) { ((try? await ctx.js(page, "window.__leaks.length"))?.double ?? -1) != 0 }
          let leaks = (try await ctx.js(page, "window.__leaks.length")).double ?? -1
          ctx.expectEqual(leaks, 0, "\(kind): nothing the worker posts after the page took the frame reaches the page")
          let state = try await Self.ask(ctx, page, "navState", key: "bpp_navState")
          let ports = state.array ?? []
          ctx.log("FRAME-TAKEN|\(kind)|ports \(ports.map { "\($0["ticks"].double.map { Int($0) } ?? -1) ticks, closed \($0["closed"].bool == true)" })")
          ctx.expect((ports.last?["ticks"].double ?? 0) >= 1, "\(kind): the worker had posted on the frame's port", state.brief())
          ctx.expectEqual(ports.filter { $0["closed"].bool == true }.count, closedBefore + 1, "\(kind): the frame's channel closed when its document went")
          closedBefore += 1
        }
      }

      s.test("an extension's own frame on a WebKit page makes nested frames of its own pages, sandboxed (allow-scripts only) or not, web-accessible (Dew's shim first) or not: each loads, fires load and runs (measured)",
             timeout: 180, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "e2e-nested-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew nested frames probe", "version": "1.0",
                                                    "background": ["service_worker": "bg.js"],
                                                    "content_scripts": [["matches": ["<all_urls>"], "js": ["cs.js"], "run_at": "document_end"]],
                                                    "web_accessible_resources": [["resources": ["container.html", "container.js", "inner.html", "inner.js", "overlay/list.html", "overlay/list.js", "overlay/list.css"], "matches": ["<all_urls>"]]]] as [String: Any])
          .write(to: folder.appending(path: "manifest.json"))
        let files: [String: String] = [
          "bg.js": "chrome.runtime.onInstalled.addListener(() => {});",
          "container.html": "<!doctype html><meta charset=utf-8><body><script src=container.js></script></body>",
          "container.js": """
            // Which outer frame this container is (a plain one, or one shaped as Bitwarden's in the page), for each word.
            const outer = new URLSearchParams(location.search).get('outer') || 'plain';
            const say = (m) => parent.postMessage(Object.assign({ nestedProbe: true }, m, { which: outer + ' / ' + (m.which || '-') }), '*');
            // Bitwarden's inline-menu container's nested frame, one difference at a time: its attributes, its styles,
            // and its page's shape (a page in a folder of its own with a deferred script and a style sheet).
            const bitwardenAttributes = { sandbox: 'allow-scripts', credentialless: '', allowtransparency: 'true', tabindex: '-1' };
            const bitwardenStyles = { all: 'initial', position: 'fixed', top: '0', left: '0', width: '100%', height: '100%', display: 'block',
              'z-index': '2147483647', 'line-height': '0', overflow: 'hidden', visibility: 'visible', 'clip-path': 'none',
              'pointer-events': 'auto', margin: '0', padding: '0', 'color-scheme': 'auto' };
            const variants = [
              ['sandboxed web-accessible', 'inner.html', { sandbox: 'allow-scripts' }, false],
              ['plain web-accessible', 'inner.html', {}, false],
              ['sandboxed private', 'private.html', { sandbox: 'allow-scripts' }, false],
              ['sandboxed credentialless', 'inner.html', { sandbox: 'allow-scripts', credentialless: '' }, false],
              ['bitwarden attributes', 'inner.html', bitwardenAttributes, false],
              ['bitwarden attributes and styles', 'inner.html', bitwardenAttributes, true],
              ['bitwarden page shape', 'overlay/list.html', { sandbox: 'allow-scripts' }, false],
              ['bitwarden all', 'overlay/list.html', bitwardenAttributes, true],
            ];
            // When the nested frames are made: as the container loads (`now`), after its load on a timer (`later`), or on its
            // parent's message after its load (`message`, as Bitwarden's container does on its init).
            const when = new URLSearchParams(location.search).get('when') || 'now';
            const make = () => { for (const [which, page, attributes, styled] of variants) {
              const f = document.createElement('iframe');
              if (styled) for (const [k, v] of Object.entries(bitwardenStyles)) f.style.setProperty(k, v, 'important');
              f.setAttribute('src', chrome.runtime.getURL(page) + '?which=' + encodeURIComponent(which));
              for (const [k, v] of Object.entries(attributes)) f.setAttribute(k, v);
              f.addEventListener('load', () => say({ which, event: 'load' }));
              document.body.appendChild(f);
            } };
            if (when === 'now') make();
            else if (when === 'later') addEventListener('load', () => setTimeout(make, 500));
            else addEventListener('message', (e) => { if (e.source === parent && e.data && e.data.makeNested) make(); });
            addEventListener('message', (e) => { if (e.data && e.data.innerRan) say({ which: e.data.which, event: 'ran', shim: e.data.shim }); });
            say({ event: 'container ran' });
            """,
          "inner.html": "<!doctype html><meta charset=utf-8><script src=inner.js></script>",
          "private.html": "<!doctype html><meta charset=utf-8><script src=inner.js></script>",
          "inner.js": "parent.postMessage({ innerRan: true, which: new URLSearchParams(location.search).get('which'), shim: typeof globalThis.__dewBridge }, '*');",
          "overlay/list.html": "<!doctype html><html><head><meta charset=\"utf-8\"/><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"/><meta name=\"color-scheme\" content=\"normal\"/><title>list</title><script defer=\"defer\" src=\"../overlay/list.js\"></script><link href=\"../overlay/list.css\" rel=\"stylesheet\"></head><body></body></html>",
          "overlay/list.js": "parent.postMessage({ innerRan: true, which: new URLSearchParams(location.search).get('which'), shim: typeof globalThis.__dewBridge }, '*');",
          "overlay/list.css": "body { margin: 0; }",
          "cs.js": """
            if (window === top) {
              window.addEventListener('message', (e) => { if (e.data && e.data.nestedProbe) { const l = JSON.parse(document.documentElement.dataset.nested || '[]'); l.push(e.data.which + ' ' + e.data.event + (e.data.shim ? ' shim ' + e.data.shim : '')); document.documentElement.dataset.nested = JSON.stringify(l); } });
              const f = document.createElement('iframe'); f.src = chrome.runtime.getURL('container.html'); document.body.appendChild(f);
              for (const when of ['later', 'message']) {
                const g = document.createElement('iframe');
                g.src = chrome.runtime.getURL('container.html') + '?outer=' + when + '&when=' + when;
                if (when === 'message') g.addEventListener('load', () => setTimeout(() => g.contentWindow.postMessage({ makeNested: true }, '*'), 300));
                document.body.appendChild(g);
              }
              // Bitwarden's outer frame in the page: its attributes and starting styles (a closed shadow root's host, fixed,
              // transparent, small).
              const host = document.createElement('div');
              const root = host.attachShadow({ mode: 'closed' });
              const b = document.createElement('iframe');
              for (const [k, v] of Object.entries({ credentialless: '', allowtransparency: 'true', tabindex: '-1', scrolling: 'no' })) b.setAttribute(k, v);
              for (const [k, v] of Object.entries({ all: 'initial', position: 'fixed', display: 'block', 'z-index': '2147483647', 'line-height': '0',
                overflow: 'hidden', transition: 'opacity 125ms ease-out 0s', visibility: 'visible', 'clip-path': 'none', 'pointer-events': 'auto',
                margin: '0', padding: '0', 'color-scheme': 'normal', opacity: '0', width: '260px', height: '0px', top: '40px', left: '40px' })) b.style.setProperty(k, v, 'important');
              b.src = chrome.runtime.getURL('container.html') + '?outer=bitwarden';
              root.appendChild(b);
              document.documentElement.appendChild(host);
            }
            """,
        ]
        try fm.createDirectory(at: folder.appending(path: "overlay"), withIntermediateDirectories: true)
        for (name, text) in files { try Data(text.utf8).write(to: folder.appending(path: name)) }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "nested"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: folder)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the probe in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        page.reload(ignoringCache: false)
        try await ctx.waitForJS(page, "document.readyState === 'complete'", timeout: 15)
        let outers = ["plain", "bitwarden", "later", "message"]
        let variants = ["sandboxed web-accessible", "plain web-accessible", "sandboxed private", "sandboxed credentialless", "bitwarden attributes",
                        "bitwarden attributes and styles", "bitwarden page shape", "bitwarden all"]
        var seen = "-"
        var events: [String] = []
        _ = await ctx.poll(timeout: 15, interval: 0.1) {
          seen = (try? await ctx.js(page, "document.documentElement.dataset.nested || '[]'"))?.string ?? "-"
          events = Array(Set((JSONValue.parse(seen).array ?? []).compactMap(\.string))).sorted()
          return outers.allSatisfy { outer in
            events.contains("\(outer) / - container ran") && variants.allSatisfy { which in
              events.contains("\(outer) / \(which) load") && events.contains { $0.hasPrefix("\(outer) / \(which) ran") }
            }
          }
        }
        let webkit = try ctx.unwrap(page as? WebKitBrowserHandle, "the WebKit page")
        ctx.log("NESTED-DEW|\(events.joined(separator: "; "))|own frames Dew heard \(WebKitExtensionBridge.shared.ownFrames(of: id, on: webkit).map { $0.request.url?.path ?? "-" }.sorted())|refused \(WebKitExtensionBridge.shared.framesRefused)")

        for outer in outers {
          ctx.expect(events.contains("\(outer) / - container ran"), "the \(outer) container ran", seen)
          for which in variants {
            let name = "\(outer) / \(which)"
            ctx.expect(events.contains("\(name) load") && events.contains { $0.hasPrefix("\(name) ran") }, "the \(name) nested frame loads and runs", seen)
          }
        }
      }

      s.test("an extension's addresses on a WebKit page are its Chromium copy's: getURL and runtime.id in a content script equal Chromium's id, and a use_dynamic_url resource the worker names (a per-session GUID host in Chromium) loads in a frame, while a GUID-shaped address that isn't one, or one inside text, arrives unchanged; also after its WebKit copy loads again and after it's turned off and on",
             timeout: 300, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "e2e-addresses-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew addresses probe", "version": "1.0",
                                                    "background": ["service_worker": "sw.js"],
                                                    "content_scripts": [["matches": ["<all_urls>"], "js": ["cs.js"], "run_at": "document_end"]],
                                                    "web_accessible_resources": [
                                                      ["resources": ["dyn.html", "dyn.js"], "matches": ["<all_urls>"], "use_dynamic_url": true],
                                                      ["resources": ["plain.html"], "matches": ["<all_urls>"]]]] as [String: Any])
          .write(to: folder.appending(path: "manifest.json"))
        let decoy = "chrome-extension://12345678-90ab-4cde-8f01-23456789abcd/other.txt"
        let files: [String: String] = [
          // Chromium's worker: its addresses, as getURL gives them there, and two that must arrive as they are.
          "sw.js": """
            chrome.runtime.onMessage.addListener((m, sender, reply) => {
              if (m && m.addresses) {
                const dyn = chrome.runtime.getURL('dyn.html');
                reply({ id: chrome.runtime.id, dyn, plain: chrome.runtime.getURL('plain.html'), decoy: '\(decoy)', inText: 'see ' + dyn + ' here' });
              }
              // The address a WebKit page sent back: is it the worker's own, and does it load here?
              if (m && m.echo) {
                const own = chrome.runtime.getURL('dyn.html');
                fetch(m.echo).then((r) => reply({ same: m.echo === own, status: r.status }), (e) => reply({ same: m.echo === own, status: 'error ' + e }));
                return true;
              }
              return false;
            });
            """,
          "dyn.html": "<!doctype html><meta charset=utf-8><script src=dyn.js></script>",
          "dyn.js": "parent.postMessage({ dynLoaded: true }, '*');",
          "plain.html": "<!doctype html><meta charset=utf-8><p>plain</p>",
          "cs.js": """
            if (window === top) {
              const r = (f) => { try { return String(f()); } catch (e) { return 'error: ' + e; } };
              const here = { getURL: r(() => chrome.runtime.getURL('')), browserGetURL: r(() => browser.runtime.getURL('')), id: r(() => chrome.runtime.id) };
              chrome.runtime.sendMessage({ addresses: true }).then((a) => {
                const out = Object.assign({}, here, { worker: a, dynFrame: 'not yet' });
                const publish = () => { document.documentElement.dataset.addresses = JSON.stringify(out); };
                window.addEventListener('message', (e) => { if (e.data && e.data.dynLoaded) { out.dynFrame = 'loaded'; publish(); } });
                const f = document.createElement('iframe'); f.src = a.dyn; document.body.appendChild(f);
                chrome.runtime.sendMessage({ echo: a.dyn }).then((e) => { out.echo = e; publish(); }, (e) => { out.echo = { error: String(e) }; publish(); });
                publish();
              }, (e) => { document.documentElement.dataset.addresses = JSON.stringify({ error: String(e) }); });
            }
            """,
        ]
        for (name, text) in files { try Data(text.utf8).write(to: folder.appending(path: name)) }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "addresses"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        let engine = try ctx.unwrap(app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: folder)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        @MainActor func check(_ when: String) async throws {
          try await ctx.waitUntil("the probe in WebKit (\(when))", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
          page.reload(ignoringCache: false)
          try await ctx.waitForJS(page, "document.readyState === 'complete'", timeout: 15)
          let raw = try await ctx.waitForJS(page, "(() => { const a = document.documentElement.dataset.addresses; return a && JSON.parse(a).dynFrame === 'loaded' && JSON.parse(a).echo ? a : ''; })()",
                                            timeout: 20).string ?? ""
          let a = JSONValue.parse(raw)
          ctx.log("ADDRESSES|\(when)|\(raw)")
          let base = "chrome-extension://\(id)/"
          ctx.expectEqual(a["getURL"].string, base, "\(when): getURL('') in a content script is Chromium's id")
          ctx.expectEqual(a["browserGetURL"].string, base, "\(when): browser.runtime.getURL('') too")
          ctx.expectEqual(a["id"].string, id, "\(when): runtime.id too")
          ctx.expectEqual(a["worker"]["id"].string, id, "\(when): the worker's runtime.id is the same")
          ctx.expectEqual(a["worker"]["dyn"].string, base + "dyn.html", "\(when): the worker's dynamic address arrives as the copy's own")
          ctx.expectEqual(a["worker"]["plain"].string, base + "plain.html", "\(when): a static one is as it was")
          ctx.expectEqual(a["worker"]["decoy"].string, decoy, "\(when): a GUID-shaped address that isn't one of its dynamic resources arrives unchanged")
          ctx.expect(a["worker"]["inText"].string?.hasPrefix("see chrome-extension://") == true && a["worker"]["inText"].string?.contains(base) == false,
                     "\(when): an address inside text arrives unchanged", a["worker"]["inText"].string)
          ctx.expectEqual(a["dynFrame"].string, "loaded", "\(when): the dynamic resource loads in a frame on the page")
          ctx.expect(a["echo"]["same"].bool == true, "\(when): its address sent back to the worker is the worker's own dynamic one", a["echo"].brief())
          ctx.expectEqual(a["echo"]["status"].double, 200, "\(when): and loads there")
        }
        try await check("fresh")
        // Loaded again, as at a relaunch.
        host.unloadAll()
        await engine.syncExtensions()
        try await check("its WebKit copy loaded again")
        // Off and on, as Dew's extension menus do it: its place in the model (off; then on in every workspace), then Chrome's
        // enabled state made to match.
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        try await ctx.waitUntil("Dew lists the probe", timeout: 10) { system.model.info(id) != nil }
        system.model.move(id, to: .disabled, from: app.currentWorkspaceID)
        await system.model.syncChromeEnabledState(for: app.currentWorkspaceID)
        try await ctx.waitUntil("off in WebKit", timeout: 30) { host.statuses.first { $0.id == id }?.loaded != true }
        system.model.move(id, to: .global, from: app.currentWorkspaceID)
        await system.model.syncChromeEnabledState(for: app.currentWorkspaceID)
        try await ctx.waitUntil("on in WebKit", timeout: 30) { host.statuses.first { $0.id == id }?.loaded == true }
        try await check("turned off and on")
      }

      s.test("a script an extension with no content scripts injects on a click talks to its Chromium worker from the WebKit page; and script or CSS an extension sends to a frame its own content script moved to a site it has no access to never runs there (by frame id, in all frames, in its world and the page's), also when the frame's removal never reaches Dew",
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
        // A frame of a site the extension may access, which its own content script sends to a site it may not: what the
        // extension then sends that frame (script by its id, in the extension's world and the page's, in all frames, and
        // CSS) never reaches the other site's document. Chrome refuses it; WebKit would run it in whatever document the
        // frame holds now.
        let scope = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-frame-scope-probe"))
        ctx.onCleanup { try? await extensions.uninstall(scope) }
        await extensions.refresh()
        try await ctx.waitUntil("the scope probe in WebKit", timeout: 15) { host.statuses.first { $0.id == scope }?.loaded == true }
        let (_, scopePage) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/scope.html", query: ["n": "scope"])
        ctx.expectEqual(scopePage.pageEngine, .webkit, "the scope page: WebKit")
        try await ctx.waitForJS(scopePage, "document.documentElement.dataset.dewScopeProbe === 'yes'", timeout: 20)
        // Released WebKit leaves requestIdleCallback off: a content script gets one, as in Chromium.
        try await ctx.waitForJS(scopePage, "document.documentElement.dataset.dewIdle === 'ran'", timeout: 5)
        await ctx.sleep(1.5)  // the subframe's hello reaching the worker, which nothing on the page shows
        // The other site: the fixture server by another name (the extension's access is to 127.0.0.1, any port).
        var elsewhere = try ctx.unwrap(URLComponents(url: try ctx.unwrap(ctx.fixtures, "fixtures").url("/extension-matrix/scope-target.html", ["n": "scope-target"], alt: true),
                                                     resolvingAgainstBaseURL: false), "the other site's address")
        elsewhere.host = "localhost"
        let elsewhereURL = try ctx.unwrap(elsewhere.url, "the other site's address").absoluteString
        _ = try await ctx.js(scopePage, "(window.postMessage({ dewScopeLeave: \(WebKitExtensionBridge.jsonString(elsewhereURL)) }, '*'), true)")
        let outlineBefore = try await ctx.waitForJS(scopePage, "(document.documentElement.dataset.dewScopeOutline || '').includes('localhost') ? document.documentElement.dataset.dewScopeOutline : ''",
                                                     timeout: 20).string ?? ""
        _ = try await ctx.js(scopePage, "(delete document.documentElement.dataset.dewScopeAnswer, window.postMessage({ dewScopeAsk: true }, '*'), true)")
        let scopeAnswer = try await ctx.waitForJS(scopePage, "document.documentElement.dataset.dewScopeAnswer || ''", timeout: 30).string ?? ""
        _ = await ctx.poll(timeout: 1.5) { await Self.scopeReached(ctx, scopePage) }
        let ranIn = (try? await ctx.js(scopePage, "document.documentElement.dataset.dewScopeRan || '[]'"))?.string ?? "-"
        let outlineAfter = (try? await ctx.js(scopePage, "document.documentElement.dataset.dewScopeOutline || ''"))?.string ?? "-"
        ctx.log("FRAME-SCOPE|the frame sent to the other site: outline \(outlineBefore); the worker's answers \(scopeAnswer); ran in \(ranIn); outline after \(outlineAfter)")
        ctx.expect(!ranIn.contains("localhost"), "script the extension sent to the frame never ran in the other site's document (by its id, in all frames, either world)", ranIn)
        ctx.expect(!scopeAnswer.contains("localhost"), "no answer came from the other site's document", scopeAnswer)
        ctx.expect(!outlineAfter.contains("rgb(9, 8, 7)"), "CSS the extension sent to the frame never reached the other site's document", outlineAfter)
        // The top frame, still the page that was checked, takes script in the page's world: its origin is the one checked.
        let scopeJSON = (try? JSONSerialization.jsonObject(with: Data(scopeAnswer.utf8))) as? [String: Any] ?? [:]
        let topOrigin = WebKitExtensionBridge.origin(of: scopePage.state.url)
        ctx.expectEqual((scopeJSON["topMain"] as? [String])?.first, topOrigin, "script in the page's world runs in the top frame, whose origin was checked")

        // The same when the frame's "removed" never reaches Dew (a crash in its old document, a document.open()): the
        // frame is still known, under the address that was checked, and only the check in the script itself (its
        // document's token in the extension's world, its origin in the page's) keeps the script and CSS out.
        WebKitExtensionBridge.testKeepRemovedFrames = true
        ctx.onCleanup { WebKitExtensionBridge.testKeepRemovedFrames = false }
        let (_, keptPage) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/scope.html", query: ["n": "scope-kept"])
        try await ctx.waitForJS(keptPage, "document.documentElement.dataset.dewScopeProbe === 'yes'", timeout: 20)
        await ctx.sleep(1.5)  // the subframe's hello reaching the worker, which nothing on the page shows
        _ = try await ctx.js(keptPage, "(window.postMessage({ dewScopeLeave: \(WebKitExtensionBridge.jsonString(elsewhereURL)) }, '*'), true)")
        let keptOutlineBefore = try await ctx.waitForJS(keptPage, "(document.documentElement.dataset.dewScopeOutline || '').includes('localhost') ? document.documentElement.dataset.dewScopeOutline : ''",
                                                         timeout: 20).string ?? ""
        _ = try await ctx.js(keptPage, "(delete document.documentElement.dataset.dewScopeAnswer, window.postMessage({ dewScopeAsk: true }, '*'), true)")
        let keptAnswer = try await ctx.waitForJS(keptPage, "document.documentElement.dataset.dewScopeAnswer || ''", timeout: 30).string ?? ""
        _ = await ctx.poll(timeout: 1.5) { await Self.scopeReached(ctx, keptPage) }
        let keptRanIn = (try? await ctx.js(keptPage, "document.documentElement.dataset.dewScopeRan || '[]'"))?.string ?? "-"
        let keptOutlineAfter = (try? await ctx.js(keptPage, "document.documentElement.dataset.dewScopeOutline || ''"))?.string ?? "-"
        WebKitExtensionBridge.testKeepRemovedFrames = false
        ctx.log("FRAME-SCOPE|\"removed\" not reaching Dew: outline \(keptOutlineBefore); the worker's answers \(keptAnswer); ran in \(keptRanIn); outline after \(keptOutlineAfter)")
        let checkError = WebKitExtensionBridge.refusedError
        let keptJSON = (try? JSONSerialization.jsonObject(with: Data(keptAnswer.utf8))) as? [String: Any] ?? [:]
        ctx.expect(!keptRanIn.contains("localhost"), "\"removed\" not reaching Dew: script sent to the frame never ran in the other site's document", keptRanIn)
        ctx.expect("\(keptJSON["byFrameId"] ?? "-")".contains(checkError), "\"removed\" not reaching Dew: script by the frame's id refused by the check in the script (its document's token)", keptAnswer)
        ctx.expect("\(keptJSON["mainWorld"] ?? "-")".contains(checkError) || "\(keptJSON["mainWorld"] ?? "-")".contains("Cannot access contents of the page"),
                   "\"removed\" not reaching Dew: script in the page's world refused (its origin, or Chromium's own check)", keptAnswer)
        ctx.expect(!keptOutlineAfter.contains("rgb(9, 8, 7)"), "\"removed\" not reaching Dew: CSS sent to the frame never reached the other site's document", keptOutlineAfter)
      }

      s.test("an extension with no content scripts runs script and CSS in every frame of a WebKit page it has access to, as on a Chromium page: its site's, another site's and one inside that, in its world and the page's, a sandboxed one of its site included, each under one id; never in a frame it has no access to, a blank sandboxed one, or one that went elsewhere after Dew listed it",
             timeout: 180, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-every-frame-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        ctx.onCleanup { WebKitExtensionBridge.testAfterFrameListing = nil }
        await extensions.refresh()
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        try await ctx.waitUntil("Dew lists the probe", timeout: 10) { system.model.info(id) != nil }

        /// The fixture with each of its frames loaded.
        @MainActor func open(_ name: String, chromium: Bool = false) async throws -> any BrowserHandle {
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/every-frame.html", query: ["n": name], alt: chromium)
          ctx.expectEqual(page.pageEngine, chromium ? .chromium : .webkit, "\(name): the page's engine")
          for frame in ["same", "other", "inner", "denied", "sandboxed", "sandboxed-denied", "blob"] { try await loaded(page, frame) }
          return page
        }
        @MainActor func loaded(_ page: any BrowserHandle, _ frame: String) async throws {
          try await ctx.waitForJS(page, "JSON.parse(document.documentElement.dataset.befLoaded).includes('\(frame)')", timeout: 20)
        }
        /// The extension's click, with what to do; its answer.
        @MainActor func ask(_ page: any BrowserHandle, _ what: String) async throws -> JSONValue {
          _ = try await ctx.js(page, "(delete document.documentElement.dataset.befAnswer, document.documentElement.dataset.befRan = '[]', document.documentElement.dataset.befAsk = \(WebKitExtensionBridge.jsonString(what)), true)")
          system.togglePopup(id)
          let raw = try await ctx.waitForJS(page, "document.documentElement.dataset.befAnswer || ''", timeout: 20).string ?? ""
          return (try? JSONSerialization.jsonObject(with: Data(raw.utf8))).map { JSONValue(any: $0) } ?? .null
        }
        @MainActor func names(_ answer: JSONValue) -> [String] { (answer["frames"].array ?? []).compactMap { $0["name"].string }.sorted() }
        @MainActor func ids(_ answer: JSONValue) -> [String: Int] {
          Dictionary((answer["frames"].array ?? []).compactMap { f in f["name"].string.flatMap { n in f["frameId"].double.map { (n, Int($0)) } } },
                     uniquingKeysWith: { a, _ in a })
        }
        /// Every frame a script ran in by the page's own word, answered or not.
        @MainActor func ran(_ page: any BrowserHandle) async -> String {
          await ctx.sleep(0.3)  // a frame's word to the top page, which nothing waits for
          return (try? await ctx.js(page, "document.documentElement.dataset.befRan"))?.string ?? "-"
        }
        @MainActor func outlines(_ answer: JSONValue) -> [String: Bool] {
          Dictionary((answer["frames"].array ?? []).compactMap { f in f["name"].string.map { ($0, f["outline"].string == "rgb(4, 5, 6)") } },
                     uniquingKeysWith: { a, _ in a })
        }
        let main = #"{"op":"script","world":"MAIN"}"#, isolated = #"{"op":"script","world":"ISOLATED"}"#
        let reached = ["blob", "inner", "other", "same", "sandboxed", "top", "written"]

        // What Chromium does with the same page.
        let chromium = try await open("chromium", chromium: true)
        for (world, what) in [("MAIN", main), ("ISOLATED", isolated)] {
          let answer = try await ask(chromium, what)
          ctx.log("EVERY-FRAME|Chromium|\(world)|\(answer.brief(1500))")
          ctx.expect(Set(reached).isSubset(of: names(answer)) && !names(answer).contains { $0.contains("denied") }, "Chromium, \(world): the frames with access", "\(names(answer))")
        }

        let page = try await open("webkit")
        let inMain = try await ask(page, main)
        var said = await ran(page)
        ctx.log("EVERY-FRAME|WebKit|MAIN|\(inMain.brief(1500))|ran \(said)")
        ctx.expectEqual(names(inMain), reached, "the page's world: every frame with access, none other")
        ctx.expect(!said.contains("denied") && !said.contains("about:blank"), "the page's world: nothing ran without access or in a blank frame", said)
        let first = ids(inMain)
        ctx.expectEqual(first["top"], 0, "the top frame is 0")
        ctx.expectEqual(Set(first.values).count, first.count, "each frame has an id of its own")

        let inOwn = try await ask(page, isolated)
        said = await ran(page)
        ctx.log("EVERY-FRAME|WebKit|ISOLATED|\(inOwn.brief(1500))|ran \(said)")
        ctx.expectEqual(names(inOwn), (reached + ["about:blank"]).sorted(), "the extension's world: every frame with access, the page's blank one included, not the sandboxed one or the one inside the frame without access")
        ctx.expect(!said.contains("denied"), "the extension's world: nothing ran without access", said)
        ctx.expectEqual(said.components(separatedBy: "about:blank").count - 1, 1, "nothing ran in the blank frame whose origin it has no access to, or in the sandboxed one")
        for (name, frame) in first { ctx.expectEqual(ids(inOwn)[name], frame, "\(name): the same id once the extension's world is there") }
        for frame in inOwn["frames"].array ?? [] {
          let name = frame["name"].string ?? "-"
          ctx.expectEqual(frame["sender"]["frameId"].double, frame["frameId"].double, "\(name): its message to the worker comes from the same id")
          if name != "top" { ctx.expectEqual(frame["sender"]["documentId"].string, frame["documentId"].string, "\(name): and the same document") }
        }
        // A frame inside another names it as its parent, by the id it was given before it had said anything.
        let listed = try await ask(page, #"{"op":"frames"}"#)["frames"].array ?? []
        let parents = Dictionary(listed.compactMap { f in f["frameId"].double.flatMap { i in f["parentFrameId"].double.map { (Int(i), Int($0)) } } }, uniquingKeysWith: { a, _ in a })
        for (name, parent) in [("same", 0), ("other", 0), ("sandboxed", 0), ("inner", first["other"] ?? -2)] {
          ctx.expectEqual(first[name].flatMap { parents[$0] }, parent, "\(name): its parent's id")
        }
        if let inner = first["inner"] {
          let one = try await ask(page, #"{"op":"script","world":"ISOLATED","frameIds":[\#(inner)]}"#)
          ctx.expectEqual(names(one), ["inner"], "by its id: that frame alone")
        }
        if let document = inOwn["frames"].array?.first(where: { $0["name"].string == "inner" })?["documentId"].string {
          let one = try await ask(page, #"{"op":"script","world":"ISOLATED","documentIds":["\#(document)"]}"#)
          ctx.expectEqual(names(one), ["inner"], "by its document's id: that frame alone")
        }
        // CSS too: in and out of the same frames.
        _ = try await ask(page, #"{"op":"insertCSS"}"#)
        let styled = outlines(try await ask(page, isolated))
        ctx.expect(reached.allSatisfy { styled[$0] == true }, "insertCSS in every frame", "\(styled)")
        _ = try await ask(page, #"{"op":"removeCSS"}"#)
        let plain = outlines(try await ask(page, isolated))
        ctx.expect(reached.allSatisfy { plain[$0] == false }, "removeCSS in every frame", "\(plain)")

        // By the id a page-world call gave, where the extension has said nothing yet; and CSS in frames it never spoke from.
        let fresh = try await open("fresh")
        _ = try await ask(fresh, #"{"op":"insertCSS"}"#)
        let freshMain = try await ask(fresh, main)
        ctx.expect(reached.allSatisfy { outlines(freshMain)[$0] == true }, "insertCSS in frames the extension never spoke from", "\(outlines(freshMain))")
        if let other = ids(freshMain)["other"] {
          let one = try await ask(fresh, #"{"op":"script","world":"MAIN","frameIds":[\#(other)]}"#)
          ctx.expectEqual(names(one), ["other"], "by the id a call in the page's world gave")
        }

        // A frame that goes elsewhere between the listing and the script: nothing runs there, in either world.
        // A sandboxed one included, on a page the extension hasn't spoken from for its own world (there it's checked by
        // its address, not yet by a token).
        for (world, what, frame, anew) in [("MAIN", main, "same", false), ("ISOLATED", isolated, "other", false),
                                           ("MAIN", main, "sandboxed", false), ("ISOLATED", isolated, "sandboxed", true)] {
          let at = anew ? try await open("again") : fresh
          WebKitExtensionBridge.testAfterFrameListing = { listed in
            guard listed === at else { return }
            WebKitExtensionBridge.testAfterFrameListing = nil
            _ = try? await ctx.js(at, "(sendAway('\(frame)'), true)")
            _ = try? await ctx.waitForJS(at, "JSON.parse(document.documentElement.dataset.befLoaded).includes('away-\(frame)')", timeout: 20)
          }
          let answer = try await ask(at, what)
          said = await ran(at)
          let went = (try? await ctx.js(at, "JSON.parse(document.documentElement.dataset.befLoaded).includes('away-\(frame)')"))?.truthy ?? false
          ctx.log("EVERY-FRAME|\(frame) sent away after the listing|\(world)|\(answer.brief(1500))|ran \(said)")
          ctx.expect(went, "\(world): the frame was sent away after the listing")
          ctx.expect(!said.contains("away") && !names(answer).contains { $0.contains("away") }, "\(world): nothing ran where the frame went", said)
          ctx.expect(names(answer).contains("top"), "\(world): the rest still ran", "\(names(answer))")
        }

        // Frames another extension's content scripts named first: this one's script still reaches them, under the same ids.
        let second = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(second) }
        await extensions.refresh()
        try await ctx.waitUntil("the second probe in WebKit", timeout: 15) { host.statuses.first { $0.id == second }?.loaded == true }
        let shared = try await open("shared")
        try await ctx.waitForJS(shared, "document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
        // The other's document ids are never this one's to see.
        let besideMain = try await ask(shared, main)
        ctx.expectEqual(names(besideMain), reached, "the page's world, frames another extension named first")
        for frame in besideMain["frames"].array ?? [] where frame["name"].string != "top" {
          ctx.expect(frame["documentId"].string == nil, "\(frame["name"].string ?? "-"): no document id where only another extension has spoken")
        }
        let beside = try await ask(shared, isolated)
        ctx.log("EVERY-FRAME|beside another extension's content scripts|\(beside.brief(1500))")
        ctx.expect(Set(reached).isSubset(of: names(beside)), "frames another extension named first", "\(names(beside))")
        for frame in beside["frames"].array ?? [] {
          ctx.expectEqual(frame["sender"]["frameId"].double, frame["frameId"].double, "\(frame["name"].string ?? "-"): one id beside another extension")
        }
      }

      s.test("page-world script an extension injects runs on a WebKit page whose policy refuses eval: a file, one that ends in a promise, then a function with arguments, in the top frame and a subframe",
             timeout: 60, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-frame-scope-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        let (_, opened) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/main-world-csp.html", query: ["n": "main-world"])
        let webView = try ctx.unwrap(opened as? WebKitBrowserHandle, "a WebKit page").webView
        // Not `ctx.js`: it goes through the page's eval, which this page refuses.
        @MainActor func mark(_ name: String) async throws -> String {
          try await webView.evaluateJavaScript("document.documentElement.dataset.\(name) || ''", in: nil, contentWorld: .page) as? String ?? ""
        }
        try await ctx.waitUntil("the content script", timeout: 20) { try await mark("dewScopeProbe") == "yes" }
        ctx.expectEqual(try await mark("eval"), "refused", "the page's policy refuses eval")
        var answer = "null"
        try await ctx.waitUntil("the worker's answer", timeout: 30, poll: 0.25) {
          if answer == "null" {
            _ = try await webView.evaluateJavaScript("delete document.documentElement.dataset.dewMainWorld; window.postMessage({ dewMainWorldAsk: true }, '*'); 0",
                                                     in: nil, contentWorld: .page)
          }
          answer = try await mark("dewMainWorld")
          return !answer.isEmpty && answer != "null"
        }
        ctx.log("page-world script under a strict policy: \(answer)")
        let frame = #"null,"function ran",null,"function ran",null,1,"a file in parentheses, awaited","strict","in order",null,null"#
        ctx.expectEqual(answer, "[\(frame),\(frame)]",
                        "the files and the function ran in the top frame and the subframe, and the file that ends in a promise answered nothing; run again, its const threw before any of it ran, which answered nothing and the next file still ran; a page node answered nothing; a file in parentheses was awaited; a directive after comments counted; a call that didn't wait for the one before it ran after it; a file that would close its wrapper didn't run")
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

      s.test("a WebKit page freed in place keeps its extensions: its stand-in's document goes with the page's, at the address the page keeps; shown again, the content script runs in its next document and the stand-in follows its title and address",
             timeout: 150, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        guard app.runtime.keepsHistoryWhenFreeing else { try ctx.envBlocked("this engine can't free pages in place") }
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        let address = f.url("/extension-matrix/light.html", ["n": "freed-a"])
        let tree = try await ctx.workspace(d, "WebKit freed extensions", tree: [("page", []), ("other", [])],
                                           urls: [address, f.url("/nav/a.html", ["n": "freed-other"], alt: true)])
        try await ctx.clickRow(d, w, tree["page"])
        let b = try await ctx.readyBrowser(d, w, tree["page"], fixtureReady: false, timeout: 30)
        let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap { app.library.tab(withID: $0) }, "page tab")
        let page = try ctx.unwrap(b as? WebKitBrowserHandle, "a WebKit page")
        @MainActor func probed() async throws {
          try await ctx.waitForJS(b, "location.search.includes('n=freed-a') && document.readyState !== 'loading' "
                                    + "&& document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
        }
        try await probed()
        let standIn = try ctx.unwrap(WebKitExtensionBridge.shared.standIn(for: page), "its stand-in")
        try await ctx.waitUntil("its stand-in has the page's address", timeout: 15) {
          standIn.state.url?.absoluteString == address.absoluteString
        }
        _ = try await ctx.js(standIn, "(window.__freedMark = true, true)")

        try await ctx.clickRow(d, w, tree["other"])
        _ = try await ctx.readyBrowser(d, w, tree["other"], fixtureReady: false, timeout: 30)
        try await ctx.waitUntil("the WebKit page hidden", timeout: 5) { !app.runtime.visibleTabIDs.contains(tab.id) }
        ctx.expect(app.runtime.discard(tab), "the hidden WebKit page is freed in place")
        ctx.expect(page.webView.url == nil, "its document went (a new, empty web view)")
        // The stand-in's document goes too (what the extension had open in it closes), at the address the page keeps.
        try await ctx.waitUntil("its stand-in's document went", timeout: 15) {
          (try? await ctx.js(standIn, "window.__freedMark === true ? 'old' : 'new'"))?.string == "new"
        }
        ctx.expect(WebKitExtensionBridge.shared.standIn(for: page) === standIn, "the same stand-in")
        ctx.expectEqual(standIn.state.url?.absoluteString, address.absoluteString, "at the address the page keeps")

        try await ctx.clickRow(d, w, tree["page"])
        try await ctx.waitUntil("it loads again where it was", timeout: 20) {
          !tab.liveState.isDiscarded && b.state.url?.query()?.contains("freed-a") == true && !b.state.isLoading
        }
        try await probed()
        // Its new web view's title and History API address reach the stand-in, as before it was freed.
        _ = try await ctx.js(b, "(document.title = 'Freed and back', history.replaceState(null, '', location.pathname + '?n=freed-a&same=1'), true)")
        try await ctx.waitUntil("the stand-in follows its title and address", timeout: 15) {
          standIn.state.title == "Freed and back" && standIn.state.url?.query()?.contains("same=1") == true
        }
        _ = ctx.capture(w, "webkit-extension-bridge/freed-in-place")
      }

      s.test("with WebKit for everything, a page that goes to the Chrome Web Store and back leaves no stand-in behind: the store opens in Chromium and the WebKit page's stand-in goes; back in WebKit, the page has one again, and none once it closes",
             timeout: 150, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let library = app.library
        let choice = library.defaultPagePreference.engine
        library.defaultPagePreference.engine = .webkit  // Websites › Default settings › Engine: WebKit
        ctx.onCleanup { library.defaultPagePreference.engine = choice }
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        // An address no list sends to WebKit: it's there by the default alone.
        let tree = try await ctx.workspace(d, "WebKit for everything", tree: [("page", [])],
                                           urls: [f.url("/extension-matrix/light.html", ["n": "store-a"], alt: true)])
        try await ctx.clickRow(d, w, tree["page"])
        let b = try await ctx.readyBrowser(d, w, tree["page"], fixtureReady: false, timeout: 30)
        let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap { app.library.tab(withID: $0) }, "page tab")
        let page = try ctx.unwrap(b as? WebKitBrowserHandle, "a WebKit page: WebKit for everything")
        let bridge = WebKitExtensionBridge.shared
        try await ctx.waitUntil("its stand-in", timeout: 15) { bridge.standIn(for: page) != nil }
        let standIns = bridge.standInCount

        // The store: a fixture page the store's rule counts as the store's, on another site than the page (what Google
        // answers, a consent page first in some places, isn't this test's).
        EngineRouter.e2eExtensionStore = { $0.query()?.contains("n=webstore") == true }
        ctx.onCleanup { EngineRouter.e2eExtensionStore = nil }
        b.load(f.url("/extension-matrix/light.html", ["n": "webstore"]))
        try await ctx.waitUntil("the store opens in Chromium", timeout: 30) {
          let now = app.runtime.browser(for: tab)
          return now?.pageEngine == .chromium && now?.state.url?.query()?.contains("n=webstore") == true
        }
        try await ctx.waitUntil("the WebKit page's stand-in went with it", timeout: 15) { bridge.standInCount == standIns - 1 }

        app.runtime.goBack(tab)
        try await ctx.waitUntil("Back is the page, in WebKit again", timeout: 30) {
          let now = app.runtime.browser(for: tab)
          return now?.pageEngine == .webkit && now?.state.url?.query()?.contains("store-a") == true && now?.state.isLoading == false
        }
        let back = try ctx.unwrap(app.runtime.browser(for: tab) as? WebKitBrowserHandle, "the WebKit page")
        try await ctx.waitUntil("its stand-in", timeout: 15) { bridge.standIn(for: back) != nil }
        _ = await ctx.poll(timeout: 2) { bridge.standInCount != standIns }
        ctx.expectEqual(bridge.standInCount, standIns, "no stand-in left over: one for the page, as before it left")

        // Closed, the page's stand-in goes with it.
        app.commandSystem?.env.context.closeTab(tab.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false)
        _ = await ctx.poll(timeout: 5) { bridge.standInCount == standIns - 1 }
        ctx.expectEqual(bridge.standInCount, standIns - 1, "none left once the page is closed")
      }

      s.test("with WebKit for everything, a WebKit page an extension sends to New Tab is a New Page over a Chromium tab and Back returns to it; an extension used on a New Page gets a Chromium tab, and what's typed there opens in WebKit",
             timeout: 150, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let library = app.library
        let choice = library.defaultPagePreference.engine
        library.defaultPagePreference.engine = .webkit  // Websites › Default settings › Engine: WebKit
        ctx.onCleanup { library.defaultPagePreference.engine = choice }
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        let address = f.url("/extension-matrix/light.html", ["n": "to-new-tab"], alt: true)
        let tree = try await ctx.workspace(d, "WebKit to New Tab", tree: [("page", [])], urls: [address])
        try await ctx.clickRow(d, w, tree["page"])
        let page = try await ctx.readyBrowser(d, w, tree["page"], fixtureReady: false, timeout: 30)
        ctx.expectEqual(page.pageEngine, .webkit, "a WebKit page")
        let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap { app.library.tab(withID: $0) }, "page tab")
        _ = try await ctx.js(page, "(window.__bppOld = true, true)")
        page.reload(ignoringCache: false)
        try await ctx.waitForJS(page, "!window.__bppOld && document.readyState !== 'loading' && document.documentElement.dataset.bppProbe === '\"top\"'",
                                timeout: 15)
        _ = try await ctx.js(page, "(window.postMessage({bpp: 'tabCall', v: {call: 'navigate', url: 'chrome://newtab/'}}, '*'), true)")
        try await ctx.waitUntil("New Page over a Chromium tab", timeout: 15) {
          tab.isNewPage && app.runtime.browser(for: tab)?.pageEngine == .chromium
        }
        await ctx.sleep(0.8)
        ctx.expect(tab.isNewPage && tab.title == nil && tab.faviconURL == nil, "nothing of the page left in its row")
        ctx.capture(w, "webkit page sent to new tab")
        app.runtime.goBack(tab)
        try await ctx.waitUntil("Back: the page, in WebKit", timeout: 30) {
          tab.url == address && app.runtime.browser(for: tab)?.pageEngine == .webkit
        }

        let fresh = try ctx.unwrap(app.actions.newPage(openCommandBar: false), "a New Page")
        ctx.onCleanup { if !fresh.liveState.pendingDeletion { app.actions.removeTab(fresh, canUndo: false) } }
        try await ctx.waitUntil("New Page in front", timeout: 5) { app.focusedTab === fresh }
        let system = try ctx.unwrap(app.extensions, "extensions")
        ctx.onCleanup { system.closePopup() }
        system.togglePopup(id)
        try await ctx.waitUntil("a tab for the extension", timeout: 8) { app.runtime.browser(for: fresh) != nil }
        ctx.expectEqual(app.runtime.browser(for: fresh)?.pageEngine, .chromium, "Chromium's: extensions run there")
        let typed = f.url("/extension-matrix/light.html", ["n": "typed-new-page"], alt: true)
        app.navigate(tabID: fresh.id, to: typed)
        try await ctx.waitUntil("typed: in WebKit, as pages open there", timeout: 30) {
          let now = app.runtime.browser(for: fresh)
          return now?.pageEngine == .webkit && now?.state.url == typed && now?.state.isLoading == false
        }
      }

      s.test("a stand-in whose renderer ends comes back in place: every WebKit page's message, its worker's tab message and a script work again under the same tab id, with no page touched",
             timeout: 240, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        // The renderers before the stand-ins: a stand-in's is one made since (extensions' own are left out).
        let renderers = { Set(E2EProcess.snapshot().processes.filter { $0.type == "renderer" && !E2EProcess.arguments(of: $0.pid).contains("--extension-process") }.map(\.pid)) }
        let r0 = renderers()
        let (_, first) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "revive-1"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        _ = try await ctx.js(first, "(window.__bppOld = true, true)")
        first.reload(ignoringCache: false)
        try await ctx.waitForJS(first, "!window.__bppOld", timeout: 15)
        var pages = [first]
        for n in 2...3 { pages.append(try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "revive-\(n)"]).1) }
        let webkit = try pages.map { try ctx.unwrap($0 as? WebKitBrowserHandle, "a WebKit page") }
        for page in pages {
          try await ctx.waitForJS(page, "document.readyState !== 'loading' && document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 15)
        }
        /// The probe's call `op` from `page`'s content script, and its answer.
        @MainActor func call(_ page: any BrowserHandle, _ op: String) async throws -> JSONValue {
          let key = op == "ping" ? "bppPong" : "bpp_" + op
          _ = try await ctx.js(page, "(delete document.documentElement.dataset.\(key), delete document.documentElement.dataset.bppError, window.postMessage({bpp: '\(op)', n: 1}, '*'), true)")
          let raw = try await ctx.waitForJS(page, "document.documentElement.dataset.\(key) || (document.documentElement.dataset.bppError ? JSON.stringify({error: document.documentElement.dataset.bppError}) : '')", timeout: 15).string ?? ""
          return (try? JSONSerialization.jsonObject(with: Data(raw.utf8))).map { JSONValue(any: $0) } ?? .null
        }
        /// Each page's tab id, and whether its worker's tab message and a script reach it.
        @MainActor func reach(_ label: String) async throws -> [Int] {
          var tabs: [Int] = []
          for (i, page) in pages.enumerated() {
            let pong = try await call(page, "ping")
            let who = try await call(page, "whoami")
            let exec = try await call(page, "exec")
            let tab = pong["tabId"].int ?? -1
            ctx.expect(tab > 0, "\(label): page \(i + 1)'s message reaches the worker with its tab", pong.brief())
            ctx.expect(who["answer"].string == "content script", "\(label): page \(i + 1) hears its worker's tab message", who.brief())
            ctx.expect(exec["results"][0]["result"].string?.isEmpty == false, "\(label): a script runs on page \(i + 1)", exec.brief())
            tabs.append(tab)
          }
          return tabs
        }
        let before = try await reach("before")
        let standIns = webkit.compactMap { WebKitExtensionBridge.shared.standIn(for: $0) }
        ctx.expectEqual(standIns.count, 3, "each page has its stand-in")
        // Each stand-in's renderer ends (DevTools' Page.crash; on an engine that refuses that, its process is killed).
        // Read from the bridge's own count: the stand-in loads again at once, which clears the browser's crashed mark.
        let bridge = WebKitExtensionBridge.shared
        let ended = { webkit.allSatisfy { bridge.standInRendererEnds(for: $0).ended > 0 } }
        let crashStart = Date().addingTimeInterval(-1)
        defer { ctx.runner.acknowledgeRendererCrashes(from: crashStart, to: Date().addingTimeInterval(25)) }
        for (i, handle) in standIns.enumerated() where bridge.standInRendererEnds(for: webkit[i]).ended == 0 {
          Task { @MainActor in _ = await DewEngineBootstrap.devTools(handle, method: "Page.crash", params: nil) }
          _ = await ctx.poll(timeout: 3) { bridge.standInRendererEnds(for: webkit[i]).ended > 0 }
        }
        if !ended() {
          let ours = renderers().subtracting(r0)
          ctx.log("Page.crash didn't end every stand-in's renderer: killing \(ours.count) renderers")
          for pid in ours { kill(pid, SIGKILL) }
        }
        try await ctx.waitUntil("every stand-in's renderer ended", timeout: 15) { ended() }
        // Back with no page touched: what an extension sends a tab finds it again on its own.
        try await ctx.waitUntil("every stand-in back", timeout: 30) {
          webkit.allSatisfy { bridge.isStandInReady(for: $0) && !bridge.standInRendererEnds(for: $0).down }
        }
        ctx.log("renderer ends: \(webkit.map { bridge.standInRendererEnds(for: $0).ended })")
        for (i, page) in webkit.enumerated() {
          ctx.expect(WebKitExtensionBridge.shared.standIn(for: page) === standIns[i], "page \(i + 1) keeps its stand-in")
        }
        let after = try await reach("after")
        ctx.expectEqual(after, before, "each page's tab id is the one it had")
        ctx.log("bridge: \(webkit.map { WebKitExtensionBridge.shared.debugState(for: $0) }.joined(separator: " | "))")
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
        _ = await ctx.poll(timeout: 1) {
          for target in [shared, hidden] as [any BrowserHandle] where (try? await ctx.js(target, "document.documentElement.dataset.bppChanged || ''"))?.string != "\"local:from-shared\"" {
            return true
          }
          return false
        }
        for (target, name) in [(shared, "the shared page"), (hidden, "the private page")] as [(any BrowserHandle, String)] {
          ctx.expectEqual(try await ctx.js(target, "document.documentElement.dataset.bppChanged || ''").string, "\"local:from-shared\"",
                          "the separate profile's change didn't reach \(name)")
        }

        // An account's close (its switch): every WebKit page closes, and its stand-in with it.
        ctx.expect(bridge.standInCount > 0, "stand-ins before")
        await engine.closeAccountProfiles()
        ctx.expectEqual(bridge.standInCount, 0, "none after the account's pages closed")
      }

      s.test("an extension's pause for one tab that is a WebKit page: left out (WebKit can't keep it to that tab), and Dew says so once, on that page, as a toast; a narrower rule for the tab says nothing",
             timeout: 150, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-state-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "tab-pause"])
        ctx.expectEqual(page.pageEngine, .webkit, "a listed page: WebKit")
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitForJS(page, "document.documentElement.dataset.dewStateProbe === 'yes'", timeout: 15)
        for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
        let toastID = "webkit.tabPause.\(id)"
        @MainActor func ask(_ value: String) async throws {
          _ = try await ctx.js(page, "(delete document.documentElement.dataset.dewTabPauseSet, window.postMessage({ dewTabPause: \(value) }, '*'), true)")
          let set = try await ctx.waitForJS(page, "document.documentElement.dataset.dewTabPauseSet || ''", timeout: 15).string ?? ""
          ctx.log("TAB-PAUSE|asked \(value)|\(set)")
        }
        // A rule for this tab narrower than a pause: left out, nothing said.
        try await ask("'narrow'")
        _ = await ctx.poll(timeout: 4) { app.toasts.toasts.contains { $0.id == toastID } }
        ctx.expect(!app.toasts.toasts.contains { $0.id == toastID }, "a narrower rule for the tab: no toast")
        try await ask("false")
        // The pause: told on the page, once.
        try await ask("true")
        try await ctx.waitUntil("Dew's toast", timeout: 20) { app.toasts.toasts.contains { $0.id == toastID } }
        // Kept up for the captures (it goes by itself otherwise).
        if var kept = app.toasts.toasts.first(where: { $0.id == toastID }) {
          kept.sticky = true
          app.toasts.dismiss(id: toastID)
          _ = app.toasts.post(kept)
        }
        let toast = try ctx.unwrap(app.toasts.toasts.first { $0.id == toastID }, "the toast")
        ctx.log("TAB-PAUSE|toast|\(toast.title)|\(toast.text)")
        ctx.expectEqual(toast.title, "Can't pause just this tab", "its title")
        ctx.expect(toast.text.hasPrefix("Dew Bridge State Probe can't pause one tab"), "names the extension", toast.text)
        // A 2x run (`DEW_E2E_PIXEL_2X=1`): the captures from the host's Retina screen.
        if PixelScreen.wantsTwoX { try await PixelScreen.moveToTwoX(w, ctx) }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
          w.appearance = NSAppearance(named: appearance)
          try await UISuites().waitAppearance(ctx, in: w, dark: appearance == .darkAqua)
          _ = ctx.capture(w, "webkit-extension-bridge/tab-pause-toast-\(appearance == .aqua ? "light" : "dark")")
        }
        w.appearance = nil
        let refused = "\((host.relayAnswerHistory[id] ?? []).compactMap { ($0["report"] as? [String: Any])?["refusals"] })"
        ctx.expect(refused.contains("77"), "the pause rule left out", refused)
        app.toasts.dismiss(id: toastID)
        // Again: not told twice for the same page.
        try await ask("false")
        try await ask("true")
        _ = await ctx.poll(timeout: 4) { app.toasts.toasts.contains { $0.id == toastID } }
        ctx.expect(!app.toasts.toasts.contains { $0.id == toastID }, "told once for the page")
        try await ask("false")
      }

      s.test("rules and content scripts an extension sets up at run time reach its WebKit pages: a dynamic rule, a session rule, a ruleset turned on, a static rule turned off and a registered content script (with Dew's shim), and they go when it takes them back",
             timeout: 180, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-state-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "state"])
        ctx.expectEqual(page.pageEngine, .webkit, "a listed page: WebKit")
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        /// What the page sees now: each rule's request (blocked or loaded), and the registered script (ran, its answer).
        @MainActor func look(_ target: any BrowserHandle) async throws -> JSONValue {
          _ = try await ctx.js(target, """
            (window.__dewState = null, (async () => { const out = {};
              for (const what of ['dynamic', 'session', 'ruleset', 'static']) {
                try { await fetch('/drm/plain.html?dew-state=' + what + '&t=' + Date.now()); out[what] = 'loaded'; } catch (e) { out[what] = 'blocked'; }
              }
              out.registered = document.documentElement.dataset.dewRegistered || 'no';
              out.reply = document.documentElement.dataset.dewRegisteredReply || '';
              return JSON.stringify(out); })().then((v) => { window.__dewState = v; }), true)
            """)
          let raw = try await ctx.waitForJS(target, "window.__dewState", timeout: 15).string ?? ""
          return (try? JSONSerialization.jsonObject(with: Data(raw.utf8))).map { JSONValue(any: $0) } ?? .null
        }
        /// A new document of the page (a registered script runs in documents loaded after it), looked at.
        @MainActor func fresh(_ target: any BrowserHandle) async throws -> JSONValue {
          _ = try await ctx.js(target, "(window.__dewOld = true, true)")
          target.reload(ignoringCache: true)
          try await ctx.waitForJS(target, "!window.__dewOld && document.readyState === 'complete' && document.documentElement.dataset.dewStateProbe === 'yes'",
                                  timeout: 15)
          return try await look(target)
        }
        @MainActor func set(_ state: String) async throws {
          _ = try await ctx.js(page, "(delete document.documentElement.dataset.dewStateSet, window.postMessage({dewState: '\(state)'}, '*'), true)")
          let answer = try await ctx.waitForJS(page, "document.documentElement.dataset.dewStateSet || ''", timeout: 20).string ?? ""
          ctx.expect(answer.contains("\"ok\":true"), "the worker set it \(state)", answer)
        }
        let before = try await fresh(page)
        ctx.log("before: \(before.brief())")
        ctx.expect(["dynamic", "session", "ruleset"].allSatisfy { before[$0].string == "loaded" } && before["static"].string == "blocked"
                   && before["registered"].string == "no",
                   "nothing set up yet", before.brief())

        // Set up in Chromium: each reaches the WebKit page.
        try await set("on")
        // Measured: whether WebKit runs a newly registered script in the document already open (Chrome runs it only in
        // documents loaded after).
        var inOpen = "-"
        _ = await ctx.poll(timeout: 5) {
          inOpen = (try? await ctx.js(page, "document.documentElement.dataset.dewRegistered || 'no'"))?.string ?? "-"
          return inOpen != "no" && inOpen != "-"
        }
        ctx.log("REGISTERED-IN-OPEN-DOCUMENT|WebKit: \(inOpen)")
        var on: JSONValue = .null
        do {
          try await ctx.waitUntil("the WebKit page has what the extension set up", timeout: 30, poll: 1) {
            on = (try? await fresh(page)) ?? .null
            return ["dynamic", "session", "ruleset"].allSatisfy { on[$0].string == "blocked" } && on["static"].string == "loaded"
              && on["registered"].string == "ran"
              && on["reply"].string?.contains("\"ok\":true") == true
          }
        } catch {
          ctx.log("WebKit page: \(on.brief()); the relay's answer \(host.relayAnswers[id].map { "\($0)" } ?? "none")")
          throw error
        }
        ctx.log("set up: \(on.brief()); the relay's answer \(host.relayAnswers[id].map { "\($0)" } ?? "none")")
        let refused = (host.relayAnswers[id]?["report"] as? [String: Any])?["refused"] as? [String: Any] ?? [:]
        ctx.expect(refused.values.allSatisfy { ($0 as? NSNumber)?.intValue == 0 }, "the relay refused no rule", "\(refused)")
        // The same on a Chromium page (what the WebKit page is compared with).
        let (_, chromium) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "state-c"], alt: true)
        ctx.expectEqual(chromium.pageEngine, .chromium, "the other origin: Chromium")
        let there = try await fresh(chromium)
        ctx.log("Chromium page: \(there.brief())")
        for what in ["dynamic", "session", "ruleset", "static", "registered"] {
          ctx.expectEqual(on[what].string, there[what].string, "\(what): the WebKit page as the Chromium page")
        }

        // Taken back in Chromium: they go from the WebKit page too.
        try await set("off")
        var off: JSONValue = .null
        try await ctx.waitUntil("the WebKit page no longer has them", timeout: 30, poll: 1) {
          off = (try? await fresh(page)) ?? .null
          return ["dynamic", "session", "ruleset"].allSatisfy { off[$0].string == "loaded" } && off["static"].string == "blocked"
            && off["registered"].string == "no"
        }
        ctx.log("taken back: \(off.brief())")
      }

      s.test("a WebKit page open before the extension loads: an extension covering open tabs itself as it installs (scripting.executeScript from its worker) runs there, gets the script's result back, and the script reaches the worker; the content scripts WebKit puts into the page talk to the extension's Chromium copy through Dew's shim (macOS 26 on; on macOS 15, as in Chrome, from the page's next load), none to WebKit's own runtime",
             timeout: 120, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "before-load"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        let extensions = ctx.engine.extensions
        let address = try ctx.unwrap((page as? WebKitBrowserHandle)?.webView.url?.absoluteString, "the page's address")
        /// The page's own world: what extension namespaces it has (WebKit's own `browser` for web pages, if any, by its
        /// keys), Dew's shim or namespace stand-in, and whose `requestIdleCallback` it has: WebKit's own, or none, never the
        /// shim's (an extension already in WebKit may have run the shim in the page before this reads it, so `before` can't
        /// tell).
        let pageWorldScript = "JSON.stringify({ chrome: typeof chrome, browser: typeof browser, browserKeys: typeof browser === 'object' && browser ? Object.keys(browser).sort() : [], runtimeKeys: typeof browser === 'object' && browser && browser.runtime ? Object.keys(browser.runtime).sort() : [], shim: typeof __dewBridge, namespace: typeof __dewNamespace, idle: typeof requestIdleCallback !== 'function' ? typeof requestIdleCallback : /\\[native code\\]/.test(Function.prototype.toString.call(requestIdleCallback)) ? 'native' : 'not native' })"
        let pageWorldBefore = try await ctx.js(page, pageWorldScript).string ?? "-"
        // An extension that covers the tabs open as it installs itself (as password managers and blockers do): its worker
        // injects a script into each, gets its result, and the script messages the worker.
        let covering = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-open-tabs-probe"))
        ctx.onCleanup { try? await extensions.uninstall(covering) }
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the probes in WebKit", timeout: 20) { [id, covering].allSatisfy { p in host.statuses.contains { $0.id == p && $0.loaded } } }
        let ran = try await ctx.waitForJS(page, "document.documentElement.dataset.botRan || ''", timeout: 30).string ?? ""
        let result = try await ctx.waitForJS(page, "document.documentElement.dataset.botResult || ''", timeout: 30).string ?? ""
        let covered = try await ctx.waitForJS(page, "document.documentElement.dataset.botAnswer || ''", timeout: 30).string ?? ""
        ctx.log("OPEN-PAGE|macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)|executeScript as it installs: ran \(ran), its result back \(result), the script's message \(covered)")
        ctx.expectEqual(ran, "yes", "the worker's executeScript ran on the open WebKit page")
        let returned = (try? JSONSerialization.jsonObject(with: Data(result.utf8))) as? [String]
        ctx.expectEqual(returned ?? [], [address], "the injected script's result (the page's address) came back to the worker")
        let coveredJSON = (try? JSONSerialization.jsonObject(with: Data(covered.utf8))) as? [String: Any] ?? [:]
        let answer = coveredJSON["answer"] as? [String: Any] ?? [:]
        ctx.expect(answer["ok"] as? Bool == true && answer["tabUrl"] as? String == address, "the injected script's message reached the worker, from the page's tab", covered)
        // What its namespace said: as WebKit gives a world it set up (the copy's id and base address, its manifest, its
        // locale's messages, a page that isn't private).
        let namespace = coveredJSON["namespace"] as? [String: Any] ?? [:]
        let base = try ctx.unwrap(host.context(for: covering)?.baseURL, "the copy's base address")
        ctx.expectEqual(namespace["id"] as? String, covering, "runtime.id in the injected script")
        ctx.expectEqual(namespace["url"] as? String, base.appending(path: "cover.js").absoluteString, "runtime.getURL: the copy's base address")
        ctx.expectEqual(namespace["name"] as? String, "Dew Bridge Open Tabs Probe", "runtime.getManifest")
        ctx.expectEqual(namespace["greeting"] as? String, "Hello, Dew!", "i18n.getMessage with a placeholder")
        ctx.expectEqual(namespace["incognito"] as? Bool, false, "extension.inIncognitoContext on a page that isn't private")
        // The page's own world sees none of it.
        let pageWorld = try await ctx.js(page, pageWorldScript).string ?? "-"
        ctx.log("OPEN-PAGE|the page's own world before the extensions loaded: \(pageWorldBefore); after the injection: \(pageWorld)")
        ctx.expectEqual(pageWorld, pageWorldBefore, "the page's own world as before the extensions loaded: nothing of theirs or of Dew's in it")
        ctx.expect(pageWorld.contains(#""shim":"undefined""#) && pageWorld.contains(#""namespace":"undefined""#) && !pageWorld.contains(#""idle":"not native""#),
                   "no shim, namespace stand-in or the shim's requestIdleCallback in the page's own world", pageWorld)
        // The content scripts WebKit put into the page as the extension loaded. macOS 15 gives them no extension API there;
        // as in Chrome, they reach it at the page's next load.
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 26 {
          try await ctx.waitForJS(page, "document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
          _ = try? await ctx.js(page, "(delete document.documentElement.dataset.bppPong, delete document.documentElement.dataset.bppError, window.postMessage({bpp: 'ping', v: 1, n: 1}, '*'), true)")
          let before = await WebKitExtensionMatrixE2ESuites.poll(8) { ((try? await ctx.js(page, "document.documentElement.dataset.bppPong || document.documentElement.dataset.bppError || ''"))?.string ?? "").isEmpty == false }
          ctx.log("OPEN-PAGE|macOS 15: the open page's content script before a reload: \(before ? ((try? await ctx.js(page, "document.documentElement.dataset.bppPong || document.documentElement.dataset.bppError"))?.string ?? "-") : "no answer")")
          _ = try await ctx.js(page, "(window.__bppOld = true, true)")
          page.reload(ignoringCache: false)
          try await ctx.waitForJS(page, "!window.__bppOld && document.readyState !== 'loading' && document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 15)
        } else {
          try await ctx.waitForJS(page, "document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
        }
        let pong = try await Self.ask(ctx, page, "ping", "'before-load'", key: "bppPong", timeout: 20)
        ctx.log("the page's ping: \(pong.brief())")
        ctx.expect(pong.brief().contains("before-load"), "Chromium's worker answered the page's content script", pong.brief())
        let errors = (host.context(for: id)?.errors ?? []).map(\.localizedDescription)
        ctx.expect(errors.allSatisfy { !$0.contains("runtime.") && !$0.contains("Tab not found") }, "no call reached WebKit's own runtime",
                   errors.joined(separator: " | "))
      }

      s.test("webNavigation.getAllFrames for a WebKit page's tab lists its frames as for the same page on Chromium (each one's address and parent), nested frames and a frame the page writes itself (about:blank) included",
             timeout: 120, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        for fixture in ["framed", "framed-nested"] {
        var seen: [String: [String]] = [:]
        for alt in [true, false] {
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/\(fixture).html", query: ["n": "frames-\(alt ? "c" : "w")"], alt: alt)
          try await ctx.waitForJS(page, "document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
          // Every frame listed, and the list the same on three asks in a row.
          var last: [String] = [], same = 0
          _ = await ctx.poll(timeout: 6, interval: 0.25) {
            let urls = ((try? await Self.ask(ctx, page, "frames", key: "bppFrames", timeout: 20))?["frames"].array ?? []).compactMap { $0["url"].string }.sorted()
            same = urls == last ? same + 1 : 0
            last = urls
            return urls.count >= (fixture == "framed" ? 2 : 5) && same >= 2
          }
          let frames = try await Self.ask(ctx, page, "frames", key: "bppFrames", timeout: 20)
          ctx.log("FRAMES|\(alt ? "Chromium" : "WebKit")|\(frames.brief())")
          // Each frame by its path and its parent's (the two engines' pages are on different origins, their ids differ).
          let list = frames["frames"].array ?? []
          let paths = Dictionary(list.compactMap { f in f["frameId"].double.map { (Int($0), Self.path(f["url"].string)) } }, uniquingKeysWith: { a, _ in a })
          seen[alt ? "Chromium" : "WebKit"] = list.map { f in
            "\(Self.path(f["url"].string)) in \(f["parentFrameId"].double.map { paths[Int($0)] ?? "-" } ?? "-")"
          }.sorted()
        }
        ctx.expectEqual(seen["WebKit"] ?? [], seen["Chromium"] ?? [], "\(fixture): the WebKit page's frames as the Chromium page's")
        ctx.expect((seen["WebKit"] ?? []).count >= (fixture == "framed" ? 2 : 5), "\(fixture): its frames are listed", "\(seen["WebKit"] ?? [])")
        }
      }

      s.test("an extension's popup over a WebKit page whose load failed (connection refused, no such host, stopped partway) has the page as its tab, at the address Dew's tab has (WebKit keeps the document it had; Chromium's tab is at the failed address, an error page)",
             timeout: 240, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        try await ctx.waitUntil("Dew lists the probe", timeout: 10) { system.model.info(id) != nil }
        let fixtures = try ctx.unwrap(ctx.fixtures, "fixtures")
        let slow = fixtures.url("/slow", ["ms": "8000", "n": "stopped"], alt: false)
        let kinds: [(name: String, url: URL, stop: Bool)] = [
          // A port nothing listens on (free a moment ago), not one WebKit refuses to use (port 1 is on its list of restricted
          // ports: macOS 15 and 26 then put the page at about:blank, a different case).
          ("connection refused", try ctx.unwrap(URL(string: "http://127.0.0.1:\(Self.closedPort())/refused"), "address"), false),
          ("no such host", try ctx.unwrap(URL(string: "http://dew-no-such-host.invalid/"), "address"), false),
          ("stopped partway", slow, true),
        ]
        /// The probe popup's current tab over the page in front.
        @MainActor func popupTab() async -> JSONValue {
          system.togglePopup(id)
          defer { if system.popup?.extensionID == id { system.closePopup() } }
          guard await WebKitExtensionMatrixE2ESuites.poll(15, { system.popup?.extensionID == id && system.popup?.handle != nil }),
                let popup = system.popup?.handle else { return .string("no popup") }
          var raw = ""
          _ = await WebKitExtensionMatrixE2ESuites.poll(15) {
            raw = (try? await ctx.js(popup, "document.documentElement.dataset.bppPopup || ''"))?.string ?? ""
            return raw.contains("scriptError") || raw.contains("title") || raw.contains("error")
          }
          return JSONValue.parse(raw)
        }
        for kind in kinds {
          var seen: [String: JSONValue] = [:]
          var webkitAddress = ""
          for alt in [true, false] {
            let listed = DRMRouteMatcher.e2eHosts
            DRMRouteMatcher.e2eHosts = alt ? [] : listed.union(["dew-no-such-host.invalid", "127.0.0.1"])
            defer { DRMRouteMatcher.e2eHosts = listed }
            let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "failed-\(alt ? "c" : "w")"], alt: alt)
            try await ctx.waitForJS(page, "document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
            page.load(kind.url)
            /// The stand-in (a WebKit page's) at the page's address.
            @MainActor func standInFollows() -> Bool {
              (page as? WebKitBrowserHandle).map { WebKitExtensionBridge.shared.standIn(for: $0)?.state.url == page.state.url } ?? true
            }
            if kind.stop {
              await ctx.sleep(0.5)  // scenario: stopped partway through the slow page's load
              page.stopLoading()
              _ = await ctx.poll(timeout: 2) { !page.state.isLoading && standInFollows() }
            } else {
              _ = await ctx.poll(timeout: 4) { page.state.lastError != nil && !page.state.isLoading && standInFollows() }
            }
            let engine = alt ? "Chromium" : "WebKit"
            if !alt { webkitAddress = page.state.url?.absoluteString ?? "" }
            ctx.log("FAILED-LOAD|\(kind.name)|\(engine)|page \(page.pageEngine) at \(page.state.url?.absoluteString ?? "-")|stand-in \((page as? WebKitBrowserHandle).map { WebKitExtensionBridge.shared.standIn(for: $0)?.state.url?.absoluteString ?? "none" } ?? "-")")
            seen[engine] = await popupTab()
            ctx.log("FAILED-LOAD|\(kind.name)|\(engine) popup: \(seen[engine]!.brief())")
          }
          let chromium = seen["Chromium"] ?? .null, webkit = seen["WebKit"] ?? .null
          ctx.expect(webkit["tab"].truthy, "\(kind.name): the popup over the WebKit page has a tab, as over the Chromium page (\(chromium["tab"].truthy))", webkit.brief())
          ctx.expectEqual(webkit["url"].string ?? "", webkitAddress, "\(kind.name): at the address Dew's tab has")
          ctx.log("FAILED-LOAD|\(kind.name)|Chromium's tab at \(chromium["url"].string ?? "-")\(chromium["scriptError"].string.map { " (\($0))" } ?? ""), the WebKit page's at \(webkit["url"].string ?? "-")")
        }
      }

      s.test("webNavigation events for a WebKit page's frame as for a Chromium page's: one added, then navigated, then removed (then not listed)",
             timeout: 150, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        var events: [String: [String]] = [:]
        for alt in [true, false] {
          let engine = alt ? "Chromium" : "WebKit"
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "nav-\(alt ? "c" : "w")"], alt: alt)
          try await ctx.waitForJS(page, "document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
          _ = try await Self.ask(ctx, page, "clearNav", key: "bpp_clearNav", timeout: 20)
          // A same-origin frame, added, navigated, then removed.
          _ = try await ctx.js(page, """
            (() => { const f = document.createElement('iframe'); f.id = 'nav'; f.src = '/extension-matrix/light.html?step=added';
              document.body.appendChild(f); return true; })()
            """)
          /// The frame at `step` loaded in the page and listed by Chromium (nil: none listed).
          @MainActor func frameListed(_ step: String?) async -> Bool {
            let urls = ((try? await Self.ask(ctx, page, "frames", key: "bppFrames", timeout: 20))?["frames"].array ?? []).compactMap { $0["url"].string }
            guard let step else { return !urls.contains { $0.contains("step=") } }
            let loaded = (try? await ctx.js(page, "(f => !!f && f.contentDocument && f.contentDocument.readyState === 'complete' && f.contentWindow.location.search.includes('step=\(step)'))(document.getElementById('nav'))"))?.bool == true
            return loaded && urls.contains { $0.contains("step=\(step)") }
          }
          _ = await ctx.poll(timeout: 4, interval: 0.25) { await frameListed("added") }
          _ = try await ctx.js(page, "(document.getElementById('nav').src = '/extension-matrix/light.html?step=navigated', true)")
          _ = await ctx.poll(timeout: 4, interval: 0.25) { await frameListed("navigated") }
          let during = try await Self.ask(ctx, page, "frames", key: "bppFrames", timeout: 20)
          _ = try await ctx.js(page, "(document.getElementById('nav').remove(), true)")
          _ = await ctx.poll(timeout: 3, interval: 0.25) { await frameListed(nil) }
          let after = try await Self.ask(ctx, page, "frames", key: "bppFrames", timeout: 20)
          let got = try await Self.ask(ctx, page, "navEvents", key: "bpp_navEvents", timeout: 20)
          let list = got.array ?? []
          ctx.log("NAV|\(engine)|\(got.brief())|frames during \(during.brief())|after \(after.brief())")
          events[engine] = list.compactMap { e in
            guard let url = e["url"].string, let step = URLComponents(string: url)?.queryItems?.first(where: { $0.name == "step" })?.value else { return nil }
            return "\(e["event"].string ?? "-") \(step)\(e["event"].string == "onBeforeNavigate" || e["documentId"].string != nil ? "" : " (no document)")"
          }
          let listed = (during["frames"].array ?? []).compactMap { $0["url"].string }
          ctx.expect(listed.contains { $0.contains("step=navigated") }, "\(engine): the navigated frame is listed", listed.joined(separator: ", "))
          let left = (after["frames"].array ?? []).compactMap { $0["url"].string }
          ctx.expect(!left.contains { $0.contains("step=") }, "\(engine): the removed frame isn't listed", left.joined(separator: ", "))

          // A page with frames of each kind, loaded again and again after one with none (as a blocker's pause loads a
          // page again, whose frames aren't the last document's): each frame's first message reaches the worker after
          // the frame's commit, as an ad blocker's frame tracking needs.
          let (_, framed) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "nav-load-\(alt ? "c" : "w")"], alt: alt)
          try await ctx.waitForJS(framed, "document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
          await ctx.sleep(2)  // drain: hellos still on their way to the worker before its counts start again (none observable)
          _ = try await Self.ask(ctx, framed, "frameCounts", key: "bpp_frameCounts", timeout: 20)
          for round in 1...8 {
            for path in ["/extension-matrix/framed-nested.html", "/extension-matrix/light.html"] {
              _ = try await ctx.js(framed, "(window.__bppOld = true, location.href = '\(path)?round=\(round)', true)")
              try await ctx.waitForJS(framed, "!window.__bppOld && document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
              await ctx.sleep(path.contains("framed") ? 1.5 : 0.5)  // the load's frames' hellos reach the worker first
            }
          }
          await ctx.sleep(2)  // drain: the last load's hellos
          let counts = try await Self.ask(ctx, framed, "frameCounts", key: "bpp_frameCounts", timeout: 20)
          ctx.log("NAV-RELOAD|\(engine)|\(counts.brief())|call order \(WebKitExtensionBridge.shared.frameCallOrder)")
          ctx.expect((counts["known"].double ?? 0) >= 16, "\(engine): the frames' hellos over the loads", counts.brief())
          ctx.expectEqual(counts["unknown"].double ?? -1, 0, "\(engine): no frame's message came before its commit (\(counts.brief()))")
          // WebKit tells of a page's new document after its frames' first calls (it doesn't order its commit against a
          // page's script messages): those frames are forgotten with the old document's, and a call one makes later
          // still comes after its frame's commit.
          if let page = framed as? WebKitBrowserHandle {
            _ = try await ctx.js(framed, "(window.__bppOld = true, location.href = '/extension-matrix/framed-nested.html?late=1', true)")
            try await ctx.waitForJS(framed, "!window.__bppOld && document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
            await ctx.sleep(2)  // drain: the load's hellos, before the counts start again
            _ = try await Self.ask(ctx, framed, "frameCounts", key: "bpp_frameCounts", timeout: 20)
            WebKitExtensionBridge.shared.pageChanged(page, newDocument: true)
            await ctx.sleep(2)  // drain: the late notice's frame list reaching Chromium
            _ = try await ctx.js(framed, "(document.getElementById('same').contentWindow.eval(\"window.postMessage({ bpp: 'ping', n: 'late' }, '*')\"), true)")
            await ctx.sleep(2)  // drain: the frame's call reaching the worker (counted there, read once below)
            let late = try await Self.ask(ctx, framed, "frameCounts", key: "bpp_frameCounts", timeout: 20)
            ctx.log("NAV-LATE-COMMIT|\(late.brief())|call order \(WebKitExtensionBridge.shared.frameCallOrder)")
            ctx.expect((late["known"].double ?? 0) >= 1, "a frame's call after a late new-document notice is the worker's", late.brief())
            ctx.expectEqual(late["unknown"].double ?? -1, 0, "and comes after its frame's commit (\(late.brief()))")
          }
        }
        ctx.expectEqual(Set(events["WebKit"] ?? []), Set(events["Chromium"] ?? []), "the WebKit frame's events as the Chromium frame's")
        ctx.expect((events["WebKit"] ?? []).contains("onCommitted navigated"), "the navigation's commit is told", "\(events["WebKit"] ?? [])")
      }

      s.test("storage changes reach a WebKit page's content script as in Chrome for each kind of listener (storage.onChanged, local, sync and session's onChanged), from the first listener added late, and stop when the last goes; a document with none isn't sent them",
             timeout: 150, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "storage-listeners"])
        try await ctx.waitForJS(page, "document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
        @MainActor func received() async throws -> Int {
          Int(try await Self.ask(ctx, page, "received", key: "bppReceived").double ?? -1)
        }
        @MainActor func set(_ area: String, _ value: String) async throws {
          let answer = try await Self.ask(ctx, page, "areaSet", "{ area: '\(area)', v: '\(value)' }", key: "bpp_areaSet", timeout: 20)
          ctx.expect(answer["ok"].truthy, "\(area) set \(value)", answer.brief())
        }
        @MainActor func hears(_ entry: String) async -> Bool {
          ((try? await ctx.waitForJS(page, "(document.documentElement.dataset.bppHeard || '').includes('\"\(entry)\"') ? 'yes' : ''", timeout: 15))?.string ?? "") == "yes"
        }
        // No listener yet: a change isn't sent here.
        try await set("local", "early")
        _ = await ctx.poll(timeout: 1.5) { ((try? await received()) ?? -1) != 0 }
        ctx.expectEqual(try await received(), 0, "a document with no storage listener isn't sent changes")
        // The first listener, added late, hears every change from then on; each kind of listener hears its own.
        for kind in ["local", "sync", "session"] {
          _ = try await Self.ask(ctx, page, "listenKind", "'\(kind)'", key: "bppListenKind")
          try await set(kind, "\(kind)-1")
          ctx.expect(await hears("\(kind):\(kind):\(kind)-1"), "\(kind).onChanged heard its change")
        }
        _ = try await Self.ask(ctx, page, "listenKind", "'any'", key: "bppListenKind")
        try await set("local", "any-1")
        ctx.expect(await hears("any:local:any-1"), "storage.onChanged heard it, with its area")
        ctx.expect(await hears("local:local:any-1"), "and local.onChanged too")
        // Every listener gone: changes stop coming (nothing breaks); one added again hears them again.
        _ = try await Self.ask(ctx, page, "unlistenAll", key: "bppUnlisten")
        await ctx.sleep(0.5)  // drain: the last listener's removal reaching the bridge, which nothing reports
        let before = try await received()
        try await set("local", "unheard")
        _ = await ctx.poll(timeout: 1.5) {
          let count = (try? await received()) ?? -1
          let heard = (try? await ctx.js(page, "document.documentElement.dataset.bppHeard || ''"))?.string ?? ""
          return count != before || heard.contains("unheard")
        }
        ctx.expectEqual(try await received(), before, "with no listener left, the change isn't sent")
        let heardNow = try await ctx.js(page, "document.documentElement.dataset.bppHeard || ''").string ?? ""
        ctx.expect(!heardNow.contains("unheard"), "and nothing heard it", heardNow)
        _ = try await Self.ask(ctx, page, "listenKind", "'local'", key: "bppListenKind")
        try await set("local", "back")
        ctx.expect(await hears("local:local:back"), "a listener added again hears the next change")
      }

      s.test("a storage change reaches a WebKit page's content script in Chrome's order: before a message the worker sent after the change was made, and before the answer to the script's own set (10 rounds each, the worker's change about 1 MB)",
             timeout: 180, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        // Chrome's own order first, from its content script on a Chromium page; then a WebKit page's.
        let (_, chromium) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "order-c"], alt: true)
        ctx.expectEqual(chromium.pageEngine, .chromium, "the other origin's page: Chromium")
        try await ctx.waitForJS(chromium, "document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
        let expected = try await Self.ask(ctx, chromium, "order", "{ rounds: 10, pad: 1000000 }", key: "bppOrder", timeout: 60).array ?? []
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "order"])
        ctx.expectEqual(page.pageEngine, .webkit, "the fixtures' page: WebKit")
        try await ctx.waitForJS(page, "document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
        let got = try await Self.ask(ctx, page, "order", "{ rounds: 10, pad: 1000000 }", key: "bppOrder", timeout: 90).array ?? []
        ctx.log("ORDER|chromium \(expected.map { $0.brief() })|webkit \(got.map { $0.brief() })")
        ctx.expectEqual(expected.count, 10, "Chromium's content script ran its 10 rounds")
        ctx.expectEqual(got.count, 10, "the WebKit page's content script ran its 10 rounds")
        for kind in ["changeBeforeMessage", "changeBeforeAnswer"] {
          let chrome = expected.map { $0[kind].truthy }, webkit = got.map { $0[kind].truthy }
          ctx.expect(chrome.allSatisfy { $0 }, "Chrome: the change first in every round (\(kind))", "\(chrome)")
          ctx.expectEqual(webkit, chrome, "the WebKit page's order is Chrome's (\(kind))")
        }
      }

      s.test("a tab message the extension sent before the WebKit page moved to another document (its channel opened, then held while the page moved on) never reaches the new document, as in Chrome: the top by the tab, a subframe by its frame id, and every frame; the sender hears an error, and the next message reaches the new document",
             timeout: 150, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let bridge = WebKitExtensionBridge.shared
        ctx.onCleanup { await MainActor.run { bridge.releaseHeldConnects() } }
        @MainActor func held() async -> Bool {
          await WebKitExtensionMatrixE2ESuites.poll(10) { (bridge.heldConnects?.count ?? 0) >= 1 }
        }
        @MainActor func pushResult(_ page: any BrowserHandle) async throws -> JSONValue {
          var result = JSONValue.null
          _ = await WebKitExtensionMatrixE2ESuites.poll(15) {
            result = (try? await Self.ask(ctx, page, "pushResult", key: "bpp_pushResult")) ?? .null
            return result != .null
          }
          return result
        }

        // The top: a message to the tab, its channel opened while the page had document A.
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "late-a"])
        ctx.expectEqual(page.pageEngine, .webkit, "the fixtures' page: WebKit")
        try await ctx.waitForJS(page, "document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
        _ = try await Self.ask(ctx, page, "listen", key: "bppListening")
        bridge.heldConnects = []
        let asked = try await Self.ask(ctx, page, "pushLater", "{ v: 'to-a', frameId: 0 }", key: "bpp_pushLater", timeout: 20)
        ctx.expect(asked["ok"].truthy, "the worker sends the tab a message", asked.brief())
        ctx.expect(await held(), "its channel opened (held)")
        page.load(try ctx.fixture("/extension-matrix/light.html", ["n": "late-b"]))
        try await ctx.waitForJS(page, "location.search.includes('late-b') && document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
        _ = try await Self.ask(ctx, page, "listen", key: "bppListening")
        bridge.releaseHeldConnects()
        _ = await ctx.poll(timeout: 1.5) { ((try? await ctx.js(page, "document.documentElement.dataset.bppBg || ''"))?.string ?? "").contains("to-a") }
        let gotB = try await ctx.js(page, "document.documentElement.dataset.bppBg || ''").string ?? ""
        ctx.expect(!gotB.contains("to-a"), "document B didn't get the message sent to document A", gotB)
        // Its channel is closed as the page's new document commits (patch 0077 ends a stand-in's work for its old one).
        let result = try await pushResult(page)
        ctx.expect((result["error"].string ?? "").contains("The page went to another document"), "the worker heard the page went to another document", result.brief())
        let next = try await Self.ask(ctx, page, "push", "'to-b'", key: "bpp_push", timeout: 20)
        ctx.expectEqual(next["answer"]["got"].string, "to-b", "the next message reaches document B")

        // A subframe by its frame id: the frame moves to another document while the channel is held.
        let (_, framed) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/framed.html", query: ["n": "late-frame"])
        try await ctx.waitForJS(framed, "document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
        @MainActor func frameAt(_ search: String) async throws -> Int? {
          _ = try await ctx.js(framed, "(document.getElementById('other').src = FIXTURE.altOrigin.replace('127.0.0.1', 'localhost') + '/extension-matrix/light.html?\(search)', true)")
          var frame: Int?
          _ = await WebKitExtensionMatrixE2ESuites.poll(20) {
            let last = (try? await Self.ask(ctx, framed, "lastFrame", key: "bpp_lastFrame")) ?? .null
            if (last["url"].string ?? "").contains(search) { frame = last["frameId"].double.map { Int($0) } }
            return frame != nil
          }
          return frame
        }
        let first = try await frameAt("framed=1&listenFrame=1")
        guard let frameID = first else {
          ctx.expect(false, "the subframe's content script said hello")
          return
        }
        bridge.heldConnects = []
        let toFrame = try await Self.ask(ctx, framed, "pushLater", "{ v: 'to-old-frame', frameId: \(frameID) }", key: "bpp_pushLater", timeout: 20)
        ctx.expect(toFrame["ok"].truthy, "the worker sends the subframe a message", toFrame.brief())
        ctx.expect(await held(), "its channel opened (held)")
        let second = try await frameAt("framed=2&listenFrame=1")
        ctx.expectEqual(second, frameID, "the frame keeps its id in its new document")
        bridge.releaseHeldConnects()
        _ = await ctx.poll(timeout: 1.5) { ((try? await ctx.js(framed, "document.documentElement.dataset.bppFrameGot || ''"))?.string ?? "").contains("to-old-frame") }
        let frameGot = try await ctx.js(framed, "document.documentElement.dataset.bppFrameGot || ''").string ?? ""
        ctx.expect(!frameGot.contains("to-old-frame"), "the frame's new document didn't get the message sent to its old one", frameGot)
        let frameResult = try await pushResult(framed)
        ctx.expect((frameResult["error"].string ?? "").contains("Receiving end does not exist"), "the worker heard there was no receiving end", frameResult.brief())
        _ = try await Self.ask(ctx, framed, "pushLater", "{ v: 'to-new-frame', frameId: \(frameID) }", key: "bpp_pushLater", timeout: 20)
        let reached = await WebKitExtensionMatrixE2ESuites.poll(15) {
          ((try? await ctx.js(framed, "document.documentElement.dataset.bppFrameGot || ''"))?.string ?? "").contains("framed=2&listenFrame=1 to-new-frame")
        }
        ctx.expect(reached, "the next message reaches the frame's new document")

        // Every frame (no frame id): the top keeps its document and gets it; the subframe moves on meanwhile and doesn't.
        _ = try await Self.ask(ctx, framed, "listen", key: "bppListening")
        bridge.heldConnects = []
        let toAll = try await Self.ask(ctx, framed, "pushLater", "{ v: 'to-all' }", key: "bpp_pushLater", timeout: 20)
        ctx.expect(toAll["ok"].truthy, "the worker sends every frame of the tab a message", toAll.brief())
        ctx.expect(await held(), "its channel opened (held)")
        let third = try await frameAt("framed=3&listenFrame=1")
        ctx.expectEqual(third, frameID, "the frame keeps its id in its third document")
        bridge.releaseHeldConnects()
        let topGot = await WebKitExtensionMatrixE2ESuites.poll(15) {
          ((try? await ctx.js(framed, "document.documentElement.dataset.bppBg || ''"))?.string ?? "").contains("to-all")
        }
        if !ctx.expect(topGot, "the top, still the document it was sent to, gets it") {
          ctx.log("LATE|routes: " + bridge.routeLog.suffix(12).joined(separator: " | "))
        }
        _ = await ctx.poll(timeout: 1.5) { ((try? await ctx.js(framed, "document.documentElement.dataset.bppFrameGot || ''"))?.string ?? "").contains("to-all") }
        let allGot = try await ctx.js(framed, "document.documentElement.dataset.bppFrameGot || ''").string ?? ""
        ctx.expect(!allGot.contains("to-all"), "the subframe's new document didn't get the message sent while it had another", allGot)
        let allResult = try await pushResult(framed)
        ctx.expectEqual(allResult["answer"]["got"].string, "to-all", "the worker got the top's answer (\(allResult.brief()))")
        _ = try await Self.ask(ctx, framed, "pushLater", "{ v: 'to-all-next' }", key: "bpp_pushLater", timeout: 20)
        let allReached = await WebKitExtensionMatrixE2ESuites.poll(15) {
          ((try? await ctx.js(framed, "document.documentElement.dataset.bppFrameGot || ''"))?.string ?? "").contains("framed=3&listenFrame=1 to-all-next")
        }
        ctx.expect(allReached, "the next message to every frame reaches the subframe's new document")
      }

      s.test("a storage listener on a WebKit page hears every change made after addListener returns, as in Chrome, while the extension's worker writes every 2 ms (15 rounds of adding and taking off a listener)",
             timeout: 120, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "listen-gap"])
        try await ctx.waitForJS(page, "document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
        _ = try await Self.ask(ctx, page, "ping", "1", key: "bppPong")
        // The worker writes for 9 s; meanwhile the page adds and takes off a listener 15 times, each on for 500 ms.
        _ = try await ctx.js(page, "(delete document.documentElement.dataset.bpp_ticks, window.postMessage({ bpp: 'ticks', v: 9000 }, '*'), true)")
        await ctx.sleep(0.3)  // scenario: the rounds start while the worker is writing
        // The rounds' answer, waited for while they advance (a slow host stretches them; 30 s with no round finished is a
        // page that stopped, 5 minutes in all).
        _ = try await ctx.js(page, "(delete document.documentElement.dataset.bppRounds, delete document.documentElement.dataset.bppRoundsDone, window.postMessage({ bpp: 'listenRounds', v: { rounds: 15, hold: 500 } }, '*'), true)")
        var done = 0, lastProgress = Date()
        let started = Date()
        var answer = ""
        _ = await ctx.poll(timeout: 300, interval: 0.5) {
          answer = (try? await ctx.js(page, "document.documentElement.dataset.bppRounds || ''"))?.string ?? ""
          let now = Int((try? await ctx.js(page, "document.documentElement.dataset.bppRoundsDone || '0'"))?.string ?? "0") ?? 0
          if now > done { (done, lastProgress) = (now, Date()) }
          return !answer.isEmpty || Date().timeIntervalSince(lastProgress) >= 30
        }
        guard !answer.isEmpty else {
          ctx.expect(false, "the page's 15 listening rounds finished", "\(done) rounds after \(Int(Date().timeIntervalSince(started))) s")
          return
        }
        let rounds = JSONValue.parse(answer).array ?? []
        let ticks = try await ctx.waitForJS(page, "document.documentElement.dataset.bpp_ticks || ''", timeout: 20)
        let made = (JSONValue.parse(ticks.string)["times"].array ?? []).compactMap { $0.double }
        // A write made in the first 100 ms after addListener returned is heard: the 400 ms left before the listener goes
        // is the delivery time it gets. Chromium's own listener, beside it on a loaded host, took more than 60 ms.
        var missed: [String] = []
        var expected = 0
        for (r, round) in rounds.enumerated() {
          guard let from = round["from"].double, let to = round["to"].double else { continue }
          let got = Set((round["got"].array ?? []).compactMap { $0.string?.split(separator: ":").last.flatMap { Double($0) } })
          for at in made where at > from && at < min(from + 100, to - 400) {
            expected += 1
            if !got.contains(at) { missed.append("round \(r + 1): made \(Int(at - from)) ms after") }
          }
        }
        ctx.log("LISTEN-GAP|\(made.count) writes, \(rounds.count) rounds, \(expected) to hear|missed \(missed.count): \(missed.prefix(8))|replays \(WebKitExtensionBridge.shared.storageReplays)|kept changes dropped early \(WebKitExtensionBridge.shared.storageDroppedEarly), replays perhaps short \(WebKitExtensionBridge.shared.storageReplayShort), longest listener start to Dew \(Int(WebKitExtensionBridge.shared.storageListenLag)) ms")
        ctx.expect(expected > 200, "writes fell inside the listening windows", "\(expected)")
        ctx.expect(missed.isEmpty, "every write made after addListener returned was heard", missed.prefix(8).joined(separator: "; "))
        ctx.expectEqual(WebKitExtensionBridge.shared.storageReplayShort, 0, "each first listener's replay reached back to its start (no change made after it dropped first)")
      }

      s.test("a flood of storage changes (5,000 writes as fast as the worker can) reaches a WebKit page's listener whole and in time, as in Chrome: none lost, how late the last arrives, and the app's main thread meanwhile",
             timeout: 300, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "flood"])
        try await ctx.waitForJS(page, "document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
        _ = try await Self.ask(ctx, page, "countFlood", key: "bppFlood")
        let stalls = MainThreadStalls()
        stalls.start()
        let started = Date()
        let flood = try await Self.ask(ctx, page, "flood", "5000", key: "bpp_flood", timeout: 180)
        let wrote = Date()
        // Every change heard, or 120 s more.
        _ = await WebKitExtensionMatrixE2ESuites.poll(120) {
          (JSONValue.parse((try? await ctx.js(page, "document.documentElement.dataset.bppFlood || ''"))?.string)["count"].double ?? 0) >= 5000
        }
        stalls.stop()
        let heard = JSONValue.parse((try await ctx.js(page, "document.documentElement.dataset.bppFlood || ''")).string)
        let lastAt = flood["lastAt"].double ?? 0, lastHeard = heard["last"].double ?? 0
        ctx.log("FLOOD|wrote 5000 in \(Int(wrote.timeIntervalSince(started) * 1000)) ms|heard \(heard.brief())|the last heard \(Int(lastHeard - lastAt)) ms after the last write|main thread \(stalls.summary)")
        ctx.expectEqual(heard["count"].double ?? -1, 5000, "every change heard, none lost")
        ctx.expectEqual(heard["distinct"].double ?? -1, 5000, "each once")
      }

      s.test("a burst of storage changes (300 of about 90 KB at once, then 3 of about 1.5 MB, as a blocker writes its filter data) to three WebKit pages of five frames each, one frame listening: it hears them all and the app's main thread (Chromium's UI thread) isn't held, as each change is encoded once, off it, and sent only where a content script listens",
             timeout: 300, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        var pages: [any BrowserHandle] = []
        for n in 1...3 {
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/framed-nested.html", query: ["n": "burst-\(n)"])
          try await ctx.waitForJS(page, "document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
          pages.append(page)
        }
        await ctx.sleep(2)  // quiet before the main thread is watched: the pages' frames finish starting
        let page = try ctx.unwrap(pages.last, "the last page")
        _ = try await Self.ask(ctx, page, "listen", key: "bppListening")
        let bridge = WebKitExtensionBridge.shared
        let sendsBefore = bridge.storageSends
        let stalls = MainThreadStalls()
        stalls.start()
        let burst = try await Self.ask(ctx, page, "burst", "[[300, 5000], [3, 80000]]", key: "bpp_burst", timeout: 240)
        let heard = (try? await ctx.waitForJS(page, "(document.documentElement.dataset.bppChanged || '').includes('burst-done') ? document.documentElement.dataset.bppChanged : ''", timeout: 120))?.string ?? ""
        await ctx.sleep(2)  // measurement window: stalls right after the burst is heard count too
        stalls.stop()
        let sends = (changes: bridge.storageSends.changes - sendsBefore.changes, frames: bridge.storageSends.frames - sendsBefore.frames,
                     listening: bridge.storageSends.listening - sendsBefore.listening)
        ctx.log("BURST|\(burst.brief())|heard \(heard)|\(sends.changes) changes to pages, \(sends.frames) frames running it, \(sends.listening) listening|WebKit pages \(bridge.standInCount)|main thread \(stalls.summary)")
        ctx.expect(heard.contains("burst-done"), "the listening frame heard the burst through to its end", heard)
        // Without the fix (each change encoded for every frame, on the main thread): 16 stalls over 100 ms here; with
        // it, none. Two allowed for the host's own noise.
        let longest = stalls.stalls.map(\.ms).max() ?? 0
        ctx.expect(longest < 400 && stalls.stalls.count <= 2, "the app's main thread wasn't held meanwhile", stalls.summary)
      }

      s.test("a content script that starts before Dew's handler is on its page waits for it: its message reaches the extension's Chromium copy once the handler comes, none goes to WebKit's own runtime",
             timeout: 120, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-page-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let (_, handle) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "late-handler"])
        let page = try ctx.unwrap(handle as? WebKitBrowserHandle, "a WebKit page")
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 20) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitForJS(page, "document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
        // Dew's handler off the page, and a new document: its content scripts start with no handler there.
        let bridge = WebKitExtensionBridge.shared
        bridge.withdraw(id, from: [page])
        _ = try await ctx.js(page, "(window.__bppOld = true, true)")
        page.reload(ignoringCache: false)
        try await ctx.waitForJS(page, "!window.__bppOld && document.documentElement.dataset.bppProbe === '\"top\"'", timeout: 20)
        _ = try await ctx.js(page, "(delete document.documentElement.dataset.bppPong, window.postMessage({bpp: 'ping', n: 'late'}, '*'), true)")
        /// What the extension's content world sees of Dew's handler and shim now.
        @MainActor func world(_ label: String) async {
          let seen = try? await page.webView.callAsyncJavaScript(
            "return JSON.stringify({ webkit: typeof webkit, handlers: !!(globalThis.webkit && webkit.messageHandlers), dew: !!(globalThis.webkit && webkit.messageHandlers && webkit.messageHandlers.dewExtension), shim: !!globalThis.__dewBridge });",
            arguments: [:], in: nil, contentWorld: WebKitExtensionBridge.world(id))
          ctx.log("WORLD|\(label)|\(seen.map { "\($0)" } ?? "no answer")")
        }
        await world("no handler")
        // The handler back half a second later: the held calls go then.
        await ctx.sleep(0.5)
        bridge.prepare(id, on: [page])
        await world("handler back")
        let pong = (try? await ctx.waitForJS(page, "document.documentElement.dataset.bppPong || ''", timeout: 15))?.string ?? ""
        ctx.log("the ping: \(pong)")
        ctx.expect(pong.contains("late"), "Chromium's worker answered once the handler came", pong)
        let errors = (host.context(for: id)?.errors ?? []).map(\.localizedDescription)
        ctx.expect(errors.allSatisfy { !$0.contains("Tab not found") }, "no call reached WebKit's own runtime", errors.joined(separator: " | "))
      }

      s.test("after its WebKit copy loads again (as at a relaunch) the relay connects again, the page has the state, and what WebKit kept isn't applied again",
             timeout: 180, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-state-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "relaunch"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        let engine = try ctx.unwrap(app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
        try await ctx.waitUntil("the relay connected", timeout: 30) { host.connectedRelays.contains(id) }
        // Set up in Chromium, and on the WebKit page (a dynamic rule among it).
        _ = try await ctx.js(page, "(delete document.documentElement.dataset.dewStateSet, window.postMessage({dewState: 'on'}, '*'), true)")
        let set = try await ctx.waitForJS(page, "document.documentElement.dataset.dewStateSet || ''", timeout: 20).string ?? ""
        ctx.expect(set.contains("\"ok\":true"), "the worker set it", set)
        @MainActor func dynamicBlocked() async -> Bool {
          _ = try? await ctx.js(page, """
            (window.__dewDyn = null, fetch('/drm/plain.html?dew-state=dynamic&t=' + Date.now()).then(() => { window.__dewDyn = 'loaded'; }, () => { window.__dewDyn = 'blocked'; }), true)
            """)
          return (try? await ctx.waitForJS(page, "window.__dewDyn", timeout: 10).string) == "blocked"
        }
        try await ctx.waitUntil("the dynamic rule blocks on the WebKit page", timeout: 30, poll: 1) { await dynamicBlocked() }
        let before = host.relayAnswerHistory[id]?.count ?? 0

        // Loaded again, as at every launch: WebKit doesn't start the background by itself then; Dew does.
        host.unloadAll()
        await engine.syncExtensions()
        do {
          try await ctx.waitUntil("the relay connected again", timeout: 60) { host.connectedRelays.contains(id) }
          try await ctx.waitUntil("its answer", timeout: 60) { (host.relayAnswerHistory[id]?.count ?? 0) > before }
        } catch {
          ctx.log("relay starts: \(host.relayWakes); connected \(host.connectedRelays); status \(host.statuses.first { $0.id == id }.map { "\($0)" } ?? "-")")
          throw error
        }
        ctx.log("relay starts: \(host.relayWakes)")
        let answer = host.relayAnswerHistory[id]?.last ?? [:]
        let report = answer["report"] as? [String: Any] ?? [:]
        ctx.log("after the reload: \(answer)")
        ctx.expect(answer["applied"] as? Bool == true, "applied", "\(answer)")
        ctx.expect(((report["skipped"] as? [String]) ?? []).contains("dynamic"), "the dynamic rules WebKit kept weren't applied again", "\(report)")
        // The one call allowed is the session rules': WebKit drops them as the extension unloads, Chromium keeps them
        // (at a relaunch both start with none).
        let sessionCalls = ((report["sessionRules"] as? NSNumber)?.intValue ?? 0) > 0 ? 1 : 0
        ctx.expectEqual((report["ruleCalls"] as? NSNumber)?.intValue ?? -1, sessionCalls, "no rules call but the session rules'")
        for (index, earlier) in (host.relayAnswerHistory[id] ?? []).enumerated() {
          let r = earlier["report"] as? [String: Any] ?? [:]
          ctx.log("ANSWER-\(index)|ruleset change \(r["rulesetChange"] ?? "-")|reloaded \(r["reloaded"] ?? "-")|superseded \(r["superseded"] ?? "-")")
        }
        ctx.log("RELOAD-1|with a static rule off (a rewritten ruleset)|ruleset change \(report["rulesetChange"] ?? "-")|ms \(report["ms"] ?? "-")|reloaded \(report["reloaded"] ?? "-")|WebKit errors \((host.context(for: id)?.errors ?? []).map(\.localizedDescription))")
        // A new document: the old one answers the wait until the reload replaces it.
        _ = try await ctx.js(page, "(window.__dewOld = true, true)")
        page.reload(ignoringCache: true)
        try await ctx.waitForJS(page, "!window.__dewOld && document.readyState === 'complete' && document.documentElement.dataset.dewStateProbe === 'yes'",
                                timeout: 15)
        try await ctx.waitUntil("the dynamic rule still blocks", timeout: 30, poll: 1) { await dynamicBlocked() }

        // Measured: the same with every static rule on again (no rewritten ruleset).
        _ = try await ctx.js(page, "(delete document.documentElement.dataset.dewStateSet, window.postMessage({dewState: 'off'}, '*'), true)")
        do {
          _ = try await ctx.waitForJS(page, "document.documentElement.dataset.dewStateSet || ''", timeout: 20)
        } catch {
          let webPage = page as? WebKitBrowserHandle
          let seen = try? await webPage?.webView.callAsyncJavaScript(
            "return JSON.stringify({ dew: !!(globalThis.webkit && webkit.messageHandlers && webkit.messageHandlers.dewExtension), shim: !!globalThis.__dewBridge, probe: document.documentElement.dataset.dewStateProbe || null });",
            arguments: [:], in: nil, contentWorld: WebKitExtensionBridge.world(id))
          let simple = try? await webPage?.webView.callAsyncJavaScript(
            "return await Promise.race([chrome.runtime.sendMessage({ where: true }).then((r) => JSON.stringify(r), (e) => 'error ' + e), new Promise((r) => setTimeout(() => r('no answer in 10 s'), 10000))]);",
            arguments: [:], in: nil, contentWorld: WebKitExtensionBridge.world(id))
          ctx.log("AFTER-RELOAD-SIMPLE|\(simple.map { "\($0)" } ?? "no answer")")
          ctx.log("AFTER-RELOAD-MESSAGE|world \(seen.map { "\($0)" } ?? "no answer")|stand-in ready \(webPage.map { WebKitExtensionBridge.shared.isStandInReady(for: $0) } ?? false)|bridge \(webPage.map { WebKitExtensionBridge.shared.debugState(for: $0) } ?? "-")|WebKit errors \((host.context(for: id)?.errors ?? []).map(\.localizedDescription))")
          throw error
        }
        let settled = host.relayAnswerHistory[id]?.count ?? 0
        try await ctx.waitUntil("the relay applied it", timeout: 60) { (host.relayAnswerHistory[id]?.count ?? 0) > settled }
        try await ctx.waitUntilSteady("no more relay answers on their way", timeout: 5, interval: 0.25, consecutiveReads: 5) {
          host.relayAnswerHistory[id]?.count ?? 0
        }
        let beforeSecond = host.relayAnswerHistory[id]?.count ?? 0
        host.unloadAll()
        await engine.syncExtensions()
        try await ctx.waitUntil("its answer after the second reload", timeout: 60) { (host.relayAnswerHistory[id]?.count ?? 0) > beforeSecond }
        let second = host.relayAnswerHistory[id]?.last?["report"] as? [String: Any] ?? [:]
        ctx.log("RELOAD-2|every static rule on (nothing rewritten)|ruleset change \(second["rulesetChange"] ?? "-")|ms \(second["ms"] ?? "-")|reloaded \(second["reloaded"] ?? "-")")
      }

      s.test("two blockers in one profile (two extensions, each with Dew's relay): a static rule each turns off, in turn, reaches the WebKit page, and the other's rules stay as they were",
             timeout: 300, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "two-blockers"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        // The state probe, and a second extension made from it (another folder, so another id): its page messages and its
        // rules under their own names (`dewStateB`, `dew-stateb=`).
        let fm = FileManager.default
        let second = fm.temporaryDirectory.appending(path: "e2e-two-blockers-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.copyItem(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-state-probe"), to: second)
        ctx.onCleanup { try? fm.removeItem(at: second) }
        for (file, from, to) in [("cs.js", "dewState", "dewStateB"), ("base.json", "dew-state=", "dew-stateb="), ("later.json", "dew-state=", "dew-stateb=")] {
          let url = second.appending(path: file)
          try (try String(contentsOf: url, encoding: .utf8)).replacingOccurrences(of: from, with: to).write(to: url, atomically: true, encoding: .utf8)
        }
        let first = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-state-probe"))
        ctx.onCleanup { try? await extensions.uninstall(first) }
        let other = try await extensions.loadUnpacked(at: second)
        ctx.onCleanup { try? await extensions.uninstall(other) }
        await extensions.refresh()
        try await ctx.waitUntil("both in WebKit", timeout: 30) { [first, other].allSatisfy { id in host.statuses.contains { $0.id == id && $0.loaded } } }
        // Their changes from a Chromium page's content scripts.
        let (_, chromium) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "two-blockers-c"], alt: true)
        try await ctx.waitForJS(chromium, "document.documentElement.dataset.dewStateProbe === 'yes' && document.documentElement.dataset.dewStateBProbe === 'yes'", timeout: 30)
        let keys = [(first, "dewState", "dew-state"), (other, "dewStateB", "dew-stateb")]
        @MainActor func set(_ index: Int, _ state: String, off: [Int]) async throws {
          let (id, key, _) = keys[index]
          _ = try await ctx.js(chromium, "(delete document.documentElement.dataset.\(key)Set, window.postMessage({\(key): '\(state)', off: \(off)}, '*'), true)")
          let answer = try await ctx.waitForJS(chromium, "document.documentElement.dataset.\(key)Set || ''", timeout: 20).string ?? ""
          ctx.expect(answer.contains("\"ok\":true"), "extension \(index + 1)'s worker set it \(state) (off \(off))", answer)
          ctx.log("TWO-BLOCKERS-ONE-PROFILE|extension \(index + 1) set \(state) off \(off): \(answer); relays connected \(keys.map { host.connectedRelays.contains($0.0) })")
          _ = id
        }
        /// Each extension's two static rules on a new document of the WebKit page: "static blocked, other blocked" and so on.
        @MainActor func statics() async -> [String] {
          _ = try? await ctx.js(page, "(window.__dewOld = true, true)")
          page.reload(ignoringCache: true)
          _ = try? await ctx.waitForJS(page, "!window.__dewOld && document.readyState === 'complete'", timeout: 15)
          _ = try? await ctx.js(page, """
            (window.__dewStatics = null, (async () => { const all = [];
              for (const prefix of ['dew-state', 'dew-stateb']) { const out = [];
                for (const what of ['static', 'other']) {
                  try { await fetch('/drm/plain.html?' + prefix + '=' + what + '&t=' + Date.now()); out.push(what + ' loaded'); }
                  catch (e) { out.push(what + ' blocked'); }
                }
                all.push(out.join(', ')); }
              return JSON.stringify(all); })().then((v) => { window.__dewStatics = v; }), true)
            """)
          let json = (try? await ctx.waitForJS(page, "window.__dewStatics", timeout: 15).string) ?? "[]"
          return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String] ?? []
        }
        @MainActor func settle(_ label: String, _ want: [String]) async {
          var now: [String] = []
          _ = await WebKitExtensionMatrixE2ESuites.poll(120) { !host.compiling.contains(first) && !host.compiling.contains(other) && !host.loadCompiling.contains(first) && !host.loadCompiling.contains(other) }
          _ = await WebKitExtensionMatrixE2ESuites.poll(30) { now = await statics(); return now == want }
          ctx.log("TWO-BLOCKERS-ONE-PROFILE|macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)|\(label): \(now); relay answers \(keys.map { host.relayAnswerHistory[$0.0]?.count ?? 0 })")
          ctx.expectEqual(now, want, "\(label): each extension's rules on the WebKit page")
        }
        let on = "static blocked, other blocked", ruleOff = "static loaded, other blocked"
        await settle("both in", [on, on])
        try await set(0, "on", off: [1])
        await settle("extension 1 turned rule 1 off", [ruleOff, on])
        try await set(1, "on", off: [1])
        await settle("then extension 2 turned its rule 1 off", [ruleOff, ruleOff])
        try await set(0, "off", off: [])
        await settle("then extension 1 turned it on again", [on, ruleOff])
      }

      s.test("a static rule turned off while WebKit compiles reaches the WebKit page once the compile lands (one profile): turned off right after the extension reaches WebKit, during its first compile, and a second change sent during the first change's ruleset reload",
             timeout: 480, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "compile-race"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        // The state probe with a big ruleset beside its own (25,000 simple rules, under Chrome's 30,000 guaranteed static
        // rules), so WebKit's compiles take seconds on every macOS and the changes below are made while one runs.
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "e2e-compile-race-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.copyItem(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-state-probe"), to: folder)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        var manifest = try ctx.unwrap((try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "manifest.json")))) as? [String: Any], "the probe's manifest")
        var dnr = manifest["declarative_net_request"] as? [String: Any] ?? [:]
        dnr["rule_resources"] = (dnr["rule_resources"] as? [[String: Any]] ?? []) + [["id": "filler", "enabled": true, "path": "filler.json"]]
        manifest["declarative_net_request"] = dnr
        try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appending(path: "manifest.json"))
        let filler = (0..<25_000).map { i -> [String: Any] in
          ["id": i + 1, "priority": 1, "action": ["type": "block"], "condition": ["urlFilter": "||filler\(i).example^", "resourceTypes": ["script", "image"]]]
        }
        try JSONSerialization.data(withJSONObject: filler).write(to: folder.appending(path: "filler.json"))
        let id = try await extensions.loadUnpacked(at: folder)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let started = Date()
        let at = { String(format: "%.1f s", Date().timeIntervalSince(started)) }
        try await ctx.waitUntil("the probe in WebKit", timeout: 20) { host.statuses.first { $0.id == id }?.loaded == true }
        /// Whether WebKit is compiling the copy's rules now: its load's compile (`loadCompiling`) or a relay apply's.
        let busy = { host.loadCompiling.contains(id) || host.compiling.contains(id) }
        ctx.log("COMPILE-RACE|in WebKit at \(at()); load compiling \(host.loadCompiling.contains(id)), compiling \(host.compiling.contains(id))")
        // The change from a Chromium page's content script (the WebKit page's may wait for the compile).
        let (_, chromium) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "compile-race-c"], alt: true)
        try await ctx.waitForJS(chromium, "document.documentElement.dataset.dewStateProbe === 'yes'", timeout: 30)
        @MainActor func set(_ state: String, off: [Int], duringCompile label: String? = nil) async throws {
          if let label {
            let racing = busy()
            ctx.log("COMPILE-RACE|\(label): sent at \(at()) with WebKit compiling: \(racing) (load \(host.loadCompiling.contains(id)), relay \(host.compiling.contains(id)))")
            ctx.expect(racing, "\(label): sent while WebKit compiles the copy's rules (else the row checks nothing)")
          }
          _ = try await ctx.js(chromium, "(delete document.documentElement.dataset.dewStateSet, window.postMessage({dewState: '\(state)', off: \(off)}, '*'), true)")
          let answer = try await ctx.waitForJS(chromium, "document.documentElement.dataset.dewStateSet || ''", timeout: 20).string ?? ""
          ctx.log("COMPILE-RACE|set \(state) off \(off) answered at \(at()): \(answer); load compiling \(host.loadCompiling.contains(id)), compiling \(host.compiling.contains(id)); relay answers \(host.relayAnswerHistory[id]?.count ?? 0)")
          ctx.expect(answer.contains("\"ok\":true"), "the worker set it \(state) (off \(off))", answer)
        }
        /// Each static rule's request from the WebKit page, on a new document: blocked or loaded.
        @MainActor func statics() async -> String {
          _ = try? await ctx.js(page, "(window.__dewOld = true, true)")
          page.reload(ignoringCache: true)
          _ = try? await ctx.waitForJS(page, "!window.__dewOld && document.readyState === 'complete'", timeout: 15)
          _ = try? await ctx.js(page, """
            (window.__dewStatics = null, (async () => { const out = [];
              for (const what of ['static', 'other']) {
                try { await fetch('/drm/plain.html?dew-state=' + what + '&t=' + Date.now()); out.push(what + ' loaded'); }
                catch (e) { out.push(what + ' blocked'); }
              }
              return out.join(', '); })().then((v) => { window.__dewStatics = v; }), true)
            """)
          return (try? await ctx.waitForJS(page, "window.__dewStatics", timeout: 15).string) ?? "no answer"
        }
        /// Until the WebKit page has `want` (30 s at most, after the compiles land): what it had last.
        @MainActor func settle(_ label: String, _ want: String) async {
          var now = ""
          // Its compiles landed first (WebKit's first compile of 25,000 rules can take a while on a VM), then 30 s.
          _ = await WebKitExtensionMatrixE2ESuites.poll(120) { !busy() }
          let reached = await WebKitExtensionMatrixE2ESuites.poll(30) { now = await statics(); return now == want }
          ctx.log("COMPILE-RACE|\(label): \(now) at \(at()); compiling \(host.compiling.contains(id)); copy log \(host.copyLog.filter { $0.contains(id) }.suffix(6).map { $0.replacingOccurrences(of: id, with: "") })")
          ctx.expectEqual(now, want, "\(label): the WebKit page has it once the compiles land")
          _ = reached
        }
        // 1. Turned off as soon as it's in WebKit, its first compile under way.
        try await set("on", off: [1], duringCompile: "rule 1 turned off")
        await settle("rule 1 turned off during the first compile", "static loaded, other blocked")
        // 2. A change, then another sent straight after, during the first change's ruleset reload.
        try await set("on", off: [2])
        // The second sent once the first's apply is compiling in WebKit (its relay's rules steps).
        _ = await WebKitExtensionMatrixE2ESuites.poll(20) { host.compiling.contains(id) }
        try await set("off", off: [], duringCompile: "both back on")
        await settle("both back on, sent during the reload of a change", "static blocked, other blocked")
      }

      s.test("static rules turned off reach each profile's WebKit pages apart (a separate profile turning off another rule), and a private page's stand-in beside a normal one doesn't keep the change from it",
             timeout: 240, requires: web) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077 (one extension, Chromium's)") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let extensions = ctx.engine.extensions
        let id = try await extensions.loadUnpacked(at: try ctx.checkoutFile("Tests/Fixtures/extension/bridge-state-probe"))
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        let bridge = WebKitExtensionBridge.shared
        let (_, shared) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "apart-shared"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("the probe in WebKit", timeout: 15) { host.statuses.first { $0.id == id }?.loaded == true }
        let engine = try ctx.unwrap(app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
        let probe = E2EBrowserProbe(name: "apart")
        @MainActor func page(_ profile: ProfileKind, _ n: String) async throws -> WebKitBrowserHandle {
          let page = try ctx.unwrap(engine.createBrowser(BrowserConfig(initialURL: nil, profile: profile, engine: .webkit)) as? WebKitBrowserHandle,
                                    "a WebKit page")
          page.delegate = probe
          ctx.onCleanup { page.close(force: true) }
          page.load(try ctx.fixture("/extension-matrix/light.html", ["n": n]))
          try await ctx.waitForJS(page, "document.readyState === 'complete'", timeout: 15)
          return page
        }
        /// Each static rule's request from `target`'s page: blocked or loaded.
        @MainActor func statics(_ target: any BrowserHandle) async throws -> String {
          // A new document: the old one answers the wait until the reload replaces it.
          _ = try await ctx.js(target, "(window.__dewOld = true, true)")
          target.reload(ignoringCache: true)
          try await ctx.waitForJS(target, "!window.__dewOld && document.readyState === 'complete' && document.documentElement.dataset.dewStateProbe === 'yes'",
                                  timeout: 15)
          _ = try await ctx.js(target, """
            (window.__dewStatics = null, (async () => { const out = [];
              for (const what of ['static', 'other']) {
                const gone = new AbortController();
                const timer = setTimeout(() => gone.abort(), 5000);
                try { await fetch('/drm/plain.html?dew-state=' + what + '&t=' + Date.now(), { signal: gone.signal }); out.push(what + ' loaded'); }
                catch (e) { out.push(what + (gone.signal.aborted ? ' hangs' : ' blocked')); }
                clearTimeout(timer);
              }
              return out.join(', '); })().then((v) => { window.__dewStatics = v; }), true)
            """)
          return try await ctx.waitForJS(target, "window.__dewStatics", timeout: 15).string ?? ""
        }
        @MainActor func set(_ target: any BrowserHandle, _ state: String, off: [Int]) async throws {
          ctx.log("set \(state), off \(off), on \(target.state.url?.query ?? "?")")
          _ = try await ctx.js(target, "(delete document.documentElement.dataset.dewStateSet, window.postMessage({dewState: '\(state)', off: \(off)}, '*'), true)")
          let answer = try await ctx.waitForJS(target, "document.documentElement.dataset.dewStateSet || ''", timeout: 20).string ?? ""
          ctx.expect(answer.contains("\"ok\":true"), "the worker set it \(state) (off \(off))", answer)
        }

        // A private page with a stand-in (made for a click; the probe isn't allowed in incognito), beside the normal one.
        let hidden = try await page(.incognito(id: "e2e-apart-" + UUID().uuidString.prefix(8).lowercased(), parent: nil), "apart-private")
        ctx.log("private page open")
        _ = await bridge.clickTarget(for: hidden, extension: id)
        try await ctx.waitUntil("the private page's stand-in ready", timeout: 15) { bridge.isStandInReady(for: hidden) }
        let sharedPage = try ctx.unwrap(shared as? WebKitBrowserHandle, "the shared WebKit page")
        try await ctx.waitUntil("the normal page's stand-in ready", timeout: 15) { bridge.isStandInReady(for: sharedPage) }
        let normalStandIn = try ctx.unwrap(bridge.standIn(for: sharedPage), "the normal page's stand-in")
        for _ in 0..<20 {
          ctx.expectEqual(bridge.readyStandInBrowser(of: host, allowingPrivate: false), normalStandIn.id.rawValue,
                          "the state is read through the normal page's stand-in")
        }

        // A separate profile with the probe too (its own Chromium copy).
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        try await ctx.waitUntil("Dew lists the probe", timeout: 10) { system.model.info(id) != nil }
        let workspace = system.currentWorkspaceID
        if system.model.scope(of: id, in: workspace) != .global { system.model.move(id, to: .global, from: workspace) }
        let separate = try await page(.isolated(id: UUID().uuidString), "apart-separate")
        try await ctx.waitForJS(separate, "document.documentElement.dataset.dewStateProbe === 'yes'", timeout: 20)
        ctx.log("separate page runs the probe")
        if let sharedHost = engine.extensionHost(for: .shared), let separateHost = engine.extensionHost(for: separate.profile) {
          ctx.log("hosts: shared \(sharedHost.statuses.first { $0.id == id }.map { "\($0)" } ?? "-"), relay \(sharedHost.relayAnswerHistory[id]?.count ?? 0) answers; separate \(separateHost.statuses.first { $0.id == id }.map { "\($0)" } ?? "-"), relay \(separateHost.relayAnswerHistory[id]?.count ?? 0) answers")
        }
        // Both rules on each page once WebKit's first compile of each copy has landed (seconds after it loads).
        for (name, target) in [("shared", shared as any BrowserHandle), ("separate", separate as any BrowserHandle)] {
          var before = ""
          _ = await WebKitExtensionMatrixE2ESuites.poll(30) { before = (try? await statics(target)) ?? "no answer"; return before == "static blocked, other blocked" }
          ctx.expectEqual(before, "static blocked, other blocked", "the \(name) page before")
        }

        // Each profile turns off another rule: each page follows its own profile's, also with the private stand-in open.
        try await set(shared, "on", off: [1])
        try await set(separate, "on", off: [2])
        var sharedNow = "", separateNow = ""
        let sharedHost = try ctx.unwrap(engine.extensionHost(for: .shared), "the shared profile's host")
        let separateHost = try ctx.unwrap(engine.extensionHost(for: separate.profile), "the separate profile's host")
        @MainActor func answers() -> String {
          [("shared", sharedHost), ("separate", separateHost)].map { name, host in
            "\(name): " + (host.relayAnswerHistory[id] ?? []).map { "\($0)" }.joined(separator: " / ")
          }.joined(separator: " | ")
        }
        do {
          try await ctx.waitUntil("each page has its own profile's rule off", timeout: 60, poll: 1) {
            sharedNow = (try? await statics(shared)) ?? "no answer"
            separateNow = (try? await statics(separate)) ?? "no answer"
            ctx.log("shared: \(sharedNow); separate: \(separateNow)")
            return sharedNow == "static loaded, other blocked" && separateNow == "static blocked, other loaded"
          }
        } catch {
          ctx.log("relay answers: \(answers())")
          // Why a relay never answered: its starts and its port's connects and refusals (steps and times only).
          for (name, host) in [("shared", sharedHost), ("separate", separateHost)] {
            if let context = host.context(for: id) {
              let backgroundView = NSSelectorFromString("_backgroundWebView")
              let view = context.responds(to: backgroundView) ? context.perform(backgroundView)?.takeUnretainedValue() as? WKWebView : nil
              var inside: String?
              if let view { inside = (try? await view.evaluateJavaScript("[typeof chrome, typeof (chrome && chrome.runtime && chrome.runtime.connectNative), typeof browser, document.readyState].join(' ')")) as? String ?? "no answer" }
              ctx.log("background of \(name): \(view == nil ? "none" : "a web view at \(view?.url?.scheme ?? "-")://…\(view?.url?.lastPathComponent ?? "-")"), inside: \(inside ?? "-"), native messaging \(context.permissionStatus(for: .nativeMessaging).rawValue)")
            }
            ctx.log("relay of \(name): starts \(host.relayWakes.filter { $0.contains(id) }.suffix(10)); port \(host.relayConnects.filter { $0.contains(id) }.suffix(15)); connected \(host.connectedRelays.contains(id)); status \(host.statuses.first { $0.id == id }.map { "loaded \($0.loaded) \($0.problems)" } ?? "-")")
          }
          throw error
        }
        ctx.log("relay answers: \(answers())")
        ctx.expect(sharedHost !== separateHost && sharedHost.cloneRoot != separateHost.cloneRoot, "each profile's clones apart",
                   "\(sharedHost.cloneRoot.lastPathComponent) / \(separateHost.cloneRoot.lastPathComponent)")

        // Taken back in the shared profile only: its page blocks both again, the separate page keeps its own.
        try await set(shared, "off", off: [])
        try await ctx.waitUntil("the shared page blocks both again", timeout: 40, poll: 1) {
          sharedNow = (try? await statics(shared)) ?? ""
          return sharedNow == "static blocked, other blocked"
        }
        ctx.expectEqual(try await statics(separate), "static blocked, other loaded", "the separate page keeps its own")
      }
    }]
  }

  /// Asks the probe's content script on `page` (`op`, by window message) and reads its answer (`key`, JSON in the root
  /// element's dataset).
  /// A frame address's path and query, without the test's own `n` (the two engines' pages are on different origins).
  static func path(_ url: String?) -> String {
    guard let url, let parts = URLComponents(string: url) else { return url ?? "-" }
    let query = (parts.queryItems ?? []).filter { $0.name != "n" }.map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&")
    return parts.path + (query.isEmpty ? "" : "?" + query)
  }

  /// A local port nothing listens on: one the system gave a socket a moment ago, closed again.
  static func closedPort() -> Int {
    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return 65001 }
    defer { Darwin.close(fd) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_port = 0
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, length) == 0 && Darwin.getsockname(fd, $0, &length) == 0 } }
    return bound ? Int(UInt16(bigEndian: address.sin_port)) : 65001
  }

  /// `text` as a JavaScript string literal.
  static func jsonLiteral(_ text: String) -> String {
    (try? String(data: JSONSerialization.data(withJSONObject: [text]), encoding: .utf8)).map { String($0.dropFirst().dropLast()) } ?? "\"\""
  }

  /// Script or CSS the extension sent the moved frame reached the other site's document.
  @MainActor static func scopeReached(_ ctx: E2EContext, _ page: any BrowserHandle) async -> Bool {
    guard let ran = try? await ctx.js(page, "document.documentElement.dataset.dewScopeRan || '[]'"),
          let outline = try? await ctx.js(page, "document.documentElement.dataset.dewScopeOutline || ''") else { return false }
    return (ran.string ?? "").contains("localhost") || (outline.string ?? "").contains("rgb(9, 8, 7)")
  }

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
