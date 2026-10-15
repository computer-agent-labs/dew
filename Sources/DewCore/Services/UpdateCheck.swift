import Foundation

/// The update feed's notes (`<description>`, written by the update publisher) as the plain text the
/// "An update is ready!" modal shows: one "• " line per note, the first `limit` of them.
public enum UpdateNotes {
  public static func plainText(fromFeedHTML html: String?, limit: Int = 3) -> String? {
    guard let html else { return nil }
    let items = matches(of: "<li>(.*?)</li>", in: html)
    if !items.isEmpty {
      var lines = items.prefix(limit).map { "• " + text($0) }
      if items.count > limit { lines.append("and \(items.count - limit) more") }
      return lines.joined(separator: "\n")
    }
    let plain = text(html)
    return plain.isEmpty ? nil : plain
  }

  private static func matches(of pattern: String, in string: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else { return [] }
    return regex.matches(in: string, range: NSRange(string.startIndex..., in: string)).compactMap { match in
      Range(match.range(at: 1), in: string).map { String(string[$0]) }
    }
  }

  /// Tags dropped, the entities Python's `html.escape` writes decoded, whitespace collapsed.
  private static func text(_ html: String) -> String {
    var string = html.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
    for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#x27;", "'"), ("&#39;", "'"), ("&amp;", "&")] {
      string = string.replacingOccurrences(of: entity, with: character)
    }
    return string.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}

/// When to check again after a background update check failed (the Mac fell asleep mid-download, the network
/// dropped): 5 minutes, then twice as long each time, never longer than Sparkle's own hourly check.
public struct UpdateRetry: Sendable {
  public private(set) var failures = 0

  public init() {}

  /// Records a failure; returns the wait before the next try.
  public mutating func failed() -> Duration {
    failures += 1
    return .seconds(min(5 * 60 * (1 << min(failures - 1, 4)), 60 * 60))
  }

  public mutating func succeeded() { failures = 0 }
}
