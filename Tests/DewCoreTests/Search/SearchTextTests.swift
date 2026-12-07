import XCTest
@testable import DewCore

/// String matching and URL extensions (+ `SearchTokens` parity).
final class StringMatchesTests: XCTestCase {
  private func terms(_ query: String) -> [Substring] { query.split(separator: " ") }

  func testMatchesTable() {
    let rows: [(rule: String, subject: String, query: String, matches: Bool)] = [
      ("empty search terms always match", "anything", "", true),
      ("empty search terms always match", "", "", true),
      ("a single term is a prefix match", "github.com", "github", true),
      ("a single term is a prefix match", "github.com", "git", true),
      ("a single term is a prefix match", "github.com", "lab", false),
      ("www is dropped from the subject", "www.github.com", "github", true),
      ("www is dropped from the subject", "www.github.com", "www", false),
      ("all but the last term must match exactly", "google.com", "google com", true),
      ("all but the last term must match exactly", "google.com", "google co", true),
      ("all but the last term must match exactly", "google.com", "goo com", false),
      ("all but the last term must match exactly", "github.com", "github issues", false),
      ("the subject splits on delimiters", "docs.google.com", "docs", true),
      ("the subject splits on delimiters", "github.com/user/repo", "repo", true),
      ("the subject splits on delimiters", "https://example.com", "https", true),
      ("the subject splits on delimiters", "pull-request", "request", true),
    ]
    for row in rows {
      let label = "\(row.rule): \"\(row.subject)\" ~ \"\(row.query)\""
      XCTAssertEqual(row.subject.matches(searchTerms: terms(row.query)), row.matches, "String.matches, \(label)")
      XCTAssertEqual(SearchTokens(row.subject).matches(terms(row.query)), row.matches, "SearchTokens parity, \(label)")
    }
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

  /// Local and reserved names open as addresses, as in Chrome's omnibox: an mDNS `.local` host ("mars.local", searched
  /// before), `.test`, `.internal`, a `.localhost` subdomain, and a bracketed IPv6 literal. A name with an unknown
  /// suffix ("printer.lan"), `.example` (tests' made-up names) and a single word stay searches.
  func testLocalAndReservedNamesAreWebsites() {
    let rows = [("mars.local", "http://mars.local"), ("My-Mac.LOCAL/files", "http://My-Mac.LOCAL/files"),
                ("app.test", "http://app.test"),
                ("grafana.corp.internal/d/1", "http://grafana.corp.internal/d/1"), ("api.localhost", "http://api.localhost"),
                ("[::1]", "http://[::1]"), ("[::1]/a", "http://[::1]/a")]
    for (text, address) in rows {
      XCTAssertTrue(URL.isWebsite(text), text)
      XCTAssertEqual(SearchNavigation.url(for: text, engine: .google, forceSearch: false)?.absoluteString, address, text)
    }
    // Text, not a host: a leading dot or an empty label (".env.local" is a file people search for), a name or IPv4 in
    // brackets (only IPv6 goes there).
    for text in ["local", ".local", "mars", "printer.lan", "site.example", "mars local", "[nope]", ".env.local",
                 ".gitignore.test", "a..local", "[1.2.3.4]", "[localhost]", "[localhost]:80"] {
      XCTAssertFalse(URL.isWebsite(text), text)
    }
    XCTAssertTrue(URL.isWebsite("example.com."), "a trailing dot is still a host")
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

  /// A word and a colon isn't an address unless something opens it: "site:reddit.com" and "re: lunch" were Go to rows that
  /// led the list, and Enter opened a blank page (Chromium found no app for `site:` and did nothing). Addresses with "://",
  /// the browser's own schemes, and schemes an app opens still go.
  func testAWordBeforeAColonIsSearchedUnlessSomethingOpensIt() {
    // No app opens these words here, whatever this Mac has installed.
    URL.appOpensScheme = { _ in false }
    defer { URL.appOpensScheme = URL.launchServicesOpensScheme }
    for text in ["site:reddit.com", "define:serendipity", "re: lunch on friday", "note: buy milk", "TODO:fix", "foo:bar",
                 "mailto: someone"] {
      XCTAssertFalse(URL.isWebsite(text), text)
      XCTAssertEqual(SearchNavigation.url(for: text, engine: .google, forceSearch: false)?.host, "www.google.com", text)
    }
    for text in ["mailto:someone@example.com", "about:blank", "javascript:void(0)", "data:text/plain,hi", "view-source:https://example.com",
                 "dew://settings", "file:///Users/me/a.pdf", "zoommtg://zoom.us/join?confno=1", "http://example.com/a b"] {
      XCTAssertTrue(URL.isWebsite(text), text)
    }
    // A scheme an app on this Mac opens (Spotify's, Slack's) is an address: its page offers to open the app.
    URL.appOpensScheme = { $0 == "spotify" }
    XCTAssertTrue(URL.isWebsite("spotify:track:6rqhFgbbKwnb9MLmUQDhG6"))
    XCTAssertFalse(URL.isWebsite("site:reddit.com"))
  }

  /// Hosts as people type them: an uppercase top-level domain ("Example.COM", a signature's "Dew.APP") and letters beyond
  /// ASCII ("münchen.de") are addresses (both searched Google).
  func testUppercaseAndInternationalHostsAreWebsites() {
    let rows = [("Example.COM", "http://Example.COM"), ("EXAMPLE.COM/Path", "http://EXAMPLE.COM/Path"),
                ("münchen.de", "http://xn--mnchen-3ya.de"), ("bücher.de/kontakt", "http://xn--bcher-kva.de/kontakt"),
                ("café.fr", "http://xn--caf-dma.fr")]
    for (text, address) in rows {
      XCTAssertTrue(URL.isWebsite(text), text)
      XCTAssertEqual(SearchNavigation.url(for: text, engine: .google, forceSearch: false)?.absoluteString, address, text)
    }
    XCTAssertFalse(URL.isWebsite("über.fake"))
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
    // A local name or an IP address isn't sent to Google (a Go to row's icon asks for this).
    for page in ["https://mars.local", "http://shop.test/a", "http://grafana.corp.internal", "http://api.localhost:3000",
                 "http://localhost:3000", "http://192.168.1.5/admin", "http://[::1]:8080/"] {
      XCTAssertNil(FaviconURL.forPage(URL(string: page)!), page)
    }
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

  /// Spaces and line breaks around a pasted or typed address: it's still the address ("example.com " searched Google).
  func testAnAddressWithSpaceAroundItGoesThere() {
    for (typed, url) in [("example.com ", "http://example.com"), ("  https://example.com/a\n", "https://example.com/a"),
                         ("\tlocalhost:3000 ", "http://localhost:3000")] {
      XCTAssertEqual(SearchNavigation.url(for: typed, engine: .google, forceSearch: false)?.absoluteString, url, typed)
    }
  }

  func testLocalPathsEndingInSlashAreUsedAsIs() {
    XCTAssertEqual(SearchNavigation.url(for: "file:///Users/", engine: .google, forceSearch: false)?.absoluteString, "file:///Users/")
  }
}
