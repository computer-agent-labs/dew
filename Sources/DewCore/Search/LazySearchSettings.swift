import Foundation

/// Dew's settings as Lazy Search rows: every typed word must be one
/// of the setting's (its title, section, key, the words people use for it, its values), so a row is never a guess. The
/// row says the setting and its value now; ⏎ changes it when Help's cards may (`DewSettings.helpAccess`), else opens
/// Settings there. Words like "turn off" or "dark" say what to change it to.
@MainActor
public enum LazySearchSettings {
  public struct Row: Equatable, Sendable {
    public var key: String
    public var title: String
    public var section: String
    /// The value now, as the row shows it ("On", "Magic").
    public var shown: String
    /// What ⏎ sets, or nil: ⏎ opens Settings at the setting.
    public var target: String?
    /// "Turn off", "Switch to Dark", "Open".
    public var verb: String
  }

  /// The words people use for a setting, besides its own.
  static let aliases: [String: String] = [
    "theme": "dark mode light mode color colour scheme appearance magic custom night",
    "animations": "motion animate animation",
    "always-show-top-bar": "toolbar top bar hide auto",
    "address-bar-in-sidebar": "move address url bar website sidebar left right",
    "stoplight-island": "stoplights traffic lights window controls notch corner",
    "url-in-title-bar": "address url title bar",
    "reduce-hints": "hint hints",
    "tips": "nudge nudges tip",
    "pinned-pages-first": "pinned locked pages first",
    "downloads-folder": "download downloads folder save",
    "notifications": "notification notify",
    "preview-links": "preview hover link links url",
    "third-party-cookies": "cookie cookies tracking block",
    "peek-favorite-links": "peek favorites favorite applet",
    "peek-pinned-page-links": "peek pinned locked",
    "keep-peek-open": "peek keep open stay switch tab badge",
    "link-preview": "mini-window miniwindow preview links other apps external",
    "local-projects": "localhost dev server project folder port",
    "local-projects-keep-servers": "localhost dev server npm run dev start stop quit",
    "mission-control-labels": "mission control expose exposé windows overview find spot overlay label labels",
    "search-engine": "search engine google duckduckgo bing ecosia kagi",
    "translation-language": "translate translation language",
    "shortcut-mapping": "shortcut shortcuts keyboard mapping modern classic traditional",  // Old name: Classic's, still searched for
    "single-key-shortcuts": "single key shortcuts keys",
    "shortcut-conflicts": "conflict conflicts shortcuts",
    "override-modifier": "override modifier hold",
    "unload-unused-pages": "unload sleep memory unused pages tabs",
    "unload-after": "unload after sleep memory pages tabs minutes hours timeout",
    "ask-before-keep-loaded": "ask keep loaded warning",
    "high-refresh-rate": "refresh rate 120hz promotion smooth plugged battery",
    "app-icon": "dock icon logo",
    "hardware-video-on-youtube": "hardware video youtube",
    "new-page-position": "new page tab open position top bottom list sidebar",
    "workspace-switch-landing": "workspace switch swipe change landing new page tab last visited",
    "page-after-closing": "when closing close page tab done previous last visited next list",
    "auto-picture-in-picture": "automatic picture in picture pip float video",
    "remember-side-page-per-workspace": "remember side page split screen workspace switch collapse close hide reopen",
    "close-side-page-on-navigation": "close side page split screen switch navigate page tab",
    "multiple-empty-pages": "allow multiple empty pages new page tab blank several many keep",
    "auto-collapse-ask-dew": "auto collapse ask dew agent sidebar panel close hide switch page new page workspace",
  ]

  /// Words that say what to do, not which setting: they pick the value of a switch ("turn off" → off).
  /// Only clear ones: "stop youtube video" mustn't offer turning off Hardware video. "Show" and "hide" turn a
  /// "Reduce …" setting the other way: showing hints is reducing them less.
  static let onWords: Set<String> = ["on", "enable", "show"]
  static let offWords: Set<String> = ["off", "disable", "hide"]
  static let actionWords: Set<String> = onWords.union(offWords).union(["turn", "switch", "set", "change", "toggle", "go", "mode", "to"])

