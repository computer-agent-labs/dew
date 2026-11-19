import XCTest
@testable import DewCore

/// Search engines, plus the suggestion client.
final class SearchEngineTests: XCTestCase {
  func testRawValueRoundTrip() {
    let known: [SearchEngine] = [.google, .chatGPT, .perplexity, .duckDuckGo, .ecosia, .bing, .youtube, .googleImages, .googleMaps, .wikipedia,
                                 .amazon, .twitter, .gmail, .exa]
    for engine in known { XCTAssertEqual(SearchEngine(rawValue: engine.rawValue), engine) }
    let custom = "https://example.com/search?q=[searchTerms]"
    XCTAssertEqual(SearchEngine.custom(custom).rawValue, custom)
    XCTAssertEqual(SearchEngine(rawValue: "https://unknown-engine.com/search"), .custom("https://unknown-engine.com/search"))
  }

  func testNames() {
    // rawValue, capitalised (SearchEngine.name's default branch).
    XCTAssertEqual(SearchEngine.google.name, "Google")
    XCTAssertEqual(SearchEngine.bing.name, "Bing")
    XCTAssertEqual(SearchEngine.ecosia.name, "Ecosia")
    XCTAssertEqual(SearchEngine.wikipedia.name, "Wikipedia")
    XCTAssertEqual(SearchEngine.custom("not-a-url [searchTerms]").name, "Custom")
    XCTAssertEqual(SearchEngine.custom("https://search.brave.com/search?q=[searchTerms]").name, "Brave")
  }

  func testTemplates() {
    XCTAssertEqual(SearchEngine.google.searchURLTemplate, "https://www.google.com/search?q=[searchTerms]")
    XCTAssertEqual(SearchEngine.duckDuckGo.searchURLTemplate, "https://duckduckgo.com/?q=[searchTerms]")
    XCTAssertEqual(SearchEngine.chatGPT.searchURLTemplate, "https://chatgpt.com/?hints=search&q=[searchTerms]")
    XCTAssertEqual(SearchEngine.custom("https://my-engine.com/?q=[searchTerms]").searchURLTemplate, "https://my-engine.com/?q=[searchTerms]")
  }

  func testDefaultEligibility() {
    for engine in [SearchEngine.google, .chatGPT, .perplexity, .duckDuckGo, .ecosia, .bing] {
      XCTAssertTrue(engine.usableAsDefault)
      XCTAssertTrue(engine.usableAsInitialDefault)
    }
    XCTAssertTrue(SearchEngine.custom("https://example.com").usableAsDefault)
    XCTAssertFalse(SearchEngine.custom("https://example.com").usableAsInitialDefault)
    for engine in [SearchEngine.youtube, .googleImages, .googleMaps, .wikipedia, .amazon, .twitter, .gmail, .exa] {
      XCTAssertFalse(engine.usableAsDefault)
    }
    XCTAssertEqual(SearchEngine.duckDuckGo.prepopulatedId, 92)
    XCTAssertNil(SearchEngine.google.prepopulatedId)
  }

  /// Settings › General's menu shows the engine in use: a custom one picked in "Change search engine" is one of its
  /// choices (it showed nothing, and picking anything lost it).
  func testSettingsChoicesIncludeTheEngineInUse() {
    let initial = SearchEngine.allCases.filter(\.usableAsInitialDefault)
    XCTAssertEqual(SearchEngine.settingsChoices(current: .google), initial)
    let kagi = SearchEngine.custom("https://kagi.com/search?q=[searchTerms]")
    XCTAssertEqual(SearchEngine.settingsChoices(current: kagi), initial + [kagi])
    XCTAssertEqual(kagi.displayTitle, "Kagi (custom)")
  }

  /// "Edit custom search engine": an address as typed becomes the template; Chrome's and Firefox's `%s` is where the words
  /// go (saved as "q=%s[searchTerms]", every search went to "%s" and the words).
  func testCustomTemplateFromWhatsTyped() {
    let rows: [(typed: String, template: String?)] = [
      ("kagi.com/search?q=", "https://kagi.com/search?q=[searchTerms]"),
      ("https://kagi.com/search?q=%s", "https://kagi.com/search?q=[searchTerms]"),
      ("https://kagi.com/search?q=%s[searchTerms]", "https://kagi.com/search?q=[searchTerms]"),
      (" https://search.example.org/?q=%s&lang=en\n", "https://search.example.org/?q=[searchTerms]&lang=en"),
      ("https://example.org/search/[searchTerms]", "https://example.org/search/[searchTerms]"),
      ("https://example.org/search", "https://example.org/search"),
      ("hello", nil),
      ("ftp://example.org/?q=", nil),
    ]
    for row in rows {
      XCTAssertEqual(SearchEngine.customTemplate(typed: row.typed)?.template, row.template, row.typed)
    }
    let engine = SearchEngine.custom(SearchEngine.customTemplate(typed: "https://kagi.com/search?q=%s")!.template)
    XCTAssertEqual(engine.searchURL(for: "swift actors")?.absoluteString, "https://kagi.com/search?q=swift%20actors")
    // One saved before `%s` was read searches with the words in its place.
    let saved = SearchEngine.custom("https://kagi.com/search?q=%s[searchTerms]")
    XCTAssertEqual(saved.searchURL(for: "swift actors")?.absoluteString, "https://kagi.com/search?q=swift%20actors")
  }

  func testSearchTermsRoundTrip() {
    let url = SearchEngine.google.searchURL(for: "swift concurrency")!.absoluteString
    XCTAssertEqual(SearchEngine.google.searchTerms(in: url), "swift concurrency")
    XCTAssertEqual(SearchEngine.searchTerms(inEngineURL: "https://www.google.com/search?q=a+b"), "a b")
    XCTAssertNil(SearchEngine.google.searchTerms(in: "https://example.com/?q=x"))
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
    let client = GoogleSuggestionsClient(loader: FakeLoader(body: #"["swi",["swift","swiftui","swimming"],[],{}]"#, status: 200) { seen.value = $0 },
                                         countryCode: "fr")
    let suggestions = try await client.suggestions(for: "swi ft&")
    XCTAssertEqual(suggestions, ["swift", "swiftui", "swimming"])
    let url = try XCTUnwrap(seen.value)
    XCTAssertEqual(url.host, "suggestqueries.google.com")
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    XCTAssertEqual(items.first { $0.name == "output" }?.value, "firefox")
    XCTAssertEqual(items.first { $0.name == "hl" }?.value, "en")
    XCTAssertEqual(items.first { $0.name == "gl" }?.value, "fr")
    XCTAssertEqual(items.first { $0.name == "q" }?.value, "swi ft&")
  }

  func testHTTPErrorsAndGarbageThrow() async {
    let failing = GoogleSuggestionsClient(loader: FakeLoader(body: "[]", status: 500) { _ in })
    do { _ = try await failing.suggestions(for: "x"); XCTFail("expected throw") } catch {}
    XCTAssertThrowsError(try GoogleSuggestionsClient.parse(Data("{}".utf8)))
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
