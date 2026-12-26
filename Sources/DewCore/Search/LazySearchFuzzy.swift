import Foundation

/// A typed word a letter or two off one of Dew's own ("dakr" for dark, "setings" for settings, "gihub" for github): the
/// bar's commands, settings and sites match it only when nothing matches what's typed exactly, and what's typed is never
/// rewritten (the web row still searches it as typed).
public enum LazySearchFuzzy {
  /// How many typos a word may have: one in a word of 4 to 6 letters, two from 7. A shorter word never matches loosely: a
  /// letter off "tab" is half the bar.
  public static func allowance(_ count: Int) -> Int { count >= 7 ? 2 : count >= 4 ? 1 : 0 }

  /// How far a typed word may be from one of Dew's: any typo within its allowance (`edits`), or only two neighbors swapped
  /// (`swap`). A word of 4 letters only ever reaches by a swap ("dakr", "mtue"): one letter changed makes another everyday
  /// word too often ("shop" for show, "meat" for meet, "test" for text). A command's keywords and a setting's other words
  /// are reached by a swap too: an edit lands only on a title's own words.
  public enum Reach { case edits, swap }

  /// Whether `typed` may loosely mean `word`: only letters, the same first letter (typos keep it, and "redit" isn't
  /// "edit", nor "notion" "motion"), within its reach, and not `word` itself (an exact match isn't a typo). `typed` and
  /// `word` are lowercased.
  public static func near<A: StringProtocol, B: StringProtocol>(_ typed: A, _ word: B, reach: Reach = .edits) -> Bool {
    let limit = allowance(typed.count)
    guard limit > 0, word.count >= 4, abs(typed.count - word.count) <= limit, typed.first == word.first,
          typed.allSatisfy(\.isLetter) else { return false }
    let a = Array(typed), b = Array(word)
    return a != b && reaches(a, b, limit: limit, reach: reach) != nil
  }

  /// The word in `pool` that `typed` loosely means (`near`), the closest (the first of those as close). `typed` and the
  /// pool's words are lowercased.
  public static func nearest<S: StringProtocol>(_ typed: S, in pool: [String], reach: Reach = .edits) -> String? {
    let limit = allowance(typed.count)
    guard limit > 0, let first = typed.first, typed.allSatisfy(\.isLetter) else { return nil }
    let a = Array(typed)
    let swapOnly = reach == .swap || a.count == 4
    var best: (word: String, distance: Int)?
    // The first letter and the length first: most of the pool is passed over without a copy.
    for word in pool where word.first == first && word.count >= 4 && abs(word.count - a.count) <= (swapOnly ? 0 : limit) {
      let b = Array(word)
      guard a != b, let d = reaches(a, b, limit: limit, reach: reach) else { continue }
      if d < (best?.distance ?? .max) { best = (word, d) }
    }
    return best?.word
  }

  /// How many typos `a` is off `b`, when that's within its reach and `limit`.
  static func reaches(_ a: [Character], _ b: [Character], limit: Int, reach: Reach) -> Int? {
    if reach == .swap || a.count == 4 { return isSwap(a, b) ? 1 : nil }
    let d = distance(a, b, limit: limit)
    return d <= limit ? d : nil
  }

  /// `a` with one pair of neighbors swapped is `b`.
  static func isSwap(_ a: [Character], _ b: [Character]) -> Bool {
    guard a.count == b.count else { return false }
    var i = 0
    while i < a.count, a[i] == b[i] { i += 1 }
    guard i + 1 < a.count, a[i] == b[i + 1], a[i + 1] == b[i] else { return false }
    return a[(i + 2)...] == b[(i + 2)...]
  }

  /// Optimal string alignment distance (a swap of two neighbors counts one: "dakr", "githbu"), given up past `limit`.
  static func distance(_ a: [Character], _ b: [Character], limit: Int) -> Int {
    if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
    var before = [Int](), previous = Array(0...b.count), row = [Int](repeating: 0, count: b.count + 1)
    for i in 1...a.count {
      row[0] = i
      var lowest = i
      for j in 1...b.count {
        var d = min(previous[j] + 1, row[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
        if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { d = min(d, before[j - 2] + 1) }
        row[j] = d
        lowest = min(lowest, d)
      }
      if lowest > limit { return limit + 1 }
      before = previous
      previous = row
    }
    return previous[b.count]
  }
}
