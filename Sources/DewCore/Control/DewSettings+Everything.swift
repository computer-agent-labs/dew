import Foundation

/// The rest of the Settings window as settings: the rows that are lists, choices only this person has (a workspace, an
/// installed extension), or switches kept outside the preferences. Each goes through the setter its own row uses. Dew Agent
/// changes them on a card the person answers. Those with `cardOnly` are never shown to or changed by `dew`.
@MainActor
extension DewSettings {
  /// Switches the private side keeps (by setting key), given at launch; one that isn't here isn't in this build.
  public struct Switch {
    /// Nil while it isn't there to switch.
    public var get: @MainActor () -> Bool?
    public var set: @MainActor (Bool) -> Void
    public init(get: @escaping @MainActor () -> Bool?, set: @escaping @MainActor (Bool) -> Void) { self.get = get; self.set = set }
  }
  public static var privateSwitches: [String: Switch] = [:]

  nonisolated static let agentsOwnReason = "it's what Dew Agent and other agents may do: the person changes it in Dew."
  nonisolated static let privacyReason = "it's the person's privacy: they change it in Dew."

  static let everything: [DewSetting] = [
    waypoints, otherLinks, appsWithoutAsking, alwaysShowTabBar, adBlocker, passwordManager,
    guarded(.bool("fill-cards-addresses", section: "Passwords & AutoFill", title: "Fill cards and addresses with Dew", .fillCardsAndAddresses,
                  keywords: "autofill credit card payment address shipping"), privacyReason),
    guarded(.bool("keep-apple-passwords-connected", section: "Passwords & AutoFill", title: "Stay connected after you quit Dew",
                  .passwordsStayConnected, keywords: "apple passwords icloud pairing"), privacyReason),
    neverTranslate,
    guarded(.bool("full-access", section: PreferencesCategory.agentAccessHost.name, title: OutsideAgentAccess.fullAccessTitle, .agentsFullAccess,
                  keywords: "agents permission confirmations certificate cookies"), agentsOwnReason),
    aiSwitch("auto-mode", title: "Auto mode", keywords: "auto mode approve without asking steps",
             get: { $0.dewAgentSettings.autoMode }, set: { $0.dewAgentSettings.autoMode = $1 }),
    aiSwitch("auto-mode-sites", title: "Let auto mode decide sites", keywords: "auto mode site card website access",
             get: { _ in DewAgentSiteSettings.autoDecide }, set: { DewAgentSiteSettings.autoDecide = $1 }),
    aiSwitch("auto-mode-sign-ins", title: "Let auto mode allow sign-ins", keywords: "auto mode login sign in password touch id",
             get: { _ in DewAgentSignInSettings.autoAllow }, set: { DewAgentSignInSettings.autoAllow = $1 }),
    privateSwitch("coordinate-agents", title: "Coordinate without asking", keywords: "let dew agent message coordinate your agents"),
    privateSwitch("use-mcps", title: "Use MCPs", keywords: "mcp servers tools connector"),
  ] + AIFeature.allCases.filter { !$0.syncs }.map { feature in
    aiSwitch(feature.settingKey, title: feature.title, keywords: feature == .files ? "folders documents" : "claude codex sessions",
             get: { $0.ai.isSwitchedOn(feature) }, set: { $0.ai.set(feature, on: $1) })
  } + hindsight

  /// Why a setting isn't here now, by key (`isHidden`, `unavailableReason`).
  static let unavailable: [String: @MainActor (CommandEnvironment) -> String?] =
    Dictionary(uniqueKeysWithValues: everything.compactMap { setting in setting.unavailable.map { (setting.key, $0) } })

  /// Every setting has a Dew Agent card. `dew` leaves out the ones only the person sees (`DewSetting.cardOnly`).
  static func guarded(_ setting: DewSetting, _ why: String) -> DewSetting {
    var setting = setting
    setting.cardOnly = why
    return setting
  }

