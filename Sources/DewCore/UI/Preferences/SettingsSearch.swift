import Foundation

/// Settings' search: every row of the Settings window a
/// person may look for, by the words on screen, so typing in the title row's field lists them and a pick jumps to the
/// row. `SettingsSearchSourceTests` checks each label and subtitle is written in the Settings sources, and that every
/// row there is here or on `unsearched`.
public struct SettingsSearchEntry: Equatable, Sendable {
  /// What the row's view is tagged (`.uiAnchor`): `settings.<key>` for a setting `dew settings` knows, else
  /// `preferences.find.<id>`; a tab's own entry is `preferences.category.<name>`.
  public var anchor: String
  /// The row's title as shown.
  public var label: String
  /// The tab it's on.
  public var tab: PreferencesCategory
  /// The group's label over its card; nil for a row in a card without one (AI's switch, Shortcuts).
  public var group: String?
  /// The row's grey line as shown (weighed least).
  public var subtitle: String
  /// Words it's asked for by that the screen doesn't say ("dark mode" for Theme), weighed below the label.
  public var keywords: String
  /// The `dew settings` key, for a row whose control the results show live.
  public var settingKey: String?
  /// A row that shows only while another is on: that one's anchor. The jump lands there while the row is hidden.
  public var revealedBy: String?
  /// A row that opens a page of its own (Site Search, Website data, Agent access).
  public var opens: PreferencesCategory?

  public init(anchor: String, label: String, tab: PreferencesCategory, group: String? = nil, subtitle: String = "",
              keywords: String = "", settingKey: String? = nil, revealedBy: String? = nil, opens: PreferencesCategory? = nil) {
    self.anchor = anchor; self.label = label; self.tab = tab; self.group = group; self.subtitle = subtitle
    self.keywords = keywords; self.settingKey = settingKey; self.revealedBy = revealedBy; self.opens = opens
  }

  /// "General › Look", the grey line under a result.
  public var path: String { isTab ? "Tab" : [tab.name, group].compactMap { $0 }.joined(separator: " › ") }
  /// A tab's own entry (Profiles, Passwords & AutoFill): the jump opens the tab and lights nothing; its place reads "Tab".
  public var isTab: Bool { anchor.hasPrefix("preferences.category.") }
}

@MainActor
public enum SettingsSearch {
  /// A setting's row: the label and tab come from `UIAnchors.place(for:)` (what Dew Agent's guides point at), the rest from
  /// here. Keyed by `dew settings` key.
  struct Extra {
    var group: String?
    var subtitle = ""
    var keywords = ""
    var revealedBy: String?
  }

