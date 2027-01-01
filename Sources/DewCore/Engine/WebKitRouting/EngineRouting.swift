import Foundation

/// The engine a page runs in: Dew's Chromium (CEF), or a system WebKit page (`WKWebView`, FairPlay), behind
/// Settings › Websites › Default settings › "Engine" (`DefaultEngineChoice`) and each site's own.
public enum PageEngine: String, Sendable, Hashable, CaseIterable, Codable {
  case chromium
  case webkit

  public var other: PageEngine { self == .chromium ? .webkit : .chromium }
  /// The menus' and the bar's name for it.
  public var title: String { self == .chromium ? "Chromium" : "WebKit" }
}

/// Which engine a main-frame navigation should run in. Pure:
/// the caller gathers the facts (`WebKitRouting`) and acts on the answer.
public enum EngineRouter {
  /// Why the engine was picked: logs, tests, and whether the funnel may switch automatically.
  public enum Reason: String, Sendable, Equatable {
    /// Not http(s): nothing to route.
    case notWeb
    /// A frame, or a request that isn't a GET without a body (POST, HEAD, PUT, a 307 that keeps its body): only a
    /// main-frame bodyless GET can be loaded again elsewhere by URL alone.
    case notReplayable
    /// A popup keeps its opener's engine for its whole life (`window.opener`).
    case popup
    /// A sign-in or payment is under way in the page (`EngineSwitchLock`).
    case locked
    /// The Chrome Web Store: it installs extensions only in Chromium (in WebKit it says "Switch to Chrome"), and what it
    /// installs runs on WebKit pages too when they run Chromium's extensions.
    case extensionStore
    /// An agent's page (the Agents workspace's, `AgentHub.isAgentPage`): agents don't open pages in WebKit by
    /// themselves, so their pages stay in Chromium whatever the site's or the default Engine choice.
    case agentPage
    /// The person picked the engine for the site (page menu "Open in WebKit" / "Open in Chromium").
    case savedChoice
    /// WebKit couldn't play protected video on the site since this build (`WebKitPlaybackFailures`).
    case savedWebKitFailure
    /// The DRM list matched.
    case list
    /// Settings › Websites › Default settings › Engine is WebKit ("Use WebKit for everything", `DefaultEngineChoice`).
    case defaultEngine
    /// Nothing says otherwise.
    case current
  }

  public struct Input: Sendable, Equatable {
    public var url: URL
    public var isMainFrame: Bool
    /// The request's method ("GET", "POST", "HEAD"…), uppercase; and whether it carries a body.
    public var method: String
    public var hasBody: Bool
    /// The page's engine now (a new page's: Chromium).
    public var current: PageEngine
    /// The page is a popup or a child another page opened (`window.opener`).
    public var isPopup: Bool
    /// The page's sign-in / payment lock is held (`EngineSwitchLock.isHeld`, after it saw this request).
    public var lockHeld: Bool
    /// The site's saved engine, if the person chose one.
    public var savedChoice: PageEngine?
    /// WebKit failed to play protected video on this site and profile since this build.
    public var savedWebKitFailure: Bool
    /// The DRM list matched the URL.
    public var listMatched: Bool
    /// Where a page goes when nothing else says (`DefaultEngineChoice.defaultEngine`): WebKit for "Use WebKit for
    /// everything", else Chromium (the page then keeps its engine).
    public var defaultEngine: PageEngine
    /// The page is an agent's (`AgentHub.isAgentPage`).
    public var agentPage: Bool

    public init(url: URL, isMainFrame: Bool = true, method: String = "GET", hasBody: Bool = false, current: PageEngine,
                isPopup: Bool = false, lockHeld: Bool = false, savedChoice: PageEngine? = nil, savedWebKitFailure: Bool = false,
                listMatched: Bool = false, defaultEngine: PageEngine = .chromium, agentPage: Bool = false) {
      self.url = url; self.isMainFrame = isMainFrame; self.method = method; self.hasBody = hasBody; self.current = current
      self.isPopup = isPopup; self.lockHeld = lockHeld; self.savedChoice = savedChoice; self.savedWebKitFailure = savedWebKitFailure
      self.listMatched = listMatched; self.defaultEngine = defaultEngine; self.agentPage = agentPage
    }
  }