  static func aiSwitch(_ key: String, title: String, keywords: String, get: @escaping @MainActor (DewBackend) -> Bool,
                       set: @escaping @MainActor (DewBackend, Bool) -> Void) -> DewSetting {
    var setting = DewSetting(key, section: "AI", title: title, kind: .bool, keywords: keywords,
                             get: { String($0.backend.map(get) ?? false) },
                             set: { env, value in if let backend = env.backend { set(backend, value == "true") } })
    setting.unavailable = { $0.backend == nil ? "this copy of Dew doesn't have AI." : nil }
    return guarded(setting, agentsOwnReason)
  }

  static func privateSwitch(_ key: String, title: String, keywords: String) -> DewSetting {
    var setting = DewSetting(key, section: "AI", title: title, kind: .bool, keywords: keywords,
                             get: { _ in String(privateSwitches[key]?.get() ?? false) },
                             set: { _, value in privateSwitches[key]?.set(value == "true") })
    setting.unavailable = { _ in privateSwitches[key]?.get() == nil ? "this copy of Dew doesn't have it." : nil }
    return guarded(setting, agentsOwnReason)
  }

  // MARK: Workspaces for links

  /// The workspaces links can open in: the person's own.
  private static func linkWorkspaces(_ env: CommandEnvironment) -> [(id: UUID, title: String)] {
    env.context.workspaces.filter { !$0.isBuiltIn && !$0.isPrivate }.map { ($0.id, $0.title) }
  }

  /// "Other links open in"'s first choice. A workspace of that name shows with its id.
  nonisolated private static let currentWorkspaceWord = "Current workspace"

  /// A workspace as a setting's value: its name, with the start of its id when another choice has the same name.
  private static func word(_ id: UUID, env: CommandEnvironment) -> String {
    let all = linkWorkspaces(env)
    let title = all.first { $0.id == id }?.title ?? env.context.archivedWorkspaces.first { $0.id == id }?.title ?? String(id.uuidString.prefix(8).lowercased())
    let shared = title.caseInsensitiveCompare(currentWorkspaceWord) == .orderedSame
      || all.filter { $0.title.caseInsensitiveCompare(title) == .orderedSame }.count > 1
    return shared ? "\(title) (\(id.uuidString.prefix(8).lowercased()))" : title
  }

  /// The workspace a value names, by name, by `word`, or by its id or the start of it.
  private static func workspace(_ value: String, key: String, env: CommandEnvironment, includeCurrent: Bool = false) throws -> UUID {
    let given = value.trimmingCharacters(in: .whitespacesAndNewlines)
    let all = linkWorkspaces(env)
    if let exact = all.first(where: { word($0.id, env: env).caseInsensitiveCompare(given) == .orderedSame }) { return exact.id }
    if given.count >= 8, let byID = all.first(where: { $0.id.uuidString.lowercased().hasPrefix(given.lowercased()) }) { return byID.id }
    // A waypoint already on an archived workspace (paused) can be put back there by Undo.
    if let archived = env.context.archivedWorkspaces.first(where: { $0.title.caseInsensitiveCompare(given) == .orderedSame }) { return archived.id }
    let choices = (includeCurrent ? [currentWorkspaceWord] : []) + all.map { word($0.id, env: env) }
    throw DewSettingError.invalidValue(key: key, value: value, expected: "a workspace: " + choices.joined(separator: ", "))
  }

