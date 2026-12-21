import Foundation

/// Chromium's cookies of a site as they go into WebKit's store (`WebKitCookieFollow`): only those both of Chromium's
/// reads agree on. CEF's cookie manager (`BrowserEngine.allCookies`) can't tell partitioned (CHIPS) cookies, so it's
/// checked against DevTools' `Network.getAllCookies` on a Chromium page of the same profile (the lab's
/// `DRMLab.bindSource`): a partitioned or opaque cookie never goes, an identity only one read has stops the whole copy
/// (it can't be told which jar is whose), and so does a read that can't run. What goes is DevTools' record of it (its
/// value and flags), the read that says it's unpartitioned: a cookie replaced between the two reads by a partitioned
/// one of the same identity never goes as a plain one. A cookie is never widened (a host-only one stays host-only).
/// Local storage and IndexedDB don't move.
public enum WebKitCookiePort {
  /// A cookie's identity in one jar: host-only or domain, domain, path, name.
  public struct Identity: Hashable, Sendable {
    public var hostOnly: Bool
    public var domain: String
    public var path: String
    public var name: String

    public init(domain: String, path: String, name: String) {
      hostOnly = !domain.hasPrefix(".")
      self.domain = (domain.hasPrefix(".") ? String(domain.dropFirst()) : domain).lowercased()
      self.path = path.isEmpty ? "/" : path
      self.name = name
    }

    /// A browser sends it to `host`: a host-only cookie to its host alone, a domain cookie to its domain and below.
    public func isSent(to host: String) -> Bool {
      let host = host.lowercased()
      return hostOnly ? host == domain : (host == domain || host.hasSuffix("." + domain))
    }
  }

  /// One cookie as DevTools reports it.
  public struct TabCookie: Sendable, Equatable {
    public var identity: Identity
    public var partitioned: Bool
    public var opaque: Bool
    /// Its value and flags (nil: the read gave none, CEF's record goes as it is).
    public var record: Record?
    public init(domain: String, path: String, name: String, partitioned: Bool = false, opaque: Bool = false, record: Record? = nil) {
      identity = Identity(domain: domain, path: path, name: name)
      self.partitioned = partitioned
      self.opaque = opaque
      self.record = record
    }

    public struct Record: Sendable, Equatable {
      public var value: String
      public var isSecure: Bool
      public var isHTTPOnly: Bool
      public var sameSite: CookieRecord.SameSite
      /// nil: a session cookie.
      public var expiresDate: Date?
      public init(value: String, isSecure: Bool, isHTTPOnly: Bool, sameSite: CookieRecord.SameSite, expiresDate: Date?) {
        self.value = value; self.isSecure = isSecure; self.isHTTPOnly = isHTTPOnly; self.sameSite = sameSite; self.expiresDate = expiresDate
      }
    }
  }

  public enum Skip: String, Sendable, Equatable {
    /// No live Chromium page of the profile to ask, or DevTools didn't answer.
    case noDevToolsRead = "no-devtools-read"
    /// An identity is in one read and not the other.
    case identityMismatch = "identity-mismatch"
  }

  public struct Plan: Sendable, Equatable {
    public var cookies: [CookieRecord] = []
    public var skipped: Skip?
    public var partitioned = 0
    public var opaque = 0
    public var ambiguous = 0
    public var expired = 0
  }

  /// `Network.getAllCookies`'s result, nil when it isn't one.
  public static func tabCookies(fromDevTools json: String) -> [TabCookie]? {
    guard let data = json.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let list = object["cookies"] as? [[String: Any]] else { return nil }
    return list.map { c in
      let key = c["partitionKey"]
      let sameSite: CookieRecord.SameSite
      switch (c["sameSite"] as? String)?.lowercased() {
      case "strict": sameSite = .strict
      case "lax": sameSite = .lax
      case "none": sameSite = .none
      default: sameSite = .unspecified
      }
      let expires = (c["expires"] as? Double).flatMap { $0 > 0 && (c["session"] as? Bool) != true ? Date(timeIntervalSince1970: $0) : nil }
      let record = (c["value"] as? String).map {
        TabCookie.Record(value: $0, isSecure: (c["secure"] as? Bool) == true, isHTTPOnly: (c["httpOnly"] as? Bool) == true,
                         sameSite: sameSite, expiresDate: expires)
      }
      return TabCookie(domain: c["domain"] as? String ?? "", path: c["path"] as? String ?? "/", name: c["name"] as? String ?? "",
                       partitioned: key != nil && !(key is NSNull), opaque: (c["partitionKeyOpaque"] as? Bool) == true, record: record)
    }
  }

