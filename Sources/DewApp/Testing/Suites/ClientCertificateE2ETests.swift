#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Sites that ask for a client certificate, on both engines, against real servers and a throwaway keychain:
/// `Tests/Fixtures/client-certificate/run.sh` makes both, so these run only through it (but `client-certificate-forget`,
/// which needs neither). The keychain has two certificates
/// of one authority, one of another with a long name, and one that's for mail only. Each server is asked once per launch:
/// its answer lasts until Dew quits.
final class ClientCertificateSuites: E2ESuiteProvider {
  @MainActor struct Site {
    let ctx: E2EContext, app: AppState, w: NSWindow, tab: BrowserTab, engine: PageEngine

    var card: ClientCertificateQuestion? { ClientCertificateSuites.card(app) }
    var error: Int? { tab.liveState.loadState.error?.code }
    var words: String {
      get async {
        guard let page = app.runtime.browser(for: tab) else { return "" }
        return (try? await page.evaluateJavaScript("document.body ? document.body.innerText : ''")) ?? ""
      }
    }

    func asks(_ what: String) async throws {
      try await ctx.waitUntil("\(what): the card", timeout: 20) { card != nil }
    }

    /// The question before Change or Choose interrupts something, and the list it's in.
    var warning: (request: ConfirmationRequest, list: ModalPresenter)? {
      ModalCards.allPresenters(app).lazy.compactMap { list in
        guard case .confirmation(let request)? = list.current, request.title.hasPrefix("Choose a") else { return nil }
        return (request, list)
      }.first
    }

    static func disconnected(_ names: String, every: String = "every other", beyond: String = ", not just this site") -> String {
      "This disconnects \(every) WebKit page open in this profile\(beyond): \(names). Uploads will stop, and calls, chats or videos may cut out."
    }
    static let three = "**mail.example.com**, **docs.example.org** and 1 more"
    static let reload = "This page will load again, so anything you entered or are uploading here may be lost."

    /// Goes on past the warning, when there is one.
    func goOnPastWarning() {
      warning?.request.buttons.first { $0.style == .danger }?.action()
    }

    func answer(_ index: Int?) throws {
      let modal = try ctx.unwrap(ClientCertificateSuites.modal(in: w.contentView), "the card on screen")
      if let index { modal.pick(index) }
      modal.answer(index != nil)
    }

    func says(_ text: String, _ what: String) async throws {
      let shown = await ctx.poll(timeout: 20, interval: 0.2) { await words.contains(text) }
      let said = await words
      ctx.expect(shown, what, "the page: \(said); error \(error.map(String.init) ?? "none"); card \(card != nil)")
    }

    /// No card for `seconds`, watched all along.
    func staysQuiet(_ seconds: TimeInterval, _ what: String) async {
      let asked = await ctx.poll(timeout: seconds, interval: 0.05) { card != nil }
      ctx.expect(!asked, what)
    }

    func errorPage() -> ErrorPageContent? {
      guard let error = tab.liveState.loadState.error else { return nil }
      return ErrorPageContent.make(code: error.code, url: error.failedURL, canGoBack: false, seed: 1,
                                   clientCertificate: app.runtime.clientCertificateStatus(of: tab))
    }

    /// The site menu's row: which certificate it says, then its button pressed when asked to.
    func menuRow(press: Bool = false, capture: String? = nil) async throws -> (sent: String, button: String?) {
      let menu = try await ConnectionSpec.siteSettings(ctx, w, tab)
      let popover = try ctx.unwrap(menu.view.window, "the site menu's window")
      let label = ConnectionSpec.view("sitePreferences.clientCertificate.sent", in: popover) as? NSTextField
      let button = ConnectionSpec.view("sitePreferences.clientCertificate", in: popover) as? StandardButton
      let row = (label?.stringValue ?? "", button?.accessibilityLabel())
      if capture != nil { await ctx.sleep(0.6) }
      if let capture { E2EWindowHelpers.captureWithPopovers(ctx, w, capture) }
      if press { try ctx.unwrap(button, "the row's button").action?() } else { menu.close() }
      return row
    }

