import XCTest
@testable import DewCore

/// String matching and URL extensions (+ `SearchTokens` parity).
final class StringMatchesTests: XCTestCase {
  private func terms(_ query: String) -> [Substring] { query.split(separator: " ") }

  private func assertMatches(_ subject: String, _ query: String, _ expected: Bool, line: UInt = #line) {
    XCTAssertEqual(subject.matches(searchTerms: terms(query)), expected, "String.matches", line: line)
    XCTAssertEqual(SearchTokens(subject).matches(terms(query)), expected, "SearchTokens parity", line: line)
  }

  func testEmptySearchTermsAlwaysMatch() {
    assertMatches("anything", "", true)
    assertMatches("", "", true)
  }

  func testSingleTermIsAPrefixMatch() {
    assertMatches("github.com", "github", true)
    assertMatches("github.com", "git", true)
    assertMatches("github.com", "lab", false)
  }

  func testWwwIsDroppedFromTheSubject() {
    assertMatches("www.github.com", "github", true)
    assertMatches("www.github.com", "www", false)
  }

  func testAllButLastTermMustMatchExactly() {
    assertMatches("google.com", "google com", true)
    assertMatches("google.com", "google co", true)
    assertMatches("google.com", "goo com", false)
    assertMatches("github.com", "github issues", false)
  }

  func testSubjectSplitsOnDelimiters() {
    assertMatches("docs.google.com", "docs", true)
    assertMatches("github.com/user/repo", "repo", true)
    assertMatches("https://example.com", "https", true)
    assertMatches("pull-request", "request", true)
  }

  func testStripPrefixTrimsWhitespace() {
    XCTAssertEqual("https:// example.com".strip(prefix: "https://"), "example.com")
    XCTAssertEqual("example.com".strip(prefix: "https://"), "example.com")
  }

  func testPluralize() {
    XCTAssertEqual("– 1 open page".pluralize(count: 1), "– 1 open page")
    XCTAssertEqual("– Zero page".pluralize(count: 0), "– Zero pages")
    XCTAssertEqual("– 3 open page".pluralize(count: 3), "– 3 open pages")
  }
}

final class URLExtensionTests: XCTestCase {
  func testSecondLevelDomain() {
    XCTAssertEqual(URL(string: "https://www.example.com")!.secondLevelDomain, "example.com")
    XCTAssertEqual(URL(string: "https://example.com")!.secondLevelDomain, "example.com")
    XCTAssertEqual(URL(string: "https://a.b.example.com")!.secondLevelDomain, "example.com")
    XCTAssertEqual(URL(string: "https://www.bbc.co.uk")!.secondLevelDomain, "bbc.co.uk")
    XCTAssertEqual(URL(string: "https://www.open.ac.uk")!.secondLevelDomain, "open.ac.uk")
    XCTAssertNil(URL(string: "file:///path/to/file")!.secondLevelDomain)
  }

  func testWebsiteName() {
    XCTAssertEqual(URL(string: "https://www.example.com")!.websiteName, "example")
    XCTAssertEqual(URL(string: "https://www.bbc.co.uk")!.websiteName, "bbc")
    XCTAssertEqual(URL(string: "https://192.168.1.1")!.websiteName, "192.168.1.1")
    XCTAssertEqual(URL(string: "https://localhost")!.websiteName, "localhost")
  }

  func testIsWebsite() {
    XCTAssertTrue(URL.isWebsite("https://example.com"))
    XCTAssertTrue(URL.isWebsite("http://example.com/path"))
    XCTAssertTrue(URL.isWebsite("example.com"))
    XCTAssertTrue(URL.isWebsite("example.com/some/path"))
    XCTAssertTrue(URL.isWebsite("192.168.1.1"))
    XCTAssertTrue(URL.isWebsite("localhost:3000"), "has a scheme-like prefix")
    XCTAssertFalse(URL.isWebsite("hello"))
    XCTAssertFalse(URL.isWebsite("search query"))
    XCTAssertFalse(URL.isWebsite("example.fake"))
  }

  /// `127.0.0.1:8765/find/many.html` is an address, not a Google search, and `tab127.0.0.1:8765/…` doesn't load as a
  /// `tab127.0.0.1:` scheme (a blank page).
  func testHostWithPortIsAWebsite() {
    for text in ["127.0.0.1:8765/find/many.html", "127.0.0.1:8765", "localhost:8765/a?b#c", "example.com:8080",
                 "dew-e2e-does-not-exist.invalid:8765/a", "[::1]:8080/a", "LOCALHOST:3000"] {
      XCTAssertTrue(URL.isHostWithPort(text), text)
      XCTAssertTrue(URL.isWebsite(text), text)
    }
    for text in ["tel:5551234", "tel:911", "foo:bar", "example.com", "127.0.0.1", "example.com:http", "a b.com:80", ".com:80",
                 "example.com:123456"] {
      XCTAssertFalse(URL.isHostWithPort(text), text)
    }
    XCTAssertFalse(URL.isWebsite("hello world:80"))
  }