  static let extras: [String: Extra] = [
    // General
    "quit-protection": Extra(group: "Basics", subtitle: "⌘Q asks first, so you don't quit by accident.", keywords: "quit close confirm"),
    "tips": Extra(group: "Basics", subtitle: "Small notes that point out features and their keys.", keywords: "hints nudges"),
    "reduce-hints": Extra(group: "Basics", subtitle: "Fewer tips and shortcut hints. Tooltips wait a little longer.",
                          keywords: "fewer hints tooltips nudges"),
    "page-previews": Extra(group: "Basics", subtitle: "Rest the pointer on a page in the sidebar to see it.", keywords: "hover preview thumbnail"),
    "suggestions": Extra(group: "Basics", subtitle: "Dew suggests a change when you repeat something."),
    "usage-stats": Extra(group: "Basics", subtitle: "Tells the Dew team which features you use. Never your pages, sites or typing."),
    "nightly-updates": Extra(group: "Basics", subtitle: "Get new versions every 3 hours, before everyone else. They may have more bugs.",
                             keywords: "beta update channel"),
    "search-engine": Extra(group: "Search", subtitle: "Where Lazy Search sends a search.", keywords: "google duckduckgo bing kagi default"),
    "blur-behind-search": Extra(group: "Search", subtitle: "Softens the page behind it, so you can focus on the search."),
    "theme": Extra(group: "Look", keywords: "appearance colours colors light dark mode night personal"),
    "app-icon": Extra(group: "Look", subtitle: "Dew's icon in the Dock while it's open, light or dark with your Mac.", keywords: "dock"),
    "animations": Extra(group: "Look", subtitle: "Turn them off to make Dew feel snappier.", keywords: "motion reduce speed"),
    "always-show-top-bar": Extra(group: "Look", subtitle: "When off, move the pointer to the top of the window to bring it back.", keywords: "toolbar hide"),
    "url-in-title-bar": Extra(group: "Look", subtitle: "Hover it to see the full address.", keywords: "url address domain"),
    "downloads-folder": Extra(group: "Basics", keywords: "download folder save location"),
    // Pages & Links
    "link-preview": Extra(group: "Links from other apps", subtitle: LinkPreviewMode.settingSubtitle),
    "preview-links": Extra(group: "Hover and peek", subtitle: "The address shows at the bottom of the page.", keywords: "url status bar"),
    "peek-favorite-links": Extra(group: "Hover and peek", subtitle: "Links to other sites show over the favorite. ⌘-click opens them as a page.", keywords: "favorite applet"),
    "peek-pinned-page-links": Extra(group: "Hover and peek", subtitle: "Links to other sites show over the pinned page. ⌘-click opens them as a page.", keywords: "locked page"),
    "pinned-pages-first": Extra(group: "Pages", subtitle: "Pinned pages stay at the top of their workspace.", keywords: "pinned tabs locked pages",
                                revealedBy: "settings.classic-sidebar"),
    // Websites
    "notifications": Extra(group: "Across all websites", subtitle: "Every workspace, only the one you're in, or none. Each website still asks first.",
                           keywords: "alerts"),
    "fit-wide-pages": Extra(group: "Across all websites", keywords: "zoom shrink narrow window"),
    "third-party-cookies": Extra(group: "Across all websites", subtitle: "Some sites need them, like Microsoft Teams.",
                                 keywords: "privacy tracking"),
    // Shortcuts
    "shortcut-mapping": Extra(subtitle: "Modern is easy to learn and friendly to single keys.", keywords: "keyboard keys classic traditional modern"),  // Old name: Classic's, still searched for
    "single-key-shortcuts": Extra(subtitle: "Shortcuts without ⌘, like pressing a letter.", keywords: "keyboard", revealedBy: "settings.shortcut-mapping"),
    "search-from-any-app": Extra(keywords: "global hotkey spotlight"),
    "same-key-for-focus-mode": Extra(subtitle: "Off: Focus mode has its own key to leave.", keywords: "keyboard"),
    "shortcut-conflicts": Extra(subtitle: "Which wins when a website uses the same keys.", keywords: "keyboard conflict"),
    "override-modifier": Extra(keywords: "keyboard fn function control"),
    // Advanced
    "unload-unused-pages": Extra(group: "Performance", subtitle: "Pages you haven't used in a while unload to free up memory.", keywords: "memory ram sleep tabs"),
    "unload-after": Extra(group: "Performance", subtitle: "How long a page you left stays loaded. Shorter saves memory.",
                          keywords: "memory ram sleep tabs free idle minutes hours timeout", revealedBy: "settings.unload-unused-pages"),
    "fade-unloaded-icons": Extra(group: "Performance", subtitle: "So you can see which pages are loaded."),
    "high-refresh-rate": Extra(group: "Performance", subtitle: "On ProMotion displays. When plugged in uses 60 FPS on battery.", keywords: "fps promotion battery"),
    "hardware-video-on-youtube": Extra(group: "Performance", keywords: "av1 battery"),
    "preload-top-sites": Extra(group: "Performance",
                               subtitle: "Starts loading your top match in Lazy Search before you press Return. Off in private browsing.",
                               keywords: "preload prerender lazy search command bar faster speed"),
    "classic-sidebar": Extra(group: "Experimental", keywords: "sidebar new layout"),
    "play-protected-video-with-webkit": Extra(group: "Experimental", keywords: "drm netflix streaming safari"),
    "developer-mode": Extra(group: "Developer", subtitle: "Adds a Developer menu and command bar section with tools for testing pages and extensions.", keywords: "qa debug testing tools menu"),
    // AI
    "ai": Extra(subtitle: "Turn off to stop all of Dew's AI.", keywords: "dew agent \(LegacyNames.agentName.lowercased()) artificial intelligence"),
    "translation-language": Extra(group: AIFeature.Group.reading.rawValue, keywords: "language translate",
                                  revealedBy: "settings.\(AIFeature.rewrite.settingKey)"),
    "tidy-instructions": Extra(group: AIFeature.Group.organizing.rawValue, keywords: "tidy rules sort",
                               revealedBy: "settings.\(AIFeature.tidyTabs.settingKey)"),
    "command-line": Extra(group: "Agents", keywords: "dew command cli mcp claude codex"),
    "continue-agents": Extra(group: "Agents", subtitle: "Agents working when Dew updates or quits carry on when it opens again.",
                             keywords: "restart update quit crash resume dew agent"),
  ]

