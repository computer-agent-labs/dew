import Foundation

/// Every setting `dew settings` reads and changes, by a stable kebab-case key. Changes go through the same paths as the
/// Settings window (`CommandContext.setBoolPreference`, `colorScheme`, `CommandEnvironment.setMappingMode`, the command
/// settings store), so their side effects (engine preferences, palettes, the shortcut mapping) happen as they do there.
@MainActor
public struct DewSetting {
  public enum Kind: Equatable, Sendable {
    case bool
    case choice([String])
    case text
  }

  public let key: String
  /// The Settings window's section.
  public let section: String
  public let title: String
  public let kind: Kind
  public let get: @MainActor (CommandEnvironment) -> String
  /// Takes a value already checked against `kind` (`DewSettings.set`).
  public let set: @MainActor (CommandEnvironment, String) throws -> Void

  init(_ key: String, section: String, title: String, kind: Kind,
       get: @escaping @MainActor (CommandEnvironment) -> String, set: @escaping @MainActor (CommandEnvironment, String) throws -> Void) {
    self.key = key; self.section = section; self.title = title; self.kind = kind; self.get = get; self.set = set
  }

  static func bool(_ key: String, section: String, title: String, _ preference: AppPreference, inverted: Bool = false) -> DewSetting {
    DewSetting(key, section: section, title: title, kind: .bool,
               get: { String($0.context.boolPreference(preference) != inverted) },
               set: { env, value in env.context.setBoolPreference(preference, (value == "true") != inverted) })
  }

  static func command(_ key: String, section: String, title: String, _ path: WritableKeyPath<CommandSettings, Bool>,
                      inverted: Bool = false) -> DewSetting {
    DewSetting(key, section: section, title: title, kind: .bool,
               get: { String($0.settings.settings[keyPath: path] != inverted) },
               set: { env, value in env.settings.settings[keyPath: path] = (value == "true") != inverted })
  }
}

public enum DewSettingError: Error, Equatable, CustomStringConvertible {
  case unknownKey(String)
  case invalidValue(key: String, value: String, expected: String)

  public var description: String {
    switch self {
    case .unknownKey(let key): return "no setting \"\(key)\" (dew settings lists them)"
    case .invalidValue(let key, let value, let expected): return "\(key) can't be \"\(value)\": expected \(expected)"
    }
  }
}

@MainActor
public enum DewSettings {
  /// The "If shortcuts conflict…" choices, by the name `dew` shows (and live sync's `commandsettings` record).
  nonisolated static let conflictNames: [(String, ShortcutModePreference)] = [
    ("dew", .preferDew), ("dew-except-focus", .preferWebsiteInFocusMode), ("website", .preferWebsite),
  ]