  /// A host ending in a number is an IPv4 address or nothing (Chromium refuses `http://tab127.0.0.1:8765/`): no Go to,
  /// and not a `tab127.0.0.1:` scheme either.
  func testAHostEndingInANumberMustBeAnIPAddress() {
    for text in ["tab127.0.0.1:8765/find/many.html", "1.2.3.4.5:80", "example.123:80", "10.1:80"] {
      XCTAssertFalse(URL.isHostWithPort(text), text)
      XCTAssertFalse(URL.isWebsite(text), text)
    }
  }

  /// Times and ratios are searched (shorthand IPv4 such as `10` or `1.5` isn't an address).
  func testTimesAndRatiosAreSearched() {
    for text in ["10:30", "12:00", "23:59", "0:00", "16:9", "1:1", "3:16", "1.5:1", "0x10:80"] {
      XCTAssertFalse(URL.isHostWithPort(text), text)
      XCTAssertFalse(URL.isWebsite(text), text)
      XCTAssertEqual(SearchNavigation.url(for: text, engine: .google, forceSearch: false)?.host, "www.google.com", text)
    }
  }

  /// `host:port/` isn't a local path used as typed (as a scheme it would load a blank page).
  func testHostWithPortAndASlashIsntALocalPath() {
    XCTAssertFalse(URL.isLocalPath("tab127.0.0.1:8765/"))
    XCTAssertTrue(URL.isLocalPath("file:///Users/"))
    XCTAssertEqual(SearchNavigation.url(for: "tab127.0.0.1:8765/", engine: .google, forceSearch: false)?.host, "www.google.com")
  }

  func testFaviconServiceURL() {
    XCTAssertEqual(FaviconURL.forPage(URL(string: "https://docs.google.com/a")!)?.absoluteString, "https://www.google.com/favicon.ico")
    XCTAssertEqual(FaviconURL.forPage(URL(string: "https://www.github.com/x")!)?.absoluteString,
                   "https://www.google.com/s2/favicons?sz=64&domain=github.com")
  }

  func testCountryCodeFromTimeZone() {
    XCTAssertEqual(GoogleCountryCode.forTimeZone("Europe/Paris"), "fr")
    XCTAssertEqual(GoogleCountryCode.forTimeZone("Nowhere/Unknown"), "us")
  }
}

/// URL rules for typed text.
final class SearchNavigationTests: XCTestCase {
  func testWebsitesGetAScheme() {
    XCTAssertEqual(SearchNavigation.url(for: "example.com", engine: .google, forceSearch: false)?.absoluteString, "http://example.com")
    XCTAssertEqual(SearchNavigation.url(for: "https://example.com/a", engine: .google, forceSearch: false)?.absoluteString, "https://example.com/a")
    XCTAssertEqual(SearchNavigation.url(for: "localhost:3000", engine: .google, forceSearch: false)?.absoluteString, "http://localhost:3000")
  }

  func testHostWithPortGetsAScheme() {
    for (typed, url) in [("127.0.0.1:8765/find/many.html", "http://127.0.0.1:8765/find/many.html"),
                         ("example.com:8080/a", "http://example.com:8080/a"),
                         ("http://127.0.0.1:8765/a", "http://127.0.0.1:8765/a")] {
      let loaded = SearchNavigation.url(for: typed, engine: .google, forceSearch: false)
      XCTAssertEqual(loaded?.absoluteString, url, typed)
    }
    XCTAssertEqual(SearchNavigation.url(for: "tab127.0.0.1:8765/a", engine: .google, forceSearch: false)?.host, "www.google.com",
                   "not an address: searched, not loaded as a tab127.0.0.1: scheme")
  }

  func testQueriesUseTheEngineTemplate() {
    XCTAssertEqual(SearchNavigation.url(for: "swift & c++", engine: .google, forceSearch: false)?.absoluteString,
                   "https://www.google.com/search?q=swift%20%26%20c%2B%2B")
    XCTAssertEqual(SearchNavigation.url(for: "example.com", engine: .duckDuckGo, forceSearch: true)?.absoluteString,
                   "https://duckduckgo.com/?q=example.com")
  }

  func testLocalPathsEndingInSlashAreUsedAsIs() {
    XCTAssertEqual(SearchNavigation.url(for: "file:///Users/", engine: .google, forceSearch: false)?.absoluteString, "file:///Users/")
  }
}