  /// Chromium's cookies of `site` (a registrable domain) that both of Chromium's reads agree on, as they are: what the
  /// jars check copies into WebKit (`WebKitCookieFollow`). Skipped (no cookies) when the reads disagree or DevTools' can't
  /// run; an empty set with no skip is a site Chromium has no cookies of.
  public static func verified(chromium: [CookieRecord], tab: [TabCookie]?, site: String, now: Date = Date()) -> Plan {
    // A site's cookie has a domain ending in it: the site lookup (DevTools' read holds every cookie of the profile) only
    // for those.
    func forHosts(_ id: Identity) -> Bool {
      id.domain.lowercased().hasSuffix(site) && WebsiteDataCatalog.site(ofCookieDomain: id.domain) == site
    }
    var plan = Plan()
    guard let tab else { plan.skipped = .noDevToolsRead; return plan }
    var tabPlain: [Identity: [TabCookie]] = [:], tabPartitioned: Set<Identity> = [], tabOpaque: Set<Identity> = []
    for cookie in tab where forHosts(cookie.identity) {
      if cookie.opaque { tabOpaque.insert(cookie.identity) }
      else if cookie.partitioned { tabPartitioned.insert(cookie.identity) }
      else { tabPlain[cookie.identity, default: []].append(cookie) }
    }
    var cef: [Identity: [CookieRecord]] = [:]
    for cookie in chromium {
      let id = Identity(domain: cookie.domain, path: cookie.path, name: cookie.name)
      if forHosts(id) { cef[id, default: []].append(cookie) }
    }
    var mismatch = false
    var eligible: [CookieRecord] = []
    for id in Set(cef.keys).union(tabPlain.keys).union(tabPartitioned).union(tabOpaque).sorted(by: { "\($0)" < "\($1)" }) {
      let inCEF = cef[id] ?? []
      if tabOpaque.contains(id) { plan.opaque += 1; continue }
      if tabPartitioned.contains(id) || inCEF.contains(where: { $0.partitionKey != nil }) { plan.partitioned += 1; continue }
      let inTab = tabPlain[id] ?? []
      if inCEF.isEmpty || inTab.isEmpty { mismatch = true; continue }
      if inCEF.count != 1 || inTab.count != 1 { plan.ambiguous += 1; continue }
      var cookie = inCEF[0]
      if let verified = inTab[0].record {
        cookie.value = verified.value
        cookie.isSecure = verified.isSecure
        cookie.isHTTPOnly = verified.isHTTPOnly
        cookie.sameSite = verified.sameSite
        cookie.expiresDate = verified.expiresDate
      }
      if cookie.isExpired(at: now) { plan.expired += 1; continue }
      eligible.append(cookie)
    }
    if mismatch { plan.skipped = .identityMismatch; return plan }
    plan.cookies = eligible
    return plan
  }
}

/// The user agent of every WebKit page: the stock WKWebView user agent
/// with `Version/<installed Safari> Safari/<WebKit token>` after it, through WebKit's public
/// `applicationNameForUserAgent`, so it reads as Safari's. The stock user agent alone when the installed Safari's version
/// can't be validated. No Dew token. Set when the page is made, so it holds through redirects and popups; nothing is
/// forced for a sign-in host. Chromium's user agent doesn't change.
public enum SafariShapedUserAgent {
  /// WebKit's frozen token on macOS (Safari and WKWebView have sent `AppleWebKit/605.1.15` since Safari 11).
  public static let frozenWebKitToken = "605.1.15"

  /// `raw` as a Safari version to send: 2 or 3 numbers (`26.1`, `18.6.1`), major 13 or later; else nil.
  public static func validatedSafariVersion(_ raw: String?) -> String? {
    guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
    let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
    guard (2...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.count <= 4 && $0.allSatisfy(\.isASCIIDigit) }),
          let major = Int(parts[0]), major >= 13, major < 100 else { return nil }
    return raw
  }

  /// The `AppleWebKit/<token>` of a user agent, if it has a valid one.
  public static func webKitToken(inUserAgent ua: String) -> String? {
    guard let range = ua.range(of: "AppleWebKit/") else { return nil }
    let token = ua[range.upperBound...].prefix { $0.isASCIIDigit || $0 == "." }
    guard !token.isEmpty, token.split(separator: ".").allSatisfy({ !$0.isEmpty }) else { return nil }
    return String(token)
  }

  /// `applicationNameForUserAgent`: nil keeps the stock user agent.
  public static func applicationName(safariVersion: String?, webKitToken: String = frozenWebKitToken) -> String? {
    guard let version = validatedSafariVersion(safariVersion) else { return nil }
    return "Version/\(version) Safari/\(webKitToken)"
  }

  /// The installed Safari's version (its bundle in /Applications, or the system cryptex's).
  public static func installedSafariVersion() -> String? {
    for path in ["/Applications/Safari.app", "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"] {
      if let version = Bundle(path: path)?.infoDictionary?["CFBundleShortVersionString"] as? String { return version }
    }
    return nil
  }
}

private extension Character {
  var isASCIIDigit: Bool { isASCII && isNumber }
}
