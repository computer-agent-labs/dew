import Darwin
import Foundation

/// Pure ranking algorithms of the command bar.
public enum LazySearchRanking {
  /// The 145 built-in popular domains, scored `4 − 0.001·rank`.
  public static let defaultDomains: [String] = [
    "google.com", "docs.google.com", "youtube.com", "maps.google.com", "mail.google.com", "facebook.com", "amazon.com", "gmail.com",
    "chat.openai.com", "drive.google.com", "notion.so", "linkedin.com", "reddit.com", "web.whatsapp.com", "calendar.google.com",
    "canva.com", "instagram.com", "twitter.com", "duckduckgo.com", "outlook.office.com", "classroom.google.com", "netflix.com",
    "app.slack.com", "accounts.google.com", "airtable.com", "discord.com", "gitlab.com", "meet.google.com",
    "figma.com", "admin.shopify.com", "stackoverflow.com", "bing.com", "en.wikipedia.org", "messenger.com",
    "app.hubspot.com", "us-east-1.console.aws.amazon.com", "aws.amazon.com", "tiktok.com", "etsy.com", "webflow.com", "overleaf.com",
    "business.facebook.com", "nytimes.com", "one.zoho.com", "twitch.tv", "medium.com", "console.cloud.google.com", "bitbucket.org",
    "web.telegram.org", "vinted.nl", "ecosia.org", "teams.microsoft.com", "studio.youtube.com", "quizlet.com", "coursera.org",
    "translate.google.com", "arxiv.org", "dev.azure.com",
    "yahoo.com", "wikipedia.org", "ebay.com", "live.com", "office.com", "msn.com", "microsoft.com", "apple.com", "paypal.com",
    "whatsapp.com", "pinterest.com", "ikea.com", "adobe.com", "mail.ru", "imdb.com", "craigslist.org", "walmart.com", "target.com",
    "bbc.co.uk", "cnn.com", "dropbox.com", "spotify.com", "open.spotify.com", "sheets.google.com", "booking.com", "airbnb.com",
    "aliexpress.com", "yandex.ru", "vk.com", "samsung.com", "quora.com", "hulu.com", "tumblr.com", "flickr.com", "soundcloud.com",
    "vimeo.com", "dailymotion.com", "bbc.com", "forbes.com", "zoom.us", "indeed.com", "disneyplus.com", "espn.com",
    "steamcommunity.com", "chase.com", "wellsfargo.com", "bankofamerica.com", "cnbc.com", "weather.com", "news.yahoo.com", "cnet.com",
    "usatoday.com", "wsj.com", "buzzfeed.com", "guardian.co.uk", "nbcnews.com", "foxnews.com", "theverge.com", "techcrunch.com",
    "engadget.com", "gizmodo.com", "wired.com", "vice.com", "mashable.com", "zdnet.com", "autotrader.com", "cars.com", "carfax.com",
    "kbb.com", "edmunds.com", "apartments.com", "realtor.com", "zillow.com", "trulia.com", "redfin.com", "homes.com", "rent.com",
    "vrbo.com", "homeaway.com", "expedia.com", "tripadvisor.com", "travelocity.com", "orbitz.com", "priceline.com", "hotels.com",
    "kayak.com", "opodo.com",
  ]

  public struct HistoryDomainInput: Sendable {
    public let domain: String
    /// visitScore × path multiplier (1.0 for site roots, 0.1 for sub-paths).
    public let visitCountScore: Double
    public let lastVisitDate: Date
    public init(domain: String, visitCountScore: Double, lastVisitDate: Date) {
      self.domain = domain; self.visitCountScore = visitCountScore; self.lastVisitDate = lastVisitDate
    }
  }

  public struct SearchCandidate: Sendable {
    public let url: URL?
    public let title: String
    public let visitCountScore: Double
    /// On Shelves (`LazySearchScoring.pageScore` lifts it, as tags did).
    public var isSaved: Bool
    public let hasOverriddenTitle: Bool
    public let isInCurrentWorkspace: Bool
    public let isOpenTab: Bool
    /// Pre-tokenised lowercased title / host (built once per session for speed).
    public let titleTokens: SearchTokens
    public let hostTokens: SearchTokens
    /// Opaque payload for mapping results back (tab / history entry ids).
    public let key: String

    public init(url: URL?, title: String, visitCountScore: Double, isSaved: Bool = false, hasOverriddenTitle: Bool, isInCurrentWorkspace: Bool,
                isOpenTab: Bool, key: String = "", tokens: CandidateTokens? = nil) {
      self.url = url; self.title = title; self.visitCountScore = visitCountScore; self.isSaved = isSaved
      self.hasOverriddenTitle = hasOverriddenTitle; self.isInCurrentWorkspace = isInCurrentWorkspace; self.isOpenTab = isOpenTab
      let tokens = tokens ?? CandidateTokens(title: title, url: url)
      self.titleTokens = tokens.title
      self.hostTokens = tokens.host
      self.key = key
    }
  }

