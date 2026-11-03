import XCTest
import GRDB
@testable import DewCore

/// History's Remove (⌘Y, ⌘⌫ or the picked rows) and its Undo.
final class HistoryRemoveTests: XCTestCase {
  private let a = URL(string: "https://a.com/page")!
  private let b = URL(string: "https://b.com")!

  private func makeStore() async throws -> HistoryStore {
    let store = HistoryStore(database: try AppDatabase.inMemory())
    try await store.recordVisit(.init(url: a, title: "A", visitTime: Date(timeIntervalSince1970: 10)))
    try await store.recordVisit(.init(url: a, title: "A again", visitTime: Date(timeIntervalSince1970: 20)))
    try await store.recordVisit(.init(url: b, title: "B", visitTime: Date(timeIntervalSince1970: 30)))
    return store
  }

  func testRemoveTakesEveryVisitOfThePage() async throws {
    let store = try await makeStore()
    let removed = try await store.remove(urls: [a])
    XCTAssertEqual(removed.items.map(\.url), [a.absoluteString])
    XCTAssertEqual(removed.visits.count, 2)
    let itemAfter = try await store.item(for: a)
    XCTAssertNil(itemAfter)
    let visitCount = try await store.visitCount()
    XCTAssertEqual(visitCount, 1, "B stays")
  }

  func testRestorePutsItBack() async throws {
    let store = try await makeStore()
    let before = try await store.item(for: a)
    let removed = try await store.remove(urls: [a])
    try await store.restore(removed)
    let item = try await store.item(for: a)
    XCTAssertEqual(item, before, "same item, same id and scores")
    let visits = try await store.visits(for: a)
    XCTAssertEqual(visits.map(\.title), ["A", "A again"])
    let hits = try await store.search("a.com")
    XCTAssertEqual(hits.map(\.url), [a], "back in the full-text index")
  }

  func testRestoreAfterAVisitMeanwhileJoinsTheNewItem() async throws {
    let store = try await makeStore()
    let removed = try await store.remove(urls: [a])
    try await store.recordVisit(.init(url: a, title: "A later", visitTime: Date(timeIntervalSince1970: 40)))
    try await store.restore(removed)
    let item = try await store.item(for: a)
    XCTAssertEqual(item?.visitCount, 3)
    XCTAssertEqual(item?.lastVisitAt, Date(timeIntervalSince1970: 40))
    let visits = try await store.visits(for: a)
    XCTAssertEqual(visits.map(\.title), ["A", "A again", "A later"])
  }

  /// A page an old tag still points at (the tables stay, unread, since tags became shelves) stays through Remove and
  /// Clear history until this Mac's tags have moved; then it leaves like
  /// any other.
  func testAnOldTaggedPageStaysUntilTheTagsHaveMovedThenLeaves() async throws {
    let database = try AppDatabase.inMemory()
    let store = HistoryStore(database: database)
    try await store.recordVisit(.init(url: a, title: "A", visitTime: Date(timeIntervalSince1970: 10)))
    try await store.recordVisit(.init(url: b, title: "B", visitTime: Date(timeIntervalSince1970: 30)))
    let urls = [a, b]
    try await database.writer.write { db in
      try TagRecord(id: "t", name: "reading", color: "red", sortKey: 0).insert(db)
      for url in urls {
        let id = try XCTUnwrap(try HistoryItemRecord.filter(Column("url") == url.absoluteString).fetchOne(db)?.id)
        try HistoryItemTagRecord(itemId: id, tagId: "t").insert(db)
      }
    }
    let kept = try await store.remove(urls: [a])
    XCTAssertTrue(kept.items.isEmpty, "before the move: Remove keeps its item (and so its tag)")
    try await store.clear()
    let keptA = try await store.item(for: a), keptB = try await store.item(for: b)
    XCTAssertNotNil(keptA)
    XCTAssertNotNil(keptB, "and Clear history keeps it")

    try await database.writer.write { db in try AppStateRecord(key: AppStateKey.didShelveTags, value: "1").upsert(db) }
    try await store.recordVisit(.init(url: a, title: "A", visitTime: Date(timeIntervalSince1970: 50)))
    let removed = try await store.remove(urls: [a])
    XCTAssertEqual(removed.items.map(\.url), [a.absoluteString], "once moved, Remove takes its item")
    try await store.clear()
    let left = try await store.item(for: b)
    XCTAssertNil(left, "and Clear history takes it")
  }
}
