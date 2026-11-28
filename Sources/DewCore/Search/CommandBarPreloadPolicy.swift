import Foundation

/// Pure policy deciding whether Lazy Search's current highlighted match is safe and high-confidence enough to preload
/// in Dew's hidden muted spare browser while the user types ("Preload top sites while typing").
///
/// Safety invariants:
/// - Never runs when `Preferences.preloadTopSites` is off, when `DEW_NO_COMMAND_PRELOAD=1` is set, or in any private
///   workspace / incognito bar / mini-window bar / filtered or site-search mode.
/// - In Replace (`⌘L` / `⌥`) mode, only runs when the target tab has no live browser yet (e.g. New Page or unloaded
///   tab) and the destination differs from the tab's current URL, so Back/Forward history is never lost.
/// - Never sends cleartext `http://`, local/loopback/LAN hosts, credentials in URLs, or mutating paths (`logout`,
///   `checkout`, `oauth`, `delete`, etc.).
/// - Never speculatively executes search-engine queries — only explicit websites or visited history URLs.
public enum CommandBarPreloadPolicy {
  public static let disabledByEnv = ProcessInfo.processInfo.environment["DEW_NO_COMMAND_PRELOAD"] == "1"

  /// Resolved preload target with confidence-tiered debounce timing.
  ///
  /// When `isStable` is true (history match, 3+ char known/autofilled domain, explicit dot host, or pasted full URL),
  /// subsequent keystrokes that resolve to the same `key` keep the existing deadline instead of resetting the timer.
  public struct PreloadPlan: Equatable, Sendable {
    public let url: URL
    public let key: String
    public let delayMilliseconds: Int
    public let isStable: Bool

    public init(url: URL, key: String, delayMilliseconds: Int, isStable: Bool) {
      self.url = url
      self.key = key
      self.delayMilliseconds = delayMilliseconds
      self.isStable = isStable
    }
  }

