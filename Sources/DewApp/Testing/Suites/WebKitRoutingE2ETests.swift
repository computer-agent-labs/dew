#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine
import WebKit

@MainActor private final class Samples { var all = 0, moving = 0, browserAsVideo = 0 }

@MainActor private final class Pick { var ids: [String] = [], done = false }

@MainActor private final class PendingCookieWrites { var callbacks: [@MainActor @Sendable () -> Void] = [] }

/// WebKit routing (Settings › Websites › Default settings › Engine, `DefaultEngineChoice`; `WebKitRouting`) in the real
/// app, against the fixture server: `scripts/run-e2e.sh webkit-routing` (explicit only). The fixture server's primary
/// origin is added to the DRM list for each test (`DRMRouteMatcher.e2eHosts`, `host:port`), its alt origin isn't.
/// - Tests/Fixtures/drm/eme-fails.html: protected playback fails in both engines (WebKit: EZDRM's FairPlay stream with
///   its license refused, a stall on a FairPlay element, physical Macs only: Chromium by itself after
///   `ProtectedPlaybackClassifier.webKitKeyWaitSeconds`, nothing saved; Chromium: FairPlay refused, then the page's
///   stream fails, an explicit error);
/// - Tests/Fixtures/drm/license-refused.html: Chromium, a Widevine stream whose license server answers 403; the page shows
///   its own error and leaves its video element paused, the key session open (a license request no update answered);
///   other modes hold the request until play, answer it at 8 s, or answer one session beside a refused one;
/// - Tests/Fixtures/drm/fairplay.html: the DRM lab's FairPlay fixture (EZDRM's public demo stream and license server);
///   `?lic=deny` refuses the license. FairPlay plays only on a physical Mac (a virtual one makes no license request):
///   those two are for physical Macs.
/// Open in Safari / Brave are recorded (`WebKitRouting.openInApp`), never opened on the test Mac; Brave is the only other
/// browser installed as far as the tests go (`setUp`).
final class WebKitRoutingE2ESuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("webkit-routing", explicitOnly: true) { s in
      s.summary = "Play protected video with WebKit: routing to a WebKit page, the funnel (WebKit → Chromium → the bar), the menu's exits, private stores, FairPlay, Chromium's page loads"
      let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]
      // The run's WebKit store goes with it (its id is this run's data folder's: nothing of it is anyone else's).
      s.tearDown = { _ in
        guard let app = (NSApp.delegate as? AppDelegate)?.appState,
              let engine = app.runtime.engine.routing?.webKit as? WebKitBrowserEngine,
              engine.storeIdentifier(for: .shared) != nil else { return }
        await engine.closeAccountProfiles()
        await engine.deleteProfileData(.shared)
      }

      // First: "on before the first WebKit page" is before any of the suite's WebKit pages.
      s.test("Chromium page loads: off, on before the first WebKit page, on with a live WebKit page, each held to an A/A arm laid out as it is", timeout: 1500,
             requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: false)
        // The alt origin isn't listed: these loads stay in Chromium whatever the switch says.
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        let tree = try await ctx.workspace(d, "Paired loads", tree: [("page", []), ("live", [])],
                                           urls: [f.url("/nav/a.html", ["n": "paired"], alt: true), try ctx.fixture("/drm/plain.html", ["n": "live"])])
        try await ctx.clickRow(d, w, tree["page"])
        let b = try await ctx.readyBrowser(d, w, tree["page"], fixtureReady: false)
        ctx.expectEqual(b.pageEngine, .chromium, "b.pageEngine")
        let liveTab = try ctx.unwrap(UUID(uuidString: tree["live"]).flatMap { app.library.tab(withID: $0) }, "the live page's tab")
        var n = 0
        @MainActor func loadOnce() async throws -> Double {
          n += 1
          let url = f.url("/nav/b.html", ["n": "p\(n)"], alt: true)
          // 20 ms after the last load ended and the switch was set: a load started at once also took on the previous
          // page's tail and the switch's change (the on arms 2-5 ms over the off ones with nothing between), not its own
          // time.
          await ctx.sleep(0.02)
          let t0 = Date()
          b.load(url)
          // Looked at every 2 ms: at the usual 20 ms a load's time is rounded up to the next look, coarser than the
          // slowdowns the rule below is there to catch.
          try await ctx.waitUntil("load \(n)", timeout: 15, poll: 0.002) {
            !b.state.isLoading && b.state.url == url && b.state.mainContentLoadedAt != nil
          }
          return Date().timeIntervalSince(t0) * 1000
        }
        @MainActor func q(_ a: [Double], _ p: Double) -> Double { let s = a.sorted(); return s[min(s.count - 1, Int(Double(s.count) * p))] }
        @MainActor func median(_ a: [Double]) -> Double { q(a, 0.5) }
        let rounds = 240
        var arms: [String: [Double]] = ["off": [], "on-cold": [], "off-aa": [], "off-2": [], "on-live": [], "off-2b": []]
        // 1. Off, on before the first WebKit page (Chromium's documents with the EME watch), and off again: an A/A arm in
        // the same position, which gives the rule below this run's own noise. The three take turns; the order rotates.
        let orders = [["off", "on-cold", "off-aa"], ["on-cold", "off-aa", "off"], ["off-aa", "off", "on-cold"]]
        for i in 0..<rounds {
          for arm in orders[i % orders.count] {
            Self.setSwitch(app, arm == "on-cold")
            arms[arm]!.append(try await loadOnce())
          }
        }
        ctx.expect(app.runtime.engine.routing?.webKit == nil, "no WebKit engine made by Chromium pages' loads, the switch off or on")
        // 2. Off with no WebKit page against on with a live WebKit page (a listed page loaded in the workspace's other
        // tab), and off again (this layout's A/A arm), in short blocks of 20 loads taking turns, the order rotating, six
        // blocks each: a block starts 2 s after its WebKit page was made or closed, so it measures a live page, not one
        // starting; the three arms' j-th blocks come together, so the host's drift over the run falls on all three, and
        // what is left of it between blocks is in the A/A arm too.
        let block = 20
        let blockOrders = [["off-2", "on-live", "off-2b"], ["on-live", "off-2b", "off-2"], ["off-2b", "off-2", "on-live"]]
        for arm in Array(repeating: blockOrders.joined(), count: 2).joined() {
          if arm == "on-live" {
            Self.setSwitch(app, true)
            let live = try ctx.unwrap(app.runtime.ensureBrowser(for: liveTab), "live WebKit page")
            try await ctx.waitUntil("the WebKit page is live", timeout: 15) {
              live.pageEngine == .webkit && !live.state.isLoading && live.state.mainContentLoadedAt != nil
            }
          } else {
            app.runtime.unload(liveTab)
            Self.setSwitch(app, false)
          }
          await ctx.sleep(2)
          for _ in 0..<block { arms[arm]!.append(try await loadOnce()) }
        }
        app.runtime.unload(liveTab)
        if let data = try? JSONSerialization.data(withJSONObject: arms) { _ = ctx.attach(data, name: "loads.json") }
        for name in ["off", "on-cold", "off-aa", "off-2", "on-live", "off-2b"] {
          let a = arms[name]!
          ctx.log("loads \(name): n \(a.count), p50 \(String(format: "%.1f", q(a, 0.5))) ms, p95 \(String(format: "%.1f", q(a, 0.95))) ms")
          ctx.metric("webkit_routing.load_\(name)_p50_ms", q(a, 0.5), unit: "ms")
          ctx.metric("webkit_routing.load_\(name)_p95_ms", q(a, 0.95), unit: "ms")
        }
        // The rule: an arm regresses when either of two things is past what this run's own noise gives, in the arm's own
        // layout (part 1's loads one by one in turn, part 2's in blocks), each at 99.5%:
        // - its loads, paired with the off arm's (load i with load i: the same round, or the same turn of blocks), take
        //   longer in the median than its layout's A/A arm's pairs do, by more than the bootstrap's spread of that median
        //   and at least 2 ms (a slowdown of every load);
        // - its p95 is over the off arm's by more than the bootstrap's spread of the difference of two p95s drawn from the
        //   layout's off loads (a slowdown of some loads, which a median doesn't see).
        // The bootstrap draws what the layout takes in one go: a load in part 1, a block of 20 in part 2, so the drift
        // between blocks is in part 2's bars. A rule with a fixed margin (the p95 within 10% and 5 ms) failed its own A/A
        // arm 2 runs in 10 on the test Macs: a p95 of 120 fixture loads moves by more than that from run to run. The A/A
        // arms are held to the same rule, reported only: what the rule gives when nothing differs.
        var rng = SplitMix64(seed: 0x5EED)
        @MainActor func chunks(_ a: [Double], _ size: Int) -> [[Double]] { stride(from: 0, to: a.count, by: size).map { Array(a[$0..<min($0 + size, a.count)]) } }
        @MainActor func drawn(_ chunks: [[Double]], _ n: Int) -> [Double] { (0..<n).flatMap { _ in chunks[Int(rng.next() % UInt64(chunks.count))] } }
        // Each arm: its off arm, its layout's A/A arm, the loads its p95 bar draws from, and how many loads come in one go.
        let rows: [(name: String, off: String, aa: String, pool: String, size: Int)] = [
          ("on-cold", "off", "off-aa", "off-aa", 1), ("off-aa", "off", "off-aa", "on-cold", 1),
          ("on-live", "off-2", "off-2b", "off-2b", block), ("off-2b", "off-2", "off-2b", "on-live", block),
        ]
        for row in rows {
          let arm = arms[row.name]!, base = arms[row.off]!
          let pairs = zip(arm, base).map { $0 - $1 }
          let aaPairs = zip(arms[row.aa]!, base).map { $0 - $1 }
          let aaChunks = chunks(aaPairs, row.size)
          let aaMedian = median(aaPairs)
          let medianSpread = q((0..<1000).map { _ in median(drawn(aaChunks, aaChunks.count)) - aaMedian }, 0.995)
          let shift = median(pairs) - (row.name == row.aa ? 0 : aaMedian), medianBar = max(medianSpread, 2)
          let pool = chunks(base, row.size) + chunks(arms[row.pool]!, row.size)
          let p95Delta = q(arm, 0.95) - q(base, 0.95)
          let n = arm.count / row.size, nBase = base.count / row.size
          let p95Bar = q((0..<1000).map { _ in q(drawn(pool, n), 0.95) - q(drawn(pool, nBase), 0.95) }, 0.995)
          let holds = shift <= medianBar && p95Delta <= p95Bar
          let detail = String(format: "median paired delta %.1f ms past the A/A's (bar %.1f), p95 %.1f vs %.1f ms: %+.1f (bar %.1f)",
                              shift, medianBar, q(arm, 0.95), q(base, 0.95), p95Delta, p95Bar)
          ctx.metric("webkit_routing.load_\(row.name)_paired_median_delta_ms", median(pairs), unit: "ms")
          ctx.log("\(row.name): \(detail) (rule \(holds ? "holds" : "fails"))")
          if row.name != row.aa {
            ctx.expect(holds, "\(row.name): no regression against its off arm past this run's own noise", detail)
          }
        }
      }

      s.test("on by default; turned off, a listed page opens in Chromium and no WebKit is made", timeout: 60, requires: web) { ctx in
        ctx.expect(Preferences(defaults: UserDefaults(suiteName: "webkit-routing-default-\(UUID())")!).playProtectedVideoWithWebKit,
                   "the switch is on on a new Mac")
        let (app, d, w) = try await Self.setUp(ctx, on: false)
        ctx.expect(app.runtime.engine.routing != nil, "the app's engine routes (RoutingEngine)")
        let madeBefore = app.runtime.engine.routing?.webKit != nil
        let (tab, b) = try await Self.open(ctx, app, d, w, "/drm/plain.html")
        ctx.expectEqual(b.pageEngine, .chromium, "off: Chromium")
        ctx.expectEqual(tab.liveState.pageEngine, .chromium, "tab.liveState.pageEngine")
        if !madeBefore { ctx.expect(app.runtime.engine.routing?.webKit == nil, "off: the WebKit engine was never made") }
        ctx.expect(app.runtime.contextMenuActions(for: tab, context: ContextMenuContext(pageURL: b.state.url)).allSatisfy { !$0.id.hasPrefix("webkit.") },
                   "off: no WebKit items in the page's menu")
      }

      s.test("a listed page opens in a WebKit page with the Safari-shaped user agent; an unlisted one in Chromium", timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let (tab, b) = try await Self.open(ctx, app, d, w, "/drm/plain.html")
        ctx.expectEqual(b.pageEngine, .webkit, "listed: WebKit")
        ctx.expectEqual(tab.liveState.pageEngine, .webkit, "tab.liveState.pageEngine")
        let ua = try ctx.unwrap(try await Self.js(b, "navigator.userAgent") as? String, "the user agent")
        ctx.log("WebKit page user agent: \(ua)")
        let safari = SafariShapedUserAgent.installedSafariVersion()
        ctx.log("installed Safari: \(safari ?? "none")")
        if let version = SafariShapedUserAgent.validatedSafariVersion(safari) {
          ctx.expect(ua.hasSuffix(" Version/\(version) Safari/\(SafariShapedUserAgent.frozenWebKitToken)"), "Version/<Safari> Safari/<WebKit token>", ua)
        }
        ctx.expect(ua.contains("AppleWebKit/") && !ua.contains("Chrome/") && !ua.contains("Dew"), "WebKit's, no Chrome or Dew token", ua)
        // The page shows: the WebKit view is in the window and drew.
        try await ctx.waitUntil("the WebKit page's view is on screen", timeout: 10) {
          (app.runtime.shownView(for: tab)?.window) != nil
        }
        await Self.captureBoth(ctx, app, w, "webkit-page")
        let unlisted = try await Self.open(ctx, app, d, w, "/drm/plain.html", alt: true)
        ctx.expectEqual(unlisted.1.pageEngine, .chromium, "the alt origin isn't listed: Chromium")
        // Its first document's paint check saw two frames drawn (WebKit runs animation frames for the view).
        let page = try ctx.unwrap(b as? WebKitBrowserHandle, "the WebKit page")
        try await ctx.waitUntil("the paint check answered", timeout: 3) { !page.paintChecks.isEmpty }
        let check = try ctx.unwrap(page.paintChecks.first, "the first document's paint check")
        ctx.log("first load paint check: drew \(check.drew), \(check.ms) ms")
        ctx.metric("webkit_routing.first_load_paint_check_ms", Double(check.ms), unit: "ms")
        ctx.expect(check.drew, "the first load's paint check saw two frames drawn, not its 1.5 s timeout", "\(check.ms) ms")
      }

      // A site's "User agent" on a WebKit page (`TabRuntime.siteSettings(_:for:)`, the navigation's `_customUserAgent`):
      // the page's request, navigator.userAgent, its fetch, its frame and its worker send the site's choice. Dew and
      // Safari: WebKit's own (Safari's shape); Chrome and Edge: a Chromium page's strings; Mobile: Safari on an iPhone. A
      // change in the site's row reloads the open page with it; with no row, the default row's.
      s.test("site settings: a WebKit page sends its site's User agent from its first request, and a change reloads it with the new one",
             timeout: 150, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
        let host = try ctx.unwrap(try ctx.fixture("/").host(), "fixture host")
        let row = PagePreference(host: host)
        sites.store.add(row)
        let defaultAgent = app.library.defaultPagePreference.userAgent
        ctx.onCleanup {
          sites.store.remove(row)
          app.library.defaultPagePreference.userAgent = defaultAgent
          sites.store.didChange(nil)
        }
        let (_, b) = try await Self.open(ctx, app, d, w, "/ua-hints")
        ctx.expectEqual(b.pageEngine, .webkit, "listed: WebKit")
        @MainActor func sent(_ wanted: String?) async throws -> JSONValue {
          let match = try wanted.map { "window.__ua.main.userAgent === " + String(decoding: try JSONEncoder().encode($0), as: UTF8.self) } ?? "true"
          return try await ctx.waitForJS(b, "(window.__ua && window.__ua.main && \(match)) ? window.__ua : null", timeout: 20)
        }
        @MainActor func expectSent(_ ua: JSONValue, _ agent: String, _ what: String) {
          ctx.expectEqual(ua["main"]["navigation"]["user-agent"].string, agent, "\(what): the page's request")
          ctx.expectEqual(ua["main"]["userAgent"].string, agent, "\(what): navigator.userAgent")
          ctx.expectEqual(ua["main"]["fetchHeaders"]["user-agent"].string, agent, "\(what): its fetch")
          ctx.expectEqual(ua["frame"]["userAgent"].string, agent, "\(what): its frame")
          ctx.expectEqual(ua["worker"]["userAgent"].string, agent, "\(what): its worker")
          ctx.expect(ua["main"]["hasUserAgentData"] != .bool(true), "\(what): no client hints on WebKit")
        }
        let own = try ctx.unwrap(try await sent(nil)["main"]["userAgent"].string, "WebKit's own user agent")
        ctx.log("WebKit's own: \(own)")
        ctx.expect(own.contains("Version/") && !own.contains("Chrome/"), "Dew: WebKit's own, Safari's shape", own)
        let major = SiteUserAgent.chromeMajorVersion(in: app.runtime.engine.versionDescription) ?? SiteUserAgent.fallbackChromeMajorVersion
        for title in ["Chrome", "Mobile", "Edge", "Safari"] {
          let agent = SiteUserAgent.webKitValue(for: title, chromeMajorVersion: major) ?? own
          row.userAgent = title
          sites.store.didChange(row)
          let ua = try await sent(agent)
          ctx.log("\(title): \(agent)")
          expectSent(ua, agent, title)
        }
        ctx.expect(SiteUserAgent.webKitValue(for: "Mobile", chromeMajorVersion: major)?.contains("(iPhone;") == true, "Mobile: Safari on an iPhone")
        row.userAgent = nil
        app.library.defaultPagePreference.userAgent = "Edge"
        sites.store.didChange(nil)
        let edge = try ctx.unwrap(SiteUserAgent.webKitValue(for: "Edge", chromeMajorVersion: major), "Edge")
        expectSent(try await sent(edge), edge, "the default row's Edge")
      }

      // A site's "Auto-Play" on a WebKit page (the navigation's `_autoplayPolicy`, as Safari's per-site Auto-Play), at its
      // next load: Allow plays everything; Silent only plays the muted video, the one with sound and a `play()` without a
      // click wait for a click; Never waits for a click, muted included. The fixture's cross-site and sandboxed frames are
      // logged (WebKit's policy is the page's).
      s.test("site settings: Auto-Play on a WebKit page: Allow plays all, Silent only plays muted video until a click, Never waits for a click",
             timeout: 150, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let sites = try ctx.unwrap(app.commandSystem?.sitePreferences, "the site settings store")
        let host = try ctx.unwrap(try ctx.fixture("/").host(), "fixture host")
        let row = PagePreference(host: host)
        sites.store.add(row)
        ctx.onCleanup {
          sites.store.remove(row)
          sites.store.didChange(nil)
        }
        let (_, b) = try await Self.open(ctx, app, d, w, "/nav/a.html")
        ctx.expectEqual(b.pageEngine, .webkit, "listed: WebKit")
        @MainActor func load(_ permission: PagePreference.Permission) async throws {
          row.autoPlay = permission
          sites.store.didChange(row)
          let label = "\(permission)"
          b.load(try ctx.fixture("/media/autoplay.html", ["setting": label]))
          try await ctx.waitForJS(b, "window.__ready === true && new URLSearchParams(location.search).get('setting') === '\(label)'", timeout: 15)
        }
        @MainActor func paused(_ id: String) async throws -> Bool {
          try await ctx.js(b, "document.getElementById('\(id)').paused") == .bool(true)
        }
        @MainActor func frames() async throws -> String {
          try await ctx.js(b, "JSON.stringify(window.__frames)").string ?? "-"
        }
        @MainActor func clickPlay() async throws {
          _ = try await ctx.js(b, "document.getElementById('play').click(), true", userGesture: true)
        }

        try await load(.always)
        try await ctx.waitForJS(b, "__playing('muted') && __playing('sound') && __playing('called') && window.__result.calledPlay === 'ok'", timeout: 10)
        ctx.log("Allow, frames: \(try await frames())")

        try await load(.denyWithSound)
        try await ctx.waitForJS(b, "__playing('muted') && window.__result.calledPlay === 'NotAllowedError'", timeout: 10)
        _ = await ctx.poll(timeout: 1.5) {
          let first = try? await paused("sound"), second = try? await paused("called")
          return first == false || second == false
        }
        ctx.expect(try await paused("sound"), "Silent only: the video with sound waits")
        ctx.expect(try await paused("called"), "Silent only: play() with sound and no click is refused")
        ctx.log("Silent only, frames: \(try await frames())")
        try await clickPlay()
        try await ctx.waitForJS(b, "__playing('sound') && __playing('called')", timeout: 10)

        try await load(.deny)
        try await ctx.waitForJS(b, "window.__result.calledPlay === 'NotAllowedError'", timeout: 10)
        _ = await ctx.poll(timeout: 1.5) {
          let first = try? await paused("muted"), second = try? await paused("sound")
          return first == false || second == false
        }
        ctx.expect(try await paused("muted"), "Never: the muted video waits too")
        ctx.expect(try await paused("sound"), "Never: the video with sound waits")
        ctx.log("Never, frames: \(try await frames())")
        try await clickPlay()
        try await ctx.waitForJS(b, "__playing('sound') && __playing('called')", timeout: 10)
      }

      // The site menu on a WebKit page: where extensions don't run on it, "Ad blocker on this site" says so instead of the
      // blocker's button, whose pop-up would act on nothing there. Captured (the before shot comes from the same steps).
      s.test("site settings: the site menu on a WebKit page says the ad blocker doesn't run there", timeout: 90, requires: web) { ctx in
        if #available(macOS 15.4, *), WebKitExtensionBridge.shared.isAvailable {
          try ctx.skip("this engine runs extensions on WebKit pages (patch 0077): the row is the blocker's own there")
        }
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let (tab, b) = try await Self.open(ctx, app, d, w, "/nav/a.html")
        ctx.expectEqual(b.pageEngine, .webkit, "listed: WebKit")
        let commands = try ctx.unwrap(app.commandSystem, "commands")
        let system = try ctx.unwrap(commands.env.extensions as? ExtensionsSystem, "the extensions")
        let provider: any ExtensionDefaultsProviding = system
        // The row shows for an ad blocker that's an extension: Dew's own, as once installed (only the choice is read).
        let model = system.model
        let chosen = model.settings.defaultAdBlocker
        model.setDefaultAdBlocker(UBlockOriginLite.id)
        ctx.onCleanup { model.setDefaultAdBlocker(chosen) }
        let blocker = try ctx.unwrap(provider.adBlockerChoices.first { $0.id == provider.currentAdBlocker && $0.isExtension },
                                     "the ad blocker's choice")
        ctx.log("the ad blocker: \(blocker.title)")
        NotificationCenter.default.post(name: TitlePill.showSiteSettings, object: tab.id)
        try await ctx.waitUntil("the site settings", timeout: 5) { ConnectionSpec.popover(w) != nil }
        let view = try ctx.unwrap(ConnectionSpec.popover(w), "the site settings")
        let window = try ctx.unwrap(view.window, "its window")
        try await UISuites().windowAtRest(ctx, "the site settings faded in", in: window)
        E2EWindowHelpers.captureWithPopovers(ctx, w, "webkit-site-settings-ad-blocker")
        ctx.expect(E2EViewFrames.tagged("sitePreferences.adBlocker.webKit", in: window) != nil, "the row says Not on WebKit pages")
        ctx.expect(E2EViewFrames.tagged("sitePreferences.adBlocker", in: window) == nil, "no button for the blocker's pop-up")
        view.dismiss?()
      }

      // Settings › Websites › Third-party cookies on a WebKit page (`WebKitBrowserEngine.setThirdPartyCookiesAllowed`).
      // Off (the default): WebKit's own blocking, the frame sees none of its cookies. On: its store lets frames use
      // their cookies and set new ones, as a Chromium page's do, from the page's next load. Off again: blocked again.
      s.test("site settings: Third-party cookies on lets a WebKit page's frames use their cookies; off, WebKit's own blocking",
             timeout: 120, requires: web) { ctx in
        let c = try await Self.thirdPartyCookiePage(ctx, usedDirectly: true)
        let off = try await c.frame("write")
        ctx.log("off: \(off)")
        ctx.expect(!off.cookie && !off.names.contains("tpw"), "off: the frame sees no cookie and can't set one", "\(off)")
        await Self.captureSettingsWebsites(ctx, c.app, c.w, "webkit-tpc-settings-off")

        c.app.setBoolPreference(.allowThirdPartyCookies, true)
        try await c.reload()
        let on = try await c.frame("write")
        ctx.log("on: \(on)")
        ctx.expect(on.cookie, "on: the frame sees its cookie", "\(on)")
        ctx.expect(on.names.contains("tpw"), "on: the frame sets a cookie of its own", "\(on)")
        await Self.captureSettingsWebsites(ctx, c.app, c.w, "webkit-tpc-settings-on")

        c.app.setBoolPreference(.allowThirdPartyCookies, false)
        try await c.reload()
        let again = try await c.frame("read")
        ctx.expect(!again.cookie, "off again: blocked again", "\(again)")
      }

      // A site's own "Third-party cookies: Allowed" on a WebKit page: Dew answers its frames' requests for their cookies
      // (`requestStorageAccess()`) yes, without asking; frames that don't ask stay blocked. The row says so.
      s.test("site settings: a WebKit page's site row Allowed answers its frames' requests for their cookies, and says it covers only those",
             timeout: 120, requires: web) { ctx in
        let c = try await Self.thirdPartyCookiePage(ctx, usedDirectly: true)
        guard c.app.engine.supportsThirdPartyCookiesPerSite else { try ctx.skip("the engine has no per-site third-party cookies") }
        let commands = try ctx.unwrap(c.app.commandSystem, "commands")
        let top = c.top
        let editor = try ctx.unwrap(commands.sitePreferenceEditor(host: top.host(), privateProfile: nil, pageURL: top), "the site's editor")
        let menu = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 720), styleMask: [.borderless], backing: .buffered, defer: false)
        ctx.env.registerOwnWindow(menu)
        ctx.onCleanup {
          menu.orderOut(nil)
          editor.setThirdPartyCookiesAllowed(false)
        }
        @MainActor func showMenu(_ name: String) async throws {
          menu.contentView = UISuites.siteMenuView(app: c.app, commands: commands, host: top.host(), pageURL: top, tabID: c.tab.id)
          menu.orderFront(nil)
          try await ctx.waitUntil("the site menu", timeout: 5) { E2EViewFrames.frame("sitePreferences.thirdPartyCookies", in: menu) != nil }
          await Self.captureLightAndDark(ctx, c.app, menu, name) {
            UISuites.siteMenuView(app: c.app, commands: commands, host: top.host(), pageURL: top, tabID: c.tab.id)
          }
        }
        try await showMenu("webkit-tpc-site-row-blocked")
        ctx.expect(E2EViewFrames.frame("sitePreferences.thirdPartyCookies.webKit", in: menu) != nil, "the row's WebKit line")

        _ = try await ctx.js(c.page, "window.__old = true")
        editor.setThirdPartyCookiesAllowed(true)
        // The site's pages reload with it; then once more, from here.
        try await ctx.waitForJS(c.page, "!window.__old && document.readyState === 'complete'", timeout: 15)
        try await c.reload()
        ctx.expect(!(try await c.frame("read")).cookie, "Allowed: a frame that doesn't ask stays blocked")
        let asked = try await c.requestStorageAccess(answering: nil)
        ctx.expectEqual(asked.result, "ok", "the frame's request is answered yes")
        ctx.expectEqual(asked.questions, 0, "without asking")
        let after = try await c.frame("read")
        ctx.expect(after.cookie, "the frame that asked sees its cookie", "\(after)")
        try await showMenu("webkit-tpc-site-row-allowed")

        // Back to Blocked: WebKit's own yes goes too (else it answers the frame itself, "ok"), with the frame's site's mark
        // as used, so it refuses without a question until the person uses that site again; then Dew asks. (The site's
        // pages reload with the change, and the frame's load starts a new record of its site: its refusal is the check.)
        _ = try await ctx.js(c.page, "window.__old = true")
        editor.setThirdPartyCookiesAllowed(false)
        try await ctx.waitForJS(c.page, "!window.__old && document.readyState === 'complete'", timeout: 15)
        var blocked = CookiePage.Asked(result: "", questions: 0, kinds: [], pageHost: nil)
        _ = await ctx.poll(timeout: 15) {
          try? await c.reload()
          blocked = (try? await c.requestStorageAccess(answering: nil)) ?? blocked
          return blocked.result == "denied"
        }
        ctx.expect(blocked.result == "denied" && blocked.questions == 0, "Blocked again: no, until the site is used again", "\(blocked)")
        try await c.useDirectly()
        try await c.reload()
        let asks = try await c.requestStorageAccess(answering: false)
        ctx.expect(asks.result == "denied" && asks.questions == 1, "then Dew asks: the row no longer answers", "\(asks)")
      }

      // Dew's question for a WebKit page's frame asking for its cookies, as a Chromium page's ("<frame's site> would like
      // to: Use its cookies and site data on <site>", Always allow / Not now). WebKit asks only for a site the person used
      // directly: one never used is refused without a question. Always allow: yes, kept 30 days, listed in the site's
      // settings with Remove. Not now: no, asked again; a third one refuses the site's next asks without a question.
      s.test("site settings: a WebKit page's frame asking for its cookies gets Dew's question: Always allow grants and lists it, a third Not now stops asking",
             timeout: 180, requires: web) { ctx in
        let c = try await Self.thirdPartyCookiePage(ctx, usedDirectly: false)
        let never = try await c.requestStorageAccess(answering: nil)
        ctx.expectEqual(never.result, "denied", "a frame whose site was never used directly is refused")
        ctx.expectEqual(never.questions, 0, "without a question (WebKit's rule)")

        try await c.useDirectly()
        let allowed = try await c.requestStorageAccess(answering: true, capture: "webkit-tpc-prompt")
        ctx.expectEqual(allowed.questions, 1, "asked")
        ctx.expectEqual(allowed.kinds, [.storageAccess], "a storage-access question")
        ctx.expectEqual(allowed.pageHost, c.top.host(), "naming the page's site")
        ctx.expectEqual(allowed.result, "ok", "Always allow: yes")
        ctx.expect((try await c.frame("read")).cookie, "the frame sees its cookie")
        let commands = try ctx.unwrap(c.app.commandSystem, "commands")
        let editor = try ctx.unwrap(commands.sitePreferenceEditor(host: c.top.host(), privateProfile: nil, pageURL: c.top), "the site's editor")
        if c.app.engine.supportsThirdPartyCookiesPerSite {
          ctx.expect(editor.storageAccessGrants.contains { $0.site.contains("localhost") }, "the site's settings list the grant",
                     "\(editor.storageAccessGrants)")
        }
        try await c.reload()
        let kept = try await c.requestStorageAccess(answering: nil)
        ctx.expect(kept.result == "ok" && kept.questions == 0, "kept: yes again without a question", "\(kept)")
        ctx.expect(c.engine.revokeStorageAccess(for: "localhost", onSite: c.top, profile: .shared), "Remove takes it away")
        // WebKit's own yes goes with it (else WebKit answers the frame itself), and with it the frame's site's mark as
        // used: WebKit refuses it without a question until the person uses it again.
        try await ctx.waitUntil("WebKit's record of the frame's site gone", timeout: 10) { await !c.hasWebKitRecord() }
        try await c.reload()
        let removed = try await c.requestStorageAccess(answering: nil)
        ctx.expect(removed.result == "denied" && removed.questions == 0, "after Remove: no, until the site is used again", "\(removed)")
        try await c.useDirectly()

        for n in 1...3 {
          try await c.reload()
          let refused = try await c.requestStorageAccess(answering: false)
          ctx.expect(refused.result == "denied" && refused.questions == 1, "Not now \(n): asked, then no", "\(refused)")
        }
        try await c.reload()
        let blocked = try await c.requestStorageAccess(answering: nil)
        ctx.expect(blocked.result == "denied" && blocked.questions == 0, "after a third Not now: no, without a question", "\(blocked)")
      }

      // A message from a frame with an opaque origin (sandboxed, an empty protocol) made the app trap building the
      // frame's origin URL (`WebKitBrowserHandle.url(of:)`): here the media watcher's report of the frame's playing video.
      s.test("a WebKit page whose sandboxed frame plays a video: the frame's report arrives, and the app stays up", timeout: 60,
             requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let (_, b) = try await Self.open(ctx, app, d, w, "/drm/framed-video.html")
        ctx.expectEqual(b.pageEngine, .webkit, "listed: WebKit")
        try await ctx.waitUntil("the sandboxed frame's video is reported", timeout: 15) { b.state.hasVideo }
      }

      s.test("Show inspector opens WebKit's Web Inspector for a WebKit page and Show console its Console, typing there is the inspector's, ⌥⌘I closes it docked, and a page never inspected keeps developer extras off",
             timeout: 90, requires: web) { ctx in
        // WebKit keeps whether its inspector opens docked in the app's own defaults, not the profile, and this test
        // undocks it: start docked, and leave the setting as it found it for the next launch.
        let startsAttachedKey = "__WebInspectorPageGroupLevel1__.WebKit2InspectorStartsAttached"
        let startsAttached = UserDefaults.standard.object(forKey: startsAttachedKey)
        UserDefaults.standard.set(true, forKey: startsAttachedKey)
        defer { UserDefaults.standard.set(startsAttached, forKey: startsAttachedKey) }
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let system = try ctx.unwrap(app.commandSystem, "commands")
        let (_, first) = try await Self.open(ctx, app, d, w, "/drm/plain.html")
        let other = try ctx.unwrap(first as? WebKitBrowserHandle, "a WebKit page")
        let (tab, b) = try await Self.open(ctx, app, d, w, "/drm/plain.html")
        let page = try ctx.unwrap(b as? WebKitBrowserHandle, "the WebKit page")
        ctx.expect(!page.inspectingAllowed, "developer extras off before it's inspected")
        system.env.run(.showInspectorMain)
        try await ctx.waitUntil("its Web Inspector shows", timeout: 10) { page.inspectorShown }
        ctx.expect(page.inspectingAllowed, "its developer extras on")
        ctx.expect(!other.inspectingAllowed, "a page never inspected keeps them off")
        // The inspector's own web view, under `v`.
        @MainActor func inspectorView(in v: NSView) -> WKWebView? {
          if let web = v as? WKWebView, NSStringFromClass(type(of: web)).hasPrefix("WKInspector") { return web }
          return v.subviews.lazy.compactMap { inspectorView(in: $0) }.first
        }
        // Docked in the page's view: the test starts it docked.
        try await ctx.waitUntil("its front end loaded, docked in the page's view", timeout: 10) {
          inspectorView(in: page.view) != nil
        }
        let inspector = try ctx.unwrap(inspectorView(in: page.view), "the inspector's view")
        try await ctx.waitUntil("its front end is up", timeout: 10) {
          (try? await inspector.evaluateJavaScript("document.readyState === 'complete' && !!(window.WI && WI.tabBrowser)")) as? Bool == true
        }
        ctx.capture(try ctx.unwrap(inspector.window, "its window"), "webkit-inspector")
        // Typing in it is the inspector's: Dew's single keys and shortcuts don't run there.
        let window = try ctx.unwrap(inspector.window, "its window")
        window.makeFirstResponder(inspector)
        ctx.expectEqual(system.resolver.snapshot(for: window).responder, .devTools, "the inspector has the keyboard as DevTools")
        ctx.expect(page.dockedDevToolsContains(inspector), "docked in the page's view as it says")
        // Show console: its Console.
        system.env.run(.showConsoleMain)
        try await ctx.waitUntil("its Console is the tab shown", timeout: 10) {
          (try? await inspector.evaluateJavaScript("WI.tabBrowser.selectedTabContentView.type")) as? String == "console"
        }
        await ctx.sleep(0.5)  // capture timing: the inspector's web view draws its Console
        ctx.capture(window, "webkit-inspector-console")
        // ⌥⌘I closes it docked (Chrome's).
        system.env.run(.showInspectorMain)
        try await ctx.waitUntil("⌥⌘I closed the docked inspector", timeout: 5) { !page.inspectorShown }
        // Undocked, then the page goes in an engine switch: its inspector's window goes with it.
        system.env.run(.showInspectorMain)
        try await ctx.waitUntil("its Web Inspector shows again", timeout: 10) { page.inspectorShown }
        let wkInspector = try ctx.unwrap(page.webView.perform(NSSelectorFromString("_inspector"))?.takeUnretainedValue() as? NSObject,
                                         "WebKit's inspector")
        if wkInspector.responds(to: NSSelectorFromString("detach")) { wkInspector.perform(NSSelectorFromString("detach")) }
        @MainActor func undockedWindow() -> NSWindow? {
          NSApp.windows.first { $0.isVisible && $0.contentView.flatMap { inspectorView(in: $0) } != nil }
        }
        try await ctx.waitUntil("its inspector in a window of its own", timeout: 10) {
          inspectorView(in: page.view) == nil && undockedWindow() != nil
        }
        let undocked = try ctx.unwrap(undockedWindow(), "the inspector's window")
        let unlisted = try ctx.unwrap(ctx.fixtures, "fixtures").url("/nav/a.html", ["n": "inspector-switch"], alt: true)
        app.runtime.switchEngine(tab, to: .chromium, url: unlisted)
        try await ctx.waitUntil("the tab's page is Chromium's", timeout: 15) {
          app.runtime.browser(for: tab)?.pageEngine == .chromium
        }
        try await ctx.waitUntil("the WebKit page's inspector window went with it", timeout: 10) { !undocked.isVisible }
      }

      s.test("an engine switch to WebKit keeps the old page until the new one drew: released by the draw, not the 3 s backstop", timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let (tab, c) = try await Self.open(ctx, app, d, w, "/drm/plain.html", alt: true)
        ctx.expectEqual(c.pageEngine, .chromium, "unlisted: Chromium")
        let listed = try ctx.fixture("/drm/plain.html", ["n": "switch"])
        _ = try await c.evaluateJavaScript("setTimeout(() => { location.href = \(Self.quoted(listed.absoluteString)); }, 0); 1")
        let switched = await ctx.poll(timeout: 15, interval: 0.01) { app.runtime.browser(for: tab)?.pageEngine == .webkit }
        ctx.expect(switched, "the listed address loads in a WebKit page")
        let t0 = Date()
        let page = try ctx.unwrap(app.runtime.browser(for: tab) as? WebKitBrowserHandle, "the WebKit page")
        // What the next frame shows: this check can run between the switch and the end of its run-loop turn, before the
        // turn's view updates put the new page's view (holding the old page on top) in the window.
        UpdateCycle.shared.flush()
        w.layoutIfNeeded()
        ctx.expect(c.view.window === w, "the Chromium page stays on screen meanwhile")
        // When the new page's paint check first saw it draw, and when the old page went: together (it went because the new
        // page drew), and before the 3 s backstop, the only time limit: a new page that hasn't drawn by then fails.
        var drewAt: Date?, releasedAt: Date?
        let deadline = t0.addingTimeInterval(6)
        while releasedAt == nil, Date() < deadline {
          if drewAt == nil, page.paintChecks.contains(where: \.drew) { drewAt = Date() }
          if c.view.superview == nil { releasedAt = Date() } else { try? await Task.sleep(for: .milliseconds(5)) }
        }
        let after = (releasedAt ?? Date()).timeIntervalSince(t0)
        ctx.expect(releasedAt != nil, "the cover went")
        try await ctx.waitUntil("the paint check answered", timeout: 3) { !page.paintChecks.isEmpty }
        let check = try ctx.unwrap(page.paintChecks.first, "paint check")
        let sinceDraw: TimeInterval? = { guard let r = releasedAt, let d = drewAt else { return nil }; return r.timeIntervalSince(d) }()
        ctx.log("switch: cover released \(String(format: "%.2f", after)) s after the switch; paint check drew \(check.drew), \(check.ms) ms; "
                + (sinceDraw.map { String(format: "released %.3f s after it drew", $0) } ?? "released with no draw seen"))
        ctx.metric("webkit_routing.switch_cover_release_s", after, unit: "s")
        ctx.expect(check.drew, "the new page's paint check saw two frames drawn", "\(check.ms) ms")
        ctx.expect(sinceDraw.map { $0 < 0.1 } == true, "released by the new page's draw",
                   sinceDraw.map { String(format: "%.3f s after it drew", $0) } ?? "no draw seen before it went")
        ctx.expect(after < 3.0, "before the 3 s backstop", String(format: "%.2f s", after))
      }

      // Hidden (another tab shown, or the window minimized), the new WebKit page can't draw, and the page it left stays.
      // Its paint check waits meanwhile (its 1.5 s timer held back too), so shown again, it draws and the page it left goes
      // at once: never a wait for the 3 s backstop, taking no input. A check that gave up while hidden would bring it back.
      s.test("an engine switch in a hidden tab: shown again before the 3 s backstop, the old page goes as soon as the new one drew", timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        let tree = try await ctx.workspace(d, "WebKit routing", tree: [("page", []), ("other", [])],
                                           urls: [f.url("/drm/plain.html", [:], alt: true), f.url("/drm/plain.html", ["n": "other"], alt: true)])
        let (pageID, otherID) = (tree["page"], tree["other"])
        try await ctx.clickRow(d, w, pageID)
        let c = try await ctx.readyBrowser(d, w, pageID, fixtureReady: false, timeout: 30)
        let tab = try ctx.unwrap(UUID(uuidString: pageID).flatMap { app.library.tab(withID: $0) }, "page tab")
        ctx.expectEqual(c.pageEngine, .chromium, "unlisted: Chromium")
        try await ctx.clickRow(d, w, otherID)
        _ = try await ctx.readyBrowser(d, w, otherID, fixtureReady: false, timeout: 30)
        try await ctx.waitUntil("the first page is hidden", timeout: 5) { !app.runtime.visibleTabIDs.contains(tab.id) }
        let listed = try ctx.fixture("/drm/plain.html", ["n": "hidden-switch"])
        let triggeredAt = Date()  // no later than the switch, so its backstop is no earlier than 3 s after this
        _ = try await c.evaluateJavaScript("setTimeout(() => { location.href = \(Self.quoted(listed.absoluteString)); }, 0); 1")
        try await ctx.waitUntil("the listed address loads in a WebKit page", timeout: 15) { app.runtime.browser(for: tab)?.pageEngine == .webkit }
        let page = try ctx.unwrap(app.runtime.browser(for: tab) as? WebKitBrowserHandle, "the WebKit page")
        // Hidden a while (a hidden Chromium page's timer may have held the switch up to 1 s).
        _ = await ctx.poll(timeout: 1.2) { c.view.superview == nil }
        let checks = page.paintChecks.map { "drew \($0.drew) in \($0.ms) ms" }
        ctx.log("hidden \(String(format: "%.2f", Date().timeIntervalSince(triggeredAt))) s: paint checks \(checks), awaits first draw \(page.state.awaitsFirstDraw), committed \(page.state.documentURL != nil)")
        ctx.expect(c.view.superview != nil, "hidden, the new page didn't draw: the old page stays meanwhile")
        let shownAt = Date()
        let release = Self.watchRelease(of: c.view, page)
        try await ctx.clickRow(d, w, pageID)
        let seen = await release.value
        let (released, drewAtRelease) = (seen != nil, seen?.drew == true)
        let after = (seen?.at ?? Date()).timeIntervalSince(shownAt), sinceSwitch = shownAt.timeIntervalSince(triggeredAt)
        ctx.log("shown \(String(format: "%.2f", sinceSwitch)) s after the switch; old page went \(String(format: "%.2f", after)) s later")
        ctx.metric("webkit_routing.hidden_switch_release_after_show_s", after, unit: "s")
        ctx.expect(released, "the cover went")
        ctx.expect(drewAtRelease, "it went because the new page's paint check saw it draw")
        ctx.expect(sinceSwitch < 2.7, "shown before the backstop (else this run proves nothing)", String(format: "%.2f s", sinceSwitch))
        ctx.expect(after < 1.0, "the old page went soon after it showed", String(format: "%.2f s", after))
        ctx.expect(sinceSwitch + after < 3.0, "released by the new page's draw once shown, not the 3 s backstop",
                   String(format: "%.2f s after the switch", sinceSwitch + after))

        // A page switched while hidden and closed before it ever showed goes with its tab: its paint check, which waits
        // for it to show, doesn't keep it.
        let other = try ctx.unwrap(UUID(uuidString: otherID).flatMap { app.library.tab(withID: $0) }, "other tab")
        try await ctx.waitUntil("the other page is hidden", timeout: 5) { !app.runtime.visibleTabIDs.contains(other.id) }
        let o = try ctx.unwrap(app.runtime.browser(for: other), "the other page")
        let closing = try ctx.fixture("/drm/plain.html", ["n": "hidden-close"])
        _ = try await o.evaluateJavaScript("setTimeout(() => { location.href = \(Self.quoted(closing.absoluteString)); }, 0); 1")
        try await ctx.waitUntil("its listed address commits in a WebKit page while hidden", timeout: 15) {
          (app.runtime.browser(for: other) as? WebKitBrowserHandle)?.state.documentURL != nil
        }
        weak var closed = app.runtime.browser(for: other) as? WebKitBrowserHandle
        ctx.expect(closed?.paintChecks.isEmpty == true, "hidden, its paint check waits for it to show")
        app.closeTab(other.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false)
        try await ctx.waitUntil("the closed WebKit page goes", timeout: 5) { closed == nil }
      }

      s.test("an engine switch in a minimized window: back before the 3 s backstop, the old page goes as soon as the new one drew", timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let (tab, c) = try await Self.open(ctx, app, d, w, "/drm/plain.html", alt: true)
        ctx.expectEqual(c.pageEngine, .chromium, "unlisted: Chromium")
        ctx.onCleanup { if w.isMiniaturized { w.deminiaturize(nil) } }
        w.miniaturize(nil)
        try await ctx.waitUntil("the window is minimized", timeout: 5) { w.isMiniaturized }
        let listed = try ctx.fixture("/drm/plain.html", ["n": "minimized-switch"])
        let triggeredAt = Date()  // no later than the switch, so its backstop is no earlier than 3 s after this
        _ = try await c.evaluateJavaScript("setTimeout(() => { location.href = \(Self.quoted(listed.absoluteString)); }, 0); 1")
        try await ctx.waitUntil("the listed address loads in a WebKit page", timeout: 15) { app.runtime.browser(for: tab)?.pageEngine == .webkit }
        let page = try ctx.unwrap(app.runtime.browser(for: tab) as? WebKitBrowserHandle, "the WebKit page")
        // Hidden a while (a hidden Chromium page's timer may have held the switch up to 1 s).
        _ = await ctx.poll(timeout: 1.2) { c.view.superview == nil }
        let checks = page.paintChecks.map { "drew \($0.drew) in \($0.ms) ms" }
        ctx.log("minimized \(String(format: "%.2f", Date().timeIntervalSince(triggeredAt))) s: paint checks \(checks), awaits first draw \(page.state.awaitsFirstDraw), committed \(page.state.documentURL != nil)")
        ctx.expect(c.view.superview != nil, "minimized, the new page didn't draw: the old page stays meanwhile")
        let shownAt = Date()
        let release = Self.watchRelease(of: c.view, page)
        w.deminiaturize(nil)
        let seen = await release.value
        let (released, drewAtRelease) = (seen != nil, seen?.drew == true)
        let after = (seen?.at ?? Date()).timeIntervalSince(shownAt), sinceSwitch = shownAt.timeIntervalSince(triggeredAt)
        ctx.log("back \(String(format: "%.2f", sinceSwitch)) s after the switch; old page went \(String(format: "%.2f", after)) s later")
        ctx.expect(released, "the cover went")
        ctx.expect(drewAtRelease, "it went because the new page's paint check saw it draw")
        ctx.expect(sinceSwitch < 2.7, "back before the backstop (else this run proves nothing)", String(format: "%.2f s", sinceSwitch))
        ctx.expect(after < 1.2, "the old page went soon after the window came back (its animation included)", String(format: "%.2f s", after))
        ctx.expect(sinceSwitch + after < 3.0, "released by the new page's draw once back, not the 3 s backstop",
                   String(format: "%.2f s after the switch", sinceSwitch + after))
      }

      // A page that paints no background shows the engine's base there (white); one that paints
      // its own covers the whole canvas. A switch mustn't make the new page with the old page's color as that base:
      // after a dark page, Hacker News-like pages would have gray sides in that tab and in every page opened from it.
      // Nor may a WebKit page pin its under-page color at birth and report it for every later document.
      s.test("canvas after an engine switch: the Chromium page made by Back is white where a page paints nothing, the page's own color where it paints one (Chrome's), and its popup is white",
             timeout: 150, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let (tab, c) = try await Self.switchedBack(ctx, app, d, w)
        // Its sized popup (Chromium's OnBeforePopup, the engine's child of this page): white beside the content.
        _ = try await c.evaluateJavaScript("document.getElementById('pop').click(); 1", userGesture: true)
        try await ctx.waitUntil("the popup shows", timeout: 10) { Self.shownPopup(app) != nil }
        let popup = try ctx.unwrap(Self.shownPopup(app), "the popup")
        ctx.onCleanup { Self.closePopup(app, popup) }
        try await ctx.waitUntil("the popup's page loads", timeout: 15) {
          popup.state.url?.path == "/canvas/unstyled.html" && !popup.state.isLoading && popup.view.window != nil
        }
        ctx.expectEqual(popup.pageEngine, .chromium, "the popup: a Chromium page")
        await Self.expectEdges(ctx, popup.view, .white, "the popup")
        Self.closePopup(app, popup)
        try await ctx.waitUntil("the popup closed", timeout: 5) { Self.shownPopup(app) == nil }
        // The same page, on through pages that paint nothing, blue (body, root), only a blue theme color, and dark-scheme.
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        for (page, want) in Self.canvasRows {
          let b = try await Self.navigate(ctx, app, tab, to: f.url("/canvas/\(page).html", alt: true), in: .chromium)
          ctx.expect(b === c, "\(page): the same Chromium page (no switch)")
          await Self.expectEdges(ctx, b.view, want, "Chromium \(page)")
        }
        await Self.captureBoth(ctx, app, w, "canvas-switch-back")
      }

      // A WebKit page follows the Mac's Light / Dark when the theme does (Magic, System), as a Chromium page does, not
      // the window's: Magic's window takes the page's color, so a WebKit page that inherited it was asked for dark
      // after a dark page on a light Mac, and a page that half supports dark (Dashlane's loader: its background under
      // prefers-color-scheme, its text the default black) drew black text on a dark background.
      s.test("canvas: in Magic on a light Mac, a WebKit page after a dark page isn't asked for dark (the Mac's light, not the window's dark), and follows the Mac to dark and back",
             timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        let (scheme, appearance) = (app.colorScheme, NSApp.appearance)
        ctx.onCleanup { app.colorScheme = scheme; NSApp.appearance = appearance }
        NSApp.appearance = NSAppearance(named: .aqua)
        app.colorScheme = .magic
        let (tab, b) = try await Self.open(ctx, app, d, w, "/canvas/dark.html")
        ctx.expectEqual(b.pageEngine, .webkit, "listed: WebKit")
        try await ctx.waitUntil("Magic takes the dark page's color: a dark window", timeout: 10) { app.palette.resolvedColorScheme == .dark }
        let page = try await Self.navigate(ctx, app, tab, to: f.url("/canvas/prefers-dark.html"), in: .webkit)
        let asksDark = "matchMedia('(prefers-color-scheme: dark)').matches"
        let light = await ctx.poll(timeout: 5, interval: 0.1) { (try? await page.evaluateJavaScript(asksDark)) == "false" }
        ctx.expect(light, "a light Mac: the page isn't asked for dark, whatever Magic's window is")
        await Self.expectEdges(ctx, page.view, .white, "WebKit prefers-dark page in Magic on a light Mac")
        ctx.capture(w, "canvas-magic-light-mac-webkit")
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let dark = await ctx.poll(timeout: 5, interval: 0.1) { (try? await page.evaluateJavaScript(asksDark)) == "true" }
        ctx.expect(dark, "the Mac turns dark: the page is asked for dark")
        NSApp.appearance = NSAppearance(named: .aqua)
        let back = await ctx.poll(timeout: 5, interval: 0.1) { (try? await page.evaluateJavaScript(asksDark)) == "false" }
        ctx.expect(back, "the Mac turns light again: the page is asked for light")
      }

      s.test("canvas in a WebKit page: blue, theme-only, dark-scheme and unstyled pages report and show their own canvas, and its backing follows",
             timeout: 120, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let (tab, b) = try await Self.open(ctx, app, d, w, "/canvas/unstyled.html")
        ctx.expectEqual(b.pageEngine, .webkit, "listed: WebKit")
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        for (page, want) in Self.canvasRows {
          let now = try await Self.navigate(ctx, app, tab, to: f.url("/canvas/\(page).html"), in: .webkit)
          ctx.expect(now === b, "\(page): the same WebKit page")
          // What WebKit reports (Dew's toolbar, Magic and Dew Agent read it) and what backs the view where it hasn't drawn.
          let reported = await ctx.poll(timeout: 5, interval: 0.1) { want.matches(b.state.pageBackgroundColor) }
          ctx.expect(reported, "WebKit \(page): the reported page color is \(want)", "\(b.state.pageBackgroundColor.map { "\($0)" } ?? "none")")
          let backing = b.view.layer?.backgroundColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }
          ctx.expect(want.matches(backing.map { RGBA(r: $0.redComponent, g: $0.greenComponent, b: $0.blueComponent, a: $0.alphaComponent) }),
                     "WebKit \(page): the view's backing is \(want)", "\(backing.map { "\($0)" } ?? "none")")
          if page == "theme-blue" {
            ctx.expect(Self.Canvas.blue.matches(b.state.themeColor), "the theme color is reported apart: blue",
                       "\(b.state.themeColor.map { "\($0)" } ?? "none")")
          }
          await Self.expectEdges(ctx, b.view, want, "WebKit \(page)")
        }
        await Self.captureBoth(ctx, app, w, "canvas-webkit")
      }

      s.test("canvas: a ⌘⌥-click Peek from the Chromium page made by Back is white beside its content, and still is once kept as a page (the same page)",
             timeout: 120, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let (tab, c) = try await Self.switchedBack(ctx, app, d, w)
        let mode = app.commandSystem?.env.shortcuts.mappingMode
        app.commandSystem?.env.setMappingMode(.modern)
        ctx.onCleanup { if let mode { app.commandSystem?.env.setMappingMode(mode) } }
        // ⌘⌥-click: Chromium opens it (its OnOpenURLFromTab, the engine's child of this page), Dew shows it in Peek.
        await E2EInput.click(at: try await ctx.windowPoint(for: "#peek", handle: c), in: w, modifiers: [.command, .option])
        try await ctx.waitUntil("Peek shows", timeout: 8) { Self.shownPopup(app).map { app.runtime.isPeek($0) } ?? false }
        let peek = try ctx.unwrap(Self.shownPopup(app), "the Peek")
        ctx.onCleanup { if Self.shownPopup(app) === peek { app.runtime.closePopup(peek); app.modals.dismissPopup(browserID: peek.id) } }
        try await ctx.waitUntil("its page loads", timeout: 15) {
          peek.state.url?.path == "/canvas/unstyled.html" && !peek.state.isLoading && peek.view.window != nil
        }
        ctx.expectEqual(peek.pageEngine, .chromium, "the Peek: a Chromium page")
        await Self.expectEdges(ctx, peek.view, .white, "the Peek")
        await E2EInput.press(.rightArrow, modifiers: .option, in: w)
        try await ctx.waitUntil("⌥→ keeps it as a page", timeout: 5) {
          Self.shownPopup(app) == nil && app.runtime.tab(for: peek).map { $0 !== tab && app.runtime.shownView(for: $0) === peek.view } ?? false
        }
        await Self.expectEdges(ctx, peek.view, .white, "the kept page (the Peek's own browser)")
        await Self.captureBoth(ctx, app, w, "canvas-kept-peek")
      }

      // A switch back to a dark Chromium page
      // shows no white frame on the way (the new page starts on white, the old one covers it until it has drawn).
      s.test("canvas: a switch back from a dark WebKit page to a dark Chromium page shows no white frame", timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        let (tab, _) = try await Self.open(ctx, app, d, w, "/canvas/dark.html", alt: true)
        let webKit = try await Self.navigate(ctx, app, tab, to: f.url("/canvas/dark.html"), in: .webkit)
        try await UISuites().windowAtRest(ctx, "the dark WebKit page settled", in: w)
        let rect = webKit.view.convert(webKit.view.bounds, to: nil)
        guard let sampler = E2EScreenSampler(window: w, rect: rect) else {
          throw E2EEnvBlocked(description: "no screen sampler for this window")
        }
        try await ctx.firstCapture(sampler)
        // The dark page answers late, as over a network: the new browser's blank first document commits well before it.
        _ = await f.get("/__next", ["path": "/canvas/dark.html", "delay": "800"])
        let t0 = ProcessInfo.processInfo.systemUptime
        app.runtime.goBack(tab)
        try await ctx.waitUntil("the WebKit page is gone from the window", timeout: 5) { webKit.view.window == nil }
        let handoff = ProcessInfo.processInfo.systemUptime - t0
        let chromium = try await Self.navigate(ctx, app, tab, to: f.url("/canvas/dark.html", alt: true), in: .chromium, alreadyGoing: true)
        ctx.expect(handoff < 2.5, "the old page went once the dark page drew, not at the 3 s backstop",
                   "\(String(format: "%.0f", handoff * 1000)) ms")
        await ctx.sleep(0.6)  // the sampler's window: captures past the handoff, read below
        let samples = sampler.stop()
        ctx.expect(chromium.pageEngine == .chromium, "back in Chromium")
        let after = samples.filter { $0.time >= t0 }
        let gaps = zip(after, after.dropFirst()).map { $1.time - $0.time }
        let worstGap = gaps.max() ?? 0
        let brightest = after.max { min($0.r, $0.g, $0.b) < min($1.r, $1.g, $1.b) }
        ctx.log("switch back: \(after.count) captures, worst gap \(String(format: "%.1f", worstGap * 1000)) ms (\(sampler.method)), brightest \(brightest.map { "\($0)" } ?? "none")")
        ctx.metric("webkit_routing.switch_back_captures", Double(after.count), unit: "count")
        try ctx.require(after.count >= 10 && worstGap < 0.05, "the sampler kept up (≥10 captures, gaps under 50 ms)",
                    "\(after.count) captures, worst gap \(String(format: "%.0f", worstGap * 1000)) ms")
        // The whole pane averages the dark page and its white text: a white frame averages far above it.
        let white = after.filter { min($0.r, $0.g, $0.b) > 150 }
        ctx.expect(white.isEmpty, "no white frame between the dark pages", white.prefix(3).map { "\($0) at +\(String(format: "%.0f", ($0.time - t0) * 1000)) ms" }.joined(separator: ", "))
      }

      s.test("the funnel: a WebKit stall loads the page in Chromium by itself (nothing saved); Chromium fails too, the page goes back to WebKit and the bar offers Report and Open in Safari", timeout: 240, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        var openedApps: [String] = []
        app.runtime.webKitRouting.openInApp = { _, id in openedApps.append(id); return true }
        let (tab, b) = try await Self.open(ctx, app, d, w, "/drm/eme-fails.html")
        ctx.expectEqual(b.pageEngine, .webkit, "listed: WebKit first")
        let site = try ctx.unwrap(b.state.url.flatMap { SiteMatching.host(of: $0) }.map(SiteMatching.site(of:)), "site")
        ctx.onCleanup { app.runtime.webKitRouting.failures.forget(site: site, profile: .shared) }
        // WebKit: the FairPlay element's license is refused, so it stalls (`ProtectedPlaybackClassifier.webKitKeyWaitSeconds`):
        // Chromium by itself, not saved (it may have been only slow).
        let moved = await ctx.poll(timeout: 90, interval: 0.1) { app.runtime.browser(for: tab).map { $0 !== b } ?? false }
        if !moved {
          let stage = (try? await Self.js(b, "({stage: window.__drm && __drm.stage, initDataType: window.__drm && __drm.initDataType})")) ?? nil
          ctx.log("eme-fails in WebKit: \(String(describing: stage))")
        }
        ctx.expect(moved, "the WebKit stall: the page left WebKit by itself")
        ctx.expect(!app.runtime.webKitRouting.failures.failed(site: site, profile: b.profile), "a stall isn't saved")
        // Chromium fails too (it refuses FairPlay at once, so the page can be back before a poll sees Chromium): both
        // engines failed this visit, so the page goes back to WebKit, where it started, and its document shows the bar with
        // Report. The report's words below say Chromium failed.
        let c = app.runtime.browser(for: tab).flatMap { $0.pageEngine == .chromium ? $0 : nil }
        ctx.log("seen in Chromium: \(c != nil)")
        try await ctx.waitUntil("Chromium failed too: back in WebKit with the bar", timeout: 45) {
          app.runtime.browser(for: tab)?.pageEngine == .webkit && tab.liveState.protectedVideoBar?.reason == .bothFailed
        }
        let back = try ctx.unwrap(app.runtime.browser(for: tab), "the WebKit page again")
        ctx.expect(back !== c && back !== b, "a new WebKit page")
        let bar = try ctx.unwrap(tab.liveState.protectedVideoBar, "bar")
        let toastID = ProtectedVideoBarOverlay.toastID(tab.id, serial: bar.serial)
        ctx.expectEqual(bar.offer, .init(report: true), "tried in both: no Try, Report")
        try await ctx.waitUntil("the bar is up (Dew's glass toast)", timeout: 5) {
          app.toasts.visibleToasts.first { $0.id == toastID }?.text == ProtectedVideoBarOverlay.bothFailedText
        }
        let toast = try ctx.unwrap(app.toasts.visibleToasts.first { $0.id == toastID }, "toast")
        ctx.expectEqual(toast.title, ProtectedVideoBarOverlay.title, "toast.title")
        ctx.expectEqual(toast.action?.title, ProtectedVideoBarOverlay.report, "Report first")
        ctx.expectEqual(toast.secondaryAction?.title, "Open in Safari", "then the default browser, Safari here; nothing else")
        await Self.captureBoth(ctx, app, w, "bar-after-both-failed")
        // Report: Dew's report form, the site and what failed in each engine written in, nothing from the page.
        let env = try ctx.unwrap(app.commandSystem?.env, "commands")
        app.toasts.performAction(id: toastID)
        try await ctx.waitUntil("the report form opens", timeout: 5) {
          if case .report(let request)? = env.modals.modal { return request.text != nil } else { return false }
        }
        if case .report(let request)? = env.modals.modal {
          ctx.expectEqual(request.kind, .problem, "a problem report")
          ctx.expectEqual(request.text, "Protected video on \(site) doesn't play in Dew. Chromium: protection refused. WebKit: no key came.",
                          "the site and the kinds")
        }
        await Self.captureBoth(ctx, app, w, "report-from-bar")
        env.modals.dismiss()
        try await ctx.waitUntil("the form closes", timeout: 3) { env.modals.modal == nil }
        // Report took the bar's toast with it, as a click does.
        ctx.expect(!app.toasts.visibleToasts.contains { $0.id == toastID }, "the bar went with Report")
        ctx.expect(openedApps.isEmpty, "nothing opened outside")
        // Nothing saved: the next visit is the list's WebKit again.
        let (_, again) = try await Self.open(ctx, app, d, w, "/drm/eme-fails.html", query: ["n": "again"])
        ctx.expectEqual(again.pageEngine, .webkit, "no saved WebKit failure: WebKit")
        ctx.expect(back !== again, "another page")
      }

      s.test("the switch off: a Chromium page whose EME fails still shows the bar with Try in WebKit, which works; WebKit failing too puts it back in Chromium with Report",
             timeout: 180, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: false)
        ctx.expect(!app.runtime.webKitRouting.isOn && app.runtime.webKitRouting.watches, "off: not routing, still watching")
        let (tab, b) = try await Self.open(ctx, app, d, w, "/drm/eme-fails.html")
        ctx.expectEqual(b.pageEngine, .chromium, "off: a listed page opens in Chromium")
        try await ctx.waitUntil("Chromium failed: the bar, the switch off", timeout: 30) { tab.liveState.protectedVideoBar != nil }
        let bar = try ctx.unwrap(tab.liveState.protectedVideoBar, "bar")
        ctx.expectEqual(bar.offer, .init(tryWebKit: true), "Try in WebKit")
        let toastID = ProtectedVideoBarOverlay.toastID(tab.id, serial: bar.serial)
        try await ctx.waitUntil("the toast has Try in WebKit", timeout: 5) {
          app.toasts.visibleToasts.first { $0.id == toastID }?.action?.title == ProtectedVideoBarOverlay.tryWebKit
        }
        await Self.captureBoth(ctx, app, w, "bar-switch-off")
        app.toasts.performAction(id: toastID)
        try await ctx.waitUntil("Try in WebKit, the switch off", timeout: 15) { app.runtime.browser(for: tab)?.pageEngine == .webkit }
        let k = try ctx.unwrap(app.runtime.browser(for: tab), "WebKit page")
        // WebKit fails too (the FairPlay element's key never comes): that undoes the person's Try, back in Chromium (where
        // the visit started) with Report; Dew still starts no switch by itself.
        try await ctx.waitUntil("WebKit failed too: back in Chromium with Report", timeout: 60) {
          tab.liveState.protectedVideoBar?.reason == .bothFailed
        }
        let back = await ctx.poll(timeout: 15, interval: 0.2) {
          app.runtime.browser(for: tab).map { $0 !== k && $0.pageEngine == .chromium } ?? false
        }
        ctx.expect(back, "both failed, off: back in Chromium", "\(String(describing: app.runtime.browser(for: tab)?.pageEngine))")
        let both = try ctx.unwrap(tab.liveState.protectedVideoBar, "bar")
        ctx.expectEqual(both.offer, .init(report: true), "Report")
        let bothID = ProtectedVideoBarOverlay.toastID(tab.id, serial: both.serial)
        try await ctx.waitUntil("the toast has Report, then Open in Safari", timeout: 5) {
          let toast = app.toasts.visibleToasts.first { $0.id == bothID }
          return toast?.action?.title == ProtectedVideoBarOverlay.report && toast?.secondaryAction?.title == "Open in Safari"
        }
        await Self.captureBoth(ctx, app, w, "bar-switch-off-both-failed")
      }

      s.test("the bar's toast: two buttons at most in each state, Report or an engine to try, then Open in the default browser, or Safari when the default is Dew",
             timeout: 120, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let routing = app.runtime.webKitRouting
        var openedApps: [String] = []
        routing.openInApp = { _, id in openedApps.append(id); return true }
        let (tab, _) = try await Self.open(ctx, app, d, w, "/drm/plain.html", alt: true)
        ctx.onCleanup { tab.liveState.protectedVideoBar = nil }
        typealias Bar = ProtectedVideoBarOverlay
        let safari = WebKitRouting.safariBundleID
        // Each state's bar as the funnel makes it, with a stand-in for the Mac's default browser (never a real change).
        let rows: [(name: String, reason: ProtectedVideoBar.Reason, offer: ProtectedVideoFunnel.BarOffer, browser: String,
                    title: String, text: String, buttons: [String])] = [
          ("chromium-failed", .failed, .init(tryWebKit: true), safari, Bar.triedTitle, "Its protection doesn't work in Chromium.",
           [Bar.tryWebKit, "Open in Safari"]),
          ("webkit-failed-default-brave", .failed, .init(tryChromium: true), Self.otherBrowserID, Bar.triedTitle,
           "Its protection doesn't work in WebKit.", [Bar.tryChromium, "Open in Brave"]),
          ("failed-nothing-to-try", .failed, .init(), safari, Bar.title, Bar.text, ["Open in Safari"]),
          ("both-failed", .bothFailed, .init(report: true), safari, Bar.title, Bar.bothFailedText, [Bar.report, "Open in Safari"]),
          ("still-in-webkit-default-dew", .routingOff, .init(tryChromium: true), "com.dewbrowser.macos", Bar.routingOffTitle, Bar.routingOffText,
           [Bar.tryChromium, "Open in Safari"]),
          ("stalled-nothing-to-try", .stalled, .init(), safari, Bar.stalledTitle, Bar.stalledText, ["Open in Safari"]),
        ]
        var serial = 1_000_000
        @MainActor func show(_ reason: ProtectedVideoBar.Reason, _ offer: ProtectedVideoFunnel.BarOffer, _ browser: String) async throws -> Toast {
          routing.defaultBrowser = { browser }
          serial += 1
          tab.liveState.protectedVideoBar = ProtectedVideoBar(offer: offer, reason: reason, outsideBrowser: routing.outsideBrowser(), serial: serial,
                                                              reportText: offer.report ? "Protected video on example.com doesn't play in Dew." : nil)
          let id = Bar.toastID(tab.id, serial: serial)
          try await ctx.waitUntil("its toast", timeout: 5) { app.toasts.visibleToasts.contains { $0.id == id } }
          return try ctx.unwrap(app.toasts.visibleToasts.first { $0.id == id }, "toast")
        }
        for row in rows {
          let toast = try await show(row.reason, row.offer, row.browser)
          ctx.expectEqual([toast.action?.title, toast.secondaryAction?.title].compactMap { $0 }, row.buttons, "\(row.name): its buttons")
          ctx.expectEqual(toast.title, row.title, "\(row.name): its title")
          ctx.expectEqual(toast.text, row.text, "\(row.name): its text")
          await Self.captureBoth(ctx, app, w, "toast-" + row.name)
        }
        // Open in: the default browser the bar names; the bar goes.
        let toast = try await show(.failed, .init(tryChromium: true), Self.otherBrowserID)
        app.toasts.performSecondaryAction(id: toast.id)
        try await ctx.waitUntil("Open in Brave: the bar went", timeout: 5) { tab.liveState.protectedVideoBar == nil }
        ctx.expectEqual(openedApps, [Self.otherBrowserID], "the page went to the default browser")
        try await ctx.waitUntil("its toast went", timeout: 5) { !app.toasts.visibleToasts.contains { $0.id == toast.id } }
      }

      s.test("a license server that answers 403: the player's own error, its video left paused with no error of its own; Chromium still shows the bar with Try in WebKit",
             timeout: 330, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let (tab, b) = try await Self.open(ctx, app, d, w, "/drm/license-refused.html", alt: true)
        ctx.expectEqual(b.pageEngine, .chromium, "unlisted: Chromium")
        // Widevine comes with the component updater (a minute or two into a fresh profile), then the license is refused.
        // Run it with --extra "--component-updater=disable-background-downloads,fast-update".
        let stage = { (try? await Self.js(b, "JSON.stringify(window.__drm)")) as? String ?? "" }
        let refused = await ctx.poll(timeout: 260, interval: 2) { await stage().contains("\"player-error\"") }
        let state = await stage()
        ctx.log("license-refused: \(state)")
        // The CDM comes from Google's component servers; Chromium's background downloader can stall in a test copy, so a
        // run passes the switch the engine's DRM self-test runs with.
        if state.contains("\"no-widevine\"") {
          try ctx.skip("Widevine never came: run with --extra \"--component-updater=disable-background-downloads,fast-update\"")
        }
        ctx.expect(refused && state.contains("\"licenseStatus\":403") && state.contains("\"connected\":true")
                     && state.contains("\"paused\":true") && state.contains("\"elementError\":null"),
                   "the license refused (403), the player's error, its element paused in the page with no error", state)
        // `ProtectedPlaybackClassifier.licenseWaitSeconds` after the request: the bar.
        let shown = await ctx.poll(timeout: 25, interval: 0.5) { tab.liveState.protectedVideoBar != nil }
        if !shown { await Self.captureBoth(ctx, app, w, "license-refused-no-bar") }
        ctx.expect(shown, "the bar shows for a license request no update answered")
        guard let bar = tab.liveState.protectedVideoBar else { return }
        ctx.expectEqual(bar.reason, .stalled, "\"This video isn't playing\"")
        ctx.expectEqual(bar.offer, .init(tryWebKit: true), "Try in WebKit")
        let toastID = ProtectedVideoBarOverlay.toastID(tab.id, serial: bar.serial)
        try await ctx.waitUntil("the toast is up", timeout: 5) {
          app.toasts.visibleToasts.first { $0.id == toastID }?.title == ProtectedVideoBarOverlay.stalledTitle
        }
        await Self.captureBoth(ctx, app, w, "bar-license-refused")
      }

      s.test("the license watch: a request held until play shows the bar while paused and takes it away once the license comes; one the player drops shows it sooner, songs skipped don't; one answered at 8 s or beside a usable key shows none",
             timeout: 480, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let wait = ProtectedPlaybackClassifier.licenseWaitSeconds
        @MainActor func open(_ mode: String) async throws -> (BrowserTab, any BrowserHandle) {
          let (tab, b) = try await Self.open(ctx, app, d, w, "/drm/license-refused.html", query: ["mode": mode], alt: true)
          ctx.expectEqual(b.pageEngine, .chromium, "unlisted: Chromium")
          return (tab, b)
        }
        @MainActor func state(_ b: any BrowserHandle) async -> String { (try? await Self.js(b, "JSON.stringify(window.__drm)")) as? String ?? "" }
        // Answered 8 s after the request (the first page also waits for Widevine): no bar.
        let (slow, sb) = try await open("slow")
        let answered = await ctx.poll(timeout: 280, interval: 1) { let t = await state(sb); return t.contains("\"answered\"") || t.contains("no-widevine") }
        var t = await state(sb)
        ctx.log("slow: \(t)")
        if t.contains("\"no-widevine\"") {
          try ctx.skip("Widevine never came: run with --extra \"--component-updater=disable-background-downloads,fast-update\"")
        }
        ctx.expect(answered && t.contains("\"updates\":1"), "the license came at 8 s", t)
        await ctx.sleep(wait + 3 - 8)
        ctx.expect(slow.liveState.protectedVideoBar == nil, "a license answered at 8 s: no bar")
        // A usable key beside a request refused and never answered: no bar.
        let (elsewhere, eb) = try await open("elsewhere")
        try await ctx.waitUntil("one answered, one refused", timeout: 30, poll: 0.5) { await state(eb).contains("\"answered-and-refused\"") }
        t = await state(eb)
        ctx.log("elsewhere: \(t)")
        ctx.expect(t.contains("\"usable\":true") && t.contains("\"licenseStatus\":403"), "a usable key, and a refusal", t)
        await ctx.sleep(wait + 3)
        ctx.expect(elsewhere.liveState.protectedVideoBar == nil, "a usable key in the page: no bar")
        // The player emptied its element once the license was refused: the bar about 3 s later, not at the wait's 15 s.
        // One that closes its session too, after or before: the same when the person's press asked for it; none when
        // nobody's did, when it had played, or when the person goes to another page (the app's own, or a new one) before
        // the 3 s are up.
        for (name, mode, press, shows) in [("dropped", "dropped", false, true), ("closed", "closed", true, true),
                                           ("closed first", "closed-first", true, true),
                                           ("put away", "put-away", false, false), ("played, then stopped", "played", true, false),
                                           ("another page of the app", "moved", true, false), ("another page", "closed", true, false)] {
          let (gaveUp, gb) = try await open(mode)
          if press {
            try await ctx.waitUntil("\(name): ready to play", timeout: 30, poll: 0.1) { await state(gb).contains("\"ready\"") }
            _ = try await gb.evaluateJavaScript("window.__drmPlay()", userGesture: true)
          }
          let end = mode == "played" ? "\"stopped\"" : "\"player-error\""
          let gone = await ctx.poll(timeout: 30, interval: 0.1) { await state(gb).contains(end) }
          t = await state(gb)
          ctx.expect(gone, "\(name): the player gave up", t)
          guard gone else { continue }
          let droppedAt = Date()
          if name == "another page" {
            _ = try await gb.evaluateJavaScript("setTimeout(() => { location.href = '/drm/plain.html' }, 1000); true")
          }
          let early = await ctx.poll(timeout: 8, interval: 0.1) { gaveUp.liveState.protectedVideoBar != nil }
          let shownAt = Date()
          ctx.log(String(format: "\(name): bar \(early) after %.1f s", shownAt.timeIntervalSince(droppedAt)))
          t = await state(gb)
          ctx.expectEqual(early, shows, "\(name): \(shows ? "the bar within a few seconds" : "no bar") \(t)")
          if shows {
            ctx.expectEqual(gaveUp.liveState.protectedVideoBar?.offer, .init(tryWebKit: true), "\(name): Try in WebKit")
            // Never under the 3 s that keep skipped songs quiet, by the page's own time of the unload.
            let emptied = try ctx.unwrap((try? await Self.js(gb, "window.__drm.emptiedAt")) as? Double, "\(name): when it was emptied")
            let after = shownAt.timeIntervalSince1970 - emptied / 1000
            ctx.log(String(format: "\(name): bar %.2f s after the unload", after))
            ctx.expect(after >= ProtectedPlaybackClassifier.licenseDroppedSeconds, "\(name): no sooner than 3 s", "\(after)")
          }
        }
        // Skipped one after another, each request dropped, the last one answered: no bar at any time.
        for mode in ["skips", "skips-closed"] {
          let (skipping, kb) = try await open(mode)
          if mode == "skips-closed" {
            try await ctx.waitUntil("\(mode): ready to play", timeout: 30, poll: 0.1) { await state(kb).contains("\"ready\"") }
            _ = try await kb.evaluateJavaScript("window.__drmPlay()", userGesture: true)
          }
          var flashed = false
          let settled = await ctx.poll(timeout: 40, interval: 0.1) {
            flashed = flashed || skipping.liveState.protectedVideoBar != nil
            return await state(kb).contains("\"answered\"")
          }
          t = await state(kb)
          ctx.log("\(mode): \(t)")
          ctx.expect(settled && t.contains("\"skipped\":4") && t.contains("\"licenseStatus\":200"), "\(mode): four dropped, the fifth answered", t)
          let later = await ctx.poll(timeout: 5, interval: 0.1) { skipping.liveState.protectedVideoBar != nil }
          ctx.expect(!flashed && !later, "\(mode): no bar")
        }
        // Held until play, nobody pressing it: the page has shown for the wait with the request unanswered, so the bar shows
        // (the player may be waiting for the person, or its license refused); once the person presses play and the
        // license comes, it goes.
        let (held, hb) = try await open("held")
        try await ctx.waitUntil("the request held", timeout: 30, poll: 0.5) { await state(hb).contains("\"held\"") }
        let shown = await ctx.poll(timeout: wait + 8, interval: 0.5) { held.liveState.protectedVideoBar != nil }
        let heldState = await state(hb)
        ctx.log("held: \(heldState)")
        ctx.expect(shown, "paused with the request held: the bar")
        let pressed = try? await Self.js(hb, "window.__drmPlay()")
        let came = await ctx.poll(timeout: 20, interval: 0.5) { await state(hb).contains("\"answered\"") }
        let playedState = await state(hb)
        ctx.log("held, played (\(String(describing: pressed))): \(playedState)")
        ctx.expect(came, "played: the license came", playedState)
        guard came else { return }
        let gone = await ctx.poll(timeout: 5, interval: 0.2) { held.liveState.protectedVideoBar == nil }
        ctx.expect(gone, "the license came: the bar went")
        let toasts = app.toasts.visibleToasts.filter { $0.title == ProtectedVideoBarOverlay.stalledTitle }
        ctx.expect(toasts.isEmpty, "its toast went too", toasts.map(\.id).joined(separator: ", "))
      }

      s.test("a Chromium page whose EME fails shows the bar with Try in WebKit; the menu's engine switch is there and saved, no Safari or other browser off the list",
             timeout: 120, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        var openedApps: [String] = []
        app.runtime.webKitRouting.openInApp = { _, id in openedApps.append(id); return true }
        let (tab, b) = try await Self.open(ctx, app, d, w, "/drm/eme-fails.html", alt: true)
        ctx.expectEqual(b.pageEngine, .chromium, "unlisted: Chromium")
        try await ctx.waitUntil("Chromium failed: the bar", timeout: 30) { tab.liveState.protectedVideoBar != nil }
        ctx.expect(tab.liveState.protectedVideoBar?.offer.tryWebKit == true, "not tried in WebKit: Try in WebKit")
        let bar = try ctx.unwrap(tab.liveState.protectedVideoBar, "bar")
        let toastID = ProtectedVideoBarOverlay.toastID(tab.id, serial: bar.serial)
        try await ctx.waitUntil("the toast has Try in WebKit", timeout: 5) {
          app.toasts.visibleToasts.first { $0.id == toastID }?.action?.title == ProtectedVideoBarOverlay.tryWebKit
        }
        await Self.captureBoth(ctx, app, w, "bar-try-in-webkit")
        // The menu's items on a page (not a link): an unlisted page has the engine switch only, not Safari or Brave.
        let items = app.runtime.contextMenuActions(for: tab, context: ContextMenuContext(pageURL: b.state.url))
        let ids = items.map(\.id).filter { $0.hasPrefix("webkit.") }
        ctx.expectEqual(ids, ["webkit.openWebKit"], "an unlisted page: Open in WebKit only")
        ctx.expect(app.runtime.contextMenuActions(for: tab, context: ContextMenuContext(linkURL: b.state.url, pageURL: b.state.url))
          .allSatisfy { !$0.id.hasPrefix("webkit.") }, "not on a link's menu")
        app.runtime.performContextMenuAction("webkit.openSafari", tab: tab, context: ContextMenuContext(pageURL: b.state.url))
        ctx.expect(openedApps.isEmpty, "Open in Safari isn't the unlisted page's to pick", "\(openedApps)")
        // Open in WebKit: saved for the site, the page loads there.
        let url = try ctx.unwrap(b.state.url, "url")
        ctx.onCleanup {
          if let row = app.library.pagePreference(for: url) { row.engine = nil }
        }
        app.runtime.performContextMenuAction("webkit.openWebKit", tab: tab, context: ContextMenuContext(pageURL: url))
        try await ctx.waitUntil("the page is in WebKit", timeout: 15) { app.runtime.browser(for: tab)?.pageEngine == .webkit }
        ctx.expectEqual(app.library.pagePreference(for: url)?.engine, .webkit, "saved for the site")
        let k = try ctx.unwrap(app.runtime.browser(for: tab), "WebKit page")
        try await ctx.waitUntil("its document is in", timeout: 15) { !k.state.isLoading && k.state.url != nil }
        let webItems = app.runtime.contextMenuActions(for: tab, context: ContextMenuContext(pageURL: k.state.url)).map(\.id)
        ctx.expect(webItems.contains("webkit.openChromium") && !webItems.contains("webkit.openWebKit"), "a WebKit page offers Chromium", "\(webItems)")
        app.runtime.performContextMenuAction("webkit.openChromium", tab: tab, context: ContextMenuContext(pageURL: k.state.url))
        try await ctx.waitUntil("back in Chromium", timeout: 15) { app.runtime.browser(for: tab)?.pageEngine == .chromium }
        ctx.expectEqual(app.library.pagePreference(for: url)?.engine, .chromium, "saved again")
      }

      s.test("the page's real context menu (Chromium's and WebKit's): Open in WebKit or Chromium on any page, Safari and another browser only on a listed page; picking Open in WebKit moves the page",
             timeout: 150, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let others = ["Open in Safari", "Open in Brave"]
        let (tab, b) = try await Self.open(ctx, app, d, w, "/drm/plain.html", alt: true)
        ctx.expectEqual(b.pageEngine, .chromium, "b.pageEngine")
        let url = try ctx.unwrap(b.state.url, "url")
        ctx.onCleanup { if let row = app.library.pagePreference(for: url) { row.engine = nil } }
        // The menu as it shows, at the window's backing scale (2x on physical Macs): a right-click in an empty part of
        // the page, captured and closed (our own windows only: no Screen Recording grant). A right-click before the
        // Chromium page takes input opens no menu, and nothing here says when it does: a second.
        await ctx.sleep(1)
        let shot = await Self.captureContextMenu(ctx, w, "webkit-routing-menu-chromium-page") {
          await E2EInput.click(at: Self.emptyPoint(in: app.runtime.shownView(for: tab) ?? b.view), in: w, button: .right)
        }
        ctx.log("the Chromium page's menu as shown: \(shot.titles) (picture \(shot.saved ? "kept" : "not taken"))")
        // A right-click the page takes before it has drawn can open no menu: tried again, three times at most.
        var picked = false
        for attempt in 1...3 where !picked {
          if attempt > 1 { await ctx.sleep(1) }  // a retry: the page hadn't taken the right-click yet
          DewEngineBootstrap.testAutoSelectNextContextMenu(b, title: "Open in WebKit")
          await E2EInput.click(at: try await ctx.windowPoint(for: "h1", handle: b), in: w, button: .right)
          picked = await ctx.poll(timeout: 5) { app.runtime.browser(for: tab)?.pageEngine == .webkit }
          if !picked { ctx.log("right-click \(attempt): no menu picked yet") }
        }
        ctx.expect(picked, "“Open in WebKit” picked: the page is in WebKit")
        let menu = DewEngineBootstrap.diagnostics(b)["lastContextMenu"] as? [String] ?? []
        ctx.log("the page's menu: \(menu)")
        ctx.expect(menu.contains("Open in WebKit"), "Open in WebKit in an unlisted page's menu", "\(menu)")
        ctx.expect(!menu.contains { others.contains($0) }, "no Safari or Brave in an unlisted page's menu", "\(menu)")
        ctx.expectEqual(app.library.pagePreference(for: url)?.engine, .webkit, "saved for the site")
        // The WebKit page's own menu (WebKit's, with Dew's items): Open in Chromium only, the page isn't listed.
        let k = try ctx.unwrap(app.runtime.browser(for: tab), "the WebKit page")
        try await ctx.waitUntil("the WebKit page loaded and shows", timeout: 15) {
          !k.state.isLoading && k.state.url != nil && !k.state.awaitsFirstDraw && app.runtime.shownView(for: tab) === k.view
        }
        try await UISuites().windowAtRest(ctx, "the WebKit page settled", in: w)
        let webShot = await Self.captureContextMenu(ctx, w, "webkit-routing-menu-webkit-page") {
          await E2EInput.click(at: Self.emptyPoint(in: k.view), in: w, button: .right)
        }
        ctx.log("the WebKit page's menu as shown: \(webShot.titles) (picture \(webShot.saved ? "kept" : "not taken"))")
        ctx.expect(webShot.titles.contains("Open in Chromium") && !webShot.titles.contains { others.contains($0) },
                   "an unlisted WebKit page's menu: Open in Chromium, no Safari or Brave", "\(webShot.titles)")

        // A listed page: WebKit by the list, its menu with all the exits; then in Chromium (its menu's Open in Chromium),
        // Chromium's menu with all of them too. The alt page's saved choice goes first: saved choices are per host, and the
        // fixture's two origins share one.
        if let row = app.library.pagePreference(for: url) { row.engine = nil }
        let (listedTab, listed) = try await Self.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "listed-menu"])
        ctx.expectEqual(listed.pageEngine, .webkit, "listed: WebKit")
        let listedURL = try ctx.unwrap(listed.state.url, "listed url")
        ctx.onCleanup { if let row = app.library.pagePreference(for: listedURL) { row.engine = nil } }
        try await ctx.waitUntil("the listed WebKit page loaded and shows", timeout: 15) {
          !listed.state.isLoading && !listed.state.awaitsFirstDraw && app.runtime.shownView(for: listedTab) === listed.view
        }
        try await UISuites().windowAtRest(ctx, "the listed WebKit page settled", in: w)
        let listedWebShot = await Self.captureContextMenu(ctx, w, "webkit-routing-menu-webkit-drm-page") {
          await E2EInput.click(at: Self.emptyPoint(in: listed.view), in: w, button: .right)
        }
        ctx.log("the listed WebKit page's menu as shown: \(listedWebShot.titles) (picture \(listedWebShot.saved ? "kept" : "not taken"))")
        ctx.expect(listedWebShot.titles.contains("Open in Chromium") && others.allSatisfy { listedWebShot.titles.contains($0) },
                   "a listed WebKit page's menu: Open in Chromium, Safari, Brave", "\(listedWebShot.titles)")
        app.runtime.performContextMenuAction("webkit.openChromium", tab: listedTab, context: ContextMenuContext(pageURL: listedURL))
        try await ctx.waitUntil("the listed page is in Chromium", timeout: 15) { app.runtime.browser(for: listedTab)?.pageEngine == .chromium }
        let lc = try ctx.unwrap(app.runtime.browser(for: listedTab), "the listed Chromium page")
        try await ctx.waitUntil("the listed Chromium page loaded and shows", timeout: 15) {
          !lc.state.isLoading && lc.state.url != nil && !lc.state.awaitsFirstDraw && app.runtime.shownView(for: listedTab) === lc.view
        }
        await ctx.sleep(1)  // the new Chromium page takes a right-click a while after it draws (as above)
        let listedShot = await Self.captureContextMenu(ctx, w, "webkit-routing-menu-chromium-drm-page") {
          await E2EInput.click(at: Self.emptyPoint(in: lc.view), in: w, button: .right)
        }
        ctx.log("the listed Chromium page's menu as shown: \(listedShot.titles) (picture \(listedShot.saved ? "kept" : "not taken"))")
        let at = try ctx.unwrap(listedShot.titles.firstIndex(of: "Open in WebKit"), "Open in WebKit in the listed page's menu")
        ctx.expectEqual(Array(listedShot.titles[at..<min(listedShot.titles.count, at + 1 + others.count)]), ["Open in WebKit"] + others,
                        "a listed Chromium page's menu: the three exits together")
      }

      s.test("a selection in a WebKit page: its menu has Dew's Search item for the person's engine in place of WebKit's Search With",
             timeout: 120, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let settings = try ctx.unwrap(app.commandSystem?.env.settings, "command settings")
        let engine = settings.settings.preferredSearchEngine
        settings.settings.preferredSearchEngine = .duckDuckGo
        ctx.onCleanup { settings.settings.preferredSearchEngine = engine }
        let (tab, k) = try await Self.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "selection-menu"])
        ctx.expectEqual(k.pageEngine, .webkit, "a listed page: WebKit")
        try await ctx.waitUntil("the WebKit page loaded and shows", timeout: 15) {
          !k.state.isLoading && k.state.url != nil && !k.state.awaitsFirstDraw && app.runtime.shownView(for: tab) === k.view
        }
        try await UISuites().windowAtRest(ctx, "the WebKit page settled", in: w)
        _ = try await ctx.js(k, "getSelection().selectAllChildren(document.querySelector('h1')), true")
        let point = try await ctx.windowPoint(for: "h1", handle: k)
        // The selection as the menu reads it (as a Service would), once WebKit's app side has heard of it.
        @MainActor func webView(in view: NSView) -> DewWebView? { view as? DewWebView ?? view.subviews.lazy.compactMap(webView).first }
        let web = try ctx.unwrap(webView(in: k.view), "the WebKit page's web view")
        try await ctx.waitUntil("the menu reads the selection", timeout: 5) { web.selectedText() == "A page on the DRM list (E2E)" }
        let shot = await Self.captureContextMenu(ctx, w, "webkit-selection-search") { await E2EInput.click(at: point, in: w, button: .right) }
        ctx.log("a selection's menu in a WebKit page: \(shot.titles) (picture \(shot.saved ? "kept" : "not taken"))")
        ctx.expect(shot.titles.contains("Search DuckDuckGo for “A page on the DRM list (E2E)”"), "Dew's search item, for the selection", "\(shot.titles)")
        ctx.expect(!shot.titles.contains { $0.hasPrefix("Search With") }, "not WebKit's own", "\(shot.titles)")
      }

      s.test("a WebKit page that fails to load: its error card offers Open in Chromium, as a button and on a right-click; the button loads the failed address in Chromium",
             timeout: 120, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        let down = try ctx.unwrap(f.comebackOrigin, "comeback origin").appending(path: "nav/b.html")
        await f.setComeback(up: false)
        // Dew's usual card: the fixture is on 127.0.0.1, where the refused local page's card would load the page by itself
        // the moment its server answers (`UILocalProjectTests`), before the button's click below.
        let localProjects = app.preferences.localProjects
        app.preferences.localProjects = false
        ctx.onCleanup {
          await f.setComeback(up: false)
          app.preferences.localProjects = localProjects
          if let row = app.library.pagePreference(for: down) { row.engine = nil }
        }
        let (tab, b) = try await Self.open(ctx, app, d, w, "/drm/plain.html")
        ctx.expectEqual(b.pageEngine, .webkit, "listed: WebKit")
        // A server that's down (not listed: the page stays in WebKit): Dew's card in place of the page.
        b.load(down)
        try await ctx.waitUntil("the WebKit page's error card", timeout: 20) { tab.liveState.loadState.error != nil }
        ctx.expectEqual(app.runtime.browser(for: tab)?.pageEngine, .webkit, "still the WebKit page")
        // The card's own retries keep it up and go by Chrome's gaps (1 s, then 5 s): a WebKit try that started cleared the
        // error, so the card went for a frame and the retries started over at 1 s, every second.
        let failures = b.state.loadFailureCount
        let failedAt = Date()
        try await ctx.waitUntil("the card on screen", timeout: 2) { E2EViewFrames.frame("content.errorPage", in: w) != nil }
        let cardWent = await ctx.poll(timeout: max(0, 4 - Date().timeIntervalSince(failedAt))) {
          tab.liveState.loadState.error == nil || E2EViewFrames.frame("content.errorPage", in: w) == nil
        }
        ctx.expectEqual(b.state.loadFailureCount - failures, 1, "one try in the first 4 s (the 1 s one; the next is at 5 s)")
        ctx.expect(!cardWent, "the card stayed up through its try")
        // On screen (its frame is read again below: the card scales in from nothing).
        _ = try await ctx.visibleControl("content.errorPage.openInChromium", in: w, "the card's Open in Chromium", timeout: 5)
        await Self.captureBoth(ctx, app, w, "error-card-open-in-chromium")
        // Right-click the card away from its text and buttons: Dew's menu with the same exit.
        let card = try ctx.unwrap(E2EViewFrames.frame("content.errorPage", in: w), "the card")
        let menu = await Self.captureContextMenu(ctx, w, "webkit-routing-error-card-menu") {
          await E2EInput.click(at: NSPoint(x: card.maxX - 40, y: card.minY + 40), in: w, button: .right)
        }
        ctx.log("the card's menu as shown: \(menu.titles) (picture \(menu.saved ? "kept" : "not taken"))")
        ctx.expectEqual(menu.titles, ["Open in Chromium"], "the card's right-click menu")
        // An agent gets the card, never the page WebKit still holds under it (/drm/plain.html): its buttons as commands,
        // Open in Chromium the person's; scripts refused.
        await Self.agentsGetTheErrorCard(ctx, tab, hidden: "DRM plain", openInChromium: true)
        // The button: the failed address, not the page WebKit still holds (/drm/plain.html: the failed load never
        // committed), loads in Chromium, now that the server's back. The card's 5 s try fails first, so the next is 30 s
        // away and only the click can load it.
        try await ctx.waitUntil("the card's 5 s try failed", timeout: 10) { b.state.loadFailureCount >= failures + 2 }
        let up = await f.setComeback(up: true)
        ctx.expect(up, "the server is back")
        // The menu has closed and the card is in place: the button's frame now.
        try await UISuites().windowAtRest(ctx, "the card in place", in: w)
        let button = try await ctx.visibleControl("content.errorPage.openInChromium", in: w, "the card's Open in Chromium", timeout: 5)
        await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
        let loaded = await ctx.poll(timeout: 20) {
          app.runtime.browser(for: tab)?.pageEngine == .chromium && tab.liveState.loadState == .loaded(nil) && tab.title == "Nav B"
        }
        if !loaded {
          let now = app.runtime.browser(for: tab)
          ctx.log("after the click: engine \(String(describing: now?.pageEngine)), load \(tab.liveState.loadState), page url \(String(describing: now?.state.url)), failed \(String(describing: now?.state.lastError?.failedURL)), tab url \(String(describing: tab.url)), title \(tab.title)")
        }
        ctx.expect(loaded, "the page loaded in Chromium")
        ctx.expectEqual(app.library.pagePreference(for: down)?.engine, .chromium, "saved for the site, as the page menu's")
        ctx.expect(!app.runtime.webKitRouting.offersChromium(onErrorOf: tab), "a Chromium page: no card exit")
      }
      s.test("a WebKit page in a mini-window that fails to load shows Dew's card, not the page it had: after a loaded page (refused, a bad host, a refused local page) and as a first load, with Open in Chromium",
             timeout: 150, requires: web) { ctx in
        let (app, d, _) = try await Self.setUp(ctx, on: true)
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        let refused = try ctx.unwrap(f.comebackOrigin, "comeback origin").appending(path: "nav/b.html")
        let badHost = try ctx.unwrap(f.invalidHostURL, "invalid host")
        await f.setComeback(up: false)
        // The first link from another app's tip would cover the card's corner in the pictures.
        app.tips.markSeen(.miniWindowLinks)
        let localProjects = app.preferences.localProjects
        ctx.onCleanup {
          await f.setComeback(up: false)
          app.preferences.localProjects = localProjects
        }
        // The page's own color (/drm/plain.html: #123456), low in the page where it has no text.
        let pageColor = E2ECapture.Pixel(hex: "#123456")
        @MainActor func pageColorShows(_ b: any BrowserHandle) -> E2ECapture.Pixel? {
          E2ECapture.pixel(in: b.view, at: NSPoint(x: 40, y: 40))
        }
        // Open in Chromium on every card but a bad host's (Chromium couldn't reach it either, `WebKitRouting.notOfferedOn`).
        @MainActor func cardShows(_ tab: BrowserTab, _ mini: NSWindow, _ name: String, offersChromium: Bool = true) async throws {
          try await ctx.waitUntil("the load failed (\(name))", timeout: 20) { tab.liveState.loadState.error != nil }
          ctx.expectEqual(app.runtime.browser(for: tab)?.pageEngine, .webkit, "still the WebKit page (\(name))")
          try await ctx.waitUntil("the card in the mini-window (\(name))", timeout: 5) {
            (E2EViewFrames.frame("content.errorPage", in: mini)?.width ?? 0) > 40
          }
          try await UISuites().windowAtRest(ctx, "the card settled (\(name))", in: mini)
          ctx.expectEqual(E2EViewFrames.frame("content.errorPage.openInChromium", in: mini) != nil, offersChromium,
                          "Open in Chromium on the card (\(name))")
          // The card is in the page's place: the page's view is out of the window, and none of its color shows in the
          // mini-window's own capture.
          let b = try ctx.unwrap(app.runtime.browser(for: tab), "browser (\(name))")
          ctx.expect(b.view.window == nil, "the page WebKit kept is out of the mini-window under the card (\(name))")
          let image = try ctx.unwrap(E2ECapture.windowImage(mini), "the mini-window's capture (\(name))")
          let scale = CGFloat(image.width) / mini.frame.width
          var pagePoints = 0
          for x in stride(from: 20, to: mini.frame.width - 20, by: 8) {
            for y in stride(from: 60, to: mini.frame.height - 20, by: 8) {
              if E2ECapture.pixel(image, atTopLeftPoint: CGPoint(x: x, y: y), scale: scale)?.close(to: pageColor) == true { pagePoints += 1 }
            }
          }
          ctx.expect(pagePoints == 0, "the card covers the page WebKit kept (\(name))", "\(pagePoints) points of the page's color")
          await UISuites.captureLightAndDark(ctx, app, mini, "webkit-mini-window-card-\(name)")
        }
        // After a loaded page: WebKit keeps it (the failed load never commits); the card goes over it.
        for (name, target, local) in [("refused", refused, false), ("bad-host", badHost, false), ("refused-local", refused, true)] {
          app.preferences.localProjects = local
          let (_, tab, mini) = try await ctx.externalMiniWindow(d, "/drm/plain.html", makeKey: false)
          let b = try ctx.unwrap(d.e2eBrowser(tabID: tab.id.uuidString), "browser (\(name))")
          ctx.expectEqual(b.pageEngine, .webkit, "listed: WebKit (\(name))")
          try await ctx.waitUntil("the page loaded (\(name))", timeout: 20) { !b.state.isLoading && b.state.documentURL != nil }
          _ = await ctx.poll(timeout: 5, interval: 0.1) { pageColorShows(b)?.close(to: pageColor) == true }
          let before = pageColorShows(b)
          ctx.expect(before.map { $0.close(to: pageColor) } ?? false, "the page shows first (\(name))", "\(before.map(String.init(describing:)) ?? "no capture")")
          b.load(target)
          try await cardShows(tab, mini, name, offersChromium: name != "bad-host")
          app.actions.removeTab(tab, canUndo: false)
          _ = await ctx.poll(timeout: 1) { !mini.isVisible }
        }
        // A first load that fails: nothing under the card (the mini-window opens on the down address, listed too).
        app.preferences.localProjects = false
        let downHost = try ctx.unwrap(refused.host, "host") + ":" + String(try ctx.unwrap(refused.port, "port"))
        DRMRouteMatcher.e2eHosts.insert(downHost)
        let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
        let first = refused.appending(queryItems: [URLQueryItem(name: "via", value: "external-\(UUID().uuidString.prefix(8))")])
        delegate.open(first)
        try await ctx.waitUntil("the first load's mini-window", timeout: 5) { app.effects.miniWindowTabs.contains { $0.url == first } }
        let tab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url == first }, "the first load's page")
        ctx.onCleanup { app.actions.removeTab(tab, canUndo: false) }
        let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tab.id.uuidString), "mini-window")
        ctx.env.registerOwnWindow(mini)
        try await cardShows(tab, mini, "first-load")
      }

      s.test("a WebKit page's error card: Try Again loads the failed address once the server is back, after a failed first load and after a failed link from a loaded page",
             timeout: 120, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        let origin = try ctx.unwrap(f.comebackOrigin, "comeback origin")
        let down = origin.appending(path: "nav/b.html")
        await f.setComeback(up: false)
        // Dew's usual card: the fixture is on 127.0.0.1, where the refused local page's card would load the page by itself
        // the moment its server answers (`UILocalProjectTests`), before the Try Again click below.
        let localProjects = app.preferences.localProjects
        app.preferences.localProjects = false
        ctx.onCleanup {
          await f.setComeback(up: false)
          app.preferences.localProjects = localProjects
        }
        @MainActor func tryAgain(_ tab: BrowserTab, _ name: String) async throws {
          try await ctx.waitUntil("the WebKit page's error card (\(name))", timeout: 20) { tab.liveState.loadState.error != nil }
          ctx.expectEqual(app.runtime.browser(for: tab)?.pageEngine, .webkit, "still the WebKit page (\(name))")
          // The card's own retries (1 s and 5 s after the failure) fail first, so only the click can load it: the next
          // is 30 s away.
          let failures = app.runtime.browser(for: tab)?.state.loadFailureCount ?? 0
          try await ctx.waitUntil("the card's first two retries failed (\(name))", timeout: 15) {
            (app.runtime.browser(for: tab)?.state.loadFailureCount ?? 0) >= failures + 2
          }
          let up = await f.setComeback(up: true)
          ctx.expect(up, "the server is back")
          try await UISuites().windowAtRest(ctx, "the card at rest (\(name))", in: w)
          let button = try await ctx.visibleControl("content.errorPage.action", in: w, "the card's Try Again", timeout: 5)
          await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
          let loaded = await ctx.poll(timeout: 10) { tab.liveState.loadState == .loaded(nil) && tab.title == "Nav B" }
          _ = await ctx.poll(timeout: 1) { app.runtime.browser(for: tab)?.state.awaitsFirstDraw == false }
          await UISuites.captureLightAndDark(ctx, app, w, "webkit-try-again-\(name)")
          if !loaded {
            let b = app.runtime.browser(for: tab)
            ctx.log("after Try Again (\(name)): load \(tab.liveState.loadState), page url \(String(describing: b?.state.url)), failed \(String(describing: b?.state.lastError?.failedURL)), title \(tab.title)")
          }
          ctx.expect(loaded, "Try Again loaded the failed address (\(name))")
          await f.setComeback(up: false)
        }
        // A failed link from a loaded WebKit page: WebKit keeps that page under the card.
        let (tab, b) = try await Self.open(ctx, app, d, w, "/drm/plain.html")
        ctx.expectEqual(b.pageEngine, .webkit, "listed: WebKit")
        b.load(down)
        try await tryAgain(tab, "after-link")
        // A failed first load: the down server's origin listed too, so a new page opens there in WebKit, and fails.
        let downHost = try ctx.unwrap(origin.host, "host") + ":" + String(try ctx.unwrap(origin.port, "port"))
        DRMRouteMatcher.e2eHosts.insert(downHost)
        let tree = try await ctx.workspace(d, "WebKit Try Again", tree: [("page", [])], urls: [down])
        try await ctx.clickRow(d, w, tree["page"])
        let first = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap { app.library.tab(withID: $0) }, "first-load tab")
        try await ctx.waitUntil("the first load's page", timeout: 15) { app.runtime.browser(for: first) != nil }
        try await tryAgain(first, "first-load")
      }

      s.test("a site's cookies follow it into WebKit: a listed site's cookies in Chromium reach its first WebKit page's first request, checked against the page's own read",
             timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: false)
        let site = try ctx.unwrap(try ctx.fixture("/").host.map(SiteMatching.site(of:)), "the fixture's site")
        let follow = app.runtime.webKitRouting.follow
        follow.forget(site: site, profile: .shared)
        ctx.onCleanup { follow.forget(site: site, profile: .shared) }
        let value = "v\(Int.random(in: 100_000...999_999))"
        // Each page's load starts once: counted as the app starts it, and in the server's log (below).
        let setStarts = Self.countNavigations(ctx, app) { $0.path == "/cookie/set" && $0.query?.contains("value=\(value)") == true }
        let portStarts = Self.countNavigations(ctx, app) { $0.query?.contains("n=port&r=\(value)") == true }
        // Off: a Chromium page of the fixture site sets a cookie.
        let (_, c) = try await Self.open(ctx, app, d, w, "/cookie/set", query: ["name": "dewport", "value": value, "maxAge": "600"])
        ctx.expectEqual(c.pageEngine, .chromium, "c.pageEngine")
        Self.setSwitch(app, true)
        let (_, k) = try await Self.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "port", "r": value])
        ctx.expectEqual(k.pageEngine, .webkit, "k.pageEngine")
        let cookie = try await Self.js(k, "document.cookie") as? String ?? ""
        ctx.expect(cookie.contains("dewport=\(value)"), "the cookie is in the WebKit page", cookie)
        // The server's own log: the WebKit page's very first request to the service already carried it.
        let (log, _) = try await URLSession.shared.data(from: try ctx.fixture("/__requests", ["path": "/drm/plain.html"]))
        let seen = ((try JSONSerialization.jsonObject(with: log) as? [[String: Any]]) ?? []).filter { ($0["url"] as? String)?.contains("n=port&r=\(value)") == true }
        let first = try ctx.unwrap(seen.first?["headers"] as? [String: Any], "the WebKit page's first request in the server's log")
        ctx.log("first request to the service: \(seen.count) logged; ua \(first["ua"] as? String ?? "-"); cookie names \((first["cookie"] as? String ?? "").split(separator: ";").map { $0.split(separator: "=").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? "" })")
        ctx.expect((first["ua"] as? String)?.contains("Chrome/") == false, "it was the WebKit page's", first["ua"] as? String ?? "")
        ctx.expect((first["cookie"] as? String)?.contains("dewport=\(value)") == true, "the cookie came with the WebKit page's first HTTP request",
                   first["cookie"] as? String ?? "no Cookie header")
        ctx.expect(follow.isJoined(site: site, profile: .shared), "the site joined")
        await ctx.sleep(0.3)  // a second load would follow the first at once
        let (setLog, _) = try await URLSession.shared.data(from: try ctx.fixture("/__requests", ["path": "/cookie/set"]))
        let setSeen = ((try JSONSerialization.jsonObject(with: setLog) as? [[String: Any]]) ?? []).filter { ($0["url"] as? String)?.contains("value=\(value)") == true }
        ctx.expectEqual(setSeen.count, 1, "the Chromium page's load: one request")
        ctx.expectEqual(setStarts.count, 1, "the Chromium page's load: started once")
        let portRequests = try await Self.requestCount(ctx, "/drm/plain.html", "n=port&r=\(value)")
        ctx.expectEqual(portRequests, 1, "the WebKit page's load: one request")
        ctx.expectEqual(portStarts.count, 1, "the WebKit page's load: started once")
        let join: WebKitCookieFollow.Report? = follow.reports.last(where: { (report: WebKitCookieFollow.Report) -> Bool in report.kind == .join })
        ctx.expect(join != nil, "a join ran")
        if let join { ctx.log("join: \(join.sites) site(s), \(join.written) written, \(join.milliseconds) ms") }

        // Pipelined cookie writes deduplicate by (domain, path, name) keeping last (host-only vs domain distinct) and
        // run concurrently in bounded waves.
        func makeCookie(_ domain: String, _ name: String, _ value: String) -> HTTPCookie {
          HTTPCookie(properties: [.domain: domain, .path: "/", .name: name, .value: value])!
        }
        let sample = [
          makeCookie(".example.test", "sid", "old"),
          makeCookie("example.test", "sid", "host-only"),
          makeCookie(".example.test", "sid", "new"),
          makeCookie(".example.test", "pref", "1"),
          makeCookie(".example.test", "theme", "dark"),
        ]
        let deduped = WebKitBrowserEngine.deduplicatedCookiesKeepingLast(sample)
        ctx.expectEqual(deduped.count, 4, "deduplicated keeps host-only distinct and drops earlier duplicate")
        ctx.expectEqual(deduped.first { $0.domain == ".example.test" && $0.name == "sid" }?.value, "new", "duplicate key keeps last value")
        let pending = PendingCookieWrites()
        var waveSizes: [Int] = []
        let writeTask = Task { @MainActor in
          await WebKitBrowserEngine.writeCookies(sample, waveSize: 2) { _, done in
            pending.callbacks.append(done)
          }
        }
        try await ctx.waitUntil("first cookie write wave", timeout: 5) { pending.callbacks.count == 2 }
        waveSizes.append(pending.callbacks.count)
        let firstWave = pending.callbacks; pending.callbacks.removeAll()
        for done in firstWave { done() }
        try await ctx.waitUntil("second cookie write wave", timeout: 5) { pending.callbacks.count == 2 }
        waveSizes.append(pending.callbacks.count)
        let secondWave = pending.callbacks; pending.callbacks.removeAll()
        for done in secondWave { done() }
        await writeTask.value
        ctx.expectEqual(waveSizes, [2, 2], "writeCookies pipelines in bounded waves")
      }

      s.test("a site's cookies follow it to a new Chromium page: a sign-in a WebKit page of the site makes by fetch, with no load, comes with the next Chromium page's first request",
             timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let site = try ctx.unwrap(try ctx.fixture("/").host.map(SiteMatching.site(of:)), "the fixture's site")
        let follow = app.runtime.webKitRouting.follow
        follow.forget(site: site, profile: .shared)
        ctx.onCleanup { follow.forget(site: site, profile: .shared) }
        let routing = try ctx.unwrap(app.runtime.engine.routing, "routing")
        let value = "f\(Int.random(in: 100_000...999_999))"
        // The site's WebKit page, a Chromium page of it, and one more page of it, loaded only once it's shown.
        let tree = try await ctx.workspace(d, "WebKit follow", tree: [("live", []), ("before", []), ("after", [])],
                                           urls: [try ctx.fixture("/drm/plain.html", ["n": "live", "r": value]),
                                                  try ctx.fixture("/tab", ["n": "before-\(value)"]),
                                                  try ctx.fixture("/tab", ["n": "after-\(value)"])])
        try await ctx.clickRow(d, w, tree["live"])
        let k = try await ctx.readyBrowser(d, w, tree["live"], fixtureReady: false, timeout: 30)
        ctx.expectEqual(k.pageEngine, .webkit, "k.pageEngine")
        ctx.expect(follow.isJoined(site: site, profile: .shared), "the site joined")
        // The site's own Engine set to Chromium: its next pages load there, and the WebKit page stays where it is.
        let row = PagePreference(host: try ctx.unwrap(try ctx.fixture("/").host(), "fixture host"))
        row.engine = .chromium
        app.library.addPagePreference(row)
        ctx.onCleanup { app.library.removePagePreference(row) }
        // A Chromium page of the site loads after it.
        try await ctx.clickRow(d, w, tree["before"])
        let c = try await ctx.readyBrowser(d, w, tree["before"], fixtureReady: false, timeout: 30)
        ctx.expectEqual(c.pageEngine, .chromium, "c.pageEngine")
        let liveTab = try ctx.unwrap(UUID(uuidString: tree["live"]).flatMap { app.library.tab(withID: $0) }, "the WebKit page's tab")
        let stillOpen: Bool = app.runtime.browser(for: liveTab).map { (page: any BrowserHandle) -> Bool in page === k } ?? false
        ctx.expect(stillOpen, "the WebKit page is still open")
        // The WebKit page signs in by fetch: no load of either engine sees it (macOS 26 doesn't report it either).
        _ = try await Self.js(k, "fetch('/cookie/set?name=dewlive&value=\(value)&maxAge=600'); 1")
        try await ctx.waitUntil("WebKit's store has the sign-in", timeout: 10) {
          (await routing.allCookies(profile: .shared, in: .webkit) ?? []).contains { $0.name == "dewlive" && $0.value == value }
        }
        let early = try await Self.requestCount(ctx, "/tab", "n=after-\(value)")
        ctx.expectEqual(early, 0, "the next page hasn't loaded yet")
        try await ctx.clickRow(d, w, tree["after"])
        let a = try await ctx.readyBrowser(d, w, tree["after"], fixtureReady: false, timeout: 30)
        ctx.expectEqual(a.pageEngine, .chromium, "a.pageEngine")
        let (log, _) = try await URLSession.shared.data(from: try ctx.fixture("/__requests", ["path": "/tab"]))
        let seen = ((try JSONSerialization.jsonObject(with: log) as? [[String: Any]]) ?? [])
          .filter { ($0["url"] as? String)?.contains("n=after-\(value)") == true }.compactMap { $0["headers"] as? [String: Any] }
        let first = try ctx.unwrap(seen.first, "the new Chromium page's first request in the server's log")
        ctx.expect((first["cookie"] as? String)?.contains("dewlive=\(value)") == true, "the WebKit sign-in came with the new Chromium page's first request",
                   "cookie header \((first["cookie"] as? String) == nil ? "missing" : "without it")")
        // What a Chromium load of the site waits for while its WebKit page is open and nothing changed (the check it now
        // makes; the page's request goes once WebKit's read shows nothing to bring).
        var waits: [Double] = []
        let url = try ctx.fixture("/tab", ["n": "wait"])
        for _ in 0..<7 {
          let t0 = ContinuousClock.now
          await follow.ready(for: url, profile: .shared, in: .chromium)
          waits.append(Double((ContinuousClock.now - t0) / .microseconds(1)) / 1000)
          await ctx.sleep(0.2)
        }
        ctx.metric("webkit-follow.chromium-load-with-a-webkit-page-open", samples: waits)
        ctx.log("a Chromium load with the site's WebKit page open waited \(waits.map { String(format: "%.1f", $0) }.joined(separator: ", ")) ms")
      }

      // Chromium says which sites' cookies changed (engine patch 0119): a joined site's change a Chromium page makes with
      // no load reaches the store of the site's open WebKit page through the check the notice starts, not a load or the
      // 5-minute check. Without the patch the test skips (a skip is never a pass: the run reports it as skipped).
      s.test("a site's cookies follow it to its open WebKit page: a Chromium page's script cookie, sign-in and sign-out, with no load, reach WebKit's store within seconds",
             timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let routing = try ctx.unwrap(app.runtime.engine.routing, "routing")
        guard routing.knowsCookiePartitions(profile: .shared) else {
          try ctx.skip("needs engine patch 0119 (Chromium's cookie change notices): run with --engine on a build that has it")
        }
        let site = try ctx.unwrap(try ctx.fixture("/").host.map(SiteMatching.site(of:)), "the fixture's site")
        let follow = app.runtime.webKitRouting.follow
        follow.forget(site: site, profile: .shared)
        ctx.onCleanup { follow.forget(site: site, profile: .shared) }
        let value = "n\(Int.random(in: 100_000...999_999))"
        let tree = try await ctx.workspace(d, "WebKit notice", tree: [("live", []), ("chromium", [])],
                                           urls: [try ctx.fixture("/drm/plain.html", ["n": "notice", "r": value]),
                                                  try ctx.fixture("/tab", ["n": "notice-\(value)"])])
        try await ctx.clickRow(d, w, tree["live"])
        let k = try await ctx.readyBrowser(d, w, tree["live"], fixtureReady: false, timeout: 30)
        ctx.expectEqual(k.pageEngine, .webkit, "k.pageEngine")
        ctx.expect(follow.isJoined(site: site, profile: .shared), "the site joined")
        let row = PagePreference(host: try ctx.unwrap(try ctx.fixture("/").host(), "fixture host"))
        row.engine = .chromium
        app.library.addPagePreference(row)
        ctx.onCleanup { app.library.removePagePreference(row) }
        try await ctx.clickRow(d, w, tree["chromium"])
        let c = try await ctx.readyBrowser(d, w, tree["chromium"], fixtureReady: false, timeout: 30)
        ctx.expectEqual(c.pageEngine, .chromium, "c.pageEngine")
        let liveTab = try ctx.unwrap(UUID(uuidString: tree["live"]).flatMap { app.library.tab(withID: $0) }, "the WebKit page's tab")
        @MainActor func inWebKit(_ name: String) async -> String? {
          (await routing.allCookies(profile: .shared, in: .webkit) ?? []).first { $0.name == name }?.value
        }
        // Each change: made in the Chromium page with no load, then in WebKit's store within a bound, by a notice's check.
        @MainActor func reaches(_ what: String, _ script: String, _ arrived: @escaping @MainActor () async -> Bool) async throws {
          let before = follow.reports.count
          let t0 = ContinuousClock.now
          _ = try await Self.js(c, script)
          try await ctx.waitUntil("\(what) reached WebKit's store", timeout: 8) { await arrived() }
          let ms = Double((ContinuousClock.now - t0) / .microseconds(1)) / 1000
          ctx.metric("webkit-follow.notice-to-webkit-\(what.replacingOccurrences(of: " ", with: "-"))", ms, unit: "ms")
          // The check reports once it has marked the site, a little after its write.
          try? await ctx.waitUntil("\(what): the check's report", timeout: 3) { follow.reports.dropFirst(before).contains { $0.kind == .notice } }
          let kinds = follow.reports.dropFirst(before).map(\.kind)
          ctx.expect(kinds.contains(.notice), "\(what): brought by the notice's check", kinds.map(\.rawValue).joined(separator: ","))
          ctx.expect(!kinds.contains(.check), "\(what): not by the periodic check", kinds.map(\.rawValue).joined(separator: ","))
          ctx.log("\(what): in WebKit's store after \(String(format: "%.0f", ms)) ms (\(kinds.map(\.rawValue).joined(separator: ",")))")
        }
        try await reaches("script cookie", "document.cookie = 'dewnote=\(value); Max-Age=600; Path=/'; 1") { await inWebKit("dewnote") == value }
        try await reaches("sign-in", "fetch('/cookie/set?name=dewsid&value=\(value)&maxAge=600&httpOnly=1'); 1") { await inWebKit("dewsid") == value }
        try await reaches("sign-out", "fetch('/cookie/set?name=dewsid&value=gone&maxAge=0&httpOnly=1'); 1") { await inWebKit("dewsid") == nil }
        let stillOpen: Bool = app.runtime.browser(for: liveTab).map { (page: any BrowserHandle) -> Bool in page === k } ?? false
        ctx.expect(stillOpen, "the WebKit page stayed open")
        let liveLoads = try await Self.requestCount(ctx, "/drm/plain.html", "n=notice&r=\(value)")
        ctx.expectEqual(liveLoads, 1, "the WebKit page loaded once: no load carried the changes")
        let chromiumLoads = try await Self.requestCount(ctx, "/tab", "n=notice-\(value)")
        ctx.expectEqual(chromiumLoads, 1, "the Chromium page loaded once")
      }

      // The other way: a WebKit page's change reaches the site's open Chromium page. macOS 27's store reports each; before
      // it, the page says it asked for something and Dew looks (`WebKitPageCookies`). Needs no engine patch.
      s.test("a site's cookies follow it to its open Chromium page: a WebKit page's script cookie, sign-in and sign-out, with no load, reach Chromium's store within seconds",
             timeout: 150, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let routing = try ctx.unwrap(app.runtime.engine.routing, "routing")
        let site = try ctx.unwrap(try ctx.fixture("/").host.map(SiteMatching.site(of:)), "the fixture's site")
        let follow = app.runtime.webKitRouting.follow
        follow.forget(site: site, profile: .shared)
        ctx.onCleanup { follow.forget(site: site, profile: .shared) }
        let value = "r\(Int.random(in: 100_000...999_999))"
        // Another site, in WebKit alone, that keeps changing its cookies: a report of WebKit's names no site.
        var other = try ctx.unwrap(URLComponents(url: try ctx.fixture("/drm/plain.html", ["n": "busy"]), resolvingAgainstBaseURL: false), "url")
        other.host = "localhost"
        DRMRouteMatcher.e2eHosts.insert("localhost:\(try ctx.unwrap(other.port, "fixture port"))")
        let tree = try await ctx.workspace(d, "WebKit reports", tree: [("live", []), ("chromium", []), ("busy", [])],
                                           urls: [try ctx.fixture("/drm/plain.html", ["n": "report", "r": value]),
                                                  try ctx.fixture("/tab", ["n": "report-\(value)"]),
                                                  try ctx.unwrap(other.url, "the busy page")])
        try await ctx.clickRow(d, w, tree["live"])
        let k = try await ctx.readyBrowser(d, w, tree["live"], fixtureReady: false, timeout: 30)
        ctx.expectEqual(k.pageEngine, .webkit, "k.pageEngine")
        let row = PagePreference(host: try ctx.unwrap(try ctx.fixture("/").host(), "fixture host"))
        row.engine = .chromium
        app.library.addPagePreference(row)
        ctx.onCleanup { app.library.removePagePreference(row) }
        try await ctx.clickRow(d, w, tree["chromium"])
        let c = try await ctx.readyBrowser(d, w, tree["chromium"], fixtureReady: false, timeout: 30)
        ctx.expectEqual(c.pageEngine, .chromium, "c.pageEngine")
        // Loads that change no cookie are no change, whatever they ask for (before macOS 27, where a page's word has Dew
        // look): the first look at an origin has nothing to compare with, so it's the later loads that count.
        app.library.removePagePreference(row)  // else the WebKit page's load goes to Chromium
        var quiet = 0
        for i in 0..<3 {
          let url = try ctx.fixture("/theme", ["n": "quiet-\(i)-\(value)"]), before = routing.webKitCookieReports
          k.load(url)
          try await ctx.waitUntil("the WebKit page loaded again", timeout: 10) { k.state.documentURL == url && !k.state.isLoading }
          await ctx.sleep(1.5)
          if i > 0 { quiet += routing.webKitCookieReports - before }
        }
        ctx.expectEqual(quiet, 0, "reports of loads that changed no cookie")
        app.library.addPagePreference(row)
        @MainActor func reaches(_ what: String, _ name: String, _ wanted: String?, _ script: String) async throws {
          await ctx.sleep(1)  // the last change's work ended: this one's is its own
          let before = follow.reports.count
          let t0 = ContinuousClock.now
          _ = try await Self.js(k, script)
          try await ctx.waitUntil("\(what) reached Chromium's store", timeout: 8) {
            (await routing.allCookies(profile: .shared, in: .chromium) ?? []).first { $0.name == name }?.value == wanted
          }
          let ms = Double((ContinuousClock.now - t0) / .microseconds(1)) / 1000
          ctx.metric("webkit-follow.report-to-chromium-\(what.replacingOccurrences(of: " ", with: "-"))", ms, unit: "ms")
          try? await ctx.waitUntil("\(what): the check's report", timeout: 3) { follow.reports.dropFirst(before).contains { $0.kind == .notice } }
          let kinds = follow.reports.dropFirst(before).map(\.kind)
          ctx.expect(kinds.contains(.notice) && !kinds.contains(.check), "\(what): brought by the report's check",
                     kinds.map(\.rawValue).joined(separator: ","))
          ctx.log("\(what): in Chromium's store after \(String(format: "%.0f", ms)) ms (\(kinds.map(\.rawValue).joined(separator: ",")))")
        }
        // Hidden behind the Chromium page, then shown: WebKit answers a store's reads more slowly with its page hidden.
        // Five changes, as many as a site's checks take at once in a minute (`CookieCheckSpacing`).
        func signIn(_ v: String) -> String { "fetch('/cookie/set?name=dewsid&value=\(v)&maxAge=600&httpOnly=1'); 1" }
        try await reaches("hidden script cookie", "dewnote", value, "document.cookie = 'dewnote=\(value); Max-Age=600; Path=/'; 1")
        try await reaches("hidden sign-in", "dewsid", value, signIn(value))
        // With the busy site going, this one's checks wait up to 10 s (nothing looks changed): only the look, which must see
        // HttpOnly cookies, brings the sign-out and the sign-in at once.
        try await ctx.clickRow(d, w, tree["busy"])
        let busy = try await ctx.readyBrowser(d, w, tree["busy"], fixtureReady: false, timeout: 30)
        ctx.expectEqual(busy.pageEngine, .webkit, "busy.pageEngine")
        let (checksBefore, toldBefore) = (follow.reports.count, routing.webKitCookieReports)
        _ = try await Self.js(busy, """
          (async () => { for (let i = 0; !window.__stop; i++) {
            await fetch('/cookie/set?name=busy&value=' + i + '&maxAge=600&httpOnly=1'); await fetch('/api/delay?ms=400') } })(); 1
          """)
        await ctx.sleep(6)
        let (checks, told) = (follow.reports.count - checksBefore, routing.webKitCookieReports - toldBefore)
        ctx.log("the busy site alone, 6 s: \(told) reports, \(checks) checks")
        // Before macOS 27 its pages' words name it, and nothing acts on a site open in WebKit alone.
        let heard = if #available(macOS 27, *) { told >= 6 } else { true }
        ctx.expect(heard && checks <= 3, "the busy site's reports start few checks of this one", "\(told) reports, \(checks) checks")
        @MainActor func reachesAtOnce(_ what: String, _ wanted: String?, _ script: String) async throws {
          let t0 = ContinuousClock.now
          try await reaches(what, "dewsid", wanted, script)
          let s = Double((ContinuousClock.now - t0) / .milliseconds(1)) / 1000
          ctx.expect(s < 4, "\(what): seen by the look, not by a check that waits", String(format: "%.1f s, with 1 to 2 s of settling", s))
        }
        try await reachesAtOnce("sign-out beside a busy site", nil, "fetch('/cookie/set?name=dewsid&value=gone&maxAge=0&httpOnly=1'); 1")
        try await ctx.clickRow(d, w, tree["live"])
        await ctx.sleep(1)
        try await reachesAtOnce("shown sign-in beside a busy site", value + "s", signIn(value + "s"))
        _ = try await Self.js(busy, "window.__stop = true; 1")
        try await reaches("shown frame's script cookie", "dewframe", value, """
          (() => { const f = document.createElement('iframe'); f.src = '/tab?n=frame-\(value)';
            f.onload = () => { f.contentDocument.cookie = 'dewframe=\(value); Max-Age=600; Path=/' }; document.body.append(f) })(); 1
          """)
        // The last copy into Chromium comes back as Chromium's own notice (patch 0119), and a check for what no look sees may
        // still be waiting: two checks at most, and they write nothing.
        let count = follow.reports.count
        await ctx.sleep(3)
        let after = follow.reports.dropFirst(count)
        ctx.expect(after.count <= 2 && after.allSatisfy { $0.written == 0 }, "the changes stopped: so did the checks",
                   "\(after.count) more, writing \(after.map(\.written))")
        let chromiumLoads = try await Self.requestCount(ctx, "/tab", "n=report-\(value)")
        ctx.expectEqual(chromiumLoads, 1, "the Chromium page loaded once: no load carried the changes")
      }

      // The page is another site's by the time anything can be looked at.
      s.test("a site's cookies follow it to its open Chromium page as the WebKit page leaves for another site: a sign-out that redirects there, and one by fetch just before",
             timeout: 90, requires: web) { ctx in
        let (k, home, away, value, inChromium) = try await Self.leavingPage(ctx)
        let gone = "/cookie/set?name=dewsid&value=gone&maxAge=0&httpOnly=1"
        var to = URLComponents()
        to.queryItems = [URLQueryItem(name: "to", value: away.absoluteString)]
        let redirect = "location.href = '\(gone)&\(to.percentEncodedQuery ?? "")'; 1"
        // Its timing is in by the time it leaves, and the listener's first word waits for its answer.
        let fetched = "fetch('\(gone)').then(r => r.text()).then(() => setTimeout(() => { location.href = '\(away.absoluteString)' }, 60)); 1"
        for (what, script) in [("redirected sign-out", redirect), ("sign-out just before", fetched)] {
          k.load(home)
          try await ctx.waitUntil("the WebKit page is home", timeout: 10) { k.state.documentURL == home && !k.state.isLoading }
          _ = try await Self.js(k, "fetch('/cookie/set?name=dewsid&value=\(value)&maxAge=600&httpOnly=1'); 1")
          try await ctx.waitUntil("the sign-in reached Chromium's store", timeout: 8) { await inChromium() == value }
          await ctx.sleep(1)
          let t0 = ContinuousClock.now
          _ = try await Self.js(k, script)
          try await ctx.waitUntil("\(what): the page is the other site's", timeout: 8) { k.state.documentURL == away && !k.state.isLoading }
          try? await ctx.waitUntil("\(what) reached Chromium's store", timeout: 8) { await inChromium() == nil }
          let ms = Double((ContinuousClock.now - t0) / .microseconds(1)) / 1000, left = await inChromium()
          ctx.expect(left == nil, "\(what): reached Chromium's store with no load of its site")
          ctx.metric("webkit-follow.left-to-chromium-\(what.replacingOccurrences(of: " ", with: "-"))", ms, unit: "ms")
          ctx.expectEqual(k.pageEngine, .webkit, "k.pageEngine")
        }
      }

      s.test("a site's cookies follow it to its open Chromium page from a WebKit page left early: a sign-in after Back to it, and a sign-out it leaves for while still loading",
             timeout: 90, requires: web) { ctx in
        let (k, home, away, value, inChromium) = try await Self.leavingPage(ctx)
        let signIn = "fetch('/cookie/set?name=dewsid&value=\(value)&maxAge=600&httpOnly=1'); 1"
        @MainActor func reaches(_ what: String, _ wanted: String?, _ script: String) async throws {
          let t0 = ContinuousClock.now
          _ = try await Self.js(k, script)
          try? await ctx.waitUntil("\(what) reached Chromium's store", timeout: 8) { await inChromium() == wanted }
          let ms = Double((ContinuousClock.now - t0) / .microseconds(1)) / 1000, has = await inChromium()
          ctx.expect(has == wanted, "\(what): reached Chromium's store")
          ctx.metric("webkit-follow.left-early-to-chromium-\(what.replacingOccurrences(of: " ", with: "-"))", ms, unit: "ms")
        }
        // The listener's first word waits for its answer as the page goes to the back-forward cache.
        let kept = try ctx.fixture("/cacheable/drm/plain.html", ["r": value])
        k.load(kept)
        try await ctx.waitUntil("the page is there", timeout: 10) { k.state.documentURL == kept && !k.state.isLoading }
        await ctx.sleep(1)
        _ = try await Self.js(k, """
          addEventListener('pageshow', e => { window.__kept = e.persisted });
          fetch('/api/delay?ms=0').then(r => r.text()).then(() => setTimeout(() => { location.href = '\(away.absoluteString)' }, 60)); 1
          """)
        try await ctx.waitUntil("the page is the other site's", timeout: 8) { k.state.documentURL == away && !k.state.isLoading }
        k.goBack()
        try await ctx.waitUntil("the page is back", timeout: 8) { k.state.documentURL == kept && !k.state.isLoading }
        let restored = try await Self.js(k, "window.__kept === true") as? Bool
        ctx.expectEqual(restored, true, "it came from the back-forward cache")
        await ctx.sleep(1.5)  // past the looks its loads started
        try await reaches("sign-in after Back", value, signIn)

        k.load(home)
        try await ctx.waitUntil("the WebKit page is home", timeout: 10) { k.state.documentURL == home && !k.state.isLoading }
        let loading = try ctx.fixture("/slow-body", ["ms": "6000", "chunks": "12", "r": value])
        k.load(loading)
        try await ctx.waitUntil("the page is loading", timeout: 10) { k.state.documentURL == loading && k.state.isLoading }
        await ctx.sleep(0.5)
        var to = URLComponents()
        to.queryItems = [URLQueryItem(name: "to", value: away.absoluteString)]
        try await reaches("sign-out while loading", nil,
                          "location.href = '/cookie/set?name=dewsid&value=gone&maxAge=0&httpOnly=1&ms=800&\(to.percentEncodedQuery ?? "")'; 1")
        try await ctx.waitUntil("the page is the other site's", timeout: 8) { k.state.documentURL == away }
        ctx.expectEqual(k.pageEngine, .webkit, "k.pageEngine")
      }

      s.test("a site's cookies follow it back to Chromium: a cookie a WebKit page set comes with the Chromium page's first request when the page goes to Chromium",
             timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let site = try ctx.unwrap(try ctx.fixture("/").host.map(SiteMatching.site(of:)), "the fixture's site")
        let follow = app.runtime.webKitRouting.follow
        follow.forget(site: site, profile: .shared)
        ctx.onCleanup { follow.forget(site: site, profile: .shared) }
        let value = "w\(Int.random(in: 100_000...999_999))", back = "n=back&r=\(value)"
        let starts = Self.countNavigations(ctx, app) { $0.query?.contains(back) == true }
        let (tab, k) = try await Self.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "back", "r": value])
        ctx.expectEqual(k.pageEngine, .webkit, "k.pageEngine")
        ctx.expect(follow.isJoined(site: site, profile: .shared), "the site joined")
        // A sign-in in the WebKit page: its cookie, in WebKit's store only.
        let routing = try ctx.unwrap(app.runtime.engine.routing, "routing")
        let reportsBefore = routing.webKitCookieReports
        _ = try await Self.js(k, "document.cookie = 'dewback=\(value); max-age=600; path=/'; 1")
        try await ctx.waitUntil("WebKit's store has the page's cookie", timeout: 10) {
          (await routing.allCookies(profile: .shared, in: .webkit) ?? []).contains { $0.name == "dewback" && $0.value == value }
        }
        await ctx.sleep(1)
        // What WebKit reports of a page's cookies (`WKHTTPCookieStoreObserver`): one set by script (above), and one a
        // response sets. Logged, not checked: the follow takes what isn't reported as possible either way.
        let byScript = routing.webKitCookieReports - reportsBefore
        _ = try await Self.js(k, "fetch('/cookie/set?name=dewresponse&value=\(value)'); 1")
        try await ctx.waitUntil("WebKit's store has the response's cookie", timeout: 10) {
          (await routing.allCookies(profile: .shared, in: .webkit) ?? []).contains { $0.name == "dewresponse" }
        }
        await ctx.sleep(1)
        let byResponse = routing.webKitCookieReports - reportsBefore - byScript
        ctx.metric("webkit-cookie-reports.script", Double(byScript), unit: "count")
        ctx.metric("webkit-cookie-reports.response", Double(byResponse), unit: "count")
        ctx.log("WebKit's change reports: \(byScript) for a cookie set by script, \(byResponse) for one a response set")
        _ = try await Self.js(k, "fetch('/cookie/set?name=dewresponse&maxAge=0'); 1")
        try await ctx.waitUntil("the response's cookie is gone again", timeout: 10) {
          !(await routing.allCookies(profile: .shared, in: .webkit) ?? []).contains { $0.name == "dewresponse" }
        }
        let inChromium = await routing.allCookies(profile: .shared, in: .chromium) ?? []
        ctx.expect(!inChromium.contains { $0.name == "dewback" && $0.value == value }, "not in Chromium's yet")
        // The server's own log: the page's requests, the WebKit page's first. The Chromium page's waits for the copy, so
        // it's waited for there, not by the tab's state.
        func requests() async throws -> [[String: Any]] {
          let (log, _) = try await URLSession.shared.data(from: try ctx.fixture("/__requests", ["path": "/drm/plain.html"]))
          return ((try JSONSerialization.jsonObject(with: log) as? [[String: Any]]) ?? []).filter { ($0["url"] as? String)?.contains(back) == true }
            .compactMap { $0["headers"] as? [String: Any] }
        }
        let webKitUA = try ctx.unwrap(try await requests().first?["ua"] as? String, "the WebKit page's request in the server's log")
        app.runtime.webKitRouting.tryIn(tab, .chromium)
        // Until the Chromium page has its document, the tab reads as loading (its load waits for the copy; the page's
        // empty start ends before it), sampled faster than the copy takes.
        let counts = LoadSampleCounts()
        let sampler = Task { @MainActor in
          while !Task.isCancelled {
            if app.runtime.browser(for: tab)?.state.documentURL?.query?.contains(back) != true {
              counts.samples += 1
              if !tab.liveState.loadState.isLoading { counts.notLoading += 1 }
            }
            try? await Task.sleep(for: .milliseconds(2))
          }
        }
        try await ctx.waitUntil("the Chromium page's first request in the server's log", timeout: 20) {
          try await requests().contains { ($0["ua"] as? String) != webKitUA }
        }
        try await ctx.waitUntil("the Chromium page's document", timeout: 20) {
          app.runtime.browser(for: tab)?.state.documentURL?.query?.contains(back) == true
        }
        sampler.cancel()
        ctx.log("before its document: \(counts.samples) sample(s), \(counts.notLoading) not loading")
        ctx.expect(counts.samples > 0 && counts.notLoading == 0, "the tab read as loading until the Chromium page had its document",
                   "\(counts.notLoading) of \(counts.samples) samples not loading")
        ctx.expectEqual(app.runtime.browser(for: tab)?.pageEngine, .chromium, "the page in Chromium")
        let first = try ctx.unwrap(try await requests().first { ($0["ua"] as? String) != webKitUA }, "the Chromium page's first request")
        ctx.expect((first["cookie"] as? String)?.contains("dewback=\(value)") == true, "WebKit's cookie came with the Chromium page's first request",
                   "cookie header \((first["cookie"] as? String) == nil ? "missing" : "without it")")
        // Each engine's page loaded once: one request each, one start each.
        await ctx.sleep(0.3)  // a second load would follow the first at once
        let all = try await requests()
        ctx.expectEqual(all.filter { ($0["ua"] as? String) == webKitUA }.count, 1, "the WebKit page's load: one request")
        ctx.expectEqual(all.filter { ($0["ua"] as? String) != webKitUA }.count, 1, "the Chromium page's load: one request")
        ctx.expectEqual(starts.count, 2, "one load started in each engine")
        let copy = follow.reports.last { $0.kind == .load }
        ctx.expect(copy != nil, "a check ran before the Chromium page's request")
        if let copy { ctx.log("back to Chromium: \(copy.sites) site(s), \(copy.written) written, \(copy.milliseconds) ms") }
        if let join = follow.reports.first(where: { $0.kind == .join }) {
          ctx.log("join: \(join.sites) site(s), \(join.written) written, \(join.milliseconds) ms")
        }
      }

      // The page an engine switch left, frozen, comes back by Back or Forward and loads its entry again: what the other
      // engine's page changed of the site's cookies meanwhile comes with that load's request (`/cookie/get`, never
      // cached, answers with what it carried).
      s.test("a site's cookies follow a frozen page back: Back to a WebKit page brings the Chromium page's sign-in, Forward to the Chromium page the WebKit page's; Back on a page opened from another, to a page whose site now goes to WebKit, loads it there",
             timeout: 120, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        guard app.runtime.engine.canDiscardPages else { try ctx.skip("this engine can't free a page in place") }
        let host = try ctx.unwrap(try ctx.fixture("/").host, "fixture host")
        let site = SiteMatching.site(of: host)
        let follow = app.runtime.webKitRouting.follow
        follow.forget(site: site, profile: .shared)
        ctx.onCleanup { follow.forget(site: site, profile: .shared) }
        let value = "f\(Int.random(in: 100_000...999_999))"
        let (tab, k) = try await Self.open(ctx, app, d, w, "/cookie/get", query: ["n": "frozen-a"])
        ctx.expectEqual(k.pageEngine, .webkit, "listed: WebKit")
        // The site's Engine set to Chromium: its next page goes there, and the WebKit page is frozen for Back.
        let row = PagePreference(host: host)
        row.engine = .chromium
        app.library.addPagePreference(row)
        ctx.onCleanup { app.library.removePagePreference(row) }
        let b = try ctx.fixture("/cookie/get", ["n": "frozen-b"])
        _ = try await Self.js(k, "(setTimeout(() => { location.href = \(Self.quoted(b.absoluteString)) }, 0), 1)")
        @MainActor func carried(_ n: String, in engine: PageEngine) async throws -> [String: String] {
          try await ctx.waitUntil("\(n) loaded in \(engine)", timeout: 20) {
            guard let now = app.runtime.browser(for: tab) else { return false }
            return now.pageEngine == engine && now.state.url?.query?.contains("n=\(n)") == true && !now.state.isDiscarded
              && !now.state.isLoading
          }
          let page = try ctx.unwrap(app.runtime.browser(for: tab), "the page")
          let body = try await Self.js(page, "document.body.innerText") as? String ?? ""
          return (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: String] ?? [:]
        }
        _ = try await carried("frozen-b", in: .chromium)
        let c = try ctx.unwrap(app.runtime.browser(for: tab), "the Chromium page")
        try await ctx.waitUntil("the WebKit page frozen in place", timeout: 10) { k.state.isDiscarded }
        // A sign-in in the Chromium page, then the site's Engine back to WebKit and Back.
        _ = try await Self.js(c, "document.cookie = 'dewfrozen=c-\(value); max-age=600; path=/'; 1")
        let routing = try ctx.unwrap(app.runtime.engine.routing, "routing")
        try await ctx.waitUntil("Chromium's store has the Chromium page's cookie", timeout: 10) {
          (await routing.allCookies(profile: .shared, in: .chromium) ?? []).contains { $0.name == "dewfrozen" && $0.value == "c-\(value)" }
        }
        row.engine = .webkit
        try await ctx.waitUntil("Back is there", timeout: 10) { app.runtime.canGoBack(tab) }
        app.runtime.goBack(tab)
        let atBack = try await carried("frozen-a", in: .webkit)
        ctx.expect(app.runtime.browser(for: tab) === k, "Back: the WebKit page the switch left")
        ctx.expectEqual(atBack["dewfrozen"], "c-\(value)", "the Chromium page's sign-in came with the WebKit page's request")
        // A change in the WebKit page, then the site's Engine to Chromium again and Forward.
        _ = try await Self.js(k, "document.cookie = 'dewfrozen=w-\(value); max-age=600; path=/'; 1")
        try await ctx.waitUntil("WebKit's store has the WebKit page's cookie", timeout: 10) {
          (await routing.allCookies(profile: .shared, in: .webkit) ?? []).contains { $0.name == "dewfrozen" && $0.value == "w-\(value)" }
        }
        row.engine = .chromium
        try await ctx.waitUntil("the Chromium page frozen in place", timeout: 10) { c.state.isDiscarded }
        try await ctx.waitUntil("Forward is there", timeout: 10) { tab.liveState.canGoForward }
        app.runtime.goForward(tab)
        let atForward = try await carried("frozen-b", in: .chromium)
        ctx.expect(app.runtime.browser(for: tab) === c, "Forward: the Chromium page Back left")
        ctx.expectEqual(atForward["dewfrozen"], "w-\(value)", "the WebKit page's change came with the Chromium page's request")
        // The Chromium page moves on by itself (a script, no click), and the next page too: Chromium skips both entries, so
        // with nothing else behind it in Chromium, Back goes to the WebKit page.
        let moves = try ctx.fixture("/back/moves", ["to": "/cookie/get?n=frozen-c"])
        _ = try await Self.js(c, "(setTimeout(() => { location.href = \(Self.quoted(moves.absoluteString)) }, 0), 1)")
        _ = try await carried("frozen-c", in: .chromium)
        ctx.expect(app.runtime.browser(for: tab) === c, "the same Chromium page")
        try await ctx.waitUntil("Back is there", timeout: 10) { app.runtime.canGoBack(tab) }
        row.engine = .webkit
        app.runtime.goBack(tab)
        _ = try await carried("frozen-a", in: .webkit)
        ctx.expect(app.runtime.browser(for: tab) === k, "Back past pages that moved on by themselves: the WebKit page the switch left")

        // A page opened from this one, with a Chromium history of its own: A (a listed page, held in Chromium by the
        // site's Engine), then B (unlisted), Dew's own load, so Chromium keeps A. The site's Engine let go of (WebKit, which here leaves it
        // to the list), Back to A is Dew's switch to WebKit, in the same page: Chromium's position doesn't move (Dew took the
        // navigation), and that's no reason to close the page for its opener.
        row.engine = .chromium
        let fixtures = try ctx.unwrap(ctx.fixtures, "fixtures")
        let a = fixtures.url("/cookie/get", ["n": "child-a"], alt: true)
        let child = try ctx.unwrap(app.actions.createTab(in: tab.workspace, url: a, switchToTab: true, parent: tab), "a page opened from it")
        child.liveState.opener = tab  // as a link opened in a new page sets it (`TabRuntime`)
        let childA = try await Self.navigate(ctx, app, child, to: a, in: .chromium, alreadyGoing: true)
        childA.load(fixtures.url("/nav/b.html"))
        _ = try await Self.navigate(ctx, app, child, to: fixtures.url("/nav/b.html"), in: .chromium, alreadyGoing: true)
        try await ctx.waitUntil("Back is there", timeout: 10) { app.runtime.canGoBack(child) }
        row.engine = .webkit
        app.runtime.goBack(child)
        defer {
          let now = app.runtime.browser(for: child)
          ctx.log("after Back: page \(app.library.tab(withID: child.id) == nil ? "closed" : child.liveState.pendingDeletion ? "closing" : "open"), "
                  + "\(now.map { "\($0.pageEngine) \($0.state.url?.path ?? "-")" } ?? "no browser"), in front \(app.mainPaneTab?.id == child.id ? "it" : "another")")
        }
        _ = try await Self.navigate(ctx, app, child, to: a, in: .webkit, alreadyGoing: true)
        ctx.expect(app.library.tab(withID: child.id) != nil && !child.liveState.pendingDeletion,
                   "Back to a page whose site goes to WebKit: A in WebKit, in the same page, not closed for its opener")
      }

      s.test("a private page's WebKit store is its own and non-persistent; a shared page's is the fixed persistent one", timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let (_, shared) = try await Self.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "shared"])
        let sharedStore = try ctx.unwrap((shared as? WebKitBrowserHandle)?.webView.configuration.websiteDataStore, "shared store")
        ctx.expect(sharedStore.isPersistent, "persistent")
        let webKitEngine = try ctx.unwrap(app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
        switch webKitEngine.storePlace(for: .shared) {
        case .identifier(let id): ctx.expectEqual(sharedStore.identifier, id, "the shared profile's fixed id (this data folder's)")
        case .folder: ctx.expectEqual(sharedStore.identifier, nil, "a store made from the app group's folder has no identifier")
        case nil: ctx.expect(false, "the shared profile has a store")
        }
        let ws = app.actions.createWorkspace(title: "E2E private WebKit", icon: Workspace.incognitoIcon, isPrivate: true, closesWhenEmpty: false, goTo: false)
        ctx.onLateCleanup { app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false) }
        let url = try ctx.fixture("/drm/plain.html", ["n": "private"])
        let tab = try ctx.unwrap(app.actions.createTab(in: ws, url: url, switchToTab: false), "private page")
        let b = try ctx.unwrap(app.runtime.ensureBrowser(for: tab), "private browser")
        ctx.expectEqual(b.pageEngine, .webkit, "b.pageEngine")
        ctx.expect(b.profile.isIncognito, "the private page's context")
        let store = try ctx.unwrap((b as? WebKitBrowserHandle)?.webView.configuration.websiteDataStore, "private store")
        ctx.expect(!store.isPersistent, "non-persistent")
        ctx.expect(store !== sharedStore, "not the shared store")
        app.runtime.unload(tab)
      }

      s.test("website data: a WebKit storage-only site is listed and can be cleared without touching other profiles", timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let (_, page) = try await Self.open(ctx, app, d, w, "/drm/plain.html")
        let engine = try ctx.unwrap(app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "WebKit engine")
        let other = ProfileKind.isolated(id: "website-clear-\(UUID())")
        ctx.onLateCleanup { await engine.deleteProfileData(other) }
        let host = try ctx.unwrap(page.state.url?.host, "fixture host")
        let cookie = CookieRecord(domain: host, name: "dew-clear-fixture", path: "/", value: "1",
                                  expiresDate: Date().addingTimeInterval(600))
        for profile in [ProfileKind.shared, other] {
          let imported = await engine.importCookies([cookie], profile: profile)
          ctx.expectEqual(imported, 1, "a synthetic WebKit cookie was stored")
        }
        _ = try await Self.js(page, "localStorage.setItem('dew-clear-fixture', 'keep'); true")
        let cookiesCleared = await app.engine.clearCookies(profile: .shared)
        ctx.expect(cookiesCleared, "cookie-only clear completed in both engines")
        let empty = await engine.allCookies(profile: .shared)
        let otherBefore = await engine.allCookies(profile: other)
        ctx.expect(empty.isEmpty, "WebKit's selected cookie jar is empty")
        ctx.expectEqual(otherBefore.count, 1, "the other profile kept its cookie")
        let kept = try await Self.js(page, "localStorage.getItem('dew-clear-fixture')") as? String
        ctx.expectEqual(kept, "keep", "cookie-only clearing preserves WebKit local storage")
        let inventory = await app.websiteDataInventory(profileID: nil)
        let row = try ctx.unwrap(inventory.records.first { $0.domain == host }, "the WebKit storage-only site is listed")
        ctx.expect(row.kinds.contains("Local Storage") && !row.kinds.contains("Cookies"), "the row shows storage despite zero cookies")
        let result = await app.clearWebsiteData(domains: [row.domain], profileID: nil)
        ctx.expect(result.cookiesCleared, "selected clearing completed the cookie portion in both engines")
        let erased = try await Self.js(page, "localStorage.getItem('dew-clear-fixture')") as? String
        ctx.expect(erased == nil, "selected clearing removes WebKit local storage")
        let otherAfter = await engine.allCookies(profile: other)
        ctx.expectEqual(otherAfter.count, 1, "selected clearing preserves the other profile")
        _ = try await Self.js(page, "localStorage.setItem('dew-clear-fixture', 'keep')")
        let fullClear = await app.clearWebsiteData(domains: nil, profileID: nil)
        ctx.expect(fullClear.cookiesCleared, "full clearing completes the cookie portion in both engines")
        let erasedByFullClear = try await Self.js(page, "localStorage.getItem('dew-clear-fixture')") as? String
        ctx.expect(erasedByFullClear == nil, "full clearing removes WebKit local storage")
      }

      s.test("downloads: a WebKit page's attachment (one WebKit could show too), a file it can't show, <a download>, blob: and data: exports and a ⌥-click save through Dew's downloads, named and quarantined as Chromium's; the page stays; progress and cancel; Ask me first asks; a second unclicked one asks (Not now, Always allow for the site, dew dialog deny); the Dock bounces once for each in the list",
             // Foreground: a person's clicks on the page (the limit counts them, ⌥-click) reach a WebKit page only in front.
             timeout: 180, requires: web.union([.foreground])) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let folder = try Self.downloadsFolder(ctx, app)
        let (tab, b) = try await Self.open(ctx, app, d, w, "/downloads/")
        ctx.expectEqual(b.pageEngine, .webkit, "the downloads page is in WebKit")
        try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
        let page = try ctx.unwrap(b.state.url, "the page's address")
        let rows: [(selector: String, name: String, label: String)] = [
          ("#attachment", "e2e-attachment.txt", "an attachment WebKit could show"), ("#pdf", "e2e-document.pdf", "a PDF attachment"),
          ("#raw", "raw.bin", "a type WebKit can't show, no Content-Disposition"), ("#attr", "e2e-renamed.txt", "<a download>"),
          ("#blob", "e2e-blob.txt", "a blob: export"), ("#data", "e2e-data.txt", "a data: export"),
          ("#attachment", "e2e-attachment (1).txt", "the same name again"),
        ]
        // The Dock's Downloads stack bounces for each complete one (`WebKitDownload.finishedNotice`), as for Chromium's.
        let notices = FinishedNotices()
        DistributedNotificationCenter.default().addObserver(notices, selector: #selector(FinishedNotices.heard(_:)), name: WebKitDownload.finishedNotice,
                                                            object: nil, suspensionBehavior: .deliverImmediately)
        defer { DistributedNotificationCenter.default().removeObserver(notices) }
        // Real clicks: a page's download nobody clicked for counts against Chrome's limit (the steps further down).
        try await ctx.waitUntil("the WebKit page shows", timeout: 15) { !b.state.awaitsFirstDraw && app.runtime.shownView(for: tab) === b.view }
        for row in rows {
          try await ctx.step(row.label) {
            let original = row.name.replacingOccurrences(of: " (1)", with: "")
            let point = try await Self.linkPoint(ctx, b, String(row.selector.dropFirst()))
            let entry = try await Self.download(ctx, app, original) { await E2EInput.click(at: point, in: w) }
            try Self.expectSaved(ctx, entry, as: row.name, in: folder, from: b, page: page)
            await notices.expectOne(ctx, for: folder.appendingPathComponent(row.name))
            if row.name == "e2e-attachment.txt" {
              ctx.expectEqual((try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(row.name).path)[.size] as? Int) ?? -1,
                              4096, "its size")
            }
          }
        }
        try await ctx.step("a ⌥-click on a link saves it") {
          // A real click (a script's carries no modifier or button into WebKit's navigation action).
          let point = try await Self.linkPoint(ctx, b, "plain")
          let entry = try await Self.download(ctx, app, "plain.txt") { await E2EInput.click(at: point, in: w, modifiers: .option) }
          try Self.expectSaved(ctx, entry, as: "plain.txt", in: folder, from: b, page: page)
        }
        // The downloads list and the last one's toast, as a person sees them.
        let commands = try ctx.unwrap(app.commandSystem, "commands")
        commands.env.run(.toggleDownloadsManager)
        ctx.onCleanup { if app.rightPanel.sideViewType == .downloadManager { commands.env.run(.toggleDownloadsManager) } }
        try await ctx.waitUntil("the downloads list shows", timeout: 5) { app.rightPanel.sideViewType == .downloadManager }
        try await UISuites().windowAtRest(ctx, "the downloads list settled", in: w)
        _ = ctx.capture(w, "webkit-downloads-list")

        try await ctx.step("a slow one shows its progress; canceled, its part goes") {
          let before = Set(app.downloads.entries.map(\.id))
          await E2EInput.click(at: try await Self.linkPoint(ctx, b, "slow"), in: w)
          var entry: DownloadEntry?
          try await ctx.waitUntil("e2e-large.bin under way", timeout: 15) {
            entry = app.downloads.entries.first { !before.contains($0.id) && $0.source.originalName == "e2e-large.bin" }
            return (entry?.received ?? 0) > 2_000_000
          }
          let running = try ctx.unwrap(entry, "the slow download")
          ctx.expectEqual(running.total, 20_971_520, "its size from Content-Length")
          // Written under its name from the start, as Dew's Chromium downloads are (no "name.crdownload").
          let file = folder.appendingPathComponent("e2e-large.bin")
          ctx.expect(FileManager.default.fileExists(atPath: file.path), "written under its name while under way")
          ctx.expect(!FileManager.default.fileExists(atPath: file.path + DownloadNaming.partialSuffix), "no part")
          await ctx.sleep(0.5)  // capture timing: its row's progress, still moving
          _ = ctx.capture(w, "webkit-downloads-progress")
          running.item?.cancel()
          try await ctx.waitUntil("canceled", timeout: 5) { running.state == .cancelled }
          _ = await ctx.poll(timeout: 1) { notices.count(file) > 0 }
          ctx.expect(!FileManager.default.fileExists(atPath: file.path), "what it wrote is removed: nothing saved")
          ctx.expectEqual(notices.count(file), 0, "no Dock bounce for a canceled one")
        }

        // Ask me first (no folder set): the folder question, as for Chromium's; none chosen, nothing saved anywhere.
        try await ctx.step("Ask me first: asked; canceled, nothing saves") {
          await E2EInput.click(at: Self.emptyPoint(in: b.view), in: w)   // a person's click: the download isn't one nobody clicked for
          app.preferences.downloadsFolder = nil
          ctx.onCleanup { for panel in NSApp.windows.compactMap({ $0 as? NSOpenPanel }) where panel.isVisible { panel.cancel(nil) } }
          let name = "webkit-ask-\(UUID().uuidString.prefix(8).lowercased()).txt"
          let before = Set(app.downloads.entries.map(\.id))
          let href = try ctx.fixture("/download/attachment", ["name": name, "size": "64"]).absoluteString
          _ = try await ctx.js(b, "(() => { const a = document.createElement('a'); a.href = \(Self.quoted(href)); document.body.appendChild(a); a.click(); a.remove(); return true })()")
          @MainActor func question() -> NSOpenPanel? {
            NSApp.windows.lazy.compactMap { $0 as? NSOpenPanel }.first { $0.isVisible && $0.message == "Choose download folder" }
          }
          try await ctx.waitUntil("the folder question", timeout: 10) { question() != nil }
          question()?.cancel(nil)
          _ = await ctx.poll(timeout: 1) { !app.downloads.entries.allSatisfy { before.contains($0.id) } }
          ctx.expect(app.downloads.entries.allSatisfy { before.contains($0.id) }, "nothing in the downloads list")
          let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
          for dir in [folder, downloads] {
            for file in [name, name + DownloadNaming.partialSuffix] {
              ctx.expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(file).path), "no \(file) in \(dir.lastPathComponent)")
            }
          }
          ctx.expectEqual(b.state.url, page, "the page stayed")
        }

        try await ctx.step("`dew dialog deny`'s answer (no button on the card sends it): the page's next ones nobody clicked for are turned down, clicks or not, without asking again") {
          app.preferences.downloadsFolder = folder
          let (other, o) = try await Self.openDownloadsPage(ctx, app, d, w, "deny")
          _ = try await Self.download(ctx, app, "deny-1.txt") { try await Self.startUnclicked(ctx, o, "deny-1.txt") }
          let before = Set(app.downloads.entries.map(\.id))
          try await Self.startUnclicked(ctx, o, "deny-2.txt")
          try await ctx.waitUntil("the question", timeout: 10) { Self.downloadQuestions(app, other).count == 1 }
          _ = try Self.answerDownloadQuestion(ctx, app, other, decision: .deny, remember: false)
          // A click doesn't undo the answer: the page records it, so the check below never passes on a click that didn't land.
          try await Self.clickSeen(ctx, o, w, "a click on the page") { Self.emptyPoint(in: o.view) }
          try await Self.startUnclicked(ctx, o, "deny-3.txt")
          _ = await ctx.poll(timeout: 2) {
            !Self.downloadQuestions(app, other).isEmpty || !app.downloads.entries.allSatisfy { before.contains($0.id) }
          }
          ctx.expect(Self.downloadQuestions(app, other).isEmpty, "not asked again")
          ctx.expect(app.downloads.entries.allSatisfy { before.contains($0.id) }, "nothing more in the list")
          for name in ["deny-2.txt", "deny-3.txt"] {
            for file in [name, name + DownloadNaming.partialSuffix] {
              ctx.expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path), "no \(file)")
            }
          }
        }

        try await ctx.step("a second download nobody clicked for asks Download multiple files: Not now asks again next time; Always allow lets the page's next ones go") {
          let (allowTab, a) = try await Self.openDownloadsPage(ctx, app, d, w, "allow")
          let page = try ctx.unwrap(a.state.url, "the page's address")
          // A person's click on the page, which the page records: one more may go.
          try await Self.clickSeen(ctx, a, w, "a click on the page") { Self.emptyPoint(in: a.view) }
          try Self.expectSaved(ctx, try await Self.download(ctx, app, "auto-1.txt") { try await Self.startUnclicked(ctx, a, "auto-1.txt") },
                               as: "auto-1.txt", in: folder, from: a, page: page)
          let before = Set(app.downloads.entries.map(\.id))
          try await Self.startUnclicked(ctx, a, "auto-2.txt")
          try await ctx.waitUntil("the question", timeout: 10) { Self.downloadQuestions(app, allowTab).count == 1 }
          ctx.expect(app.downloads.entries.allSatisfy { before.contains($0.id) }, "nothing saved while it asks")
          let (kinds, notNow) = try Self.answerDownloadQuestion(ctx, app, allowTab, allow: false)
          ctx.expectEqual(kinds, [.multipleDownloads], "Download multiple files")
          ctx.expectEqual(notNow, "Not now", "the card's refusal")
          _ = await ctx.poll(timeout: 1) { !app.downloads.entries.allSatisfy { before.contains($0.id) } }
          ctx.expect(app.downloads.entries.allSatisfy { before.contains($0.id) }, "Not now: auto-2.txt not saved")
          try await Self.startUnclicked(ctx, a, "auto-3.txt")
          try await ctx.waitUntil("asked again", timeout: 10) { Self.downloadQuestions(app, allowTab).count == 1 }
          let (_, always) = try Self.answerDownloadQuestion(ctx, app, allowTab, allow: true)
          ctx.expectEqual(always, "Always allow", "the card's allow")
          try await ctx.waitUntil("auto-3.txt saved", timeout: 15) {
            app.downloads.entries.contains { !before.contains($0.id) && $0.source.originalName == "auto-3.txt" && $0.state == .completed }
          }
          ctx.expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("auto-3.txt").path), "auto-3.txt is there")
          _ = try await Self.download(ctx, app, "auto-4.txt") { try await Self.startUnclicked(ctx, a, "auto-4.txt") }
          ctx.expect(Self.downloadQuestions(app, allowTab).isEmpty, "allowed: not asked again")
        }

        try await ctx.step("Always allow holds for the site: another of its pages isn't asked") {
          let (keptTab, k) = try await Self.openDownloadsPage(ctx, app, d, w, "kept")
          _ = try await Self.download(ctx, app, "kept-1.txt") { try await Self.startUnclicked(ctx, k, "kept-1.txt") }
          _ = try await Self.download(ctx, app, "kept-2.txt") { try await Self.startUnclicked(ctx, k, "kept-2.txt") }
          ctx.expect(Self.downloadQuestions(app, keptTab).isEmpty, "not asked")
        }
      }

      s.test("downloads: a WebKit page that moved its address in-page (pushState; replaceState while another page loads) names the moved address as the download's page",
             timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let folder = try Self.downloadsFolder(ctx, app)
        let (_, b) = try await Self.openDownloadsPage(ctx, app, d, w, "origin")
        // A single-page app's address change: the page's document address follows it (WebKit's committed address).
        _ = try await ctx.js(b, "(history.pushState({}, '', '/downloads/?n=origin-moved'), true)")
        try await ctx.waitUntil("the page moved", timeout: 5) { b.state.url?.query == "n=origin-moved" }
        let moved = try ctx.unwrap(b.state.url, "the moved address")
        let entry = try await Self.download(ctx, app, "origin.txt") { try await Self.startUnclicked(ctx, b, "origin.txt") }
        try Self.expectSaved(ctx, entry, as: "origin.txt", in: folder, from: b, page: moved)

        // An in-page change while a load to another page is under way (WebKit's `url` already names that page): the
        // download is still the shown page's, at its moved address.
        let (_, g) = try await Self.openDownloadsPage(ctx, app, d, w, "origin-gap")
        _ = try await ctx.js(g, "(setTimeout(() => { location.href = '/slow?ms=5000' }, 0), true)")
        try await ctx.waitUntil("the slow load under way", timeout: 5) { g.state.isLoading }
        _ = try await Self.download(ctx, app, "origin-gap.txt") {
          _ = try await ctx.js(g, """
            (() => { history.replaceState({}, '', '/downloads/?n=origin-gap-moved');
                     const a = document.createElement('a'); a.href = 'data:text/plain,saved%20mid-load'; a.download = 'origin-gap.txt';
                     document.body.appendChild(a); a.click(); a.remove(); return true })()
            """)
        }
        let from = Self.whereFrom(folder.appendingPathComponent("origin-gap.txt"))
        ctx.expect(from.contains { $0.hasSuffix("/downloads/?n=origin-gap-moved") } && !from.contains { $0.contains("/slow") },
                   "Where from: the shown page's moved address, not the page being loaded", "\(from)")
      }

      s.test("downloads: Finder's progress bar on a file being downloaded from a Chromium and a WebKit page: shown while it downloads, taken down when it's done; Finder's ✕ cancels it",
             timeout: 180, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let folder = try Self.downloadsFolder(ctx, app)
        let bars = FinderBars()
        let token = Progress.addSubscriber(forFileURL: folder) { progress in
          let file = (progress.userInfo[.fileURLKey] as? URL)?.lastPathComponent ?? ""
          bars.published(file, progress)
          return { bars.unpublished(file) }
        }
        defer { Progress.removeSubscriber(token) }
        // Control: one this process publishes is heard (the subscriber works here).
        let control = Progress(totalUnitCount: 10)
        control.kind = .file
        control.fileOperationKind = .downloading
        control.fileURL = folder.appendingPathComponent("control.bin")
        FileManager.default.createFile(atPath: folder.appendingPathComponent("control.bin").path, contents: Data([1]))
        control.publish()
        try await ctx.waitUntil("the control is heard", timeout: 5) { bars.events("control.bin") == ["published"] }
        control.unpublish()
        try await ctx.waitUntil("the control goes", timeout: 5) { bars.events("control.bin") == ["published", "unpublished"] }

        @MainActor func start(_ label: String, alt: Bool, name: String, size: Int, rate: Int) async throws -> DownloadEntry {
          let (_, b) = try await Self.open(ctx, app, d, w, "/downloads/", query: ["n": label], alt: alt)
          ctx.expectEqual(b.pageEngine, alt ? .chromium : .webkit, "\(label): its engine")
          try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
          let before = Set(app.downloads.entries.map(\.id))
          _ = try await ctx.js(b, "(() => { const a = document.createElement('a'); a.href = '/download/slow?size=\(size)&rate=\(rate)&name=\(name)'; document.body.appendChild(a); a.click(); a.remove(); return true })()")
          var entry: DownloadEntry?
          try await ctx.waitUntil("\(name) started", timeout: 15) {
            entry = app.downloads.entries.first { !before.contains($0.id) && $0.source.originalName == name }
            return entry != nil
          }
          return try ctx.unwrap(entry, name)
        }
        // The bar is on the file being written, under its final name for both engines (neither writes a part).
        for (engine, alt) in [("chromium", true), ("webkit", false)] {
          try await ctx.step("\(engine): shown while it downloads, taken down when it's done") {
            let name = "fp-\(engine).bin", file = name
            let entry = try await start("fp-\(engine)", alt: alt, name: name, size: 3_145_728, rate: 1_048_576)
            try await ctx.waitUntil("the bar on \(file)", timeout: 10) { bars.events(file).first == "published" }
            try await ctx.waitUntil("\(name) saved", timeout: 30) { entry.state == .completed }
            try await ctx.waitUntil("the bar taken down", timeout: 5) { bars.events(file) == ["published", "unpublished"] }
            ctx.expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path), "\(name) is there")
          }
          try await ctx.step("\(engine): Finder's ✕ cancels the download and takes the bar down") {
            let name = "fpx-\(engine).bin", file = name
            let entry = try await start("fpx-\(engine)", alt: alt, name: name, size: 20_971_520, rate: 2_097_152)
            try await ctx.waitUntil("the bar on \(file)", timeout: 10) { bars.events(file).first == "published" }
            let bar = try ctx.unwrap(bars.progress(file), "the bar Finder sees")
            ctx.expect(bar.isCancellable && !bar.isPausable, "cancellable, not pausable")
            bar.cancel()
            try await ctx.waitUntil("\(name) canceled", timeout: 10) { entry.state == .cancelled }
            try await ctx.waitUntil("the bar taken down", timeout: 5) { bars.events(file) == ["published", "unpublished"] }
            if !alt { ctx.expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path), "what it wrote is removed") }
          }
        }
      }

      s.test("downloads: a second download of a name already in the folder shows the name it's saved under (\"name (1).ext\") in its toast and the downloads list, from a Chromium and a WebKit page",
             timeout: 120, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let folder = try Self.downloadsFolder(ctx, app)
        let commands = try ctx.unwrap(app.commandSystem, "commands")
        ctx.onCleanup { if app.rightPanel.sideViewType == .downloadManager { commands.env.run(.toggleDownloadsManager) } }
        for (engine, alt) in [("chromium", true), ("webkit", false)] {
          let name = "dup-\(engine).txt"
          for n in 0..<2 {
            try await ctx.step("\(engine): download \(n + 1) of \(name)") {
              // A page each: its first download needs no click (Chromium's and Dew's limit on a page's own downloads).
              let (_, b) = try await Self.open(ctx, app, d, w, "/downloads/", query: ["n": "dup-\(engine)-\(n)"], alt: alt)
              ctx.expectEqual(b.pageEngine, alt ? .chromium : .webkit, "its engine")
              try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
              let entry = try await Self.download(ctx, app, name) { try await Self.startUnclicked(ctx, b, name) }
              let saved = n == 0 ? name : "dup-\(engine) (1).txt"
              ctx.expectEqual(entry.destination?.lastPathComponent, saved, "saved as")
              ctx.expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(saved).path), "\(saved) is there")
              ctx.expectEqual(entry.filename, saved, "the downloads list's row shows the name it's saved under")
              let done = app.toasts.toasts.first { $0.id == "download.\(entry.id).done" }
              ctx.expectEqual(done?.text, saved, "Download complete! shows the name it's saved under")
              if n == 1 {
                // The list and the toast as a person sees them (a page's new workspace closes the list: shown again).
                if app.rightPanel.sideViewType != .downloadManager { commands.env.run(.toggleDownloadsManager) }
                try await ctx.waitUntil("the downloads list shows", timeout: 5) { app.rightPanel.sideViewType == .downloadManager }
                try await UISuites().windowAtRest(ctx, "the downloads list settled", in: w)
                _ = ctx.capture(w, "download-name-\(engine)-second")
              }
            }
          }
        }
      }

      s.test("downloads: the WebKit page's context menu Download Linked File saves through Dew's downloads", timeout: 90,
             requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let folder = try Self.downloadsFolder(ctx, app)
        let (tab, b) = try await Self.open(ctx, app, d, w, "/downloads/")
        ctx.expectEqual(b.pageEngine, .webkit, "the downloads page is in WebKit")
        try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
        try await ctx.waitUntil("the WebKit page shows", timeout: 15) { !b.state.awaitsFirstDraw && app.runtime.shownView(for: tab) === b.view }
        let page = try ctx.unwrap(b.state.url, "the page's address")
        try await UISuites().windowAtRest(ctx, "the WebKit page settled", in: w)
        let point = try await Self.linkPoint(ctx, b, "plain")
        var picked: [String] = []
        let entry = try await Self.download(ctx, app, "plain.txt") {
          picked = await Self.pickInContextMenu(ctx, identifier: "WKMenuItemIdentifierDownloadLinkedFile") {
            await E2EInput.click(at: point, in: w, button: .right)
          }
          ctx.log("the link's menu: \(picked)")
        }
        try Self.expectSaved(ctx, entry, as: "plain.txt", in: folder, from: b, page: page)
      }

      s.test("FairPlay: the lab fixture plays with keys in a routed WebKit page (physical Mac)", timeout: 120, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let (tab, b) = try await Self.open(ctx, app, d, w, "/drm/fairplay.html")
        ctx.expectEqual(b.pageEngine, .webkit, "b.pageEngine")
        var last: [String: Any] = [:]
        let played = await ctx.poll(timeout: 60, interval: 0.5) {
          last = ((try? await Self.js(b, "({stage: window.__fp && __fp.stage, spc: window.__fp && __fp.spc, ckc: window.__fp && __fp.ckc, t: document.getElementById('v').currentTime, keys: !!document.getElementById('v').mediaKeys})")) as? [String: Any]) ?? last
          return (last["stage"] as? String) == "licensed" && ((last["t"] as? Double) ?? 0) > 5
        }
        ctx.log("FairPlay fixture: \(last)")
        if !played, (last["spc"] as? Int ?? 0) == 0 { try ctx.skip("no FairPlay license request on this Mac (a virtual Mac makes none): \(last)") }
        ctx.expect(played, "licensed and advanced past 5 s with keys", "\(last)")
        ctx.expectEqual(app.runtime.browser(for: tab)?.pageEngine, .webkit, "it stayed in WebKit")
        ctx.expect(tab.liveState.protectedVideoBar == nil, "no bar")
        ctx.expect(await b.captureSnapshot() == nil, "no snapshot while protected video shows")
        await Self.captureBoth(ctx, app, w, "fairplay-playing")
      }

      s.test("FairPlay: a refused license stalls: the page goes to Chromium by itself and nothing is saved (physical Mac)", timeout: 150,
             requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        // What routing judged and when: the switch must come from the stall (15 s of playing time with no key), not from
        // WebKit's own element error (~20 s after the media load).
        var judged: [(at: Date, line: String)] = []
        let routing = app.runtime.webKitRouting, appLog = routing.log
        routing.log = { line in
          if line.contains("protected playback failed in webkit") { judged.append((Date(), line)) }
          appLog?(line)
        }
        ctx.onCleanup { routing.log = appLog }
        // Before the page is made: its key wait starts after this, so 15 s from here is a lower bound for the stall.
        let opened = Date()
        let (tab, b) = try await Self.open(ctx, app, d, w, "/drm/fairplay.html", query: ["lic": "deny"])
        let site = try ctx.unwrap(b.state.url.flatMap { SiteMatching.host(of: $0) }.map(SiteMatching.site(of:)), "site")
        ctx.onCleanup { app.runtime.webKitRouting.failures.forget(site: site, profile: .shared) }
        ctx.expectEqual(b.pageEngine, .webkit, "b.pageEngine")
        var last: [String: Any] = [:]
        let refused = await ctx.poll(timeout: 40, interval: 0.5) {
          last = ((try? await Self.js(b, "({stage: window.__fp && __fp.stage, spc: window.__fp && __fp.spc, ckc: window.__fp && __fp.ckc})")) as? [String: Any]) ?? last
          return (last["ckc"] as? Int) == 403 || app.runtime.browser(for: tab)?.pageEngine == .chromium
        }
        ctx.log("FairPlay deny fixture: \(last)")
        if !refused, (last["spc"] as? Int ?? 0) == 0 { try ctx.skip("no FairPlay license request on this Mac: \(last)") }
        let started = Date()
        // The fixture refuses the license and never calls `update`: no error, only no key (a stall).
        try await ctx.waitUntil("the stall (a key wait, no playback for 15 s) sent the page to Chromium by itself", timeout: 60) {
          app.runtime.browser(for: tab)?.pageEngine == .chromium
        }
        ctx.metric("webkit_routing.refused_licence_to_chromium_s", Date().timeIntervalSince(started), unit: "s")
        let first = try ctx.unwrap(judged.first, "the failure routing judged")
        let after = first.at.timeIntervalSince(opened)
        ctx.metric("webkit_routing.refused_licence_stall_after_open_s", after, unit: "s")
        ctx.log("first failure judged \(String(format: "%.2f", after)) s after the page was made: \(first.line) (\(judged.count) judged)")
        ctx.expect(first.line.contains("(stall)"), "a stall, not an explicit media error", first.line)
        ctx.expect(after >= 15, "only after the whole 15 s of playing time with no key", String(format: "%.2f s", after))
        ctx.expect(app.runtime.browser(for: tab) !== b, "another page")
        ctx.expect(!app.runtime.webKitRouting.failures.failed(site: site, profile: .shared), "a stall isn't saved")
      }

      s.test("FairPlay: a paused preload's key wait doesn't count: pressed play 10 s into it, no stall before 14 s of play (physical Mac)",
             timeout: 150, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        // What routing judged, and when: WebKit itself fails a keyless element ~20 s after the page opened (an error, saved),
        // so the switch alone can't tell; the stall's own report can.
        var failures: [(at: Date, line: String)] = []
        let routing = app.runtime.webKitRouting, appLog = routing.log
        routing.log = { line in
          if line.contains("protected playback failed in webkit") { failures.append((Date(), line)) }
          appLog?(line)
        }
        ctx.onCleanup { routing.log = appLog }
        let (tab, b) = try await Self.open(ctx, app, d, w, "/drm/fairplay.html", query: ["lic": "deny", "paused": "1"])
        let site = try ctx.unwrap(b.state.url.flatMap { SiteMatching.host(of: $0) }.map(SiteMatching.site(of:)), "site")
        ctx.onCleanup { app.runtime.webKitRouting.failures.forget(site: site, profile: .shared) }
        ctx.expectEqual(b.pageEngine, .webkit, "b.pageEngine")
        let state = "({stage: window.__fp && __fp.stage, spc: window.__fp && __fp.spc, ckc: window.__fp && __fp.ckc, encrypted: !!(window.__fp && __fp.initDataType), paused: document.getElementById('v').paused})"
        var last: [String: Any] = [:]
        // The preload's FairPlay proof (`encrypted`: the key wait starts), else 20 s paused with none.
        let proven = await ctx.poll(timeout: 20, interval: 0.5) {
          last = ((try? await Self.js(b, state)) as? [String: Any]) ?? last
          return last["encrypted"] as? Bool == true
        }
        ctx.log("paused preload: \(last) (FairPlay proof while paused: \(proven))")
        // 10 s into the key wait, still paused: pressed play now, a clock counting the pause would run out ~5 s later.
        if proven {
          _ = await ctx.poll(timeout: 10) { app.runtime.browser(for: tab)?.pageEngine != .webkit || !failures.isEmpty }
        }
        ctx.expectEqual(app.runtime.browser(for: tab)?.pageEngine, .webkit, "paused: the key wait doesn't count")
        ctx.expect(failures.isEmpty, "nothing judged while paused", "\(failures.map(\.line))")
        _ = try? await Self.js(b, "(document.getElementById('v').play().catch(() => {}), true)")
        let played = Date()
        let moved = await ctx.poll(timeout: 40, interval: 0.5) { app.runtime.browser(for: tab)?.pageEngine == .chromium }
        if !moved, (last["spc"] as? Int ?? 0) == 0 { try ctx.skip("no FairPlay license request on this Mac: \(last)") }
        ctx.expect(moved, "then it goes to Chromium by itself")
        ctx.metric("webkit_routing.paused_preload_play_to_chromium_s", Date().timeIntervalSince(played), unit: "s")
        let first = try ctx.unwrap(failures.first, "the failure routing judged")
        let after = first.at.timeIntervalSince(played)
        ctx.log("first failure \(String(format: "%.2f", after)) s after play: \(first.line)")
        ctx.expect(!first.line.contains("(stall)") || after >= 14, "no stall before 14 s of play (the whole wait starts at play)",
                   "\(first.line) at \(after) s")
      }

      // Picture in Picture shows a window on every desktop: only with the app in front.
      s.test("Picture in Picture on a WebKit page: Dew's shortcut in and out; the page's own shows in Dew; the card's ✕ closes it", timeout: 90,
             requires: web.union([.foreground])) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let (tab, b) = try await Self.open(ctx, app, d, w, "/media/fullscreen.html", query: ["src": "mp4"])
        ctx.expectEqual(b.pageEngine, .webkit, "listed: WebKit")
        ctx.onCleanup { if tab.liveState.isInPictureInPicture { b.exitPictureInPicture() } }
        try await ctx.waitUntil("the video plays", timeout: 10) { tab.liveState.hasVideo }
        app.commandSystem?.env.run(.togglePipInMainPage, keyboardShortcut: true)
        try await ctx.waitUntil("Dew's shortcut takes the video to Picture in Picture", timeout: 8) { tab.liveState.isInPictureInPicture }
        ctx.expectEqual(try await Self.js(b, "document.pictureInPictureElement ? document.pictureInPictureElement.id : null") as? String, "v",
                        "the page's video is in it")
        await ctx.sleep(1)  // capture timing: the system's Picture in Picture window comes in
        if let screen = w.screen { _ = ctx.captureScreen(screen, "webkit-pip") }
        app.commandSystem?.env.run(.togglePipInMainPage, keyboardShortcut: true)
        try await ctx.waitUntil("and back", timeout: 8) { !tab.liveState.isInPictureInPicture }
        // The page's own (its button would call this): Dew hears it from WebKit.
        _ = try await Self.js(b, "document.getElementById('v').requestPictureInPicture().then(() => true)")
        try await ctx.waitUntil("the page's own Picture in Picture shows in Dew", timeout: 8) { tab.liveState.isInPictureInPicture }
        // The player card's ✕: closes it, never opens one.
        b.exitPictureInPicture()
        try await ctx.waitUntil("✕ closes it", timeout: 8) { !tab.liveState.isInPictureInPicture }
        b.exitPictureInPicture()
        _ = await ctx.poll(timeout: 1) { tab.liveState.isInPictureInPicture }
        ctx.expect(!tab.liveState.isInPictureInPicture, "nothing opened it again")
        // A page that asks browsers not to offer it (`disablePictureInPicture`, as Netflix's player does): Dew's command
        // still takes the video: it is the person's own command.
        _ = try await Self.js(b, "(document.getElementById('v').disablePictureInPicture = true, true)")
        app.commandSystem?.env.run(.togglePipInMainPage, keyboardShortcut: true)
        try await ctx.waitUntil("a video the page marked disablePictureInPicture goes too", timeout: 8) { tab.liveState.isInPictureInPicture }
        app.commandSystem?.env.run(.togglePipInMainPage, keyboardShortcut: true)
        try await ctx.waitUntil("and back", timeout: 8) { !tab.liveState.isInPictureInPicture }
      }

      // Automatic Picture in Picture on a WebKit page: its window shows on every desktop, only with the app in front.
      s.test("auto picture in picture on a WebKit page: a video playing with sound floats when its page is left, marked disablePictureInPicture too, and comes back with it",
             timeout: 90, requires: web.union([.foreground])) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let pips = AutoPictureInPictureScene(ctx, app)
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        let tree = try await ctx.workspace(d, "WebKit auto PiP", tree: [("page", []), ("other", [])],
                                           urls: [f.url("/media/session.html", ["mode": "video", "src": "mp4"]), f.url("/tab", ["n": "other"])])
        let id = tree["page"], other = tree["other"]
        try await ctx.clickRow(d, w, id)
        let b = try await ctx.readyBrowser(d, w, id, fixtureReady: false, timeout: 30)
        let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
        ctx.expectEqual(b.pageEngine, .webkit, "listed: WebKit")
        ctx.onCleanup { if tab.liveState.isInPictureInPicture { b.exitPictureInPicture() } }
        // Marked as Netflix's player is: auto Picture in Picture takes it all the same, as Dew's own toggle does here.
        _ = try await Self.js(b, "(document.getElementById('a').disablePictureInPicture = true, document.getElementById('play').click(), true)")
        try await ctx.waitUntil("the page plays its video, with a media session", timeout: 10) {
          tab.liveState.mediaSession?.isPlaying == true && tab.liveState.hasVideo
        }
        await d.e2eSelectTab(id: other)
        try await ctx.waitUntil("the video floats by itself", timeout: 8) { tab.liveState.isInPictureInPicture }
        // WebKit's floating window is the system's (another process's): it is on screen, and only a capture of the whole
        // screen by the system shows it (`captureScreen` leaves other processes' windows out).
        @MainActor func systemPiPShown() -> Bool {
          let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
          return windows.contains { ($0[kCGWindowName as String] as? String) == "Picture in Picture" }
        }
        _ = await ctx.poll(timeout: 2) { systemPiPShown() }
        ctx.expect(systemPiPShown(), "the system's Picture in Picture window is on screen")
        pips.systemScreenshot("auto-pip-webkit")
        await d.e2eSelectTab(id: id)
        try await ctx.waitUntil("coming back closes it", timeout: 8) { !tab.liveState.isInPictureInPicture }
        _ = await ctx.poll(timeout: 0.5) { (try? await Self.js(b, "document.getElementById('a').paused")) as? Bool == true }
        ctx.expectEqual(try await Self.js(b, "document.getElementById('a').paused") as? Bool, false, "the video plays on in the page")

        // Out of sight: another app's window over the whole window, then back to Dew.
        let cover = try await CoverWindow(ctx, w.frame.insetBy(dx: -20, dy: -20))
        try await ctx.waitUntil("the hidden window's video floats", timeout: 6) { tab.liveState.isInPictureInPicture }
        await ctx.sleep(0.5)  // capture timing: the system's Picture in Picture window comes in
        pips.systemScreenshot("auto-pip-covered-webkit")
        cover.close()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        try await ctx.waitUntil("back in Dew it closes", timeout: 6) { !tab.liveState.isInPictureInPicture }
      }

      s.test("auto picture in picture on a WebKit page: a player in another site's frame floats with Dew's toggle, and by itself when its page is left, and comes back with it",
             timeout: 90, requires: web.union([.foreground])) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        _ = AutoPictureInPictureScene(ctx, app)
        let tree = try await ctx.workspace(d, "WebKit frame PiP", tree: [("page", []), ("other", [])],
                                           urls: [try ctx.fixture("/media/session-frame.html", ["mode": "video", "src": "mp4", "auto": "1"]), try ctx.fixture("/tab", ["n": "other"])])
        let id = tree["page"], other = tree["other"]
        try await ctx.clickRow(d, w, id)
        let b = try await ctx.readyBrowser(d, w, id, fixtureReady: false, timeout: 30)
        let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
        ctx.expectEqual(b.pageEngine, .webkit, "listed: WebKit")
        ctx.onCleanup { if tab.liveState.isInPictureInPicture { b.exitPictureInPicture() } }
        try await ctx.waitUntil("the frame's player plays by itself", timeout: 15) {
          tab.liveState.mediaSession?.isPlaying == true && tab.liveState.hasVideo
        }
        b.togglePictureInPicture()
        try await ctx.waitUntil("Dew's toggle floats it", timeout: 8) { tab.liveState.isInPictureInPicture }
        b.togglePictureInPicture()
        try await ctx.waitUntil("and back", timeout: 8) { !tab.liveState.isInPictureInPicture }

        await d.e2eSelectTab(id: other)
        try await ctx.waitUntil("the video floats by itself", timeout: 8) { tab.liveState.isInPictureInPicture }
        await d.e2eSelectTab(id: id)
        try await ctx.waitUntil("coming back closes it", timeout: 8) { !tab.liveState.isInPictureInPicture }
        // The frame tells the page around it when its video pauses.
        _ = await ctx.poll(timeout: 0.5) { (try? await Self.js(b, "window.__result.frame.paused")) as? Bool == true }
        ctx.expectEqual(try await Self.js(b, "window.__result.frame.paused") as? Bool, false, "the video plays on in the page")
      }

      // FairPlay video (Netflix's kind in WebKit) in Picture in Picture, marked disablePictureInPicture as Netflix's is.
      // Picture in Picture shows a window on every desktop: only with the app in front.
      s.test("FairPlay: Dew's Picture in Picture takes a protected video the page marked disablePictureInPicture, and back (physical Mac)",
             timeout: 120, requires: web.union([.foreground])) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let (tab, b) = try await Self.open(ctx, app, d, w, "/drm/fairplay.html")
        ctx.expectEqual(b.pageEngine, .webkit, "b.pageEngine")
        ctx.onCleanup { if tab.liveState.isInPictureInPicture { b.exitPictureInPicture() } }
        var last: [String: Any] = [:]
        let played = await ctx.poll(timeout: 60, interval: 0.5) {
          last = ((try? await Self.js(b, "({stage: window.__fp && __fp.stage, spc: window.__fp && __fp.spc, t: document.getElementById('v').currentTime})")) as? [String: Any]) ?? last
          return (last["stage"] as? String) == "licensed" && ((last["t"] as? Double) ?? 0) > 2
        }
        if !played, (last["spc"] as? Int ?? 0) == 0 { try ctx.skip("no FairPlay license request on this Mac (a virtual Mac makes none): \(last)") }
        ctx.expect(played, "licensed and playing with keys", "\(last)")
        _ = try await Self.js(b, "(document.getElementById('v').disablePictureInPicture = true, true)")
        app.commandSystem?.env.run(.togglePipInMainPage, keyboardShortcut: true)
        try await ctx.waitUntil("the protected video goes to Picture in Picture", timeout: 10) { tab.liveState.isInPictureInPicture }
        await ctx.sleep(2)  // real time: playback in Picture in Picture settles before it's timed
        let t0 = (try await Self.js(b, "document.getElementById('v').currentTime") as? Double) ?? 0
        await ctx.sleep(2)  // real time: the stretch of playback measured
        let t1 = (try await Self.js(b, "document.getElementById('v').currentTime") as? Double) ?? 0
        ctx.expect(t1 > t0 + 1, "and keeps playing there", "\(t0) → \(t1)")
        if let screen = w.screen { _ = ctx.captureScreen(screen, "webkit-fairplay-pip") }
        app.commandSystem?.env.run(.togglePipInMainPage, keyboardShortcut: true)
        try await ctx.waitUntil("and back", timeout: 8) { !tab.liveState.isInPictureInPicture }
      }

      // The card's Picture in Picture shows a window on every desktop: only with the app in front.
      s.test("the player card for a WebKit page: its media session (title, artist, a video), play and pause, and Picture in Picture from the card",
             timeout: 120, requires: web.union([.foreground])) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let tree = try await ctx.workspace(d, "WebKit player", tree: [("player", []), ("other", [])],
                                           urls: [try ctx.fixture("/media/session.html", ["mode": "video", "src": "mp4"]), try ctx.fixture("/tab", ["n": "other"])])
        try await ctx.clickRow(d, w, tree["player"])
        let b = try await ctx.readyBrowser(d, w, tree["player"], fixtureReady: false, timeout: 30)
        ctx.expectEqual(b.pageEngine, .webkit, "listed: WebKit")
        let tab = try ctx.unwrap(UUID(uuidString: tree["player"]).flatMap { app.library.tab(withID: $0) }, "the player's tab")
        ctx.onCleanup { if tab.liveState.isInPictureInPicture { b.exitPictureInPicture() } }
        _ = try await Self.js(b, "document.getElementById('play').click(), true")
        try await ctx.waitUntil("the page plays, with a media session", timeout: 10) { tab.liveState.mediaSession?.isPlaying == true }
        // The page names its track once its play() has resolved, a moment after it plays.
        _ = await ctx.poll(timeout: 5) { tab.liveState.mediaSession?.title.isEmpty == false }
        let session = try ctx.unwrap(tab.liveState.mediaSession, "the session")
        ctx.expect(session.title.hasPrefix("Track 1") && session.artist == "The Fixtures", "title and artist from navigator.mediaSession",
                   "\(session.title) / \(session.artist)")
        ctx.expect(session.hasVideo && session.canGoNext && session.canGoPrevious, "a video, and the page's next and previous")
        await d.e2eSelectTab(id: tree["other"])
        try await ctx.waitUntil("the card shows for the WebKit page", timeout: 6) { app.nowPlaying.card?.id == tab.id }
        _ = await ctx.poll(timeout: 1) { w.contentView.map { UISuites.layersAtRest(in: $0) } ?? true }
        _ = ctx.capture(w, "webkit-player-card")
        app.nowPlaying.togglePlay()
        try await ctx.waitUntil("the card's pause pauses it", timeout: 5) { tab.liveState.mediaSession?.isPlaying == false }
        ctx.expectEqual(try await Self.js(b, "document.getElementById('a').paused") as? Bool, true, "the page's video is paused")
        app.nowPlaying.togglePlay()
        try await ctx.waitUntil("and its play plays it again", timeout: 5) { tab.liveState.mediaSession?.isPlaying == true }
        app.nowPlaying.togglePictureInPicture()
        try await ctx.waitUntil("the card's Picture in Picture", timeout: 8) { tab.liveState.isInPictureInPicture }
        await ctx.sleep(1)  // capture timing: the system's Picture in Picture window comes in
        if let screen = w.screen { _ = ctx.captureScreen(screen, "webkit-player-card-pip") }
        app.nowPlaying.togglePictureInPicture()
        try await ctx.waitUntil("and back", timeout: 8) { !tab.liveState.isInPictureInPicture }
        _ = try await Self.js(b, "document.getElementById('end').click(), true")
        try await ctx.waitUntil("its media over, the session ends", timeout: 8) { tab.liveState.mediaSession == nil }
      }

      // Full screen takes the screen (a Space of its own): only with the app in front.
      s.test("fullscreen on a WebKit page: one window, WebKit's own, past the shell's old 3 s give-up; the pane shows the card; Esc, ⌘W, ⌃⌘F and the page's button bring it back; Picture in Picture from it; closing the page ends it",
             timeout: 180, requires: web.union([.foreground])) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let (tab, b) = try await Self.open(ctx, app, d, w, "/media/fullscreen.html", query: ["src": "mp4"])
        ctx.expectEqual(b.pageEngine, .webkit, "listed: WebKit")
        let page = try ctx.unwrap(b as? WebKitBrowserHandle, "the WebKit page")
        ctx.onCleanup {
          if tab.liveState.isInPictureInPicture { b.exitPictureInPicture() }
          if tab.liveState.isFullscreen { b.exitFullscreen() }
        }
        @MainActor func fullScreenWindows() -> [NSWindow] { NSApp.windows.filter { $0.isVisible && $0.styleMask.contains(.fullScreen) } }
        @MainActor func enter(_ name: String) async throws -> NSWindow {
          _ = try await Self.js(b, "document.getElementById('enter').click(), true")
          try await ctx.waitUntil("\(name): the page in WebKit's own fullscreen window", timeout: 10) {
            tab.liveState.isFullscreen && tab.liveState.inEngineFullscreenWindow && b.ownFullscreenWindow?.styleMask.contains(.fullScreen) == true
          }
          try await ctx.waitUntil("\(name): WebKit's way in ended", timeout: 5) { page.webView.fullscreenState == .inFullscreen }
          return try ctx.unwrap(b.ownFullscreenWindow, "WebKit's window")
        }
        @MainActor func back(_ name: String) async throws {
          try await ctx.waitUntil("\(name): the page back in its pane", timeout: 10) {
            !tab.liveState.isFullscreen && !tab.liveState.inFullscreenWindow && b.ownFullscreenWindow == nil && page.webView.superview === b.view
              && b.view.window === w
          }
          ctx.expectEqual(try await Self.js(b, "!!document.fullscreenElement") as? Bool, false, "\(name): the page left fullscreen")
          ctx.expect(fullScreenWindows().isEmpty, "\(name): no window left in full screen")
          try await ctx.waitUntil("\(name): WebKit's way out ended", timeout: 5) { page.webView.fullscreenState == .notInFullscreen }
          try await UISuites().windowAtRest(ctx, "\(name): the window settled", in: w)
        }

        // While WebKit takes the page and gives it back, the browser window is never the video window for Dew's keys
        // (⌘W there closes the page, as it always does): sampled through the way in and the way out.
        let samples = Samples()
        let sampler = Task { @MainActor in
          while !Task.isCancelled {
            samples.all += 1
            if page.webView.fullscreenState == .enteringFullscreen || page.webView.fullscreenState == .exitingFullscreen { samples.moving += 1 }
            if app.commandSystem?.resolver.snapshot(for: w).window == .other(htmlFullscreenTabID: tab.id) { samples.browserAsVideo += 1 }
            try? await Task.sleep(for: .milliseconds(5))
          }
        }
        var fs = try await enter("the page's button")
        ctx.expect(app.htmlFullscreenWindows.isEmpty, "the shell opened no window of its own")
        ctx.expectEqual(fullScreenWindows().count, 1, "one window in full screen")
        // The shell's window must not give up after 3 s and take the page out with it.
        _ = await ctx.poll(timeout: 4) { !(tab.liveState.isFullscreen && fullScreenWindows().count == 1) }
        ctx.expect(tab.liveState.isFullscreen && fullScreenWindows().count == 1, "still in full screen after 4 s")
        ctx.expectEqual(fs.title, "HTML fullscreen", "WebKit's window is named after the page")
        ctx.expectEqual(app.commandSystem?.resolver.snapshot(for: fs).window, .other(htmlFullscreenTabID: tab.id),
                        "Dew's keys see it as the page's video window")
        if let screen = fs.screen { _ = ctx.captureScreen(screen, "webkit-fullscreen") }
        _ = ctx.capture(w, "webkit-fullscreen-pane")
        await E2EInput.press(.escape, in: fs)
        try await back("Esc")
        sampler.cancel()
        ctx.log("key-window samples: \(samples.all), \(samples.moving) while WebKit moved the page")
        ctx.expectEqual(samples.browserAsVideo, 0, "the browser window never counted as the video window")

        fs = try await enter("again")
        await E2EInput.press("w", modifiers: .command, in: fs)
        try await back("⌘W")
        ctx.expect(app.library.tab(withID: tab.id) != nil && !tab.liveState.pendingDeletion, "⌘W didn't close the page")

        _ = try await enter("again")
        app.toggleFullScreen()
        try await back("⌃⌘F")

        _ = try await enter("again")
        _ = try await Self.js(b, "document.getElementById('exit').click(), true")
        try await back("the page's exit button")

        // The pane goes to another page while WebKit's window shows this one: leaving full screen still gives the page
        // back to its view, out of any window then, and it shows when its pane does.
        _ = try await enter("before the pane switches")
        let workspaceID = try ctx.unwrap(tab.workspace?.id.uuidString, "the page's workspace")
        let otherID = await d.e2eCreateTab(url: try ctx.fixture("/tab", ["n": "other"]), workspaceID: workspaceID, parentID: nil, select: true)
        try await ctx.waitUntil("the pane shows another page", timeout: 5) { app.displayedPrimaryTab?.id.uuidString == otherID }
        ctx.log("after the pane switched: fullscreen \(tab.liveState.isFullscreen), in WebKit's window \(tab.liveState.inEngineFullscreenWindow)")
        ctx.expect(tab.liveState.isFullscreen && b.ownFullscreenWindow != nil, "still in full screen once the pane switched")
        if let window = b.ownFullscreenWindow { await E2EInput.press(.escape, in: window) }
        try await ctx.waitUntil("out of full screen, the pane on another page", timeout: 10) {
          !tab.liveState.isFullscreen && !tab.liveState.inFullscreenWindow && b.ownFullscreenWindow == nil && page.webView.superview === b.view
            && fullScreenWindows().isEmpty
        }
        await d.e2eSelectTab(id: tab.id.uuidString)
        try await ctx.waitUntil("back on it, the page shows in its pane", timeout: 5) { page.webView.window === w }
        try await UISuites().windowAtRest(ctx, "back on it: the window settled", in: w)
        _ = ctx.capture(w, "webkit-fullscreen-after-pane-switch")

        // The same, then the browser window closes (`closeHTMLFullscreenWindows`, as its `windowWillClose` calls it):
        // the page it no longer shows leaves WebKit's window too.
        _ = try await enter("before the pane switches and the window closes")
        await d.e2eSelectTab(id: otherID)
        try await ctx.waitUntil("the pane shows the other page again", timeout: 5) { app.displayedPrimaryTab?.id.uuidString == otherID }
        app.closeHTMLFullscreenWindows()
        try await ctx.waitUntil("the closing window ends the full screen of the page it no longer shows", timeout: 10) {
          !tab.liveState.isFullscreen && !tab.liveState.inFullscreenWindow && b.ownFullscreenWindow == nil && fullScreenWindows().isEmpty
        }
        await d.e2eSelectTab(id: tab.id.uuidString)
        try await ctx.waitUntil("back on it, the page shows in its pane", timeout: 5) {
          page.webView.window === w && page.webView.fullscreenState == .notInFullscreen
        }
        try await UISuites().windowAtRest(ctx, "back on it: the window settled", in: w)

        _ = try await enter("again")
        app.commandSystem?.env.run(.togglePipInMainPage, keyboardShortcut: true)
        try await ctx.waitUntil("Picture in Picture from full screen: out of it first", timeout: 12) {
          tab.liveState.isInPictureInPicture && !tab.liveState.isFullscreen && !tab.liveState.inFullscreenWindow
        }
        app.commandSystem?.env.run(.togglePipInMainPage, keyboardShortcut: true)
        try await ctx.waitUntil("and back", timeout: 8) { !tab.liveState.isInPictureInPicture }

        _ = try await enter("again")
        let id = tab.id.uuidString
        await d.e2eCloseTab(id: id)
        try await ctx.waitUntil("closing the page ends its full screen", timeout: 10) { fullScreenWindows().isEmpty }
      }

      s.test("fullscreen on a WebKit page: ⌘T is the page's first; passed on, it leaves full screen for a New Page with what's typed right after",
             timeout: 120, requires: web.union([.foreground])) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let (tab, b) = try await Self.open(ctx, app, d, w, "/media/fullscreen.html", query: ["src": "mp4"])
        let page = try ctx.unwrap(b as? WebKitBrowserHandle, "the WebKit page")
        ctx.onCleanup {
          app.commandSystem?.env.modals.dismiss()
          if tab.liveState.isFullscreen { b.exitFullscreen() }
        }
        _ = try await Self.js(b, "document.getElementById('enter').click(), true")
        try await ctx.waitUntil("the page in WebKit's own fullscreen window", timeout: 10) {
          tab.liveState.inEngineFullscreenWindow && b.ownFullscreenWindow?.isKeyWindow == true && page.webView.fullscreenState == .inFullscreen
        }
        let fs = try ctx.unwrap(b.ownFullscreenWindow, "WebKit's window")
        await ctx.sleep(1)

        _ = try await Self.js(b, FullscreenNewPage.takesNewPageKey)
        await FullscreenNewPage.typed("abc", after: "t", in: fs)
        try await ctx.waitUntil("the page has ⌘T and what's typed after it", timeout: 5) {
          try await Self.js(b, "window.__typed") as? String == "abc"
        }
        ctx.expect(tab.liveState.isFullscreen && b.ownFullscreenWindow === fs, "it stays in full screen")

        _ = try await Self.js(b, "(window.__takes = false, true)")
        try await FullscreenNewPage.expectNewPage(ctx, app, w, leaving: tab, from: fs)
        try await ctx.waitUntil("the page is out of WebKit's window", timeout: 5) { b.ownFullscreenWindow == nil && page.webView.superview === b.view }
        ctx.expect(w.firstResponder.map(CommandBarFieldRegistry.isCommandBarFieldEditor) == true, "the caret stays in the search")
      }

      // The browser window in its own full screen first: a video on a WebKit page goes full screen from there too (the
      // shell's own video window couldn't: macOS took it straight back out), and comes back to the full-screen window.
      s.test("fullscreen on a WebKit page with the browser window in full screen: it stays past 4 s; Esc, ⌘W and ⌃⌘F bring it back, the browser window still in full screen",
             timeout: 180, requires: web.union([.foreground])) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let (tab, b) = try await Self.open(ctx, app, d, w, "/media/fullscreen.html", query: ["src": "mp4"])
        ctx.expectEqual(b.pageEngine, .webkit, "listed: WebKit")
        let page = try ctx.unwrap(b as? WebKitBrowserHandle, "the WebKit page")
        var spaceChanges = 0
        let spaceToken = NSWorkspace.shared.notificationCenter.addObserver(
          forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { spaceChanges += 1 } }
        ctx.onCleanup {
          NSWorkspace.shared.notificationCenter.removeObserver(spaceToken)
          if tab.liveState.isFullscreen {
            b.exitFullscreen()
            _ = await ctx.poll(timeout: 3) { !tab.liveState.isFullscreen && page.webView.fullscreenState == .notInFullscreen }
          }
          if w.styleMask.contains(.fullScreen) {
            w.toggleFullScreen(nil)
            _ = await ctx.poll(timeout: 6) { !w.styleMask.contains(.fullScreen) && !app.fullScreenTransitionUnderWay }
          }
        }
        await E2EInput.press("f", modifiers: [.control, .command], in: w)
        try await ctx.waitUntil("the browser window in full screen", timeout: 8) { w.styleMask.contains(.fullScreen) && app.isFullScreen }
        try await ctx.waitUntil("its way into full screen ended", timeout: 5) { !app.fullScreenTransitionUnderWay }
        try await UISuites().windowAtRest(ctx, "the full-screen window settled", in: w)
        try await ctx.env.ensureForeground(w)
        @MainActor func enter(_ name: String) async throws -> NSWindow {
          _ = try await Self.js(b, "document.getElementById('enter').click(), true")
          try await ctx.waitUntil("\(name): the page in WebKit's own fullscreen window", timeout: 10) {
            tab.liveState.isFullscreen && tab.liveState.inEngineFullscreenWindow && b.ownFullscreenWindow?.isVisible == true
          }
          let fs = try ctx.unwrap(b.ownFullscreenWindow, "WebKit's window")
          _ = await ctx.poll(timeout: 4) { !(tab.liveState.isFullscreen && tab.liveState.inEngineFullscreenWindow && fs.isVisible) }
          ctx.log("\(name): WebKit's window fs=\(fs.styleMask.contains(.fullScreen)) activeSpace=\(fs.isOnActiveSpace) frame=\(fs.frame) browser=\(w.frame) parent=\(fs.parent.map { $0 === w ? "browser" : "other" } ?? "none") spaceChanges=\(spaceChanges)")
          ctx.expect(tab.liveState.isFullscreen && tab.liveState.inEngineFullscreenWindow && fs.isVisible, "\(name): still in full screen after 4 s")
          ctx.expectEqual(try await Self.js(b, "!!document.fullscreenElement") as? Bool, true, "\(name): the page is in fullscreen")
          ctx.expect(fs.isOnActiveSpace, "\(name): the video is in the Space in front")
          ctx.expect(w.styleMask.contains(.fullScreen) && app.isFullScreen, "\(name): the browser window stays in its own full screen")
          return fs
        }
        @MainActor func back(_ name: String) async throws {
          try await ctx.waitUntil("\(name): the page back in its pane", timeout: 10) {
            !tab.liveState.isFullscreen && !tab.liveState.inFullscreenWindow && b.ownFullscreenWindow == nil && page.webView.superview === b.view
              && b.view.window === w
          }
          _ = await ctx.poll(timeout: 1.5) { !(w.styleMask.contains(.fullScreen) && app.isFullScreen) }
          ctx.expect(w.styleMask.contains(.fullScreen) && app.isFullScreen, "\(name): the browser window is still in full screen")
          ctx.expect(w.isOnActiveSpace, "\(name): back in the browser window's Space")
        }
        var fs = try await enter("the page's button")
        if let screen = fs.screen { _ = ctx.captureScreen(screen, "webkit-fullscreen-over-full-screen-window") }
        await E2EInput.press(.escape, in: fs)
        try await back("Esc")
        fs = try await enter("again")
        await E2EInput.press("w", modifiers: .command, in: fs)
        try await back("⌘W")
        ctx.expect(app.library.tab(withID: tab.id) != nil && !tab.liveState.pendingDeletion, "⌘W didn't close the page")
        fs = try await enter("again")
        await E2EInput.press("f", modifiers: [.control, .command], in: fs)
        try await back("⌃⌘F")
      }

      // In front: a click into a WebKit page in a window that isn't key focuses nothing (WKWebView takes no first mouse).
      // Keys on a WebKit page, as on a Chromium page (`UISuites` "shortcuts: single-key shortcuts vs typing"): the page
      // says when a field has its focus (`WebKitFocusScript`), and Dew's single keys then type.
      s.test("a WebKit page's fields: letters typed into a field, a shadow root's or a frame's reach it, not Dew's single keys (J, K, D, F); with no field focused, J is Dew's again",
             requires: web.union([.commandDriver, .foreground])) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let system = try ctx.unwrap(app.commandSystem, "command system")
        let mode = system.env.shortcuts.mappingMode
        system.env.setMappingMode(.modern)
        ctx.onCleanup { system.env.setMappingMode(mode) }
        let t = try await ctx.workspace(d, "WebKit keys", tree: [("a", []), ("b", [])],
                                        urls: [try ctx.fixture("/focus/editable.html"), try ctx.unwrap(ctx.fixtures, "fixtures").url("/tab", ["n": "62"], alt: true)])
        let k = try await Self.shown(ctx, app, d, w, t["a"])
        let focusModeWas = app.chrome.focusMode
        @MainActor func click(_ selector: String) async throws { await E2EInput.click(at: try await ctx.windowPoint(for: selector, handle: k), in: w) }
        @MainActor func field(_ label: String, _ focused: Bool) async throws {
          if await ctx.poll(timeout: 4, { k.state.isEditableFocused == focused }) { return }
          let active = try? await ctx.js(k, "(() => { let a = document.activeElement; while (a && a.shadowRoot && a.shadowRoot.activeElement) a = a.shadowRoot.activeElement; return a ? (a.id || a.tagName) : null })()")
          ctx.log("\(label): the page's focus is \(active?.string ?? "nil"), isEditableFocused \(k.state.isEditableFocused), first responder \(w.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")")
          try await ctx.waitUntil("\(label): \(focused ? "a field has" : "no field has") the page's focus (isEditableFocused)", timeout: 4) {
            k.state.isEditableFocused == focused
          }
        }
        @MainActor func stillHere(_ label: String) {
          ctx.expectEqual(d.e2eActiveTabID(), t["a"], "\(label): still on the WebKit page (no J/K switch, no D)")
          ctx.expectEqual(app.chrome.focusMode, focusModeWas, "\(label): F didn't toggle Focus mode")
        }

        // With automatic correction on, WebKit has macOS capitalize what's typed (a bubble under the field: jkdf → Jkdf),
        // and on macOS 27 a click while it's up goes to the bubble and never reaches the page. Dew's pages don't capitalize,
        // as Safari's don't (`WebKitTextChecking`), so the click on plain text below reaches the page with spell checking
        // on; the page counts its mousedowns there, so the check can't pass on a click it never got.
        let pageConfiguration = (k as? WebKitBrowserHandle)?.webView.configuration
        let capitalizes = pageConfiguration?.responds(to: NSSelectorFromString("_initialCapitalizationEnabled")) == true
          ? pageConfiguration?.value(forKey: WebKitTextChecking.initialCapitalizationKey) as? Bool : nil
        ctx.log("the page's initial capitalization: \(capitalizes.map { "\($0)" } ?? "not in this WebKit"); automatic correction \(UserDefaults.standard.object(forKey: "WebAutomaticSpellingCorrectionEnabled").map { "\($0)" } ?? "the Mac's") (NSSpellChecker \(NSSpellChecker.isAutomaticTextReplacementEnabled))")
        ctx.expect(capitalizes != true, "the page doesn't capitalize what's typed")
        _ = try await ctx.js(k, """
          (() => { window.__plainDowns = 0;
            window.addEventListener('mousedown', e => { if (e.target.id === 'plain') window.__plainDowns++ }, true); return true })()
          """)
        try await click("#text")
        let active = try? await ctx.js(k, "document.activeElement && document.activeElement.id")
        ctx.log("after the click: the page's focus \(active?.string ?? "nil"), key window \(w.isKeyWindow), first responder \(w.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")")
        // Typed and captured before anything is asserted: the same steps on a build without the focus report show where
        // the letters went instead (the before picture).
        let reported = await ctx.poll(timeout: 4) { k.state.isEditableFocused }
        await E2EInput.type("jkdf", in: w)
        let typed = await ctx.poll(timeout: 4) { ((try? await ctx.js(k, "document.getElementById('text').value"))?.string ?? "") == "jkdf" }
        _ = await ctx.poll(timeout: 1) { w.contentView.map { UISuites.layersAtRest(in: $0) } ?? true }
        ctx.capture(w, "webkit-keys-typed-into-field")
        ctx.expect(reported, "the input: a field has the page's focus (isEditableFocused)")
        ctx.expect(typed, "the input took all four letters")
        stillHere("typed into the input")

        // A click on plain text takes the page's focus off the field (to the page's body), and the report follows it.
        try await click("#plain")
        let reached = await ctx.poll(timeout: 4) { ((try? await ctx.js(k, "window.__plainDowns"))?.double ?? 0) > 0 }
        try ctx.require(reached, "a click on plain text: the page gets its mousedown")
        try await field("a click on plain text: the field loses the page's focus", false)
        let onField = (try? await ctx.js(k, "document.activeElement && document.activeElement.id === 'text'"))?.bool ?? true
        ctx.expect(!onField, "a click on plain text: the page's focus left the field")
        try await click("#shadow-host")
        try await field("the shadow root's input", true)
        await E2EInput.type("dj", in: w)
        try await ctx.waitForJS(k, "document.getElementById('shadow-host').shadowRoot.getElementById('shadow-input').value === 'dj'", timeout: 4)
        stillHere("typed into the shadow root's input")

        _ = try await ctx.js(k, "(() => { let a = document.activeElement; while (a && a.shadowRoot && a.shadowRoot.activeElement) a = a.shadowRoot.activeElement; a.blur(); return true })()")
        try await field("the shadow root's input blurred", false)
        try await click("#frame-same")
        try await field("the frame's input", true)
        await E2EInput.type("fk", in: w)
        try await ctx.waitForJS(k, "document.getElementById('frame-same').contentDocument.getElementById('inner').value === 'fk'", timeout: 4)
        stillHere("typed into the frame's input")

        _ = try await ctx.js(k, "document.getElementById('frame-same').contentDocument.activeElement.blur(), document.activeElement.blur(), true")
        try await field("the frame's input blurred", false)
        await E2EInput.press("j", in: w)
        try await ctx.waitUntil("with no field focused, J goes to the next page", timeout: 4) { d.e2eActiveTabID() == t["b"] }
      }

      // WebKit leaves a mouse's side buttons to the app (Chromium moves its own page: `ui` "mouse side buttons"), and
      // follows the link under the pointer on them, so Dew keeps the press from it. A Chromium page an engine switch made has
      // no history of its own: Back still goes to the page it left, as the top bar's does.
      s.test("a WebKit page: a mouse's Back and Forward buttons go back and forward in it, over a link too (it neither loads nor opens), nowhere past its history; a navigation swipe moves it once; Back from the Chromium page a switch made goes back to it",
             timeout: 90, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        let (tab, k) = try await Self.open(ctx, app, d, w, "/nav/a.html")
        ctx.expectEqual(k.pageEngine, .webkit, "the listed page is in WebKit")
        try await ctx.waitForJS(k, "window.__ready === true", timeout: 15)
        try await ctx.loadFixture(k, "/nav/b.html")
        try await ctx.waitUntil("B is in, with A behind it", timeout: 10) { k.state.canGoBack && !k.state.isLoading }
        @MainActor func page() -> String { k.state.url?.lastPathComponent ?? "-" }
        @MainActor func tabCount() -> Int { tab.workspace?.tabs.count ?? -1 }
        let tabs = tabCount()
        @MainActor func settles(on name: String, _ what: String) async throws {
          let got = await ctx.poll(timeout: 8) { page() == name && !k.state.isLoading }
          try ctx.require(got, what, "on \(page()) (loading \(k.state.isLoading), back \(k.state.canGoBack)), \(tabCount()) pages, was \(tabs)")
          _ = await ctx.poll(timeout: 0.8) { page() != name || tabCount() != tabs }
          ctx.expectEqual(page(), name, "\(what): and stays (no link followed)")
          ctx.expectEqual(tabCount(), tabs, "\(what): no page opened")
        }
        // Over B's link to C: Back, not the link.
        await E2EInput.click(at: try await ctx.windowPoint(for: "#to-c", handle: k), in: w, button: .back)
        try await settles(on: "a.html", "Back over a link: on A")
        // Back with nothing behind moves nothing, and the page never sees the press (Dew keeps it from WebKit): the
        // checks below would pass on a press that never came, so Dew's side-button handling must have had it first.
        // A press it didn't get is posted once more.
        var handled = false
        for attempt in 0..<2 {
          let before = MouseSideButtons.e2ePresses
          await E2EInput.click(at: try await ctx.windowPoint(for: "#to-c", handle: k), in: w, button: .back)
          handled = await ctx.poll(timeout: 1.5, interval: 0.03) { MouseSideButtons.e2ePresses > before }
          if handled {
            if attempt > 0 { ctx.log("Back with nothing behind: Dew had the press after a second one") }
            break
          }
          ctx.runner.lostClicks += 1
          ctx.log("Back with nothing behind: Dew had no press (window key \(w.isKeyWindow), app active \(NSApp.isActive))\(attempt == 0 ? ": pressing once more" : "")")
        }
        if !handled { try ctx.fail("the Back press didn't reach Dew") }
        _ = await ctx.poll(timeout: 1) { page() != "a.html" || app.library.tab(withID: tab.id) == nil }
        ctx.expectEqual(page(), "a.html", "Back with nothing behind: the page stays")
        ctx.expect(app.library.tab(withID: tab.id) != nil, "and the page is still there")
        // Over a target=_blank link: Forward, and no page opens.
        _ = try await ctx.js(k, """
          (() => { const a = document.createElement('a'); a.id = 'blank'; a.target = '_blank'; a.href = '/nav/c.html';
            a.textContent = 'a new page'; a.style.cssText = 'display:block;font-size:40px;margin:12px'; document.body.prepend(a); return true })()
          """)
        await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: k), in: w, button: .forward)
        try await settles(on: "b.html", "Forward over a target=_blank link: on B again")
        // A navigation swipe: Dew moves the page and keeps the swipe from WebKit, which would move it too (three
        // documents, so a second step would show).
        try await ctx.loadFixture(k, "/nav/c.html")
        let middle = k.view.convert(NSPoint(x: k.view.bounds.midX, y: k.view.bounds.midY), to: nil)
        E2EInput.swipe(back: true, at: middle, in: w)
        try await settles(on: "b.html", "a Back swipe: on B")
        E2EInput.swipe(back: false, at: middle, in: w)
        try await settles(on: "c.html", "a Forward swipe: on C again")

        // A switch to Chromium (as the bar's Load in Chromium makes): a new Chromium page, with nothing behind it but the
        // WebKit page it left.
        let other = f.url("/nav/c.html", alt: true)
        app.runtime.switchEngine(tab, to: .chromium, url: other)
        let c = try await Self.navigate(ctx, app, tab, to: other, in: .chromium, alreadyGoing: true)
        ctx.expect(!c.state.canGoBack, "the Chromium page has no history of its own")
        ctx.expect(app.runtime.canGoBack(tab), "the top bar's Back goes to the WebKit page")
        await E2EInput.click(at: c.view.convert(NSPoint(x: c.view.bounds.midX, y: c.view.bounds.midY), to: nil), in: w, button: .back)
        let back = try await Self.navigate(ctx, app, tab, to: f.url("/nav/c.html"), in: .webkit, alreadyGoing: true)
        ctx.expect(back !== c, "Back over the Chromium page: back on C, in WebKit")
      }

      s.test("a WebKit page: Delete with no field focused doesn't go Back (as on a Chromium page); in a field it deletes",
             requires: web.union([.commandDriver, .foreground])) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let t = try await ctx.workspace(d, "WebKit delete", tree: [("a", [])], urls: [try ctx.fixture("/focus/editable.html", ["n": "first"])])
        let k = try await Self.shown(ctx, app, d, w, t["a"])
        try await ctx.loadFixture(k, "/focus/editable.html")
        try await ctx.waitUntil("the second document is in, with the first behind it", timeout: 10) {
          k.state.canGoBack && !k.state.isLoading && k.state.url?.query() == nil
        }
        let second = try ctx.unwrap(k.state.url, "second url")
        // The page has the keyboard and no field has its focus. The page records the click, so the checks below that
        // Delete changes nothing never pass on a click that didn't land.
        try await Self.clickSeen(ctx, k, w, "the click on plain text", on: "#plain") { try await ctx.windowPoint(for: "#plain", handle: k) }
        try await ctx.waitUntil("the page has the keyboard", timeout: 4) { (w.firstResponder as? NSView)?.isDescendant(of: k.view) == true }
        ctx.expect(!k.state.isEditableFocused, "no field is focused")
        await E2EInput.press(.delete, in: w)
        _ = await ctx.poll(timeout: 1.5) { k.state.url != second || !k.state.canGoBack }
        ctx.expectEqual(k.state.url, second, "Delete outside a field: still on the page")
        ctx.expect(k.state.canGoBack, "and the first document is still behind it")
        await E2EInput.click(at: try await ctx.windowPoint(for: "#text", handle: k), in: w)
        try await ctx.waitUntil("the input has the focus", timeout: 4) { k.state.isEditableFocused }
        await E2EInput.type("ab", in: w)
        await E2EInput.press(.delete, in: w)
        try await ctx.waitForJS(k, "document.getElementById('text').value === 'a'", timeout: 4)
        ctx.expectEqual(k.state.url, second, "Delete in a field: still on the page")
      }

      // Chromium's dispositions for a modifier click (`engine` "popup: link/open dispositions"), here from WebKit's
      // navigation policy (`OpenDisposition.forLinkClick`): the page itself stays where it is each time.
      s.test("a WebKit page's links: ⌘-click and middle-click open a page behind (in the engine its site routes to), ⌘⇧-click one in front, ⇧-click one in the split screen (a click back into the WebKit page focuses its pane), ⌘⌥-click a Peek",
             requires: web.union([.commandDriver, .foreground])) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let t = try await ctx.workspace(d, "WebKit links", tree: [("page", [])], urls: [try ctx.fixture("/popup/links.html")])
        let page = t["page"]
        let k = try await Self.shown(ctx, app, d, w, page)
        let source = try ctx.unwrap(k.state.url, "the page's url")
        ctx.onCleanup {
          if case .popup(let handle, _)? = app.cards.windowTop { app.runtime.closePopup(handle); app.modals.dismissPopup(browserID: handle.id) }
        }
        @MainActor func tabs() -> [E2ETabSnapshot] { d.e2eWorkspaces().first { $0.id == t.ws }?.tabs ?? [] }
        @MainActor func opened(_ before: [E2ETabSnapshot]) -> [E2ETabSnapshot] {
          let ids = Set(before.map(\.id))
          return tabs().filter { !ids.contains($0.id) }
        }
        @MainActor func link(_ step: String, _ selector: String = "#plain", button: E2EInput.Button = .left,
                             modifiers: NSEvent.ModifierFlags = []) async throws {
          // Clicked once the page shows again (a Peek closed, a page switched back).
          if d.e2eActiveTabID() != page { await d.e2eSelectTab(id: page) }
          try await ctx.waitUntil("\(step): the page shows", timeout: 6) { ctx.isDisplayed(d, w, page) && app.cards.windowTop == nil }
          try await UISuites().windowAtRest(ctx, "\(step): the window settled", in: w)
          await E2EInput.click(at: try await ctx.windowPoint(for: selector, handle: k), in: w, button: button, modifiers: modifiers)
        }
        @MainActor func expectStayed(_ step: String) {
          ctx.expectEqual(k.state.url, source, "\(step): the page itself stays where it was")
        }

        for (step, button, modifiers) in [("⌘-click", E2EInput.Button.left, NSEvent.ModifierFlags.command), ("middle-click", .middle, [])] {
          let before = tabs()
          try await link(step, button: button, modifiers: modifiers)
          try await ctx.waitUntil("\(step): a page opened", timeout: 8) { opened(before).count == 1 }
          let new = try ctx.unwrap(opened(before).first, "\(step): the new page")
          ctx.expectEqual(new.parentID, page, "\(step): a subpage of the page")
          ctx.expectEqual(d.e2eActiveTabID(), page, "\(step): behind (the page stays in front)")
          try await ctx.waitUntil("\(step): it loads the link, in WebKit (the listed site's engine)", timeout: 10) {
            let b = d.e2eBrowser(tabID: new.id)
            return b?.pageEngine == .webkit && b?.state.url?.query()?.contains("via=plain") == true
          }
          expectStayed(step)
        }

        // A link to a site routed elsewhere (the fixture's alt origin isn't listed): no opener, so its page goes where
        // routing puts its address, Chromium, not the WebKit page's engine.
        _ = try await ctx.js(k, """
          (() => { const a = document.createElement('a'); a.id = 'alt'; a.textContent = 'a link to another site';
            a.href = (F.config.altOrigin || location.origin) + '/popup/child.html?via=alt'; a.style.cssText = 'display:block;font-size:24px;margin:12px';
            document.body.prepend(a); return true })()
          """)
        var before = tabs()
        try await link("⌘-click to another site", "#alt", modifiers: .command)
        try await ctx.waitUntil("⌘-click to another site: a page opened", timeout: 8) { opened(before).count == 1 }
        let other = try ctx.unwrap(opened(before).first, "the other site's page")
        try await ctx.waitUntil("⌘-click to another site: it loads the link, in Chromium", timeout: 10) {
          let b = d.e2eBrowser(tabID: other.id)
          return b?.pageEngine == .chromium && b?.state.url?.query()?.contains("via=alt") == true
        }
        expectStayed("⌘-click to another site")

        before = tabs()
        try await link("⌘⇧-click", modifiers: [.command, .shift])
        try await ctx.waitUntil("⌘⇧-click: a page opened, in front", timeout: 8) {
          opened(before).count == 1 && d.e2eActiveTabID() == opened(before).first?.id
        }
        expectStayed("⌘⇧-click")

        before = tabs()
        try await link("⇧-click", modifiers: .shift)
        try await ctx.waitUntil("⇧-click: a page opened in the split screen", timeout: 8) { opened(before).first?.area == .side }
        expectStayed("⇧-click")
        // Split screen: the keyboard in the side page, a click into the WebKit page makes its pane the focused one.
        let workspace = try ctx.unwrap(UUID(uuidString: page).flatMap { app.library.tab(withID: $0) }?.workspace, "workspace")
        let sideID = try ctx.unwrap(opened(before).first?.id, "the side page")
        try await ctx.waitUntil("the side page shows beside the WebKit page", timeout: 8) {
          ctx.isDisplayed(d, w, page) && d.e2eBrowser(tabID: sideID)?.view.window === w
        }
        let side = try ctx.unwrap(d.e2eBrowser(tabID: sideID), "the side page's browser")
        workspace.liveState.focusedOn = .secondary
        try await ctx.waitUntil("the side page has the keyboard", timeout: 4) {
          (w.firstResponder as? NSView)?.isDescendant(of: side.view) == true
        }
        let heading = try await ctx.windowPoint(for: "h1", handle: k)
        await E2EInput.click(at: heading, in: w)
        if !(await ctx.poll(timeout: 4) { workspace.liveState.focusedOn == .primary && (w.firstResponder as? NSView)?.isDescendant(of: k.view) == true }) {
          let hit = w.contentView.flatMap { $0.superview ?? $0 }?.hitTest(heading)
          @MainActor func whose(_ v: NSView?) -> String {
            guard let v else { return "nil" }
            return v.isDescendant(of: k.view) ? "the WebKit page's" : v.isDescendant(of: side.view) ? "the side page's" : String(describing: type(of: v))
          }
          ctx.log("after the click into the WebKit page: pane \(workspace.liveState.focusedOn), first responder \(whose(w.firstResponder as? NSView)), under the point \(whose(hit))")
        }
        try await ctx.waitUntil("a click into the WebKit page makes its pane the focused one", timeout: 1) {
          workspace.liveState.focusedOn == .primary && (w.firstResponder as? NSView)?.isDescendant(of: k.view) == true
        }

        before = tabs()
        try await link("⌘⌥-click", modifiers: [.command, .option])
        try await ctx.waitUntil("⌘⌥-click: a Peek shows", timeout: 8) {
          guard case .popup(let handle, _)? = app.cards.windowTop else { return false }
          return app.runtime.isPeek(handle)
        }
        ctx.expect(opened(before).isEmpty, "⌘⌥-click: no page added")
        expectStayed("⌘⌥-click")
      }

      s.test("a Chromium page's links: ⌘-click and middle-click to a listed site open a page behind in WebKit (no opener), ⌘⇧-click one in front, ⇧-click one in the split screen; to another site one in Chromium; a page it opens with window.open keeps its opener and Chromium",
             requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        // The alt origin isn't listed: the page is in Chromium.
        let (tab, b) = try await Self.open(ctx, app, d, w, "/popup/links.html", alt: true)
        ctx.expectEqual(b.pageEngine, .chromium, "the page is in Chromium")
        let page = tab.id.uuidString
        let source = try ctx.unwrap(b.state.url, "the page's url")
        let listed = f.url("/popup/child.html").absoluteString
        _ = try await ctx.js(b, """
          (() => { const add = (id, href) => { const a = document.createElement('a'); a.id = id; a.textContent = id; a.href = href;
              a.style.cssText = 'display:block;font-size:24px;margin:12px'; document.body.prepend(a) };
            add('listed', \(ctx.jsString(listed + "?via=listed")));
            add('other', '/popup/child.html?via=other');
            const button = document.createElement('button'); button.id = 'wopen-listed'; button.textContent = 'window.open to the listed site';
            button.style.cssText = 'display:block;font-size:24px;margin:12px';
            button.onclick = () => { window.open(\(ctx.jsString(listed + "?via=wopen-listed"))) };
            document.body.prepend(button); return true })()
          """)
        let ws = try ctx.unwrap(tab.workspace?.id.uuidString, "the page's workspace")
        @MainActor func tabs() -> [E2ETabSnapshot] { d.e2eWorkspaces().first { $0.id == ws }?.tabs ?? [] }
        @MainActor func opened(_ before: [E2ETabSnapshot]) -> [E2ETabSnapshot] {
          let ids = Set(before.map(\.id))
          return tabs().filter { !ids.contains($0.id) }
        }
        @MainActor func click(_ step: String, _ selector: String, button: E2EInput.Button = .left, modifiers: NSEvent.ModifierFlags = []) async throws {
          if d.e2eActiveTabID() != page { await d.e2eSelectTab(id: page) }
          try await ctx.waitUntil("\(step): the page shows", timeout: 6) { ctx.isDisplayed(d, w, page) }
          try await ctx.waitForJS(b, "document.visibilityState === 'visible'", timeout: 5)
          await E2EInput.click(at: try await ctx.windowPoint(for: selector, handle: b), in: w, button: button, modifiers: modifiers)
        }
        @MainActor func newPage(_ step: String, after before: [E2ETabSnapshot], engine: PageEngine, via: String) async throws -> any BrowserHandle {
          try await ctx.waitUntil("\(step): a page opened", timeout: 8) { opened(before).count == 1 }
          let new = try ctx.unwrap(opened(before).first, "\(step): the new page")
          try await ctx.waitUntil("\(step): it loads the link, in \(engine.rawValue)", timeout: 15) {
            let n = d.e2eBrowser(tabID: new.id)
            return n?.pageEngine == engine && n?.state.url?.query()?.contains("via=\(via)") == true && n?.state.isLoading == false
          }
          ctx.expectEqual(new.parentID, page, "\(step): a subpage of the page")
          ctx.expectEqual(b.state.url, source, "\(step): the page itself stays where it was")
          return try ctx.unwrap(d.e2eBrowser(tabID: new.id), "\(step): its browser")
        }

        for (step, button, modifiers) in [("⌘-click", E2EInput.Button.left, NSEvent.ModifierFlags.command), ("middle-click", .middle, [])] {
          let before = tabs()
          try await click(step, "#listed", button: button, modifiers: modifiers)
          let n = try await newPage(step, after: before, engine: .webkit, via: "listed")
          ctx.expectEqual(d.e2eActiveTabID(), page, "\(step): behind (the page stays in front)")
          ctx.expectEqual(try await ctx.js(n, "!!window.opener").bool, false, "\(step): no opener")
        }

        // In front, and in the split screen (opened on the next turn, after Chromium's callback): WebKit too.
        var before = tabs()
        try await click("⌘⇧-click", "#listed", modifiers: [.command, .shift])
        _ = try await newPage("⌘⇧-click", after: before, engine: .webkit, via: "listed")
        let frontID = try ctx.unwrap(opened(before).first?.id, "⌘⇧-click: its page")
        try await ctx.waitUntil("⌘⇧-click: in front", timeout: 5) { d.e2eActiveTabID() == frontID }

        before = tabs()
        try await click("⇧-click", "#listed", modifiers: .shift)
        try await ctx.waitUntil("⇧-click: a page opened in the split screen", timeout: 8) { opened(before).first?.area == .side }
        let side = try ctx.unwrap(opened(before).first, "⇧-click: the side page")
        try await ctx.waitUntil("⇧-click: it loads the link, in WebKit", timeout: 15) {
          let n = d.e2eBrowser(tabID: side.id)
          return n?.pageEngine == .webkit && n?.state.url?.query()?.contains("via=listed") == true && n?.state.isLoading == false
        }
        ctx.expectEqual(b.state.url, source, "⇧-click: the page itself stays where it was")

        before = tabs()
        try await click("⌘-click to another site", "#other", modifiers: .command)
        _ = try await newPage("⌘-click to another site", after: before, engine: .chromium, via: "other")

        // A page the page opens itself keeps window.opener: its child, in the opener's engine, though the list matches.
        before = tabs()
        try await click("window.open", "#wopen-listed")
        let child = try await newPage("window.open", after: before, engine: .chromium, via: "wopen-listed")
        try await ctx.waitForJS(child, "window.__result && window.__result.hasOpener === true", timeout: 5)
        _ = await ctx.poll(timeout: 0.5) { child.pageEngine != .chromium }
        ctx.expectEqual(child.pageEngine, .chromium, "window.open: stays in Chromium (a new page to the listed site would be WebKit)")
      }

      // Delivery goes to the test (`testDeliver`): the hosts run without Notification Center, and macOS's own question
      // about Dew's notifications needs a person.
      s.test("site notifications on a WebKit page: Dew's card, kept with Chromium's, shown, a click back to the page, close, tag, service worker, muted",
             timeout: 150, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let engine = app.runtime.engine
        let base = try ctx.fixture("/")
        let origin = try ctx.unwrap(URL(string: "\(base.scheme ?? "http")://\(base.host ?? "localhost"):\(base.port ?? 80)"), "origin")
        // Earlier runs' answers for the fixture's origin go (Chromium keeps them in the test profile).
        engine.setContentSetting(.notifications, origin: origin, value: .default, profile: .shared)
        let poster = SiteNotificationPoster.shared
        var posted: [SiteNotificationPoster.Content] = []
        var removed: [String] = []
        poster.testDeliver = { posted.append($0); return true }
        poster.testRemoved = { removed += $0 }
        let setting = app.notificationSetting
        ctx.onCleanup {
          poster.testDeliver = nil
          poster.testRemoved = nil
          app.notificationSetting = setting
          engine.setContentSetting(.notifications, origin: origin, value: .default, profile: .shared)
        }

        // Steps in the system log too (a VM run's app that ends early leaves no results).
        @MainActor func step(_ what: String) { ctx.log(what); NSLog("Dew E2E notifications: %@", what) }
        let (tab, b) = try await Self.open(ctx, app, d, w, "/agent/permissions.html")
        ctx.expectEqual(b.pageEngine, .webkit, "listed: a WebKit page")
        let page = try ctx.unwrap(b as? WebKitBrowserHandle, "the WebKit page")
        step("the WebKit page is open")
        @MainActor func questions() -> [(ModalPresenter, ModalPresenter.Modal)] {
          ModalCards.allPresenters(app).flatMap { presenter in  // every list: each window's, each page's
            presenter.all.filter { $0.isPermissionPrompt && presenter.asker(of: $0) == tab.id }.map { (presenter, $0) }
          }
        }
        @MainActor func answer(_ decision: PermissionDecision, remember: Bool) throws {
          let (presenter, modal) = try ctx.unwrap(questions().last, "the question")
          guard case .permission(let request, _) = modal else { try ctx.fail("not a permission question: \(modal.id)") }
          ctx.expectEqual(request.kinds, [.notifications], "a notifications question")
          request.respond(decision, remember: remember)
          presenter.remove(id: modal.id)
        }
        // WebKit asks only with a user gesture; its scripts have one.
        @MainActor func ask() async throws {
          _ = try await ctx.js(b, "delete __answers.notify, document.getElementById('notify').click(), 1", userGesture: true)
        }
        @MainActor func asked(_ what: String) async throws {
          guard await ctx.poll(timeout: 5, { questions().count == 1 }) else {
            let heard = try? await ctx.js(b, "String(__answers.notify) + ', ' + Notification.permission").string
            try ctx.fail("\(what): \(questions().count) questions; the page heard \(heard ?? "?")")
          }
        }
        @MainActor func permission() async throws -> String? { try await ctx.js(b, "Notification.permission").string }
        ctx.onCleanup {
          for (presenter, modal) in questions() {
            if case .permission(let r, _) = modal { r.respond(.dismiss, remember: false) }
            presenter.remove(id: modal.id)
          }
        }

        ctx.expectEqual(try await permission(), "default", "nothing decided: default")
        // Not now (Don't allow without Remember): the page hears "denied", nothing is kept, and it may ask again.
        try await ask()
        try await asked("the WebKit page asks on Dew's card")
        await Self.captureBoth(ctx, app, w, "notifications-card")
        try answer(.deny, remember: false)
        try await ctx.waitForJS(b, "__answers.notify === 'denied'", timeout: 5)
        try await ctx.waitForJS(b, "Notification.permission === 'default'", timeout: 3)
        let kept = engine.contentSetting(.notifications, origin: origin, profile: .shared)
        ctx.expect(kept == .ask || kept == .default, "nothing kept (Chrome's default: ask)", "\(kept)")
        try await ask()
        try await asked("asked again after Don't allow without Remember")
        // Don't allow with Remember: kept as Chromium's block, so the site isn't asked again.
        try answer(.deny, remember: true)
        try await ctx.waitForJS(b, "__answers.notify === 'denied'", timeout: 5)
        ctx.expectEqual(engine.contentSetting(.notifications, origin: origin, profile: .shared), .block, "kept for the site, in Chromium's settings")
        ctx.expectEqual(try await permission(), "denied", "denied")
        try await ask()
        try await ctx.waitForJS(b, "__answers.notify === 'denied'", timeout: 5)
        ctx.expect(questions().isEmpty, "not asked again")
        step("asked, Not now, Don't allow kept")
        // A Chromium page of the same site hears the same.
        let twin = try await ctx.workspace(d, "Chromium twin", tree: [("t", [])], urls: [try ctx.fixture("/agent/permissions.html")])
        let twinTab = try ctx.unwrap(UUID(uuidString: try ctx.unwrap(twin["t"], "twin")).flatMap { app.library.tab(withID: $0) }, "twin tab")
        try await ctx.clickRow(d, w, twin["t"])
        let twinB = try await ctx.readyBrowser(d, w, twin["t"], fixtureReady: false, timeout: 30)
        let twinURL = try ctx.unwrap(twinB.state.url, "twin url")
        _ = twinURL
        // The person's "Try in Chromium": the rest of the visit stays there.
        app.runtime.webKitRouting.tryIn(twinTab, .chromium)
        @MainActor func chromiumTwin() throws -> any BrowserHandle {
          try ctx.unwrap(app.runtime.browser(for: twinTab).flatMap { $0.pageEngine == .chromium ? $0 : nil }, "the Chromium twin")
        }
        try await ctx.waitUntil("the twin is a Chromium page that loaded", timeout: 20) {
          guard let c = try? chromiumTwin() else { return false }
          return (try? await c.evaluateJavaScript("document.readyState === 'complete' && typeof __answers === 'object'")) == "true"
        }
        let chromium = try chromiumTwin()
        ctx.expectEqual(try await ctx.js(chromium, "Notification.permission").string, "denied", "the Chromium page of the site: denied too")

        // Website settings back to "Ask": the WebKit page hears "default" at once (no reload).
        engine.setContentSetting(.notifications, origin: origin, value: .default, profile: .shared)
        try await ctx.waitForJS(b, "Notification.permission === 'default'", timeout: 3)
        // Profiles don't share WebKit's permission list: a private page of the site, open before the shared page's Allow,
        // stays "default" through it and the shared page's navigations; an isolated profile's page of the site (nothing
        // decided there) navigating leaves the shared page granted, its notifications shown (below).
        let webKit = try ctx.unwrap(app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
        let probe = E2EBrowserProbe(name: "other profiles")
        let profileTag = "e2e-notifications-" + UUID().uuidString.prefix(8).lowercased()
        @MainActor func otherPage(_ profile: ProfileKind) async throws -> any BrowserHandle {
          let other = webKit.createBrowser(BrowserConfig(initialURL: nil, profile: profile, engine: .webkit))
          other.delegate = probe  // its navigations go through the policy, as a tab's do
          ctx.onCleanup { other.close(force: true) }
          other.load(try ctx.fixture("/agent/permissions.html"))
          try await ctx.waitForJS(other, "document.readyState === 'complete' && typeof __answers === 'object'", timeout: 15)
          return other
        }
        let privatePage = try await otherPage(.incognito(id: profileTag))
        ctx.expectEqual(try await ctx.js(privatePage, "Notification.permission").string, "default", "a private page of the site: default")
        // Back to the page; Allow: kept (Chrome has no one-time notification grant), and the Chromium page has it too.
        app.goToTab(tab.id)
        try await ctx.waitUntil("back on the page", timeout: 5) { app.library.currentWorkspace === tab.workspace }
        try await ask()
        try await asked("asked after Website settings' Ask")
        try answer(.allow, remember: false)
        try await ctx.waitForJS(b, "__answers.notify === 'granted' && Notification.permission === 'granted'", timeout: 5)
        ctx.expectEqual(engine.contentSetting(.notifications, origin: origin, profile: .shared), .allow, "Allow is kept")
        try await ctx.waitForJS(chromium, "Notification.permission === 'granted'", timeout: 5)

        ctx.expectEqual(try await ctx.js(privatePage, "Notification.permission").string, "default",
                        "the private page: still default after the shared page's Allow")
        _ = try await ctx.js(b, "window.__before = 1")
        app.runtime.reload(tab)
        try await ctx.waitForJS(b, "!window.__before && typeof __answers === 'object' && document.readyState === 'complete'", timeout: 10)
        ctx.expectEqual(try await permission(), "granted", "the reloaded shared page: granted")
        _ = await ctx.poll(timeout: 0.5) { (try? await ctx.js(privatePage, "Notification.permission"))?.string.map { $0 != "default" } == true }
        ctx.expectEqual(try await ctx.js(privatePage, "Notification.permission").string, "default",
                        "the private page: still default after the shared page navigated")
        let isolatedPage = try await otherPage(.isolated(id: profileTag))
        ctx.expectEqual(try await ctx.js(isolatedPage, "Notification.permission").string, "default", "an isolated profile's page: its own (nothing)")
        _ = await ctx.poll(timeout: 0.5) { (try? await permission()).map { $0 != "granted" } == true }
        ctx.expectEqual(try await permission(), "granted", "the shared page: still granted after the isolated page navigated")
        step("profiles apart")

        step("allowed")
        // A notification: posted as Dew with the site under its title, and the page hears show.
        _ = try await ctx.js(b, """
          (() => { window.__events = []; window.__n = new Notification('Dew E2E', { body: 'From a WebKit page', tag: 'e2e' });
          ['show', 'click', 'close', 'error'].forEach(k => __n['on' + k] = () => __events.push(k)); return 1 })()
          """)
        try await ctx.waitForJS(b, "__events.includes('show')", timeout: 5)
        step("shown")
        let first = try ctx.unwrap(posted.last, "posted")
        ctx.expectEqual(first.title, "Dew E2E", "title")
        ctx.expectEqual(first.site, origin.host, "the site under the title")
        ctx.expectEqual(first.body, "From a WebKit page", "body")
        // The same tag replaces it: one banner (the same identifier), and the first hears close.
        _ = try await ctx.js(b, """
          (() => { window.__m = new Notification('Dew E2E again', { tag: 'e2e' });
          ['show', 'click', 'close'].forEach(k => __m['on' + k] = () => __events.push(k + '2')); return 1 })()
          """)
        try await ctx.waitForJS(b, "__events.includes('show2') && __events.includes('close')", timeout: 5)
        let second = try ctx.unwrap(posted.last, "posted again")
        ctx.expectEqual(second.identifier, first.identifier, "a tag's notification replaces its banner")

        // A click from another workspace: Dew shows the page, which hears click.
        _ = try await ctx.workspace(d, "Elsewhere", tree: [("o", [])])
        try await ctx.waitUntil("another workspace is current", timeout: 5) { app.library.currentWorkspace !== tab.workspace }
        poster.clicked(second.identifier)
        try await ctx.waitUntil("the click shows the page's workspace", timeout: 5) { app.library.currentWorkspace === tab.workspace }
        try await ctx.waitForJS(b, "__events.includes('click2')", timeout: 5)
        let firstClicked = try await ctx.js(b, "__events.includes('click')").bool
        ctx.expectEqual(firstClicked, false, "only the clicked one hears it")

        // The page's close() takes its banner off.
        _ = try await ctx.js(b, "(() => { window.__k = new Notification('to close'); __k.onshow = () => { __events.push('show3'); __k.close() }; return 1 })()")
        try await ctx.waitForJS(b, "__events.includes('show3')", timeout: 5)
        let third = try ctx.unwrap(posted.last, "the third")
        try await ctx.waitUntil("close() takes the banner off", timeout: 3) { removed.contains(third.identifier) }

        WebKitNotifications.shared.e2eTrace = []
        ctx.onCleanup {
          ctx.log("folder-store path: " + (WebKitNotifications.shared.e2eTrace ?? []).joined(separator: "; "))
          WebKitNotifications.shared.e2eTrace = nil
        }
        // A service worker's notification (`registration.showNotification`): posted for the site's profile; a click runs
        // the worker's notificationclick.
        _ = try await ctx.js(b, """
          (() => { window.__sw = []; navigator.serviceWorker.onmessage = e => __sw.push(e.data);
          navigator.serviceWorker.register('/agent/notify-sw.js').then(() => navigator.serviceWorker.ready)
            .then(r => r.showNotification('Dew E2E worker', { body: 'From a service worker' }))
            .then(() => __sw.push('shown'), e => __sw.push('error ' + e)); return 1 })()
          """)
        try await ctx.waitForJS(b, "__sw.includes('shown')", timeout: 10)
        try await ctx.waitUntil("the worker's notification is posted", timeout: 5) { posted.last?.title == "Dew E2E worker" }
        let worker = try ctx.unwrap(posted.last, "the worker's")
        // `registration.getNotifications()`: a store made from the app group's folder shows its workers' notifications
        // through its delegate, which lists them (`FolderStoreDelegate`).
        _ = try await ctx.js(b, "(navigator.serviceWorker.ready.then(r => r.getNotifications()).then(n => __sw.push('listed ' + n.length)), 1)")
        let listed = try await ctx.waitForJS(b, "__sw.find(m => String(m).startsWith('listed'))", timeout: 5).string ?? ""
        let webKitEngine = try ctx.unwrap(engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
        if case .folder = webKitEngine.storePlace(for: .shared) {
          ctx.expectEqual(listed, "listed 1", "the worker lists its notification")
        } else {
          ctx.log("identifier store: the worker's getNotifications() \(listed)")
        }
        poster.clicked(worker.identifier)
        try await ctx.waitForJS(b, "__sw.includes('swclick')", timeout: 5)
        // Its click opening a window (`clients.openWindow`, the data store's delegate): a new page in the profile.
        let openPath = "/nav/a.html"
        _ = try await ctx.js(b, "(navigator.serviceWorker.ready.then(r => r.showNotification('Dew E2E opens', { data: { open: '\(openPath)?sw=1' } })).then(() => __sw.push('shown2')), 1)")
        try await ctx.waitForJS(b, "__sw.includes('shown2')", timeout: 10)
        try await ctx.waitUntil("the opening one is posted", timeout: 5) { posted.last?.title == "Dew E2E opens" }
        poster.clicked(try ctx.unwrap(posted.last, "the opening one").identifier)
        try await ctx.waitUntil("the worker's openWindow opens a page", timeout: 10) {
          app.library.allTabs.contains { $0.url?.path == openPath && $0.url?.query == "sw=1" }
        }
        // What the worker's promise got (a window client, or null for a page its scope doesn't cover), for the log.
        _ = await ctx.poll(timeout: 5) { (try? await b.evaluateJavaScript("__sw.some(m => m.startsWith('opened'))")) == "true" }
        ctx.log("the worker heard: " + ((try? await ctx.js(b, "__sw.join(', ')").string) ?? "?"))

        // "Current workspace only": in another workspace the page is muted, drops it and badges its workspace.
        app.notificationSetting = .currentWorkspace
        _ = try await ctx.workspace(d, "Elsewhere again", tree: [("o", [])])
        try await ctx.waitUntil("the page is muted", timeout: 5) { page.notificationsMuted }
        let before = posted.count
        let workspace = try ctx.unwrap(tab.workspace, "the page's workspace")
        _ = try await ctx.js(b, "(new Notification('muted'), 1)")
        try await ctx.waitUntil("the dropped notification badges its workspace", timeout: 5) { workspace.showBadge }
        ctx.expectEqual(posted.count, before, "nothing posted while muted")
        // Its service worker's too: every open page of the site in the profile is muted.
        workspace.showBadge = false
        _ = try await ctx.js(b, "(navigator.serviceWorker.ready.then(r => r.showNotification('muted worker')).then(() => __sw.push('muted shown')), 1)")
        try await ctx.waitForJS(b, "__sw.includes('muted shown')", timeout: 10)
        try await ctx.waitUntil("the dropped worker notification badges its workspace", timeout: 5) { workspace.showBadge }
        ctx.expectEqual(posted.count, before, "nothing posted for a muted page's worker")
      }

      // `--settled` on a WebKit page: over its DevTools (`WebKitDevTools`), with requests from resource timing (it has no
      // `Network` events).
      s.test("dew --settled on a WebKit page: a quiet page settles at once, one changing for 1.5 s is waited for, reload --settled settles",
             timeout: 180, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        let (tab, b) = try await Self.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "settled"])
        ctx.expectEqual(b.pageEngine, .webkit, "the listed page is in WebKit")
        try await ctx.waitUntil("the WebKit page shows", timeout: 15) {
          !b.state.isLoading && !b.state.awaitsFirstDraw && app.runtime.shownView(for: tab) === b.view
        }
        let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
        let (dew, _) = try await UISuites().dewTool(ctx, delegate)
        let (said, _) = try await UISuites().dewTool(ctx, delegate, json: false)
        let id = tab.id.uuidString
        func report(_ result: UISuites.DewResult, in key: String? = nil) -> [String: Any] {
          let json = result.json as? [String: Any] ?? [:]
          return key.map { json[$0] as? [String: Any] ?? [:] } ?? json
        }

        // Quiet: settles at once (on main it sat out 10 s and said "no frame drawn"), and says what it can't see.
        let text = await said(["wait", "--settled", "--tab", id])
        ctx.log("dew wait --settled on a WebKit page: exit \(text.status): \(text.stdout) \(text.stderr)")
        let began = Date()
        let quiet = await dew(["wait", "--settled", "--tab", id])
        let took = Date().timeIntervalSince(began)
        ctx.expect(quiet.status == 0 && report(quiet)["settled"] as? Bool == true && took < 3,
                   "a quiet WebKit page settles at once", "exit \(quiet.status) after \(took) s: \(quiet.stdout) \(quiet.stderr)")
        ctx.expectEqual(report(quiet)["unseen"] as? [String], ["requests still running", "layout shifts"], "it says what it can't watch on WebKit")
        ctx.expect(text.stdout.contains("on a WebKit page, requests still running and layout shifts aren't seen"), "and says it in the text", text.stdout)

        // Changing for 1.5 s: waited for, not called quiet early.
        let started = await dew(["js", "(() => { const t = setInterval(() => document.body.insertAdjacentHTML('beforeend', '<i>.</i>'), 50); setTimeout(() => clearInterval(t), 1500); return 1 })()", "--tab", id])
        ctx.expectEqual(started.status, 0, "dew js starts the changes on the WebKit page")
        let changing = await dew(["wait", "--settled", "--tab", id])
        let waited = report(changing)
        ctx.log("dew wait --settled while the page changes: exit \(changing.status): \(changing.stdout) \(changing.stderr)")
        ctx.expect(changing.status == 0 && (waited["ms"] as? Int ?? 0) >= 1200 && (waited["mutations"] as? Int ?? 0) >= 10,
                   "a WebKit page changing for 1.5 s is waited for", "exit \(changing.status): \(changing.stdout) \(changing.stderr)")

        // Navigation: reload --settled waits for the load, then the page settles.
        let reloaded = await dew(["reload", "--settled", "--tab", id])
        ctx.log("dew reload --settled on a WebKit page: exit \(reloaded.status): \(reloaded.stdout) \(reloaded.stderr)")
        ctx.expect(reloaded.status == 0 && report(reloaded, in: "settled")["settled"] as? Bool == true,
                   "dew reload --settled settles a WebKit page", "exit \(reloaded.status): \(reloaded.stdout) \(reloaded.stderr)")

        // A strict Content Security Policy (no 'unsafe-eval', as the DRM sites send): Dew's world still looks, waits for
        // what the page's own script changes for 2 s from its load, and counts the request that finished meanwhile.
        let strict = try ctx.unwrap(ctx.fixtures, "fixtures").url("/drm/csp.html", ["n": "settled"])
        let navigated = await dew(["navigate", strict.absoluteString, "--settled", "--tab", id])
        let underCSP = report(navigated, in: "settled")
        ctx.log("dew navigate --settled to a strict-CSP WebKit page: exit \(navigated.status): \(navigated.stdout) \(navigated.stderr)")
        ctx.expect(navigated.status == 0 && underCSP["settled"] as? Bool == true && (underCSP["ms"] as? Int ?? 0) >= 1000
                     && (underCSP["mutations"] as? Int ?? 0) >= 10 && (underCSP["requests"] as? Int ?? 0) >= 1,
                   "dew navigate --settled waits for a strict-CSP WebKit page's changes and counts its finished request", "exit \(navigated.status): \(navigated.stdout) \(navigated.stderr)")
        ctx.expectEqual(b.pageEngine, .webkit, "the strict-CSP page is in WebKit")
        try await ctx.waitUntil("the strict-CSP page's script is done", timeout: 5) { b.state.title.hasSuffix("done") }
        ctx.expectEqual(b.state.title, "DRM CSP: eval refused, done", "the page's policy refuses eval, so the wait didn't need it")
      }

      s.test("a hidden WebKit page freed in place comes back with its history, zoom and Light/Dark in the same page; a navigation while freed goes on top of its history; a page with an opener isn't freed",
             timeout: 150, requires: web) { ctx in
        let (app, d, w) = try await Self.setUp(ctx, on: true)
        guard app.runtime.keepsHistoryWhenFreeing else { try ctx.envBlocked("this engine can't free pages in place") }
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        let tree = try await ctx.workspace(d, "WebKit freed", tree: [("page", []), ("other", [])],
                                           urls: [f.url("/drm/plain.html", ["n": "wkd-a"]), f.url("/nav/a.html", ["n": "wkd-other"], alt: true)])
        try await ctx.clickRow(d, w, tree["page"])
        let b = try await ctx.readyBrowser(d, w, tree["page"], fixtureReady: false, timeout: 30)
        let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap { app.library.tab(withID: $0) }, "page tab")
        let page = try ctx.unwrap(b as? WebKitBrowserHandle, "a WebKit page")
        b.load(f.url("/drm/plain.html", ["n": "wkd-b"]))
        try await ctx.waitUntil("its second page", timeout: 15) { b.state.url?.query()?.contains("wkd-b") == true && !b.state.isLoading }
        b.setZoomLevel(1)
        let appearance = page.webView.appearance?.name
        // TabRuntime never frees a shown page (`discard` refuses before asking the page).
        ctx.expect(!app.runtime.discard(tab), "a shown page is never freed")

        @MainActor func free() async throws {
          try await ctx.clickRow(d, w, tree["other"])
          _ = try await ctx.readyBrowser(d, w, tree["other"], fixtureReady: false, timeout: 30)
          try await ctx.waitUntil("the page is hidden", timeout: 5) { !app.runtime.visibleTabIDs.contains(tab.id) && !b.state.isLoading }
          ctx.expect(app.runtime.discard(tab), "the hidden WebKit page is freed in place")
          ctx.expect(tab.liveState.isDiscarded && tab.liveState.loadState == .notLoaded, "shown as unloaded")
          ctx.expect(app.runtime.browser(for: tab) === b, "the same page")
          ctx.expect(page.webView.url == nil, "its document went (a new, empty web view)")
          ctx.expect(b.state.canGoBack, "Dew keeps its history meanwhile")
        }
        try await free()
        try await ctx.clickRow(d, w, tree["page"])
        try await ctx.waitUntil("it loads again where it was", timeout: 20) {
          !tab.liveState.isDiscarded && b.state.url?.query()?.contains("wkd-b") == true && !b.state.isLoading
        }
        ctx.expect(app.runtime.browser(for: tab) === b, "in the same page")
        // `dew`'s page commands reach the new web view (`WebKitDevTools`), not the one that went.
        let frames = try await b.devToolsMethod("Page.getFrameTree", params: [:])
        ctx.expect(frames.contains("wkd-b"), "its frame tree is the new web view's", frames)
        let search = try await b.devToolsMethod("Runtime.evaluate", params: ["expression": "location.search", "returnByValue": true])
        ctx.expect(search.contains("wkd-b"), "a script runs in the new web view", search)
        ctx.expect(b.state.canGoBack, "its history came back")
        ctx.expectEqual(b.state.zoomLevel, 1, "Dew's zoom for it stays")
        ctx.expect(abs(page.webView.pageZoom - 1.2) < 0.001, "and the new web view has it", "\(page.webView.pageZoom)")
        ctx.expectEqual(page.webView.appearance?.name, appearance, "its Light / Dark stays Dew's, not the window's")

        // Freed again, then navigated while hidden (a pinned page sent home, `dew navigate`, a link from another app): the
        // load goes on top of its history.
        try await free()
        b.load(f.url("/drm/plain.html", ["n": "wkd-c"]))
        ctx.expect(!b.state.isDiscarded, "a load brings the freed page back")
        try await ctx.waitUntil("the new page, still hidden", timeout: 20) { b.state.url?.query()?.contains("wkd-c") == true && !b.state.isLoading }
        // Freed again before it ever showed: its paint check never answered, and nothing it left keeps that web view.
        weak var committed = page.webView
        try await free()
        try await ctx.waitUntil("the web view it loaded in goes once freed", timeout: 10) { committed == nil }
        try await ctx.clickRow(d, w, tree["page"])
        try await ctx.waitUntil("the new page", timeout: 20) {
          !tab.liveState.isDiscarded && b.state.url?.query()?.contains("wkd-c") == true && !b.state.isLoading
        }
        app.runtime.goBack(tab)
        try await ctx.waitUntil("Back goes to the page it was on", timeout: 15) {
          b.state.url?.query()?.contains("wkd-b") == true && !b.state.isLoading
        }

        // A page made for an opener (`window.open`, a target=_blank link) keeps its relation: never freed in place.
        let engine = try ctx.unwrap(app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
        let child = engine.makePage(configuration: page.webView.configuration, config: BrowserConfig(initialURL: nil, profile: .shared), opener: page)
        ctx.onCleanup { child.close(force: true) }
        ctx.expect(!child.discard(), "a page with an opener isn't freed")
      }

    }, E2ESuite("webkit-routing-perf", explicitOnly: true) { s in
      // A timing bar, so its own suite: the hosts run a suite named for perf alone, never beside other runs or in
      // background mode, whose costs would be the test's and not the matcher's.
      s.summary = "The WebKit routing matcher's speed: p99 of a lookup on 10,000 URLs, against the shipped list and 500 more rules."
      // The bar is 10 µs in an optimized build (ReleaseE2E: p99 1.3-1.5 µs on an M1). A Debug build (-Onone, what most
      // runs use) walks the host byte by byte about 5x slower: a 200-byte host (the long URLs below, a sixth of them)
      // takes 6-11 µs on every lookup, so the p99 is that steady cost, not noise, and sat right at 10 µs. Debug's bar
      // is 15 µs: the slowest Debug p99 measured on the test Macs was 11 µs (most are 6-9), and a lookup made three
      // times slower measures 21-23 µs. A second check doesn't depend on the machine: 500 more rules mustn't make a
      // lookup slower (it is a few hash probes, whatever the list's size), so the bigger list's p99 must stay under
      // twice the shipped list's.
      s.test("the matcher: p99 under 10 µs (15 in Debug) on 10,000 URLs, the shipped list and 500 more rules", timeout: 120, requires: [.realEngine]) { ctx in
        let optimized = !_isDebugAssertConfiguration()
        let limit = optimized ? 10 : 15
        var rules = DRMRouteList.rules
        for i in 0..<500 {
          rules.append(DRMRouteRule(host: "svc\(i).example\(i % 7).tv", match: .suffix, pathPrefix: i % 3 == 0 ? "/watch/" : nil, service: "S\(i)"))
        }
        let built = Date()
        let big = DRMRouteMatcher(rules: rules)
        ctx.metric("webkit_routing.matcher_build_ms", Date().timeIntervalSince(built) * 1000, unit: "ms")
        var urls: [URL] = []
        let long = String(repeating: "a", count: 60)
        for i in 0..<10_000 {
          switch i % 6 {
          case 0: urls.append(URL(string: "https://www.netflix.com/watch/\(i)")!)
          case 1: urls.append(URL(string: "https://www.amazon.de/dp/\(i)")!)
          case 2: urls.append(URL(string: "https://notnetflix.com/\(i)")!)
          case 3: urls.append(URL(string: "https://\(long).\(long).\(long).b.example\(i % 7).tv/watch/x\(i)")!)
          case 4: urls.append(URL(string: "https://news.example.org/a/\(i)?q=1#f")!)
          default: urls.append(URL(string: "https://svc\(i % 500).example\(i % 7).tv/watch/\(i)")!)
          }
        }
        let lists = [("shipped", DRMRouteMatcher.shipped), ("shipped+500", big)]
        // A round of each list warms the caches, then three of each are timed, the lists taking turns, so a stall or a
        // move to a slower core lands on both rather than on one list's rounds. Each figure is the median round's, so
        // one round a burst of other work lands in doesn't decide it.
        var rounds = [[(p50: Double, p95: Double, p99: Double, max: Double)]](repeating: [], count: lists.count)
        var hits = [Int](repeating: 0, count: lists.count)
        var ns: [UInt64] = []
        ns.reserveCapacity(urls.count)
        for round in 0..<4 {
          for (i, (_, matcher)) in lists.enumerated() {
            ns.removeAll(keepingCapacity: true)
            hits[i] = 0
            for url in urls {
              let t0 = DispatchTime.now().uptimeNanoseconds
              if matcher.match(url) != nil { hits[i] += 1 }
              ns.append(DispatchTime.now().uptimeNanoseconds - t0)
            }
            guard round > 0 else { continue }
            ns.sort()
            func p(_ q: Double) -> Double { Double(ns[min(ns.count - 1, Int(Double(ns.count) * q))]) / 1000 }
            rounds[i].append((p(0.5), p(0.95), p(0.99), Double(ns.last!) / 1000))
          }
        }
        var p99s: [String: Double] = [:]
        for (i, (name, _)) in lists.enumerated() {
          func median(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
          let (p50, p95, p99) = (median(rounds[i].map(\.p50)), median(rounds[i].map(\.p95)), median(rounds[i].map(\.p99)))
          p99s[name] = p99
          ctx.log("matcher \(name) (\(optimized ? "optimized" : "Debug")): \(urls.count) lookups, \(hits[i]) hits, p50 \(p50) µs, p95 \(p95) µs, p99 \(p99) µs (rounds \(rounds[i].map(\.p99))), max \(rounds[i].map(\.max).max()!) µs")
          ctx.metric("webkit_routing.matcher_\(name)_p50_us", p50, unit: "us")
          ctx.metric("webkit_routing.matcher_\(name)_p95_us", p95, unit: "us")
          ctx.metric("webkit_routing.matcher_\(name)_p99_us", p99, unit: "us")
          ctx.expect(p99 < Double(limit), "\(name): p99 < \(limit) µs", "\(p99) µs")
        }
        let (small, large) = (p99s["shipped"]!, p99s["shipped+500"]!)
        ctx.expect(large < 2 * small, "500 more rules don't slow a lookup: p99 under twice the shipped list's", "\(large) µs against \(small) µs")
      }
    }]
  }

  /// The page `id` of a workspace `ctx.workspace` made (a listed page: WebKit), shown, its document in and drawn.
  @MainActor static func shown(_ ctx: E2EContext, _ app: AppState, _ d: any E2EShellDriving, _ w: NSWindow, _ id: String) async throws -> any BrowserHandle {
    try await ctx.clickRow(d, w, id)
    let k = try await ctx.readyBrowser(d, w, id, fixtureReady: false, timeout: 30)
    ctx.expectEqual(k.pageEngine, .webkit, "the listed page is in WebKit")
    let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
    try await ctx.waitUntil("the WebKit page shows", timeout: 15) {
      !k.state.isLoading && !k.state.awaitsFirstDraw && app.runtime.shownView(for: tab) === k.view
    }
    try await ctx.waitForJS(k, "window.__ready === true", timeout: 15)
    return k
  }

  // MARK: Helpers

  /// The app, the shell and its window, with the fixture server's primary origin listed for this test and the switch as
  /// `on` says (nil: as it is). Both put back afterwards.
  @MainActor static func setUp(_ ctx: E2EContext, on: Bool?) async throws -> (AppState, any E2EShellDriving, NSWindow) {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let base = try ctx.fixture("/")
    let host = try ctx.unwrap(base.host, "fixture host") + ":" + String(try ctx.unwrap(base.port, "fixture port"))
    DRMRouteMatcher.e2eHosts = [host]
    let was = app.preferences.playProtectedVideoWithWebKit
    if let on { setSwitch(app, on) }
    let routing = app.runtime.webKitRouting
    let otherBrowserID = Self.otherBrowserID
    let (openInApp, isInstalled, defaultBrowser) = (routing.openInApp, routing.isInstalled, routing.defaultBrowser)
    // The second browser doesn't depend on what the test Mac has: only Brave, and Safari the default.
    routing.isInstalled = { $0 == otherBrowserID }
    routing.defaultBrowser = { WebKitRouting.safariBundleID }
    ctx.onCleanup {
      DRMRouteMatcher.e2eHosts = []
      setSwitch(app, was)
      (routing.openInApp, routing.isInstalled, routing.defaultBrowser) = (openInApp, isInstalled, defaultBrowser)
    }
    return (app, d, w)
  }

  // MARK: Third-party cookies

  /// A WebKit page of the fixture's site (127.0.0.1) embedding the other host's frame (localhost: another site), the
  /// frame's site holding its own cookie `tpc=1` as a site the person signed in to does, Third-party cookies off. WebKit
  /// asks Dew about a frame's request only for a site the person used directly (`useDirectly`, which WebKit logs from a
  /// person's own clicks on that site's page).
  @MainActor final class CookiePage {
    let ctx: E2EContext, app: AppState, w: NSWindow, tab: BrowserTab, page: WebKitBrowserHandle, engine: WebKitBrowserEngine
    let top: URL, frameSite: URL
    init(ctx: E2EContext, app: AppState, w: NSWindow, tab: BrowserTab, page: WebKitBrowserHandle, engine: WebKitBrowserEngine,
         top: URL, frameSite: URL) {
      (self.ctx, self.app, self.w, self.tab, self.page, self.engine, self.top, self.frameSite) = (ctx, app, w, tab, page, engine, top, frameSite)
    }

    struct Frame: CustomStringConvertible {
      var cookie: Bool, names: [String], has: String
      var description: String { "cookie \(cookie), names \(names), hasStorageAccess \(has)" }
    }

    /// The frame's answer to `cmd` ("read", "write"), read in the top page.
    func frame(_ cmd: String) async throws -> Frame {
      let json = try await ctx.js(page, "ask('\(cmd)')").string ?? "{}"
      let o = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
      return Frame(cookie: o["cookie"] as? Bool ?? false, names: o["names"] as? [String] ?? [], has: "\(o["has"] ?? "-")")
    }

    /// The page again, from a new document (`__old` marks the one before), its frame loaded.
    func reload() async throws {
      _ = try await ctx.js(page, "window.__old = true")
      page.reload(ignoringCache: false)
      try await ctx.waitForJS(page, "!window.__old && typeof ask === 'function' && document.readyState === 'complete'", timeout: 15)
      _ = try await ctx.js(page, "frameReady.then(() => true)")
    }

    /// WebKit's record of the person using the frame's site as a page (its click on that site): the test's stand-in for
    /// a visit with clicks, which a background run can't make.
    func useDirectly() async throws {
      let store = engine.store(for: .shared)
      let log = NSSelectorFromString("_logUserInteraction:completionHandler:")
      try ctx.require(store.responds(to: log), "WebKit can log a site's use")
      typealias Log = @convention(c) (AnyObject, Selector, NSURL, @escaping @convention(block) () -> Void) -> Void
      await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        unsafeBitCast(store.method(for: log), to: Log.self)(store, log, frameSite as NSURL) { done.resume() }
      }
    }

    /// WebKit still keeps a record (its grants, its mark as used) for the frame's site.
    func hasWebKitRecord() async -> Bool {
      let records = await engine.store(for: .shared).dataRecords(ofTypes: [WebKitBrowserEngine.trackingRecordType])
      return records.contains { $0.displayName == "localhost" }
    }

    struct Asked: CustomStringConvertible {
      var result: String, questions: Int, kinds: Set<PermissionKind>, pageHost: String?
      var description: String { "\(result), \(questions) question(s)" }
    }

    /// The frame asks for its cookies with a click of its own (WebKit asks only then; a script run in the frame has one).
    /// `answering`: the question's answer as its card's buttons give it (Always allow, Not now), nil when none is expected.
    /// `capture`: its card, shot in light and dark before it's answered.
    func requestStorageAccess(answering allow: Bool?, capture: String? = nil) async throws -> Asked {
      let info = try ctx.unwrap(await childFrame(), "the frame")
      let task = Task { @MainActor [page] () -> String in
        let r = try? await page.webView.callAsyncJavaScript(
          "try { await document.requestStorageAccess(); return 'ok' } catch (e) { return 'denied' }", arguments: [:], in: info,
          contentWorld: .page)
        return r as? String ?? "error"
      }
      var asked = Asked(result: "", questions: 0, kinds: [], pageHost: nil)
      if let allow {
        try await ctx.waitUntil("the question", timeout: 10) { !self.questions().isEmpty }
        asked.questions = questions().count
        let (presenter, modal) = try ctx.unwrap(questions().last, "the question")
        guard case .permission(let request, _) = modal else { try ctx.fail("not a permission question: \(modal.id)") }
        asked.kinds = request.kinds
        asked.pageHost = request.pageURL?.host()
        if let capture {
          try await ctx.waitUntil("its card shows", timeout: 5) { self.app.runtime.shownView(for: self.tab) != nil }
          await WebKitRoutingE2ESuites.captureLightAndDark(ctx, app, w, capture, rebuild: nil)
        }
        let answers = PromptCopy.permissionAnswers(canAllowOnce: request.canAllowOnce)
        ctx.log("answered: \(allow ? answers.allowTitle : answers.refuseTitle)")
        request.respond(allow ? .allow : answers.refusal, remember: answers.remember(allow: allow, toggle: false))
        presenter.remove(id: modal.id)
      } else {
        // None expected: WebKit or Dew answers by itself; a question that came up anyway is counted and turned down.
        _ = await ctx.poll(timeout: 2) { !self.questions().isEmpty }
        asked.questions = questions().count
        for (presenter, modal) in questions() {
          if case .permission(let r, _) = modal { r.dismissUnseen() }
          presenter.remove(id: modal.id)
        }
      }
      asked.result = await task.value
      return asked
    }

    func questions() -> [(ModalPresenter, ModalPresenter.Modal)] {
      ModalCards.allPresenters(app).flatMap { presenter in
        presenter.all.filter { $0.isPermissionPrompt && presenter.asker(of: $0) == tab.id }.map { (presenter, $0) }
      }
    }

    /// The page's one frame (WebKit's frame tree, a private call: no public one names a frame).
    private func childFrame() async -> WKFrameInfo? {
      let frames = NSSelectorFromString("_frames:")
      guard page.webView.responds(to: frames) else { return nil }
      typealias Frames = @convention(c) (AnyObject, Selector, @escaping @convention(block) (NSObject?) -> Void) -> Void
      let root = await withCheckedContinuation { (done: CheckedContinuation<WebKitFrameTree, Never>) in
        unsafeBitCast(page.webView.method(for: frames), to: Frames.self)(page.webView, frames) {
          done.resume(returning: WebKitFrameTree(root: $0))
        }
      }.root
      let child = (root?.value(forKey: "childFrames") as? [NSObject])?.first
      return child?.value(forKey: "info") as? WKFrameInfo
    }
  }

  @MainActor static func thirdPartyCookiePage(_ ctx: E2EContext, usedDirectly: Bool) async throws -> CookiePage {
    let (app, d, w) = try await setUp(ctx, on: true)
    let f = try ctx.unwrap(ctx.fixtures, "fixtures")
    var frame = URLComponents(url: f.url("/engine/tpc-frame.html", [:], alt: true), resolvingAgainstBaseURL: false)!
    frame.host = "localhost"
    let frameURL = try ctx.unwrap(frame.url, "the frame's address")
    var site = frame
    site.path = "/"
    site.queryItems = nil
    let frameSite = try ctx.unwrap(site.url, "the frame's site")
    let savedAllow = app.preferences.allowThirdPartyCookies
    let savedScheme = app.preferences.colorScheme
    app.setBoolPreference(.allowThirdPartyCookies, false)
    let (tab, b) = try await open(ctx, app, d, w, "/engine/tpc-top.html", query: ["frame": frameURL.absoluteString])
    ctx.expectEqual(b.pageEngine, .webkit, "listed: WebKit")
    let page = try ctx.unwrap(b as? WebKitBrowserHandle, "the WebKit page")
    let engine = try ctx.unwrap(app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
    ctx.onCleanup {
      app.modals.dismiss()
      app.preferences.colorScheme = savedScheme
      app.updatePalette()
      app.setBoolPreference(.allowThirdPartyCookies, savedAllow)
      engine.storageAccess.forget(.shared)  // its answers, saved in the run's data folder
    }
    // Nothing left from an earlier test: Dew's answers, and WebKit's records of sites used and of grants (a private type
    // `allWebsiteDataTypes` leaves out) with the cookies.
    engine.storageAccess.forget(.shared)
    await engine.store(for: .shared).removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes().union([WebKitBrowserEngine.trackingRecordType]),
                                                modifiedSince: .distantPast)
    // The frame's site's own cookie, as set when the person signed in there.
    let cookie = try ctx.unwrap(HTTPCookie(properties: [.domain: "localhost", .path: "/", .name: "tpc", .value: "1",
                                                        .expires: Date().addingTimeInterval(3600)]), "the cookie")
    await engine.store(for: .shared).httpCookieStore.setCookie(cookie)
    let c = CookiePage(ctx: ctx, app: app, w: w, tab: tab, page: page, engine: engine, top: try ctx.unwrap(b.state.url, "the page's address"),
                       frameSite: frameSite)
    if usedDirectly { try await c.useDirectly() }
    try await c.reload()
    return c
  }

  /// `window` captured in light and dark, at 1x and drawn at 2x. `rebuild`: a borderless window's content made again
  /// in each appearance (its background color is read once).
  @MainActor static func captureLightAndDark(_ ctx: E2EContext, _ app: AppState, _ window: NSWindow, _ name: String,
                                             rebuild: (() -> NSView)?) async {
    for dark in [false, true] {
      app.preferences.colorScheme = dark ? .dark : .light
      app.updatePalette()
      if let rebuild, let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) {
        window.appearance = appearance
        var built: NSView?
        appearance.performAsCurrentDrawingAppearance { built = rebuild() }
        window.contentView = built
      }
      window.contentView?.layoutSubtreeIfNeeded()
      _ = await ctx.poll(timeout: 2) {
        UISuites.hasAppearance(window, dark: dark) && (window.contentView.map { UISuites.layersAtRest(in: $0) } ?? true)
      }
      ctx.capture(window, "\(name)-\(dark ? "dark" : "light")")
      ctx.capture2x(rebuild != nil ? window.contentView : (window.contentView?.superview ?? window.contentView), "\(name)-\(dark ? "dark" : "light")-2x")
    }
    app.preferences.colorScheme = .light
    app.updatePalette()
  }

  /// Settings › Websites, in light and dark.
  @MainActor static func captureSettingsWebsites(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow, _ name: String) async {
    guard let env = app.commandSystem?.env else { return }
    env.modals.present(.accountPreferences(.websiteSettings(.settings)))
    _ = await ctx.poll(timeout: 5) { env.modals.modal == .accountPreferences(.websiteSettings(.settings)) }
    await captureLightAndDark(ctx, app, w, name, rebuild: nil)
    env.modals.dismiss()
  }

  /// The one other browser `setUp` says is installed ("Open in Brave").
  static let otherBrowserID = "com.brave.Browser"

  /// The switch, as Settings sets it (`AppState.preferenceDidChange`): Chromium's watch follows it.
  @MainActor static func setSwitch(_ app: AppState, _ on: Bool) {
    guard app.preferences.playProtectedVideoWithWebKit != on else { return }
    app.preferences.playProtectedVideoWithWebKit = on
    app.runtime.webKitRouting.settingChanged()
  }

  /// A new workspace with one page at fixture `path`, shown, loaded.
  @MainActor static func open(_ ctx: E2EContext, _ app: AppState, _ d: any E2EShellDriving, _ w: NSWindow, _ path: String,
                              query: [String: String] = [:], alt: Bool = false) async throws -> (BrowserTab, any BrowserHandle) {
    let f = try ctx.unwrap(ctx.fixtures, "fixtures")
    let url = f.url(path, query, alt: alt)
    let tree = try await ctx.workspace(d, "WebKit routing", tree: [("page", [])], urls: [url])
    let id = tree["page"]
    try await ctx.clickRow(d, w, id)
    let b = try await ctx.readyBrowser(d, w, id, fixtureReady: false, timeout: 30)
    let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page tab")
    return (tab, b)
  }

  // MARK: Downloads

  /// Downloads go to a fresh folder of the run's (never the person's Downloads), Rename downloads off (names checked);
  /// both put back after.
  @MainActor static func downloadsFolder(_ ctx: E2EContext, _ app: AppState) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "e2e-webkit-downloads-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let saved = app.preferences.downloadsFolder
    app.preferences.downloadsFolder = folder
    if let settings = try? E2EDew.backend(ctx).dewAgentSettings {
      let tidy = settings.ai.isSwitchedOn(.tidyDownloads)
      settings.ai.set(.tidyDownloads, on: false)
      ctx.onCleanup { settings.ai.set(.tidyDownloads, on: tidy) }
    }
    ctx.onCleanup {
      app.preferences.downloadsFolder = saved
      app.downloads.clearInactive()
      try? FileManager.default.removeItem(at: folder)
    }
    return folder
  }

  /// The download `start` begins, once complete in Dew's downloads list (`name`: the name it was offered).
  @MainActor static func download(_ ctx: E2EContext, _ app: AppState, _ name: String, start: () async throws -> Void) async throws -> DownloadEntry {
    let before = Set(app.downloads.entries.map(\.id))
    try await start()
    var entry: DownloadEntry?
    do {
      try await ctx.waitUntil("\(name) saved", timeout: 15) {
        entry = app.downloads.entries.first { !before.contains($0.id) && $0.source.originalName == name }
        return entry?.state == .completed
      }
    } catch {
      ctx.log("new downloads: \(app.downloads.entries.filter { !before.contains($0.id) }.map { "\($0.source.originalName) \($0.state)" })")
      throw error
    }
    return try ctx.unwrap(entry, name)
  }

  /// Saved as a Chromium page's download is: in the folder under `name`, no part left, Dew's toast, a WebKit download
  /// Dew knows `b`'s page for, quarantined by Dew (not WebKit's networking process) as a web download with the page in "Where from";
  /// the page didn't move.
  @MainActor static func expectSaved(_ ctx: E2EContext, _ entry: DownloadEntry, as name: String, in folder: URL, from b: any BrowserHandle,
                                     page: URL) throws {
    let file = folder.appendingPathComponent(name)
    ctx.expectEqual(entry.destination?.resolvingSymlinksInPath().path, file.resolvingSymlinksInPath().path, "saved in the folder as \(name)")
    ctx.expect(FileManager.default.fileExists(atPath: file.path), "\(name) is there")
    ctx.expect(!FileManager.default.fileExists(atPath: file.path + DownloadNaming.partialSuffix), "no part left")
    ctx.expect(entry.id > WebKitBrowserEngine.idBase, "a WebKit download", "\(entry.id)")
    ctx.expectEqual(entry.source.pageURL, page, "Dew knows the page it came from (its originating browser)")
    let app = (NSApp.delegate as? AppDelegate)?.appState
    ctx.expect(app?.toasts.toasts.contains { $0.id == "download.\(entry.id).done" } == true, "Download complete! shows")
    let quarantine = (try? file.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties ?? [:]
    let agent = quarantine["LSQuarantineAgentName"] as? String
    ctx.expect(agent != nil && agent != "com.apple.WebKit.Networking", "quarantined by Dew", agent ?? "no quarantine")
    ctx.expectEqual(quarantine["LSQuarantineType"] as? String, "LSQuarantineTypeWebDownload", "as a web download")
    let whereFrom = Self.whereFrom(file)
    ctx.expect(whereFrom.contains(page.absoluteString), "the page in Where from", "\(whereFrom)")
    ctx.expectEqual(b.state.url, page, "the page stayed")
  }

  /// A point on the link with id `id` (its start, at the page's zoom), in window coordinates.
  @MainActor static func linkPoint(_ ctx: E2EContext, _ b: any BrowserHandle, _ id: String) async throws -> NSPoint {
    let r = try await ctx.js(b, "(() => { const r = document.getElementById('\(id)').getBoundingClientRect(); return {x: r.left + 8, y: r.top + r.height / 2} })()")
    let zoom = pow(1.2, b.state.zoomLevel)
    let x = try ctx.unwrap(r["x"].double, "the link's box") * zoom, y = try ctx.unwrap(r["y"].double, "the link's box") * zoom
    let view = b.view
    return view.convert(NSPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y), to: nil)
  }

  /// What a folder subscriber heard of Finder's progress bars (`FinderDownloadProgress`): each file's events in order, and
  /// the last progress published for it (the one Finder would cancel).
  final class FinderBars: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String: [String]] = [:]
    private var bars: [String: Progress] = [:]
    func published(_ file: String, _ progress: Progress) { lock.withLock { log[file, default: []].append("published"); bars[file] = progress } }
    func unpublished(_ file: String) { lock.withLock { log[file, default: []].append("unpublished") } }
    func events(_ file: String) -> [String] { lock.withLock { log[file] ?? [] } }
    func progress(_ file: String) -> Progress? { lock.withLock { bars[file] } }
  }

  /// The Dock-bounce notices heard (`WebKitDownload.finishedNotice`), by the file's path.
  final class FinishedNotices: NSObject, @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    @objc func heard(_ note: Notification) {
      guard let path = note.object as? String else { return }
      lock.withLock { paths.append(URL(fileURLWithPath: path).resolvingSymlinksInPath().path) }
    }
    func count(_ file: URL) -> Int {
      let path = file.resolvingSymlinksInPath().path
      return lock.withLock { paths.filter { $0 == path }.count }
    }
    /// Heard once for `file` (the notice crosses the distributed center, so it's waited for), and not again.
    @MainActor func expectOne(_ ctx: E2EContext, for file: URL) async {
      _ = await ctx.poll(timeout: 3, interval: 0.05) { self.count(file) > 0 }
      _ = await ctx.poll(timeout: 0.3, interval: 0.05) { self.count(file) > 1 }
      ctx.expectEqual(count(file), 1, "the Dock bounces once for \(file.lastPathComponent)")
    }
  }

  /// A download the page starts with no click of a person's (a script's link click to an attachment).
  @MainActor static func startUnclicked(_ ctx: E2EContext, _ b: any BrowserHandle, _ name: String) async throws {
    let href = try ctx.fixture("/download/attachment", ["name": name, "size": "64"]).absoluteString
    _ = try await ctx.js(b, "(() => { const a = document.createElement('a'); a.href = \(quoted(href)); document.body.appendChild(a); a.click(); a.remove(); return true })()")
  }

  /// The page's questions up in any list (Download multiple files): each window's, and each page's own, where a site's
  /// question lives.
  @MainActor static func downloadQuestions(_ app: AppState, _ tab: BrowserTab) -> [(ModalPresenter, ModalPresenter.Modal)] {
    ModalCards.allPresenters(app).flatMap { presenter in
      presenter.all.filter { $0.isPermissionPrompt && presenter.asker(of: $0) == tab.id }.map { (presenter, $0) }
    }
  }

  /// Answers the page's question as its card's button does (`PromptCopy.permissionAnswers`: Always allow, or Not now) and
  /// takes it down; its kinds and the button's title.
  @MainActor static func answerDownloadQuestion(_ ctx: E2EContext, _ app: AppState, _ tab: BrowserTab, allow: Bool) throws
    -> (Set<PermissionKind>, String) {
    let (presenter, modal) = try ctx.unwrap(downloadQuestions(app, tab).last, "the question")
    guard case .permission(let request, _) = modal else { try ctx.fail("not a permission question: \(modal.id)") }
    let answers = PromptCopy.permissionAnswers(canAllowOnce: request.canAllowOnce)
    request.respond(allow ? .allow : answers.refusal, remember: answers.remember(allow: allow, toggle: false))
    presenter.remove(id: modal.id)
    return (request.kinds, allow ? answers.allowTitle : answers.refuseTitle)
  }

  /// Answers the page's question with `decision` as it is (`dew dialog`'s answers, which the card's buttons don't all send).
  @MainActor static func answerDownloadQuestion(_ ctx: E2EContext, _ app: AppState, _ tab: BrowserTab, decision: PermissionDecision,
                                                remember: Bool) throws -> Set<PermissionKind> {
    let (presenter, modal) = try ctx.unwrap(downloadQuestions(app, tab).last, "the question")
    guard case .permission(let request, _) = modal else { try ctx.fail("not a permission question: \(modal.id)") }
    request.respond(decision, remember: remember)
    presenter.remove(id: modal.id)
    return request.kinds
  }

  /// Another downloads page of the fixture's site in WebKit, loaded and showing.
  @MainActor static func openDownloadsPage(_ ctx: E2EContext, _ app: AppState, _ d: any E2EShellDriving, _ w: NSWindow,
                                           _ n: String) async throws -> (BrowserTab, any BrowserHandle) {
    let (tab, b) = try await open(ctx, app, d, w, "/downloads/", query: ["n": n])
    ctx.expectEqual(b.pageEngine, .webkit, "in WebKit")
    try await ctx.waitForJS(b, "window.__ready === true", timeout: 15)
    try await ctx.waitUntil("the page shows", timeout: 15) { !b.state.awaitsFirstDraw && app.runtime.shownView(for: tab) === b.view }
    return (tab, b)
  }

  /// Finder's "Where from" of `file` (`kMDItemWhereFroms`).
  static func whereFrom(_ file: URL) -> [String] {
    let size = getxattr(file.path, "com.apple.metadata:kMDItemWhereFroms", nil, 0, 0, 0)
    guard size > 0 else { return [] }
    var bytes = Data(count: size)
    _ = bytes.withUnsafeMutableBytes { getxattr(file.path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, size, 0, 0) }
    return (try? PropertyListSerialization.propertyList(from: bytes, format: nil)) as? [String] ?? []
  }

  /// Opens a context menu (`open`) and picks its item with `identifier` from inside the menu's tracking loop; the menu's
  /// item identifiers.
  @MainActor static func pickInContextMenu(_ ctx: E2EContext, identifier: String, open: () async -> Void) async -> [String] {
    let pick = Pick()
    let token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
      guard let menu = note.object as? NSMenu, menu.supermenu == nil else { return }
      nonisolated(unsafe) let tracked = menu
      let timer = Timer(timeInterval: 0.4, repeats: false) { _ in
        MainActor.assumeIsolated {
          pick.ids = tracked.items.compactMap { $0.identifier?.rawValue }
          if let i = tracked.items.firstIndex(where: { $0.identifier?.rawValue == identifier }) { tracked.performActionForItem(at: i) }
          tracked.cancelTracking()
          pick.done = true
        }
      }
      RunLoop.main.add(timer, forMode: .common)
    }
    defer { NotificationCenter.default.removeObserver(token) }
    await open()
    _ = await ctx.poll(timeout: 6, interval: 0.1) { pick.done }
    return pick.ids
  }

  // MARK: Canvas

  /// What a page's canvas should be, read from a report (0–1) or a pixel on screen (0–255). Loose on purpose: the
  /// engines' own dark canvases differ (Chromium 18, WebKit 30), and a window capture goes through color management.
  enum Canvas: CustomStringConvertible {
    case white, blue, dark
    func matches(_ c: RGBA?) -> Bool {
      guard let c, c.a >= 0.99 else { return false }
      switch self {
      case .white: return min(c.r, c.g, c.b) >= 0.96
      case .blue: return c.b > 0.6 && c.r < 0.25
      case .dark: return max(c.r, c.g, c.b) < 0.25
      }
    }
    func matches(_ p: E2ECapture.Pixel) -> Bool {
      switch self {
      case .white: return min(p.r, p.g, p.b) > 245
      case .blue: return p.b > 150 && p.r < 70
      case .dark: return max(p.r, p.g, p.b) < 64
      }
    }
    var description: String { switch self { case .white: "white"; case .blue: "blue"; case .dark: "dark" } }
  }

  /// Tests/Fixtures/canvas: a page that paints nothing, a blue body, a blue root, only a blue theme color, and
  /// `color-scheme: dark` with no background, and what a page shows beside its content.
  static let canvasRows: [(String, Canvas)] = [("unstyled", .white), ("body-blue", .blue), ("root-blue", .blue),
                                               ("theme-blue", .white), ("dark-scheme", .dark), ("unstyled", .white)]

  /// The pixels 4 points in from `view`'s left and right edges, halfway down, as the window shows them, are `want`
  /// (within 5 s: the page draws).
  @MainActor static func expectEdges(_ ctx: E2EContext, _ view: NSView, _ want: Canvas, _ what: String) async {
    var seen = "none"
    let ok = await ctx.poll(timeout: 5, interval: 0.1) {
      guard let window = view.window, let image = E2ECapture.windowImage(window),
            let left = E2ECapture.pixel(in: view, at: NSPoint(x: 4, y: view.bounds.midY), image: image),
            let right = E2ECapture.pixel(in: view, at: NSPoint(x: view.bounds.width - 5, y: view.bounds.midY), image: image) else { return false }
      seen = "left \(left), right \(right)"
      return want.matches(left) && want.matches(right)
    }
    ctx.log("\(what): beside the content \(seen)")
    ctx.expect(ok, "\(what): \(want) beside the content", seen)
  }

  /// A dark Chromium page (unlisted), a switch to WebKit (a listed page), and Back: the Chromium page the switch back
  /// made, on the dark page (Tests/Fixtures/canvas/dark.html, its link and popup button).
  @MainActor static func switchedBack(_ ctx: E2EContext, _ app: AppState, _ d: any E2EShellDriving, _ w: NSWindow) async throws
    -> (BrowserTab, any BrowserHandle) {
    let f = try ctx.unwrap(ctx.fixtures, "fixtures")
    let (tab, c) = try await open(ctx, app, d, w, "/canvas/dark.html", alt: true)
    ctx.expectEqual(c.pageEngine, .chromium, "unlisted: Chromium")
    try await ctx.waitUntil("the dark page's color is reported", timeout: 10) { Canvas.dark.matches(c.state.pageBackgroundColor) }
    _ = try await navigate(ctx, app, tab, to: f.url("/canvas/unstyled.html"), in: .webkit)
    app.runtime.goBack(tab)
    let back = try await navigate(ctx, app, tab, to: f.url("/canvas/dark.html", alt: true), in: .chromium, alreadyGoing: true)
    // An engine that frees pages in place keeps the page the switch left, frozen: Back brings that page back.
    ctx.expect(app.runtime.engine.canDiscardPages ? back === c : back !== c, "Back: the page the switch left, else a new Chromium page")
    return (tab, back)
  }

  /// `tab`'s page goes to `url` (unless `alreadyGoing`) and shows it, loaded, in `engine`: its page then.
  @MainActor static func navigate(_ ctx: E2EContext, _ app: AppState, _ tab: BrowserTab, to url: URL, in engine: PageEngine,
                                  alreadyGoing: Bool = false) async throws -> any BrowserHandle {
    if !alreadyGoing {
      let b = try ctx.unwrap(app.runtime.browser(for: tab), "the page")
      _ = try await b.evaluateJavaScript("setTimeout(() => { location.href = \(quoted(url.absoluteString)); }, 0); 1")
    }
    try await ctx.waitUntil("\(url.path) loads in \(engine)", timeout: 20) {
      guard let now = app.runtime.browser(for: tab) else { return false }
      return now.pageEngine == engine && now.state.url?.path == url.path && now.state.url?.host == url.host && !now.state.isLoading
        && now.view.window != nil && app.runtime.shownView(for: tab) === now.view
        // An engine switch's cover (the page it left, inside the new page's view until that drew) has gone: it takes the
        // clicks meanwhile.
        && !now.view.subviews.contains { String(describing: type(of: $0)) == "EngineSwitchCover" }
    }
    return try ctx.unwrap(app.runtime.browser(for: tab), "the page")
  }

  /// The popup or Peek shown over the page, if any: a Peek is the window's card, a page's popup its page's
  /// (`ModalCards`).
  @MainActor static func shownPopup(_ app: AppState) -> (any BrowserHandle)? {
    if case .popup(let handle, _)? = app.cards.top { return handle }
    return nil
  }

  /// `popup` closed and off whichever list shows it (the window's, or its page's).
  @MainActor static func closePopup(_ app: AppState, _ popup: any BrowserHandle) {
    app.runtime.closePopup(popup)
    for list in ModalCards.allPresenters(app) { list.dismissPopup(popup) }
  }

  /// From before the step that shows a hidden switch: the moment the page it left goes off screen, and whether the new
  /// WebKit page's paint check had seen it draw by then (it goes for that draw, never ahead of it). Nil: still there after 8 s.
  @MainActor static func watchRelease(of old: NSView, _ page: WebKitBrowserHandle) -> Task<(drew: Bool, at: Date)?, Never> {
    Task { @MainActor in
      let deadline = Date().addingTimeInterval(8)
      while Date() < deadline {
        if old.superview == nil { return (page.paintChecks.contains { $0.drew }, Date()) }
        try? await Task.sleep(for: .milliseconds(5))
      }
      return nil
    }
  }

  /// `s` as a JavaScript string literal.
  static func quoted(_ s: String) -> String {
    String(data: try! JSONSerialization.data(withJSONObject: [s]), encoding: .utf8)!.dropFirst().dropLast().description
  }

  /// `expression`'s value in the page (JSON).
  /// Counts the main-frame navigations the app starts (`TabRuntime.onMainFrameNavigationStarting`) whose URL matches,
  /// until the test ends.
  @MainActor static func countNavigations(_ ctx: E2EContext, _ app: AppState, _ matches: @escaping @MainActor (URL) -> Bool) -> NavigationCount {
    let counter = NavigationCount()
    let earlier = app.runtime.onMainFrameNavigationStarting
    app.runtime.onMainFrameNavigationStarting = { id, url in
      if matches(url) { counter.count += 1 }
      earlier?(id, url)
    }
    ctx.onCleanup { app.runtime.onMainFrameNavigationStarting = earlier }
    return counter
  }

  /// The fixture server's logged requests to `path` whose URL contains `token`.
  @MainActor static func requestCount(_ ctx: E2EContext, _ path: String, _ token: String) async throws -> Int {
    let (log, _) = try await URLSession.shared.data(from: try ctx.fixture("/__requests", ["path": path]))
    return ((try JSONSerialization.jsonObject(with: log) as? [[String: Any]]) ?? []).filter { ($0["url"] as? String)?.contains(token) == true }.count
  }

  /// A joined site open in both engines, its WebKit page hidden and free to load other pages: that page, its address, the
  /// same page on another site, a value of this run's, and the sign-in cookie Chromium has.
  @MainActor static func leavingPage(_ ctx: E2EContext) async throws
    -> (any BrowserHandle, home: URL, away: URL, value: String, inChromium: @MainActor () async -> String?) {
    let (app, d, w) = try await Self.setUp(ctx, on: true)
    let routing = try ctx.unwrap(app.runtime.engine.routing, "routing")
    let site = try ctx.unwrap(try ctx.fixture("/").host.map(SiteMatching.site(of:)), "the fixture's site")
    let follow = app.runtime.webKitRouting.follow
    follow.forget(site: site, profile: .shared)
    ctx.onCleanup { follow.forget(site: site, profile: .shared) }
    let value = "l\(Int.random(in: 100_000...999_999))", home = try ctx.fixture("/drm/plain.html", ["n": "leaves", "r": value])
    var other = try ctx.unwrap(URLComponents(url: home, resolvingAgainstBaseURL: false), "url")
    other.host = "localhost"
    DRMRouteMatcher.e2eHosts.insert("localhost:\(try ctx.unwrap(other.port, "fixture port"))")
    let away = try ctx.unwrap(other.url, "the other site's page")
    let tree = try await ctx.workspace(d, "WebKit leaves", tree: [("live", []), ("chromium", [])],
                                       urls: [home, try ctx.fixture("/tab", ["n": "leaves-\(value)"])])
    try await ctx.clickRow(d, w, tree["live"])
    let k = try await ctx.readyBrowser(d, w, tree["live"], fixtureReady: false, timeout: 30)
    ctx.expectEqual(k.pageEngine, .webkit, "k.pageEngine")
    let row = PagePreference(host: try ctx.unwrap(home.host(), "fixture host"))
    row.engine = .chromium
    app.library.addPagePreference(row)
    ctx.onCleanup { app.library.removePagePreference(row) }
    try await ctx.clickRow(d, w, tree["chromium"])
    let c = try await ctx.readyBrowser(d, w, tree["chromium"], fixtureReady: false, timeout: 30)
    ctx.expectEqual(c.pageEngine, .chromium, "c.pageEngine")
    app.library.removePagePreference(row)  // else the WebKit page's loads go to Chromium
    @MainActor func inChromium() async -> String? {
      (await routing.allCookies(profile: .shared, in: .chromium) ?? []).first { $0.name == "dewsid" }?.value
    }
    return (k, home, away, value, inChromium)
  }

  @MainActor static func js(_ b: any BrowserHandle, _ expression: String) async throws -> Any? {
    guard let raw = try await b.evaluateJavaScript(expression) else { return nil }
    return try JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed)
  }

  /// A left click at `point` that the page itself saw: a one-shot capture-phase listener in the page records the click's
  /// mousedown or click (on `selector`'s element or inside it; anywhere in the page with nil), and a click it didn't see
  /// is posted once more. A posted click can be lost before the page (the text input system can take one right after
  /// typing), and a check that a click changes nothing, or blurs a field, would then pass or fail on a click that never
  /// came: still unseen after the second, the test fails.
  @MainActor static func clickSeen(_ ctx: E2EContext, _ b: any BrowserHandle, _ w: NSWindow, _ what: String, on selector: String? = nil,
                                   at point: @MainActor () async throws -> NSPoint) async throws {
    _ = try await ctx.js(b, """
      (() => { window.__dewTestSeen = null; const want = \(selector.map { quoted($0) } ?? "null");
        const record = e => {
          const t = e.target;
          if (want && !(t && t.closest && t.closest(want))) return;
          window.__dewTestSeen = e.type + ' on ' + ((t && (t.id || t.localName)) || '?');
          window.removeEventListener('mousedown', record, true); window.removeEventListener('click', record, true);
        };
        window.addEventListener('mousedown', record, true); window.addEventListener('click', record, true); return true })()
      """)
    for attempt in 0..<2 {
      await E2EInput.click(at: try await point(), in: w)
      var seen: String?
      _ = await ctx.poll(timeout: 1.5, interval: 0.03) {
        seen = (try? await ctx.js(b, "window.__dewTestSeen"))?.string
        return seen != nil
      }
      if let seen {
        ctx.log("\(what): the page saw \(seen)\(attempt > 0 ? " (after a second click)" : "")")
        return
      }
      ctx.runner.lostClicks += 1
      ctx.log("\(what): the page saw no click (window key \(w.isKeyWindow), app active \(NSApp.isActive))\(attempt == 0 ? ": clicking once more" : "")")
    }
    try ctx.fail("\(what) didn't reach the page")
  }

  /// A point in an empty part of `view` (its lower right), in window coordinates: no text, link or image under it.
  @MainActor static func emptyPoint(in view: NSView) -> NSPoint {
    let b = view.bounds
    return view.convert(NSPoint(x: b.maxX - 40, y: view.isFlipped ? b.maxY - 40 : 40), to: nil)
  }

  /// Opens a context menu (`open`), takes its picture once it shows (the menu and the window, as the window server
  /// composites them, at the backing scale; our own windows only, so no Screen Recording grant), and closes it.
  /// The menu read and closed is the one the engine or Dew's error card shows (Chromium's `testShownContextMenu`,
  /// WebKit's `DewWebView.shownMenu`, the card's `ErrorPage.shownMenu`): from macOS 15 on, AppKit's begin-tracking
  /// notification can carry a stand-in for it (its items all titled "NSMenuItem"), which reads and closes nothing.
  /// Everything runs from run-loop timers: a Chromium page's menu tracks inside a main-queue block, so no main-actor
  /// task runs until it closes. Escape closes a menu found neither way.
  @MainActor static func captureContextMenu(_ ctx: E2EContext, _ w: NSWindow, _ name: String,
                                            open: () async -> Void) async -> (titles: [String], saved: Bool) {
    let shot = MenuShot(ctx: ctx, window: w, name: name)
    let token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
      guard let menu = note.object as? NSMenu, menu.supermenu == nil else { return }
      // Posted on the main thread, and used there only (from inside its tracking loop).
      nonisolated(unsafe) let tracked = menu
      MainActor.assumeIsolated { shot.found(tracked) }
    }
    defer { NotificationCenter.default.removeObserver(token) }
    let watch = Timer(timeInterval: 0.1, repeats: true) { _ in
      MainActor.assumeIsolated { if let menu = MenuShot.shownMenu { shot.found(menu) } }
    }
    RunLoop.main.add(watch, forMode: .common)
    let fallback = Timer(timeInterval: 4, repeats: false) { _ in MainActor.assumeIsolated { shot.take(nil) } }
    RunLoop.main.add(fallback, forMode: .common)
    await open()
    _ = await ctx.poll(timeout: 6, interval: 0.1) { shot.done }
    watch.invalidate()
    fallback.invalidate()
    _ = await ctx.poll(timeout: 1) { MenuShot.menuWindows().isEmpty }
    return (shot.titles, shot.saved)
  }

  /// `captureContextMenu`'s picture, taken from inside the menu's tracking loop.
  @MainActor final class MenuShot {
    let ctx: E2EContext, window: NSWindow, name: String
    var titles: [String] = [], saved = false, done = false
    private var seen = false
    init(ctx: E2EContext, window: NSWindow, name: String) { self.ctx = ctx; self.window = window; self.name = name }

    /// The context menu a page or Dew's error card shows now, as its engine or the card shows it.
    static var shownMenu: NSMenu? { DewEngineBootstrap.testShownContextMenu ?? DewWebView.shownMenu ?? ErrorPage.shownMenu }

    /// This process's menu windows on screen.
    static func menuWindows() -> [CGWindowID] {
      let pid = ProcessInfo.processInfo.processIdentifier
      let info = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
      let level = Int(CGWindowLevelForKey(.popUpMenuWindow))
      return info.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && (($0[kCGWindowLayer as String] as? Int) ?? 0) >= level }
        .compactMap { ($0[kCGWindowNumber as String] as? NSNumber).map { CGWindowID($0.uint32Value) } }
    }

    /// A menu is up: its picture in 0.6 s.
    func found(_ menu: NSMenu) {
      guard !seen, !done else { return }
      seen = true
      nonisolated(unsafe) let tracked = menu
      let timer = Timer(timeInterval: 0.6, repeats: false) { _ in MainActor.assumeIsolated { self.take(tracked) } }
      RunLoop.main.add(timer, forMode: .common)
    }

    func take(_ candidate: NSMenu?) {
      guard !done else { return }
      done = true
      let menu = MenuShot.shownMenu ?? candidate
      titles = menu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
      let menus = MenuShot.menuWindows()
      if !menus.isEmpty, let image = WebKitRoutingE2ESuites.ownWindowsImage(menus + [CGWindowID(window.windowNumber)]),
         let png = E2ECapture.pngData(image) {
        ctx.log("\(name): \(image.width)x\(image.height) px, \(menus.count) menu window(s)")
        saved = ctx.attach(png, name: name + ".png", allowedWhenPrivate: true) != nil
      }
      if let menu {
        menu.cancelTracking()
        if let candidate, candidate !== menu { candidate.cancelTracking() }
      } else if let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                           charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
        NSApp.postEvent(esc, atStart: true)
      }
    }
  }

  /// Our own windows `ids` as the window server composites them (front to back, their bounds' union), best resolution.
  static func ownWindowsImage(_ ids: [CGWindowID]) -> CGImage? {
    typealias Fn = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }
    let fn = unsafeBitCast(sym, to: Fn.self)
    var values = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
    guard let array = CFArrayCreate(nil, &values, values.count, nil) else { return nil }
    return fn(.null, array, 1 << 3)?.takeRetainedValue()
  }

  /// The window in light and dark.
  /// Light and dark; in a 2x run (`DEW_E2E_PIXEL_2X=1`, `PixelScreen.twoX`) on the Retina screen, then put back.
  @MainActor static func captureBoth(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow, _ name: String) async {
    let frame = w.frame
    if let screen = await PixelScreen.twoX(ctx) {
      let content = NSRect(x: screen.frame.minX + 20, y: screen.frame.minY + 40, width: 1200, height: 680)
      w.setFrame(w.frameRect(forContentRect: content), display: true)
      await ctx.sleep(0.5)
    }
    await UISuites.captureLightAndDark(ctx, app, w, "webkit-routing-" + name)
    if PixelScreen.wantsTwoX { w.setFrame(frame, display: true) }
  }

  /// An agent on a page showing Dew's error card: `dew text` is the card (its title, its buttons as
  /// commands, `openInChromium`: that one the person's) and never the page `hidden` under it (a WebKit page's site from
  /// before the failed load, Chromium's own error page); `dew js` is refused. Nothing is asked of the person.
  @MainActor static func agentsGetTheErrorCard(_ ctx: E2EContext, _ tab: BrowserTab, hidden: String, openInChromium: Bool) async {
    guard let delegate = NSApp.delegate as? AppDelegate,
          let (dew, _) = try? await UISuites().dewTool(ctx, delegate, json: false) else {
      ctx.expect(false, "agents: the dew tool")
      return
    }
    let page = tab.id.uuidString
    let text = await dew(["text", "--tab", page])
    ctx.log("agents on the error card: dew text: exit \(text.status), \(text.stdout) \(text.stderr)")
    ctx.expect(text.status == 0 && text.stdout.hasPrefix("error page: ") && text.stdout.contains("ways out:"),
               "agents: dew text is Dew's error card", text.stdout + text.stderr)
    ctx.expect(!text.stdout.contains(hidden) && !text.stdout.contains("This site can"), "agents: not the page under it", text.stdout)
    if openInChromium {
      ctx.expect(text.stdout.contains("- Open in Chromium: only the person can, in Dew"), "agents: Open in Chromium is the person's", text.stdout)
    }
    let script = await dew(["js", "--tab", page, "document.title"])
    ctx.log("agents on the error card: dew js: exit \(script.status), \(script.stdout) \(script.stderr)")
    ctx.expect(script.status != 0 && script.stderr.contains("Dew's error card"), "agents: dew js is refused",
               "exit \(script.status): \(script.stdout) \(script.stderr)")
    ctx.expect(!script.stdout.contains(hidden), "agents: and never ran in the page under it", script.stdout)
    ctx.expect((NSApp.delegate as? AppDelegate)?.agentPermissions?.hasOpenQuestion != true, "agents: nothing asked of the person")
  }

}

/// A seeded generator (SplitMix64): the page loads' bootstrap draws the same resamples every run.
private struct SplitMix64: RandomNumberGenerator {
  var state: UInt64
  init(seed: UInt64) { state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}

/// WebKit's frame tree (`_frames:`): WebKit answers on the main thread; it only passes through a continuation.
private struct WebKitFrameTree: @unchecked Sendable { let root: NSObject? }
/// Samples of a tab's load state (the cookie-follow E2E).
@MainActor private final class LoadSampleCounts { var samples = 0, notLoading = 0 }

/// Navigations counted as they start (`WebKitRoutingE2ESuites.countNavigations`).
@MainActor final class NavigationCount { var count = 0 }
