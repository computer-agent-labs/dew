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

  private func makeModel(suggestions: any SearchSuggestionsFetching = NoSuggestionsClient()) -> LazySearchModel {
    let request = LazySearchRequest()
    env.modals.present(.lazySearch(request))
    return LazySearchModel(env: env, request: request, suggestionsClient: suggestions)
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
    // A subdomain of a search engine isn't a web search ("never Google on any site").
    for host in ["support.google.com", "console.cloud.google.com", "developers.google.com", "mail.yahoo.com", "help.duckduckgo.com", "blog.naver.com"] {
      XCTAssertNil(SiteSearch.builtIn(forHost: host), host)
    }
    XCTAssertEqual(SiteSearch.builtIn(forHost: "news.google.com")?.name, "Google News", "its own host still is")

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

  /// Your keyword takes a built-in's place only on that built-in's own site: your "wiki" for another site never shows on
  /// Wikipedia's pages.
  func testYourKeywordForAnotherSiteStaysOffABuiltInsPages() {
    env.settings.settings.siteSearchShortcuts = ["wiki": "https://wiki.acme.example/search?q=%s"]
    context.history.append(HistoryEntry(url: URL(string: "https://en.wikipedia.org/wiki/Otter")!, lastVisitTitle: "Otter - Wikipedia",
                                        visitScore: 900, lastVisit: Date()))
    let model = makeModel()
    model.searchText = "otter"
    let row = try! XCTUnwrap(model.flatOptions.first { $0.url?.host() == "en.wikipedia.org" })
    XCTAssertEqual(model.siteSearch(forPage: row)?.name, "Wikipedia")
  }

  /// A built-in keyword turned off is gone from Lazy Search: Tab on it does nothing, its site's row doesn't show, its
  /// pages offer no Site Search, and the site's search learned from history doesn't stand in for it. Its keyword stays
  /// out of learned ones. Yours for the site still works; on again, it's all back.
  func testABuiltInKeywordTurnedOffIsGoneFromLazySearch() throws {
    context.history.append(HistoryEntry(url: URL(string: "https://developer.mozilla.org/en-US/search?q=fetch")!,
                                        lastVisitTitle: "Search | MDN Web Docs", visitScore: 900, lastVisit: Date()))
    context.history.append(HistoryEntry(url: URL(string: "https://developer.mozilla.org/en-US/docs/Web/API/fetch")!,
                                        lastVisitTitle: "fetch() | MDN Web Docs", visitScore: 900, lastVisit: Date()))
    env.settings.settings.setBuiltInSiteSearch(keyword: "mdn", on: false)
    let model = makeModel()
    model.searchText = "mdn"
    XCTAssertNil(model.mode(forKeyword: "mdn"))
    XCTAssertFalse(model.flatOptions.contains { $0.title == "Search MDN Web Docs" })
    XCTAssertFalse(model.handleTab())
    XCTAssertNil(model.siteSearch)
    XCTAssertFalse(model.learnedSiteSearches.contains { $0.engine.searchURLTemplate.contains("developer.mozilla.org") },
                   "its site's learned search doesn't stand in for it")
    model.searchText = "fetch"
    let page = try XCTUnwrap(model.flatOptions.first { $0.url?.host() == "developer.mozilla.org" })
    XCTAssertNil(model.siteSearch(forPage: page), "its pages offer no Site Search")
    XCTAssertTrue(SiteSearch.SiteIndex(history: context.history).learned(taken: Set(SiteSearch.builtIn.map(\.keyword))).allSatisfy { $0.keyword != "mdn" })

    // Yours for it works while Dew's is off.
    env.settings.settings.siteSearchShortcuts = ["mdn": "https://developer.mozilla.org/en-US/search?q=%s&locale=fr"]
    XCTAssertEqual(makeModel().mode(forKeyword: "mdn"), .site(try XCTUnwrap(SiteSearch.match("mdn", custom: env.settings.settings.siteSearchShortcuts))))
    env.settings.settings.siteSearchShortcuts = [:]

    // On again: back, in the same presentation too.
    env.settings.settings.setBuiltInSiteSearch(keyword: "mdn", on: true)
    model.searchText = "mdn"
    XCTAssertEqual(model.mode(forKeyword: "mdn"), .site(try XCTUnwrap(SiteSearch.match("mdn", custom: [:]))))
    XCTAssertTrue(model.flatOptions.contains { $0.title == "Search MDN Web Docs" })
    let fresh = makeModel()
    fresh.searchText = "fetch"
    XCTAssertEqual(fresh.siteSearch(forPage: try XCTUnwrap(fresh.flatOptions.first { $0.url?.host() == "developer.mozilla.org" }))?.name, "MDN Web Docs")
  }

  /// A search learned from history is weak like a shipped one: its keyword is often a word ("docs").
  func testALearnedSearchIsWeak() {
    let learned = SiteSearch.learned(from: [HistoryEntry(url: URL(string: "https://docs.alpha.example/search?q=a")!, lastVisitTitle: "A", visitScore: 500)])
    XCTAssertEqual(learned.first?.category, SiteSearch.learnedCategory)
    XCTAssertTrue(LazySearchModel.isListedSite(.site(try! XCTUnwrap(learned.first))))
    XCTAssertFalse(SiteSearch.settingsGroups(matching: "").contains { $0.sites.contains { $0.category == SiteSearch.learnedCategory } })
  }

  /// A shipped site's name that's a short word ("the", "best") adds no row; its keyword still does.
  func testShortWordsAddNoShippedSiteRows() {
    let model = makeModel()
    model.searchText = "the"
    XCTAssertFalse(model.flatOptions.contains { $0.title == "Search The New York Times" })
    model.searchText = "best"
    XCTAssertFalse(model.flatOptions.contains { $0.title.hasPrefix("Search Best Buy") })
    model.searchText = "nyt"
    XCTAssertTrue(model.flatOptions.contains { $0.title == "Search The New York Times" })
  }

  /// Settings groups the built-in keywords and finds one by name or keyword.
  func testSettingsGroupsAndFindsThem() {
    let all = SiteSearch.settingsGroups(matching: "")
    XCTAssertEqual(all.first?.title, "Popular")
    XCTAssertTrue(all.contains { $0.title == "Search engines" })
    XCTAssertEqual(all.reduce(0) { $0 + $1.sites.count }, SiteSearch.builtIn.count, "each once")
    let bing = SiteSearch.settingsGroups(matching: "Bin")
    XCTAssertTrue(bing.first { $0.title == "Search engines" }?.sites.contains { $0.name == "Bing" } == true, "found by name")
    XCTAssertTrue(bing.allSatisfy { $0.sites.allSatisfy { $0.name.lowercased().contains("bin") || $0.keyword.contains("bin") } })
    XCTAssertEqual(SiteSearch.settingsGroups(matching: "ddg").first?.sites.first?.name, "DuckDuckGo", "and by keyword")
    XCTAssertTrue(SiteSearch.settingsGroups(matching: "zzqx").isEmpty)
  }

  /// About 250 popular sites with their own search ship with Dew, in Settings' groups.
  func testThePopularSitesAreThere() {
    XCTAssertGreaterThanOrEqual(SiteSearch.builtIn.count, 250)
    for keyword in ["ebay", "etsy", "imdb", "airbnb", "mdn", "npm", "pypi", "nyt", "steam", "booking"] {
      XCTAssertNotNil(SiteSearch.match(keyword, custom: [:]), keyword)
    }
    XCTAssertEqual(SiteSearch.builtIn(forHost: "www.ebay.com")?.name, "eBay")
    XCTAssertEqual(SiteSearch.builtIn(forHost: "developer.mozilla.org")?.name, "MDN Web Docs")
  }

  /// A shipped keyword that's also a word ("nature") doesn't lead: Return still searches what's typed.
  func testAWordThatIsASitesKeywordStillSearches() {
    let model = makeModel()
    model.searchText = "nature"
    XCTAssertNotEqual(model.flatOptions.first?.title, "Search Nature", "the site's row doesn't lead")
    model.searchText = "ebay"
    XCTAssertNotEqual(model.flatOptions.first?.title, "Search eBay")
  }

  /// A shipped keyword with nothing to complete: Tab searches its site. With a grey completion from a row without a
  /// search, Tab completes it instead ("ft" isn't the Financial Times while ftp.example.org completes).
  func testAShippedKeywordGivesWayToCompletion() async {
    let plain = makeModel()
    plain.searchText = "ebay"
    XCTAssertTrue(plain.ghostText.completion.isEmpty)
    XCTAssertTrue(plain.handleTab())
    XCTAssertEqual(plain.siteSearch?.name, "eBay")

    // Engine suggestions stay out of inline autocomplete for keywords and non-keywords alike: they appear as separate
    // rows below, so the Search row keeps what's typed and Tab on a keyword ("ft") opens its Site Search.
    for (typed, suggestion) in [("ft", "ftx"), ("f", "ftx"), ("ftx", "ftx news")] {
      let suggested = makeModel(suggestions: FixedSuggestions(["f": ["ftx"], "ft": ["ftx"], "ftx": ["ftx news"]]))
      suggested.suggestionsDebounce = 0
      suggested.searchText = typed
      await suggested.suggestionsArrived()
      XCTAssertEqual(suggested.searchSuggestions, [suggestion], typed)
      XCTAssertFalse(suggested.autoCompleteSuggestions.contains(suggestion), typed)
      XCTAssertEqual(suggested.flatOptions.filter(\.isSearchSuggestion).map(\.title), [suggestion], typed)
      XCTAssertEqual(suggested.flatOptions.first { $0.id == "Search|query" }?.action, .search(query: typed), typed)
      guard typed == "ft" else { continue }
      // What the field takes: domains only, so nothing completes for "ft" and Tab enters Financial Times.
      suggested.setAutocompleteSuggestion(suggested.autoCompleteSuggestions.first { $0.hasPrefix(typed) && $0 != typed })
      XCTAssertNil(suggested.currentAutocompleteSuggestion)
      XCTAssertTrue(suggested.ghostText.completion.isEmpty)
      XCTAssertTrue(suggested.handleTab())
      XCTAssertEqual(suggested.siteSearch?.name, "Financial Times")
    }

    context.history.append(HistoryEntry(url: URL(string: "https://ftp.example.org/files")!, lastVisitTitle: "Files", visitScore: 900, lastVisit: Date()))
    let completing = makeModel()
    completing.searchText = "ft"
    completing.highlightedIndex = try! XCTUnwrap(completing.flatOptions.firstIndex { $0.url?.host() == "ftp.example.org" })
    XCTAssertFalse(completing.ghostText.completion.isEmpty, "ftp.example.org completes")
    XCTAssertNil(completing.tabTarget)
    XCTAssertFalse(completing.handleTab(), "the field completes the address")
    XCTAssertNil(completing.siteSearch)

    // The field's inline completion on Go to (written in, nothing grey after it) is an address to complete too.
    let inline = makeModel()
    inline.searchText = "ft"
    inline.setAutocompleteSuggestion("ftp.example.org")
    inline.highlightedIndex = try! XCTUnwrap(inline.flatOptions.firstIndex { if case .goTo("ftp.example.org") = $0.action { return true }; return false })
    XCTAssertTrue(inline.ghostText.completion.isEmpty, "Go to's address is the completion")
    XCTAssertNil(inline.tabTarget)
    XCTAssertFalse(inline.handleTab(), "the field completes ftp.example.org")
    XCTAssertNil(inline.siteSearch)

    // One letter completing inline ("w" → wikipedia.org): Tab completes, not Wikipedia's search of the Go to row.
    let letter = makeModel()
    letter.searchText = "w"
    letter.setAutocompleteSuggestion("wikipedia.org")
    letter.highlightedIndex = try! XCTUnwrap(letter.flatOptions.firstIndex { if case .goTo("wikipedia.org") = $0.action { return true }; return false })
    XCTAssertNil(letter.tabTarget)
    XCTAssertFalse(letter.handleTab(), "the field completes wikipedia.org")
    XCTAssertNil(letter.siteSearch)

    // Typed to the completion's end (nothing left to complete): the keyword takes Tab again.
    let whole = makeModel()
    whole.searchText = "ebay"
    whole.setAutocompleteSuggestion("ebay")
    XCTAssertTrue(whole.handleTab())
    XCTAssertEqual(whole.siteSearch?.name, "eBay")
  }
}

/// The engine's suggestions, fixed per query.
struct FixedSuggestions: SearchSuggestionsFetching {
  let answers: [String: [String]]
  init(_ answers: [String: [String]]) { self.answers = answers }
  func suggestions(for query: String) async throws -> [String] { answers[query] ?? [] }
}