  /// Rows with no `dew settings` key, tagged `preferences.find.<id>`, in page order per tab; and Site Search's, a page
  /// of its own whose list is the `site-search` key.
  static let rows: [SettingsSearchEntry] = [
    SettingsSearchEntry(anchor: "preferences.find.default-browser", label: "Default browser", tab: .general, group: "Basics"),
    SettingsSearchEntry(anchor: "preferences.find.site-search", label: "Site Search", tab: .general, group: "Search",
                        subtitle: "Type a keyword, then Tab, to search one site: “yt” for YouTube.", keywords: "keywords shortcuts",
                        settingKey: "site-search", opens: .siteSearch),
    SettingsSearchEntry(anchor: "preferences.find.buttons", label: "Buttons", tab: .general, group: "Look",
                        subtitle: "Add your own, hide some, or move them.", keywords: "toolbar customize"),
    // Under Buttons while the layout or the icons differ from Dew's own (`shownNow`).
    SettingsSearchEntry(anchor: "preferences.find.reset-buttons", label: "Button layout", tab: .general, group: "Look",
                        subtitle: "Changed from Dew's own.", keywords: "reset default buttons sidebar page rows toolbar"),
    SettingsSearchEntry(anchor: "preferences.find.reset-icons", label: "Command icons", tab: .general, group: "Look",
                        subtitle: "Some commands show your own icon.", keywords: "reset default icons symbols emoji"),
    SettingsSearchEntry(anchor: "preferences.find.auto-mode", label: "Auto mode", tab: .dewAgent, group: AIFeature.Group.dewAgent.rawValue,
                        subtitle: "Dew Agent asks only when it can't tell you meant it. Payments always ask.",
                        revealedBy: "settings.\(AIFeature.chat.settingKey)"),
    // In Auto mode's sheet: while the sheet is closed the jump lands on Auto mode's row, whose Configure opens it.
    SettingsSearchEntry(anchor: "preferences.find.auto-sites", label: AISettingsSheets.AutoMode.sitesTitle, tab: .dewAgent,
                        group: AIFeature.Group.dewAgent.rawValue, subtitle: AISettingsSheets.AutoMode.sitesSubtitle,
                        keywords: "site card website access", revealedBy: "preferences.find.auto-mode"),
    SettingsSearchEntry(anchor: "preferences.find.auto-sign-ins", label: "Let auto mode allow sign-ins", tab: .dewAgent,
                        group: AIFeature.Group.dewAgent.rawValue,
                        subtitle: DewAgentSignInSettings.switchSubtitle,
                        keywords: "login sign in password touch id", revealedBy: "preferences.find.auto-mode"),
    SettingsSearchEntry(anchor: "preferences.find.coordinate-agents", label: "Let Dew Agent coordinate my agents", tab: .dewAgent,
                        group: AIFeature.Group.dewAgent.rawValue,
                        subtitle: "Dew Agent messages your agents for you without asking each time. Dew checks each message first.",
                        revealedBy: "preferences.find.ai-\(AIFeature.agents.rawValue)"),
    SettingsSearchEntry(anchor: "preferences.find.dew-agent-folders", label: "Folders", tab: .dewAgent, group: AIFeature.Group.dewAgent.rawValue,
                        subtitle: AISettingsSheets.Folders.subtitle, keywords: "files documents",
                        revealedBy: "preferences.find.ai-\(AIFeature.files.rawValue)"),
    SettingsSearchEntry(anchor: "preferences.find.never-translate", label: "Never offer to translate", tab: .dewAgent,
                        group: AIFeature.Group.reading.rawValue, keywords: "language", revealedBy: "settings.\(AIFeature.rewrite.settingKey)"),
    SettingsSearchEntry(anchor: "preferences.find.hindsight", label: "Hindsight", tab: .dewAgent, group: "Hindsight",
                        subtitle: "Find pages you've read by what they said. Kept on this Mac.", keywords: "history memory recall"),
    SettingsSearchEntry(anchor: "preferences.find.hindsight-keep", label: "Keep pages for", tab: .hindsightHost, group: "Hindsight",
                        subtitle: "Older text is deleted. A shorter time deletes it now.", keywords: "history retention",
                        revealedBy: "preferences.find.hindsight"),
    SettingsSearchEntry(anchor: "preferences.find.hindsight-export", label: "Export as Markdown", tab: .hindsightHost, group: "Hindsight",
                        subtitle: "A file for each page, for Obsidian, Logseq or any notes folder.", keywords: "notes obsidian",
                        revealedBy: "preferences.find.hindsight"),
    SettingsSearchEntry(anchor: "preferences.find.hindsight-skips", label: "Sites it skips", tab: .dewAgent, group: "Hindsight",
                        keywords: "history private exclude", revealedBy: "preferences.find.hindsight"),
    SettingsSearchEntry(anchor: "preferences.find.dew-command", label: "dew command", tab: .dewAgent, group: "Agents",
                        keywords: "cli terminal install", revealedBy: "settings.command-line"),
    SettingsSearchEntry(anchor: "preferences.find.mcp-server", label: "MCP server for all agents", tab: .dewAgent, group: "Agents",
                        keywords: "claude codex cursor", revealedBy: "settings.command-line"),
    SettingsSearchEntry(anchor: "preferences.find.agent-access", label: "Agent access", tab: .dewAgent, group: "Agents",
                        subtitle: "Choose which sites each agent can use.", revealedBy: "settings.command-line", opens: .agentAccess),
    SettingsSearchEntry(anchor: "preferences.find.apps-without-asking", label: "Apps that open without asking", tab: .pagesAndLinks,
                        group: "Links from other apps", keywords: "mini window"),
    SettingsSearchEntry(anchor: "preferences.waypoints", label: "Waypoints", tab: .pagesAndLinks, group: "Links from other apps",
                        subtitle: "Send matching links from other apps to the workspace you pick.", keywords: "rules open links in workspace"),
    SettingsSearchEntry(anchor: "preferences.find.ad-blocker", label: "Ad blocker", tab: .websiteSettings(.settings), group: "Across all websites",
                        subtitle: "Blocks ads and trackers. Turn it off for one site from its popup.", keywords: "ublock adblock trackers privacy"),
    SettingsSearchEntry(anchor: "preferences.find.website-data", label: "Website data", tab: .websiteSettings(.settings), group: "Each website",
                        subtitle: "See and clear the cookies and storage websites keep on this Mac.", keywords: "cookies storage clear cache",
                        opens: .websiteSettings(.manageWebsiteData)),
    SettingsSearchEntry(anchor: "preferences.find.password-manager", label: "Password manager", tab: .passwordManager,
                        subtitle: "Fills in and saves your logins, addresses and cards.", keywords: "1password bitwarden keychain autofill"),
    SettingsSearchEntry(anchor: "preferences.find.sign-in", label: "Sign in to Dew", tab: .account,
                        subtitle: "Sync your workspaces and pages across your Macs, and use Dew Agent. Your pages on this Mac stay as they are.",
                        keywords: "login account"),
    SettingsSearchEntry(anchor: "preferences.find.import-sigmaos", label: "Bring over your SigmaOS data", tab: .account, keywords: "import"),
    SettingsSearchEntry(anchor: "preferences.find.restore-version", label: "Restore a previous version", tab: .account,
                        subtitle: "Your sidebar and Shelves, up to 7 days back.", keywords: "version history undo backup rewind"),
    // Plan & usage: only while billing is on for the account (`shownNow`).
    // Buy credits and Auto top-up open from the lead card's Buy credits (their sheet), at the page's top.
    SettingsSearchEntry(anchor: "preferences.find.buy-credits", label: "Buy credits", tab: .planAndUsage,
                        subtitle: "They never expire.", keywords: "ai credits top up pay purchase"),
    SettingsSearchEntry(anchor: "preferences.find.auto-top-up", label: "Auto top-up", tab: .planAndUsage,
                        keywords: "ai credits automatic refill"),
    SettingsSearchEntry(anchor: "preferences.find.manage-billing", label: "Manage billing", tab: .planAndUsage, group: "Billing",
                        subtitle: "Card, invoices and tax id.", keywords: "subscription payment receipt invoice cancel plan"),
    SettingsSearchEntry(anchor: "preferences.find.reset-account", label: "Reset account", tab: .account,
                        subtitle: "Delete what's synced from Dew's server. Every Mac joins again, and what's on your Macs stays."),
    SettingsSearchEntry(anchor: "preferences.find.delete-account", label: "Delete account", tab: .account,
                        subtitle: "Delete your Dew account and everything synced with it from Dew's servers. Your workspaces and pages on this Mac stay."),
  ]

