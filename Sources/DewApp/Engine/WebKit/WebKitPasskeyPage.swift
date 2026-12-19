import AppKit
import DewCore
import Security
import WebKit

/// One WebKit page's passkey requests (`WebKitPasskeys.shim`, docs/passkeys-dew-store.md, "WebKit pages"): each create
/// or sign-in the page's main frame asks Dew becomes Dew's passkey card (`WebKitPasskeyRequest`), or Dew's passkeys in
/// the list under its sign-in field for a conditional request, and is answered with the store's credential, a refusal,
/// or "WebKit's own" (`native`). The origin is the frame's as WebKit gives it, never what the page says.
@MainActor
final class WebKitPasskeyPage: NSObject, WKScriptMessageHandlerWithReply {
  weak var page: WebKitBrowserHandle?
  /// The store that answers (the engine's; nil: every request is WebKit's own).
  var store: () -> (any PasskeyStoreHost)? = { nil }

  private struct Pending {
    var request: WebKitPasskeys.PageRequest
    var rpID: String
    var clientData: Data
    var reply: (Any?) -> Void
    /// Its card (a modal request).
    var card: WebKitPasskeyRequest?
    /// A conditional request's passkeys in Dew's list (credential ids).
    var offered: [Data] = []
    /// A pick from the list is being answered.
    var picking: Task<Void, Never>?
  }
  private var pending: [Int: Pending] = [:]

