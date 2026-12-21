import CryptoKit
import Foundation

/// Where live sync reads and writes cookies (the engine's stores).
@MainActor
public protocol LiveCookieStore: AnyObject {
  /// The store's cookies, opening it first where it isn't open in this run (as a page of its engine would).
  func allCookies(profile: ProfileKind) async -> [CookieRecord]
  /// The store's cookies where it's open in this run; nil where it isn't (WebKit's before its first page). It may have
  /// changed since live sync last read it (a run with Cookies sync off, or a quit after the last check).
  func cookiesIfOpen(profile: ProfileKind) async -> [CookieRecord]?
  /// Stores cookies (an expired one deletes the cookie with its name, domain and path).
  func importCookies(_ cookies: [CookieRecord], profile: ProfileKind) async -> Int
  func flushCookies(profile: ProfileKind) async
}

public extension LiveCookieStore {
  func cookiesIfOpen(profile: ProfileKind) async -> [CookieRecord]? { await allCookies(profile: profile) }
}

/// A site's cookies in each page engine's store on this Mac (`LiveCookies` with WebKit's store beside Chromium's): which
/// engine's set is this Mac's when neither changed, and each engine's set as live sync last read or wrote it, as a keyed
/// hash of each cookie (`LiveCookies.prints`: never a cookie, its name or its site). Kept for a site once WebKit's store has had it; a site only Chromium has has none (as
/// before WebKit pages synced). Local to this Mac (`AccountCookieMarks`), never sent.
public struct LiveCookieJars: Codable, Sendable, Equatable {
  public var lead: PageEngine
  /// `PageEngine.rawValue` → `LiveCookies.prints` of that engine's set.
  public var cookies: [String: [String]]

  public init(lead: PageEngine, cookies: [String: [String]] = [:]) {
    self.lead = lead
    self.cookies = cookies
  }

  /// No cookie of the site in either engine: the mark goes (a site that comes back is new to it).
  public var isEmpty: Bool { cookies.values.allSatisfy(\.isEmpty) }

  /// `marks` with `changed` kept over them, less the ones left with no cookies.
  public static func merged(_ marks: [String: LiveCookieJars], _ changed: [String: LiveCookieJars]) -> [String: LiveCookieJars] {
    marks.merging(changed) { _, new in new }.filter { !$0.value.isEmpty }
  }
}

/// Where this Mac's `LiveCookieJars` are kept between cookie reads: the one place they're read from and written to
/// (the account's settings: `AccountCookieMarks`). `LiveCookies` reads them; whoever drives it keeps what a read or a write
/// left (`keep`), before noting any change, so a change noted is never older than its mark.
@MainActor
public protocol LiveCookieMarks: AnyObject {
  /// The marks, by cookie record key (`LiveRecordKey.string`).
  var marks: [String: LiveCookieJars] { get }
  /// A read has kept marks before: a WebKit set with no mark is new since then.
  var seeded: Bool { get }
  /// The key of the marks' cookie hashes (`LiveCookies.prints`): this Mac's own, random, kept with the marks and never
  /// sent. It's kept with the marks and `seeded`, in one save; without one (none yet), a new one, with no marks and not
  /// seeded, as a first read.
  var key: SymmetricKey { get }
  /// Keeps `changed` over the marks of the same keys (`LiveCookieJars.merged`: one with no cookies goes); `seeded`: after
  /// a read.
  func keep(_ changed: [String: LiveCookieJars], seeded: Bool)
}

/// Live sync's cookie marks (`LiveCookieMarks`) in the account's settings, with the key of their hashes: what this Mac's
/// stores held is about its engines, not the account's rows, so they last while sync is off and across a reset or a join
/// of the account. Never sent: settings sync sends only the settings it names.
@MainActor
public final class AccountCookieMarks: LiveCookieMarks {
  /// The marks, whether a read had kept them, and their hashes' key, in one setting (`Stored`): written together, so a
  /// key never goes without its marks or comes with another key's.
  public static let marksKey = "liveCookieJars"

