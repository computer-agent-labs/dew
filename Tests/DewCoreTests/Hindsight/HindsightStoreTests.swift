import XCTest
import CryptoKit
import GRDB
@testable import DewCore

/// Hindsight's store: keeping, searching, forgetting, and what's on disk.
final class HindsightStoreTests: XCTestCase {
  private let day: TimeInterval = 86_400
  private let start = Date(timeIntervalSince1970: 1_800_000_000)
  private var calendar: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
  }()

  private func makeStore() throws -> HindsightStore {
    try HindsightStore(database: try HindsightDatabase.inMemory())
  }

  private func temporaryFile() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("hindsight-\(UUID().uuidString).sqlite")
    addTeardownBlock { HindsightDatabase.files(at: url).forEach { try? FileManager.default.removeItem(at: $0) } }
    return url
  }

  /// The tests of what's on disk need the build's SQLite to be SQLCipher (the app's is: GRDB on SQLCipher).
  private func requireSQLCipher() throws {
    try XCTSkipUnless(HindsightDatabase.isEncrypting, "this build's SQLite isn't SQLCipher")
  }

  private func page(_ url: String, _ title: String, _ text: String, at offset: TimeInterval = 0) -> HindsightPage {
    HindsightPage(url: URL(string: url)!, title: title, text: text, capturedAt: start.addingTimeInterval(offset))
  }

  private let bread = "Sourdough hydration is the ratio of water to flour. A 75% hydration dough is wetter and opens up the crumb."
  private let hotel = "The Lisbon hotel near Alfama has a rooftop pool. Breakfast is included and check-in is at three."

  func testFindsAPageByAWordInItsText() async throws {
    let store = try makeStore()
    try await store.keep(page("https://bread.example/hydration", "Bread basics", bread), calendar: calendar)
    try await store.keep(page("https://travel.example/lisbon", "Where to stay", hotel), calendar: calendar)
    let hits = try await store.search(HindsightSearch("hydration"), now: start)
    XCTAssertEqual(hits.map(\.url.host), ["bread.example"])
    XCTAssertTrue(hits[0].snippet.contains("hydration"), hits[0].snippet)
    XCTAssertEqual(hits[0].title, "Bread basics")
  }

  func testEveryWordMustMatchAndCaseAndAccentsDoNot() async throws {
    let store = try makeStore()
    try await store.keep(page("https://cafe.example", "Café Lisboa", "The best café in Lisbon serves pastéis de nata."), calendar: calendar)
    let both = try await store.search(HindsightSearch("CAFE pasteis "), now: start)
    XCTAssertEqual(both.count, 1)
    let notAll = try await store.search(HindsightSearch("cafe porto "), now: start)
    XCTAssertEqual(notAll.count, 0)
  }

  func testAnyWordFillsInAfterThePagesWithEveryWord() async throws {
    let store = try makeStore()
    try await store.keep(page("https://bread.example/hydration", "Bread basics", bread), calendar: calendar)
    try await store.keep(page("https://travel.example/lisbon", "Where to stay", hotel), calendar: calendar)
    try await store.keep(page("https://flour.example", "Flour types", "Stronger flour takes up more water, so the dough feels drier."),
                         calendar: calendar)
    // A question in the person's own words: no page has every word.
    let question = "how much water does the dough need "
    let strict = try await store.search(HindsightSearch(question), now: start)
    XCTAssertTrue(strict.isEmpty, "every word, as before")
    let loose = try await store.search(HindsightSearch(question, anyWord: true), now: start)
    XCTAssertEqual(Set(loose.map(\.url.host)), ["bread.example", "flour.example"], "pages with the words that say something")
    XCTAssertTrue(loose.allSatisfy { !$0.matchesAllWords })
    XCTAssertFalse(loose.contains { $0.url.host == "travel.example" }, "\"the\", \"does\", \"how\" alone don't find a page")
    // Every word first, the rest after, each page once.
    let both = try await store.search(HindsightSearch("hydration dough ", anyWord: true), now: start)
    XCTAssertEqual(both.map(\.url.host), ["bread.example", "flour.example"])
    XCTAssertEqual(both.map(\.matchesAllWords), [true, false])
    // One word: nothing to fall back on.
    let one = try await store.search(HindsightSearch("porto ", anyWord: true), now: start)
    XCTAssertTrue(one.isEmpty)
    // Only common words: nothing.
    let common = try await store.search(HindsightSearch("what is the ", anyWord: true), now: start)
    XCTAssertTrue(common.isEmpty)
  }

  /// The any-word fallback's cost on a large store. Opt-in: HINDSIGHT_PERF=1 (keeping 2,000 pages
  /// takes a while). Prints the times; fails only past 50 ms a search.
  func testAnyWordSearchTimeOnALargeStore() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["HINDSIGHT_PERF"] == "1", "set HINDSIGHT_PERF=1")
    let store = try makeStore()
    var rng = SystemRandomNumberGenerator()
    let vocabulary = (0..<4000).map { i in "w\(String(i, radix: 36))x" } + ["water", "dough", "flour", "hydration", "sourdough", "bread"]
    for i in 0..<2000 {
      let text = (0..<400).map { _ in vocabulary.randomElement(using: &rng)! }.joined(separator: " ")
      try await store.keep(page("https://site\(i % 50).example/\(i)", "Page \(i)", text, at: Double(i) * 60), calendar: calendar)
    }
    var times: [Double] = []
    for query in ["how much water does the dough need ", "sourdough hydration chart for beginners ", "bread flour water salt ratio "] {
      for anyWord in [false, true] {
        let start = Date()
        _ = try await store.search(HindsightSearch(query, limit: 3, anyWord: anyWord), now: start)
        let ms = Date().timeIntervalSince(start) * 1000
        times.append(ms)
        print("hindsight search, 2,000 pages, anyWord \(anyWord): \(String(format: "%.2f", ms)) ms — \(query)")
      }
    }
    XCTAssertLessThan(times.max() ?? 0, 50)
  }

  func testAnyWordKeepsTheTimeAndSiteFilters() async throws {
    let store = try makeStore()
    try await store.keep(page("https://bread.example/a", "A", bread), calendar: calendar)
    try await store.keep(page("https://other.example/b", "B", bread, at: 10 * day), calendar: calendar)
    let hits = try await store.search(HindsightSearch("water dough rooftop ", until: start.addingTimeInterval(day), anyWord: true), now: start)
    XCTAssertEqual(hits.map(\.url.host), ["bread.example"])
    let sites = try await store.search(HindsightSearch("water dough rooftop ", sites: ["other.example"], anyWord: true), now: start)
    XCTAssertEqual(sites.map(\.url.host), ["other.example"])
  }

  func testThePhraseKeepsItsOrder() async throws {
    let store = try makeStore()
    try await store.keep(page("https://a.example", "A", "strong opinions, weakly held is a motto people repeat"), calendar: calendar)
    try await store.keep(page("https://b.example", "B", "held weakly, strong opinions are rare in this text and opinions"), calendar: calendar)
    let hits = try await store.search(HindsightSearch("\"strong opinions weakly held\""), now: start)
    XCTAssertEqual(hits.map(\.url.host), ["a.example"])
  }

  func testTheWordBeingTypedMatchesItsBeginning() async throws {
    let store = try makeStore()
    try await store.keep(page("https://bread.example", "Bread", bread), calendar: calendar)
    let short = try await store.search(HindsightSearch("hydr"), now: start)
    XCTAssertEqual(short.count, 1, "a beginning the index holds")
    let long = try await store.search(HindsightSearch("hydrati"), now: start)
    XCTAssertEqual(long.count, 1, "longer than the beginnings' table holds: a prefix of the words")
    let wrong = try await store.search(HindsightSearch("hydraulic"), now: start)
    XCTAssertEqual(wrong.count, 0)
    let withWord = try await store.search(HindsightSearch("ratio flo"), now: start)
    XCTAssertEqual(withWord.count, 1)
  }

  func testTheTitleCounts() async throws {
    let store = try makeStore()
    try await store.keep(page("https://a.example", "Kayak trips", "An article about rivers and boats."), calendar: calendar)
    let hits = try await store.search(HindsightSearch("kayak "), now: start)
    XCTAssertEqual(hits.count, 1)
  }

  func testOnePagePerAddressTheSameDayTheTextChanged() async throws {
    let store = try makeStore()
    try await store.keep(page("https://a.example", "A", bread), calendar: calendar)
    let again = try await store.keep(page("https://a.example", "A", bread + " More text about flour.", at: 3600), calendar: calendar)
    XCTAssertEqual(again, .replaced)
    let same = try await store.keep(page("https://a.example", "A", bread + " More text about flour.", at: 7200), calendar: calendar)
    XCTAssertEqual(same, .unchanged)
    let stats = try await store.stats()
    XCTAssertEqual(stats.versions, 1)
    let nextDay = try await store.keep(page("https://a.example", "A", bread + " Even more.", at: day), calendar: calendar)
    XCTAssertEqual(nextDay, .added)
    let after = try await store.stats()
    XCTAssertEqual(after.pages, 1)
    XCTAssertEqual(after.versions, 2)
    let hits = try await store.search(HindsightSearch("flour"), now: start.addingTimeInterval(day))
    XCTAssertEqual(hits.count, 1, "one result per address")
    let replaced = try await store.search(HindsightSearch("crumb"), now: start)
    XCTAssertEqual(replaced.count, 1, "the replaced version's words are in the index once")
  }

  func testFiltersByTimeAndSite() async throws {
    let store = try makeStore()
    try await store.keep(page("https://docs.bread.example/a", "A", bread), calendar: calendar)
    try await store.keep(page("https://other.example/b", "B", bread, at: 10 * day), calendar: calendar)
    let late = try await store.search(HindsightSearch("flour", from: start.addingTimeInterval(day)), now: start)
    XCTAssertEqual(late.map(\.url.host), ["other.example"])
    let early = try await store.search(HindsightSearch("flour", until: start.addingTimeInterval(day)), now: start)
    XCTAssertEqual(early.map(\.url.host), ["docs.bread.example"])
    let site = try await store.search(HindsightSearch("flour", sites: ["bread.example"]), now: start)
    XCTAssertEqual(site.map(\.url.host), ["docs.bread.example"], "a site is its registrable domain")
  }

  /// Top-K search queries (partial, multi-word AND, and any-word OR) must match a naive full join on ordering,
  /// deduplication, filters, and tie-breaking by `capturedAt DESC` even when timestamps are non-monotonic or many rows
  /// share an identical bm25 score at the cutoff boundary.
  func testSearchOrderingAndTieBreakingMatchesFullScan() async throws {
    let database = try HindsightDatabase.inMemory()
    let store = try HindsightStore(database: database)
    // Unrelated filler pages so `tiedword` has a realistic positive IDF (otherwise 28/30 docs match and bm25 is ~0).
    for i in 0..<80 {
      try await store.keep(page("https://filler.example/p/\(i)", "Filler \(i)", "unrelated archive note \(i)", at: TimeInterval(i) * 60), calendar: calendar)
    }
    // 25 identical-length pages that all tie on bm25 for "tiedword", with non-monotonic timestamps (oldest rowid has
    // a newer timestamp than some higher rowids) and three sites.
    let offsets: [TimeInterval] = [
      10, 5, 14, 7, 18, 6, 20, 9, 16, 4,
      23, 8, 12, 7.5, 22, 4.5, 17, 11, 15, 8.5,
      25, 6.5, 19, 9.5, 13,
    ]
    for (i, offset) in offsets.enumerated() {
      let site = ["alpha.example", "beta.example", "gamma.example"][i % 3]
      let unique = "marker\(String(format: "%02d", i))"
      let body = "tiedword hydration sourdough flour dough water \(unique)"
      try await store.keep(page("https://\(site)/tied/\(i)", "Common Title", body, at: offset * day), calendar: calendar)
    }
    // 3 strictly better pages for "tiedword" (in title and repeated in body), with earlier timestamps than the newest
    // tied rows, so bm25 must put them first and the remaining slots must be the newest tied rows by capturedAt DESC.
    for i in 0..<3 {
      let body = "tiedword tiedword tiedword hydration sourdough \(i)"
      try await store.keep(page("https://alpha.example/best/\(i)", "Tiedword Guide", body, at: TimeInterval(i + 1) * day), calendar: calendar)
    }
    // Two versions of the same URL on different days: dedup keeps one hit per address.
    try await store.keep(page("https://beta.example/dup", "Hydration Notes", "hydration water flour v1", at: 10.25 * day), calendar: calendar)
    try await store.keep(page("https://beta.example/dup", "Hydration Notes", "hydration water flour dough v2", at: 30 * day), calendar: calendar)

    // Compare raw SQL rows from the optimized statement against a direct join reference for each query shape.
    struct RowKey: Equatable { let id: Int64; let capturedAt: Date; let rank: Double }
    func fetch(_ sql: String, _ arguments: StatementArguments) async throws -> [RowKey] {
      try await database.writer.read { db in
        try Row.fetchAll(db, sql: sql, arguments: arguments).map {
          RowKey(id: $0["id"], capturedAt: $0["capturedAt"], rank: $0["rank"])
        }
      }
    }
    func naiveSQL(_ search: HindsightSearch, anyWord: Bool) -> (String, StatementArguments) {
      let query = HindsightWords.query(search.text)
      var filters: [String] = []
      var args: [any DatabaseValueConvertible] = []
      var sql: String
      if anyWord {
        sql = """
          SELECT c.id, c.capturedAt, bm25(captureWords, 4.0, 1.0) AS rank
          FROM captureWords JOIN capture c ON c.id = captureWords.rowid WHERE captureWords MATCH ?
          """
        args.append(HindsightStore.anyWordTerms(query).joined(separator: " OR "))
      } else {
        let terms = query.phrases.map { HindsightStore.term($0.joined(separator: " ")) } + query.words.map(HindsightStore.term)
        let partialSQL: (String, [any DatabaseValueConvertible])? = query.partial.map { word in
          if word.count <= HindsightWords.prefixMaximum {
            return ("(c.id IN (SELECT rowid FROM capturePrefixes WHERE capturePrefixes MATCH ?) OR c.id IN (SELECT rowid FROM captureWords WHERE captureWords MATCH ?))",
                    [HindsightStore.term(word), HindsightStore.term(word)])
          }
          return ("c.id IN (SELECT rowid FROM captureWords WHERE captureWords MATCH ?)", [HindsightStore.term(word) + "*"])
        }
        if terms.isEmpty, let partialSQL {
          sql = "SELECT c.id, c.capturedAt, 0.0 AS rank FROM capture c WHERE " + partialSQL.0
          args += partialSQL.1
        } else {
          sql = """
            SELECT c.id, c.capturedAt, bm25(captureWords, 4.0, 1.0) AS rank
            FROM captureWords JOIN capture c ON c.id = captureWords.rowid WHERE captureWords MATCH ?
            """
          args.append(terms.joined(separator: " AND "))
          if let partialSQL { filters.append(partialSQL.0); args += partialSQL.1 }
        }
      }
      if let from = search.from { filters.append("c.capturedAt >= ?"); args.append(from) }
      if let until = search.until { filters.append("c.capturedAt <= ?"); args.append(until) }
      if !search.sites.isEmpty {
        filters.append("c.site IN (\(search.sites.map { _ in "?" }.joined(separator: ",")))")
        args += search.sites.map { $0.lowercased() }
      }
      if !filters.isEmpty { sql += " AND " + filters.joined(separator: " AND ") }
      sql += " ORDER BY rank, c.capturedAt DESC LIMIT ?"
      args.append(search.limit * 4)
      return (sql, StatementArguments(args))
    }

    let from = start.addingTimeInterval(8 * day)
    let until = start.addingTimeInterval(22 * day)
    let cases: [HindsightSearch] = [
      HindsightSearch("hydr", limit: 2),
      HindsightSearch("hydr", from: from, until: until, sites: ["alpha.example", "beta.example"], limit: 2),
      HindsightSearch("hydrati", limit: 2),
      HindsightSearch("hydrati", from: from, until: until, sites: ["beta.example"], limit: 2),
      HindsightSearch("zzzz", limit: 2),
      HindsightSearch("tiedword ", limit: 2),  // 3 better + 25 tied, limit*4 = 8 crosses the tie boundary
      HindsightSearch("tiedword ", from: from, until: until, sites: ["alpha.example", "gamma.example"], limit: 2),
      HindsightSearch("water hydr", limit: 2),
      HindsightSearch("water hydrati", limit: 2),
      HindsightSearch("water dough ", limit: 2),
      HindsightSearch("water dough ", limit: 20),  // fewer matching rows than limit*4
      HindsightSearch("tiedword nonexistent ", limit: 2, anyWord: true),
      HindsightSearch("tiedword nonexistent ", from: from, until: until, sites: ["alpha.example", "beta.example"], limit: 2, anyWord: true),
    ]
    for search in cases {
      let query = HindsightWords.query(search.text)
      let optimized = try XCTUnwrap(HindsightStore.primarySearchQuery(search, query: query))
      let (refSQL, refArgs) = naiveSQL(search, anyWord: false)
      let got = try await fetch(optimized.sql, optimized.arguments)
      let expected = try await fetch(refSQL, refArgs)
      XCTAssertEqual(got, expected, "primary mismatch for \(search.text) sites=\(search.sites)")

      if let fallback = HindsightStore.anyWordSearchQuery(search, query: query) {
        let (anyRefSQL, anyRefArgs) = naiveSQL(search, anyWord: true)
        let gotAny = try await fetch(fallback.sql, fallback.arguments)
        let expectedAny = try await fetch(anyRefSQL, anyRefArgs)
        XCTAssertEqual(gotAny, expectedAny, "anyWord mismatch for \(search.text) sites=\(search.sites)")
      }
    }

    // End-to-end search check on the tie boundary and dedup.
    let now = start.addingTimeInterval(35 * day)
    let partialHits = try await store.search(HindsightSearch("hydr", limit: 3), now: now)
    XCTAssertEqual(partialHits.map(\.url.absoluteString), [
      "https://beta.example/dup",
      "https://gamma.example/tied/20",
      "https://beta.example/tied/10",
    ], "partial search returns newest captures first, deduplicated by address")

    let tiedHits = try await store.search(HindsightSearch("tiedword ", limit: 5), now: now)
    XCTAssertEqual(tiedHits.count, 5)
    XCTAssertEqual(Set(tiedHits.prefix(3).map(\.url.path)), ["/best/0", "/best/1", "/best/2"],
                   "strictly higher bm25 hits come before tied rows")
    XCTAssertEqual(tiedHits.dropFirst(3).map(\.url.path), ["/tied/20", "/tied/10"],
                   "tied rows break ties by capturedAt DESC")

    let anyHits = try await store.search(HindsightSearch("tiedword nonexistent ", limit: 5, anyWord: true), now: now)
    XCTAssertEqual(anyHits.count, 5)
    XCTAssertTrue(anyHits.allSatisfy { !$0.matchesAllWords })
    XCTAssertEqual(Set(anyHits.prefix(3).map(\.url.path)), ["/best/0", "/best/1", "/best/2"])
  }

  /// Deterministic query-plan and bytecode guard: `capture.content` must never be read inside an FTS5 scan loop,
  /// `capture` must never be table-scanned or probed per-rowid into FTS5 (`=M`), and `capture` rows are fetched only
  /// by primary key after selecting the top-K rowids.
  func testSearchQueryPlansDeferContentReadUntilTopK() async throws {
    let database = try HindsightDatabase.inMemory()
    let store = try HindsightStore(database: database)
    try await store.keep(page("https://bread.example/1", "Bread", bread), calendar: calendar)
    try await store.keep(page("https://travel.example/2", "Lisbon", hotel, at: day), calendar: calendar)

    let from = start
    let until = start.addingTimeInterval(10 * day)
    let searches: [(String, HindsightSearch, Bool)] = [
      ("partial short", HindsightSearch("hydr", limit: 3), false),
      ("partial short + filters", HindsightSearch("hydr", from: from, until: until, sites: ["bread.example"], limit: 3), false),
      ("partial long", HindsightSearch("hydrati", limit: 3), false),
      ("partial long + filters", HindsightSearch("hydrati", from: from, until: until, sites: ["bread.example"], limit: 3), false),
      ("ranked AND", HindsightSearch("water dough ", limit: 3), false),
      ("ranked AND + short partial", HindsightSearch("water hydr", limit: 3), false),
      ("ranked AND + long partial", HindsightSearch("water hydrati", limit: 3), false),
      ("ranked AND + filters", HindsightSearch("water dough ", from: from, until: until, sites: ["bread.example"], limit: 3), false),
      ("anyWord OR + filters", HindsightSearch("water dough rooftop ", from: from, until: until, sites: ["bread.example"], limit: 3, anyWord: true), true),
    ]

    try await database.writer.read { db in
      let captureRootPage = try XCTUnwrap(Int.fetchOne(db, sql: "SELECT rootpage FROM sqlite_master WHERE type = 'table' AND name = 'capture'"))
      let contentColumn = try XCTUnwrap(
        Row.fetchAll(db, sql: "PRAGMA table_info(capture)").first { ($0["name"] as String?) == "content" }?["cid"] as Int?
      )

      for (label, search, useAnyWord) in searches {
        let query = HindsightWords.query(search.text)
        let statement = try XCTUnwrap(
          useAnyWord
            ? HindsightStore.anyWordSearchQuery(search, query: query)
            : HindsightStore.primarySearchQuery(search, query: query),
          label
        )
        let plan = try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + statement.sql, arguments: statement.arguments)
          .compactMap { $0["detail"] as String? }

        XCTAssertFalse(plan.contains { $0.contains("=M") }, "\(label): FTS5 rowid pushdown in plan: \(plan)")
        let nonCoveringScans = plan.filter { ($0.contains("SCAN c ") || $0.contains("SCAN capture ")) && !$0.contains("USING COVERING INDEX") }
        XCTAssertTrue(nonCoveringScans.isEmpty, "\(label): non-covering scan on capture: \(plan)")
        XCTAssertTrue(plan.contains { $0.contains("SEARCH c USING INTEGER PRIMARY KEY") }, "\(label): expected PK lookup on top rows: \(plan)")

        let vm = try Row.fetchAll(db, sql: "EXPLAIN " + statement.sql, arguments: statement.arguments)
        let captureCursors = Set(vm.compactMap { row -> Int? in
          (row["opcode"] as String?) == "OpenRead" && (row["p2"] as Int?) == captureRootPage ? (row["p1"] as Int?) : nil
        })
        XCTAssertFalse(captureCursors.isEmpty, "\(label): expected capture cursor")

        // Collect all FTS5 VFilter..VNext address ranges and ensure `capture.content` is never read inside them.
        var ftsRanges: [ClosedRange<Int>] = []
        for (index, row) in vm.enumerated() where (row["opcode"] as String?) == "VFilter" {
          let cursor: Int = row["p1"]
          let startAddr: Int = row["addr"]
          if let endRow = vm[(index + 1)...].first(where: { ($0["opcode"] as String?) == "VNext" && ($0["p1"] as Int?) == cursor }) {
            ftsRanges.append(startAddr...(endRow["addr"] as Int))
          }
        }
        for row in vm {
          let opcode: String = row["opcode"]
          let p1: Int = row["p1"]
          if ["Rewind", "Last", "Next", "Prev"].contains(opcode) {
            XCTAssertFalse(captureCursors.contains(p1), "\(label): table scan opcode \(opcode) on capture cursor \(p1)")
          }
          if opcode == "Column", captureCursors.contains(p1), (row["p2"] as Int?) == contentColumn {
            let addr: Int = row["addr"]
            XCTAssertFalse(ftsRanges.contains { $0.contains(addr) }, "\(label): read capture.content inside FTS5 loop at addr \(addr)")
          }
        }
      }
    }
  }

  func testForgetsPagesSitesRangesAndEverything() async throws {
    let store = try makeStore()
    try await store.keep(page("https://a.example/1", "1", bread), calendar: calendar)
    try await store.keep(page("https://a.example/2", "2", bread, at: day), calendar: calendar)
    try await store.keep(page("https://b.example/3", "3", bread, at: 2 * day), calendar: calendar)
    try await store.keep(page("https://c.example/4", "4", bread, at: 3 * day), calendar: calendar)
    try await store.forget(urls: [URL(string: "https://a.example/1")!])
    var hosts = try await store.search(HindsightSearch("flour"), now: start).map(\.url.absoluteString).sorted()
    XCTAssertEqual(hosts, ["https://a.example/2", "https://b.example/3", "https://c.example/4"])
    try await store.forget(sites: ["a.example"])
    try await store.forget(from: start.addingTimeInterval(3 * day), until: nil)
    hosts = try await store.search(HindsightSearch("flour"), now: start).map(\.url.absoluteString)
    XCTAssertEqual(hosts, ["https://b.example/3"])
    try await store.forgetAll()
    let none = try await store.search(HindsightSearch("flour"), now: start)
    XCTAssertTrue(none.isEmpty)
    let stats = try await store.stats()
    XCTAssertEqual(stats.versions, 0)
  }

  func testTheKeepPeriodDeletesOlderTextAtOnce() async throws {
    let store = try makeStore()
    // One page read on three days, its text changed each time: three versions, one page.
    for (n, offset) in [0, 1, 2].enumerated() {
      try await store.keep(page("https://old.example", "Old", bread + " Edit \(n).", at: Double(offset) * day), calendar: calendar)
    }
    try await store.keep(page("https://new.example", "New", bread, at: 200 * day), calendar: calendar)
    let now = start.addingTimeInterval(220 * day)
    var settings = HindsightSettings(isOn: true)
    let year = try await store.count(before: settings.cutoff(now: now, calendar: calendar)!)
    XCTAssertEqual(year, 0, "a year keeps both")
    settings.keepMonths = 3
    let cutoff = settings.cutoff(now: now, calendar: calendar)!
    let older = try await store.count(before: cutoff)
    XCTAssertEqual(older, 1, "Settings' warning counts pages, not each day's version of one")
    let pruned = try await store.prune(before: cutoff)
    XCTAssertEqual(pruned, 3, "every version read before then goes")
    let left = try await store.search(HindsightSearch("flour"), now: now).map(\.url.host)
    XCTAssertEqual(left, ["new.example"])
  }

  func testUndoBringsForgottenPagesBack() async throws {
    let store = try makeStore()
    // Three versions of the page, a day apart, taken a batch of one at a time: every one is kept for Undo.
    let versions = ["quokka", "lantern", "fjord"].map { bread + " " + $0 }
    for (i, text) in versions.enumerated() {
      try await store.keep(page("https://a.example", "A", text, at: TimeInterval(i) * day), calendar: calendar)
    }
    try await store.keep(page("https://b.example", "B", hotel), calendar: calendar)
    await store.setRemovalBatch(1)
    let removed = try await store.forget(urls: [URL(string: "https://a.example")!])
    XCTAssertEqual(removed.count, 3)
    var stats = try await store.stats()
    XCTAssertEqual(stats.versions, 1, "only B left")
    try await store.restore(removed)
    stats = try await store.stats()
    XCTAssertEqual(stats.versions, 4)
    for (word, text) in zip(["quokka", "lantern", "fjord"], versions) {
      let hits = try await store.search(HindsightSearch(word), now: start)
      XCTAssertEqual(hits.count, 1, "\(word): indexed again")
      let page = try await store.read(try XCTUnwrap(hits.first).id)
      XCTAssertEqual(page?.text, text)
    }
  }

  func testKeptSaysWhichVersionsAreStillThere() async throws {
    let store = try makeStore()
    try await store.keep(page("https://a.example", "A", bread), calendar: calendar)
    try await store.keep(page("https://b.example", "B", bread), calendar: calendar)
    let ids = try await store.search(HindsightSearch("hydration"), now: start).map(\.id)
    XCTAssertEqual(ids.count, 2)
    let empty = try await store.kept([])
    XCTAssertEqual(empty, [])
    _ = try await store.forget(urls: [URL(string: "https://a.example")!])
    let kept = try await store.kept(ids + ["gone"])
    XCTAssertEqual(kept.count, 1, "only B, and nothing for an id that never was")
    let title = try await store.read(try XCTUnwrap(kept.first))?.title
    XCTAssertEqual(title, "B")
  }

  func testABuildWithoutSQLCipherWontWriteTheFile() throws {
    try XCTSkipIf(HindsightDatabase.isEncrypting, "this build's SQLite is SQLCipher")
    let url = temporaryFile()
    XCTAssertThrowsError(try HindsightDatabase.open(at: url, keys: .random())) { error in
      XCTAssertEqual(error as? HindsightDatabase.Failure, .notEncrypted)
    }
  }

  func testOnlyItsKeyOpensTheFile() async throws {
    try requireSQLCipher()
    let url = temporaryFile()
    let keys = HindsightKeys.random()
    let store = try HindsightStore(database: try HindsightDatabase.open(at: url, keys: keys))
    try await store.keep(page("https://a.example", "A", bread), calendar: calendar)
    let cipher = try await store.cipherVersion()
    XCTAssertNotNil(cipher)
    XCTAssertThrowsError(try HindsightDatabase.open(at: url, keys: .random())) { error in
      XCTAssertEqual(error as? HindsightDatabase.Failure, .otherKey)
    }
    let again = try HindsightStore(database: try HindsightDatabase.open(at: url, keys: keys))
    let stats = try await again.stats()
    XCTAssertEqual(stats.versions, 1, "its own key opens it, and nothing was lost")
  }

  func testTheFileHoldsNoReadableTextWordsOrAddresses() async throws {
    try requireSQLCipher()
    let url = temporaryFile()
    let database = try HindsightDatabase.open(at: url, keys: .random())
    let store = try HindsightStore(database: database)
    let secret = "Zanzibarcheckpoint quokkalantern"
    try await store.keep(page("https://a.example", "Plain title Marmalade", bread + " " + secret), calendar: calendar)
    func haystack() -> String {
      String(decoding: HindsightDatabase.files(at: url).reduce(Data()) { $0 + ((try? Data(contentsOf: $1)) ?? Data()) }, as: UTF8.self).lowercased()
    }
    let words = ["zanzibarcheckpoint", "quokkalantern", "marmalade", "hydration", "sourdough", "a.example", "sqlite format"]
    for word in words { XCTAssertFalse(haystack().contains(word), "\(word) is in the file or its WAL") }
    try await database.writer.writeWithoutTransaction { db in _ = try db.checkpoint(.truncate) }
    for word in words { XCTAssertFalse(haystack().contains(word), "\(word) is in the file") }
  }

  func testForgottenWordsLeaveTheIndex() async throws {
    let database = try HindsightDatabase.inMemory()
    let store = try HindsightStore(database: database)
    let secret = "Zanzibarcheckpoint quokkalantern marmaladefjord"
    let kept = page("https://forget.example", "Forget me", bread + " " + secret)
    try await store.keep(kept, calendar: calendar)
    try await store.keep(page("https://stays.example", "Stays", hotel), calendar: calendar)
    let words = ["zanzibarcheckpoint", "quokkalantern", "marmaladefjord"]
    func terms(_ table: String) async throws -> Set<String> {
      try await database.writer.write { db in
        try db.execute(sql: "CREATE VIRTUAL TABLE IF NOT EXISTS temp.\(table)Terms USING fts5vocab('main', '\(table)', 'row')")
        return Set(try String.fetchAll(db, sql: "SELECT term FROM temp.\(table)Terms"))
      }
    }
    let before = try await terms("captureWords")
    XCTAssertTrue(words.allSatisfy(before.contains), "the words are in the index while it's kept")
    let beginnings = try await terms("capturePrefixes")
    XCTAssertTrue(beginnings.contains("quokka"), "and their beginnings")

    try await store.forget(urls: [kept.url])
    try await store.compactNow()
    let after = try await terms("captureWords")
    XCTAssertTrue(words.allSatisfy { !after.contains($0) }, "the words left the index")
    let beginningsAfter = try await terms("capturePrefixes")
    XCTAssertFalse(beginningsAfter.contains("quokka"), "and their beginnings")
    let hits = try await store.search(HindsightSearch("alfama"), now: start)
    XCTAssertEqual(hits.count, 1, "what wasn't forgotten is still found")
  }

  /// The index's terms (`fts5vocab`): what's left of the forgotten words once it's tidied.
  private func terms(_ table: String, in database: HindsightDatabase) async throws -> Set<String> {
    try await database.writer.write { db in
      try db.execute(sql: "CREATE VIRTUAL TABLE IF NOT EXISTS temp.\(table)Terms USING fts5vocab('main', '\(table)', 'row')")
      return Set(try String.fetchAll(db, sql: "SELECT term FROM temp.\(table)Terms"))
    }
  }

  /// A store of `count` pages, one a second from `start`, each with its own word (`marker(i)`) and the bread text.
  private func manyPages(_ count: Int) async throws -> (HindsightDatabase, HindsightStore) {
    let database = try HindsightDatabase.inMemory()
    let store = try HindsightStore(database: database)
    for i in 0..<count {
      try await store.keep(page("https://site\(i % 7).example/\(i)", "Page \(i)", bread + " " + marker(i), at: TimeInterval(i)), calendar: calendar)
    }
    return (database, store)
  }

  private func marker(_ i: Int) -> String { "quokka" + String(i, radix: 26).map { String(UnicodeScalar(UInt8(97 + Int(String($0), radix: 26)!))) }.joined() }

  final class Batches: @unchecked Sendable {
    private let lock = NSLock()
    private var sizes: [Int] = []
    var all: [Int] { lock.withLock { sizes } }
    func add(_ size: Int) { lock.withLock { sizes.append(size) } }
  }

  func testClearingALargeStoreGoesInBoundedBatchesAndLeavesNothingIndexed() async throws {
    let (database, store) = try await manyPages(1_000)
    let batches = Batches()
    await store.setRemovalBatch(64) { batches.add($0) }

    // Clear history since a time: only what was read since goes, a batch at a time.
    let since = try await store.forget(from: start.addingTimeInterval(600), until: nil)
    XCTAssertEqual(since.count, 400)
    XCTAssertEqual(since.urls.count, 400, "the addresses it took, for holding open pages back")
    XCTAssertTrue(since.captures.isEmpty, "a range's text isn't read: nothing to undo")
    XCTAssertEqual(batches.all, Array(repeating: 64, count: 6) + [16])
    var hits = try await store.search(HindsightSearch("hydration", limit: 2_000), now: start)
    XCTAssertEqual(hits.count, 600, "what was read before stays, and is still found")
    hits = try await store.search(HindsightSearch(marker(700)), now: start)
    XCTAssertTrue(hits.isEmpty)

    // Clear history: everything, a batch at a time, never more than one batch's rows.
    let everything = try await store.forget(from: nil, until: nil)
    XCTAssertEqual(everything.count, 600)
    XCTAssertTrue(batches.all.allSatisfy { $0 <= 64 })
    XCTAssertEqual(batches.all.reduce(0, +), 1_000)
    let stats = try await store.stats()
    XCTAssertEqual(stats.versions, 0)
    hits = try await store.search(HindsightSearch("hydration"), now: start)
    XCTAssertTrue(hits.isEmpty)
    try await store.compactNow()
    let words = try await terms("captureWords", in: database)
    let beginnings = try await terms("capturePrefixes", in: database)
    XCTAssertEqual(words, [], "no word of any page is left in the index")
    XCTAssertEqual(beginnings, [], "nor their beginnings")
  }

  func testAClearStoppedPartWayLeavesEverythingAsItWas() async throws {
    struct Quit: Error {}
    let (database, store) = try await manyPages(300)
    let batches = Batches()
    await store.setRemovalBatch(50) { size in
      batches.add(size)
      if batches.all.count == 3 { throw Quit() }  // a quit with two batches deleted and a third under way
    }
    do {
      try await store.forget(from: nil, until: nil)
      XCTFail("the clear went on")
    } catch is Quit {}
    let stats = try await store.stats()
    XCTAssertEqual(stats.versions, 300, "not half-cleared: nothing went")
    let hits = try await store.search(HindsightSearch("hydration", limit: 1_000), now: start)
    XCTAssertEqual(hits.count, 300, "and all of it is still found")
    let untidy = try await database.writer.read { db in try Int.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'untidy'") }
    XCTAssertNil(untidy)

    await store.setRemovalBatch(50)
    try await store.forget(from: nil, until: nil)
    let left = try await store.stats()
    XCTAssertEqual(left.versions, 0, "a clear after it takes everything")
  }

  func testQuotesAndQuerySyntaxAreJustWords() async throws {
    let store = try makeStore()
    try await store.keep(page("https://a.example", "A", "Use NEAR and OR carefully: \"quoted\" text and col:umn words."), calendar: calendar)
    for query in ["NEAR", "or carefully", "\"quoted", "col:umn", "AND (", "*", "-text"] {
      do { _ = try await store.search(HindsightSearch(query), now: start) } catch { XCTFail("\(query): \(error)") }
    }
    let hits = try await store.search(HindsightSearch("near "), now: start)
    XCTAssertEqual(hits.count, 1, "NEAR is a word here, not an operator")
  }

  func testPunctuatedWordsAreFoundAsTheyreTyped() async throws {
    let store = try makeStore()
    try await store.keep(page("https://a.example", "Notes", "Mr O'Brien rounded pi to 3.14 in release v1.2 of the e-mail tool. " + bread),
                         calendar: calendar)
    // Sent as a phrase against the beginnings' table, each would be refused: FTS5 refuses that without positions.
    for typed in ["o'br", "3.14", "v1.2", "o'bri", "e-ma", "3.1", "o’brien"] {
      do { _ = try await store.search(HindsightSearch(typed), now: start) } catch { XCTFail("\(typed): \(error)") }
    }
    for typed in ["o'bri", "3.14", "v1.2", "e-mai", "o’brien ", "O'BRIEN"] {
      let hits = try await store.search(HindsightSearch(typed), now: start)
      XCTAssertEqual(hits.count, 1, typed)
    }
    XCTAssertEqual(HindsightWords.words("O'Brien v1.2 3.14"), ["o", "brien", "v1", "2", "3", "14"])
  }

  func testTheIndexIsTidiedAtMostDailyAfterAForget() async throws {
    let store = try makeStore()
    await store.setCompactionDelay(0)
    try await store.keep(page("https://a.example", "A", bread), calendar: calendar)
    let untouched = try await store.tidyIfDue(now: start)
    XCTAssertFalse(untouched, "nothing forgotten: nothing to tidy")
    try await store.forget(urls: [URL(string: "https://a.example")!])
    let first = try await store.tidyIfDue(now: start)
    XCTAssertTrue(first)
    try await store.keep(page("https://b.example", "B", hotel), calendar: calendar)
    try await store.forget(urls: [URL(string: "https://b.example")!])
    let sameDay = try await store.tidyIfDue(now: start.addingTimeInterval(3600))
    XCTAssertFalse(sameDay, "once a day at most")
    let nextDay = try await store.tidyIfDue(now: start.addingTimeInterval(HindsightStore.tidyEvery))
    XCTAssertTrue(nextDay)
  }

  func testAnOlderWordListIsRebuiltAndTidied() async throws {
    let database = try HindsightDatabase.inMemory()
    let store = try HindsightStore(database: database)
    try await store.keep(page("https://a.example", "A", "Mr O'Brien rounded pi to 3.14. " + bread), calendar: calendar)
    // As version 1 left it: "o'brien" one word.
    try await database.writer.write { db in
      try db.execute(sql: "DELETE FROM captureWords; DELETE FROM capturePrefixes")
      try db.execute(sql: "INSERT INTO captureWords (rowid, title, body) VALUES (1, 'a', 'mr o''brien rounded pi to 3.14')")
      try db.execute(sql: "UPDATE meta SET value = 1 WHERE key = 'words'")
    }
    let reopened = try HindsightStore(database: database)
    let version = try await database.writer.read { db in try Int.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'words'") }
    XCTAssertEqual(version, HindsightWords.version)
    let hits = try await reopened.search(HindsightSearch("o'bri"), now: start)
    XCTAssertEqual(hits.count, 1, "indexed again with the new words")
    let tidied = try await database.writer.read { db in try Double.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'tidiedAt'") }
    XCTAssertNotNil(tidied, "the index tidied right after, not left for the next tidy")
  }

  func testWaitingClearsKeepHashesNotAddressesAndAFullClearReplacesThem() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hindsight-pending-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let pending = folder.appendingPathComponent("hindsight-pending.json")
    let link = HindsightLink()
    link.setWaiting(file: pending)
    // The person's own forgets wait with history's, and say so (not "nothing kept").
    let waited = await link.forgetting(.urls(["https://secret.example/page"]))
    XCTAssertTrue(waited.waited)
    await link.forget(.range(from: Date(timeIntervalSince1970: 10), until: nil))
    var text = try String(contentsOf: pending, encoding: .utf8)
    XCTAssertFalse(text.contains("secret.example"), text)
    XCTAssertTrue(text.contains(HindsightStore.addressHash("https://secret.example/page")))
    await link.forget(.range(from: nil, until: nil))
    text = try String(contentsOf: pending, encoding: .utf8)
    XCTAssertEqual(try JSONDecoder().decode([HindsightLink.Pending].self, from: Data(text.utf8)), [.range(from: nil, until: nil)])

    let store = try makeStore()
    try await store.keep(page("https://secret.example/page", "S", bread), calendar: calendar)
    await HindsightLink.applyPending(in: pending, to: store)
    let stats = try await store.stats()
    XCTAssertEqual(stats.versions, 0)
    XCTAssertFalse(FileManager.default.fileExists(atPath: pending.path))

    link.set(store)
    try await store.keep(page("https://secret.example/page", "S", bread), calendar: calendar)
    let applied = await link.forgetting(.urls(["https://secret.example/page"]))
    XCTAssertFalse(applied.waited)
    XCTAssertEqual(applied.removed.count, 1, "open: applied at once")
  }

  func testAWaitingRemoveByAddressReachesThePage() async throws {
    let store = try makeStore()
    try await store.keep(page("https://secret.example/page", "S", bread), calendar: calendar)
    try await store.keep(page("https://stays.example", "T", hotel), calendar: calendar)
    let removed = try await store.forget(addressHashes: [HindsightStore.addressHash("https://secret.example/page")])
    XCTAssertEqual(removed.count, 1)
    let stats = try await store.stats()
    XCTAssertEqual(stats.versions, 1)
  }

  /// Opt-in (`touch /tmp/dew-hindsight-probe`): what one Forget costs on a large index, against the full rewrite it used
  /// to run.
  func testForgetOnALargeIndex() async throws {
    guard FileManager.default.fileExists(atPath: "/tmp/dew-hindsight-probe") else { throw XCTSkip("Opt-in: touch /tmp/dew-hindsight-probe") }
    let url = temporaryFile()
    let database = try HindsightDatabase.open(at: url, keys: .random(), requireEncryption: HindsightDatabase.isEncrypting)
    let store = try HindsightStore(database: database)
    await store.setCompactionDelay(0)
    var generator = SystemRandomNumberGenerator()
    let vocabulary = (0..<40_000).map { i in String((0..<(4 + i % 8)).map { _ in "abcdefghijklmnopqrstuvwxyz".randomElement(using: &generator)! }) }
    let pages = 10_000
    for i in 0..<pages {
      let text = (0..<2_000).map { _ in vocabulary.randomElement(using: &generator)! }.joined(separator: " ")
      try await store.keep(page("https://site\(i % 300).example/\(i)", "Page \(i)", text, at: TimeInterval(i)), calendar: calendar)
    }
    try await store.compactNow()
    func bytes() -> Int { HindsightDatabase.files(at: url).reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: $1.path)[.size] as? Int) ?? 0) } }
    let size = bytes()
    var started = Date()
    try await store.forget(urls: [URL(string: "https://site7.example/7")!])
    try await Task.sleep(nanoseconds: 300_000_000)
    let walAfterForget = (try? FileManager.default.attributesOfItem(atPath: url.path + "-wal")[.size] as? Int) ?? 0
    let forgetSeconds = Date().timeIntervalSince(started) - 0.3
    started = Date()
    try await store.forget(urls: [URL(string: "https://site8.example/8")!])
    let walBeforeTidy = (try? FileManager.default.attributesOfItem(atPath: url.path + "-wal")[.size] as? Int) ?? 0
    try await database.writer.write { db in try db.execute(sql: "INSERT INTO captureWords(captureWords) VALUES('optimize')") }
    let optimizeSeconds = Date().timeIntervalSince(started)
    let walAfterOptimize = ((try? FileManager.default.attributesOfItem(atPath: url.path + "-wal")[.size] as? Int) ?? 0) - walBeforeTidy
    print("hindsight-probe: \(pages) pages, \(size / 1_000_000) MB; forget \(String(format: "%.3f", forgetSeconds)) s, WAL after \(walAfterForget / 1000) KB; "
          + "full optimize \(String(format: "%.2f", optimizeSeconds)) s, \(walAfterOptimize / 1_000_000) MB to the WAL; cipher \(HindsightDatabase.isEncrypting)")
  }

  /// Clear history's memory on a large store: the footprint's peak while everything is forgotten, above what it was just
  /// before (sampled every 2 ms). Opt-in, like the probe above: `touch /tmp/dew-hindsight-memory-probe`.
  func testClearMemoryOnALargeStore() async throws {
    guard FileManager.default.fileExists(atPath: "/tmp/dew-hindsight-memory-probe") else {
      throw XCTSkip("Opt-in: touch /tmp/dew-hindsight-memory-probe")
    }
    let url = temporaryFile()
    let database = try HindsightDatabase.open(at: url, keys: .random(), requireEncryption: HindsightDatabase.isEncrypting)
    let store = try HindsightStore(database: database)
    var generator = SystemRandomNumberGenerator()
    let vocabulary = (0..<40_000).map { i in String((0..<(4 + i % 8)).map { _ in "abcdefghijklmnopqrstuvwxyz".randomElement(using: &generator)! }) }
    let pages = 5_000
    for i in 0..<pages {
      let text = (0..<2_000).map { _ in vocabulary.randomElement(using: &generator)! }.joined(separator: " ")
      try await store.keep(page("https://site\(i % 300).example/\(i)", "Page \(i)", text, at: TimeInterval(i)), calendar: calendar)
    }
    try await store.compactNow()
    let stats = try await store.stats()
    func footprint() -> Int {
      var info = task_vm_info_data_t()
      var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
      let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
      }
      return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }
    final class Peak: @unchecked Sendable { let lock = NSLock(); var value = 0; var running = true }
    let peak = Peak()
    let before = footprint()
    peak.value = before
    let sampler = Thread {
      while peak.lock.withLock({ peak.running }) {
        let now = footprint()
        peak.lock.withLock { peak.value = max(peak.value, now) }
        usleep(2_000)
      }
    }
    sampler.start()
    let started = Date()
    let removed = try await store.forget(from: nil, until: nil)
    let seconds = Date().timeIntervalSince(started)
    peak.lock.withLock { peak.running = false }
    let after = footprint()
    let left = try await store.stats()
    XCTAssertEqual(left.versions, 0)
    XCTAssertEqual(removed.count, pages)
    let mb = { (bytes: Int) in String(format: "%.1f", Double(bytes) / 1_000_000) }
    let line = "hindsight-memory-probe: \(pages) pages, \(mb(stats.bytes)) MB of rows; clear everything \(String(format: "%.2f", seconds)) s, "
      + "footprint before \(mb(before)) MB, peak \(mb(peak.value)) MB (+\(mb(peak.value - before)) MB), after \(mb(after)) MB; "
      + "cipher \(HindsightDatabase.isEncrypting)\n"
    print(line, terminator: "")
    // Also appended to the opt-in file, for runs whose log leaves out what tests print.
    if let file = FileHandle(forWritingAtPath: "/tmp/dew-hindsight-memory-probe") {
      file.seekToEndOfFile()
      file.write(Data(line.utf8))
      try? file.close()
    }
  }

  func testSnippetIsAroundTheWord() {
    let text = String(repeating: "filler words here. ", count: 30) + "The key sentence mentions zeppelins today." + String(repeating: " more", count: 80)
    let snippet = HindsightSnippet.make(text, words: ["zeppelins"])
    XCTAssertTrue(snippet.hasPrefix("…"))
    XCTAssertTrue(snippet.contains("zeppelins"))
    XCTAssertLessThanOrEqual(snippet.count, HindsightSnippet.length + 2)
    XCTAssertEqual(HindsightSnippet.make("Short.", words: ["nothing"]), "Short.")

    // Kept as markdown: the passage reads as the page does. Images go whole, links are their words, bare addresses
    // go, and the marks with them, so the words found are the page's (a word in an image's address isn't found).
    let page = """
      # Lantern **Market**
      [![](https://cdn.shop.example/store_item_assets/42/header.jpg)](https://shop.example/item/42)
      ![Lantern photo](https://cdn.shop.example/store_item_assets/42/a%28b%29.png) ![](https://cdn.shop.example/store/b.png)
      > - See [the *store* guide](https://shop.example/guide) or https://shop.example/help \\[beta\\]
      | Size | Price |
      | --- | --- |
      | Small | 4\\* |
      Paper lanterns from the `store` glow for hours &lt;3
      : Made of rice paper
      [link](https://shop.example/item/42)
      More in our store (https://shop.example/faq). Ask https://shop.example/help, any day.
      """
    XCTAssertEqual(HindsightSnippet.make(page, words: ["store"]),
                   "Lantern Market · See the store guide or [beta] · Size Price · Small 4* · Paper lanterns from the store glow for hours <3"
                   + " · Made of rice paper · More in our store. Ask, any day.")
    XCTAssertTrue(HindsightSnippet.make(page, words: ["cdn"]).hasPrefix("Lantern Market · See the store guide"),
                  "a word only in addresses: the page's beginning, as it reads")
    // A shop's page: the word in every image's address, line after line, before the page's own words have it.
    let shop = (0..<120).map { "![](https://cdn.shop.example/store_item_assets/\($0).jpg)\nCaption number \($0) about a lantern." }
      .joined(separator: "\n") + "\nVisit our store downtown for paper lanterns."
    XCTAssertTrue(HindsightSnippet.make(shop, words: ["store"]).hasSuffix("· Visit our store downtown for paper lanterns."),
                  "found in the page's words, however many addresses have it first")
    // The word at the end of a long paragraph (one line): the paragraphs after it follow.
    let paragraph = String(repeating: "Trim the wicks. ", count: 70) + "The porch lantern.\nEvenings outside are calm.\nAnd another one."
    XCTAssertTrue(HindsightSnippet.make(paragraph, words: ["porch"]).hasSuffix("The porch lantern. · Evenings outside are calm. · And another one."),
                  HindsightSnippet.make(paragraph, words: ["porch"]))
    let long = String(repeating: "![](https://cdn.shop.example/store_item_assets/\(UUID().uuidString).jpg)\n", count: 40)
      + "Paper lanterns glow for hours on the [porch](https://shop.example/porch).\n" + String(repeating: "More words. ", count: 40)
    let passage = HindsightSnippet.make(long, words: ["porch"])
    XCTAssertTrue(passage.hasPrefix("Paper lanterns glow for hours on the porch."), "starts at the page's words: \(passage)")
    XCTAssertFalse(passage.contains("http") || passage.contains("]("), passage)
  }
}

