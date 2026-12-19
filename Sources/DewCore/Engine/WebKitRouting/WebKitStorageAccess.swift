import Foundation

/// What a WebKit page answers when a frame asks for its cookies (`requestStorageAccess()`, WebKit routing), and what the
/// person's answers keep, as Chromium keeps a Chromium page's in Dew:
/// - WebKit asks Dew only after a click in the frame, for a site the person used directly (its own rule, Safari's too);
///   it refuses everything else itself.
/// - The page's site has "Third-party cookies: Allowed": yes, without asking (`allowsSite`, the site's row). Each such
///   yes is noted (`rowAnswers`), since WebKit keeps it and answers the frame itself from then on: the row set back to
///   Blocked takes them back (`rowBlocked`).
/// - A kept grant for the frame's site on the page's site: yes. "Always allow" keeps one for 30 days, as Chromium's
///   prompt grant (`grantLifetime`); the site's settings list it with Remove, beside Chromium's. One that runs out is
///   taken back from WebKit too (`expired`, `sweep`).
/// - "Not now" keeps nothing, but a third one for the same frame's site refuses its next asks for 7 days without asking,
///   as Chromium's dismissal block (`dismissalsBeforeBlock`, `blockLifetime`). A question nobody saw counts nothing.
/// Persistent profiles' answers are saved (`save`); a private profile's stay in memory and go with it, and it inherits
/// its workspace's blocks but not its grants, as Chrome's incognito does.
@MainActor
public final class WebKitStorageAccess {
  public static let grantLifetime: TimeInterval = 30 * 86_400
  public static let dismissalsBeforeBlock = 3
  public static let blockLifetime: TimeInterval = 7 * 86_400

  public enum Answer: Equatable, Sendable { case allow, refuse, ask }

  struct Grant: Codable, Equatable {
    var site: String
    var topSite: String
    var expires: Date
  }

  struct Pair: Codable, Equatable {
    var site: String
    var topSite: String
  }

  /// A frame's site whose yes WebKit keeps in a profile's store and must forget.
  public struct Forget: Equatable, Sendable {
    public let profile: ProfileKind
    public let site: String
  }

  struct Record: Codable, Equatable {
    var grants: [Grant] = []
    /// The yeses the page's site's row gave (frame's site on page's site), until the row goes back to Blocked.
    var rowAnswers: [Pair] = []
    /// Not now's in a row, per frame's site.
    var dismissals: [String: Int] = [:]
    var blockedUntil: [String: Date] = [:]
    /// A private profile's own "Third-party cookies: Allowed" sites (Chromium has no context for a WebKit page's private
    /// profile); never saved.
    var allowedSites: Set<String> = []
  }

  private var records: [ProfileKind: Record] = [:]
  private let save: ([String: Data]) -> Void
  private let now: () -> Date
  /// A grant ran out: WebKit's own yes for the frame's site goes too, else it keeps answering it.
  private let expired: (Forget) -> Void

  /// `saved`: the persistent profiles' records, by `key(of:)`, as `save` last wrote them.
  public init(saved: [String: Data] = [:], save: @escaping ([String: Data]) -> Void = { _ in }, now: @escaping () -> Date = Date.init,
              expired: @escaping (Forget) -> Void = { _ in }) {
    self.save = save
    self.now = now
    self.expired = expired
    for (key, data) in saved {
      guard let profile = Self.profile(forKey: key), let record = try? JSONDecoder().decode(Record.self, from: data) else { continue }
      records[profile] = record
    }
  }

  /// A site as WebKit names a frame's and a page's ("google.com", "127.0.0.1"): its registrable domain, lowercased.
  public static func site(_ domain: String) -> String {
    var host = domain.lowercased()
    while host.hasSuffix(".") { host.removeLast() }
    return SiteMatching.registrableSite(of: host)
  }

  /// A page's site, as WebKit names it: nil for a page without a host (about:blank, data:).
  public static func site(of url: URL?) -> String? {
    guard let host = url?.host(percentEncoded: false), !host.isEmpty else { return nil }
    return site(host)
  }

  /// What applies now to `site`'s frames on `topSite`'s pages (`allowsSite`: the page's site has "Third-party cookies:
  /// Allowed"). A yes from the row is noted, to take back when the row goes back to Blocked.
  public func answer(site rawSite: String, topSite rawTop: String, profile: ProfileKind, allowsSite: Bool) -> Answer {
    let site = Self.site(rawSite), top = Self.site(rawTop)
    if allowsSite || records[profile]?.allowedSites.contains(top) == true {
      let pair = Pair(site: site, topSite: top)
      var record = records[profile] ?? Record()
      if !record.rowAnswers.contains(pair) {
        record.rowAnswers.append(pair)
        records[profile] = record
        persist(profile)
      }
      return .allow
    }
    prune(profile)
    if records[profile]?.grants.contains(where: { $0.site == site && $0.topSite == top }) == true { return .allow }
    if isBlocked(site, profile: profile) { return .refuse }
    if let parent = Self.parent(of: profile), isBlocked(site, profile: parent) { return .refuse }
    return .ask
  }

  /// The person's answer to Dew's question: Always allow keeps a grant; Not now counts toward a block.
  public func answered(site rawSite: String, topSite rawTop: String, profile: ProfileKind, allowed: Bool) {
    let site = Self.site(rawSite), top = Self.site(rawTop)
    var record = records[profile] ?? Record()
    if allowed {
      record.grants.removeAll { $0.site == site && $0.topSite == top }
      record.grants.append(Grant(site: site, topSite: top, expires: now().addingTimeInterval(Self.grantLifetime)))
      record.dismissals[site] = nil
    } else {
      let count = (record.dismissals[site] ?? 0) + 1
      if count >= Self.dismissalsBeforeBlock {
        record.blockedUntil[site] = now().addingTimeInterval(Self.blockLifetime)
        record.dismissals[site] = nil
      } else {
        record.dismissals[site] = count
      }
    }
    records[profile] = record
    persist(profile)
  }

