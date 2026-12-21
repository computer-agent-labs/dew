import Foundation

/// Settings › Shortcuts' search field: which commands a search finds.
public enum ShortcutSearch {
  /// Whether `query` finds `command`: every word typed but the last is a whole word of the command's name, keywords or
  /// keys, and the last starts one (it's still being typed). Case and the punctuation around a word don't count
  /// ("(using" is "using"). An empty query finds every command.
  public static func matches(_ query: String, _ command: PaletteCommand) -> Bool {
    let terms = query.lowercased().split(separator: " ", omittingEmptySubsequences: true).map(String.init)
    guard let last = terms.last else { return true }
    var words = Set<String>()
    for word in "\(command.row.title) \(command.row.keywords ?? "")".lowercased().split(separator: " ", omittingEmptySubsequences: true) {
      words.insert(String(word))
      words.insert(word.trimmingCharacters(in: .punctuationCharacters))
    }
    for keys in command.shortcutStrings {
      for word in keys.lowercased().split(separator: " ", omittingEmptySubsequences: true) { words.insert(String(word)) }
    }
    return terms.dropLast().allSatisfy(words.contains) && words.contains { $0.hasPrefix(last) }
  }
}
