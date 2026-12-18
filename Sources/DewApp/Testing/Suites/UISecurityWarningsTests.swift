#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Chromium's security warnings for a whole page are Dew's (Chromium patch 0104), never Chrome's own warning page, its
/// title in the tab, or its safety tip bubble: a form on a secure page sent to an insecure address ("This form isn't
/// secure": Go back, Send anyway) and a lookalike site ("This isn't google.com": Open google.com, Continue to site; "This
/// site may be fake" with no site to suggest). Their buttons are Chromium's own: Send anyway sends the form this once, and
/// the next one asks again; Continue to site lets a lookalike through until Dew quits. Without the patch, each is the
/// plain -20 card, and still no Chrome window: the tests check that, then ENV.
///
/// The form test uses public sites (example.com over https, sending to neverssl.com over http; a local http address
/// counts as secure, so Chromium doesn't warn there): without the internet it doesn't run. The lookalike test is two
/// launches on one profile (`scripts/run-e2e.sh security-warnings-lookalike`, explicit only), since Chromium checks for
/// lookalikes only with its Safety Tips list, which a new profile gets from its component updater some minutes later:
/// - security-warning-lookalike-seed puts an empty list (no allowlists: Chromium's own rules alone) in the engine's
///   folder, which the next launch loads a few seconds after it starts;
/// - security-warning-lookalike-check, with lookalike names sent to the fixture server (`--host-resolver-rules`, from
///   run-e2e.sh), opens them: the warnings, their buttons, and a site let through staying let through.
extension UISuites {
  func addSecurityWarningTests(_ s: E2ESuite) {
    s.test("security warnings: a form sent from a secure page to an insecure address shows Dew's warning and no Chrome page or title; Send anyway sends it once and the next asks again; Go back returns to the form's page",
           timeout: 240, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let securePage = try ctx.unwrap(URL(string: "https://example.com/"), "a secure page")
      let insecure = try ctx.unwrap(URL(string: "http://neverssl.com/"), "an insecure address")
      guard await SecurityWarningE2E.online(securePage) else { try ctx.envBlocked("example.com unreachable (no internet)") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Insecure form", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
      let main = try ctx.unwrap(UUID(uuidString: tree["main"]).flatMap { app.library.tab(withID: $0) }, "main tab")
      try await ctx.clickRow(d, w, tree["main"])
      _ = try await ctx.readyBrowser(d, w, tree["main"])

      /// The secure page, then a form on it sent to the insecure address (`method`), and the load's end.
      @MainActor func submit(_ method: String, label: String) async throws {
        app.runtime.navigate(main, to: securePage)
        try await ctx.waitUntil("\(label): the secure page", timeout: 30) {
          let state = app.runtime.browser(for: main)?.state
          return state?.isLoading == false && state?.documentURL?.host() == securePage.host() && main.liveState.loadState.error == nil
        }
        let browser = try ctx.unwrap(app.runtime.browser(for: main), "\(label) browser")
        let form = "(() => { const f = document.createElement('form'); f.method = \(ctx.jsString(method)); "
          + "f.action = \(ctx.jsString(insecure.absoluteString)); const i = document.createElement('input'); "
          + "i.name = 'q'; i.value = 'dew'; f.appendChild(i); document.body.appendChild(f); f.submit(); return 'sent' })()"
        _ = try await ctx.js(browser, form, userGesture: true)
        try await ctx.waitUntil("\(label): the form's load ended", timeout: 30) {
          let state = app.runtime.browser(for: main)?.state
          return state?.isLoading == false && (main.liveState.loadState.error != nil || state?.documentURL?.host() == insecure.host())
        }
        await ctx.sleep(1)  // a Chrome window would show by now
      }

      try await submit("post", label: "post")
      guard DewEngineCore.securityWarningsAskEmbedderSupported() else {
        SecurityWarningE2E.expectStock(ctx, app, main, w, label: "insecure-form-stock")
        try ctx.envBlocked("this engine doesn't ask Dew about security warnings (no Chromium patch 0104)")
      }
      try await SecurityWarningE2E.expectWarning(ctx, app, main, w, kind: .insecureForm, at: insecure, title: "This form isn't secure",
                                       action: "Go back", proceed: .sendAnyway, label: "insecure-form-post")
      try await E2EWindowHelpers.click(ctx, "content.errorPage.proceed", in: w)  // Send anyway
      try await ctx.waitUntil("Send anyway: the form went to the insecure address", timeout: 30) {
        let state = app.runtime.browser(for: main)?.state
        return state?.isLoading == false && main.liveState.loadState.error == nil && state?.documentURL?.host() == insecure.host()
      }

      // Not remembered: the next form asks again (a GET this time), and Go back returns to the form's page.
      try await submit("get", label: "get")
      try await SecurityWarningE2E.expectWarning(ctx, app, main, w, kind: .insecureForm, at: insecure, title: "This form isn't secure",
                                       action: "Go back", proceed: .sendAnyway, label: "insecure-form-get")
      try await E2EWindowHelpers.click(ctx, "content.errorPage.action", in: w)  // Go back
      try await ctx.waitUntil("Go back: the form's page", timeout: 30) {
        let state = app.runtime.browser(for: main)?.state
        return state?.isLoading == false && main.liveState.loadState.error == nil && state?.documentURL?.host() == securePage.host()
      }
    }
  }
}

final class SecurityWarningE2ESuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [
      E2ESuite("security-warning-lookalike-seed", explicitOnly: true) { s in
        s.test("an empty Safety Tips list in the engine's folder, for the next launch", timeout: 60, requires: [.realEngine]) { ctx in
          let options = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.options, "launch options")
          let folder = EngineWiring.engineRoot(options).appendingPathComponent("SafetyTips/\(SecurityWarningE2E.listVersion)")
          try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
          let manifest = #"{"manifest_version": 2, "name": "safetyTips", "version": "\#(SecurityWarningE2E.listVersion)"}"#
          try Data(manifest.utf8).write(to: folder.appendingPathComponent("manifest.json"))
          try Data().write(to: folder.appendingPathComponent("safety_tips.pb"))  // an empty config: Chromium's rules alone
          ctx.expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("safety_tips.pb").path), "the list is in place")
        }
      },
      E2ESuite("security-warning-lookalike-check", explicitOnly: true) { s in
        s.test("lookalike sites show Dew's warning and no Chrome page, title or bubble; Open google.com goes there; Continue to site lets the site through, and it stays let through",
               timeout: 300, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
          let (d, w) = try await ctx.shell()
          let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
          let tree = try await ctx.workspace(d, "Lookalike", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
          let main = try ctx.unwrap(UUID(uuidString: tree["main"]).flatMap { app.library.tab(withID: $0) }, "main tab")
          try await ctx.clickRow(d, w, tree["main"])
          _ = try await ctx.readyBrowser(d, w, tree["main"])
          let port = try ctx.unwrap(try ctx.fixture("/nav/a.html").port, "fixture port")
          @MainActor func address(_ host: String, _ path: String = "/nav/a.html") throws -> URL {
            try ctx.unwrap(URL(string: "http://\(host):\(port)\(path)"), host)
          }
          @MainActor func open(_ url: URL, label: String) async throws {
            app.runtime.navigate(main, to: url)
            try await ctx.waitUntil("\(label): the load ended", timeout: 30) {
              let state = app.runtime.browser(for: main)?.state
              return state?.isLoading == false && (main.liveState.loadState.error != nil || state?.documentURL?.host() == url.host())
            }
            await ctx.sleep(1)
          }
          let embedding = try address(SecurityWarningE2E.embeddingHost)
          let patched = DewEngineCore.securityWarningsAskEmbedderSupported()

          // Chromium loads its list a few seconds after it starts, and lets every site through until then. A name of its own
          // for that: a site visited again and again counts as one the person uses, which is never warned about.
          var warned = false
          for round in 1...20 where !warned {
            try await open(try address(SecurityWarningE2E.warmUpHost, "/nav/c.html?round=\(round)"), label: "first-\(round)")
            warned = main.liveState.loadState.error != nil
            if !warned { await ctx.sleep(3) }
          }
          ctx.expect(warned, "Chromium checks for lookalikes once its list is loaded (did the seed launch run on this profile?)")
          guard patched else {
            SecurityWarningE2E.expectStock(ctx, app, main, w, label: "lookalike-stock")
            try ctx.envBlocked("this engine doesn't ask Dew about security warnings (no Chromium patch 0104)")
          }

          // A site with google.com in its name: Open google.com goes there, in its place.
          try await open(embedding, label: "embedding")
          try await SecurityWarningE2E.expectWarning(ctx, app, main, w, kind: .lookalike, at: embedding, title: "This isn't google.com",
                                           action: "Open google.com", proceed: .continueToSite, label: "lookalike-embedding")
          try await E2EWindowHelpers.click(ctx, "content.errorPage.action", in: w)  // Open google.com
          // Chromium suggests the site at the lookalike's own scheme and port, which run-e2e.sh sends to the fixture server.
          try await ctx.waitUntil("Open google.com: google.com in its place", timeout: 30) {
            let state = app.runtime.browser(for: main)?.state
            return state?.isLoading == false && main.liveState.loadState.error == nil && state?.documentURL?.host() == "google.com"
          }

          // gοοgle.com in Greek letters: Continue to site lets it through, and it stays let through.
          let idn = try address(SecurityWarningE2E.idnHost)
          try await open(idn, label: "idn")
          try await SecurityWarningE2E.expectWarning(ctx, app, main, w, kind: .lookalike, at: idn, title: "This isn't google.com",
                                           action: "Open google.com", proceed: .continueToSite, label: "lookalike-idn")
          try await E2EWindowHelpers.click(ctx, "content.errorPage.proceed", in: w)  // Continue to site
          try await ctx.waitUntil("Continue to site: the site", timeout: 30) {
            let state = app.runtime.browser(for: main)?.state
            return state?.isLoading == false && main.liveState.loadState.error == nil && state?.documentURL?.host() == idn.host()
          }
          try await open(try address(SecurityWarningE2E.idnHost, "/nav/b.html"), label: "idn-again")
          ctx.expectEqual(main.liveState.loadState.error?.code, nil, "let through: no warning on its next page")
          ctx.expectEqual(app.runtime.browser(for: main)?.state.documentURL?.path(), "/nav/b.html", "its next page")

          // Letters from two scripts, like no site in particular: no site to suggest, so Go back.
          let mixed = try address(SecurityWarningE2E.mixedScriptHost)
          try await open(mixed, label: "mixed")
          try await SecurityWarningE2E.expectWarning(ctx, app, main, w, kind: .lookalike, at: mixed, title: "This site may be fake",
                                           action: "Go back", proceed: .continueToSite, label: "lookalike-mixed")
          try await E2EWindowHelpers.click(ctx, "content.errorPage.action", in: w)  // Go back
          try await ctx.waitUntil("Go back: the page before", timeout: 30) {
            let state = app.runtime.browser(for: main)?.state
            return state?.isLoading == false && main.liveState.loadState.error == nil && state?.documentURL?.host() == idn.host()
          }
        }
      },
    ]
  }
}

