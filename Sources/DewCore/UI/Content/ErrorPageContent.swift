import Foundation

/// Copy of the native error page shown instead of a failed page, keyed by
/// Chromium net error codes.
///
/// The random emoji / "myth" word is picked once per failed load: `seed` makes that pick, so the page
/// keeps its look across re-renders (the view stores one seed per error).
public struct ErrorPageContent: Equatable, Sendable {
  /// The button under the text (raw values are the button titles).
  public enum Action: String, Equatable, Sendable {
    case reload = "Try Again"
    /// A certificate warning's way past (`TabRuntime.continuePastCertificate`): the site loads, its certificate let
    /// through (Chrome's proceed).
    case continueAnyway = "Continue anyway"
    case editURL = "Edit Link"
    case goBack = "Go Back"
    /// A certificate warning's Back (Chrome's "Back to safety"): the page the person was on.
    case backToSafety = "Go back"
    /// The warning for a site with no secure connection: its http address loads, and the engine lets the host's http
    /// through from then on (`TabRuntime.continueToInsecureSite`, Chrome's Continue to site). A lookalike site's warning
    /// too: the site loads, let through until Dew quits (`TabRuntime.answerSecurityWarning`, Chrome's proceed).
    // Design exception W5: three words, the warnings' button as approved (2026-12-17, the lookalike's 2026-12-18), naming
    // where it goes.
    case continueToSite = "Continue to site"
    /// The page of a site that asks for a certificate (`TabRuntime.chooseClientCertificate`): its card comes back.
    // Design exception W5: three words, the card's own title, as approved (2026-12-30).
    case chooseCertificate = "Choose a certificate"
    /// An insecure form's warning: the form is sent, this once (`TabRuntime.answerSecurityWarning`, Chrome's proceed).
    case sendAnyway = "Send anyway"
    /// A lookalike site's warning: the site it looks like opens in its place (Chrome's own). Its title names the site
    /// (`ErrorPageContent.actionTitle`).
    case openSuggestedSite = "Open"
  }

  /// Emoji shown above the title.
  public var icon: String
  public var title: String
  public var text: String
  public var action: Action
  /// The button's title: the action's, but for Open, which names its site ("Open google.com").
  public var actionTitle: String
  /// A quieter second button under it: a certificate warning's Continue anyway, an insecure site's Continue to site.
  public var proceed: Action?

  public init(icon: String, title: String, text: String, action: Action, actionTitle: String? = nil,
              proceed: Action? = nil) {
    self.icon = icon
    self.title = title
    self.text = text
    self.action = action
    self.actionTitle = actionTitle ?? action.rawValue
    self.proceed = proceed
  }

  public static let confusedIcons = ["💩", "🙃", "🤨", "🧐"]
  public static let mythicalIcons = ["🦄", "🛸", "🐲", "🧛‍♂️", "🧙‍♀️", "🧞‍♂️", "🧟‍♀️", "🧜‍♀️", "👻", "🧚‍♀️"]
  public static let slowIcons = ["🐢", "🦥", "🐌"]
  public static let mythWords = ["a myth", "a fantasy", "real"]

  // Chromium `net_error_list.h` codes used by the mapping.
  public enum NetError {
    public static let aborted = -3
    public static let fileNotFound = -6
    public static let timedOut = -7
    public static let networkChanged = -21
    /// ERR_BLOCKED_BY_ADMINISTRATOR: a Chromium page (all but the few Dew keeps), turned away by the profile's URL
    /// blocklist (`DewBlockedPages.h`); Dew sets no other block.
    public static let blockedPage = -22
    public static let connectionClosed = -100
    public static let connectionReset = -101
    public static let connectionRefused = -102
    public static let connectionFailed = -104
    public static let nameNotResolved = -105
    public static let internetDisconnected = -106
    /// ERR_NAME_RESOLUTION_FAILED: no DNS answer at all (the Wi-Fi dropped), unlike -105's "no such host".
    public static let nameResolutionFailed = -137
    public static let sslProtocolError = -107
    public static let addressUnreachable = -109
    public static let sslClientAuthCertNeeded = -110
    public static let sslVersionOrCipherMismatch = -113
    public static let badSSLClientAuthCert = -117
    public static let connectionTimedOut = -118
    public static let certErrors = -299 ... -200
    /// ERR_CERT_DATE_INVALID: the certificate has expired or isn't valid yet, by the Mac's clock.
    public static let certDateInvalid = -201
    public static let invalidURL = -300
    public static let disallowedURLScheme = -301
    public static let unknownURLScheme = -302
    public static let tooManyRedirects = -310
    public static let invalidResponse = -320
    public static let emptyResponse = -324
  }

