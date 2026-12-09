import XCTest
@testable import DewCore

/// Search engines, plus the suggestion client.
final class SearchEngineTests: XCTestCase {
  func testRawValueRoundTrip() {
    let known: [SearchEngine] = [.google, .chatGPT, .perplexity, .duckDuckGo, .brave, .kagi, .ecosia, .bing, .youtube, .googleImages, .googleMaps,
                                 .wikipedia, .amazon, .twitter, .gmail, .exa]
    for engine in known { XCTAssertEqual(SearchEngine(rawValue: engine.rawValue), engine) }
    for custom in ["https://example.com/search?q=%s", "https://example.com/search?q=[searchTerms]"] {
      XCTAssertEqual(SearchEngine(rawValue: SearchEngine.custom(custom).rawValue), .custom(custom), "saved as it was: \(custom)")
    }
    XCTAssertEqual(SearchEngine(rawValue: "https://unknown-engine.com/search"), .custom("https://unknown-engine.com/search"))
    // Brave Search is saved as its address: an older Dew reads that as a custom engine that still searches Brave, and a
    // custom Brave engine saved before becomes Brave Search.
    XCTAssertEqual(SearchEngine.brave.rawValue, "https://search.brave.com/search?q=[searchTerms]")
    XCTAssertEqual(SearchEngine.custom(SearchEngine.brave.rawValue).searchURL(for: "a b"), SearchEngine.brave.searchURL(for: "a b"))
    XCTAssertEqual(SearchEngine(rawValue: "https://search.brave.com/search?q=[searchTerms]"), .brave)
    // Kagi the same way; a custom Kagi engine saved before, in either way Dew wrote it, becomes Kagi.
    XCTAssertEqual(SearchEngine.kagi.rawValue, "https://kagi.com/search?q=[searchTerms]")
    XCTAssertEqual(SearchEngine.custom(SearchEngine.kagi.rawValue).searchURL(for: "a b"), SearchEngine.kagi.searchURL(for: "a b"))
    for saved in ["https://kagi.com/search?q=[searchTerms]", "https://kagi.com/search?q=%s"] {
      XCTAssertEqual(SearchEngine(rawValue: saved), .kagi, saved)
    }
  }

  func testCustomEngineNames() {
    // A custom engine is named for its site, or "Custom" without one.
    XCTAssertEqual(SearchEngine.custom("not-a-url [searchTerms]").name, "Custom")
    XCTAssertEqual(SearchEngine.custom("https://search.brave.com/search?q=[searchTerms]").name, "Brave")
  }

  func testTemplates() {
    XCTAssertEqual(SearchEngine.google.searchURLTemplate, "https://www.google.com/search?q=[searchTerms]")
    XCTAssertEqual(SearchEngine.duckDuckGo.searchURLTemplate, "https://duckduckgo.com/?q=[searchTerms]")
    XCTAssertEqual(SearchEngine.chatGPT.searchURLTemplate, "https://chatgpt.com/?q=[searchTerms]&hints=search")
    XCTAssertEqual(SearchEngine.perplexity.searchURLTemplate, "https://www.perplexity.ai/search/new?q=[searchTerms]")
    XCTAssertEqual(SearchEngine.custom("https://my-engine.com/?q=[searchTerms]").searchURLTemplate, "https://my-engine.com/?q=[searchTerms]")
  }

  func testDefaultEligibility() {
    for engine in [SearchEngine.google, .chatGPT, .perplexity, .duckDuckGo, .brave, .kagi, .ecosia, .bing] {
      XCTAssertTrue(engine.usableAsDefault)
      XCTAssertTrue(engine.usableAsInitialDefault)
    }
    XCTAssertTrue(SearchEngine.custom("https://example.com").usableAsDefault)
    XCTAssertFalse(SearchEngine.custom("https://example.com").usableAsInitialDefault)
    for engine in [SearchEngine.youtube, .googleImages, .googleMaps, .wikipedia, .amazon, .twitter, .gmail, .exa] {
      XCTAssertFalse(engine.usableAsDefault)
    }
  }

  /// Settings › General's menu shows the engine in use: a custom one picked in "Change search engine" is one of its
  /// choices (it showed nothing, and picking anything lost it).
  func testSettingsChoicesIncludeTheEngineInUse() {
    let initial = SearchEngine.allCases.filter(\.usableAsInitialDefault)
    XCTAssertEqual(SearchEngine.settingsChoices(current: .google), initial)
    let startpage = SearchEngine.custom("https://www.startpage.com/do/search?q=%s")
    XCTAssertEqual(SearchEngine.settingsChoices(current: startpage), initial + [startpage])
    XCTAssertEqual(startpage.displayTitle, "Startpage (custom)")
  }

