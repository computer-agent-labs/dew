import CryptoKit
import Foundation

/// A site's cookies in both page engines' stores on this Mac (`WebKitCookieFollow`): what each store held of the site when
/// Dew last made them the same, as hashes (never a cookie), and how to bring the other store level with the one that
/// changed since. A site has a mark once it opened in WebKit in a profile (it "joined"); a site without one is Chromium's
/// alone and nothing here reads it.
///
/// The stores never read back the same bytes (WebKit keeps no "unspecified" SameSite and no priority, and caps lifetimes),
/// so sets are compared in a form both keep (`comparable`). Session cookies are compared within a run only: Chromium keeps
/// them across launches and WebKit never does, so WebKit's losing them at quit isn't a change (`Mark.session`).
public enum WebKitCookieJars {
  /// A site's mark in one profile. Kept across launches (`persistent`, `lead`, `loaded`); `session` lives for the run.
  public struct Mark: Codable, Sendable, Equatable {
    /// The engine whose set the other was last brought level with.
    public var lead: PageEngine
    /// `PageEngine.rawValue` → hash of that store's persistent cookies of the site, as last read or written.
    public var persistent: [String: String]
    /// The same for session cookies, this run only (nil: not taken this run).
    public var session: [String: String]?
    /// The engine of the site's latest main-frame load (nil: none seen): it leads when both stores changed.
    public var loaded: PageEngine?
    /// Chromium had a Secure cookie of the site (one whose copy into WebKit DevTools' read checks) when last read.
    public var secure: Bool
    /// `PageEngine.rawValue` → that store's protected (HttpOnly) persistent cookies of the site (`Protected`): which
    /// store leads when both changed. Empty: a mark from before these, which leaves that to the rule without them.
    public var protected: [String: Protected]
    /// The same for protected session cookies, this run only (as `session`).
    public var protectedSession: [String: Protected]?

    public init(lead: PageEngine, persistent: [String: String] = [:], session: [String: String]? = nil, loaded: PageEngine? = nil,
                secure: Bool = false, protected: [String: Protected] = [:], protectedSession: [String: Protected]? = nil) {
      self.lead = lead
      self.persistent = persistent
      self.session = session
      self.loaded = loaded
      self.secure = secure
      self.protected = protected
      self.protectedSession = protectedSession
    }

    private enum CodingKeys: String, CodingKey { case lead, persistent, loaded, secure, protected }
    public init(from decoder: any Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      lead = try c.decode(PageEngine.self, forKey: .lead)
      persistent = try c.decodeIfPresent([String: String].self, forKey: .persistent) ?? [:]
      loaded = try c.decodeIfPresent(PageEngine.self, forKey: .loaded)
      secure = try c.decodeIfPresent(Bool.self, forKey: .secure) ?? false
      protected = try c.decodeIfPresent([String: Protected].self, forKey: .protected) ?? [:]
      session = nil
      protectedSession = nil
    }
    public func encode(to encoder: any Encoder) throws {
      var c = encoder.container(keyedBy: CodingKeys.self)
      try c.encode(lead, forKey: .lead)
      try c.encode(persistent, forKey: .persistent)
      try c.encodeIfPresent(loaded, forKey: .loaded)
      if secure { try c.encode(secure, forKey: .secure) }
      if !protected.isEmpty { try c.encode(protected, forKey: .protected) }
    }
  }

  /// A store's protected (HttpOnly) cookies of a site, as hashes: their set (`keys`: domain, path and name), and the
  /// cookies with their values and flags but no expiry (`values`: a server renewing one's lifetime doesn't change it). A
  /// site's server sets these, a sign-in or a sign-out among them; a page's script can't. No cookie can be told from
  /// either.
  public struct Protected: Codable, Sendable, Equatable {
    public let keys: String
    public let values: String
  }

