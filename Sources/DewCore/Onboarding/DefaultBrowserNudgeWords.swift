/// What the New Page's offer to make Dew the default browser says: it names the browser that opens links now.
public enum DefaultBrowserNudgeWords {
  /// `browser`: the default browser's name as macOS has it, nil when macOS names none.
  public static func line(browser: String?) -> String {
    "Don\u{2019}t let one link yoink you into \(browser.flatMap(everyday) ?? "another browser")"
  }

  /// A browser's name as people say it: "Google Chrome" is Chrome, "Brave Browser" is Brave.
  static func everyday(_ name: String) -> String? {
    var words = name.split(separator: " ")
    if words.count > 1, ["Google", "Microsoft", "Mozilla"].contains(words[0]) { words.removeFirst() }
    if words.count > 1, let extra = words.dropFirst().firstIndex(of: "Browser") { words.remove(at: extra) }
    return words.isEmpty ? nil : words.joined(separator: " ")
  }
}