  /// The `preferences.find.<id>` part for a row titled `title` (the rows with no setting key, so no `settings.<key>`
  /// anchor): rows tag themselves by their title (`ViewAnchors.settingAnchor(forRowTitle:)`).
  public static func rowAnchor(forTitle title: String) -> String? {
    rowAnchors[title]
  }

  private static let rowAnchors: [String: String] = {
    var byTitle: [String: String] = [:]
    for row in rows where row.anchor.hasPrefix("preferences.find.") { byTitle[row.label] = String(row.anchor.dropFirst("preferences.find.".count)) }
    for feature in AIFeature.allCases where !feature.syncs { byTitle[feature.title] = "ai-\(feature.rawValue)" }
    return byTitle
  }()

  /// Rows in the Settings sources that aren't searched, and why: a state rather than a setting, or a part of a row that is.
  /// A title with an interpolation counts by its fixed start ("Also keep ").
  public static let unsearched: Set<String> = [
    // A state, not a setting.
    "Dew Agent isn't available in this build.", "Website settings aren't in this build.", "The password manager isn't in this build.",
    "Your account isn't available in this build.", "No tweaks yet.", "Saved ", "Looking for agents…", "No AI agents found",
    "Dew isn't your default browser", "Paused", "On this Mac", "Can't reach its key", "Locked pages", "Daily allowance",
    // Plan & usage's states and the parts of rows that are searched (the credits meter, auto top-up's limits, Change plan's
    // sheet, Buy credits' sheet and its custom amount, the usage while it loads or after it failed).
    "AI credits", "Credits", "When under", "Buy each time", "Up to", "Billed", "Usage by day", "Couldn't load your usage",
    "Couldn't load your plan", "Couldn't load the plans", "Plans", "Custom amount", "Couldn't load your credits",
    // Part of a row or page that is searched (Hindsight's kinds, Site Search's and Waypoints' own pages, the Sync card,
    // Auto mode's sheet, whose row is searched).
    "Also keep ", "Add", "Find", "Each website", "Other links open in", "Sync",
    "Steps you asked for in the chat", "Payments, sign-ups and closing an account", "Your files, commands and agents",
    // Inside a sheet, not a Settings row: the version list's spinner while it loads (AppKit's rows need a title).
    "",
  ]