  public static func protected(_ cookies: [CookieRecord], session: Bool) -> Protected {
    let mine = cookies.filter { $0.isHTTPOnly && $0.isSession == session }.map(comparable)
    return Protected(keys: digest(mine.map { [$0.domain, $0.path, $0.name].joined(separator: "\u{1F}") }),
                     values: digest(mine.map { [$0.domain, $0.path, $0.name, $0.value, $0.secure ? "s" : "", $0.sameSite.rawValue]
                                         .joined(separator: "\u{1F}") }))
  }

  /// The site's cookies of a store: its registrable domain's, never a partitioned one (it belongs to another site's
  /// pages, and Chromium's read can't say which).
  public static func cookies(of site: String, in store: [CookieRecord]) -> [CookieRecord] {
    let sites: Set<String> = [site]
    return store.filter {
      $0.partitionKey == nil && domain($0.domain, mayBeIn: sites) && WebsiteDataCatalog.site(ofCookieDomain: $0.domain) == site
    }
  }

  /// Each of `sites`' cookies in `store`, by site: `cookies(of:in:)` for every one of them in one pass over the store (a
  /// check of hundreds of sites against thousands of cookies took seconds one site at a time).
  public static func cookiesBySite(_ sites: Set<String>, in store: [CookieRecord]) -> [String: [CookieRecord]] {
    var out: [String: [CookieRecord]] = [:]
    for cookie in store where cookie.partitionKey == nil && domain(cookie.domain, mayBeIn: sites) {
      guard let site = WebsiteDataCatalog.site(ofCookieDomain: cookie.domain), sites.contains(site) else { continue }
      out[site, default: []].append(cookie)
    }
    return out
  }

  /// A site's cookies in the comparable form, as one string: two sets are level (`step`'s first test) exactly when their
  /// keys are equal. Worked out off the main thread with the read.
  public static func levelKey(_ cookies: [CookieRecord]) -> String {
    Set(cookies.map(comparable).map {
      [$0.domain, $0.path, $0.name, $0.value, $0.secure ? "s" : "", $0.httpOnly ? "h" : "", $0.sameSite.rawValue, $0.day.map(String.init) ?? ""]
        .joined(separator: "\u{1F}")
    }).sorted().joined(separator: "\u{1E}")
  }

  /// Whether a cookie `domain` can be one of `sites`' (registrable domains, lowercase): the domain, or one of its parent
  /// domains, is one of them. A site is always a suffix of its cookies' domains, so this never drops one of its cookies;
  /// it only skips, before the exact test, the public-suffix lookup for every other site's.
  public static func domain(_ domain: String, mayBeIn sites: Set<String>) -> Bool {
    guard !sites.isEmpty else { return false }
    var host = Substring(domain.lowercased())
    while host.first == "." { host = host.dropFirst() }
    while !host.isEmpty {
      if sites.contains(String(host)) { return true }
      guard let dot = host.firstIndex(of: ".") else { return false }
      host = host[host.index(after: dot)...]
    }
    return false
  }

  /// A cookie as both stores keep it: no SameSite reads as Lax (what Chromium does with it, and how WebKit's copy is
  /// written), the expiry to the day, no priority or times.
  struct Comparable: Hashable {
    var domain: String, path: String, name: String, value: String
    var secure: Bool, httpOnly: Bool, sameSite: CookieRecord.SameSite, day: Int?
  }

  static func comparable(_ c: CookieRecord) -> Comparable {
    Comparable(domain: c.domain.lowercased(), path: c.path.isEmpty ? "/" : c.path, name: c.name, value: c.value, secure: c.isSecure,
               httpOnly: c.isHTTPOnly, sameSite: c.sameSite == .unspecified ? .lax : c.sameSite,
               day: c.expiresDate.map { Int(($0.timeIntervalSince1970 / 86_400).rounded()) })
  }

  /// A hash of a site's persistent or session cookies (`cookies(of:in:)`) in the comparable form: no cookie can be told
  /// from it.
  public static func hash(_ cookies: [CookieRecord], session: Bool) -> String {
    digest(cookies.filter { $0.isSession == session }.map(comparable).map {
      [$0.domain, $0.path, $0.name, $0.value, $0.secure ? "s" : "", $0.httpOnly ? "h" : "", $0.sameSite.rawValue, $0.day.map(String.init) ?? ""]
        .joined(separator: "\u{1F}")
    })
  }

