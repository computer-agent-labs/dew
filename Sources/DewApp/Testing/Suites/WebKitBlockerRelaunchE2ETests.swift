#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// A real blocker on WebKit pages across a relaunch: uBlock Origin Lite from the Chrome Web Store, two launches on one
/// profile, `scripts/run-e2e.sh webkit-blocker-relaunch` (explicit only).
/// - webkit-blocker-relaunch-seed: installs it, waits until it runs in WebKit and blocks an ad request there. Dew quits
///   with it installed.
/// - webkit-blocker-relaunch-back: relaunched, a WebKit page's ad request is blocked once it's loaded again; then a pause
///   of the page's site lets the request through at once and a resume blocks it again at once (counts and times only).
final class WebKitBlockerRelaunchE2ESuites: E2ESuiteProvider {
  static let id = "ddkjiahejlhfcafbddmgiahcphecmpfh"

  /// What the page's own request to an ad host meets: "goes" only when it reached the network (uBO Lite's stand-in or
  /// block both read "blocked").
  @MainActor static func meets(_ ctx: E2EContext, _ page: any BrowserHandle) async -> String {
    (try? await ctx.js(page, """
      (async () => { const u = 'https://pagead2.googlesyndication.com/pagead/gen_204?dew=' + Math.random();
        try { await fetch(u, { mode: 'no-cors', cache: 'no-store' }); } catch (e) { return 'blocked'; }
        await new Promise((r) => setTimeout(r, 200));
        return performance.getEntriesByName(u).length ? 'goes' : 'blocked'; })()
      """))?.string ?? "no answer"
  }

