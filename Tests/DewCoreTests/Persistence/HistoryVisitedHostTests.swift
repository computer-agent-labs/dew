import XCTest
@testable import DewCore

/// `HistoryStore.visitedHost`: Dew Agent's site card draws a favicon only for a site visited before the chat began.
final class HistoryVisitedHostTests: XCTestCase {
  private func store(_ visits: [(String, TimeInterval)]) async throws -> HistoryStore {
    let store = HistoryStore(database: try AppDatabase.inMemory())
    for (url, time) in visits {
      try await store.recordVisit(.init(url: URL(string: url)!, title: "Page", visitTime: Date(timeIntervalSince1970: time)))
    }
    return store
  }

  func testAVisitBeforeTheDateCountsWithOrWithoutWwwOverEitherScheme() async throws {
    let history = try await store([("https://www.github.com/me", 10), ("http://news.example", 10), ("https://late.example/a", 50)])
    let before = Date(timeIntervalSince1970: 20)
    var github = try await history.visitedHost("github.com", before: before)
    XCTAssertTrue(github, "www. is the same site")
    github = try await history.visitedHost("GitHub.com", before: before)
    XCTAssertTrue(github)
    let news = try await history.visitedHost("news.example", before: before)
    XCTAssertTrue(news, "http, no path")
    let late = try await history.visitedHost("late.example", before: before)
    XCTAssertFalse(late, "a visit from after the chat began may be Dew Agent's own")
  }

  func testALookAlikeIsntTheSite() async throws {
    let history = try await store([("https://github.com.evil.io/login", 10), ("https://githubb.com/", 10), ("https://docs.github.com/x", 10),
                                   ("https://evil.io/?u=https://github.com/", 10), ("https://my_site.example/", 10)])
    let before = Date(timeIntervalSince1970: 20)
    let github = try await history.visitedHost("github.com", before: before)
    XCTAssertFalse(github, "github.com.evil.io, githubb.com, docs.github.com and an address quoting it aren't github.com")
    let wildcard = try await history.visitedHost("myxsite.example", before: before)
    XCTAssertFalse(wildcard, "an underscore isn't a wildcard")
    let underscore = try await history.visitedHost("my_site.example", before: before)
    XCTAssertTrue(underscore)
  }

  func testAVisitOnAPortCountsButAPasswordBeforeAnotherSiteDoesnt() async throws {
    let history = try await store([("http://127.0.0.1:8123/dew-agent/page.html", 10), ("https://github.com:x@evil.io/", 10),
                                   ("http://dev.example:3000", 10), ("http://late.example:8080/", 50)])
    let before = Date(timeIntervalSince1970: 20)
    let local = try await history.visitedHost("127.0.0.1", before: before)
    XCTAssertTrue(local, "the same host on a port")
    let bare = try await history.visitedHost("dev.example", before: before)
    XCTAssertTrue(bare, "a port and no path")
    let github = try await history.visitedHost("github.com", before: before)
    XCTAssertFalse(github, "github.com:x@ is a user name and password for evil.io")
    let late = try await history.visitedHost("late.example", before: before)
    XCTAssertFalse(late, "after the chat began")
  }

  func testAnIPv6HostNeverCountsAsKnown() async throws {
    let history = try await store([("http://[::1]:3000/", 10), ("http://[::1]/notes", 10)])
    let before = Date(timeIntervalSince1970: 20)
    let host = try XCTUnwrap(URL(string: "http://[::1]:3000/a")?.host(percentEncoded: false))
    XCTAssertEqual(host, "::1", "the toolbox's host has no brackets")
    let known = try await history.visitedHost(host, before: before)
    XCTAssertFalse(known, "the history's addresses are bracketed: no match, so the card draws the globe")
    let loopback = try await history.visitedHost("127.0.0.1", before: before)
    XCTAssertFalse(loopback, "nor another loopback")
  }
}
