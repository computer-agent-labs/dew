import Foundation

/// Help's word and value helpers, which Lazy Search, shortcuts and `dew settings` use too. Dew Agent's catalogue built from
/// them (`HelpEntry`) is the private side's (docs/public-repo.md).
public enum HelpCatalogue {
  /// Words too common to rank by.
  static let stopWords: Set<String> = ["a", "an", "the", "to", "of", "in", "on", "for", "and", "or", "is", "it", "i", "my", "me", "how",
                                       "do", "does", "can", "what", "where", "when", "with", "this", "that", "dew", "make", "get", "be"]

  static func words(_ text: String) -> [String] {
    text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !$0.isEmpty && !stopWords.contains($0) }
  }
}
