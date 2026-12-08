import DewCore
import Foundation

/// A server's own sign-in card (HTTP Basic or Digest) with Dew Keychain (`PasswordsController+HTTPAuth.swift` has the
/// rules): the card offers the host's saved logins and fills one after Touch ID in the card (`HTTPAuthModal`), and the
/// answer the person sends is kept for "Save password?" once the server lets the page load.
extension PasswordsSystem {
  /// `request` as the card asks it: with Dew Keychain beside it while Dew is the default password manager (not for a
  /// proxy), else as it is. `pageID`: the page (or pop-up page) that asked; nil fills but offers no save.
  func keychainHTTPAuth(_ request: any HTTPAuthRequest, pageID: UUID?) -> any HTTPAuthRequest {
    guard controller.isActive, !request.isProxy else { return request }
    // The server asking again turned the last answer down; a fill it turned down isn't filled again in the page.
    let fills = pageID.map { controller.httpAuthChallenged(tabID: $0, origin: request.origin, realm: request.realm) } ?? true
    return KeychainHTTPAuthRequest(request, pageID: pageID, system: self, fills: fills)
  }

  /// The page (or pop-up page) `browser` shows, as the save prompt and `tabDidNavigate` know it. A pop-up whose page
  /// has no id yet (opened straight to a server's sign-in: no card or login script made one) gets its own, under
  /// `opener`, so its sign-in is offered for saving as a pop-up's login form is.
  func pageID(of browser: any BrowserHandle, opener: UUID?) -> UUID? {
    popupPageID(of: browser) ?? pageOfBrowser(browser) ?? opener.map { popupPageID(for: browser, openerTabID: $0) }
  }

  /// A pick in a server's sign-in card where Dew's fill card can't ask (no Touch ID in Dew's view): where fills share
  /// the lists' unlock (the unlock choice), one still open answers at once; else macOS's prompt (Touch ID or the Mac's
  /// password). No toast on a no: the card stays, and the person types instead.
  func httpAuthSheet(reason: String) async -> Bool {
    applyUnlockChoice()
    let ask: @MainActor () async -> Bool = { [weak self] in await self?.authenticator.authenticate(reason: reason) ?? false }
    return sharesUnlock ? await managerUnlock.unlock(authenticate: ask) : await ask()
  }

  /// macOS's words for a fill of `credential` in a server's sign-in card.
  static func httpAuthReason(_ credential: SavedCredential) -> String {
    "fill your credentials from keychain on \(credential.prettyHost)"
  }
}

/// A server's sign-in question with Dew Keychain beside it (`PasswordsSystem.keychainHTTPAuth`): its card fills from the
/// store (`HTTPAuthModal`), and its answer is noted for the save before it goes to the engine.
@MainActor
final class KeychainHTTPAuthRequest: HTTPAuthRequest {
  let inner: any HTTPAuthRequest
  let pageID: UUID?
  private weak var system: PasswordsSystem?
  /// False when the server turned down this card's fill a moment ago: the person types instead.
  let fills: Bool
  /// The host's saved logins the card offers, in Dew's order (none when it doesn't fill).
  let logins: [SavedCredential]
  /// The login picked in the card: kept with the question, so a card drawn again (its page shown again, or a fill card
  /// over it gone) shows the same.
  var picked = 0
  /// What the card filled from Dew Keychain, after the person's yes (`fill`).
  private(set) var filled: (username: String, password: String)?
  /// The card showing now: a fill made while another card was over it reaches the one drawn.
  var onFill: (((username: String, password: String)) -> Void)?
  /// The person closed the list (Esc, or typing in a field): a card drawn again doesn't open it again.
  var listClosed = false
  /// The card was answered (Log In, Cancel, or its page gone): a yes that comes after fills nothing.
  private(set) var responded = false

  init(_ inner: any HTTPAuthRequest, pageID: UUID?, system: PasswordsSystem, fills: Bool) {
    self.inner = inner
    self.pageID = pageID
    self.system = system
    self.fills = fills
    logins = fills ? system.controller.httpAuthCredentials(origin: inner.origin, isProxy: inner.isProxy) : []
  }

  var origin: URL? { inner.origin }
  var realm: String { inner.realm }
  var isProxy: Bool { inner.isProxy }
  var passwords: PasswordsSystem? { system }

  /// After the person's yes (a touch, the fill card's or macOS's prompt's): reads `credential`'s password and fills the
  /// card with it. False when the store won't give it, or the card was answered meanwhile (nothing is read then).
  @discardableResult
  func fill(_ credential: SavedCredential) -> Bool {
    guard !responded, let password = try? system?.controller.store.password(host: credential.host, username: credential.username) else { return false }
    let first = filled == nil
    filled = (credential.username, password)
    // That a password was filled, never where (docs/analytics.md).
    if first { Analytics.capture(.passwordFilled) }
    onFill?((credential.username, password))
    return true
  }

  func respond(username: String?, password: String?) {
    responded = true
    if let pageID, let username, let password, let controller = system?.controller {
      controller.httpAuthAnswered(tabID: pageID, origin: origin, realm: realm, isProxy: isProxy, username: username,
                                  password: password, filled: filled.map { $0 == (username, password) } ?? false)
    }
    inner.respond(username: username, password: password)
  }
}
