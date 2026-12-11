#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A problem report's page errors, against a real page on a local server: its script throws, it `console.error`s an
/// email and a card number with an object, logs and warns, and loads a script that isn't there. The send sheet offers
/// its errors unticked; unticked, nothing of them goes; Show writes exactly the file that goes once ticked, and the
/// next sheet is unticked again. A private page has no row.
extension UISuites {
  func addReportPageErrorsTests(_ s: E2ESuite) {
    s.test("reports: the page in front's errors are offered unticked on the send sheet; unticked they stay, ticked page-errors.txt goes exactly as Show wrote it, with only errors, sites and masked text; the next sheet is unticked again; a private page has none",
           timeout: 180, requires: [.shellDriver, .realEngine]) { [self] ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let backend = try E2EDew.backend(ctx)
      try await E2EDew.resetMock(ctx)
      try await E2EDew.signIn(ctx, email: "errors@example.com", name: "Errors")
      try await PixelScreen.moveToTwoX(w, ctx)
      let scheme = app.preferences.colorScheme
      let show = CrashNoteFinder.show
      var shown: [URL] = []
      CrashNoteFinder.show = { url, _ in shown.append(url) }
      ctx.onCleanup {
        CrashNoteFinder.show = show
        backend.reports.drafts = [:]
        env.modals.dismiss()
        app.colorScheme = scheme
      }

      let (url, _) = try await Self.serveErrorPage(ctx)
      let t = try await ctx.workspace(d, "Shop", tree: [("page", [])], urls: [url])
      let id = try ctx.unwrap(t["page"], "page")
      try await ctx.clickRow(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "tab")
      try await ctx.waitUntil("the page loaded and threw", timeout: 20) { tab.title == "Shop" }
      await ctx.sleep(1)

      @MainActor func openSheet(_ label: String) async throws {
        backend.reports.drafts[.problem] = "The shop page shows an error."
        env.modals.present(.report(ReportRequest(kind: .problem)))
        try await ctx.waitUntil("\(label): the log row", timeout: 30) { E2EViewFrames.frame("report.includeLog", in: w) != nil }
      }
      @MainActor func send(_ n: Int) async throws -> [JSONValue] {
        let button = try ctx.unwrap(E2EViewFrames.frame("report.send", in: w), "Send")
        await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
        try await ctx.waitUntil("report \(n) reached the server", timeout: 15) {
          (try? await E2EDew.mock(ctx, "GET", "/__mock/reports"))?.array?.count == n
        }
        let sent = try ctx.unwrap(try await E2EDew.mock(ctx, "GET", "/__mock/reports").array?.last, "report \(n)")
        try await ctx.waitUntil("the sheet closed", timeout: 5) { E2EViewFrames.frame("report.send", in: w) == nil }
        return sent["attachments"].array ?? []
      }

      // Offered, unticked: Send carries none of it.
      let started = ContinuousClock.now
      try await openSheet("first sheet")
      try await ctx.waitUntil("the page's errors are offered", timeout: 10) { E2EViewFrames.frame("report.includePageErrors", in: w) != nil }
      ctx.expect(true, "the row was ready \(ContinuousClock.now - started) after the sheet opened")
      let row = try ctx.unwrap(Self.checkbox("report.includePageErrors", in: w), "the row's box")
      ctx.expect(row.state == .off, "unticked")
      ctx.expect(row.title.contains("on this page, with its site (") && row.title.contains("localhost"), "it names the site", row.title)
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        await ctx.sleep(0.8)
        ctx.capture(w, "page-errors-unticked-\(scheme.rawValue)")
      }
      app.colorScheme = .light
      await ctx.sleep(0.4)
      let first = try await send(1)
      ctx.expect(!first.contains { $0["name"].string == ReportPageErrors.fileName }, "unticked, the page's errors stayed",
                 "\(first.compactMap { $0["name"].string })")
      ctx.expect(!first.contains { ($0["text"].string ?? "").contains("Cannot read properties") }, "and nothing of them went in another file")

      // The next sheet is unticked again; Show writes the file; ticked, that file goes as it is.
      try await openSheet("second sheet")
      try await ctx.waitUntil("offered again", timeout: 10) { E2EViewFrames.frame("report.includePageErrors", in: w) != nil }
      let again = try ctx.unwrap(Self.checkbox("report.includePageErrors", in: w), "the row's box")
      ctx.expect(again.state == .off, "unticked again: a tick isn't remembered")
      let showLink = try ctx.unwrap(Self.checkbox("report.showPageErrors", in: w), "Show")
      showLink.performClick(nil)
      try await ctx.waitUntil("Show wrote the file", timeout: 3) { !shown.isEmpty }
      let shownText = try String(contentsOf: try ctx.unwrap(shown.last, "the file"), encoding: .utf8)
      _ = ctx.attach(Data(shownText.utf8), name: ReportPageErrors.fileName)
      let box = try ctx.unwrap(E2EViewFrames.frame("report.includePageErrors", in: w), "the row")
      await E2EInput.click(at: NSPoint(x: box.minX + 7, y: box.midY), in: w)
      try await ctx.waitUntil("ticked", timeout: 3) { Self.checkbox("report.includePageErrors", in: w)?.state == .on }
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        await ctx.sleep(0.8)
        ctx.capture(w, "page-errors-ticked-\(scheme.rawValue)")
      }
      app.colorScheme = .light
      await ctx.sleep(0.4)
      let second = try await send(2)
      let file = try ctx.unwrap(second.first { $0["name"].string == ReportPageErrors.fileName }, "page-errors.txt went")
      let text = file["text"].string ?? ""
      ctx.expect(text == shownText, "exactly what Show wrote", text)
      ctx.expect(file["kind"].string == "log", "as a kind every server takes")
      for kept in ["Errors on localhost", "Uncaught TypeError: Cannot read properties of undefined (reading 'items')", "Cannot read properties of undefined (reading 'items')\n   at localhost, line ",
                   "console.error: Order <number> for <email> failed [object]", "Failed to load resource", "404"] {
        ctx.expect(text.contains(kept), "it has: \(kept)", text)
      }
      for left in ["hello from the page", "careful", "jane", "4111", "missing.js", "<h1", "Shop"] {
        ctx.expect(!text.contains(left), "it hasn't: \(left)", text)
      }
      // Dew's own log (sent with it) has none of the page's words.
      let log = second.first { $0["name"].string != ReportPageErrors.fileName && $0["kind"].string == "log" }?["text"].string ?? ""
      ctx.expect(!log.isEmpty, "Dew's log went too")
      ctx.expect(!log.contains("Cannot read properties") && !log.contains("Order ") && !log.contains("jane"), "Dew's log has none of it")

