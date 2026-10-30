import Foundation

/// One tile of the applet picker: a catalog app, one of the user's most-visited sites, or a typed address.
public struct AppletChoice: Identifiable, Hashable, Sendable {
  public enum Kind: Hashable, Sendable { case app, site, address }
  public var id: String
  public var name: String
  public var url: URL
  public var kind: Kind
  public var isPinned: Bool
  public var faviconURL: URL?

  public init(id: String, name: String, url: URL, kind: Kind, isPinned: Bool, faviconURL: URL? = nil) {
    self.id = id; self.name = name; self.url = url; self.kind = kind; self.isPinned = isPinned; self.faviconURL = faviconURL
  }
}

public struct AppletPickerSection: Identifiable, Hashable, Sendable {
  public enum Kind: Hashable, Sendable { case mostVisited, category(AppletCatalog.Category), address, results }
  public var kind: Kind
  public var title: String
  public var choices: [AppletChoice]
  public var id: String { title }
}

/// What the applet picker lists (picks, 2026-09-30): the user's most-visited sites first, then the built-in
/// catalog by category; typing filters the catalog and the user's sites, and a typed address can be pinned as it is.
public enum AppletPicker {
  /// One row of tiles.
  public static let mostVisitedLimit = 6
  /// The picker's height (header + scrolling grid), for centring it.
  public static let modalHeight: CGFloat = 620

  /// How many of the user's sites typing searches (the picker computes them once, when it opens).
  public static let searchedSitesLimit = 30

  /// The picker's sections for `query` (empty → most visited + every category).
  public static func sections(query: String, history: [HistoryEntry], pinnedURLs: [URL], now: Date = Date()) -> [AppletPickerSection] {
    sections(query: query, visited: mostVisited(history: history, pinnedURLs: pinnedURLs, limit: searchedSitesLimit, now: now), pinnedURLs: pinnedURLs)
  }

  /// The picker's sections for `query`, from the user's sites already ranked (`mostVisited(limit: searchedSitesLimit)`).
  public static func sections(query: String, visited: [AppletChoice], pinnedURLs: [URL]) -> [AppletPickerSection] {
    // Ranking is cached by the view, but pinning can change while the picker is alive.
    let visited = visited.map { original in
      var choice = original
      choice.isPinned = pinnedURLs.contains { page($0, isFor: choice) }
      return choice
    }
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else {
      var sections: [AppletPickerSection] = []
      let top = Array(visited.prefix(mostVisitedLimit))
      if !top.isEmpty { sections.append(AppletPickerSection(kind: .mostVisited, title: "Your most visited", choices: top)) }
      for category in AppletCatalog.Category.allCases {
        let apps = AppletCatalog.all.filter { $0.category == category }.map { choice(for: $0, pinnedURLs: pinnedURLs) }
        sections.append(AppletPickerSection(kind: .category(category), title: category.title, choices: apps))
      }
      return sections
    }
    var sections: [AppletPickerSection] = []
    if let url = addressURL(for: text) {
      let address = AppletChoice(id: "address:\(url.absoluteString)", name: displayAddress(url), url: url, kind: .address,
                                 isPinned: pinnedURLs.contains { sameAddress($0, url) })
      sections.append(AppletPickerSection(kind: .address, title: "Web address", choices: [address]))
    }
    let lower = text.lowercased()
    // A typed address also offers the app it belongs to (linear.app/northwind → Linear).
    let addressApp = addressURL(for: text).flatMap(AppletCatalog.app(for:))?.id
    let apps = AppletCatalog.all.compactMap { app -> (Int, AppletChoice)? in
      let rank = app.id == addressApp ? 0 : matchRank(name: app.name, hosts: app.hosts, keywords: app.keywords, query: lower)
      return rank.map { ($0, choice(for: app, pinnedURLs: pinnedURLs)) }
    }
    let sites = visited.filter { $0.kind == .site }.compactMap { site -> (Int, AppletChoice)? in
      matchRank(name: site.name, hosts: [AppletCatalog.normalizedHost(site.url.host()) ?? ""], keywords: [], query: lower).map { ($0, site) }
    }
    // Stable: catalog order within a rank, the user's sites after the apps of the same rank.
    let ranked = (apps + sites).enumerated().sorted { a, b in a.element.0 != b.element.0 ? a.element.0 < b.element.0 : a.offset < b.offset }
    let results = ranked.map(\.element.1)
    if !results.isEmpty { sections.append(AppletPickerSection(kind: .results, title: "Apps", choices: results)) }
    return sections
  }

