#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine
import WebKit

/// A WebKit page's prompts (WebKit routing; `WebKitPrompts.swift`) go through the contract a Chromium page's use: the
/// `engine` suite's checks for location, camera and microphone, screen sharing, file uploads, HTTP sign-in and other
/// apps' links, here on a WebKit page made by the app's engine, against the fixture server. Then each card Dew shows for
/// them over a WebKit page in the app, captured. `scripts/run-e2e.sh webkit-prompts` (explicit only). The certificate
/// checks use the fixture server's self-signed origin (`badCertOrigin`, else badssl.com's self-signed host); the HSTS
/// one needs the internet (badssl.com): without it it doesn't run (ENV).
final class WebKitPromptsE2ESuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("webkit-prompts", explicitOnly: true) { s in
      s.summary = "A WebKit page's prompts: location, camera and microphone, screen sharing, file uploads, HTTP sign-in, certificate errors and other apps' links, as a Chromium page's"
      let web: Set<E2ERequirement> = [.fixtures, .realEngine]

      s.test("location: asked through requestsPermission with Allow this time; Don't allow refuses; kept answers are Chromium's site settings, both ways",
             timeout: 120, requires: web) { ctx in
        let site = try ctx.fixture("/")
        try ctx.forgetSitePermissions([.geolocation])
        ctx.onCleanup { try? ctx.forgetSitePermissions([.geolocation]) }
        let br = try await Self.webKitPage(ctx, "/nav/a.html")
        let locate = "new Promise(r => navigator.geolocation.getCurrentPosition(() => r('position'), e => r('error' + e.code), {timeout: 8000}))"
        // Each step on a new document: WebKit keeps a document's answer for itself.
        @MainActor func locateInNewDocument() async throws -> String? {
          try await Self.reload(ctx, br)
          return try await ctx.js(br.handle, locate).string
        }

        br.probe.permissionDecision = { _ in .deny }
        ctx.expectEqual(try await ctx.js(br.handle, locate).string, "error1", "Don't allow: PERMISSION_DENIED")
        ctx.expectEqual(br.probe.permissionRequests.map(\.kinds), [[.geolocation]], "asked once, for location")
        ctx.expectEqual(br.probe.permissionRequests.first?.origin?.host, site.host, "named by the page's site")
        ctx.expectEqual(br.probe.allowOnceOffered, [true], "Allow this time offered, as on a Chromium page")

        // Allow this time: not asked again on the site, asked again after leaving it.
        br.probe.permissionDecision = { _ in .allow }
        let once = try await locateInNewDocument()
        ctx.expectEqual(br.probe.permissionRequests.count, 2, "Don't allow without Remember: asked again")
        ctx.expect(once != "error1", "allowed this time: not refused", once ?? "nil")
        ctx.log("allowed: \(once ?? "nil") (error2: this Mac has no location)")
        _ = try await locateInNewDocument()
        ctx.expectEqual(br.probe.permissionRequests.count, 2, "not asked again during the visit")
        ctx.expect(ctx.engine.contentSetting(.geolocation, origin: site, profile: .shared) != .allow, "nothing kept for the site")
        let other = try ctx.unwrap(ctx.fixtures, "fixtures").url("/nav/b.html", alt: true)
        br.handle.load(other)
        try await ctx.waitForLoad(br, url: other)
        let back = try ctx.fixture("/nav/a.html")
        br.handle.load(back)
        try await ctx.waitForLoad(br, url: back)
        // Remembered this time: Chromium's setting for the site, and not asked again.
        br.probe.remembers = true
        _ = try await ctx.js(br.handle, locate)
        ctx.expectEqual(br.probe.permissionRequests.count, 3, "asked again once the visit ended")
        ctx.expectEqual(ctx.engine.contentSetting(.geolocation, origin: site, profile: .shared), .allow, "kept as Chromium's site setting")
        ctx.expect(try await locateInNewDocument() != "error1", "a kept Allow answers")
        ctx.expectEqual(br.probe.permissionRequests.count, 3, "without asking")
        // Website settings (Chromium's) say Never: refused without asking.
        ctx.engine.setContentSetting(.geolocation, origin: site, value: .block, profile: .shared)
        ctx.expectEqual(try await locateInNewDocument(), "error1", "Never: refused")
        ctx.expectEqual(br.probe.permissionRequests.count, 3, "without asking")
      }

      s.test("a page that starts loading another site and asks meanwhile: asked as itself; the other site's kept Allow never answers it",
             timeout: 60, requires: web) { ctx in
        let f = try ctx.unwrap(ctx.fixtures, "fixtures")
        let site = try ctx.fixture("/"), other = f.url("/", alt: true)
        try ctx.forgetSitePermissions([.geolocation])
        ctx.engine.setContentSetting(.geolocation, origin: other, value: .default, profile: .shared)
        ctx.onCleanup {
          try? ctx.forgetSitePermissions([.geolocation])
          ctx.engine.setContentSetting(.geolocation, origin: other, value: .default, profile: .shared)
        }
        // The other site has a kept Allow (Website settings, or an answer on a Chromium page).
        ctx.engine.setContentSetting(.geolocation, origin: other, value: .allow, profile: .shared)
        let br = try await Self.webKitPage(ctx, "/nav/a.html")
        br.probe.permissionDecision = { _ in .deny }
        // A load of the other site that the server holds: WebKit's address is the other site's while this page runs.
        let slow = f.url("/slow", ["ms": "15000"], alt: true)
        _ = try await ctx.js(br.handle, "(() => { location.href = \(WebKitRoutingE2ESuites.quoted(slow.absoluteString)); return true })()")
        // (The fixtures' other site may share the host on another port: whole origins are compared.)
        @MainActor func origin(_ url: URL?) -> URL? { WebKitSiteDecisions.origin(of: url) }
        try await ctx.waitUntil("the other site's load under way", timeout: 10) { origin(br.state.url) == origin(other) }
        ctx.onCleanup { br.handle.stopLoading() }
        let locate = "new Promise(r => navigator.geolocation.getCurrentPosition(() => r('position'), e => r('error' + e.code), {timeout: 8000}))"
        let page = br.handle as? WebKitBrowserHandle
        ctx.log("asking with WebKit's address \(page?.webView.url?.absoluteString ?? "nil"), committed \(br.state.documentURL?.absoluteString ?? "nil"), loading \(br.state.isLoading); the other site's setting \(ctx.engine.contentSetting(.geolocation, origin: other, profile: .shared))")
        let answer = try await ctx.js(br.handle, locate).string
        ctx.log("answered \(answer ?? "nil"), asked \(br.probe.permissionRequests.count)×, WebKit's address then \(page?.webView.url?.absoluteString ?? "nil")")
        ctx.expectEqual(answer, "error1", "asked and refused, not granted by the other site's Allow")
        ctx.expectEqual(br.probe.permissionRequests.count, 1, "the person was asked")
        ctx.expectEqual(origin(br.probe.permissionRequests.first?.origin), origin(site), "named by the page that asked")
        ctx.expect(origin(br.state.documentURL) == origin(site), "still the page that asked", br.state.documentURL?.absoluteString)
      }