  /// This app may hand pages Apple's passkeys (the browser passkey capability): "Passwords" is one of the card's ways.
  static let canUseApplePasskeys: Bool = {
    guard let task = SecTaskCreateFromSelf(nil) else { return false }
    return SecTaskCopyValueForEntitlement(task, ApplePasswordsHelperRoute.entitlement as CFString, nil) != nil
  }()

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                             replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
    let reply: (Any?) -> Void = { replyHandler($0, nil) }
    guard let page, message.webView === page.webView, message.frameInfo.isMainFrame, message.world == WebKitPageScripts.world,
          let body = message.body as? [String: Any], let type = body["type"] as? String else {
      return reply(WebKitPasskeys.native())
    }
    switch type {
    case "caps":
      reply(["uvpaa": store()?.canVerifyPerson ?? false])
    case "abort":
      if let id = (body["id"] as? NSNumber)?.intValue { gaveUp(id) }
      reply(nil)
    default:
      guard let request = WebKitPasskeys.PageRequest(message: body) else { return reply(WebKitPasskeys.native()) }
      let origin = message.frameInfo.securityOrigin
      let open = pending.map { WebKitPasskeys.Open(id: $0.key, conditional: $0.value.request.isConditional) }
      let admission = WebKitPasskeys.admit(request, scheme: origin.protocol, host: origin.host, port: origin.port,
                                           passedCertificateError: page.passedCertificateError(), open: open)
      guard case .ask(let serialized, let rpID, let ending) = admission else {
        if case .answer(let value) = admission { reply(value) }
        return
      }
      guard let store = store() else { return reply(WebKitPasskeys.native()) }
      if let ending { end(ending, WebKitPasskeys.superseded) }
      let clientData = WebKitPasskeys.clientDataJSON(kind: request.kind, challenge: request.challenge, origin: serialized)
      pending[request.id] = Pending(request: request, rpID: rpID, clientData: clientData, reply: reply)
      switch request.kind {
      case .create: create(request.id, store: store, page: page)
      case .get: Task { @MainActor in await self.signIn(request.id, store: store, page: page) }
      }
    }
  }

  // MARK: Requests

  private func create(_ id: Int, store: any PasskeyStoreHost, page: WebKitBrowserHandle) {
    guard let p = pending[id], let userID = p.request.userID, !userID.isEmpty else { return answer(id, WebKitPasskeys.native()) }
    let call = WebKitPasskeys.makeCall(p.request, rpID: p.rpID, clientData: p.clientData, browser: page.id)
    let card = WebKitPasskeyRequest(
      createFor: p.rpID, user: PasskeyState.Account(name: p.request.userName, displayName: p.request.displayName),
      offTheRecord: page.profile.isIncognito, otherWays: WebKitPasskeyRequest.otherWays(passwords: Self.canUseApplePasskeys),
      browser: page.id, run: { _ in await store.handle(kind: "make", json: call) },
      end: { [weak self] in self?.ended(id, $0) })
    present(card, id: id, page: page)
  }

  private func signIn(_ id: Int, store: any PasskeyStoreHost, page: WebKitBrowserHandle) async {
    guard let p = pending[id] else { return }
    let passkeys = WebKitPasskeys.listed(await store.handle(kind: "list", json: WebKitPasskeys.listCall(rpID: p.rpID, allow: p.request.credentialIDs)))
    guard pending[id] != nil, !page.closed else { return }
    // None of Dew's for the site: WebKit's own (macOS's sheet where this app may use it).
    guard !passkeys.isEmpty else { return answer(id, WebKitPasskeys.native()) }
    let call = { (credential: Data) in
      WebKitPasskeys.getCall(p.request, rpID: p.rpID, clientData: p.clientData, allow: [credential], browser: page.id)
    }
    if p.request.isConditional {
      // Dew's list under the sign-in field, as on a Chromium page (patch 0067's conditional handler).
      pending[id]?.offered = passkeys.map { $0.id }
      let suggestions = passkeys.map {
        PasskeySuggestion(credentialID: $0.id, rpID: p.rpID, userName: $0.name, displayName: $0.displayName, source: .dew)
      }
      (page.delegate as? any PasskeyAutofillDelegate)?.browser(page, offersPasskeys: suggestions, otherDevice: true)
      return
    }
    let card = WebKitPasskeyRequest(
      signInTo: p.rpID, passkeys: passkeys, otherWays: WebKitPasskeyRequest.otherWays(passwords: Self.canUseApplePasskeys),
      browser: page.id, run: { credential in
        guard let credential else { return Data(#"{"status":"error"}"#.utf8) }
        return await store.handle(kind: "get", json: call(credential))
      },
      end: { [weak self] in self?.ended(id, $0) })
    present(card, id: id, page: page)
  }

  private func present(_ card: WebKitPasskeyRequest, id: Int, page: WebKitBrowserHandle) {
    pending[id]?.card = card
    guard let delegate = page.delegate else {
      card.perform(.cancel)
      return
    }
    delegate.browser(page, requestsPasskey: card)
  }

  /// The card's end: the page's answer.
  private func ended(_ id: Int, _ how: WebKitPasskeyRequest.End) {
    guard let p = pending[id] else { return }
    switch how {
    case .store(let data): answer(id, WebKitPasskeys.reply(to: p.request, store: data, clientData: p.clientData))
    case .native: handBack(id, WebKitPasskeys.native())
    case .refused: answer(id, WebKitPasskeys.notAllowed)
    }
  }

  /// A request that goes to WebKit's own function after Dew's card or list. WebKit refuses one whose document isn't
  /// focused ("The document is not focused."), and the card had the keyboard: so the page takes it back once the card
  /// has gone, and the request goes on when the page's document says it's focused (a second at most: a window that
  /// isn't key never is, and WebKit then answers as it would have).
  private func handBack(_ id: Int, _ value: [String: Any]) {
    guard let page, pending[id] != nil else { return answer(id, value) }
    Task { @MainActor [weak self, weak page] in
      await Task.yield()  // the card closes first
      page?.focusContent()
      for _ in 0..<20 {
        guard let page, self?.pending[id] != nil else { break }
        if await page.documentHasFocus() { break }
        try? await Task.sleep(for: .milliseconds(50))
      }
      self?.answer(id, value)
    }
  }

  private func answer(_ id: Int, _ value: [String: Any]) {
    guard let p = pending.removeValue(forKey: id) else { return }
    if !p.offered.isEmpty, let page { (page.delegate as? any PasskeyAutofillDelegate)?.browserPasskeysEnded(page) }
    p.reply(value)
  }

  /// The page's signal or timeout ended a request: its card and its list go.
  private func gaveUp(_ id: Int) { end(id, WebKitPasskeys.notAllowed) }

  /// A request ends before its card or list answered: they go, and the page gets `value`.
  private func end(_ id: Int, _ value: [String: Any]) {
    guard let p = pending[id] else { return }
    p.picking?.cancel()
    p.card?.pageGaveUp()
    answer(id, value)
  }

  // MARK: The list under the field (`PasskeyAutofillHandle`)

  private var conditional: (id: Int, pending: Pending)? {
    pending.first { !$0.value.offered.isEmpty }.map { ($0.key, $0.value) }
  }

  /// A pick from Dew's list: the conditional request signs in with it (the store asks for Touch ID, or takes the list's touch).
  func select(_ credentialID: Data) -> Bool {
    guard let page, let store = store(), let waiting = conditional, waiting.pending.picking == nil,
          waiting.pending.offered.contains(credentialID) else { return false }
    let (id, p) = waiting
    let call = WebKitPasskeys.getCall(p.request, rpID: p.rpID, clientData: p.clientData, allow: [credentialID], browser: page.id)
    pending[id]?.picking = Task { @MainActor [weak self] in
      let data = await store.handle(kind: "get", json: call)
      guard !Task.isCancelled, let self, let p = self.pending[id] else { return }
      let status = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["status"] as? String
      // A no leaves the request waiting in the list, as Chromium's does.
      guard status == "ok" else {
        self.pending[id]?.picking = nil
        return
      }
      self.answer(id, WebKitPasskeys.reply(to: p.request, store: data, clientData: p.clientData))
    }
    return true
  }

  /// "Use a phone or security key": WebKit's own sign-in, without conditional mediation (macOS's sheet).
  func useAnotherDevice() -> Bool {
    guard let waiting = conditional else { return false }
    handBack(waiting.id, WebKitPasskeys.native(modal: true))
    return true
  }

  /// The document went (a main-frame commit, its process ended, the page closed): its requests and cards go.
  func documentEnded() {
    for id in Array(pending.keys) { end(id, WebKitPasskeys.notAllowed) }
  }
}

extension WebKitBrowserHandle: PasskeyAutofillHandle {
  func selectPasskeyNow(_ credentialID: Data) -> Bool { passkeys.select(credentialID) }
  func usePasskeyFromAnotherDeviceNow() -> Bool { passkeys.useAnotherDevice() }
}
