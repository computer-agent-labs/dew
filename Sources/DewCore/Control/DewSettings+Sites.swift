import Foundation

/// Settings › Websites › Site settings as settings `dew settings` and Help's cards change: the Default sheet's zoom, user
/// agent and permissions (`default-zoom`…), and each site's own (`site-zoom`…, a list whose items are the sites, by host
/// without "www."). Every change goes through `SitePreferenceEditor` on the app's own store, the path the site sheet takes,
/// so open pages, the engine's content settings, saving and sync follow as they do there. A site's item with no value is
/// the site taking the default (its row goes once nothing of its own is left, `SitePreferenceRules.matchesDefault`).
/// Not here: the ad blocker (the extension's own), third-party cookies, website data, sign-in grants and Tweaks.
@MainActor
extension DewSettings {
  /// What a site setting changes on a `PagePreference` row.
  public enum SiteField: Sendable, Equatable {
    case zoom, userAgent
    case permission(SitePermissionKind)
  }

  /// The site settings by the name after `default-` and `site-`, with the title the site sheet gives each row.
  nonisolated public static let siteFields: [(name: String, title: String, field: SiteField)] = [
    ("zoom", "Zoom", .zoom), ("user-agent", "User agent", .userAgent), ("autoplay", "Auto-play", .permission(.autoPlay)),
    ("location", "Location", .permission(.location)), ("notifications", "Notifications", .permission(.notifications)),
    ("camera", "Camera", .permission(.camera)), ("microphone", "Microphone", .permission(.microphone)),
  ]

  /// A site setting's key: its field and whether it's the Default sheet's (`default-…`) or each site's own (`site-…`).
  nonisolated public static func siteSetting(_ key: String) -> (field: SiteField, title: String, isDefault: Bool)? {
    for (name, title, field) in siteFields {
      if key == "default-\(name)" { return (field, title, true) }
      if key == "site-\(name)" { return (field, title, false) }
    }
    return nil
  }

  /// Every site setting's key (the defaults, then each site's own).
  nonisolated public static var siteSettingKeys: [String] { siteFields.map { "default-\($0.name)" } + siteFields.map { "site-\($0.name)" } }

  /// The values a site setting takes, as the site sheet's pickers name them. A site's user agent has no "Dew": the
  /// sheet's Dew is the site taking the default, which removing its value does.
  nonisolated public static func siteWords(_ field: SiteField, isDefault: Bool) -> [String] {
    switch field {
    case .zoom: return (5...20).map { "\($0 * 10)%" }
    case .userAgent: return (isDefault ? ["Dew"] : []) + SiteUserAgent.titles
    case .permission(let kind): return (isDefault ? kind.defaultRowOptions : kind.options).map(\.text)
    }
  }

  /// Other spellings of a site setting's values, lowercased (`DewSetting.choiceAliases`): the zoom without "%", the
  /// permissions by the words people and scripts use.
  nonisolated static func siteAliases(_ field: SiteField, isDefault: Bool) -> [String: String] {
    let words = siteWords(field, isDefault: isDefault)
    var aliases: [String: String] = [:]
    switch field {
    case .zoom:
      // Any whole percent a page zooms to (⌘+ steps such as 125% or 67%, kept by "Keep 125%" or an import), so a
      // value Dew reads back can be set again (a card's Undo); the sheet's own steps stay the listed choices.
      for percent in zoomPercents { aliases["\(percent)"] = "\(percent)%"; aliases["\(percent)%"] = "\(percent)%" }
    case .userAgent:
      break
    case .permission:
      let spellings: [String: [String]] = [
        "Allow": ["allow", "always", "allowed", "on"],
        "Ask me first": ["ask", "ask-me-first", "ask first", "ask-first", "prompt"],
        "Never": ["never", "deny", "block", "blocked", "off"],
        "Silent only": ["silent", "silent-only", "muted", "mute"],
      ]
      for word in words { for spelling in spellings[word] ?? [] { aliases[spelling] = word } }
    }
    return aliases
  }

  /// The zooms a site setting takes, percent: the engine's range, 25% to 500%.
  nonisolated static let zoomPercents = 25...500

