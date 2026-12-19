#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import Network
import SecurityInterface

/// What a page says about its connection, on both engines: the "Not secure" tag in its title pill (plain http to a site
/// that isn't on this Mac, or a certificate the person continued past), and the Connection line in its site's settings
/// with Show certificate (macOS's sheet). The http page is a server on this Mac's network address, not its loopback, so
/// it counts as a site on the network; the certificate pages are the fixture server's self-signed origin. The secure
/// page and the warning for a site with no secure connection need the internet: without it those tests skip.
extension UISuites {
  func addConnectionTests(_ s: E2ESuite) {
    let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]
    for engine in PageEngine.allCases {
      s.test("connection (\(engine.rawValue)): an http page on the network says Not secure in its title pill, and its site settings say why, with no certificate",
             timeout: 90, requires: web) { ctx in
        let server = try LANPageServer.start(ctx)
        let (app, d, w) = try await ConnectionSpec.setUp(ctx, engine: engine, hosts: [server.hostPort])
        let (tab, _) = try await ConnectionSpec.open(ctx, app, d, w, server.url, engine: engine)

        let tag = try await ConnectionSpec.tag(ctx, app, w, tab)
        ctx.expect(!tag.alert, "plain http: the neutral ink, not the failure color")
        ctx.capture(w, "connection-http-tag-\(engine.rawValue)")

        let menu = try await ConnectionSpec.siteSettings(ctx, w, tab)
        ctx.expectEqual(menu.title, "This site isn't secure", "the http warning's title")
        ctx.expectEqual(menu.detail, "\(server.host) doesn't support a secure connection, so others on your network could see or change what you send.",
                        "the http warning's words")
        ctx.expect(!menu.showsCertificate, "no certificate to show")
        try ConnectionSpec.expectArrow(ctx, menu.view, on: "topbar.title.\(tab.id.uuidString)", in: w, "the title")
        E2EWindowHelpers.captureWithPopovers(ctx, w, "connection-http-popover-\(engine.rawValue)")
        menu.close()

        // The tag's click: its arrow on the tag.
        let fromTag = try await ConnectionSpec.siteSettings(ctx, w, tab, fromTag: true)
        ctx.expectEqual(fromTag.title, "This site isn't secure", "the same settings")
        try ConnectionSpec.expectArrow(ctx, fromTag.view, on: "topbar.connectionTag", in: w, "the Not secure tag")
        E2EWindowHelpers.captureWithPopovers(ctx, w, "connection-http-popover-from-tag-\(engine.rawValue)")
        fromTag.close()

        // The website's address in the title's place, from the plate's start, not centered: the arrow follows it.
        let showsURL = app.preferences.showURLInTitleBar
        ctx.onCleanup { app.preferences.showURLInTitleBar = showsURL }
        app.preferences.showURLInTitleBar = true
        // The title's words are the address now, so the check below is the address's, not the page title's.
        @MainActor func titleWords() -> [String] {
          func fields(_ v: NSView) -> [NSTextField] { v.subviews.flatMap { (($0 as? NSTextField).map { [$0] } ?? []) + fields($0) } }
          return ConnectionSpec.view("topbar.title.\(tab.id.uuidString)", in: w).map { fields($0).map(\.stringValue) } ?? []
        }
        try await ctx.waitUntil("the address in the title's place", timeout: 5) {
          titleWords().contains { $0.contains(server.host) } && !titleWords().contains { $0.contains("Plain page") }
        }
        let address = try await ConnectionSpec.siteSettings(ctx, w, tab)
        try ConnectionSpec.expectArrow(ctx, address.view, on: "topbar.title.\(tab.id.uuidString)", in: w, "the address")
        E2EWindowHelpers.captureWithPopovers(ctx, w, "connection-http-popover-address-\(engine.rawValue)")
        address.close()
      }

      s.test("connection (\(engine.rawValue)): a certificate warning's page has no tag and its site settings name the problem; continued past, Not secure in the failure color and Show certificate opens macOS's sheet",
             timeout: 120, requires: web) { ctx in
        guard let origin = ctx.fixtures?.badCertOrigin, let host = origin.host(), let port = origin.port else {
          try ctx.skip("the fixture server has no self-signed origin (no openssl)")
        }
        let (app, d, w) = try await ConnectionSpec.setUp(ctx, engine: engine, hosts: ["\(host):\(port)"])
        let url = try ctx.unwrap(URL(string: "nav/a.html", relativeTo: origin)?.absoluteURL, "the page")
        let tree = try await ctx.workspace(d, "Connection certificate", tree: [("page", [])], urls: [url])
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
        try await ctx.clickRow(d, w, tree["page"])
        let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap { app.library.tab(withID: $0) }, "the page")
        try await ctx.waitUntil("the certificate warning", timeout: 30) { tab.liveState.loadState.error != nil }
        let error = try ctx.unwrap(tab.liveState.loadState.error, "the error")
        try ctx.require(ErrorPageContent.NetError.certErrors.contains(error.code), "a certificate error, not \(error.code)")
        ctx.expectEqual(app.runtime.browser(for: tab)?.pageEngine, engine, "a \(engine.rawValue) page")
        await ctx.sleep(1.5)  // the warning card's fade in, before its shot
        ctx.expect(PageProfileTag.connection(tab, app: app) == nil && E2EViewFrames.frame("topbar.connectionTag", in: w) == nil,
                   "the warning says it: no tag beside it")

        var menu = try await ConnectionSpec.siteSettings(ctx, w, tab)
        ctx.expectEqual(menu.title, "Not secure", "the warning's line")
        ctx.expectEqual(menu.detail, "Its certificate isn't from an issuer Dew trusts.", "what's wrong with it (\(error.code))")
        ctx.expect(menu.showsCertificate, "the certificate it turned down can be shown")
        E2EWindowHelpers.captureWithPopovers(ctx, w, "connection-certificate-warning-popover-\(engine.rawValue)")
        menu.close()

        // Continue anyway (the warning's button's action).
        app.runtime.continuePastCertificate(tab, url: error.failedURL ?? url)
        try await ctx.waitUntil("the site past the warning", timeout: 30) {
          let page = app.runtime.browser(for: tab)
          return tab.liveState.loadState.error == nil && page?.state.isLoading == false && page?.state.documentURL?.host() == host
        }
        let tag = try await ConnectionSpec.tag(ctx, app, w, tab)
        ctx.expect(tag.alert, "a certificate that isn't valid: the failure color")
        ctx.capture(w, "connection-certificate-error-tag-\(engine.rawValue)")

        menu = try await ConnectionSpec.siteSettings(ctx, w, tab)
        ctx.expectEqual(menu.title, "Not secure", "continued past its warning")
        ctx.expectEqual(menu.detail, "Its certificate isn't valid. You chose to continue.", "what the person chose")
        ctx.expect(menu.showsCertificate, "its certificate can be shown")
        E2EWindowHelpers.captureWithPopovers(ctx, w, "connection-certificate-error-popover-\(engine.rawValue)")

        // Show certificate: the popover goes and macOS's certificate sheet comes over the window, its trust read-only.
        // In a `ui/connection*` run this is the launch's first sheet (the panel's view not made yet); then once more.
        try await ConnectionSpec.checkSheet(ctx, over: w, name: "connection-certificate-sheet-\(engine.rawValue)") { try menu.showCertificate() }
        ctx.expect(ConnectionSpec.popover(w) == nil, "the site settings closed")
        menu = try await ConnectionSpec.siteSettings(ctx, w, tab)
        try await ConnectionSpec.checkSheet(ctx, over: w, name: "connection-certificate-sheet-again-\(engine.rawValue)") { try menu.showCertificate() }
      }