      // A private page: no row.
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      ws.isPrivate = true
      defer { ws.isPrivate = false }
      try await openSheet("private page")
      await ctx.sleep(1)
      ctx.expect(E2EViewFrames.frame("report.includePageErrors", in: w) == nil, "a private page's errors are never read")
      env.modals.dismiss()
    }
  }

  /// A local page whose script throws in `render`, `console.error`s an email, a card number and an object, logs and
  /// warns, and loads a script that isn't there (404).
  @MainActor static func serveErrorPage(_ ctx: E2EContext) async throws -> (URL, Process) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-errors-\(UUID().uuidString.prefix(6))")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    ctx.onCleanup { try? FileManager.default.removeItem(at: folder) }
    try """
    <!doctype html><title>Shop</title><h1 style='font:600 32px -apple-system;margin:48px'>Shop</h1>
    <script src="/missing.js"></script>
    <script>
    console.log('hello from the page');
    console.warn('careful');
    console.error('Order 4111 1111 1111 1111 for jane.doe@example.com failed', {email: 'jane.doe@example.com'});
    </script>
    <script>
    function render() { const cart = undefined; return cart.items }
    render()
    </script>
    """.write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    let port = try ctx.unwrap(freePort(), "a free port")
    let server = Process()
    server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    server.arguments = ["-m", "http.server", String(port), "--bind", "127.0.0.1"]
    server.currentDirectoryURL = folder
    server.standardOutput = FileHandle.nullDevice
    server.standardError = FileHandle.nullDevice
    try server.run()
    ctx.onCleanup { server.terminate() }
    try await ctx.waitUntil("the server listens", timeout: 20, poll: 0.2) { PortProbe.isListening(port: port) }
    return (try ctx.unwrap(URL(string: "http://localhost:\(port)/"), "url"), server)
  }

  /// The button (a checkbox, a link) tagged `id`, in `window` or a window of its own (the modal layer's).
  @MainActor static func checkbox(_ id: String, in window: NSWindow) -> NSButton? {
    func find(_ view: NSView) -> NSButton? {
      if let button = view as? NSButton, button.accessibilityIdentifier() == id { return button }
      for sub in view.subviews { if let found = find(sub) { return found } }
      return nil
    }
    return ([window] + NSApp.windows).lazy.compactMap { $0.contentView.flatMap(find) }.first
  }
}
