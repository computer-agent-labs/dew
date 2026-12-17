import XCTest
@testable import DewCore

/// Lazy Search's value types: filters, modifiers, rankDomains, groupHistoryVisits.
final class LazySearchValueTypeTests: XCTestCase {
  func testFilterNamesAndDescriptions() {
    XCTAssertEqual(LazySearchFilter.commandCategory(.workspaces).name, "workspaces")
    XCTAssertEqual(LazySearchFilter.history.description, "history")
    XCTAssertEqual(LazySearchFilter.newDocs.description, "newDocs")
    XCTAssertEqual(LazySearchFilter.commandCategory(.pages).description, "pages")
    for filter: LazySearchFilter in [.history, .command, .newDocs, .ai, .commandCategory(.help)] {
      XCTAssertTrue(filter.hasSeparateStructure)
    }
    XCTAssertFalse(LazySearchFilter.omnibox(extensionID: "x", name: "X").hasSeparateStructure)
    XCTAssertEqual(LazySearchFilter.commandCategory(.webAppActions).chipName, "New")
    XCTAssertEqual(LazySearchFilter.commandCategory(.pages).chipName, "Commands")
  }

  func testModifiers() {
    XCTAssertEqual(LazySearchModifiers.here.correspondingFlag, .option)
    XCTAssertEqual(LazySearchModifiers.side.correspondingFlag, .shift)
    XCTAssertEqual(LazySearchModifiers.side.text, "in a Side Page")
    XCTAssertEqual(LazySearchModifiers.side.shortText, "Side Page")
    XCTAssertEqual(LazySearchModifiers.pressed([.shift, .option, .command]), [.here, .side], "⌘ is the secondary action, not a modifier")
  }

  func testActionDescription() {
    XCTAssertEqual(LazySearchModifiers().actionDescription(), "Go")
    XCTAssertEqual(LazySearchModifiers().actionDescription(actionVerb: "Jump"), "Jump")
    XCTAssertEqual(LazySearchModifiers.side.actionDescription(actionVerb: "Search"), "Search")
    XCTAssertEqual(LazySearchModifiers.here.actionDescription(), "Replace current page")
    XCTAssertEqual(LazySearchModifiers([.here, .side]).actionDescription(actionVerb: "Go"), "Replace current page in a Side Page")
  }

  func testVerbs() {
    XCTAssertEqual(LazySearchAction.historyItem(url: URL(string: "https://a.com")!, openTabID: nil, pendingDeletion: false).verb, "Go")
    XCTAssertEqual(LazySearchAction.historyItem(url: URL(string: "https://a.com")!, openTabID: UUID(), pendingDeletion: false).verb, "Jump")
    XCTAssertEqual(LazySearchAction.historyItem(url: URL(string: "https://a.com")!, openTabID: UUID(), pendingDeletion: true).verb, "Open")
    XCTAssertEqual(LazySearchAction.search(query: "x").verb, "Search")
    XCTAssertEqual(LazySearchAction.command(.newPage).verb, "Run")
    XCTAssertEqual(LazySearchAction.optionFilter(.command).verb, "Filter")
    XCTAssertEqual(LazySearchAction.omnibox(extensionID: "e", name: "Bookface", text: "x").verb, "Bookface")
  }

  func testAllowedModifiers() {
    func option(_ action: LazySearchAction) -> LazySearchOption { LazySearchOption(id: "x", action: action, title: "x", icon: .symbol("x")) }
    let url = URL(string: "https://a.com")!
    XCTAssertEqual(option(.historyVisit(url: url)).allowedModifiers(hasTargetTab: false), .side)
    XCTAssertEqual(option(.historyVisit(url: url)).allowedModifiers(hasTargetTab: true), .side, "History opens fresh pages: no Replace")
    XCTAssertEqual(option(.search(query: "x")).allowedModifiers(hasTargetTab: false), .all)
    XCTAssertEqual(option(.workspace(UUID())).allowedModifiers(hasTargetTab: true), [])
    XCTAssertEqual(option(.command(.newPage)).allowedModifiers(hasTargetTab: true), .side)
    XCTAssertEqual(option(.optionFilter(.ai)).allowedModifiers(hasTargetTab: true), [])
    XCTAssertEqual(option(.optionFilter(.history)).allowedModifiers(hasTargetTab: true), .side)
  }
}