  /// What's kept: the key as base64 of its 32 bytes.
  struct Stored: Codable {
    var marks: [String: LiveCookieJars]
    var seeded: Bool
    var key: String?
  }

  private let defaults: UserDefaults
  private var kept: (marks: [String: LiveCookieJars], seeded: Bool, key: SymmetricKey)

  /// A key that's missing or not 32 bytes is a new one, and the marks start again (none, not seeded), as a first read:
  /// hashes under another key mean nothing.
  public init(defaults: UserDefaults) {
    self.defaults = defaults
    let stored = defaults.data(forKey: Self.marksKey).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
    if let stored, let data = stored.key.flatMap({ Data(base64Encoded: $0) }), data.count == 32 {
      kept = (stored.marks, stored.seeded, SymmetricKey(data: data))
    } else {
      kept = ([:], false, SymmetricKey(size: .bits256))
      if stored != nil { save() }
    }
  }

  public var marks: [String: LiveCookieJars] { kept.marks }
  public var seeded: Bool { kept.seeded }
  public var key: SymmetricKey { kept.key }

  /// Saved only when something changed: a check of a Mac whose cookies didn't move writes nothing.
  public func keep(_ changed: [String: LiveCookieJars], seeded: Bool) {
    let marks = LiveCookieJars.merged(kept.marks, changed)
    guard marks != kept.marks || (seeded && !kept.seeded) else { return }
    kept.marks = marks
    if seeded { kept.seeded = true }
    save()
  }

  private func save() {
    let stored = Stored(marks: kept.marks, seeded: kept.seeded, key: kept.key.withUnsafeBytes { Data($0) }.base64EncodedString())
    if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: Self.marksKey) }
  }
}

/// Cookies as live sync's records: one record per profile and site
/// (registrable domain: `personal/github.com`, `<profile id>/google.co.uk`) holding that site's whole cookie set in one
/// field (`cookies`), so the newest set wins as a unit: a site's session, CSRF and sign-in cookies
/// often only work together, and two Macs signed in to different accounts must never be mixed. Only sites whose cookies
/// changed go up. Persistent cookies only (a session cookie ends with the browser), never a partitioned one (CEF can't
/// store its partition). A site whose cookies all went is an empty set. Sealed once the account is
/// (`LiveSyncRecords.sealedFields`).
///
/// Two page engines: Chromium's store, and WebKit's for WebKit pages (`stores`). Nothing is copied from one to the other
/// here; each is read, and written for the sites it holds. A site WebKit's store has had keeps a mark
/// (`LiveCookieJars`), and its set is this Mac's from whichever engine changed it since the last read or write
/// (`choose`): any change in the engine whose set the account has from this Mac, only a cookie gained or changed in the
/// other; both changed, the engine the site opens in on this Mac wins (`opensIn`). WebKit's store is read only while
/// its engine runs (`cookiesIfOpen`). Another Mac's set is written into
/// the engine the site opens in here and into the other one too when that one holds the site's cookies
/// (`targets`). A site no WebKit store had is Chromium's alone, as before.
@MainActor
public final class LiveCookies {
  /// Each page engine's store: Chromium's always, WebKit's beside it in the app.
  public let stores: [PageEngine: any LiveCookieStore]
  public var store: any LiveCookieStore { stores[.chromium]! }
  /// The engine a site's new pages open in on this Mac (its Engine, the default, the protected-video list), by profile
  /// and site: what another Mac's set is written into, and whose set wins when both engines changed one.
  public var opensIn: @MainActor (BrowserProfile, String) -> PageEngine = { _, _ in .chromium }
  /// Whose set wins when both engines changed a site, before `opensIn` (nil: `opensIn`'s): in the app, the engine the
  /// two stores of a site are made level from (`WebKitCookieFollow.lead`), so the set that goes up is that one.
  public var leads: @MainActor (BrowserProfile, String) -> PageEngine? = { _, _ in nil }
  /// The marks `read` and `apply` start from (none: no site has one, as on a Mac with no WebKit store).
  public var marks: (any LiveCookieMarks)?
  /// The hashes' key with no marks kept (nothing to compare them with in another run).
  private let ownKey = SymmetricKey(size: .bits256)
  /// A site's set is capped below the server's limit (`live.ts`: 64 KB a `cookies` record); a bigger one isn't synced.
  public nonisolated static let maxBytes = 60 * 1024
  public nonisolated static let field = LiveCookieValue.field
  /// How many empty sets in one push the server refuses as a wipe of the cookies (`live.ts` `WIPE_SITES`).
  public nonisolated static let wipeSites = 5