@MainActor
enum SecurityWarningE2E {
  /// The names run-e2e.sh sends to the fixture server (`security-warnings-lookalike`): google.com itself (where Open
  /// google.com goes), google.com in other
  /// sites' names (one to wait for the list with); gοοgle.com with Greek omicrons; dеwtest.com with a Cyrillic е (two
  /// scripts, like no known site).
  static let warmUpHost = "google.com.dew-warm-up.net"
  static let embeddingHost = "google.com.dew-lookalike.net"
  static let idnHost = "xn--ggle-0nda.com"
  static let mixedScriptHost = "xn--dwtest-3of.com"
  /// The seeded list's version (its folder's name and its manifest's).
  static let listVersion = "1"

  /// Whether `site` answers (the app's own requests can't use http), so a run without the internet says so instead of
  /// failing.
  nonisolated static func online(_ site: URL) async -> Bool {
    var request = URLRequest(url: site, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
    request.httpMethod = "HEAD"
    guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
    return (response as? HTTPURLResponse)?.statusCode != nil
  }

  /// The tab shows Dew's warning (`kind`) for `url`: its card with `title` and its two buttons, the address bar at
  /// `url` with its host for a title (never Chrome's), and no Chrome window. Captured as `label` (and light and dark in
  /// a shots run).
  static func expectWarning(_ ctx: E2EContext, _ app: AppState, _ tab: BrowserTab, _ w: NSWindow, kind: SecurityWarning.Kind,
                            at url: URL, title: String, action: String, proceed: ErrorPageContent.Action,
                            label: String) async throws {
    let state = app.runtime.browser(for: tab)?.state
    let error = tab.liveState.loadState.error
    let chrome = HttpOnlySiteE2E.chromeWindows()
    ctx.log("\(label): address \(state?.url?.absoluteString ?? "nil"), title '\(state?.title ?? "")', "
              + "error \(error.map { "\($0.code) at \($0.failedURL?.absoluteString ?? "nil") warning \(String(describing: $0.securityWarning))" } ?? "none"), "
              + "Chrome windows \(chrome.map { "\(NSStringFromClass(type(of: $0))) \(NSStringFromRect($0.frame))" })")
    ctx.capture(w, "security-warning-\(label)")
    ctx.expect(chrome.isEmpty, "\(label): no Chrome window", "\(chrome.count) shown")
    ctx.expectEqual(error?.code, -20, "\(label): the page was turned away")
    ctx.expectEqual(error?.securityWarning?.kind, kind, "\(label): Dew's warning for it")
    ctx.expectEqual(error?.failedURL?.host(), url.host(), "\(label): at the address")
    ctx.expectEqual(state?.url?.host(), url.host(), "\(label): the address bar shows it")
    ctx.expectEqual(state?.title, url.host(), "\(label): its host for a title, not Chrome's")
    let content = error.flatMap {
      ErrorPageContent.make(code: $0.code, url: $0.failedURL, canGoBack: app.runtime.canGoBack(tab), seed: 1,
                            securityWarning: $0.securityWarning)
    }
    ctx.expectEqual(content?.title, title, "\(label): its title")
    ctx.expectEqual(content?.actionTitle, action, "\(label): its button")
    ctx.expectEqual(content?.proceed, proceed, "\(label): its way past")
    ctx.expect(E2EViewFrames.frame("content.errorPage.proceed", in: w) != nil, "\(label): the way past is on the card")
    try await E2EWindowHelpers.captureBothAppearances(ctx, w, "security-warning-\(label)")
  }

  /// An engine without patch 0104: the plain -20 card, and no Chrome window either.
  static func expectStock(_ ctx: E2EContext, _ app: AppState, _ tab: BrowserTab, _ w: NSWindow, label: String) {
    let error = tab.liveState.loadState.error
    let chrome = HttpOnlySiteE2E.chromeWindows()
    ctx.log("\(label): error \(error.map { "\($0.code) at \($0.failedURL?.absoluteString ?? "nil")" } ?? "none"), "
              + "Chrome windows \(chrome.count)")
    ctx.capture(w, "security-warning-\(label)")
    ctx.expect(chrome.isEmpty, "\(label): no Chrome window", "\(chrome.count) shown")
    ctx.expectEqual(error?.code, -20, "\(label): Dew's card for the block")
    ctx.expect(error?.securityWarning == nil, "\(label): not Dew's warning")
  }
}