  public static let all: [DewSetting] = [
    // General
    DewSetting("theme", section: "General", title: "Theme", kind: .choice(ColorSchemeSetting.allCases.map(\.rawValue)),
               get: { $0.context.colorScheme.rawValue },
               set: { env, value in env.context.colorScheme = ColorSchemeSetting(rawValue: value) ?? .magic }),
    // The Custom theme's colours as JSON (`CustomTheme`): {"dots":[{"hue":40,"chroma":0.8}],"intensity":0.5,"grain":0,
    // "appearance":"auto"}; setting it switches the theme to Custom.
    DewSetting("theme-colors", section: "General", title: "Custom theme colours (JSON)", kind: .text,
               get: { $0.context.customTheme.json },
               set: { env, value in
                 guard let theme = try? JSONDecoder().decode(CustomTheme.self, from: Data(value.utf8)) else {
                   throw DewSettingError.invalidValue(key: "theme-colors", value: value,
                                                      expected: "the theme as JSON, as `dew settings get theme-colors` prints it")
                 }
                 env.context.customTheme = theme
                 env.context.colorScheme = .custom
               }),
    .bool("animations", section: "General", title: "Allow animations", .enableAnimations),
    .bool("always-show-top-bar", section: "General", title: "Always show top bar", .enableAutoHideTopbar, inverted: true),
    .bool("url-in-title-bar", section: "General", title: "Show the URL in the title bar", .showUrlInTitleBar),
    .bool("reduce-hints", section: "General", title: "Reduce informational hints", .reduceHints),
    .bool("tips", section: "General", title: "Tips", .enableNudges),
    .bool("glass-background", section: "General", title: "Glass window background", .glassBackground),
    .bool("locked-pages-first", section: "General", title: "Keep locked pages first", .orderedLockedTabList),
    DewSetting("downloads-folder", section: "General", title: "Save downloads to (a folder, or \"ask\")", kind: .text,
               get: { $0.context.downloadsFolder?.path ?? "ask" },
               set: { env, value in
                 if value == "ask" { env.context.downloadsFolder = nil; return }
                 let path = (value as NSString).expandingTildeInPath
                 var isDirectory: ObjCBool = false
                 guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
                   throw DewSettingError.invalidValue(key: "downloads-folder", value: value, expected: "a folder that exists, or \"ask\"")
                 }
                 env.context.downloadsFolder = URL(fileURLWithPath: path, isDirectory: true)
               }),
    DewSetting("notifications", section: "General", title: "Notifications from webpages",
               kind: .choice(WebNotificationSetting.allCases.map(\.rawValue)),
               get: { $0.context.notificationSetting.rawValue },
               set: { env, value in env.context.notificationSetting = WebNotificationSetting(rawValue: value) ?? .all }),
    // Websites
    .bool("preview-links", section: "Websites", title: "Preview URL on hover", .showLinksOnHover),
    .bool("third-party-cookies", section: "Websites", title: "Third-party cookies", .allowThirdPartyCookies),
    .bool("peek-applet-links", section: "Websites", title: "Peek links from applets", .peekAppletLinks),
    .bool("peek-locked-page-links", section: "Websites", title: "Peek links from locked pages", .peekLockedPageLinks),
    // Search
    DewSetting("search-engine", section: "Search", title: "Search engine (a name, or a URL with [searchTerms])",
               kind: .text,
               get: { $0.settings.settings.preferredSearchEngine.rawValue },
               set: { env, value in env.settings.settings.preferredSearchEngine = try searchEngine(from: value) }),
    DewSetting("translation-language", section: "AI", title: "Translate pages to (a language name, like French)", kind: .text,
               get: { $0.context.preferredLanguage },
               set: { env, value in
                 guard let language = TranslationLanguage.all.first(where: { $0.name.caseInsensitiveCompare(value) == .orderedSame }) else {
                   throw DewSettingError.invalidValue(key: "translation-language", value: value, expected: "a language name, like French or English (US)")
                 }
                 env.context.preferredLanguage = language.name
               }),
    // Shortcuts
    DewSetting("shortcut-mapping", section: "Shortcuts", title: "Shortcut mapping", kind: .choice(ShortcutMappingMode.allCases.map(\.rawValue)),
               get: { $0.settings.settings.shortcutMappingMode.rawValue },
               set: { env, value in env.setMappingMode(ShortcutMappingMode(rawValue: value) ?? .modern) }),
    .command("single-key-shortcuts", section: "Shortcuts", title: "Single-key shortcuts (Traditional mapping)", \.enableSingleKeyShortcuts),
    DewSetting("shortcut-conflicts", section: "Shortcuts", title: "If shortcuts conflict, prefer", kind: .choice(conflictNames.map(\.0)),
               get: { env in conflictNames.first { $0.1 == env.settings.settings.shortcutPreference }?.0 ?? "dew-except-focus" },
               set: { env, value in
                 env.setShortcutPreference(conflictNames.first { $0.0 == value }?.1 ?? .preferWebsiteInFocusMode)
               }),
    DewSetting("override-modifier", section: "Shortcuts", title: "Hold to use the other side's shortcuts",
               kind: .choice(OverrideModifier.allCases.map(\.rawValue)),
               get: { $0.settings.settings.overrideModifier.rawValue },
               set: { env, value in env.settings.settings.overrideModifier = OverrideModifier(rawValue: value) ?? .function }),
    .command("search-from-any-app", section: "Shortcuts", title: "Search from any app", \.searchFromAnyApp),
    .command("same-key-for-focus-mode", section: "Shortcuts", title: "Enter and leave Focus mode with the same shortcut",
             \.mergeEnterAndExitFocusMode),
    .command("quit-protection", section: "Shortcuts", title: "Hold or double tap ⌘Q to quit", \.blockAccidentalQuitProtection, inverted: true),
    .command("expert-mode", section: "Shortcuts", title: "Cheat sheet expert mode", \.expertMode),
    .command("blur-behind-search", section: "Shortcuts", title: "Blur the background behind Lazy Search", \.allowBlurBehindModals),
    // Advanced
    .bool("unload-unused-pages", section: "Advanced", title: "Unload unused pages", .enableAutomaticPageSuspension),
    .bool("fade-unloaded-icons", section: "Advanced", title: "Fade icons of unloaded pages", .onlyColorLoadedTabIcons),
    .bool("high-refresh-rate", section: "Advanced", title: "High refresh rate (120 FPS; after a restart)", .prefer60FPS, inverted: true),
    .bool("hardware-video-on-youtube", section: "Advanced", title: "Hardware video on YouTube", .preferHardwareVideoOnYouTube),
    .bool("workspace-row", section: "Advanced", title: "Workspace row", .enableWorkspaceRow),
    .bool("command-line", section: "AI", title: "Allow agents", .allowCommandLineControl),
  ] + aiSwitches

  /// Settings › AI: "ai" (every feature) and "ai-<feature>" for each one (`AIControls`).
  static var aiSwitches: [DewSetting] {
    let master = DewSetting("ai", section: "AI", title: "AI (off: nothing is sent to an AI model)", kind: .bool,
                            get: { String($0.backend?.ai.enabled ?? false) },
                            set: { env, value in env.backend?.ai.enabled = value == "true" })
    return [master] + AIFeature.allCases.map { feature in
      DewSetting(feature.settingKey, section: "AI", title: feature.title, kind: .bool,
                 get: { String($0.backend?.ai.isSwitchedOn(feature) ?? false) },
                 set: { env, value in env.backend?.ai.set(feature, on: value == "true") })
    }
  }

  /// A built-in engine by name, or a web address with `[searchTerms]` in it. `%s`, which other browsers write, means the
  /// same, and an address ending in `=` gets it added. (Settings adds it to any query, but `?q=x` would search for `x` and
  /// the terms run together.) `SearchEngine(rawValue:)` takes any text as a template, and a search with that one goes
  /// nowhere.
  static func searchEngine(from text: String) throws -> SearchEngine {
    let builtIn = SearchEngine.allCases.first { engine in
      if case .custom = engine { return false }
      return engine.rawValue.caseInsensitiveCompare(text) == .orderedSame
    }
    if let builtIn { return builtIn }
    let placeholder = "[searchTerms]"
    var template = text.replacingOccurrences(of: "%s", with: placeholder)
    let invalid = DewSettingError.invalidValue(key: "search-engine", value: text, expected: "an engine's name (google, duckDuckGo…) or a web address with \(placeholder) in it")
    guard let url = URL(string: template.replacingOccurrences(of: placeholder, with: "x")), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
          url.host != nil else { throw invalid }
    if !template.contains(placeholder), template.hasSuffix("=") { template += placeholder }
    guard template.contains(placeholder) else { throw invalid }
    return .custom(template)
  }

  public static func setting(_ key: String) -> DewSetting? {
    let wanted = key.lowercased().replacingOccurrences(of: "_", with: "-")
    return all.first { $0.key == wanted }
  }

  /// Checks `value` against the setting's kind (yes/no/on/off/1/0 for switches) and applies it; returns the new value.
  @discardableResult
  public static func set(_ key: String, to value: String, env: CommandEnvironment) throws -> String {
    guard let setting = setting(key) else { throw DewSettingError.unknownKey(key) }
    let normalized: String
    switch setting.kind {
    case .bool:
      guard let flag = parseBool(value) else { throw DewSettingError.invalidValue(key: setting.key, value: value, expected: "on or off") }
      normalized = String(flag)
    case .choice(let choices):
      guard let match = choices.first(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) else {
        throw DewSettingError.invalidValue(key: setting.key, value: value, expected: choices.joined(separator: ", "))
      }
      normalized = match
    case .text:
      guard !value.isEmpty else { throw DewSettingError.invalidValue(key: setting.key, value: value, expected: "a value") }
      normalized = value
    }
    try setting.set(env, normalized)
    return setting.get(env)
  }

  public static func parseBool(_ value: String) -> Bool? {
    switch value.lowercased() {
    case "true", "on", "yes", "1", "enable", "enabled": return true
    case "false", "off", "no", "0", "disable", "disabled": return false
    default: return nil
    }
  }
}
