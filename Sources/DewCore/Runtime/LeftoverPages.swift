import Foundation

/// Pages that are left behind once they've done their job, and close by themselves (Arc does the same):
/// - **App links**: a page that opened another app by itself (Zoom's join page, Slack's, Teams' and Notion's "open in
///   the app" pages) has nothing left to do once the app took the link: it goes back to the page before it in its tab,
///   else it closes and the person is back on the page that opened it (else the page they were on before). A page
///   where the person clicked "Open in app" themselves stays: they're using it.
/// - **Sign-in pages**: a page another page opened for signing in (a subpage or a pop-up) that went to a sign-in page
///   on another site and was sent back to the opener's site, signed in, closes when it doesn't close itself; the opener
///   is shown and reloaded, so the person is signed in where they started.
/// Closing says so in a toast with Undo.
public enum LeftoverPages {
  /// A sign-in page back on its opener's site gets this long after loading to close itself: its script usually hands
  /// the result to the opener first (`window.opener.postMessage`), which closing it early would break.
  public static let signInGrace: TimeInterval = 2

  /// A launcher page that handed its link to an app: the entry to go back to in its tab, the nearest earlier page of
  /// another site (the launcher's own pages, a hash change or a redirect of it, would launch the app again) that isn't
  /// a sign-in page (Google's "Continue" before Superhuman's or Zoom's page that opens the app is spent), or nil when
  /// there's none and the page closes.
  public static func backOffset(in history: [NavigationEntry], from current: URL?) -> Int? {
    let launcherSite = SiteMatching.host(of: current).map(SiteMatching.site(of:))
    return history.filter { entry in
      guard entry.offset < 0, let url = entry.url, let host = SiteMatching.host(of: url), !isSignInPage(url) else { return false }
      return SiteMatching.site(of: host) != launcherSite
    }.max { $0.offset < $1.offset }?.offset
  }

  /// Hosts that are only for signing in.
  static let signInHosts: Set<String> = [
    "accounts.google.com", "login.microsoftonline.com", "login.microsoft.com", "login.live.com", "account.live.com",
    "appleid.apple.com", "idmsa.apple.com", "id.atlassian.com", "auth.atlassian.com", "login.salesforce.com",
    "auth.openai.com", "auth0.openai.com", "login.yahoo.com", "id.heroku.com", "identity.getpostman.com",
    "auth.services.adobe.com", "ims-na1.adobelogin.com", "accounts.spotify.com", "login.xero.com", "sso.godaddy.com",
  ]
  /// Host suffixes of identity services (a company's own Okta / Auth0 / OneLogin, …).
  static let signInHostSuffixes = [
    ".okta.com", ".oktapreview.com", ".auth0.com", ".onelogin.com", ".b2clogin.com", ".ciamlogin.com", ".amazoncognito.com",
    ".pingone.com", ".duosecurity.com", ".clerk.accounts.dev", ".stytch.com", ".workos.com", ".fusionauth.io",
  ]
  /// Path words of sign-in pages on any site (GitHub's `/login/oauth/authorize`, Slack's `/openid/connect/authorize`,
  /// Facebook's `/dialog/oauth`, Discord's `/oauth2/authorize`, Zoom's `/signin`, …).
  static let signInPathWords: Set<String> = [
    "oauth", "oauth2", "authorize", "authorization", "auth", "openid", "sso", "saml", "saml2", "login", "signin", "sign-in",
    "sign_in", "log-in", "logon", "sessions", "consent",
  ]

  /// `url` is a sign-in page (an identity service, or a sign-in path on a site).
  public static func isSignInPage(_ url: URL) -> Bool {
    guard let host = SiteMatching.host(of: url) else { return false }
    if signInHosts.contains(host) || signInHostSuffixes.contains(where: { host.hasSuffix($0) }) { return true }
    let words = url.path.lowercased().split(separator: "/").flatMap { $0.split(separator: ".") }.map(String.init)
    let pathHit = words.contains { signInPathWords.contains($0) }
    if pathHit { return true }
    // A query naming an OAuth client (`?client_id=…&redirect_uri=…`) on a page of another site.
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map { $0.name.lowercased() } ?? []
    return items.contains("client_id") && (items.contains("redirect_uri") || items.contains("response_type"))
  }

  /// A page another page opened, followed from its first navigation: did it go signing in on another site and come
  /// back to the opener's site, sent there by that site (`returned`)? `fromSignInPageOnly` (subpages): only a page
  /// opened at a sign-in page is followed, as one the person opened that signed in by itself on the way (a company's
  /// single sign-on) is the page they wanted. A pop-up is the site's own, so one opened at its `/google-start` is too.
  public struct SignInTrail: Equatable, Sendable {
    public let openerSite: String
    public private(set) var signingIn = false
    public private(set) var returned = false
    private let fromSignInPageOnly: Bool
    private var started = false
    private var openedToSignIn = false

    public init?(openerURL: URL?, fromSignInPageOnly: Bool = false) {
      guard let host = SiteMatching.host(of: openerURL) else { return nil }
      openerSite = SiteMatching.site(of: host)
      self.fromSignInPageOnly = fromSignInPageOnly
    }

    /// A main-frame navigation of the page. `sentByPage`: a redirect, or a navigation the person didn't start (a script,
    /// a form a page posts by itself).
    public mutating func navigated(to url: URL, sentByPage: Bool) {
      guard let host = SiteMatching.host(of: url) else { return }
      if !started { started = true; openedToSignIn = !fromSignInPageOnly || LeftoverPages.isSignInPage(url) }
      guard openedToSignIn else { return }
      let onOpenerSite = SiteMatching.site(of: host) == openerSite
      if !onOpenerSite {
        returned = false
        if LeftoverPages.isSignInPage(url) { signingIn = true }
      } else if signingIn && sentByPage {
        returned = true
      } else {
        // The person went back to the opener's site themselves (a link), or never left: not a sign-in that ended.
        signingIn = false
        returned = false
      }
    }
  }
}