final class RankDomainsTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  /// One history domain against the defaults: which comes first.
  func testTheTopDomainFromOneHistoryDomain() {
    let rows: [(label: String, domain: String, score: Double, daysAgo: Double, defaults: [String], first: String)] = [
      ("a high visit count dominates the defaults", "myhightraffic.com", 1000, 0, ["google.com", "youtube.com"], "myhightraffic.com"),
      ("no decay at exactly ten days", "recent.com", 10, 10, ["default.com"], "recent.com"),
      ("decay after ten days floors at one", "old.com", 1, 11, ["default.com"], "default.com"),
    ]
    for row in rows {
      let input = LazySearchRanking.HistoryDomainInput(domain: row.domain, visitCountScore: row.score,
                                                       lastVisitDate: now.addingTimeInterval(-row.daysAgo * 86400))
      XCTAssertEqual(LazySearchRanking.rankDomains(history: [input], defaults: row.defaults, now: now).first, row.first, row.label)
    }
  }

  func testDefaultBaselinePreservesOrdering() {
    XCTAssertEqual(LazySearchRanking.rankDomains(history: [], defaults: ["first.com", "second.com", "third.com"], now: now),
                   ["first.com", "second.com", "third.com"])
  }

  func testScoresSumPerDomainAndSubPagesCountTenPercent() {
    let entries = [
      HistoryEntry(url: URL(string: "https://www.a.com/")!, visitScore: 100, lastVisit: now),
      HistoryEntry(url: URL(string: "https://b.com/deep/page")!, visitScore: 500, lastVisit: now),
    ]
    let inputs = LazySearchRanking.domainInputs(from: entries)
    XCTAssertEqual(inputs.map(\.domain), ["a.com", "b.com"])
    XCTAssertEqual(inputs.map(\.visitCountScore), [100, 50])
    XCTAssertEqual(LazySearchRanking.rankDomains(history: inputs, defaults: ["b.com"], now: now), ["a.com", "b.com"])
    XCTAssertEqual(LazySearchRanking.defaultDomains.count, 145, "the default list")
    XCTAssertEqual(LazySearchRanking.defaultDomains.last, "opodo.com")
  }
}

final class TopHitTermsTests: XCTestCase {
  func testTopHitTerms() {
    XCTAssertEqual(LazySearchRanking.topHitTerms("https://www.GitHub.com/apple"), ["github", "com", "apple"])
    XCTAssertEqual(LazySearchRanking.topHitTerms("  swift-ui docs "), ["swift", "ui", "docs"])
  }
}

final class GroupHistoryVisitsTests: XCTestCase {
  private static let base: Date = {
    var components = DateComponents()
    components.year = 2024; components.month = 1; components.day = 15; components.hour = 12
    return Calendar.current.date(from: components)!
  }()

  private func visit(_ title: String, _ url: String, days: Int = 0) -> LazySearchRanking.HistoryVisitInput {
    LazySearchRanking.HistoryVisitInput(url: URL(string: url)!, title: title, visitDate: Self.base.addingTimeInterval(Double(days) * 86400))
  }

  func testEmptySearchReturnsAllVisits() {
    let (groups, allFound, _) = LazySearchRanking.groupHistoryVisits([visit("Page A", "https://a.com"), visit("Page B", "https://b.com")], matching: "", max: 100)
    XCTAssertEqual(groups.flatMap(\.1).count, 2)
    XCTAssertTrue(allFound)
  }

  func testFiltersByTitle() {
    XCTAssertTrue(LazySearchRanking.groupHistoryVisits([visit("Page A", "https://a.com")], matching: "zzz", max: 100).groups.isEmpty)
    let (groups, _, _) = LazySearchRanking.groupHistoryVisits(
      [visit("GitHub Repo", "https://github.com/repo"), visit("YouTube Video", "https://youtube.com/watch")], matching: "github", max: 100)
    XCTAssertEqual(groups.flatMap(\.1).map(\.title), ["GitHub Repo"])
  }

  func testFindsByAddressToo() {
    let visits = [visit("Inbox (3)", "https://mail.google.com/mail/u/1"), visit("Hotels", "https://www.booking.com/lisbon")]
    XCTAssertEqual(LazySearchRanking.groupHistoryVisits(visits, matching: "mail.google", max: 100).groups.flatMap(\.1).map(\.title), ["Inbox (3)"])
    XCTAssertEqual(LazySearchRanking.groupHistoryVisits(visits, matching: "booking.com/lis", max: 100).groups.flatMap(\.1).map(\.title),
                   ["Hotels"], "without the scheme and www.")
    XCTAssertTrue(LazySearchRanking.groupHistoryVisits(visits, matching: "https", max: 100).groups.isEmpty, "the scheme isn't searched")
  }