  /// Every entry, tabs and rows, in tab order then page order: the order ties are broken in.
  public static func entries(available: (PreferencesCategory) -> Bool = { _ in true }) -> [SettingsSearchEntry] {
    var byTab: [PreferencesCategory: [SettingsSearchEntry]] = [:]
    for setting in DewSettings.all {
      guard UIAnchors.settingsWithoutAnchor[setting.key] == nil, let place = UIAnchors.place(for: setting), let tab = place.category else { continue }
      let extra = extras[setting.key] ?? Extra()
      var revealedBy = extra.revealedBy
      var group = extra.group
      var subtitle = extra.subtitle
      if let feature = AIFeature.synced.first(where: { $0.settingKey == setting.key }) {
        group = feature.group.rawValue
        subtitle = feature.subtitle
        // Every feature's switch shows while AI is on; one that works through another is dimmed, not hidden.
        revealedBy = "settings.ai"
      }
      let entry = SettingsSearchEntry(anchor: "settings.\(setting.key)", label: place.label, tab: tab, group: group, subtitle: subtitle,
                                      keywords: [extra.keywords, setting.keywords].filter { !$0.isEmpty }.joined(separator: " "),
                                      settingKey: setting.key, revealedBy: revealedBy)
      byTab[tab.searchTab, default: []].append(entry)
    }
    for feature in AIFeature.allCases where !feature.syncs {
      byTab[.dewAgent, default: []].append(SettingsSearchEntry(anchor: "preferences.find.ai-\(feature.rawValue)", label: feature.title, tab: .dewAgent,
                                                            group: feature.group.rawValue, subtitle: feature.subtitle,
                                                            revealedBy: "settings.ai"))
    }
    for row in rows { byTab[row.tab.searchTab, default: []].append(row) }
    var out: [SettingsSearchEntry] = []
    for tab in PreferencesCategory.allCases where available(tab) {
      out.append(SettingsSearchEntry(anchor: "preferences.category.\(tab.name)", label: tab.name, tab: tab))
      out += byTab[tab.searchTab] ?? []
    }
    return out
  }

