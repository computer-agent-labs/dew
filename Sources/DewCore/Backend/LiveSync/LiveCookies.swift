import CryptoKit
import Foundation

/// Where live sync reads and writes cookies (the engine's stores).
@MainActor
public protocol LiveCookieStore: AnyObject {
  /// The store's cookies, opening it first where it isn't open in this run (as a page of its engine would).
  func allCookies(profile: ProfileKind) async -> [CookieRecord]
  /// The store's cookies where it's open in this run; nil where it isn't (WebKit's before its first page), or where its
  /// read failed (Chromium's, which is always open: `BrowserEngine.readCookies`). It may have changed since live sync
  /// last read it (a run with Cookies sync off, or a quit after the last check).
  func cookiesIfOpen(profile: ProfileKind) async -> [CookieRecord]?
  /// Stores cookies (an expired one deletes the cookie with its name, domain and path).
  func importCookies(_ cookies: [CookieRecord], profile: ProfileKind) async -> Int
  /// Writes the store's changes to disk: whether it confirmed they're there (unbounded: `LiveCookies.notOnDisk` bounds it).
  func flushCookies(profile: ProfileKind) async -> CookieFlushResult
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

/// Whether a profile's WebKit store may hold a cookie change live sync hasn't sent (`LiveCookies.note`). Live sync reads
/// WebKit's store only once the WebKit engine runs, so a change made in a WebKit page just before a quit or a crash would
/// otherwise wait in a later run for a WebKit page to open; with the note set, the first check after the launch's first
/// sync opens WebKit's store to read it (`LiveSyncService.checkCookies`). Two counts per profile, in the account's
/// settings and saved at once: `noted` grows at each WebKit document of the profile (before its scripts run: no page
/// changes WebKit's cookies before it), and a check that read the store, left nothing of the profile's cookies unsent
/// and found no WebKit page of it open sets `sent` to the `noted` it read before its read. The note is set while `noted`
/// is ahead, so a document that commits during a check keeps it for the next one.
@MainActor
public final class WebKitCookieNote {
  public static let defaultsKey = "liveCookieWebKitNote"

  struct Counts: Codable, Equatable {
    var noted = 0
    var sent = 0
  }

  private let defaults: UserDefaults
  private var counts: [String: Counts]

  public init(defaults: UserDefaults) {
    self.defaults = defaults
    counts = defaults.data(forKey: Self.defaultsKey).flatMap { try? JSONDecoder().decode([String: Counts].self, from: $0) } ?? [:]
  }

  /// A persistent profile's; none for a private one (nothing of it is synced).
  nonisolated static func key(_ profile: ProfileKind) -> String? {
    switch profile {
    case .shared: return "shared"
    case .isolated(let id): return "isolated/" + id
    case .incognito: return nil
    }
  }

  /// A WebKit document of `profile` committed: its store may change from here.
  public func note(_ profile: ProfileKind) {
    guard let key = Self.key(profile) else { return }
    counts[key, default: Counts()].noted += 1
    save()
  }

  public func isSet(_ profile: ProfileKind) -> Bool {
    guard let key = Self.key(profile), let counts = counts[key] else { return false }
    return counts.noted > counts.sent
  }

  /// What a check takes before its read, and gives back to `sent(_:upTo:)` if it leaves nothing unsent.
  public func stamp(_ profile: ProfileKind) -> Int {
    Self.key(profile).flatMap { counts[$0]?.noted } ?? 0
  }

  /// Everything noted up to `stamp` was read and sent; what was noted after it keeps the note set.
  public func sent(_ profile: ProfileKind, upTo stamp: Int) {
    guard let key = Self.key(profile), var entry = counts[key], stamp > entry.sent else { return }
    entry.sent = min(stamp, entry.noted)
    counts[key] = entry
    save()
  }