  public convenience init(store: any LiveCookieStore) { self.init(stores: [.chromium: store]) }

  public init(stores: [PageEngine: any LiveCookieStore]) {
    precondition(stores[.chromium] != nil, "Chromium's store is always one")
    self.stores = stores
  }

  /// The engines with a store, Chromium's first.
  private var engines: [PageEngine] { PageEngine.allCases.filter { stores[$0] != nil } }

  /// The record id's profile part: `personal`, or the profile's id.
  public nonisolated static func profileKey(_ profile: BrowserProfile) -> String { profile.isPersonal ? "personal" : profile.id.uuidString }

  public func records(profiles: [BrowserProfile]) async -> [LiveRecordKey: LiveFields] {
    await read(profiles: profiles, base: { _ in nil }).records
  }

  /// This Mac's sets (one per site), and the marks of the sites WebKit's store has had, as this read leaves them (for
  /// `marks.keep`). Starts from `marks`; when they were never seeded, a WebKit set with no mark was there before this
  /// build, and only a site the account has no set for goes up. `base`: the account's set of a site as this Mac last
  /// saw it. WebKit's store isn't opened to be read (`cookiesIfOpen`); while it isn't open, a site with a mark is
  /// Chromium's when Chromium's change counts, and otherwise can't be told (`held`): neither a set nor gone, it waits for
  /// a read. `unread`: the profiles (`profileKey`) whose WebKit store wasn't read: what it holds may have changed since
  /// the last read (in a run with Cookies sync off, or after the last check before a quit), so a site with no mark that
  /// Chromium hasn't got may be in it, and isn't gone either. `openingWebKit`: WebKit's store is opened to read it, as
  /// its first page would (the WebKit engine made).
  public func read(profiles: [BrowserProfile], openingWebKit: Bool = false, base: (LiveRecordKey) -> LiveFields?) async
    -> (records: [LiveRecordKey: LiveFields], jars: [String: LiveCookieJars], held: Set<LiveRecordKey>, unread: Set<String>) {
    // The key first: a new one comes with no marks, not seeded.
    let key = marks?.key ?? ownKey
    let jars = marks?.marks ?? [:], seeded = marks?.seeded ?? false
    var out: [LiveRecordKey: LiveFields] = [:]
    var marks: [String: LiveCookieJars] = [:]
    var held = Set<LiveRecordKey>(), unread = Set<String>()
    for profile in profiles {
      let profileKey = Self.profileKey(profile)
      let chromium = Self.records(await store.cookiesIfOpen(profile: profile.engineProfile) ?? [], profileKey: profileKey)
      guard let webKitStore = stores[.webkit] else {
        out.merge(chromium) { a, _ in a }
        continue
      }
      let prefix = Self.key(profileKey: profileKey, site: "").string
      let webKit: [CookieRecord]? = openingWebKit ? await webKitStore.allCookies(profile: profile.engineProfile)
        : await webKitStore.cookiesIfOpen(profile: profile.engineProfile)
      let webKitSets = webKit.map { Self.records($0, profileKey: profileKey) }
      if webKitSets == nil { unread.insert(profileKey) }
      var keys = Set(chromium.keys).union(webKitSets.map { Array($0.keys) } ?? [])
      for k in jars.keys where k.hasPrefix(prefix) { if let key = LiveRecordKey(string: k) { keys.insert(key) } }
      for record in keys {
        // Never in WebKit's store: Chromium's alone, as before.
        guard webKitSets?[record] != nil || jars[record.string] != nil else {
          if let set = chromium[record] { out[record] = set }
          continue
        }
        let site = String(record.id.dropFirst(profileKey.count + 1))
        guard let chosen = Self.choose(chromium: chromium[record], webKit: webKitSets?[record], webKitRead: webKitSets != nil,
                                       mark: jars[record.string], seeded: seeded, base: base(record),
                                       opensIn: leads(profile, site) ?? opensIn(profile, site), key: key)
        else {
          held.insert(record)
          continue
        }
        if let set = chosen.set { out[record] = set }
        marks[record.string] = chosen.mark
      }
    }
    return (out, marks, held, unread)
  }