      s.test("camera and microphone: asked through requestsMediaCapture; Don't allow → NotAllowedError; allowed → live tracks, kept for the site",
             timeout: 120, requires: web) { ctx in
        let site = try ctx.fixture("/")
        WebKitBrowserEngine.usesMockCaptureDevices = true
        ctx.onCleanup { WebKitBrowserEngine.usesMockCaptureDevices = false }
        try ctx.forgetMediaPermission()
        ctx.onCleanup { try? ctx.forgetMediaPermission() }
        let br = try await Self.webKitPage(ctx, "/nav/a.html")
        let call = "navigator.mediaDevices.getUserMedia({video: true, audio: true}).then(s => { const k = s.getTracks().map(t => t.kind + ':' + t.readyState).sort().join(','); s.getTracks().forEach(t => t.stop()); return k }, e => e.name)"
        @MainActor func callInNewDocument() async throws -> String? {
          try await Self.reload(ctx, br)
          return try await ctx.js(br.handle, call).string
        }

        br.probe.mediaDecision = { _ in [] }
        ctx.expectEqual(try await ctx.js(br.handle, call).string, "NotAllowedError", "Don't allow")
        ctx.expectEqual(br.probe.mediaRequests.map(\.kinds), [[.camera, .microphone]], "one question for both")
        ctx.expectEqual(br.probe.mediaRequests.first?.origin?.host, site.host, "named by the page's site")
        ctx.expectEqual(br.probe.allowOnceOffered, [true], "Allow this time offered, as on a Chromium page")

        br.probe.mediaDecision = { $0 }
        br.probe.remembers = true
        ctx.expectEqual(try await callInNewDocument(), "audio:live,video:live", "allowed: live tracks")
        ctx.expectEqual(br.probe.mediaRequests.count, 2, "asked again")
        ctx.expectEqual(ctx.engine.contentSetting(.camera, origin: site, profile: .shared), .allow, "camera kept as Chromium's site setting")
        ctx.expectEqual(ctx.engine.contentSetting(.microphone, origin: site, profile: .shared), .allow, "microphone too")
        ctx.expectEqual(try await callInNewDocument(), "audio:live,video:live", "on a new document")
        ctx.expectEqual(br.probe.mediaRequests.count, 2, "not asked again")
        // The camera blocked in Website settings: refused without asking.
        ctx.engine.setContentSetting(.camera, origin: site, value: .block, profile: .shared)
        ctx.expectEqual(try await callInNewDocument(), "NotAllowedError", "Never for the camera")
        ctx.expectEqual(br.probe.mediaRequests.count, 2, "without asking")
      }

      s.test("screen sharing: asked every time through requestsMediaCapture (the picker without pages); Don't allow → NotAllowedError; allowed → a screen track; A window → a window track",
             timeout: 90, requires: web) { ctx in
        WebKitBrowserEngine.usesMockCaptureDevices = true
        ctx.onCleanup { WebKitBrowserEngine.usesMockCaptureDevices = false }
        let br = try await Self.webKitPage(ctx, "/nav/a.html")
        let share = "navigator.mediaDevices.getDisplayMedia({video: true}).then(s => { const k = s.getVideoTracks().length + ':' + s.getVideoTracks()[0].readyState; s.getTracks().forEach(t => t.stop()); return k }, e => e.name)"
        guard try await ctx.js(br.handle, "!!(navigator.mediaDevices && navigator.mediaDevices.getDisplayMedia)").bool == true else {
          try ctx.envBlocked("this Mac's WebKit has no getDisplayMedia")
        }
        br.probe.mediaDecision = { _ in [] }
        ctx.expectEqual(try await ctx.js(br.handle, share).string, "NotAllowedError", "Don't allow")
        ctx.expectEqual(br.probe.mediaRequests.map(\.kinds), [[.screenVideo]], "asked about the screen")
        ctx.expectEqual(br.probe.allowOnceOffered, [false], "asked every time (no Allow this time)")
        // Dew's picker without pages (WebKit can't share a Chromium page); no sound asked, so no sound row.
        let offer = br.probe.screenShareOffers.first ?? nil
        ctx.expect(offer?.offersPages == false && offer?.sharesMacSound == false, "the picker without pages",
                   String(describing: offer))
        br.probe.mediaDecision = { $0 }
        try await Self.reload(ctx, br)
        ctx.expectEqual(try await ctx.js(br.handle, share).string, "1:live", "allowed: a screen track")
        ctx.expectEqual(br.probe.mediaRequests.count, 2, "asked again")
        // A window picked in it: WebKit's window prompt (macOS asks which; the mock devices give one).
        br.probe.screenShareChoice = .window
        try await Self.reload(ctx, br)
        ctx.expectEqual(try await ctx.js(br.handle, share).string, "1:live", "A window: a window track")
        // Asked with system audio: the card says the Mac's sound goes too (WebKit's answer has no sound of its own).
        let withSound = "navigator.mediaDevices.getDisplayMedia({video: true, audio: true}).then(s => { s.getTracks().forEach(t => t.stop()); return 'ok' }, e => e.name)"
        try await Self.reload(ctx, br)
        ctx.log("with audio: \(try await ctx.js(br.handle, withSound).string ?? "nil")")
        let soundOffer = br.probe.screenShareOffers.last ?? nil
        ctx.expectEqual(soundOffer?.sharesMacSound, br.probe.mediaRequests.last?.kinds.contains(.screenAudio),
                        "the Mac's sound note exactly when WebKit asks for system audio")
      }