    func inBothSchemes(_ body: (String) async throws -> Void) async throws {
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        await ctx.sleep(0.8)
        try await body("\(scheme)")
      }
      app.colorScheme = .light
      await ctx.sleep(0.4)
    }
  }

  static let base = ProcessInfo.processInfo.environment["CLIENT_CERTIFICATE_PORT"].flatMap(Int.init)

  @MainActor static func url(_ ctx: E2EContext, _ offset: Int, _ path: String = "/") throws -> URL {
    let port = try ctx.unwrap(base, "the servers of Tests/Fixtures/client-certificate/run.sh") + offset
    return try ctx.unwrap(URL(string: "https://localhost:\(port)\(path)"), "its address")
  }

  @MainActor static func card(_ app: AppState) -> ClientCertificateQuestion? {
    if case .clientCertificate(let question)? = app.cards.top { return question } else { return nil }
  }

  @MainActor static func modal(in view: NSView?) -> ClientCertificateModal? {
    guard let view else { return nil }
    if let modal = view as? ClientCertificateModal { return modal }
    return view.subviews.lazy.compactMap { modal(in: $0) }.first
  }

  /// A page of the app's at the server `offset`, past the warning for its self-signed certificate.
  @MainActor static func open(_ ctx: E2EContext, _ offset: Int, engine: PageEngine, path: String = "/") async throws -> Site {
    let url = try url(ctx, offset, path)
    let (app, d, w) = try await ConnectionSpec.setUp(ctx, engine: engine, hosts: ["localhost:\(url.port ?? 0)"])
    let tree = try await ctx.workspace(d, "Certificates", tree: [("page", [])], urls: [url])
    ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
    // At 2x on the host's Retina screen when the run asks for it (`DEW_E2E_PIXEL_2X=1`): the captures.
    try await PixelScreen.moveToTwoX(w, ctx)
    try await ctx.clickRow(d, w, tree["page"])
    let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap { app.library.tab(withID: $0) }, "the page")
    // The servers share a certificate, so its warning shows once in a launch.
    func warned() -> Bool { (tab.liveState.loadState.error?.code).map { (-299 ... -200).contains($0) } == true }
    try await ctx.waitUntil("the self-signed certificate's warning, the card or the page", timeout: 20) {
      warned() || card(app) != nil || (tab.liveState.loadState.error != nil || app.runtime.browser(for: tab)?.state.isLoading == false)
    }
    if await ctx.poll(timeout: 0.5, { warned() }) { app.runtime.continuePastCertificate(tab, url: url) }
    ctx.expectEqual(app.runtime.browser(for: tab)?.pageEngine, engine, "a \(engine.rawValue) page")
    return Site(ctx: ctx, app: app, w: w, tab: tab, engine: engine)
  }

  /// A page of the engine's own, with its questions answered by `answer`.
  @MainActor static func bare(_ ctx: E2EContext, _ offset: Int, engine: PageEngine, path: String = "/",
                              _ answer: @escaping (any ClientCertificateRequest) -> Int?) async throws -> E2EBrowser {
    let browser = try await ctx.openBrowser(nil, waitForLoad: false, foreground: false, pageEngine: engine)
    browser.probe.certificateProceed = true
    browser.probe.clientCertificateAnswer = answer
    browser.handle.load(try url(ctx, offset, path))
    return browser
  }

  /// `browser` shows a page of the test's own at https://`host`/: WebKit takes its words, nothing is asked of the network.
  @MainActor static func show(_ ctx: E2EContext, _ host: String, in browser: any BrowserHandle) async throws {
    let view = try ctx.unwrap((browser as? WebKitBrowserHandle)?.webView, "a WebKit page"), url = try ctx.unwrap(URL(string: "https://\(host)/"), "its address")
    view.loadSimulatedRequest(URLRequest(url: url), responseHTML: "<!doctype html><title>\(host)</title><link rel=icon href='data:,'><body style='background:#fff'><h1>\(host)</h1>")
    try await ctx.waitUntil("a page at \(host)", timeout: 10) { browser.state.url?.host() == host && !browser.state.isLoading }
  }

  /// Other WebKit pages, open at `hosts`.
  @MainActor static func others(_ ctx: E2EContext, _ hosts: [String]) async throws {
    for host in hosts { try await show(ctx, host, in: try await ctx.openBrowser(nil, waitForLoad: false, foreground: false, pageEngine: .webkit).handle) }
  }

  /// A page whose frame is on a server that asks.
  @MainActor static func frameAsks(_ ctx: E2EContext, engine: PageEngine) async throws {
    let offset = engine == .webkit ? 7 : 6, port = try url(ctx, offset).port ?? 0
    let site = try await open(ctx, 42, engine: engine, path: "/?p=\(port)")
    let asked = await ctx.poll(timeout: 20) { site.card != nil }
    ctx.expect(asked, "the frame's server asks", "\(log(offset))")
    guard asked else { return }
    ctx.expectEqual(site.card?.server.port, port, "by its own name")
    await ctx.sleep(0.6)
    ctx.capture(site.w, "certificate-card-frame-\(engine.rawValue)")
    try site.answer(0)
    let signedIn = await ctx.poll(timeout: 15) { log(offset).contains { $0.hasSuffix("GET / Alex Rivera") } }
    ctx.expect(signedIn, "the frame loads with it", "\(log(offset))")
  }

  /// A page on screen, and the page after it loaded ahead as far as its server's question (`asked`), or just started.
  @MainActor static func askedAhead(_ ctx: E2EContext, _ offset: Int, engine: PageEngine, asked: Bool = true) async throws -> (site: Site, next: Site, url: URL) {
    let site = try await open(ctx, 42, engine: engine, path: "/?p=1")
    let url = try url(ctx, offset), runtime = site.app.runtime
    let workspace = try ctx.unwrap(site.app.library.currentWorkspace, "the workspace")
    let next = try ctx.unwrap(site.app.actions.createTab(in: workspace, url: url, switchToTab: false), "the page after it")
    if engine == .webkit { DRMRouteMatcher.e2eHosts.insert("localhost:\(url.port ?? 0)") }
    let input = runtime.sinceLastInput, short = runtime.memoryIsShort, loadsAhead = runtime.loadsPageAfterClosing, ahead = runtime.pagesLoadedAhead
    runtime.sinceLastInput = { 60 }
    runtime.memoryIsShort = { false }
    runtime.loadsPageAfterClosing = true  // off in tests
    ctx.onCleanup { runtime.sinceLastInput = input; runtime.memoryIsShort = short; runtime.loadsPageAfterClosing = loadsAhead }
    try await ctx.waitUntil("the page on screen loaded", timeout: 20) { !site.tab.liveState.loadState.isLoading && site.error == nil }
    runtime.loadPageAfterClosing()
    try await ctx.waitUntil("the next page loads ahead", timeout: 10) { runtime.pagesLoadedAhead > ahead }
    let server = try ctx.unwrap(ClientCertificateChoices.Server(profile: runtime.browser(for: next)?.profile ?? .shared, url: url), "its server")
    guard asked else {
      let page = try ctx.unwrap(runtime.browser(for: site.tab), "the page on screen's browser")
      page.load(url.appending(path: "other"))
      try await ctx.waitUntil("the page on screen is on its way there", timeout: 5) { page.state.pendingNavigationURL?.port == url.port }
      ctx.expect(runtime.clientCertificates.status(of: server) == nil, "before the server asked anyone")
      return (site, Site(ctx: ctx, app: site.app, w: site.w, tab: next, engine: engine), url)
    }
    try await ctx.waitUntil("its server asked", timeout: 20) { runtime.clientCertificates.status(of: server) != nil }
    await ctx.sleep(1)
    ctx.expect(site.card == nil, "nothing over the page on screen")
    ctx.expect(!log(offset).contains { $0.contains(" secure ") }, "its server was told nothing", "\(log(offset))")
    return (site, Site(ctx: ctx, app: site.app, w: site.w, tab: next, engine: engine), url)
  }

  /// Another page's answer to the server of a page loaded ahead is that one's too.
  @MainActor static func aheadAnswered(_ ctx: E2EContext, engine: PageEngine) async throws {
    let offset = engine == .webkit ? 12 : 11, (site, next, url) = try await askedAhead(ctx, offset, engine: engine)
    // Another address there: Chromium's cache has a second load of one address wait for the first, up to 20 s.
    let went = Date()
    site.app.runtime.browser(for: site.tab)?.load(url.appending(path: "other"))
    try await site.asks("the page on screen goes to the same server")
    let took = Date().timeIntervalSince(went)
    ctx.expect(took < 5, "not behind the page loaded ahead", String(format: "%.1f s", took))
    site.app.runtime.browser(for: site.tab)?.load(try Self.url(ctx, 42, "/?p=1"))
    try await ctx.waitUntil("its card goes when it leaves", timeout: 10) { site.card == nil }
    ctx.expect(!log(offset).contains { $0.contains(" secure none") }, "nothing answered for the person", "\(log(offset))")
    await ctx.sleep(1)
    site.app.runtime.browser(for: site.tab)?.load(url.appending(path: "other"))
    try await site.asks("it goes there again")
    try site.answer(1)
    try await site.says("Signed in as Alex Rivera (Admin)", "the one chosen")
    site.app.actions.goToTab(next.tab)
    await next.staysQuiet(3, "shown, it has its answer: no second card")
    try await next.says("Signed in as Alex Rivera (Admin)", "signed in with the same one")
    ctx.expectEqual(site.app.runtime.browser(for: next.tab)?.pageEngine, engine, "a \(engine.rawValue) page")
    ctx.expectEqual(log(offset).filter { $0.contains(" GET / ") }.count, 1, "it loaded once")
  }

  /// The page on screen goes to the server first, and the page loaded ahead is asked while it's on its way.
  @MainActor static func askedOnItsWay(_ ctx: E2EContext) async throws {
    let (site, next, _) = try await askedAhead(ctx, 45, engine: .webkit, asked: false), went = Date()
    try await site.asks("the page on screen, on its way")
    let took = Date().timeIntervalSince(went)
    ctx.log(String(format: "its card took %.1f s, 1.5 s of it the server's", took))
    ctx.expect(took < 5, "not behind the page loaded ahead", String(format: "%.1f s", took))
    try site.answer(1)
    try await site.says("Signed in as Alex Rivera (Admin)", "the one chosen")
    site.app.actions.goToTab(next.tab)
    await next.staysQuiet(3, "shown, it has its answer: no second card")
    try await next.says("Signed in as Alex Rivera (Admin)", "signed in with the same one")
  }

  /// A page loaded ahead, opened before anything was chosen: its card, then the page.
  @MainActor static func aheadOpened(_ ctx: E2EContext, engine: PageEngine) async throws {
    let offset = engine == .webkit ? 15 : 14, (site, next, _) = try await askedAhead(ctx, offset, engine: engine)
    site.app.actions.goToTab(next.tab)
    try await next.asks("opened")
    ctx.expect(next.error == nil, "no error page behind it")
    try next.answer(0)
    try await next.says("Signed in as Alex Rivera", "the one chosen")
    ctx.expectEqual(log(offset).filter { $0.contains(" GET / ") }.count, 1, "it loaded once")
  }

  /// A card that went with its page, unanswered: the next page there has the card, or its button that brings it back.
  @MainActor static func canStillChoose(_ site: Site, _ offset: Int, _ what: String) async throws {
    let ctx = site.ctx
    if !(await ctx.poll(timeout: 12, interval: 0.1) { site.card != nil }) {
      let button = site.error == nil ? try await site.menuRow().button : site.errorPage()?.action == .chooseCertificate ? "error page" : nil
      ctx.log("\(what): NO CARD; error \(site.error ?? 0), button \(button ?? "NONE"), page: \(await site.words.prefix(60)); server: \(log(offset).suffix(6))")
      ctx.expect(button != nil, "\(what): a button to choose with")
      site.app.runtime.chooseClientCertificate(site.tab)
      site.goOnPastWarning()
      try await site.asks("\(what): its button")
    } else {
      ctx.log("\(what): the card, by itself")
    }
    try site.answer(0)
    // The request can have gone out already on the connection told "none": then a reload, or Change, sends the choice.
    func signedIn(_ step: String, _ seconds: TimeInterval) async -> Bool {
      let there = await ctx.poll(timeout: seconds, interval: 0.2) { await site.words.contains("Signed in as Alex Rivera") }
      ctx.log("\(what): \(step): \(there ? "signed in" : "NOT signed in"); server: \(log(offset).filter { $0.contains(" secure ") || $0.contains(" GET / ") }.suffix(4))")
      return there
    }
    if await signedIn("chosen", 5) { return }
    ctx.log("\(what): the site menu says \(try await site.menuRow().sent)")
    site.app.runtime.reload(site.tab)
    if await signedIn("reloaded", 5) { return }
    _ = try await site.menuRow(press: true)
    site.goOnPastWarning()
    try await site.asks("\(what): Change")
    try site.answer(0)
    let changed = await signedIn("Change", 10)
    ctx.expect(changed, "\(what): the site gets the chosen certificate")
  }

  /// What server.mjs logged for the server at `offset`.
  static func log(_ offset: Int) -> [String] {
    guard let path = ProcessInfo.processInfo.environment["CLIENT_CERTIFICATE_LOG"], let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").map(String.init).filter { $0.split(separator: " ").dropFirst().first == "\(offset)" }
  }

  override func suites() -> [E2ESuite] {
    [E2ESuite("client-certificate", explicitOnly: true) { s in
      s.summary = "Sites that ask for a client certificate (through Tests/Fixtures/client-certificate/run.sh)"
      let web: Set<E2ERequirement> = [.shellDriver, .fixtures, .realEngine]
      for (index, engine) in PageEngine.allCases.enumerated() {
        let name = engine.rawValue

        s.test("\(name): two match - the card lists them, the chosen one signs in, and it's kept until Change", timeout: 120, requires: web) { ctx in
          let site = try await Self.open(ctx, index, engine: engine)
          try await site.asks("the first load")
          let question = try ctx.unwrap(site.card, "the question")
          ctx.expectEqual(question.certificates.compactMap(CertificateNames.subject(of:)), ["Alex Rivera", "Alex Rivera (Admin)"],
                          "the two the server takes, the later expiry first; not the other authority's, nor the one for mail")
          try await site.inBothSchemes { ctx.capture(site.w, "certificate-card-\(name)-\($0)") }
          try site.answer(1)
          try await site.says("Signed in as Alex Rivera (Admin)", "the one chosen")
          await ctx.sleep(0.6)
          ctx.capture(site.w, "certificate-signed-in-\(name)")
          site.app.runtime.reload(site.tab)
          await site.staysQuiet(2, "a reload doesn't ask again")
          try await site.says("Signed in as Alex Rivera (Admin)", "after the reload")

          try await site.inBothSchemes { _ = try await site.menuRow(capture: "certificate-menu-\(name)-\($0)") }
          let known = Set(site.app.downloads.entries.map(\.id))
          var download: DownloadEntry? { site.app.downloads.entries.first { !known.contains($0.id) && $0.source.originalName == "slow.bin" } }
          _ = try? await site.app.runtime.browser(for: site.tab)?.evaluateJavaScript("location.href = '/slow.bin'; 1")
          try await ctx.waitUntil("a slow download under way", timeout: 15) { download?.state == .inProgress }
          if engine == .webkit {
            let loads = Self.log(index).filter { $0.contains(" GET / ") }.count
            _ = try await site.menuRow(press: true)
            let request = try ctx.unwrap(site.warning, "it asks before it stops the download").request
            ctx.expectEqual(request.title, "Choose a different certificate?", "its title")
            ctx.expectEqual(request.message, "**\(download?.filename ?? "")** will stop downloading.", "only what's at stake, by the name the download shows")
            request.buttons.first { $0.style == .cancel }?.action()
            ctx.expect(site.warning == nil, "Cancel closes it")
            await site.staysQuiet(1, "Cancel: no card")
            ctx.expectEqual(download?.state, .inProgress, "Cancel: the download goes on")
            ctx.expectEqual(Self.log(index).filter { $0.contains(" GET / ") }.count, loads, "Cancel: nothing loads again")
            let sent = try await site.menuRow().sent
            ctx.expectEqual(sent, "Alex Rivera (Admin)", "Cancel: the answer stays")
          }
          // On WebKit, three other pages still loading: one with nothing of it here yet, one half there, one sending a form.
          var others: [String: E2EBrowser] = [:], form: E2EBrowser?
          if engine == .webkit {
            for path in ["/late", "/half"] { others[path] = try await Self.bare(ctx, 42, engine: engine, path: path) { _ in nil } }
            let page = try await Self.bare(ctx, 42, engine: engine, path: "/?p=1") { _ in nil }
            try await ctx.waitUntil("the form's page", timeout: 20) { page.handle.state.documentURL != nil && page.handle.state.lastError == nil }
            _ = try? await page.handle.evaluateJavaScript("const f = document.createElement('form'); f.method = 'post'; f.action = '/late-form'; document.body.append(f); f.submit(); 1")
            try await ctx.waitUntil("all three under way", timeout: 5) {
              let log = Self.log(42)
              return ["GET /late", "GET /late.png", "POST /late-form"].allSatisfy { line in log.contains { $0.hasSuffix(line) } }
            }
            form = page
          }
          let row = try await site.menuRow(press: true)
          ctx.expectEqual(row.sent, "Alex Rivera (Admin)", "the site menu names it")
          if engine == .webkit {
            let message = try ctx.unwrap(site.warning, "the warning, again").request.message
            ctx.expectEqual(message, "**\(download?.filename ?? "")** will stop downloading. \(Site.disconnected("**localhost**", beyond: ""))", "both kinds; this site's own pages only")
            site.goOnPastWarning()
          }
          ctx.expect(site.warning == nil, "Chromium never asks; WebKit's goes once answered")
          let toasts = site.app.toasts.toasts.filter { $0.id.hasSuffix(".failed") || $0.id == "downloads.stoppedByCertificate" }.map(\.title)
          ctx.expectEqual(toasts, engine == .webkit ? ["Download stopped"] : [], "one toast says why, when it stopped a download")
          try await site.asks("Change")
          await ctx.sleep(0.5)
          ctx.capture(site.w, "certificate-toast-\(name)")
          try site.answer(0)
          let changed = await ctx.poll(timeout: 20, interval: 0.2) {
            let words = await site.words
            return words.contains("Signed in as Alex Rivera") && !words.contains("(Admin)")
          }
          let said = await site.words
          ctx.expect(changed, "the other one, after Change", "\(said); server: \(Self.log(index).suffix(8))")
          // Released WebKit can't let go of a connection without its profile's other loads.
          _ = await ctx.poll(timeout: 30) { download?.state != .inProgress }
          let ended = download?.state
          ctx.log("the download under way at Change: \(String(describing: ended))")
          for (path, other) in others {
            let done = await ctx.poll(timeout: 20) { !other.handle.state.isLoading && other.handle.state.lastError == nil && other.handle.state.documentURL?.path() == path }
            ctx.expect(done, "\(path) loaded in the end", "\(other.handle.state.documentURL?.path() ?? "nothing"), loading \(other.handle.state.isLoading)")
          }
          if let form {
            let quiet = await ctx.poll(timeout: 20) { !form.handle.state.isLoading }
            ctx.expect(quiet, "the form's page isn't left loading")
            ctx.expectEqual(Self.log(42).filter { $0.contains("POST") }.count, 1, "the form was sent once")
          }
          ctx.expect(engine == .webkit ? ended != .inProgress : ended == .completed, "the download goes on (Chromium), or says it stopped (WebKit)")
        }

        s.test("\(name): Cancel - one card, the site's own page, and Choose brings the card back", timeout: 120, requires: web) { ctx in
          let site = try await Self.open(ctx, 2 + index, engine: engine)
          try await site.asks("the first load")
          try site.answer(nil)
          try await site.says("No required SSL certificate was sent", "without one")
          await site.staysQuiet(3, "no second card")
          site.app.runtime.reload(site.tab)
          await site.staysQuiet(3, "nor after a reload")
          let row = try await site.menuRow(press: true, capture: "certificate-menu-none-\(name)")
          ctx.expectEqual(row.sent, "None sent", "the site menu says so")
          ctx.expect(site.warning == nil, "nothing to interrupt: straight on")
          try await site.asks("Choose")
          try site.answer(0)
          try await site.says("Signed in as Alex Rivera", "chosen after a Cancel")
        }

        s.test("\(name): one matches - the card still shows, its long authority cut and never its expiry", timeout: 90, requires: web) { ctx in
          let site = try await Self.open(ctx, 38 + index, engine: engine)
          try await site.asks("the first load")
          ctx.expectEqual(site.card?.certificates.count, 1, "one row")
          await ctx.sleep(0.6)
          ctx.capture(site.w, "certificate-card-one-\(name)")
          try site.answer(0)
          _ = await ctx.poll(timeout: 10) { await site.words.contains("Signed in") }
          try await site.says("Signed in as Alex Rivera", "chosen")
        }

        s.test("\(name): none match - no card, and the page loads without one", timeout: 90, requires: web) { ctx in
          let site = try await Self.open(ctx, 35 + index, engine: engine)
          try await site.says("No required SSL certificate was sent", "without one")
          ctx.expect(site.card == nil, "no card")
          ctx.log("status with nothing matching: \(String(describing: site.app.runtime.clientCertificateStatus(of: site.tab)))")
        }

        s.test("\(name): a server that turns the connection down - Cancel is one card, its page says why, and its button chooses", timeout: 150, requires: web) { ctx in
          let site = try await Self.open(ctx, 30 + index, engine: engine)
          try await site.asks("the first load")
          try site.answer(nil)
          await site.staysQuiet(10, "one Cancel, one card")
          try await ctx.waitUntil("the error page", timeout: 20) { site.error != nil }
          ctx.log("turned down with \(site.error ?? 0); server: \(Self.log(30 + index))")
          ctx.expectEqual(site.errorPage()?.title, "This site needs a certificate", "its title")
          ctx.expectEqual(site.errorPage()?.action, .chooseCertificate, "its button")
          try await site.inBothSchemes { ctx.capture(site.w, "certificate-error-\(name)-\($0)") }
          site.app.runtime.reload(site.tab)
          await site.staysQuiet(4, "a reload doesn't ask")
          site.app.runtime.chooseClientCertificate(site.tab)
          ctx.expect(site.warning == nil, "nothing to interrupt: straight on")
          try await site.asks("Choose a certificate")
          try site.answer(0)
          try await site.says("Signed in as Alex Rivera", "chosen on the error page")
        }
      }

      for (index, engine) in PageEngine.allCases.enumerated() {
        let name = engine.rawValue

        s.test("\(name): Change on a page a form opened asks again and never sends the form twice", timeout: 90, requires: web) { ctx in
          let offset = 9 + index, site = try await Self.open(ctx, offset, engine: engine)
          try await site.asks("the first load")
          try site.answer(0)
          try await site.says("Signed in as Alex Rivera", "chosen")
          _ = try? await site.app.runtime.browser(for: site.tab)?
            .evaluateJavaScript("const f = document.createElement('form'); f.method = 'post'; f.action = '/sent'; document.body.append(f); f.submit(); 1")
          try await ctx.waitUntil("the form's page", timeout: 20) {
            let page = site.app.runtime.browser(for: site.tab)
            return page?.state.documentURL?.path() == "/sent" && page?.state.isLoading == false
          }
          _ = try await site.menuRow(press: true)
          ctx.expectEqual(site.warning?.request.message, engine == .webkit
            ? Site.reload : nil, "a WebKit page asks first")
          site.goOnPastWarning()
          try await site.asks("Change")
          try site.answer(1)
          try await site.says("Signed in as Alex Rivera (Admin)", "the other one")
          let log = Self.log(offset)
          ctx.expectEqual(log.filter { $0.contains(" POST ") }.count, 1, "the form was sent once")
          ctx.expect(log.contains { $0.contains(" GET /sent ") }, "its address loaded instead", "\(log)")
        }
      }

      s.test("both engines offer the same certificates in the same order", timeout: 120, requires: [.fixtures, .realEngine]) { ctx in
        var offered: [PageEngine: [String]] = [:]
        for engine in PageEngine.allCases {
          let page = try await Self.bare(ctx, 44, engine: engine) { _ in nil }
          try await ctx.waitUntil("\(engine.rawValue) asks", timeout: 20) { !page.probe.clientCertificateRequests.isEmpty }
          offered[engine] = page.probe.clientCertificateRequests[0].certificates.compactMap { der in
            CertificateNames.subject(of: der).map { "\($0) from \(CertificateNames.issuingAuthority(of: der) ?? "?")" }
          }
        }
        ctx.log("any authority: \(offered)")
        ctx.expectEqual(offered[.webkit], offered[.chromium], "WebKit's as Chromium's")
        ctx.expectEqual(offered[.chromium]?.count, 3, "all but the one for mail")
      }

      s.test("webkit: a page loaded ahead keeps no other page waiting on its server, and another page's answer there is its answer too", timeout: 120, requires: web) {
        try await Self.aheadAnswered($0, engine: .webkit)
      }
      s.test("webkit: a page loaded ahead or closed with its question unanswered - the next page there can still choose", timeout: 400, requires: web) { ctx in
        for (offset, server) in [(24, "takes none"), (32, "turns none down")] {
          let site = try await Self.open(ctx, offset, engine: .webkit)
          try await site.asks("the first load")
          site.app.runtime.unload(site.tab)
          try await ctx.waitUntil("its card goes", timeout: 10) { site.card == nil }
          try await Self.canStillChoose(try await Self.open(ctx, offset, engine: .webkit), offset, "closed, \(server)")
        }
        for (offset, server) in [(25, "takes none"), (33, "turns none down")] {
          let site = try await Self.open(ctx, 42, engine: .webkit, path: "/?p=1"), url = try Self.url(ctx, offset)
          DRMRouteMatcher.e2eHosts.insert("localhost:\(url.port ?? 0)")
          let page = try ctx.unwrap(site.app.runtime.browser(for: site.tab), "its page")
          try await site.says("Outer page", "a page to go back to")
          page.load(url)
          try await site.asks("the page after it")
          page.load(try Self.url(ctx, 42, "/?p=1"))
          try await ctx.waitUntil("its card goes", timeout: 10) { site.card == nil }
          await ctx.sleep(1)
          page.load(url)
          try await Self.canStillChoose(site, offset, "left, \(server)")
        }
        for (offset, server) in [(26, "takes none"), (27, "takes none"), (28, "takes none"), (34, "turns none down")] {
          let (site, next, url) = try await Self.askedAhead(ctx, offset, engine: .webkit)
          site.tab.pinned = true  // marking it as done shows no page after it
          site.app.runtime.loadPageAfterClosing()
          try await ctx.waitUntil("let go", timeout: 10) { site.app.runtime.browser(for: next.tab) == nil }
          site.app.runtime.browser(for: site.tab)?.load(url)
          try await Self.canStillChoose(site, offset, "let go unseen, \(server)")
        }
      }
      s.test("webkit: a page loaded ahead is asked while the page on screen is on its way to its server - the card shows there", timeout: 90, requires: web) {
        try await Self.askedOnItsWay($0)
      }
      s.test("webkit: a page loaded ahead asks once it's opened", timeout: 90, requires: web) { try await Self.aheadOpened($0, engine: .webkit) }

      s.test("webkit: a frame's server asks over its page, by the frame's name", timeout: 90, requires: web) { try await Self.frameAsks($0, engine: .webkit) }

      s.test("webkit: a server that turns the connection down after another site's page - its button's warning goes by the address that failed", timeout: 120, requires: web) { ctx in
        // Once its load has failed, a page's own address is the page's before again.
        let server = try Self.url(ctx, 46), onlyHere = Site.disconnected("**localhost**", beyond: ""), hosts: Set = ["docs.example.org", "mail.example.com"]
        @MainActor func fails(_ site: Site, after host: String) async throws {
          let page = try ctx.unwrap(site.app.runtime.browser(for: site.tab), "its page")
          try await Self.show(ctx, host, in: page)
          page.load(server)
          try await ctx.waitUntil("the error page after \(host)", timeout: 20) { site.error != nil && page.state.lastError?.failedURL?.port == server.port }
          try await ctx.waitUntil("its address is \(host)'s again", timeout: 10) { page.state.url?.host() == host }
          ctx.expectEqual(site.errorPage()?.action, .chooseCertificate, "its button")
        }
        let first = try await Self.open(ctx, 46, engine: .webkit)
        try await first.asks("the first load")
        try first.answer(nil)
        try await ctx.waitUntil("the error page", timeout: 20) { first.error != nil }
        DRMRouteMatcher.e2eHosts.formUnion(hosts)
        ctx.onCleanup { DRMRouteMatcher.e2eHosts.subtract(hosts) }
        try await fails(first, after: "docs.example.org")
        try await Self.others(ctx, ["localhost"])
        first.app.runtime.chooseClientCertificate(first.tab)
        ctx.expectEqual(first.warning?.request.message, onlyHere, "another page open at this site")
        first.warning?.list.dismiss()

        let second = try await Self.open(ctx, 46, engine: .webkit)
        DRMRouteMatcher.e2eHosts.formUnion(hosts)
        try await fails(second, after: "mail.example.com")
        ctx.expectEqual(second.app.runtime.browser(for: first.tab)?.state.url?.host(), "docs.example.org", "the first tab's address")
        second.app.runtime.chooseClientCertificate(second.tab)
        ctx.expectEqual(second.warning?.request.message, onlyHere, "another tab's error at this site")
        second.goOnPastWarning()
        try await second.asks("Choose a certificate")
        try second.answer(0)
        try await second.says("Signed in as Alex Rivera", "chosen on the error page")
      }

      s.test("webkit: Change asks first when another page is open, in a window, a mini-window and a Peek", timeout: 150, requires: web) { ctx in
        let site = try await Self.open(ctx, 16, engine: .webkit)
        try await site.asks("the first load")
        try site.answer(1)
        try await site.says("Signed in as Alex Rivera (Admin)", "chosen")
        _ = try await site.menuRow(press: true)
        ctx.expect(site.warning == nil, "the only page there: straight on")
        try await site.asks("Change")
        try site.answer(1)
        try await site.says("Signed in as Alex Rivera (Admin)", "chosen again")

        try await Self.others(ctx, ["mail.example.com"])
        _ = try await site.menuRow(press: true)
        let asked = try ctx.unwrap(site.warning, "it asks")
        ctx.expectEqual(asked.request.message, Site.disconnected("**mail.example.com**"), "the other page's site")
        await ctx.sleep(0.8)
        ctx.capture(site.w, "certificate-warning-one-page-light")
        asked.list.dismiss()
        await site.staysQuiet(1, "Esc: no card")
        ctx.expect(site.warning == nil, "Esc closes it")

        try await Self.others(ctx, ["docs.example.org", "chat.example.net"])
        site.app.runtime.chooseClientCertificate(site.tab)
        ctx.expectEqual(site.warning?.request.message, Site.disconnected(Site.three), "three sites")
        try await site.inBothSchemes { ctx.capture(site.w, "certificate-warning-pages-\($0)") }
        site.warning?.list.dismiss()

        let page = try ctx.unwrap(site.app.runtime.browser(for: site.tab), "its page"), known = Set(site.app.downloads.entries.map(\.id))
        var download: DownloadEntry? { site.app.downloads.entries.first { !known.contains($0.id) } }
        _ = try? await page.evaluateJavaScript("location.href = '/slow.bin'; 1")
        try await ctx.waitUntil("a slow download under way", timeout: 15) { download?.state == .inProgress }
        let stops = "**\(download?.filename ?? "")** will stop downloading."
        site.app.runtime.chooseClientCertificate(site.tab)
        ctx.expectEqual(site.warning?.request.message, "\(stops) \(Site.disconnected(Site.three))", "a download too")
        await ctx.sleep(0.8)
        ctx.capture(site.w, "certificate-warning-download-pages-light")
        site.warning?.list.dismiss()
        _ = try? await page.evaluateJavaScript("const f = document.createElement('form'); f.method = 'post'; f.action = '/sent'; document.body.append(f); f.submit(); 1")
        try await ctx.waitUntil("a page a form opened", timeout: 10) { page.state.documentURL?.path() == "/sent" && !page.state.isLoading }

        site.app.effects.openMiniWindows(for: [site.tab])
        try await ctx.waitUntil("its mini-window", timeout: 15) { site.app.effects.miniWindows.window(for: site.tab.id) != nil }
        let mini = try ctx.unwrap(site.app.effects.miniWindows.window(for: site.tab.id), "the mini-window")
        try await PixelScreen.moveToTwoX(mini, ctx)
        await ctx.sleep(0.8)
        site.app.runtime.chooseClientCertificate(site.tab)
        ctx.expectEqual(site.warning?.request.message, "\(stops) \(Site.disconnected(Site.three)) \(Site.reload)", "in the mini-window too, with all there is to lose")
        await ctx.sleep(0.8)
        ctx.capture(mini, "certificate-warning-mini-window")
        site.goOnPastWarning()
        try await ctx.waitUntil("then the card there", timeout: 20) { Self.modal(in: mini.contentView) != nil }
      }

      s.test("chromium: Change asks first when a WebKit page sent the same server a certificate", timeout: 120, requires: web) { ctx in
        let site = try await Self.open(ctx, 18, engine: .webkit), url = try Self.url(ctx, 18)
        try await site.asks("the first load")
        try site.answer(1)
        try await site.says("Signed in as Alex Rivera (Admin)", "chosen in WebKit")
        try await Self.others(ctx, ["mail.example.com", "docs.example.org", "chat.example.net"])
        DRMRouteMatcher.e2eHosts.remove("localhost:\(url.port ?? 0)")
        site.app.runtime.switchEngine(site.tab, to: .chromium, url: url)
        if await ctx.poll(timeout: 5, { (site.tab.liveState.loadState.error?.code).map { (-299 ... -200).contains($0) } == true }) {
          site.app.runtime.continuePastCertificate(site.tab, url: url)
        }
        try await site.says("Signed in as Alex Rivera (Admin)", "the same answer in Chromium")
        ctx.expectEqual(site.app.runtime.browser(for: site.tab)?.pageEngine, .chromium, "a Chromium page now")
        site.app.runtime.chooseClientCertificate(site.tab)
        ctx.expectEqual(site.warning?.request.message, Site.disconnected(Site.three, every: "every"), "it asks, about the WebKit pages, not itself")
        await ctx.sleep(0.8)
        ctx.capture(site.w, "certificate-warning-chromium-light")
        site.goOnPastWarning()
        try await site.asks("Change")
        ctx.expect(site.warning == nil, "asked once")
      }

      s.test("webkit: Change in a Peek asks over the Peek", timeout: 90, requires: web) { ctx in
        let site = try await Self.open(ctx, 42, engine: .webkit, path: "/?p=1"), url = try Self.url(ctx, 17)
        DRMRouteMatcher.e2eHosts.insert("localhost:\(url.port ?? 0)")
        let page = try ctx.unwrap(site.app.runtime.browser(for: site.tab), "its page")
        // As WebKit asks for a ⌘⌥-click: a real one needs the app in front.
        let held = site.app.runtime.linkClickModifiers
        site.app.runtime.linkClickModifiers = { [.command, .option] }
        ctx.onCleanup { site.app.runtime.linkClickModifiers = held }
        DRMRouteMatcher.e2eHosts.insert("mail.example.com")
        ctx.onCleanup { DRMRouteMatcher.e2eHosts.remove("mail.example.com") }
        try await Self.show(ctx, "mail.example.com", in: page)
        try await Self.others(ctx, ["docs.example.org", "chat.example.net"])
        ctx.expect(page.delegate?.browser(page, opensLinkInNewPage: url, disposition: .newBackgroundTab) == true, "Dew opens it")
        try await ctx.waitUntil("Peek shows", timeout: 10) { site.app.runtime.livePeek(of: site.tab) != nil }
        let peek = try ctx.unwrap(site.app.runtime.livePeek(of: site.tab), "the Peek")
        ctx.expectEqual(peek.pageEngine, .webkit, "a WebKit Peek")
        try await ctx.waitUntil("the Peek's server asks, its card drawn", timeout: 20) { site.card != nil && Self.modal(in: site.w.contentView) != nil }
        try site.answer(0)
        try await ctx.waitUntil("signed in", timeout: 20) { !peek.state.isLoading && peek.state.documentURL?.port == url.port && peek.state.lastError == nil }
        site.app.runtime.chooseClientCertificate(peek)
        let asked = try ctx.unwrap(site.warning, "it asks")
        ctx.expect(asked.request.message.hasPrefix("This disconnects every other WebKit page open in this profile, not just this site: "), "the page under it too", asked.request.message)
        ctx.expect(asked.list === site.app.effects.peekModals(for: site.tab), "over the Peek, not under it")
        await ctx.sleep(0.8)
        ctx.capture(site.w, "certificate-warning-peek")
        site.goOnPastWarning()
        try await site.asks("Change")
        ctx.expect(site.app.runtime.livePeek(of: site.tab) != nil, "the Peek stays")
      }

      s.test("a mini-window has the card of its page", timeout: 90, requires: web) { ctx in
        let site = try await Self.open(ctx, 8, engine: .chromium)
        try await site.asks("the first load")
        site.app.effects.openMiniWindows(for: [site.tab])
        try await ctx.waitUntil("the card in the mini-window", timeout: 15) {
          Self.modal(in: site.app.effects.miniWindows.window(for: site.tab.id)?.contentView) != nil
        }
        let mini = try ctx.unwrap(site.app.effects.miniWindows.window(for: site.tab.id), "the mini-window")
        await ctx.sleep(0.8)
        ctx.capture(mini, "certificate-card-mini-window")
      }
    },
    E2ESuite("client-certificate-forget") { s in
      s.summary = "An engine that forgets a server's certificate answer asks again (no keychain: nothing matches)"
      for engine in PageEngine.allCases {
        // Dew relies on side effects of settings here (`forgetClientCertificates`): an engine update can end them silently.
        s.test("\(engine.rawValue): the answer is kept until it's forgotten, then the server asks again", timeout: 60, requires: [.fixtures, .realEngine]) { ctx in
          guard let origin = ctx.fixtures?.certificateAskingOrigin else { try ctx.skip("the fixture server has no https (no openssl)") }
          let url = try ctx.unwrap(URL(string: "nav/a.html", relativeTo: origin)?.absoluteURL, "the page")
          let server = try ctx.unwrap(ClientCertificateChoices.Server(profile: .shared, url: url), "its server")
          let page = try await ctx.openBrowser(nil, waitForLoad: false, foreground: false, pageEngine: engine)
          page.probe.certificateProceed = true
          @MainActor func load(_ what: String) async throws -> Int {
            let asked = page.probe.clientCertificateRequests.count, started = page.probe.mainDocumentStarts
            page.handle.load(url)
            try await ctx.waitUntil(what, timeout: 20) {
              page.probe.mainDocumentStarts > started && !page.handle.state.isLoading && page.handle.state.lastError == nil
            }
            return page.probe.clientCertificateRequests.count - asked
          }
          let first = try await load("the first load")
          ctx.expect(first > 0, "the server asks")
          ctx.expect(page.probe.clientCertificateRequests.allSatisfy { $0.certificates.isEmpty }, "nothing matches")
          // A WebKit page is asked on each new connection, and may open a few before it settles on one.
          var again = try await load("the second load")
          for _ in 0..<4 where engine == .webkit && again > 0 { again = try await load("another load") }
          ctx.expectEqual(again, 0, "not asked while the answer is kept")
          ctx.engine.forgetClientCertificates(profile: .shared, choosingFor: server)
          let third = try await load("the load after forgetting")
          ctx.expect(third > 0, "it asks again")
        }
      }
    },
    E2ESuite("client-certificate-proxy", explicitOnly: true) { s in
      s.summary = "A proxy that asks for a client certificate (PROXY=1 Tests/Fixtures/client-certificate/run.sh)"
      // Here, where the servers' self-signed certificate passes: Chromium refuses a frame's before its server asks.
      s.test("chromium: a frame's server asks over its page, by the frame's name", timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) {
        try await Self.frameAsks($0, engine: .chromium)
      }
      s.test("chromium: a page loaded ahead keeps no other page waiting on its server, and another page's answer there is its answer too", timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) {
        try await Self.aheadAnswered($0, engine: .chromium)
      }
      s.test("chromium: a page loaded ahead asks once it's opened", timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) {
        try await Self.aheadOpened($0, engine: .chromium)
      }
      s.test("a proxy asks by its own name, and the chosen certificate goes to it", timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let tree = try await ctx.workspace(d, "Proxy", tree: [("page", [])], urls: [URL(string: "http://portal.example.test/")!])
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
        try await ctx.clickRow(d, w, tree["page"])
        let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap { app.library.tab(withID: $0) }, "the page")
        let site = Site(ctx: ctx, app: app, w: w, tab: tab, engine: .chromium)
        let asked = await ctx.poll(timeout: 20) { site.card != nil }
        let said = await site.words
        ctx.expect(asked, "the card", "server: \(Self.log(43)); error \(site.error.map(String.init) ?? "none"); page \(said)")
        guard let question = site.card else { return }
        ctx.expect(question.server.isProxy, "it's the proxy's")
        ctx.expect(ClientCertificateModal.text(question.server).hasPrefix("The proxy localhost:"), "and says so")
        await ctx.sleep(0.6)
        ctx.capture(w, "certificate-card-proxy")
        try site.answer(0)
        try await site.says("Signed in as Alex Rivera", "through the proxy")
      }
    }]
  }
}