  func testHistoryMatchURLsListsEveryPageOnce() {
    let visits = [visit("Lisbon flights", "https://a.com"), visit("Lisbon hotels", "https://b.com"), visit("Lisbon flights", "https://a.com", days: -1),
                  visit("Other", "https://c.com")]
    XCTAssertEqual(LazySearchRanking.historyMatchURLs(visits, matching: "lisbon").map(\.absoluteString), ["https://a.com", "https://b.com"])
  }

  func testHistoryDayHeaders() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let now = Self.base
    XCTAssertEqual(RelativeTime.historyDay(now.addingTimeInterval(-3600), now: now, calendar: calendar), "Today")
    XCTAssertEqual(RelativeTime.historyDay(now.addingTimeInterval(-86400), now: now, calendar: calendar), "Yesterday")
    let lastWeek = RelativeTime.historyDay(now.addingTimeInterval(-5 * 86400), now: now, calendar: calendar)
    XCTAssertFalse(lastWeek.contains("2024"), "this year's days leave the year out: \(lastWeek)")
    let lastYear = RelativeTime.historyDay(now.addingTimeInterval(-30 * 86400), now: now, calendar: calendar)
    XCTAssertTrue(lastYear.contains("2023"), "another year's days say it: \(lastYear)")
  }

  func testLookAlikePagesShareTheirDaysRow() {
    // Notion Calendar at two addresses: one row, the newest; Remove takes both.
    let visits = [visit("Notion Calendar", "https://calendar.notion.so/a"), visit("Notion Calendar", "https://www.calendar.notion.so/b"),
                  visit("Notion Calendar", "https://other.site/c"), visit("Notion Calendar", "https://calendar.notion.so/a", days: -1)]
      .enumerated().map { LazySearchRanking.HistoryVisitInput(url: $1.url, title: $1.title, visitDate: $1.visitDate, payload: $0) }
    let (groups, _, folded) = LazySearchRanking.groupHistoryVisits(visits, matching: "", max: 100)
    XCTAssertEqual(groups.map { $0.1.map(\.url.absoluteString) },
                   [["https://calendar.notion.so/a", "https://other.site/c"], ["https://calendar.notion.so/a"]],
                   "same title and site (www. or not) share a row; another site keeps its own; another day lists it again")
    XCTAssertEqual(folded, [0: [URL(string: "https://www.calendar.notion.so/b")!]])
  }

  func testLookAlikesPastTheRowLimitStillFold() {
    // A is the last row shown; its look-alike B comes after the limit, the same day: still B is A's to remove.
    let visits = [visit("Other", "https://other.com"), visit("Notion Calendar", "https://calendar.notion.so/a"),
                  visit("Third", "https://third.com"), visit("Notion Calendar", "https://calendar.notion.so/b")]
      .enumerated().map { LazySearchRanking.HistoryVisitInput(url: $1.url, title: $1.title, visitDate: $1.visitDate, payload: $0) }
    let (groups, allFound, folded) = LazySearchRanking.groupHistoryVisits(visits, matching: "", max: 2)
    XCTAssertEqual(groups.flatMap(\.1).map(\.title), ["Other", "Notion Calendar"])
    XCTAssertFalse(allFound)
    XCTAssertEqual(folded, [1: [URL(string: "https://calendar.notion.so/b")!]])
  }

  func testDeduplicatesWithinADay() {
    let (groups, _, _) = LazySearchRanking.groupHistoryVisits([visit("Same Page", "https://same.com"), visit("Same Page again", "https://same.com")],
                                                          matching: "", max: 100)
    XCTAssertEqual(groups.flatMap(\.1).count, 1)
  }

  func testTruncationAndDayGroups() {
    let visits = (1...5).map { visit("Page \($0)", "https://page\($0).com") }
    XCTAssertFalse(LazySearchRanking.groupHistoryVisits(visits, matching: "", max: 3).allFound)
    let (groups, _, _) = LazySearchRanking.groupHistoryVisits([visit("Day 1", "https://d1.com"), visit("Day 2", "https://d2.com", days: -1),
                                                           visit("Day 2 again", "https://d1.com", days: -1)], matching: "", max: 100)
    XCTAssertEqual(groups.count, 2)
    XCTAssertEqual(groups[1].1.count, 2, "same URL on another day is listed again")
  }

  func testSinglePassCountMatchesFullGroupingAcrossBoundaryAndFolding() {
    let raw = [
      // Day 0: shown rows, duplicate URL, look-alike of shown row, unshown row + its look-alike + its duplicate,
      // plus a same-URL visit whose title changes to match a shown row's look-alike.
      visit("Shared Docs", "https://docs.example/a"),
      visit("Shared Docs", "https://docs.example/a"),
      visit("Target Page", "https://target.example/1"),
      visit("Unshown Alpha", "https://target.example/2"),
      visit("Unshown Alpha", "https://target.example/3"),
      visit("Unshown Alpha", "https://target.example/2"),
      visit("Target Page", "https://target.example/2"),
      visit("Target Page", "https://www.target.example/4"),
      // Day -1: repeats same URLs/looks on a new day plus duplicates and look-alikes.
      visit("Shared Docs", "https://docs.example/a", days: -1),
      visit("Shared Docs", "https://www.docs.example/b", days: -1),
      visit("Yesterday Only", "https://y.example/1", days: -1),
      visit("Yesterday Only", "https://y.example/1", days: -1),
      // Day -3: one more matching day.
      visit("Old Page", "https://old.example/1", days: -3),
    ]
    let visits = raw.enumerated().map { LazySearchRanking.HistoryVisitInput(url: $1.url, title: $1.title, visitDate: $1.visitDate, payload: $0) }
    for query in ["", "example", "target", "docs", "zzz"] {
      let full = LazySearchRanking.groupHistoryVisits(visits, matching: query, max: .max)
      let expectedTotal = full.groups.reduce(0) { $0 + $1.1.count }
      for limit in [0, 1, 2, 3, 5, 100] {
        let single = LazySearchRanking.groupHistoryVisits(visits, matching: query, max: limit, countTotal: true)
        let bounded = LazySearchRanking.groupHistoryVisits(visits, matching: query, max: limit)
        XCTAssertEqual(single.groups.map(\.0), bounded.groups.map(\.0), "day headers query=\(query) max=\(limit)")
        XCTAssertEqual(single.groups.map { $0.1.map(\.payload) }, bounded.groups.map { $0.1.map(\.payload) }, "rows query=\(query) max=\(limit)")
        XCTAssertEqual(single.allFound, bounded.allFound, "allFound query=\(query) max=\(limit)")
        XCTAssertEqual(single.folded, bounded.folded, "folded query=\(query) max=\(limit)")
        XCTAssertEqual(single.totalCount, expectedTotal, "totalCount query=\(query) max=\(limit)")
      }
    }
  }

  func testMonotonicDayBoundaryAcrossDSTAndOutOfOrderInputs() {
    for tzID in ["America/New_York", "America/Havana"] {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = TimeZone(identifier: tzID)!
      // March 9–11 (spring-forward, 23h day) and Nov 2–4 (fall-back, 25h day) in 2024.
      let probeDays = [(3, 9), (3, 10), (3, 11), (11, 2), (11, 3), (11, 4)]
      var timestamps: [Date] = []
      for (month, day) in probeDays {
        let noon = calendar.date(from: DateComponents(year: 2024, month: month, day: day, hour: 12))!
        let interval = calendar.dateInterval(of: .day, for: noon)!
        timestamps.append(interval.start)
        timestamps.append(interval.start.addingTimeInterval(3600))
        timestamps.append(noon)
        timestamps.append(interval.end.addingTimeInterval(-1))
      }
      // Verify both descending (production order) and interleaved out-of-order inputs.
      let descending = timestamps.sorted(by: >)
      let interleaved = descending.enumerated().filter { $0.offset.isMultiple(of: 2) }.map(\.element)
        + descending.enumerated().filter { !$0.offset.isMultiple(of: 2) }.map(\.element)
      for (label, dates) in [("descending", descending), ("interleaved", interleaved)] {
        let visits = dates.enumerated().map { idx, date in
          LazySearchRanking.HistoryVisitInput(url: URL(string: "https://dst.example/\(idx)")!, title: "Visit \(idx)", visitDate: date, payload: idx)
        }
        let result = LazySearchRanking.groupHistoryVisits(visits, matching: "visit", max: 5, countTotal: true, calendar: calendar)
        XCTAssertEqual(result.totalCount, visits.count, "\(tzID) \(label)")
        let full = LazySearchRanking.groupHistoryVisits(visits, matching: "visit", max: .max, countTotal: true, calendar: calendar)
        for (day, groupVisits) in full.groups {
          for v in groupVisits {
            XCTAssertEqual(day, calendar.startOfDay(for: v.visitDate), "\(tzID) \(label) visit \(v.payload)")
          }
        }
      }
    }
  }

  /// `charMask` prefilter and single-term compact skip produce identical `pageMatch` results to brute-force `memmem`
  /// across ASCII, digits, Unicode scripts, diacritics, multi-word, compact, and address-prefix queries.
  func testCharMaskPrefilterParityWithBruteForce() {
    let candidates = [
      LazySearchRanking.SearchCandidate(url: URL(string: "https://github.com/apple/swift"), title: "GitHub – Swift", visitCountScore: 10, hasOverriddenTitle: false, isInCurrentWorkspace: false, isOpenTab: false, key: "h0"),
      LazySearchRanking.SearchCandidate(url: URL(string: "https://cafe.example.fr/menu"), title: "Café München Naïve", visitCountScore: 5, hasOverriddenTitle: false, isInCurrentWorkspace: false, isOpenTab: false, key: "h1"),
      LazySearchRanking.SearchCandidate(url: URL(string: "https://jp.example.org/news"), title: "東京ニュース 2026", visitCountScore: 5, hasOverriddenTitle: false, isInCurrentWorkspace: false, isOpenTab: false, key: "h2"),
      LazySearchRanking.SearchCandidate(url: URL(string: "https://ru.example.org/docs"), title: "Привет мир café", visitCountScore: 5, hasOverriddenTitle: false, isInCurrentWorkspace: false, isOpenTab: false, key: "h3"),
      LazySearchRanking.SearchCandidate(url: URL(string: "https://notes.example.net/Guide/Intro"), title: "Overview", visitCountScore: 5, hasOverriddenTitle: false, isInCurrentWorkspace: false, isOpenTab: false, key: "h4"),
    ]
    let queries = [
      "git", "github", "git hub", "hub", "swift", "2026", "caf", "café", "münchen", "naïve",
      "東京", "ニュース 2026", "привет", "привет café", "notes.example.net/Guide/", "zzz",
    ]
    for query in queries {
      let terms = LazySearchRanking.topHitTerms(query)
      let compact = terms.joined()
      let compactUTF8 = Array(compact.utf8)
      let termsUTF8 = terms.map { Array($0.utf8) }
      let queryMask = LazySearchRanking.asciiCharMask(compactUTF8)
      let address = LazySearchScoring.AddressPrefix(query)
      for candidate in candidates {
        // Soundness invariant: whenever brute-force `memmem` would accept, `charMask` MUST accept.
        let memmemAccepts = !termsUTF8.isEmpty && (
          termsUTF8.allSatisfy { LazySearchRanking.contains(candidate.textUTF8, $0) }
            || LazySearchRanking.contains(candidate.textUTF8, compactUTF8)
        )
        if memmemAccepts {
          XCTAssertEqual(candidate.charMask & queryMask, queryMask,
                         "charMask must never false-negative for query='\(query)' on title='\(candidate.title)'")
        }
        // Full `pageMatch` parity between explicit queryMask and unmasked zero-mask fallback.
        let fast = LazySearchScoring.pageMatch(candidate, terms: terms, compact: compact, compactUTF8: compactUTF8,
                                               termsUTF8: termsUTF8, queryMask: queryMask, address: address)
        let unmasked = LazySearchScoring.pageMatch(candidate, terms: terms, compact: compact, compactUTF8: compactUTF8,
                                                   termsUTF8: termsUTF8, queryMask: 0, address: address)
        XCTAssertEqual(fast, unmasked, "pageMatch mismatch for query='\(query)' on title='\(candidate.title)'")
      }
    }
    // Verify precomputed `WorkspaceSummary.titleTokens` matches `workspaceScore(title:query:)` and updates on title mutation.
    var ws = WorkspaceSummary(title: "Design Systems")
    for q in ["des", "sy", "systems", "design sys", "ign", "zzz"] {
      let query = LazySearchScoring.Query(q)
      XCTAssertEqual(LazySearchScoring.workspaceScore(lowercasedTitle: ws.lowercasedTitle, titleTokens: ws.titleTokens, query: query),
                     LazySearchScoring.workspaceScore(title: ws.title, query: q), q)
    }
    ws.title = "Engineering Notes"
    XCTAssertEqual(LazySearchScoring.workspaceScore(lowercasedTitle: ws.lowercasedTitle, titleTokens: ws.titleTokens, query: LazySearchScoring.Query("notes")),
                   LazySearchScoring.workspaceScore(title: ws.title, query: "notes"))
  }
}