  public struct Decision: Sendable, Equatable {
    public var engine: PageEngine
    public var reason: Reason
    /// The engine changes: the page is loaded again in the other engine (`WebKitRouting`).
    public func switches(from current: PageEngine) -> Bool { engine != current }

    /// A WebKit page there only by choice (the default's WebKit, the site's Engine; `byChoice`) goes back to Chromium
    /// once nothing decides: a page kept where it is (`.current`) is one nothing chose. Any other decision stands.
    public func fallingBack(from current: PageEngine, byChoice: Bool) -> Decision {
      guard reason == .current, current == .webkit, byChoice else { return self }
      return Decision(engine: .chromium, reason: .current)
    }
  }

#if DEW_E2E
  /// A running E2E suite's store: fixture addresses counted as the store's, so a test goes through the store's rule
  /// without reaching the real store, whose answer (a consent page first, in some places) isn't the test's.
  nonisolated(unsafe) public static var e2eExtensionStore: (@Sendable (URL) -> Bool)?
#endif

  /// The Chrome Web Store's pages (today's store, and the old one's under chrome.google.com/webstore): Chromium only.
  public static func isExtensionStore(_ url: URL) -> Bool {
    guard isWeb(url), let host = url.host()?.lowercased() else { return false }
#if DEW_E2E
    if let e2eExtensionStore, e2eExtensionStore(url) { return true }
#endif
    if host == "chromewebstore.google.com" { return true }
    return host == "chrome.google.com" && (url.path == "/webstore" || url.path.hasPrefix("/webstore/"))
  }

  /// Only http(s) routes.
  public static func isWeb(_ url: URL) -> Bool {
    let scheme = url.scheme?.lowercased()
    return scheme == "https" || scheme == "http"
  }

  /// A main-frame GET with no body: the only request another engine can make again from its URL.
  public static func isReplayable(isMainFrame: Bool, method: String, hasBody: Bool) -> Bool {
    isMainFrame && method.uppercased() == "GET" && !hasBody
  }

  /// The order is the decision: existing guards ran before (the caller's); then only http(s); only a main-frame GET
  /// with no body; a popup keeps its opener's engine; the lock wins; the Chrome Web Store and agents' pages are
  /// Chromium's; then the person's saved engine; then the saved WebKit failure; then the list; then WebKit when it's the default engine; else
  /// the current engine.
  public static func decide(_ input: Input) -> Decision {
    func keep(_ reason: Reason) -> Decision { Decision(engine: input.current, reason: reason) }
    guard isWeb(input.url) else { return keep(.notWeb) }
    guard isReplayable(isMainFrame: input.isMainFrame, method: input.method, hasBody: input.hasBody) else { return keep(.notReplayable) }
    if input.isPopup { return keep(.popup) }
    if input.lockHeld { return keep(.locked) }
    if isExtensionStore(input.url) { return Decision(engine: .chromium, reason: .extensionStore) }
    if input.agentPage { return Decision(engine: .chromium, reason: .agentPage) }
    if let saved = input.savedChoice { return Decision(engine: saved, reason: .savedChoice) }
    if input.listMatched {
      return input.savedWebKitFailure ? Decision(engine: .chromium, reason: .savedWebKitFailure) : Decision(engine: .webkit, reason: .list)
    }
    if input.defaultEngine == .webkit { return Decision(engine: .webkit, reason: .defaultEngine) }
    return keep(.current)
  }
}

