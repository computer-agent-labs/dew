import XCTest
@testable import DewCore

/// Settings › General › Site Search's rules (`SiteSearchKeywords`): what a keyword and its address must be, a keyword of
/// the person's replacing a built-in one, and the edits reaching `commands.json` and Lazy Search.
@MainActor
final class SiteSearchKeywordsTests: XCTestCase {
  private typealias Keywords = SiteSearchKeywords

  private func problem(_ keyword: String, _ address: String, in custom: [String: String] = [:], replacing old: String? = nil) -> Keywords.Problem? {
    Keywords.problem(keyword: Keywords.normalizedKeyword(keyword), address: Keywords.normalizedAddress(address), in: custom, replacing: old)
  }

  func testAKeywordIsTwoOrMoreLettersOrDigits() {
    let address = "https://hn.algolia.com/?q=%s"
    XCTAssertNil(problem("hn", address))
    XCTAssertNil(problem("r2", address), "digits count")
    XCTAssertNil(problem("  HN ", address), "spaces around it and capitals are tidied, not turned down")
    XCTAssertEqual(Keywords.normalizedKeyword("  HN "), "hn", "saved as Lazy Search looks it up")
    XCTAssertEqual(problem("", address), .keywordTooShort)
    XCTAssertEqual(problem("h", address), .keywordTooShort, "one letter stays the grey completion's")
    XCTAssertEqual(problem("h n", address), .keywordNotLettersOrDigits, "no spaces")
    XCTAssertEqual(problem("h-n", address), .keywordNotLettersOrDigits)
    XCTAssertEqual(problem("hn!", address), .keywordNotLettersOrDigits)
  }

  func testAnAddressIsAWebAddressWithThePlaceForTheSearch() {
    XCTAssertNil(problem("hn", "https://hn.algolia.com/?q=%s"))
    XCTAssertNil(problem("hn", "http://hn.algolia.com/?q=[searchTerms]"), "http, and the long placeholder")
    XCTAssertNil(problem("hn", "HTTPS://hn.algolia.com/?q=%s"))
    XCTAssertNil(problem("dev", "http://localhost:3000/search/%s"), "a port, the search in the path")
    XCTAssertEqual(problem("hn", "https://hn.algolia.com/?q="), .addressWithoutSearchTerms)
    XCTAssertEqual(problem("hn", "https://hn.algolia.com/?q=%S"), .addressWithoutSearchTerms, "%s as written")
    XCTAssertEqual(problem("hn", ""), .addressNotWeb)
    XCTAssertEqual(problem("hn", "ftp://example.com/%s"), .addressNotWeb)
    XCTAssertEqual(problem("hn", "javascript:alert(%s)"), .addressNotWeb)
    XCTAssertEqual(problem("hn", "mailto:me@example.com?subject=%s"), .addressNotWeb)
    XCTAssertEqual(problem("hn", "https://?q=%s"), .addressNotWeb, "no site")
    XCTAssertEqual(problem("hn", "https://example.com/?q=%s and more"), .addressNotWeb, "no spaces")
  }

  func testAnAddressTypedWithoutTheSchemeGetsHttps() {
    XCTAssertEqual(Keywords.normalizedAddress(" hn.algolia.com/?q=%s "), "https://hn.algolia.com/?q=%s")
    XCTAssertEqual(Keywords.normalizedAddress("localhost:3000/?q=%s"), "https://localhost:3000/?q=%s", "a port isn't a scheme")
    XCTAssertEqual(Keywords.normalizedAddress("http://example.com/?q=%s"), "http://example.com/?q=%s", "http stays")
    XCTAssertEqual(Keywords.normalizedAddress("javascript:alert(%s)"), "javascript:alert(%s)", "another scheme is left to be turned down")
    XCTAssertEqual(Keywords.normalizedAddress(""), "")
    XCTAssertNil(problem("hn", "hn.algolia.com/?q=%s"))
  }