  /// Whether the page shows `entry`'s row now, for a row only some states show: Sign in to Dew while signed out, Reset
  /// account, Delete account and Restore a previous version while signed in, Bring over your SigmaOS data while signed
  /// in with some to bring.
  /// The rest always show (or show their switch).
  public static func shownNow(_ entry: SettingsSearchEntry, env: CommandEnvironment) -> Bool {
    let signedIn = env.backend.map { $0.account.isSignedIn && $0.account.profile != nil } ?? false
    switch entry.anchor {
    case "preferences.find.sign-in": return !signedIn
    case "preferences.find.reset-account", "preferences.find.delete-account", "preferences.find.restore-version": return signedIn
    case "preferences.find.import-sigmaos": return signedIn && env.backend.map(SigmaOSOffer.hasSomethingToBringOver) == true
    case "preferences.find.reset-buttons": return !env.context.buttonLayout.placesAreStandard
    case "preferences.find.reset-icons": return !env.context.buttonLayout.icons.isEmpty
    case "preferences.find.buy-credits", "preferences.find.auto-top-up", "preferences.find.manage-billing":
      return env.backend.map { DewExtras.core?.billingIsOn($0) == true } ?? false
    default:
      // Not a switch this account doesn't have, nor a row only it reveals (`DewSettings.isHidden`).
      let revealer = entry.revealedBy.flatMap { $0.hasPrefix("settings.") ? String($0.dropFirst("settings.".count)) : nil }
      return ![entry.settingKey, revealer].contains { $0.map { DewSettings.isHidden($0, env: env) } == true }
    }
  }