  /// Pre-tokenized setting metadata built once instead of calling `HelpCatalog.words` on every keystroke.
  private struct IndexedSetting {
    let order: Int
    let setting: DewSetting
    let titleWords: [String]
    let otherWords: [String]
    /// The words a typo may be read as (`looseRows`): the title's, and the others', but never an action word (`actionWords`),
    /// which the exact read leaves out too ("shop" isn't "show", nor "made" "mode").
    let looseTitleWords: [String]
    let looseOtherWords: [String]
    let reduces: Bool
  }

  private static let indexedSettings: [IndexedSetting] = DewSettings.all.enumerated().compactMap { order, setting in
    // A list (Site Search's keywords) has its own command, Site Search settings, and no value to switch to. One with no
    // control (`DewSettings.noControlKeys`) has no row here either.
    // The default site settings are the site sheet's Default rows, which Lazy Search's Website settings opens.
    // The card-only ones (agents' access, passwords, Hindsight) are Settings' own search's.
    guard setting.key != "theme-colors", setting.list == nil, setting.cardOnly == nil, !DewSettings.noControlKeys.contains(setting.key),
          DewSettings.siteSetting(setting.key) == nil else { return nil }
    var values: [String] = []
    if case .choice(let choices) = setting.kind { values = choices }
    let keyWords = setting.key.replacingOccurrences(of: "-", with: " ")
    let titleWords = HelpCatalog.words("\(setting.title) \(keyWords)")
    let alias = aliases[setting.key] ?? ""
    let otherWords = HelpCatalog.words("\(setting.section) \(alias) \(values.joined(separator: " "))")
    return IndexedSetting(order: order, setting: setting, titleWords: titleWords, otherWords: otherWords,
                          looseTitleWords: titleWords.filter { !actionWords.contains($0) },
                          looseOtherWords: otherWords.filter { !actionWords.contains($0) },
                          reduces: setting.title.lowercased().hasPrefix("reduce"))
  }

  /// The settings matching `text`, at most `limit`, best first (most of the title's own words).
  public static func rows(for text: String, env: CommandEnvironment, limit: Int = 2) -> [Row] {
    rows(for: text, env: env, limit: limit, loose: false)
  }

  /// The settings `text` names with a typo or two ("dakr mode", "animatons": `LazySearchFuzzy`), read as the words
  /// they're near, for when none matches as typed (`rows(for:)`). Only for 1 to 4 words: a setting's name is short, and
  /// a pasted paragraph isn't read loosely.
  public static func looseRows(for text: String, env: CommandEnvironment, limit: Int = 2) -> [Row] {
    let count = text.split(whereSeparator: \.isWhitespace).count
    guard (1...4).contains(count) else { return [] }
    return rows(for: text, env: env, limit: limit, loose: true)
  }