      s.test("connection (\(engine.rawValue)): a page whose https load failed (the server refused it) says nothing about its connection and offers no certificate",
             timeout: 90, requires: web) { ctx in
        guard let host = LANPageServer.networkAddress() else { try ctx.envBlocked("this Mac has no IPv4 network address") }
        let port = try ctx.unwrap(ConnectionSpec.closedPort(), "a port nothing listens on")
        let url = try ctx.unwrap(URL(string: "https://\(host):\(port)/"), "the address")
        let (app, d, w) = try await ConnectionSpec.setUp(ctx, engine: engine, hosts: ["\(host):\(port)"])
        let tree = try await ctx.workspace(d, "Connection refused", tree: [("page", [])], urls: [url])
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
        try await ctx.clickRow(d, w, tree["page"])
        let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap { app.library.tab(withID: $0) }, "the page")
        try await ctx.waitUntil("the load failed", timeout: 30) { tab.liveState.loadState.error != nil }
        let error = try ctx.unwrap(tab.liveState.loadState.error, "the error")
        let page = try ctx.unwrap(app.runtime.browser(for: tab), "its page")
        ctx.expectEqual(page.pageEngine, engine, "a \(engine.rawValue) page")
        await ctx.sleep(1.5)  // the error card's fade in, before its shot
        let raw = page.connection()
        ctx.log("failed \(error.code); the engine's connection: \(raw.map { "encrypted \($0.encrypted), \($0.certificates.count) certificates" } ?? "none")"
                  + ((page as? WebKitBrowserHandle).map { "; WebKit's own address after the failed first load: \($0.webView.url?.absoluteString ?? "nil")" } ?? ""))
        ctx.expect(!ErrorPageContent.NetError.certErrors.contains(error.code) && !error.httpsFirst, "a failed load, not a warning", "\(error.code)")
        ctx.expect(PageProfileTag.connection(tab, app: app) == nil && E2EViewFrames.frame("topbar.connectionTag", in: w) == nil,
                   "its error card says it: no tag")
        ctx.expect(PageConnectionReadout.read(tab, app: app) == nil, "no connection to describe")
        let commands = try ctx.unwrap(app.commandSystem, "commands")
        ctx.expect(commands.env.row(.showCertificate) == nil, "the command bar offers no Show certificate")