  /// A site's set on this Mac, from the engine that changed it since its mark; both changed, `opensIn`'s; neither, the
  /// mark's lead's (the engine whose set the account last had from or gave to this Mac). In the lead any change counts; in
  /// the other engine only a cookie it gained or changed, never one it lost: its cookies of the site aren't the account's
  /// set, and one of them expiring (the engine idle for the site) is no change of this Mac's. Without a mark (the first
  /// read, or a site new to WebKit's store): Chromium's changed when it isn't the account's set, as before; WebKit's when
  /// it has cookies and either `seeded` (it's new since the last read) or the account has no set for the site (the first
  /// read of this build sends nothing over the account's). A set of nil: the engine chosen has none (the site signed out
  /// there). `webKitRead` false (WebKit's store not open): WebKit's set is as its mark keeps it, and nil when WebKit's is
  /// the set, which this read can't tell; nil too where the site opens in WebKit and Chromium's changed, since WebKit's
  /// may have changed too (since its last read) and would be the set.
  nonisolated static func choose(chromium: LiveFields?, webKit: LiveFields?, webKitRead: Bool = true,
                                 mark: LiveCookieJars?, seeded: Bool, base: LiveFields?, opensIn: PageEngine, key: SymmetricKey)
    -> (set: LiveFields?, mark: LiveCookieJars)? {
    let sets: [PageEngine: LiveFields] = [.chromium: chromium, .webkit: webKit].compactMapValues { $0 }
    let now = Dictionary(uniqueKeysWithValues: PageEngine.allCases.filter { $0 != .webkit || webKitRead }.map { ($0, prints(sets[$0], key: key)) })
    func changed(_ engine: PageEngine) -> Bool {
      guard let current = now[engine] else { return false }
      if let mark, let kept = mark.cookies[engine.rawValue] {
        return engine == mark.lead ? current != kept : !Set(current).isSubset(of: kept)
      }
      let set = sets[engine]
      switch engine {
      case .chromium: return normalized(set ?? emptySet) != normalized(base ?? emptySet)
      case .webkit: return set != nil && (seeded || base == nil)
      }
    }
    let moved = PageEngine.allCases.filter(changed)
    if !webKitRead, opensIn == .webkit, moved.contains(.chromium) { return nil }
    let lead = moved.count == 1 ? moved[0] : moved.count > 1 ? opensIn : mark?.lead ?? .chromium
    guard now[lead] != nil else { return nil }
    var cookies = mark?.cookies ?? [:]
    for (engine, kept) in now { cookies[engine.rawValue] = kept }
    return (sets[lead], LiveCookieJars(lead: lead, cookies: cookies))
  }

