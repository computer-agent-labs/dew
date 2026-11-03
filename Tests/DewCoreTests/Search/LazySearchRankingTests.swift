import XCTest
@testable import DewCore

/// Lazy Search's value types: filters, modifiers, rankDomains, groupHistoryVisits.
final class LazySearchValueTypeTests: XCTestCase {
  func testFilterNamesAndDescriptions() {
    XCTAssertEqual(LazySearchFilter.history.name, "History")
    XCTAssertEqual(LazySearchFilter.command.name, "Commands")
    XCTAssertEqual(LazySearchFilter.newDocs.name, "New")
    XCTAssertEqual(LazySearchFilter.ai.name, "Reword")
    XCTAssertEqual(LazySearchFilter.commandCategory(.workspaces).name, "workspaces")
    XCTAssertEqual(LazySearchFilter.history.description, "history")
    XCTAssertEqual(LazySearchFilter.newDocs.description, "newDocs")
    XCTAssertEqual(LazySearchFilter.commandCategory(.pages).description, "pages")
    for filter: LazySearchFilter in [.history, .command, .newDocs, .ai, .commandCategory(.help)] {
      XCTAssertTrue(filter.hasSeparateStructure)
    }
    XCTAssertFalse(LazySearchFilter.omnibox(extensionID: "x", name: "X").hasSeparateStructure)
    XCTAssertEqual(LazySearchFilter.ai.placeholder, "Start typing…")
    XCTAssertEqual(LazySearchFilter.history.placeholder, "Search history")
    XCTAssertEqual(LazySearchFilter.commandCategory(.webAppActions).chipName, "New")
    XCTAssertEqual(LazySearchFilter.commandCategory(.pages).chipName, "Commands")
  }

  func testModifiers() {
    XCTAssertEqual(LazySearchModifiers.here.correspondingFlag, .option)
    XCTAssertEqual(LazySearchModifiers.side.correspondingFlag, .shift)
    XCTAssertEqual(LazySearchModifiers.here.text, "Replace current page")
    XCTAssertEqual(LazySearchModifiers.side.text, "in Split Screen")
    XCTAssertEqual(LazySearchModifiers.here.shortText, "Replace")
    XCTAssertEqual(LazySearchModifiers.side.shortText, "Split Screen")
    XCTAssertEqual(LazySearchModifiers.pressed([.shift, .option, .command]), [.here, .side], "⌘ is the secondary action, not a modifier")
  }

  func testActionDescription() {
    XCTAssertEqual(LazySearchModifiers().actionDescription(), "Go")
    XCTAssertEqual(LazySearchModifiers().actionDescription(actionVerb: "Jump"), "Jump")
    XCTAssertEqual(LazySearchModifiers.side.actionDescription(actionVerb: "Search"), "Search")
    XCTAssertEqual(LazySearchModifiers.here.actionDescription(), "Replace current page")
    XCTAssertEqual(LazySearchModifiers([.here, .side]).actionDescription(actionVerb: "Go"), "Replace current page in Split Screen")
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

  func testHighVisitCountDominatesDefaults() {
    let input = LazySearchRanking.HistoryDomainInput(domain: "myhightraffic.com", visitCountScore: 1000, lastVisitDate: now)
    XCTAssertEqual(LazySearchRanking.rankDomains(history: [input], defaults: ["google.com", "youtube.com"], now: now).first, "myhightraffic.com")
  }

  func testNoDecayAtExactlyTenDays() {
    let input = LazySearchRanking.HistoryDomainInput(domain: "recent.com", visitCountScore: 10, lastVisitDate: now.addingTimeInterval(-10 * 86400))
    XCTAssertEqual(LazySearchRanking.rankDomains(history: [input], defaults: ["default.com"], now: now).first, "recent.com")
  }

  func testDecayAfterTenDaysFloorsAtOne() {
    let input = LazySearchRanking.HistoryDomainInput(domain: "old.com", visitCountScore: 1, lastVisitDate: now.addingTimeInterval(-11 * 86400))
    XCTAssertEqual(LazySearchRanking.rankDomains(history: [input], defaults: ["default.com"], now: now).first, "default.com")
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
}
