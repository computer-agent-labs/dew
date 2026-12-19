import CryptoKit
import WebKit
import XCTest
@testable import DewCore

/// Dew's passkeys on WebKit pages (`WebKitPasskeys`, `WebKitPasskeyRequest`): which origins and rpIds may ask, the
/// clientDataJSON a browser writes, the card's steps, and a real WKWebView page that saves a passkey in Dew's store
/// and signs in with it through the page-world script.
@MainActor
final class WebKitPasskeysTests: XCTestCase {
  func testTheRpIdIsTheSiteOrAParentThatIsntAPublicSuffix() {
    let rows: [(requested: String?, host: String, expected: String?)] = [
      (nil, "login.github.com", "login.github.com"),
      ("github.com", "login.github.com", "github.com"),
      ("GitHub.com", "github.com", "github.com"),
      ("login.github.com", "github.com", nil),
      ("evil.com", "github.com", nil),
      ("hub.com", "github.com", nil),
      ("co.uk", "example.co.uk", nil),
      ("github.io", "octocat.github.io", nil),
      ("0.1", "127.0.0.1", nil),
      ("", "github.com", nil),
    ]
    for row in rows {
      XCTAssertEqual(WebKitPasskeys.rpID(requested: row.requested, host: row.host), row.expected, "\(row)")
    }
  }