  /// Settings › Pages & Links › Waypoints: which workspace a link from another app opens in. An item is the text a link
  /// contains, or "exactly <address>".
  static var waypoints: DewSetting {
    let key = "waypoints"
    let exactly = "exactly "
    func name(_ rule: LinkRule) -> String { (rule.match == .exactly ? exactly : "") + rule.comparedText }
    var setting = DewSetting(key, section: "Pages & Links", title: "Waypoints", kind: .list,
                             keywords: "waypoint rule always open site links in workspace from other apps route air traffic",
                             get: { $0.context.linkRules.map(name).joined(separator: ", ") },
                             set: { _, value in throw DewSettingError.invalidValue(key: key, value: value, expected: "a site or address, and a workspace") })
    var list = DewSettingList(
      one: "waypoint", many: "waypoints", page: .pagesAndLinks,
      items: { env in env.context.linkRules.map { (name($0), word($0.workspaceID, env: env)) } },
      check: { item, value in
        let exact = item.lowercased().hasPrefix(exactly)
        let rule = LinkRule(match: exact ? .exactly : .contains, text: exact ? String(item.dropFirst(exactly.count)) : item,
                            workspaceID: UUID())
        guard !rule.isEmpty else { throw DewSettingError.invalidItem(key: key, item: item, reason: "It needs a site or an address, such as github.com.") }
        return ((exact ? exactly : "") + rule.comparedText, value)
      },
      set: { env, item, value in
        let old = env.context.linkRules.first { name($0) == item }
        if value.isEmpty { if let old { env.context.removeLinkRule(id: old.id) }; return }
        guard let id = try? workspace(value, key: key, env: env) else { return }
        if var rule = old { rule.workspaceID = id; env.context.updateLinkRule(rule); return }
        let exact = item.hasPrefix(exactly)
        env.context.saveLinkRule(LinkRule(match: exact ? .exactly : .contains, text: exact ? String(item.dropFirst(exactly.count)) : item, workspaceID: id))
      },
      builtIn: { _ in nil }, isBuiltIn: { _, _ in false })
    list.resolve = { env, value in word(try workspace(value, key: key, env: env), env: env) }
    setting.list = list
    return setting
  }

  /// Waypoints' footer, "Other links open in": where a link no waypoint matches opens, and what the mini-window's Keep in
  /// button names.
  static var otherLinks: DewSetting {
    let key = "other-links-open-in"
    let current = PagePreference.OpenInWorkspace.currentWorkspace
    let currentWord = currentWorkspaceWord
    var setting = DewSetting(key, section: "Pages & Links", title: "Other links open in", kind: .text,
                             keywords: "mini-window miniwindow keep in button current workspace links from other apps unmatched default workspace",
                             get: { env in
                               guard let sites = env.sitePreferences else { return currentWord }
                               // One that's gone is the current workspace, as a link has it (`OpenInWorkspaceUseCase`).
                               let id = SitePreferenceEditor(host: nil, store: sites.store).openIn.workspaceID
                               return linkWorkspaces(env).first { $0.id == id }.map { word($0.id, env: env) } ?? currentWord
                             },
                             set: { env, value in
                               guard let sites = env.sitePreferences else { return }
                               let editor = SitePreferenceEditor(host: nil, store: sites.store, engine: sites.engine)
                               editor.setOpenIn(value == currentWord ? current : .init(workspaceID: try workspace(value, key: key, env: env, includeCurrent: true)))
                             })
    setting.options = { env in [currentWord] + linkWorkspaces(env).map { word($0.id, env: env) } }
    setting.resolve = { env, value in
      value.caseInsensitiveCompare(currentWord) == .orderedSame ? currentWord : word(try workspace(value, key: key, env: env, includeCurrent: true), env: env)
    }
    setting.unavailable = { $0.sitePreferences == nil ? "link settings aren't available here." : nil }
    setting.reportWords = [currentWord: "current-workspace"]
    return setting
  }

  /// Settings › Pages & Links › "Apps a page can open without asking", by bundle id.
  static var appsWithoutAsking: DewSetting {
    let key = "apps-without-asking"
    var setting = DewSetting(key, section: "Pages & Links", title: SettingsSearch.appsWithoutAskingTitle, kind: .list,
                             keywords: "always open app zoom slack external protocol links",
                             get: { $0.context.appsOpenedWithoutAsking.joined(separator: ", ") },
                             set: { _, value in throw DewSettingError.invalidValue(key: key, value: value, expected: "an app's bundle id and allowed") })
    setting.list = DewSettingList(
      one: "app", many: "apps", page: .pagesAndLinks,
      items: { env in env.context.appsOpenedWithoutAsking.map { ($0, "allowed") } },
      check: { item, value in
        let id = item.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.contains("."), !id.contains(" ") else {
          throw DewSettingError.invalidItem(key: key, item: item, reason: "It needs the app's bundle id, such as us.zoom.xos.")
        }
        return (id, try onWord("allowed", value, key: key, item: item))
      },
      set: { env, id, value in
        env.context.appsOpenedWithoutAsking.removeAll { $0 == id }
        if !value.isEmpty { env.context.appsOpenedWithoutAsking.append(id) }
      },
      builtIn: { _ in nil }, isBuiltIn: { _, _ in false })
    return guarded(setting, privacyReason)
  }