  func testAKeywordIsOnlyThereOnce() {
    let custom = ["hn": "https://hn.algolia.com/?q=%s", "so": "https://stackoverflow.com/search?q=%s"]
    XCTAssertEqual(problem("hn", "https://news.ycombinator.com/?q=%s", in: custom), .keywordTaken)
    XCTAssertEqual(problem("HN", "https://news.ycombinator.com/?q=%s", in: custom), .keywordTaken, "capitals aside")
    XCTAssertNil(problem("hn", "https://news.ycombinator.com/?q=%s", in: custom, replacing: "hn"), "an edit keeps its own keyword")
    XCTAssertEqual(problem("so", "https://hn.algolia.com/?q=%s", in: custom, replacing: "hn"), .keywordTaken, "but not another's")
    XCTAssertNil(problem("yt", "https://music.youtube.com/search?q=%s", in: custom), "a built-in keyword's name is free to take")
  }

  func testEveryProblemSaysWhatToDo() {
    for problem: Keywords.Problem in [.keywordNotLettersOrDigits, .keywordTooShort, .keywordTaken, .addressNotWeb, .addressWithoutSearchTerms] {
      XCTAssertFalse(problem.message.isEmpty)
      XCTAssertTrue(problem.message.hasSuffix("."), problem.message)
    }
  }

  func testAKeywordOfYoursReplacesTheBuiltInOneOfThatName() {
    XCTAssertEqual(Keywords.replacedBuiltIn("yt")?.name, "YouTube")
    XCTAssertEqual(Keywords.replacedBuiltIn(" YT ")?.name, "YouTube")
    XCTAssertNil(Keywords.replacedBuiltIn("hn"))
    // Every built-in keyword would itself be allowed as one of the person's.
    for site in SiteSearch.builtIn {
      XCTAssertNil(problem(site.keyword, "https://example.com/?q=%s"), site.keyword)
      XCTAssertEqual(Keywords.replacedBuiltIn(site.keyword), site)
    }

    var settings = CommandSettings()
    XCTAssertEqual(SiteSearch.match("yt", custom: settings.siteSearchShortcuts)?.name, "YouTube")
    XCTAssertNil(settings.setSiteSearch(keyword: "yt", address: "https://music.youtube.com/search?q=%s"))
    let mine = SiteSearch.match("yt", custom: settings.siteSearchShortcuts)
    XCTAssertEqual(mine?.engine.searchURL(for: "lofi")?.absoluteString, "https://music.youtube.com/search?q=lofi", "Tab searches the person's site")
    settings.removeSiteSearch(keyword: "yt")
    XCTAssertEqual(SiteSearch.match("yt", custom: settings.siteSearchShortcuts)?.engine, .youtube, "removed, the built-in one works again")
  }

  /// A built-in keyword turned off (Settings' Built in switch) matches nothing until it's on again. One of theirs with the
  /// same name works either way, and removing theirs leaves Dew's as it was: still off.
  func testABuiltInKeywordTurnedOffMatchesNothingUntilItsOnAgain() {
    var settings = CommandSettings()
    settings.setBuiltInSiteSearch(keyword: " GH ", on: false)
    settings.setBuiltInSiteSearch(keyword: "hn", on: false)
    XCTAssertEqual(settings.siteSearchOff, ["gh"], "only Dew's own turn off")
    XCTAssertEqual(Keywords.turnedOff(settings).map(\.name), ["GitHub"])
    XCTAssertNil(SiteSearch.match("gh", custom: settings.siteSearchShortcuts, off: settings.siteSearchOff))
    XCTAssertEqual(SiteSearch.match("yt", custom: settings.siteSearchShortcuts, off: settings.siteSearchOff)?.name, "YouTube", "the rest stay on")

    XCTAssertNil(settings.setSiteSearch(keyword: "gh", address: "https://gitlab.com/search?search=%s"))
    XCTAssertEqual(SiteSearch.match("gh", custom: settings.siteSearchShortcuts, off: settings.siteSearchOff)?.engine.searchURLTemplate,
                   "https://gitlab.com/search?search=[searchTerms]", "theirs works while Dew's is off")
    XCTAssertEqual(Keywords.shownOff(settings), [], "replaced by theirs, Settings shows it only as replaced: not counted as off")
    settings.setBuiltInSiteSearch(keyword: "rd", on: false)
    settings.turnAllBuiltInSiteSearchOn()
    XCTAssertEqual(settings.siteSearchOff, ["gh"], "Turn all on turns on what's shown as off; the replaced one stays as left")
    settings.removeSiteSearch(keyword: "gh")
    XCTAssertNil(SiteSearch.match("gh", custom: settings.siteSearchShortcuts, off: settings.siteSearchOff), "Dew's comes back as it was left: off")

    settings.setBuiltInSiteSearch(keyword: "gh", on: true)
    XCTAssertEqual(settings.siteSearchOff, [])
    XCTAssertEqual(SiteSearch.match("gh", custom: settings.siteSearchShortcuts, off: settings.siteSearchOff)?.name, "GitHub")
  }

