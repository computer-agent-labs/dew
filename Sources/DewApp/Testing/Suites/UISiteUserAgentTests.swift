#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

extension UISuites {
  /// Websites › "Load page as" Chrome / Edge: the site gets what a real Chrome / Edge on this Mac sends and shows
  /// (the user agent, the UA client hints on its requests, `navigator.userAgentData`), from its first request, in the
  /// page, a same-site frame and a dedicated worker (the fixture server's /ua-hints). Dew's own stays as it was.
  func addSiteUserAgentTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]

    s.test("site load as: Chrome and Edge send full client hints from the first request (page / same-site frame / dedicated worker; Dew unchanged)",
           timeout: 120, requires: web) { ctx in
      _ = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
      func quoted(_ s: String) -> String { "\"\(s)\"" }
      func header(_ brands: [UserAgentMetadata.Brand]) -> String {
        brands.map { "\(quoted($0.brand));v=\(quoted($0.version))" }.joined(separator: ", ")
      }
      func brands(_ v: JSONValue) -> [UserAgentMetadata.Brand] {
        (v.array ?? []).map { UserAgentMetadata.Brand($0["brand"].string ?? "?", $0["version"].string ?? "?") }
      }

      // One page per choice: what its three contexts saw.
      @MainActor func load(_ title: String?) async throws -> (result: JSONValue, expected: UserAgentOverride?) {
        let url = try ctx.fixture("/ua-hints", ["as": title ?? "dew"])
        let host = try ctx.unwrap(url.host(), "fixture host")
        var row: PagePreference?
        if let title {
          let preference = PagePreference(host: host)
          preference.userAgent = title
          sites.store.add(preference)
          row = preference
        }
        defer { if let row { sites.store.remove(row) } }
        let expected = app.runtime.userAgent(for: url)
        let tab = try ctx.unwrap(app.actions.createTab(in: nil, url: url, switchToTab: true), "a page")
        defer { app.actions.removeTab(tab, canUndo: false) }
        try await ctx.waitUntil("the page loaded", timeout: 15) { tab.liveState.loadState == .loaded(nil) }
        let browser = try ctx.unwrap(app.runtime.browser(for: tab), "browser")
        let result = try await ctx.waitForJS(browser, "window.__ua || null", timeout: 15)
        ctx.log("\(title ?? "Dew"): \(result.brief(1600))")
        return (result, expected)
      }

      var chromeGrease: UserAgentMetadata.Brand?
      for title in ["Chrome", "Edge"] {
        let (result, expected) = try await load(title)
        let o = try ctx.unwrap(expected, "\(title): the site's override")
        let m = try ctx.unwrap(o.metadata, "\(title): its client hints")
        ctx.expectEqual(m.brands.last?.brand, title == "Chrome" ? "Google Chrome" : "Microsoft Edge", "\(title): the brand")
        if title == "Chrome" { chromeGrease = m.brands.first { $0.brand.hasPrefix("Not") } }
        for context in ["main", "frame", "worker"] {
          let r = result[context]
          let what = "\(title) \(context)"
          ctx.expect(r["error"] == .null, "\(what): read without an error", r["error"].brief())
          ctx.expectEqual(r["userAgent"].string, o.userAgent, "\(what): navigator.userAgent")
          ctx.expectEqual(brands(r["brands"]), m.brands, "\(what): userAgentData.brands")
          ctx.expectEqual(r["platform"].string, "macOS", "\(what): userAgentData.platform")
          ctx.expectEqual(r["mobile"].bool, false, "\(what): userAgentData.mobile")
          let high = r["high"]
          ctx.expectEqual(brands(high["fullVersionList"]), m.fullVersionList, "\(what): fullVersionList")
          ctx.expectEqual(high["uaFullVersion"].string, m.fullVersion, "\(what): uaFullVersion")
          ctx.expectEqual(high["platformVersion"].string, m.platformVersion, "\(what): platformVersion")
          ctx.expectEqual(high["architecture"].string, m.architecture, "\(what): architecture")
          ctx.expectEqual(high["bitness"].string, "64", "\(what): bitness")
          ctx.expectEqual(high["model"].string, "", "\(what): model")
          // A worker's fetch carries the user agent and, as in Chrome, no client hints (Chromium adds them to frames'
          // requests only, `FrameFetchContext::AddClientHintsIfNecessary`).
          if context == "worker" {
            let h = r["fetchHeaders"]
            ctx.expectEqual(h["user-agent"].string, o.userAgent, "\(what) fetch: User-Agent")
            let hints = (h.object ?? [:]).keys.filter { $0.hasPrefix("sec-ch-ua") }.sorted()
            ctx.expect(hints.isEmpty, "\(what) fetch: no client hints, as Chrome's workers send none", "\(hints)")
            continue
          }
          // Its fetch, and the page's and frame's own navigation requests (the first one included: Critical-CH
          // retries it with the high-entropy hints).
          for (kind, h) in [("fetch", r["fetchHeaders"]), ("navigation", r["navigation"])] {
            let where_ = "\(what) \(kind)"
            ctx.expectEqual(h["user-agent"].string, o.userAgent, "\(where_): User-Agent")
            ctx.expectEqual(h["sec-ch-ua"].string, header(m.brands), "\(where_): Sec-CH-UA")
            ctx.expectEqual(h["sec-ch-ua-mobile"].string, "?0", "\(where_): Sec-CH-UA-Mobile")
            ctx.expectEqual(h["sec-ch-ua-platform"].string, quoted("macOS"), "\(where_): Sec-CH-UA-Platform")
            ctx.expectEqual(h["sec-ch-ua-full-version-list"].string, header(m.fullVersionList), "\(where_): Sec-CH-UA-Full-Version-List")
            ctx.expectEqual(h["sec-ch-ua-platform-version"].string, quoted(m.platformVersion), "\(where_): Sec-CH-UA-Platform-Version")
            ctx.expectEqual(h["sec-ch-ua-arch"].string, quoted(m.architecture), "\(where_): Sec-CH-UA-Arch")
            ctx.expectEqual(h["sec-ch-ua-bitness"].string, quoted("64"), "\(where_): Sec-CH-UA-Bitness")
            ctx.expectEqual(h["sec-ch-ua-model"].string, quoted(""), "\(where_): Sec-CH-UA-Model")
          }
        }
      }

      // Dew's own: no override, its own hints (no Chrome or Edge brand), the same GREASE brand Chromium makes for the
      // presets (the brand list Dew builds is Chromium's own).
      let (dew, none) = try await load(nil)
      ctx.expect(none == nil, "Dew: no override")
      let own = dew["main"]["userAgent"].string
      for context in ["main", "frame", "worker"] {
        let r = dew[context]
        let shown = brands(r["brands"]).map(\.brand)
        ctx.expect(r["error"] == .null, "Dew \(context): read without an error", r["error"].brief())
        ctx.expectEqual(r["userAgent"].string, own, "Dew \(context): the page's own user agent")
        ctx.expect(shown.contains("Chromium") && !shown.contains("Google Chrome") && !shown.contains("Microsoft Edge"),
                   "Dew \(context): its own brands", "\(shown)")
        if context != "worker" {
          let sent = r["fetchHeaders"]["sec-ch-ua"].string ?? ""
          ctx.expect(sent.contains("\"Chromium\"") && !sent.contains("Google Chrome") && !sent.contains("Microsoft Edge"),
                     "Dew \(context): its own Sec-CH-UA", sent)
        }
        if let grease = chromeGrease {
          ctx.expect(brands(r["brands"]).contains(grease), "Dew \(context): Chromium's GREASE brand matches the presets'",
                     "\(shown) vs \(grease)")
        }
      }
      ctx.expect(own?.contains("Edg/") == false, "Dew: not Edge's user agent", own ?? "nil")
    }

    // In one page: an unset site, then an Edge site, then the unset site again. Every request of each site (the
    // fixture server's log: the first one too, before a Critical-CH retry) carries that site's user agent and hints:
    // Edge's going in, Dew's own coming back.
    s.test("site load as: going between an Edge site and an unset one in the same page switches the user agent from the first request",
           timeout: 120, requires: web) { ctx in
      _ = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
      @MainActor func on(_ host: String, _ n: String) throws -> URL {
        var c = try ctx.unwrap(URLComponents(url: try ctx.fixture("/ua-hints", ["n": n]), resolvingAgainstBaseURL: false), "url")
        c.host = host
        return try ctx.unwrap(c.url, "url on \(host)")
      }
      let edgeHost = try ctx.unwrap(try ctx.fixture("/ua-hints").host(), "fixture host")
      let unset = try on("localhost", "unset-first"), edge = try on(edgeHost, "edge"), back = try on("localhost", "unset-back")
      let preference = PagePreference(host: edgeHost)
      preference.userAgent = "Edge"
      sites.store.add(preference)
      defer { sites.store.remove(preference) }
      let expected = try ctx.unwrap(app.runtime.userAgent(for: edge), "Edge's override")
      ctx.expect(app.runtime.userAgent(for: unset) == nil, "localhost is unset")

      let tab = try ctx.unwrap(app.actions.createTab(in: nil, url: unset, switchToTab: true), "a page")
      defer { app.actions.removeTab(tab, canUndo: false) }
      try await ctx.waitUntil("the unset page loaded", timeout: 15) { tab.liveState.loadState == .loaded(nil) }
      let browser = try ctx.unwrap(app.runtime.browser(for: tab), "browser")
      @MainActor func arrive(_ url: URL) async throws -> JSONValue {
        let n = url.query ?? ""
        return try await ctx.waitForJS(browser, "location.search === '?\(n)' && window.__ua ? window.__ua : null", timeout: 20)
      }
      let first = try await arrive(unset)
      let ownUA = try ctx.unwrap(first["main"]["navigation"]["user-agent"].string, "Dew's own user agent")
      let ownCH = try ctx.unwrap(first["main"]["navigation"]["sec-ch-ua"].string, "Dew's own Sec-CH-UA")
      ctx.expect(!ownUA.contains("Edg/") && !ownCH.contains("Microsoft Edge"), "the unset site starts as Dew", ownUA)

      // A link-like navigation by the page itself (`location.href`), as a person following a link.
      _ = try await browser.evaluateJavaScript("location.href = '\(edge.absoluteString)'; true")
      let entered = try await arrive(edge)
      ctx.expectEqual(entered["main"]["userAgent"].string, expected.userAgent, "the Edge site's page: Edge's user agent")
      _ = try await browser.evaluateJavaScript("location.href = '\(back.absoluteString)'; true")
      let left = try await arrive(back)
      ctx.expectEqual(left["main"]["userAgent"].string, ownUA, "back on the unset site: Dew's own user agent in the page")

      let log = await f.get("/__requests", ["path": "/ua-hints"]).array ?? []
      func requests(_ n: String) -> [JSONValue] { log.filter { ($0["url"].string ?? "").contains("n=\(n)") } }
      let edgeRequests = requests("edge"), backRequests = requests("unset-back")
      ctx.expect(!edgeRequests.isEmpty && !backRequests.isEmpty, "the server saw both navigations",
                 "edge \(edgeRequests.count), back \(backRequests.count)")
      let edgeCH = expected.metadata?.brands.map { "\"\($0.brand)\";v=\"\($0.version)\"" }.joined(separator: ", ")
      for (i, r) in edgeRequests.enumerated() {
        ctx.expectEqual(r["headers"]["ua"].string, expected.userAgent, "Edge site request \(i + 1): Edge's User-Agent")
        ctx.expectEqual(r["headers"]["chUA"].string, edgeCH, "Edge site request \(i + 1): Edge's Sec-CH-UA")
      }
      for (i, r) in backRequests.enumerated() {
        ctx.expectEqual(r["headers"]["ua"].string, ownUA, "back on the unset site, request \(i + 1): Dew's own User-Agent")
        ctx.expectEqual(r["headers"]["chUA"].string, ownCH, "back on the unset site, request \(i + 1): Dew's own Sec-CH-UA")
      }
    }

    // Back past an Edge site: two unset pages, the Edge site, then Back twice. Each step lands where it should, with the
    // page's history as long as before (a held step is taken again, not loaded as a new page), in Dew's own user agent.
    s.test("site load as: Back twice from an Edge site lands on the first page with the history unchanged",
           timeout: 120, requires: web) { ctx in
      _ = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
      @MainActor func on(_ host: String, _ n: String) throws -> URL {
        var c = try ctx.unwrap(URLComponents(url: try ctx.fixture("/ua-hints", ["n": n]), resolvingAgainstBaseURL: false), "url")
        c.host = host
        return try ctx.unwrap(c.url, "url on \(host)")
      }
      let edgeHost = try ctx.unwrap(try ctx.fixture("/ua-hints").host(), "fixture host")
      let first = try on("localhost", "bk-first"), second = try on("localhost", "bk-second"), edge = try on(edgeHost, "bk-edge")

      let preference = PagePreference(host: edgeHost)
      preference.userAgent = "Edge"
      sites.store.add(preference)
      defer { sites.store.remove(preference) }

      let tab = try ctx.unwrap(app.actions.createTab(in: nil, url: first, switchToTab: true), "a page")
      defer { app.actions.removeTab(tab, canUndo: false) }
      try await ctx.waitUntil("the first page loaded", timeout: 15) { tab.liveState.loadState == .loaded(nil) }
      let browser = try ctx.unwrap(app.runtime.browser(for: tab), "browser")
      @MainActor func arrive(_ n: String) async throws -> JSONValue {
        try await ctx.waitForJS(browser, "location.search === '?n=\(n)' && window.__ua ? window.__ua : null", timeout: 20)
      }
      let own = try await arrive("bk-first")
      let ownUA = own["main"]["navigation"]["user-agent"].string
      // Loaded as the person does (the address field), not by the page's script: Chromium's history intervention lets
      // Back skip a page that navigated on by itself without a click.
      browser.load(second)
      _ = try await arrive("bk-second")
      browser.load(edge)
      _ = try await arrive("bk-edge")
      let length = try await ctx.js(browser, "history.length").int
      ctx.expectEqual(length, 3, "three pages in the history")

      browser.goBack()
      let back1 = try await arrive("bk-second")
      ctx.expectEqual(back1["main"]["userAgent"].string, ownUA, "Back out of the Edge site: Dew's own user agent")
      ctx.expectEqual(try await ctx.js(browser, "history.length").int, length, "Back added no page to the history")
      // The second step may come from the back/forward cache (no request, the page as it was): read where the page is
      // and its history from the engine, not from the page's script.
      @MainActor func history() async -> [String] { await browser.navigationHistory().map { "\($0.offset) \($0.url?.query ?? "")" } }
      try await ctx.waitUntil("Back is possible again", timeout: 5) { browser.state.canGoBack && !browser.state.isLoading }
      browser.goBack()
      try await ctx.waitUntil("Back again reached the first page", timeout: 15) {
        browser.state.url?.query == "n=bk-first" && !browser.state.isLoading
      }
      let after = await history()
      ctx.expectEqual(after, ["0 n=bk-first", "1 n=bk-second", "2 n=bk-edge"], "on the first page, the history unchanged")
      let log = await f.get("/__requests", ["path": "/ua-hints"]).array ?? []
      if let last = log.last(where: { ($0["url"].string ?? "").contains("n=bk-second") }) {
        ctx.expectEqual(last["headers"]["ua"].string, ownUA, "the page Back went to was requested with Dew's own user agent")
      }
    }
  }
}