  /// A list of plain names (on it or not): `word` for on, "" for off.
  nonisolated private static func onWord(_ word: String, _ value: String, key: String, item: String) throws -> String {
    if value.isEmpty { return "" }
    if value.caseInsensitiveCompare(word) == .orderedSame { return word }
    guard let on = parseBool(value) else { throw DewSettingError.invalidItem(key: key, item: item, reason: "It's \(word), or empty to remove it.") }
    return on ? word : ""
  }

  /// Settings › AI › "Never offer to translate", by the language's name.
  static var neverTranslate: DewSetting {
    let key = "never-translate"
    let named: @Sendable (String) -> String = { Locale.current.localizedString(forLanguageCode: $0) ?? $0 }
    let code: @Sendable (String) -> String? = { text in
      Locale.LanguageCode.isoLanguageCodes.map(\.identifier).first { id in
        [id, named(id), Locale(identifier: "en").localizedString(forLanguageCode: id) ?? id].contains { $0.caseInsensitiveCompare(text) == .orderedSame }
      }
    }
    var setting = DewSetting(key, section: "AI", title: "Never offer to translate", kind: .list, keywords: "language translate translation offer stop",
                             get: { $0.context.languagesWithTranslationDisabled.map(named).joined(separator: ", ") },
                             set: { _, value in throw DewSettingError.invalidValue(key: key, value: value, expected: "a language and never") })
    setting.list = DewSettingList(
      one: "language", many: "languages", page: .dewAgent,
      items: { env in env.context.languagesWithTranslationDisabled.map { (named($0), "never") } },
      check: { item, value in
        guard let found = code(item.trimmingCharacters(in: .whitespacesAndNewlines)) else {
          throw DewSettingError.invalidItem(key: key, item: item, reason: "It isn't a language Dew knows, such as French.")
        }
        return (named(found), try onWord("never", value, key: key, item: item))
      },
      set: { env, item, value in
        guard let found = code(item) else { return }
        env.context.languagesWithTranslationDisabled.removeAll { $0 == found }
        if !value.isEmpty { env.context.languagesWithTranslationDisabled.append(found) }
      },
      builtIn: { _ in nil }, isBuiltIn: { _, _ in false })
    return setting
  }

  /// Settings › Appearance › "Always show the tab bar": only with the sidebar at the top or the bottom.
  static var alwaysShowTabBar: DewSetting {
    var setting = DewSetting("always-show-tab-bar", section: "Appearance", title: "Always show the tab bar", kind: .bool,
                             keywords: "strip pills tab bar hide show top bottom",
                             get: { String($0.context.chrome.leftPanelShowing && !$0.context.chrome.leftPanelFloating) },
                             set: { env, value in env.context.setLeftPanel(showing: value == "true", floating: value != "true") })
    setting.unavailable = { $0.context.sidebarPlacement.isHorizontal ? nil : "it's for the sidebar at the top or the bottom." }
    return setting
  }

  // MARK: The ad blocker and the password manager

  static var adBlocker: DewSetting {
    extensionDefault("ad-blocker", section: "Websites", title: "Ad blocker", keywords: "ublock adblock trackers ads block privacy",
                     choices: \.adBlockerChoices, now: { $0.shownDefault(.adBlocker) }, set: { $0.setDefaultAdBlocker($1) })
  }

  static var passwordManager: DewSetting {
    extensionDefault("password-manager", section: "Passwords & AutoFill", title: "Password manager",
                     keywords: "1password bitwarden lastpass keychain logins default", choices: \.passwordManagerChoices,
                     now: { $0.shownDefault(.passwordManager) }, set: { $0.setDefaultPasswordManager($1) })
  }