  /// The page for Chromium net error `code`, or `nil` when no error page is shown (`ERR_ABORTED`: an
  /// interrupted load).
  ///
  /// - Parameters:
  ///   - url: the failed URL (falls back to the tab URL at the call site); `<site>` is its second-level domain.
  ///   - canGoBack: picks "Go Back" over "Edit Link" for the not-found / gibberish pages.
  ///   - seed: stable per failed load; selects the random emoji and "myth" word.
  /// A certificate error is the warning (Chrome's committed interstitial): Go back (Edit Link with
  /// nowhere to go) and Continue anyway. `noWayPast`: a host that only allows secure connections (HSTS,
  /// `CertificateErrorRequest.canProceed` false, `TabRuntime.certificateErrorHasNoWayPast`): no Continue anyway, and the
  /// line saying why. `clock`: which way the Mac's clock is off (`ServerClock.skew()`); a certificate's date error then
  /// says the clock is the cause. `reloadsByItself`: no internet, and the card retries the page by itself and offers the
  /// game in Try Again's place (`RaccoonGame.replacesTryAgain`): its text says the page comes back by itself.
  /// `httpsFirst` (`LoadError.httpsFirst`): the site has no secure connection, and the engine turned its http address
  /// away: the warning for it, with Go back (Edit Link with nowhere to go) and Continue to site, whatever the code.
  /// `securityWarning` (`LoadError.securityWarning`): the engine turned the address away with one of its security
  /// warnings: Dew's warning for it, whatever the code (`securityWarning(_:url:canGoBack:)`).
  /// `clientCertificate` (`TabRuntime.clientCertificateStatus`): the server asked for a certificate, so a connection it
  /// refused is about that, whatever code the refusal came with. Once a page of it opened with the same answer, only a
  /// code that names the certificate is.
  public static func make(code: Int, url: URL?, canGoBack: Bool, seed: UInt64, noWayPast: Bool = false,
                          clock: ServerClock.Skew? = nil, reloadsByItself: Bool = false,
                          httpsFirst: Bool = false, securityWarning: SecurityWarning? = nil,
                          clientCertificate: ClientCertificateChoices.Status? = nil) -> ErrorPageContent? {
    if let securityWarning {
      return Self.securityWarning(securityWarning, url: url, canGoBack: canGoBack)
    }
    if httpsFirst {
      return .init(icon: "✋", title: "This site isn't secure", text: insecureSiteDescription(host: url?.host()),
                   action: canGoBack ? .backToSafety : .editURL, proceed: .continueToSite)
    }
    guard code != NetError.aborted else { return nil }
    var random = SeededRandom(seed: seed)
    let confused = confusedIcons[random.index(confusedIcons.count)]
    let mythical = mythicalIcons[random.index(mythicalIcons.count)]
    let slow = slowIcons[random.index(slowIcons.count)]
    let myth = mythWords[random.index(mythWords.count)]
    let site = SiteName.secondLevelDomain(of: url) ?? "this website"
    let backOrEdit: Action = canGoBack ? .goBack : .editURL

    if code == NetError.badSSLClientAuthCert || code == NetError.sslClientAuthCertNeeded
      || clientCertificate?.hasOpened == false && clientCertificateRefusals.contains(code) {
      return clientCertificatePage(site: site, status: clientCertificate)
    }

    switch code {
    case NetError.invalidURL:
      return .init(icon: mythical, title: "Is this website \(myth)?",
                   text: "This website doesn't seem to exist… If it means anything to you, we call this a \"bad URL\".", action: .reload)
    case NetError.timedOut, NetError.connectionTimedOut:
      return .init(icon: slow, title: "This website is sloooow!",
                   text: "Something seems to be wrong with the server at \(site).", action: .reload)
    case NetError.unknownURLScheme, NetError.disallowedURLScheme, NetError.blockedPage:
      // `dew://extensions` loads and fails as `chrome://extensions`: the card says the address Dew shows for it.
      let scheme = EnginePages.appURL(url)?.scheme?.appending("://") ?? "scheme"
      return .init(icon: "🙈", title: "Dew can't open this page…",
                   text: "It's probably related to the \"\(scheme)\" at the start of the link.",
                   action: .editURL)
    case NetError.nameNotResolved:
      return .init(icon: mythical, title: "Is this website \(myth)?",
                   text: "This website doesn't seem to exist… If it means anything to you, we call this a \"bad host\".", action: .editURL)
    case NetError.connectionRefused, NetError.connectionFailed, NetError.addressUnreachable:
      return .init(icon: "💥", title: "Website is down!",
                   text: "The servers for \(site) seem to be down. Maybe contact them?", action: .reload)
    case NetError.connectionReset, NetError.networkChanged, NetError.connectionClosed, NetError.nameResolutionFailed:
      return .init(icon: "😭", title: "Internet dropped!",
                   text: "Oops, your internet connection seems to have temporarily dropped.", action: .reload)
    case NetError.tooManyRedirects:
      return .init(icon: "😵‍💫", title: "Diiizzzzyyyy",
                   text: "This website is jumping you around too much. Definitely doesn't sound right.", action: .reload)
    case NetError.internetDisconnected:
      // `reloadsByItself` (`RaccoonGame.replacesTryAgain`): the card retries it (`ErrorAutoRetry`) and says so, and Catch
      // the Raccoon takes Try Again's place (`ErrorPage`). A sent form, which never loads again by itself, keeps Try Again.
      guard reloadsByItself else {
        return .init(icon: "😭", title: "No internet!", text: "Oops, it looks like your internet connection is down.", action: .reload)
      }
      return .init(icon: "😭", title: "No internet!",
                   text: "Oops, your internet connection is down. This page loads again by itself once you're back online.", action: .reload)
    case NetError.invalidResponse, NetError.emptyResponse:
      return .init(icon: "😵‍💫", title: "Confused!",
                   text: "This website is trying to say something, but it's speaking back gibberish.\nIf it means anything to you, in the lingo we say \"can not parse response\".",
                   action: backOrEdit)
    case NetError.fileNotFound:
      return .init(icon: mythical, title: "Is this webpage \(myth)?",
                   text: "This webpage doesn't seem to exist on \(site).", action: backOrEdit)
    case NetError.sslProtocolError, NetError.sslVersionOrCipherMismatch:
      return .init(icon: confused, title: "This connection is not secure.",
                   text: "We can't connect safely to \(site) due to something called an \"SSL error\".", action: .reload)
    case NetError.certErrors:
      return .init(icon: "✋", title: "This connection isn't private",
                   text: certificateDescription(host: url?.host(), noWayPast: noWayPast,
                                                clock: code == NetError.certDateInvalid ? clock : nil),
                   action: canGoBack ? .backToSafety : .editURL,
                   proceed: noWayPast ? nil : .continueAnyway)
    default:
      return .init(icon: confused, title: "Something is going on…",
                   text: "If it means anything to you, the error code is \(code).", action: .reload)
    }
  }