  /// `value` as a site setting keeps it (the picker's word), nil when it isn't one of its values.
  nonisolated public static func siteValue(_ value: String, field: SiteField, isDefault: Bool) -> String? {
    let given = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if let word = siteWords(field, isDefault: isDefault).first(where: { $0.caseInsensitiveCompare(given) == .orderedSame }) { return word }
    return siteAliases(field, isDefault: isDefault)[given.lowercased()]
  }

  /// What a site's own setting takes, for its refusals: the sheet's values (zoom: any whole percent in its range too).
  nonisolated static func siteExpected(_ field: SiteField) -> String {
    field == .zoom ? "50% to 200%, in steps of 10 (any whole percent from 25% to 500%)" : siteWords(field, isDefault: false).joined(separator: ", ")
  }

  /// A site as a site setting's item: its host, lowercased, without "www.", a port or a path ("nytimes.com" from
  /// "https://www.nytimes.com/section"). Nil for no website (no dot, an extension's row, a name with spaces), and for a
  /// name with letters outside ASCII: the engine would turn "gооgle.com" (Cyrillic о) into another domain's punycode,
  /// so the card would name one site and change another. Pages' hosts reach the rows as punycode already.
  nonisolated public static func siteHost(_ name: String) -> String? {
    var text = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if text.contains("://") {
      guard let url = URL(string: text), ["http", "https"].contains(url.scheme ?? ""), let host = url.host() else { return nil }
      text = host
    } else if let end = text.firstIndex(where: { "/?#".contains($0) }) {
      text = String(text[..<end])
    }
    if let colon = text.lastIndex(of: ":"), text[text.index(after: colon)...].allSatisfy(\.isNumber) { text = String(text[..<colon]) }
    text = text.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    guard let host = PagePreference.normalizedHost(text), host == "localhost" || host.contains("."),
          !SitePreferenceRules.isExtensionHost(host),
          host.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == ".") }) else { return nil }
    return host
  }

  /// The plain settings and the list settings, for `all`.
  static var siteSettings: [DewSetting] {
    siteFields.map { defaultSiteSetting($0.name, title: $0.title, field: $0.field) }
      + siteFields.map { siteListSetting($0.name, title: $0.title, field: $0.field) }
  }

  /// The Default sheet's row: a choice of the picker's words.
  static func defaultSiteSetting(_ name: String, title: String, field: SiteField) -> DewSetting {
    let key = "default-\(name)"
    var setting = DewSetting(key, section: "Websites", title: "Default \(title.lowercased())", kind: .choice(siteWords(field, isDefault: true)),
                             keywords: siteKeywords(field) + " default every all websites sites",
                             get: { env in siteDefaultWord(field, env: env) ?? "" },
                             set: { env, value in try setSite(field, host: nil, word: value, env: env) })
    setting.choiceAliases = siteAliases(field, isDefault: true)
    return setting
  }

  /// A site's own row on its sheet: a list of the sites with a value of their own.
  static func siteListSetting(_ name: String, title: String, field: SiteField) -> DewSetting {
    let key = "site-\(name)"
    let expected = "a site and \(siteExpected(field)); remove it for the site to take the default"
    var setting = DewSetting(key, section: "Websites", title: title, kind: .list,
                             keywords: siteKeywords(field) + " this site website a site's own",
                             get: { env in siteItems(field, env: env).map(\.name).joined(separator: ", ") },
                             set: { _, value in throw DewSettingError.invalidValue(key: key, value: value, expected: expected) })
    setting.list = DewSettingList(
      one: "site", many: "sites", page: .websiteSettings(.settings),
      items: { env in siteItems(field, env: env) },
      check: { name, value in
        guard let host = siteHost(name) else { throw DewSettingError.invalidItem(key: key, item: name, reason: "It isn't a website's name, such as example.com.") }
        guard !value.isEmpty else { return (host, "") }
        guard let word = siteValue(value, field: field, isDefault: false) else {
          throw DewSettingError.invalidItem(key: key, item: name, reason: "It can be \(siteExpected(field)).")
        }
        return (host, word)
      },
      set: { env, name, value in try? setSite(field, host: name, word: value.isEmpty ? nil : value, env: env) },
      builtIn: { _ in nil },
      isBuiltIn: { _, _ in false })
    return setting
  }

  nonisolated static func siteKeywords(_ field: SiteField) -> String {
    switch field {
    case .zoom: return "zoom size bigger smaller larger text page scale magnify"
    case .userAgent: return "user agent browser pretend identify compatibility safari chrome edge mobile phone"
    case .permission(.autoPlay): return "autoplay auto-play video sound audio play mute silent"
    case .permission(.location): return "location geolocation where gps permission"
    case .permission(.notifications): return "notifications alerts push permission"
    case .permission(.camera): return "camera webcam video call permission"
    case .permission(.microphone): return "microphone mic audio call permission"
    }
  }

  // MARK: Reading and changing

  /// A row's own value for `field`, as the picker names it; nil when it takes the default's.
  static func siteWord(_ field: SiteField, of row: PagePreference) -> String? {
    switch field {
    case .zoom: return row.zoomFactor.map { "\(Int(($0 * 100).rounded()))%" }
    case .userAgent: return row.userAgent
    case .permission(let kind): return SitePreferenceRules.permission(kind, of: row)?.text
    }
  }

  /// The sites with a value of their own for `field`, each with it, as Settings lists them (an extension's row is the
  /// extension's, never a site).
  static func siteItems(_ field: SiteField, env: CommandEnvironment) -> [(name: String, value: String)] {
    guard let store = env.sitePreferences?.store else { return [] }
    var seen = Set<String>()
    return store.sitePreferences.compactMap { row in
      guard let host = PagePreference.normalizedHost(row.host), !host.isEmpty, !SitePreferenceRules.isExtensionHost(host),
            seen.insert(host).inserted, let word = siteWord(field, of: row) else { return nil }
      return (host, word)
    }
  }

  /// What every site without a value of its own gets: the Default sheet's value as it acts (its camera or microphone
  /// "Allow" from an older build is Ask).
  public static func siteDefaultWord(_ field: SiteField, env: CommandEnvironment) -> String? {
    guard let sites = env.sitePreferences else { return nil }
    let editor = SitePreferenceEditor(host: nil, store: sites.store)
    switch field {
    case .zoom: return "\(editor.zoomPercent)%"
    case .userAgent: return editor.userAgent ?? "Dew"
    case .permission(let kind): return editor.permission(kind).text
    }
  }

  /// Sets `field` for `host` (nil: the Default sheet's) to the picker's `word`, nil for the site to take the default,
  /// through the site sheet's own editor.
  static func setSite(_ field: SiteField, host: String?, word: String?, env: CommandEnvironment) throws {
    let key = (host == nil ? "default-" : "site-") + (siteFields.first { $0.field == field }?.name ?? "")
    guard let sites = env.sitePreferences else {
      throw DewSettingError.unavailable(key: key, reason: "site settings aren't available here.")
    }
    let editor = SitePreferenceEditor(host: host, store: sites.store, engine: sites.engine)
    switch field {
    case .zoom:
      guard let word else { editor.setZoomFactor(nil); return }
      guard let percent = Int(word.dropLast()) else { return }
      editor.setZoomPercent(percent)
    case .userAgent:
      editor.setUserAgent(word == "Dew" ? nil : word)
    case .permission(let kind):
      editor.setPermission(kind, word.flatMap { word in PagePreference.Permission.allCases.first { $0.text == word } })
    }
  }

  /// Whether setting `key` to `value` ("" for a site to take the default) would let pages use the location,
  /// notifications, camera or microphone without asking: what no outside agent does through `dew`, Full access or not
  /// (as with a page's own permission prompt, `DewPermissionPrompts`). The person's own `dew`, and Help's card, which the
  /// person presses, may.
  public static func allowsSitePermission(_ key: String, value: String, env: CommandEnvironment) -> Bool {
    // The key as `set` reads it, any case and "_" for "-" ("DEFAULT_LOCATION").
    guard let (field, _, isDefault) = siteSetting(setting(key)?.key ?? key), case .permission(let kind) = field, kind != .autoPlay else { return false }
    let empty = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let word = empty ? (isDefault ? nil : siteDefaultWord(field, env: env)) : siteValue(value, field: field, isDefault: isDefault)
    return word == PagePreference.Permission.always.text
  }

  /// Why an outside agent can't (`allowsSitePermission`).
  nonisolated public static let agentAllowRefusal = "only the person can let sites use the location, notifications, camera or microphone: "
    + "ask them to, in Settings › Websites › Site settings"
}