  /// Turned off keywords are saved in `commands.json`; a file from before they existed reads with all of them on.
  func testTurnedOffKeywordsAreSavedAndAnOlderFileHasNone() throws {
    let persistence = InMemorySettingsPersistence()
    let store = CommandSettingsStore(persistence: persistence)
    store.settings.setBuiltInSiteSearch(keyword: "gh", on: false)
    XCTAssertEqual(persistence.load()?.siteSearchOff, ["gh"])
    XCTAssertEqual(CommandSettingsStore(persistence: persistence).settings.siteSearchOff, ["gh"], "read back by a new launch")
    let older = try JSONDecoder().decode(CommandSettings.self, from: Data(#"{"siteSearchShortcuts":{"hn":"https://hn.algolia.com/?q=%s"}}"#.utf8))
    XCTAssertEqual(older.siteSearchOff, [])
    XCTAssertEqual(older.siteSearchShortcuts, ["hn": "https://hn.algolia.com/?q=%s"])
  }

  func testAddingEditingAndRemoving() {
    var settings = CommandSettings()
    XCTAssertNil(settings.setSiteSearch(keyword: " HN ", address: "hn.algolia.com/?q=%s"))
    XCTAssertEqual(settings.siteSearchShortcuts, ["hn": "https://hn.algolia.com/?q=%s"], "tidied as it's saved")

    XCTAssertEqual(settings.setSiteSearch(keyword: "h", address: "https://hn.algolia.com/?q=%s"), .keywordTooShort)
    XCTAssertEqual(settings.setSiteSearch(keyword: "so", address: "https://stackoverflow.com/search"), .addressWithoutSearchTerms)
    XCTAssertEqual(settings.setSiteSearch(keyword: "hn", address: "https://news.ycombinator.com/?q=%s"), .keywordTaken)
    XCTAssertEqual(settings.siteSearchShortcuts, ["hn": "https://hn.algolia.com/?q=%s"], "nothing changes when it can't be saved")

    // The address alone, then the keyword: the old keyword goes.
    XCTAssertNil(settings.setSiteSearch(keyword: "hn", address: "https://hn.algolia.com/?query=[searchTerms]", replacing: "hn"))
    XCTAssertEqual(settings.siteSearchShortcuts, ["hn": "https://hn.algolia.com/?query=[searchTerms]"])
    XCTAssertNil(settings.setSiteSearch(keyword: "news", address: "https://hn.algolia.com/?query=[searchTerms]", replacing: "hn"))
    XCTAssertEqual(settings.siteSearchShortcuts, ["news": "https://hn.algolia.com/?query=[searchTerms]"])

    XCTAssertNil(settings.setSiteSearch(keyword: "so", address: "https://stackoverflow.com/search?q=%s"))
    XCTAssertEqual(settings.setSiteSearch(keyword: "so", address: "https://hn.algolia.com/?q=%s", replacing: "news"), .keywordTaken)
    XCTAssertEqual(Keywords.entries(settings.siteSearchShortcuts).map(\.keyword), ["news", "so"], "listed by keyword")
    XCTAssertEqual(Keywords.siteName("https://stackoverflow.com/search?q=%s"), "Stackoverflow")

    settings.removeSiteSearch(keyword: "news")
    settings.removeSiteSearch(keyword: "so")
    XCTAssertEqual(settings.siteSearchShortcuts, [:])
  }

  /// A keyword saved by hand in `commands.json` with capitals never matched; an edit in Settings saves it as it's
  /// looked up.
  func testAHandWrittenKeywordIsTidiedByAnEdit() {
    var settings = CommandSettings()
    settings.siteSearchShortcuts = ["HN": "https://hn.algolia.com/?q=%s"]
    XCTAssertNil(SiteSearch.match("hn", custom: settings.siteSearchShortcuts))
    XCTAssertNil(settings.setSiteSearch(keyword: "HN", address: "https://hn.algolia.com/?q=%s", replacing: "HN"))
    XCTAssertEqual(settings.siteSearchShortcuts, ["hn": "https://hn.algolia.com/?q=%s"])
    XCTAssertNotNil(SiteSearch.match("hn", custom: settings.siteSearchShortcuts))
  }

  /// Through the store, as Settings edits them: saved to `commands.json`, read back by a new launch, and used by Lazy
  /// Search's Tab at once.
  func testEditsArePersistedAndReachLazySearch() throws {
    let persistence = InMemorySettingsPersistence()
    let context = PreviewCommandContext.sample()
    let env = CommandEnvironment(context: context, settingsPersistence: persistence)
    XCTAssertNil(env.settings.settings.setSiteSearch(keyword: "hn", address: "https://hn.algolia.com/?q=%s"))
    XCTAssertEqual(persistence.load()?.siteSearchShortcuts, ["hn": "https://hn.algolia.com/?q=%s"])
    XCTAssertEqual(CommandSettingsStore(persistence: persistence).settings.siteSearchShortcuts, ["hn": "https://hn.algolia.com/?q=%s"])
    let decoded = try JSONDecoder().decode(CommandSettings.self, from: JSONEncoder().encode(env.settings.settings))
    XCTAssertEqual(decoded.siteSearchShortcuts, ["hn": "https://hn.algolia.com/?q=%s"])

    let saves = persistence.saveCount
    XCTAssertEqual(env.settings.settings.setSiteSearch(keyword: "x", address: "https://example.com/?q=%s"), .keywordTooShort)
    XCTAssertEqual(persistence.saveCount, saves, "a keyword that can't be saved writes nothing")

    let request = LazySearchRequest()
    env.modals.present(.lazySearch(request))
    let model = LazySearchModel(env: env, request: request, suggestionsClient: NoSuggestionsClient())
    model.searchText = "hn"
    XCTAssertTrue(model.handleTab())
    model.searchText = "swift"
    model.choose(at: 0)
    XCTAssertEqual(context.log.last { $0.hasPrefix("createTab") }, "createTab(https://hn.algolia.com/?q=swift,side:false,last:false)")

    env.settings.settings.removeSiteSearch(keyword: "hn")
    XCTAssertEqual(persistence.load()?.siteSearchShortcuts, [:])
  }

  func testSiteSearchIsAPageUnderGeneral() {
    XCTAssertTrue(PreferencesCategory.siteSearch.isSameTab(as: .general), "Site Search is under the General tab")
    XCTAssertTrue(PreferencesCategory.general.isSameTab(as: .siteSearch))
    XCTAssertFalse(PreferencesCategory.siteSearch.isSameTab(as: .shortcuts))
    XCTAssertFalse(PreferencesCategory.allCases.contains(.siteSearch), "not a tab of its own")
    XCTAssertEqual(PreferencesCategory.siteSearch.name, "General")
  }
}