  private static func extensionDefault(_ key: String, section: String, title: String, keywords: String,
                                       choices: @escaping (any ExtensionDefaultsProviding) -> [ExtensionDefaultChoice],
                                       now: @escaping @MainActor (any ExtensionDefaultsProviding) -> String,
                                       set: @escaping @MainActor (any ExtensionDefaultsProviding, String) -> Void) -> DewSetting {
    func provider(_ env: CommandEnvironment) -> (any ExtensionDefaultsProviding)? { env.extensions as? any ExtensionDefaultsProviding }
    func choice(_ value: String, _ env: CommandEnvironment) throws -> ExtensionDefaultChoice {
      let all = provider(env).map(choices) ?? []
      let wanted = parseBool(value) == false ? ExtensionDefaults.off : value
      guard let found = all.first(where: { $0.id == wanted || $0.title.caseInsensitiveCompare(wanted) == .orderedSame }) else {
        throw DewSettingError.invalidValue(key: key, value: value, expected: all.map(\.title).joined(separator: ", "))
      }
      return found
    }
    var setting = DewSetting(key, section: section, title: title, kind: .text, keywords: keywords,
                             get: { env in
                               guard let provider = provider(env) else { return "" }
                               let id = now(provider)
                               return choices(provider).first { $0.id == id }?.title ?? id
                             },
                             set: { env, value in
                               let picked = try choice(value, env)
                               if let provider = provider(env) { set(provider, picked.id) }
                             })
    setting.options = { env in (provider(env).map(choices) ?? []).map(\.title) }
    setting.resolve = { env, value in try choice(value, env).title }
    setting.unavailable = { provider($0) == nil ? "extensions aren't available here." : nil }
    return guarded(setting, privacyReason)
  }

  // MARK: Hindsight

  nonisolated static let hindsightKeep: [(months: Int?, word: String)] = [(3, "3 months"), (6, "6 months"), (nil, "A year"), (24, "2 years"), (0, "Always")]

  /// Whether `word` keeps pages for less time than `other` (Always is the longest).
  nonisolated static func keepsLess(_ word: String, than other: String) -> Bool {
    func months(_ word: String) -> Int {
      let kept = hindsightKeep.first { $0.word == word }.map { $0.months ?? HindsightSettings.defaultKeepMonths } ?? 0
      return kept == 0 ? .max : kept
    }
    return months(word) < months(other)
  }

