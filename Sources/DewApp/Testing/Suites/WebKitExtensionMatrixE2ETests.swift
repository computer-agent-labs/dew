#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine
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
               timeout: 1500, requires: web) { ctx in
          guard #available(macOS 15.4, *) else { try ctx.skip("WebKit runs extensions from macOS 15.4 on") }
          guard DewExtensionBridge.available else { try ctx.skip("this engine has no patch 0077: WebKit pages run no extensions") }
          try await Self.run(ctx, part)
        }
      }
    }]
  }

  /// A page at `path` in a workspace of its own, in front (`WebKitRoutingE2ESuites.open`'s steps). An extension's own
  /// first page (a welcome page) can open in front at any moment after its install, as in Chrome: a page that doesn't
  /// come in front is logged with where Dew is (`whereDewIs`), and opened once more only when a page opened meanwhile is
  /// in front. Its waits record nothing (`poll`), so a retry that works leaves no failure.
  @MainActor static func open(_ ctx: E2EContext, _ app: AppState, _ d: any E2EShellDriving, _ w: NSWindow, _ path: String,
                              query: [String: String] = [:], alt: Bool = false) async throws -> (BrowserTab, any BrowserHandle) {
    let url = try ctx.unwrap(ctx.fixtures, "fixtures").url(path, query, alt: alt)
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
      whereDewIs(ctx, app, d, w, "not shown (\(attempt) of 2): \(query["n"] ?? path)")
      guard let front = newPageInFront(d, before: before, except: id) else { break }
      ctx.log("a page opened meanwhile is in front (\(front)): once more")
    }
    throw E2EFailure(description: "\(query["n"] ?? path) didn't come in front")
  }

  /// `check` true within `timeout` seconds; nothing is recorded either way (a step tried again).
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
    for entry in part where only.isEmpty || only.contains(entry.id) {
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
      let manifest = host.context(for: entry.id)?.webExtension.manifest ?? [:]
      // Its background is Chromium's copy's alone (the bridge): WebKit's clone has none.
      cell(manifest["background"] == nil ? "Chromium's" : "no: WebKit's copy has one")
      ctx.expect(manifest["background"] == nil, "\(entry.name)'s WebKit copy has no background")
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
      cell(await Self.popup(ctx, app, d, w, entry, manifest))
      let (chromium, webkit) = await Self.feature(ctx, app, d, w, entry)
      cell(chromium)
      cell(webkit)
      // Its main feature does on a WebKit page what it does on a Chromium page (a feature that shows nothing on Chromium
      // either is reported, not failed: the check says nothing then).
      let inert = chromium.hasPrefix("ads loaded") || ["light", "page stayed", "nothing on the page"].contains(chromium)
      if chromium != "-", !inert {
        ctx.expectEqual(webkit, chromium, "\(entry.name)'s main feature works on a WebKit page as on a Chromium page")
      }
      if case .blocksAds = entry.feature {
        // A local page (the fixture at 127.0.0.1): uBlock Origin Lite and Ghostery spare it on Chromium, WebKit's compiled
        // rules don't. Logged, not failed, until C3 carries those rule conditions over.
        var local: [String] = []
        for alt in [true, false] {
          if let (_, page) = try? await Self.open(ctx, app, d, w, "/adblock/ads.html", query: ["n": "matrix-local"], alt: alt),
             let ads = try? await ctx.waitForJS(page, "window.__ads", timeout: 30) {
            local.append("\(alt ? "Chromium" : "WebKit"): adsense \(ads["adsense"].string ?? "?"), gpt \(ads["gpt"].string ?? "?")")
          }
        }
        ctx.log("MATRIX-LOCAL|\(entry.id)|\(entry.name)|" + local.joined(separator: "|"))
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
          // uBlock Origin Lite and Ghostery let a 127.0.0.1 page's ad requests through on Chromium (their rules spare
          // local pages), while WebKit's compiled rules don't.
          func adRequests() async throws -> Int {
            // The page stays in its engine: on WebKit's list for the WebKit check, off every list for Chromium's.
            let listed = DRMRouteMatcher.e2eHosts
            DRMRouteMatcher.e2eHosts = alt ? [] : listed.union(["www.timeanddate.com"])
            defer { DRMRouteMatcher.e2eHosts = listed }
            let (_, page) = try await Self.open(ctx, app, d, w, "/drm/plain.html", query: ["n": "matrix-ads"], alt: alt)
            page.load(try ctx.unwrap(URL(string: "https://www.timeanddate.com/"), "a public page with ads"))
            await ctx.sleep(15)
            ctx.expectEqual(page.pageEngine, alt ? .chromium : .webkit, "the ad page stayed in its engine")
            let count = try await ctx.js(page, """
              performance.getEntriesByType('resource').filter(e => { try { return /doubleclick|googlesyndication|amazon-adsystem|criteo|rubiconproject|pubmatic|adnxs/.test(new URL(e.name).host); } catch (x) { return false; } }).length
              """)
            return Int(count.double ?? -1)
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
