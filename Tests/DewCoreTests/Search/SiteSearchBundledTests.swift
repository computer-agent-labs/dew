import XCTest
@testable import DewCore

/// The search engines and popular sites with a search of their own, shipped with Dew (`site-searches.json`).
@MainActor
final class SiteSearchBundledTests: XCTestCase {
  private var context: PreviewCommandContext!
  private var env: CommandEnvironment!

  override func setUp() async throws {
    context = PreviewCommandContext.sample()
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
  }

  private func makeModel() -> LazySearchModel {
    let request = LazySearchRequest()
    env.modals.present(.lazySearch(request))
    return LazySearchModel(env: env, request: request, suggestionsClient: NoSuggestionsClient())
  }

  /// Every entry of the file is used: none is dropped for a bad keyword or address, so a mistake in it fails here.
  func testEveryEntryIsUsable() throws {
    let url = try XCTUnwrap(Bundle.dewCore.url(forResource: "site-searches", withExtension: "json"))
    let entries = try JSONDecoder().decode([SiteSearch.Bundled].self, from: Data(contentsOf: url))
    XCTAssertGreaterThanOrEqual(entries.count, 14)
    let bundled = SiteSearch.builtIn.filter { $0.category != nil }
    XCTAssertEqual(bundled.map(\.keyword), entries.map { $0.keyword.lowercased() }, "an entry was left out")
    let keywords = SiteSearch.builtIn.map(\.keyword)
    XCTAssertEqual(Set(keywords).count, keywords.count, "one site a keyword")
    let categories = Set(SiteSearch.categories.map(\.id))
    for site in bundled {
      XCTAssertTrue(site.engine.searchURLTemplate.hasPrefix("https://"), site.name)
      XCTAssertTrue(site.engine.searchURLTemplate.contains("[searchTerms]"), site.name)
      XCTAssertTrue(categories.contains(site.category ?? ""), "\(site.name): \(site.category ?? "")")
      XCTAssertFalse(SiteSearch.reservedKeywords.contains(site.keyword), site.name)
      XCTAssertEqual(entries.first { $0.keyword.lowercased() == site.keyword }?.category, site.category, "\(site.name)'s group")
    }
  }

  /// A bad entry is left out, not fixed up; a keyword already taken stays its first owner's.
  func testABadEntryIsLeftOut() {
    let json = """
    [{"name": "Plain", "keyword": "plain", "template": "https://plain.example/search?q=[searchTerms]", "category": "shopping"},
     {"name": "No terms", "keyword": "noterms", "template": "https://x.example/search", "category": "shopping"},
     {"name": "Not https", "keyword": "http", "template": "http://x.example/?q=[searchTerms]", "category": "shopping"},
     {"name": "Short", "keyword": "s", "template": "https://s.example/?q=[searchTerms]", "category": "shopping"},
     {"name": "Dew's", "keyword": "agents", "template": "https://a.example/?q=[searchTerms]", "category": "shopping"},
     {"name": "Taken", "keyword": "yt", "template": "https://t.example/?q=[searchTerms]", "category": "shopping"},
     {"name": "Odd group", "keyword": "odd", "template": "https://o.example/?q=[searchTerms]", "category": "nope", "hosts": ["www.Odd.example"]}]
    """
    let sites = SiteSearch.bundled(taken: ["yt"], data: Data(json.utf8))
    XCTAssertEqual(sites.map(\.keyword), ["plain", "odd"])
    XCTAssertEqual(sites.last?.category, "other")
    XCTAssertEqual(sites.last?.hosts, ["odd.example"])
  }

  /// "bing" then Tab searches Bing; Return there opens Bing's results, not your engine's.
  func testAnEnginesKeywordSearchesIt() {
    let model = makeModel()
    model.searchText = "bing"
    XCTAssertTrue(model.handleTab())
    XCTAssertEqual(model.siteSearch?.name, "Bing")
    model.searchText = "swift"
    model.choose(at: 0)
    XCTAssertEqual(context.log.last { $0.hasPrefix("createTab") }, "createTab(https://www.bing.com/search?q=swift,side:false,last:false)")
  }

  /// A page row's Tab: its site's search, found by host — an engine wins its host (google.com is Google's, not Maps'),
  /// a subdomain is its site's (en.wikipedia.org).
  func testAPageFindsItsSitesSearchByHost() {
    XCTAssertEqual(SiteSearch.builtIn(forHost: "www.google.com")?.name, "Google")
    XCTAssertEqual(SiteSearch.builtIn(forHost: "scholar.google.com")?.name, "Google Scholar")
    XCTAssertEqual(SiteSearch.builtIn(forHost: "en.wikipedia.org")?.name, "Wikipedia")
    XCTAssertEqual(SiteSearch.builtIn(forHost: "search.yahoo.com")?.name, "Yahoo")
    XCTAssertEqual(SiteSearch.builtIn(forHost: "yahoo.com")?.name, "Yahoo", "its other host")
    XCTAssertNil(SiteSearch.builtIn(forHost: "sophie.com"))

    context.history.append(HistoryEntry(url: URL(string: "https://www.bing.com/search?q=dew+browser")!, lastVisitTitle: "dew browser - Search",
                                        visitScore: 900, lastVisit: Date()))
    let model = makeModel()
    model.searchText = "dew browser"
    let row = try! XCTUnwrap(model.flatOptions.firstIndex { $0.url?.host() == "www.bing.com" })
    model.highlightedIndex = row
    XCTAssertEqual(model.tabTargetIndex, row)
    XCTAssertTrue(model.handleTab())
    XCTAssertEqual(model.siteSearch?.name, "Bing")
  }

  /// Your keyword for a site takes its built-in one's place on its pages too.
  func testYourKeywordReplacesTheBuiltInOneOnItsPages() {
    env.settings.settings.siteSearchShortcuts = ["bing": "https://www.bing.com/search?q=%s&cc=gb"]
    context.history.append(HistoryEntry(url: URL(string: "https://www.bing.com/maps")!, lastVisitTitle: "Bing Maps", visitScore: 900, lastVisit: Date()))
    let model = makeModel()
    model.searchText = "bing maps"
    let row = try! XCTUnwrap(model.flatOptions.first { $0.url?.host() == "www.bing.com" })
    XCTAssertEqual(model.siteSearch(forPage: row)?.engine.searchURLTemplate, "https://www.bing.com/search?q=[searchTerms]&cc=gb")
  }

  /// Settings groups the built-in keywords and finds one by name or keyword.
  func testSettingsGroupsAndFindsThem() {
    let all = SiteSearchPreferencesView.builtInGroups(matching: "")
    XCTAssertEqual(all.first?.title, "Popular")
    XCTAssertTrue(all.contains { $0.title == "Search engines" })
    XCTAssertEqual(all.reduce(0) { $0 + $1.sites.count }, SiteSearch.builtIn.count, "each once")
    let bing = SiteSearchPreferencesView.builtInGroups(matching: "Bin")
    XCTAssertTrue(bing.first { $0.title == "Search engines" }?.sites.contains { $0.name == "Bing" } == true, "found by name")
    XCTAssertTrue(bing.allSatisfy { $0.sites.allSatisfy { $0.name.lowercased().contains("bin") || $0.keyword.contains("bin") } })
    XCTAssertEqual(SiteSearchPreferencesView.builtInGroups(matching: "ddg").first?.sites.first?.name, "DuckDuckGo", "and by keyword")
    XCTAssertTrue(SiteSearchPreferencesView.builtInGroups(matching: "zzqx").isEmpty)
  }
}