  static var hindsight: [DewSetting] {
    func ready(_ setting: DewSetting) -> DewSetting {
      var setting = setting
      let needsOn = setting.key != "hindsight"
      setting.unavailable = { env in
        guard let hindsight = env.context.hindsight else { return "this copy of Dew doesn't have Hindsight." }
        return needsOn && !hindsight.isOn ? "Hindsight is off: turn on hindsight first." : nil
      }
      return guarded(setting, privacyReason)
    }
    var on = DewSetting("hindsight", section: "AI", title: "Hindsight", kind: .bool, keywords: "history memory recall remember pages i read search text",
                        get: { String($0.context.hindsight?.isOn ?? false) },
                        set: { env, value in
                          guard let hindsight = env.context.hindsight else { return }
                          if value == "true" { hindsight.turnOn() } else { Task { await hindsight.turnOff() } }
                        })
    // Awaited on the card, so what it says is what's so: turning off deletes what was kept.
    on.perform = { env, _, value in
      guard value == "false" else { return false }
      await env.context.hindsight?.turnOff()
      return true
    }
    let keep = DewSetting("hindsight-keep", section: "AI", title: "Keep pages for", kind: .choice(hindsightKeep.map(\.word)),
                          keywords: "hindsight history retention how long months",
                          get: { env in
                            let months = env.context.hindsight?.preferences.settings.keepMonths
                            return hindsightKeep.first { $0.months == months }?.word ?? "A year"
                          },
                          set: { env, value in
                            if let row = hindsightKeep.first(where: { $0.word == value }) { env.context.hindsight?.setKeepMonths(row.months) }
                          })
    let kinds = HindsightCategory.allCases.map { kind in
      DewSetting("hindsight-\(kind.rawValue)", section: "AI", title: "Keep \(kind.rawValue)", kind: .bool, keywords: "hindsight sites kept",
                 get: { String($0.context.hindsight?.preferences.settings.alsoKeep.contains(kind) ?? false) },
                 set: { env, value in env.context.hindsight?.setAlsoKeep(kind, value == "true") })
    }
    let key = "hindsight-skip"
    var skip = DewSetting(key, section: "AI", title: "Sites you skip", kind: .list, keywords: "hindsight exclude site private don't keep",
                          get: { ($0.context.hindsight?.preferences.settings.excludedSites ?? []).sorted().joined(separator: ", ") },
                          set: { _, value in throw DewSettingError.invalidValue(key: key, value: value, expected: "a site and skip") })
    skip.list = DewSettingList(
      one: "site", many: "sites", page: .hindsightHost,
      items: { env in (env.context.hindsight?.preferences.settings.excludedSites ?? []).sorted().map { ($0, "skip") } },
      check: { item, value in
        guard let host = siteHost(item) else { throw DewSettingError.invalidItem(key: key, item: item, reason: "It isn't a website's name, such as example.com.") }
        return (host, try onWord("skip", value, key: key, item: item))
      },
      set: { env, site, value in
        guard let hindsight = env.context.hindsight else { return }
        if value.isEmpty { hindsight.include(site: site) } else if let url = URL(string: "https://\(site)") { Task { await hindsight.exclude(siteOf: url) } }
      },
      builtIn: { _ in nil }, isBuiltIn: { _, _ in false })
    skip.perform = { env, site, value in
      guard !value.isEmpty, let site, let url = URL(string: "https://\(site)") else { return false }
      await env.context.hindsight?.exclude(siteOf: url)
      return true
    }
    return ([on, keep] + kinds + [skip]).map(ready)
  }

  /// Where each is, as Dew Agent says it (`UIAnchors.settingsWithoutAnchor`): their rows have Settings search's own anchors.
  nonisolated static let everythingPlaces: [String: String] = [
    "waypoints": "Settings › Pages & Links › Waypoints",
    "other-links-open-in": "Settings › Pages & Links › Waypoints, at the bottom",
    "apps-without-asking": "Settings › Pages & Links › Apps a page can open without asking",
    "always-show-tab-bar": "Settings › Appearance › Always show the tab bar",
    "ad-blocker": "Settings › Websites › Ad blocker",
    "password-manager": "Settings › Passwords & AutoFill › Password manager",
    "fill-cards-addresses": "Settings › Passwords & AutoFill › Fill cards and addresses with Dew",
    "keep-apple-passwords-connected": "Settings › Passwords & AutoFill, with Apple Passwords the password manager",
    "never-translate": "Settings › AI › Page features › Never offer to translate",
    "full-access": "Settings › AI › Outside agents › Full access",
    "auto-mode": "Settings › AI › Auto mode",
    "auto-mode-sites": "Settings › AI › Auto mode, in its sheet",
    "auto-mode-sign-ins": "Settings › AI › Auto mode, in its sheet",
    "coordinate-agents": "Settings › AI › Coordinate without asking",
    "use-mcps": "Settings › AI › Use MCPs",
    "ai-files": "Settings › AI › Use your files",
    "ai-agents": "Settings › AI › Message your agents",
    "hindsight": "Settings › AI › Hindsight",
    "hindsight-keep": "Settings › AI › Hindsight, in its sheet",
    "hindsight-mail": "Settings › AI › Hindsight, in its sheet",
    "hindsight-chat": "Settings › AI › Hindsight, in its sheet",
    "hindsight-banking": "Settings › AI › Hindsight, in its sheet",
    "hindsight-health": "Settings › AI › Hindsight, in its sheet",
    "hindsight-skip": "Settings › AI › Hindsight, in its sheet",
  ]
}
