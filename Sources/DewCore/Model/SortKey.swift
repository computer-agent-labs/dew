import Foundation

/// Fractional ordering keys: inserting between two neighbors takes the midpoint, so a move rewrites only
/// the moved row(s). When the gap is exhausted (after ~50 bisections at the same spot) the caller
/// renumbers the whole list (`spaced`), which is rare and O(n).
public enum SortKey {
  public static let step: Double = 1024

  /// A key strictly between `lower` and `upper` (either may be nil = open end), or nil when there is no
  /// representable room left.
  public static func between(_ lower: Double?, _ upper: Double?) -> Double? {
    switch (lower, upper) {
    case (nil, nil): return 0
    case (let l?, nil): return l + step
    case (nil, let u?): return u - step
    case (let l?, let u?):
      guard u > l else { return nil }
      let mid = l + (u - l) / 2
      guard mid > l, mid < u, (u - l) > max(abs(l), abs(u), 1) * 1e-12 else { return nil }
      return mid
    }
  }

  /// `count` strictly increasing keys between `lower` and `upper` (either may be nil = open end), or nil when there is
  /// no representable room left. Evenly interpolates across `(lower, upper)` so batch inserts don't exhaust bisection
  /// precision after ~40 items.
  public static func between(count: Int, lower: Double?, upper: Double?) -> [Double]? {
    guard count > 0 else { return [] }
    if count == 1 { return between(lower, upper).map { [$0] } }
    switch (lower, upper) {
    case (nil, nil):
      return spaced(count: count)
    case (let l?, nil):
      guard l.isFinite else { return nil }
      var out: [Double] = []
      out.reserveCapacity(count)
      var prev = l
      for i in 1...count {
        let key = l + Double(i) * step
        guard key.isFinite, key > prev else { return nil }
        out.append(key)
        prev = key
      }
      return out
    case (nil, let u?):
      guard u.isFinite else { return nil }
      var out: [Double] = []
      out.reserveCapacity(count)
      var prev: Double?
      for i in 0..<count {
        let key = u - Double(count - i) * step
        guard key.isFinite, key < u, prev.map({ key > $0 }) ?? true else { return nil }
        out.append(key)
        prev = key
      }
      return out
    case (let l?, let u?):
      guard l.isFinite, u.isFinite, u > l else { return nil }
      let delta = (u - l) / Double(count + 1)
      guard delta.isFinite, delta > max(abs(l), abs(u), 1) * 1e-12 else { return nil }
      var out: [Double] = []
      out.reserveCapacity(count)
      var prev = l
      for i in 1...count {
        let key = l + delta * Double(i)
        guard key > prev, key < u else { return nil }
        out.append(key)
        prev = key
      }
      return out
    }
  }

  /// New keys for the items outside the longest run already in order (strictly increasing), by index, so `keys` read in
  /// their order with the fewest changes; nil when there's no room between two kept keys (space them all then).
  public static func rekeyed(_ keys: [Double]) -> [Int: Double]? {
    guard !keys.isEmpty else { return [:] }
    // O(N log N) patience-sorting LIS; ties keep the earlier index so equal runs preserve their first item.
    var tails: [Int] = []
    tails.reserveCapacity(keys.count)
    var previous = [Int](repeating: -1, count: keys.count)
    for i in keys.indices {
      let value = keys[i]
      var lo = 0, hi = tails.count
      while lo < hi {
        let mid = lo + (hi - lo) / 2
        if keys[tails[mid]] < value {
          lo = mid + 1
        } else {
          hi = mid
        }
      }
      if lo == tails.count {
        previous[i] = tails.last ?? -1
        tails.append(i)
      } else if value < keys[tails[lo]] {
        previous[i] = lo > 0 ? tails[lo - 1] : -1
        tails[lo] = i
      }
    }
    var kept = [Bool](repeating: false, count: keys.count)
    var k = tails.last ?? -1
    while k >= 0 {
      kept[k] = true
      k = previous[k]
    }
    var out: [Int: Double] = [:]
    var i = 0
    while i < keys.count {
      if kept[i] { i += 1; continue }
      let runStart = i
      while i < keys.count && !kept[i] { i += 1 }
      let runEnd = i
      let lower = runStart > 0 ? keys[runStart - 1] : nil
      let upper = runEnd < keys.count ? keys[runEnd] : nil
      guard let assigned = between(count: runEnd - runStart, lower: lower, upper: upper) else { return nil }
      for offset in 0..<(runEnd - runStart) {
        out[runStart + offset] = assigned[offset]
      }
    }
    return out
  }

  /// Evenly spaced keys for `count` items.
  public static func spaced(count: Int) -> [Double] {
    (0..<count).map { Double($0) * step }
  }
}