  private static func rows(for text: String, env: CommandEnvironment, limit: Int, loose: Bool) -> [Row] {
    let typed = HelpCatalog.words(text)
    let typedWords = typed.filter { !actionWords.contains($0) }
    guard !typedWords.isEmpty, typedWords.joined().count >= 3 else { return [] }
    // "on" and "off" are among Help's stop words: read them from the text as typed.
    let raw = text.lowercased().split { !$0.isLetter }.map(String.init)
    func says(_ wanted: Set<String>) -> Bool { raw.contains(where: wanted.contains) }
    var found: [(row: Row, score: Int, order: Int)] = []
    for entry in indexedSettings {
      let setting = entry.setting
      let titleWords = entry.titleWords
      let otherWords = entry.otherWords
      func has(_ pool: [String], _ word: String) -> Bool {
        pool.contains { $0 == word || (word.count >= 3 && $0.hasPrefix(word)) }
      }
      // Loose: a word that isn't one of the setting's is read as the one it's a typo or two off: of the title, or of its
      // other words by two neighbors swapped (`LazySearchFuzzy.Reach`). The first with neither passes the setting over.
      var words = typedWords
      if loose {
        var changed = false
        var unmatched = false
        for (index, word) in typedWords.enumerated() where !(has(titleWords, word) || has(otherWords, word)) {
          guard let near = LazySearchFuzzy.nearest(word, in: entry.looseTitleWords)
                  ?? LazySearchFuzzy.nearest(word, in: entry.looseOtherWords, reach: .swap) else { unmatched = true; break }
          words[index] = near
          changed = true
        }
        guard changed, !unmatched else { continue }
      }
      guard words.allSatisfy({ has(titleWords, $0) || has(otherWords, $0) }) else { continue }
      // Not a switch this account doesn't have (`DewSettings.isHidden`).
      if DewSettings.isHidden(setting.key, env: env) { continue }
      let now = setting.get(env)
      var target: String?
      var verb = "Open"
      switch setting.kind {
      case .bool:
        // Only when the text says which way ("turn off animations", "toggle tips"): "youtube video" shouldn't offer to
        // turn off Hardware video on YouTube. A switch turned the wrong way is worse than Settings opening.
        let reduces = entry.reduces
        let wantsOn = says(["on", "enable"]) || says([reduces ? "hide" : "show"])
        let wantsOff = says(["off", "disable"]) || says([reduces ? "show" : "hide"])
        let on = now == "true"
        let want = wantsOff ? false : wantsOn ? true : !on
        if want != on, wantsOn || wantsOff || raw.contains("toggle") { target = String(want); verb = want ? "Turn on" : "Turn off" }
      case .choice(let choices):
        var named = choices.first(where: { choice in words.contains { $0.count >= 3 && choice.lowercased().hasPrefix($0) } })
        // A choice with an off (High refresh rate): "turn off" and "turn on" say which, as for a switch.
        if named == nil, let said = says(["off", "disable"]) ? "off" : says(["on", "enable"]) ? "on" : nil {
          named = try? DewSettings.check(setting.key, said).1
        }
        if let named, named != now {
          let word = HelpSettingChange.word(named, key: setting.key)
          target = named
          verb = "Switch to \(word.prefix(1).uppercased() + word.dropFirst())"
        }
      case .text, .list:
        break
      }
      // Changed from the bar only where Help's cards may change it, to a value a card may set; else Settings opens there.
      if let wanted = target, DewSettings.everydayValue(setting.key, wanted) == nil { target = nil; verb = "Open" }
      // Nor while it can't change (the theme in an incognito workspace): Settings there says why.
      if target != nil, DewSettings.unavailableReason(setting.key, env: env) != nil { target = nil; verb = "Open" }
      // The person's text (Tidy's instructions, up to 500 characters) on one line, cut short as Help's cards show it.
      var isText = false
      if case .text = setting.kind { isText = true }
      let shownValue = isText ? HelpSettingChange.short(now, text: true)
        : HelpSettingChange.word(now.replacingOccurrences(of: NSHomeDirectory(), with: "~"), key: setting.key)
      let shown = isText && !now.isEmpty ? shownValue : shownValue.prefix(1).uppercased() + shownValue.dropFirst()
      let score = words.filter { has(titleWords, $0) }.count
      found.append((Row(key: setting.key, title: setting.title, section: setting.section, shown: shown, target: target, verb: verb), score, entry.order))
    }
    return found.sorted { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }.prefix(limit).map(\.row)
  }

  /// The Settings pane a section is in (as `dew settings` names them).
  public static func category(_ section: String) -> PreferencesCategory {
    let wanted = section.lowercased()
    return PreferencesCategory.allCases.first { $0.name.lowercased() == wanted || $0.name.lowercased().hasPrefix(wanted) } ?? .general
  }
}