  /// A set as a mark keeps it: of each cookie as this Mac reads its own (`normalized`: its name, domain, path, value,
  /// expiry to the day and attributes together), an HMAC with this Mac's key (`LiveCookieMarks.key`), cut to 6 bytes
  /// (12 hex digits), sorted; none for no set. No cookie, name or site is kept, nor can be told from it without the key,
  /// not even by trying common names.
  nonisolated static func prints(_ fields: LiveFields?, key: SymmetricKey) -> [String] {
    guard let set = fields.flatMap(normalized)?[field]?.array else { return [] }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return set.map { cookie in
      HMAC<SHA256>.authenticationCode(for: (try? encoder.encode(cookie)) ?? Data(), using: key).prefix(6)
        .map { String(format: "%02x", $0) }.joined()
    }.sorted()
  }

  /// The engines another Mac's set of `site` is written into: the one it opens in here (Chromium's when that has no
  /// store), and any other whose store has the site's cookies (`holding`), so neither keeps an older sign-in.
  nonisolated static func targets(opensIn: PageEngine, holding: Set<PageEngine>, available: [PageEngine]) -> [PageEngine] {
    let first = available.contains(opensIn) ? opensIn : .chromium
    return [first] + available.filter { $0 != first && holding.contains($0) }
  }

  /// A profile's cookies as records, one per site.
  public nonisolated static func records(_ cookies: [CookieRecord], profileKey: String) -> [LiveRecordKey: LiveFields] {
    var bySite: [String: [CookieRecord]] = [:]
    for c in cookies where c.expiresDate != nil && c.partitionKey == nil {
      guard let site = WebsiteDataCatalog.site(ofCookieDomain: c.domain), !site.contains("/") else { continue }
      bySite[site, default: []].append(c)
    }
    var out: [LiveRecordKey: LiveFields] = [:]
    let encoder = JSONEncoder()
    for (site, list) in bySite {
      let set = LiveValue.array(list.sorted { ($0.key.domain, $0.key.path, $0.key.name) < ($1.key.domain, $1.key.path, $1.key.name) }.map(value))
      guard ((try? encoder.encode(set))?.count ?? .max) <= maxBytes else { continue }
      out[key(profileKey: profileKey, site: site)] = [field: set]
    }
    return out
  }

  public nonisolated static func key(profileKey: String, site: String) -> LiveRecordKey {
    LiveRecordKey(LiveSyncRecords.cookies, "\(profileKey)/\(site)")
  }

  /// A site with no cookies left: an empty set.
  public nonisolated static let emptySet: LiveFields = [field: .array([])]
  /// A set with a cookie in it (not a sign-out).
  public nonisolated static func hasCookies(_ fields: LiveFields?) -> Bool { fields?[field]?.array?.isEmpty == false }

  nonisolated static func value(_ c: CookieRecord) -> LiveValue { LiveCookieValue.value(c) }
  nonisolated static func cookie(_ value: LiveValue) -> CookieRecord? { LiveCookieValue.cookie(value) }