  /// What a jump to `entry` lands on: the row, or while a switch that's off hides it, that switch (again while that one is
  /// hidden too: Translate into, then Rewrite, then AI), which can be on another tab (Keep locked pages on top's switch is
  /// in Advanced). Followed by the switches between, for `SettingsJump.target` to fall back on while a page lays out.
  public static func landing(_ entry: SettingsSearchEntry, in all: [SettingsSearchEntry], env: CommandEnvironment) -> [SettingsSearchEntry] {
    var chain = [entry]
    var seen: Set<String> = [entry.anchor]
    while let by = chain.last?.revealedBy, !seen.contains(by), let next = all.first(where: { $0.anchor == by }) {
      chain.append(next)
      seen.insert(by)
    }
    // The first one a switch doesn't hide now: a bool setting that's off hides what it reveals; any other (a choice, a
    // row with no setting) is taken as showing it, and the jump falls back along the chain on the page.
    func hidden(_ e: SettingsSearchEntry) -> Bool {
      guard let by = e.revealedBy, by.hasPrefix("settings."), let setting = DewSettings.setting(String(by.dropFirst("settings.".count))),
            case .bool = setting.kind else { return false }
      return setting.get(env) != "true"
    }
    let start = chain.firstIndex { !hidden($0) } ?? chain.count - 1
    let landing = chain[start]
    return chain[start...].filter { $0.tab.isSameTab(as: landing.tab) }
  }

  // MARK: - Matching

  /// Lower case, accents folded, split on anything that isn't a letter or a digit. No stop words and no shortest
  /// length: "the" is on the way to Theme and "an" to Animations.
  nonisolated public static func words(_ text: String) -> [String] {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      .split { !$0.isLetter && !$0.isNumber }
      .map(String.init)
  }

  /// How well one typed word matches an entry: the label's first word starts with it (5), another label word (4), a
  /// keyword (3), the group or tab (2), the subtitle (1); 0, no match.
  nonisolated static func score(_ term: String, _ entry: SettingsSearchEntry, typo: Bool) -> Int {
    func hit(_ list: [String]) -> Bool {
      list.contains { $0.hasPrefix(term) } || (typo && term.count >= 5 && list.contains { withinOneEdit($0.prefix(term.count + 1), term) || withinOneEdit($0, term) })
    }
    let label = words(entry.label)
    if let first = label.first, first.hasPrefix(term) || (typo && term.count >= 5 && withinOneEdit(first, term)) { return 5 }
    if hit(label) { return 4 }
    if hit(words(entry.keywords)) { return 3 }
    if hit(words([entry.group, entry.tab.name].compactMap { $0 }.joined(separator: " "))) { return 2 }
    if hit(words(entry.subtitle)) { return 1 }
    return 0
  }