  private static func digest(_ lines: [String]) -> String {
    SHA256.hash(data: Data(lines.sorted().joined(separator: "\u{1E}").utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
  }

  /// The keys of a store's cookies of a site that changed between two reads (set, changed or gone).
  public static func changedSince(read: [CookieRecord], now: [CookieRecord]) -> Set<CookieRecord.Key> {
    let before = Dictionary(read.map { ($0.key, comparable($0)) }, uniquingKeysWith: { a, _ in a })
    let after = Dictionary(now.map { ($0.key, comparable($0)) }, uniquingKeysWith: { a, _ in a })
    return Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
  }

  /// A mark of both stores' sets as they are now.
  public static func mark(chromium: [CookieRecord], webKit: [CookieRecord], lead: PageEngine, loaded: PageEngine?) -> Mark {
    Mark(lead: lead,
         persistent: [PageEngine.chromium.rawValue: hash(chromium, session: false), PageEngine.webkit.rawValue: hash(webKit, session: false)],
         session: [PageEngine.chromium.rawValue: hash(chromium, session: true), PageEngine.webkit.rawValue: hash(webKit, session: true)],
         loaded: loaded, secure: chromium.contains(where: \.isSecure),
         protected: [PageEngine.chromium.rawValue: protected(chromium, session: false), PageEngine.webkit.rawValue: protected(webKit, session: false)],
         protectedSession: [PageEngine.chromium.rawValue: protected(chromium, session: true),
                            PageEngine.webkit.rawValue: protected(webKit, session: true)])
  }

  /// What a check does for a joined site.
  public enum Step: Equatable, Sendable {
    /// Both stores hold the same (or neither changed): only the mark is taken again when they differ from it.
    case level
    /// `from`'s set is copied into the other store.
    case copy(from: PageEngine)
    /// Both changed and both engines have a live page of the site: nothing is written until one closes.
    case wait(lead: PageEngine)
  }

  /// The step for a site whose stores hold `chromium` and `webKit` (its cookies, `cookies(of:in:)`). `mark`: as kept (a
  /// mark without hashes is a site that joined before marks existed: both count as changed). `livePages`: the engines with
  /// a live page of the site. When both changed, the engine that alone has its pages open leads (what the person sees
  /// there is that store's), else the engine of its latest load, else `opensIn` (where the site's pages open).
  /// `opensIn` is asked only when it decides (both changed, no page or both engines' open, no load to go by).
  public static func step(chromium: [CookieRecord], webKit: [CookieRecord], mark: Mark, livePages: Set<PageEngine>,
                          opensIn: @autoclosure () -> PageEngine, prints: [PageEngine: Prints] = [:]) -> Step {
    let sets: [PageEngine: [CookieRecord]] = [.chromium: chromium, .webkit: webKit]
    if Set(chromium.map(comparable)) == Set(webKit.map(comparable)) { return .level }
    let now = Dictionary(uniqueKeysWithValues: PageEngine.allCases.map { engine in (engine, prints[engine] ?? Self.prints(sets[engine] ?? [])) })
    let moved = PageEngine.allCases.filter { engine in now[engine].map { changed($0, in: engine, since: mark) } ?? true }
    switch moved.count {
    case 0:
      // Neither changed, yet they differ: a run's first look at session cookies (WebKit lost them at quit) or a write that
      // didn't take. Nothing moves; the session top-up at the site's next WebKit load brings Chromium's back.
      return .level
    case 1:
      return .copy(from: moved[0])
    default:
      if let protected = protectedLead(now, since: mark) { return .copy(from: protected) }
      if livePages.count == 1, let open = livePages.first { return .copy(from: open) }
      let lead = mark.loaded ?? opensIn()
      return livePages.isEmpty ? .copy(from: lead) : .wait(lead: lead)
    }
  }

  /// When both stores changed since `mark`: the one engine whose protected cookies changed (`Protected`), by their set
  /// first (one gained or lost a cookie: a sign-in or sign-out), then by their values; nil when both or neither did, or
  /// the mark has none of these hashes. Each store's set is copied whole, so a sign-in reaches the other engine's open page
  /// at once and a script's cookie on the other side doesn't undo it.
  static func protectedLead(_ prints: [PageEngine: Prints], since mark: Mark) -> PageEngine? {
    var keys: [PageEngine] = [], values: [PageEngine] = []
    for engine in PageEngine.allCases {
      guard let kept = mark.protected[engine.rawValue], let now = prints[engine] else { return nil }
      var pairs = [(kept, now.protected)]
      if let session = mark.protectedSession?[engine.rawValue] { pairs.append((session, now.protectedSession)) }
      if pairs.contains(where: { $0.0.keys != $0.1.keys }) { keys.append(engine) }
      if pairs.contains(where: { $0.0.values != $0.1.values }) { values.append(engine) }
    }
    if keys.count == 1 { return keys[0] }
    return values.count == 1 ? values[0] : nil
  }

  /// Whether `engine`'s set of a site (`cookies(of:in:)`) changed since `mark`: its persistent cookies, and its session
  /// ones when the mark has them this run. A mark without the engine's hash counts as changed.
  public static func changed(_ set: [CookieRecord], in engine: PageEngine, since mark: Mark) -> Bool {
    changed(prints(set), in: engine, since: mark)
  }

  /// A site's set as its mark keeps it (`hash` of its persistent and its session cookies), worked out once: a check
  /// works out every site's off the main thread with the read.
  public struct Prints: Sendable, Equatable {
    public let persistent: String
    public let session: String
    public let protected: Protected
    public let protectedSession: Protected
  }

  public static func prints(_ set: [CookieRecord]) -> Prints {
    Prints(persistent: hash(set, session: false), session: hash(set, session: true), protected: protected(set, session: false),
           protectedSession: protected(set, session: true))
  }

  public static func changed(_ prints: Prints, in engine: PageEngine, since mark: Mark) -> Bool {
    guard let kept = mark.persistent[engine.rawValue] else { return true }
    if prints.persistent != kept { return true }
    guard let session = mark.session?[engine.rawValue] else { return false }
    return prints.session != session
  }

  /// How a copy treats what the target store has.
  public enum Copy: Equatable, Sendable {
    /// The target ends up with the source's set: what it lacks or keeps otherwise is written, and what only it has is
    /// deleted (a check after one store changed).
    case mirror
    /// What it lacks or keeps otherwise is written; nothing is deleted (a site's join: the WebKit store's side).
    case merge
    /// Only what it lacks; `sessionOnly`: only session cookies (the top-up at a run's first WebKit load: WebKit lost them
    /// at quit, Chromium kept them).
    case missing(sessionOnly: Bool)
  }

  /// The writes that bring `target`'s cookies of a site to `source`'s as `copy` says, under `targetEngine`'s write rules.
  /// A delete is an expired write: both engines' `importCookies` delete by it.
  public static func writes(from source: [CookieRecord], into target: [CookieRecord], targetEngine: PageEngine, copy: Copy,
                            now: Date = Date()) -> [CookieRecord] {
    let have = Dictionary(target.map { ($0.key, comparable($0)) }, uniquingKeysWith: { a, _ in a })
    let wanted = source.filter { cookie in
      switch copy {
      case .mirror, .merge: return have[cookie.key] != comparable(cookie)
      case .missing(let sessionOnly): return have[cookie.key] == nil && (!sessionOnly || cookie.isSession)
      }
    }
    var out = targetEngine == .webkit ? WebKitCookieRules.prepare(wanted, now: now).cookies : ChromiumCookieRules.prepare(wanted, now: now).cookies
    guard copy == .mirror else { return out }
    let keep = Set(source.map(\.key))
    for cookie in target where !keep.contains(cookie.key) {
      var gone = cookie
      gone.value = ""
      gone.expiresDate = Date(timeIntervalSince1970: 1)
      out.append(gone)
    }
    return out
  }
}