        // Its site settings: no Connection section, so no claim about the site and no Show certificate.
        try await ctx.waitUntil("no site settings left from before", timeout: 3) { ConnectionSpec.popover(w) == nil }
        NotificationCenter.default.post(name: TitlePill.showSiteSettings, object: tab.id)
        try await ctx.waitUntil("the site settings", timeout: 5) { ConnectionSpec.popover(w) != nil }
        let view = try ctx.unwrap(ConnectionSpec.popover(w), "the site settings")
        let window = try ctx.unwrap(view.window, "its window")
        await ctx.sleep(0.4)  // its appearance
        ctx.expect(ConnectionSpec.view("sitePreferences.connection", in: window) == nil, "no Connection section")
        ctx.expect(ConnectionSpec.view("sitePreferences.showCertificate", in: window) == nil, "no Show certificate")
        E2EWindowHelpers.captureWithPopovers(ctx, w, "connection-failed-load-popover-\(engine.rawValue)")
        view.dismiss?()
      }

      s.test("connection (\(engine.rawValue)): a secure page has no tag, and its site settings say who verified it, with Show certificate",
             timeout: 90, requires: web) { ctx in
        let url = try ctx.unwrap(URL(string: "https://example.com/"), "the site")
        let (app, d, w) = try await ConnectionSpec.setUp(ctx, engine: engine, hosts: ["example.com"])
        let tree = try await ctx.workspace(d, "Connection secure", tree: [("page", [])], urls: [url])
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
        try await ctx.clickRow(d, w, tree["page"])
        let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap { app.library.tab(withID: $0) }, "the page")
        let loaded = await ctx.poll(timeout: 30) {
          let page = app.runtime.browser(for: tab)
          return tab.liveState.loadState.error != nil || (page?.state.isLoading == false && page?.state.documentURL?.host() == url.host())
        }
        guard loaded, tab.liveState.loadState.error == nil else {
          try ctx.skip("\(url.host() ?? "") didn't load (no internet?): \(tab.liveState.loadState.error.map { "\($0.code)" } ?? "timed out")")
        }
        ctx.expectEqual(app.runtime.browser(for: tab)?.pageEngine, engine, "a \(engine.rawValue) page")
        await ctx.sleep(0.5)
        ctx.expect(PageProfileTag.connection(tab, app: app) == nil && E2EViewFrames.frame("topbar.connectionTag", in: w) == nil,
                   "a secure page: no tag")
        let menu = try await ConnectionSpec.siteSettings(ctx, w, tab)
        ctx.expectEqual(menu.title, "Secure connection", "its line")
        ctx.expect(menu.detail.hasPrefix("Verified by "), "who verified it", menu.detail)
        ctx.expect(menu.showsCertificate, "its certificate can be shown")
        try ConnectionSpec.expectArrow(ctx, menu.view, on: "topbar.title.\(tab.id.uuidString)", in: w, "the title")
        E2EWindowHelpers.captureWithPopovers(ctx, w, "connection-secure-popover-\(engine.rawValue)")
        menu.close()
      }
    }

    s.test("connection (webkit): an http-only site's warning has no tag beside it, and its site settings say Not secure in the warning's words, with no certificate",
           timeout: 90, requires: web) { ctx in
      // WebKit tries https first by itself (macOS 15.2 and later), so its warning needs no engine patch. The site is
      // badssl.com's http-only one: without the internet the test skips.
      guard #available(macOS 15.2, *) else { try ctx.skip("WebKit tries no https first before macOS 15.2") }
      guard await HttpOnlySiteE2E.online() else { try ctx.skip("badssl.com unreachable (no internet)") }
      let site = try ctx.unwrap(URL(string: "http://http.badssl.com/"), "an http-only site")
      let start = try ctx.fixture("/nav/a.html", ["via": "connection-http-only"])
      let startHost = try ctx.unwrap(start.host(), "the fixture's host") + (start.port.map { ":\($0)" } ?? "")
      let (app, d, w) = try await ConnectionSpec.setUp(ctx, engine: .webkit, hosts: [startHost, "http.badssl.com"])
      let (tab, page) = try await ConnectionSpec.open(ctx, app, d, w, start, engine: .webkit)
      // A link from this http page to the other site: WebKit tries its https address, which the site doesn't have.
      _ = try await ctx.js(page, "(location.href = \(ctx.jsString(site.absoluteString)), 'sent')", userGesture: true)
      try await ctx.waitUntil("the insecure-site warning", timeout: 30) { tab.liveState.loadState.error?.httpsFirst == true }
      ctx.expectEqual(app.runtime.browser(for: tab)?.pageEngine, .webkit, "still a WebKit page")
      await ctx.sleep(1.5)  // the warning card's fade in, before its shot
      ctx.expect(PageProfileTag.connection(tab, app: app) == nil && E2EViewFrames.frame("topbar.connectionTag", in: w) == nil,
                 "the warning says it: no tag beside it")
      let menu = try await ConnectionSpec.siteSettings(ctx, w, tab)
      ctx.expectEqual(menu.title, "Not secure", "the warning's line")
      ctx.expectEqual(menu.detail, ErrorPageContent.insecureSiteDescription(host: site.host()), "the warning's own words")
      ctx.expect(!menu.showsCertificate, "no certificate to show")
      E2EWindowHelpers.captureWithPopovers(ctx, w, "connection-insecure-site-warning-popover-webkit")
      menu.close()
    }

    s.test("connection: in a mini-window, a page continued past its certificate warning has the tag, and Show certificate's sheet comes over the mini-window",
           timeout: 120, requires: web) { ctx in
      guard let origin = ctx.fixtures?.badCertOrigin, let host = origin.host() else {
        try ctx.skip("the fixture server has no self-signed origin (no openssl)")
      }
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let scheme = app.preferences.colorScheme
      app.colorScheme = .light
      ctx.onCleanup { app.colorScheme = scheme }
      let url = try ctx.unwrap(URL(string: "nav/a.html?via=mini-\(UUID().uuidString.prefix(8))", relativeTo: origin)?.absoluteURL, "the page")
      if OpenInWorkspaceUseCase.externalLinkPlan(for: url, in: app.library).closePopOut {
        try ctx.skip("this profile opens links from other apps in the main window")
      }
      delegate.open(url)  // a link from another app: a mini-window
      try await ctx.waitUntil("the link's mini-window", timeout: 5) { app.effects.miniWindowTabs.contains { $0.url?.host() == host } }
      let tab = try ctx.unwrap(app.effects.miniWindowTabs.first { $0.url?.host() == host }, "its page")
      ctx.onCleanup { app.actions.removeTab(tab, canUndo: false) }
      let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tab.id.uuidString), "the mini-window")
      ctx.env.registerOwnWindow(mini)
      // Its warning, unless an earlier test in this launch already continued past this host's certificate (the engine
      // keeps that choice for the session): the page then loads past it straight away.
      try await ctx.waitUntil("the certificate warning, or the page past it", timeout: 30) {
        tab.liveState.loadState.error != nil || tab.liveState.passedCertificateError
      }
      if let error = tab.liveState.loadState.error {
        app.runtime.continuePastCertificate(tab, url: error.failedURL ?? url)
      } else {
        ctx.log("this host's certificate was continued past earlier in this launch: no warning")
      }
      try await ctx.waitUntil("the site past the warning", timeout: 30) {
        let page = app.runtime.browser(for: tab)
        return tab.liveState.loadState.error == nil && page?.state.isLoading == false && page?.state.documentURL?.host() == host
      }
      let tag = try await ConnectionSpec.tag(ctx, app, mini, tab)
      ctx.expect(tag.alert, "the failure color")
      ctx.capture(mini, "connection-certificate-error-tag-mini-window")

      // The tag's click: the site's settings under the mini-window's pill, then the sheet over the mini-window.
      let tagView = try ctx.unwrap(ConnectionSpec.view("topbar.connectionTag", in: mini) as? PageProfileTag, "the tag")
      tagView.action?()
      try await ctx.waitUntil("the site settings over the mini-window", timeout: 5) { ConnectionSpec.popover(mini) != nil }
      let view = try ctx.unwrap(ConnectionSpec.popover(mini), "the site settings")
      let window = try ctx.unwrap(view.window, "its window")
      await ctx.sleep(0.4)
      try ConnectionSpec.expectArrow(ctx, view, on: "topbar.connectionTag", in: mini, "the mini-window's Not secure tag")
      E2EWindowHelpers.captureWithPopovers(ctx, mini, "connection-certificate-error-popover-mini-window")
      let button = try ctx.unwrap(ConnectionSpec.view("sitePreferences.showCertificate", in: window) as? StandardButton, "Show certificate")
      try await ConnectionSpec.checkSheet(ctx, over: mini, name: "connection-certificate-sheet-mini-window") {
        button.action?()
        ctx.expect(w.attachedSheet == nil, "not over the main window")
      }
    }
  }
}

