#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

extension UISuites {
  /// Websites › "User agent" Chrome / Edge: the site gets what a real Chrome / Edge on this Mac sends and shows
  /// (the user agent, the UA client hints on its requests, `navigator.userAgentData`), from its first request, in the
  /// page, a same-site frame and a dedicated worker (the fixture server's /ua-hints). Dew's own stays as it was.
  func addSiteUserAgentTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]

    s.test("site user agent: Chrome and Edge send full client hints from the first request (page / same-site frame / dedicated worker; Dew unchanged)",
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

    // Safari: real Safari has no `navigator.userAgentData`, so a Safari site's page and its same-site frame have none
    // (`SafariUserAgentData`); a dedicated worker keeps Chromium's empty one (page scripts don't run there). Mobile:
    // Chrome on an Android phone, its user agent and client hints.
    s.test("site user agent: Safari pages have no navigator.userAgentData and Mobile is Chrome on Android",
           timeout: 120, requires: web) { ctx in
      _ = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
      // What the page itself reads beside the fixture's report: navigator.platform, a fresh blank iframe's and a srcdoc
      // iframe's navigator, and a window.open() with no address (closed again).
      let probe = """
        (async () => {
          const fresh = document.body.appendChild(document.createElement('iframe')).contentWindow.navigator;
          const s = document.createElement('iframe'); s.srcdoc = '<p>srcdoc</p>';
          await new Promise((r) => { s.onload = r; document.body.appendChild(s); });
          const b = document.createElement('iframe');
          b.src = URL.createObjectURL(new Blob(['<p>blob</p>'], { type: 'text/html' }));
          await new Promise((r) => { b.onload = r; document.body.appendChild(b); });
          const w = window.open('', 'ua-blank', 'width=400,height=300');
          const popup = w ? { userAgent: w.navigator.userAgent, hasUserAgentData: 'userAgentData' in w.navigator } : null;
          if (w) w.close();
          window.__probe = { platform: navigator.platform,
            blank: { userAgent: fresh.userAgent, hasUserAgentData: 'userAgentData' in fresh },
            srcdoc: { userAgent: s.contentWindow.navigator.userAgent, hasUserAgentData: 'userAgentData' in s.contentWindow.navigator },
            blob: { userAgent: b.contentWindow.navigator.userAgent, hasUserAgentData: 'userAgentData' in b.contentWindow.navigator },
            popup };
        })(); true
        """
      @MainActor func load(_ title: String) async throws -> (JSONValue, UserAgentOverride) {
        let url = try ctx.fixture("/ua-hints", ["as": title])
        let preference = PagePreference(host: try ctx.unwrap(url.host(), "fixture host"))
        preference.userAgent = title
        sites.store.add(preference)
        sites.store.didChange(preference)   // as Settings does: the Safari choice's page script follows
        defer {
          sites.store.remove(preference)
          sites.store.didChange(nil)
        }
        let expected = try ctx.unwrap(app.runtime.userAgent(for: url), "\(title)'s override")
        let tab = try ctx.unwrap(app.actions.createTab(in: nil, url: url, switchToTab: true), "a page")
        defer { app.actions.removeTab(tab, canUndo: false) }
        try await ctx.waitUntil("the page loaded", timeout: 15) { tab.liveState.loadState == .loaded(nil) }
        let browser = try ctx.unwrap(app.runtime.browser(for: tab), "browser")
        var result = try await ctx.waitForJS(browser, "window.__ua || null", timeout: 15)
        _ = try await browser.evaluateJavaScript(probe, userGesture: true)
        let probed = try await ctx.waitForJS(browser, "window.__probe || null", timeout: 10)
        if case .object(var o) = result { o["probe"] = probed; result = .object(o) }
        ctx.log("\(title): \(result.brief(1600))")
        return (result, expected)
      }

      let (safari, safariUA) = try await load("Safari")
      // A fresh blank iframe, a srcdoc one and a blob: one are the page's own documents: no userAgentData there either.
      for frame in ["blank", "srcdoc", "blob"] {
        let r = safari["probe"][frame]
        ctx.expectEqual(r["userAgent"].string, safariUA.userAgent, "Safari \(frame) iframe: Safari's user agent")
        ctx.expectEqual(r["hasUserAgentData"].bool, false, "Safari \(frame) iframe: no navigator.userAgentData")
      }
      // A window.open() with no address runs as Dew until it navigates (not covered, for every choice): whatever user
      // agent it has, a Safari one never comes with userAgentData.
      let popup = safari["probe"]["popup"]
      ctx.log("Safari window.open(): \(popup.brief())")
      if popup["userAgent"].string == safariUA.userAgent {
        ctx.expectEqual(popup["hasUserAgentData"].bool, false, "Safari window.open(): no navigator.userAgentData")
      }
      for context in ["main", "frame"] {
        ctx.expectEqual(safari[context]["userAgent"].string, safariUA.userAgent, "Safari \(context): Safari's user agent")
        ctx.expectEqual(safari[context]["hasUserAgentData"].bool, false, "Safari \(context): no navigator.userAgentData")
        let hints = (safari[context]["fetchHeaders"].object ?? [:]).keys.filter { $0.hasPrefix("sec-ch-ua") }
        ctx.expect(hints.isEmpty, "Safari \(context): no client hints", "\(hints.sorted())")
      }
      ctx.log("Safari worker keeps navigator.userAgentData: \(safari["worker"]["hasUserAgentData"].brief())")

      let (mobile, mobileUA) = try await load("Mobile")
      let m = try ctx.unwrap(mobileUA.metadata, "Mobile's client hints")
      ctx.expectEqual(mobile["probe"]["platform"].string, SiteUserAgent.mobilePlatform, "Mobile: navigator.platform")
      for context in ["main", "frame"] {
        let r = mobile[context]
        ctx.expectEqual(r["userAgent"].string, mobileUA.userAgent, "Mobile \(context): Chrome on Android's user agent")
        ctx.expectEqual(r["platform"].string, "Android", "Mobile \(context): userAgentData.platform")
        ctx.expectEqual(r["mobile"].bool, true, "Mobile \(context): userAgentData.mobile")
        ctx.expectEqual(r["high"]["model"].string, m.model, "Mobile \(context): model")
        ctx.expectEqual(r["high"]["platformVersion"].string, m.platformVersion, "Mobile \(context): platformVersion")
        let h = r["navigation"]
        ctx.expectEqual(h["sec-ch-ua-mobile"].string, "?1", "Mobile \(context): Sec-CH-UA-Mobile")
        ctx.expectEqual(h["sec-ch-ua-platform"].string, "\"Android\"", "Mobile \(context): Sec-CH-UA-Platform")
        ctx.expectEqual(h["sec-ch-ua-model"].string, "\"\(m.model)\"", "Mobile \(context): Sec-CH-UA-Model")
      }
    }

    // Patch 0076: the engine gives a page its site's user agent itself (the per-page override), so it reaches what the
    // DevTools path can't: a cross-site frame in its own process. For Chrome, Mobile and Safari: the page, its dedicated
    // worker and a cross-site frame (requests and navigator); a blank pop-up is logged (not covered). Service and shared
    // workers have their own spec.
    s.test("site user agent: engine path (patch 0076) reaches cross-site frames for Chrome, Mobile and Safari",
           timeout: 180, requires: web) { ctx in
      _ = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      guard app.runtime.engine.decidesSiteUserAgents else {
        try ctx.skip("needs an engine with Chromium patch 0076's page switch (dew_site_user_agent_navigations_v1)")
      }
      let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
      func quoted(_ s: String) -> String { "\"\(s)\"" }
      func header(_ brands: [UserAgentMetadata.Brand]) -> String {
        brands.map { "\(quoted($0.brand));v=\(quoted($0.version))" }.joined(separator: ", ")
      }
      func brands(_ v: JSONValue) -> [UserAgentMetadata.Brand] {
        (v.array ?? []).map { UserAgentMetadata.Brand($0["brand"].string ?? "?", $0["version"].string ?? "?") }
      }
      let popupProbe = """
        (() => { const w = window.open('', 'ua-blank-engine', 'width=400,height=300');
          window.__popup = w ? { userAgent: w.navigator.userAgent, platform: w.navigator.platform,
                                 hasUserAgentData: 'userAgentData' in w.navigator } : { none: true };
          if (w) w.close(); return true; })()
        """
      for title in ["Chrome", "Mobile", "Safari"] {
        let url = try ctx.fixture("/ua-hints", ["as": "engine-\(title)", "x": "1"])
        let preference = PagePreference(host: try ctx.unwrap(url.host(), "fixture host"))
        preference.userAgent = title
        sites.store.add(preference)
        sites.store.didChange(preference)
        defer {
          sites.store.remove(preference)
          sites.store.didChange(nil)
        }
        let o = try ctx.unwrap(app.runtime.userAgent(for: url), "\(title)'s override")
        if title == "Safari" {
          ctx.expect(!PageScripts.safariUserAgentData, "Safari: no page script installed (the engine hides userAgentData)")
        }
        // A same-origin pop-up (a sign-in or payment window): its first page commits into the window its initial empty
        // document had, so the engine removes userAgentData there as the document commits, not only on a new context.
        let popupPage = try ctx.fixture("/ua-hints", ["n": "so-popup-\(title)"])
        let samePopupProbe = """
          (async () => { const w = window.open('\(popupPage.absoluteString)', 'ua-same-origin', 'width=400,height=300');
            if (!w) { window.__samePopup = { none: true }; return; }
            try { void w.document.readyState; } catch (e) {}
            for (let i = 0; i < 100; i++) {
              await new Promise((r) => setTimeout(r, 100));
              try { if (w.location.href.includes('so-popup') && w.document.readyState === 'complete') break; } catch (e) {}
            }
            let r; try { r = { userAgent: w.navigator.userAgent, hasUserAgentData: 'userAgentData' in w.navigator,
                              hasInterface: 'NavigatorUAData' in w }; } catch (e) { r = { error: String(e) }; }
            w.close(); window.__samePopup = r; })(); true
          """
        let tab = try ctx.unwrap(app.actions.createTab(in: nil, url: url, switchToTab: true), "a page")
        defer { app.actions.removeTab(tab, canUndo: false) }
        try await ctx.waitUntil("the page loaded", timeout: 15) { tab.liveState.loadState == .loaded(nil) }
        let browser = try ctx.unwrap(app.runtime.browser(for: tab), "browser")
        let r = try await ctx.waitForJS(browser, "window.__ua || null", timeout: 20)
        _ = try await browser.evaluateJavaScript(popupProbe, userGesture: true)
        let popup = try await ctx.waitForJS(browser, "window.__popup || null", timeout: 10)
        if title == "Safari" {
          _ = try await browser.evaluateJavaScript(samePopupProbe, userGesture: true)
          let same = try await ctx.waitForJS(browser, "window.__samePopup || null", timeout: 20)
          ctx.log("Safari same-origin pop-up: \(same.brief())")
          ctx.expectEqual(same["userAgent"].string, o.userAgent, "Safari same-origin pop-up: Safari's user agent")
          ctx.expectEqual(same["hasUserAgentData"].bool, false, "Safari same-origin pop-up: no navigator.userAgentData")
          ctx.expectEqual(same["hasInterface"].bool, false, "Safari same-origin pop-up: no NavigatorUAData")
        }
        ctx.log("engine path \(title): xframe \(r["xframe"].brief(900)); popup \(popup.brief())")
        let platform = title == "Mobile" ? SiteUserAgent.mobilePlatform : nil
        for (what, v) in [("page", r["main"]), ("worker", r["worker"]), ("cross-site frame", r["xframe"])] {
          let label = "\(title) \(what)"
          ctx.expect(v["error"] == .null, "\(label): read without an error", v["error"].brief())
          ctx.expectEqual(v["userAgent"].string, o.userAgent, "\(label): navigator.userAgent")
          if let m = o.metadata {
            ctx.expectEqual(brands(v["brands"]), m.brands, "\(label): userAgentData.brands")
          } else {
            // Safari: the engine removes userAgentData itself, in the page, the cross-site frame and the worker.
            ctx.expectEqual(v["hasUserAgentData"].bool, false, "\(label): no navigator.userAgentData")
          }
          if let platform, what != "worker" { ctx.expectEqual(v["navigatorPlatform"].string, platform, "\(label): navigator.platform") }
        }
        // The cross-site frame's own request: the page's user agent and hints, from its first request.
        let nav = r["xframe"]["navigation"]
        ctx.expectEqual(nav["user-agent"].string, o.userAgent, "\(title) cross-site frame request: User-Agent")
        ctx.expectEqual(nav["sec-ch-ua"].string, o.metadata.map { header($0.brands) }, "\(title) cross-site frame request: Sec-CH-UA")
        // A blank pop-up (a window.open() with no address) runs as Dew until it navigates (not covered): logged, and
        // asserted only as consistent (a Safari user agent never comes with userAgentData).
        if popup["userAgent"].string == o.userAgent, o.metadata == nil {
          ctx.expectEqual(popup["hasUserAgentData"].bool, false, "\(title) blank pop-up: no userAgentData with Safari's user agent")
        }
      }
    }

    // Patch 0076 changes the page's override as a navigation starts: one that doesn't commit (here a 204 from an Edge
    // site) gives the page back its own site's (a Mobile page stays Mobile), and the change never reloads the page
    // being left (the server sees no new request for it).
    s.test("site user agent: engine path (patch 0076) keeps the page's own user agent when a navigation doesn't commit, and reloads nothing",
           timeout: 120, requires: web) { ctx in
      _ = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      guard app.runtime.engine.decidesSiteUserAgents else {
        try ctx.skip("needs an engine with Chromium patch 0076's page switch (dew_site_user_agent_navigations_v1)")
      }
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
      @MainActor func on(_ host: String, _ path: String, _ query: [String: String] = [:]) throws -> URL {
        var c = try ctx.unwrap(URLComponents(url: try ctx.fixture(path, query), resolvingAgainstBaseURL: false), "url")
        c.host = host
        return try ctx.unwrap(c.url, "url on \(host)")
      }
      let mobileHost = try ctx.unwrap(try ctx.fixture("/ua-hints").host(), "fixture host")
      let page = try on(mobileHost, "/ua-hints", ["n": "nc-page"])
      let noCommit = try on("localhost", "/status/204")
      let next = try on("localhost", "/ua-hints", ["n": "nc-next"])
      let rows = [(mobileHost, "Mobile"), ("localhost", "Edge")].map { host, title -> PagePreference in
        let row = PagePreference(host: host)
        row.userAgent = title
        sites.store.add(row)
        return row
      }
      sites.store.didChange(nil)
      defer {
        for row in rows { sites.store.remove(row) }
        sites.store.didChange(nil)
      }
      let mobile = try ctx.unwrap(app.runtime.userAgent(for: page), "Mobile's override")
      let tab = try ctx.unwrap(app.actions.createTab(in: nil, url: page, switchToTab: true), "a page")
      defer { app.actions.removeTab(tab, canUndo: false) }
      try await ctx.waitUntil("the Mobile page loaded", timeout: 15) { tab.liveState.loadState == .loaded(nil) }
      let browser = try ctx.unwrap(app.runtime.browser(for: tab), "browser")
      _ = try await ctx.waitForJS(browser, "window.__ua || null", timeout: 20)

      // A navigation to the Edge site that doesn't commit (204): the page stays Mobile.
      _ = try await browser.evaluateJavaScript("location.href = '\(noCommit.absoluteString)'; true")
      try await ctx.waitUntil("the 204 came back", timeout: 10) {
        await f.hits("/status/204") > 0 && !browser.state.isLoading
      }
      await ctx.sleep(0.3)
      ctx.expectEqual(try await ctx.js(browser, "navigator.userAgent").string, mobile.userAgent,
                      "after a navigation that didn't commit: the page's own user agent")
      ctx.expectEqual(try await ctx.js(browser, "navigator.userAgentData && navigator.userAgentData.mobile").bool, true,
                      "and its own client hints")

      // Leaving for the Edge site: no new request for the page being left.
      let before = (await f.get("/__requests", ["path": "/ua-hints"]).array ?? []).filter { ($0["url"].string ?? "").contains("n=nc-page") }.count
      _ = try await browser.evaluateJavaScript("location.href = '\(next.absoluteString)'; true")
      _ = try await ctx.waitForJS(browser, "location.search === '?n=nc-next' && window.__ua ? true : null", timeout: 20)
      let after = (await f.get("/__requests", ["path": "/ua-hints"]).array ?? []).filter { ($0["url"].string ?? "").contains("n=nc-page") }.count
      ctx.expectEqual(after, before, "the page being left wasn't reloaded by the user agent change")
    }

    // A prerender (speculation rules) of another page of the same Edge site: its first request (the prefetch Chromium
    // starts it with) carries Edge's user agent and brands, and the page opened carries Edge's. Chromium's own would go
    // as Dew. Dew doesn't show prerendered pages (opening one loads it again), so that part is logged, not asserted.
    s.test("site user agent: engine path (patch 0076) gives a prerendered page its site's user agent from its first request",
           timeout: 120, requires: web) { ctx in
      _ = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      guard app.runtime.engine.decidesSiteUserAgents else {
        try ctx.skip("needs an engine with Chromium patch 0076's page switch (dew_site_user_agent_navigations_v1)")
      }
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
      let page = try ctx.fixture("/ua-hints", ["n": "pr-page"])
      let target = try ctx.fixture("/ua-hints", ["n": "pr-target"])
      let row = PagePreference(host: try ctx.unwrap(page.host(), "fixture host"))
      row.userAgent = "Edge"
      sites.store.add(row)
      sites.store.didChange(row)
      defer {
        sites.store.remove(row)
        sites.store.didChange(nil)
      }
      let edge = try ctx.unwrap(app.runtime.userAgent(for: page), "Edge's override")
      let tab = try ctx.unwrap(app.actions.createTab(in: nil, url: page, switchToTab: true), "a page")
      defer { app.actions.removeTab(tab, canUndo: false) }
      try await ctx.waitUntil("the page loaded", timeout: 15) { tab.liveState.loadState == .loaded(nil) }
      let browser = try ctx.unwrap(app.runtime.browser(for: tab), "browser")
      _ = try await ctx.waitForJS(browser, "window.__ua || null", timeout: 20)
      // Chromium starts no prefetch or prerender for a page that isn't visible yet.
      _ = try await ctx.waitForJS(browser, "document.visibilityState === 'visible' ? true : null", timeout: 10)
      _ = try await browser.evaluateJavaScript("""
        (() => { const s = document.createElement('script'); s.type = 'speculationrules';
          s.textContent = JSON.stringify({ prerender: [{ source: 'list', urls: ['\(target.absoluteString)'] }] });
          document.head.append(s); return true; })()
        """)
      @MainActor func targetRequests() async -> [JSONValue] {
        (await f.get("/__requests", ["path": "/ua-hints"]).array ?? []).filter { ($0["url"].string ?? "").contains("n=pr-target") }
      }
      let prerendered = await ctx.poll(timeout: 8, interval: 0.1) { await !targetRequests().isEmpty }
      _ = try await browser.evaluateJavaScript("location.href = '\(target.absoluteString)'; true")
      _ = try await ctx.waitForJS(browser, "location.search === '?n=pr-target' && window.__ua ? true : null", timeout: 20)
      let activated = try await ctx.js(browser, "(performance.getEntriesByType('navigation')[0] || {}).activationStart > 0").bool ?? false
      let first = await targetRequests().first
      ctx.log("prerender: requested before opening \(prerendered), shown from it \(activated), first request \(first?.brief(400) ?? "none")")
      ctx.expect(prerendered, "the target was prerendered before it was opened")
      ctx.expectEqual(first?["headers"]["purpose"].string, "prefetch;prerender", "the target's first request: a prerender's (Sec-Purpose)")
      // Dew doesn't show prerendered pages (opening one loads it again, with no rows too), so activation is only logged.
      ctx.expectEqual(first?["headers"]["ua"].string, edge.userAgent, "the target's first request: Edge's user agent")
      ctx.expectEqual(first?["headers"]["chUA"].string,
                      edge.metadata.map { m in m.brands.map { "\"\($0.brand)\";v=\"\($0.version)\"" }.joined(separator: ", ") },
                      "the target's first request: Edge's brands")
      // Every request sent for the prerender: Edge's user agent. Dew runs only the prerender's prefetch today (the page
      // itself never loads, so its fetch and frame aren't requested); once it does, its own requests come under this
      // check too, with the user agent the prerender's flag (DewApplyPrerenderUserAgent) gives them.
      var prerendering: [(String, JSONValue)] = []
      for path in ["/ua-hints", "/echo/headers", "/ua-hints/frame"] {
        for r in await f.get("/__requests", ["path": path]).array ?? [] where r["headers"]["purpose"].string == "prefetch;prerender" {
          prerendering.append((path, r))
        }
      }
      ctx.log("prerender requests: \(prerendering.map { "\($0.0) \($0.1["headers"]["ua"].string?.suffix(24) ?? "-")" })")
      ctx.log("the prerendered page's own requests: \(prerendering.filter { $0.0 != "/ua-hints" }.count)")
      for (path, r) in prerendering {
        ctx.expectEqual(r["headers"]["ua"].string, edge.userAgent, "prerender request \(path): Edge's user agent")
      }
      ctx.expectEqual(try await ctx.js(browser, "navigator.userAgent").string, edge.userAgent, "the shown page: Edge's user agent")
    }

    // Speculation-rules prefetches (no prerender): Chromium sends them with the embedder's user agent; patch 0076 gives
    // them their site's. A Safari site's prefetch carries Safari's user agent and no client hints. An Edge site's
    // prefetch that redirects to an unset site goes out as Edge and is dropped at the hop (another entry), so no
    // second request carries Edge's user agent to the unset site.
    s.test("site user agent: engine path (patch 0076) gives speculation-rules prefetches their site's user agent, and drops one that redirects to another choice",
           timeout: 120, requires: web) { ctx in
      _ = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      guard app.runtime.engine.decidesSiteUserAgents else {
        try ctx.skip("needs an engine with Chromium patch 0076's page switch (dew_site_user_agent_navigations_v1)")
      }
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
      let host = try ctx.unwrap(try ctx.fixture("/ua-hints").host(), "fixture host")
      @MainActor func requests(_ path: String, _ marker: String) async -> [JSONValue] {
        (await f.get("/__requests", ["path": path]).array ?? []).filter { ($0["url"].string ?? "").contains(marker) }
      }
      let row = PagePreference(host: host)
      sites.store.add(row)
      defer {
        sites.store.remove(row)
        sites.store.didChange(nil)
      }
      @MainActor func page(as title: String, _ n: String) async throws -> (any BrowserHandle, UserAgentOverride, BrowserTab) {
        row.userAgent = title
        sites.store.didChange(row)
        let url = try ctx.fixture("/ua-hints", ["n": n])
        let o = try ctx.unwrap(app.runtime.userAgent(for: url), "\(title)'s override")
        let tab = try ctx.unwrap(app.actions.createTab(in: nil, url: url, switchToTab: true), "a page")
        try await ctx.waitUntil("the page loaded", timeout: 15) { tab.liveState.loadState == .loaded(nil) }
        let browser = try ctx.unwrap(app.runtime.browser(for: tab), "browser")
        _ = try await ctx.waitForJS(browser, "window.__ua || null", timeout: 20)
        return (browser, o, tab)
      }
      @MainActor func prefetch(_ browser: any BrowserHandle, _ url: URL) async throws {
        // Chromium starts no prefetch for a page that isn't visible yet.
        _ = try await ctx.waitForJS(browser, "document.visibilityState === 'visible' ? true : null", timeout: 10)
        _ = try await browser.evaluateJavaScript("""
          (() => { const s = document.createElement('script'); s.type = 'speculationrules';
            s.textContent = JSON.stringify({ prefetch: [{ source: 'list', urls: ['\(url.absoluteString)'] }] });
            document.head.append(s); return true; })()
          """)
      }

      // A Safari site's prefetch of its own page: Safari's user agent, no client hints.
      let (safariPage, safari, safariTab) = try await page(as: "Safari", "pf-page")
      try await prefetch(safariPage, try ctx.fixture("/ua-hints", ["n": "pf-target"]))
      _ = await ctx.poll(timeout: 8, interval: 0.1) { await !requests("/ua-hints", "n=pf-target").isEmpty }
      let fetched = await requests("/ua-hints", "n=pf-target").first
      ctx.log("Safari prefetch: \(fetched?.brief(400) ?? "none")")
      ctx.expectEqual(fetched?["headers"]["purpose"].string, "prefetch", "Safari prefetch: a prefetch's request (Sec-Purpose)")
      ctx.expectEqual(fetched?["headers"]["ua"].string, safari.userAgent, "Safari prefetch: Safari's user agent")
      ctx.expect(fetched?["headers"]["chUA"].string == nil, "Safari prefetch: no client hints", fetched?["headers"]["chUA"].brief() ?? "")
      app.actions.removeTab(safariTab, canUndo: false)

      // An Edge site's prefetch of its own redirect to an unset site (localhost): the first hop as Edge, then dropped.
      let (edgePage, edge, edgeTab) = try await page(as: "Edge", "pfr-page")
      defer { app.actions.removeTab(edgeTab, canUndo: false) }
      var target = try ctx.unwrap(URLComponents(url: try ctx.fixture("/ua-hints", ["n": "pfr-target"]), resolvingAgainstBaseURL: false), "url")
      target.host = "localhost"
      let unset = try ctx.unwrap(target.url, "unset target")
      try await prefetch(edgePage, try ctx.fixture("/redirect", ["to": unset.absoluteString, "n": "pfr-hop"]))
      _ = await ctx.poll(timeout: 8, interval: 0.1) { await !requests("/redirect", "n=pfr-hop").isEmpty }
      await ctx.sleep(2)
      let hop = await requests("/redirect", "n=pfr-hop").first
      let second = await requests("/ua-hints", "n=pfr-target").filter { $0["headers"]["purpose"].string != nil }
      ctx.log("Edge prefetch: first hop \(hop?.brief(400) ?? "none"); prefetched after the redirect \(second.count)")
      ctx.expectEqual(hop?["headers"]["purpose"].string, "prefetch", "Edge prefetch: the first hop is a prefetch's request")
      ctx.expectEqual(hop?["headers"]["ua"].string, edge.userAgent, "Edge prefetch: the first hop carries Edge's user agent")
      for r in second {
        ctx.expect(r["headers"]["ua"].string != edge.userAgent, "Edge prefetch: the unset site never gets Edge's user agent")
        ctx.expect(!(r["headers"]["chUA"].string ?? "").contains("Microsoft Edge"), "Edge prefetch: nor Edge's brands")
      }

      // The control: localhost set to Edge too, so both hops share one entry. Chromium follows the same redirect and
      // prefetches the second hop as Edge (its client hints re-applied from that entry), so the drop above is Dew's.
      let localRow = PagePreference(host: "localhost")
      localRow.userAgent = "Edge"
      sites.store.add(localRow)
      sites.store.didChange(localRow)
      defer { sites.store.remove(localRow) }
      var controlTarget = try ctx.unwrap(URLComponents(url: try ctx.fixture("/ua-hints", ["n": "pfc-target"]), resolvingAgainstBaseURL: false), "url")
      controlTarget.host = "localhost"
      let control = try ctx.unwrap(controlTarget.url, "control target")
      try await prefetch(edgePage, try ctx.fixture("/redirect", ["to": control.absoluteString, "n": "pfc-hop"]))
      @MainActor func controlPrefetched() async -> [JSONValue] {
        await requests("/ua-hints", "n=pfc-target").filter { $0["headers"]["purpose"].string != nil }
      }
      let followed = await ctx.poll(timeout: 8, interval: 0.1) { await !controlPrefetched().isEmpty }
      let controlHop = await controlPrefetched().first
      ctx.log("Edge prefetch control: first hop \(await requests("/redirect", "n=pfc-hop").first?.brief(300) ?? "none"); second hop \(controlHop?.brief(400) ?? "none")")
      ctx.expect(followed, "control: a redirect between two Edge sites is followed and prefetched")
      ctx.expectEqual(controlHop?["headers"]["purpose"].string, "prefetch", "control: the second hop is a prefetch's request")
      ctx.expectEqual(controlHop?["headers"]["ua"].string, edge.userAgent, "control: the second hop carries Edge's user agent")
      ctx.expect((controlHop?["headers"]["chUA"].string ?? "").contains("Microsoft Edge"), "control: and Edge's brands",
                 controlHop?["headers"]["chUA"].brief() ?? "")
    }

    // A measurement, not a check (its name starts "measure:", so `ui/site user agent*` leaves it out): how long a
    // navigation into an Edge site takes, in a page that alternates between it and an unset site. Run once as is and
    // once with `DEW_SITE_USER_AGENT_CDP=1` (the DevTools path's hold) on the same engine and host.
    s.test("measure: site user agent navigation into a preset site", timeout: 240, requires: web) { ctx in
      _ = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
      @MainActor func on(_ host: String, _ n: String) throws -> URL {
        var c = try ctx.unwrap(URLComponents(url: try ctx.fixture("/tab", ["n": n]), resolvingAgainstBaseURL: false), "url")
        c.host = host
        return try ctx.unwrap(c.url, "url on \(host)")
      }
      let edgeHost = try ctx.unwrap(try ctx.fixture("/tab").host(), "fixture host")
      let preference = PagePreference(host: edgeHost)
      preference.userAgent = "Edge"
      sites.store.add(preference)
      sites.store.didChange(preference)
      defer {
        sites.store.remove(preference)
        sites.store.didChange(nil)
      }
      let tab = try ctx.unwrap(app.actions.createTab(in: nil, url: try on("localhost", "start"), switchToTab: true), "a page")
      defer { app.actions.removeTab(tab, canUndo: false) }
      try await ctx.waitUntil("the first page loaded", timeout: 15) { tab.liveState.loadState == .loaded(nil) }
      let browser = try ctx.unwrap(app.runtime.browser(for: tab), "browser")
      var times: [Double] = []
      for i in 0..<12 {
        for (host, record) in [("localhost", false), (edgeHost, true)] {
          let url = try on(host, "m\(i)")
          let t0 = Date()
          browser.load(url)
          try await ctx.waitUntil("at \(url.host() ?? "")", timeout: 15) {
            browser.state.url == url && !browser.state.isLoading && browser.state.mainContentLoadedAt != nil
          }
          if record, i >= 2 { times.append(Date().timeIntervalSince(t0) * 1000) }   // two warm-up rounds
        }
      }
      let sorted = times.sorted()
      let median = sorted[sorted.count / 2], p90 = sorted[min(sorted.count - 1, sorted.count * 9 / 10)]
      let mode = app.runtime.engine.decidesSiteUserAgents ? "engine (0076)" : "DevTools hold"
      ctx.log("measure: \(mode): into the Edge site, \(times.count) runs, median \(Int(median)) ms, p90 \(Int(p90)) ms, all \(times.map { Int($0) })")
    }

    // In one page: an unset site, then an Edge site, then the unset site again. Every request of each site (the
    // fixture server's log: the first one too, before a Critical-CH retry) carries that site's user agent and hints:
    // Edge's going in, Dew's own coming back.
    s.test("site user agent: going between an Edge site and an unset one in the same page switches the user agent from the first request",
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
    s.test("site user agent: Back twice from an Edge site lands on the first page with the history unchanged",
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

    // Redirects and pop-ups: a redirect into an Edge site (a short link) and out of it (its sign-in on another site),
    // and a pop-up the page opens to it, each carry their site's user agent and hints from the first request.
    s.test("site user agent: redirects into and out of an Edge site and a pop-up to it take the site's user agent from the first request",
           timeout: 120, requires: web) { ctx in
      _ = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let f = try ctx.unwrap(ctx.fixtures, "fixtures")
      let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
      @MainActor func on(_ host: String, _ path: String, _ query: [String: String]) throws -> URL {
        var c = try ctx.unwrap(URLComponents(url: try ctx.fixture(path, query), resolvingAgainstBaseURL: false), "url")
        c.host = host
        return try ctx.unwrap(c.url, "url on \(host)")
      }
      let edgeHost = try ctx.unwrap(try ctx.fixture("/ua-hints").host(), "fixture host")
      let start = try on("localhost", "/ua-hints", ["n": "rp-start"])
      let edgeTarget = try on(edgeHost, "/ua-hints", ["n": "rp-in"])
      let shortLink = try on("localhost", "/redirect", ["to": edgeTarget.absoluteString])
      let outTarget = try on("localhost", "/ua-hints", ["n": "rp-out"])
      let signIn = try on(edgeHost, "/redirect", ["to": outTarget.absoluteString])
      let popupURL = try on(edgeHost, "/ua-hints", ["n": "rp-popup"])
      let preference = PagePreference(host: edgeHost)
      preference.userAgent = "Edge"
      sites.store.add(preference)
      defer { sites.store.remove(preference) }
      let expected = try ctx.unwrap(app.runtime.userAgent(for: edgeTarget), "Edge's override")
      let edgeCH = expected.metadata?.brands.map { "\"\($0.brand)\";v=\"\($0.version)\"" }.joined(separator: ", ")

      let tab = try ctx.unwrap(app.actions.createTab(in: nil, url: start, switchToTab: true), "a page")
      defer { app.actions.removeTab(tab, canUndo: false) }
      try await ctx.waitUntil("the unset page loaded", timeout: 15) { tab.liveState.loadState == .loaded(nil) }
      let browser = try ctx.unwrap(app.runtime.browser(for: tab), "browser")
      @MainActor func arrive(_ n: String) async throws -> JSONValue {
        try await ctx.waitForJS(browser, "location.search === '?n=\(n)' && window.__ua ? window.__ua : null", timeout: 20)
      }
      let first = try await arrive("rp-start")
      let ownUA = try ctx.unwrap(first["main"]["navigation"]["user-agent"].string, "Dew's own user agent")
      let ownCH = try ctx.unwrap(first["main"]["navigation"]["sec-ch-ua"].string, "Dew's own Sec-CH-UA")

      _ = try await browser.evaluateJavaScript("location.href = '\(shortLink.absoluteString)'; true")
      _ = try await arrive("rp-in")
      _ = try await browser.evaluateJavaScript("location.href = '\(signIn.absoluteString)'; true")
      _ = try await arrive("rp-out")
      // A pop-up window (with a window's features), from a click.
      _ = try await browser.evaluateJavaScript(
        "window.__popup = window.open('\(popupURL.absoluteString)', 'ua-popup', 'width=520,height=640'); true", userGesture: true)
      try await ctx.waitUntil("the pop-up's page was requested", timeout: 15) {
        ((await f.get("/__requests", ["path": "/ua-hints"]).array) ?? []).contains { ($0["url"].string ?? "").contains("n=rp-popup") }
      }
      _ = try? await browser.evaluateJavaScript("window.__popup && window.__popup.close(); true")

      let log = await f.get("/__requests", ["path": "/ua-hints"]).array ?? []
      func requests(_ n: String) -> [JSONValue] { log.filter { ($0["url"].string ?? "").contains("n=\(n)") } }
      let rows: [(n: String, what: String, ua: String, ch: String?)] = [
        ("rp-in", "redirected into the Edge site", expected.userAgent, edgeCH),
        ("rp-out", "redirected out of it", ownUA, ownCH),
        ("rp-popup", "the pop-up to the Edge site", expected.userAgent, edgeCH),
      ]
      for (n, what, ua, ch) in rows {
        let seen = requests(n)
        ctx.expect(!seen.isEmpty, "\(what): the server saw it")
        for (i, r) in seen.enumerated() {
          ctx.expectEqual(r["headers"]["ua"].string, ua, "\(what), request \(i + 1): User-Agent")
          ctx.expectEqual(r["headers"]["chUA"].string, ch, "\(what), request \(i + 1): Sec-CH-UA")
        }
      }
    }

    // Service and shared workers start in the browser with the engine's own user agent; pending Chromium patch 0076
    // gives them their site's (`TabRuntime.syncWorkerUserAgents`), their script's request included.
    s.test("site user agent: service and shared workers get the site's user agent and client hints (patch 0076; Dew unchanged)",
           timeout: 120, requires: web) { ctx in
      _ = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      guard app.runtime.engine.supportsWorkerUserAgents else {
        try ctx.skip("needs an engine with Chromium patch 0076 (dew_worker_user_agents_v1)")
      }
      let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
      func brands(_ v: JSONValue) -> [UserAgentMetadata.Brand] {
        (v.array ?? []).map { UserAgentMetadata.Brand($0["brand"].string ?? "?", $0["version"].string ?? "?") }
      }
      @MainActor func load(_ title: String?) async throws -> (result: JSONValue, expected: UserAgentOverride?) {
        let url = try ctx.fixture("/ua-hints/workers", ["as": title ?? "dew"])
        let host = try ctx.unwrap(url.host(), "fixture host")
        var row: PagePreference?
        if let title {
          let preference = PagePreference(host: host)
          preference.userAgent = title
          sites.store.add(preference)
          sites.store.didChange(preference)   // as Settings does: the engine's worker table follows
          row = preference
        }
        defer {
          if let row {
            sites.store.remove(row)
            sites.store.didChange(nil)
          }
        }
        let expected = app.runtime.userAgent(for: url)
        let tab = try ctx.unwrap(app.actions.createTab(in: nil, url: url, switchToTab: true), "a page")
        defer { app.actions.removeTab(tab, canUndo: false) }
        try await ctx.waitUntil("the page loaded", timeout: 15) { tab.liveState.loadState == .loaded(nil) }
        let browser = try ctx.unwrap(app.runtime.browser(for: tab), "browser")
        let result = try await ctx.waitForJS(browser, "window.__ua || null", timeout: 20)
        ctx.log("workers \(title ?? "Dew"): \(result.brief(1600))")
        return (result, expected)
      }

      for title in ["Chrome", "Edge"] {
        let (result, expected) = try await load(title)
        let o = try ctx.unwrap(expected, "\(title): the site's override")
        let m = try ctx.unwrap(o.metadata, "\(title): its client hints")
        for context in ["service", "shared"] {
          let r = result[context]
          let what = "\(title) \(context) worker"
          ctx.expect(r["error"] == .null, "\(what): read without an error", r["error"].brief())
          ctx.expectEqual(r["userAgent"].string, o.userAgent, "\(what): navigator.userAgent")
          ctx.expectEqual(brands(r["brands"]), m.brands, "\(what): userAgentData.brands")
          ctx.expectEqual(r["platform"].string, "macOS", "\(what): userAgentData.platform")
          ctx.expectEqual(r["mobile"].bool, false, "\(what): userAgentData.mobile")
          let high = r["high"]
          ctx.expectEqual(brands(high["fullVersionList"]), m.fullVersionList, "\(what): fullVersionList")
          ctx.expectEqual(high["platformVersion"].string, m.platformVersion, "\(what): platformVersion")
          ctx.expectEqual(high["architecture"].string, m.architecture, "\(what): architecture")
          ctx.expectEqual(high["bitness"].string, "64", "\(what): bitness")
          // Its fetch: the user agent and, as in Chrome, no client hints (Chromium adds them to frames' requests only).
          let h = r["fetchHeaders"]
          ctx.expectEqual(h["user-agent"].string, o.userAgent, "\(what) fetch: User-Agent")
          let hints = (h.object ?? [:]).keys.filter { $0.hasPrefix("sec-ch-ua") }.sorted()
          ctx.expect(hints.isEmpty, "\(what) fetch: no client hints, as Chrome's workers send none", "\(hints)")
          ctx.expectEqual(r["scriptHeaders"]["user-agent"].string, o.userAgent, "\(what): its script's request User-Agent")
          // The browser makes that request and adds no client hints to it: none of Dew's own go out beside Edge's UA.
          let scriptHints = (r["scriptHeaders"].object ?? [:]).keys.filter { $0.hasPrefix("sec-ch-ua") }.sorted()
          ctx.expect(scriptHints.isEmpty, "\(what): its script's request carries no client hints", "\(scriptHints)")
        }
      }

      let (dew, none) = try await load(nil)
      ctx.expect(none == nil, "Dew: no override")
      for context in ["service", "shared"] {
        let r = dew[context]
        let shown = brands(r["brands"]).map(\.brand)
        ctx.expect(r["error"] == .null, "Dew \(context) worker: read without an error", r["error"].brief())
        ctx.expect(shown.contains("Chromium") && !shown.contains("Google Chrome") && !shown.contains("Microsoft Edge"),
                   "Dew \(context) worker: its own brands", "\(shown)")
        ctx.expectEqual(r["scriptHeaders"]["user-agent"].string, r["userAgent"].string, "Dew \(context) worker: script and worker agree")
      }
    }
  }
}