  /// Tokenised title + host of a page (the expensive part of a candidate; cached across presentations).
  public struct CandidateTokens: Sendable {
    public let title: SearchTokens
    public let host: SearchTokens
    public init(title: String, url: URL?) {
      self.title = SearchTokens(title.lowercased())
      self.host = SearchTokens(url?.host?.strip(prefix: "www.").lowercased() ?? "")
    }
  }

  public struct HistoryVisitInput: Sendable, Hashable {
    public let url: URL
    public let title: String
    public let visitDate: Date
    /// Lowercased UTF-8, prepared once (the history filter scans every visit per keystroke).
    public let lowercasedTitleUTF8: [UInt8]
    /// Opaque index back into the caller's visit list.
    public let payload: Int
    public init(url: URL, title: String, visitDate: Date, payload: Int = 0) {
      self.url = url; self.title = title; self.visitDate = visitDate; self.lowercasedTitleUTF8 = Array(title.lowercased().utf8); self.payload = payload
    }
  }

  /// Domains for inline autocomplete: history hosts scored `max(1, score × timeDecay)` (decay `10/days` after 10 days)
  /// summed with the defaults' baseline, sorted descending.
  public static func rankDomains(history: [HistoryDomainInput], defaults: [String], now: Date = Date()) -> [String] {
    func timeDecayedScore(_ input: HistoryDomainInput) -> Double {
      let days = now.timeIntervalSince(input.lastVisitDate) / 86400.0
      let decay = days <= 10 ? 1.0 : 10.0 / days
      return max(1, input.visitCountScore * decay)
    }
    var scores: [String: Double] = [:]
    var order: [String: Int] = [:]
    for input in history {
      scores[input.domain, default: 0] += timeDecayedScore(input)
      if order[input.domain] == nil { order[input.domain] = order.count }
    }
    for (index, domain) in defaults.enumerated() {
      scores[domain, default: 0] += 4.0 - Double(index) * 0.001
      if order[domain] == nil { order[domain] = order.count }
    }
    // Ties keep first-seen order.
    return scores.sorted { $0.value != $1.value ? $0.value > $1.value : order[$0.key]! < order[$1.key]! }.map(\.key)
  }

  /// Domain inputs from history entries (site roots count fully, sub-pages 10 %).
  public static func domainInputs(from entries: [HistoryEntry]) -> [HistoryDomainInput] {
    entries.compactMap { entry in
      guard let domain = entry.url.host?.strip(prefix: "www.") else { return nil }
      let isRoot = entry.url.lastPathComponent.isEmpty || entry.url.lastPathComponent == "/"
      return HistoryDomainInput(domain: domain, visitCountScore: entry.visitScore * (isRoot ? 1.0 : 0.1), lastVisitDate: entry.lastVisit ?? .distantPast)
    }
  }

  /// Top-hit ranking: open tabs first (saved, custom title, score, current workspace); ≥3 → done; then saved pages
  /// by score; ≥3 → done; then history in order, skipping titles already listed, until 3. Cancellation stops the
  /// history scan.
  public static func rankCandidates(tabs: [SearchCandidate], saved: [SearchCandidate], history: [SearchCandidate],
                                    searchTerms: [Substring], isCancelled: () -> Bool = { false }) -> [SearchCandidate] {
    func matches(_ candidate: SearchCandidate) -> Bool {
      guard !searchTerms.isEmpty else { return true }
      return candidate.titleTokens.matches(searchTerms) || candidate.hostTokens.matches(searchTerms)
    }
    func score(_ c: SearchCandidate) -> (Int, Int, Double, Int) {
      (c.isSaved ? 1 : 0, c.hasOverriddenTitle ? 1 : 0, c.visitCountScore, c.isInCurrentWorkspace ? 1 : 0)
    }
    func greater(_ a: (Int, Int, Double, Int), _ b: (Int, Int, Double, Int)) -> Bool { a > b }

    var tabResults = tabs.filter(matches)
    tabResults = stableSorted(tabResults) { greater(score($0), score($1)) }
    if tabResults.count >= 3 { return tabResults }

    var savedResults = saved.filter(matches)
    savedResults = stableSorted(savedResults) { $0.visitCountScore > $1.visitCountScore }
    var results = tabResults + savedResults
    if results.count >= 3 { return results }

    var titles = Set(results.map(\.title))
    for candidate in history {
      if isCancelled() { return results }
      guard matches(candidate), !titles.contains(candidate.title) else { continue }
      results.append(candidate)
      titles.insert(candidate.title)
      if results.count >= 3 { return results }
    }
    return results
  }