  /// "Edit custom search engine": an address as typed becomes the template, saved and shown with `%s` (Chrome's way)
  /// where the words go; `[searchTerms]`, which Dew saved before, is read as it, and so is the two run
  /// together (`q=%s[searchTerms]`, how a pasted `%s` was saved before it was read).
  func testCustomTemplateFromWhatsTyped() {
    let rows: [(typed: String, template: String?)] = [
      ("kagi.com/search?q=", "https://kagi.com/search?q=%s"),
      ("https://kagi.com/search?q=%s", "https://kagi.com/search?q=%s"),
      ("https://kagi.com/search?q=[searchTerms]", "https://kagi.com/search?q=%s"),
      ("https://kagi.com/search?q=%s[searchTerms]", "https://kagi.com/search?q=%s"),
      (" https://search.example.org/?q=%s&lang=en\n", "https://search.example.org/?q=%s&lang=en"),
      ("https://example.org/search/[searchTerms]", "https://example.org/search/%s"),
      ("https://example.org/search", "https://example.org/search"),
      ("hello", nil),
      ("ftp://example.org/?q=", nil),
    ]
    for row in rows {
      XCTAssertEqual(SearchEngine.customTemplate(typed: row.typed)?.template, row.template, row.typed)
    }
    XCTAssertEqual(SearchEngine.customTemplate(typed: "https://kagi.com/search?q=%s")?.url.host(), "kagi.com")
    // Saved with %s, before with [searchTerms], or the two run together: each searches with the words in their place,
    // is named and shown with %s, and reads its own result pages.
    for saved in ["https://kagi.com/search?q=%s", "https://kagi.com/search?q=[searchTerms]", "https://kagi.com/search?q=%s[searchTerms]"] {
      let engine = SearchEngine.custom(saved)
      XCTAssertEqual(engine.searchURL(for: "swift actors")?.absoluteString, "https://kagi.com/search?q=swift%20actors", saved)
      XCTAssertEqual(engine.name, "Kagi", saved)
      XCTAssertEqual(engine.displaySubtitle, "https://kagi.com/search?q=%s", saved)
      XCTAssertEqual(engine.searchTerms(in: "https://kagi.com/search?q=swift%20actors"), "swift actors", saved)
    }
    XCTAssertEqual(SearchEngine.custom("https://kagi.com/search?q=%s[searchTerms]").rawValue, "https://kagi.com/search?q=%s")
  }

  func testSearchTermsRoundTrip() {
    let url = SearchEngine.google.searchURL(for: "swift concurrency")!.absoluteString
    XCTAssertEqual(SearchEngine.google.searchTerms(in: url), "swift concurrency")
    XCTAssertEqual(SearchEngine.searchTerms(inEngineURL: "https://www.google.com/search?q=a+b"), "a b")
    XCTAssertNil(SearchEngine.google.searchTerms(in: "https://example.com/?q=x"))
  }

  /// A page's "Search <engine> for “…”": the person's engine by name, the selection on one line and shortened as Chrome
  /// shortens it (cut at a word break before 50 characters, with "…"), the whole selection searched.
  func testSelectionSearchTitleAndAddress() {
    let fifty = String(repeating: "a", count: 50)
    let rows: [(selection: String, engine: SearchEngine, title: String)] = [
      ("keeps", .google, "Search Google for “keeps”"),
      ("  red\n\tflowers \u{2028} ", .duckDuckGo, "Search DuckDuckGo for “red flowers”"),
      ("Q&A", .bing, "Search Bing for “Q&A”"),
      (fifty, .google, "Search Google for “\(fifty)”"),
      ("The quick brown fox jumps over the lazy dog, then naps all afternoon", .chatGPT,
       "Search ChatGPT for “The quick brown fox jumps over the lazy dog, then…”"),
      ("Pneumonoultramicroscopicsilicovolcanoconiosisisaverylongword indeed", .google,
       "Search Google for “Pneumonoultramicroscopicsilicovolcanoconiosisisav…”"),
      ("flowers", .custom("https://www.startpage.com/do/search?q=%s"), "Search Startpage for “flowers”"),
      ("flowers", .custom("not-a-url %s"), "Search for “flowers”"),
    ]
    for row in rows {
      XCTAssertEqual(SelectionSearch.title(for: row.selection, engine: row.engine), row.title, row.selection)
    }
    let long = "The quick brown fox jumps over the lazy dog, then naps all afternoon"
    XCTAssertEqual(SelectionSearch.url(for: "  red\n\tflowers ", engine: .duckDuckGo)?.absoluteString, "https://duckduckgo.com/?q=red%20flowers")
    XCTAssertEqual(SelectionSearch.url(for: long, engine: .google), SearchEngine.google.searchURL(for: long), "the whole selection, not the menu's")
    XCTAssertNil(SelectionSearch.url(for: " \n ", engine: .google))
    XCTAssertEqual(SelectionSearch.goToTitle(for: "https://example.com/a/very/long/address/that/goes/on/and/on?q=1"),
                   "Go to https://example.com/a/very/long/address/that/goes…", "shortened as the search's quote")
  }
}