@MainActor
enum ConnectionSpec {
  /// The app in light mode, `hosts` routed to WebKit for a WebKit page (the switch as `engine` says). All put back after.
  static func setUp(_ ctx: E2EContext, engine: PageEngine, hosts: [String]) async throws -> (AppState, any E2EShellDriving, NSWindow) {
    let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: engine == .webkit)
    if engine == .webkit { DRMRouteMatcher.e2eHosts.formUnion(hosts) }
    let scheme = app.preferences.colorScheme
    app.colorScheme = .light
    ctx.onCleanup { app.colorScheme = scheme }
    return (app, d, w)
  }

  /// A new workspace with one page at `url`, shown and loaded on `engine`.
  static func open(_ ctx: E2EContext, _ app: AppState, _ d: any E2EShellDriving, _ w: NSWindow, _ url: URL,
                   engine: PageEngine) async throws -> (BrowserTab, any BrowserHandle) {
    let tree = try await ctx.workspace(d, "Connection", tree: [("page", [])], urls: [url])
    ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
    try await ctx.clickRow(d, w, tree["page"])
    let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap { app.library.tab(withID: $0) }, "the page")
    try await ctx.waitUntil("the page loaded", timeout: 30) {
      let page = app.runtime.browser(for: tab)
      return tab.liveState.loadState.error == nil && page?.state.isLoading == false && page?.state.documentURL?.host() == url.host()
    }
    let page = try ctx.unwrap(app.runtime.browser(for: tab), "its page")
    ctx.expectEqual(page.pageEngine, engine, "a \(engine.rawValue) page")
    return (tab, page)
  }

  /// The tag in the page's title pill, on screen, with its words.
  static func tag(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow, _ tab: BrowserTab) async throws -> PageProfileTag.Shown {
    try await ctx.waitUntil("the Not secure tag in the title pill", timeout: 10) {
      PageProfileTag.connection(tab, app: app) != nil && E2EViewFrames.frame("topbar.connectionTag", in: w) != nil
    }
    let view = try ctx.unwrap(ConnectionSpec.view("topbar.connectionTag", in: w), "the tag")
    ctx.expectEqual(view.accessibilityLabel(), "Not secure", "its words, to VoiceOver as on screen")
    return try ctx.unwrap(PageProfileTag.connection(tab, app: app), "the tag")
  }

  /// A TCP port on this Mac that nothing listens on (the system's pick, released): a connection to it is refused.
  static func closedPort() -> UInt16? {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = 0  // any address
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
      }
    }
    return bound ? UInt16(bigEndian: address.sin_port) : nil
  }

  /// The view tagged `id` on screen in `window`: the control itself, not the probe its tag installs in it.
  static func view(_ id: String, in window: NSWindow) -> NSView? {
    E2EViewFrames.tagged(id, in: window)?.view.superview
  }

  /// `show` brings macOS's certificate sheet over `window`: its trust settings shown and none of them can be changed
  /// (no "Always Trust" from Dew), captured for people with the Trust section open, then closed.
  private static var sheets = 0

  static func checkSheet(_ ctx: E2EContext, over window: NSWindow, name: String, _ show: () throws -> Void) async throws {
    sheets += 1
    ctx.log("Show certificate: sheet \(sheets) of this launch\(sheets == 1 ? " (the first since launch in a ui/connection* run)" : "")")
    try show()
    try await ctx.waitUntil("the certificate sheet over the window", timeout: 5) { window.attachedSheet is CertificateSheetPanel }
    let panel = try ctx.unwrap(window.attachedSheet as? CertificateSheetPanel, "the certificate sheet")
    let view = panel.certificateView
    // The Trust section open, as a person opens it: its settings shown as words, with nothing to change them.
    view.setPoliciesDisclosed(true)
    panel.contentView?.layoutSubtreeIfNeeded()
    await ctx.sleep(0.6)
    ctx.expect(view.isTrustDisplayed(), "its trust settings shown")
    ctx.expect(!view.isEditable(), "its trust read-only (isEditable)")
    func controls(_ v: NSView) -> [NSControl] { v.subviews.flatMap { (($0 as? NSControl).map { [$0] } ?? []) + controls($0) } }
    let shown = controls(view).filter { !$0.isHiddenOrHasHiddenAncestor }
    let words = shown.compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }
    ctx.log("  its words: \(words.prefix(12).joined(separator: " | "))")
    let choices = shown.compactMap { $0 as? NSPopUpButton }
    ctx.expect(choices.isEmpty, "no trust choice to change (an editable Trust section has pop-ups)",
               choices.map { "\($0.titleOfSelectedItem ?? "") enabled \($0.isEnabled)" }.joined(separator: ", "))
    ctx.expect(words.contains { $0.contains("When using this certificate") }, "the Trust section on screen", "\(words.count) labels")
    ctx.expect(panel.chainPopUp.numberOfItems >= 1, "its chain", "\(panel.chainPopUp.itemTitles)")
    _ = ctx.capture(panel, name, drawn: true)
    // Closed with its OK, as a person does.
    panel.okButton.performClick(nil)
    try await ctx.waitUntil("the sheet closed", timeout: 5) { window.attachedSheet == nil }
  }

  /// The site settings' arrow on the middle of what opened them (the view tagged `id` in `window`), to the point: their
  /// tip as drawn, on screen.
  static func expectArrow(_ ctx: E2EContext, _ settings: SitePreferencesView, on id: String, in window: NSWindow,
                          _ what: String) throws {
    let anchor = try ctx.unwrap(view(id, in: window), what)
    let middle = window.convertToScreen(anchor.convert(anchor.bounds, to: nil)).midX
    let tip = try ctx.unwrap((settings.window as? DewPopoverWindow)?.owner?.tipOnScreen, "the site settings' arrow")
    ctx.expect(abs(tip - middle) <= 1, "the site settings' arrow on the middle of \(what)",
               "arrow at \(tip), \(what)'s middle at \(middle)")
  }

  /// The site settings' popover (`topbar.sitePreferences`) over `w`, when it shows: a window of its own, not one of
  /// `w`'s child windows, so any of the app's on screen over `w`'s frame.
  static func popover(_ w: NSWindow) -> SitePreferencesView? {
    NSApp.windows.lazy.filter { $0 !== w && $0.isVisible && $0.frame.intersects(w.frame) }
      .compactMap { ConnectionSpec.view("topbar.sitePreferences", in: $0) as? SitePreferencesView }.first
  }

  struct Menu {
    let view: SitePreferencesView
    var title: String
    var detail: String
    var showsCertificate: Bool { button != nil }
    let button: StandardButton?
    @MainActor func close() { view.dismiss?() }
    @MainActor func showCertificate() throws {
      guard let action = button?.action else { throw E2EFailure(description: "no Show certificate") }
      action()
    }
  }

  /// The page's site settings from its title pill (its "Settings for <site>", or with `fromTag` the Not secure tag's
  /// click), and their Connection line.
  static func siteSettings(_ ctx: E2EContext, _ w: NSWindow, _ tab: BrowserTab, fromTag: Bool = false) async throws -> Menu {
    // One closed a moment ago fades out first: read the new one, not it.
    try await ctx.waitUntil("no site settings left from before", timeout: 3) { popover(w) == nil }
    if fromTag {
      try ctx.unwrap(view("topbar.connectionTag", in: w) as? PageProfileTag, "the tag").action?()
    } else {
      NotificationCenter.default.post(name: TitlePill.showSiteSettings, object: tab.id)
    }
    try await ctx.waitUntil("the site settings with a Connection line", timeout: 5) {
      popover(w).flatMap { $0.window }.flatMap { ConnectionSpec.view("sitePreferences.connection", in: $0) } != nil
    }
    let view = try ctx.unwrap(popover(w), "the site settings")
    let window = try ctx.unwrap(view.window, "its window")
    await ctx.sleep(0.4)  // its appearance
    let title = (ConnectionSpec.view("sitePreferences.connection", in: window) as? NSTextField)?.stringValue ?? ""
    let detail = (ConnectionSpec.view("sitePreferences.connection.detail", in: window) as? NSTextField)?.stringValue ?? ""
    let button = ConnectionSpec.view("sitePreferences.showCertificate", in: window) as? StandardButton
    return Menu(view: view, title: title, detail: detail, button: button)
  }
}