/// History's clears and removals take what Hindsight kept with them.
final class HindsightHistoryTests: XCTestCase {
  private let url = URL(string: "https://bread.example/hydration")!
  private let text = "Sourdough hydration is the ratio of water to flour, and it changes everything about the crumb."

  private func makeStores() async throws -> (HistoryStore, HindsightStore) {
    let history = HistoryStore(database: try AppDatabase.inMemory())
    let hindsight = try HindsightStore(database: try HindsightDatabase.inMemory())
    await history.setHindsight(hindsight)
    try await history.recordVisit(.init(url: url, title: "Bread", visitTime: Date(timeIntervalSince1970: 100)))
    try await hindsight.keep(HindsightPage(url: url, title: "Bread", text: text, capturedAt: Date(timeIntervalSince1970: 100)))
    return (history, hindsight)
  }

  func testClearsWaitWhileTheStoreCantOpenAndApplyOnceItDoes() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hindsight-pending-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let pending = folder.appendingPathComponent("hindsight-pending.json")
    let history = HistoryStore(database: try AppDatabase.inMemory())
    let hindsight = try HindsightStore(database: try HindsightDatabase.inMemory())
    try await hindsight.keep(HindsightPage(url: url, title: "Bread", text: text, capturedAt: Date(timeIntervalSince1970: 100)))
    try await hindsight.keep(HindsightPage(url: URL(string: "https://late.example")!, title: "Late", text: text, capturedAt: Date(timeIntervalSince1970: 500)))