  /// History filter: visits (newest first) filtered by title, grouped by calendar day, deduplicated by URL per day;
  /// stops at `max` unique rows (`allFound: false`).
  public static func groupHistoryVisits(_ visits: [HistoryVisitInput], matching searchText: String, max: Int,
                                        calendar: Calendar = .current) -> (groups: [(Date, [HistoryVisitInput])], allFound: Bool) {
    let text = searchText.lowercased().trimmingCharacters(in: .whitespaces)
    let needle = Array(text.utf8)
    var count = 0
    var groups: [(Date, [HistoryVisitInput])] = []
    var urls = Set<URL>()
    var allFound = true
    for visit in visits {
      guard count < max else { allFound = false; break }
      if !needle.isEmpty, !Self.contains(visit.lowercasedTitleUTF8, needle) { continue }
      let day = calendar.startOfDay(for: visit.visitDate)
      if groups.last?.0 != day {
        groups.append((day, []))
        urls.removeAll()
      }
      if urls.insert(visit.url).inserted {
        groups[groups.count - 1].1.append(visit)
        count += 1
      }
    }
    return (groups, allFound)
  }

  /// Byte-wise substring search (`memmem`) on prepared lowercased UTF-8.
  static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
    guard !needle.isEmpty else { return true }
    guard haystack.count >= needle.count else { return false }
    return haystack.withUnsafeBytes { h in needle.withUnsafeBytes { n in memmem(h.baseAddress, h.count, n.baseAddress, n.count) != nil } }
  }

  /// Top-hit search terms: lowercased, `http(s)://` / `www.` stripped, split on ` ./:-`.
  public static func topHitTerms(_ text: String) -> [Substring] {
    text.lowercased().trimmingCharacters(in: .whitespaces)
      .strip(prefix: "http://").strip(prefix: "https://").strip(prefix: "www.")
      .split(omittingEmptySubsequences: true) { " ./:-".contains($0) }
  }

  static func stableSorted<T>(_ array: [T], by areInIncreasingOrder: (T, T) -> Bool) -> [T] {
    array.enumerated().sorted { a, b in
      if areInIncreasingOrder(a.element, b.element) { return true }
      if areInIncreasingOrder(b.element, a.element) { return false }
      return a.offset < b.offset
    }.map(\.element)
  }

  static func isSortedByScore(_ list: [HistoryEntry]) -> Bool {
    // Index loop: reads only the scores (no copies of whole entries).
    var index = 1
    while index < list.count {
      if !(list[index - 1].visitScore >= list[index].visitScore) { return false }
      index += 1
    }
    return true
  }

  /// `a + b` stably sorted by `visitScore` descending: an O(n) merge when both lists are already sorted (ties keep
  /// `a`'s entries first, like the stable sort), else a stable sort of the concatenation.
  static func stableMergedByScore(_ a: [HistoryEntry], _ b: [HistoryEntry]) -> [HistoryEntry] {
    guard isSortedByScore(a), isSortedByScore(b) else { return stableSorted(a + b) { $0.visitScore > $1.visitScore } }
    var merged: [HistoryEntry] = []
    merged.reserveCapacity(a.count + b.count)
    var i = 0, j = 0
    while i < a.count, j < b.count {
      if b[j].visitScore > a[i].visitScore { merged.append(b[j]); j += 1 } else { merged.append(a[i]); i += 1 }
    }
    merged.append(contentsOf: a[i...])
    merged.append(contentsOf: b[j...])
    return merged
  }
}

/// Relative times in full ("2 hours ago"), and History's day headers and times.
public enum RelativeTime {
  // Formatters are expensive to create; formatting is thread-safe.
  nonisolated(unsafe) private static let relativeFormatter: RelativeDateTimeFormatter = {
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .full
    return formatter
  }()
  nonisolated(unsafe) private static let formatters: [String: DateFormatter] = Dictionary(uniqueKeysWithValues:
    ["E dd MMM", "hh:mm a", "E dd MMM, hh:mm a"].map { format in
      let formatter = DateFormatter()
      formatter.dateFormat = format
      return (format, formatter)
    })

  public static func full(_ date: Date, now: Date = Date()) -> String {
    if abs(date.timeIntervalSince(now)) < 60 { return "a few seconds ago" }
    return relativeFormatter.localizedString(for: date, relativeTo: now.addingTimeInterval(1))
  }

  /// "E dd MMM, hh:mm a" (🤷 for distant future), "E dd MMM" (omitTime), "hh:mm a" (timeOnly).
  public static func format(_ date: Date, omitTime: Bool = false, timeOnly: Bool = false) -> String {
    guard date != .distantFuture else { return "🤷" }
    return formatters[omitTime ? "E dd MMM" : timeOnly ? "hh:mm a" : "E dd MMM, hh:mm a"]!.string(from: date)
  }
}
