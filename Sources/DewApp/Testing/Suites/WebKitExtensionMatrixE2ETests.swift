#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine
import OSLog
import WebKit

/// The extension compatibility matrix: widely used Chrome Web Store extensions that work without an account, each
/// installed from the store in turn and checked on a WebKit page (`webkit-extensions` suite, `live: compatibility
/// matrix*`, explicit only, network). Per extension:
/// - it installs from the store, and WebKit loads it;
/// - its worker starts;
/// - its content scripts are set to run on a page their patterns match;
/// - its popup draws (when it has one);
/// - its main feature does on a WebKit page what it does on a Chromium page. The feature's check runs on a Chromium page
///   first: a check that doesn't pass there says nothing about WebKit, and is reported as such.
///
/// Each row is logged as `MATRIX|id|name|install|loaded|worker|content|popup|chromium|webkit` (`ok`, `no`, `-` for not
/// applicable, or the reason), and the extension is removed before the next row.
final class WebKitExtensionMatrixE2ESuites: E2ESuiteProvider {
  enum Feature {
    /// Blocks ad networks' requests (`/adblock/ads.html`: AdSense and Google's ad tag).
    case blocksAds
    /// Darkens a light page (its background).
    case darkens
    /// Its click puts its tool on the page (a color picker's overlay): the page gains elements it didn't have.
    case injectsOnClick
    /// Its click saves the window's pages and closes them (a tab manager): a page opened for it goes. Runs last in its
    /// part (it closes the pages there).
    case collectsTabs
    /// No page feature a fixture can show (a popup tool, a site-specific script): the other checks only.
    case none
  }

  struct Entry {
    let id: String
    let name: String
    let feature: Feature
  }

  static let entries: [Entry] = [
    Entry(id: "ddkjiahejlhfcafbddmgiahcphecmpfh", name: "uBlock Origin Lite", feature: .blocksAds),
    Entry(id: "gighmmpiobklfepjocnamgkkbiglidom", name: "AdBlock", feature: .blocksAds),
    Entry(id: "cfhdojbkjhnklbpkdaibdccddilifddb", name: "Adblock Plus", feature: .blocksAds),
    Entry(id: "mlomiejdfkolichcflejclcbmpeaniij", name: "Ghostery", feature: .blocksAds),
    Entry(id: "bkdgflcldnnnapblkhphbgpggdiikppg", name: "DuckDuckGo Privacy Essentials", feature: .none),
    Entry(id: "pkehgijcmpdhfbdbbnkijodmdjhbjlgp", name: "Privacy Badger", feature: .none),
    Entry(id: "fihnjjcciajhdojfnbdddfaoknhalnja", name: "I don't care about cookies", feature: .none),
    Entry(id: "eimadpbcbfnmbkopoojfekhnkhdbieeh", name: "Dark Reader", feature: .darkens),
    Entry(id: "aapbdbdomjkkjkaonfhkkikfgjllcleb", name: "Google Translate", feature: .none),
    Entry(id: "oldceeleldhonbafppcapldpdifcinji", name: "LanguageTool", feature: .none),
    Entry(id: "mgijmajocgfcbeboacabfgobmjgjcoja", name: "Google Dictionary", feature: .none),
    Entry(id: "hdhinadidafjejdhmfkjgnolgimiaplp", name: "Read Aloud", feature: .none),
    // JSON Formatter and JSON Viewer, which the store stopped serving (12-06), gave their places to these two.
    Entry(id: "clngdbkpkpeebahjckkjfobafhncgmne", name: "Stylus", feature: .none),
    Entry(id: "cnojnbdhbhnkbcieeekonklommdnndci", name: "Search by Image", feature: .none),
    Entry(id: "jhnleheckmknfcgijgkadoemagpecfol", name: "Auto Tab Discard", feature: .none),
    Entry(id: "edacconmaakjimmfgnblocblbcdcpbko", name: "Session Buddy", feature: .none),
    Entry(id: "bhlhnicpbhignbdhedgjhgdocnmhomnp", name: "ColorZilla", feature: .injectsOnClick),
    Entry(id: "chphlpgkkbolifaimnlloiipkdnihall", name: "OneTab", feature: .collectsTabs),
    Entry(id: "jabopobgcpjmedljpbcaablpmlmfcogm", name: "WhatFont", feature: .none),
    Entry(id: "gppongmhjkpfnbhagpmjfkannfbllamg", name: "Wappalyzer", feature: .none),
    Entry(id: "fmkadmapgofadopljbjfkapdkoienihi", name: "React Developer Tools", feature: .none),
    Entry(id: "nhdogjmejiglipccpnnnanhbledajbpd", name: "Vue.js devtools", feature: .none),
    Entry(id: "nffaoalbilbmmfgbnbgppjihopabppdk", name: "Video Speed Controller", feature: .none),
    Entry(id: "jghecgabfgfdldnmbfkhmffcabddioke", name: "Volume Master", feature: .none),
    Entry(id: "mnjggcdmjocbbbhaepdhchncahnbgone", name: "SponsorBlock", feature: .none),
    Entry(id: "gebbhagfogifgggkldgodflihgfeippi", name: "Return YouTube Dislike", feature: .none),
    Entry(id: "dhdgffkkebhmkfjojejmpbldmpobfkfo", name: "Tampermonkey", feature: .none),
  ]