  /// How a server that wants a certificate refuses a connection without one it takes: many just drop it.
  private static let clientCertificateRefusals: Set<Int> = [NetError.sslProtocolError, NetError.connectionReset, NetError.connectionClosed]

  /// A site that opens only with a certificate it accepts. Without one that matches there's nothing to choose: the page
  /// can only be tried again (once there's one in the keychain).
  private static func clientCertificatePage(site: String, status: ClientCertificateChoices.Status?) -> ErrorPageContent {
    guard let status, status.canChoose else {
      return .init(icon: "🪪", title: "This site needs a certificate",
                   text: "None in your keychain matches what \(site) accepts. Whoever runs the site can give you one.", action: .reload)
    }
    let text = status.answer == .withoutOne ? "\(site) opens only with a certificate it accepts."
      : "\(site) didn't accept the certificate you chose."
    return .init(icon: "🪪", title: "This site needs a certificate", text: text, action: .chooseCertificate)
  }

  /// The warning for one of the engine's security warnings, at the failed address `url`:
  /// - an insecure form (sent from a secure page to an http address): Go back (Edit Link with nowhere to go) and Send
  ///   anyway;
  /// - a lookalike site with a site it looks like: Open that site, and Continue to site;
  /// - a lookalike site with none (its letters look like others'): Go back (Edit Link) and Continue to site.
  public static func securityWarning(_ warning: SecurityWarning, url: URL?, canGoBack: Bool) -> ErrorPageContent {
    let back: Action = canGoBack ? .backToSafety : .editURL
    switch warning.kind {
    case .insecureForm:
      let host = (warning.warnedURL ?? url)?.host().flatMap { $0.isEmpty ? nil : $0 } ?? "a site"
      return .init(icon: "✋", title: "This form isn't secure",
                   text: "This form sends what you enter to \(host) without a secure connection, so others on your "
                     + "network could see it.",
                   action: back, proceed: .sendAnyway)
    case .lookalike:
      let host = (warning.warnedURL ?? url)?.host().flatMap { $0.isEmpty ? nil : $0 } ?? "This site"
      if let site = suggestedSiteName(warning.suggestedURL) {
        return .init(icon: "✋", title: "This isn't \(site)",
                     text: "\(host) only looks like \(site). Sites like this are often made to trick people.",
                     action: .openSuggestedSite, actionTitle: "Open \(site)", proceed: .continueToSite)
      }
      return .init(icon: "✋", title: "This site may be fake",
                   text: "\(host) uses letters that look like others, so it could be pretending to be a site you know.",
                   action: back, proceed: .continueToSite)
    }
  }