    history.hindsightLink.setWaiting(file: pending)  // the Keychain wouldn't give the key
    try await history.recordVisit(.init(url: url, title: "Bread", visitTime: Date(timeIntervalSince1970: 100)))
    _ = try await history.remove(urls: [url])
    try await history.clear(since: Date(timeIntervalSince1970: 400))
    XCTAssertTrue(FileManager.default.fileExists(atPath: pending.path), "the clears wait")

    await HindsightLink.applyPending(in: pending, to: hindsight)
    history.setHindsight(hindsight)
    let stats = try await hindsight.stats()
    XCTAssertEqual(stats.versions, 0, "both clears reached what was kept")
    XCTAssertFalse(FileManager.default.fileExists(atPath: pending.path))
  }

  func testRemoveTakesItAndUndoBringsItBack() async throws {
    let (history, hindsight) = try await makeStores()
    let removed = try await history.remove(urls: [url])
    XCTAssertEqual(removed.captures.count, 1)
    var hits = try await hindsight.search(HindsightSearch("hydration"))
    XCTAssertTrue(hits.isEmpty)
    try await history.restore(removed)
    hits = try await hindsight.search(HindsightSearch("hydration"))
    XCTAssertEqual(hits.count, 1)
  }

  func testUndoDoesntBringTextBackIntoAStoreMadeSince() async throws {
    let (history, _) = try await makeStores()
    let removed = try await history.remove(urls: [url])
    // Delete everything (or Hindsight off and on): a new, empty store, while History's Undo is still there.
    let fresh = try HindsightStore(database: try HindsightDatabase.inMemory())
    history.setHindsight(fresh)
    try await history.restore(removed)
    let stats = try await fresh.stats()
    XCTAssertEqual(stats.versions, 0, "what was deleted with everything stays deleted")
  }

  func testClearTakesWhatWasReadSince() async throws {
    let (history, hindsight) = try await makeStores()
    try await history.clear(since: Date(timeIntervalSince1970: 200))
    var stats = try await hindsight.stats()
    XCTAssertEqual(stats.versions, 1, "read before the cleared range")
    try await history.clear()
    stats = try await hindsight.stats()
    XCTAssertEqual(stats.versions, 0)
  }

  func testAnotherMacsClearTakesTheRange() async throws {
    let (history, hindsight) = try await makeStores()
    try await history.clearSyncedVisits(from: Date(timeIntervalSince1970: 50), until: Date(timeIntervalSince1970: 150))
    let stats = try await hindsight.stats()
    XCTAssertEqual(stats.versions, 0)
  }
}