  func testOnlySecureOriginsAskAndTheClientDataIsTheOneBrowsersWrite() throws {
    XCTAssertEqual(WebKitPasskeys.origin(scheme: "https", host: "github.com", port: 0), "https://github.com")
    XCTAssertEqual(WebKitPasskeys.origin(scheme: "https", host: "github.com", port: 443), "https://github.com")
    XCTAssertEqual(WebKitPasskeys.origin(scheme: "https", host: "github.com", port: 8443), "https://github.com:8443")
    XCTAssertEqual(WebKitPasskeys.origin(scheme: "http", host: "localhost", port: 3000), "http://localhost:3000")
    XCTAssertNil(WebKitPasskeys.origin(scheme: "http", host: "github.com", port: 0), "not a secure context")
    XCTAssertNil(WebKitPasskeys.origin(scheme: "file", host: "", port: 0))

    let challenge = Data([0xfb, 0xff, 0x01])
    let data = WebKitPasskeys.clientDataJSON(kind: .get, challenge: challenge, origin: "https://github.com")
    XCTAssertEqual(String(decoding: data, as: UTF8.self),
                   #"{"type":"webauthn.get","challenge":"-_8B","origin":"https://github.com","crossOrigin":false}"#)
    let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: WebKitPasskeys.clientDataJSON(
      kind: .create, challenge: challenge, origin: #"https://a"b.com"#)) as? [String: Any])
    XCTAssertEqual(parsed["origin"] as? String, #"https://a"b.com"#, "the origin is a JSON string, whatever it holds")
    XCTAssertEqual(parsed["type"] as? String, "webauthn.create")
  }

  func testWhatStaysWebKits() {
    func create(_ attachment: String? = nil, hints: [String] = [], mediation: String? = nil) -> WebKitPasskeys.PageRequest {
      WebKitPasskeys.PageRequest(kind: .create, challenge: Data([1]), attachment: attachment, hints: hints, mediation: mediation)
    }
    XCTAssertFalse(create().isForWebKit)
    XCTAssertFalse(create("platform").isForWebKit)
    XCTAssertTrue(create("cross-platform").isForWebKit, "the site wants a phone or a key")
    XCTAssertTrue(create(hints: ["security-key"]).isForWebKit)
    XCTAssertFalse(create(hints: ["client-device", "hybrid"]).isForWebKit)
    XCTAssertTrue(create(mediation: "conditional").isForWebKit, "Dew makes no passkey without its card")
    let get = { (m: String?) in WebKitPasskeys.PageRequest(kind: .get, challenge: Data([1]), mediation: m) }
    XCTAssertFalse(get(nil).isForWebKit)
    XCTAssertFalse(get("conditional").isForWebKit)
    XCTAssertTrue(get("conditional").isConditional)
    XCTAssertTrue(get("immediate").isForWebKit)
  }

  /// What a page is answered before any card: Chromium's checks, in its order.
  func testWhatThePageIsAnsweredBeforeAnyCard() {
    let create = WebKitPasskeys.PageRequest(kind: .create, id: 2, challenge: Data([1]))
    let conditional = WebKitPasskeys.PageRequest(kind: .get, id: 3, challenge: Data([1]), mediation: "conditional")
    func admit(_ r: WebKitPasskeys.PageRequest, scheme: String = "https", host: String = "login.example.com", port: Int = 0,
               certificateError: Bool = false, open: [WebKitPasskeys.Open] = []) -> String {
      switch WebKitPasskeys.admit(r, scheme: scheme, host: host, port: port, passedCertificateError: certificateError, open: open) {
      case .ask(let origin, let rpID, let ending): return "ask \(origin) \(rpID)" + (ending.map { " ending \($0)" } ?? "")
      case .answer(let value): return "\(value["status"] as? String ?? "?") \(value["name"] as? String ?? "") \(value["message"] as? String ?? "")"
          .trimmingCharacters(in: .whitespaces)
      }
    }
    let rows: [(String, String, String)] = [
      ("a secure page", admit(create), "ask https://login.example.com login.example.com"),
      ("past a certificate error: no WebAuthn, Dew's or WebKit's", admit(create, certificateError: true),
       "error NotAllowedError WebAuthn is not supported on sites with TLS certificate errors."),
      ("past a certificate error, even a request WebKit would take",
       admit(WebKitPasskeys.PageRequest(kind: .create, challenge: Data([1]), attachment: "cross-platform"), certificateError: true),
       "error NotAllowedError WebAuthn is not supported on sites with TLS certificate errors."),
      ("an insecure page", admit(create, scheme: "http"), "native"),
      ("another site's rpId", admit(WebKitPasskeys.PageRequest(kind: .create, rpID: "github.com", challenge: Data([1]))),
       "error SecurityError The operation is insecure."),
      ("an id the page has open", admit(create, open: [.init(id: 2, conditional: true)]), "error NotAllowedError A request is already pending."),
      ("a second modal request", admit(create, open: [.init(id: 1, conditional: false)]), "error NotAllowedError A request is already pending."),
      ("a modal request ends a conditional one", admit(create, open: [.init(id: 1, conditional: true)]),
       "ask https://login.example.com login.example.com ending 1"),
      ("a second conditional request", admit(conditional, open: [.init(id: 1, conditional: true)]),
       "error NotAllowedError A request is already pending."),
    ]
    for (name, got, want) in rows { XCTAssertEqual(got, want, name) }
  }

  /// `getPublicKey()`: the key's coordinates read from the COSE map by label, not by looking for their bytes.
  func testThePublicKeyIsReadFromTheCOSEMap() throws {
    let key = P256.Signing.PrivateKey().publicKey
    let point = [UInt8](key.x963Representation)
    let x = Array(point[1...32]), y = Array(point[33...64])
    // An entry before the coordinates whose bytes look like them: -2's and -3's headers, then 32 bytes of junk each.
    let decoy: [UInt8] = [0x21, 0x58, 0x20] + [UInt8](repeating: 0xEE, count: 32) + [0x22, 0x58, 0x20] + [UInt8](repeating: 0xDD, count: 32)
    let cose: [UInt8] = [0xA6, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x18, 0x40, 0x58, UInt8(decoy.count)] + decoy
      + [0x21, 0x58, 0x20] + x + [0x22, 0x58, 0x20] + y
    let authData = [UInt8](repeating: 0, count: 32) + [0x41] + [0, 0, 0, 0] + [UInt8](repeating: 0, count: 16) + [0x00, 0x01, 0x07] + cose
    XCTAssertEqual(WebKitPasskeys.publicKeySPKI(authenticatorData: Data(authData)), key.derRepresentation)
    XCTAssertNil(WebKitPasskeys.publicKeySPKI(authenticatorData: Data(authData.dropLast(5))), "a cut key")
  }

  func testTheStoresRefusalsAreThePagesErrors() {
    let r = WebKitPasskeys.PageRequest(kind: .create, challenge: Data([1]))
    for (status, name) in [("excluded", "InvalidStateError"), ("noAlgorithm", "NotSupportedError"), ("denied", "NotAllowedError"),
                           ("noAccount", "NotAllowedError"), ("error", "NotAllowedError")] {
      let reply = WebKitPasskeys.reply(to: r, store: Data(#"{"status":"\#(status)"}"#.utf8), clientData: Data())
      XCTAssertEqual(reply["name"] as? String, name, status)
      XCTAssertEqual(reply["status"] as? String, "error")
    }
  }

  // MARK: The card's steps

  func testTheSaveCardRunsTheStoreOrHandsTheRequestBack() async throws {
    var ends: [WebKitPasskeyRequest.End] = []
    var runs: [Data?] = []
    var closes: [Bool] = []
    func card() -> WebKitPasskeyRequest {
      let card = WebKitPasskeyRequest(createFor: "github.com", user: .init(name: "octocat"), offTheRecord: false,
                                      otherWays: WebKitPasskeyRequest.otherWays(passwords: true), browser: BrowserID(7),
                                      run: { runs.append($0); return Data(#"{"status":"ok"}"#.utf8) }, end: { ends.append($0) })
      card.onClose = { closes.append($0) }
      return card
    }
    let save = card()
    XCTAssertEqual(save.state.step, .chromeProfileCreatePasskey)
    XCTAssertEqual(save.state.user?.name, "octocat")
    XCTAssertTrue(save.perform(.createPasskeyAccept))
    XCTAssertTrue(save.state.uiDisabled, "waiting on the store")
    XCTAssertFalse(save.perform(.startOver), "nothing else while it runs")
    try await until { save.isClosed }
    XCTAssertEqual(runs, [nil])
    XCTAssertTrue(save.didSucceed)
    XCTAssertEqual(ends, [.store(Data(#"{"status":"ok"}"#.utf8))])
    XCTAssertEqual(closes, [true])

    // Other Ways: Dew, a phone or security key, Passwords; a way that isn't Dew's is WebKit's own.
    let other = card()
    XCTAssertTrue(other.perform(.startOver))
    XCTAssertEqual(other.state.step, .mechanismSelection)
    XCTAssertEqual(other.state.mechanisms.map(\.kind), [.internal, .hybrid, .icloud])
    XCTAssertTrue(other.perform(.mechanism(0)))
    XCTAssertEqual(other.state.step, .chromeProfileCreatePasskey, "Dew: back to its save card")
    other.perform(.startOver)
    XCTAssertTrue(other.perform(.mechanism(2)))
    XCTAssertTrue(other.isClosed)
    XCTAssertEqual(ends.last, .native)
    XCTAssertEqual(runs.count, 1, "the store wasn't asked")

    let canceled = card()
    canceled.perform(.cancel)
    XCTAssertEqual(ends.last, .refused)
    XCTAssertFalse(canceled.perform(.createPasskeyAccept), "closed")

    // Cancel while the store runs (macOS's sheet up): its call is canceled, so it saves nothing and the sheet goes.
    var storeSawCancel: Bool?
    let midway = WebKitPasskeyRequest(createFor: "github.com", user: .init(name: "octocat"), offTheRecord: false, otherWays: [],
                                      browser: BrowserID(7), run: { _ in
                                        try? await Task.sleep(for: .seconds(30))  // until canceled
                                        storeSawCancel = Task.isCancelled
                                        return Data(#"{"status":"ok"}"#.utf8)
                                      }, end: { ends.append($0) })
    let endsBefore = ends.count
    XCTAssertTrue(midway.perform(.createPasskeyAccept))
    XCTAssertTrue(midway.perform(.cancel))
    try await until { storeSawCancel != nil }
    XCTAssertEqual(storeSawCancel, true, "the store's call is canceled")
    XCTAssertEqual(Array(ends[endsBefore...]), [.refused], "the page's no, and never the store's answer")
    XCTAssertFalse(midway.didSucceed)
  }

  func testASignInPicksOneOfDewsPasskeysAndAPageThatGaveUpGetsNothing() async throws {
    let a = (id: Data([1]), userID: Data([9]), name: "octocat", displayName: "The Octocat")
    let b = (id: Data([2]), userID: Data([8]), name: "hubot", displayName: "")
    var ends: [WebKitPasskeyRequest.End] = []
    var runs: [Data?] = []
    let release = AsyncStream<Void>.makeStream()
    let several = WebKitPasskeyRequest(signInTo: "github.com", passkeys: [a, b], otherWays: WebKitPasskeyRequest.otherWays(passwords: false),
                                       browser: BrowserID(3), run: { runs.append($0); return Data(#"{"status":"ok"}"#.utf8) },
                                       end: { ends.append($0) })
    XCTAssertEqual(several.state.step, .mechanismSelection)
    XCTAssertEqual(several.state.mechanisms.filter(\.isDewPasskey).map(\.name), ["octocat", "hubot"])
    XCTAssertTrue(several.perform(.mechanism(1)))
    try await until { several.isClosed }
    XCTAssertEqual(runs, [Data([2])], "the picked passkey")

    let one = WebKitPasskeyRequest(signInTo: "github.com", passkeys: [a], otherWays: [], browser: BrowserID(3),
                                   run: { runs.append($0); for await _ in release.stream { break }; return Data(#"{"status":"ok"}"#.utf8) },
                                   end: { ends.append($0) })
    XCTAssertEqual(one.state.step, .selectPriorityMechanism)
    XCTAssertEqual(one.state.priorityMechanism, 0)
    XCTAssertTrue(one.perform(.priorityConfirm))
    try await until { runs.count == 2 }
    let endsBefore = ends.count
    one.pageGaveUp()
    release.continuation.yield()
    release.continuation.finish()
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertTrue(one.isClosed)
    XCTAssertFalse(one.didSucceed)
    XCTAssertEqual(ends.count, endsBefore, "the page already has its AbortError: nothing more answers it")
  }

  // MARK: A page in WebKit

  /// The app's side for the test: the frame's origin, the rpId check, clientDataJSON, Dew's store.
  @MainActor
  final class Answerer: NSObject, WKScriptMessageHandlerWithReply {
    let service: PasskeyService
    var asked: [String] = []
    init(service: PasskeyService) { self.service = service }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
      let body = message.body as? [String: Any] ?? [:]
      if body["type"] as? String == "caps" { return replyHandler(["uvpaa": true], nil) }
      guard let request = WebKitPasskeys.PageRequest(message: body) else { return replyHandler(WebKitPasskeys.native(), nil) }
      let o = message.frameInfo.securityOrigin
      guard let origin = WebKitPasskeys.origin(scheme: o.protocol, host: o.host, port: o.port),
            let rpID = WebKitPasskeys.rpID(requested: request.rpID, host: o.host) else {
        return replyHandler(WebKitPasskeys.failure("SecurityError", "The operation is insecure."), nil)
      }
      asked.append("\(request.kind.rawValue) \(rpID)")
      let clientData = WebKitPasskeys.clientDataJSON(kind: request.kind, challenge: request.challenge, origin: origin)
      let call = request.kind == .create
        ? WebKitPasskeys.makeCall(request, rpID: rpID, clientData: clientData, browser: BrowserID(1))
        : WebKitPasskeys.getCall(request, rpID: rpID, clientData: clientData, allow: request.credentialIDs, browser: BrowserID(1))
      Task { @MainActor in
        let answer = await self.service.handle(kind: request.kind == .create ? "make" : "get", json: call)
        replyHandler(WebKitPasskeys.reply(to: request, store: answer, clientData: clientData), nil)
      }
    }
  }

  private let dewWorld = WKContentWorld.world(name: "dew-test")

  final class LoadWaiter: NSObject, WKNavigationDelegate {
    var done = false
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done = true }
  }

  private struct Yes: PasskeyVerifying {
    var canVerify: Bool { true }
    func verify(reason: String) async -> Bool { true }
  }

  func testAPageSavesAPasskeyInDewAndSignsInWithIt() async throws {
    let store = InMemoryPasskeyStore()
    let answerer = Answerer(service: PasskeyService(authenticator: PasskeyAuthenticator(store: store), verifier: Yes()))
    // As the WebKit engine sets it up: the shim in the page's world, the handler and the relay in Dew's. The two
    // document-start scripts run in either order (WebKit promises none between worlds): the other order is below.
    func page(relayFirst: Bool) async throws -> WKWebView {
      let configuration = WKWebViewConfiguration()
      let controller = configuration.userContentController
      controller.addScriptMessageHandler(answerer, contentWorld: dewWorld, name: WebKitPasskeys.handlerName)
      let relay = WKUserScript(source: WebKitPasskeys.relay, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: dewWorld)
      let shim = WKUserScript(source: WebKitPasskeys.shim, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
      for script in relayFirst ? [relay, shim] : [shim, relay] { controller.addUserScript(script) }
      let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
      let waiter = LoadWaiter()
      webView.navigationDelegate = waiter
      webView.loadHTMLString("<!doctype html><title>t</title>", baseURL: URL(string: "https://login.example.com/"))
      try await until { waiter.done }
      return webView
    }
    let webView = try await page(relayFirst: true)
    let hasWebAuthn = try await webView.callAsyncJavaScript("return !!window.PublicKeyCredential && !!navigator.credentials",
                                                           contentWorld: .page) as? Bool == true
    try XCTSkipUnless(hasWebAuthn, "no WebAuthn in this WKWebView")

    let madeResult = try await webView.callAsyncJavaScript("""
      const c = await navigator.credentials.create({ publicKey: {
        rp: { id: 'example.com', name: 'Example' }, user: { id: new Uint8Array([7, 7]), name: 'octocat', displayName: 'The Octocat' },
        challenge: new Uint8Array([1, 2, 3]), pubKeyCredParams: [{ type: 'public-key', alg: -7 }],
        extensions: { credProps: true } } });
      const j = c.toJSON();
      return { isPKC: c instanceof PublicKeyCredential, isAtt: c.response instanceof AuthenticatorAttestationResponse,
        id: c.id, rawIdMatches: btoa(String.fromCharCode(...new Uint8Array(c.rawId))).replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/, '') === c.id,
        type: c.type, attachment: c.authenticatorAttachment, alg: c.response.getPublicKeyAlgorithm(),
        transports: c.response.getTransports(), keyBytes: c.response.getPublicKey().byteLength,
        rk: c.getClientExtensionResults().credProps.rk, spki: btoa(String.fromCharCode(...new Uint8Array(c.response.getPublicKey()))), jsonKeys: Object.keys(j.response).sort().join(','),
        clientData: new TextDecoder().decode(c.response.clientDataJSON) };
      """, contentWorld: .page)
    let made = try XCTUnwrap(madeResult as? [String: Any])
    XCTAssertEqual(answerer.asked, ["create example.com"], "a parent of the page's host")
    XCTAssertEqual(made["isPKC"] as? Bool, true)
    XCTAssertEqual(made["isAtt"] as? Bool, true)
    XCTAssertEqual(made["rawIdMatches"] as? Bool, true)
    XCTAssertEqual(made["type"] as? String, "public-key")
    XCTAssertEqual(made["attachment"] as? String, "platform")
    XCTAssertEqual((made["alg"] as? NSNumber)?.intValue, -7)
    XCTAssertEqual(made["transports"] as? [String], ["internal"])
    XCTAssertEqual((made["keyBytes"] as? NSNumber)?.intValue, 91, "a P-256 SubjectPublicKeyInfo")
    XCTAssertEqual(made["rk"] as? Bool, true)
    XCTAssertEqual(made["jsonKeys"] as? String, "attestationObject,authenticatorData,clientDataJSON,publicKey,publicKeyAlgorithm,transports")
    XCTAssertEqual(made["clientData"] as? String,
                   #"{"type":"webauthn.create","challenge":"AQID","origin":"https://login.example.com","crossOrigin":false}"#)
    let id = try XCTUnwrap(made["id"] as? String)
    XCTAssertEqual(try store.passkeys(rpID: "example.com").map(\.userName), ["octocat"])

    let signedResult = try await webView.callAsyncJavaScript("""
      const enc = (b) => btoa(String.fromCharCode(...new Uint8Array(b))).replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/, '');
      const made = await navigator.credentials.create({ publicKey: {
        rp: { id: 'example.com', name: 'Example' }, user: { id: new Uint8Array([5]), name: 'hubot', displayName: '' },
        challenge: new Uint8Array([4]), pubKeyCredParams: [{ type: 'public-key', alg: -7 }] } });
      const raw = Uint8Array.from(atob(id.replace(/-/g, '+').replace(/_/g, '/')), (ch) => ch.charCodeAt(0));
      const c = await navigator.credentials.get({ publicKey: { rpId: 'example.com', challenge: new Uint8Array([9, 9]),
        allowCredentials: [{ type: 'public-key', id: raw }] } });
      return { isAss: c.response instanceof AuthenticatorAssertionResponse, id: c.id, user: enc(c.response.userHandle),
        authData: enc(c.response.authenticatorData), signature: enc(c.response.signature), clientData: enc(c.response.clientDataJSON),
        other: made.id };
      """, arguments: ["id": id], contentWorld: .page)
    let signed = try XCTUnwrap(signedResult as? [String: Any])
    XCTAssertEqual(signed["isAss"] as? Bool, true)
    XCTAssertEqual(signed["id"] as? String, id, "the allowed passkey, not the other account's")
    XCTAssertEqual(signed["user"] as? String, Data([7, 7]).base64URLEncoded)
    // The signature checks with the key the page got at the create.
    let key = try P256.Signing.PublicKey(derRepresentation: XCTUnwrap(Data(base64Encoded: made["spki"] as? String ?? "")))
    let authData = try XCTUnwrap(Data(base64URLEncoded: signed["authData"] as? String ?? ""))
    let clientData = try XCTUnwrap(Data(base64URLEncoded: signed["clientData"] as? String ?? ""))
    let signature = try P256.Signing.ECDSASignature(derRepresentation: XCTUnwrap(Data(base64URLEncoded: signed["signature"] as? String ?? "")))
    XCTAssertTrue(key.isValidSignature(signature, for: authData + Data(SHA256.hash(data: clientData))))
    XCTAssertEqual(String(decoding: clientData, as: UTF8.self),
                   #"{"type":"webauthn.get","challenge":"CQk","origin":"https://login.example.com","crossOrigin":false}"#)

    // Another site's rpId is the page's SecurityError, and the store isn't asked.
    let refused = try await webView.callAsyncJavaScript("""
      try { await navigator.credentials.get({ publicKey: { rpId: 'github.com', challenge: new Uint8Array([1]) } }); return 'signed in'; }
      catch (e) { return e.name; }
      """, contentWorld: .page) as? String
    XCTAssertEqual(refused, "SecurityError")
    XCTAssertEqual(answerer.asked.count, 3)
    let available = try await webView.callAsyncJavaScript(
      "return [await PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable(), await PublicKeyCredential.isConditionalMediationAvailable()]",
      contentWorld: .page) as? [Bool]
    XCTAssertEqual(available, [true, true], "as on a Chromium page with Dew's store")

    let other = try await page(relayFirst: false)
    let refusedThere = try await other.callAsyncJavaScript("""
      try { await navigator.credentials.get({ publicKey: { rpId: 'github.com', challenge: new Uint8Array([1]) } }); return 'signed in'; }
      catch (e) { return e.name; }
      """, contentWorld: .page) as? String
    XCTAssertEqual(refusedThere, "SecurityError", "the shim before the relay: the channel still opens")
  }

  private func until(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
      guard Date() < deadline else {
        struct TimedOut: Error {}
        throw TimedOut()
      }
      try await Task.sleep(for: .milliseconds(20))
    }
  }
}
