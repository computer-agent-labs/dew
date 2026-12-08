import Foundation

/// A server's own sign-in (HTTP Basic or Digest: the card the page's server asks for, with no form on a page) and Dew
/// Keychain, while Dew is the default password manager:
/// - the card fills with a saved login for the challenge's host, that exact host's only (`httpAuthCredentials`). The
///   store keeps no port, so a sign-in at `localhost:8080` uses the login saved for `localhost`. On plain http, other
///   than loopback, only a login last saved over plain http fills (`httpAuthFills`);
/// - when the server turns the fill down, that origin and realm's cards in the page aren't filled again until its next
///   document (`httpAuthChallenged` says so);
/// - the person's answer is kept for the page (`httpAuthAnswered`) until the server takes it: the page's next document
///   starts on that host within `httpAuthSaveWindow` (`httpAuthPageLoaded`), and "Save password?" or "Update password?"
///   asks (`offerSave`), judged by that exact host's logins only, as the fill is (`httpAuthPendingSave`): a form login of
///   another host of the site is neither updated with it nor counted as saving it. The server asking again for the same
///   origin and realm before that is its no (`httpAuthChallenged`): nothing is offered. The save records the card's
///   scheme (`SavedCredential.overPlainHTTP`), as a form's save records its page's;
/// - never for a proxy's sign-in, or a page that isn't http(s).
extension PasswordsController {
  struct HTTPAuthAnswer: Equatable, Sendable {
    /// The challenge's origin (scheme, host and port) and realm: another challenge with both is the server's no.
    var origin: String
    var realm: String
    /// The login's host in the store (`SiteMatching.host(of:)`).
    var host: String
    var username: String
    var password: String
    /// The card's fill from Dew Keychain, sent as filled: a no to it isn't filled again (`PasswordsSystem`).
    var filled: Bool
    var at: Date
    /// The challenge came over plain http (the save carries the mark, `SavedCredential.overPlainHTTP`).
    var overPlainHTTP = false
  }

  /// The saved logins a server's sign-in card fills with, in the order Dew lists them: the challenge host's own, never
  /// the rest of its site (a server's sign-in is that server's), and on plain http only the ones `httpAuthFills` allows.
  public func httpAuthCredentials(origin: URL?, isProxy: Bool) -> [SavedCredential] {
    guard isActive, !isProxy, let origin, let host = SiteMatching.host(of: origin) else { return [] }
    return credentials(forPageHost: host).filter { $0.host == host && Self.httpAuthFills($0, origin: origin) }
  }

  /// Whether `credential` may fill a server's sign-in card at `origin`. The card's scheme decides, as Chrome keys these
  /// logins by scheme: on https, any of the host's logins; on plain http, only one last saved over plain http (from a
  /// form page or a card there, `SavedCredential.overPlainHTTP`), so a login saved over https is never sent to someone
  /// answering for its host unencrypted on the network; loopback (localhost, 127/8, ::1) never leaves the Mac, so it
  /// fills as https does. A server's sign-in card only: form fills on pages keep their own rules, whatever the mark.
  /// Logins saved before the mark existed carry none, so they don't fill a plain-http card until saved there once.
  nonisolated static func httpAuthFills(_ credential: SavedCredential, origin: URL) -> Bool {
    !httpAuthNeedsPlainHTTPLogin(origin) || credential.overPlainHTTP
  }

  /// A plain-http challenge from anywhere but loopback: only logins saved over plain http fill it (`httpAuthFills`).
  nonisolated static func httpAuthNeedsPlainHTTPLogin(_ origin: URL) -> Bool {
    guard origin.scheme?.lowercased() == "http" else { return false }
    return !(origin.host.map(isLoopbackHost) ?? false)
  }

  /// A server asks the page for a sign-in; returns whether its card may fill from Dew Keychain. When the person answered
  /// the same origin and realm on this page and it hasn't loaded since, the server turned that answer down: it is
  /// forgotten (never offered for saving), and when it was Dew Keychain's fill, that origin and realm's cards in the page
  /// don't fill again until its next document.
  public func httpAuthChallenged(tabID: UUID, origin: URL?, realm: String) -> Bool {
    guard let key = origin.flatMap(Self.originString) else { return true }
    let refusal = Self.httpAuthKey(key, realm)
    if let answer = httpAuthAnswers[tabID], answer.origin == key, answer.realm == realm {
      httpAuthAnswers[tabID] = nil
      if answer.filled { httpAuthRefusedFills[tabID, default: []].insert(refusal) }
    }
    return httpAuthRefusedFills[tabID]?.contains(refusal) != true
  }

  static func httpAuthKey(_ origin: String, _ realm: String) -> String { origin + "\u{1}" + realm }

  /// How long after a server's sign-in the page's load still counts as the server's yes (`httpAuthPageLoaded`).
  static let httpAuthSaveWindow: TimeInterval = 30

