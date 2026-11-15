import Foundation

/// Help's word helpers, which Lazy Search uses too. Dew Agent's catalogue built from them (`HelpEntry`) is
/// the private side's (docs/public-repo.md).
public enum HelpCatalogue {
  /// Words too common to rank by.
  static let stopWords: Set<String> = ["a", "an", "the", "to", "of", "in", "on", "for", "and", "or", "is", "it", "i", "my", "me", "how",
                                       "do", "does", "can", "what", "where", "when", "with", "this", "that", "dew", "make", "get", "be"]

  /// One-letter words don't count (a digit does): "what's" splits into "what" and "s", and that "s" would match
  /// "Chrome's" and "page's".
  static func words(_ text: String) -> [String] {
    text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
      .filter { ($0.count > 1 || $0.first?.isNumber == true) && !stopWords.contains($0) }
  }
}