final class SearchSuggestionsTests: XCTestCase {
  private struct FakeLoader: HTTPDataLoading {
    let body: String
    let status: Int
    let requested: @Sendable (URL) -> Void
    func data(from url: URL) async throws -> (Data, URLResponse) {
      requested(url)
      return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
  }

  func testRequestShapeAndParsing() async throws {
    let seen = LockedBox<URL?>(nil)
    let loader = FakeLoader(body: #"["swi",["swift","swiftui","swimming"],[],{}]"#, status: 200) { seen.value = $0 }
    let suggestions = try await SuggestionService.google.suggestions(for: "swi ft&", loader: loader, countryCode: "fr", language: "en")
    XCTAssertEqual(suggestions, ["swift", "swiftui", "swimming"])
    let url = try XCTUnwrap(seen.value)
    XCTAssertEqual(url.host, "suggestqueries.google.com")
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    // `client` names the answer's shape; `output=firefox` alone gets a 400 (the bar had no Google suggestions).
    XCTAssertEqual(items.first { $0.name == "client" }?.value, "firefox")
    XCTAssertEqual(items.first { $0.name == "hl" }?.value, "en")
    XCTAssertEqual(items.first { $0.name == "gl" }?.value, "fr")
    XCTAssertEqual(items.first { $0.name == "q" }?.value, "swi ft&")
  }

  /// What's typed goes to the engine's own suggestion service, never to Google for another engine; engines without one
  /// send nothing.
  func testEachEngineAsksItsOwnSuggestionsOrNone() async throws {
    let rows: [(engine: SearchEngine, host: String?, query: String?)] = [
      (.google, "suggestqueries.google.com", "q"),
      (.duckDuckGo, "duckduckgo.com", "q"),
      (.bing, "www.bing.com", "query"),
      (.ecosia, "ac.ecosia.org", "q"),
      (.perplexity, nil, nil),
      (.chatGPT, nil, nil),
      (.custom("https://kagi.com/search?q=[searchTerms]"), nil, nil),
      (.youtube, nil, nil),
    ]
    for row in rows {
      let seen = LockedBox<[URL]>([])
      let client = WebSuggestionsClient(loader: FakeLoader(body: #"["swi",["swift","swiftui"]]"#, status: 200) { seen.value.append($0) },
                                        countryCode: "fr")
      let suggestions = try await client.suggestions(for: "swi ft&", engine: row.engine)
      XCTAssertEqual(seen.value.compactMap(\.host), row.host.map { [$0] } ?? [], row.engine.rawValue)
      XCTAssertEqual(suggestions, row.host == nil ? [] : ["swift", "swiftui"], row.engine.rawValue)
      if let url = seen.value.first, let name = row.query {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == name }?.value, "swi ft&", row.engine.rawValue)
      }
    }
    // No engine named: nothing is sent.
    let seen = LockedBox<[URL]>([])
    let client = WebSuggestionsClient(loader: FakeLoader(body: "[]", status: 200) { seen.value.append($0) })
    let unnamed = try await client.suggestions(for: "x")
    XCTAssertEqual(unnamed, [])
    XCTAssertEqual(seen.value, [])
    // Bing answers 204 to some clients: no suggestions, not a crash.
    let empty = WebSuggestionsClient(loader: FakeLoader(body: "", status: 204) { _ in })
    do { _ = try await empty.suggestions(for: "x", engine: .bing); XCTFail("expected throw") } catch {}
  }

  func testHTTPErrorsAndGarbageThrow() async {
    let failing = FakeLoader(body: "[]", status: 500) { _ in }
    do { _ = try await SuggestionService.google.suggestions(for: "x", loader: failing, countryCode: "us", language: "en"); XCTFail("expected throw") } catch {}
    XCTAssertThrowsError(try SuggestionService.parse(Data("{}".utf8)))
  }
}

/// Minimal thread-safe box for test callbacks.
final class LockedBox<T>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: T
  init(_ value: T) { stored = value }
  var value: T {
    get { lock.lock(); defer { lock.unlock() }; return stored }
    set { lock.lock(); stored = newValue; lock.unlock() }
  }
}
