import Foundation

/// Deterministic 1-based shard selector (`i/N`, e.g. `1/4` ... `4/4`) for partitioning a matched E2E test list across
/// parallel runs.
///
/// Without external durations, tests are assigned round-robin by global flat index (`flatIndex % total == index - 1`).
/// Round-robin interleaves thematic blocks of slow tests across shards while keeping each suite's first test first in
/// shard 1. When a duration map is supplied, Longest Processing Time first (LPT) bin-packing assigns heavier tests
/// first to the lightest shard while preserving original suite and test order within each shard.
public struct E2EShard: Equatable, Hashable, Sendable, CustomStringConvertible {
  /// 1-based shard index (`1...total`).
  public let index: Int
  /// Total number of shards (`>= 1`).
  public let total: Int

  public init?(index: Int, total: Int) {
    guard total >= 1, index >= 1, index <= total else { return nil }
    self.index = index
    self.total = total
  }

  /// Parses `"i/N"` where `i` and `N` are positive ASCII base-10 integers with `1 <= i <= N`.
  public init?(spec: String) {
    let parts = spec.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2,
          !parts[0].isEmpty, !parts[1].isEmpty,
          parts[0].allSatisfy({ $0.isASCII && $0.isNumber }),
          parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
          let index = Int(parts[0]),
          let total = Int(parts[1]) else {
      return nil
    }
    self.init(index: index, total: total)
  }

  public var description: String { "\(index)/\(total)" }

  /// Whether the item at 0-based `flatIndex` belongs to this shard under round-robin partitioning.
  public func includes(flatIndex: Int) -> Bool {
    guard flatIndex >= 0 else { return false }
    return flatIndex % total == index - 1
  }

  /// Partitions grouped `(group, items)` selections by global flat index across all groups, dropping any group left
  /// empty in this shard. Preserves group order and relative item order within each group.
  ///
  /// When `durations` is `nil`, uses stateless round-robin (`flatIndex % total == index - 1`).
  /// When `durations` is provided (keyed by `key(group, item)` -> duration in ms), uses deterministic LPT bin-packing
  /// across `total` shards with unknown keys given the median known duration (or `1.0` when none match).
  public func filter<Group, Item>(
    _ groups: [(Group, [Item])],
    durations: [String: Double]? = nil,
    key: ((Group, Item) -> String)? = nil
  ) -> [(Group, [Item])] {
    guard total > 1 else {
      return groups.filter { !$0.1.isEmpty }
    }
    let owners = Self.assignOwners(groups, total: total, durations: durations, key: key)
    let target = index - 1
    var flatIndex = 0
    var kept: [(Group, [Item])] = []
    for (group, items) in groups {
      var bucket: [Item] = []
      for item in items {
        if owners[flatIndex] == target {
          bucket.append(item)
        }
        flatIndex += 1
      }
      if !bucket.isEmpty {
        kept.append((group, bucket))
      }
    }
    return kept
  }

  /// Computes a deterministic 0-based shard index (`0..<total`) for every item in `groups` in flat order.
  public static func assignOwners<Group, Item>(
    _ groups: [(Group, [Item])],
    total: Int,
    durations: [String: Double]? = nil,
    key: ((Group, Item) -> String)? = nil
  ) -> [Int] {
    let count = groups.reduce(0) { $0 + $1.1.count }
    guard count > 0, total >= 1 else { return [] }
    guard total > 1 else { return Array(repeating: 0, count: count) }
    guard let durations, let key else {
      return (0..<count).map { $0 % total }
    }

    var rawWeights: [Double?] = []
    rawWeights.reserveCapacity(count)
    var known: [Double] = []
    for (group, items) in groups {
      for item in items {
        if let value = durations[key(group, item)], value.isFinite, value >= 0 {
          rawWeights.append(value)
          known.append(value)
        } else {
          rawWeights.append(nil)
        }
      }
    }
    let fallback: Double
    if known.isEmpty {
      fallback = 1.0
    } else {
      let sortedKnown = known.sorted()
      fallback = sortedKnown[sortedKnown.count / 2]
    }
    let weights = rawWeights.map { $0 ?? fallback }
    let ordered = (0..<count).sorted { a, b in
      if weights[a] != weights[b] { return weights[a] > weights[b] }
      return a < b
    }

    var loads = Array(repeating: 0.0, count: total)
    var owners = Array(repeating: 0, count: count)
    for flatIndex in ordered {
      var best = 0
      for shard in 1..<total where loads[shard] < loads[best] {
        best = shard
      }
      owners[flatIndex] = best
      loads[best] += weights[flatIndex]
    }
    return owners
  }

  /// Reads per-test durations (in milliseconds) from JSON data. Accepts either:
  /// - a flat JSON object mapping `"suite/test name"` to a numeric duration in ms, or
  /// - a prior E2E `results.json` object containing a `"tests"` array of `{suite, name, durationMs}` entries.
  public static func parseDurations(from data: Data) throws -> [String: Double] {
    let raw = try JSONSerialization.jsonObject(with: data, options: [])
    guard let object = raw as? [String: Any] else {
      throw NSError(domain: "E2EShard", code: 1, userInfo: [NSLocalizedDescriptionKey: "timings JSON must be an object"])
    }
    if let tests = object["tests"] as? [[String: Any]] {
      var totals: [String: (sum: Double, count: Int)] = [:]
      for entry in tests {
        guard let suite = entry["suite"] as? String,
              let name = entry["name"] as? String,
              let duration = (entry["durationMs"] as? NSNumber)?.doubleValue,
              duration.isFinite, duration >= 0 else {
          continue
        }
        let id = "\(suite)/\(name)"
        let current = totals[id] ?? (0, 0)
        totals[id] = (current.sum + duration, current.count + 1)
      }
      return totals.mapValues { $0.sum / Double($0.count) }
    }
    var out: [String: Double] = [:]
    for (id, value) in object {
      guard let number = value as? NSNumber, !(value is Bool) else {
        throw NSError(domain: "E2EShard", code: 2, userInfo: [NSLocalizedDescriptionKey: "non-numeric duration for '\(id)'"])
      }
      let duration = number.doubleValue
      guard duration.isFinite, duration >= 0 else {
        throw NSError(domain: "E2EShard", code: 3, userInfo: [NSLocalizedDescriptionKey: "invalid duration for '\(id)'"])
      }
      out[id] = duration
    }
    return out
  }
}