  /// Another Mac's sets: each site's cookies here become that set (this Mac's other cookies of the site go: stored
  /// expired, which deletes them).
  /// Returns the sets it couldn't apply (a profile this Mac doesn't have yet), and the sets the engine stored otherwise
  /// than sent (a cookie it refused or changed): those are what this Mac has, so they aren't sent back as its change.
  /// Nothing more reaches the engine once `proceed` says no (checked before each write and read-back).
  ///
  /// `ownSets`: the sets this Mac sent itself, coming back (a push whose answer was lost, refused when it's sent again;
  /// a download of everything). They aren't written: the engine had that set when this Mac read it, and the site may
  /// have replaced cookies of it since, which a site that ends the session when a replaced one comes back (Google)
  /// answers by signing the person out. Whatever this Mac has goes up at the next cookie check if it differs. The caller
  /// leaves out the ones to write all the same (a refused wipe's, a fresh join's).
  /// With WebKit's store, each set goes into the engines `targets` names, each with its own rules, and what it reads
  /// back is taken from the engine the site opens in. A store not open in this run (WebKit's before its first page) is
  /// opened only for a set it gets: the site opens in it, or its mark says it has the site's cookies. `jars`: the marks it
  /// changed (a site written into WebKit's store, or one with a mark), for `marks.keep`.
  @discardableResult
  public func apply(_ plan: LiveApplyPlan, profiles: [BrowserProfile], ownSets: Set<LiveRecordKey> = [],
                    while proceed: () -> Bool = { true }) async
    -> (failed: Set<LiveRecordKey>, stored: [LiveRecordKey: LiveFields], jars: [String: LiveCookieJars]) {
    let printKey = marks?.key ?? ownKey
    let jars = marks?.marks ?? [:]
    let byKey = Dictionary(profiles.map { (Self.profileKey($0), $0) }, uniquingKeysWith: { a, _ in a })
    var sites: [String: [String: [CookieRecord]]] = [:]
    var failed = Set<LiveRecordKey>()
    var stored: [LiveRecordKey: LiveFields] = [:]
    var marks: [String: LiveCookieJars] = [:]
    let engines = engines
    for (key, fields) in plan.upserts {
      guard let slash = key.id.firstIndex(of: "/"), let set = fields[Self.field]?.array else { continue }
      let profileKey = String(key.id[..<slash])
      // A profile this Mac doesn't have (yet): the set waits, and nothing is read back for it meanwhile.
      guard byKey[profileKey] != nil else { failed.insert(key); continue }
      sites[profileKey, default: [:]][String(key.id[key.id.index(after: slash)...])] = set.compactMap(Self.cookie)
    }
    for (profileKey, bySite) in sites {
      guard let profile = byKey[profileKey] else { continue }
      let kind = profile.engineProfile
      guard proceed() else { break }
      var local: [PageEngine: [CookieRecord]] = [:]
      for engine in engines { local[engine] = await stores[engine]!.cookiesIfOpen(profile: kind) }
      func holds(_ engine: PageEngine, _ site: String) -> Bool {
        guard let cookies = local[engine] else {
          // Not open in this run: its mark says whether it has the site's cookies.
          return jars[Self.key(profileKey: profileKey, site: site).string]?.cookies[engine.rawValue]?.isEmpty == false
        }
        return cookies.contains { $0.partitionKey == nil && WebsiteDataCatalog.site(ofCookieDomain: $0.domain) == site }
      }
      var writes: [PageEngine: [CookieRecord]] = [:]
      var into: [String: [PageEngine]] = [:]
      var moved = Set<String>()
      for site in bySite.keys {
        if ownSets.contains(Self.key(profileKey: profileKey, site: site)) {
          moved.insert(site)
          continue
        }
        into[site] = Self.targets(opensIn: opensIn(profile, site), holding: Set(engines.filter { holds($0, site) }), available: engines)
      }
      // A store a set goes into that isn't open yet opens now, as a page of its engine would.
      for engine in engines where local[engine] == nil && into.values.contains(where: { $0.contains(engine) }) {
        guard proceed() else { break }
        local[engine] = await stores[engine]!.allCookies(profile: kind)
      }
      for (site, set) in bySite {
        guard let targets = into[site] else { continue }
        let kept = Set(set.map(\.key))
        for engine in targets {
          for c in local[engine] ?? [] where c.partitionKey == nil && !kept.contains(c.key) && WebsiteDataCatalog.site(ofCookieDomain: c.domain) == site {
            var gone = c
            gone.value = ""
            gone.expiresDate = Date(timeIntervalSince1970: 1)
            writes[engine, default: []].append(gone)
          }
          writes[engine, default: []] += engine == .webkit ? WebKitCookieRules.prepare(set).cookies : ChromiumCookieRules.prepare(set).cookies
        }
      }
      guard writes.values.contains(where: { !$0.isEmpty }) else { continue }
      for engine in engines where !(writes[engine] ?? []).isEmpty {
        guard proceed() else { break }
        _ = await stores[engine]!.importCookies(writes[engine]!, profile: kind)
        guard proceed() else { break }
        await stores[engine]!.flushCookies(profile: kind)
      }
      // Read back each engine written, and each a site opens in (what it has is this Mac's set of the site).
      let leads = Set(into.values.compactMap(\.first))
      var read: [PageEngine: [LiveRecordKey: LiveFields]] = [:]
      for engine in engines where !(writes[engine] ?? []).isEmpty || leads.contains(engine) {
        guard proceed() else { break }
        read[engine] = Self.records(await stores[engine]!.allCookies(profile: kind), profileKey: profileKey)
      }
      guard proceed() else { break }
      for site in bySite.keys where !moved.contains(site) {
        let key = Self.key(profileKey: profileKey, site: site)
        guard let targets = into[site], let lead = targets.first, let have = read[lead] else { continue }
        let sent = plan.upserts[key].flatMap { Self.normalized($0) }
        let set = have[key] ?? Self.emptySet
        if sent != set { stored[key] = set }
        // A site WebKit's store has (or had): its mark follows what each engine now holds.
        guard engines.contains(.webkit), targets.contains(.webkit) || jars[key.string] != nil else { continue }
        var mark = jars[key.string] ?? LiveCookieJars(lead: lead)
        mark.lead = lead
        for engine in targets { mark.cookies[engine.rawValue] = Self.prints(read[engine]?[key], key: printKey) }
        for engine in engines where mark.cookies[engine.rawValue] == nil {
          guard let cookies = local[engine] else { continue }
          mark.cookies[engine.rawValue] = Self.prints(Self.records(cookies, profileKey: profileKey)[key], key: printKey)
        }
        marks[key.string] = mark
      }
    }
    return (failed, stored, marks)
  }

