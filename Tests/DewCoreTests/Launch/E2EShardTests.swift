import XCTest
@testable import DewCore

final class E2EShardTests: XCTestCase {
  func testParsesValidSpecsAndRejectsInvalidOnes() {
    let valid: [(String, Int, Int)] = [
      ("1/1", 1, 1),
      ("1/4", 1, 4),
      ("4/4", 4, 4),
      ("3/12", 3, 12),
    ]
    for (spec, index, total) in valid {
      let shard = E2EShard(spec: spec)
      XCTAssertEqual(shard, E2EShard(index: index, total: total), spec)
      XCTAssertEqual(shard?.description, "\(index)/\(total)", spec)
    }

    let invalid = [
      "", "1", "1/", "/4", "0/4", "5/4", "1/0", "0/0",
      "-1/4", "1/-4", "+1/4", "1/4/2", "a/4", "1/b",
      " 1/4", "1/4 ", "1 / 4", "1.0/4",
    ]
    for spec in invalid {
      XCTAssertNil(E2EShard(spec: spec), "should reject '\(spec)'")
    }
  }

  func testRoundRobinFormsExactPartitionAndPreservesOrder() {
    let groups: [(String, [String])] = [
      ("ui", ["a", "b", "c", "d", "e"]),
      ("cmd", ["x"]),
      ("engine", ["m", "n", "o"]),
    ]
    let expectedAll = groups.flatMap { suite, items in items.map { "\(suite)/\($0)" } }

    for total in [1, 2, 3, 4, 9, 12] {
      var seen: [String] = []
      for i in 1...total {
        let shard = E2EShard(index: i, total: total)!
        let part = shard.filter(groups)
        // Empty suites are dropped.
        XCTAssertTrue(part.allSatisfy { !$0.1.isEmpty }, "no empty suite in shard \(i)/\(total)")
        // Relative order inside the whole selection is preserved.
        let names = part.flatMap { suite, items in items.map { "\(suite)/\($0)" } }
        let positions = names.compactMap { expectedAll.firstIndex(of: $0) }
        XCTAssertEqual(positions, positions.sorted(), "order preserved in shard \(i)/\(total)")
        seen += names
      }
      XCTAssertEqual(seen.count, expectedAll.count, "no duplicates or drops for total=\(total)")
      XCTAssertEqual(Set(seen), Set(expectedAll), "exact union for total=\(total)")
    }

    // Single-test suites spread across shards by global flat index, not all piled into shard 1.
    let singletons = (0..<4).map { ("s\($0)", ["only"]) }
    for i in 1...4 {
      let shard = E2EShard(index: i, total: 4)!
      let part = shard.filter(singletons)
      XCTAssertEqual(part.map(\.0), ["s\(i - 1)"], "singleton suite \(i - 1) goes to shard \(i)/4")
    }
  }

  func testRoundRobinInterleavesSlowBlocksAcrossShards() {
    // Four slow tests in a row at the start of a suite (like a thematic block) must land on four different shards.
    let groups = [("ui", ["slow-0", "slow-1", "slow-2", "slow-3", "fast-0", "fast-1", "fast-2", "fast-3"])]
    for i in 1...4 {
      let shard = E2EShard(index: i, total: 4)!
      let items = shard.filter(groups).flatMap(\.1)
      XCTAssertEqual(items, ["slow-\(i - 1)", "fast-\(i - 1)"])
    }
  }

  func testDurationWeightedLPTBalancesSkewedTestsAndPreservesOrder() {
    let groups = [
      ("cmd", ["t0", "t1", "t2", "t3", "t4", "t5", "t6", "t7"]),
    ]
    // Skewed durations where indices 0 and 4 are both very slow (round-robin mod 4 would put both in shard 1).
    let durations: [String: Double] = [
      "cmd/t0": 90_000,
      "cmd/t1": 5_000,
      "cmd/t2": 5_000,
      "cmd/t3": 5_000,
      "cmd/t4": 85_000,
      "cmd/t5": 5_000,
      "cmd/t6": 5_000,
      "cmd/t7": 5_000,
    ]
    var seen: [String] = []
    var shardLoads: [Double] = []
    for i in 1...4 {
      let shard = E2EShard(index: i, total: 4)!
      let part = shard.filter(groups, durations: durations) { "\($0)/\($1)" }
      let items = part.flatMap(\.1)
      let positions = items.compactMap { groups[0].1.firstIndex(of: $0) }
      XCTAssertEqual(positions, positions.sorted(), "original order preserved in shard \(i)/4")
      seen += items
      shardLoads.append(items.reduce(0) { $0 + (durations["cmd/\($1)"] ?? 0) })
    }
    XCTAssertEqual(seen.count, 8)
    XCTAssertEqual(Set(seen), Set(groups[0].1))
    // The two heavy tests (90s and 85s) must not land in the same shard (round-robin would peak at 175s).
    XCTAssertLessThanOrEqual(shardLoads.max() ?? 0, 95_000, "LPT keeps heavy tests apart: \(shardLoads)")
  }

  func testDurationWeightedLPTHandlesUnknownTestsAndParsesResultsJSON() throws {
    let resultsJSON = """
    {
      "schema": 1,
      "tests": [
        {"suite": "ui", "name": "slow", "durationMs": 40000},
        {"suite": "ui", "name": "fast", "durationMs": 2000}
      ]
    }
    """
    let fromResults = try E2EShard.parseDurations(from: Data(resultsJSON.utf8))
    XCTAssertEqual(fromResults, ["ui/slow": 40_000, "ui/fast": 2_000])

    let flatJSON = #"{"ui/slow": 30000, "ui/fast": 1500}"#
    let fromFlat = try E2EShard.parseDurations(from: Data(flatJSON.utf8))
    XCTAssertEqual(fromFlat, ["ui/slow": 30_000, "ui/fast": 1_500])

    XCTAssertThrowsError(try E2EShard.parseDurations(from: Data("[1, 2]".utf8)))
    XCTAssertThrowsError(try E2EShard.parseDurations(from: Data(#"{"ui/a": -5}"#.utf8)))
    XCTAssertThrowsError(try E2EShard.parseDurations(from: Data(#"{"ui/a": "nope"}"#.utf8)))
    XCTAssertThrowsError(try E2EShard.parseDurations(from: Data(#"{"ui/a": true}"#.utf8)))

    // Unknown tests still form an exact partition across all shards.
    let groups = [("ui", ["slow", "fast", "brand-new-1", "brand-new-2"])]
    var all: [String] = []
    for i in 1...3 {
      let shard = E2EShard(index: i, total: 3)!
      all += shard.filter(groups, durations: fromResults) { "\($0)/\($1)" }.flatMap(\.1)
    }
    XCTAssertEqual(all.count, 4)
    XCTAssertEqual(Set(all), Set(groups[0].1))
  }
}