  override func suites() -> [E2ESuite] {
    [E2ESuite("webkit-extensions-matrix", explicitOnly: true) { s in
      s.summary = "The extension compatibility matrix on WebKit pages: Chrome Web Store installs checked one by one (network)"
      let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]
      let parts = stride(from: 0, to: Self.entries.count, by: 9).map { Array(Self.entries[$0..<min($0 + 9, Self.entries.count)]) }
      for (index, part) in parts.enumerated() {
        s.test("live: compatibility matrix \(index + 1) of \(parts.count): \(part.map(\.name).joined(separator: ", "))",
               timeout: 2700, requires: web) { ctx in
          guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
          guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
          try await Self.run(ctx, part)
        }
      }

      s.test("WebKit's extension engine: the declarativeNetRequest and scripting calls a background has (a probe's background reports them)",
             timeout: 60, requires: []) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "e2e-dnr-calls-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: folder) }
        let manifest: [String: Any] = ["manifest_version": 3, "name": "DNR calls", "version": "1.0",
                                       "permissions": ["declarativeNetRequest", "scripting", "nativeMessaging"],
                                       "background": ["service_worker": "bg.js"]]
        try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appending(path: "manifest.json"))
        try Data("""
          const names = { declarativeNetRequest: ['updateStaticRules', 'getDisabledRuleIds', 'updateDynamicRules', 'getDynamicRules',
            'updateSessionRules', 'getSessionRules', 'updateEnabledRulesets', 'getEnabledRulesets', 'getAvailableStaticRuleCount',
            'getMatchedRules', 'isRegexSupported', 'testMatchOutcome', 'setExtensionActionOptions'],
            scripting: ['registerContentScripts', 'getRegisteredContentScripts', 'updateContentScripts', 'unregisterContentScripts'] };
          const out = {};
          for (const [api, calls] of Object.entries(names)) for (const c of calls) out[api + '.' + c] = typeof (chrome[api] || {})[c];
          chrome.runtime.connectNative('dew').postMessage(out);
          """.utf8).write(to: folder.appending(path: "bg.js"))
        let catcher = NativePortCatcher()
        let controller = WKWebExtensionController(configuration: .nonPersistent())
        controller.delegate = catcher
        let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: folder))
        for permission in [WKWebExtension.Permission.declarativeNetRequest, .scripting, .nativeMessaging] {
          context.setPermissionStatus(.grantedExplicitly, for: permission)
        }
        try controller.load(context)
        defer { try? controller.unload(context) }
        try await ctx.waitUntil("the probe's background reports", timeout: 20) { catcher.message != nil }
        let calls = (catcher.message ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }
        ctx.log("macOS \(ProcessInfo.processInfo.operatingSystemVersionString): \(calls.joined(separator: ", "))")
      }

      s.test("live: which of the matrix's extensions call updateStaticRules or getDisabledRuleIds (their installed code, read only)",
             timeout: 1500, requires: [.realEngine]) { ctx in
        let extensions = ctx.engine.extensions
        var found: [String] = []
        for entry in Self.entries {
          do {
            try await WebKitExtensionsE2ESuites.installFromStore(ctx, entry.id, entry.name)
          } catch let skip as E2ESkip where found.isEmpty && entry.id == Self.entries.first?.id {
            throw skip
          } catch {
            ctx.log("\(entry.name): not installed (\(error))")
            continue
          }
          let hits = extensions.installedFolder(of: entry.id).map { Self.scripts(in: $0, calling: ["updateStaticRules", "getDisabledRuleIds", "tabIds", "excludedTabIds"]) } ?? [:]
          let line = hits.isEmpty ? "none" : hits.sorted { $0.key < $1.key }.map { "\($0.key) in \($0.value.sorted().joined(separator: " "))" }
            .joined(separator: "; ")
          ctx.log("STATIC|\(entry.id)|\(entry.name)|\(line)")
          if !hits.isEmpty { found.append(entry.name) }
          try? await extensions.uninstall(entry.id)
          await extensions.refresh()
        }
        ctx.log("extensions that call them: \(found.isEmpty ? "none" : found.joined(separator: ", "))")
      }

      s.test("live: uBlock Origin Lite's first dynamic and session rules reach WebKit within 30 s, with 1 and with 10 WebKit pages open: the regexes WebKit can't take are left out up front, no call is refused for one",
             timeout: 900, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        // WebKit's engine (and its extensions' host) comes with the first WebKit page.
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "ubol-first-rules-first"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        let id = "ddkjiahejlhfcafbddmgiahcphecmpfh"
        for count in [1, 10] {
          // A fresh install each round: its WebKit copy's storage (the memory of refused rules with it) goes with the
          // uninstall before it.
          var page: (any BrowserHandle)?
          for n in 0..<count {
            page = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "ubol-first-rules-\(count)-\(n)"]).1
          }
          let front = try ctx.unwrap(page, "a WebKit page")
          // The relay's answers outlive an uninstall: this install's first is the one after these.
          let answersAtInstall = host.relayAnswerHistory[id]?.count ?? 0
          let linesAtInstall = host.relayConnects.count
          try await WebKitExtensionsE2ESuites.installFromStore(ctx, id, "uBlock Origin Lite")
          try await ctx.waitUntil("it in WebKit", timeout: 120) { host.statuses.first { $0.id == id }?.loaded == true }
          // The install's apply: 120 s, and on while WebKit is still compiling for it (a fresh install finds the rules WebKit
          // refuses one compile each: its refusal memory went with the uninstall) or a state sent its relay since the install
          // has no answer yet (its steps after the rules', which end the compiling), 10 min at most so a hang still fails.
          let installStarted = Date()
          // Dew's main thread and main process meanwhile (counts and times only; read in an exclusive run).
          let installStalls = MainThreadStalls()
          installStalls.start()
          let mainCPUAtInstall = PerfProcesses.usage()["main"]?.cpuNs ?? 0
          var applied = false
          while !applied {
            applied = (host.relayAnswerHistory[id]?.count ?? 0) > answersAtInstall && !host.compiling.contains(id)
            let waited = Date().timeIntervalSince(installStarted)
            // Each state sent gets one answer (applied, failed or superseded); one whose send failed gets none.
            let lines = host.relayConnects.dropFirst(linesAtInstall).filter { $0.contains(id) }
            let out = lines.filter { $0.hasSuffix(" sent a state") }.count - lines.filter { $0.contains(" send failed") }.count
            let stateOut = out > (host.relayAnswerHistory[id]?.count ?? 0) - answersAtInstall
            if applied || waited > 600 || (waited > 120 && !host.compiling.contains(id) && !stateOut) { break }
            try? await Task.sleep(for: .milliseconds(250))
          }
          installStalls.stop()
          let mainCPUms = Int(((PerfProcesses.usage()["main"]?.cpuNs ?? 0) &- mainCPUAtInstall) / 1_000_000)
          let stallMs = installStalls.stalls.map(\.ms).reduce(0, +)
          ctx.log("UBOL-INSTALL-MAIN|\(count) pages|Dew's main process CPU \(mainCPUms) ms over \(String(format: "%.1f", Date().timeIntervalSince(installStarted))) s|main thread stalled \(stallMs) ms in all, \(installStalls.summary)")
          let walk = (host.relayAnswerHistory[id] ?? []).dropFirst(answersAtInstall).compactMap { $0["report"] as? [String: Any] }
          ctx.log("UBOL-INSTALL-WALK|\(count) pages|applied \(applied) after \(String(format: "%.1f", Date().timeIntervalSince(installStarted))) s from its WebKit load|"
                  + "its applies \(walk.count): " + walk.map { "calls \($0["ruleCalls"] ?? "-"), refused \($0["refusedCalls"] ?? "-"), \((($0["ms"] as? [String: Any])?["all"]).map { "\($0) ms" } ?? "-")" }.joined(separator: " / "))
          if !applied {
            // Dew's side of its relay since this install: its starts, and every relay line (the extension's id masked).
            ctx.log("UBOL-NO-APPLY|\(count) pages|answers \(host.relayAnswerHistory[id]?.count ?? 0) (at install \(answersAtInstall)), compiling \(host.compiling.contains(id)), loaded \(host.statuses.first { $0.id == id }?.loaded ?? false)"
                    + "|relay starts: \(host.relayWakes.suffix(12).map { $0.replacingOccurrences(of: id, with: "") })|relay lines: \(host.relayConnects.suffix(16).map { $0.replacingOccurrences(of: id, with: "") })|WebKit's errors with its copy: \(host.statuses.first { $0.id == id }?.problems ?? ["not loaded"])")
            try ctx.fail("\(count) pages: the install's apply didn't come (120 s, and on while WebKit compiled, 10 min at most)")
          }
          await ctx.sleep(3)
          let answersBefore = host.relayAnswerHistory[id]?.count ?? 0
          // Its first rules come with a site pause (uBO Lite sets its dynamic and session rules then).
          let hostname = try ctx.unwrap(front.state.url?.host(), "the page's host")
          let literal = (try? String(data: JSONSerialization.data(withJSONObject: [hostname]), encoding: .utf8)).map { String($0.dropFirst().dropLast()) } ?? "\"\""
          /// What the page's own request to an ad host meets: "goes" only when it reached the network (as in the held-pause
          /// test: uBO Lite's stand-in or block both read "blocked").
          @MainActor func meets(_ page: any BrowserHandle) async -> String {
            (try? await ctx.js(page, """
              (async () => { const u = 'https://pagead2.googlesyndication.com/pagead/gen_204?dew=' + Math.random();
                try { await fetch(u, { mode: 'no-cors', cache: 'no-store' }); } catch (e) { return 'blocked'; }
                await new Promise((r) => setTimeout(r, 200));
                return performance.getEntriesByName(u).length ? 'goes' : 'blocked'; })()
              """))?.string ?? "no answer"
          }
          _ = await Self.poll(600) { !host.loadCompiling.contains(id) }
          let beforePause = await meets(front)
          let started = Date()
          let set = await Self.runInPopup(ctx, system, id, "return JSON.stringify(await chrome.runtime.sendMessage({ what: 'setFilteringMode', hostname: \(literal), level: 0 }));")
          let pausedAtOnce = await Self.poll(3) { await meets(front) == "goes" }
          let pausedIn = Date().timeIntervalSince(started)
          var compileSeconds = 0.0, compileSeen: Date?
          let landed = await WebKitExtensionMatrixE2ESuites.poll(120) {
            if host.compiling.contains(id) { compileSeen = compileSeen ?? Date() } else if let seen = compileSeen { compileSeconds += Date().timeIntervalSince(seen); compileSeen = nil }
            return (host.relayAnswerHistory[id] ?? []).dropFirst(answersBefore).contains { ($0["report"] as? [String: Any])?["superseded"] as? Bool != true && $0["applied"] != nil }
          }
          if let seen = compileSeen { compileSeconds += Date().timeIntervalSince(seen) }
          let took = Date().timeIntervalSince(started)
          _ = await Self.poll(60) { !host.compiling.contains(id) }
          let resumeAnswers = host.relayAnswerHistory[id]?.count ?? 0
          let resumeStarted = Date()
          _ = await Self.runInPopup(ctx, system, id, "return JSON.stringify(await chrome.runtime.sendMessage({ what: 'setFilteringMode', hostname: \(literal), level: 2 }));")
          let resumedAtOnce = await Self.poll(3) { await meets(front) == "blocked" }
          let resumedIn = Date().timeIntervalSince(resumeStarted)
          _ = await Self.poll(120) { (host.relayAnswerHistory[id]?.count ?? 0) > resumeAnswers && !host.compiling.contains(id) }
          ctx.log("UBOL-FIRST-PAGE|\(count) pages|before the pause \(beforePause)|paused: goes \(pausedAtOnce) in \(String(format: "%.2f", pausedIn)) s|resumed: blocked \(resumedAtOnce) in \(String(format: "%.2f", resumedIn)) s")
          ctx.expectEqual(beforePause, "blocked", "\(count) pages: before the pause, uBO Lite blocks on the page")
          ctx.expect(pausedAtOnce, "\(count) pages: the pause reaches the open page at once (held, not after its apply's compile)", String(format: "%.2f s", pausedIn))
          ctx.expect(resumedAtOnce, "\(count) pages: the resume blocks on the open page again at once", String(format: "%.2f s", resumedIn))
          let answer = (host.relayAnswerHistory[id] ?? []).dropFirst(answersBefore).first { ($0["report"] as? [String: Any])?["superseded"] as? Bool != true }
          let report = answer?["report"] as? [String: Any] ?? [:]
          let calls = (report["ruleCalls"] as? NSNumber)?.intValue ?? -1, refusedCalls = (report["refusedCalls"] as? NSNumber)?.intValue ?? -1
          let checkMs = (report["regexCheckMs"] as? NSNumber)?.intValue ?? -1
          // This install's applies, from its own on (uBO Lite can set its dynamic and session rules at install, before the
          // pause): the regexes WebKit can't take are found up front in the first that has them, and known after that.
          let reports: [[String: Any]] = (host.relayAnswerHistory[id] ?? []).dropFirst(answersAtInstall).compactMap { (a: [String: Any]) -> [String: Any]? in
            guard (a["report"] as? [String: Any])?["superseded"] as? Bool != true else { return nil }
            return a["report"] as? [String: Any]
          }
          let number: ([String: Any], String) -> Int = { (r: [String: Any], key: String) -> Int in (r[key] as? NSNumber)?.intValue ?? 0 }
          let leftOut = reports.reduce(0) { (sum: Int, r: [String: Any]) -> Int in sum + number(r, "regexUnsupported") }
          let firstFound = reports.first { (r: [String: Any]) -> Bool in number(r, "regexUnsupported") > 0 || number(r, "knownRefused") > 0 }
          let known = firstFound.map { (r: [String: Any]) -> Int in number(r, "knownRefused") } ?? 0
          ctx.log("UBOL-FIRST-RULES|\(count) pages|pause \(set)|landed \(landed) after \(String(format: "%.1f", took)) s|applied \(answer?["applied"] ?? "-")|calls \(calls), refused \(refusedCalls), regexes left out \(leftOut)|sent dynamic \(report["dynamicRules"] ?? "-"), session \(report["sessionRules"] ?? "-")|regex check \(checkMs) ms|known refused \(known)|install's applies \(reports.count), left out \(leftOut) in all")
          // Each apply's regex check: its time, and how many regexes it asked WebKit about against how many it remembered
          // (WebKit's answers are kept: an apply after the first asks only about regexes new to it).
          let checks = reports.map { (r: [String: Any]) -> String in
            let asks = r["regexAsks"] as? [String: Any] ?? [:]
            return "\(number(r, "regexCheckMs")) ms, asked \((asks["asked"] as? NSNumber)?.intValue ?? -1), remembered \((asks["remembered"] as? NSNumber)?.intValue ?? -1), failed \((asks["failed"] as? NSNumber)?.intValue ?? -1)"
          }
          let failedAsks = reports.reduce(0) { (sum: Int, r: [String: Any]) -> Int in sum + (((r["regexAsks"] as? [String: Any])?["failed"] as? NSNumber)?.intValue ?? 0) }
          ctx.expectEqual(failedAsks, 0, "\(count) pages: every regex ask of WebKit's got an answer")
          ctx.log("UBOL-REGEX-CHECKS|\(count) pages|\(checks.joined(separator: " / "))")
          // The WebKit build the relay keeps its memories for: this system's, as Dew reads it (a macOS update changes it).
          let relayBuild = (report["refusedMemory"] as? [String: Any])?["webkit"] as? String
          ctx.log("UBOL-WEBKIT-BUILD|\(count) pages|macOS \(ProcessInfo.processInfo.operatingSystemVersionString)|Dew \(WebKitExtensionShim.webKitBuild)|relay \(relayBuild ?? "-")")
          ctx.expect(relayBuild == WebKitExtensionShim.webKitBuild && !WebKitExtensionShim.webKitBuild.isEmpty,
                     "\(count) pages: the relay keeps its memories for this WebKit's build", relayBuild ?? "none")
          let pauseAsks = (report["regexAsks"] as? [String: Any]).flatMap { ($0["asked"] as? NSNumber)?.intValue } ?? -1
          // uBO Lite sets its dynamic and session rules at its install or, when its worker starts later, only with the
          // pause: then the pause's apply is the first with them, and asks (and has the refused calls WebKit's checks
          // don't cover, such as a redirect to a non-HTTP address).
          // Its session rules (most of its regexes) count: an install's apply with its dynamic rules alone leaves them new
          // to the pause's.
          let history = host.relayAnswerHistory[id] ?? []
          let rulesBefore = history.count >= answersBefore && history[min(answersAtInstall, answersBefore)..<answersBefore].contains { (a: [String: Any]) -> Bool in
            guard let r = a["report"] as? [String: Any], r["regexAsks"] != nil else { return false }
            return number(r, "sessionRules") > 0 }
          ctx.log("UBOL-FIRST-RULES|\(count) pages|rules already in an apply before the pause: \(rulesBefore)")
          if !rulesBefore {
            // A late-starting uBO Lite: what its first pause costs, the compile that brings its session rules in.
            ctx.log("UBOL-LATE-RULES|\(count) pages|the pause's apply first with its session rules: landed after \(String(format: "%.1f", took)) s, "
                    + "WebKit compiling \(String(format: "%.1f", compileSeconds)) s, rule calls \(calls), refused \(refusedCalls), regex check \(checkMs) ms, asked \(pauseAsks)")
          }
          if rulesBefore {
            ctx.expectEqual(pauseAsks, 0, "\(count) pages: the pause's apply asked WebKit about no regex (its answers were kept from the install's)")
          }
          // Each round a fresh install: its WebKit data (the refusal memory with it) went with the uninstall before, so
          // every regex it can't take is found up front again.
          ctx.expect(leftOut > 0, "\(count) pages: its rules had regexes WebKit can't take, found up front (else this checked nothing)", "left out \(leftOut), known \(known)")
          ctx.expectEqual(known, 0, "\(count) pages: no refusal known from before its first apply with rules (its WebKit data went with the last uninstall)")
          ctx.expect(landed && answer?["applied"] as? Bool == true && took <= 40, "\(count) pages: its first rules applied within 40 s (two compiles, about 25 s, and the check)", String(format: "%.1f s", took))
          if rulesBefore { ctx.expectEqual(refusedCalls, 0, "\(count) pages: no call refused for a single rule") }
          // The pre-check runs on every apply: a few hundred ms at most (asking WebKit about each regex in parallel).
          ctx.expect(checkMs >= 0 && checkMs <= 500, "\(count) pages: the regex check took 500 ms or less", "\(checkMs) ms")
          // The apply that first had its rules: one call per kind. Where that was the install's, the pause's apply calls
          // WebKit for no rule: its site pause is Dew's own (held, not compiled) and its other rules were there already.
          let firstRules = rulesBefore ? reports.first { (r: [String: Any]) -> Bool in r["regexAsks"] != nil } ?? report : report
          let firstCalls = number(firstRules, "ruleCalls"), firstRefused = number(firstRules, "refusedCalls")
          ctx.expect(firstCalls >= 1 && firstCalls <= 4 + firstRefused, "\(count) pages: one call per kind (a busy retry at most), and one per rule refused", "\(firstCalls), refused \(firstRefused)")
          if rulesBefore { ctx.expectEqual(calls, 0, "\(count) pages: the pause's apply calls WebKit for no rule (the pause is Dew's own)") }
          try await ctx.engine.extensions.uninstall(id)
          await ctx.engine.extensions.refresh()
          try await ctx.waitUntil("it gone from WebKit", timeout: 60) { host.statuses.first { $0.id == id } == nil }
          // Its WebKit data (compiled rules, the relay's refusal memory) goes once it's unloaded. Still there: what's in
          // it (file names and sizes), to tell a slow removal from one written again.
          let uninstalled = Date()
          if !(await WebKitExtensionMatrixE2ESuites.poll(30) { !host.hasStoredData(id) }) {
            let folder = host.storedDataFolder(id)
            let names = folder.flatMap { FileManager.default.enumerator(at: $0, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) }?
              .compactMap { $0 as? URL }.map { (u: URL) -> String in
                let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                return "\(u.lastPathComponent) \(v?.fileSize ?? -1) B \(v?.contentModificationDate.map { String(format: "%.0f s ago", -$0.timeIntervalSinceNow) } ?? "-")"
              } ?? []
            ctx.log("UBOL-DATA-LEFT|\(count) pages|\(names.joined(separator: " / "))")
            // How long it takes when it does go (two minutes more at most): a slow removal holds up a reinstall.
            let gone = await WebKitExtensionMatrixE2ESuites.poll(120) { !host.hasStoredData(id) }
            ctx.log("UBOL-DATA-LEFT|\(count) pages|\(gone ? String(format: "gone after %.1f s", Date().timeIntervalSince(uninstalled)) : "still there after 150 s")")
            ctx.expect(false, "\(count) pages: its WebKit data gone within 30 s of the uninstall", "\(names.count) files left at 30 s")
            if !gone { return }
          }
        }
      }

      s.test("live: uBlock Origin Lite with every ask about a regex failing: no rule is left out for it, WebKit's own calls refuse the ones it can't take, and no answer is kept",
             timeout: 600, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "ubol-failed-asks"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        let id = "ddkjiahejlhfcafbddmgiahcphecmpfh"
        // Every ask about a regex failing: not known, so no rule is left out for it. WebKit's own calls judge each one
        // (the ones it can't take are refused a call at a time), and no answer is remembered.
        host.testFailRegexAsks = true
        defer { host.testFailRegexAsks = false }
        let answersAtInstall = host.relayAnswerHistory[id]?.count ?? 0
        try await WebKitExtensionsE2ESuites.installFromStore(ctx, id, "uBlock Origin Lite")
        try await ctx.waitUntil("it in WebKit", timeout: 120) { host.statuses.first { $0.id == id }?.loaded == true }
        let landed = await WebKitExtensionMatrixE2ESuites.poll(240) {
          (host.relayAnswerHistory[id] ?? []).dropFirst(answersAtInstall).contains { (a: [String: Any]) -> Bool in
            ((a["report"] as? [String: Any])?["regexAsks"] as? [String: Any]) != nil && (a["applied"] as? NSNumber)?.boolValue == true
          } && !host.compiling.contains(id)
        }
        let reports: [[String: Any]] = (host.relayAnswerHistory[id] ?? []).dropFirst(answersAtInstall).compactMap { $0["report"] as? [String: Any] }
        let sum = { (key: String) -> Int in reports.reduce(0) { $0 + ((($1[key] as? NSNumber)?.intValue) ?? 0) } }
        let asks = { (key: String) -> Int in reports.reduce(0) { $0 + (((($1["regexAsks"] as? [String: Any])?[key] as? NSNumber)?.intValue) ?? 0) } }
        let regexRefusals = reports.reduce(0) { (n: Int, r: [String: Any]) -> Int in
          n + ((r["refusals"] as? [[String: Any]]) ?? []).filter { (($0["reason"] as? String) ?? "").contains("not a supported regular expression") }.count
        }
        ctx.log("UBOL-FAILED-ASKS|landed \(landed)|applies \(reports.count)|asks failed \(asks("failed")), remembered \(asks("remembered"))|left out by the check \(sum("regexUnsupported")), known \(sum("knownRefused"))|refused calls \(sum("refusedCalls")), regex refusals \(regexRefusals)")
        ctx.expect(landed, "asks failing: its rules still applied")
        ctx.expect(asks("failed") > 0, "asks failing: the test's switch reached the relay", "\(asks("failed"))")
        ctx.expectEqual(sum("regexUnsupported"), 0, "asks failing: no rule left out by the regex check (not known isn't unsupported)")
        ctx.expectEqual(asks("remembered"), 0, "asks failing: no answer remembered")
        ctx.expect(regexRefusals > 0, "asks failing: WebKit's own calls refused the regexes it can't take", "\(regexRefusals)")
        try await ctx.engine.extensions.uninstall(id)
      }

      s.test("live: uBlock Origin Lite's strict-block rules (any address on a list of sites) don't send a WebKit page to its block page: WebKit gets them with their sites kept, as a list without the regex",
             timeout: 600, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let (_, before) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "ubol-strict-before"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        let id = "ddkjiahejlhfcafbddmgiahcphecmpfh"
        let answersAtInstall = host.relayAnswerHistory[id]?.count ?? 0
        // WebKit's memory before the install and after the strict-block apply lands (a list of about 98,000 sites).
        await ctx.sleep(3)
        let memoryBefore = WebKitExtensionMatrixE2ESuites.webKitFootprint()
        try await WebKitExtensionsE2ESuites.installFromStore(ctx, id, "uBlock Origin Lite")
        ctx.onCleanup { try? await ctx.engine.extensions.uninstall(id) }
        try await ctx.waitUntil("it in WebKit", timeout: 120) { host.statuses.first { $0.id == id }?.loaded == true }
        try await ctx.waitUntil("its first rules applied", timeout: 180) {
          (host.relayAnswerHistory[id] ?? []).dropFirst(answersAtInstall).contains { $0["applied"] as? Bool == true } && !host.compiling.contains(id)
        }
        // What the relay did with its rules: the strict-block ones (a regex for any address, beside thousands of sites)
        // rewritten to the list alone, as WebKit would apply the regex on every site. uBO Lite sets them up after its lists load, a while after
        // its first rules: waited for, then the compile of the apply that carried them.
        let guardedSoFar = { @MainActor () -> [String: Int] in
          var guarded: [String: Int] = [:]
          for answer in (host.relayAnswerHistory[id] ?? []).dropFirst(answersAtInstall) {
            for (kind, n) in ((answer["report"] as? [String: Any])?["guarded"] as? [String: Any] ?? [:]) { guarded[kind, default: 0] += (n as? NSNumber)?.intValue ?? 0 }
          }
          return guarded
        }
        _ = await WebKitExtensionMatrixE2ESuites.poll(240) {
          let g = guardedSoFar()
          return (g["rewritten"] ?? 0) > 0 && !host.compiling.contains(id)
        }
        await ctx.sleep(5)
        let guarded = guardedSoFar()
        ctx.log("UBOL-STRICT|guarded \(guarded.sorted { $0.key < $1.key })")
        let memoryAfter = WebKitExtensionMatrixE2ESuites.webKitFootprint()
        ctx.log("UBOL-STRICT|memory: before the install \(memoryBefore); after the strict-block apply \(memoryAfter)")
        ctx.expect((guarded["rewritten"] ?? 0) > 0, "its strict-block rules were rewritten for WebKit (else this checked nothing)",
                   "\(guarded)")
        // A page open from before, loaded again, and new pages of the fixture's site: each stays on its own address.
        before.reload(ignoringCache: false)
        _ = await WebKitExtensionMatrixE2ESuites.poll(15) { !before.state.isLoading }
        var pages: [(String, any BrowserHandle)] = [("open before", before)]
        for path in ["/drm/plain.html", "/adblock/ads.html"] {
          pages.append((path, try await Self.open(ctx, app, d, w, path, query: ["n": "ubol-strict-after"]).1))
        }
        var ends: [String] = []
        for (label, page) in pages {
          await ctx.sleep(3)
          let url = page.state.url?.absoluteString ?? ""
          ends.append("\(label): \(url.contains("strictblock") ? "its block page" : "its own address")")
          ctx.expect(page.pageEngine == .webkit && !url.contains("strictblock") && !url.hasPrefix("chrome-extension:"),
                     "a WebKit page (\(label)) isn't sent to uBlock Origin Lite's block page", url.contains("strictblock") ? "its block page" : url)
        }
        ctx.log("UBOL-STRICT|\(ends.joined(separator: "; "))")
      }

      s.test("live: Bitwarden signed in to a local test vault fills a WebKit page from its inline menu: the menu's frames are its own at chrome-extension://, reach its Chromium copy, and a click on its login fills the field, as on a Chromium page (a throwaway local server and account)",
             timeout: 600, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let vault = try await E2EVaultwarden.start(ctx)
        let account = try await vault.makeAccount()
        let fixtures = try ctx.unwrap(ctx.fixtures, "fixtures")
        let loginURL = fixtures.url("/extension-matrix/fields.html", ["n": "bitwarden"])
        let origin = try ctx.unwrap(loginURL.scheme.flatMap { s in loginURL.host.map { "\(s)://\($0)\(loginURL.port.map { ":\($0)" } ?? "")" } }, "the page's origin")
        // A placeholder that names nothing (the row's window pictures show Bitwarden's menu with it); the password stays
        // random and never shows.
        let username = "fill-check"
        // The account's name as Bitwarden shows it (its address's first part): masked wherever the popup's text is logged.
        let accountName = String(account.email.split(separator: "@").first ?? "")
        let itemPassword = UUID().uuidString
        try await vault.addLogin(account, name: "Fixture", username: username, password: itemPassword, uri: origin)
        // The same page on the fixtures' other origin opens in Chromium (the reference): a login for it too.
        let altURL = try ctx.unwrap(fixtures.altOrigin.map { _ in fixtures.url("/extension-matrix/fields.html", ["n": "bitwarden-c"], alt: true) }, "the other origin")
        let altOrigin = "\(altURL.scheme ?? "http")://\(altURL.host ?? "")\(altURL.port.map { ":\($0)" } ?? "")"
        try await vault.addLogin(account, name: "Fixture C", username: username, password: UUID().uuidString, uri: altOrigin)
        ctx.log("BITWARDEN|local vault: an account and one login made")

        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "bitwarden-first"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        let id = "nngceckbapebfimnlniiiahkandclblb"
        // Bitwarden's welcome page (bitwarden.com, which it opens as it installs) closed as soon as it opens: the row's
        // net log then has next to nothing from Bitwarden's own site.
        var welcomeClosed = 0
        @MainActor func closeWelcome() {
          for tab in app.library.allTabs {
            let address = app.runtime.browser(for: tab)?.state.url ?? tab.url
            guard let host = address?.host?.lowercased(), host == "bitwarden.com" || host.hasSuffix(".bitwarden.com") else { continue }
            app.closeTab(tab.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false)
            welcomeClosed += 1
          }
        }
        let watcher = Task { @MainActor in
          while !Task.isCancelled { closeWelcome(); try? await Task.sleep(for: .milliseconds(100)) }
        }
        ctx.onCleanup { watcher.cancel() }
        try await WebKitExtensionsE2ESuites.installFromStore(ctx, id, "Bitwarden")
        try await ctx.waitUntil("Bitwarden in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        let system = try ctx.unwrap(app.extensions, "the extensions system")

        /// Its popup (Chromium's), kept open; `body` runs as an async function's body there, its answer a string.
        @MainActor func popup() async throws -> any BrowserHandle {
          try await ctx.waitUntil("Dew lists Bitwarden", timeout: 30) { system.model.info(id) != nil }
          if system.popup?.extensionID != id { system.togglePopup(id) }
          try await ctx.waitUntil("Bitwarden's popup", timeout: 30) { system.popup?.extensionID == id && system.popup?.handle != nil }
          let handle = try ctx.unwrap(system.popup?.handle, "the popup")
          try await ctx.waitUntil("the popup's chrome", timeout: 30) { (try? await ctx.js(handle, "!!(window.chrome && chrome.storage)"))?.truthy == true }
          return handle
        }
        @MainActor func run(_ handle: any BrowserHandle, _ body: String, timeout: TimeInterval = 20) async -> String {
          _ = try? await ctx.js(handle, "(() => { window.__dewRun = null; (async () => { \(body) })().then((r) => { window.__dewRun = String(r); }, (e) => { window.__dewRun = 'error: ' + e; }); return true; })()")
          // Polled quietly (a missing answer is the step's own outcome, not the test's failure).
          var answer: String?
          _ = await Self.poll(timeout) {
            answer = (try? await ctx.js(handle, "window.__dewRun"))?.string
            return answer != nil
          }
          return answer ?? "no answer"
        }
        /// The popup's fields and buttons, by kind only (no values): what the sign-in steps look for.
        @MainActor func shape(_ handle: any BrowserHandle) async -> String {
          await run(handle, """
            const inputs = [...document.querySelectorAll('input')].map((i) => i.type + (i.getAttribute('formcontrolname') ? ':' + i.getAttribute('formcontrolname') : ''));
            const buttons = [...document.querySelectorAll('button')].map((b) => (b.getAttribute('type') || '-') + ':' + b.textContent.trim().replace(/\\s+/g, ' ').slice(0, 30));
            return location.hash + ' inputs ' + JSON.stringify(inputs) + ' buttons ' + JSON.stringify(buttons.slice(0, 12));
            """).replacingOccurrences(of: accountName, with: "<account>")
        }

        // Pointed at the local server before any sign-in (as localhost: some clients take plain http only there), then
        // started again so it reads it.
        let serverURL = vault.base.absoluteString.replacingOccurrences(of: "127.0.0.1", with: "localhost")
        ctx.log("BITWARDEN|local server over \(vault.base.scheme ?? "-")")
        var handle = try await popup()
        // Set, then read back (a popup that's still starting can leave the call unanswered): up to three tries, each in a
        // fresh popup.
        var pointed = "no answer"
        for attempt in 1...3 {
          pointed = await run(handle, """
            await chrome.storage.local.set({ global_environment_environment: { region: 'Self-hosted', urls: { base: \(Self.jsonString(serverURL)) } } });
            const e = (await chrome.storage.local.get('global_environment_environment')).global_environment_environment;
            return e && e.urls && e.urls.base === \(Self.jsonString(serverURL)) ? 'set' : 'not set';
            """)
          if pointed == "set" { break }
          ctx.log("BITWARDEN|pointing at the local server, try \(attempt): \(pointed)")
          system.closePopup()
          await ctx.sleep(3)
          handle = try await popup()
        }
        ctx.log("BITWARDEN|pointed at the local server: \(pointed)")
        try ctx.require(pointed == "set", "setup settled: Bitwarden pointed at the local server")
        _ = await run(handle, "setTimeout(() => chrome.runtime.reload(), 200); return 'reloading';", timeout: 2)
        system.closePopup()
        await ctx.sleep(3)
        try await ctx.waitUntil("Bitwarden back in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        handle = try await popup()
        var fields = await Self.poll(30) { (await run(handle, "return document.querySelectorAll('input').length")) != "0" }
        if !fields {
          ctx.log("BITWARDEN|no field yet: \(await shape(handle))")
          _ = await run(handle, "const b = [...document.querySelectorAll('button, a')].find((b) => /log in|sign in/i.test(b.textContent)); if (b) b.click(); return !!b;")
          fields = await Self.poll(20) { (await run(handle, "return document.querySelectorAll('input').length")) != "0" }
        }
        try ctx.require(fields, "its sign-in page has a field")
        ctx.log("BITWARDEN|sign-in page: \(await shape(handle))")
        let environment = await run(handle, "return JSON.stringify((await chrome.storage.local.get('global_environment_environment')).global_environment_environment || null)")
        ctx.expect(environment.contains(serverURL), "still pointed at the local server", environment.contains("localhost") ? "local" : "not local")
        ctx.log("BITWARDEN|its welcome page closed \(welcomeClosed) times")
        // Errors the popup reports from here on (their text only, the account's address masked).
        _ = await run(handle, """
          window.__dewErrors = [];
          const keep = (s) => { if (window.__dewErrors.length < 20) window.__dewErrors.push(String(s).replace(/\\s+/g, ' ').slice(0, 160)); };
          const original = console.error.bind(console);
          console.error = (...a) => { keep(a.map((x) => (x && x.message) || x).join(' ')); original(...a); };
          addEventListener('error', (e) => keep('error: ' + e.message));
          addEventListener('unhandledrejection', (e) => keep('rejection: ' + ((e.reason && e.reason.message) || e.reason)));
          return true;
          """)

        // Sign in through its own pages: the address, Continue, then the password.
        let secrets = Self.jsonString(String(data: try JSONSerialization.data(withJSONObject: ["e": account.email, "p": account.password]), encoding: .utf8) ?? "{}")
        let set = """
          const put = (el, v) => { el.focus(); el.value = v; el.dispatchEvent(new Event('input', { bubbles: true })); el.dispatchEvent(new Event('change', { bubbles: true })); };
          const press = (re) => { const b = [...document.querySelectorAll('button')].find((b) => re.test(b.textContent) && !b.disabled); if (b) b.click(); return !!b; };
          """
        let first = await run(handle, set + """
          const email = document.querySelector('input[type=email], input[formcontrolname=email]');
          if (!email) return 'no address field';
          put(email, JSON.parse(\(secrets)).e);
          await new Promise((r) => setTimeout(r, 300));
          return press(/continue/i) ? 'continued' : 'no continue button';
          """)
        ctx.log("BITWARDEN|address step: \(first)")
        _ = await Self.poll(20) { (await run(handle, "return !!document.querySelector('input[type=password]')")) == "true" }
        ctx.log("BITWARDEN|password page: \(await shape(handle))")
        let second = await run(handle, set + """
          const field = document.querySelector('input[type=password]');
          if (!field) return 'no password field';
          put(field, JSON.parse(\(secrets)).p);
          await new Promise((r) => setTimeout(r, 300));
          const submit = [...document.querySelectorAll('button[type=submit]')].find((b) => !b.disabled);
          if (submit) { submit.click(); return 'submitted'; }
          return press(/^\\s*(log in|unlock)\\s*$/i) ? 'submitted' : 'no log-in button';
          """)
        ctx.log("BITWARDEN|password step: \(second)")
        let signedIn = await Self.poll(60) {
          guard vault.tokenAnswers > 1 else { return false }
          return (await run(handle, "return location.hash")).hasPrefix("#/tabs")
        }
        // The hosts its popup reached (resource timing; hosts only): never Bitwarden's own servers.
        let hosts = await run(handle, """
          const seen = {};
          for (const e of performance.getEntriesByType('resource')) { try { const h = new URL(e.name).host; if (!e.name.startsWith('chrome-extension:')) seen[h] = (seen[h] || 0) + 1; } catch (x) {} }
          return JSON.stringify(seen);
          """)
        ctx.log("BITWARDEN|hosts its popup reached: \(hosts)")
        ctx.expect(!hosts.lowercased().contains("bitwarden.com") && !hosts.lowercased().contains("bitwarden.eu"), "no request to Bitwarden's own servers", hosts)
        ctx.log("BITWARDEN|signed in \(signedIn); token answers at the local server \(vault.tokenAnswers); popup now: \(await shape(handle))")
        if !signedIn {
          // Why not: the server's answers (paths and status codes) and the popup's own message (its UI text, short).
          ctx.log("BITWARDEN|server answers: \(vault.answers.suffix(16))")
          let message = await run(handle, """
            const el = [...document.querySelectorAll('[role=alert], bit-toast, .toast, bit-callout, .tw-text-danger, bit-error, .error')]
              .map((e) => e.textContent.trim().replace(/\\s+/g, ' ')).filter((s) => s).slice(0, 3);
            return JSON.stringify(el.map((s) => s.slice(0, 80)));
            """)
          ctx.log("BITWARDEN|popup message: \(message.replacingOccurrences(of: accountName, with: "<account>"))")
          let errors = await run(handle, "return JSON.stringify(window.__dewErrors || null)")
          ctx.log("BITWARDEN|popup errors: \(errors.replacingOccurrences(of: account.email, with: "<address>").replacingOccurrences(of: accountName, with: "<account>"))")
          let typed = await run(handle, "const e = document.querySelector('input[type=email]'), p = document.querySelector('input[type=password]'); return (e ? e.value.length : -1) + ' ' + (p ? p.value.length : -1)")
          ctx.log("BITWARDEN|field lengths now (address, password): \(typed)")
        }
        ctx.expect(vault.tokenAnswers > 1, "its sign-in went to the local server (the account exists nowhere else; the first is the test's own)")
        ctx.log("BITWARDEN|its Chromium popup's getURL: \(await run(handle, "return chrome.runtime.getURL('') + ' id ' + chrome.runtime.id + '; typeof browser ' + typeof browser + (typeof browser !== 'undefined' && browser.runtime ? ' browser.getURL ' + browser.runtime.getURL('') : '')"))")
        try ctx.require(signedIn, "Bitwarden signed in to the local vault")
        // Set up only once it has the vault: its items are what its inline menu offers, so without them no menu shows on
        // either engine. The server's answers by path, counts only.
        let synced = await Self.poll(60) { vault.syncAnswers > 0 }
        // And its popup lists the vault's login (by its name, a placeholder): what its inline menu then offers.
        var listed = await Self.poll(30) { (await run(handle, "return document.body.innerText.includes('Fixture') ? 'yes' : 'no'")) == "yes" }
        if !listed {
          system.closePopup()
          await ctx.sleep(2)
          handle = try await popup()
          listed = await Self.poll(30) { (await run(handle, "return document.body.innerText.includes('Fixture') ? 'yes' : 'no'")) == "yes" }
        }
        let shapes = vault.answers.map { $0.replacingOccurrences(of: #"[0-9a-fA-F-]{20,}"#, with: "<id>", options: .regularExpression) }
        let byPath = Dictionary(shapes.map { ($0, 1) }, uniquingKeysWith: +).sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }
        ctx.log("BITWARDEN|vault fetched from the local server \(vault.syncAnswers) times; its answers: \(byPath.joined(separator: ", "))")
        try ctx.require(synced, "setup settled: Bitwarden fetched the vault from the local server (else no menu shows on either engine)")
        if !listed { ctx.log("BITWARDEN|popup without the login: \(await shape(handle))") }
        try ctx.require(listed, "setup settled: Bitwarden's popup lists the vault's login (else no menu shows on either engine)")
        system.closePopup()

        // The login page on WebKit: its inline menu's frames are its own, and a person's clicks (into the field, then on the
        // login in its menu) fill it.
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/fields.html", query: ["n": "bitwarden"])
        // (Its address names no sign-in, which would keep the page in Chromium: `EngineSwitchLock`.)
        ctx.expectEqual(page.pageEngine, .webkit, "the login page is a WebKit page")
        let webkit = try ctx.unwrap(page as? WebKitBrowserHandle, "the WebKit page")
        page.reload(ignoringCache: false)
        try await ctx.waitForJS(page, "document.readyState === 'complete'", timeout: 20)
        await ctx.sleep(2)
        _ = try? await ctx.js(page, "(document.getElementById('u').focus(), document.getElementById('u').click(), true)", userGesture: true)
        let menu = await Self.poll(20) { WebKitExtensionBridge.shared.ownFrames(of: id, on: webkit).count > 0 }
        let frames = WebKitExtensionBridge.shared.ownFrames(of: id, on: webkit)
        ctx.log("BITWARDEN|its own frames on the page: \(frames.count) (\(frames.compactMap { $0.request.url?.path }.sorted().joined(separator: ", ")))")
        ctx.expect(menu, "its inline menu's frames came, as its own frames reaching Chromium")
        @MainActor func pagePoint(_ target: any BrowserHandle, _ x: Double, _ y: Double) -> NSPoint {
          let zoom = pow(1.2, target.state.zoomLevel), v = target.view
          return v.convert(NSPoint(x: x * zoom, y: v.isFlipped ? y * zoom : v.bounds.height - y * zoom), to: nil)
        }
        /// A click into the field, then where its list's first login sits (just under the field), the same on either
        /// engine; then whether the field holds the vault's username.
        @MainActor func mouseFill(_ target: any BrowserHandle) async -> Bool {
          _ = try? await ctx.js(target, "(document.getElementById('u').value = '', document.activeElement && document.activeElement.blur(), true)")
          let r = ((try? await ctx.js(target, "(() => { const b = document.getElementById('u').getBoundingClientRect(); return [b.left, b.top, b.right, b.bottom]; })()"))?.array ?? []).compactMap(\.double)
          guard r.count == 4 else { return false }
          await E2EInput.click(at: pagePoint(target, r[0] + 20, (r[1] + r[3]) / 2), in: w)
          await ctx.sleep(3)
          // The window as a person sees it then (the page only; Bitwarden's popup with the account is never pictured).
          _ = ctx.capture(w, "bitwarden/\(target.pageEngine.rawValue)-menu-open")
          for dy in [28.0, 40, 55] {
            await E2EInput.click(at: pagePoint(target, r[0] + 60, r[3] + dy), in: w)
            if await Self.poll(3, { (try? await ctx.js(target, "document.getElementById('u').value"))?.string == username }) {
              _ = ctx.capture(w, "bitwarden/\(target.pageEngine.rawValue)-filled")
              return true
            }
          }
          _ = ctx.capture(w, "bitwarden/\(target.pageEngine.rawValue)-after-clicks")
          return false
        }
        // The clicks need Dew in front (a background run's app isn't): said as the cause, not as a fill that failed.
        guard NSApp.isActive, w.isKeyWindow else {
          let front = NSWorkspace.shared.frontmostApplication.map { "\($0.localizedName ?? "?") (\($0.bundleIdentifier ?? "?"))" } ?? "none"
          throw E2EFailure(description: "the app wasn't frontmost at the click (in front: \(front); key window \(w.isKeyWindow)): run it in the foreground")
        }
        let mouseWebKit = await mouseFill(page)
        ctx.log("BITWARDEN|WebKit: filled by mouse \(mouseWebKit)")
        // The reference: the same page in Chromium.
        let (_, chromium) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/fields.html", query: ["n": "bitwarden-c"], alt: true)
        try await ctx.waitForJS(chromium, "document.readyState === 'complete'", timeout: 20)
        await ctx.sleep(2)
        let mouseChromium = await mouseFill(chromium)
        ctx.log("BITWARDEN|reference: \(chromium.pageEngine.rawValue) filled by mouse \(mouseChromium)")
        ctx.expect(mouseWebKit, "a click in its inline menu filled the page's field with the vault's login")
      }

      s.test("live: uBlock Origin Lite's popup over a WebKit page reads its tab and turns filtering off and on for the site, as over a Chromium page (activeTab from the toolbar click)",
             timeout: 300, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "ubol-first"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        let id = "ddkjiahejlhfcafbddmgiahcphecmpfh"
        try await WebKitExtensionsE2ESuites.installFromStore(ctx, id, "uBlock Origin Lite")
        try await ctx.waitUntil("it in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        var seen: [String: String] = [:]
        for alt in [true, false] {
          let engine = alt ? "Chromium" : "WebKit"
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "ubol-\(alt ? "c" : "w")"], alt: alt)
          let address = try ctx.unwrap(page.state.url, "the page's address")
          /// Whether uBO Lite may access the page in its tab (activeTab counts): through the stand-in on WebKit.
          @MainActor func access() -> String {
            guard !alt, let page = page as? WebKitBrowserHandle, let standIn = WebKitExtensionBridge.shared.chromiumTab(for: page, extension: id) else { return "-" }
            return DewExtensionBridge.canAccess(inBrowser: standIn.id.rawValue, extension: id, url: address) ? "yes" : "no"
          }
          let before = access()
          let answer = await Self.runInPopup(ctx, system, id, """
            const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
            if (!tab || !tab.url) return JSON.stringify({ tab: tab ? 'no address' : 'none' });
            const hostname = new URL(tab.url).hostname;
            const data = (h) => chrome.runtime.sendMessage({ what: 'popupPanelData', origin: 'https://' + h, hostname: h });
            const was = (await data(hostname)).level;
            const off = await chrome.runtime.sendMessage({ what: 'setFilteringMode', hostname, level: 0 });
            const now = (await data(hostname)).level;
            const back = await chrome.runtime.sendMessage({ what: 'setFilteringMode', hostname, level: was });
            return JSON.stringify({ tab: hostname, was, off, now, back });
            """)
          let after = access()
          ctx.log("UBOL-POPUP|\(engine)|page \(address.host ?? "-")|access before \(before), after the click \(after)|\(answer)")
          let parsed = (try? JSONSerialization.jsonObject(with: Data(answer.utf8))) as? [String: Any] ?? [:]
          ctx.expectEqual(parsed["tab"] as? String, address.host, "\(engine): its popup reads its tab")
          ctx.expectEqual((parsed["now"] as? NSNumber)?.intValue, 0, "\(engine): filtering off for the site")
          ctx.expectEqual((parsed["back"] as? NSNumber)?.intValue, (parsed["was"] as? NSNumber)?.intValue, "\(engine): and back on")
          seen[engine] = parsed["tab"] == nil ? "none" : "read"
        }
        ctx.expectEqual(seen["WebKit"], seen["Chromium"], "the popup over a WebKit page as over a Chromium page")
        // A public page, as the pause row opens them: the site on a Chromium page first, then on a WebKit page, and the
        // popup over the WebKit page. Its tab must be the WebKit page's stand-in (by id), not the Chromium page.
        let site = "www.timeanddate.com"
        for round in 1...3 {
          for alt in [true, false] {
            let listed = DRMRouteMatcher.e2eHosts
            DRMRouteMatcher.e2eHosts = alt ? [] : listed.union([site])
            defer { DRMRouteMatcher.e2eHosts = listed }
            let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "ubol-site-\(round)-\(alt)"], alt: alt)
            page.load(try ctx.unwrap(URL(string: "https://\(site)/"), "a public page"))
            await ctx.sleep(12)
            guard !alt else { continue }
            let webkit = page as? WebKitBrowserHandle
            let standIn = webkit.flatMap { WebKitExtensionBridge.shared.chromiumTab(for: $0, extension: id) }
            let standInTab = standIn.map { DewExtensionBridge.tabID(ofBrowser: $0.id.rawValue) } ?? -1
            let answer = await Self.runInPopup(ctx, system, id, """
              const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
              return JSON.stringify(!tab ? { tab: 'none' } : { id: tab.id, host: tab.url ? new URL(tab.url).hostname : 'no address' });
              """)
            let parsed = (try? JSONSerialization.jsonObject(with: Data(answer.utf8))) as? [String: Any] ?? [:]
            ctx.log("UBOL-SITE|round \(round)|engine \(page.pageEngine)|stand-in tab \(standInTab)|popup's tab \(answer)")
            ctx.expectEqual((parsed["id"] as? NSNumber)?.intValue, standInTab, "round \(round): its popup's tab is the WebKit page's")
            ctx.expectEqual(parsed["host"] as? String, site, "round \(round): with its address")
          }
        }
      }

      s.test("live: AdBlock on WebKit pages with each kind of frame: which kinds make its content scripts fail (measured; counts and WebKit's error text only)",
             timeout: 900, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "kinds-first"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        let id = ProcessInfo.processInfo.environment["DEW_KINDS_ID"] ?? "gighmmpiobklfepjocnamgkkbiglidom"
        try await WebKitExtensionsE2ESuites.installFromStore(ctx, id, id)
        try await ctx.waitUntil("it in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        await ctx.sleep(20)
        let alt = try ctx.unwrap(ctx.fixtures, "fixtures").url("/extension-matrix/light.html", ["k": "cross"], alt: true).absoluteString
        let kinds: [(String, String)] = [
          ("none", ""),
          ("same-origin", "const f = document.createElement('iframe'); f.src = '/extension-matrix/light.html?k=same'; document.body.appendChild(f);"),
          ("cross-site", "const f = document.createElement('iframe'); f.src = \(WebKitExtensionBridge.jsonString(alt)).replace('127.0.0.1', 'localhost'); document.body.appendChild(f);"),
          ("nested", "const f = document.createElement('iframe'); f.src = '/extension-matrix/framed.html?k=nested'; document.body.appendChild(f);"),
          ("about:blank written", "const f = document.createElement('iframe'); document.body.appendChild(f); f.contentDocument.open(); f.contentDocument.write('<p>written</p><div class=ad-banner>x</div>'); f.contentDocument.close();"),
          ("srcdoc", "const f = document.createElement('iframe'); f.srcdoc = '<p>srcdoc</p>'; document.body.appendChild(f);"),
          ("navigated", "const f = document.createElement('iframe'); f.src = '/extension-matrix/light.html?k=nav1'; document.body.appendChild(f); setTimeout(() => { f.src = '/extension-matrix/light.html?k=nav2'; }, 1500);"),
        ]
        // Its element hiding on a Chromium page at all: elements for its own generic selectors, hidden after 10 and 30 s.
        let own = ctx.engine.extensions.installedFolder(of: id).map { Self.genericHidingSelectors(in: $0.appending(path: "data/rules/abp")) } ?? []
        let simple = Array(own.filter { $0.range(of: "^[.#][A-Za-z][A-Za-z0-9_-]*$", options: .regularExpression) != nil }.prefix(300))
        let list = String(decoding: try JSONSerialization.data(withJSONObject: simple), as: UTF8.self)
        // On a host EasyList doesn't exempt from generic hiding (it exempts localhost and 127.0.0.1 themselves): the
        // fixture server at the IPv6 loopback, top document and same-origin frame. An address, not a name under
        // .localhost: WebKit's network process on macOS 15 finds no name there.
        let local = try ctx.unwrap(ctx.fixtures, "fixtures").url("/extension-matrix/elemhide.html", [:], alt: false)
        let namedURL = try ctx.unwrap(URL(string: "http://[::1]:\(try ctx.unwrap(local.port, "the fixture port"))\(local.path)"), "the IPv6 address")
        for alt in [true, false] {
          let listed = DRMRouteMatcher.e2eHosts
          DRMRouteMatcher.e2eHosts = alt ? [] : listed.union(["::1"])
          defer { DRMRouteMatcher.e2eHosts = listed }
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "kinds-hide"], alt: alt)
          page.load(namedURL)
          await ctx.sleep(4)
          let loaded = (try? await ctx.js(page, "document.documentElement.dataset.fixture || document.title"))?.string ?? "not loaded"
          _ = try? await ctx.js(page, """
            (window.__dewEls = null, (async () => { const frame = document.getElementById('frame');
              if (!frame.contentDocument || frame.contentDocument.readyState !== 'complete') await new Promise((r) => frame.addEventListener('load', r, { once: true }));
              const add = (doc) => \(list).map((s) => { const e = doc.createElement('div'); if (s[0] === '.') e.className = s.slice(1); else e.id = s.slice(1);
                e.textContent = 'x'; doc.body.appendChild(e); return e; });
              window.__dewEls = { top: add(document), frame: add(frame.contentDocument) }; })(), true)
            """)
          let count = "JSON.stringify({ top: window.__dewEls.top.filter((e) => getComputedStyle(e).display === 'none').length, frame: window.__dewEls.frame.filter((e) => e.ownerDocument.defaultView.getComputedStyle(e).display === 'none').length })"
          await ctx.sleep(10)
          let early = (try? await ctx.js(page, count))?.string ?? "-"
          await ctx.sleep(15)
          let late = (try? await ctx.js(page, count))?.string ?? "-"
          ctx.log("KINDS-HIDE|\(alt ? "Chromium" : "WebKit")|\(page.pageEngine)|\(loaded)|\(early) at 10 s, \(late) at 25 s of \(simple.count)")
        }
        for (name, script) in kinds {
          let before = (host.context(for: id)?.errors ?? []).map(\.localizedDescription)
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "kinds-\(name.prefix(6))"])
          if !script.isEmpty { _ = try? await ctx.js(page, "(() => { \(script) return true; })()") }
          await ctx.sleep(8)
          let after = (host.context(for: id)?.errors ?? []).map(\.localizedDescription)
          let new = after.count > before.count ? Array(after[before.count...]) : []
          ctx.log("KINDS|\(name)|\(new.count) new errors|\(Set(new.map { String($0.prefix(140)) }).sorted().joined(separator: " // "))")
        }
        try? await ctx.engine.extensions.uninstall(id)
      }

      s.test("live: AdBlock's content scripts know their frame over its own pause on a WebKit page (a copy of the store's AdBlock whose worker records each get-filters-config from a frame it doesn't know, with Dew's frame trace around it; frame ids, counts and times only)",
             timeout: 2400, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "diag-first"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        let store = "gighmmpiobklfepjocnamgkkbiglidom"
        let extensions = ctx.engine.extensions
        try await WebKitExtensionsE2ESuites.installFromStore(ctx, store, "AdBlock")
        let installed = try ctx.unwrap(extensions.installedFolder(of: store), "AdBlock's folder")
        // A copy of it whose worker records, for each get-filters-config from a frame it doesn't know, the frame's id,
        // whether it knows the tab's top, and the last webNavigation events it had for that tab.
        let fm = FileManager.default
        let copy = fm.temporaryDirectory.appending(path: "e2e-adblock-diag-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.copyItem(at: installed, to: copy)
        ctx.onCleanup { try? fm.removeItem(at: copy) }
        try? fm.removeItem(at: copy.appending(path: "_metadata"))
        let manifestURL = copy.appending(path: "manifest.json")
        var manifest = try ctx.unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any], "its manifest")
        manifest["key"] = nil
        manifest["update_url"] = nil
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
        let worker = try ctx.unwrap((manifest["background"] as? [String: Any])?["service_worker"] as? String, "its worker")
        let workerURL = copy.appending(path: worker)
        var source = try String(contentsOf: workerURL, encoding: .utf8)
        let marker = "case \"ewe:get-filters-config\": {"
        guard source.contains(marker) else { throw E2EFailure(description: "no get-filters-config handler in \(worker)") }
        source = source.replacingOccurrences(of: marker, with: marker + """

          if (!getFrameInfo(sender.tab.id, sender.frameId)) { (self.__dewMiss = self.__dewMiss || []).push({ tabId: sender.tab.id,
            frameId: sender.frameId, top: !!getFrameInfo(sender.tab.id, 0), at: Date.now() - self.__dewStart,
            seen: self.__dewNav.filter((e) => e.tabId === sender.tab.id && (e.frameId === 0 || e.e !== 'BeforeNavigate')).slice(-24) }); }
          (self.__dewAsks = self.__dewAsks || { known: 0, unknown: 0 })[getFrameInfo(sender.tab.id, sender.frameId) ? 'known' : 'unknown'] += 1;
        """)
        source = """
          self.__dewStart = Date.now(); self.__dewNav = [];
          for (const n of ['onBeforeNavigate', 'onCommitted', 'onErrorOccurred', 'onHistoryStateUpdated']) chrome.webNavigation[n].addListener((d) => {
            self.__dewNav.push({ e: n.slice(2), tabId: d.tabId, frameId: d.frameId, parent: d.parentFrameId, at: Date.now() - self.__dewStart,
              error: d.error || undefined, transition: d.frameId === 0 ? d.transitionType : undefined,
              qualifiers: d.frameId === 0 && d.transitionQualifiers ? d.transitionQualifiers.join(',') : undefined });
            if (self.__dewNav.length > 600) self.__dewNav.shift(); });
          chrome.tabs.onRemoved.addListener((id) => self.__dewNav.push({ e: 'TabRemoved', tabId: id, at: Date.now() - self.__dewStart }));
          chrome.runtime.onMessage.addListener((m, s, reply) => { if (m && m.dewDiag) {
            reply({ started: self.__dewStart, asks: self.__dewAsks || null, misses: self.__dewMiss || [] }); return true; } });

          """ + source
        try source.write(to: workerURL, atomically: true, encoding: .utf8)
        try await extensions.uninstall(store)
        let id = try await extensions.loadUnpacked(at: copy)
        ctx.onCleanup { try? await extensions.uninstall(id) }
        await extensions.refresh()
        try await ctx.waitUntil("the copy in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        await ctx.sleep(20)
        let calls = try ctx.unwrap(Self.pauseCalls[store], "AdBlock's pause calls")
        let entry = Entry(id: id, name: "AdBlock (diagnostic copy)", feature: .blocksAds)
        Self.notShown = 0
        WebKitExtensionBridge.shared.frameTraceLimit = 200_000
        WebKitExtensionBridge.shared.sizesStorageChanges = true
        ctx.onCleanup { WebKitExtensionBridge.shared.sizesStorageChanges = false }
        ctx.onCleanup { WebKitExtensionBridge.shared.frameTraceLimit = 1000 }
        for round in 1...2 {
          await Self.pauseOnSite(ctx, app, d, w, entry, calls)
          let hostnames = (host.context(for: id)?.errors ?? []).filter { $0.localizedDescription.contains("reading 'hostname'") }.count
          ctx.log("DIAG|round \(round)|hostname errors so far \(hostnames)|call order \(WebKitExtensionBridge.shared.frameCallOrder)")
        }
        // A WebKit page that didn't show: watched for 15 minutes, Dew doing nothing about it, for whether the relay's
        // WebKit call returns and whether a new WebKit page shows again.
        if Self.notShown > 0 {
          let watched = Date()
          let answersAtStart = host.relayAnswerHistory[id]?.count ?? 0
          var answeredAt: Int?, shownAt: Int?
          // No apply running (its last step is the scripts step, or nothing): nothing to wait for from the relay.
          let lastStep = host.relayConnects.last { $0.contains(id) && $0.contains(" step ") && !$0.hasSuffix("step connected") } ?? ""
          if lastStep.isEmpty || lastStep.hasSuffix("step scripts") || lastStep.contains("disconnected") { answeredAt = 0 }
          while Date().timeIntervalSince(watched) < 900, answeredAt == nil || shownAt == nil {
            let s = Int(Date().timeIntervalSince(watched))
            if answeredAt == nil, (host.relayAnswerHistory[id]?.count ?? 0) > answersAtStart { answeredAt = s }
            if shownAt == nil, (try? await Self.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "diag-recover-\(s)"])) != nil { shownAt = Int(Date().timeIntervalSince(watched)) }
            let last = host.relayConnects.last { $0.contains(id) }?.replacingOccurrences(of: id, with: "") ?? "-"
            ctx.log("RECOVERY|\(s) s|relay answered \(answeredAt.map { "at \($0) s" } ?? "not yet") (last step \(last))|a new WebKit page \(shownAt.map { "shown at \($0) s" } ?? "not shown")|\(Self.pressure())")
            if answeredAt == nil || shownAt == nil { await ctx.sleep(30) }
          }
          ctx.log("RECOVERY|after \(Int(Date().timeIntervalSince(watched))) s: the relay's call \(answeredAt.map { "returned at \($0) s" } ?? "never returned") ; WebKit pages \(shownAt.map { "showed again at \($0) s" } ?? "never showed again")")
        }
        // What the worker recorded, asked from a WebKit page's content world (Dew's shim sends it to the worker).
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "diag-read"])
        let webkit = try ctx.unwrap(page as? WebKitBrowserHandle, "a WebKit page")
        var read: Any?
        for _ in 0..<15 where (read as? String)?.hasPrefix("{") != true {
          await ctx.sleep(2)
          read = try? await webkit.webView.callAsyncJavaScript("return JSON.stringify(await chrome.runtime.sendMessage({ dewDiag: true }));",
                                                             arguments: [:], in: nil, contentWorld: WebKitExtensionBridge.world(id))
        }
        ctx.log("DIAG|worker|\((read as? String) ?? "no answer")")
        // Dew's own trace around each of the first misses (the same clock: ms since 1970), for that stand-in.
        let diag = (try? JSONSerialization.jsonObject(with: Data(((read as? String) ?? "{}").utf8))) as? [String: Any] ?? [:]
        let started = (diag["started"] as? NSNumber)?.intValue ?? 0
        for miss in ((diag["misses"] as? [[String: Any]]) ?? []).prefix(4) {
          let at = started + ((miss["at"] as? NSNumber)?.intValue ?? 0)
          let tab = (miss["tabId"] as? NSNumber)?.intValue ?? -1
          let lines = WebKitExtensionBridge.shared.frameTrace.filter { line in
            let parts = line.split(separator: " ", maxSplits: 2)
            guard parts.count == 3, let ms = Int(parts[0]), parts[1] == "t\(tab)" else { return false }
            return ms >= at - 2000 && ms <= at + 100
          }
          ctx.log("DIAG-TRACE|miss frame \(miss["frameId"] ?? "-") at \(at)|\(lines.joined(separator: " ; "))")
        }
        ctx.expect(diag["asks"] != nil, "the worker's record was read", (read as? String) ?? "no answer")
        ctx.expectEqual((diag["misses"] as? [Any])?.count ?? -1, 0, "every get-filters-config came from a frame AdBlock's worker knew (\(diag["asks"] ?? "-"))")
        ctx.log("DIAG|stand-in tab ids now \(WebKitExtensionBridge.shared.standInTabIDs(of: host))")
      }

      s.test("live: two blockers pausing on a site at once (AdBlock and uBlock Origin Lite), measured: the app's main thread while each relay applies its change, alone and both at once (stalls and relay steps only)",
             timeout: 1500, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "two-first"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        let blockers = [("gighmmpiobklfepjocnamgkkbiglidom", "AdBlock"), ("ddkjiahejlhfcafbddmgiahcphecmpfh", "uBlock Origin Lite")]
        for (id, name) in blockers {
          try await WebKitExtensionsE2ESuites.installFromStore(ctx, id, name)
          try await ctx.waitUntil("\(name) in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
        }
        /// Until neither relay has logged a step for 20 s (their first applies after install done), 6 minutes at most.
        @MainActor func quiet(_ label: String) async {
          let started = Date()
          var count = host.relayConnects.count, still = Date()
          while Date().timeIntervalSince(started) < 360 {
            await ctx.sleep(2)
            if host.relayConnects.count != count { count = host.relayConnects.count; still = Date() }
            if Date().timeIntervalSince(still) > 20 { break }
          }
          ctx.log("TWO-BLOCKERS|\(label): quiet after \(Int(Date().timeIntervalSince(started))) s")
        }
        let site = "www.timeanddate.com"
        @MainActor func front() async throws {
          let listed = DRMRouteMatcher.e2eHosts
          DRMRouteMatcher.e2eHosts = listed.union([site])
          defer { DRMRouteMatcher.e2eHosts = listed }
          let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "two-blockers"])
          page.load(try ctx.unwrap(URL(string: "https://\(site)/"), "the site"))
          await ctx.sleep(12)
        }
        /// Extension `id`'s popup over the page in front, running its call `body`.
        @MainActor func call(_ id: String, _ body: String) async -> String {
          system.togglePopup(id)
          defer { if system.popup?.extensionID == id { system.closePopup() } }
          guard await Self.poll(15, { system.popup?.extensionID == id && system.popup?.handle != nil }), let popup = system.popup?.handle else { return "no popup" }
          _ = await Self.poll(20) { (try? await ctx.js(popup, "!!(window.chrome && chrome.runtime && chrome.tabs)"))?.truthy == true }
          _ = try? await ctx.js(popup, """
            (() => { window.__dewTwo = null; (async () => { const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
              if (!tab || !tab.url) return 'no tab'; const host = new URL(tab.url).hostname; \(body) })()
              .then((r) => { window.__dewTwo = String(r); }, (e) => { window.__dewTwo = 'error: ' + e; }); return true; })()
            """)
          var answer = ""
          _ = await Self.poll(20) { answer = (try? await ctx.js(popup, "window.__dewTwo == null ? '' : String(window.__dewTwo)"))?.string ?? ""; return !answer.isEmpty }
          return answer.isEmpty ? "no answer" : String(answer.prefix(40))
        }
        /// The main thread over `seconds` after `act`, and the relays' steps meanwhile.
        @MainActor func measure(_ label: String, seconds: Double, _ act: () async -> Void) async {
          let stalls = MainThreadStalls()
          let logStart = host.relayConnects.count
          stalls.start()
          await act()
          await ctx.sleep(seconds)
          stalls.stop()
          let steps = host.relayConnects.dropFirst(logStart).map { line in blockers.reduce(line) { $0.replacingOccurrences(of: $1.0, with: $1.1 + " ") } }
          ctx.log("TWO-BLOCKERS|\(label)|macOS \(ProcessInfo.processInfo.operatingSystemVersionString)|main thread \(stalls.summary)|relay \(steps.suffix(40).joined(separator: "; "))")
        }
        await quiet("after install")
        try await front()
        let adblock = try ctx.unwrap(Self.pauseCalls[blockers[0].0], "AdBlock's calls"), ubol = try ctx.unwrap(Self.pauseCalls[blockers[1].0], "uBO Lite's calls")
        await measure("AdBlock's pause alone", seconds: 60) { ctx.log("TWO-BLOCKERS|AdBlock pause: \(await call(blockers[0].0, adblock.pause))") }
        await measure("AdBlock's resume alone", seconds: 60) { ctx.log("TWO-BLOCKERS|AdBlock resume: \(await call(blockers[0].0, adblock.resume))") }
        await quiet("after the single apply")
        await measure("both pause at once", seconds: 90) {
          ctx.log("TWO-BLOCKERS|AdBlock pause: \(await call(blockers[0].0, adblock.pause))")
          ctx.log("TWO-BLOCKERS|uBO Lite pause: \(await call(blockers[1].0, ubol.pause))")
        }
        await measure("both resume at once", seconds: 90) {
          ctx.log("TWO-BLOCKERS|AdBlock resume: \(await call(blockers[0].0, adblock.resume))")
          ctx.log("TWO-BLOCKERS|uBO Lite resume: \(await call(blockers[1].0, ubol.resume))")
        }
      }

      s.test("live: element hiding on public pages, AdBlock and Adblock Plus, Chromium and WebKit (counts of elements their own lists' generic selectors match, and how many are hidden; read only)",
             timeout: 1500, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "elemhide-first"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        let extensions = ctx.engine.extensions
        let sites = ["www.timeanddate.com", "www.dictionary.com", "www.wunderground.com"]
        for (id, name) in [("gighmmpiobklfepjocnamgkkbiglidom", "AdBlock"), ("cfhdojbkjhnklbpkdaibdccddilifddb", "Adblock Plus")] {
          // The relay's answers outlive an uninstall: this install's are the ones after these.
          let answersAtInstall = host.relayAnswerHistory[id]?.count ?? 0
          try await WebKitExtensionsE2ESuites.installFromStore(ctx, id, name)
          try await ctx.waitUntil("\(name) in WebKit", timeout: 60) { host.statuses.first { $0.id == id }?.loaded == true }
          // Its rules in WebKit: an apply of this install's that went through, and no compile of its after it (WebKit
          // compiles its whole list in whichever step changes it first: a minute and a half for these lists).
          try? await ctx.waitUntil("\(name)'s rules applied in WebKit", timeout: 150, poll: 2) {
            (host.relayAnswerHistory[id] ?? []).dropFirst(answersAtInstall).contains { (a: [String: Any]) -> Bool in
              (a["applied"] as? NSNumber)?.boolValue == true } && !host.compiling.contains(id)
          }
          // The generic element-hiding selectors (no domain) of its biggest bundled list.
          let selectors = extensions.installedFolder(of: id).map { Self.genericHidingSelectors(in: $0.appending(path: "data/rules/abp")) } ?? []
          ctx.log("ELEMHIDE|\(name)|\(selectors.count) generic selectors")
          let list = String(decoding: try JSONSerialization.data(withJSONObject: selectors), as: UTF8.self)
          for site in sites {
            for alt in [true, false] {
              let listed = DRMRouteMatcher.e2eHosts
              DRMRouteMatcher.e2eHosts = alt ? [] : listed.union([site])
              defer { DRMRouteMatcher.e2eHosts = listed }
              guard let (_, page) = try? await Self.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "elemhide-\(site.prefix(8))"], alt: alt) else { continue }
              page.load(try ctx.unwrap(URL(string: "https://\(site)/"), "a public page"))
              await ctx.sleep(15)
              let engine = page.pageEngine == .webkit ? "WebKit" : "Chromium"
              _ = try? await ctx.js(page, """
                (window.__dewHide = null, (() => {
                  const sels = \(list);
                  const count = (doc) => {
                    const matched = new Set();
                    for (const s of sels) { try { doc.querySelectorAll(s).forEach((e) => matched.add(e)); } catch (e) {} }
                    let hidden = 0;
                    for (const e of matched) { const st = doc.defaultView.getComputedStyle(e); if (st.display === 'none' || st.visibility === 'hidden') hidden++; }
                    return { matched: matched.size, hidden };
                  };
                  const out = { top: count(document), frames: { matched: 0, hidden: 0 }, unreadableFrames: 0 };
                  for (const f of document.querySelectorAll('iframe')) {
                    let doc = null; try { doc = f.contentDocument; } catch (e) {}
                    if (!doc || !doc.body) { out.unreadableFrames++; continue; }
                    const c = count(doc); out.frames.matched += c.matched; out.frames.hidden += c.hidden;
                  }
                  window.__dewHide = JSON.stringify(out);
                })(), true)
                """, timeout: 60)
              let result = (try? await ctx.waitForJS(page, "window.__dewHide", timeout: 60))?.string ?? "no answer"
              ctx.log("ELEMHIDE|\(name)|\(site)|\(engine)|\(result)")
              if !alt { await Self.logFrameKinds(ctx, page, host, id, label: "\(name) \(site)") }
            }
          }
          ctx.log("ELEMHIDE|\(name)|WebKit errors \((host.context(for: id)?.errors ?? []).count)")
          try? await extensions.uninstall(id)
          await extensions.refresh()
        }
      }

      s.test("live: DuckDuckGo's dynamic rules replayed in WebKit's engine alone and in Chromium: the smallest set that lets a tracker through on WebKit (delta debugging, read-only page loads)",
             timeout: 2700, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let ddg = "bkdgflcldnnnapblkhphbgpggdiikppg"
        let site = "www.timeanddate.com"
        let trackerHosts = "google-analytics|googletagmanager|doubleclick|googlesyndication|scorecardresearch|quantserve|amazon-adsystem|criteo|adnxs"
        _ = try await Self.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "ddg-replay"])
        try await WebKitExtensionsE2ESuites.installFromStore(ctx, ddg, "DuckDuckGo Privacy Essentials")
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("DuckDuckGo's dynamic rules applied in WebKit", timeout: 180, poll: 2) {
          (host.relayAnswerHistory[ddg] ?? []).contains { ((($0["report"] as? [String: Any])?["ms"] as? [String: Any])?["dynamic"] as? NSNumber)?.intValue ?? 0 > 1000 }
        }
        let browser = try ctx.unwrap(WebKitExtensionBridge.shared.readyStandInBrowser(of: host, allowingPrivate: false), "a stand-in")
        let json: String = await withCheckedContinuation { done in
          let started = DewExtensionBridge.extensionState(inBrowser: browser, extension: ddg) { _, json in done.resume(returning: json) }
          if !started { done.resume(returning: "") }
        }
        let state = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        let all = state["dynamicRules"] as? [[String: Any]] ?? []
        let session = state["sessionRules"] as? [[String: Any]] ?? []
        ctx.log("REPLAY|\(all.count) dynamic rules, \(session.count) session rules, rulesets on \(state["enabledRulesets"] ?? "-")")
        for rule in session {
          let body = (try? JSONSerialization.data(withJSONObject: rule, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? "\(rule)"
          ctx.log("REPLAY-SESSION|\(body.prefix(900))")
        }
        // Its own static rulesets (its WebKit copy's files), to replay as Dew applies them.
        let ddgFolder = try ctx.unwrap(host.cloneFolder(of: ddg), "DuckDuckGo's WebKit copy")
        let ddgManifest = (try? JSONSerialization.jsonObject(with: Data(contentsOf: ddgFolder.appending(path: "manifest.json")))) as? [String: Any] ?? [:]
        let ddgResources = ((ddgManifest["declarative_net_request"] as? [String: Any])?["rule_resources"] as? [[String: Any]]) ?? []
        var ddgStatic: [[String: Any]] = []
        for resource in ddgResources where resource["enabled"] as? Bool == true {
          if let path = resource["path"] as? String,
             let rules = (try? JSONSerialization.jsonObject(with: Data(contentsOf: ddgFolder.appending(path: path)))) as? [[String: Any]] { ddgStatic += rules }
        }
        ctx.log("REPLAY|its static rules on by default: \(ddgStatic.count)")
        try? await ctx.engine.extensions.uninstall(ddg)
        await ctx.engine.extensions.refresh()

        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appending(path: "e2e-ddg-replay-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: scratch) }
        var runs = 0
        /// An extension folder whose one ruleset is `rules`.
        func folder(_ rules: [[String: Any]]) throws -> URL {
          runs += 1
          let root = scratch.appending(path: "probe-\(runs)", directoryHint: .isDirectory)
          try fm.createDirectory(at: root, withIntermediateDirectories: true)
          let manifest: [String: Any] = ["manifest_version": 3, "name": "Replay \(runs)", "version": "1.0", "permissions": ["declarativeNetRequest"],
                                         "host_permissions": ["<all_urls>"],
                                         "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules.json"]]]]
          try JSONSerialization.data(withJSONObject: manifest).write(to: root.appending(path: "manifest.json"))
          try JSONSerialization.data(withJSONObject: rules).write(to: root.appending(path: "rules.json"))
          return root
        }
        /// The tracker hosts that reached the network on the public page, in WebKit's engine with `rules` alone.
        @MainActor func webkitHosts(_ rules: [[String: Any]]) async throws -> [String] {
          let controller = WKWebExtensionController(configuration: .nonPersistent())
          let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: try folder(rules)))
          context.hasAccessToPrivateData = true
          WebKitExtensionHost.grant(.atInstall, to: context)
          try controller.load(context)
          defer { try? controller.unload(context) }
          let configuration = WKWebViewConfiguration()
          configuration.webExtensionController = controller
          configuration.websiteDataStore = .nonPersistent()
          let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 900), configuration: configuration)
          // Its rules compiled before the page loads (a big set takes a while).
          await ctx.sleep(rules.count > 500 ? 8 : 2)
          view.load(URLRequest(url: try ctx.unwrap(URL(string: "https://\(site)/"), "the page")))
          await ctx.sleep(15)
          let hosts = (try? await view.evaluateJavaScript("""
            JSON.stringify(performance.getEntriesByType('resource').map((e) => { try { return new URL(e.name).host; } catch (x) { return ''; } })
              .filter((h) => /\(trackerHosts)/.test(h)))
            """) as? String) ?? "[]"
          return ((try? JSONSerialization.jsonObject(with: Data(hosts.utf8))) as? [String] ?? []).sorted()
        }
        let leaking = { (hosts: [String]) in hosts.contains { $0.contains("doubleclick") } }
        // As Dew's relay applies them: its static rules as a ruleset, the rest through the extension's own calls.
        @MainActor func webkitHostsLayered(dynamic: [[String: Any]], session: [[String: Any]], statics: [[String: Any]]) async throws -> String {
          let root = try folder(statics)
          let manifest: [String: Any] = ["manifest_version": 3, "name": "Replay layered", "version": "1.0",
                                         "permissions": ["declarativeNetRequest", "nativeMessaging"], "host_permissions": ["<all_urls>"],
                                         "background": ["service_worker": "bg.js"],
                                         "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules.json"]]]]
          try JSONSerialization.data(withJSONObject: manifest).write(to: root.appending(path: "manifest.json"))
          try Data("""
            const port = chrome.runtime.connectNative('dew');
            port.onMessage.addListener(async (m) => {
              const out = {};
              try { await chrome.declarativeNetRequest.updateDynamicRules({ addRules: m.dynamic }); out.dynamic = 'ok'; } catch (e) { out.dynamic = String(e && e.message || e).slice(0, 300); }
              try { await chrome.declarativeNetRequest.updateSessionRules({ addRules: m.session }); out.session = 'ok'; } catch (e) { out.session = String(e && e.message || e).slice(0, 300); }
              port.postMessage(out);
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
          try await ctx.waitUntil("the replay's background", timeout: 30) { catcher.message?["hello"] as? Bool == true }
          // Without the regular expressions WebKit refuses (the relay leaves them out too).
          let usable = dynamic.filter { (($0["condition"] as? [String: Any])?["regexFilter"]) == nil }
          catcher.port?.sendMessage(["dynamic": usable, "session": session]) { _ in }
          try await ctx.waitUntil("its rules set", timeout: 120) { catcher.messages.count > 1 }
          let configuration = WKWebViewConfiguration()
          configuration.webExtensionController = controller
          configuration.websiteDataStore = .nonPersistent()
          let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 900), configuration: configuration)
          await ctx.sleep(5)
          view.load(URLRequest(url: try ctx.unwrap(URL(string: "https://\(site)/"), "the page")))
          await ctx.sleep(15)
          let hosts = (try? await view.evaluateJavaScript("""
            JSON.stringify(performance.getEntriesByType('resource').map((e) => { try { return new URL(e.name).host; } catch (x) { return ''; } })
              .filter((h) => /\(trackerHosts)/.test(h)))
            """) as? String) ?? "[]"
          return "\(catcher.messages[1]) \(hosts)"
        }
        ctx.log("REPLAY-LAYERED|dynamic only|\(try await webkitHostsLayered(dynamic: all, session: [], statics: []))")
        ctx.log("REPLAY-LAYERED|dynamic + session|\(try await webkitHostsLayered(dynamic: all, session: session, statics: []))")
        ctx.log("REPLAY-LAYERED|dynamic + session + its static rules|\(try await webkitHostsLayered(dynamic: all, session: session, statics: ddgStatic))")
        let full = try await webkitHosts(all)
        ctx.log("REPLAY|WebKit, all \(all.count) rules|\(full)")
        var current = all
        if leaking(full) {
          // Delta debugging: a chunk, else a complement, that still lets doubleclick through; finer chunks otherwise.
          var n = 2
          var tests = 0
          outer: while current.count >= 2, tests < 40 {
            let size = Int((Double(current.count) / Double(n)).rounded(.up))
            let chunks = stride(from: 0, to: current.count, by: size).map { Array(current[$0..<min($0 + size, current.count)]) }
            for chunk in chunks {
              tests += 1
              if leaking(try await webkitHosts(chunk)) { current = chunk; n = 2; ctx.log("REPLAY|chunk of \(chunk.count) still lets it through"); continue outer }
            }
            if n > 2 {
              for index in chunks.indices {
                let complement = chunks.enumerated().filter { $0.offset != index }.flatMap(\.element)
                tests += 1
                if leaking(try await webkitHosts(complement)) { current = complement; n = max(n - 1, 2); ctx.log("REPLAY|complement of \(complement.count) still lets it through"); continue outer }
              }
            }
            if n >= current.count { break }
            n = min(current.count, n * 2)
          }
          ctx.log("REPLAY|smallest set: \(current.count) rules after \(tests) loads")
          for rule in current.prefix(12) {
            let body = (try? JSONSerialization.data(withJSONObject: rule, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? "\(rule)"
            ctx.log("REPLAY-RULE|\(body.prefix(900))")
          }
          ctx.log("REPLAY|WebKit, the smallest set|\(try await webkitHosts(current))")
        } else {
          ctx.log("REPLAY|WebKit's engine alone blocks doubleclick with these rules: the difference is in how Dew applies them")
        }
        // Chromium with the same rules (the smallest set, or all), on the same page.
        let extensions = ctx.engine.extensions
        let probe = try await extensions.loadUnpacked(at: try folder(current))
        ctx.onCleanup { try? await extensions.uninstall(probe) }
        await extensions.refresh()
        await ctx.sleep(5)
        let listed = DRMRouteMatcher.e2eHosts
        DRMRouteMatcher.e2eHosts = []
        defer { DRMRouteMatcher.e2eHosts = listed }
        if let (_, page) = try? await Self.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "ddg-replay-c"], alt: true) {
          page.load(try ctx.unwrap(URL(string: "https://\(site)/"), "the page"))
          await ctx.sleep(15)
          let hosts = (try? await ctx.js(page, """
            JSON.stringify(performance.getEntriesByType('resource').map((e) => { try { return new URL(e.name).host; } catch (x) { return ''; } })
              .filter((h) => /\(trackerHosts)/.test(h)))
            """))?.string ?? "[]"
          ctx.log("REPLAY|Chromium (\(page.pageEngine == .chromium ? "Chromium page" : "not a Chromium page")), \(current.count) rules|\(hosts)")
        }
      }

      s.test("live: AdBlock's pause and resume reaching WebKit pages, measured: from the popup's call to WebKit holding the changed rules, 3 of each, AdBlock settled and no apply running (run alone for the time a person's Mac would see)",
             timeout: 1800, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let adblock = "gighmmpiobklfepjocnamgkkbiglidom"
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "pause-reach-first"])
        try await WebKitExtensionsE2ESuites.installFromStore(ctx, adblock, "AdBlock")
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        try await ctx.waitUntil("AdBlock in WebKit", timeout: 60) { host.statuses.first { $0.id == adblock }?.loaded == true }
        let calls = try ctx.unwrap(Self.pauseCalls[adblock], "AdBlock's pause calls")
        let site = "www.timeanddate.com"
        let listed = DRMRouteMatcher.e2eHosts
        DRMRouteMatcher.e2eHosts = listed.union([site])
        defer { DRMRouteMatcher.e2eHosts = listed }
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "pause-reach"])
        page.load(try ctx.unwrap(URL(string: "https://\(site)/"), "the site"))
        /// Settled: AdBlock's dynamic rules applied once (they come a few minutes after install), then no relay step for
        /// 20 s; 10 minutes at most.
        @MainActor func settled(_ label: String) async {
          let started = Date()
          var count = host.relayConnects.count, still = Date()
          while Date().timeIntervalSince(started) < 600 {
            await ctx.sleep(2)
            if host.relayConnects.count != count { count = host.relayConnects.count; still = Date() }
            let dynamic = (host.relayAnswerHistory[adblock] ?? []).contains { ((($0["report"] as? [String: Any])?["dynamicRules"] as? NSNumber)?.intValue ?? 0) > 0 }
            if dynamic, Date().timeIntervalSince(still) > 20 { break }
          }
          ctx.log("PAUSE-REACH|\(label): settled after \(Int(Date().timeIntervalSince(started))) s")
        }
        /// AdBlock's popup over the site's page running `body`: what it answered.
        @MainActor func call(_ body: String) async -> String {
          system.togglePopup(adblock)
          defer { if system.popup?.extensionID == adblock { system.closePopup() } }
          guard await Self.poll(15, { system.popup?.extensionID == adblock && system.popup?.handle != nil }), let popup = system.popup?.handle else { return "no popup" }
          _ = await Self.poll(20) { (try? await ctx.js(popup, "!!(window.chrome && chrome.runtime && chrome.tabs)"))?.truthy == true }
          _ = try? await ctx.js(popup, """
            (() => { window.__dewReach = null; (async () => { const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
              if (!tab || !tab.url) return 'no tab'; const host = new URL(tab.url).hostname; \(body) })()
              .then((r) => { window.__dewReach = String(r); }, (e) => { window.__dewReach = 'error: ' + e; }); return true; })()
            """)
          var answer = ""
          _ = await Self.poll(20) { answer = (try? await ctx.js(popup, "window.__dewReach == null ? '' : String(window.__dewReach)"))?.string ?? ""; return !answer.isEmpty }
          return answer.isEmpty ? "no answer" : String(answer.prefix(40))
        }
        /// The popup's `body`, then until WebKit holds AdBlock's changed dynamic rules (the relay's answer to a state
        /// whose rules differ from the last held), 5 minutes at most: the seconds from the call.
        @MainActor func reach(_ label: String, _ body: String) async -> Double? {
          let heldBefore = ((host.relayAnswerHistory[adblock]?.last?["report"] as? [String: Any])?["dynamicRules"] as? NSNumber)?.intValue
          let answersBefore = host.relayAnswerHistory[adblock]?.count ?? 0
          let logStart = host.relayConnects.count
          let started = Date()
          let answered = await call(body)
          var reached: Double?
          while Date().timeIntervalSince(started) < 300, reached == nil {
            await ctx.sleep(0.25)
            for answer in (host.relayAnswerHistory[adblock] ?? []).dropFirst(answersBefore) {
              let report = answer["report"] as? [String: Any] ?? [:]
              if report["superseded"] as? Bool == true { continue }
              if let sent = (report["dynamicRules"] as? NSNumber)?.intValue, sent != heldBefore { reached = Date().timeIntervalSince(started) }
            }
          }
          let steps = host.relayConnects.dropFirst(logStart).filter { $0.contains(adblock) }.map { $0.replacingOccurrences(of: adblock, with: "") }
          let ms = (host.relayAnswerHistory[adblock] ?? []).dropFirst(answersBefore).map { answer in
            ((answer["report"] as? [String: Any])?["ms"] as? [String: Any] ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
          }
          ctx.log("PAUSE-REACH|\(label)|answered \(answered)|reached WebKit after \(reached.map { String(format: "%.1f s", $0) } ?? "no change in 300 s")"
                  + "|applies \(ms.joined(separator: " / "))|relay \(steps.suffix(20).joined(separator: "; "))")
          return reached
        }
        await settled("after install")
        var times: [String: [Double]] = [:]
        for round in 1...3 {
          for (kind, body) in [("pause", calls.pause), ("resume", calls.resume)] {
            if let seconds = await reach("\(kind) \(round)", body) { times[kind, default: []].append(seconds) }
            await settled("after \(kind) \(round)")
          }
        }
        ctx.log("PAUSE-REACH|macOS \(ProcessInfo.processInfo.operatingSystemVersionString)|pause \(times["pause"] ?? []) s|resume \(times["resume"] ?? []) s")
        ctx.expect((times["pause"]?.count ?? 0) == 3 && (times["resume"]?.count ?? 0) == 3, "each pause and resume reached WebKit's copy",
                   "pause \(times["pause"] ?? []), resume \(times["resume"] ?? [])")
      }

      s.test("live: new WebKit tabs while AdBlock's rules compile (its install, a pause, a resume): whether AdBlock blocks the ad fixture's two ad scripts on each (counts only)",
             timeout: 2400, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let adblock = "gighmmpiobklfepjocnamgkkbiglidom"
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "compile-tabs-first"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        var tabs = 0
        let begun = Date()
        /// A new WebKit tab on the ad fixture: what its two ad scripts did, and what rule lists it had: the copies Dew gave it
        /// (AdBlock's, with that copy's age) or WebKit's own lists only, and whether AdBlock's rules were compiling.
        @MainActor func adsOnNewTab() async -> String {
          tabs += 1
          let mark = host.copyLog.count
          let compiling = host.compiling.contains(adblock)
          let copy = host.listCopies.copies[adblock].map { (c: WebKitRuleListCopies.Copy) -> String in String(format: "copy of %.0f s", c.modified.timeIntervalSince(begun)) } ?? "no copy"
          let opened = try? await Self.open(ctx, app, d, w, "/adblock/ads.html", query: ["n": "compile-tab-\(tabs)"])
          let given: [String] = host.copyLog.dropFirst(mark).filter { (l: String) -> Bool in l.contains("a new page got") }
          let lists: String = given.isEmpty ? "WebKit's own lists only" : given.map { (l: String) -> String in
            l.contains(adblock) ? "AdBlock's copy given" : "copies without AdBlock's" }.joined(separator: ", ")
          let note = "tab \(tabs): \(compiling ? "compiling" : "not compiling"), \(copy), \(lists)"
          guard let (_, page) = opened else { ctx.log("COMPILE-TAB-LISTS|\(note)|no page"); return "no page" }
          guard let ads = try? await ctx.waitForJS(page, "window.__ads", timeout: 30) else { ctx.log("COMPILE-TAB-LISTS|\(note)|no answer"); return "no answer" }
          let result = "adsense \(ads["adsense"].string ?? "?"), gpt \(ads["gpt"].string ?? "?")"
          ctx.log("COMPILE-TAB-LISTS|\(note)|\(result)")
          return result
        }
        let applying = { (since: Int) -> Bool in (host.relayAnswerHistory[adblock]?.count ?? 0) <= since }
        /// New tabs every few seconds while `busy`, 6 minutes at most: each one's ads, with when.
        @MainActor func during(_ label: String, _ started: Date, while busy: @MainActor () -> Bool) async -> [String] {
          var seen: [String] = []
          while busy(), Date().timeIntervalSince(started) < 360 {
            let result = await adsOnNewTab()
            seen.append(result)
            ctx.log("COMPILE-TABS|\(label)|\(String(format: "%.0f", Date().timeIntervalSince(started))) s|\(busy() ? "compiling" : "landed")|\(result)")
            await ctx.sleep(2)
          }
          let through = seen.filter { $0.hasPrefix("adsense loaded") }.count
          ctx.log("COMPILE-TABS|\(label)|\(seen.count) new tabs while it compiled, \(through) with the adsense script loaded")
          return seen
        }
        // Its install: tabs opened while its first apply runs (rulesets, then its dynamic rules). The relay's answers
        // outlive an uninstall (an earlier test's in this launch): this install's are the ones after these.
        let answersAtInstall = host.relayAnswerHistory[adblock]?.count ?? 0
        try await WebKitExtensionsE2ESuites.installFromStore(ctx, adblock, "AdBlock")
        try await ctx.waitUntil("AdBlock in WebKit", timeout: 60) { host.statuses.first { $0.id == adblock }?.loaded == true }
        let installed = Date()
        let dynamicApplied = { (host.relayAnswerHistory[adblock] ?? []).dropFirst(answersAtInstall).contains { ((($0["report"] as? [String: Any])?["dynamicRules"] as? NSNumber)?.intValue ?? 0) > 0 } }
        _ = await during("install", installed) { !dynamicApplied() }
        // Settled: no relay step for 20 s.
        var count = host.relayConnects.count, still = Date()
        while Date().timeIntervalSince(still) < 20, Date().timeIntervalSince(installed) < 900 {
          await ctx.sleep(2)
          if host.relayConnects.count != count { count = host.relayConnects.count; still = Date() }
        }
        var settled: [String] = []
        for _ in 1...3 { settled.append(await adsOnNewTab()) }
        ctx.log("COMPILE-TABS|settled|\(settled.joined(separator: " / "))")
        let calls = try ctx.unwrap(Self.pauseCalls[adblock], "AdBlock's pause calls")
        let site = "www.timeanddate.com"
        let listed = DRMRouteMatcher.e2eHosts
        DRMRouteMatcher.e2eHosts = listed.union([site])
        defer { DRMRouteMatcher.e2eHosts = listed }
        for (kind, body) in [("pause", calls.pause), ("resume", calls.resume)] {
          // The site's page in front, so the popup's call is for that site (not the fixture's).
          let (_, sitePage) = try await Self.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "compile-tabs-site"])
          sitePage.load(try ctx.unwrap(URL(string: "https://\(site)/"), "the site"))
          await ctx.sleep(10)
          let answers = host.relayAnswerHistory[adblock]?.count ?? 0
          system.togglePopup(adblock)
          guard await Self.poll(15, { system.popup?.extensionID == adblock && system.popup?.handle != nil }), let popup = system.popup?.handle else {
            ctx.log("COMPILE-TABS|\(kind)|no popup"); continue
          }
          _ = await Self.poll(20) { (try? await ctx.js(popup, "!!(window.chrome && chrome.runtime && chrome.tabs)"))?.truthy == true }
          let started = Date()
          _ = try? await ctx.js(popup, """
            (() => { (async () => { const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
              if (!tab || !tab.url) return 'no tab'; const host = new URL(tab.url).hostname; \(body) })(); return true; })()
            """)
          await ctx.sleep(1)
          system.closePopup()
          let seen = await during(kind, started) { applying(answers) }
          var after: [String] = []
          for _ in 1...2 { after.append(await adsOnNewTab()) }
          ctx.log("COMPILE-TABS|after the \(kind) landed|\(after.joined(separator: " / "))|copies \(host.copyLog.suffix(8))")
          // A new tab blocks while the change compiles as an open one does (Dew gives it copies of the lists).
          let through = seen.filter { $0.hasPrefix("adsense loaded") }.count
          ctx.expect(through == 0, "no new WebKit tab loads the adsense script AdBlock blocks while its \(kind) compiles", seen.joined(separator: " / "))
        }
        ctx.expect(settled.allSatisfy { $0.hasPrefix("adsense blocked") }, "settled, AdBlock blocks the adsense script on new tabs", settled.joined(separator: " / "))
      }

      s.test("live: AdBlock's pause on a site reaches that site's open and new WebKit pages at once, other sites and another extension's rules untouched, and its resume blocks again at once and still lands, and a pause again before the resume lands pauses at once (requests each page makes; counts only)",
             timeout: 1800, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let adblock = "gighmmpiobklfepjocnamgkkbiglidom"
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "pause-at-once-first"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        let extensions = ctx.engine.extensions
        // Another extension: one rule blocking `dew-other=b` (a pause of AdBlock's mustn't touch it).
        let fm = FileManager.default
        let other = fm.temporaryDirectory.appending(path: "e2e-other-blocker-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        ctx.onCleanup { try? fm.removeItem(at: other) }
        try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Dew other blocker", "version": "1.0",
                                                    "permissions": ["declarativeNetRequest"], "host_permissions": ["<all_urls>"],
                                                    "declarative_net_request": ["rule_resources": [["id": "main", "enabled": true, "path": "rules.json"]]]] as [String: Any])
          .write(to: other.appending(path: "manifest.json"))
        try JSONSerialization.data(withJSONObject: [["id": 1, "priority": 1, "action": ["type": "block"],
                                                     "condition": ["urlFilter": "dew-other=b", "resourceTypes": ["xmlhttprequest"]]]])
          .write(to: other.appending(path: "rules.json"))
        let otherID = try await extensions.loadUnpacked(at: other)
        ctx.onCleanup { try? await extensions.uninstall(otherID) }
        try await WebKitExtensionsE2ESuites.installFromStore(ctx, adblock, "AdBlock")
        await extensions.refresh()
        try await ctx.waitUntil("both in WebKit", timeout: 60) {
          [adblock, otherID].allSatisfy { id in host.statuses.first { $0.id == id }?.loaded == true }
        }
        // Settled: AdBlock's dynamic rules applied, its relay's last apply ended, a copy made (10 minutes at most).
        let started = Date()
        while Date().timeIntervalSince(started) < 600 {
          await ctx.sleep(2)
          let dynamic = (host.relayAnswerHistory[adblock] ?? []).contains { ((($0["report"] as? [String: Any])?["dynamicRules"] as? NSNumber)?.intValue ?? 0) > 0 }
          if dynamic, !host.compiling.contains(adblock), host.listCopies.copies[adblock] != nil { break }
        }
        await ctx.sleep(10)
        let site = "www.timeanddate.com"
        let listed = DRMRouteMatcher.e2eHosts
        DRMRouteMatcher.e2eHosts = listed.union([site])
        defer { DRMRouteMatcher.e2eHosts = listed }
        /// The public site in a new WebKit tab of its own (in front), opened at the site's address.
        @MainActor func sitePage(_ n: String) async throws -> any BrowserHandle {
          let (_, page) = try await Self.open(ctx, app, d, w, "/", query: ["n": n], at: try ctx.unwrap(URL(string: "https://\(site)/?dew-n=\(n)"), "the site"))
          try await ctx.waitUntil("the site loaded (\(n))", timeout: 30) { page.state.url?.host == site && !page.state.isLoading }
          return page
        }
        /// What a page's own requests meet: AdBlock's (the adsense script, which AdBlock blocks unless the site is
        /// paused) and the other extension's (`dew-other=b`).
        @MainActor func meets(_ page: any BrowserHandle) async -> String {
          (try? await ctx.js(page, """
            Promise.all([
              fetch('https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js?dew=' + Math.random(), { mode: 'no-cors', cache: 'no-store' }).then(() => 'adsense goes', () => 'adsense blocked'),
              fetch(location.origin + '/?dew-other=b&t=' + Math.random(), { mode: 'no-cors', cache: 'no-store' }).then(() => 'other goes', () => 'other blocked'),
            ]).then((r) => r.join(', '))
            """))?.string ?? "no answer"
        }
        let (_, elsewhere) = try await Self.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "pause-at-once-elsewhere"])
        // A tab on another site that goes to the paused site while the pause compiles (a typed address, a link).
        let (_, wanderer) = try await Self.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "pause-at-once-wanderer"])
        let open = try await sitePage("open")
        let before = "\(await meets(open)) / elsewhere \(await meets(elsewhere))"
        ctx.log("PAUSE-AT-ONCE|before: the site's open page \(before)")
        ctx.expectEqual(before, "adsense blocked, other blocked / elsewhere adsense blocked, other blocked", "before the pause, both extensions block on both pages")
        /// AdBlock's popup over the site's page in front, running `body`.
        @MainActor func call(_ body: String) async -> String {
          system.togglePopup(adblock)
          defer { if system.popup?.extensionID == adblock { system.closePopup() } }
          guard await Self.poll(15, { system.popup?.extensionID == adblock && system.popup?.handle != nil }), let popup = system.popup?.handle else { return "no popup" }
          _ = await Self.poll(20) { (try? await ctx.js(popup, "!!(window.chrome && chrome.runtime && chrome.tabs)"))?.truthy == true }
          _ = try? await ctx.js(popup, """
            (() => { window.__dewAtOnce = null; (async () => { const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
              if (!tab || !tab.url) return 'no tab'; const host = new URL(tab.url).hostname; \(body) })()
              .then((r) => { window.__dewAtOnce = String(r); }, (e) => { window.__dewAtOnce = 'error: ' + e; }); return true; })()
            """)
          var answer = ""
          _ = await Self.poll(20) { answer = (try? await ctx.js(popup, "window.__dewAtOnce == null ? '' : String(window.__dewAtOnce)"))?.string ?? ""; return !answer.isEmpty }
          return String(answer.prefix(80))
        }
        let calls = try ctx.unwrap(Self.pauseCalls[adblock], "AdBlock's pause calls")
        // The pause: within a few seconds, long before WebKit's compile lands.
        let answers = host.relayAnswerHistory[adblock]?.count ?? 0
        let paused = await call(calls.pause)
        let landed = { (host.relayAnswerHistory[adblock]?.count ?? 0) > answers && !host.compiling.contains(adblock) }
        try await ctx.waitUntil("WebKit compiling the pause", timeout: 20, poll: 0.25) { host.compiling.contains(adblock) || landed() }
        await ctx.sleep(2)
        let openNow = await meets(open)
        let fresh = try await sitePage("new")
        let freshNow = await meets(fresh)
        let elsewhereNow = await meets(elsewhere)
        // A navigation to the site that doesn't happen: a tab of its own on another site starts one to a port of the site
        // nothing answers on (so it can't commit) and it's stopped as soon as Dew took AdBlock's list off for it. The tab
        // stays where it was and gets AdBlock's list back. Where the port refuses at once, the load fails before the stop
        // and Dew's error card shows the site's address (the list rightly off there): checked nothing, so another tab and
        // port, up to three.
        // Either switch: a held pause's (its pages part, Dew's) or a compile's.
        let offLine = { (line: String) in line.contains("list off a page loading a site it's pausing") || line.contains("list off a page loading a site held paused") }
        var (tookOff, stayed, stoppedNow, tries) = (false, false, "-", [String]())
        for port in [1, 81, 8081] where !(tookOff && stayed) {
          let (_, stopper) = try await Self.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "pause-at-once-stopped-\(port)"])
          let offBefore = host.copyLog.filter(offLine).count
          stopper.load(try ctx.unwrap(URL(string: "https://\(site):\(port)/?dew-n=stopped"), "the site"))
          tookOff = await Self.poll(10) { host.copyLog.filter(offLine).count > offBefore }
          stopper.stopLoading()
          await ctx.sleep(1.5)
          stayed = stopper.state.url?.host != site
          stoppedNow = await meets(stopper)
          // Where it ended: Dew's error card (the load's error, on the site's address) or the page it was on.
          let card = stopper.state.lastError.map { "error card \($0.description) on \($0.failedURL?.host == site ? "the site" : "elsewhere")" } ?? "no error card"
          tries.append("port \(port): list taken off \(tookOff), stayed \(stayed) (\(card), loading \(stopper.state.isLoading)), then \(stoppedNow)")
        }
        ctx.log("PAUSE-AT-ONCE|a navigation to the site stopped before it committed: \(tries.joined(separator: "; "))|\(host.copyLog.filter { $0.contains("list back") || $0.contains("ended uncommitted") }.suffix(4))")
        ctx.expect(tookOff && stayed, "the navigation was stopped after Dew took the list off and before it committed (else this checked nothing)")
        ctx.expectEqual(stoppedNow, "adsense blocked, other blocked", "a tab whose navigation to the site was stopped gets AdBlock's list back")
        // Pages that arrive at the site by a navigation: the tab on another site, and a new tab that opens on a page of
        // its own and then loads the site.
        let siteURL = try ctx.unwrap(URL(string: "https://\(site)/?dew-n=wanderer"), "the site")
        wanderer.load(siteURL)
        try await ctx.waitUntil("the tab went to the site", timeout: 30) { wanderer.state.url?.host == site && !wanderer.state.isLoading }
        let wandererNow = await meets(wanderer)
        let (_, blankFirst) = try await Self.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "pause-at-once-blank-first"])
        blankFirst.load(try ctx.unwrap(URL(string: "https://\(site)/?dew-n=blank-first"), "the site"))
        try await ctx.waitUntil("the new tab loaded the site", timeout: 30) { blankFirst.state.url?.host == site && !blankFirst.state.isLoading }
        let blankFirstNow = await meets(blankFirst)
        let compilingThen = !landed()
        ctx.log("PAUSE-AT-ONCE|paused (\(paused)), \(compilingThen ? "compiling" : "landed"): the site's open page \(openNow); a new page there \(freshNow); "
                + "a tab that went there \(wandererNow); a new tab that then loaded it \(blankFirstNow); elsewhere \(elsewhereNow)")
        ctx.log("PAUSE-AT-ONCE|copies: \(host.copyLog.filter { !$0.contains("no compiled list") }.suffix(25).joined(separator: " ; "))|relay \(host.relayConnects.filter { $0.contains(adblock) }.suffix(12).map { $0.replacingOccurrences(of: adblock, with: "") }.joined(separator: "; "))")
        ctx.expect(compilingThen, "the checks ran before WebKit's compile of the pause landed")
        ctx.expectEqual(wandererNow, "adsense goes, other blocked", "at once: a tab that goes to the site is paused, the other extension still blocks")
        ctx.expectEqual(blankFirstNow, "adsense goes, other blocked", "at once: a new tab that then loads the site is paused, the other extension still blocks")
        ctx.expectEqual(openNow, "adsense goes, other blocked", "at once: the site's open page is paused, the other extension still blocks")
        ctx.expectEqual(freshNow, "adsense goes, other blocked", "at once: a new page on the site is paused, the other extension still blocks")
        ctx.expectEqual(elsewhereNow, "adsense blocked, other blocked", "at once: another site keeps blocking")
        try await ctx.waitUntil("the pause's compile", timeout: 600, poll: 1) { landed() }
        await ctx.sleep(2)
        let afterLanding = "open \(await meets(open)); new \(await meets(fresh)); elsewhere \(await meets(elsewhere))"
        ctx.log("PAUSE-AT-ONCE|the pause landed: \(afterLanding)")
        ctx.expectEqual(afterLanding, "open adsense goes, other blocked; new adsense goes, other blocked; elsewhere adsense blocked, other blocked",
                        "once WebKit's compile lands, the pause holds on the site and nowhere else")
        // The resume: blocking returns on the site when its compile lands.
        _ = try await sitePage("resume")
        var resumeAnswers = host.relayAnswerHistory[adblock]?.count ?? 0
        let resumed = await call(calls.resume)
        // At once, before WebKit's compile of the resume lands: the site's open page and a new page there block again (the
        // list from before the pause, as a pause takes the list off at once).
        let resumeLanded = { (host.relayAnswerHistory[adblock]?.count ?? 0) > resumeAnswers }
        // The open page's list goes back as Dew puts it on (the web process takes it a moment): up to 3 s, logged.
        let resumeAsked = Date()
        var openResumedNow = await meets(open)
        while openResumedNow != "adsense blocked, other blocked", Date().timeIntervalSince(resumeAsked) < 3 {
          await ctx.sleep(0.25)
          openResumedNow = await meets(open)
        }
        ctx.log("PAUSE-AT-ONCE|the open page blocked again \(String(format: "%.2f", Date().timeIntervalSince(resumeAsked))) s after the resume was asked")
        let freshResumed = try await sitePage("resume-fresh")
        let freshResumedNow = await meets(freshResumed)
        let resumeCompiling = !resumeLanded()
        ctx.log("PAUSE-AT-ONCE|resumed (\(resumed)), \(resumeCompiling ? "compiling" : "landed"): the site's open page \(openResumedNow); a new page there \(freshResumedNow)")
        ctx.log("PAUSE-AT-ONCE|copies at the resume: \(host.copyLog.filter { !$0.contains("no compiled list") }.suffix(12).joined(separator: " ; "))|relay \(host.relayConnects.filter { $0.contains(adblock) }.suffix(8).map { $0.replacingOccurrences(of: adblock, with: "") })")
        ctx.expect(resumeCompiling, "the resume's checks ran before WebKit's compile of the resume landed")
        ctx.expectEqual(openResumedNow, "adsense blocked, other blocked", "at once (3 s at most): the site's open page blocks again on the resume")
        ctx.expectEqual(freshResumedNow, "adsense blocked, other blocked", "at once: a new page on the site blocks again on the resume")
        // Paused again before the resume's compile lands (WebKit's applied state still has the first pause): the site is
        // paused at once again, not kept on the list from before the pause until a compile lands.
        let repauseAnswers = host.relayAnswerHistory[adblock]?.count ?? 0
        let repaused = await call(calls.pause)
        await ctx.sleep(1)
        let openRepausedNow = await meets(open)
        let freshRepausedNow = await meets(try await sitePage("repause-fresh"))
        let repauseEarly = !resumeLanded()
        ctx.log("PAUSE-AT-ONCE|paused again (\(repaused)) during the resume's compile, \(repauseEarly ? "compiling" : "landed"): the site's open page \(openRepausedNow); a new page there \(freshRepausedNow)")
        ctx.log("PAUSE-AT-ONCE|copies at the second pause: \(host.copyLog.filter { !$0.contains("no compiled list") }.suffix(12).joined(separator: " ; "))|relay \(host.relayConnects.filter { $0.contains(adblock) }.suffix(8).map { $0.replacingOccurrences(of: adblock, with: "") })")
        ctx.expect(repauseEarly, "the second pause went before WebKit's compile of the resume landed")
        ctx.expectEqual(openRepausedNow, "adsense goes, other blocked", "paused again during the resume's compile: the site's open page is paused at once")
        ctx.expectEqual(freshRepausedNow, "adsense goes, other blocked", "paused again during the resume's compile: a new page on the site is paused at once")
        try await ctx.waitUntil("the second pause's compile", timeout: 600, poll: 1) {
          (host.relayAnswerHistory[adblock]?.count ?? 0) > repauseAnswers && !host.compiling.contains(adblock)
        }
        // Resumed again, for the rest of the row.
        _ = try await sitePage("resume-again")
        resumeAnswers = host.relayAnswerHistory[adblock]?.count ?? 0
        _ = await call(calls.resume)
        try await ctx.waitUntil("the resume's compile", timeout: 600, poll: 1) {
          (host.relayAnswerHistory[adblock]?.count ?? 0) > resumeAnswers && !host.compiling.contains(adblock)
        }
        await ctx.sleep(2)
        let afterResume = try await sitePage("after-resume")
        open.reload(ignoringCache: false)
        try await ctx.waitUntil("the open page reloaded", timeout: 30) { !open.state.isLoading }
        let resumedPages = "new \(await meets(afterResume)); open reloaded \(await meets(open))"
        ctx.log("PAUSE-AT-ONCE|resumed (\(resumed)), landed: \(resumedPages)")
        ctx.expectEqual(resumedPages, "new adsense blocked, other blocked; open reloaded adsense blocked, other blocked", "after the resume lands, the site blocks again")
      }

      s.test("live: uBlock Origin Lite's pause on a site is Dew's own on WebKit pages: its open and new pages and a tab that goes there go at once and WebKit compiles nothing, other sites keep blocking, and the resume blocks again at once with no compile (requests each page makes; counts only)",
             timeout: 1200, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "ubol-held-first"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        let id = "ddkjiahejlhfcafbddmgiahcphecmpfh"
        try await WebKitExtensionsE2ESuites.installFromStore(ctx, id, "uBlock Origin Lite")
        try await ctx.waitUntil("it in WebKit", timeout: 120) { host.statuses.first { $0.id == id }?.loaded == true }
        // The site: the fixture server as `localhost` (its pages at 127.0.0.1 are another site).
        let port = try ctx.unwrap(try ctx.fixture("/").port, "the fixture port")
        let site = "localhost"
        DRMRouteMatcher.e2eHosts.insert("\(site):\(port)")
        let onSite = { (n: String) in URL(string: "http://\(site):\(port)/extension-matrix/light.html?n=\(n)")! }
        @MainActor func level(_ hostname: String, _ level: Int) async -> String {
          await Self.runInPopup(ctx, system, id, "return JSON.stringify(await chrome.runtime.sendMessage({ what: 'setFilteringMode', hostname: '\(hostname)', level: \(level) }));")
        }
        /// Until its relay answered a state after `answers` and nothing compiles (5 minutes at most): the last answer's
        /// report, and whether WebKit was seen compiling meanwhile.
        @MainActor func settle(_ answers: Int) async -> (report: [String: Any], compiled: Bool) {
          var compiled = false
          _ = await Self.poll(300) {
            if host.compiling.contains(id) { compiled = true }
            return !host.compiling.contains(id)
              && (host.relayAnswerHistory[id] ?? []).dropFirst(answers).contains { ($0["report"] as? [String: Any])?["superseded"] as? Bool != true }
          }
          let report = (host.relayAnswerHistory[id] ?? []).dropFirst(answers).last { ($0["report"] as? [String: Any])?["superseded"] as? Bool != true }?["report"] as? [String: Any] ?? [:]
          return (report, compiled)
        }
        let summary = { (r: (report: [String: Any], compiled: Bool)) -> String in
          "compiled \(r.compiled), rule calls \(r.report["ruleCalls"] ?? "-"), skipped \(r.report["skipped"] ?? "-"), dynamic \(r.report["dynamicRules"] ?? "-"), session \(r.report["sessionRules"] ?? "-")"
        }
        // Its first rules come with its first filtering change (uBO Lite sets its dynamic and session rules then, when its
        // worker starts): a pause and resume elsewhere first, which compiles them.
        var answers = host.relayAnswerHistory[id]?.count ?? 0
        _ = await level("warm-up.example", 0)
        _ = await settle(answers)
        answers = host.relayAnswerHistory[id]?.count ?? 0
        _ = await level("warm-up.example", 2)
        _ = await settle(answers)
        await ctx.sleep(3)
        /// What a page's own request to an ad host meets (uBO Lite stops it unless the site is paused): "goes" only when it
        /// reached the network (a resource entry under its address). uBO Lite redirects a fetch there to a stand-in of its
        /// own where the engine takes its redirects (Chrome, macOS 27), which resolves the fetch with no entry, and blocks
        /// it where its block rule wins (macOS 15): both are "blocked".
        @MainActor func meets(_ page: any BrowserHandle) async -> String {
          (try? await ctx.js(page, """
            (async () => { const u = 'https://pagead2.googlesyndication.com/pagead/gen_204?dew=' + Math.random();
              try { await fetch(u, { mode: 'no-cors', cache: 'no-store' }); } catch (e) { return 'blocked'; }
              await new Promise((r) => setTimeout(r, 200));
              return performance.getEntriesByName(u).length ? 'goes' : 'blocked'; })()
            """))?.string ?? "no answer"
        }
        @MainActor func fresh(_ n: String) async throws -> String {
          await meets(try await Self.open(ctx, app, d, w, "/", at: onSite("ubol-held-\(n)-\(UUID().uuidString.prefix(4))")).1)
        }
        // Its install's compile of its rulesets landed (WebKit pages block nothing of them before).
        let compileWait = Date()
        _ = await Self.poll(600) { !host.loadCompiling.contains(id) }
        ctx.log("UBOL-HELD|its install's compile landed after \(Int(Date().timeIntervalSince(compileWait))) s more")
        let (_, elsewhere) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "ubol-held-elsewhere"])
        let (_, wanderer) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "ubol-held-wanderer"])
        let (_, open) = try await Self.open(ctx, app, d, w, "/", at: onSite("ubol-held-open"))
        let before = "open \(await meets(open)); elsewhere \(await meets(elsewhere))"
        // The same address as a script (uBO Lite's rules for it can differ by request type, or swap in a stand-in).
        let asScript = (try? await ctx.js(elsewhere, """
          new Promise((done) => { const s = document.createElement('script');
            s.src = 'https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js?dew=' + Math.random();
            s.onload = () => done('loaded, ' + (performance.getEntriesByName(s.src)[0]?.transferSize ?? 'no entry') + ' bytes over the network');
            s.onerror = () => done('blocked'); document.head.appendChild(s); setTimeout(() => done('no answer'), 10000); })
          """))?.string ?? "-"
        ctx.log("UBOL-HELD|before the pause: \(before)|the ad script as a script elsewhere: \(asScript)")
        ctx.expectEqual(before, "open blocked; elsewhere blocked", "before the pause, uBO Lite blocks on both sites' WebKit pages")

        answers = host.relayAnswerHistory[id]?.count ?? 0
        let started = Date()
        let set = await level(site, 0)
        let openPaused = await Self.poll(3) { await meets(open) == "goes" }
        let tookOpen = Date().timeIntervalSince(started)
        wanderer.load(onSite("ubol-held-wanderer"))
        try await ctx.waitUntil("the tab went to the site", timeout: 30) { wanderer.state.url?.host == site && !wanderer.state.isLoading }
        let paused = "open \(openPaused ? "goes" : "blocked"); new \(try await fresh("new")); a tab that went there \(await meets(wanderer)); elsewhere \(await meets(elsewhere))"
        let pauseAnswer = await settle(answers)
        ctx.log("UBOL-HELD|the pause (\(set)): \(paused)|open page in \(String(format: "%.2f", tookOpen)) s|held \(host.heldPauses[id] ?? [])|\(summary(pauseAnswer))")
        ctx.expectEqual(paused, "open goes; new goes; a tab that went there goes; elsewhere blocked", "the pause: at once on the site's pages, not elsewhere")
        ctx.expect((host.heldPauses[id] ?? []).contains(site), "Dew holds the site paused", "\(host.heldPauses[id] ?? [])")
        // WebKit compiles only for a rule call. `compiled` is the relay seen in its rules steps, which run (comparing, with
        // no call) on every state: with many pages open they last long enough to be seen.
        ctx.expect((pauseAnswer.report["ruleCalls"] as? NSNumber)?.intValue == 0, "the pause: WebKit compiles nothing", summary(pauseAnswer))

        answers = host.relayAnswerHistory[id]?.count ?? 0
        let resumed = await level(site, 2)
        let openResumed = await Self.poll(3) { await meets(open) == "blocked" }
        let resumedPages = "open \(openResumed ? "blocked" : "goes"); new \(try await fresh("resumed")); a tab there \(await meets(wanderer))"
        let resumeAnswer = await settle(answers)
        ctx.log("UBOL-HELD|the resume (\(resumed)): \(resumedPages)|held \(host.heldPauses[id] ?? [])|\(summary(resumeAnswer))|copies \(host.copyLog.filter { $0.contains(id) }.suffix(6).map { $0.replacingOccurrences(of: id, with: "") })")
        ctx.expectEqual(resumedPages, "open blocked; new blocked; a tab there blocked", "the resume: the site's pages block again at once")
        ctx.expect(!(host.heldPauses[id] ?? []).contains(site), "the site no longer held")
        ctx.expect((resumeAnswer.report["ruleCalls"] as? NSNumber)?.intValue == 0, "the resume: WebKit compiles nothing", summary(resumeAnswer))
      }

      s.test("live: AdBlock's pause on a site covers its frames in other sites' pages too: WebKit compiles it, and once that lands the site's frame in another site's WebKit page is unblocked, as in Chrome, while its own pages went at once; the resume blocks the frame again once it lands (requests each frame makes; counts only)",
             timeout: 1800, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let adblock = "gighmmpiobklfepjocnamgkkbiglidom"
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "adblock-frame-first"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        try await WebKitExtensionsE2ESuites.installFromStore(ctx, adblock, "AdBlock")
        try await ctx.waitUntil("it in WebKit", timeout: 120) { host.statuses.first { $0.id == adblock }?.loaded == true }
        let started = Date()
        while Date().timeIntervalSince(started) < 600 {
          await ctx.sleep(2)
          let dynamic = (host.relayAnswerHistory[adblock] ?? []).contains { ((($0["report"] as? [String: Any])?["dynamicRules"] as? NSNumber)?.intValue ?? 0) > 0 }
          if dynamic, !host.compiling.contains(adblock), host.listCopies.copies[adblock] != nil { break }
        }
        await ctx.sleep(10)
        let port = try ctx.unwrap(try ctx.fixture("/").port, "the fixture port")
        let site = "localhost"
        DRMRouteMatcher.e2eHosts.insert("\(site):\(port)")
        let ad = "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js"
        @MainActor func meets(_ page: any BrowserHandle) async -> String {
          (try? await ctx.js(page, "fetch('\(ad)?dew=' + Math.random(), { mode: 'no-cors', cache: 'no-store' }).then(() => 'goes', () => 'blocked')"))?.string ?? "no answer"
        }
        /// What the site's frame in the other site's page meets.
        @MainActor func frameMeets(_ page: any BrowserHandle) async -> String {
          (try? await ctx.js(page, "dewAsk('\(ad)')"))?.string ?? "no answer"
        }
        let frameSource = "http://\(site):\(port)/extension-matrix/pause-frame.html"
        let (_, framer) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/pause-framer.html", query: ["src": frameSource])
        try await ctx.waitUntil("the site's frame", timeout: 30) { (try? await ctx.js(framer, "!!window.__dewFrameReady"))?.truthy == true }
        let (openTab, open) = try await Self.open(ctx, app, d, w, "/", at: try ctx.unwrap(URL(string: "http://\(site):\(port)/extension-matrix/light.html?n=adblock-frame-open"), "the site"))
        let before = "page \(await meets(open)); frame elsewhere \(await frameMeets(framer)); the other site's own \(await meets(framer))"
        ctx.expectEqual(before, "page blocked; frame elsewhere blocked; the other site's own blocked", "before the pause, AdBlock blocks the site's page and its frame elsewhere")
        let calls = try ctx.unwrap(Self.pauseCalls[adblock], "AdBlock's pause calls")
        let answers = host.relayAnswerHistory[adblock]?.count ?? 0
        let paused = await Self.runInPopup(ctx, system, adblock, "const [tab] = await chrome.tabs.query({ active: true, currentWindow: true }); const host = new URL(tab.url).hostname; \(calls.pause)")
        let landed = { (after: Int) in (host.relayAnswerHistory[adblock]?.count ?? 0) > after && !host.compiling.contains(adblock) }
        let pageAtOnce = await Self.poll(3) { await meets(open) == "goes" }
        let frameAtOnce = await frameMeets(framer)
        let compilingThen = !landed(answers)
        ctx.log("ADBLOCK-FRAME|paused (\(paused)), \(compilingThen ? "compiling" : "landed"): the site's page \(pageAtOnce ? "goes" : "blocked"); its frame elsewhere \(frameAtOnce) (Chrome: goes; Dew's switch covers pages only, the compile the frame)|held \(host.heldPauses[adblock] ?? [])")
        ctx.expect(pageAtOnce, "at once: the site's page goes")
        // Its rule goes to WebKit as two: the pages' part Dew holds, the frames' part WebKit compiles (scoped to the frame).
        ctx.expectEqual(host.heldPauses[adblock] ?? [], [site], "the pause's pages part is held: Dew's switch, no wait for the compile")
        try await ctx.waitUntil("the pause's compile", timeout: 600, poll: 1) { landed(answers) }
        await ctx.sleep(2)
        let afterLanding = "page \(await meets(open)); frame elsewhere \(await frameMeets(framer)); the other site's own \(await meets(framer))"
        // A frame of the site loaded after the landing (allowAllRequests is decided as a frame loads in Chrome).
        let (_, framerAfter) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/pause-framer.html", query: ["src": frameSource, "n": "after"])
        try await ctx.waitUntil("the site's new frame", timeout: 30) { (try? await ctx.js(framerAfter, "!!window.__dewFrameReady"))?.truthy == true }
        let newFrame = "a frame loaded after it \(await frameMeets(framerAfter)); that page's own \(await meets(framerAfter))"
        ctx.log("ADBLOCK-FRAME|the pause landed: \(afterLanding); \(newFrame)")
        // The site's frame open since before the pause goes too, where Chrome keeps it blocked until it loads again: WebKit
        // decides a frame's allowAllRequests by the frame's address at each request, not once as the frame loads (no rule
        // shape says "loaded before"). It matches the site's open page, which Dew's switch unblocks at once as well. The
        // other site's own requests stay blocked, as in Chrome.
        ctx.expectEqual(afterLanding, "page goes; frame elsewhere goes; the other site's own blocked", "once WebKit's compile lands: the site's frame open since before the pause goes too, like its open page; the other site's own requests still block")
        ctx.expectEqual(newFrame, "a frame loaded after it goes; that page's own blocked", "once WebKit's compile lands: a frame of the site loaded after it goes, as in Chrome")
        // AdBlock's resume is for the active tab's site: the site's page in front again (the new frame's page was).
        await d.e2eSelectTab(id: openTab.id.uuidString)
        let resumeAnswers = host.relayAnswerHistory[adblock]?.count ?? 0
        let resumed = await Self.runInPopup(ctx, system, adblock, "const [tab] = await chrome.tabs.query({ active: true, currentWindow: true }); \(calls.resume)")
        try await ctx.waitUntil("the resume's compile", timeout: 600, poll: 1) { landed(resumeAnswers) }
        await ctx.sleep(2)
        let afterResume = "page \(await meets(open)); frame elsewhere \(await frameMeets(framer))"
        ctx.log("ADBLOCK-FRAME|resumed (\(resumed)), landed: \(afterResume)")
        ctx.expectEqual(afterResume, "page blocked; frame elsewhere blocked", "after the resume lands, the site's page and its frame elsewhere block again")
      }

      s.test("live: AdBlock's pause on a site in Chromium, for what the WebKit test expects: the site's frame in another site's page, loaded before the pause and after it (requests each frame makes; counts only)",
             timeout: 900, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: false)
        let adblock = "gighmmpiobklfepjocnamgkkbiglidom"
        let system = try ctx.unwrap(app.extensions, "the extensions system")
        try await WebKitExtensionsE2ESuites.installFromStore(ctx, adblock, "AdBlock")
        await ctx.sleep(20)
        let port = try ctx.unwrap(try ctx.fixture("/").port, "the fixture port")
        let site = "localhost"
        let ad = "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js"
        @MainActor func meets(_ page: any BrowserHandle) async -> String {
          (try? await ctx.js(page, "fetch('\(ad)?dew=' + Math.random(), { mode: 'no-cors', cache: 'no-store' }).then(() => 'goes', () => 'blocked')"))?.string ?? "no answer"
        }
        @MainActor func frameMeets(_ page: any BrowserHandle) async -> String {
          (try? await ctx.js(page, "dewAsk('\(ad)')"))?.string ?? "no answer"
        }
        let frameSource = "http://\(site):\(port)/extension-matrix/pause-frame.html"
        let (_, framer) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/pause-framer.html", query: ["src": frameSource])
        try await ctx.waitUntil("the site's frame", timeout: 30) { (try? await ctx.js(framer, "!!window.__dewFrameReady"))?.truthy == true }
        let (openTab, open) = try await Self.open(ctx, app, d, w, "/", at: try ctx.unwrap(URL(string: "http://\(site):\(port)/extension-matrix/light.html?n=adblock-chromium-open"), "the site"))
        ctx.expectEqual(open.pageEngine, .chromium, "the site's page is on Chromium")
        let before = "page \(await meets(open)); frame elsewhere \(await frameMeets(framer)); the other site's own \(await meets(framer))"
        let calls = try ctx.unwrap(Self.pauseCalls[adblock], "AdBlock's pause calls")
        let paused = await Self.runInPopup(ctx, system, adblock, "const [tab] = await chrome.tabs.query({ active: true, currentWindow: true }); const host = new URL(tab.url).hostname; \(calls.pause)")
        await ctx.sleep(5)
        let after = "page \(await meets(open)); frame elsewhere (loaded before) \(await frameMeets(framer)); the other site's own \(await meets(framer))"
        let (_, framerAfter) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/pause-framer.html", query: ["src": frameSource, "n": "after"])
        try await ctx.waitUntil("the site's new frame", timeout: 30) { (try? await ctx.js(framerAfter, "!!window.__dewFrameReady"))?.truthy == true }
        let newFrame = "a frame loaded after \(await frameMeets(framerAfter)); that page's own \(await meets(framerAfter))"
        ctx.log("ADBLOCK-CHROMIUM|before: \(before)|paused (\(paused)): \(after); \(newFrame)")
        await d.e2eSelectTab(id: openTab.id.uuidString)
        _ = await Self.runInPopup(ctx, system, adblock, "const [tab] = await chrome.tabs.query({ active: true, currentWindow: true }); \(calls.resume)")
        ctx.expectEqual(before, "page blocked; frame elsewhere blocked; the other site's own blocked", "before the pause, AdBlock blocks the site's page and its frame elsewhere")
      }
      s.test("live: a second blocker installed while the first's rules first compile: whether its rules apply on WebKit pages (AdBlock, then uBlock Origin Lite during AdBlock's first apply; the first then removed, the ad fixture's two ad scripts counted)",
             timeout: 2400, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        try await Self.secondBlocker(ctx, first: ("gighmmpiobklfepjocnamgkkbiglidom", "AdBlock"), second: ("ddkjiahejlhfcafbddmgiahcphecmpfh", "uBlock Origin Lite"))
      }

      s.test("live: a second blocker installed while the first's rules first compile, the other order: uBlock Origin Lite, then AdBlock during uBlock Origin Lite's first apply (the first then removed, the ad fixture's two ad scripts counted)",
             timeout: 2400, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        try await Self.secondBlocker(ctx, first: ("ddkjiahejlhfcafbddmgiahcphecmpfh", "uBlock Origin Lite"), second: ("gighmmpiobklfepjocnamgkkbiglidom", "AdBlock"))
      }

      s.test("live: a WebKit page's load while AdBlock's rules compile, measured: a local page loaded every few seconds from AdBlock's install until its rules are in, next to the same load before (load times and relay steps only)",
             timeout: 1200, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let adblock = "gighmmpiobklfepjocnamgkkbiglidom"
        let fixtures = try ctx.unwrap(ctx.fixtures, "fixtures")
        let (_, page) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "compile-load-0"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        /// One load of the local page in the WebKit tab: seconds until it ends at that address, or nil after 90 s.
        @MainActor func load(_ n: String) async -> Double? {
          let url = fixtures.url("/extension-matrix/light.html", ["n": n])
          let started = Date()
          page.load(url)
          let done = await Self.poll(90) { !page.state.isLoading && page.state.documentURL?.query?.contains("n=\(n)") == true }
          return done ? Date().timeIntervalSince(started) : nil
        }
        /// Whether a relay apply is running: a step logged after its last answer.
        @MainActor func applying() -> String {
          let lines = host.relayConnects.filter { $0.contains(adblock) }
          return lines.last.map { $0.replacingOccurrences(of: adblock, with: "").trimmingCharacters(in: .whitespaces) } ?? "no relay yet"
        }
        var before: [Double] = []
        for i in 1...3 { if let s = await load("compile-load-before-\(i)") { before.append(s) } }
        ctx.log("COMPILE-LOAD|before AdBlock: \(before.map { String(format: "%.2f", $0) }) s")
        try await WebKitExtensionsE2ESuites.installFromStore(ctx, adblock, "AdBlock")
        try await ctx.waitUntil("AdBlock in WebKit", timeout: 60) { host.statuses.first { $0.id == adblock }?.loaded == true }
        let started = Date()
        var still = Date(), count = host.relayConnects.count
        var during: [(at: Int, seconds: Double?, relay: String)] = []
        var newTabs: [(at: Int, seconds: Double?, relay: String)] = []
        var before2: [Double] = []
        for i in 1...2 {
          let opened = Date()
          if (try? await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "compile-new-before-\(i)"])) != nil {
            before2.append(Date().timeIntervalSince(opened))
          }
        }
        ctx.log("COMPILE-LOAD|new tab before AdBlock's install: \(before2.map { String(format: "%.2f", $0) }) s")
        var n = 0
        while Date().timeIntervalSince(started) < 900 {
          n += 1
          let relay = applying()
          let seconds = await load("compile-load-\(n)")
          during.append((Int(Date().timeIntervalSince(started)), seconds, relay))
          // The same page in a new WebKit tab of its own (a new web view), as the matrix's steps open theirs.
          let opened = Date()
          let fresh = try? await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "compile-new-\(n)"])
          let newTab: Double? = fresh == nil ? nil : Date().timeIntervalSince(opened)
          newTabs.append((Int(Date().timeIntervalSince(started)), newTab, relay))
          ctx.log("COMPILE-LOAD|\(Int(Date().timeIntervalSince(started))) s after install|load \(seconds.map { String(format: "%.2f s", $0) } ?? "not done in 90 s")"
                  + "|new tab \(newTab.map { String(format: "%.2f s", $0) } ?? "didn't show")|relay last: \(relay)")
          if seconds == nil {
            ctx.log("COMPILE-LOAD|held load: loading \(page.state.isLoading) (\(Int(page.state.progress * 100))%), url \(page.state.url?.query ?? "-"), document \(page.state.documentURL?.query ?? "-")")
          }
          if host.relayConnects.count != count { count = host.relayConnects.count; still = Date() }
          let dynamic = (host.relayAnswerHistory[adblock] ?? []).contains { ((($0["report"] as? [String: Any])?["dynamicRules"] as? NSNumber)?.intValue ?? 0) > 0 }
          if dynamic, Date().timeIntervalSince(still) > 30 { break }
          await ctx.sleep(3)
        }
        for answer in host.relayAnswerHistory[adblock] ?? [] {
          let report = answer["report"] as? [String: Any] ?? [:]
          ctx.log("COMPILE-LOAD|answer: ms \((report["ms"] as? [String: Any] ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        }
        let slow = during.filter { ($0.seconds ?? 999) > max(5, 10 * (before.max() ?? 0.5)) }
        ctx.log("COMPILE-LOAD|\(during.count) loads over AdBlock's applies, \(slow.count) over 5 s or 10× the load before; longest \(during.compactMap { $0.seconds }.max().map { String(format: "%.1f s", $0) } ?? "-"), not done \(during.filter { $0.seconds == nil }.count)")
        ctx.log("COMPILE-LOAD|\(newTabs.count) new tabs over AdBlock's applies; longest \(newTabs.compactMap { $0.seconds }.max().map { String(format: "%.1f s", $0) } ?? "-"), didn't show \(newTabs.filter { $0.seconds == nil }.count)")
      }

      s.test("live: AdBlock installed: its dynamic rules land on WebKit's copy with no state given up, its relay waiting out a busy WebKit (the busy retries counted; relay lines and answers only)",
             timeout: 1200, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let adblock = "gighmmpiobklfepjocnamgkkbiglidom"
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/adblock/ads.html", query: ["n": "first-compile-page"])
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await WebKitExtensionsE2ESuites.installFromStore(ctx, adblock, "AdBlock")
        try await ctx.waitUntil("AdBlock in WebKit", timeout: 60) { host.statuses.first { $0.id == adblock }?.loaded == true }
        let installed = Date()
        let dynamic = { (host.relayAnswerHistory[adblock] ?? []).contains { (($0["report"] as? [String: Any])?["dynamicRules"] as? NSNumber)?.intValue ?? 0 > 0 && $0["applied"] as? Bool == true } }
        try await ctx.waitUntil("AdBlock's dynamic rules applied in WebKit", timeout: 900, poll: 2) { dynamic() }
        let lines = host.relayConnects.filter { $0.contains(adblock) }.map { $0.replacingOccurrences(of: adblock, with: "") }
        let answers = (host.relayAnswerHistory[adblock] ?? []).map { answer -> String in
          let report = answer["report"] as? [String: Any] ?? [:]
          return "applied \(answer["applied"] ?? "-") busy retries \(report["busyRetries"] ?? 0) ms \((report["ms"] as? [String: Any] ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")) errors \(report["errors"] ?? answer["error"] ?? "-")"
        }
        let busyRetries = (host.relayAnswerHistory[adblock] ?? []).compactMap { (($0["report"] as? [String: Any])?["busyRetries"] as? NSNumber)?.intValue }.reduce(0, +)
        ctx.log("FIRST-COMPILE|dynamic rules applied \(Int(Date().timeIntervalSince(installed))) s after the install|busy retries \(busyRetries)|relay \(lines.suffix(40).joined(separator: "; "))|answers \(answers.joined(separator: " / "))|copies \(host.copyLog.filter { $0.contains(adblock) }.suffix(6))")
        ctx.expect(!lines.contains { $0.contains("gave up") }, "no state given up", lines.filter { $0.contains("gave up") }.joined(separator: "; "))
      }

      s.test("live: AdBlock's rules reaching a WebKit page: how long each of the relay's applies takes from install on (measured)",
             timeout: 1200, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
        guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        let adblock = "gighmmpiobklfepjocnamgkkbiglidom"
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "adblock-relay"])
        try await WebKitExtensionsE2ESuites.installFromStore(ctx, adblock, "AdBlock")
        let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
        try await ctx.waitUntil("AdBlock in WebKit", timeout: 60) { host.statuses.first { $0.id == adblock }?.loaded == true }
        // A WebKit page of its, so its stand-in reads the state.
        _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/adblock/ads.html", query: ["n": "adblock-relay-page"])
        let started = Date()
        var seen = 0
        var reasons: Set<String> = []
        /// An apply that set AdBlock's dynamic rules (they come a few minutes after install).
        @MainActor func dynamicApplied() -> Bool {
          (host.relayAnswerHistory[adblock] ?? []).contains { ((($0["report"] as? [String: Any])?["dynamicRules"] as? NSNumber)?.intValue ?? 0) > 0 }
        }
        while Date().timeIntervalSince(started) < 600, !dynamicApplied() || Date().timeIntervalSince(started) < 120 {
          await ctx.sleep(5)
          let answers = host.relayAnswerHistory[adblock] ?? []
          for answer in answers.dropFirst(seen) {
            let report = answer["report"] as? [String: Any] ?? [:]
            let ms = (report["ms"] as? [String: Any] ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            ctx.log("RELAY|AdBlock|\(Int(Date().timeIntervalSince(started))) s|applied \(answer["applied"] ?? "-")|ms: \(ms)|reloaded rulesets \(report["reloaded"] ?? "-")|ruleset change \(report["rulesetChange"] ?? "-") in \(report["rulesetTries"] ?? "-") tries|rule calls \(report["ruleCalls"] ?? "-")|dynamic \(report["dynamicRules"] ?? "-")|session \(report["sessionRules"] ?? "-")|refused \(report["refused"] ?? [:]) \(report["refusedIds"] ?? []) why \(report["refusals"] ?? [])|errors \(report["errors"] ?? answer["error"] ?? "-")")
          }
          seen = answers.count
          // WebKit's own reasons for rules it refused (the context's errors) and for a list it didn't compile (its log).
          for error in host.context(for: adblock)?.errors ?? [] where reasons.insert("\(error.localizedDescription)").inserted {
            ctx.log("WEBKIT-ERROR|\(error.localizedDescription.prefix(400))")
          }
          // The refused rules themselves, as Chromium's copy has them.
          let refused = Set(answers.flatMap { (($0["report"] as? [String: Any])?["refusedIds"] as? [Int]) ?? [] })
          if !refused.isEmpty, !reasons.contains("refused rules logged"),
             let browser = WebKitExtensionBridge.shared.readyStandInBrowser(of: host, allowingPrivate: false) {
            reasons.insert("refused rules logged")
            let json: String = await withCheckedContinuation { done in
              let started = DewExtensionBridge.extensionState(inBrowser: browser, extension: adblock) { _, json in done.resume(returning: json) }
              if !started { done.resume(returning: "") }
            }
            let state = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
            for rule in (state["dynamicRules"] as? [[String: Any]] ?? []) + (state["sessionRules"] as? [[String: Any]] ?? [])
            where refused.contains((rule["id"] as? NSNumber)?.intValue ?? -1) {
              let body = (try? JSONSerialization.data(withJSONObject: rule, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? "\(rule)"
              ctx.log("REFUSED-RULE|\(body.prefix(600))")
            }
          }
        }
        if #available(macOS 15.4, *), let store = try? OSLogStore(scope: .currentProcessIdentifier) {
          let since = store.position(date: started)
          let entries = (try? store.getEntries(at: since, matching: NSPredicate(format: "subsystem == 'com.apple.WebKit' AND composedMessage CONTAINS[c] 'declarativeNetRequest'"))) ?? AnySequence([])
          let logged = Array(entries.compactMap { $0 as? OSLogEntryLog })
          for entry in logged.prefix(40) {
            ctx.log("WEBKIT-LOG|\(entry.category)|\(entry.composedMessage.prefix(400))")
          }
          // Around each "Failed to apply rules": every WebKit line in this process, any level or category, 10 s before
          // and 2 s after (WebKit logs the cause, if at all, on another line than the rejection).
          let failures = logged.filter { $0.composedMessage.contains("Failed to apply rules") }.map(\.date)
          for (index, failure) in failures.prefix(3).enumerated() {
            let around = (try? store.getEntries(at: store.position(date: failure.addingTimeInterval(-10)),
                                                matching: NSPredicate(format: "subsystem BEGINSWITH 'com.apple.WebKit'"))) ?? AnySequence([])
            for case let entry as OSLogEntryLog in around {
              if entry.date > failure.addingTimeInterval(2) { break }
              ctx.log("AROUND-FAILURE-\(index + 1)|\(String(format: "%+.2f", entry.date.timeIntervalSince(failure))) s|\(entry.level.rawValue)|\(entry.category)|\(entry.composedMessage.prefix(300))")
            }
          }
        }
        // A relaunch, as far as the relay sees one: AdBlock unloaded and loaded again (WebKit keeps its rules and their
        // compiled list), its relay connecting anew. What WebKit has already isn't applied again: no rules call.
        let engine = try ctx.unwrap(app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
        ctx.log("BEFORE-RELOAD|relay log \(host.relayConnects.filter { $0.contains(adblock) })")
        let before = host.relayAnswerHistory[adblock]?.count ?? 0
        host.unloadAll()
        await engine.syncExtensions()
        do {
          try await ctx.waitUntil("AdBlock's relay answers after the reload", timeout: 120, poll: 1) {
            (host.relayAnswerHistory[adblock]?.count ?? 0) > before
          }
        } catch {
          ctx.log("after the reload: AdBlock \(host.statuses.first { $0.id == adblock }.map { "\($0)" } ?? "not listed"); relays connected \(host.connectedRelays); a ready stand-in \(WebKitExtensionBridge.shared.readyStandInBrowser(of: host, allowingPrivate: false).map(String.init) ?? "none"); relay starts \(host.relayWakes); relay ports \(host.relayConnects)")
          throw error
        }
        await ctx.sleep(10)
        for answer in (host.relayAnswerHistory[adblock] ?? []).dropFirst(before) {
          let report = answer["report"] as? [String: Any] ?? [:]
          ctx.log("RELAUNCH|AdBlock|applied \(answer["applied"] ?? "-")|ms \(report["ms"] ?? "-")|rule calls \(report["ruleCalls"] ?? "-")|skipped \(report["skipped"] ?? "-")|dynamic \(report["dynamicRules"] ?? "-")")
          ctx.expectEqual((report["ruleCalls"] as? NSNumber)?.intValue ?? -1, 0, "no rules call after the reload")
          let rulesetsMS = ((report["ms"] as? [String: Any])?["rulesets"] as? NSNumber)?.intValue ?? 0
          ctx.expect(rulesetsMS < 1000, "no ruleset compile after the reload", "\(rulesetsMS) ms")
        }
        let times = (host.relayAnswerHistory[adblock] ?? []).dropLast((host.relayAnswerHistory[adblock]?.count ?? 0) - before).compactMap {
          ((($0["report"] as? [String: Any])?["ms"] as? [String: Any])?["all"] as? NSNumber)?.doubleValue
        }
        ctx.log("AdBlock's relay: \(times.count) applies, worst \(Int(times.max() ?? 0)) ms, all \(times.map { Int($0) })")
        if let worst = times.max() { ctx.metric("webkit_extensions.adblock_relay_apply_worst_ms", worst, unit: "ms") }
        ctx.expect(!times.isEmpty, "the relay applied AdBlock's state")
      }
    }]
  }

  /// An extension folder's static rules: on by default and in all, in Chrome's count (one per rule).
  nonisolated static func ruleCounts(in folder: URL) -> String {
    guard let data = try? Data(contentsOf: folder.appending(path: "manifest.json")),
          let manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let resources = (manifest["declarative_net_request"] as? [String: Any])?["rule_resources"] as? [[String: Any]] else { return "no rulesets" }
    var on = 0, all = 0, onSets = 0
    for resource in resources {
      guard let path = resource["path"] as? String,
            let rules = (try? JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: path)))) as? [Any] else { continue }
      all += rules.count
      if resource["enabled"] as? Bool == true { on += rules.count; onSets += 1 }
    }
    return "\(resources.count) rulesets, \(all) rules; on by default \(onSets) rulesets, \(on) rules"
  }

  /// The generic element-hiding selectors (`##…`, no domain) of the biggest filter list under `folder`, the first 4000.
  /// EasyList's generic element-hiding selectors in an eyeo extension's bundled lists (the list on by default; the
  /// others are language and annoyance lists a person turns on).
  nonisolated static func genericHidingSelectors(in folder: URL) -> [String] {
    guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return [] }
    for case let file as URL in files {
      let lines = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
      guard lines.prefix(20).contains(where: { $0.trimmingCharacters(in: .whitespaces) == "! Title: EasyList" }) else { continue }
      let generic = lines.filter { $0.hasPrefix("##") && !$0.hasPrefix("##+") && !$0.contains(":-abp-") }.map { String($0.dropFirst(2)) }
      return Array(generic.prefix(4000))
    }
    return []
  }

  /// The scripts under `folder` that mention each of `calls`, by call (paths relative to `folder`).
  nonisolated static func scripts(in folder: URL, calling calls: [String]) -> [String: Set<String>] {
    var hits: [String: Set<String>] = [:]
    guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return hits }
    for case let file as URL in files where ["js", "mjs"].contains(file.pathExtension) {
      guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
      for call in calls where text.contains(call) {
        hits[call, default: []].insert(file.path.replacingOccurrences(of: folder.path + "/", with: ""))
      }
    }
    return hits
  }

  /// A page at `path` in a workspace of its own, in front (`WebKitRoutingE2ESuites.open`'s steps). An extension's own
  /// first page (a welcome page) can open in front at any moment after its install, as in Chrome: a page that doesn't
  /// come in front is logged with where Dew is (`whereDewIs`), and opened once more only when a page opened meanwhile is
  /// in front. Its waits record nothing (`poll`), so a retry that works leaves no failure.
  @MainActor static func open(_ ctx: E2EContext, _ app: AppState, _ d: any E2EShellDriving, _ w: NSWindow, _ path: String,
                              query: [String: String] = [:], alt: Bool = false, at address: URL? = nil) async throws -> (BrowserTab, any BrowserHandle) {
    let url = try address ?? ctx.unwrap(ctx.fixtures, "fixtures").url(path, query, alt: alt)
    for attempt in 1...2 {
      let before = pageIDs(d)
      let tree = try await ctx.workspace(d, "WebKit routing", tree: [("page", [])], urls: [url])
      let id = tree["page"]
      try await ctx.clickRow(d, w, id)
      var shown = await poll(10) { ctx.isDisplayed(d, w, id) && d.e2eBrowser(tabID: id) != nil }
      // In a background run (another app in front) a row's click can leave the tab unshown: the tab is then selected
      // as the click would. These tests are about the page in WebKit, not the click.
      if !shown {
        ctx.log("\(query["n"] ?? path): its row's click didn't show it; selected")
        await d.e2eSelectTab(id: id)
        shown = await poll(30) { ctx.isDisplayed(d, w, id) && d.e2eBrowser(tabID: id) != nil }
      }
      if shown, let b = d.e2eBrowser(tabID: id), await poll(30, { !b.state.isLoading && b.state.url != nil }),
         let tab = UUID(uuidString: id).flatMap({ app.library.tab(withID: $0) }) {
        return (tab, b)
      }
      let state = d.e2eBrowser(tabID: id).map { b in
        "the page: shown \(ctx.isDisplayed(d, w, id)), loading \(b.state.isLoading) (\(Int(b.state.progress * 100))%), "
          + "url \(b.state.url.map { "\($0.host ?? "")\($0.path)" } ?? "none"), document \(b.state.documentURL.map { "\($0.host ?? "")\($0.path)" } ?? "none")"
      } ?? "the page: no browser"
      whereDewIs(ctx, app, d, w, "not shown (\(attempt) of 2): \(query["n"] ?? path); \(state)")
      notShown += 1
      ctx.log("PRESSURE|\(query["n"] ?? path)|\(pressure())")
      guard let front = newPageInFront(d, before: before, except: id) else { break }
      ctx.log("a page opened meanwhile is in front (\(front)): once more")
    }
    throw E2EFailure(description: "\(query["n"] ?? path) didn't come in front")
  }

  /// `second` installed right after `first`, while `first`'s rules first compile; once both settle, `first` removed and
  /// the ad fixture opened in a new WebKit tab and a Chromium one: whether `second`'s rules apply on WebKit pages. If
  /// not, a relaunch as the relay sees one (every extension unloaded and loaded again) and the same check.
  @available(macOS 15.4, *)
  @MainActor static func secondBlocker(_ ctx: E2EContext, first: (id: String, name: String), second: (id: String, name: String)) async throws {
    guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
    let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
    _ = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "second-blocker-first"])
    let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
    var n = 0
    let site = "www.timeanddate.com"
    /// The public site's page in a new tab of an engine, settled: its ad network requests (what each blocker blocks by
    /// default there), -1 for no page.
    @MainActor func ads(alt: Bool) async -> String {
      n += 1
      let listed = DRMRouteMatcher.e2eHosts
      DRMRouteMatcher.e2eHosts = alt ? [] : listed.union([site])
      defer { DRMRouteMatcher.e2eHosts = listed }
      guard let (_, page) = try? await open(ctx, app, d, w, "/drm/plain.html", query: ["n": "second-blocker-\(n)"], alt: alt),
            let url = URL(string: "https://\(site)/") else { return "-1" }
      page.load(url)
      await ctx.sleep(15)
      let count = (try? await ctx.js(page, """
        performance.getEntriesByType('resource').filter((e) => { try { return /doubleclick|googlesyndication|amazon-adsystem|criteo|rubiconproject|pubmatic|adnxs/.test(new URL(e.name).host); } catch (x) { return false; } }).length
        """))?.double.map(Int.init) ?? -1
      return "\(count)"
    }
    let extensions = ctx.engine.extensions
    ctx.onCleanup { for id in [first.id, second.id] { try? await extensions.uninstall(id) } }
    try await WebKitExtensionsE2ESuites.installFromStore(ctx, first.id, first.name)
    try await ctx.waitUntil("\(first.name) in WebKit", timeout: 60) { host.statuses.first { $0.id == first.id }?.loaded == true }
    let firstLoaded = Date()
    try await WebKitExtensionsE2ESuites.installFromStore(ctx, second.id, second.name)
    try await ctx.waitUntil("\(second.name) in WebKit", timeout: 60) { host.statuses.first { $0.id == second.id }?.loaded == true }
    // The relay's last step (not its read trace).
    let lastStep = { (id: String) in host.relayConnects.last { $0.contains(id) && $0.contains(" step ") }?.replacingOccurrences(of: id, with: "") ?? "-" }
    ctx.log("SECOND-BLOCKER|macOS \(ProcessInfo.processInfo.operatingSystemVersionString)|\(second.name) loaded \(Int(Date().timeIntervalSince(firstLoaded))) s after \(first.name); \(first.name)'s relay then: \(lastStep(first.id))")
    // Both settled: each relay's last apply ended (its scripts step, the last), AdBlock's dynamic rules applied (they
    // come a few minutes after install), then no relay step for 30 s (a compile logs nothing while it runs, so silence
    // alone isn't settled); 15 minutes at most.
    var count = host.relayConnects.count, still = Date()
    let adblock = "gighmmpiobklfepjocnamgkkbiglidom"
    while Date().timeIntervalSince(firstLoaded) < 900 {
      await ctx.sleep(2)
      if host.relayConnects.count != count { count = host.relayConnects.count; still = Date() }
      let ended = [first.id, second.id].allSatisfy { lastStep($0).hasSuffix("step scripts") && !(host.relayAnswerHistory[$0] ?? []).isEmpty }
      let dynamic = ![first.id, second.id].contains(adblock)
        || (host.relayAnswerHistory[adblock] ?? []).contains { ((($0["report"] as? [String: Any])?["dynamicRules"] as? NSNumber)?.intValue ?? 0) > 0 }
      if ended, dynamic, Date().timeIntervalSince(still) > 30 { break }
    }
    for id in [first.id, second.id] {
      let answers = (host.relayAnswerHistory[id] ?? []).map { answer -> String in
        let report = answer["report"] as? [String: Any] ?? [:]
        return "applied \(answer["applied"] ?? "-") ms \((report["ms"] as? [String: Any] ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")) errors \(report["errors"] ?? answer["error"] ?? "-")"
      }
      ctx.log("SECOND-BLOCKER|\(id == first.id ? first.name : second.name)'s relay answers: \(answers.joined(separator: " / "))")
    }
    for error in host.context(for: second.id)?.errors ?? [] { ctx.log("SECOND-BLOCKER|\(second.name)'s WebKit error: \(error.localizedDescription.prefix(300))") }
    let bothChromium = await ads(alt: true)
    let both = await ads(alt: false)
    ctx.log("SECOND-BLOCKER|both installed, settled \(Int(Date().timeIntervalSince(firstLoaded))) s after the first loaded|ad requests: Chromium \(bothChromium), WebKit \(both)|copies \(host.copyLog.suffix(6))")
    ctx.expect((Int(both) ?? 99) <= (Int(bothChromium) ?? 0) + 2, "both installed: a new WebKit tab's ad requests at Chromium's level", "Chromium \(bothChromium), WebKit \(both)")
    try await extensions.uninstall(first.id)
    try await ctx.waitUntil("\(first.name) gone from WebKit", timeout: 60) { host.statuses.first { $0.id == first.id } == nil }
    await ctx.sleep(5)
    let chromium = await ads(alt: true)
    let webkit = await ads(alt: false)
    ctx.log("SECOND-BLOCKER|\(first.name) removed, \(second.name) alone|ad requests: Chromium \(chromium), WebKit \(webkit)")
    let through = { (webkit: String) in (Int(webkit) ?? 0) > (Int(chromium) ?? 0) + 2 }
    ctx.expect(!through(webkit), "\(second.name)'s rules apply on WebKit pages as on Chromium's", "ad requests: Chromium \(chromium), WebKit \(webkit)")
    do {
      // A relaunch, as the relay sees one: every extension unloaded and loaded again.
      let engine = try ctx.unwrap(app.runtime.engine.routing?.webKit as? WebKitBrowserEngine, "the WebKit engine")
      host.unloadAll()
      await engine.syncExtensions()
      try await ctx.waitUntil("\(second.name) in WebKit again", timeout: 60) { host.statuses.first { $0.id == second.id }?.loaded == true }
      await ctx.sleep(60)
      let relaunched = await ads(alt: false)
      ctx.log("SECOND-BLOCKER|after a relaunch (as the relay sees one)|ad requests: WebKit \(relaunched)|copies \(host.copyLog.suffix(4))")
      ctx.expect(!through(relaunched), "after a relaunch, \(second.name)'s rules still apply on WebKit pages", "ad requests: Chromium \(chromium), WebKit \(relaunched)")
    }
  }

  /// This app sampled for `seconds` (`/usr/bin/sample`): the main thread's frames by how often they were on top, the
  /// heaviest 12, function names only (no addresses, no page text).
  nonisolated static func sampleMainThread(seconds: Int) -> String {
    let out = FileManager.default.temporaryDirectory.appendingPathComponent("dew-sample-\(UUID().uuidString).txt")
    defer { try? FileManager.default.removeItem(at: out) }
    let sample = Process()
    sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
    sample.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "\(seconds)", "-mayDie", "-file", out.path]
    sample.standardOutput = FileHandle.nullDevice
    sample.standardError = FileHandle.nullDevice
    do { try sample.run() } catch { return "sample didn't run: \(error.localizedDescription)" }
    sample.waitUntilExit()
    guard let text = try? String(contentsOf: out, encoding: .utf8) else { return "no sample" }
    // The main thread's call graph: each line "<indent><count> <function>  (in <library>) ..."; a leaf is a line the
    // next doesn't go deeper than. Leaves' samples summed by function.
    let all = text.components(separatedBy: "\n")
    guard let start = all.firstIndex(where: { $0.contains("com.apple.main-thread") }) else { return "no main thread in the sample" }
    let depth = { (line: String) in line.prefix { $0 == " " || $0 == "+" || $0 == "|" || $0 == ":" || $0 == "!" }.count }
    let base = depth(all[start])
    var body: [String] = []
    for line in all[(start + 1)...] {
      if line.trimmingCharacters(in: .whitespaces).isEmpty || depth(line) <= base { break }
      body.append(line)
    }
    var leaves: [String: Int] = [:]
    for (i, line) in body.enumerated() where i + 1 == body.count || depth(body[i + 1]) <= depth(line) {
      let rest = line.drop { $0 == " " || $0 == "+" || $0 == "|" || $0 == ":" || $0 == "!" }
      let parts = rest.split(separator: " ", maxSplits: 1)
      guard parts.count == 2, let count = Int(parts[0]) else { continue }
      let name = parts[1].components(separatedBy: "  (in ").first?.components(separatedBy: " + ").first ?? String(parts[1])
      leaves[name, default: 0] += count
    }
    // And the app's own frames anywhere on the main thread's stacks, by their samples (where the app's time goes).
    var own: [String: Int] = [:]
    for line in body where line.contains("(in Dew") {
      let rest = line.drop { $0 == " " || $0 == "+" || $0 == "|" || $0 == ":" || $0 == "!" }
      let parts = rest.split(separator: " ", maxSplits: 1)
      guard parts.count == 2, let count = Int(parts[0]) else { continue }
      let name = parts[1].components(separatedBy: "  (in ").first?.components(separatedBy: " + ").first ?? String(parts[1])
      if name.contains("main") || name.contains("RunLoop") || name.contains("runLoop") { continue }
      own[name] = max(own[name] ?? 0, count)
    }
    let total = leaves.values.reduce(0, +)
    return "\(total) samples: " + leaves.sorted { $0.value > $1.value }.prefix(12).map { "\($0.key) \($0.value)" }.joined(separator: " ; ")
      + " || the app's own: " + own.sorted { $0.value > $1.value }.prefix(10).map { "\($0.key) \($0.value)" }.joined(separator: " ; ")
  }

  /// Pages that didn't come in front (`open`), this launch.
  @MainActor static var notShown = 0

  /// The Mac's memory pressure and swap, this app's CPU and memory, and WebKit's processes (every app's: they're
  /// launchd's children) by CPU: a step that stalled under load says how loaded.
  nonisolated static func pressure() -> String {
    var level: Int32 = 0
    var size = MemoryLayout<Int32>.size
    sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
    var swap = xsw_usage()
    var swapSize = MemoryLayout<xsw_usage>.size
    sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0)
    let ps = Process()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-axo", "pid=,%cpu=,rss=,comm="]
    let pipe = Pipe()
    ps.standardOutput = pipe
    try? ps.run()
    let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    ps.waitUntilExit()
    let me = ProcessInfo.processInfo.processIdentifier
    let rows = out.split(separator: "\n").compactMap { line -> (pid: Int32, cpu: Double, mb: Int, name: String)? in
      let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
      guard parts.count == 4, let pid = Int32(parts[0]), let cpu = Double(parts[1]), let rss = Int(parts[2]) else { return nil }
      return (pid, cpu, rss / 1024, String(parts[3].split(separator: "/").last ?? ""))
    }
    let webkit = rows.filter { $0.name.hasPrefix("com.apple.WebKit") }.sorted { $0.cpu > $1.cpu }
    let mine = rows.first { $0.pid == me }
    let levels = [1: "normal", 2: "warn", 4: "critical"]
    return "pressure \(levels[Int(level)] ?? "\(level)")|swap used \(swap.xsu_used / 1_048_576) MB of \(swap.xsu_total / 1_048_576)"
      + "|this app \(mine.map { String(format: "%.0f%% CPU, %d MB", $0.cpu, $0.mb) } ?? "-")"
      + "|WebKit processes \(webkit.count), \(webkit.reduce(0) { $0 + $1.mb }) MB, \(String(format: "%.0f", webkit.reduce(0) { $0 + $1.cpu }))% CPU; busiest "
      + webkit.prefix(6).map { String(format: "%d %@ %.0f%% %d MB", $0.pid, $0.name.replacingOccurrences(of: "com.apple.WebKit.", with: ""), $0.cpu, $0.mb) }.joined(separator: ", ")
      + "|Dew apps \(rows.filter { $0.name == "Dew" }.count)"
  }

  /// `check` true within `timeout` seconds; nothing is recorded either way (a step tried again).
  /// WebKit's WebContent and Networking processes charged to this app (XPC services: not its children, so found by name
  /// and by the process macOS holds responsible for them), each kind's phys_footprint summed, in MB, with its count.
  static func webKitFootprint() -> String {
    typealias Responsible = @convention(c) (pid_t) -> pid_t
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return "no responsibility lookup" }
    let responsible = unsafeBitCast(symbol, to: Responsible.self)
    let me = getpid()
    var pids = [pid_t](repeating: 0, count: 8192)
    let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    var kinds: [String: (mb: Double, count: Int)] = [:]
    for pid in pids.prefix(Int(max(0, n))) where pid > 0 && responsible(pid) == me {
      var path = [CChar](repeating: 0, count: 4096)
      guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
      let name = String(cString: path)
      guard let kind = ["WebContent", "Networking"].first(where: { name.contains("com.apple.WebKit.\($0)") }),
            let sample = E2EProcess.sample(pid) else { continue }
      let cur = kinds[kind] ?? (0, 0)
      kinds[kind] = (cur.mb + Double(sample.footprintBytes) / 1_048_576, cur.count + 1)
    }
    return ["WebContent", "Networking"].map { k in kinds[k].map { String(format: "%@ %.0f MB (%d)", k, $0.mb, $0.count) } ?? "\(k) none" }
      .joined(separator: ", ")
  }

  @MainActor static func poll(_ timeout: TimeInterval, _ check: @MainActor () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if await check() { return true }
      try? await Task.sleep(for: .milliseconds(250))
    }
    return false
  }

  /// Where Dew is (a failing step's log): the workspace in front and each one's pages (the primary marked), the active
  /// page, an extension popup, and the app's visible windows.
  @MainActor static func whereDewIs(_ ctx: E2EContext, _ app: AppState, _ d: any E2EShellDriving, _ w: NSWindow, _ label: String) {
    let current = d.e2eCurrentWorkspaceID()
    let page = { (t: E2ETabSnapshot) in "\(t.url?.scheme ?? "-")://\(t.url?.host ?? "")\(t.url?.path ?? "")\(t.url?.query.map { "?" + $0 } ?? "")" }
    let spaces = d.e2eWorkspaces().map { ws in
      "\(ws.id == current ? "*" : "")\(ws.title) [\(ws.tabs.map { (ws.primaryTabID == $0.id ? ">" : "") + page($0) }.joined(separator: ", "))]"
    }
    let windows = NSApp.windows.filter(\.isVisible).map { window in
      "\(type(of: window)) \(Int(window.frame.width))x\(Int(window.frame.height)) level \(window.level.rawValue)"
        + (window.isKeyWindow ? " key" : "") + (window === w ? " main" : "") + (window.attachedSheet != nil ? " with sheet" : "")
    }
    ctx.log("\(label): active \(d.e2eActiveTabID() ?? "none"); workspaces \(spaces.joined(separator: " | ")); popup "
            + "\(app.extensions?.popup?.extensionID ?? "none"); windows \(windows.joined(separator: "; "))")
    _ = ctx.capture(w, "webkit-extensions-matrix/\(label.replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: ":", with: ""))")
  }

  @available(macOS 15.4, *)
  @MainActor static func run(_ ctx: E2EContext, _ part: [Entry]) async throws {
    let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
    let extensions = ctx.engine.extensions
    // The workspace in front and its active page as they change (where a page that didn't show went).
    let watch = Task { @MainActor in
      let started = Date()
      var last = ""
      while !Task.isCancelled {
        let ws = d.e2eCurrentWorkspaceID() ?? "-"
        let title = d.e2eWorkspaces().first { $0.id == ws }?.title ?? "-"
        let active = d.e2eActiveTabID().flatMap { id in d.e2eWorkspaces().flatMap(\.tabs).first { $0.id == id } }
        let now = "\(title) / \(active.map { "\($0.url?.scheme ?? "-")://\($0.url?.host ?? "")\($0.url?.path ?? "")\($0.url?.query.map { "?" + $0 } ?? "")" } ?? "none")"
        if now != last {
          ctx.log(String(format: "front %.1f s: ", Date().timeIntervalSince(started)) + now)
          last = now
        }
        try? await Task.sleep(for: .milliseconds(250))
      }
    }
    defer { watch.cancel() }
    // The WebKit engine, and its extension host, come with the first WebKit page.
    let (_, first) = try await Self.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "matrix-first"])
    ctx.expectEqual(first.pageEngine, .webkit, "a listed page: WebKit")
    var rows: [String] = []
    // `DEW_MATRIX_ONLY` (ids, comma-separated): only those of the part (a rerun of a few).
    let only = Set((ProcessInfo.processInfo.environment["DEW_MATRIX_ONLY"] ?? "").split(separator: ",").map(String.init))
    // `DEW_MATRIX_SAMPLE=1`: the app sampled 8 s in every 40 s through each entry, its main thread's heaviest frames
    // logged (function names only), with the stalls over 100 ms in the entry.
    let samples = ProcessInfo.processInfo.environment["DEW_MATRIX_SAMPLE"] == "1"
    for entry in part where only.isEmpty || only.contains(entry.id) {
      let entryStalls = MainThreadStalls()
      entryStalls.start()
      let sampler: Task<Void, Never>? = samples ? Task.detached {
        var round = 0
        while !Task.isCancelled {
          round += 1
          let top = Self.sampleMainThread(seconds: 8)
          await MainActor.run { ctx.log("SAMPLE|\(entry.name)|\(round)|\(top)") }
          try? await Task.sleep(for: .seconds(32))
        }
      } : nil
      defer {
        sampler?.cancel()
        entryStalls.stop()
        ctx.log("ENTRY-STALLS|\(entry.name)|\(entryStalls.summary)")
      }
      var cells = [entry.id, entry.name]
      func cell(_ value: String) { cells.append(value.replacingOccurrences(of: "|", with: "/")) }
      do {
        try await WebKitExtensionsE2ESuites.installFromStore(ctx, entry.id, entry.name)
        cell("ok")
      } catch let skip as E2ESkip where rows.isEmpty && entry.id == part.first?.id {
        // The store doesn't answer at all (the part's first install): nothing here says anything.
        throw skip
      } catch {
        // One listing the store doesn't serve (gone, renamed, region): its row says so, the rest go on.
        cell("no: \(error)")
        rows.append(cells.joined(separator: "|") + "|-|-|-|-|-|-")
        ctx.log("MATRIX|" + rows.last!)
        continue
      }
      let host = try await WebKitExtensionsE2ESuites.host(ctx, app)
      try? await ctx.waitUntil("\(entry.name) in WebKit", timeout: 20) { host.statuses.first { $0.id == entry.id }?.loaded == true }
      let status = host.statuses.first { $0.id == entry.id }
      cell(status?.loaded == true ? "ok" : "no: \(status?.problems.joined(separator: "; ") ?? "not listed")")
      ctx.expect(status?.loaded == true, "\(entry.name) loaded into WebKit", status?.problems.joined(separator: "; "))
      ctx.log("MATRIX-ERRORS-AT|\(entry.name)|loaded into WebKit: \((host.context(for: entry.id)?.errors ?? []).count)")
      // Read off the main thread (a big blocker's rulesets are megabytes of JSON).
      if let clone = host.cloneFolder(of: entry.id) {
        let counts = await Task.detached(priority: .utility) { Self.ruleCounts(in: clone) }.value
        ctx.log("MATRIX-RULES|\(entry.name)|\(counts)")
      }
      let manifest = host.context(for: entry.id)?.webExtension.manifest ?? [:]
      // Its background is Chromium's copy's alone (the bridge): WebKit's clone has none.
      // Its own background runs in Chromium only: WebKit's copy has none, or Dew's relay.
      let ownBackground = manifest["background"] != nil && !WebKitExtensionClone.hasRelay(manifest)
      cell(ownBackground ? "no: WebKit's copy has one" : "Chromium's")
      ctx.expect(!ownBackground, "\(entry.name)'s WebKit copy runs none of its own background")
      // A worker's first run may open a page of its own (a welcome page, in front, as Chrome does): its checks start once
      // no new page has opened for 5 s (else the welcome page takes the front mid-check and closes a popup).
      let settleStart = Date()
      var pages = d.e2eWorkspaces().flatMap(\.tabs).count, quietSince = Date()
      while Date().timeIntervalSince(quietSince) < 5, Date().timeIntervalSince(settleStart) < 20 {
        try? await Task.sleep(for: .milliseconds(250))
        let now = d.e2eWorkspaces().flatMap(\.tabs).count
        if now != pages { (pages, quietSince) = (now, Date()) }
      }
      let light = try ctx.unwrap(ctx.fixtures, "fixtures").url("/extension-matrix/light.html", ["n": "matrix-\(entry.id.prefix(6))"], alt: false)
      let declaresContent = (manifest["content_scripts"] as? [Any])?.isEmpty == false
      if declaresContent {
        let injects = host.context(for: entry.id)?.hasInjectedContent(for: light) == true
        cell(injects ? "ok" : "none here")
      } else {
        cell("-")
      }
      ctx.log("MATRIX-ERRORS-AT|\(entry.name)|after settling: \((host.context(for: entry.id)?.errors ?? []).count)")
      cell(await Self.popup(ctx, app, d, w, entry, manifest))
      ctx.log("MATRIX-ERRORS-AT|\(entry.name)|after its popup: \((host.context(for: entry.id)?.errors ?? []).count)")
      let installedAt = Date()
      let (chromium, webkit) = await Self.feature(ctx, app, d, w, entry)
      if case .blocksAds = entry.feature, webkit != chromium {
        // Measured: whether WebKit's copy blocks later (its rules compiling), and when.
        for minute in [2, 4] {
          let wait = Double(minute * 60) - Date().timeIntervalSince(installedAt)
          if wait > 0 { await ctx.sleep(wait) }
          let (_, later) = await Self.feature(ctx, app, d, w, entry)
          ctx.log("MATRIX-LATER|\(entry.name)|\(Int(Date().timeIntervalSince(installedAt))) s after its checks began: WebKit \(later)")
        }
      }
      cell(chromium)
      cell(webkit)
      // Its main feature does on a WebKit page what it does on a Chromium page (a feature that shows nothing on Chromium
      // either is reported, not failed: the check says nothing then).
      let inert = chromium.hasPrefix("ads loaded") || ["light", "page stayed", "nothing on the page"].contains(chromium)
      if chromium != "-", !inert {
        ctx.expectEqual(webkit, chromium, "\(entry.name)'s main feature works on a WebKit page as on a Chromium page")
      }
      if case .blocksAds = entry.feature {
        // The local ad fixture in each engine: logged, not failed (a blocker's stand-in script, its redirect rules, loads
        // and reads as an ad that loaded).
        var local: [String] = []
        for alt in [true, false] {
          if let (_, page) = try? await Self.open(ctx, app, d, w, "/adblock/ads.html", query: ["n": "matrix-local"], alt: alt),
             let ads = try? await ctx.waitForJS(page, "window.__ads", timeout: 30) {
            local.append("\(alt ? "Chromium" : "WebKit"): adsense \(ads["adsense"].string ?? "?"), gpt \(ads["gpt"].string ?? "?")")
          }
        }
        ctx.log("MATRIX-LOCAL|\(entry.id)|\(entry.name)|" + local.joined(separator: "|"))
        // Element hiding (a blocker's cosmetic filters), in the top frame and a same-origin frame, in each engine; and any
        // frame of the extension's own pages on the WebKit page (measured, not failed yet).
        for alt in [true, false] {
          guard let (_, page) = try? await Self.open(ctx, app, d, w, "/extension-matrix/elemhide.html", query: ["n": "matrix-elemhide"], alt: alt)
          else { continue }
          await ctx.sleep(5)
          _ = try? await ctx.js(page, "(window.__dewHidden = null, window.__elemhide().then((v) => { window.__dewHidden = v; }), true)")
          let hidden = (try? await ctx.waitForJS(page, "window.__dewHidden", timeout: 15))?.string ?? "no answer"
          let frames = (try? await ctx.js(page, "JSON.stringify([...document.querySelectorAll('iframe')].map((f) => f.src).filter((s) => !s.startsWith('http')))"))?.string ?? "-"
          ctx.log("MATRIX-ELEMHIDE|\(entry.name)|\(alt ? "Chromium" : "WebKit")|\(hidden)|its own frames \(frames)")
        }
        // Element hiding with the blocker's own generic selectors (an eyeo list's plain class and id ones), in the top
        // document and in a same-origin frame: what each engine's copy hides. The frame's needs its frame known to the
        // extension's Chromium copy (webNavigation).
        let own = extensions.installedFolder(of: entry.id).map { Self.genericHidingSelectors(in: $0.appending(path: "data/rules/abp")) } ?? []
        let simple = own.filter { $0.range(of: "^[.#][A-Za-z][A-Za-z0-9_-]*$", options: .regularExpression) != nil }.prefix(300)
        if !simple.isEmpty {
          let list = String(decoding: try JSONSerialization.data(withJSONObject: Array(simple)), as: UTF8.self)
          var hiddenIn: [String: (top: Int, frame: Int)] = [:]
          // On a host EasyList doesn't exempt from generic hiding (it exempts localhost and 127.0.0.1 themselves): the
          // fixture server at the IPv6 loopback, an address rather than a name under .localhost, which WebKit's network
          // process on macOS 15 doesn't find.
          let local = try ctx.unwrap(ctx.fixtures, "fixtures").url("/extension-matrix/elemhide.html", [:], alt: false)
          let namedURL = try ctx.unwrap(URL(string: "http://[::1]:\(try ctx.unwrap(local.port, "the fixture port"))\(local.path)"), "the IPv6 address")
          for alt in [true, false] {
            let listed = DRMRouteMatcher.e2eHosts
            DRMRouteMatcher.e2eHosts = alt ? [] : listed.union(["::1"])
            defer { DRMRouteMatcher.e2eHosts = listed }
            guard let (_, page) = try? await Self.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "matrix-elemhide-own"], alt: alt)
            else { continue }
            page.load(namedURL)
            await ctx.sleep(4)
            _ = try? await ctx.js(page, """
              (window.__dewOwn = null, (async () => {
                const frame = document.getElementById('frame');
                if (!frame.contentDocument || frame.contentDocument.readyState !== 'complete') await new Promise((r) => frame.addEventListener('load', r, { once: true }));
                const sels = \(list);
                const add = (doc) => sels.map((s) => { const e = doc.createElement('div'); if (s[0] === '.') e.className = s.slice(1); else e.id = s.slice(1);
                  e.textContent = 'x'; doc.body.appendChild(e); return e; });
                const top = add(document), inFrame = add(frame.contentDocument);
                await new Promise((r) => setTimeout(r, 8000));
                const hidden = (els) => els.filter((e) => e.ownerDocument.defaultView.getComputedStyle(e).display === 'none').length;
                window.__dewOwn = JSON.stringify({ top: hidden(top), frame: hidden(inFrame), of: sels.length });
              })(), true)
              """)
            let result = (try? await ctx.waitForJS(page, "window.__dewOwn", timeout: 30))?.string ?? "no answer"
            ctx.log("MATRIX-ELEMHIDE-OWN|\(entry.name)|\(alt ? "Chromium" : "WebKit")|\(result)")
            let parsed = (try? JSONSerialization.jsonObject(with: Data(result.utf8))) as? [String: Any]
            if let top = parsed?["top"] as? Int, let frame = parsed?["frame"] as? Int { hiddenIn[alt ? "Chromium" : "WebKit"] = (top, frame) }
          }
          ctx.expect((hiddenIn["Chromium"]?.frame ?? 0) > 0, "\(entry.name) hides something in a frame on Chromium (the check's base)", "\(hiddenIn)")
          if let chromium = hiddenIn["Chromium"], let webkit = hiddenIn["WebKit"], chromium.frame > 0 {
            ctx.expect(webkit.frame >= chromium.frame - 2, "\(entry.name) hides in a frame of a WebKit page as in Chromium's",
                       "Chromium \(chromium.frame), WebKit \(webkit.frame) of \(simple.count) in the frame")
          }
        }
      }
      if ["gighmmpiobklfepjocnamgkkbiglidom", "cfhdojbkjhnklbpkdaibdccddilifddb"].contains(entry.id) {
        // Its content scripts in a WebKit page's frames read what the extension knows of their frame: none fails.
        let hostnames = (host.context(for: entry.id)?.errors ?? []).filter { $0.localizedDescription.contains("reading 'hostname'") }
        ctx.expect(hostnames.isEmpty, "\(entry.name)'s content scripts know their frame on WebKit pages", "\(hostnames.count) \"reading 'hostname'\" errors")
      }
      ctx.log("MATRIX-ERRORS-AT|\(entry.name)|after its checks: \((host.context(for: entry.id)?.errors ?? []).count)|frame call order "
              + WebKitExtensionBridge.shared.frameCallOrder.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", "))
      if entry.id == "bkdgflcldnnnapblkhphbgpggdiikppg" {
        // DuckDuckGo's tracker blocking on a public page (read only), in each engine: requests to well-known tracker and
        // ad hosts that reached the network. Its blocklist is dynamic rules: the WebKit check waits for its relay to have
        // applied them (a compile of half a minute or so after install), and logs when that was.
        let ddgStart = Date()
        try? await ctx.waitUntil("DuckDuckGo's dynamic rules applied in WebKit", timeout: 180, poll: 2) {
          (host.relayAnswerHistory[entry.id] ?? []).contains { ((($0["report"] as? [String: Any])?["ms"] as? [String: Any])?["dynamic"] as? NSNumber)?.intValue ?? 0 > 1000 }
        }
        ctx.log("DDG-RULES|applied \(Int(Date().timeIntervalSince(ddgStart))) s into its check|refusals \((host.relayAnswerHistory[entry.id] ?? []).compactMap { ($0["report"] as? [String: Any])?["refusals"] })")
        var trackers: [String: Int] = [:]
        for alt in [true, false] {
          let site = "www.timeanddate.com"
          let listed = DRMRouteMatcher.e2eHosts
          DRMRouteMatcher.e2eHosts = alt ? [] : listed.union([site])
          defer { DRMRouteMatcher.e2eHosts = listed }
          guard let (_, page) = try? await Self.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "matrix-ddg"], alt: alt) else { continue }
          page.load(try ctx.unwrap(URL(string: "https://\(site)/"), "a public page"))
          await ctx.sleep(15)
          let hosts = (try? await ctx.js(page, """
            JSON.stringify(performance.getEntriesByType('resource').map((e) => { try { return new URL(e.name).host; } catch (x) { return ''; } })
              .filter((h) => /google-analytics|googletagmanager|doubleclick|googlesyndication|scorecardresearch|quantserve|amazon-adsystem|criteo|adnxs/.test(h)))
            """))?.string ?? "[]"
          let list = (try? JSONSerialization.jsonObject(with: Data(hosts.utf8))) as? [String] ?? []
          let count = list.count
          let byHost = Dictionary(grouping: list, by: { $0 }).mapValues(\.count).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }
          ctx.log("DDG-HOSTS|\(alt ? "Chromium" : "WebKit")|\(byHost.joined(separator: ", "))")
          trackers[alt ? "Chromium" : "WebKit"] = count
          ctx.log("DDG-PROTECTION|\(alt ? "Chromium" : "WebKit")|tracker requests \(count)")
        }
        if let chromium = trackers["Chromium"], let webkit = trackers["WebKit"], chromium >= 0, webkit >= 0 {
          ctx.expect(webkit <= chromium + 2, "DuckDuckGo blocks trackers on a WebKit page as on a Chromium page", "Chromium \(chromium), WebKit \(webkit)")
        }
        // Its rules that name those hosts, as its Chromium copy has them (the extension's own data; no page's).
        if let browser = WebKitExtensionBridge.shared.readyStandInBrowser(of: host, allowingPrivate: false) {
          let json: String = await withCheckedContinuation { done in
            let started = DewExtensionBridge.extensionState(inBrowser: browser, extension: entry.id) { _, json in done.resume(returning: json) }
            if !started { done.resume(returning: "") }
          }
          let state = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
          for kind in ["dynamicRules", "sessionRules"] {
            let rules = state[kind] as? [[String: Any]] ?? []
            let naming = rules.filter { rule in
              let text = (try? JSONSerialization.data(withJSONObject: rule)).map { String(decoding: $0, as: UTF8.self) } ?? ""
              return ["doubleclick", "amazon-adsystem", "googlesyndication"].contains { text.contains($0) }
            }
            let blocking = naming.filter { (($0["action"] as? [String: Any])?["type"] as? String) != "allow" }
            ctx.log("DDG-RULESET|\(kind)|\(rules.count) rules, \(naming.count) naming those hosts, \(blocking.count) of them not allow")
            for rule in blocking.prefix(8) {
              let condition = rule["condition"] as? [String: Any] ?? [:]
              let shape = condition.map { key, value in "\(key): \((value as? [Any]).map { "\($0.count) items, e.g. \($0.prefix(3))" } ?? "\(value)")" }.sorted()
              ctx.log("DDG-RULE|\(kind)|id \(rule["id"] ?? "-") priority \(rule["priority"] ?? "-") action \(rule["action"] ?? "-")|\(shape.joined(separator: "; ").prefix(700))")
            }
          }
        }
      }
      if let calls = Self.pauseCalls[entry.id] {
        await Self.pauseOnSite(ctx, app, d, w, entry, calls)
      }
      // WebKit's own errors for its copy: a call that reached WebKit's runtime instead of Dew's shim (its messages to the
      // extension would go nowhere) fails the row; the rest are counted.
      let nsErrors = (host.context(for: entry.id)?.errors ?? []).map { $0 as NSError }
      let errors = nsErrors.map(\.localizedDescription)
      for error in nsErrors where error.localizedDescription.contains("Tab not found") || error.localizedDescription.contains("runtime.") {
        ctx.log("MATRIX-WEBKIT-ERROR-DETAIL|\(entry.name)|\(error.domain) \(error.code)|\(error.userInfo.map { "\($0.key)=\(String(describing: $0.value).prefix(300))" }.sorted().joined(separator: "; "))")
      }
      let missed = errors.filter { $0.contains("runtime.sendMessage") || $0.contains("runtime.connect") || $0.contains("Tab not found") }
      cell("webkit errors \(errors.count)" + (missed.isEmpty ? "" : ", \(missed.count) past the shim"))
      for error in Set(errors) { ctx.log("MATRIX-WEBKIT-ERROR|\(entry.id)|\(entry.name)|\(error.prefix(300))") }
      ctx.expect(missed.isEmpty, "\(entry.name)'s content scripts on a WebKit page talk only through Dew's shim", missed.first)
      // Its live rules with a tab condition (its Chromium copy's state), which WebKit can't evaluate.
      if let browser = WebKitExtensionBridge.shared.readyStandInBrowser(of: host, allowingPrivate: false) {
        let json: String = await withCheckedContinuation { done in
          let started = DewExtensionBridge.extensionState(inBrowser: browser, extension: entry.id) { _, json in done.resume(returning: json) }
          if !started { done.resume(returning: "") }
        }
        let state = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        for kind in ["dynamicRules", "sessionRules"] {
          let tabbed = (state[kind] as? [[String: Any]] ?? []).filter {
            let condition = $0["condition"] as? [String: Any] ?? [:]
            return condition["tabIds"] != nil || condition["excludedTabIds"] != nil
          }
          if !tabbed.isEmpty {
            ctx.log("MATRIX-TABBED|\(entry.name)|\(kind)|\(tabbed.count): \(tabbed.prefix(4).map { "id \($0["id"] ?? "-") \(($0["action"] as? [String: Any])?["type"] ?? "-") \(($0["condition"] as? [String: Any])?["tabIds"] ?? "") \(($0["condition"] as? [String: Any])?["excludedTabIds"] ?? "")" })")
          }
        }
      }
      if let answers = host.relayAnswerHistory[entry.id] {
        for answer in answers {
          let report = answer["report"] as? [String: Any] ?? [:]
          ctx.log("MATRIX-RELAY|\(entry.name)|applied \(answer["applied"] ?? "-")|ms \(report["ms"] ?? "-")|errors \(report["errors"] ?? answer["error"] ?? "-")|refused \(report["refused"] ?? "-")|skipped \(report["skipped"] ?? "-")|busy retries \(report["busyRetries"] ?? "-")")
          if let kinds = report["refusalKinds"] as? [String: Any], !kinds.isEmpty {
            ctx.log("MATRIX-REFUSALS|\(entry.name)|" + kinds.map { "\($0.value) × \($0.key)" }.sorted().joined(separator: " // "))
          }
        }
        ctx.log("MATRIX-RELAY|\(entry.name)|connected \(host.connectedRelays.contains(entry.id))")
      }
      rows.append(cells.joined(separator: "|"))
      ctx.log("MATRIX|" + rows.last!)
      // `DEW_MATRIX_KEEP=1`: its installed files copied to the test's artifacts (a look at a store build's code).
      if ProcessInfo.processInfo.environment["DEW_MATRIX_KEEP"] == "1", let folder = extensions.installedFolder(of: entry.id) {
        try? FileManager.default.copyItem(at: folder, to: ctx.artifactDirectory.appending(path: entry.id))
      }
      try? await extensions.uninstall(entry.id)
      await extensions.refresh()
    }
    ctx.log("matrix rows: \(rows.count)")
    _ = w
  }

  /// "ok", "-" (no popup), or why it didn't draw: a click over a WebKit page, Chromium's popup (its current tab the page's
  /// stand-in) in Dew's popup over it.
  @available(macOS 15.4, *)
  /// The popup check (`popupOnce`), once more only when a page opened during it came in front (an extension's own first
  /// page, a welcome page, closes a popup, as Chrome's does); any other failure is the row's.
  /// A public WebKit page's frames as kinds and depths (no addresses), the frame reports sent to Chromium so far by
  /// kind, and the extension's WebKit errors by kind: what the frames its content scripts fail in have in common.
  @available(macOS 15.4, *)
  @MainActor static func logFrameKinds(_ ctx: E2EContext, _ page: any BrowserHandle, _ host: WebKitExtensionHost, _ id: String, label: String) async {
    do {
      let kinds = (try? await ctx.js(page, """
        JSON.stringify((() => { const out = {};
          const walk = (win, depth) => { for (const f of win.document.querySelectorAll('iframe, frame')) {
            const src = f.getAttribute('src'); let kind = f.hasAttribute('srcdoc') ? 'srcdoc' : !src ? 'no src' : /^about:/i.test(src) ? 'about' : /^javascript:/i.test(src) ? 'javascript' : /^data:/i.test(src) ? 'data' : /^blob:/i.test(src) ? 'blob' : 'address';
            let inner = null; try { inner = f.contentWindow && f.contentWindow.document; } catch (e) {}
            kind += inner ? ' readable' : ' other origin';
            const key = 'depth ' + depth + ' ' + kind; out[key] = (out[key] || 0) + 1;
            if (inner) walk(f.contentWindow, depth + 1); } };
          walk(window, 1); return out; })())
        """))?.string ?? "-"
      let reports = WebKitExtensionBridge.shared.frameReports.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
        + "|parents " + WebKitExtensionBridge.shared.parentLookups.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
        + "|call order " + WebKitExtensionBridge.shared.frameCallOrder.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
      let errors = Dictionary(grouping: (host.context(for: id)?.errors ?? []).map { String($0.localizedDescription.prefix(60)) }, by: { $0 }).mapValues(\.count)
      ctx.log("FRAME-KINDS|\(label)|page frames \(kinds)|reports \(reports)|errors \(errors.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: " // "))")
    }
  }

  /// `text` as a JavaScript string literal.
  static func jsonString(_ text: String) -> String {
    (try? String(data: JSONSerialization.data(withJSONObject: [text]), encoding: .utf8)).map { String($0.dropFirst().dropLast()) } ?? "\"\""
  }

  /// Extension `id`'s popup over the page in front (Dew's toolbar click), running `body` (an async function's body that
  /// returns a string): its answer, or what went wrong.
  @MainActor static func runInPopup(_ ctx: E2EContext, _ system: ExtensionsSystem, _ id: String, _ body: String) async -> String {
    try? await ctx.waitUntil("Dew lists \(id)", timeout: 10) { system.model.info(id) != nil }
    system.togglePopup(id)
    defer { if system.popup?.extensionID == id { system.closePopup() } }
    guard await poll(15, { system.popup?.extensionID == id && system.popup?.handle != nil }), let popup = system.popup?.handle else { return "no popup" }
    _ = await poll(20) { (try? await ctx.js(popup, "!!(window.chrome && chrome.runtime && chrome.tabs)"))?.truthy == true }
    _ = try? await ctx.js(popup, """
      (() => { window.__dewRun = null; (async () => { \(body) })().then((r) => { window.__dewRun = String(r); }, (e) => { window.__dewRun = 'error: ' + e; }); return true; })()
      """)
    return (try? await ctx.waitForJS(popup, "window.__dewRun", timeout: 20))?.string ?? "no answer"
  }

  /// Each blocker's own "pause on this site" and its undo, as its popup sends them (from its code): run in its popup over
  /// the page, with `tab` the popup's active tab and `host` its site. Each returns what the extension answered.
  static let pauseCalls: [String: (pause: String, resume: String)] = [
    // uBlock Origin Lite: the site's filtering mode, none to pause, back to what it was.
    "ddkjiahejlhfcafbddmgiahcphecmpfh": (
      pause: """
        const before = await chrome.runtime.sendMessage({ what: 'popupPanelData', origin: 'https://' + host, hostname: host });
        window.__dewLevel = before && before.level;
        return JSON.stringify({ was: window.__dewLevel, now: await chrome.runtime.sendMessage({ what: 'setFilteringMode', hostname: host, level: 0 }) });
        """,
      resume: """
        const level = typeof window.__dewLevel === 'number' ? window.__dewLevel : 2;
        return JSON.stringify(await chrome.runtime.sendMessage({ what: 'setFilteringMode', hostname: host, level }));
        """),
    // AdBlock: "Pause on this site" (an allowlist rule for the site), then "Resume" for the tab's site.
    "gighmmpiobklfepjocnamgkkbiglidom": (
      pause: "return JSON.stringify(await chrome.runtime.sendMessage({ command: 'allowlistTab', url: tab.url }) ?? null);",
      resume: "return JSON.stringify(await chrome.runtime.sendMessage({ command: 'removeAllAllowlistRulesForTab', tabId: tab.id }) ?? null);"),
    // Adblock Plus: the popup's switch for the site.
    "cfhdojbkjhnklbpkdaibdccddilifddb": (
      pause: "return JSON.stringify(await chrome.runtime.sendMessage({ type: 'filters.allowlist', origin: 'popup', tab: { id: tab.id, url: tab.url } }) ?? null);",
      resume: "return JSON.stringify(await chrome.runtime.sendMessage({ type: 'filters.unallowlist', origin: 'popup', tab: { id: tab.id, url: tab.url } }) ?? null);"),
    // Ghostery: "Pause on this site" (always), as its panel saves it in its options, then the pause taken off.
    "mlomiejdfkolichcflejclcbmpeaniij": (
      pause: """
        const { options = {} } = await chrome.storage.local.get('options');
        options.paused = { ...(options.paused || {}), [host]: { revokeAt: 0 } };
        await chrome.storage.local.set({ options });
        await chrome.runtime.sendMessage({ action: 'updateOptions' }).catch(() => {});
        return JSON.stringify(Object.keys(options.paused));
        """,
      resume: """
        const { options = {} } = await chrome.storage.local.get('options');
        const paused = { ...(options.paused || {}) };
        delete paused[host];
        options.paused = paused;
        await chrome.storage.local.set({ options });
        await chrome.runtime.sendMessage({ action: 'updateOptions' }).catch(() => {});
        return JSON.stringify(Object.keys(options.paused));
        """),
    // DuckDuckGo: the popup's protections switch for the site (its allowlist), over the dashboard's port as it sends it.
    "bkdgflcldnnnapblkhphbgpggdiikppg": (
      pause: """
        const port = chrome.runtime.connect({ name: 'privacy-dashboard' });
        port.postMessage({ messageType: 'setLists', options: { lists: [{ list: 'allowlisted', domain: host, value: true }] } });
        await new Promise((r) => setTimeout(r, 1500));
        port.disconnect();
        return 'sent';
        """,
      resume: """
        const port = chrome.runtime.connect({ name: 'privacy-dashboard' });
        port.postMessage({ messageType: 'setLists', options: { lists: [{ list: 'allowlisted', domain: host, value: false }] } });
        await new Promise((r) => setTimeout(r, 1500));
        port.disconnect();
        return 'sent';
        """),
  ]

  /// A blocker's pause on a public site, through its popup over the site's WebKit page: ad and tracker requests on the
  /// site in each engine before, paused and resumed (read-only visits; counts only). WebKit's page should go unblocked
  /// with Chromium's and blocked again with it.
  @MainActor static func pauseOnSite(_ ctx: E2EContext, _ app: AppState, _ d: any E2EShellDriving, _ w: NSWindow,
                                     _ entry: Entry, _ calls: (pause: String, resume: String)) async {
    let site = "www.timeanddate.com"
    guard let system = app.extensions else { return }
    // The main thread's stalls over the same page visits before the pause (the extension settled, no state change
    // of its own yet): what visits alone cost, against the pause's.
    let baseline = MainThreadStalls()
    baseline.start()
    // Ad networks for the ad blockers, trackers for DuckDuckGo (what each blocks by default).
    let hosts = entry.id == "bkdgflcldnnnapblkhphbgpggdiikppg"
      ? "/google-analytics|googletagmanager|doubleclick|googlesyndication|scorecardresearch|quantserve|amazon-adsystem|criteo|adnxs/"
      : "/doubleclick|googlesyndication|amazon-adsystem|criteo|rubiconproject|pubmatic|adnxs/"
    /// The site's page in an engine (front), and its ad and tracker requests after it settles.
    @MainActor func visit(alt: Bool) async -> (page: (any BrowserHandle)?, count: Int) {
      let listed = DRMRouteMatcher.e2eHosts
      DRMRouteMatcher.e2eHosts = alt ? [] : listed.union([site])
      defer { DRMRouteMatcher.e2eHosts = listed }
      guard let (_, page) = try? await Self.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "matrix-pause"], alt: alt),
            let url = URL(string: "https://\(site)/") else { return (nil, -1) }
      page.load(url)
      await ctx.sleep(15)
      let count = (try? await ctx.js(page, """
        performance.getEntriesByType('resource').filter((e) => { try { return \(hosts).test(new URL(e.name).host); } catch (x) { return false; } }).length
        """))?.double.map(Int.init) ?? -1
      return (page, count)
    }
    // The main thread's stalls while each popup call waits (set for the pause and resume).
    var callStalls: MainThreadStalls?
    /// The popup over the page in front, running `body`: what the extension answered.
    @MainActor func inPopup(_ body: String, changesRules: Bool = false) async -> String {
      try? await ctx.waitUntil("Dew lists \(entry.name)", timeout: 10) { system.model.info(entry.id) != nil }
      system.togglePopup(entry.id)
      defer { if system.popup?.extensionID == entry.id { system.closePopup() } }
      guard await poll(15, { system.popup?.extensionID == entry.id && system.popup?.handle != nil }), let popup = system.popup?.handle else {
        return "no popup"
      }
      _ = await poll(20) { (try? await ctx.js(popup, "!!(window.chrome && chrome.runtime && chrome.tabs)"))?.truthy == true }
      let script = """
        (() => { window.__dewPause = null; window.__dewPauseStep = 'start';
          (async () => { const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
            window.__dewPauseStep = tab ? (tab.url ? 'tab' : 'tab without its address') : 'no tab';
            if (!tab || !tab.url) return 'no tab';
            const host = new URL(tab.url).hostname;
            window.__dewPauseTab = host;
            \(body)
          })().then((r) => { window.__dewPause = String(r); }, (e) => { window.__dewPause = 'error: ' + e; });
          return true; })()
        """
      let asked = Date()
      // The relay's answers so far: the call's own reach into WebKit is the next applied one, read below whether or not
      // the popup answers.
      var relayAnswers: (@MainActor () -> [[String: Any]])?
      if changesRules, #available(macOS 15.4, *), let host = try? await WebKitExtensionsE2ESuites.host(ctx, app) {
        let id = entry.id
        relayAnswers = { host.relayAnswerHistory[id] ?? [] }
      }
      let answersBefore = relayAnswers?().count ?? 0
      ctx.log("PAUSE-TIMING|\(entry.name)|popup call starts at \(MainThreadStalls.stamp())")
      _ = try? await ctx.js(popup, script)
      let step = { @MainActor () async -> String in (try? await ctx.js(popup, "window.__dewPauseStep"))?.string ?? "no step" }
      // An extension may close its popup once it has acted (the pause then shows in the counts, not here): polled, so
      // a popup gone without answering is "no answer", not a failure.
      // A popup that loads its page again after the call (DuckDuckGo's does on a resume, on main's Chromium pages too)
      // loses the call's answer with its document: that is "reloaded", not a wait for an answer that can't come.
      var answer = ""
      _ = await poll(20) {
        answer = (try? await ctx.js(popup, "window.__dewPause == null ? (window.__dewPauseStep === undefined ? 'reloaded' : '') : String(window.__dewPause)"))?.string ?? ""
        return !answer.isEmpty
      }
      if answer == "reloaded" { answer = "its popup loaded again after the call (its own doing): no answer to read" }
      if answer.isEmpty { answer = "no answer (at \(await step()))" }
      let took = Int(Date().timeIntervalSince(asked) * 1000)
      // When WebKit held the change: the relay's first applied answer after the call (up to 20 s).
      if let relayAnswers {
        var appliedAfter: Int?
        _ = await poll(20) {
          let fresh = relayAnswers().dropFirst(answersBefore)
          if fresh.contains(where: { $0["applied"] != nil && ($0["report"] as? [String: Any])?["superseded"] as? Bool != true }) {
            appliedAfter = Int(Date().timeIntervalSince(asked) * 1000)
          }
          return appliedAfter != nil
        }
        answer += appliedAfter.map { "; WebKit held it about \($0) ms after the call" } ?? "; WebKit's relay applied nothing within 20 s"
      }
      let held = callStalls?.within(asked, Date())
      ctx.log("PAUSE-TIMING|\(entry.name)|popup call took \(took) ms (\(answer.isEmpty ? "-" : String(answer.prefix(120))))"
              + (held.map { "; main thread stalled \($0.count) times over 100 ms meanwhile, \($0.ms) ms in all" } ?? ""))
      // The popup is a Chromium page: its answer goes through the app's main thread (Chromium's UI thread), which a
      // relay's work must not hold (a blocker's storage change sent to every frame held it for seconds).
      if let held {
        ctx.expect(held.ms < 1000, "\(entry.name)'s popup call wasn't held by the app's main thread", "\(held.count) stalls, \(held.ms) ms")
      }
      let tab = (try? await ctx.js(popup, "window.__dewPauseTab"))?.string ?? "-"
      return tab == site ? answer : "tab \(tab == "-" ? "none" : "another site"): \(answer)"
    }
    /// WebKit's count until it reaches `wanted` (its relay and a compile follow Chromium's change), up to 2 minutes.
    @MainActor func webkitUntil(_ wanted: (Int) -> Bool) async -> (count: Int, seconds: Int) {
      let started = Date()
      var count = await visit(alt: false).count
      while !wanted(count), Date().timeIntervalSince(started) < 120 { count = await visit(alt: false).count }
      return (count, Int(Date().timeIntervalSince(started)))
    }
    // What its popup reads as its tab over each engine's page (activeTab gives a popup its tab's address).
    var popupTab: [String] = []
    for alt in [true, false] {
      _ = await visit(alt: alt)
      popupTab.append("\(alt ? "Chromium" : "WebKit") \(await inPopup("return 'read';"))")
    }
    ctx.log("MATRIX-POPUP-TAB|\(entry.name)|\(popupTab.joined(separator: "|"))")
    ctx.expect(!(popupTab[0].hasSuffix("read") && !popupTab[1].hasSuffix("read")), "\(entry.name)'s popup reads its tab over a WebKit page as over a Chromium page",
               popupTab.joined(separator: "; "))
    let first = await visit(alt: false)
    if let page = first.page, #available(macOS 15.4, *), let host = try? await WebKitExtensionsE2ESuites.host(ctx, app) {
      await Self.logFrameKinds(ctx, page, host, entry.id, label: entry.name)
    }
    let before = (chromium: await visit(alt: true).count, webkit: await visit(alt: false).count)
    _ = await visit(alt: false)
    // The main thread's stalls over the pause and resume, and the relay's steps meanwhile (when it sent states and began
    // each apply step): whether a popup's answer can wait behind them.
    baseline.stop()
    ctx.log("PAUSE-TIMING|\(entry.name)|before the pause (visits only): main thread \(baseline.summary)")
    let stalls = MainThreadStalls()
    stalls.start()
    callStalls = stalls
    var relayLogStart = 0
    var relayAnswerStart = 0
    if #available(macOS 15.4, *), let host = try? await WebKitExtensionsE2ESuites.host(ctx, app) {
      relayLogStart = host.relayConnects.count
      relayAnswerStart = host.relayAnswerHistory[entry.id]?.count ?? 0
    }
    let paused = await inPopup(calls.pause, changesRules: true)
    await ctx.sleep(3)
    let chromiumPaused = await visit(alt: true).count
    let webkitPaused = await webkitUntil { $0 > before.webkit + 2 || chromiumPaused <= before.chromium + 2 }
    _ = await visit(alt: false)
    let resumed = await inPopup(calls.resume, changesRules: true)
    await ctx.sleep(3)
    let chromiumResumed = await visit(alt: true).count
    let webkitResumed = await webkitUntil { $0 <= chromiumResumed + 2 }
    stalls.stop()
    if #available(macOS 15.4, *), let host = try? await WebKitExtensionsE2ESuites.host(ctx, app) {
      // From a little before the pause: an apply still running then holds the pause's back.
      let steps = host.relayConnects.dropFirst(max(0, relayLogStart - 12)).filter { $0.contains(entry.id) }.map { $0.replacingOccurrences(of: entry.id, with: "") }
      let bridge = WebKitExtensionBridge.shared
      ctx.log("PAUSE-TIMING|\(entry.name)|storage sent so far: \(bridge.storageSends.changes) changes to pages, \(bridge.storageSends.frames) frames running it, \(bridge.storageSends.listening) listening; largest \(bridge.storageBytes.largest) bytes, \(bridge.storageBytes.total) in all; WebKit pages open \(bridge.standInCount)")
      ctx.log("PAUSE-TIMING|\(entry.name)|main thread \(stalls.summary)|relay \(steps.suffix(45).joined(separator: "; "))|starts \(host.relayWakes.filter { $0.contains(entry.id) }.suffix(10))")
      // Each answer the relay gave over the pause and resume: each step's time, its calls, and what WebKit then held.
      for answer in (host.relayAnswerHistory[entry.id] ?? []).suffix(max(0, (host.relayAnswerHistory[entry.id]?.count ?? 0) - relayAnswerStart)) {
        let report = answer["report"] as? [String: Any] ?? [:]
        let json = { (value: Any?) in value.flatMap { JSONSerialization.isValidJSONObject($0) ? try? JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) : nil }.map { String(decoding: $0, as: UTF8.self) } ?? "-" }
        ctx.log("RELAY-ANSWER|\(entry.name)|applied \(answer["applied"] ?? "-")|superseded \(report["superseded"] ?? false)|ms \(json(report["ms"]))"
                + "|calls \(report["ruleCalls"] ?? "-"), refused \(report["refusedCalls"] ?? "-"), regexes left out \(report["regexUnsupported"] ?? 0)|skipped \(json(report["skipped"]))|errors \(json(report["errors"]))|held \(json(report["held"]))"
                + "|sent dynamic \(report["dynamicRules"] ?? "-"), session \(report["sessionRules"] ?? "-")")
      }
    }
    ctx.log("MATRIX-PAUSE|\(entry.name)|before Chromium \(before.chromium), WebKit \(before.webkit)"
            + "|paused (\(paused.prefix(160))) Chromium \(chromiumPaused), WebKit \(webkitPaused.count) after \(webkitPaused.seconds) s"
            + "|resumed (\(resumed.prefix(160))) Chromium \(chromiumResumed), WebKit \(webkitResumed.count) after \(webkitResumed.seconds) s")
    // What counts is that WebKit's page follows Chromium's: unblocked when Chromium's is, blocked again when it is.
    if chromiumPaused > before.chromium + 2 {
      ctx.expect(webkitPaused.count > before.webkit + 2, "\(entry.name)'s pause on the site lets its WebKit page's ads through, as on Chromium",
                 "Chromium \(before.chromium) → \(chromiumPaused), WebKit \(before.webkit) → \(webkitPaused.count)")
    } else {
      ctx.log("MATRIX-PAUSE|\(entry.name)|the pause didn't show on Chromium either (\(paused.prefix(160)))")
    }
    ctx.expect(webkitResumed.count <= chromiumResumed + 2, "\(entry.name) resumed: its WebKit page blocked again, as on Chromium",
               "Chromium \(chromiumResumed), WebKit \(webkitResumed.count)")
    // At once by design (the list from before the pause goes back on the site's pages as the resume arrives); 20 s leaves
    // room for the visits that measure it.
    if webkitResumed.count <= chromiumResumed + 2 {
      ctx.expect(webkitResumed.seconds <= 20, "\(entry.name) resumed: its WebKit page blocked again within 20 s", "after \(webkitResumed.seconds) s")
    }
  }

  @MainActor static func popup(_ ctx: E2EContext, _ app: AppState, _ d: any E2EShellDriving, _ w: NSWindow,
                               _ entry: Entry, _ manifest: [String: Any]) async -> String {
    let (first, displacedBy) = await popupOnce(ctx, app, d, w, entry, manifest)
    guard first.hasPrefix("no:"), let front = displacedBy else { return first }
    ctx.log("\(entry.name)'s popup: \(first), with a page opened meanwhile in front (\(front)); once more")
    let again = await popupOnce(ctx, app, d, w, entry, manifest)
    // Its own page again (a click that opens the extension's page, not its popup): what the click did, on any page.
    if again.result.hasPrefix("no:"), let opened = again.displacedBy {
      return "no: its own page opened instead (\(opened.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")))"
    }
    return again.result
  }

  /// Every page's id, in every workspace.
  @MainActor static func pageIDs(_ d: any E2EShellDriving) -> Set<String> { Set(d.e2eWorkspaces().flatMap(\.tabs).map(\.id)) }

  /// The page in front when it's one that wasn't there `before` (what took the front during a step), by its address.
  @MainActor static func newPageInFront(_ d: any E2EShellDriving, before: Set<String>, except: String? = nil) -> String? {
    guard let id = d.e2eActiveTabID(), id != except, !before.contains(id) else { return nil }
    let url = d.e2eWorkspaces().flatMap(\.tabs).first { $0.id == id }?.url
    return "\(url?.scheme ?? "-")://\(url?.host ?? "")\(url?.path ?? "")"
  }

  /// One popup check over a page of its own: the row's result, and the page that came in front during it when one
  /// opened meanwhile.
  @MainActor static func popupOnce(_ ctx: E2EContext, _ app: AppState, _ d: any E2EShellDriving, _ w: NSWindow,
                                   _ entry: Entry, _ manifest: [String: Any]) async -> (result: String, displacedBy: String?) {
    if case .collectsTabs = entry.feature { return ("see feature", nil) }
    if case .injectsOnClick = entry.feature { return ("see feature", nil) }
    let action = (manifest["action"] ?? manifest["browser_action"]) as? [String: Any]
    guard let path = action?["default_popup"] as? String, !path.isEmpty else { return ("-", nil) }
    guard let system = app.extensions,
          // `DEW_MATRIX_POPUP_CHROMIUM=1`: over a Chromium page instead (a comparison).
          (try? await Self.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "matrix-popup"],
                                alt: ProcessInfo.processInfo.environment["DEW_MATRIX_POPUP_CHROMIUM"] == "1")) != nil else {
      return ("no: no WebKit page", nil)
    }
    let before = pageIDs(d)
    try? await ctx.waitUntil("Dew lists \(entry.name)", timeout: 10) { system.model.info(entry.id) != nil }
    system.togglePopup(entry.id)
    defer { if system.popup?.extensionID == entry.id { system.closePopup() } }
    guard await poll(15, { system.popup?.extensionID == entry.id && system.popup?.handle != nil }), let page = system.popup?.handle else {
      return ("no: didn't show", newPageInFront(d, before: before))
    }
    let drew = await poll(30) {
      (try? await ctx.js(page, "document.body ? document.body.innerText.trim().length + document.body.children.length > 0 : false"))?.truthy == true
    }
    if !drew {
      let state = try? await ctx.js(page, "JSON.stringify({ready: document.readyState, html: document.documentElement.outerHTML.length, title: document.title})")
      ctx.log("\(entry.name)'s popup: \(page.state.url?.absoluteString ?? "no address"), \(state?.string ?? "no answer")")
    }
    if drew { _ = ctx.capture(w, "webkit-extensions-matrix/popup-\(entry.id.prefix(8))") }
    return drew ? ("ok", nil) : ("no: empty", newPageInFront(d, before: before))
  }

  /// The rules of an extension's (its enabled rulesets, as Chromium has them, and its dynamic and session rules) whose
  /// conditions meet each request (`u` its address, `t` its initiator type) from a page of `page`, read in its popup: a
  /// matcher for urlFilter, regexFilter, domains and types. JSON: per request its host, type and matching rules (source,
  /// id, action, a redirect's `extensionPath`).
  @MainActor static func rulesMeeting(_ ctx: E2EContext, _ system: ExtensionsSystem, _ id: String, page: String,
                                      requests list: [[String: String]]) async -> String {
    let requests = (try? JSONSerialization.data(withJSONObject: list.map { ["u": $0["u"] ?? "", "t": $0["t"] ?? ""] })).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    let literal = { (text: String) in (try? String(data: JSONSerialization.data(withJSONObject: [text]), encoding: .utf8)).map { String($0.dropFirst().dropLast()) } ?? "\"\"" }
    // The page's site, for first- and third-party: its last two labels (enough for the pages these tests visit).
    let pageLiteral = literal(page), siteLiteral = literal(page.split(separator: ".").suffix(2).joined(separator: "."))
    return await runInPopup(ctx, system, id, """
          const dnr = chrome.declarativeNetRequest, page = \(pageLiteral), site = \(siteLiteral);
          const uf = (p, cs) => { let s = p, start = '', end = '';
            if (s.startsWith('||')) { start = '^[a-z][a-z0-9+.-]*:\\\\/\\\\/([^/?#]*\\\\.)?'; s = s.slice(2); } else if (s.startsWith('|')) { start = '^'; s = s.slice(1); }
            if (s.endsWith('|')) { end = '$'; s = s.slice(0, -1); }
            const body = [...s].map((c) => c === '*' ? '.*' : c === '^' ? '(?:[^a-zA-Z0-9_.%-]|$)' : c.replace(/[.+?${}()|[\\]\\\\\\/]/g, '\\\\$&')).join('');
            return new RegExp(start + body + end, cs ? '' : 'i'); };
          const under = (h, list) => (list || []).some((d) => h === d || h.endsWith('.' + d));
          const typeOf = { script: 'script', img: 'image', image: 'image', css: 'stylesheet', link: 'stylesheet', iframe: 'sub_frame', frame: 'sub_frame',
            xmlhttprequest: 'xmlhttprequest', fetch: 'xmlhttprequest', beacon: 'ping', video: 'media', audio: 'media' };
          const meets = (rule, u, h, t) => { const c = rule.condition || {};
            const type = typeOf[t] || 'other';
            if (c.resourceTypes && !c.resourceTypes.includes(type)) return false;
            if (!c.resourceTypes && type === 'main_frame') return false;
            if ((c.excludedResourceTypes || []).includes(type)) return false;
            if (c.requestDomains && !under(h, c.requestDomains)) return false;
            if (under(h, c.excludedRequestDomains)) return false;
            if (c.initiatorDomains && !under(page, c.initiatorDomains)) return false;
            if (under(page, c.excludedInitiatorDomains)) return false;
            if (c.domainType === 'firstParty' && !(h === site || h.endsWith('.' + site))) return false;
            if (c.domainType === 'thirdParty' && (h === site || h.endsWith('.' + site))) return false;
            try { if (c.regexFilter && !new RegExp(c.regexFilter, c.isUrlFilterCaseSensitive ? '' : 'i').test(u)) return false; } catch (e) { return false; }
            if (c.urlFilter && !uf(c.urlFilter, c.isUrlFilterCaseSensitive).test(u)) return false;
            return true; };
          const sources = [];
          const enabled = new Set(await dnr.getEnabledRulesets());
          for (const r of (chrome.runtime.getManifest().declarative_net_request || {}).rule_resources || []) {
            if (!enabled.has(r.id)) continue;
            try { sources.push({ src: r.id, path: r.path, rules: await (await fetch(chrome.runtime.getURL(r.path))).json() }); } catch (e) { sources.push({ src: r.id, path: r.path, rules: [], error: String(e) }); }
          }
          sources.push({ src: 'dynamic', rules: await dnr.getDynamicRules() }, { src: 'session', rules: await dnr.getSessionRules() });
          const requests = \(requests);
          return JSON.stringify(requests.map((q) => { const h = new URL(q.u).host;
            return { h, t: q.t, matches: sources.flatMap((s) => s.rules.filter((rule) => meets(rule, q.u, h, q.t)).map((rule) => ({
              src: s.src, path: s.path, id: rule.id, action: rule.action.type, priority: rule.priority || 1, regex: rule.condition.regexFilter, url: rule.condition.urlFilter,
              keys: Object.keys(rule.condition).sort().join('+'), types: (rule.condition.resourceTypes || []).join('+'),
              redirectPath: (rule.action.redirect || {}).extensionPath }))) }; }));
      """)
  }

  /// The ad networks' requests `page` loaded (its resource entries under their hosts): address, host and type. On WebKit,
  /// not one WebKit says the list of extension `id` blocked or redirected: WebKit lists an entry for a script its list
  /// blocked, with nothing over the network, and its own list-action word (`host.listActions`, recorded while a test has
  /// `recordsListActions` on from before the page loads) says which. A redirect's word names the address it went to (the
  /// extension's resource), not the request's: an entry one of the extension's own redirect rules meets counts as
  /// redirected when WebKit said its list redirected a request to that rule's resource, each such word for one entry.
  /// Every other entry counts.
  @available(macOS 15.4, *)
  @MainActor static func adsLoaded(_ ctx: E2EContext, _ page: any BrowserHandle, host: WebKitExtensionHost?, id: String) async -> [[String: String]] {
    let text = (try? await ctx.js(page, """
      JSON.stringify(performance.getEntriesByType('resource')
        .filter((e) => { try { return /doubleclick|googlesyndication|amazon-adsystem|criteo|rubiconproject|pubmatic|adnxs/.test(new URL(e.name).host); } catch (x) { return false; } })
        .map((e) => ({ u: e.name, h: new URL(e.name).host, t: e.initiatorType })))
      """))?.string ?? "[]"
    let entries = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [[String: String]] ?? []
    guard page.pageEngine == .webkit, let host else { return entries }
    let ours = host.listActions.filter { $0.list.contains(id) }
    let stopped = Set(ours.filter { !Set($0.did).isDisjoint(with: ["blockedLoad", "redirected"]) }.map(\.url.absoluteString))
    let left = entries.filter { !stopped.contains($0["u"] ?? "") }
    // WebKit's redirects to the extension's own resources: the path each went to, one entry apiece.
    var redirects = ours.filter { $0.did.contains("redirected") && !["http", "https"].contains($0.url.scheme ?? "") }.map(\.url.path)
    guard !left.isEmpty, !redirects.isEmpty, let system = (NSApp.delegate as? AppDelegate)?.appState?.extensions,
          let pageHost = page.state.url?.host() else { return left }
    let ruleText = await rulesMeeting(ctx, system, id, page: pageHost, requests: left)
    let matched = (try? JSONSerialization.jsonObject(with: Data(ruleText.utf8))) as? [[String: Any]] ?? []
    guard matched.count == left.count else {
      ctx.log("ADS-REDIRECT|the extension's rules unread: \(ruleText.prefix(200))")
      return left
    }
    var counted: [[String: String]] = []
    var checks: [String] = []
    for (entry, rules) in zip(left, matched) {
      let paths = Set((rules["matches"] as? [[String: Any]] ?? []).filter { $0["action"] as? String == "redirect" }
        .compactMap { $0["redirectPath"] as? String }
        .map { (path: String) -> String in let bare = String(path.split(separator: "?", maxSplits: 1).first ?? ""); return bare.hasPrefix("/") ? bare : "/" + bare })
      if let n = redirects.firstIndex(where: { paths.contains($0) }) {
        checks.append("\(entry["h"] ?? "?") \(entry["t"] ?? "?"): redirected to \(redirects[n])")
        redirects.remove(at: n)
        continue
      }
      // A redirect rule of its meets the entry, and WebKit redirected a request, but not to that rule's resource.
      if !paths.isEmpty, !redirects.isEmpty {
        ctx.expect(false, "a redirect WebKit reported for the extension went to the resource of the redirect rule that meets the request",
                   "\(entry["h"] ?? "?") \(entry["t"] ?? "?"): its rules' resources \(paths.sorted()), WebKit's redirects left \(redirects)")
      }
      checks.append("\(entry["h"] ?? "?") \(entry["t"] ?? "?"): counted (redirect rules \(paths.count))")
      counted.append(entry)
    }
    ctx.log("ADS-REDIRECT|\(checks.joined(separator: " // "))|WebKit's redirects unused \(redirects.count)")
    return counted
  }

  /// The feature's outcome on a Chromium page, then on a WebKit page (what was blocked, dark or light, formatted or plain),
  /// or "-" for none. The WebKit page is given up to a minute to reach Chromium's outcome (a blocker's lists can come in
  /// after its first run).
  @MainActor static func feature(_ ctx: E2EContext, _ app: AppState, _ d: any E2EShellDriving, _ w: NSWindow,
                                 _ entry: Entry) async -> (String, String) {
    /// `check` true within `timeout` (a feature's effect; not a failure when it doesn't come).
    @MainActor func settled(_ timeout: TimeInterval, _ check: @MainActor () async -> Bool) async -> Bool {
      let deadline = Date().addingTimeInterval(timeout)
      while Date() < deadline {
        if await check() { return true }
        try? await Task.sleep(for: .milliseconds(250))
      }
      return false
    }
    @MainActor func outcome(alt: Bool, until target: String?) async -> String {
      do {
        switch entry.feature {
        case .none:
          return "-"
        case .blocksAds:
          // A public page that loads ad networks' requests (read-only visit): what of them loaded. Not the local fixture:
          // a blocker's stand-in script for an ad network (its redirect rules) loads there, and reads as an ad that
          // loaded.
          func adRequests() async throws -> Int {
            guard #available(macOS 15.4, *) else { return -1 }
            // The page stays in its engine: on WebKit's list for the WebKit check, off every list for Chromium's.
            let listed = DRMRouteMatcher.e2eHosts
            DRMRouteMatcher.e2eHosts = alt ? [] : listed.union(["www.timeanddate.com"])
            defer { DRMRouteMatcher.e2eHosts = listed }
            // WebKit's word on what the extension's list did to each request, from before the page loads.
            let host = alt ? nil : try? await WebKitExtensionsE2ESuites.host(ctx, app)
            host?.recordsListActions = true
            defer { host?.recordsListActions = false }
            let (_, page) = try await Self.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "matrix-ads"], alt: alt)
            page.load(try ctx.unwrap(URL(string: "https://www.timeanddate.com/"), "a public page with ads"))
            await ctx.sleep(15)
            ctx.expectEqual(page.pageEngine, alt ? .chromium : .webkit, "the ad page stayed in its engine")
            return await Self.adsLoaded(ctx, page, host: host, id: entry.id).count
          }
          var count = try await adRequests()
          let started = Date()
          while target == "ads blocked", count != 0, Date().timeIntervalSince(started) < 60 { count = try await adRequests() }
          return count == 0 ? "ads blocked" : "ads loaded (\(count))"
        case .darkens:
          let (_, page) = try await Self.open(ctx, app, d, w, "/extension-matrix/light.html", query: ["n": "matrix-dark"], alt: alt)
          try await ctx.waitForJS(page, "window.__ready === true", timeout: 15)
          let script = """
            (() => { const c = getComputedStyle(document.body).backgroundColor.match(/[\\d.]+/g) || [255, 255, 255];
              const html = getComputedStyle(document.documentElement);
              const l = (0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]) / 255;
              return l < 0.5 || /invert/.test(html.filter) || !!document.querySelector('style.darkreader'); })()
            """
          let dark = (try? await ctx.waitUntil("darker", timeout: 15) { (try? await ctx.js(page, script))?.truthy == true }) != nil
          return dark ? "dark" : "light"
        case .injectsOnClick:
          let (_, page) = try await Self.open(ctx, app, d, w, "/extension-matrix/light.html",
                                                                query: ["n": "matrix-inject-\(alt ? "c" : "w")"], alt: alt)
          try await ctx.waitForJS(page, "window.__ready === true", timeout: 15)
          let count = "document.querySelectorAll('*').length + (document.documentElement.shadowRoot ? 1 : 0)"
          let before = try await ctx.js(page, count).double ?? 0
          guard let system = app.extensions else { return "no extensions system" }
          try? await ctx.waitUntil("Dew lists \(entry.name)", timeout: 10) { system.model.info(entry.id) != nil }
          system.togglePopup(entry.id)
          defer { if system.popup?.extensionID == entry.id { system.closePopup() } }
          let added = await settled(15) { ((try? await ctx.js(page, count))?.double ?? 0) > before }
          return added ? "tool on the page" : "nothing on the page"
        case .collectsTabs:
          // A page opened for it, in front, then its click: the page goes (saved in its own page).
          let (_, page) = try await Self.open(ctx, app, d, w, "/extension-matrix/light.html",
                                                                query: ["n": "matrix-collect-\(alt ? "c" : "w")"], alt: alt)
          ctx.expectEqual(page.pageEngine, alt ? .chromium : .webkit, "the page to collect is in its engine")
          guard let system = app.extensions else { return "no extensions system" }
          try? await ctx.waitUntil("Dew lists \(entry.name)", timeout: 10) { system.model.info(entry.id) != nil }
          system.togglePopup(entry.id)
          let gone = await settled(20) { app.runtime.tab(for: page) == nil }
          return gone ? "pages collected" : "page stayed"
        }
      } catch {
        if #available(macOS 15.4, *) {
          ctx.log("\(entry.name), \(alt ? "Chromium" : "WebKit") check: \(error); in front \(app.displayedPrimaryTab?.url?.absoluteString ?? "none"), "
                  + "popup \(app.extensions?.popup?.extensionID ?? "none"), stand-ins \(WebKitExtensionBridge.shared.standInCount), "
                  + "tab calls \(WebKitExtensionBridge.shared.tabCallCounts)")
        }
        return "error: \(error)"
      }
    }
    if case .none = entry.feature { return ("-", "-") }
    let chromium = await outcome(alt: true, until: nil)
    // A click's effect that doesn't show on a Chromium page either: nothing to compare (and a tab collector's click
    // there may have closed what the WebKit check would need).
    switch entry.feature {
    case .injectsOnClick, .collectsTabs:
      if ["nothing on the page", "page stayed"].contains(chromium) {
        ctx.log("\(entry.name): Chromium \(chromium); WebKit not checked")
        return (chromium, "not checked")
      }
    default: break
    }
    let webkit = await outcome(alt: false, until: chromium)
    ctx.log("\(entry.name): Chromium \(chromium); WebKit \(webkit)")
    return (chromium, webkit)
  }

}

/// A probe background's first native-port message (`connectNative`), as WebKit's extension engine hands it over.
@available(macOS 15.4, *)
@MainActor
final class NativePortCatcher: NSObject, WKWebExtensionControllerDelegate {
  /// The first message, and every message in order.
  var message: [String: Any]? { messages.first }
  private(set) var messages: [[String: Any]] = []
  private(set) var port: WKWebExtension.MessagePort?
  func webExtensionController(_ controller: WKWebExtensionController, connectUsing port: WKWebExtension.MessagePort,
                              for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
    self.port = port
    port.messageHandler = { [weak self] message, _ in
      MainActor.assumeIsolated { if let message = message as? [String: Any] { self?.messages.append(message) } }
    }
    completionHandler(nil)
  }
}


/// One `NativePortCatcher` per extension context, for a controller with several extensions.
@available(macOS 15.4, *)
@MainActor
final class NativePortCatchers: NSObject, WKWebExtensionControllerDelegate {
  var byContext: [ObjectIdentifier: NativePortCatcher] = [:]
  func webExtensionController(_ controller: WKWebExtensionController, connectUsing port: WKWebExtension.MessagePort,
                              for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
    guard let catcher = byContext[ObjectIdentifier(extensionContext)] else { return completionHandler(nil) }
    catcher.webExtensionController(controller, connectUsing: port, for: extensionContext, completionHandler: completionHandler)
  }
}

/// Stalls of the app's main thread (which is also Chromium's UI thread, so a stall holds up every Chromium page and
/// popup): a timer every 20 ms on the main run loop notes each gap over 100 ms, with when it ended (the relay's stamp
/// clock, `WebKitExtensionHost.stamp`).
@MainActor final class MainThreadStalls {
  private var timer: Timer?
  private var last = Date()
  private(set) var stalls: [(endedAt: String, ms: Int)] = []
  /// When each stall ended (seconds since 1970), with its length.
  private(set) var ends: [(at: Double, ms: Int)] = []
  /// The stalls that ended in `from...to` (seconds since 1970): their count and total ms.
  func within(_ from: Date, _ to: Date) -> (count: Int, ms: Int) {
    let inside = ends.filter { $0.at >= from.timeIntervalSince1970 && $0.at <= to.timeIntervalSince1970 + 0.1 }
    return (inside.count, inside.map(\.ms).reduce(0, +))
  }
  func start() {
    last = Date()
    let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        let now = Date()
        let gap = Int(now.timeIntervalSince(self.last) * 1000)
        if gap > 100 {
          self.stalls.append((Self.stamp(), gap))
          self.ends.append((now.timeIntervalSince1970, gap))
        }
        self.last = now
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }
  func stop() { timer?.invalidate(); timer = nil }
  /// Now on the relay's stamp clock (`WebKitExtensionHost.stamp`).
  nonisolated static func stamp() -> String { String(format: "%.1f", Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10000)) }
  /// The longest stall and the count over 100 ms, and the five longest with when they ended.
  var summary: String {
    let worst = stalls.sorted { $0.ms > $1.ms }.prefix(5).map { "\($0.ms) ms at \($0.endedAt)" }
    return "longest \(stalls.map(\.ms).max() ?? 0) ms, \(stalls.count) over 100 ms [\(worst.joined(separator: ", "))]"
  }
}