  /// A set as this Mac reads its own (sorted, expiries to the day).
  nonisolated static func normalized(_ fields: LiveFields) -> LiveFields? {
    guard let set = fields[field]?.array else { return nil }
    let cookies = set.compactMap(cookie).filter { $0.expiresDate != nil && $0.partitionKey == nil }
    let sorted = cookies.sorted { ($0.key.domain, $0.key.path, $0.key.name) < ($1.key.domain, $1.key.path, $1.key.name) }
    return [field: .array(sorted.map(value))]
  }
}

/// A page engine's cookie store (`BrowserEngine.allCookies(profile:in:)` / `importCookies` / `flushCookies`,
/// docs/cookies.md): Chromium's, or WebKit's under a routing engine (none: nothing).
@MainActor
public final class EngineCookieStore: LiveCookieStore {
  public let engine: any BrowserEngine
  public let pageEngine: PageEngine
  /// WebKit's: opens its store where it isn't open in this run (makes the WebKit engine, as its first page would).
  private weak var routing: RoutingEngine?
  public init(engine: any BrowserEngine, pageEngine: PageEngine = .chromium, routing: RoutingEngine? = nil) {
    self.engine = engine
    self.pageEngine = pageEngine
    self.routing = routing
  }
  public func allCookies(profile: ProfileKind) async -> [CookieRecord] {
    if let cookies = await cookiesIfOpen(profile: profile) { return cookies }
    if pageEngine == .webkit { _ = routing?.webKitEngine() }
    return await engine.allCookies(profile: profile, in: pageEngine) ?? []
  }
  public func cookiesIfOpen(profile: ProfileKind) async -> [CookieRecord]? {
    let cookies = await engine.allCookies(profile: profile, in: pageEngine)
    return pageEngine == .chromium ? cookies ?? [] : cookies
  }
  public func importCookies(_ cookies: [CookieRecord], profile: ProfileKind) async -> Int {
    await engine.importCookies(cookies, profile: profile, in: pageEngine)
  }
  public func flushCookies(profile: ProfileKind) async { await engine.flushCookies(profile: profile, in: pageEngine) }
}