  private func save() {
    if let data = try? JSONEncoder().encode(counts) { defaults.set(data, forKey: Self.defaultsKey) }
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
  /// Whether a profile's WebKit store may hold a change not yet sent (none: never, as on a Mac with no WebKit store).
  public var note: WebKitCookieNote?
  /// Whether a WebKit page of the profile is open: it can change its cookies unreported (macOS 26 reports none), so the
  /// note stays set while one is.
  public var webKitPageOpen: @MainActor (BrowserProfile) -> Bool = { _ in false }
  /// One job at a time reads or writes a profile's stores (the app's are shared with the checks that keep a site's
  /// cookies level between its engines).
  public var turns = CookieTurns()
  /// How long a store has to confirm its changes are on disk before they count (applied, or sent).
  public var flushWait: Duration = .seconds(10)
  /// Waits out `flushWait`, and tells the time a wave has taken (a test's virtual clock).
  var sleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
  var now: @MainActor () -> ContinuousClock.Instant = { .now }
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
  /// Chromium hasn't got may be in it, and isn't gone either. `openingWebKit`: the profiles (`profileKey`) whose WebKit
  /// store is opened to read it, as its first page would (the WebKit engine made).
  public func read(profiles: [BrowserProfile], openingWebKit: Set<String> = [], base: (LiveRecordKey) -> LiveFields?) async
    -> (records: [LiveRecordKey: LiveFields], jars: [String: LiveCookieJars], held: Set<LiveRecordKey>, unread: Set<String>, whole: Bool) {
    // The key first: a new one comes with no marks, not seeded.
    let key = marks?.key ?? ownKey
    let jars = marks?.marks ?? [:], seeded = marks?.seeded ?? false
    // The stores on the main thread (the engines' calls); the sets, prints and comparing off it (`computed`): thousands
    // of cookies take hundreds of milliseconds to hash. What changed meanwhile (another Mac's set applied, a clear) the
    // caller sees from its own snapshot, as for a change during a store's read.
    // Each profile's stores under its cookie turn (`turns`): never a site another job is halfway through writing. A read
    // that outlasted the turn's lease may have met one: the read isn't `whole`.
    var inputs: [ReadInput] = []
    var whole = true
    for profile in profiles {
      let profileKey = Self.profileKey(profile)
      let turn = await turns.take(profile.engineProfile)
      // Chromium's read failed: its store's cookies aren't known, so the read isn't `whole` (never an empty store).
      let chromiumRead = await store.cookiesIfOpen(profile: profile.engineProfile)
      let chromium = chromiumRead ?? []
      if chromiumRead == nil { whole = false }
      var webKit: [CookieRecord]?
      if let webKitStore = stores[.webkit] {
        webKit = openingWebKit.contains(profileKey) ? await webKitStore.allCookies(profile: profile.engineProfile)
          : await webKitStore.cookiesIfOpen(profile: profile.engineProfile)
      }
      whole = whole && turn.isHeld
      turn.give()
      inputs.append(ReadInput(profileKey: profileKey, chromium: chromium, webKit: webKit, hasWebKitStore: stores[.webkit] != nil))
    }
    let work = Task.detached(priority: .userInitiated) { Self.computed(inputs, jars: jars, printKey: key) }
    if let whileComputing { await whileComputing() }
    let computed = await work.value
    var out: [LiveRecordKey: LiveFields] = [:]
    var marks: [String: LiveCookieJars] = [:]
    var held = Set<LiveRecordKey>(), unread = Set<String>()
    for (profile, read) in zip(profiles, computed) {
      guard read.hasWebKitStore else {
        out.merge(read.chromium) { a, _ in a }
        continue
      }
      if read.webKit == nil { unread.insert(read.profileKey) }
      // Never in WebKit's store: Chromium's alone, as before.
      for (record, set) in read.chromium where read.candidates[record] == nil { out[record] = set }
      for (record, candidate) in read.candidates {
        let site = String(record.id.dropFirst(read.profileKey.count + 1))
        guard let chosen = Self.choose(chromium: read.chromium[record], webKit: read.webKit?[record], webKitRead: read.webKit != nil,
                                       mark: jars[record.string], seeded: seeded, base: base(record),
                                       opensIn: { self.leads(profile, site) ?? self.opensIn(profile, site) }, now: candidate.prints,
                                       chromiumNormalized: candidate.chromiumNormalized)
        else {
          held.insert(record)
          continue
        }
        if let set = chosen.set { out[record] = set }
        marks[record.string] = chosen.mark
      }
    }
    return (out, marks, held, unread, whole)
  }

  /// Awaited on the main thread while `read` works out its sets off it (tests of a change meanwhile).
  var whileComputing: (@MainActor () async -> Void)?

  /// One profile's stores as `read` got them.
  struct ReadInput: Sendable {
    let profileKey: String
    let chromium: [CookieRecord]
    /// nil: WebKit's store wasn't read (not open), or there is none (`hasWebKitStore`).
    let webKit: [CookieRecord]?
    let hasWebKitStore: Bool
  }

  /// What `read` works out from one profile's stores off the main thread: each engine's sets, and for each site `choose`
  /// decides (one in WebKit's store, or with a mark) each engine's prints and Chromium's set normalized.
  struct ReadComputed: Sendable {
    let profileKey: String
    let hasWebKitStore: Bool
    let chromium: [LiveRecordKey: LiveFields]
    let webKit: [LiveRecordKey: LiveFields]?
    let candidates: [LiveRecordKey: (prints: [PageEngine: [String]], chromiumNormalized: LiveFields?)]
  }

  nonisolated static func computed(_ inputs: [ReadInput], jars: [String: LiveCookieJars], printKey: SymmetricKey) -> [ReadComputed] {
    inputs.map { input in
      let chromium = records(input.chromium, profileKey: input.profileKey)
      let webKit = input.webKit.map { records($0, profileKey: input.profileKey) }
      var candidates: [LiveRecordKey: (prints: [PageEngine: [String]], chromiumNormalized: LiveFields?)] = [:]
      if input.hasWebKitStore {
        var keys = Set(webKit.map { Array($0.keys) } ?? [])
        let prefix = key(profileKey: input.profileKey, site: "").string
        for k in jars.keys where k.hasPrefix(prefix) { if let record = LiveRecordKey(string: k) { keys.insert(record) } }
        for record in keys {
          candidates[record] = (prints(chromium: chromium[record], webKit: webKit?[record], webKitRead: webKit != nil, key: printKey),
                                normalized(chromium[record] ?? emptySet))
        }
      }
      return ReadComputed(profileKey: input.profileKey, hasWebKitStore: input.hasWebKitStore, chromium: chromium, webKit: webKit,
                          candidates: candidates)
    }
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
    choose(chromium: chromium, webKit: webKit, webKitRead: webKitRead, mark: mark, seeded: seeded, base: base, opensIn: { opensIn },
           now: prints(chromium: chromium, webKit: webKit, webKitRead: webKitRead, key: key),
           chromiumNormalized: normalized(chromium ?? emptySet))
  }

  /// Each engine's prints of a site's sets, as `choose` compares them (WebKit's only when read).
  nonisolated static func prints(chromium: LiveFields?, webKit: LiveFields?, webKitRead: Bool, key: SymmetricKey) -> [PageEngine: [String]] {
    let sets: [PageEngine: LiveFields] = [.chromium: chromium, .webkit: webKit].compactMapValues { $0 }
    return Dictionary(uniqueKeysWithValues: PageEngine.allCases.filter { $0 != .webkit || webKitRead }.map { ($0, prints(sets[$0], key: key)) })
  }

  /// `choose` with each engine's prints (`now`) and Chromium's set normalized worked out already (off the main thread).
  /// `opensIn` is asked only when it decides (both changed, or WebKit unread and Chromium changed): a few hundred sites'
  /// lookups take tens of milliseconds on the main thread.
  nonisolated static func choose(chromium: LiveFields?, webKit: LiveFields?, webKitRead: Bool, mark: LiveCookieJars?, seeded: Bool,
                                 base: LiveFields?, opensIn: () -> PageEngine, now: [PageEngine: [String]], chromiumNormalized: LiveFields?)
    -> (set: LiveFields?, mark: LiveCookieJars)? {
    let sets: [PageEngine: LiveFields] = [.chromium: chromium, .webkit: webKit].compactMapValues { $0 }
    func changed(_ engine: PageEngine) -> Bool {
      guard let current = now[engine] else { return false }
      if let mark, let kept = mark.cookies[engine.rawValue] {
        return engine == mark.lead ? current != kept : !Set(current).isSubset(of: kept)
      }
      let set = sets[engine]
      switch engine {
      case .chromium: return chromiumNormalized != normalized(base ?? emptySet)
      case .webkit: return set != nil && (seeded || base == nil)
      }
    }
    let moved = PageEngine.allCases.filter(changed)
    if !webKitRead, moved.contains(.chromium), opensIn() == .webkit { return nil }
    let lead = moved.count == 1 ? moved[0] : moved.count > 1 ? opensIn() : mark?.lead ?? .chromium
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
  /// Written a wave of whole sites at a time under the profile's cookie turn (`turns`): each wave reads the stores first,
  /// and reads them back before the turn is given up, so another job never finds a site half written, and a page's
  /// change to a site after its wave is this Mac's change, not what the store kept of the set. A wave ends after
  /// `writeWave` sites or once `waveTime` passed. `willWrite` hears each set before its writes (live sync leaves those
  /// sites out of its checks until they're applied). Each store written must then confirm it's on disk within
  /// `flushWait` before its sets count as applied: the sets of a wave written into a store that doesn't are
  /// `unconfirmed` (and `failed`, written again later), so a kill that loses them doesn't read the old sets back as this
  /// Mac's change. A store with no flush to call counts as confirmed (`CookieFlushResult.noFlush`). A set not written
  /// (stopped, or the turn's lease ran out) is `failed` too, and `unconfirmed` once its write began: the store may hold
  /// some or all of it.
  @discardableResult
  public func apply(_ plan: LiveApplyPlan, profiles: [BrowserProfile], ownSets: Set<LiveRecordKey> = [],
                    willWrite: ([LiveRecordKey]) -> Void = { _ in }, while proceed: () -> Bool = { true }) async
    -> (failed: Set<LiveRecordKey>, stored: [LiveRecordKey: LiveFields], jars: [String: LiveCookieJars], unconfirmed: Set<LiveRecordKey>) {
    let printKey = marks?.key ?? ownKey
    let jars = marks?.marks ?? [:]
    let byKey = Dictionary(profiles.map { (Self.profileKey($0), $0) }, uniquingKeysWith: { a, _ in a })
    var sites: [String: [String: [CookieRecord]]] = [:]
    var failed = Set<LiveRecordKey>()
    var stored: [LiveRecordKey: LiveFields] = [:]
    var marks: [String: LiveCookieJars] = [:]
    // The sets done with: read back after their writes, or this Mac's own coming back (not written).
    var done = Set<LiveRecordKey>()
    // The sets whose writes began (`willWrite`).
    var begun = Set<LiveRecordKey>()
    // Each profile's waves written: the stores each wrote into, and its sets.
    var written: [ProfileKind: [(engines: Set<PageEngine>, keys: Set<LiveRecordKey>)]] = [:]
    let engines = engines
    for (key, fields) in plan.upserts {
      guard let slash = key.id.firstIndex(of: "/"), let set = fields[Self.field]?.array else { continue }
      let profileKey = String(key.id[..<slash])
      // A profile this Mac doesn't have (yet): the set waits, and nothing is read back for it meanwhile.
      guard byKey[profileKey] != nil else { failed.insert(key); continue }
      sites[profileKey, default: [:]][String(key.id[key.id.index(after: slash)...])] = set.compactMap(Self.cookie)
    }
    profiles: for (profileKey, bySite) in sites.sorted(by: { $0.key < $1.key }) {
      guard let profile = byKey[profileKey] else { continue }
      let kind = profile.engineProfile
      var left: [String] = []
      for site in bySite.keys.sorted() {
        if ownSets.contains(Self.key(profileKey: profileKey, site: site)) {
          done.insert(Self.key(profileKey: profileKey, site: site))
        } else {
          left.append(site)
        }
      }
      while !left.isEmpty {
        guard proceed() else { break profiles }
        let turn = await turns.take(kind)
        defer { turn.give() }
        guard proceed(), turn.isHeld else { break profiles }
        // Each open store's cookies by site as the wave starts, sorted out off the main thread (`bySite`).
        var local: [PageEngine: [String: [CookieRecord]]] = [:]
        for engine in engines {
          guard let cookies = await stores[engine]!.cookiesIfOpen(profile: kind) else {
            // Chromium's store is always open: no answer is a failed read, and nothing is written on a guess.
            if engine == .chromium { break profiles }
            continue
          }
          local[engine] = await Task.detached(priority: .userInitiated) { Self.bySite(cookies) }.value
        }
        func holds(_ engine: PageEngine, _ site: String) -> Bool {
          guard let sites = local[engine] else {
            // Not open in this run: its mark says whether it has the site's cookies.
            return jars[Self.key(profileKey: profileKey, site: site).string]?.cookies[engine.rawValue]?.isEmpty == false
          }
          return sites[site] != nil
        }
        let started = now()
        var wave: [String] = []
        var into: [String: [PageEngine]] = [:]
        var wroteTo = Set<PageEngine>()
        while let site = left.first, wave.count < Self.writeWave, wave.isEmpty || now() - started < Self.waveTime {
          guard proceed(), turn.isHeld else { break profiles }
          left.removeFirst()
          let targets = Self.targets(opensIn: opensIn(profile, site), holding: Set(engines.filter { holds($0, site) }), available: engines)
          into[site] = targets
          wave.append(site)
          // A store a set goes into that isn't open yet opens now, as a page of its engine would.
          for engine in targets where local[engine] == nil {
            let cookies = await stores[engine]!.allCookies(profile: kind)
            local[engine] = await Task.detached(priority: .userInitiated) { Self.bySite(cookies) }.value
          }
          willWrite([Self.key(profileKey: profileKey, site: site)])
          begun.insert(Self.key(profileKey: profileKey, site: site))
          let set = bySite[site] ?? []
          let kept = Set(set.map(\.key))
          for engine in targets {
            var siteWrites: [CookieRecord] = []
            for c in local[engine]?[site] ?? [] where !kept.contains(c.key) {
              var gone = c
              gone.value = ""
              gone.expiresDate = Date(timeIntervalSince1970: 1)
              siteWrites.append(gone)
            }
            siteWrites += engine == .webkit ? WebKitCookieRules.prepare(set).cookies : ChromiumCookieRules.prepare(set).cookies
            guard !siteWrites.isEmpty else { continue }
            _ = await stores[engine]!.importCookies(siteWrites, profile: kind)
            wroteTo.insert(engine)
          }
        }
        guard proceed(), turn.isHeld else { break profiles }
        // Read back each engine written, and each a site opens in (what it has is this Mac's set of the site).
        let leads = Set(wave.compactMap { into[$0]?.first })
        var read: [PageEngine: [LiveRecordKey: LiveFields]] = [:]
        for engine in engines where wroteTo.contains(engine) || leads.contains(engine) {
          // A failed read back (Chromium's) leaves the wave's sets unread back: written again later.
          guard let cookies = engine == .chromium ? await stores[engine]!.cookiesIfOpen(profile: kind)
            : await stores[engine]!.allCookies(profile: kind) else { break profiles }
          read[engine] = await Task.detached(priority: .userInitiated) { Self.records(cookies, profileKey: profileKey) }.value
        }
        guard proceed(), turn.isHeld else { break profiles }
        // What each site's set and mark now are, worked out off the main thread (`readBack`).
        let waveSites = Set(wave)
        let (sets, siteMarks) = await Task.detached(priority: .userInitiated) { [engines, into, read, local, jars, upserts = plan.upserts] in
          Self.readBack(sites: waveSites, profileKey: profileKey, into: into, read: read, local: local, engines: engines, jars: jars,
                        upserts: upserts, printKey: printKey)
        }.value
        stored.merge(sets) { _, new in new }
        marks.merge(siteMarks) { _, new in new }
        let keys = wave.map { Self.key(profileKey: profileKey, site: $0) }
        done.formUnion(keys)
        if !wroteTo.isEmpty { written[kind, default: []].append((wroteTo, Set(keys))) }
      }
    }
    // Each store written is on disk before its sets count as applied, all at once (outside the turns). A wave's sets
    // wait only for the stores it wrote into.
    var unconfirmed = Set<LiveRecordKey>()
    let flushes = written.map { kind, waves in
      (waves, Task { @MainActor in await self.notOnDisk(kind, engines: waves.reduce(into: []) { $0.formUnion($1.engines) }) })
    }
    for (waves, flush) in flushes {
      let notOnDisk = await flush.value
      for wave in waves where !wave.engines.isDisjoint(with: notOnDisk) {
        unconfirmed.formUnion(wave.keys)
        for key in wave.keys {
          stored[key] = nil
          marks[key.string] = nil
        }
      }
    }
    // A wave cut short (stopped, or the turn's lease ran out) wrote its sets in part or whole, unread back.
    unconfirmed.formUnion(begun.subtracting(done))
    failed.formUnion(unconfirmed)
    failed.formUnion(Set(plan.upserts.keys).subtracting(done))
    return (failed, stored, marks, unconfirmed)
  }

  /// Flushes `engines`' stores of `profile` at once: the ones that didn't confirm their changes are on disk within
  /// `flushWait`. A store with no flush to call (`CookieFlushResult.noFlush`) never can, so it counts as confirmed, with
  /// no protection against a kill, as before there was a flush.
  public func notOnDisk(_ profile: ProfileKind, engines: Set<PageEngine>) async -> Set<PageEngine> {
    final class Answers { var confirmed = Set<PageEngine>() }
    let answers = Answers()
    let flushing = engines.compactMap { engine in stores[engine].map { (engine, $0) } }
    _ = await CookieTurns.run(within: flushWait, sleep: sleep) {
      let all = flushing.map { engine, store in
        Task { @MainActor in if await store.flushCookies(profile: profile) != .failed { answers.confirmed.insert(engine) } }
      }
      for flush in all { await flush.value }
    }
    return Set(flushing.map(\.0)).subtracting(answers.confirmed)
  }

  /// How many sites a wave of `apply` writes at most, and how long it goes on adding sites (the turn it holds keeps a
  /// page's load waiting).
  nonisolated static let writeWave = 50
  nonisolated static let waveTime = Duration.milliseconds(200)

  /// A profile's cookies by site (none partitioned), as `apply` writes and checks them.
  nonisolated static func bySite(_ cookies: [CookieRecord]) -> [String: [CookieRecord]] {
    var out: [String: [CookieRecord]] = [:]
    for c in cookies where c.partitionKey == nil {
      guard let site = WebsiteDataCatalog.site(ofCookieDomain: c.domain) else { continue }
      out[site, default: []].append(c)
    }
    return out
  }

  /// After `apply` wrote another Mac's sets: each site's set as the engine it opens in now holds it, where that isn't
  /// the set sent (`stored`), and the marks of the sites WebKit's store has (or had), following what each engine holds.
  nonisolated static func readBack(sites: Set<String>, profileKey: String, into: [String: [PageEngine]],
                                   read: [PageEngine: [LiveRecordKey: LiveFields]], local: [PageEngine: [String: [CookieRecord]]],
                                   engines: [PageEngine], jars: [String: LiveCookieJars], upserts: [LiveRecordKey: LiveFields],
                                   printKey: SymmetricKey) -> (stored: [LiveRecordKey: LiveFields], marks: [String: LiveCookieJars]) {
    var stored: [LiveRecordKey: LiveFields] = [:]
    var marks: [String: LiveCookieJars] = [:]
    for site in sites {
      let key = Self.key(profileKey: profileKey, site: site)
      guard let targets = into[site], let lead = targets.first, let have = read[lead] else { continue }
      let sent = upserts[key].flatMap { Self.normalized($0) }
      let set = have[key] ?? Self.emptySet
      if sent != set { stored[key] = set }
      // A site WebKit's store has (or had): its mark follows what each engine now holds.
      guard engines.contains(.webkit), targets.contains(.webkit) || jars[key.string] != nil else { continue }
      var mark = jars[key.string] ?? LiveCookieJars(lead: lead)
      mark.lead = lead
      for engine in targets { mark.cookies[engine.rawValue] = Self.prints(read[engine]?[key], key: printKey) }
      for engine in engines where mark.cookies[engine.rawValue] == nil {
        guard let cookies = local[engine]?[site] else {
          if local[engine] != nil { mark.cookies[engine.rawValue] = [] }
          continue
        }
        mark.cookies[engine.rawValue] = Self.prints(Self.records(cookies, profileKey: profileKey)[key], key: printKey)
      }
      marks[key.string] = mark
    }
    return (stored, marks)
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
    guard pageEngine == .webkit else { return [] }
    _ = routing?.webKitEngine()
    return await engine.allCookies(profile: profile, in: pageEngine) ?? []
  }
  public func cookiesIfOpen(profile: ProfileKind) async -> [CookieRecord]? { await engine.allCookies(profile: profile, in: pageEngine) }
  public func importCookies(_ cookies: [CookieRecord], profile: ProfileKind) async -> Int {
    await engine.importCookies(cookies, profile: profile, in: pageEngine)
  }
  public func flushCookies(profile: ProfileKind) async -> CookieFlushResult { await engine.flushCookiesConfirmed(profile: profile, in: pageEngine) }
}