  /// The site a lookalike's warning names: its suggested address's host, without `www.`; nil without one.
  static func suggestedSiteName(_ url: URL?) -> String? {
    guard let host = url?.host(), !host.isEmpty else { return nil }
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }

  /// The warning's text for a site with no secure connection (`httpsFirst`).
  public static func insecureSiteDescription(host: String?) -> String {
    let named = host.flatMap { $0.isEmpty ? nil : $0 } ?? "This site"
    return "\(named) doesn't support a secure connection, so others on your network could see or change what you send."
  }

  /// A certificate warning's text. `noWayPast` (a host that only allows secure connections, HSTS): the short reason
  /// there's no way past it instead. `clock` (a date error while the Mac's clock is off): the clock is the reason, and
  /// setting it the fix.
  public static func certificateDescription(host: String?, noWayPast: Bool = false, clock: ServerClock.Skew? = nil) -> String {
    let named = host.flatMap { $0.isEmpty ? nil : $0 }
    if let clock {
      let way = clock == .ahead ? "ahead" : "behind"
      return "Your Mac's clock is \(way), so Dew can't check \(named.map { "\($0)'s" } ?? "this site's") certificate: "
        + "set the right date and time in System Settings."
    }
    if noWayPast {
      return "\(named ?? "This site") only allows secure connections, and its certificate isn't valid, so Dew can't open it."
    }
    if let named { return "\(named)'s certificate isn't valid, so someone could be pretending to be it." }
    return "This site's certificate isn't valid, so someone could be pretending to be it."
  }
}

/// SplitMix64: tiny deterministic generator for seed-stable random picks.
struct SeededRandom {
  private var state: UInt64
  init(seed: UInt64) { state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
  mutating func index(_ count: Int) -> Int { Int(next() % UInt64(max(count, 1))) }
}

/// Host shortening used in page copy.
public enum SiteName {
  /// Last two host labels (three for `co.uk` / `ac.uk`). `nil` without a host. An IP address (`192.168.1.20`, `fe80::1`)
  /// or a name only the local network answers to (`localhost`, `printer.office.local`) is the whole host: its last two
  /// parts name nothing.
  public static func secondLevelDomain(of url: URL?) -> String? {
    guard let host = url?.host(), !host.isEmpty else { return nil }
    if host.isIPAddress || host.isLocalName { return host }
    let components = host.components(separatedBy: ".")
    let last2 = Array(components.suffix(2))
    let suffix = (last2 == ["co", "uk"] || last2 == ["ac", "uk"]) ? 3 : 2
    return components.suffix(suffix).joined(separator: ".")
  }

  /// `scheme://host[:port]` (HTTP auth prompt text).
  public static func origin(of url: URL?) -> String? {
    guard let url, let host = url.host(), !host.isEmpty else { return nil }
    var result = "\(url.scheme ?? "https")://\(host)"
    if let port = url.port { result += ":\(port)" }
    return result
  }
}