  /// The frames' sites with a kept grant on `topSite`'s pages, until when.
  public func grants(onTopSite rawTop: String, profile: ProfileKind) -> [StorageAccessGrant] {
    let top = Self.site(rawTop)
    prune(profile)
    return (records[profile]?.grants ?? []).filter { $0.topSite == top }.map { StorageAccessGrant(site: $0.site, expires: $0.expires) }
  }

  /// Takes a grant back (the site's settings' Remove): its frames are asked again. True when there was one.
  @discardableResult
  public func revoke(site rawSite: String, onTopSite rawTop: String, profile: ProfileKind) -> Bool {
    let site = Self.site(Self.host(rawSite)), top = Self.site(rawTop)
    guard var record = records[profile], record.grants.contains(where: { $0.site == site && $0.topSite == top }) else { return false }
    record.grants.removeAll { $0.site == site && $0.topSite == top }
    records[profile] = record
    persist(profile)
    return true
  }

  /// `topSite`'s row went back to Blocked in `profiles` (a profile, and its private pages that followed its row): the
  /// yeses it gave there are taken back. The frames' sites to forget in WebKit, but not one with a kept grant on that site,
  /// whose yes is still the person's.
  public func rowBlocked(topSite rawTop: String, profiles: [ProfileKind]) -> [Forget] {
    let top = Self.site(rawTop)
    var forget: [Forget] = []
    for profile in profiles {
      guard var record = records[profile], record.rowAnswers.contains(where: { $0.topSite == top }) else { continue }
      prune(profile)
      record = records[profile] ?? record
      let granted = Set(record.grants.filter { $0.topSite == top }.map(\.site))
      for pair in record.rowAnswers where pair.topSite == top && !granted.contains(pair.site) {
        forget.append(Forget(profile: profile, site: pair.site))
      }
      record.rowAnswers.removeAll { $0.topSite == top }
      records[profile] = record
      persist(profile)
    }
    return forget
  }

  /// The private profiles opened from `profile` (its workspace's private pages) that kept anything here.
  public func privateProfiles(of profile: ProfileKind) -> [ProfileKind] {
    records.keys.filter { Self.parent(of: $0) == profile }
  }

  /// Grants that ran out since the last look go now (`expired` for each), as WebKit never asks about them again.
  public func sweep() {
    for profile in Array(records.keys) { prune(profile) }
  }

  /// A private profile's "Third-party cookies" on one site (a persistent profile's are Chromium's).
  public func setSiteAllowed(_ allowed: Bool, topSite rawTop: String, profile: ProfileKind) {
    guard profile.isIncognito else { return }
    let top = Self.site(rawTop)
    var record = records[profile] ?? Record()
    if allowed { record.allowedSites.insert(top) } else { record.allowedSites.remove(top) }
    records[profile] = record
  }

  public func isSiteAllowed(topSite rawTop: String, profile: ProfileKind) -> Bool {
    records[profile]?.allowedSites.contains(Self.site(rawTop)) == true
  }

  /// A deleted profile, or a private one whose pages are gone: what it kept goes with it.
  public func forget(_ profile: ProfileKind) {
    guard records.removeValue(forKey: profile) != nil else { return }
    persist(profile)
  }

  // MARK: Keeping

  private func isBlocked(_ site: String, profile: ProfileKind) -> Bool {
    guard let until = records[profile]?.blockedUntil[site] else { return false }
    return until > now()
  }

  private func prune(_ profile: ProfileKind) {
    guard var record = records[profile] else { return }
    let t = now()
    let before = record
    let ended = record.grants.filter { $0.expires <= t }
    record.grants.removeAll { $0.expires <= t }
    record.blockedUntil = record.blockedUntil.filter { $0.value > t }
    guard record != before else { return }
    records[profile] = record
    persist(profile)
    for site in Set(ended.map(\.site)) { expired(Forget(profile: profile, site: site)) }
  }

  private func persist(_ profile: ProfileKind) {
    guard !profile.isIncognito else { return }
    var out: [String: Data] = [:]
    for (kind, record) in records where !kind.isIncognito {
      var kept = record
      kept.allowedSites = []
      guard kept != Record(), let key = Self.key(of: kind), let data = try? JSONEncoder().encode(kept) else { continue }
      out[key] = data
    }
    save(out)
  }

  static func key(of profile: ProfileKind) -> String? {
    switch profile {
    case .shared: "shared"
    case .isolated(let id): "isolated:" + id
    case .incognito: nil
    }
  }

  static func profile(forKey key: String) -> ProfileKind? {
    if key == "shared" { return .shared }
    if key.hasPrefix("isolated:") { return .isolated(id: String(key.dropFirst("isolated:".count))) }
    return nil
  }

  /// The profile whose blocks (and, on Chromium pages, whose "Third-party cookies: Allowed" rows) a private page follows.
  public static func parent(of profile: ProfileKind) -> ProfileKind? {
    guard case .incognito(_, let parent) = profile else { return nil }
    return parent.map { .isolated(id: $0) } ?? .shared
  }

  /// A site as Dew names it ("https://accounts.google.com" or "google.com") as WebKit does: "google.com".
  public static func site(named site: String) -> String { Self.site(host(site)) }

  static func host(_ site: String) -> String {
    URL(string: site)?.host(percentEncoded: false) ?? site
  }
}