  override func suites() -> [E2ESuite] {
    let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]
    return [
      E2ESuite("webkit-blocker-relaunch-seed", explicitOnly: true) { s in
        s.test("blocker relaunch: uBlock Origin Lite installed, blocking an ad request on a WebKit page, as Dew quits (phase 1)",
               timeout: 600, requires: web) { ctx in
          guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
          guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
          let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "blocker-relaunch-seed"])
          let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
          // Installed as a person does, and kept for the next launch (no uninstall at the test's end; phase 2 takes it).
          let extensions = ctx.engine.extensions
          await extensions.refresh()
          if extensions.installed.first(where: { $0.id == Self.id }) == nil {
            let version = WebStoreManifest.chromeVersion(fromEngineDescription: ctx.engine.versionDescription) ?? WebStoreManifest.fallbackChromeVersion
            guard case .manifest(let manifest) = await WebStoreManifest.fetch(Self.id, chromeVersion: version) else {
              try ctx.skip("the Chrome Web Store doesn't answer from this Mac (uBlock Origin Lite)")
            }
            let (installed, result) = await extensions.installFromWebStore(Self.id, manifest: manifest, name: "uBlock Origin Lite")
            ctx.log("uBlock Origin Lite from the Chrome Web Store: \(result)")
            guard installed else { try ctx.fail("uBlock Origin Lite didn't install from the Chrome Web Store: \(result)") }
            await extensions.refresh()
          }
          await (app.runtime.engine.routing?.webKit as? WebKitBrowserEngine)?.syncExtensions()
          try await ctx.waitUntil("it in WebKit", timeout: 120) { host.statuses.first { $0.id == Self.id }?.loaded == true }
          let started = Date()
          let blocks = await WebKitExtensionMatrixE2ESuites.poll(180) { await Self.meets(ctx, page) == "blocked" }
          ctx.log("BLOCKER-RELAUNCH|seed: the ad request blocked \(blocks ? "after \(Int(Date().timeIntervalSince(started) * 1000)) ms" : "not within 180 s") from its WebKit load|relay answers \(host.relayAnswerHistory[Self.id]?.count ?? 0)")
          ctx.expect(blocks, "before the relaunch, uBO Lite blocks the ad request on a WebKit page")
          _ = await WebKitExtensionMatrixE2ESuites.poll(120) { !host.compiling.contains(Self.id) && !host.loadCompiling.contains(Self.id) }
        }
      },
      E2ESuite("webkit-blocker-relaunch-back", explicitOnly: true) { s in
        s.test("blocker relaunch: relaunched, uBlock Origin Lite blocks an ad request on a WebKit page again; a pause of the site lets it through at once and a resume blocks it again at once (phase 2; counts and times only)",
               timeout: 600, requires: web) { ctx in
          guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
          let extensions = ctx.engine.extensions
          ctx.onCleanup { try? await extensions.uninstall(Self.id) }
          await extensions.refresh()
          ctx.expect(extensions.installed.first { $0.id == Self.id }?.isEnabled == true, "relaunched, uBO Lite is still installed and on")
          let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
          let opened = Date()
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "blocker-relaunch-back"])
          let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
          let system = try ctx.unwrap(app.extensions, "the extensions system")
          try await ctx.waitUntil("it in WebKit", timeout: 120) { host.statuses.first { $0.id == Self.id }?.loaded == true }
          let loadedMs = Int(Date().timeIntervalSince(opened) * 1000)
          // Blocking again: what a person sees on their first pages after a relaunch.
          let blocks = await WebKitExtensionMatrixE2ESuites.poll(180) { await Self.meets(ctx, page) == "blocked" }
          let blockedMs = Int(Date().timeIntervalSince(opened) * 1000)
          let applies = (host.relayAnswerHistory[Self.id] ?? []).map { (a: [String: Any]) -> String in
            let r = a["report"] as? [String: Any] ?? [:]
            return "applied \(a["applied"] ?? "-"), dynamic \(r["dynamicRules"] ?? "-"), session \(r["sessionRules"] ?? "-"), calls \(r["ruleCalls"] ?? "-")"
          }
          ctx.log("BLOCKER-RELAUNCH|back: in WebKit \(loadedMs) ms after the first WebKit page opened; the ad request blocked \(blocks ? "at \(blockedMs) ms" : "not within 180 s")|its applies since the launch: \(applies.joined(separator: " / "))")
          // Dew's side of its relay since the launch: its starts, and every relay line.
          ctx.log("BLOCKER-RELAUNCH|relay starts: \(host.relayWakes.suffix(12).map { $0.replacingOccurrences(of: Self.id, with: "") })|relay lines: \(host.relayConnects.suffix(12).map { $0.replacingOccurrences(of: Self.id, with: "") })|WebKit's errors with its copy: \(host.statuses.first { $0.id == Self.id }?.problems ?? ["not loaded"])")
          ctx.expect(blocks, "relaunched, uBO Lite blocks the ad request on a WebKit page again")
          ctx.expect(!applies.isEmpty, "relaunched, its relay applies its state (its dynamic and session rules, its site pauses)")
          _ = await WebKitExtensionMatrixE2ESuites.poll(300) { !host.loadCompiling.contains(Self.id) && !host.compiling.contains(Self.id) }

          // A pause of the page's site, then a resume, from its popup as its own toggle sends them.
          let hostname = try ctx.unwrap(page.state.url?.host(), "the page's host")
          let literal = (try? String(data: JSONSerialization.data(withJSONObject: [hostname]), encoding: .utf8)).map { String($0.dropFirst().dropLast()) } ?? "\"\""
          let pauseStarted = Date()
          _ = await WebKitExtensionMatrixE2ESuites.runInPopup(ctx, system, Self.id, "return JSON.stringify(await chrome.runtime.sendMessage({ what: 'setFilteringMode', hostname: \(literal), level: 0 }));")
          let paused = await WebKitExtensionMatrixE2ESuites.poll(3) { await Self.meets(ctx, page) == "goes" }
          let pausedMs = Int(Date().timeIntervalSince(pauseStarted) * 1000)
          let pauseAnswers = host.relayAnswerHistory[Self.id]?.count ?? 0
          _ = await WebKitExtensionMatrixE2ESuites.poll(120) { !host.compiling.contains(Self.id) }
          let stillPaused = await Self.meets(ctx, page)
          let resumeStarted = Date()
          _ = await WebKitExtensionMatrixE2ESuites.runInPopup(ctx, system, Self.id, "return JSON.stringify(await chrome.runtime.sendMessage({ what: 'setFilteringMode', hostname: \(literal), level: 2 }));")
          let resumed = await WebKitExtensionMatrixE2ESuites.poll(3) { await Self.meets(ctx, page) == "blocked" }
          let resumedMs = Int(Date().timeIntervalSince(resumeStarted) * 1000)
          let landed = await WebKitExtensionMatrixE2ESuites.poll(120) { (host.relayAnswerHistory[Self.id]?.count ?? 0) > pauseAnswers && !host.compiling.contains(Self.id) }
          let afterResume = await Self.meets(ctx, page)
          ctx.log("BLOCKER-RELAUNCH|pause: goes \(paused) in \(pausedMs) ms, after its compile \(stillPaused)|resume: blocked \(resumed) in \(resumedMs) ms, its compile landed \(landed), then \(afterResume)")
          ctx.expect(paused, "relaunched, a pause of the site lets the ad request through at once", "\(pausedMs) ms")
          ctx.expectEqual(stillPaused, "goes", "relaunched, the site stays paused once the pause's compile is done")
          ctx.expect(resumed, "relaunched, a resume blocks the ad request again at once", "\(resumedMs) ms")
          ctx.expectEqual(afterResume, "blocked", "relaunched, the site stays blocked once the resume's compile is done")
        }
      },
    ]
  }
}