/// One plain page over http on this Mac's network address (not its loopback), for as long as the test runs: an http site
/// on the network, as far as a page can tell.
final class LANPageServer: @unchecked Sendable {
  let host: String
  private(set) var port: UInt16 = 0
  private var listener: NWListener?
  private let queue = DispatchQueue(label: "dew.e2e.lan-page")

  var hostPort: String { "\(host):\(port)" }
  var url: URL { URL(string: "http://\(hostPort)/")! }

  private init(host: String) { self.host = host }

  /// Started, and stopped when the test ends. ENV when this Mac has no network address.
  @MainActor static func start(_ ctx: E2EContext) throws -> LANPageServer {
    guard let host = networkAddress() else { try ctx.envBlocked("this Mac has no IPv4 network address") }
    let server = LANPageServer(host: host)
    try server.listen()
    ctx.onCleanup { server.listener?.cancel() }
    try ctx.require(server.port != 0, "a server on \(host)")
    ctx.log("http page on the network: port \(server.port)")
    return server
  }

  private func listen() throws {
    let params = NWParameters.tcp
    params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(IPv4Address(host)!), port: .any)
    let l = try NWListener(using: params)
    let ready = DispatchSemaphore(value: 0)
    l.stateUpdateHandler = { state in
      switch state {
      case .ready, .failed, .cancelled: ready.signal()
      default: break
      }
    }
    l.newConnectionHandler = { [queue] conn in
      conn.start(queue: queue)
      conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
        let body = Data("<!doctype html><title>Plain page</title><body style=\"font: 15px -apple-system; margin: 40px\"><h1>Plain page</h1><p>Served over http.</p>".utf8)
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in conn.cancel() })
      }
    }
    l.start(queue: queue)
    _ = ready.wait(timeout: .now() + 5)
    port = l.port?.rawValue ?? 0
    listener = l
  }

  /// This Mac's IPv4 address on a network interface that's up (Ethernet or Wi-Fi first), never loopback or link-local.
  static func networkAddress() -> String? {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let first = list else { return nil }
    defer { freeifaddrs(list) }
    var found: [(name: String, address: String)] = []
    for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
      let i = entry.pointee
      guard let sa = i.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET), i.ifa_flags & UInt32(IFF_UP) != 0,
            i.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
      var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
      let address = String(cString: name)
      if !address.hasPrefix("169.254.") { found.append((String(cString: i.ifa_name), address)) }
    }
    return (found.first { $0.name.hasPrefix("en") } ?? found.first)?.address
  }
}