/// A page's sign-in and payment lock: while a sign-in, a payment or a form post is under way in a page,
/// it keeps its engine, whatever the list or a saved choice says, so OAuth state, PKCE and SAML relay state stay in the
/// engine that started the chain. It starts at a main-frame navigation that is:
/// - a sign-in: an identity provider's request, a sign-in page or a step of one (`IdentityProviders`, `LeftoverPages`);
/// - a sign-in's answer (`?code=…&state=…`, `#access_token=…`);
/// - an account host of the list (`DRMRouteList.accountHosts`: `accounts.spotify.com`), unless a playback rule of the
///   list matches the address (`www.amazon.com/gp/video/`, `www.itv.com/watch/` are both);
/// - a payment page (a checkout host, or `checkout` / `payment` / `billing` / `subscribe` in the path);
/// - a form post or another request with a body (its 302 / 303 follow-ups are in the chain).
/// It ends once the chain lands on a page that is none of these and that page has finished loading. A false positive
/// only keeps the current engine.
public struct EngineSwitchLock: Sendable, Equatable {
  public private(set) var isHeld = false

  public init() {}

#if DEW_E2E
  /// A running E2E suite opens sign-in and payment fixtures straight in the engine the list gives them (`webkit-fields`:
  /// a login page in WebKit, as one reached from a WebKit page is), not in the new page's Chromium.
  nonisolated(unsafe) public static var e2eNoSignInPages = false
#endif

  /// Hosts of payment pages that carry no payment word in their path.
  static let checkoutHosts: Set<String> = [
    "checkout.stripe.com", "pay.stripe.com", "buy.stripe.com", "www.paypal.com", "paypal.com", "pay.google.com",
    "checkout.shopify.com", "secure.checkout.visa.com", "checkout.adyen.com", "pay.amazon.com", "payments.amazon.com",
    "secure.chase.com", "checkout.paddle.com", "pay.braintreegateway.com", "checkout.recurly.com",
  ]
  static let paymentPathWords: Set<String> = ["checkout", "payment", "payments", "billing", "subscribe", "subscription", "purchase", "pay"]

  /// A navigation to `url` starts or keeps the lock by itself. Sign-in and payment pages first; an account host's hint
  /// only where no playback rule matches (`isPlayback`: the list's matcher).
  public static func isLockPage(_ url: URL, accountHosts: Set<String> = DRMRouteList.accountHosts,
                                isPlayback: (URL) -> Bool = { DRMRouteMatcher.shipped.match($0) != nil }) -> Bool {
#if DEW_E2E
    if e2eNoSignInPages { return false }
#endif
    if IdentityProviders.isSignInRequest(url) || LeftoverPages.isSignInPage(url) || LeftoverPages.isSignInStep(url) { return true }
    if LeftoverPages.carriesSignInAnswer(url) { return true }
    guard let host = SiteMatching.host(of: url) else { return false }
    if checkoutHosts.contains(host) { return true }
    if url.path.lowercased().split(separator: "/").contains(where: { part in
      paymentPathWords.contains(String(part)) || part.split(whereSeparator: { $0 == "-" || $0 == "_" }).contains { paymentPathWords.contains(String($0)) }
    }) { return true }
    return accountHosts.contains(host) && !isPlayback(url)
  }

  /// A main-frame navigation starts (or is redirected). Returns whether the lock is held for it: redirects and the
  /// landing load inherit it.
  @discardableResult
  public mutating func navigationStarts(to url: URL, method: String, hasBody: Bool, isRedirect: Bool,
                                        accountHosts: Set<String> = DRMRouteList.accountHosts) -> Bool {
    if method.uppercased() != "GET" || hasBody || Self.isLockPage(url, accountHosts: accountHosts) { isHeld = true }
    return isHeld
  }

  /// The main frame finished loading `url` without an error: a page that isn't a sign-in, payment or answer page ends
  /// the chain.
  public mutating func loadFinished(at url: URL?, accountHosts: Set<String> = DRMRouteList.accountHosts) {
    guard isHeld, let url, !Self.isLockPage(url, accountHosts: accountHosts) else { return }
    isHeld = false
  }
}