  /// The user's most-visited sites, ranked like the command bar's inline completion (time-decayed visit score, sub-pages
  /// at 10 %); search result pages don't count. A site that is a catalog app shows as that app.
  public static func mostVisited(history: [HistoryEntry], pinnedURLs: [URL], limit: Int = mostVisitedLimit, now: Date = Date()) -> [AppletChoice] {
    let web = history.filter { entry in
      ["http", "https"].contains(entry.url.scheme?.lowercased() ?? "") && SearchTerms.extract(from: entry.url) == nil
        && !(entry.url.host()?.isIPAddress ?? true) && entry.url.host()?.lowercased() != "localhost"
    }
    let hosts = LazySearchRanking.rankDomains(history: LazySearchRanking.domainInputs(from: web), defaults: [], now: now)
    // The best entry and the root entry of each host, in one pass (history is ~20k items on a real profile).
    var firstByHost: [String: HistoryEntry] = [:]
    var rootByHost: [String: HistoryEntry] = [:]
    var faviconByHost: [String: URL] = [:]
    for entry in web {
      guard let host = AppletCatalog.normalizedHost(entry.url.host()) else { continue }
      if faviconByHost[host] == nil, let favicon = entry.faviconURL { faviconByHost[host] = favicon }
      if firstByHost[host] == nil { firstByHost[host] = entry }
      if rootByHost[host] == nil, entry.url.path.isEmpty || entry.url.path == "/" { rootByHost[host] = entry }
    }
    var seen: Set<String> = []
    var result: [AppletChoice] = []
    for host in hosts {
      guard result.count < limit else { break }
      let normalized = AppletCatalog.normalizedHost(host) ?? host
      if let app = AppletCatalog.app(forHost: normalized) {
        guard seen.insert("app:\(app.id)").inserted else { continue }
        result.append(choice(for: app, pinnedURLs: pinnedURLs))
      } else {
        guard seen.insert("site:\(normalized)").inserted else { continue }
        let root = rootByHost[normalized]
        let scheme = (root ?? firstByHost[normalized])?.url.scheme ?? "https"
        guard let url = URL(string: "\(scheme)://\(host)/") else { continue }
        let title = root.map { $0.overriddenTitle ?? $0.lastVisitTitle }.flatMap { $0.isEmpty ? nil : $0 } ?? normalized
        result.append(AppletChoice(id: "site:\(normalized)", name: title, url: url, kind: .site,
                                   isPinned: pinnedURLs.contains { AppletCatalog.normalizedHost($0.host()) == normalized },
                                   faviconURL: faviconByHost[normalized]))
      }
    }
    return result
  }

  /// The URL a typed address opens (nil when the text isn't a web address): https unless it says otherwise, http for
  /// localhost and IP addresses.
  public static func addressURL(for text: String) -> URL? {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !text.contains(" "), URL.isWebsite(text) else { return nil }
    if let scheme = URL(string: text)?.scheme?.lowercased(), ["http", "https"].contains(scheme) {
      return URL(string: text).flatMap { $0.host() == nil ? nil : $0 }
    }
    let host = text.split(separator: "/").first.map(String.init) ?? text
    let bareHost = host.split(separator: ":").first.map(String.init) ?? host
    let scheme = bareHost == "localhost" || bareHost.isIPAddress ? "http" : "https"
    return URL(string: "\(scheme)://\(text)").flatMap { $0.host() == nil ? nil : $0 }
  }

  /// Whether a page at `url` is `choice` (the picker then pins that page instead of a new one): the same catalog app, the
  /// same site, or the same address.
  public static func page(_ url: URL?, isFor choice: AppletChoice) -> Bool {
    guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
    switch choice.kind {
    case .app: return AppletCatalog.app(for: url).map { "app:\($0.id)" } == choice.id
    case .site: return AppletCatalog.normalizedHost(url.host()) == AppletCatalog.normalizedHost(choice.url.host())
    case .address: return sameAddress(url, choice.url)
    }
  }

  static func choice(for app: AppletCatalog.App, pinnedURLs: [URL]) -> AppletChoice {
    AppletChoice(id: "app:\(app.id)", name: app.name, url: app.url, kind: .app,
                 isPinned: pinnedURLs.contains { AppletCatalog.app(for: $0)?.id == app.id })
  }

  /// "linear.app/northwind" for https://linear.app/northwind (scheme and a lone trailing slash dropped).
  static func displayAddress(_ url: URL) -> String {
    var s = url.absoluteString
    for prefix in ["https://", "http://"] where s.hasPrefix(prefix) { s.removeFirst(prefix.count) }
    if s.hasSuffix("/") && s.filter({ $0 == "/" }).count == 1 { s.removeLast() }
    return s
  }

  static func sameAddress(_ a: URL, _ b: URL) -> Bool {
    func key(_ url: URL) -> String {
      var path = url.path
      if path.hasSuffix("/") { path.removeLast() }
      return "\(AppletCatalog.normalizedHost(url.host()) ?? "")\(path)?\(url.query ?? "")"
    }
    return key(a) == key(b)
  }

  /// Lower is better: the name starts with the query, a word of it does, it contains it, a host does, a keyword does.
  static func matchRank(name: String, hosts: [String], keywords: [String], query: String) -> Int? {
    let name = name.lowercased()
    if name.hasPrefix(query) { return 0 }
    if name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(query) }) { return 1 }
    if name.contains(query) { return 2 }
    if hosts.contains(where: { $0.contains(query) }) { return 3 }
    if keywords.contains(where: { $0.hasPrefix(query) || $0.contains(" \(query)") }) { return 4 }
    return nil
  }
}

extension AppletCatalog {
  /// Apps sharing a host (Google Docs / Sheets / Slides) are told apart by their path.
  private static let sharedHosts: Set<String> = {
    var counts: [String: Int] = [:]
    for app in all { for host in Set(app.hosts) { counts[host, default: 0] += 1 } }
    return Set(counts.filter { $0.value > 1 }.keys)
  }()

  /// The catalog app a page belongs to: by host, and on a host several apps share, by path.
  public static func app(for url: URL?) -> App? {
    guard let url, let host = normalizedHost(url.host()) else { return nil }
    guard sharedHosts.contains(host) else { return app(forHost: host) }
    let candidates = all.filter { $0.hosts.contains(host) }
    return candidates.first { $0.url.path.count > 1 && url.path.hasPrefix($0.url.path) } ?? candidates.first
  }

  static func app(forHost host: String) -> App? {
    if let app = appByHost[host] { return app }
    // Slack workspaces use <team>.slack.com as well as app.slack.com.
    if host.hasSuffix(".slack.com") { return appByHost["slack.com"] }
    return nil
  }
}