  /// The person pressed Log In on a server's sign-in card (`filled`: with Dew Keychain's fill, unchanged).
  public func httpAuthAnswered(tabID: UUID, origin: URL?, realm: String, isProxy: Bool, username: String, password: String,
                               filled: Bool = false) {
    guard isActive, !isProxy, !username.isEmpty, !password.isEmpty, let origin, let key = Self.originString(origin),
          let host = SiteMatching.host(of: origin) else {
      httpAuthAnswers[tabID] = nil
      return
    }
    httpAuthAnswers[tabID] = HTTPAuthAnswer(origin: key, realm: realm, host: host, username: username, password: password,
                                            filled: filled, at: now(), overPlainHTTP: origin.scheme?.lowercased() == "http")
  }

  /// The page's next main document started (`PasswordsSystem.tabDidNavigate`; `url` nil reads `mainFrameURL`): a server
  /// that took the page's answer. Offered for saving when that document is on the challenge's host and came within
  /// `httpAuthSaveWindow` of the answer; the answer goes either way.
  public func httpAuthPageLoaded(tabID: UUID, url: URL? = nil) {
    httpAuthRefusedFills[tabID] = nil
    guard let answer = httpAuthAnswers.removeValue(forKey: tabID), isActive,
          now().timeIntervalSince(answer.at) <= Self.httpAuthSaveWindow,
          SiteMatching.host(of: url ?? mainFrameURL(tabID)) == answer.host else { return }
    let origin = URL(string: answer.origin)
    offerSave(tabID: tabID, httpAuthPendingSave(host: answer.host, username: answer.username, password: answer.password,
                                                overPlainHTTP: answer.overPlainHTTP,
                                                markNeeded: origin.map(Self.httpAuthNeedsPlainHTTPLogin) ?? false))
  }

  /// What a server's sign-in taken on `host` asks, by that host's logins only (the ones its card fills with): its login
  /// with this username decides (the same password asks nothing, another offers the update); else nothing when one of
  /// its logins has this username (case and surrounding spaces aside) and this password; else a new login. Nil when the
  /// store won't say. `markNeeded` (a plain-http card, not loopback): only marked logins count as saved for it, so the
  /// person's own login saved over https, typed here, asks "Save password?" again, and saving marks it.
  func httpAuthPendingSave(host: String, username: String, password: String, overPlainHTTP: Bool,
                           markNeeded: Bool) -> PendingSave? {
    do {
      let logins = allCredentials().filter { $0.host == host }
      let counts = { (credential: SavedCredential) in !markNeeded || credential.overPlainHTTP }
      if let own = try store.password(host: host, username: username) {
        if own != password {
          return PendingSave(host: host, username: username, password: password, isUpdate: true, overPlainHTTP: overPlainHTTP)
        }
        if logins.first(where: { $0.username == username }).map(counts) ?? true { return nil }
        return PendingSave(host: host, username: username, password: password, isUpdate: false, overPlainHTTP: overPlainHTTP)
      }
      let key = Self.usernameKey(username)
      for credential in logins where counts(credential) && Self.usernameKey(credential.username) == key {
        if try store.password(host: host, username: credential.username) == password { return nil }
      }
      return PendingSave(host: host, username: username, password: password, isUpdate: false, overPlainHTTP: overPlainHTTP)
    } catch {
      return nil
    }
  }
}

/// The saved logins a server's sign-in card offers in the list under its username field (the list a page's login field
/// shows, with Touch ID on its highlighted row: `ListTouchPicking`). A touch is armed for the highlighted login by its
/// identity, and picks it only while that login is still the highlighted one (`touched`); the card then fills it with no
/// other ask (`onTouch`).
@MainActor
public final class HTTPAuthLoginList: ListTouchPicking {
  public let logins: [SavedCredential]
  /// The highlighted login.
  public var selected = 0
  /// A recognized touch on the highlighted login, with its proof: the card fills it.
  public var onTouch: ((SavedCredential, TouchProof) -> Void)?
  private let shownAt: Date
  private let delay: TimeInterval
  private var arm: ListTouchArm?
  private var arms = 0

  /// `delay`: a touch isn't taken for this long after the list shows (a finger already resting on the sensor).
  public init(logins: [SavedCredential], shownAt: Date = Date(), delay: TimeInterval = 0.5) {
    self.logins = logins
    self.shownAt = shownAt
    self.delay = delay
  }

  private var highlighted: SavedCredential? { logins.indices.contains(selected) ? logins[selected] : nil }

  public func touchRow(tabID: UUID) -> ListTouchRow? { highlighted.map { .login($0.id) } }
  public func touchFocus(tabID: UUID) -> Int { 0 }
  public func touchArmableAt(tabID: UUID) -> Date? { shownAt.addingTimeInterval(delay) }

  public func armTouch(tabID: UUID) -> ListTouchArm? {
    guard let row = touchRow(tabID: tabID), Date() >= shownAt.addingTimeInterval(delay) else { return nil }
    arms += 1
    let next = ListTouchArm(tabID: tabID, token: "", frameOrigin: "", focus: 0, row: row, id: arms)
    arm = next
    return next
  }

  public func touched(_ touch: ListTouchArm) -> Bool {
    guard arm == touch else { return false }
    arm = nil
    guard touchRow(tabID: touch.tabID) == touch.row, let login = highlighted else { return false }
    onTouch?(login, TouchProof())
    return true
  }

  public func disarmTouch(tabID: UUID) { arm = nil }
}