  /// The entries every typed word matches, best first; ties keep `entries`' order (tab, then page). With no match, the
  /// same again allowing one typo in a word of 5 letters or more.
  nonisolated public static func search(_ text: String, in entries: [SettingsSearchEntry]) -> [SettingsSearchEntry] {
    let terms = words(text)
    guard !terms.isEmpty else { return [] }
    func ranked(typo: Bool) -> [SettingsSearchEntry] {
      entries.enumerated().compactMap { index, entry -> (Int, Int, SettingsSearchEntry)? in
        var total = 0
        for term in terms {
          let s = score(term, entry, typo: typo)
          if s == 0 { return nil }
          total += s
        }
        // The whole text at the start of the label beats the same words scattered ("page pre" → Page previews).
        if entry.label.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).hasPrefix(terms.joined(separator: " ")) { total += 2 }
        return (total, index, entry)
      }
      .sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
      .map(\.2)
    }
    let exact = ranked(typo: false)
    return exact.isEmpty ? ranked(typo: true) : exact
  }

  /// The parts of `label` to bold for `text`: each word's start that a typed word begins (folded the same way).
  nonisolated public static func matchedRanges(in label: String, for text: String) -> [Range<String.Index>] {
    let terms = words(text)
    guard !terms.isEmpty else { return [] }
    var ranges: [Range<String.Index>] = []
    var i = label.startIndex
    while i < label.endIndex {
      guard label[i].isLetter || label[i].isNumber else { i = label.index(after: i); continue }
      var end = i
      while end < label.endIndex, label[end].isLetter || label[end].isNumber { end = label.index(after: end) }
      let word = String(label[i..<end]).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      if let term = terms.filter({ word.hasPrefix($0) }).max(by: { $0.count < $1.count }) {
        ranges.append(i..<label.index(i, offsetBy: min(term.count, label.distance(from: i, to: end))))
      }
      i = end
    }
    return ranges
  }

  /// What a result shows on its right to change the setting there, read and written through `dew settings`' own
  /// functions (`DewSettings.set`), as the page's row is: a switch for an on/off setting, a menu with the page's names for
  /// two choices. Only settings Help may put on a card (`DewSettings.helpAccess`); the person's own (AI, Allow agents,
  /// cookies…) keep their page row's checks, and Hindsight's rows ask or delete, so those lead to their row instead.
  static let notPlainSwitches: Set<String> = ["hardware-video-on-youtube", "pinned-pages-first"]

  public enum LiveControl {
    case toggle(DewSetting)
    case menu(DewSetting, choices: [(value: String, title: String)])
  }

  public static func liveControl(_ entry: SettingsSearchEntry) -> LiveControl? {
    // A row shown only while another is on leads there first; then only a card setting can be changed here.
    guard entry.revealedBy == nil, let key = entry.settingKey, DewSettings.helpAccess(key) == .card,
          let setting = DewSettings.setting(key) else { return nil }
    switch setting.kind {
    case .bool:
      // Only where the page's row is a plain switch on that value: not Hardware video on YouTube (off on a Mac that plays
      // AV1 in hardware) or Keep locked pages on top (asks first).
      return notPlainSwitches.contains(key) ? nil : .toggle(setting)
    case .choice:
      // The names the page shows, from the same types its menu reads.
      switch key {
      case "shortcut-mapping": return .menu(setting, choices: ShortcutMappingMode.allCases.map { ($0.name, $0.title) })
      case "shortcut-conflicts":
        return .menu(setting, choices: DewSettings.conflictNames.map { ($0.0, $0.1.text) })
      // High refresh rate's menu may ask to restart, and the app icon's row is pictures: their rows.
      default: return nil
      }
    case .text, .list: return nil
    }
  }

  /// One letter added, removed, swapped or changed ("animatoins" → "animations").
  nonisolated static func withinOneEdit<S: StringProtocol>(_ a: S, _ b: String) -> Bool {
    let x = Array(a), y = Array(b)
    if abs(x.count - y.count) > 1 { return false }
    var i = 0
    while i < min(x.count, y.count), x[i] == y[i] { i += 1 }
    if i == min(x.count, y.count) { return true }
    if x.count == y.count {
      if Array(x[(i + 1)...]) == Array(y[(i + 1)...]) { return true }
      return i + 1 < x.count && x[i] == y[i + 1] && x[i + 1] == y[i] && Array(x[(i + 2)...]) == Array(y[(i + 2)...])
    }
    return x.count > y.count ? Array(x[(i + 1)...]) == Array(y[i...]) : Array(x[i...]) == Array(y[(i + 1)...])
  }
}

extension PreferencesCategory {
  /// The tab a sub-page's rows list under (Site Search's under General).
  var searchTab: PreferencesCategory {
    switch self {
    case .siteSearch: return .general
    case .websiteSettings: return .websiteSettings(.settings)
    case .agentAccess: return Self.agentAccessHost
    default: return self
    }
  }
}