  /// Pure monotonic-clock scheduler state so typing additional characters of an already-matched URL (e.g. `youtube.com`
  /// after `you` autocompletes it) does not reset the preload timer on every keystroke, while tentative 1–2 char prefixes
  /// and half-typed subpaths still cancel cleanly before firing.
  public struct SchedulerState: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
      case cancelPending
      case keepExisting
      case schedule(url: URL, key: String, waitMilliseconds: Int)
    }

    public private(set) var pendingKey: String?
    public private(set) var pendingDeadlineMs: Int64?
    public private(set) var pendingIsStable = false

    public init() {}

    public mutating func reset() {
      pendingKey = nil
      pendingDeadlineMs = nil
      pendingIsStable = false
    }

    public mutating func update(plan: PreloadPlan?, alreadyPreloadingMatch: Bool, nowMs: Int64) -> Action {
      guard let plan, !alreadyPreloadingMatch else {
        reset()
        return .cancelPending
      }
      let proposedDeadline = nowMs + Int64(plan.delayMilliseconds)
      if pendingKey == plan.key, pendingDeadlineMs != nil, pendingIsStable, plan.isStable {
        return .keepExisting
      }
      pendingKey = plan.key
      pendingDeadlineMs = proposedDeadline
      pendingIsStable = plan.isStable
      return .schedule(url: plan.url, key: plan.key, waitMilliseconds: plan.delayMilliseconds)
    }

    public mutating func markFired(key: String) {
      if pendingKey == key { reset() }
    }
  }

  /// Path or query tokens (split on non-alphanumeric separators) that may trigger state changes, sign-out, payments,
  /// or auth flows on GET.
  private static let unsafeTokens: Set<String> = [
    "logout", "signout", "login", "signin", "oauth", "oauth2", "authorize", "sso", "saml",
    "delete", "remove", "destroy", "revoke", "unsubscribe", "cancel",
    "checkout", "purchase", "payment", "pay", "buy", "confirm", "approve", "reset",
    "verify", "invite",
  ]

  /// Multi-word hyphen/underscore path or query segments that indicate sign-in/sign-out flows.
  private static let unsafeCompounds: Set<String> = [
    "log-out", "log_out", "sign-out", "sign_out", "log-in", "log_in", "sign-in", "sign_in",
  ]

  /// Query parameter names that indicate one-time tokens, auth callbacks, or mutating actions.
  private static let unsafeQueryKeys: Set<String> = unsafeTokens.union(["token", "code", "action"])

  /// Returns an `https://` URL to preload in the spare browser for `model`'s current highlighted option, or `nil`
  /// when preloading should not run.
  @MainActor
  public static func candidate(for model: LazySearchModel, preloadEnabled: Bool, targetWorkspaceIsPrivate: Bool,
                               targetTabHasLiveBrowser: Bool = true, targetTabURL: URL? = nil) -> URL? {
    plan(for: model, preloadEnabled: preloadEnabled, targetWorkspaceIsPrivate: targetWorkspaceIsPrivate,
         targetTabHasLiveBrowser: targetTabHasLiveBrowser, targetTabURL: targetTabURL)?.url
  }

  /// Returns the preload plan (URL, exact key, debounce timing, and stability) for `model`'s current highlighted option,
  /// or `nil` when preloading should not run.
  @MainActor
  public static func plan(for model: LazySearchModel, preloadEnabled: Bool, targetWorkspaceIsPrivate: Bool,
                          targetTabHasLiveBrowser: Bool = true, targetTabURL: URL? = nil) -> PreloadPlan? {
    guard preloadEnabled, !disabledByEnv else { return nil }
    guard !model.isPrivate, !model.opensIntoPrivate, !targetWorkspaceIsPrivate, !model.opensInMiniWindow else { return nil }
    guard !model.disabled, !model.textAsOpened, model.filterValue == nil, model.siteSearch == nil, model.omniboxExtension == nil else {
      return nil
    }
    let trimmed = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let option = model.selectedOption else { return nil }

    let rawURL: URL?
    let fromHistory: Bool
    let replacesCurrentTab: Bool
    switch option.action {
    case .goTo(let string):
      let cleaned = string.trimmingCharacters(in: .whitespacesAndNewlines)
      guard URL.isWebsite(cleaned) else { return nil }
      rawURL = SearchNavigation.url(for: cleaned, engine: model.snapshot.searchEngine, forceSearch: false)
      fromHistory = false
      replacesCurrentTab = model.openHere
    case let .historyItem(url, openTabID, _):
      // Already open in a tab: Enter jumps to that tab instead of consuming the spare browser.
      if let tabID = openTabID, model.snapshot.tabByID[tabID] != nil { return nil }
      if let entry = model.snapshot.history.first(where: { $0.url == url }), model.snapshot.linkedTab(of: entry) != nil { return nil }
      rawURL = url
      fromHistory = true
      replacesCurrentTab = model.openHere
    case .historyVisit(let url):
      // History visits always open a fresh page even when Option (`.here`) is active.
      rawURL = url
      fromHistory = true
      replacesCurrentTab = false
    case .openInApp(let url, _):
      // Skip when Enter reuses an existing applet or already-open tab instead of creating a new tab.
      guard !model.reusesExistingAppTarget(option) else { return nil }
      rawURL = url
      fromHistory = true
      replacesCurrentTab = model.openHere
    default:
      return nil
    }

    if replacesCurrentTab, targetTabHasLiveBrowser {
      return nil
    }
    guard let rawURL, !LazySearchScoring.isSearchResultsPage(rawURL) else { return nil }
    // Check exact reload equality BEFORE upgrading `http://` -> `https://` so submitting `example.com` on an unloaded
    // `http://example.com` tab (which reloads rather than navigates) does not trigger a wasted HTTPS preload.
    if replacesCurrentTab, let currentURL = targetTabURL {
      if rawURL.absoluteString == currentURL.absoluteString { return nil }
      if let rawKey = exactMatchKey(rawURL), rawKey == exactMatchKey(currentURL) { return nil }
    }
    guard let url = safePreloadURL(from: rawURL, typedText: trimmed, fromHistory: fromHistory, knownDomains: model.snapshot.domainSet),
          let key = exactMatchKey(url) else { return nil }
    if replacesCurrentTab, let currentURL = targetTabURL, exactMatchKey(currentURL) == key {
      return nil
    }
    let timing = debounceTiming(for: url, typedText: trimmed, fromHistory: fromHistory)
    return PreloadPlan(url: url, key: key, delayMilliseconds: timing.delayMs, isStable: timing.isStable)
  }

  /// Confidence-tiered debounce timing for a validated preload URL.
  public static func debounceTiming(for url: URL, typedText: String, fromHistory: Bool) -> (delayMs: Int, isStable: Bool) {
    if fromHistory {
      return (95, true)
    }
    let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    let hasNonRootPathOrQuery = (components?.path.count ?? 0) > 1 || components?.query != nil
    if hasNonRootPathOrQuery || typedText.hasSuffix("/") {
      // Typing a subpath (`site.com/`, `site.com/w`, `https://site.com/w`): wait slightly longer and reset on each
      // new path char so partial 404 paths do not churn the spare browser or consume the 2-replacement budget.
      return (150, false)
    }
    let typedHasDot = typedText.contains(".") && !typedText.hasSuffix(".")
    if typedText.count >= 3 || typedHasDot {
      return (95, true)
    }
    if typedText.count == 2 {
      return (160, false)
    }
    return (200, false)
  }

  /// Validates and normalises `rawURL` into a safe `https://` preload target, or `nil` if rejected.
  public static func safePreloadURL(from rawURL: URL, typedText: String, fromHistory: Bool, knownDomains: Set<String>) -> URL? {
    guard var components = URLComponents(url: rawURL, resolvingAgainstBaseURL: false) else { return nil }
    guard let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
    guard components.user == nil, components.password == nil else { return nil }
    guard let rawHost = components.host?.lowercased(), !rawHost.isEmpty else { return nil }
    let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost
    guard !isLocalOrPrivateHost(host), host.contains(".") else { return nil }

    // Never send cleartext HTTP speculatively: upgrade bare typed hosts (`SearchNavigation` uses `http://`) to HTTPS,
    // and reject explicit `http://` URLs.
    if scheme == "http" {
      if typedText.lowercased().hasPrefix("http://") || (fromHistory && rawURL.scheme?.lowercased() == "http") {
        return nil
      }
      components.scheme = "https"
    }

    guard !hasUnsafePathOrQuery(components) else { return nil }

    // Require high confidence:
    // 1. History items are already known destinations visited by this user.
    // 2. Typed domains must either appear in the user's known domains (`domainSet`) or be typed with an explicit dot
    //    (e.g. `youtube.com`, `en.wikipedia.org/wiki/...`), and non-history URLs with query strings are skipped unless
    //    the user explicitly typed a full URL (`>= 12` chars).
    let strippedHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    let inKnownDomains = knownDomains.contains(host) || knownDomains.contains(strippedHost) || knownDomains.contains("www.\(strippedHost)")
    let typedHasDot = typedText.contains(".") && !typedText.hasSuffix(".")
    guard fromHistory || inKnownDomains || typedHasDot else { return nil }
    if !fromHistory, components.query != nil, typedText.count < 12 {
      return nil
    }

    return components.url
  }

  /// Validates an in-flight navigation or redirect inside the hidden spare browser (`TabRuntime.decidePolicy`).
  /// Only public `https://` destinations without credentials or mutating path/query keywords are allowed.
  public static func isSafePreloadRedirectURL(_ url: URL) -> Bool {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
    guard components.scheme?.lowercased() == "https" else { return false }
    guard components.user == nil, components.password == nil else { return false }
    guard let rawHost = components.host?.lowercased(), !rawHost.isEmpty else { return false }
    let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost
    guard !isLocalOrPrivateHost(host), host.contains(".") else { return false }
    return !hasUnsafePathOrQuery(components)
  }

  private static func containsUnsafeToken(_ text: String, keys: Set<String>) -> Bool {
    let lower = text.lowercased()
    if unsafeCompounds.contains(lower) || keys.contains(lower) {
      return true
    }
    // Split on punctuation other than `-` / `_` so compound tokens like `?task=user.log-out` match `unsafeCompounds`,
    // and check adjacent hyphen/underscore word pairs inside a segment (e.g. `user_log_out`, `account-sign-in`).
    for segment in lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "_" }) {
      let seg = String(segment)
      if unsafeCompounds.contains(seg) || keys.contains(seg) {
        return true
      }
      let tokens = seg.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
      for (index, tok) in tokens.enumerated() {
        if keys.contains(tok) || tok.hasSuffix("logout") || tok.hasSuffix("signout") {
          return true
        }
        if index + 1 < tokens.count, unsafeCompounds.contains("\(tok)-\(tokens[index + 1])") {
          return true
        }
      }
    }
    return false
  }

  private static func hasUnsafePathOrQuery(_ components: URLComponents) -> Bool {
    if containsUnsafeToken(components.path, keys: unsafeTokens) {
      return true
    }
    if let fragment = components.fragment, containsUnsafeToken(fragment, keys: unsafeTokens) {
      return true
    }
    if let queryItems = components.queryItems {
      for item in queryItems {
        if containsUnsafeToken(item.name, keys: unsafeQueryKeys) {
          return true
        }
        if let value = item.value, containsUnsafeToken(value, keys: unsafeTokens) {
          return true
        }
      }
    }
    return false
  }

  /// True when a preloaded spare browser (`preloadedURL`, plus its verified committed `committedURL` if redirected)
  /// satisfies a tab's exact requested `targetURL` without needing a fresh `load(url)` round-trip.
  ///
  /// Only allows:
  /// 1. Exact URL equality (`exactMatchKey` preserves scheme, host including `www.`, non-root trailing `/`, query, and
  ///    non-empty `#fragment`).
  /// 2. Deliberate `http://` -> `https://` upgrade when `allowHTTPSUpgrade == true` (bare typed host from Lazy Search).
  /// 3. Exact match against the spare's verified committed document URL (`state.documentURL`) after a safe redirect.
  public static func matchesPreloaded(preloadedURL: URL, committedURL: URL?, targetURL: URL,
                                      allowHTTPSUpgrade: Bool = false) -> Bool {
    guard let targetKey = exactMatchKey(targetURL),
          let preloadedKey = exactMatchKey(preloadedURL) else { return false }
    if preloadedKey == targetKey { return true }
    if allowHTTPSUpgrade,
       targetURL.scheme?.lowercased() == "http",
       preloadedURL.scheme?.lowercased() == "https",
       var upgraded = URLComponents(url: targetURL, resolvingAgainstBaseURL: false) {
      upgraded.scheme = "https"
      if let upgradedURL = upgraded.url, exactMatchKey(upgradedURL) == preloadedKey {
        return true
      }
    }
    if let committedURL, let committedKey = exactMatchKey(committedURL), committedKey == targetKey {
      return true
    }
    return false
  }

  /// True when `url` is a committed `http(s)://` web document (never `nil`, `about:blank`, or `chrome-error://`).
  public static func isCommittedWebDocument(_ url: URL?) -> Bool {
    guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
    return true
  }

  /// Exact normalised key for `http(s)` URL comparison: rejects credentialed URLs (`user` / `password`), lowercases
  /// scheme and host, trims trailing `.` on host, drops default ports (`:80` for `http`, `:443` for `https`), and
  /// normalises only an empty path `""` to `"/"`.
  /// Preserves scheme, `www.` prefix, non-root trailing `/` (`/docs` vs `/docs/`), query, and non-empty `#fragment`.
  public static func exactMatchKey(_ url: URL) -> String? {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.user == nil, components.password == nil,
          let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
          let rawHost = components.host?.lowercased(), !rawHost.isEmpty else { return nil }
    let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost
    let port: String
    if let p = components.port, !((scheme == "http" && p == 80) || (scheme == "https" && p == 443)) {
      port = ":\(p)"
    } else {
      port = ""
    }
    let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
    let query = components.percentEncodedQuery.map { "?\($0)" } ?? ""
    let fragment = components.percentEncodedFragment.flatMap { $0.isEmpty ? nil : "#\($0)" } ?? ""
    return "\(scheme)://\(host)\(port)\(path)\(query)\(fragment)"
  }

  /// Rejects localhost, loopback, link-local, RFC1918 private LAN, CGNAT/Tailscale (`100.64.0.0/10`), IPv6 private /
  /// IPv4-mapped addresses, and `.local` hosts so speculative preloads never poke local dev servers or LAN devices
  /// (and never trigger macOS Local Network prompts).
  public static func isLocalOrPrivateHost(_ host: String) -> Bool {
    var h = host.lowercased()
    if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
    if h.hasSuffix(".") { h.removeLast() }
    if h.isEmpty || h == "localhost" || h.hasSuffix(".localhost") || h.hasSuffix(".local") || h.hasSuffix(".internal")
      || h == "::1" || h == "::" || h.hasPrefix("fe80:") || h.hasPrefix("fc") || h.hasPrefix("fd")
      || h.hasPrefix("::ffff:") || h.hasPrefix("0:0:0:0:0:ffff:")
      || h.hasPrefix("127.") || h.hasPrefix("10.")
      || h.hasPrefix("169.254.") || h.hasPrefix("192.168.") || h.hasPrefix("0.") {
      return true
    }
    if h.contains(":") {
      // Any other literal IPv6 host (e.g. compressed loopback/ULA forms): skip speculative preload.
      return true
    }
    if h.hasPrefix("172.") {
      let parts = h.split(separator: ".")
      if parts.count == 4, let second = Int(parts[1]), (16...31).contains(second) { return true }
    }
    if h.hasPrefix("100.") {
      let parts = h.split(separator: ".")
      if parts.count == 4, let second = Int(parts[1]), (64...127).contains(second) { return true }
    }
    return false
  }
}