      s.test("file uploads: <input type=file> asks requestsFileChooser; the page gets the chosen file, or nothing when canceled",
             timeout: 60, requires: web) { ctx in
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-upload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        ctx.onCleanup { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("upload.txt")
        try Data("dew upload".utf8).write(to: file)
        let br = try await Self.webKitPage(ctx, "/nav/a.html")
        let pick = """
          new Promise(r => { const i = document.createElement('input'); i.type = 'file'; document.body.appendChild(i);
            i.addEventListener('change', async () => r(i.files.length ? i.files[0].name + ':' + await i.files[0].text() : 'none'));
            i.addEventListener('cancel', () => r('canceled')); i.click() })
          """
        br.probe.fileChooserAnswer = [file]
        ctx.expectEqual(try await ctx.js(br.handle, pick).string, "upload.txt:dew upload", "the chosen file, readable")
        ctx.expectEqual(br.probe.fileChooserRequests, 1, "asked once")
        br.probe.fileChooserAnswer = nil
        ctx.expectEqual(try await ctx.js(br.handle, pick).string, "canceled", "canceled: no file")
      }

      s.test("HTTP sign-in: requestsHTTPAuth with the realm; credentials sign in, Cancel shows the server's page", timeout: 60, requires: web) { ctx in
        // Private profiles: WebKit keeps a session's credential, which would answer the next sign-in in that profile.
        let br = try await Self.webKitPage(ctx, "/nav/a.html", profile: .incognito(id: "webkit-prompts-auth-in"))
        br.probe.httpAuthCredentials = ("dew", "os")
        let url = try ctx.fixture("/auth/basic", ["user": "dew", "pass": "os"])
        br.handle.load(url)
        try await ctx.waitUntil("signed in", timeout: 15) { br.state.title == "Authorized" }
        ctx.expect(br.probe.authRequests.contains { $0.realm == "Dew E2E" && $0.origin?.host == url.host }, "asked with the realm and site",
                   "\(br.probe.authRequests)")

        let other = try await Self.webKitPage(ctx, "/nav/a.html", profile: .incognito(id: "webkit-prompts-auth"))
        other.probe.httpAuthCredentials = nil
        other.handle.load(url)
        try await ctx.waitUntil("asked", timeout: 15) { !other.probe.authRequests.isEmpty }
        try await ctx.waitUntil("the server's page", timeout: 15) { !other.state.isLoading && other.state.url?.path == "/auth/basic" }
        ctx.expect(other.state.title != "Authorized", "Cancel: not signed in", other.state.title)
      }

      s.test("other apps' links: a mailto: link asks requestsExternalProtocol (a click, with its gesture); the page stays", timeout: 60,
             requires: web) { ctx in
        let page = try ctx.fixture("/nav/a.html")
        let br = try await Self.webKitPage(ctx, "/nav/a.html")
        _ = try await ctx.js(br.handle, "(() => { const a = document.createElement('a'); a.id = 'mail'; a.href = 'mailto:someone@example.com'; a.textContent = 'Mail'; a.style.cssText = 'display:block;font-size:40px'; document.body.prepend(a); return true })()")
        // A click from the page's script (WebKit gives it a user gesture): a real click into a window that isn't key is
        // taken by AppKit for the window.
        _ = try await ctx.js(br.handle, "document.getElementById('mail').click()")
        try await ctx.waitUntil("asked", timeout: 10) { !br.probe.externalProtocolRequests.isEmpty }
        ctx.expectEqual(br.probe.externalProtocolRequests.first?.absoluteString, "mailto:someone@example.com", "the link")
        _ = try await ctx.js(br.handle, "location.href = 'zoommtg://zoom.us/join?confno=1'")
        try await ctx.waitUntil("asked again", timeout: 10) { br.probe.externalProtocolRequests.count == 2 }
        await ctx.sleep(0.3)
        ctx.expectEqual(br.state.url?.path, page.path, "the page stays")
        ctx.expect(br.state.lastError == nil, "no error card")
      }

      s.test("certificate errors: requestsCertificateDecision first; no is the warning at the failed address (reload asks again, Back leaves it for the page that was there); Continue anyway loads the page; in the app, on both engines, the warning with no card, Go back, its history menu, a mini-window's (the page under it hidden), a Peek's, dew dialog, a first load's Continue anyway",
             timeout: 300, requires: web.union([.shellDriver])) { ctx in
        // The fixture's own (self-signed, on this Mac): badssl.com resets connections from the test Macs.
        let url = ctx.fixtures?.badCertOrigin ?? URL(string: "https://self-signed.badssl.com/")!
        let back = try await Self.webKitPage(ctx, "/nav/a.html")
        back.probe.certificateProceed = false
        back.handle.load(url)
        try await ctx.waitUntil("asked or failed", timeout: 30) { !back.probe.certificateRequests.isEmpty || back.state.lastError != nil }
        guard !back.probe.certificateRequests.isEmpty else {
          try ctx.envBlocked("\(url.host() ?? "?") unreachable: \(back.state.lastError?.description ?? "?")")
        }
        ctx.expectEqual(back.probe.certificateRequests.first?.code, -202, "ERR_CERT_AUTHORITY_INVALID")
        ctx.expectEqual(back.probe.certificateRequests.first?.url?.host, url.host, "for the page's address")
        // No: the warning, at its address (the load never committed: the page is under it), nothing forward.
        try await ctx.waitUntil("no: the warning at its address", timeout: 10) {
          back.state.lastError.map { ErrorPageContent.NetError.certErrors.contains($0.code) } == true && back.state.url?.host() == url.host()
        }
        ctx.expect(back.state.canGoBack, "Back leaves the warning")
        ctx.expect(!back.state.canGoForward, "nothing forward over it")
        back.handle.reload(ignoringCache: false)
        try await ctx.waitUntil("reload over the warning asks for its address again", timeout: 30) {
          back.probe.certificateRequests.count == 2 && back.state.lastError != nil && !back.state.isLoading
        }
        ctx.expectEqual(back.state.url?.host(), url.host(), "the warning again, at its address")
        back.handle.goBack()
        try await ctx.waitUntil("Back: the page that was there, as it was", timeout: 10) {
          back.state.lastError == nil && back.state.url?.path() == "/nav/a.html" && back.state.documentURL?.path() == "/nav/a.html"
        }

        let on = try await Self.webKitPage(ctx, "/nav/a.html", profile: .incognito(id: "webkit-prompts-cert"))
        on.probe.certificateProceed = true
        on.handle.load(url)
        do {
          try await ctx.waitUntil("loaded", timeout: 45) { !on.state.isLoading && on.state.documentURL?.host == url.host && on.state.lastError == nil }
        } catch {
          ctx.log("asked \(on.probe.certificateRequests.count)×; document \(on.state.documentURL?.absoluteString ?? "nil"); error \(on.state.lastError.map { "\($0.code)" } ?? "none"); loading \(on.state.isLoading)")
          if on.probe.certificateRequests.isEmpty, let code = on.state.lastError?.code, !ErrorPageContent.NetError.certErrors.contains(code) {
            try ctx.envBlocked("\(url.host() ?? "?") unreachable for the second page: \(code)")
          }
          throw error
        }
        ctx.expectEqual(on.probe.certificateRequests.count, 1, "asked once")
        on.handle.reload(ignoringCache: true)
        try await ctx.waitUntil("reloaded", timeout: 30) { !on.state.isLoading && on.state.documentURL?.host == url.host }
        ctx.expectEqual(on.probe.certificateRequests.count, 1, "not asked again in this run")
        ctx.expect(on.state.lastError == nil, "no error")
        // In the app, from a page, on both engines: no card; the warning at the address wanted, with Go back and Continue
        // anyway; reload keeps it; Go back is the page they were on (Chrome's "Back to safety"); Chromium's Forward is the
        // warning again.
        for engine in [PageEngine.chromium, .webkit] {
          guard let w = try await Self.warningFromPage(ctx, engine: engine, url, capture: "ordinary-\(engine.rawValue)") else { continue }
          ctx.expect(!w.card, "\(engine.rawValue): no certificate card")
          ctx.expect(w.atAddress, "\(engine.rawValue): the bar says the address wanted")
          ctx.expectEqual(w.action, .backToSafety, "\(engine.rawValue): Go back")
          ctx.expectEqual(w.proceed, .continueAnyway, "\(engine.rawValue): Continue anyway")
          ctx.expect(w.keptOnReload, "\(engine.rawValue): reload: the warning again")
          ctx.expect(w.wentBack, "\(engine.rawValue): Go back: the page they were on, no warning")
          if engine == .chromium { ctx.expectEqual(w.forwardWarns, true, "chromium: Forward: the warning again") }
        }
        try await Self.historyMenuOverWarning(ctx, url)
        try await Self.miniWindowWarning(ctx, url)
        try await Self.peekWarning(ctx, url)
        try await Self.dialogWarning(ctx, url)
        for engine in [PageEngine.chromium, .webkit] { try await Self.agentsGetTheWarning(ctx, url, engine: engine) }
        // A first load (nothing to go back to): Edit Link, and Continue anyway opens the site (its certificate let
        // through, no question), on both engines.
        for engine in [PageEngine.chromium, .webkit] {
          guard let first = try await Self.firstLoad(ctx, engine: engine, url, continues: true, agentWaits: true,
                                                     capture: "ordinary-\(engine.rawValue)") else { continue }
          ctx.expect(!first.asked, "\(engine.rawValue), a first load: no certificate card")
          ctx.expectEqual(first.action, .editURL, "\(engine.rawValue), a first load: Edit Link")
          ctx.expectEqual(first.proceed, .continueAnyway, "\(engine.rawValue), a first load: Continue anyway")
          ctx.expect(first.loaded, "\(engine.rawValue), a first load: Continue anyway opens the site")
        }
      }

      s.test("certificate errors: an answer given after the page went elsewhere does nothing (no load back, no error card)",
             timeout: 90, requires: web) { ctx in
        let url = URL(string: "https://self-signed.badssl.com/")!
        let br = try await Self.webKitPage(ctx, "/nav/a.html", profile: .incognito(id: "webkit-prompts-cert-late"))
        br.probe.holdsCertificateDecisions = true
        br.handle.load(url)
        try await ctx.waitUntil("asked or failed", timeout: 30) { !br.probe.heldCertificateDecisions.isEmpty || br.state.lastError != nil }
        guard let card = br.probe.heldCertificateDecisions.first else {
          try ctx.envBlocked("self-signed.badssl.com unreachable: \(br.state.lastError?.description ?? "?")")
        }
        let elsewhere = try ctx.fixture("/nav/b.html")
        br.handle.load(elsewhere)
        try await ctx.waitForLoad(br, url: elsewhere)
        card.respond(proceed: true)
        await ctx.sleep(3)
        ctx.expectEqual(br.state.documentURL?.path, elsewhere.path, "Continue anyway on the old card: the page stays where it went")
        ctx.expect(br.state.lastError == nil, "no error card")
        ctx.expectEqual(br.probe.certificateRequests.count, 1, "not asked again")
      }

      // Pending patch 0024: Chrome offers no way past a certificate error on a host that only allows secure connections
      // (HSTS). preloaded-hsts.badssl.com is on Chromium's preload list with its subdomains, and its certificate doesn't
      // cover them; a WebKit page asks Chromium for its profile (`requiresSecureConnections`).
      s.test("certificate errors on a host that only allows secure connections (HSTS): no way past on a Chromium or a WebKit page; in the app the warning has Go back only, a first load's Edit Link only; another host's still has Continue anyway",
             timeout: 210, requires: web.union([.shellDriver])) { ctx in
        guard DewEngineBootstrap.strictCertificateErrors else {
          try ctx.envBlocked("engine without Chromium patch 0024 (no dew_certificate_error_is_strict_v1 / dew_hsts_active_v1)")
        }
        let strict = URL(string: "https://subdomain.preloaded-hsts.badssl.com/")!
        let other = URL(string: "https://self-signed.badssl.com/")!
        for engine in [PageEngine.chromium, .webkit] {
          let br = try await ctx.openBrowser(try ctx.fixture("/nav/a.html", ["via": "hsts-\(engine.rawValue)"]), pageEngine: engine)
          try ctx.require(br.handle.pageEngine == engine, "a \(engine.rawValue) page")
          br.probe.holdsCertificateDecisions = true
          br.handle.load(strict)
          try await ctx.waitUntil("\(engine.rawValue): asked or failed", timeout: 30) {
            !br.probe.heldCertificateDecisions.isEmpty || br.state.lastError != nil
          }
          guard let card = br.probe.heldCertificateDecisions.first else {
            try ctx.envBlocked("\(strict.host() ?? "") unreachable: \(br.state.lastError?.description ?? "?")")
          }
          ctx.expectEqual(card.url?.host(), strict.host(), "\(engine.rawValue): for the page's address")
          ctx.expectEqual(card.canProceed, false, "\(engine.rawValue): an HSTS host's error has no way past")
          // Continue anyway (as an agent or a stale answer would): refused, a no: the warning, never the site.
          card.respond(proceed: true)
          try await ctx.waitUntil("\(engine.rawValue): refused: the warning", timeout: 15) {
            !br.state.isLoading && br.state.lastError.map { ErrorPageContent.NetError.certErrors.contains($0.code) } == true
          }
          await ctx.sleep(1)
          ctx.expect(br.state.documentURL?.host() != strict.host() || br.state.lastError != nil, "\(engine.rawValue): never loaded",
                     br.state.documentURL?.absoluteString ?? "nil")

          br.probe.holdsCertificateDecisions = false
          br.probe.certificateProceed = false
          br.handle.load(other)
          try await ctx.waitUntil("\(engine.rawValue): another host asked", timeout: 30) { br.probe.certificateRequests.count == 2 }
          ctx.expectEqual(br.probe.certificateRequests.last?.url?.host(), other.host(), "\(engine.rawValue): the other host's error")
          ctx.expectEqual(br.probe.certificateRequests.last?.canProceed, true, "\(engine.rawValue): another host's error still has Continue anyway")
        }
        // A private page: Chromium answers from its preload list alone (never its workspace's sites), which has the host.
        let priv = try await ctx.openBrowser(try ctx.fixture("/nav/a.html", ["via": "hsts-private"]), profile: .incognito(id: "webkit-prompts-hsts"),
                                             pageEngine: .webkit)
        priv.probe.holdsCertificateDecisions = true
        priv.handle.load(strict)
        try await ctx.waitUntil("private page: asked or failed", timeout: 30) {
          !priv.probe.heldCertificateDecisions.isEmpty || priv.state.lastError != nil
        }
        ctx.expectEqual(priv.probe.heldCertificateDecisions.first?.canProceed, false, "a private page: the preload list's host has no way past")
        priv.probe.heldCertificateDecisions.first?.respond(proceed: false)

        try await Self.dialogWarning(ctx, strict, strict: true)
        // In the app, on both engines: the warning with Go back and no Continue anyway; a first load's has Edit Link only.
        for engine in [PageEngine.chromium, .webkit] {
          if let w = try await Self.warningFromPage(ctx, engine: engine, strict, capture: "hsts-\(engine.rawValue)") {
            ctx.expect(!w.card, "\(engine.rawValue): no certificate card")
            ctx.expectEqual(w.action, .backToSafety, "\(engine.rawValue): Go back")
            ctx.expect(w.proceed == nil, "\(engine.rawValue): no Continue anyway")
            ctx.expect(w.wentBack, "\(engine.rawValue): Go back: the page they were on")
          }
          if let first = try await Self.firstLoad(ctx, engine: engine, strict, continues: true, capture: "hsts-\(engine.rawValue)") {
            ctx.expect(!first.asked, "\(engine.rawValue), a first load: no certificate card")
            ctx.expectEqual(first.action, .editURL, "\(engine.rawValue), a first load: Edit Link")
            ctx.expect(first.proceed == nil, "\(engine.rawValue), a first load: no Continue anyway")
            ctx.expect(!first.loaded, "\(engine.rawValue), a first load: nothing opened")
          }
        }
      }

      // MARK: The cards, in the app

      s.test("the cards over a WebKit page: location, camera, screen sharing, sign-in, another app, file panel (captures)",
             timeout: 180, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
        let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
        WebKitBrowserEngine.usesMockCaptureDevices = true
        ctx.onCleanup { WebKitBrowserEngine.usesMockCaptureDevices = false }
        try ctx.forgetSitePermissions([.geolocation, .camera, .microphone])
        ctx.onCleanup { try? ctx.forgetSitePermissions([.geolocation, .camera, .microphone]) }
        let (tab, b) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/drm/plain.html")
        ctx.expectEqual(b.pageEngine, .webkit, "a WebKit page")

        @MainActor func card(_ name: String, _ shows: @escaping @MainActor (ModalPresenter.Modal) -> Bool, trigger: () async throws -> Void) async throws {
          try await trigger()
          // A corner card at the window's top right.
          try await ctx.waitUntil("the \(name) card", timeout: 30) { app.cards.shownInWindow.last.map(shows) == true }
          await ctx.sleep(0.6)  // its appearance
          ctx.capture(w, "webkit-\(name)")
          // That card answered no (another may have come up meanwhile).
          if let modal = app.cards.shownInWindow.last(where: shows) {
            // From whichever list holds it: the window's, or the page's own (a site's question lives with its page).
            for list in ModalCards.allPresenters(app) where list.owns(modal.id) { list.remove(id: modal.id) }
            ModalPresenter.answerDefault(modal)
          }
          ctx.log("\(name): questions left \(app.cards.shownInWindow.map(\.id))")
          try await ctx.waitUntil("\(name) card gone", timeout: 10) { !app.cards.shownInWindow.contains(where: shows) }
        }
        @MainActor func fire(_ script: String) async throws { _ = try await b.evaluateJavaScript("setTimeout(() => { \(script) }, 0); true") }

        try await card("location", { if case .permission = $0 { true } else { false } }) {
          try await fire("navigator.geolocation.getCurrentPosition(() => {}, () => {})")
        }
        try await card("camera", { if case .mediaCapture(let r, _, _) = $0 { r.kinds.contains(.camera) } else { false } }) {
          try await fire("navigator.mediaDevices.getUserMedia({video: true, audio: true}).catch(() => {})")
        }
        if (try? await b.evaluateJavaScript("!!navigator.mediaDevices.getDisplayMedia")) == "true" {
          try await card("screen", { if case .mediaCapture(let r, _, _) = $0 { r.kinds.contains(.screenVideo) } else { false } }) {
            // With sound: WebKit asks for system audio, and the card says the Mac's sound goes too.
            try await fire("navigator.mediaDevices.getDisplayMedia({video: true, audio: true}).catch(() => {})")
          }
        } else {
          ctx.log("no getDisplayMedia in this Mac's WebKit: no screen card")
        }
        try await card("another-app", { if case .externalProtocol = $0 { true } else { false } }) {
          try await fire("location.href = 'mailto:someone@example.com'")
        }
        let page = try ctx.fixture("/drm/plain.html")
        try await card("sign-in", { if case .httpAuth = $0 { true } else { false } }) {
          b.load(try ctx.fixture("/auth/basic", ["user": "dew", "pass": "os"]))
        }
        b.load(page)
        try await ctx.waitUntil("back on the page", timeout: 20) { !b.state.isLoading && b.state.url?.path == page.path }

        // The file panel is macOS's own window: the screen is captured while it's up.
        try await fire("(() => { const i = document.createElement('input'); i.type = 'file'; document.body.appendChild(i); i.click() })()")
        try await ctx.waitUntil("the file panel", timeout: 20) { NSApp.windows.contains { $0 is NSOpenPanel && $0.isVisible } }
        await ctx.sleep(1)
        if let screen = w.screen { _ = ctx.captureScreen(screen, "webkit-file-panel") }
        for panel in NSApp.windows.compactMap({ $0 as? NSOpenPanel }) { panel.cancel(nil) }
      }
    }]
  }

  /// The page again, as a new document.
  @MainActor static func reload(_ ctx: E2EContext, _ br: E2EBrowser) async throws {
    let url = try ctx.unwrap(br.state.url, "the page's address")
    let starts = br.probe.mainDocumentStarts
    br.handle.reload(ignoringCache: false)
    try await ctx.waitUntil("reloaded", timeout: 15) { br.probe.mainDocumentStarts > starts && !br.state.isLoading }
    try await ctx.waitForLoad(br, url: url)
  }

  /// `url`'s certificate warning from a page of the app's (Chromium on the fixture's alt origin, WebKit on its listed
  /// one, the fixture's page first), its buttons as `ErrorPageView` picks them, pressed as its buttons do: whether a card
  /// asked, the bar said the address, reload kept the warning, Go back left it for the page, Forward (when there is
  /// one) showed it again. Pictures of the warning and of what Go back left. Nil: no certificate error (no internet).
  @MainActor static func warningFromPage(_ ctx: E2EContext, engine: PageEngine, _ url: URL, capture name: String) async throws
    -> (card: Bool, atAddress: Bool, action: ErrorPageContent.Action?, proceed: ErrorPageContent.Action?, keptOnReload: Bool,
        wentBack: Bool, forwardWarns: Bool?)? {
    let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
    let (tab, b) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/nav/a.html", query: ["via": name], alt: engine == .chromium)
    try ctx.require(b.pageEngine == engine, "a \(engine.rawValue) page of the app's")
    var card = false
    @MainActor func warning() -> LoadError? {
      if app.modals.current != nil { card = true }
      return tab.liveState.loadState.error.flatMap { ErrorPageContent.NetError.certErrors.contains($0.code) ? $0 : nil }
    }
    b.load(url)  // as a link click would
    guard await ctx.poll(timeout: 30, { warning() != nil || tab.liveState.loadState.error != nil }), let error = warning() else {
      ctx.log("\(name): no certificate warning (no internet?), error \(tab.liveState.loadState.error.map { "\($0.code)" } ?? "none")")
      return nil
    }
    let atAddress = await ctx.poll(timeout: 5) { tab.url?.host() == url.host() }
    // Its host as the page's name, not the page's under it or Chromium's "Privacy error".
    let named = await ctx.poll(timeout: 5) { tab.title == url.host() }
    ctx.expect(named, "\(name): named for its host", tab.title ?? "nil")
    await ctx.sleep(0.8)  // its appearance
    ctx.capture(w, "certificate-warning-\(name)")
    let failed = error.failedURL ?? tab.url
    let content = ErrorPageContent.make(code: error.code, url: failed, canGoBack: app.runtime.canGoBack(tab), seed: 1,
                                        noWayPast: app.runtime.certificateErrorHasNoWayPast(tab, url: failed))
    app.runtime.reload(tab)
    let reloaded = await ctx.poll(timeout: 30) {
      app.runtime.browser(for: tab)?.state.isLoading == false && warning() != nil && tab.url?.host() == url.host()
    }
    app.runtime.goBack(tab)  // the warning's Go back
    let wentBack = await ctx.poll(timeout: 15) {
      let page = app.runtime.browser(for: tab)
      return warning() == nil && tab.liveState.loadState.error == nil && page?.state.isLoading == false
        && page?.state.url?.path() == "/nav/a.html"
    }
    await ctx.sleep(0.8)
    ctx.capture(w, "after-go-back-\(name)")
    var forwardWarns: Bool?
    if app.runtime.browser(for: tab)?.state.canGoForward == true {
      app.runtime.goForward(tab)
      forwardWarns = await ctx.poll(timeout: 30) { warning() != nil && tab.url?.host() == url.host() }
      app.runtime.goBack(tab)
      _ = await ctx.poll(timeout: 15) { warning() == nil && app.runtime.browser(for: tab)?.state.url?.path() == "/nav/a.html" }
    }
    return (card, atAddress, content?.action, content?.proceed, reloaded, wentBack, forwardWarns)
  }

  /// A WebKit page of the app's at /nav/a.html, then /nav/b.html, then `url`: over the warning, its history (the history
  /// menu's, a switch's Back) counts from the warning's place, as a Chromium page's does: the warning at 0, the page
  /// under it at -1, the one before at -2; picking that one goes there.
  @MainActor static func historyMenuOverWarning(_ ctx: E2EContext, _ url: URL) async throws {
    let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
    let f = try ctx.unwrap(ctx.fixtures, "fixtures")
    let (tab, b) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/nav/a.html", query: ["via": "history"])
    try ctx.require(b.pageEngine == .webkit, "a WebKit page of the app's")
    b.load(f.url("/nav/b.html"))
    try await ctx.waitUntil("history: /nav/b.html", timeout: 15) { !b.state.isLoading && b.state.url?.path() == "/nav/b.html" }
    b.load(url)
    guard await ctx.poll(timeout: 30, { tab.liveState.loadState.error != nil }),
          let code = tab.liveState.loadState.error?.code, ErrorPageContent.NetError.certErrors.contains(code) else {
      ctx.log("history: no certificate warning (no internet?)")
      return
    }
    let entries = await b.navigationHistory()
    ctx.log("history over the warning: " + entries.map { "\($0.offset):\($0.url?.host() ?? "")\($0.url?.path() ?? "")" }.joined(separator: " "))
    ctx.expectEqual(entries.first { $0.offset == 0 }?.url?.host(), url.host(), "history: the warning at 0")
    ctx.expectEqual(entries.first { $0.offset == -1 }?.url?.path(), "/nav/b.html", "history: the page under it at -1")
    let first = entries.first { $0.url?.path() == "/nav/a.html" }
    ctx.expectEqual(first?.offset, -2, "history: the page before it at -2")
    ctx.expect(!entries.contains { $0.offset > 0 }, "history: nothing after a new navigation's warning")
    b.goToHistoryOffset(first?.offset ?? -2)  // the history menu's pick
    try await ctx.waitUntil("history: picking /nav/a.html goes there", timeout: 15) {
      tab.liveState.loadState.error == nil && b.state.url?.path() == "/nav/a.html" && !b.state.isLoading
    }
  }

  /// A WebKit page of the app's in a mini-window that goes to `url`: the warning in the mini-window, and the page that
  /// was there hidden under it (never another site's page with the warning's address); Go back shows it again. A
  /// picture of the mini-window.
  @MainActor static func miniWindowWarning(_ ctx: E2EContext, _ url: URL) async throws {
    let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
    let (tab, b) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/nav/a.html", query: ["via": "mini"])
    try ctx.require(b.pageEngine == .webkit, "a WebKit page of the app's")
    app.effects.openMiniWindows(for: [tab])
    try await ctx.waitUntil("the mini-window", timeout: 10) { app.effects.miniWindows.window(for: tab.id) != nil }
    let mini = try ctx.unwrap(app.effects.miniWindows.window(for: tab.id), "the mini-window")
    @MainActor func webView(_ view: NSView) -> WKWebView? {
      if let web = view as? WKWebView { return web }
      for sub in view.subviews { if let web = webView(sub) { return web } }
      return nil
    }
    let web = try ctx.unwrap(webView(b.view), "the page's web view")
    b.load(url)
    guard await ctx.poll(timeout: 30, { tab.liveState.loadState.error != nil }),
          let code = tab.liveState.loadState.error?.code, ErrorPageContent.NetError.certErrors.contains(code) else {
      ctx.log("mini-window: no certificate warning (no internet?)")
      return
    }
    try await ctx.waitUntil("mini-window: the warning", timeout: 5) { E2EViewFrames.frame("content.errorPage", in: mini) != nil }
    ctx.expect(web.isHidden, "mini-window: the page under the warning is hidden")
    ctx.expect(!(mini.firstResponder.map { ($0 as? NSView)?.isDescendant(of: web) == true } ?? false), "and has no keyboard")
    await ctx.sleep(0.8)
    ctx.capture(mini, "certificate-warning-mini-window")
    app.runtime.goBack(tab)  // the warning's Go back
    try await ctx.waitUntil("mini-window: Go back shows the page again", timeout: 10) {
      tab.liveState.loadState.error == nil && !web.isHidden && app.runtime.browser(for: tab)?.state.url?.path() == "/nav/a.html"
    }
  }

  /// A Peek (⌘⌥-click) of `url` from a Chromium page of the app's: the warning over the Peek's card, no card; its Go back
  /// with nowhere to go closes the Peek, back to the page. A picture of it.
  @MainActor static func peekWarning(_ ctx: E2EContext, _ url: URL) async throws {
    let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
    let (tab, b) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/nav/a.html", query: ["via": "peek"], alt: true)
    _ = try await b.evaluateJavaScript("(() => { const a = document.createElement('a'); a.id = 'bad'; a.href = '\(url.absoluteString)'; a.textContent = 'Bad'; a.style.cssText = 'display:block;font-size:60px'; document.body.prepend(a); return true })()")
    await E2EInput.click(at: try await ctx.windowPoint(for: "#bad", handle: b), in: w, modifiers: [.command, .option])
    @MainActor func peek() -> (any BrowserHandle)? {
      guard case .popup(let handle, _)? = app.modals.current, app.runtime.isPeek(handle) else { return nil }
      return handle
    }
    try await ctx.waitUntil("Peek shows", timeout: 10) { peek() != nil }
    let handle = try ctx.unwrap(peek(), "the Peek")
    guard await ctx.poll(timeout: 30, { app.runtime.popupCertificateWarning(for: handle)?.error != nil || handle.state.lastError != nil }),
          app.runtime.popupCertificateWarning(for: handle)?.error != nil else {
      ctx.log("Peek: no certificate warning (no internet?), error \(handle.state.lastError.map { "\($0.code)" } ?? "none")")
      return
    }
    ctx.expectEqual(app.runtime.popupCertificateWarnings(over: tab).count, 1, "Peek: its warning, over its page")
    await ctx.sleep(0.8)
    ctx.capture(w, "certificate-warning-peek")
    app.runtime.leaveCertificateWarning(handle)  // its Go back
    try await ctx.waitUntil("Peek: Go back closes it, back to the page", timeout: 10) { peek() == nil && app.modals.current == nil }
  }

  /// `dew` on a page of the app's (`engine`'s) showing `url`'s warning over /nav/a.html: agents get the warning, never the
  /// page under it (a WebKit page's is still running there): `dew text` and `dew snapshot` are the warning, with no
  /// question to the person; `dew js` and `dew click` are refused; `dew screenshot --page` is a picture of the warning
  /// (drawn: its corner is the drawing's background, not a page's). `dew dialog dismiss` still goes back, and the page
  /// reads as itself again.
  @MainActor static func agentsGetTheWarning(_ ctx: E2EContext, _ url: URL, engine: PageEngine) async throws {
    let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
    let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
    let (tab, b) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/nav/a.html", query: ["via": "agents-\(engine.rawValue)"],
                                                         alt: engine == .chromium)
    try ctx.require(b.pageEngine == engine, "a \(engine.rawValue) page of the app's")
    let (dew, scratch) = try await UISuites().dewTool(ctx, delegate, json: false)
    let page = tab.id.uuidString
    if engine == .chromium {
      // A click on a link to the site: Chromium reports the error while it still commits its error page, so the click's
      // note is of a new warning, with Continue anyway, never one "loading again".
      let linked = await dew(["js", "--tab", page, "const a = document.createElement('a'); a.id = 'bad-cert'; "
                                + "a.href = '\(url.absoluteString)'; a.textContent = 'bad cert'; document.body.append(a); 1"])
      ctx.expect(linked.status == 0, "\(engine.rawValue): a link to the site", linked.stderr)
      let click = await dew(["click", "--tab", page, "#bad-cert"])
      ctx.log("agents, chromium: dew click into the site: exit \(click.status), \(click.stdout) \(click.stderr)")
      let said = click.stdout + click.stderr
      ctx.expect(!said.contains("loading"), "agents, chromium: the click's warning isn't one loading again", said)
      if said.contains("the page shows a certificate warning for") {
        ctx.expect(said.contains("dew dialog accept"), "agents, chromium: the click's note offers Continue anyway", said)
      }
    } else {
      b.load(url)
    }
    guard await ctx.poll(timeout: 30, { tab.liveState.loadState.error != nil }),
          let code = tab.liveState.loadState.error?.code, ErrorPageContent.NetError.certErrors.contains(code) else {
      let error = tab.liveState.loadState.error.map { "\($0.code) \($0.description)" } ?? "none"
      // The fixture server's own self-signed origin always gives one; badssl.com (no fixture server) may be unreachable.
      if ctx.fixtures?.badCertOrigin != nil {
        ctx.expect(false, "agents, \(engine.rawValue): the local self-signed origin shows a certificate warning", error)
        return
      }
      try ctx.envBlocked("\(url.host() ?? "?") unreachable for the agents' step: \(error)")
      return
    }
    let name = "agents, \(engine.rawValue)"
    let permissions = delegate.agentPermissions
    let text = await dew(["text", "--tab", page])
    ctx.log("\(name): dew text: \(text.stdout)")
    ctx.expect(text.status == 0 && text.stdout.contains("This connection isn't private") && text.stdout.contains(url.host() ?? "?")
               && text.stdout.contains("dew dialog dismiss"), "\(name): dew text is the warning, with its ways out", text.stderr)
    ctx.expect(!text.stdout.contains("Nav A"), "\(name): not the page under it", text.stdout)
    ctx.expect(permissions?.hasOpenQuestion != true, "\(name): a read of the warning asks the person nothing")
    let snapshot = await dew(["snapshot", "--tab", page])
    ctx.expect(snapshot.status == 0 && snapshot.stdout.contains("This connection isn't private") && !snapshot.stdout.contains("Nav A"),
               "\(name): dew snapshot is the warning", snapshot.stdout + snapshot.stderr)
    let script = await dew(["js", "--tab", page, "document.title"])
    ctx.log("\(name): dew js document.title: exit \(script.status), \(script.stdout) \(script.stderr)")
    ctx.expect(script.status != 0 && script.stderr.contains("certificate warning for \(url.host() ?? "?")"),
               "\(name): dew js is refused", "exit \(script.status): \(script.stdout) \(script.stderr)")
    ctx.expect(!script.stdout.contains("Nav A"), "\(name): and never ran in the page under it", script.stdout)
    let click = await dew(["click", "--tab", page, "#to-b"])
    ctx.expect(click.status != 0 && click.stderr.contains("certificate warning"), "\(name): dew click is refused", click.stderr)
    // Light, then dark: the drawn picture beside the warning on screen (a capture of the window) in each.
    let savedAppearance = NSApp.appearance
    defer { NSApp.appearance = savedAppearance }
    for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      if look == "dark" {
        NSApp.appearance = NSAppearance(named: appearance)
        await ctx.sleep(1.5)
      }
      ctx.capture(w, "agents-warning-on-screen-\(engine.rawValue)-\(look)")
      let shot = scratch.appendingPathComponent("warning-\(engine.rawValue)-\(look).png")
      let picture = await dew(["screenshot", "--tab", page, "-o", shot.path])
      ctx.expect(picture.status == 0, "\(name), \(look): dew screenshot --page", picture.stderr)
      if let image = NSImage(contentsOf: shot)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
         let corner = NSBitmapImageRep(cgImage: image).colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB) {
        // The page area's background, as the warning's card has it (a page's own corner here is white, or Chromium's error
        // page's).
        var background: NSColor?
        w.effectiveAppearance.performAsCurrentDrawingAppearance {
          background = DewCommands.warningColors(app.palette, side: false).background.usingColorSpace(.sRGB)
        }
        let near = background.map { abs($0.redComponent - corner.redComponent) < 0.02 && abs($0.greenComponent - corner.greenComponent) < 0.02
          && abs($0.blueComponent - corner.blueComponent) < 0.02 } ?? false
        // Dark: the picture's background is drawn a shade lighter than the card's (about 1.3× in each channel on the
        // test Macs), so only dark is checked there; the two pictures are attached side by side.
        let dark = max(corner.redComponent, corner.greenComponent, corner.blueComponent) < 0.3
        ctx.expect(look == "dark" ? dark : near, "\(name), \(look): the screenshot is the warning's picture, not a page",
                   "corner \(corner), background \(background.map { "\($0)" } ?? "nil")")
        if let data = try? Data(contentsOf: shot) { _ = ctx.attach(data, name: "dew-screenshot-certificate-warning-\(engine.rawValue)-\(look).png") }
      } else {
        ctx.expect(false, "\(name), \(look): the screenshot is a picture", shot.path)
      }
    }
    NSApp.appearance = savedAppearance
    let dismissed = await dew(["dialog", "dismiss", "--tab", page])
    ctx.expect(dismissed.status == 0, "\(name): dew dialog dismiss", dismissed.stderr)
    // Straight after Go back, before the page before commits: the warning, its refusal or that page, never what's under
    // the warning that isn't it (Chromium's own error page, "Privacy error"). `dew js` (WebKit has no DevTools for
    // `dew text`).
    let leaving = await dew(["js", "--tab", page, "document.title"])
    ctx.log("\(name): dew js straight after dismiss: exit \(leaving.status), \(leaving.stdout) \(leaving.stderr)")
    ctx.expect(!leaving.stdout.contains("Privacy error"), "\(name): straight after Go back, not Chromium's error page", leaving.stdout)
    ctx.expect(leaving.status == 0 ? leaving.stdout.contains("Nav A") : leaving.stderr.contains("certificate warning"),
               "\(name): straight after Go back, refused under the warning or the page before",
               "exit \(leaving.status): \(leaving.stdout) \(leaving.stderr)")
    try await ctx.waitUntil("\(name): Go back, the page", timeout: 15) {
      tab.liveState.loadState.error == nil && app.runtime.browser(for: tab)?.state.isLoading == false
        && app.runtime.browser(for: tab)?.state.url?.path() == "/nav/a.html"
    }
    let after = await dew(["js", "--tab", page, "document.title"])
    ctx.expect(after.status == 0 && after.stdout.contains("Nav A"), "\(name): the page again: dew js runs in it", after.stdout + after.stderr)
  }

  /// `dew dialog` over a Chromium page's warning: listed as its question; on a host that only allows secure
  /// connections (`strict`), accept is refused and the warning stays; dismiss goes back.
  @MainActor static func dialogWarning(_ ctx: E2EContext, _ url: URL, strict: Bool = false) async throws {
    let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
    let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
    let (tab, b) = try await WebKitRoutingE2ESuites.open(ctx, app, d, w, "/nav/a.html", query: ["via": strict ? "dialog-hsts" : "dialog"], alt: true)
    b.load(url)
    guard await ctx.poll(timeout: 30, { tab.liveState.loadState.error != nil }),
          let code = tab.liveState.loadState.error?.code, ErrorPageContent.NetError.certErrors.contains(code) else {
      ctx.log("dew dialog: no certificate warning (no internet?), error \(tab.liveState.loadState.error.map { "\($0.code) \($0.description)" } ?? "none")")
      return
    }
    let (dew, _) = try await UISuites().dewTool(ctx, delegate, json: false)
    let listed = await dew(["dialog", "--tab", tab.id.uuidString])
    ctx.expect(listed.status == 0, "dew dialog", listed.stderr)
    ctx.expect((listed.json as? String)?.contains("certificate warning on \(url.host() ?? "")") == true, "dew dialog: the warning is the page's question",
               "\(listed.json ?? "nil")")
    if strict {
      let accepting = await dew(["dialog", "accept", "--tab", tab.id.uuidString])
      ctx.expect(accepting.status != 0 && accepting.stderr.contains("only allows secure connections"),
                 "dew dialog accept on an HSTS host's warning is refused", "\(accepting.status) \(accepting.stderr)")
      ctx.expect(tab.liveState.loadState.error != nil, "and the warning stays")
    }
    let dismissed = await dew(["dialog", "dismiss", "--tab", tab.id.uuidString])
    ctx.expect(dismissed.status == 0, "dew dialog dismiss", dismissed.stderr)
    try await ctx.waitUntil("dew dialog dismiss: Go back, the page", timeout: 15) {
      tab.liveState.loadState.error == nil && app.runtime.browser(for: tab)?.state.url?.path() == "/nav/a.html"
    }
  }

  /// A page of the app's whose first load is `url` (routed by its address: WebKit when `engine` is, its host listed for
  /// the test): no certificate card, the warning at once; its buttons as `ErrorPageView` picks them. `continues`: its
  /// Continue anyway is pressed (the button's action, `TabRuntime.continuePastCertificate`), and whether the site then
  /// loaded, with no card. `agentWaits`: an agent's `dew wait --settled` straight after Continue anyway waits for the site,
  /// not the warning it's loading past. Pictures of the warning and of what Continue anyway opened. Nil: the load failed
  /// some other way (no internet).
  @MainActor static func firstLoad(_ ctx: E2EContext, engine: PageEngine, _ url: URL, continues: Bool, agentWaits: Bool = false,
                                   capture name: String) async throws
    -> (asked: Bool, action: ErrorPageContent.Action?, proceed: ErrorPageContent.Action?, loaded: Bool)? {
    let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
    if engine == .webkit, let host = url.host() { DRMRouteMatcher.e2eHosts.insert(host) }
    let tree = try await ctx.workspace(d, "Certificate \(name)", tree: [("page", [])], urls: [url])
    try await ctx.clickRow(d, w, tree["page"])
    let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap { app.library.tab(withID: $0) }, "the page")
    var asked = false
    try await ctx.waitUntil("\(name): the warning", timeout: 30) {
      if app.modals.current != nil { asked = true }
      return tab.liveState.loadState.error != nil
    }
    ctx.expectEqual(app.runtime.browser(for: tab)?.pageEngine, engine, "\(name): a \(engine.rawValue) page")
    let error = try ctx.unwrap(tab.liveState.loadState.error, "the error")
    ctx.log("\(name): the warning for \(error.code) \(error.description)")
    guard ErrorPageContent.NetError.certErrors.contains(error.code) else {
      ctx.log("\(name): not a certificate error (no internet?)")
      return nil
    }
    await ctx.sleep(0.8)  // its appearance
    ctx.capture(w, "first-load-\(name)")
    let failed = error.failedURL ?? tab.url
    let content = ErrorPageContent.make(code: error.code, url: failed, canGoBack: app.runtime.canGoBack(tab), seed: 1,
                                        noWayPast: app.runtime.certificateErrorHasNoWayPast(tab, url: failed))
    guard continues, content?.proceed == .continueAnyway else { return (asked, content?.action, content?.proceed, false) }
    app.runtime.continuePastCertificate(tab, url: failed)  // the warning's Continue anyway
    if agentWaits, let delegate = NSApp.delegate as? AppDelegate {
      let (dew, _) = try await UISuites().dewTool(ctx, delegate, json: false)
      let settled = await dew(["wait", "--settled", "--tab", tab.id.uuidString])
      ctx.log("\(name): dew wait --settled after Continue anyway: exit \(settled.status), \(settled.stdout) \(settled.stderr)")
      // Waited past the warning and settled on the site: never the warning's note, on both engines (a WebKit page is
      // watched in Dew's content world).
      ctx.expect(settled.status == 0 && !settled.stdout.contains("certificate warning") && !settled.stderr.contains("certificate warning")
                   && !settled.stdout.contains("error card"),
                 "\(name): dew wait --settled after Continue anyway waits for the site, not the warning",
                 "exit \(settled.status): \(settled.stdout) \(settled.stderr)")
    }
    let loaded = await ctx.poll(timeout: 30) {
      if app.modals.current != nil { asked = true }
      let page = app.runtime.browser(for: tab)
      return tab.liveState.loadState.error == nil && page?.state.isLoading == false && page?.state.documentURL?.host() == url.host()
    }
    await ctx.sleep(0.8)
    ctx.capture(w, "first-load-continued-\(name)")
    return (asked, content?.action, content?.proceed, loaded)
  }

  /// A WebKit page made by the app's engine, as WebKit routing makes one, loaded with a fixture.
  @MainActor static func webKitPage(_ ctx: E2EContext, _ path: String, profile: ProfileKind = .shared) async throws -> E2EBrowser {
    let br = try await ctx.openBrowser(try ctx.fixture(path), profile: profile, pageEngine: .webkit)
    try ctx.require(br.handle.pageEngine == .webkit, "the app's engine made a WebKit page (RoutingEngine)")
    return br
  }
}
