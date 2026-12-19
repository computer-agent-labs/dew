import CryptoKit
import Foundation

/// Dew's own passkeys on WebKit pages (docs/passkeys-dew-store.md, "WebKit pages"). WebKit has no hook for another
/// authenticator, so a page-world script (`shim`) takes the page's `publicKey` requests before WebKit's own WebAuthn and
/// asks the app through Dew's world (`relay`, which posts to `handlerName`, with a reply): the page's world has no
/// message handler of Dew's, so `window.webkit` stays absent there, as in Safari. The app does what Chromium does for its store: the origin (WebKit's, from
/// the frame), the rpId check, clientDataJSON and its hash; `PasskeyService` asks the person and signs, and Dew's passkey
/// card shows the steps (`WebKitPasskeyRequest`). A way Dew doesn't answer (a phone, a security key, Passwords) goes back
/// to WebKit's own function, captured before the page ran: macOS's sheet where the app may use it.
public enum WebKitPasskeys {
  public static let handlerName = "dewPasskeys"

  // MARK: The channel between the page's world and Dew's

  /// The document event that carries the shim's end of its channel to the relay, at document start (`relay`).
  static let channelEvent = "dew-passkeys"

  /// Dew's world, main frame, document start (with `shim`): takes the shim's private `MessagePort` once, and forwards
  /// what comes over it to `handlerName`, each answer back to the request it answers.
  ///
  /// Both scripts run before any of the page's, in either order: whichever runs second completes the hand-off (the
  /// shim offers the port at start, and again when the relay says it's up), and the relay takes the first port and no
  /// other. So the page can't reach the channel: it never sees the port, and an event it sends later is ignored. The
  /// answers go over the port to the shim alone, never through the document. The relay forwards only the shim's own
  /// messages (`create`, `get`, `abort`, `caps`), which carry what the page put in its credentials call; the app takes
  /// the origin from WebKit's frame info and writes clientDataJSON itself, as before.
  public static let relay = #"""
  (function () {
    'use strict';
    if (window.top !== window) return;
    var handlers = window.webkit && window.webkit.messageHandlers, handler = handlers && handlers.\#(handlerName);
    if (!handler) return;
    var post = handler.postMessage.bind(handler), port = null, EV = '\#(channelEvent)';
    var kinds = { create: 1, get: 1, abort: 1, caps: 1 };
    document.addEventListener(EV, function (e) {
      if (port || !e.ports || !e.ports[0]) return;
      port = e.ports[0];
      e.preventDefault();
      e.stopImmediatePropagation();
      port.onmessage = function (m) {
        var d = m.data, body = d && d.body;
        if (!d || typeof d.reply !== 'number' || !body || typeof body !== 'object' || kinds[body.type] !== 1) return;
        var reply = d.reply;
        post(body).then(function (a) { port.postMessage({ reply: reply, ok: true, answer: a === undefined ? null : a }); },
                        function () { port.postMessage({ reply: reply, ok: false }); });
      };
    }, true);
    document.dispatchEvent(new Event(EV + '-up'));
  })();
  """#

  // MARK: The page's request

  public enum Kind: String, Sendable { case create, get }

  /// A `navigator.credentials.create/get` the shim sent, its bytes base64url (`shim`'s `encode`).
  public struct PageRequest: Sendable, Equatable {
    public var kind: Kind
    public var id: Int
    /// The rpId the page named (nil: the origin's host).
    public var rpID: String?
    public var challenge: Data
    public var userID: Data?
    public var userName: String
    public var displayName: String
    public var algorithms: [Int]
    /// `excludeCredentials` (create) or `allowCredentials` (get).
    public var credentialIDs: [Data]
    /// `userVerification`: required, preferred or discouraged.
    public var userVerification: String
    /// `authenticatorAttachment` (create).
    public var attachment: String?
    public var hints: [String]
    /// `mediation`: conditional, optional, required, silent or immediate (nil: the page said none).
    public var mediation: String?
    /// The page asked for `credProps` (create).
    public var credProps: Bool

    public init(kind: Kind, id: Int = 0, rpID: String? = nil, challenge: Data, userID: Data? = nil, userName: String = "",
                displayName: String = "", algorithms: [Int] = [], credentialIDs: [Data] = [], userVerification: String = "preferred",
                attachment: String? = nil, hints: [String] = [], mediation: String? = nil, credProps: Bool = false) {
      self.kind = kind; self.id = id; self.rpID = rpID; self.challenge = challenge; self.userID = userID; self.userName = userName
      self.displayName = displayName; self.algorithms = algorithms; self.credentialIDs = credentialIDs
      self.userVerification = userVerification; self.attachment = attachment; self.hints = hints; self.mediation = mediation
      self.credProps = credProps
    }

    /// The shim's message (nil: not one Dew reads).
    public init?(message body: Any?) {
      guard let d = body as? [String: Any], let kind = (d["type"] as? String).flatMap(Kind.init(rawValue:)),
            let challenge = (d["challenge"] as? String).flatMap({ Data(base64URLEncoded: $0) }), !challenge.isEmpty else { return nil }
      func ids(_ v: Any?) -> [Data] { (v as? [String] ?? []).compactMap { Data(base64URLEncoded: $0) } }
      let user = d["user"] as? [String: Any] ?? [:]
      self.init(kind: kind, id: (d["id"] as? NSNumber)?.intValue ?? 0, rpID: (d["rpId"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                challenge: challenge, userID: (user["id"] as? String).flatMap { Data(base64URLEncoded: $0) },
                userName: user["name"] as? String ?? "", displayName: user["displayName"] as? String ?? "",
                algorithms: (d["algorithms"] as? [NSNumber] ?? []).map(\.intValue), credentialIDs: ids(d["credentials"]),
                userVerification: d["userVerification"] as? String ?? "preferred", attachment: d["attachment"] as? String,
                hints: d["hints"] as? [String] ?? [], mediation: d["mediation"] as? String, credProps: d["credProps"] as? Bool ?? false)
    }

    /// Dew leaves it to WebKit: a create the site steers to a phone or a security key, a conditional create (Dew makes
    /// no passkey without its card), an immediate or silent sign-in.
    public var isForWebKit: Bool {
      switch kind {
      case .create:
        if mediation == "conditional" { return true }
        if attachment == "cross-platform" { return true }
        if let first = hints.first, first == "security-key" || first == "hybrid" { return true }
        return false
      case .get:
        return mediation == "immediate" || mediation == "silent"
      }
    }

    public var isConditional: Bool { kind == .get && mediation == "conditional" }
  }

  // MARK: Origin, rpId and clientDataJSON (WebAuthn Level 3, §5.1.3, §5.1.4, §5.8.1)

  /// The frame's origin as WebAuthn serializes it (`https://host[:port]`); nil for one that can't use passkeys: only
  /// https, and http on localhost (secure contexts).
  public static func origin(scheme: String, host: String, port: Int) -> String? {
    let scheme = scheme.lowercased(), host = host.lowercased()
    guard !host.isEmpty else { return nil }
    switch scheme {
    case "https": break
    case "http": guard host == "localhost" || host.hasSuffix(".localhost") else { return nil }
    default: return nil
    }
    let shown = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    let standard = scheme == "https" ? 443 : 80
    return port > 0 && port != standard ? "\(scheme)://\(shown):\(port)" : "\(scheme)://\(shown)"
  }

  /// The rpId this origin may use: the one the page named when the origin's host is it or under it, and it isn't a
  /// public suffix (`co.uk`, `github.io`); the host itself when the page named none. nil: refused (`SecurityError`).
  public static func rpID(requested: String?, host: String, suffixes: PublicSuffixList = .bundled) -> String? {
    let host = host.lowercased()
    guard !host.isEmpty else { return nil }
    guard let requested = requested?.lowercased(), requested != host else { return host }
    guard !requested.isEmpty, host.hasSuffix("." + requested), !isIPAddress(host) else { return nil }
    // A suffix of the host that is itself a public suffix names no one site.
    guard suffixes.publicSuffix(of: requested) != requested else { return nil }
    return requested
  }

  static func isIPAddress(_ host: String) -> Bool {
    host.contains(":") || host.split(separator: ".").allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
  }

  /// §5.8.1's JSON, in the order and form browsers write it (`crossOrigin` false: only main frames reach Dew).
  public static func clientDataJSON(kind: Kind, challenge: Data, origin: String) -> Data {
    let type = kind == .create ? "webauthn.create" : "webauthn.get"
    return Data(#"{"type":"\#(type)","challenge":"\#(challenge.base64URLEncoded)","origin":\#(jsonString(origin)),"crossOrigin":false}"#.utf8)
  }

  static func jsonString(_ s: String) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: [s], options: [.withoutEscapingSlashes])) ?? Data("[\"\"]".utf8)
    return String(decoding: data.dropFirst().dropLast(), as: UTF8.self)
  }

  // MARK: The store's calls (PasskeyService: `list`, `make`, `get`)

  public static func listCall(rpID: String, allow: [Data]) -> Data {
    json(["rpId": rpID, "allow": allow.map(\.base64URLEncoded)])
  }

  public static func makeCall(_ r: PageRequest, rpID: String, clientData: Data, browser: BrowserID) -> Data {
    json(["rpId": rpID, "clientDataHash": Data(SHA256.hash(data: clientData)).base64URLEncoded,
          "user": ["id": (r.userID ?? Data()).base64URLEncoded, "name": r.userName, "displayName": r.displayName],
          // §5.4.3: no parameters means ES256 and RS256.
          "algorithms": r.algorithms.isEmpty ? [-7, -257] : r.algorithms, "exclude": r.credentialIDs.map(\.base64URLEncoded),
          "uv": r.userVerification, "browserId": browser.rawValue, "mainFrame": true])
  }

  public static func getCall(_ r: PageRequest, rpID: String, clientData: Data, allow: [Data], browser: BrowserID) -> Data {
    json(["rpId": rpID, "clientDataHash": Data(SHA256.hash(data: clientData)).base64URLEncoded,
          "allow": allow.map(\.base64URLEncoded), "uv": r.userVerification, "browserId": browser.rawValue, "mainFrame": true])
  }

  /// `list`'s passkeys: (credential id, user handle, name, display name).
  public static func listed(_ answer: Data) -> [(id: Data, userID: Data, name: String, displayName: String)] {
    guard let d = (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any], d["status"] as? String == "ok" else { return [] }
    return (d["passkeys"] as? [[String: Any]] ?? []).compactMap { p in
      guard let id = (p["id"] as? String).flatMap({ Data(base64URLEncoded: $0) }) else { return nil }
      return (id, (p["userId"] as? String).flatMap { Data(base64URLEncoded: $0) } ?? Data(), p["name"] as? String ?? "",
              p["displayName"] as? String ?? "")
    }
  }

  static func json(_ object: [String: Any]) -> Data {
    (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
  }

  // MARK: Answers to the page (the shim builds the credential from them)

  /// Hands the request back to WebKit's own function (`modal`: without conditional mediation, for "a phone or security
  /// key" picked from a conditional request's list).
  public static func native(modal: Bool = false) -> [String: Any] { ["status": "native", "modal": modal] }

  public static func failure(_ name: String, _ message: String) -> [String: Any] { ["status": "error", "name": name, "message": message] }

  /// What the page gets for the person's no or a failure: browsers say nothing more (§13.4.7, no account probing).
  public static var notAllowed: [String: Any] { failure("NotAllowedError", "The operation either timed out or was not allowed.") }

  // MARK: Whether a request is Dew's to answer

  /// What happens to a page's request before any card: Dew asks (`ask`), or the page is answered now (`answer`).
  public enum Admission {
    /// Dew answers it, for `origin` and `rpID`; `ending` is a conditional request it takes the place of (its list goes,
    /// the page gets an AbortError), as Chromium's modal request ends a waiting conditional one.
    case ask(origin: String, rpID: String, ending: Int?)
    case answer([String: Any])
  }

  /// A request the page has open: its id and whether it's conditional (the list under the field).
  public struct Open: Sendable, Equatable {
    public var id: Int
    public var conditional: Bool
    public init(id: Int, conditional: Bool) { self.id = id; self.conditional = conditional }
  }

  /// The checks Chromium's makes before any UI, for a main-frame request from `scheme://host:port`:
  /// - a page shown past a certificate error (the person's Continue anyway) gets no WebAuthn at all, Dew's or WebKit's,
  ///   as on a Chromium page;
  /// - an insecure origin, or a request Dew leaves to WebKit, goes to WebKit's own;
  /// - an rpId that isn't the host or a registrable parent of it is a SecurityError;
  /// - one request at a time, as Chromium's one per frame: a second while one is open is refused, unless the open one
  ///   is conditional and the new one isn't (the new one ends it). An id the page already has open is refused too.
  public static func admit(_ r: PageRequest, scheme: String, host: String, port: Int, passedCertificateError: Bool,
                           open: [Open], suffixes: PublicSuffixList = .bundled) -> Admission {
    if passedCertificateError { return .answer(certificateError) }
    guard let origin = origin(scheme: scheme, host: host, port: port), !r.isForWebKit else { return .answer(native()) }
    guard let rpID = rpID(requested: r.rpID, host: host, suffixes: suffixes) else {
      return .answer(failure("SecurityError", "The operation is insecure."))
    }
    if open.contains(where: { $0.id == r.id }) { return .answer(pending) }
    var ending: Int?
    if let other = open.first {
      guard open.count == 1, other.conditional, !r.isConditional else { return .answer(pending) }
      ending = other.id
    }
    return .ask(origin: origin, rpID: rpID, ending: ending)
  }

  /// Chromium's words for a page past a certificate error.
  public static var certificateError: [String: Any] {
    failure("NotAllowedError", "WebAuthn is not supported on sites with TLS certificate errors.")
  }

  /// Chromium's words for a second request while one is open.
  public static var pending: [String: Any] { failure("NotAllowedError", "A request is already pending.") }

  /// A conditional request a modal one took the place of.
  public static var superseded: [String: Any] { failure("AbortError", "The request was replaced by another one.") }

  /// The store's answer to a create or sign-in as the page's answer (the shim makes the credential object of it).
  public static func reply(to r: PageRequest, store answer: Data, clientData: Data) -> [String: Any] {
    guard let d = (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any], let status = d["status"] as? String else {
      return notAllowed
    }
    switch (r.kind, status) {
    case (.create, "ok"):
      guard let authData = (d["authenticatorData"] as? String).flatMap({ Data(base64URLEncoded: $0) }),
            let attestation = d["attestationObject"] as? String, let id = d["credentialId"] as? String else { return notAllowed }
      var out: [String: Any] = ["status": "ok", "id": id, "clientDataJSON": clientData.base64URLEncoded,
                                "attestationObject": attestation, "authenticatorData": authData.base64URLEncoded,
                                "publicKeyAlgorithm": -7, "transports": ["internal"]]
      if let key = publicKeySPKI(authenticatorData: authData) { out["publicKey"] = key.base64URLEncoded }
      if r.credProps { out["credProps"] = true }
      return out
    case (.get, "ok"):
      guard let a = (d["assertions"] as? [[String: Any]])?.first, let id = a["credentialId"] as? String,
            let authData = a["authenticatorData"] as? String, let signature = a["signature"] as? String else { return notAllowed }
      return ["status": "ok", "id": id, "clientDataJSON": clientData.base64URLEncoded, "authenticatorData": authData,
              "signature": signature, "userHandle": (a["user"] as? [String: Any])?["userId"] as? String ?? ""]
    case (_, "excluded"):
      return failure("InvalidStateError", "The user attempted to register an authenticator that contains one of the credentials already registered with the relying party.")
    case (_, "noAlgorithm"):
      return failure("NotSupportedError", "The specified `pubKeyCredParams` are not supported.")
    default:
      return notAllowed
    }
  }

  /// The new passkey's public key as SubjectPublicKeyInfo (`getPublicKey()`), from its COSE key in the attested
  /// credential data: {… −2: x, −3: y} (`PasskeyAuthenticator.coseKey`).
  public static func publicKeySPKI(authenticatorData: Data) -> Data? {
    let d = [UInt8](authenticatorData)
    // rpIdHash 32, flags 1, signCount 4, AAGUID 16, length 2.
    guard d.count > 55, d[32] & 0x40 != 0 else { return nil }
    let length = Int(d[53]) << 8 | Int(d[54])
    guard let key = coseKey(Array(d[min(d.count, 55 + length)...])), let x = key[-2], let y = key[-3], x.count == 32, y.count == 32,
          let publicKey = try? P256.Signing.PublicKey(x963Representation: Data([0x04] + x + y)) else { return nil }
    return publicKey.derRepresentation
  }

  /// A COSE_Key's byte-string values by label, read as the CBOR map it is (labels and integer values up to 2^16, byte
  /// strings up to 255 bytes: a P-256 key's). Nil for anything else.
  static func coseKey(_ b: [UInt8]) -> [Int: [UInt8]]? {
    var i = 0
    func integer() -> Int? {
      guard i < b.count else { return nil }
      let head = b[i], major = head >> 5, info = Int(head & 0x1f)
      guard major <= 1 else { return nil }
      i += 1
      var n = info
      if info == 24, i < b.count { n = Int(b[i]); i += 1 }
      else if info == 25, i + 1 < b.count { n = Int(b[i]) << 8 | Int(b[i + 1]); i += 2 }
      else if info > 23 { return nil }
      return major == 0 ? n : -1 - n
    }
    guard let head = b.first, head >> 5 == 5 else { return nil }
    let count = Int(head & 0x1f)
    guard count < 24 else { return nil }
    i = 1
    var out: [Int: [UInt8]] = [:]
    for _ in 0..<count {
      guard let label = integer(), i < b.count else { return nil }
      if b[i] >> 5 == 2 {
        let info = Int(b[i] & 0x1f)
        var n = info, start = i + 1
        if info == 24, i + 1 < b.count { n = Int(b[i + 1]); start = i + 2 } else if info > 23 { return nil }
        guard start + n <= b.count else { return nil }
        out[label] = Array(b[start..<(start + n)])
        i = start + n
      } else if integer() == nil {
        return nil
      }
    }
    return out
  }

  // MARK: The page-world script

  /// At document start, in the page's world, main frame only (a frame's requests stay WebKit's). It replaces
  /// `CredentialsContainer.prototype.create/get` and the availability checks, keeping WebKit's own to hand back to.
  public static let shim = #"""
  (function () {
    'use strict';
    var CC = window.CredentialsContainer, PKC = window.PublicKeyCredential;
    var MC = window.MessageChannel, ME = window.MessageEvent, P = window.Promise;
    if (!CC || !PKC || !MC || !ME || !P || window.top !== window) return;
    // The channel to Dew's world (`relay`): this script's end stays in this closure; the other goes to the relay
    // before any of the page's scripts runs. Answers come back over it, each to the request it answers.
    var EV = '\#(channelEvent)', channel = new MC(), mine = channel.port1, theirs = channel.port2;
    var dispatch = EventTarget.prototype.dispatchEvent.bind(document);
    var send = mine.postMessage.bind(mine), waiting = Object.create(null), replies = 0, up = false;
    mine.onmessage = function (m) {
      var d = m.data;
      if (!d || typeof d !== 'object') return;
      var done = waiting[d.reply];
      if (!done) return;
      delete waiting[d.reply];
      done(d.ok === true, d.answer);
    };
    function offer() {
      if (up) return;
      up = !dispatch(new ME(EV, { ports: [theirs], cancelable: true }));
      if (up) document.removeEventListener(EV + '-up', offer, true);
    }
    document.addEventListener(EV + '-up', offer, true);
    offer();
    function post(body, done) {
      var r = ++replies;
      if (done) waiting[r] = done;
      send({ reply: r, body: body });
    }
    var origCreate = CC.prototype.create, origGet = CC.prototype.get;
    var origUVPAA = PKC.isUserVerifyingPlatformAuthenticatorAvailable;
    var origCaps = PKC.getClientCapabilities;
    var AttResp = window.AuthenticatorAttestationResponse, AssResp = window.AuthenticatorAssertionResponse;
    var DOMEx = window.DOMException, ObjectDefine = Object.defineProperty, ObjectCreate = Object.create;
    var seq = 0;

    function bytes(v) {
      if (v instanceof ArrayBuffer) return new Uint8Array(v);
      if (ArrayBuffer.isView(v)) return new Uint8Array(v.buffer, v.byteOffset, v.byteLength);
      throw new TypeError('not a BufferSource');
    }
    function b64(v) {
      var b = bytes(v), s = '';
      for (var i = 0; i < b.length; i++) s += String.fromCharCode(b[i]);
      return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
    }
    function buf(s) {
      s = String(s || '').replace(/-/g, '+').replace(/_/g, '/');
      while (s.length % 4) s += '=';
      var bin = atob(s), out = new Uint8Array(bin.length);
      for (var i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
      return out.buffer;
    }
    function ids(list) {
      var out = [];
      for (var i = 0; list && i < list.length; i++) if (list[i] && list[i].id) out.push(b64(list[i].id));
      return out;
    }
    function encode(kind, pk, mediation) {
      var r = { type: kind, challenge: b64(pk.challenge), hints: Array.isArray(pk.hints) ? pk.hints.map(String) : [] };
      if (mediation) r.mediation = String(mediation);
      if (kind === 'create') {
        var sel = pk.authenticatorSelection || {};
        r.rpId = pk.rp && pk.rp.id ? String(pk.rp.id) : '';
        r.user = { id: b64(pk.user.id), name: String(pk.user.name || ''), displayName: String(pk.user.displayName || '') };
        r.algorithms = (pk.pubKeyCredParams || []).filter(function (p) { return p && p.type === 'public-key'; })
          .map(function (p) { return Number(p.alg); });
        r.credentials = ids(pk.excludeCredentials);
        r.userVerification = String(sel.userVerification || 'preferred');
        if (sel.authenticatorAttachment) r.attachment = String(sel.authenticatorAttachment);
        r.credProps = !!(pk.extensions && pk.extensions.credProps);
      } else {
        r.rpId = pk.rpId ? String(pk.rpId) : '';
        r.credentials = ids(pk.allowCredentials);
        r.userVerification = String(pk.userVerification || 'preferred');
      }
      return r;
    }
    function own(o, props) {
      for (var k in props) ObjectDefine(o, k, { value: props[k], enumerable: true, configurable: true });
      return o;
    }
    function method(o, name, fn) { ObjectDefine(o, name, { value: fn, configurable: true, writable: true }); }
    function credential(kind, a) {
      var response, json;
      if (kind === 'create') {
        response = own(ObjectCreate(AttResp ? AttResp.prototype : Object.prototype),
          { clientDataJSON: buf(a.clientDataJSON), attestationObject: buf(a.attestationObject) });
        method(response, 'getTransports', function () { return a.transports.slice(); });
        method(response, 'getAuthenticatorData', function () { return buf(a.authenticatorData); });
        method(response, 'getPublicKey', function () { return a.publicKey ? buf(a.publicKey) : null; });
        method(response, 'getPublicKeyAlgorithm', function () { return a.publicKeyAlgorithm; });
        json = { clientDataJSON: a.clientDataJSON, attestationObject: a.attestationObject, authenticatorData: a.authenticatorData,
          transports: a.transports.slice(), publicKeyAlgorithm: a.publicKeyAlgorithm };
        if (a.publicKey) json.publicKey = a.publicKey;
      } else {
        response = own(ObjectCreate(AssResp ? AssResp.prototype : Object.prototype), {
          clientDataJSON: buf(a.clientDataJSON), authenticatorData: buf(a.authenticatorData), signature: buf(a.signature),
          userHandle: a.userHandle ? buf(a.userHandle) : null });
        json = { clientDataJSON: a.clientDataJSON, authenticatorData: a.authenticatorData, signature: a.signature };
        if (a.userHandle) json.userHandle = a.userHandle;
      }
      var extensions = a.credProps ? { credProps: { rk: true } } : {};
      var c = own(ObjectCreate(PKC.prototype), { id: a.id, rawId: buf(a.id), type: 'public-key', response: response,
        authenticatorAttachment: 'platform' });
      method(c, 'getClientExtensionResults', function () { return JSON.parse(JSON.stringify(extensions)); });
      method(c, 'toJSON', function () {
        return { id: a.id, rawId: a.id, type: 'public-key', authenticatorAttachment: 'platform', response: JSON.parse(JSON.stringify(json)),
          clientExtensionResults: JSON.parse(JSON.stringify(extensions)) };
      });
      return c;
    }
    function aborted(signal) {
      return signal.reason !== undefined ? signal.reason : new DOMEx('The operation was aborted.', 'AbortError');
    }
    function wrap(kind, orig) {
      return function (options) {
        var self = this, args = arguments;
        var pk = options && options.publicKey;
        if (!pk || typeof pk !== 'object' || !up) return orig.apply(self, args);
        var signal = options.signal;
        if (signal && signal.aborted) return P.reject(aborted(signal));
        var request;
        try { request = encode(kind, pk, options.mediation); } catch (e) { return orig.apply(self, args); }
        var id = ++seq;
        request.id = id;
        return new P(function (resolve, reject) {
          var done = false, timer = 0;
          function finish() {
            done = true;
            if (timer) clearTimeout(timer);
            if (signal) signal.removeEventListener('abort', onAbort);
          }
          function onAbort() {
            if (done) return;
            finish();
            post({ type: 'abort', id: id });
            reject(aborted(signal));
          }
          if (signal) signal.addEventListener('abort', onAbort);
          var ms = Number(pk.timeout);
          if (ms > 0 && options.mediation !== 'conditional') {
            timer = setTimeout(function () {
              if (done) return;
              finish();
              post({ type: 'abort', id: id });
              reject(new DOMEx('The operation either timed out or was not allowed.', 'NotAllowedError'));
            }, Math.max(ms, 60000));
          }
          post(request, function (ok, a) {
            if (done) return;
            finish();
            if (!ok) {
              resolve(orig.apply(self, args));
            } else if (!a || a.status === 'native') {
              var o = options;
              if (a && a.modal) { o = Object.assign({}, options); delete o.mediation; }
              resolve(orig.call(self, o));
            } else if (a.status === 'ok') {
              resolve(credential(kind, a));
            } else {
              reject(new DOMEx(a.message || 'The operation either timed out or was not allowed.', a.name || 'NotAllowedError'));
            }
          });
        });
      };
    }
    ObjectDefine(CC.prototype, 'create', { value: wrap('create', origCreate), writable: true, configurable: true });
    ObjectDefine(CC.prototype, 'get', { value: wrap('get', origGet), writable: true, configurable: true });
    function caps() {
      return new P(function (resolve) {
        if (!up) return resolve({});
        post({ type: 'caps' }, function (ok, a) { resolve(ok && a && typeof a === 'object' ? a : {}); });
      });
    }
    ObjectDefine(PKC, 'isUserVerifyingPlatformAuthenticatorAvailable', { value: function () {
      return caps().then(function (a) {
        if (a.uvpaa) return true;
        return origUVPAA ? origUVPAA.call(PKC) : false;
      });
    }, writable: true, configurable: true });
    ObjectDefine(PKC, 'isConditionalMediationAvailable', { value: function () { return P.resolve(true); },
      writable: true, configurable: true });
    if (origCaps) ObjectDefine(PKC, 'getClientCapabilities', { value: function () {
      return P.all([origCaps.call(PKC).catch(function () { return {}; }), caps()]).then(function (r) {
        var out = Object.assign({}, r[0]);
        out.conditionalGet = true;
        out.passkeyPlatformAuthenticator = true;
        if (r[1].uvpaa) out.userVerifyingPlatformAuthenticator = true;
        return out;
      });
    }, writable: true, configurable: true });
  })();
  """#
}

/// A WebKit page's create or sign-in as a request of Dew's passkey card (`PasskeyModal`), in the steps Chromium's dialog
/// gives it with Dew's store (patch 0029 with 0067): Dew's save card ("Save a passkey for github.com?"), the sign-in card
/// for one of Dew's passkeys, or the list of Dew's passkeys and the other ways. Save, Continue or a passkey's row runs the
/// store's call (`run`), whose Touch ID the card's touch already answered or the store asks for; a way Dew doesn't answer
/// (a phone or security key, Passwords) hands the request back to WebKit (`end(.native)`); Cancel refuses it.
@MainActor
public final class WebKitPasskeyRequest: PasskeyRequest {
  public enum End: Equatable {
    /// The store's answer (`PasskeyService`'s JSON) to a create or sign-in.
    case store(Data)
    /// WebKit's own function takes the request.
    case native
    /// The person said no (`NotAllowedError`).
    case refused
  }

  public private(set) var state: PasskeyState
  public var onChange: (@MainActor () -> Void)?
  public var onClose: (@MainActor (_ succeeded: Bool) -> Void)?
  public private(set) var isClosed = false
  public private(set) var didSucceed = false
  public let browser: BrowserID?
  /// The store's call: a create (`credential` nil), or a sign-in with that passkey.
  private let run: @MainActor (_ credential: Data?) async -> Data
  private let end: @MainActor (End) -> Void
  private var ended = false
  private var running: Task<Void, Never>?
  private let firstStep: PasskeyState.Step

  /// The ways besides Dew's: a phone, tablet or security key (macOS's sheet has both), and Passwords where this app
  /// may use Apple's passkeys.
  public static func otherWays(passwords: Bool) -> [PasskeyState.Mechanism] {
    [PasskeyState.Mechanism(kind: .hybrid)] + (passwords ? [PasskeyState.Mechanism(kind: .icloud)] : [])
  }

  /// "Save a passkey for `rpID`?" for `user`.
  public init(createFor rpID: String, user: PasskeyState.Account, offTheRecord: Bool, otherWays: [PasskeyState.Mechanism],
              browser: BrowserID?, run: @escaping @MainActor (Data?) async -> Data, end: @escaping @MainActor (End) -> Void) {
    self.browser = browser
    self.run = run
    self.end = end
    firstStep = .chromeProfileCreatePasskey
    state = PasskeyState(step: .chromeProfileCreatePasskey, isCreate: true, rpID: rpID, securityKeyOnQR: true, offTheRecord: offTheRecord,
                         mechanisms: [PasskeyState.Mechanism(kind: .internal)] + otherWays, user: user)
  }

  /// A sign-in on `rpID` with one of `passkeys` (Dew's, for the site and the page's allow list; at least one).
  public init(signInTo rpID: String, passkeys: [(id: Data, userID: Data, name: String, displayName: String)],
              otherWays: [PasskeyState.Mechanism], browser: BrowserID?, run: @escaping @MainActor (Data?) async -> Data,
              end: @escaping @MainActor (End) -> Void) {
    self.browser = browser
    self.run = run
    self.end = end
    credentials = passkeys.map { $0.id }
    let rows = passkeys.map {
      PasskeyState.Mechanism(kind: .credential, name: $0.name, displayName: $0.displayName, source: "dew", userHandle: $0.userID)
    }
    firstStep = rows.count == 1 ? .selectPriorityMechanism : .mechanismSelection
    state = PasskeyState(step: firstStep, rpID: rpID, securityKeyOnQR: true, mechanisms: rows + otherWays,
                         priorityMechanism: rows.count == 1 ? 0 : nil)
  }
  /// The credential id of each of Dew's rows, in order (the first mechanisms).
  private var credentials: [Data] = []

  @discardableResult
  public func perform(_ action: PasskeyAction) -> Bool {
    guard !isClosed else { return false }
    if state.uiDisabled, action != .cancel { return false }
    switch (action, state.step) {
    case (.cancel, _):
      // The store's call stops too: a canceled request saves nothing, and macOS's sheet for it goes.
      running?.cancel()
      finish(.refused)
      close(false)
    case (.createPasskeyAccept, .chromeProfileCreatePasskey):
      start(nil)
    case (.priorityConfirm, .selectPriorityMechanism):
      guard let i = state.priorityMechanism else { return false }
      return choose(i)
    case (.startOver, .selectPriorityMechanism), (.startOver, .chromeProfileCreatePasskey):
      show(.mechanismSelection)
    case (.startOver, _):
      show(firstStep)
    case (.mechanism(let i), .mechanismSelection):
      return choose(i)
    default:
      return false
    }
    return true
  }

  public func enterPIN(_ pin: String) -> Bool { false }

  /// The page gave up (its signal, its timeout, or its document went): the card goes, and nothing answers it.
  public func pageGaveUp() {
    ended = true
    running?.cancel()
    close(false)
  }

  private func choose(_ i: Int) -> Bool {
    guard state.mechanisms.indices.contains(i) else { return false }
    switch state.mechanisms[i].kind {
    case .internal:
      show(.chromeProfileCreatePasskey)
    case .credential where i < credentials.count:
      start(credentials[i])
    default:
      finish(.native)
      close(false)
    }
    return true
  }

  private func show(_ step: PasskeyState.Step) {
    state.step = step
    onChange?()
  }

  private func start(_ credential: Data?) {
    guard running == nil else { return }
    state.uiDisabled = true
    onChange?()
    running = Task { @MainActor [weak self] in
      guard let self else { return }
      let answer = await self.run(credential)
      guard !Task.isCancelled, !self.isClosed else { return }
      self.running = nil
      let status = ((try? JSONSerialization.jsonObject(with: answer)) as? [String: Any])?["status"] as? String
      self.finish(.store(answer))
      if status == "ok" {
        self.didSucceed = true
        self.close(true)
      } else if status == "excluded" {
        // "Already saved in Dew" (the card reads the store's answer), until the person closes it.
        self.state.uiDisabled = false
        self.state.canTryAgain = false
        self.show(.keyAlreadyRegistered)
      } else {
        self.close(false)
      }
    }
  }

  private func finish(_ how: End) {
    guard !ended else { return }
    ended = true
    end(how)
  }

  private func close(_ succeeded: Bool) {
    guard !isClosed else { return }
    isClosed = true
    onChange?()
    onClose?(succeeded)
  }
}
